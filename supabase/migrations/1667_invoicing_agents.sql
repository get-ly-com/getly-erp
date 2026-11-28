-- 1667: three Brain agents for sales invoicing and receivables. Rules only, no AI.
--
--   uninvoiced_delivery  delivery notes marked delivered with no live invoice (revenue.deliveries), and completed field
--                        jobs with no invoice (field.jobs). Sales orders without delivery notes are left to the existing
--                        'credit' agent, which already invoices open orders that pass the credit check.
--                        Each item shows lines, tax from the company's own tax rates (same rounding as the invoice
--                        trigger), customer terms (order due days; field jobs 14 days, as field.draft_invoice does), and
--                        flags missing fields (customer tax number or address, lines with no tax rate while the company
--                        has tax rates, setup items still open in accounting.setup_check) instead of guessing them.
--                        Approving drafts the invoices through the existing paths: revenue.invoice_delivery and
--                        field.create_invoice. Both create DRAFT invoices (numbered by the invoice trigger); posting
--                        and sending stay a person's step. Owner-only (sensitivity 'owner').
--   quote_to_proforma    accepted quotes with no live invoice, no open proforma and no sales order. Approving creates
--                        a draft proforma with accounting.create_proforma_from_quote. Re-checked at approval, so a
--                        second approval creates nothing.
--   dispute_resolver     open or investigating invoice disputes raised more than 7 days ago with no credit note.
--                        Proposes a credit note for the disputed amount (capped at the invoice balance) with the
--                        dispute reason, and flags e-invoiced invoices (the credit note must also be reported to the
--                        tax authority). Get-ly has no draft credit note: accounting.create_credit_note and
--                        accounting.dispute_resolve_credit issue and post it at once. So approving does NOT create the
--                        credit note; it adds one to-do per dispute with the prepared credit (amount, reason) and a link
--                        to the dispute, where a person issues it with "Resolve with credit". Never posts or refunds.
--                        Owner-only (sensitivity 'owner').
--
-- Each agent is a row in planning.agent_registry (scan_<key> finds work, approve_<key> runs after
-- planning.decide_agent has marked the proposal approved; 1655). Money sits under "amount"/"total" keys (1648).
-- Additive only. Undo: supabase/rollback/1667_invoicing_agents_down.sql

-- shared: load a proposal for an approve_ function; only after decide_agent marked it approved
create or replace function planning.invoicing_proposal(p_tenant uuid, p_proposal uuid, p_agent text, p_owner_only boolean)
returns planning.agent_proposals
language plpgsql
stable
set search_path to ''
as $function$
declare
  p planning.agent_proposals;
  v_role text;
begin
  if auth.uid() is null then raise exception 'Sign in first' using errcode = '42501'; end if;
  v_role := accounting.require_manager(p_tenant);
  if p_owner_only and v_role <> 'owner' then
    raise exception 'Only an owner can approve what this agent prepared' using errcode = '42501';
  end if;
  select * into p from planning.agent_proposals x where x.id = p_proposal and x.tenant_id = p_tenant and x.agent = p_agent;
  if not found then raise exception 'Proposal not found'; end if;
  if p.status <> 'approved' then raise exception 'Approve this from the agent''s proposal first'; end if;
  return p;
end;
$function$;

revoke all on function planning.invoicing_proposal(uuid, uuid, text, boolean) from public, anon, authenticated;

-- ---------------------------------------------------------------------------------------------------------------
-- uninvoiced_delivery
-- ---------------------------------------------------------------------------------------------------------------
create or replace function planning.uninvoiced_candidates(p_tenant uuid)
returns jsonb
language plpgsql
stable
set search_path to ''
as $function$
declare
  v_has_rates boolean := exists (select 1 from accounting.tax_rates t where t.tenant_id = p_tenant and t.is_active and t.rate > 0);
  v_home text := accounting.base_currency(p_tenant);
  v_items jsonb;
begin
  with dn as (
    select d.id, d.number, d.delivered_on, o.id as order_id, o.number as order_number, o.customer_id,
      coalesce(o.due_days, 30) as due_days, upper(coalesce(nullif(o.currency, ''), v_home)) as currency,
      c.name as customer, c.tax_number, c.address
    from revenue.deliveries d
    join revenue.orders o on o.id = d.order_id and o.tenant_id = p_tenant
    left join accounting.customers c on c.id = o.customer_id
    where d.tenant_id = p_tenant and d.status = 'delivered'
      and (d.invoice_id is null or exists (select 1 from accounting.invoices i where i.id = d.invoice_id and i.status = 'void'))
  ), dl as (
    select dn.id, l.description, l.quantity, l.unit_price, l.tax_rate_id, t.name as tax_name, coalesce(t.rate, 0) as rate,
      round(l.quantity * l.unit_price, 2) as base
    from dn join revenue.delivery_lines l on l.delivery_id = dn.id
    left join accounting.tax_rates t on t.id = l.tax_rate_id and t.tenant_id = p_tenant
  ), dn_items as (
    select jsonb_build_object(
      'key', 'dn:' || dn.id, 'kind', 'delivery', 'delivery_id', dn.id, 'order_id', dn.order_id,
      'ref', revenue.dn_ref(dn.number), 'order', 'SO-' || lpad(dn.order_number::text, 4, '0'),
      'customer_id', dn.customer_id, 'customer', dn.customer, 'currency', dn.currency,
      'delivered_on', dn.delivered_on, 'due_days', dn.due_days,
      'lines', coalesce((select jsonb_agg(jsonb_build_object('description', dl.description, 'quantity', dl.quantity,
          'unit_price', dl.unit_price, 'tax_rate_id', dl.tax_rate_id, 'tax', dl.tax_name, 'rate', dl.rate,
          'net', dl.base, 'tax_amount', round(dl.base * dl.rate / 100, 2))) from dl where dl.id = dn.id), '[]'::jsonb),
      'subtotal', coalesce((select sum(dl.base) from dl where dl.id = dn.id), 0),
      'tax_amount', coalesce((select sum(round(dl.base * dl.rate / 100, 2)) from dl where dl.id = dn.id), 0),
      'amount', coalesce((select sum(dl.base + round(dl.base * dl.rate / 100, 2)) from dl where dl.id = dn.id), 0),
      'missing', to_jsonb(array_remove(array[
        case when nullif(btrim(coalesce(dn.tax_number, '')), '') is null then 'Customer tax number' end,
        case when nullif(btrim(coalesce(dn.address, '')), '') is null then 'Customer address' end,
        case when v_has_rates and exists (select 1 from dl where dl.id = dn.id and dl.tax_rate_id is null)
             then 'Tax rate on some lines' end,
        case when not exists (select 1 from dl where dl.id = dn.id) then 'Delivery lines' end], null)),
      'title', 'Invoice ' || revenue.dn_ref(dn.number) || coalesce(' for ' || dn.customer, ''),
      'why', 'Delivered' || coalesce(' on ' || to_char(dn.delivered_on, 'FMDD Mon'), '') || ' for order SO-'
        || lpad(dn.order_number::text, 4, '0') || ' and not invoiced. Terms: ' || dn.due_days || ' days.',
      'link', '/dashboard/revenue/fulfilment') as j
    from dn
  ), jb as (
    select j.id, j.number, j.title, j.completed_at, j.customer_name, j.customer_id,
      c.tax_number, coalesce(c.address, j.site_address) as address,
      coalesce(jt.labour_rate, s.labour_rate, 0) as rate, coalesce(j.labour_minutes, 0) as minutes
    from field.jobs j
    left join field.job_types jt on jt.id = j.job_type_id
    left join field.settings s on s.tenant_id = j.tenant_id
    left join accounting.customers c on c.id = j.customer_id
    where j.tenant_id = p_tenant and j.status = 'completed' and j.invoice_id is null
  ), jl as (
    select jb.id, 'Labour' as description, round(jb.minutes / 60.0, 2) as quantity, jb.rate as unit_price
      from jb where jb.minutes > 0
    union all
    select jb.id, left(coalesce(l.code || ' ', '') || l.description, 500), l.quantity, l.unit_price
      from jb join field.job_lines l on l.job_id = jb.id
    union all
    select jb.id, left(i.name, 500), p.qty, p.unit_price
      from jb join (select job_id, item_id, unit_price, sum(quantity) as qty from field.job_parts
                     where line_id is null group by 1, 2, 3) p on p.job_id = jb.id
      join inventory.items i on i.id = p.item_id
  ), job_items as (
    select jsonb_build_object(
      'key', 'job:' || jb.id, 'kind', 'field_job', 'job_id', jb.id, 'ref', field.label(jb.number),
      'customer_id', jb.customer_id, 'customer', jb.customer_name, 'currency', v_home,
      'completed_on', jb.completed_at::date, 'due_days', 14,
      'lines', coalesce((select jsonb_agg(jsonb_build_object('description', jl.description, 'quantity', jl.quantity,
          'unit_price', jl.unit_price, 'net', round(jl.quantity * jl.unit_price, 2))) from jl where jl.id = jb.id), '[]'::jsonb),
      'subtotal', coalesce((select sum(round(jl.quantity * jl.unit_price, 2)) from jl where jl.id = jb.id), 0),
      'tax_amount', 0,
      'amount', coalesce((select sum(round(jl.quantity * jl.unit_price, 2)) from jl where jl.id = jb.id), 0),
      'missing', to_jsonb(array_remove(array[
        case when nullif(btrim(coalesce(jb.tax_number, '')), '') is null then 'Customer tax number' end,
        case when nullif(btrim(coalesce(jb.address, '')), '') is null then 'Customer address' end,
        case when v_has_rates then 'Tax rate (field job invoices are drafted without tax; add it on the draft)' end,
        case when not exists (select 1 from jl where jl.id = jb.id) then 'Labour time or parts (nothing to bill yet)' end], null)),
      'title', 'Invoice job ' || field.label(jb.number) || coalesce(' for ' || jb.customer_name, ''),
      'why', 'Completed' || coalesce(' on ' || to_char(jb.completed_at, 'FMDD Mon'), '') || ' and not invoiced. Terms: 14 days.',
      'link', '/dashboard/field/jobs/' || jb.id) as j
    from jb
  )
  select coalesce(jsonb_agg(j order by j->>'kind', j->>'ref'), '[]'::jsonb) into v_items
  from (select j from dn_items union all select j from job_items) z;
  return v_items;
end;
$function$;

revoke all on function planning.uninvoiced_candidates(uuid) from public, anon, authenticated;

create or replace function planning.scan_uninvoiced_delivery(p_tenant uuid)
returns table(items jsonb, total numeric, title text, summary text)
language plpgsql
stable
set search_path to ''
as $function$
declare
  n int;
  v_setup text;
begin
  items := planning.uninvoiced_candidates(p_tenant);
  n := jsonb_array_length(items);
  total := coalesce((select sum((x->>'amount')::numeric) from jsonb_array_elements(items) x), 0);
  -- open setup items (country pack, tax registration, invoice fields) from the existing check; needs a signed-in member
  begin
    select string_agg(i->>'title', '; ') into v_setup
      from jsonb_array_elements(accounting.setup_check(p_tenant)->'items') i where i->>'status' <> 'done';
  exception when others then v_setup := null;
  end;
  title := case when n = 0 then 'Everything delivered is invoiced'
                when n = 1 then '1 delivery not invoiced'
                else n || ' deliveries and jobs not invoiced' end;
  summary := 'Delivery notes marked delivered and completed field jobs with no invoice. Lines and tax come from the '
    || 'delivery note and your tax rates; terms from the order. Missing fields are listed on each item, not filled in. '
    || 'Approving drafts the invoices; posting and sending them stay with you.'
    || case when v_setup is not null then ' Setup still open: ' || v_setup || '.' else '' end;
  return next;
end;
$function$;

revoke all on function planning.scan_uninvoiced_delivery(uuid) from public, anon, authenticated;

create or replace function planning.approve_uninvoiced_delivery(p_tenant uuid, p_proposal uuid)
returns jsonb
language plpgsql
security definer
set search_path to ''
as $function$
declare
  p planning.agent_proposals := planning.invoicing_proposal(p_tenant, p_proposal, 'uninvoiced_delivery', true);
  it jsonb;
  v_inv uuid;
  v_made jsonb := '[]'::jsonb; v_skipped jsonb := '[]'::jsonb;
  i accounting.invoices;
begin
  for it in select x from jsonb_array_elements(p.items) x where not ((x->>'key') = any (coalesce(p.skipped, '{}'))) loop
    v_inv := null;
    if it->>'kind' = 'delivery' then
      if not exists (select 1 from revenue.deliveries d where d.id = (it->>'delivery_id')::uuid and d.tenant_id = p_tenant
                       and d.status = 'delivered'
                       and (d.invoice_id is null or exists (select 1 from accounting.invoices x where x.id = d.invoice_id and x.status = 'void'))) then
        v_skipped := v_skipped || jsonb_build_object('ref', it->>'ref', 'reason', 'already invoiced or no longer delivered'); continue;
      end if;
      v_inv := revenue.invoice_delivery(p_tenant, (it->>'delivery_id')::uuid);
    elsif it->>'kind' = 'field_job' then
      if not exists (select 1 from field.jobs j where j.id = (it->>'job_id')::uuid and j.tenant_id = p_tenant
                       and j.status = 'completed' and j.invoice_id is null) then
        v_skipped := v_skipped || jsonb_build_object('ref', it->>'ref', 'reason', 'already invoiced or not completed'); continue;
      end if;
      begin
        perform field.create_invoice(p_tenant, (it->>'job_id')::uuid);
      exception when others then
        v_skipped := v_skipped || jsonb_build_object('ref', it->>'ref', 'reason', SQLERRM); continue;
      end;
      select j.invoice_id into v_inv from field.jobs j where j.id = (it->>'job_id')::uuid;
    end if;
    if v_inv is null then continue; end if;
    select * into i from accounting.invoices x where x.id = v_inv;
    v_made := v_made || jsonb_build_object('invoice_id', i.id, 'invoice_number', i.invoice_number, 'ref', it->>'ref',
      'status', i.status, 'currency', i.currency, 'subtotal', i.subtotal, 'tax_amount', i.tax_amount, 'amount', i.amount,
      'missing', it->'missing');
  end loop;
  return jsonb_build_object('ok', true, 'agent', 'uninvoiced_delivery', 'invoices', v_made, 'skipped', v_skipped,
    'total', (select coalesce(sum((x->>'amount')::numeric), 0) from jsonb_array_elements(v_made) x),
    'message', jsonb_array_length(v_made) || ' draft invoice' || case when jsonb_array_length(v_made) = 1 then '' else 's' end
      || ' created. Check them, then post and send from Invoices.'
      || case when jsonb_array_length(v_skipped) > 0 then ' ' || jsonb_array_length(v_skipped) || ' skipped.' else '' end);
end;
$function$;

revoke all on function planning.approve_uninvoiced_delivery(uuid, uuid) from public, anon;
grant execute on function planning.approve_uninvoiced_delivery(uuid, uuid) to authenticated;

-- ---------------------------------------------------------------------------------------------------------------
-- quote_to_proforma
-- ---------------------------------------------------------------------------------------------------------------
create or replace function planning.quote_proforma_candidates(p_tenant uuid)
returns jsonb
language sql
stable
set search_path to ''
as $function$
  select coalesce(jsonb_agg(jsonb_build_object(
      'key', 'quote:' || q.id, 'quote_id', q.id, 'number', q.quote_number, 'accepted_at', q.accepted_at::date,
      'company_id', q.company_id, 'contact_id', q.contact_id,
      'subtotal', q.subtotal, 'tax_amount', q.tax_amount, 'amount', q.total,
      'title', 'Proforma for quote ' || q.quote_number,
      'why', 'Accepted' || coalesce(' on ' || to_char(q.accepted_at, 'FMDD Mon'), '') || ', with no proforma, order or invoice yet.',
      'link', '/dashboard/crm/quote/' || q.id) order by q.accepted_at nulls last, q.quote_number), '[]'::jsonb)
  from crm.quotes q
  where q.tenant_id = p_tenant and q.status = 'accepted'
    and (q.invoice_id is null or exists (select 1 from accounting.invoices i where i.id = q.invoice_id and i.status = 'void'))
    and not exists (select 1 from accounting.proformas f where f.tenant_id = p_tenant and f.quote_id = q.id and f.cancelled_at is null)
    and not exists (select 1 from revenue.orders o where o.tenant_id = p_tenant and o.quote_id = q.id and o.status <> 'cancelled');
$function$;

revoke all on function planning.quote_proforma_candidates(uuid) from public, anon, authenticated;

create or replace function planning.scan_quote_to_proforma(p_tenant uuid)
returns table(items jsonb, total numeric, title text, summary text)
language plpgsql
stable
set search_path to ''
as $function$
declare n int;
begin
  items := planning.quote_proforma_candidates(p_tenant);
  n := jsonb_array_length(items);
  total := coalesce((select sum((x->>'amount')::numeric) from jsonb_array_elements(items) x), 0);
  title := case when n = 0 then 'Every accepted quote has a next step'
                when n = 1 then '1 accepted quote with no proforma'
                else n || ' accepted quotes with no proforma' end;
  summary := 'Accepted quotes with no proforma, sales order or invoice. Approving creates a draft proforma for each, '
    || 'with the quote''s lines and your proforma settings. Nothing is sent.';
  return next;
end;
$function$;

revoke all on function planning.scan_quote_to_proforma(uuid) from public, anon, authenticated;

create or replace function planning.approve_quote_to_proforma(p_tenant uuid, p_proposal uuid)
returns jsonb
language plpgsql
security definer
set search_path to ''
as $function$
declare
  p planning.agent_proposals := planning.invoicing_proposal(p_tenant, p_proposal, 'quote_to_proforma', false);
  c jsonb := planning.quote_proforma_candidates(p_tenant);
  it jsonb;
  v_id uuid;
  f accounting.proformas;
  v_made jsonb := '[]'::jsonb; v_skipped jsonb := '[]'::jsonb;
begin
  for it in select x from jsonb_array_elements(p.items) x where not ((x->>'key') = any (coalesce(p.skipped, '{}'))) loop
    if not exists (select 1 from jsonb_array_elements(c) y where y->>'key' = it->>'key') then
      v_skipped := v_skipped || jsonb_build_object('number', it->>'number', 'reason', 'already has a proforma, order or invoice'); continue;
    end if;
    v_id := accounting.create_proforma_from_quote(p_tenant, (it->>'quote_id')::uuid);
    select * into f from accounting.proformas x where x.id = v_id;
    v_made := v_made || jsonb_build_object('proforma_id', f.id, 'number', f.number, 'quote', it->>'number',
      'status', f.status, 'currency', f.currency, 'amount', f.total);
  end loop;
  return jsonb_build_object('ok', true, 'agent', 'quote_to_proforma', 'proformas', v_made, 'skipped', v_skipped,
    'total', (select coalesce(sum((x->>'amount')::numeric), 0) from jsonb_array_elements(v_made) x),
    'message', jsonb_array_length(v_made) || ' draft proforma' || case when jsonb_array_length(v_made) = 1 then '' else 's' end
      || ' created' || case when jsonb_array_length(v_skipped) > 0 then '; ' || jsonb_array_length(v_skipped) || ' already had one' else '' end || '.');
end;
$function$;

revoke all on function planning.approve_quote_to_proforma(uuid, uuid) from public, anon;
grant execute on function planning.approve_quote_to_proforma(uuid, uuid) to authenticated;

-- ---------------------------------------------------------------------------------------------------------------
-- dispute_resolver
-- ---------------------------------------------------------------------------------------------------------------
create or replace function planning.dispute_credit_candidates(p_tenant uuid)
returns jsonb
language sql
stable
set search_path to ''
as $function$
  with d as (
    select d.*, i.invoice_number, i.status as inv_status, i.currency,
      round(i.amount - coalesce(i.amount_paid, 0) - coalesce(i.amount_credited, 0), 2) as balance,
      c.name as customer,
      exists (select 1 from einvoice.documents e where e.tenant_id = p_tenant and e.source_type = 'invoice' and e.source_id = i.id
                and e.status in ('cleared', 'reported'))
      or exists (select 1 from einvoice.direct_submissions s where s.tenant_id = p_tenant and s.invoice_id = i.id
                and s.status in ('valid', 'submitted'))
      or exists (select 1 from einvoice.my_documents m where m.tenant_id = p_tenant and m.source_type = 'invoice' and m.source_id = i.id
                and m.status = 'valid') as einvoiced
    from accounting.invoice_disputes d
    join accounting.invoices i on i.id = d.invoice_id and i.tenant_id = p_tenant
    left join accounting.customers c on c.id = i.customer_id
    where d.tenant_id = p_tenant and d.status in ('open', 'investigating') and d.credit_note_id is null
      and d.raised_on <= current_date - 7
  )
  select coalesce(jsonb_agg(jsonb_build_object(
      'key', 'dispute:' || d.id, 'dispute_id', d.id, 'reference', d.reference, 'invoice_id', d.invoice_id,
      'invoice_number', d.invoice_number, 'customer', d.customer, 'currency', d.currency,
      'disputed', round(d.amount, 2), 'balance', d.balance,
      'amount', greatest(least(round(d.amount, 2), d.balance), 0),
      'reason', accounting.dispute_reason_label(d.reason), 'raised_on', d.raised_on, 'days_open', current_date - d.raised_on,
      'credit_reason', left('Dispute ' || d.reference || ': ' || accounting.dispute_reason_label(d.reason), 500),
      'warning', concat_ws(' ',
        case when d.inv_status not in ('sent', 'partial') then 'The invoice is ' || d.inv_status || ', so no credit note can be issued against it.' end,
        case when d.amount > d.balance and d.inv_status in ('sent', 'partial') then 'Disputed amount is more than the balance; the credit is capped at ' || d.balance || '.' end,
        case when d.einvoiced then 'This invoice was e-invoiced: the credit note must also be reported to the tax authority referencing the original e-invoice.' end),
      'einvoiced', d.einvoiced,
      'task', left('Resolve dispute ' || d.reference || ' with a credit of ' || greatest(least(round(d.amount, 2), d.balance), 0)
        || ' ' || coalesce(d.currency, '') || ' on ' || d.invoice_number, 200),
      'why', 'Open ' || (current_date - d.raised_on) || ' days. Reason: ' || accounting.dispute_reason_label(d.reason)
        || '. Prepared credit note: ' || greatest(least(round(d.amount, 2), d.balance), 0) || ', reason "Dispute ' || d.reference
        || ': ' || accounting.dispute_reason_label(d.reason) || '". Issue it from the dispute with Resolve with credit.',
      'title', 'Credit note for dispute ' || d.reference || coalesce(' (' || d.customer || ')', ''),
      'due_in_days', 1,
      'link', '/dashboard/accounting/disputes') order by d.raised_on, d.reference), '[]'::jsonb)
  from d;
$function$;

revoke all on function planning.dispute_credit_candidates(uuid) from public, anon, authenticated;

create or replace function planning.scan_dispute_resolver(p_tenant uuid)
returns table(items jsonb, total numeric, title text, summary text)
language plpgsql
stable
set search_path to ''
as $function$
declare n int;
begin
  items := planning.dispute_credit_candidates(p_tenant);
  n := jsonb_array_length(items);
  total := coalesce((select sum((x->>'amount')::numeric) from jsonb_array_elements(items) x), 0);
  title := case when n = 0 then 'No disputes waiting over a week'
                when n = 1 then '1 dispute open over a week'
                else n || ' disputes open over a week' end;
  summary := 'Invoice disputes open or under investigation for more than 7 days with no credit note. Each has a credit '
    || 'note prepared for the disputed amount (capped at the invoice balance) with the dispute reason. Credit notes post '
    || 'as soon as they are issued, so approving adds a to-do per dispute for you to issue it from Disputes; nothing is '
    || 'posted or refunded by the agent.';
  return next;
end;
$function$;

revoke all on function planning.scan_dispute_resolver(uuid) from public, anon, authenticated;

create or replace function planning.approve_dispute_resolver(p_tenant uuid, p_proposal uuid)
returns jsonb
language plpgsql
security definer
set search_path to ''
as $function$
declare
  p planning.agent_proposals := planning.invoicing_proposal(p_tenant, p_proposal, 'dispute_resolver', true);
  c jsonb := planning.dispute_credit_candidates(p_tenant);
  v_items jsonb; v_gone int;
  r jsonb;
begin
  -- only disputes still open with no credit note, and not skipped
  select coalesce(jsonb_agg(y), '[]'::jsonb) into v_items from jsonb_array_elements(c) y
   where y->>'key' in (select x->>'key' from jsonb_array_elements(p.items) x)
     and not ((y->>'key') = any (coalesce(p.skipped, '{}')));
  v_gone := (select count(*) from jsonb_array_elements(p.items) x
              where not ((x->>'key') = any (coalesce(p.skipped, '{}')))
                and not exists (select 1 from jsonb_array_elements(c) y where y->>'key' = x->>'key'));
  r := planning.act_registry(p_tenant, v_items, '{}', 'dispute_resolver');
  return r || jsonb_build_object('ok', true, 'agent', 'dispute_resolver', 'credit_notes', '[]'::jsonb,
    'prepared', (select coalesce(jsonb_agg(jsonb_build_object('reference', y->>'reference', 'invoice_number', y->>'invoice_number',
        'amount', (y->>'amount')::numeric, 'reason', y->>'credit_reason', 'warning', nullif(y->>'warning', ''))), '[]'::jsonb)
      from jsonb_array_elements(v_items) y),
    'total', (select coalesce(sum((y->>'amount')::numeric), 0) from jsonb_array_elements(v_items) y),
    'already_resolved', v_gone,
    'message', (r->>'message') || ' No credit note was issued: issue each from Disputes.'
      || case when v_gone > 0 then ' ' || v_gone || ' dispute' || case when v_gone = 1 then ' was' else 's were' end || ' already resolved.' else '' end);
end;
$function$;

revoke all on function planning.approve_dispute_resolver(uuid, uuid) from public, anon;
grant execute on function planning.approve_dispute_resolver(uuid, uuid) to authenticated;

insert into planning.agent_registry (key, module, name, sensitivity) values
  ('uninvoiced_delivery', 'Sales', 'Delivered but not invoiced', 'owner'),
  ('quote_to_proforma', 'Sales', 'Accepted quotes to proforma', 'normal'),
  ('dispute_resolver', 'Accounting', 'Dispute credit notes', 'owner')
on conflict (key) do nothing;

notify pgrst, 'reload schema';
