-- 6530 Supplier lead time drift.
--
-- The stated lead time of a supplier (Inventory > Suppliers: procure.vendor_terms.lead_days) goes stale. This compares it with
-- the real one and tells you which reorder points are now too low because of it.
--
-- Real lead time = days from the PO date (accounting.purchase_orders.order_date) to the first goods receipt on that PO
-- (procure.receipts.received_on), the same definition as procure.observed_lead_days (used by the reorder planner), but split
-- by when the goods arrived:
--   recent    arrived in the last 90 days
--   earlier   arrived 91 to 365 days ago
-- Baseline = the stated lead time when the supplier has one (procure.vendor_terms), otherwise the earlier average.
-- A supplier is "slower" when the recent average is at least 3 deliveries and exceeds the baseline by max(2 days, 20%);
-- "faster" is the mirror image. Cancelled and rejected POs and receipts dated before the PO are left out.
-- Reorder points: for an item whose usual supplier (inventory.items.vendor_id) is slower, demand per day (units on sent or
-- paid invoices in the last 90 days, at least 5 units) times the lead time is the stock that must be on hand when the order
-- is placed. The item is listed when its reorder level (inventory.items.reorder_level) covered the baseline lead time but no
-- longer covers the recent one. Items whose level was already too low before the drift are not blamed on the supplier.
-- The suggested level is units per day times recent lead time, rounded up. Nothing is changed for you.
-- Rules only, no AI. Same access as the CEO view (owner, admin, accountant). Read only: no new tables.
-- Reuses procure.vendor_terms, procure.item_plans (item level lead time), procure.receipts, inventory.items.

-- One row per PO that has been received: the days from order to first receipt
create or replace function analytics.ltd_deliveries(p_tenant uuid, p_today date)
returns table (vendor_id uuid, po_id uuid, first_on date, lead_days int)
language sql stable security definer set search_path to '' as $$
  select p.vendor_id, p.id, f.first_on, (f.first_on - p.order_date)
    from accounting.purchase_orders p
    join lateral (select min(rc.received_on) first_on from procure.receipts rc
                   where rc.tenant_id = p_tenant and rc.po_id = p.id) f on f.first_on is not null
   where p.tenant_id = p_tenant and p.vendor_id is not null
     and coalesce(p.status, '') not in ('cancelled', 'rejected')
     and f.first_on between p_today - 365 and p_today
     and f.first_on - p.order_date between 0 and 365
$$;

-- The whole answer for one company. No role check: callers are supplier_lead_time_drift (checks) and the daily job.
create or replace function analytics.ltd_build(p_tenant uuid, p_today date default current_date)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare v_rows jsonb; v_items jsonb; v_all jsonb; v_cur text := coalesce(accounting.base_currency(p_tenant), 'USD');
begin
  -- one entry per supplier with deliveries in the last year
  with d as (
    select x.vendor_id,
           avg(x.lead_days) filter (where x.first_on >= p_today - 90) recent_days,
           count(*) filter (where x.first_on >= p_today - 90)::int recent_n,
           avg(x.lead_days) filter (where x.first_on < p_today - 90) prior_days,
           count(*) filter (where x.first_on < p_today - 90)::int prior_n
      from analytics.ltd_deliveries(p_tenant, p_today) x group by x.vendor_id
  ), b as (
    select d.*, v.name, vt.lead_days stated,
           case when vt.lead_days is not null and vt.lead_days > 0 then vt.lead_days::numeric
                when d.prior_n >= 3 then d.prior_days end base_days,
           case when vt.lead_days is not null and vt.lead_days > 0 then 'stated'
                when d.prior_n >= 3 then 'history' end base_src
      from d join accounting.vendors v on v.id = d.vendor_id and v.tenant_id = p_tenant
      left join procure.vendor_terms vt on vt.vendor_id = d.vendor_id and vt.tenant_id = p_tenant
  )
  select coalesce(jsonb_agg(jsonb_build_object(
           'vendor_id', b.vendor_id, 'name', b.name, 'stated_days', b.stated,
           'baseline_days', round(b.base_days, 1), 'baseline_source', b.base_src,
           'recent_days', round(b.recent_days, 1), 'recent_deliveries', b.recent_n,
           'earlier_days', round(b.prior_days, 1), 'earlier_deliveries', b.prior_n,
           'drift_days', case when b.base_days is not null and b.recent_n >= 3 then round(b.recent_days - b.base_days, 1) end,
           'drift_pct', case when b.base_days > 0 and b.recent_n >= 3 then round(100 * (b.recent_days - b.base_days) / b.base_days, 0) end,
           'status', case when b.base_days is null or b.recent_n < 3 then 'not_enough'
                          when b.recent_days - b.base_days >= greatest(2, 0.2 * b.base_days) then 'slower'
                          when b.base_days - b.recent_days >= greatest(2, 0.2 * b.base_days) then 'faster'
                          else 'steady' end)), '[]'::jsonb)
    into v_all from b;

  -- reorder levels that stopped covering the lead time
  with v as (
    select (e->>'vendor_id')::uuid vendor_id, e->>'name' name, (e->>'baseline_days')::numeric base_days,
           (e->>'recent_days')::numeric recent_days
      from jsonb_array_elements(v_all) e where e->>'status' = 'slower'
  ), sold as (
    select (li->>'item_id') item_id, sum(coalesce(nullif(li->>'quantity', '')::numeric, 0)) qty
      from accounting.invoices inv
      cross join lateral jsonb_array_elements(case when jsonb_typeof(inv.line_items) = 'array' then inv.line_items else '[]'::jsonb end) li
     where inv.tenant_id = p_tenant and inv.status in ('sent', 'partial', 'paid')
       and inv.invoice_date between p_today - 90 and p_today and coalesce(li->>'item_id', '') <> ''
     group by 1
  ), c as (
    select i.id item_id, i.sku, i.name item_name, i.quantity on_hand, i.reorder_level, v.vendor_id, v.name vendor_name,
           s.qty / 90.0 daily,
           coalesce(ip.lead_days::numeric, v.base_days) base_lead, v.recent_days recent_lead
      from v
      join inventory.items i on i.tenant_id = p_tenant and i.vendor_id = v.vendor_id
      join sold s on s.item_id = i.id::text and s.qty >= 5
      left join procure.item_plans ip on ip.item_id = i.id and ip.tenant_id = p_tenant and ip.lead_days > 0
     where i.reorder_level is not null
  ), f as (
    select c.*, ceil(c.daily * c.base_lead)::int needed_before, ceil(c.daily * c.recent_lead)::int needed_now
      from c
  )
  select coalesce(jsonb_agg(jsonb_build_object(
           'item_id', f.item_id, 'sku', f.sku, 'name', f.item_name, 'vendor_id', f.vendor_id, 'vendor', f.vendor_name,
           'on_hand', f.on_hand, 'reorder_level', f.reorder_level, 'per_day', round(f.daily, 2),
           'lead_days_before', round(f.base_lead, 1), 'lead_days_now', f.recent_lead,
           'needed_before', f.needed_before, 'suggested_level', f.needed_now,
           'short_by', f.needed_now - f.reorder_level,
           'stock_out_risk', f.on_hand < f.needed_now)
         order by (f.on_hand < f.needed_now) desc, f.needed_now - f.reorder_level desc), '[]'::jsonb)
    into v_items
    from (select * from f where f.reorder_level >= f.needed_before and f.reorder_level < f.needed_now
           order by (f.on_hand < f.needed_now) desc, f.needed_now - f.reorder_level desc limit 100) f;

  select coalesce(jsonb_agg(t.e || jsonb_build_object(
           'reorder_points_low', (select count(*) from jsonb_array_elements(v_items) z where z->>'vendor_id' = t.e->>'vendor_id'))
         order by (t.e->>'status' = 'slower') desc, (t.e->>'drift_days')::numeric desc), '[]'::jsonb)
    into v_rows
    from (select e from jsonb_array_elements(v_all) e where e->>'status' in ('slower', 'faster')
           order by (e->>'status' = 'slower') desc, (e->>'drift_days')::numeric desc limit 50) t;

  return jsonb_build_object(
    'currency', v_cur, 'today', p_today, 'suppliers', v_rows, 'items', v_items,
    'summary', jsonb_build_object(
      'measured', (select count(*) from jsonb_array_elements(v_all) e where e->>'status' <> 'not_enough'),
      'slower', (select count(*) from jsonb_array_elements(v_all) e where e->>'status' = 'slower'),
      'faster', (select count(*) from jsonb_array_elements(v_all) e where e->>'status' = 'faster'),
      'reorder_points_low', jsonb_array_length(v_items),
      'stock_out_risk', (select count(*) from jsonb_array_elements(v_items) e where (e->>'stock_out_risk')::boolean)));
end $$;

-- What the card calls
create or replace function analytics.supplier_lead_time_drift(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
begin
  perform analytics.ceo_role(p_tenant);
  return analytics.ltd_build(p_tenant, current_date);
end $$;

-- Daily: tell each owner once a month about a supplier that is slower than stated (at most 5 per company).
create or replace function analytics.ltd_notify_all()
returns int language plpgsql volatile security definer set search_path to '' as $$
declare t record; g jsonb; s jsonb; n int := 0; v_key text := to_char(current_date, 'YYYY-MM');
begin
  for t in
    select distinct m.tenant_id from public.tenant_members m
     where m.role = 'owner'
       and exists (select 1 from procure.receipts r where r.tenant_id = m.tenant_id and r.received_on >= current_date - 90)
  loop
    begin
      g := analytics.ltd_build(t.tenant_id, current_date);
      for s in select e from jsonb_array_elements(g->'suppliers') e where e->>'status' = 'slower' limit 5 loop
        insert into crm.notifications (tenant_id, user_id, title, body, link, dedupe_key, category)
        select t.tenant_id, o.user_id,
               'Delivery from ' || (s->>'name') || ' now takes ' || (s->>'recent_days') || ' days',
               format('You expect %s days. The last %s deliveries took %s days on average.%s',
                      s->>'baseline_days', s->>'recent_deliveries', s->>'recent_days',
                      case when (s->>'reorder_points_low')::int > 0
                           then format(' %s reorder point%s now too low.', s->>'reorder_points_low',
                                       case when (s->>'reorder_points_low')::int = 1 then ' is' else 's are' end)
                           else '' end),
               '/dashboard/inventory/supplier-performance#lead-time', 'ltd:' || (s->>'vendor_id') || ':' || v_key, 'insights'
          from public.tenant_members o where o.tenant_id = t.tenant_id and o.role = 'owner'
        on conflict do nothing;
        n := n + 1;
      end loop;
    exception when others then
      null; -- one company's broken data must not stop the others
    end;
  end loop;
  return n;
end $$;

revoke all on function analytics.ltd_deliveries(uuid, date), analytics.ltd_build(uuid, date),
  analytics.ltd_notify_all() from public, anon, authenticated;
revoke all on function analytics.supplier_lead_time_drift(uuid) from public, anon;
grant execute on function analytics.supplier_lead_time_drift(uuid) to authenticated;

select cron.schedule('supplier-lead-time-drift-daily', '9 11 * * *', 'select analytics.ltd_notify_all()')
 where not exists (select 1 from cron.job where jobname = 'supplier-lead-time-drift-daily');
