-- 9071: ErpJoy MCP server, part 2: the tools. Needs 9070.
--
-- mcp.run_tool and the functions under "Runs as the person" are SECURITY DEFINER and owned by the role
-- "authenticated". That role can't skip row level security, so with the person's id in request.jwt.claims every
-- table and function here behaves exactly as when that person uses the app. Never change their owner to postgres.
--
-- access.check works out a permission from the outermost function name. For a call that starts in public.mcp_call that
-- is no module at all, so mcp.perform checks the tool's own permission (mcp.tools.gate) first.
-- NOT APPLIED. Undo: supabase/rollback/9070_mcp_server_down.sql

-- ------------------------------------------------------------------------------------------- checks (postgres)

create function mcp.can(p_tenant uuid, p_key text) returns boolean
language sql stable security definer set search_path = '' as $$
  select access.base_role(p_tenant, auth.uid()) is not null and access.gate(p_tenant, p_key) <> 'deny'
$$;

create function mcp.need(p_tenant uuid, p_key text) returns void
language plpgsql stable security definer set search_path = '' as $$
begin
  if not mcp.can(p_tenant, p_key) then
    raise exception '%', access.deny_message(p_tenant, p_key) using errcode = '42501';
  end if;
end $$;

-- Who is on the team, for choosing an owner or assignee
create function mcp.team(p_tenant uuid) returns jsonb
language sql stable security definer set search_path = '' as $$
  select coalesce(jsonb_agg(jsonb_build_object('user_id', m.user_id, 'email', u.email, 'role', m.role, 'you', m.user_id = auth.uid()) order by u.email), '[]')
    from (select * from public.tenant_members where tenant_id = p_tenant order by created_at limit 200) m
    join auth.users u on u.id = m.user_id
   where access.base_role(p_tenant, auth.uid()) is not null
$$;

create function mcp.request_state(p_tenant uuid, p_id uuid) returns jsonb
language sql stable security definer set search_path = '' as $$
  select jsonb_build_object('request_id', r.id, 'tool', r.tool, 'target', r.target, 'created_at', r.created_at, 'decided_at', r.decided_at,
    'status', case when r.status = 'pending' and r.expires_at < now() then 'expired' when r.status = 'pending' then 'waiting for approval' else r.status end,
    'result', r.result, 'error', r.error)
    from mcp.requests r where r.id = p_id and r.tenant_id = p_tenant and r.user_id = auth.uid()
$$;

-- Checks what was sent against the tool's input description; returns only known fields, without nulls
create function mcp.clean_args(p_schema jsonb, p_args jsonb) returns jsonb
language plpgsql immutable set search_path = '' as $$
declare v_props jsonb := coalesce(p_schema -> 'properties', '{}'); v_out jsonb := '{}'; k text; v jsonb; d jsonb; t text; n numeric; v_day date;
begin
  if p_args is null or jsonb_typeof(p_args) = 'null' then p_args := '{}'; end if;
  if jsonb_typeof(p_args) <> 'object' then raise exception 'Send the arguments as an object'; end if;
  for k, v in select * from jsonb_each(p_args) loop
    d := v_props -> k;
    if d is null then
      raise exception 'Unknown argument "%". This tool takes: %', left(k, 60), coalesce((select string_agg(x, ', ') from jsonb_object_keys(v_props) x), 'nothing');
    end if;
    if jsonb_typeof(v) = 'null' then continue; end if;
    t := d ->> 'type';
    if t = 'integer' or t = 'number' then
      if jsonb_typeof(v) <> 'number' then raise exception '% must be a number', k; end if;
      n := (v #>> '{}')::numeric;
      if t = 'integer' and n <> trunc(n) then raise exception '% must be a whole number', k; end if;
      if n < coalesce((d ->> 'minimum')::numeric, n) or n > coalesce((d ->> 'maximum')::numeric, n) then
        raise exception '% must be from % to %', k, coalesce(d ->> 'minimum', 'any'), coalesce(d ->> 'maximum', 'any');
      end if;
    elsif jsonb_typeof(v) is distinct from t then
      raise exception '% must be %', k, case t when 'string' then 'text' when 'array' then 'a list' when 'boolean' then 'true or false' else t end;
    elsif t = 'string' then
      if btrim(v #>> '{}') = '' then continue; end if;
      if length(v #>> '{}') > coalesce((d ->> 'maxLength')::int, 300) then raise exception '% can be up to % characters', k, coalesce(d ->> 'maxLength', '300'); end if;
      if d ? 'enum' and not (d -> 'enum') @> v then
        raise exception '% must be one of: %', k, (select string_agg(x, ', ') from jsonb_array_elements_text(d -> 'enum') x);
      end if;
      if d ->> 'format' = 'uuid' and (v #>> '{}') !~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' then
        raise exception '% must be the id of a record. Find it with search or list_records.', k;
      end if;
      if d ->> 'format' = 'date' then
        begin
          if (v #>> '{}') !~ '^\d{4}-\d{2}-\d{2}$' then raise exception 'x'; end if;
          v_day := (v #>> '{}')::date;
        exception when others then raise exception '% must be a date like 2026-01-31', k; end;
      end if;
    elsif t = 'array' then
      if jsonb_array_length(v) > coalesce((d ->> 'maxItems')::int, 20) then raise exception '% can have up to % entries', k, coalesce(d ->> 'maxItems', '20'); end if;
      if exists (select 1 from jsonb_array_elements(v) e where jsonb_typeof(e) is distinct from (d #>> '{items,type}')) then
        raise exception 'Each entry of % must be %', k, case d #>> '{items,type}' when 'string' then 'text' else 'an object' end;
      end if;
    end if;
    v_out := v_out || jsonb_build_object(k, v);
  end loop;
  for k in select jsonb_array_elements_text(coalesce(p_schema -> 'required', '[]')) loop
    if not v_out ? k then raise exception '% is needed', k; end if;
  end loop;
  return v_out;
end $$;

-- Removes fields the person's roles hide or mask (Access page). The app does this in the browser; here it must
-- happen before anything leaves, so a rule for any module counts.
create function mcp.strip_keys(p jsonb, p_keys text[]) returns jsonb
language plpgsql immutable set search_path = '' as $$
begin
  if jsonb_typeof(p) = 'object' then
    return (select coalesce(jsonb_object_agg(e.key, mcp.strip_keys(e.value, p_keys)), '{}') from jsonb_each(p) e where e.key <> all (p_keys));
  elsif jsonb_typeof(p) = 'array' then
    return (select coalesce(jsonb_agg(mcp.strip_keys(e.value, p_keys) order by e.ordinality), '[]') from jsonb_array_elements(p) with ordinality e);
  end if;
  return p;
end $$;

-- The fields with one of these rules, and what is worked out from them or shows them under another name here
create function mcp.ruled(p_tenant uuid, p_modes text[]) returns text[]
language sql stable security definer set search_path = '' as $$
  with f as (select distinct x ->> 'field' as k from jsonb_array_elements(coalesce(public.access_me(p_tenant) -> 'fields', '[]')) x where x ->> 'mode' = any (p_modes))
  select coalesce(array_agg(distinct z), '{}') from f cross join lateral unnest(array[f.k] || case
    when f.k in ('amount', 'total', 'subtotal', 'tax_amount', 'amount_paid', 'amount_credited', 'base_amount', 'balance_due') then
      array['amount', 'total', 'subtotal', 'tax_amount', 'balance_due', 'owed_now', 'unpaid', 'overdue', 'lines', 'line_items', 'payments']
    when f.k in ('line_items', 'price', 'unit_price', 'sale_price') then array['lines', 'line_items', 'unit_price']
    when f.k = 'value' then array['open_deals_value']
    when f.k in ('name', 'customer_name', 'vendor_name', 'company_name', 'first_name', 'last_name') then array['name', 'customer', 'customer_name', 'vendor_name', 'company_name']
    when f.k in ('email', 'customer_email') then array['email', 'customer_email']
    when f.k in ('phone', 'customer_phone') then array['phone', 'customer_phone']
    when f.k in ('quantity', 'stock_quantity') then array['quantity', 'stock_by_location', 'low']
    else '{}'::text[] end) z
$$;

create function mcp.hidden(p_tenant uuid) returns text[]
language sql stable security definer set search_path = '' as $$ select mcp.ruled(p_tenant, array['hide', 'mask']) $$;

create function mcp.redact(p_tenant uuid, p jsonb) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare v_keys text[] := mcp.hidden(p_tenant);
begin
  return case when cardinality(v_keys) = 0 then p else mcp.strip_keys(p, v_keys) end;
end $$;

-- --------------------------------------------------------------------------------- Runs as the person (authenticated)

-- One line per kind of record: where it is, what may be shown, how it is searched. Every value is fixed text written
-- here, never anything a caller sent. Left out on purpose: share links and tokens, bank details, pay and national ids.
create function mcp.type_def(p_type text) returns jsonb
language sql immutable set search_path = '' as $$
  select case p_type
  when 'leads' then jsonb_build_object('gate', 'crm.view', 'from', 'crm.leads x', 'label', 'x.name', 'order', 'x.created_at', 'link', '/dashboard/crm/lead/',
    'cols', 'x.id, x.name, x.email, x.phone, x.company_name, x.job_title, x.source, x.status, x.score, x.owner_id, x.tags, x.created_at',
    'find', 'x.name, x.email, x.company_name, x.phone', 'status', 'x.status, case when x.status in (''new'', ''working'') then ''open'' end', 'mine', 'x.owner_id = auth.uid()',
    'extra', 'jsonb_build_object(''notes'', x.notes, ''activities'', mcp.activities_of(x.tenant_id, ''lead_id'', x.id))')
  when 'contacts' then jsonb_build_object('gate', 'crm.view', 'from', 'crm.contacts x left join crm.companies co on co.id = x.company_id', 'label', 'x.name', 'order', 'x.created_at', 'link', '/dashboard/crm/contact/',
    'cols', 'x.id, x.name, x.email, x.phone, x.job_title, x.company_id, co.name as company_name, x.customer_id, x.owner_id, x.tags, x.created_at',
    'find', 'x.name, x.email, x.phone', 'mine', 'x.owner_id = auth.uid()',
    'extra', 'jsonb_build_object(''notes'', x.notes, ''activities'', mcp.activities_of(x.tenant_id, ''contact_id'', x.id))')
  when 'companies' then jsonb_build_object('gate', 'crm.view', 'from', 'crm.companies x', 'label', 'x.name', 'order', 'x.created_at', 'link', '/dashboard/crm/company/',
    'cols', 'x.id, x.name, x.website, x.industry, x.phone, x.customer_id, x.owner_id, x.created_at', 'find', 'x.name, x.website, x.phone', 'mine', 'x.owner_id = auth.uid()',
    'extra', 'jsonb_build_object(''notes'', x.notes, ''activities'', mcp.activities_of(x.tenant_id, ''company_id'', x.id))')
  when 'deals' then jsonb_build_object('gate', 'crm.view', 'from', 'crm.deals x left join crm.stages s on s.id = x.stage_id', 'label', 'x.title', 'order', 'x.created_at', 'link', '/dashboard/crm/deal/',
    'cols', 'x.id, x.title, x.value, s.name as stage, x.stage_id, s.kind as status, x.contact_id, x.company_id, x.owner_id, x.expected_close, x.lost_reason, x.closed_at, x.created_at',
    'find', 'x.title', 'status', 's.kind, case when s.kind = ''open'' and x.expected_close < current_date then ''overdue'' end', 'mine', 'x.owner_id = auth.uid()',
    'extra', 'jsonb_build_object(''activities'', mcp.activities_of(x.tenant_id, ''deal_id'', x.id))')
  when 'activities' then jsonb_build_object('gate', 'crm.view', 'from', 'crm.activities x', 'label', 'x.subject', 'order', 'coalesce(x.due_on, x.created_at::date)',
    'cols', 'x.id, x.kind, x.subject, x.due_on, x.done_at, x.lead_id, x.contact_id, x.company_id, x.deal_id, x.owner_id, x.created_at',
    'find', 'x.subject, x.body', 'status', 'case when x.done_at is null then ''open'' else ''done'' end, case when x.done_at is null and x.due_on < current_date then ''overdue'' end', 'mine', 'x.owner_id = auth.uid()',
    'extra', 'jsonb_build_object(''body'', x.body)')
  when 'quotes' then jsonb_build_object('gate', 'crm.view', 'from', 'crm.quotes x left join crm.companies co on co.id = x.company_id left join crm.contacts ct on ct.id = x.contact_id', 'label', 'x.quote_number', 'order', 'x.created_at', 'link', '/dashboard/crm/quote/',
    'cols', 'x.id, x.quote_number, x.status, coalesce(co.name, ct.name) as customer, x.deal_id, x.contact_id, x.company_id, x.issue_date, x.valid_until, x.subtotal, x.tax_amount, x.total, x.created_at',
    'find', 'x.quote_number, co.name, ct.name', 'status', 'x.status', 'extra', 'jsonb_build_object(''lines'', x.line_items, ''notes'', x.notes)')
  when 'customers' then jsonb_build_object('gate', 'accounting.view', 'from', 'accounting.customers x', 'label', 'x.name', 'order', 'x.created_at',
    'cols', 'x.id, x.name, x.email, x.phone, x.is_active, x.created_at', 'find', 'x.name, x.email, x.phone', 'status', 'case when x.is_active then ''active'' else ''inactive'' end',
    'extra', 'jsonb_build_object(''address'', x.address, ''credit_limit'', x.credit_limit, ''tax_number'', x.tax_number)')
  when 'vendors' then jsonb_build_object('gate', 'accounting.view', 'from', 'accounting.vendors x', 'label', 'x.name', 'order', 'x.created_at',
    'cols', 'x.id, x.name, x.email, x.phone, x.is_active, x.created_at', 'find', 'x.name, x.email, x.phone', 'status', 'case when x.is_active then ''active'' else ''inactive'' end')
  when 'invoices' then jsonb_build_object('gate', 'accounting.view', 'from', 'accounting.invoices x', 'label', 'x.invoice_number || '' '' || coalesce(x.customer_name, '''')', 'order', 'x.invoice_date', 'link', '/dashboard/accounting/invoice/',
    'cols', 'x.id, x.invoice_number, x.status, x.customer_id, x.customer_name, x.invoice_date, x.due_date, x.currency, x.amount, x.amount_paid, x.amount_credited, case when x.status in (''sent'', ''partial'') then x.amount - coalesce(x.amount_paid, 0) - coalesce(x.amount_credited, 0) else 0 end as balance_due, case when x.status in (''sent'', ''partial'') and x.due_date < current_date then current_date - x.due_date::date end as days_overdue',
    'find', 'x.invoice_number, x.customer_name, x.customer_email', 'status', 'x.status, case when x.status in (''sent'', ''partial'') then ''unpaid'' end, case when x.status in (''sent'', ''partial'') and x.due_date < current_date then ''overdue'' end',
    'extra', 'jsonb_build_object(''lines'', x.line_items, ''subtotal'', x.subtotal, ''tax_amount'', x.tax_amount, ''payments'', (select coalesce(jsonb_agg(jsonb_build_object(''date'', p.payment_date, ''amount'', p.amount, ''reference'', p.reference) order by p.payment_date), ''[]'') from accounting.payments p where p.invoice_id = x.id and p.tenant_id = x.tenant_id and p.voided_at is null))')
  when 'bills' then jsonb_build_object('gate', 'accounting.view', 'from', 'accounting.bills x left join accounting.vendors v on v.id = x.vendor_id', 'label', 'x.bill_number || '' '' || coalesce(v.name, '''')', 'order', 'x.bill_date',
    'cols', 'x.id, x.bill_number, x.vendor_ref, x.vendor_id, v.name as vendor_name, x.status, x.bill_date, x.due_date, x.currency, x.amount, x.amount_paid, case when x.status in (''open'', ''partial'') then x.amount - coalesce(x.amount_paid, 0) else 0 end as balance_due',
    'find', 'x.bill_number, x.vendor_ref, v.name', 'status', 'x.status, case when x.status in (''open'', ''partial'') then ''unpaid'' end, case when x.status in (''open'', ''partial'') and x.due_date < current_date then ''overdue'' end',
    'extra', 'jsonb_build_object(''lines'', x.line_items, ''notes'', x.notes)')
  when 'items' then jsonb_build_object('gate', 'inventory.view', 'from', 'inventory.items x', 'label', 'x.name', 'order', 'x.created_at',
    'cols', 'x.id, x.sku, x.name, x.quantity, x.unit, x.price, x.reorder_level', 'find', 'x.name, x.sku, x.barcode', 'status', 'case when x.quantity <= x.reorder_level then ''low'' end',
    'extra', 'jsonb_build_object(''stock_by_location'', (select coalesce(jsonb_agg(jsonb_build_object(''location'', lo.name, ''quantity'', sl.quantity) order by lo.name), ''[]'') from inventory.stock_levels sl join inventory.locations lo on lo.id = sl.location_id where sl.item_id = x.id and sl.tenant_id = x.tenant_id))')
  when 'projects' then jsonb_build_object('gate', 'projects.view', 'from', 'projects.projects x', 'label', 'x.name', 'order', 'x.created_at', 'link', '/dashboard/projects/',
    'cols', 'x.id, x.number, x.name, x.status, x.customer_id, x.manager_id, x.start_date, x.end_date, x.created_at', 'find', 'x.name, x.number', 'status', 'x.status, case when x.status in (''planned'', ''active'') and x.end_date < current_date then ''overdue'' end', 'mine', 'x.manager_id = auth.uid()',
    'extra', 'jsonb_build_object(''description'', x.description, ''stages'', (select coalesce(jsonb_agg(jsonb_build_object(''stage_id'', s.id, ''name'', s.name, ''is_done'', s.is_done, ''tasks'', (select count(*) from projects.tasks t where t.stage_id = s.id)) order by s.position), ''[]'') from projects.stages s where s.project_id = x.id))')
  when 'tasks' then jsonb_build_object('gate', 'projects.view', 'from', 'projects.tasks x left join projects.projects pr on pr.id = x.project_id left join projects.stages s on s.id = x.stage_id', 'label', 'x.title', 'order', 'x.created_at',
    'cols', 'x.id, x.title, x.project_id, pr.name as project, x.stage_id, s.name as stage, x.priority, x.assignees, x.start_date, x.due_date, x.done_at, x.created_at',
    'find', 'x.title, pr.name', 'status', 'case when x.done_at is null then ''open'' else ''done'' end, case when x.done_at is null and x.due_date < current_date then ''overdue'' end', 'mine', 'auth.uid() = any (x.assignees)',
    'extra', 'jsonb_build_object(''description'', x.description, ''checklist'', x.checklist, ''tags'', x.tags, ''estimated_hours'', x.estimated_hours, ''comments'', (select coalesce(jsonb_agg(jsonb_build_object(''author_id'', c.author_id, ''body'', c.body, ''at'', c.created_at) order by c.created_at), ''[]'') from (select * from projects.task_comments c where c.task_id = x.id order by c.created_at desc limit 30) c))')
  when 'tickets' then jsonb_build_object('gate', 'chat.view', 'from', 'chat.tickets x', 'label', '''#'' || x.number || '' '' || x.subject', 'order', 'x.created_at', 'link', '/dashboard/chat/tickets?t=',
    'cols', 'x.id, x.number, x.subject, x.status, x.priority, x.customer_name, x.customer_email, x.contact_id, x.assigned_to, x.due_at, x.created_at, x.updated_at',
    'find', 'x.subject, x.customer_name, x.customer_email, x.number', 'status', 'x.status, case when x.status in (''new'', ''in_progress'', ''waiting'') then ''open'' end, case when x.status in (''new'', ''in_progress'', ''waiting'') and x.due_at < now() then ''overdue'' end', 'mine', 'x.assigned_to = auth.uid()',
    'extra', 'jsonb_build_object(''description'', x.description, ''messages'', (select coalesce(jsonb_agg(jsonb_build_object(''kind'', n.kind, ''body'', n.body, ''at'', n.created_at) order by n.created_at), ''[]'') from (select * from chat.ticket_notes n where n.ticket_id = x.id order by n.created_at desc limit 30) n))')
  when 'employees' then jsonb_build_object('gate', 'hr.view', 'from', 'hr.employees x', 'label', 'x.first_name || '' '' || coalesce(x.last_name, '''')', 'order', 'x.created_at',
    'cols', 'x.id, x.employee_number, x.first_name, x.last_name, x.email, x.job_title, x.department_id, x.manager_id, x.employment_type, x.start_date, x.end_date',
    'find', 'x.first_name, x.last_name, x.email, x.job_title', 'status', 'case when x.end_date < current_date then ''left'' else ''active'' end')
  when 'bookings' then jsonb_build_object('gate', 'scheduler.view', 'from', 'scheduler.bookings x left join scheduler.services sv on sv.id = x.service_id', 'label', 'coalesce(x.customer_name, ''Booking'')', 'order', 'x.starts_at',
    'cols', 'x.id, x.status, x.starts_at, x.ends_at, sv.name as service, x.staff_id, x.customer_name, x.customer_email, x.customer_phone, x.contact_id',
    'find', 'x.customer_name, x.customer_email, sv.name', 'status', 'x.status, case when x.status = ''booked'' and x.starts_at > now() then ''upcoming'' end', 'mine', 'x.staff_id = auth.uid()',
    'extra', 'jsonb_build_object(''notes'', x.notes)')
  when 'contracts' then jsonb_build_object('gate', 'revenue.view', 'from', 'revenue.contracts x', 'label', 'x.title', 'order', 'x.created_at',
    'cols', 'x.id, x.number, x.title, x.kind, x.counterparty, x.status, x.value, x.currency, x.start_date, x.end_date, x.notice_days, x.auto_renew, x.owner_id',
    'find', 'x.title, x.number, x.counterparty', 'status', 'x.status', 'mine', 'x.owner_id = auth.uid()')
  end
$$;

create function mcp.activities_of(p_tenant uuid, p_column text, p_id uuid) returns jsonb
language sql stable set search_path = '' as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', a.id, 'kind', a.kind, 'subject', a.subject, 'body', a.body, 'due_on', a.due_on, 'done_at', a.done_at, 'at', a.created_at) order by a.created_at desc), '[]')
    from (select * from crm.activities a where a.tenant_id = p_tenant
            and case p_column when 'lead_id' then a.lead_id when 'contact_id' then a.contact_id when 'company_id' then a.company_id when 'deal_id' then a.deal_id end = p_id
          order by a.created_at desc limit 20) a
$$;

create function mcp.list(p_tenant uuid, p_type text, p_id uuid, p_query text, p_status text, p_mine boolean, p_limit int, p_offset int, p_full boolean) returns jsonb
language plpgsql stable set search_path = '' as $$
declare d jsonb := mcp.type_def(p_type); v_like text; v_find text; v_hidden text[]; v_out jsonb;
begin
  if d is null then raise exception 'Unknown kind of record: %', left(coalesce(p_type, ''), 40); end if;
  perform mcp.need(p_tenant, d ->> 'gate');
  if p_mine and not d ? 'mine' then raise exception 'mine does not work with %', p_type; end if;
  if p_status is not null and not d ? 'status' then raise exception 'status does not work with %', p_type; end if;
  -- Plain text search: % and _ match themselves
  v_like := '%' || replace(replace(replace(btrim(p_query), '\', '\\'), '%', '\%'), '_', '\_') || '%';
  -- A hidden field is not searched either, or its value could be found by guessing
  if p_query is not null then
    v_hidden := mcp.hidden(p_tenant);
    select string_agg('(' || btrim(c) || ')::text ilike $3', ' or ') into v_find from unnest(string_to_array(d ->> 'find', ',')) c
      where split_part(split_part(btrim(c), '.', 2), ':', 1) <> all (v_hidden);
  end if;
  execute format('select coalesce(jsonb_agg(to_jsonb(r) - ''sort_at'' order by r.sort_at desc nulls last, r.id), ''[]'') from (
      select %s, %s as sort_at %s %s from %s
       where x.tenant_id = $1 and ($2 is null or x.id = $2) and ($3 is null or %s) and ($4 is null or $4 = any (array[%s]::text[])) and (not $5 or %s)
       order by %s desc nulls last, x.id limit $6 offset $7) r',
      d ->> 'cols', d ->> 'order',
      case when d ? 'link' then format(', %L || x.id as link', d ->> 'link') else '' end,
      case when p_full and d ? 'extra' then ', ' || (d ->> 'extra') || ' as details' else '' end,
      d ->> 'from', coalesce(v_find, 'false'), coalesce(d ->> 'status', 'null'), coalesce(d ->> 'mine', 'true'), d ->> 'order')
    into v_out using p_tenant, p_id, v_like, p_status, coalesce(p_mine, false), p_limit, p_offset;
  return v_out;
end $$;

create function mcp.one(p_tenant uuid, p_type text, p_id uuid) returns jsonb
language plpgsql stable set search_path = '' as $$
declare v jsonb := mcp.list(p_tenant, p_type, p_id, null, null, false, 1, 0, true) -> 0;
begin
  if v is null then raise exception 'Not found, or you do not have access to it'; end if;
  return v;
end $$;

create function mcp.search(p_tenant uuid, p_query text) returns jsonb
language plpgsql stable set search_path = '' as $$
declare v_type text; r jsonb; v_out jsonb := '{}'; v_rows jsonb;
begin
  if length(btrim(p_query)) < 2 then raise exception 'Search for at least 2 characters'; end if;
  foreach v_type in array array['customers','companies','contacts','leads','deals','quotes','invoices','bills','vendors','items','projects','tasks','tickets','contracts'] loop
    if not mcp.can(p_tenant, mcp.type_def(v_type) ->> 'gate') then continue; end if;
    v_rows := mcp.list(p_tenant, v_type, null, p_query, null, false, 5, 0, false);
    if jsonb_array_length(v_rows) > 0 then v_out := v_out || jsonb_build_object(v_type, v_rows); end if;
  end loop;
  return v_out;
end $$;

create function mcp.overview(p_tenant uuid) returns jsonb
language plpgsql stable set search_path = '' as $$
declare v jsonb; v_hidden text[] := '{}';
begin
  v := jsonb_build_object('company', (select name from public.tenants where id = p_tenant), 'today', current_date);
  if mcp.can(p_tenant, 'crm.view') then
    v := v || jsonb_build_object('sales', (select jsonb_build_object(
      'open_leads', (select count(*) from crm.leads where tenant_id = p_tenant and status in ('new', 'working')),
      'new_leads_7d', (select count(*) from crm.leads where tenant_id = p_tenant and created_at > now() - interval '7 days'),
      'open_deals', count(*), 'open_deals_value', coalesce(sum(d.value), 0))
      from crm.deals d join crm.stages s on s.id = d.stage_id where d.tenant_id = p_tenant and s.kind = 'open'));
  else v_hidden := v_hidden || 'sales'::text; end if;
  if mcp.can(p_tenant, 'accounting.view') then
    v := v || jsonb_build_object('customers_owe_us', (select coalesce(jsonb_agg(to_jsonb(q)), '[]') from (
        select currency, count(*) as unpaid_invoices, sum(amount - coalesce(amount_paid, 0) - coalesce(amount_credited, 0)) as unpaid,
          count(*) filter (where due_date < current_date) as overdue_invoices,
          coalesce(sum(amount - coalesce(amount_paid, 0) - coalesce(amount_credited, 0)) filter (where due_date < current_date), 0) as overdue
        from accounting.invoices where tenant_id = p_tenant and status in ('sent', 'partial') group by currency order by currency) q),
      'we_owe_suppliers', (select coalesce(jsonb_agg(to_jsonb(q)), '[]') from (
        select currency, count(*) as unpaid_bills, sum(amount - coalesce(amount_paid, 0)) as unpaid,
          coalesce(sum(amount - coalesce(amount_paid, 0)) filter (where due_date < current_date), 0) as overdue
        from accounting.bills where tenant_id = p_tenant and status in ('open', 'partial') group by currency order by currency) q));
  else v_hidden := v_hidden || 'money'::text; end if;
  if mcp.can(p_tenant, 'chat.view') then
    v := v || jsonb_build_object('support', (select jsonb_build_object('open_tickets', count(*), 'urgent', count(*) filter (where priority = 'urgent'),
      'overdue', count(*) filter (where due_at < now())) from chat.tickets where tenant_id = p_tenant and status in ('new', 'in_progress', 'waiting')));
  else v_hidden := v_hidden || 'support'::text; end if;
  if mcp.can(p_tenant, 'projects.view') then
    v := v || jsonb_build_object('my_tasks', (select jsonb_build_object('open', count(*), 'overdue', count(*) filter (where due_date < current_date),
      'due_this_week', count(*) filter (where due_date between current_date and current_date + 7)) from projects.tasks
      where tenant_id = p_tenant and done_at is null and auth.uid() = any (assignees)));
  else v_hidden := v_hidden || 'projects'::text; end if;
  if mcp.can(p_tenant, 'inventory.view') then
    v := v || jsonb_build_object('stock', (select jsonb_build_object('items', count(*), 'low', count(*) filter (where quantity <= reorder_level))
      from inventory.items where tenant_id = p_tenant));
  else v_hidden := v_hidden || 'stock'::text; end if;
  return v || case when cardinality(v_hidden) > 0 then jsonb_build_object('no_access_to', to_jsonb(v_hidden)) else '{}'::jsonb end;
end $$;

create function mcp.statement(p_tenant uuid, p_customer uuid, p_from date) returns jsonb
language plpgsql stable set search_path = '' as $$
declare c jsonb := mcp.one(p_tenant, 'customers', p_customer); v_from date := coalesce(p_from, current_date - 365);
begin
  return jsonb_build_object('customer', c ->> 'name', 'from', v_from, 'balances', (select coalesce(jsonb_agg(to_jsonb(q)), '[]') from (
      select currency, sum(amount - coalesce(amount_paid, 0) - coalesce(amount_credited, 0)) as owed_now,
        coalesce(sum(amount - coalesce(amount_paid, 0) - coalesce(amount_credited, 0)) filter (where due_date < current_date), 0) as overdue
      from accounting.invoices where tenant_id = p_tenant and customer_id = p_customer and status in ('sent', 'partial') group by currency) q),
    'lines', (select coalesce(jsonb_agg(to_jsonb(q) order by q.date, q.kind), '[]') from (
      select * from (
        select i.invoice_date::date as date, 'invoice' as kind, i.invoice_number as reference, i.currency, i.amount from accounting.invoices i
          where i.tenant_id = p_tenant and i.customer_id = p_customer and i.status not in ('draft', 'void') and i.invoice_date >= v_from
        union all select p.payment_date::date, 'payment', coalesce(p.reference, i.invoice_number), i.currency, -p.amount from accounting.payments p join accounting.invoices i on i.id = p.invoice_id
          where p.tenant_id = p_tenant and i.customer_id = p_customer and p.voided_at is null and p.payment_date >= v_from
        union all select n.credit_date::date, 'credit note', n.credit_number, i.currency, -n.amount from accounting.credit_notes n join accounting.invoices i on i.id = n.invoice_id
          where n.tenant_id = p_tenant and i.customer_id = p_customer and n.voided_at is null and n.credit_date >= v_from) z
      order by date desc limit 300) q));
end $$;

create function mcp.choices(p_tenant uuid, p_kind text, p_project uuid) returns jsonb
language plpgsql stable set search_path = '' as $$
begin
  if p_kind = 'team' then return mcp.team(p_tenant); end if;
  if p_kind = 'deal_stages' then
    perform mcp.need(p_tenant, 'crm.view');
    return (select coalesce(jsonb_agg(jsonb_build_object('stage_id', s.id, 'name', s.name, 'pipeline', p.name, 'status', s.kind) order by p.is_default desc, p.name, s.position), '[]')
      from crm.stages s join crm.pipelines p on p.id = s.pipeline_id where s.tenant_id = p_tenant);
  end if;
  if p_kind = 'tax_rates' then
    perform mcp.need(p_tenant, 'accounting.view');
    return (select coalesce(jsonb_agg(jsonb_build_object('tax_rate_id', id, 'name', name, 'rate', rate) order by name), '[]') from accounting.tax_rates where tenant_id = p_tenant and is_active);
  end if;
  if p_project is null then raise exception 'project_id is needed for task_stages'; end if;
  return mcp.one(p_tenant, 'projects', p_project) #> '{details,stages}';
end $$;

-- What a change is about, in words, shown next to Approve. Also stops a change to something the person can't see.
create function mcp.target_of(p_tenant uuid, a jsonb) returns text
language plpgsql stable set search_path = '' as $$
declare r record; v jsonb; v_out text[] := '{}'; v_hidden text[] := mcp.hidden(p_tenant);
begin
  for r in select * from (values ('lead_id', 'leads', 'Lead'), ('contact_id', 'contacts', 'Contact'), ('company_id', 'companies', 'Company'), ('deal_id', 'deals', 'Deal'),
      ('activity_id', 'activities', 'Activity'), ('task_id', 'tasks', 'Task'), ('project_id', 'projects', 'Project'), ('ticket_id', 'tickets', 'Ticket'), ('customer_id', 'customers', 'Customer')) t(arg, kind, label) loop
    if a ? r.arg then
      v := mcp.one(p_tenant, r.kind, (a ->> r.arg)::uuid) - v_hidden;
      v_out := v_out || (r.label || ': ' || coalesce(case when r.kind = 'tickets' then '#' || (v ->> 'number') || coalesce(' ' || (v ->> 'subject'), '') end, v ->> 'name', v ->> 'title', v ->> 'subject', a ->> r.arg));
    end if;
  end loop;
  if a ? 'stage_id' then
    v_out := v_out || ('Stage: ' || coalesce((select name from crm.stages where id = (a ->> 'stage_id')::uuid and tenant_id = p_tenant),
      (select st.name from projects.stages st join projects.projects p on p.id = st.project_id where st.id = (a ->> 'stage_id')::uuid and p.tenant_id = p_tenant), a ->> 'stage_id'));
  end if;
  -- People by email, and by id when they are not on the team, so a wrong one is noticed
  for r in select w.id, m ->> 'email' as email from (
        select a ->> 'owner_id' as id union select a ->> 'assigned_to' union select jsonb_array_elements_text(a -> 'assignees') where a ? 'assignees') w
      left join jsonb_array_elements(mcp.team(p_tenant)) m on m ->> 'user_id' = w.id where w.id is not null loop
    v_out := v_out || ('Person: ' || case when 'email' = any (v_hidden) then r.id else coalesce(r.email, r.id) end);
  end loop;
  return nullif(array_to_string(v_out, ', '), '');
end $$;

create function mcp.run_tool(p_tenant uuid, p_tool text, a jsonb) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare v_id uuid; v jsonb; old jsonb; v_limit int; v_offset int;
begin
  if auth.uid() is null then raise exception 'Sign in first' using errcode = '42501'; end if;
  case p_tool
  when 'company_overview' then return mcp.overview(p_tenant);
  when 'search' then return jsonb_build_object('found', mcp.search(p_tenant, a ->> 'query'));
  when 'list_records' then
    v_limit := coalesce((a ->> 'limit')::int, 20); v_offset := coalesce((a ->> 'offset')::int, 0);
    v := mcp.list(p_tenant, a ->> 'type', null, a ->> 'query', a ->> 'status', (a ->> 'mine')::boolean, v_limit + 1, v_offset, false);
    return jsonb_build_object('type', a ->> 'type', 'records', case when jsonb_array_length(v) > v_limit then v - v_limit else v end,
      'has_more', jsonb_array_length(v) > v_limit, 'next_offset', case when jsonb_array_length(v) > v_limit then v_offset + v_limit end);
  when 'get_record' then return jsonb_build_object('type', a ->> 'type', 'record', mcp.one(p_tenant, a ->> 'type', (a ->> 'id')::uuid));
  when 'customer_statement' then return mcp.statement(p_tenant, (a ->> 'customer_id')::uuid, (a ->> 'from')::date);
  when 'list_choices' then return jsonb_build_object('kind', a ->> 'kind', 'choices', mcp.choices(p_tenant, a ->> 'kind', (a ->> 'project_id')::uuid));
  when 'check_request' then
    v := mcp.request_state(p_tenant, (a ->> 'request_id')::uuid);
    if v is null then raise exception 'Request not found'; end if;
    return v;

  when 'create_lead' then
    if not (a ? 'email' or a ? 'phone') then raise exception 'A lead needs an email or a phone number'; end if;
    insert into crm.leads (tenant_id, name, email, phone, company_name, job_title, source, notes)
      values (p_tenant, a ->> 'name', a ->> 'email', a ->> 'phone', a ->> 'company_name', a ->> 'job_title', coalesce(a ->> 'source', 'AI tool'), a ->> 'notes') returning id into v_id;
    return mcp.saved(p_tenant, 'leads', v_id);
  when 'update_lead' then
    v_id := (a ->> 'lead_id')::uuid;
    update crm.leads x set name = coalesce(a ->> 'name', x.name), email = coalesce(a ->> 'email', x.email), phone = coalesce(a ->> 'phone', x.phone),
      company_name = coalesce(a ->> 'company_name', x.company_name), job_title = coalesce(a ->> 'job_title', x.job_title), notes = coalesce(a ->> 'notes', x.notes),
      status = coalesce(a ->> 'status', x.status), disqualified_reason = coalesce(a ->> 'disqualified_reason', x.disqualified_reason), owner_id = coalesce((a ->> 'owner_id')::uuid, x.owner_id)
      where x.id = v_id and x.tenant_id = p_tenant;
    return mcp.saved(p_tenant, 'leads', v_id);
  when 'create_contact' then
    insert into crm.contacts (tenant_id, name, email, phone, job_title, company_id, notes, source, owner_id)
      values (p_tenant, a ->> 'name', a ->> 'email', a ->> 'phone', a ->> 'job_title', (a ->> 'company_id')::uuid, a ->> 'notes', 'AI tool', auth.uid()) returning id into v_id;
    return mcp.saved(p_tenant, 'contacts', v_id);
  when 'update_contact' then
    v_id := (a ->> 'contact_id')::uuid;
    update crm.contacts x set name = coalesce(a ->> 'name', x.name), email = coalesce(a ->> 'email', x.email), phone = coalesce(a ->> 'phone', x.phone),
      job_title = coalesce(a ->> 'job_title', x.job_title), company_id = coalesce((a ->> 'company_id')::uuid, x.company_id), notes = coalesce(a ->> 'notes', x.notes), updated_at = now()
      where x.id = v_id and x.tenant_id = p_tenant;
    return mcp.saved(p_tenant, 'contacts', v_id);
  when 'create_deal' then
    insert into crm.deals (tenant_id, title, value, contact_id, company_id, stage_id, expected_close)
      values (p_tenant, a ->> 'title', (a ->> 'value')::numeric, (a ->> 'contact_id')::uuid, (a ->> 'company_id')::uuid, (a ->> 'stage_id')::uuid, (a ->> 'expected_close')::date) returning id into v_id;
    return mcp.saved(p_tenant, 'deals', v_id);
  when 'update_deal' then
    v_id := (a ->> 'deal_id')::uuid;
    update crm.deals x set title = coalesce(a ->> 'title', x.title), value = coalesce((a ->> 'value')::numeric, x.value), stage_id = coalesce((a ->> 'stage_id')::uuid, x.stage_id),
      expected_close = coalesce((a ->> 'expected_close')::date, x.expected_close), lost_reason = coalesce(a ->> 'lost_reason', x.lost_reason), owner_id = coalesce((a ->> 'owner_id')::uuid, x.owner_id)
      where x.id = v_id and x.tenant_id = p_tenant;
    return mcp.saved(p_tenant, 'deals', v_id);
  when 'log_activity' then
    if a ->> 'kind' <> 'task' and not (a ? 'lead_id' or a ? 'contact_id' or a ? 'company_id' or a ? 'deal_id') then
      raise exception 'Say which lead, contact, company or deal this is about';
    end if;
    insert into crm.activities (tenant_id, kind, subject, body, due_on, lead_id, contact_id, company_id, deal_id)
      values (p_tenant, a ->> 'kind', a ->> 'subject', a ->> 'body', (a ->> 'due_on')::date, (a ->> 'lead_id')::uuid, (a ->> 'contact_id')::uuid, (a ->> 'company_id')::uuid, (a ->> 'deal_id')::uuid) returning id into v_id;
    return mcp.saved(p_tenant, 'activities', v_id);
  when 'complete_activity' then
    v_id := (a ->> 'activity_id')::uuid;
    update crm.activities x set done_at = coalesce(x.done_at, now()) where x.id = v_id and x.tenant_id = p_tenant;
    return mcp.saved(p_tenant, 'activities', v_id);
  when 'create_quote' then
    v_id := crm.save_quote(p_tenant, null, (a ->> 'deal_id')::uuid, (a ->> 'contact_id')::uuid, (a ->> 'company_id')::uuid, current_date,
      coalesce((a ->> 'valid_until')::date, current_date + 30), 30, a -> 'lines', a ->> 'notes');
    return mcp.saved(p_tenant, 'quotes', v_id);
  when 'create_project' then
    v := projects.save_project(p_tenant, null, a);
    return jsonb_build_object('saved', true, 'record', mcp.one(p_tenant, 'projects', coalesce(v ->> 'id', v #>> '{project,id}')::uuid));
  when 'create_task', 'update_task' then
    v := a - 'task_id' - 'checklist';
    if a ? 'checklist' then
      v := v || jsonb_build_object('checklist', (select coalesce(jsonb_agg(jsonb_build_object('text', x)), '[]') from jsonb_array_elements_text(a -> 'checklist') x));
    end if;
    if p_tool = 'update_task' then perform mcp.one(p_tenant, 'tasks', (a ->> 'task_id')::uuid); end if;
    v := projects.save_task(p_tenant, (a ->> 'task_id')::uuid, v);
    return mcp.saved(p_tenant, 'tasks', (v ->> 'id')::uuid);
  when 'comment_on_task' then
    perform mcp.one(p_tenant, 'tasks', (a ->> 'task_id')::uuid);
    return jsonb_build_object('saved', true, 'comment', projects.add_comment(p_tenant, (a ->> 'task_id')::uuid, a ->> 'body'));
  when 'create_ticket' then
    v := chat.save_ticket(p_tenant, null, a)::jsonb;
    return mcp.saved(p_tenant, 'tickets', (v ->> 'id')::uuid);
  when 'update_ticket' then
    v_id := (a ->> 'ticket_id')::uuid;
    old := mcp.one(p_tenant, 'tickets', v_id);
    -- save_ticket replaces every field, so what isn't changing is sent back as it was. Someone who left, or can now
    -- only view, can't stay on the ticket: save_ticket would refuse the whole change.
    if not exists (select 1 from jsonb_array_elements(mcp.team(p_tenant)) m where m ->> 'user_id' = old ->> 'assigned_to' and m ->> 'role' <> 'viewer') then
      old := old - 'assigned_to';
    end if;
    if a ?| array['subject', 'priority', 'assigned_to'] then
      perform chat.save_ticket(p_tenant, v_id, jsonb_build_object('subject', old ->> 'subject', 'description', old #>> '{details,description}', 'priority', old ->> 'priority',
        'assigned_to', old ->> 'assigned_to', 'contact_id', old ->> 'contact_id', 'customer_name', old ->> 'customer_name', 'customer_email', old ->> 'customer_email')
        || (a - 'ticket_id' - 'status'));
    end if;
    if a ? 'status' then perform chat.set_ticket_status(p_tenant, v_id, a ->> 'status'); end if;
    return mcp.saved(p_tenant, 'tickets', v_id);
  when 'add_ticket_note' then
    perform mcp.one(p_tenant, 'tickets', (a ->> 'ticket_id')::uuid);
    return jsonb_build_object('saved', true, 'note', chat.ticket_message(p_tenant, (a ->> 'ticket_id')::uuid, 'note', a ->> 'body', null)::jsonb -> 'message');
  else raise exception 'Unknown tool';
  end case;
end $$;

create function mcp.saved(p_tenant uuid, p_type text, p_id uuid) returns jsonb
language sql stable set search_path = '' as $$
  select jsonb_build_object('saved', true, 'record', mcp.one(p_tenant, p_type, p_id) - 'details')
$$;

-- target_of is called from postgres-owned code, so it gets a door that switches to "authenticated" like run_tool
create function mcp.describe(p_tenant uuid, a jsonb) returns text
language sql stable security definer set search_path = '' as $$ select mcp.target_of(p_tenant, a) $$;

-- ------------------------------------------------------------------------------------------------ dispatch (postgres)

create function mcp.allow(p_tenant uuid, t mcp.tools, a jsonb) returns void
language plpgsql stable security definer set search_path = '' as $$
declare v_ruled text;
begin
  -- Two-step sign-in, allowed addresses and working hours, also for the tools that have no permission of their own
  if access.policy_block(p_tenant) is not null then
    raise exception '%', access.deny_message(p_tenant, null) using errcode = '42501';
  end if;
  if not coalesce(integrations.sso_session_ok(), true) then raise exception 'Your company requires single sign-on. Connect this tool again after signing in with SSO.'; end if;
  if t.kind = 'write' and access.base_role(p_tenant, auth.uid()) = 'viewer' then raise exception 'Your role can only view this company'; end if;
  if t.gate is not null then perform mcp.need(p_tenant, t.gate); end if;
  -- A field this person may not see or may only read can't be changed for them either
  if t.kind = 'write' then
    select string_agg(k, ', ' order by k) into v_ruled from jsonb_object_keys(a) k where k = any (mcp.ruled(p_tenant, array['hide', 'mask', 'read']));
    if v_ruled is not null then raise exception 'Your access does not let you change: %', v_ruled; end if;
  end if;
end $$;

create function mcp.perform(p_tenant uuid, t mcp.tools, a jsonb) returns jsonb
language plpgsql security definer set search_path = '' as $$
begin
  perform mcp.allow(p_tenant, t, a);
  return mcp.redact(p_tenant, mcp.run_tool(p_tenant, t.name, a));
end $$;

-- Messages written for people come through. Anything else is logged and becomes one plain line.
create function mcp.say(p_state text, p_message text) returns text
language plpgsql set search_path = '' as $$
begin
  if p_state = 'P0001' or (p_state = '42501' and p_message !~ '(row-level security|permission denied)') then return left(p_message, 500); end if;
  if p_state = '42501' then return 'You do not have access to do that'; end if;
  if p_state = '23505' then return 'That is already used'; end if;
  if p_state = '57014' then return 'That took too long. Narrow it down and try again.'; end if;
  raise warning 'mcp tool failed: % %', p_state, p_message;
  return 'That did not work. Please try again.';
end $$;

create function public.mcp_session(p_token text) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare c mcp.connections := mcp.resolve(p_token); s mcp.settings;
begin
  if c.id is null then return null; end if;
  s := mcp.settings_of(c.tenant_id);
  return jsonb_build_object('company', (select name from public.tenants where id = c.tenant_id), 'scope', c.scope, 'write_mode', s.write_mode,
    'tools', (select jsonb_agg(jsonb_build_object('name', t.name, 'title', t.title, 'description', t.description, 'kind', t.kind, 'input', t.input) order by t.position)
      from mcp.tools t where t.name <> all (s.disabled_tools) and (t.kind = 'read' or (c.scope = 'write' and s.write_mode <> 'off'))));
end $$;

-- The API starts the call with this time limit (the public role's own is 3 seconds)
create function public.mcp_call(p_token text, p_tool text, p_args jsonb) returns jsonb
language plpgsql security definer set search_path = '' set statement_timeout = '15s' as $$
declare c mcp.connections := mcp.resolve(p_token); s mcp.settings; t mcp.tools; a jsonb; v jsonb; v_req uuid; v_target text; v_from timestamptz := clock_timestamp();
begin
  if c.id is null then return null; end if;
  s := mcp.settings_of(c.tenant_id);
  select * into t from mcp.tools where name = p_tool;
  if t.name is null or t.name = any (s.disabled_tools) or (t.kind = 'write' and s.write_mode = 'off') then
    return jsonb_build_object('error', 'This tool is not available in this company');
  end if;
  if t.kind = 'write' and c.scope <> 'write' then return jsonb_build_object('error', 'This connection can only read. Connect again and allow changes.'); end if;
  -- From here on this is the person the connection belongs to
  perform set_config('request.jwt.claims', c.claims::text, true), set_config('request.jwt.claim.sub', c.user_id::text, true), set_config('request.jwt.claim.role', 'authenticated', true);
  begin
    a := mcp.clean_args(t.input, p_args);
    if t.kind = 'read' or s.write_mode = 'direct' then
      if t.kind = 'write' then v_target := mcp.describe(c.tenant_id, a); end if;
      v := jsonb_build_object('result', mcp.perform(c.tenant_id, t, a));
      if t.kind = 'write' then
        insert into mcp.requests (tenant_id, user_id, connection_id, tool, args, target, status, result, decided_at)
          values (c.tenant_id, c.user_id, c.id, t.name, a, v_target, 'done', v -> 'result', now());
      end if;
    else
      perform mcp.allow(c.tenant_id, t, a);
      if (select count(*) from mcp.requests where user_id = c.user_id and tenant_id = c.tenant_id and status = 'pending' and expires_at > now()) >= 50 then
        raise exception '50 changes are already waiting for approval. Decide on some in ErpJoy first.';
      end if;
      insert into mcp.requests (tenant_id, user_id, connection_id, tool, args, target)
        values (c.tenant_id, c.user_id, c.id, t.name, a, mcp.describe(c.tenant_id, a)) returning id into v_req;
      insert into crm.notifications (tenant_id, user_id, category, title, body, link, dedupe_key)
        values (c.tenant_id, c.user_id, 'approvals', left(c.name || ' wants to: ' || t.title, 200), 'Approve or reject it in AI connections', '/dashboard/integrations/mcp', 'mcp-requests:' || c.id || ':' || to_char(now(), 'YYYYMMDDHH24'))
        on conflict (tenant_id, user_id, dedupe_key) where dedupe_key is not null do nothing;
      v := jsonb_build_object('waiting', v_req);
    end if;
  exception when query_canceled or others then   -- others alone leaves out a timeout
    v := jsonb_build_object('error', mcp.say(sqlstate, sqlerrm));
  end;
  insert into mcp.calls (tenant_id, connection_id, user_id, tool, outcome, ms) values (c.tenant_id, c.id, c.user_id, t.name,
    case when v ? 'error' then 'error' when v ? 'waiting' then 'waiting' else 'ok' end, (extract(epoch from clock_timestamp() - v_from) * 1000)::int);
  return v;
end $$;

-- Approve or reject, by the person the connection belongs to, under their own sign-in
create function public.mcp_decide(p_tenant uuid, p_request uuid, p_approve boolean) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare r mcp.requests; t mcp.tools; s mcp.settings := mcp.settings_of(p_tenant); v_why text; v jsonb;
begin
  select * into r from mcp.requests where id = p_request and tenant_id = p_tenant and user_id = auth.uid() for update;
  if not found then raise exception 'Request not found'; end if;
  if r.status <> 'pending' then raise exception 'This was already decided'; end if;
  if r.expires_at < now() then raise exception 'This request is more than 7 days old. Ask the AI tool to send it again.'; end if;
  if not coalesce(p_approve, false) then
    update mcp.requests set status = 'rejected', decided_at = now() where id = r.id;
    return jsonb_build_object('status', 'rejected');
  end if;
  v_why := mcp.blocked(p_tenant, auth.uid());
  if v_why is not null then raise exception '%', v_why; end if;
  if exists (select 1 from mcp.connections where id = r.connection_id and (revoked_at is not null or expires_at < now())) then
    raise exception 'This AI tool has been disconnected, so its changes can only be rejected';
  end if;
  select * into t from mcp.tools where name = r.tool;
  if t.name is null or t.name = any (s.disabled_tools) or s.write_mode = 'off' then raise exception 'This tool has been switched off'; end if;
  begin
    v := mcp.perform(p_tenant, t, mcp.clean_args(t.input, r.args));
    update mcp.requests set status = 'done', result = v, decided_at = now() where id = r.id;
    return jsonb_build_object('status', 'done', 'result', v);
  exception when query_canceled or others then
    v_why := mcp.say(sqlstate, sqlerrm);
  end;
  update mcp.requests set status = 'failed', error = v_why, decided_at = now() where id = r.id;
  return jsonb_build_object('status', 'failed', 'error', v_why);
end $$;

-- ------------------------------------------------------------------------------------------------ owners and grants

grant create on schema mcp to authenticated;
alter function mcp.run_tool(uuid, text, jsonb) owner to authenticated;
alter function mcp.describe(uuid, jsonb) owner to authenticated;
revoke create on schema mcp from authenticated;

revoke all on all functions in schema mcp from public, anon, authenticated;
grant execute on function mcp.can(uuid, text), mcp.hidden(uuid), mcp.need(uuid, text), mcp.team(uuid), mcp.request_state(uuid, uuid), mcp.type_def(text), mcp.activities_of(uuid, text, uuid),
  mcp.list(uuid, text, uuid, text, text, boolean, int, int, boolean), mcp.one(uuid, text, uuid), mcp.search(uuid, text), mcp.overview(uuid), mcp.statement(uuid, uuid, date),
  mcp.choices(uuid, text, uuid), mcp.target_of(uuid, jsonb), mcp.saved(uuid, text, uuid), mcp.run_tool(uuid, text, jsonb), mcp.describe(uuid, jsonb) to authenticated;
grant execute on function mcp.run_tool(uuid, text, jsonb), mcp.describe(uuid, jsonb) to postgres;

revoke all on function public.mcp_session(text), public.mcp_call(text, text, jsonb) from public, authenticated;
grant execute on function public.mcp_session(text), public.mcp_call(text, text, jsonb) to anon;
revoke all on function public.mcp_decide(uuid, uuid, boolean) from public, anon;
grant execute on function public.mcp_decide(uuid, uuid, boolean) to authenticated;
