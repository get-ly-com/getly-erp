-- 1630: Lead to cash flow.
-- One read-only view of the company's own money flow across modules and where it gets stuck:
-- Lead -> Opportunity -> Quote sent -> Accepted / order -> Invoice sent -> Paid.
-- For each stage: how many entered in the chosen period, how many moved on, median days in the stage,
-- items open longer than usual (with links), the stage that loses the most, and the period before.
-- Rules only on the company's own rows (crm.leads, crm.deals, crm.quotes, commerce.orders,
-- accounting.invoices). No AI, no other companies' data.
-- Access: the same check as the CEO view (analytics.ceo_role: owner, admin or accountant).
-- Additive only: two new functions, nothing altered. Undo: supabase/rollback/1630_lead_to_cash_flow_down.sql
--
-- How stages are linked:
--   Lead -> Opportunity     crm.leads.converted_deal_id (a lead marked converted without an opportunity
--                           still counts as moving on, flagged as not linked)
--   Opportunity -> Quote    the first non-draft crm.quotes row with that deal_id (a deal won with no quote
--                           counts as moving on at its close date, flagged as not linked)
--   Quote sent -> Accepted  crm.quotes.status = 'accepted' (accepted_at)
--   Accepted / order -> Invoice sent   crm.quotes.invoice_id or commerce.orders.invoice_id, once that invoice
--                           is sent, part paid or paid (an order paid at checkout with no invoice counts as
--                           moving on, flagged as not linked)
--   Invoice sent -> Paid    accounting.invoices.status = 'paid' (paid_at)
-- Each stage counts everything that entered it, including items that started there (an invoice raised
-- directly, a deal added by hand), so a later stage can be bigger than the one before.

-- Every item in every stage, one row each. Internal: only called by analytics.lead_to_cash.
create or replace function analytics.lead_to_cash_items(p_tenant uuid)
returns table (stage int, id uuid, label text, link text, entered timestamp, moved timestamp,
               lost boolean, unlinked text, amount numeric, currency text, due date)
language sql
stable
set search_path to ''
as $$
  -- 1 Lead
  select 1, l.id, coalesce(nullif(l.company_name, ''), l.name), '/dashboard/crm/lead/' || l.id,
    l.created_at,
    case when l.converted_deal_id is not null or l.status = 'converted'
      then greatest(l.created_at, coalesce(d.created_at, l.converted_at, l.updated_at)) end,
    coalesce(l.status = 'disqualified', false) and l.converted_deal_id is null,
    case when l.status = 'converted' and d.id is null then 'no_opportunity' end,
    null::numeric, null::text, null::date
  from crm.leads l
  left join crm.deals d on d.id = l.converted_deal_id and d.tenant_id = l.tenant_id
  where l.tenant_id = p_tenant
  union all
  -- 2 Opportunity
  select 2, d.id, d.title, '/dashboard/crm/deal/' || d.id,
    d.created_at,
    case when q.first_quote is not null then greatest(d.created_at, q.first_quote)
         when s.kind = 'won' then greatest(d.created_at, coalesce(d.closed_at, d.stage_changed_at, d.updated_at)) end,
    coalesce(s.kind = 'lost', false) and q.first_quote is null,
    case when q.first_quote is null and s.kind = 'won' then 'won_without_quote' end,
    d.value, null::text, d.expected_close
  from crm.deals d
  left join crm.stages s on s.id = d.stage_id
  left join lateral (
    select min(coalesce(x.issue_date::timestamp, x.created_at)) first_quote
    from crm.quotes x where x.tenant_id = d.tenant_id and x.deal_id = d.id and x.status <> 'draft'
  ) q on true
  where d.tenant_id = p_tenant
  union all
  -- 3 Quote sent
  select 3, q.id, q.quote_number, '/dashboard/crm/quote/' || q.id,
    coalesce(q.issue_date::timestamp, q.created_at),
    case when q.status = 'accepted' then greatest(coalesce(q.issue_date::timestamp, q.created_at), coalesce(q.accepted_at, q.updated_at)) end,
    q.status = 'declined', null::text, q.total, null::text, q.valid_until
  from crm.quotes q
  where q.tenant_id = p_tenant and q.status in ('sent', 'accepted', 'declined')
  union all
  -- 4 Accepted quote
  select 4, q.id, q.quote_number, '/dashboard/crm/quote/' || q.id,
    coalesce(q.accepted_at, q.updated_at),
    case when i.status in ('sent', 'partial', 'paid') then greatest(coalesce(q.accepted_at, q.updated_at), coalesce(i.invoice_date::timestamp, i.created_at)) end,
    coalesce(i.status = 'void', false), null::text, q.total, null::text, null::date
  from crm.quotes q
  left join accounting.invoices i on i.id = q.invoice_id and i.tenant_id = q.tenant_id
  where q.tenant_id = p_tenant and q.status = 'accepted'
  union all
  -- 4 Order (shop and point of sale)
  select 4, o.id, 'Order ' || o.number || coalesce(' - ' || nullif(o.customer_name, ''), ''), '/dashboard/shop/orders?id=' || o.id,
    o.created_at::timestamp,
    case when i.status in ('sent', 'partial', 'paid') then greatest(o.created_at::timestamp, coalesce(i.invoice_date::timestamp, i.created_at))
         when i.id is null and o.paid_at is not null then greatest(o.created_at, o.paid_at)::timestamp end,
    o.status = 'cancelled' and o.paid_at is null and (i.id is null or i.status in ('draft', 'void')),
    case when i.id is null and o.paid_at is not null then 'paid_at_checkout' end,
    o.total, o.currency, null::date
  from commerce.orders o
  left join accounting.invoices i on i.id = o.invoice_id and i.tenant_id = o.tenant_id
  where o.tenant_id = p_tenant
  union all
  -- 5 Invoice sent
  select 5, i.id, i.invoice_number || coalesce(' - ' || nullif(i.customer_name, ''), ''), '/dashboard/accounting/invoice/' || i.id,
    coalesce(i.invoice_date::timestamp, i.created_at),
    case when i.status = 'paid' then greatest(coalesce(i.invoice_date::timestamp, i.created_at), coalesce(i.paid_at, i.updated_at)) end,
    false,
    case when not exists (select 1 from crm.quotes q where q.tenant_id = i.tenant_id and q.invoice_id = i.id)
          and not exists (select 1 from commerce.orders o where o.tenant_id = i.tenant_id and o.invoice_id = i.id)
         then 'started_here' end,
    greatest(i.amount - coalesce(i.amount_paid, 0) - coalesce(i.amount_credited, 0), 0), i.currency, i.due_date
  from accounting.invoices i
  where i.tenant_id = p_tenant and i.status in ('sent', 'partial', 'paid')
  union all
  -- 6 Paid: invoices paid in full, and orders paid at checkout with no invoice
  select 6, i.id, i.invoice_number, '/dashboard/accounting/invoice/' || i.id,
    coalesce(i.paid_at, i.updated_at), null::timestamp, false, null::text, coalesce(i.base_amount, i.amount), null::text, null::date
  from accounting.invoices i
  where i.tenant_id = p_tenant and i.status = 'paid'
  union all
  select 6, o.id, 'Order ' || o.number, '/dashboard/shop/orders?id=' || o.id,
    o.paid_at::timestamp, null::timestamp, false, 'paid_at_checkout', o.total, o.currency, null::date
  from commerce.orders o
  where o.tenant_id = p_tenant and o.paid_at is not null and o.invoice_id is null
$$;
revoke all on function analytics.lead_to_cash_items(uuid) from public, anon, authenticated;

-- The flow for the last p_days days, compared with the p_days before.
create or replace function analytics.lead_to_cash(p_tenant uuid, p_days int default 90)
returns jsonb
language plpgsql
stable
security definer
set search_path to ''
as $$
declare
  d int := least(greatest(coalesce(p_days, 90), 7), 730);
  t_now timestamp := now()::timestamp;
  t_from timestamp := now()::timestamp - make_interval(days => least(greatest(coalesce(p_days, 90), 7), 730));
  t_prev timestamp := now()::timestamp - make_interval(days => 2 * least(greatest(coalesce(p_days, 90), 7), 730));
  stages jsonb;
  notes jsonb;
  leak jsonb;
begin
  perform analytics.ceo_role(p_tenant);

  with items as materialized (
    select * from analytics.lead_to_cash_items(p_tenant)
  ),
  names(stage, key, name, fallback) as (
    values (1, 'lead', 'Lead', 14), (2, 'opportunity', 'Opportunity', 30), (3, 'quote', 'Quote sent', 14),
           (4, 'order', 'Accepted quote or order', 7), (5, 'invoice', 'Invoice sent', 30), (6, 'paid', 'Paid', 0)
  ),
  usual as (
    -- the usual time in each stage: median days for items that moved on, entered in the last 12 months
    select n.stage,
      (select percentile_cont(0.5) within group (order by extract(epoch from (i.moved - i.entered)) / 86400)
         from items i where i.stage = n.stage and i.moved is not null and i.entered >= t_now - interval '365 days') med,
      (select count(*) from items i where i.stage = n.stage and i.moved is not null and i.entered >= t_now - interval '365 days') n
    from names n
  ),
  limits as (
    select n.stage, n.key, n.name, round(u.med::numeric, 1) usual_days,
      case when n.stage = 6 then null
           when u.n >= 3 then greatest(7, ceil(u.med * 1.5))::int
           else n.fallback end stuck_after
    from names n join usual u using (stage)
  ),
  open_items as (
    select i.*, l.stuck_after, extract(epoch from (t_now - i.entered)) / 86400 age,
      case
        when i.stage = 5 and i.due is not null then i.due < current_date
        when i.stage = 3 and i.due is not null and i.due < current_date then true
        else extract(epoch from (t_now - i.entered)) / 86400 > l.stuck_after
      end is_stuck
    from items i join limits l using (stage)
    where i.stage < 6 and i.moved is null and not i.lost
  ),
  per as (
    select l.stage, l.key, l.name, l.usual_days, l.stuck_after,
      count(*) filter (where i.entered >= t_from) entered,
      count(*) filter (where i.entered >= t_from and i.moved is not null) moved,
      count(*) filter (where i.entered >= t_from and i.lost) lost,
      count(*) filter (where i.entered >= t_from and i.unlinked is not null) unlinked,
      count(*) filter (where i.entered >= t_from and i.stage = 4 and i.link like '/dashboard/crm/quote/%' and i.moved is null and not i.lost) no_invoice,
      round((percentile_cont(0.5) within group (order by extract(epoch from (i.moved - i.entered)) / 86400)
        filter (where i.entered >= t_from and i.moved is not null))::numeric, 1) median_days,
      count(*) filter (where i.entered >= t_prev and i.entered < t_from) p_entered,
      count(*) filter (where i.entered >= t_prev and i.entered < t_from and i.moved is not null) p_moved,
      count(*) filter (where i.entered >= t_prev and i.entered < t_from and i.lost) p_lost,
      round((percentile_cont(0.5) within group (order by extract(epoch from (i.moved - i.entered)) / 86400)
        filter (where i.entered >= t_prev and i.entered < t_from and i.moved is not null))::numeric, 1) p_median_days,
      coalesce(sum(i.amount) filter (where l.stage = 6 and i.entered >= t_from), 0) amount,
      coalesce(sum(i.amount) filter (where l.stage = 6 and i.entered >= t_prev and i.entered < t_from), 0) p_amount
    from limits l left join items i on i.stage = l.stage
    group by l.stage, l.key, l.name, l.usual_days, l.stuck_after
  ),
  stuck as (
    select o.stage, count(*) filter (where o.is_stuck) total,
      count(*) filter (where o.is_stuck and o.entered >= t_from) in_period,
      coalesce(jsonb_agg(jsonb_build_object('id', o.id, 'label', o.label, 'link', o.link, 'days', floor(o.age)::int,
        'amount', o.amount, 'currency', o.currency, 'due', o.due,
        'why', case when o.stage = 5 and o.due is not null then 'overdue'
                    when o.stage = 3 and o.due is not null and o.due < current_date then 'quote_expired'
                    else 'longer_than_usual' end) order by o.age desc)
        filter (where o.is_stuck), '[]'::jsonb) list
    from open_items o group by o.stage
  )
  select jsonb_agg(jsonb_build_object(
      'stage', p.stage, 'key', p.key, 'name', p.name,
      'entered', p.entered, 'moved', p.moved, 'lost', p.lost,
      'open', p.entered - p.moved - p.lost, 'unlinked', p.unlinked, 'accepted_no_invoice', p.no_invoice,
      'conversion', case when p.stage < 6 and p.entered > 0 then round(100.0 * p.moved / p.entered) end,
      'median_days', p.median_days, 'usual_days', p.usual_days, 'stuck_after_days', p.stuck_after,
      'stuck_count', coalesce(s.total, 0), 'stuck_in_period', coalesce(s.in_period, 0),
      'stuck', coalesce((select jsonb_agg(e) from (select e from jsonb_array_elements(s.list) e limit 10) z), '[]'::jsonb),
      'amount', case when p.stage = 6 then p.amount end,
      'prev', jsonb_build_object('entered', p.p_entered, 'moved', p.p_moved, 'lost', p.p_lost,
        'conversion', case when p.stage < 6 and p.p_entered > 0 then round(100.0 * p.p_moved / p.p_entered) end,
        'median_days', p.p_median_days, 'amount', case when p.stage = 6 then p.p_amount end)
    ) order by p.stage)
  into stages
  from per p left join stuck s using (stage);

  -- the stage that loses the most: most items from this period that were lost or are stuck there
  select jsonb_build_object('key', x->>'key', 'name', x->>'name', 'lost', (x->>'lost')::int,
           'stuck', (x->>'stuck_in_period')::int, 'entered', (x->>'entered')::int, 'conversion', x->'conversion')
    into leak
  from jsonb_array_elements(stages) x
  where (x->>'stage')::int < 6 and (x->>'lost')::int + (x->>'stuck_in_period')::int > 0
  order by (x->>'lost')::int + (x->>'stuck_in_period')::int desc, coalesce((x->>'conversion')::numeric, 100), (x->>'stage')::int
  limit 1;

  -- what could not be linked between modules in this period, in counts
  select coalesce(jsonb_agg(jsonb_build_object('key', k, 'count', c)) filter (where c > 0), '[]'::jsonb) into notes
  from (
    select case (x->>'stage')::int when 1 then 'no_opportunity' when 2 then 'won_without_quote'
             when 4 then 'paid_at_checkout' when 5 then 'started_here' end k, (x->>'unlinked')::int c
    from jsonb_array_elements(stages) x where (x->>'stage')::int < 6
    union all
    select 'accepted_no_invoice', (x->>'accepted_no_invoice')::int
    from jsonb_array_elements(stages) x where (x->>'stage')::int = 4
  ) z;

  return jsonb_build_object(
    'days', d, 'from', t_from::date, 'to', t_now::date, 'prev_from', t_prev::date,
    'base', coalesce(accounting.base_currency(p_tenant), 'USD'),
    'has_data', exists (select 1 from jsonb_array_elements(coalesce(stages, '[]'::jsonb)) x where (x->>'entered')::int + (x->>'stuck_count')::int + (x->'prev'->>'entered')::int > 0),
    'stages', coalesce(stages, '[]'::jsonb), 'leak', leak, 'notes', notes);
end $$;
revoke all on function analytics.lead_to_cash(uuid, int) from public, anon;
grant execute on function analytics.lead_to_cash(uuid, int) to authenticated;

notify pgrst, 'reload schema';
