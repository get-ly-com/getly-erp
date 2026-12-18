-- 8476: Live ERP data inside knowledge base pages (customer, supplier, invoices, stock, project, KPI, chart, people).
-- A page stores only the kind of embed and a record id or filter (data attributes), never the figures.
-- Figures are read when the page is opened, with the VIEWER's own rights:
--   * the viewer must be a member of the company
--   * access.gate(<module>.view) must not deny (Access Brain rules, plan limits, IP/SSO, country, freeze)
--   * the viewer's base role must give <module>.view (access.base_grants) or an extra rule must allow it
--   * money (balances, amounts, KPIs, charts) also needs owner, admin or accountant, or an explicit
--     accounting.view allow rule (same idea as planning.can_see_money)
--   * people (HR) needs owner or admin, or an explicit hr.view allow rule; only non-sensitive fields
--     (name, job title, department, work location) are ever returned
-- No access gives {"denied": true} and the screen shows "You don't have access to this".
-- At most 30 embeds are read per call. Read-only, additive: new functions only.
-- Undo: supabase/rollback/8476_kb_embeds_down.sql

-- ---------- internal helpers (not callable by users) ----------

create or replace function docs.kb_embed_uuid(p text)
returns uuid language sql immutable set search_path to '' as $$
  select case when p ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' then p::uuid end;
$$;

-- May the caller view this module? p_level: 'view' (base role grants), 'money', 'people'
create or replace function docs.kb_embed_can(p_tenant uuid, p_module text, p_level text default 'view')
returns boolean language plpgsql stable security definer set search_path to '' as $$
declare
  v_role text := access.base_role(p_tenant, auth.uid());
  v_key text := p_module || '.view';
  v_gate text;
begin
  if auth.uid() is null or v_role is null then return false; end if;
  v_gate := access.gate(p_tenant, v_key);
  if v_gate = 'deny' then return false; end if;
  if v_gate = 'allow' then return true; end if;
  if p_level = 'people' then return v_role in ('owner', 'admin'); end if;
  if p_level = 'money' and v_role not in ('owner', 'admin', 'accountant') then return false; end if;
  return exists (select 1 from access.base_grants(v_role) b where b.effect = 'allow' and access.matches(b.perm_key, v_key))
     and not exists (select 1 from access.base_grants(v_role) b where b.effect = 'deny' and access.matches(b.perm_key, v_key));
end $$;

create or replace function docs.kb_embed_denied()
returns jsonb language sql immutable set search_path to '' as $$ select jsonb_build_object('denied', true); $$;

-- Customer or supplier card
create or replace function docs.kb_embed_party(p_tenant uuid, p_kind text, p_id uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare v jsonb; v_money boolean := docs.kb_embed_can(p_tenant, 'accounting', 'money');
begin
  if not docs.kb_embed_can(p_tenant, 'accounting') then return docs.kb_embed_denied(); end if;
  if p_kind = 'customer' then
    select jsonb_build_object('name', c.name, 'email', c.email, 'phone', c.phone, 'active', c.is_active,
      'open_invoices', (select count(*) from accounting.invoices i where i.tenant_id = p_tenant and i.customer_id = c.id and i.status in ('sent', 'partial')),
      'owed', case when v_money then (select coalesce(sum(i.amount - coalesce(i.amount_paid, 0) - coalesce(i.amount_credited, 0)), 0)
                from accounting.invoices i where i.tenant_id = p_tenant and i.customer_id = c.id and i.status in ('sent', 'partial')) end,
      'last_invoice', (select max(coalesce(i.invoice_date, i.created_at::date)) from accounting.invoices i
                where i.tenant_id = p_tenant and i.customer_id = c.id and i.status <> 'void'),
      'money', v_money)
      into v from accounting.customers c where c.id = p_id and c.tenant_id = p_tenant;
  else
    select jsonb_build_object('name', s.name, 'email', s.email, 'phone', s.phone, 'active', s.is_active,
      'open_bills', (select count(*) from accounting.bills b where b.tenant_id = p_tenant and b.vendor_id = s.id and b.status not in ('paid', 'void', 'draft')),
      'owed', case when v_money then (select coalesce(sum(b.amount - coalesce(b.amount_paid, 0)), 0)
                from accounting.bills b where b.tenant_id = p_tenant and b.vendor_id = s.id and b.status in ('open', 'partial')) end,
      'last_bill', (select max(b.bill_date) from accounting.bills b where b.tenant_id = p_tenant and b.vendor_id = s.id and b.status <> 'void'),
      'items_supplied', (select count(*) from inventory.items it where it.tenant_id = p_tenant and it.vendor_id = s.id),
      'money', v_money)
      into v from accounting.vendors s where s.id = p_id and s.tenant_id = p_tenant;
  end if;
  return coalesce(v, jsonb_build_object('missing', true));
end $$;

-- Invoice list. opts: customer (uuid), status (unpaid | overdue | all), limit (1-20)
create or replace function docs.kb_embed_invoices(p_tenant uuid, p_opts jsonb)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare
  v_customer uuid := docs.kb_embed_uuid(p_opts ->> 'customer');
  v_status text := coalesce(nullif(p_opts ->> 'status', ''), 'unpaid');
  v_limit int := least(greatest(coalesce((case when p_opts ->> 'limit' ~ '^\d{1,3}$' then (p_opts ->> 'limit')::int end), 10), 1), 20);
  v_money boolean := docs.kb_embed_can(p_tenant, 'accounting', 'money');
  v jsonb;
begin
  if not docs.kb_embed_can(p_tenant, 'accounting') then return docs.kb_embed_denied(); end if;
  select coalesce(jsonb_agg(r order by r.due nulls last), '[]'::jsonb) into v from (
    select i.id, i.invoice_number as number, coalesce(c.name, i.customer_name) as customer, i.status,
      i.due_date as due, i.currency,
      case when v_money then i.amount - coalesce(i.amount_paid, 0) - coalesce(i.amount_credited, 0) end as balance,
      (i.due_date < current_date and i.status in ('sent', 'partial')) as overdue
    from accounting.invoices i left join accounting.customers c on c.id = i.customer_id and c.tenant_id = p_tenant
    where i.tenant_id = p_tenant
      and (v_customer is null or i.customer_id = v_customer)
      and case v_status when 'all' then i.status <> 'void'
                        when 'overdue' then i.status in ('sent', 'partial') and i.due_date < current_date
                        else i.status in ('sent', 'partial') end
    order by i.due_date nulls last limit v_limit) r;
  return jsonb_build_object('rows', v, 'status', v_status, 'money', v_money,
    'customer', (select name from accounting.customers where id = v_customer and tenant_id = p_tenant));
end $$;

-- Stock for one item: on hand, committed (active reserves), available, per location
create or replace function docs.kb_embed_stock(p_tenant uuid, p_id uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare v jsonb; v_committed numeric;
begin
  if not docs.kb_embed_can(p_tenant, 'inventory') then return docs.kb_embed_denied(); end if;
  select coalesce(sum(r.qty), 0) into v_committed from inventory.stock_reserves r
    where r.tenant_id = p_tenant and r.item_id = p_id and r.status = 'active';
  select jsonb_build_object('name', it.name, 'sku', it.sku, 'unit', it.unit, 'on_hand', it.quantity,
      'committed', v_committed, 'available', coalesce(it.quantity, 0) - v_committed, 'reorder_level', it.reorder_level,
      'locations', (select coalesce(jsonb_agg(jsonb_build_object('name', l.name, 'qty', s.quantity) order by l.is_main desc, l.name), '[]'::jsonb)
        from inventory.stock_levels s join inventory.locations l on l.id = s.location_id and l.tenant_id = p_tenant
        where s.tenant_id = p_tenant and s.item_id = it.id))
    into v from inventory.items it where it.id = p_id and it.tenant_id = p_tenant;
  return coalesce(v, jsonb_build_object('missing', true));
end $$;

-- Project status: progress by tasks done, overdue tasks, next open tasks
create or replace function docs.kb_embed_project(p_tenant uuid, p_id uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare v jsonb;
begin
  if not docs.kb_embed_can(p_tenant, 'projects') then return docs.kb_embed_denied(); end if;
  select jsonb_build_object('name', p.name, 'number', p.number, 'status', p.status, 'end_date', p.end_date,
      'total', (select count(*) from projects.tasks t where t.tenant_id = p_tenant and t.project_id = p.id),
      'done', (select count(*) from projects.tasks t where t.tenant_id = p_tenant and t.project_id = p.id and t.done_at is not null),
      'overdue', (select count(*) from projects.tasks t where t.tenant_id = p_tenant and t.project_id = p.id and t.done_at is null and t.due_date < current_date),
      'open', (select coalesce(jsonb_agg(x), '[]'::jsonb) from (
          select t.title, t.due_date as due, (t.due_date < current_date) as overdue from projects.tasks t
          where t.tenant_id = p_tenant and t.project_id = p.id and t.done_at is null
          order by t.due_date nulls last, t.position limit 5) x))
    into v from projects.projects p where p.id = p_id and p.tenant_id = p_tenant;
  return coalesce(v, jsonb_build_object('missing', true));
end $$;

-- Sales (invoiced, not draft or void) for one month, in base currency
create or replace function docs.kb_embed_sales(p_tenant uuid, p_month date)
returns numeric language sql stable security definer set search_path to '' as $$
  select coalesce(sum(coalesce(i.base_amount, i.amount)), 0) from accounting.invoices i
  where i.tenant_id = p_tenant and i.status not in ('draft', 'void')
    and coalesce(i.invoice_date, i.created_at::date) >= p_month
    and coalesce(i.invoice_date, i.created_at::date) < (p_month + interval '1 month')::date;
$$;

create or replace function docs.kb_embed_cash(p_tenant uuid, p_before date)
returns numeric language sql stable security definer set search_path to '' as $$
  select coalesce(sum(l.debit - l.credit), 0) from accounting.journal_lines l
  join accounting.accounts a on a.id = l.account_id and a.tenant_id = p_tenant and a.is_cash
  join accounting.journal_entries e on e.id = l.entry_id and e.tenant_id = p_tenant
  where l.tenant_id = p_tenant and (p_before is null or e.entry_date < p_before);
$$;

create or replace function docs.kb_embed_overdue(p_tenant uuid, p_on date)
returns numeric language sql stable security definer set search_path to '' as $$
  select coalesce(sum(i.amount - coalesce(i.amount_paid, 0) - coalesce(i.amount_credited, 0)), 0) from accounting.invoices i
  where i.tenant_id = p_tenant and i.status in ('sent', 'partial') and i.due_date < p_on;
$$;

-- KPI number with last period. opts.metric: sales_month | cash | overdue
create or replace function docs.kb_embed_kpi(p_tenant uuid, p_opts jsonb)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare
  v_metric text := coalesce(p_opts ->> 'metric', 'sales_month');
  v_month date := date_trunc('month', current_date)::date;
begin
  if not docs.kb_embed_can(p_tenant, 'accounting', 'money') then return docs.kb_embed_denied(); end if;
  if v_metric = 'cash' then
    return jsonb_build_object('metric', v_metric, 'label', 'Cash in bank', 'value', docs.kb_embed_cash(p_tenant, null),
      'previous', docs.kb_embed_cash(p_tenant, v_month), 'previous_label', 'at the start of this month');
  elsif v_metric = 'overdue' then
    return jsonb_build_object('metric', v_metric, 'label', 'Overdue from customers', 'value', docs.kb_embed_overdue(p_tenant, current_date),
      'previous', null, 'previous_label', null, 'lower_is_better', true);
  end if;
  return jsonb_build_object('metric', 'sales_month', 'label', 'Sales this month', 'value', docs.kb_embed_sales(p_tenant, v_month),
    'previous', docs.kb_embed_sales(p_tenant, (v_month - interval '1 month')::date), 'previous_label', 'last month');
end $$;

-- Small chart: sales by month for the last 12 months
create or replace function docs.kb_embed_chart(p_tenant uuid, p_opts jsonb)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare v jsonb; v_start date := (date_trunc('month', current_date) - interval '11 months')::date;
begin
  if not docs.kb_embed_can(p_tenant, 'accounting', 'money') then return docs.kb_embed_denied(); end if;
  select jsonb_agg(jsonb_build_object('month', to_char(m, 'Mon YY'), 'value', coalesce(s.total, 0)) order by m) into v
  from generate_series(v_start, date_trunc('month', current_date)::date, interval '1 month') m
  left join (
    select date_trunc('month', coalesce(i.invoice_date, i.created_at::date)) mo, sum(coalesce(i.base_amount, i.amount)) total
    from accounting.invoices i
    where i.tenant_id = p_tenant and i.status not in ('draft', 'void') and coalesce(i.invoice_date, i.created_at::date) >= v_start
    group by 1) s on s.mo = m;
  return jsonb_build_object('label', 'Sales by month', 'points', coalesce(v, '[]'::jsonb));
end $$;

-- One employee, or a team (all current staff, or one department). Non-sensitive fields only.
create or replace function docs.kb_embed_people(p_tenant uuid, p_kind text, p_id uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare v jsonb;
begin
  if not docs.kb_embed_can(p_tenant, 'hr', 'people') then return docs.kb_embed_denied(); end if;
  if p_kind = 'employee' then
    select jsonb_build_object('name', btrim(coalesce(e.first_name, '') || ' ' || coalesce(e.last_name, '')), 'job_title', e.job_title,
        'department', dp.name, 'work_location', e.work_location, 'left', (e.end_date is not null and e.end_date < current_date))
      into v from hr.employees e left join hr.departments dp on dp.id = e.department_id and dp.tenant_id = p_tenant
      where e.id = p_id and e.tenant_id = p_tenant;
    return coalesce(v, jsonb_build_object('missing', true));
  end if;
  select coalesce(jsonb_agg(x), '[]'::jsonb) into v from (
    select e.id, btrim(coalesce(e.first_name, '') || ' ' || coalesce(e.last_name, '')) as name, e.job_title
    from hr.employees e where e.tenant_id = p_tenant and (p_id is null or e.department_id = p_id)
      and (e.end_date is null or e.end_date >= current_date)
    order by e.first_name, e.last_name limit 30) x;
  return jsonb_build_object('department', (select name from hr.departments where id = p_id and tenant_id = p_tenant), 'rows', v);
end $$;

-- One embed; a fault in one never stops the others
create or replace function docs.kb_embed_one(p_tenant uuid, p_type text, p_id text, p_opts jsonb)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare v_id uuid := docs.kb_embed_uuid(p_id); v_opts jsonb := case when jsonb_typeof(p_opts) = 'object' then p_opts else '{}'::jsonb end;
begin
  return case
    when p_type in ('customer', 'supplier') and v_id is not null then docs.kb_embed_party(p_tenant, p_type, v_id)
    when p_type = 'invoices' then docs.kb_embed_invoices(p_tenant, v_opts)
    when p_type = 'stock' and v_id is not null then docs.kb_embed_stock(p_tenant, v_id)
    when p_type = 'project' and v_id is not null then docs.kb_embed_project(p_tenant, v_id)
    when p_type = 'kpi' then docs.kb_embed_kpi(p_tenant, v_opts)
    when p_type = 'chart' then docs.kb_embed_chart(p_tenant, v_opts)
    when p_type = 'employee' and v_id is not null then docs.kb_embed_people(p_tenant, 'employee', v_id)
    when p_type = 'team' then docs.kb_embed_people(p_tenant, 'team', v_id)
    else jsonb_build_object('error', 'Unknown or broken embed') end;
exception when others then
  return jsonb_build_object('error', 'Could not load this');
end $$;

-- ---------- callable functions ----------

-- Read up to 30 embeds for the caller. p_embeds: [{type, id, opts}]. Returns results in the same order.
create or replace function docs.kb_embeds_resolve(p_tenant uuid, p_embeds jsonb)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare e jsonb; v_out jsonb := '[]'::jsonb;
begin
  perform docs.require_member(p_tenant);
  if jsonb_typeof(p_embeds) is distinct from 'array' then raise exception 'Embeds must be a list'; end if;
  for e in select value from jsonb_array_elements(p_embeds) with ordinality t(value, n) order by n limit 30 loop
    v_out := v_out || jsonb_build_array(docs.kb_embed_one(p_tenant, left(e ->> 'type', 20), left(e ->> 'id', 40), e -> 'opts'));
  end loop;
  return v_out;
end $$;

-- Search records for the picker: customer, supplier, item, project, employee, department
create or replace function docs.kb_embed_search(p_tenant uuid, p_type text, p_q text)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare v_q text := '%' || replace(replace(replace(left(coalesce(btrim(p_q), ''), 80), '\', '\\'), '%', '\%'), '_', '\_') || '%'; v jsonb;
begin
  perform docs.require_member(p_tenant);
  if not (case p_type when 'customer' then docs.kb_embed_can(p_tenant, 'accounting') when 'supplier' then docs.kb_embed_can(p_tenant, 'accounting')
      when 'item' then docs.kb_embed_can(p_tenant, 'inventory') when 'project' then docs.kb_embed_can(p_tenant, 'projects')
      when 'employee' then docs.kb_embed_can(p_tenant, 'hr', 'people') when 'department' then docs.kb_embed_can(p_tenant, 'hr', 'people')
      else false end) then
    raise exception 'You don''t have access to this';
  end if;
  select coalesce(jsonb_agg(x), '[]'::jsonb) into v from (
    select id, name as label, coalesce(email, '') as sub from accounting.customers
      where p_type = 'customer' and tenant_id = p_tenant and name ilike v_q
    union all select id, name, coalesce(email, '') from accounting.vendors
      where p_type = 'supplier' and tenant_id = p_tenant and name ilike v_q
    union all select id, name, coalesce(sku, '') from inventory.items
      where p_type = 'item' and tenant_id = p_tenant and (name ilike v_q or sku ilike v_q)
    union all select id, name, coalesce(number, '') from projects.projects
      where p_type = 'project' and tenant_id = p_tenant and (name ilike v_q or number ilike v_q)
    union all select id, btrim(coalesce(first_name, '') || ' ' || coalesce(last_name, '')), coalesce(job_title, '') from hr.employees
      where p_type = 'employee' and tenant_id = p_tenant and (first_name || ' ' || coalesce(last_name, '')) ilike v_q
    union all select id, name, '' from hr.departments
      where p_type = 'department' and tenant_id = p_tenant and name ilike v_q
    order by 2 limit 15) x;
  return v;
end $$;

revoke all on function docs.kb_embed_uuid(text), docs.kb_embed_can(uuid, text, text), docs.kb_embed_denied(),
  docs.kb_embed_party(uuid, text, uuid), docs.kb_embed_invoices(uuid, jsonb), docs.kb_embed_stock(uuid, uuid),
  docs.kb_embed_project(uuid, uuid), docs.kb_embed_sales(uuid, date), docs.kb_embed_cash(uuid, date), docs.kb_embed_overdue(uuid, date),
  docs.kb_embed_kpi(uuid, jsonb), docs.kb_embed_chart(uuid, jsonb), docs.kb_embed_people(uuid, text, uuid),
  docs.kb_embed_one(uuid, text, text, jsonb)
  from public, anon, authenticated;
revoke all on function docs.kb_embeds_resolve(uuid, jsonb), docs.kb_embed_search(uuid, text, text) from public, anon;
grant execute on function docs.kb_embeds_resolve(uuid, jsonb), docs.kb_embed_search(uuid, text, text) to authenticated;

notify pgrst, 'reload schema';
