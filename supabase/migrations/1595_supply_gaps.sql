-- 1595: Supply gaps — will an item run out before its next delivery lands?
-- For every item on an open purchase order, compares the day stock runs out (stock on hand divided by the
-- forecast daily demand from the replenishment plan) with the day the next order is likely to arrive
-- (supplier's promised date, else the PO's expected date, else order date + lead time, pushed back by how late
-- that supplier has usually been). Shows the gap in days and units so buyers know which orders to chase or
-- expedite first. Rules only, no AI, no other companies' data.
-- Rebuilt from the Nov 26 "Supply Chain OS / disruption early warning" idea on the existing planning data
-- (procure.item_plan, accounting.purchase_orders, procure.receipts, planning.vendor_lateness). The draft made a
-- parallel supply_chain schema with made-up risk weights and functions that did not check the company.
-- Additive only: one new read-only function, no tables. Undo: supabase/rollback/1595_supply_gaps_down.sql

create or replace function inventory.supply_gaps(p_tenant uuid)
returns json language plpgsql stable security definer set search_path to '' as $$
declare
  result json;
begin
  perform procure.require_read(p_tenant);

  with pol as (
    -- Open purchase order lines that name a stock item
    select p.id as po_id, p.po_number, p.status, p.vendor_id, p.order_date, p.expected_date, p.supplier_promised_date,
      (l->>'item_id')::uuid as item_id, sum((l->>'quantity')::numeric) as q
    from accounting.purchase_orders p, jsonb_array_elements(p.line_items) l
    where p.tenant_id = p_tenant and p.status in ('draft', 'pending', 'approved', 'billed')
      and procure.is_uuid(l->>'item_id') and coalesce(l->>'quantity', '') ~ '^\d+(\.\d+)?$'
    group by 1, 2, 3, 4, 5, 6, 7, 8
  ), rec as (
    select rc.po_id, rl.item_id, sum(rl.quantity - coalesce(rl.rejected, 0)) as q
    from procure.receipt_lines rl join procure.receipts rc on rc.id = rl.receipt_id
    where rc.tenant_id = p_tenant group by 1, 2
  ), bil as (
    select b.po_id, (l->>'item_id')::uuid as item_id, sum((l->>'quantity')::numeric) as q
    from accounting.bills b, jsonb_array_elements(b.line_items) l
    where b.tenant_id = p_tenant and b.po_id is not null and b.status in ('open', 'partial', 'paid')
      and procure.is_uuid(l->>'item_id') and coalesce(l->>'quantity', '') ~ '^\d+(\.\d+)?$'
    group by 1, 2
  ), open_lines as (
    -- Same "still to come" rule as procure.on_order: ordered minus the larger of received and billed
    select pol.*, greatest(pol.q - greatest(coalesce(rec.q, 0), coalesce(bil.q, 0)), 0) as remaining
    from pol
    left join rec on rec.po_id = pol.po_id and rec.item_id = pol.item_id
    left join bil on bil.po_id = pol.po_id and bil.item_id = pol.item_id
  ), plans as (
    select x.item_id, procure.item_plan(p_tenant, x.item_id) as pl
    from (select distinct item_id from open_lines where remaining > 0) x
  ), late as (
    select vl.vendor_id, vl.avg_late, vl.deliveries from planning.vendor_lateness(p_tenant) vl
  ), dated as (
    select ol.*, pl.pl,
      coalesce(ol.supplier_promised_date, ol.expected_date, ol.order_date + coalesce((pl.pl->>'lead_days')::int, 0)) as due_on,
      case when ol.supplier_promised_date is not null then 'promised' when ol.expected_date is not null then 'expected' else 'lead_time' end as due_source,
      case when coalesce(lt.deliveries, 0) >= 2 then coalesce(lt.avg_late, 0) else 0 end as usual_late
    from open_lines ol
    join plans pl on pl.item_id = ol.item_id
    left join late lt on lt.vendor_id = ol.vendor_id
    where ol.remaining > 0
  ), likely as (
    select d.*, greatest(d.due_on + ceil(d.usual_late)::int, current_date) as likely_on from dated d
  ), next_in as (
    -- The order most likely to land first for each item
    select distinct on (item_id) * from likely order by item_id, likely_on, due_on, po_number
  ), inbound as (
    select item_id, sum(remaining) as qty, count(distinct po_id) as orders from likely group by 1
  ), calc as (
    select n.item_id, n.pl->>'name' as name, n.pl->>'sku' as sku, n.pl->>'unit' as unit,
      greatest(coalesce((n.pl->>'on_hand')::numeric, 0), 0) as on_hand,
      coalesce((n.pl->>'daily_demand')::numeric, 0) as daily,
      coalesce((n.pl->>'unit_cost')::numeric, 0) as unit_cost,
      n.po_id, n.po_number, n.status as po_status, n.vendor_id, v.name as vendor,
      n.due_on, n.due_source, n.usual_late, n.likely_on, greatest(current_date - n.due_on, 0) as overdue_days,
      ib.qty as inbound_qty, ib.orders as inbound_orders
    from next_in n
    join inbound ib on ib.item_id = n.item_id
    left join accounting.vendors v on v.id = n.vendor_id and v.tenant_id = p_tenant
  ), rows as (
    select c.*, (current_date + floor(c.on_hand / c.daily)::int) as run_out_on
    from calc c where c.daily > 0
  ), gaps as (
    select r.*, (r.likely_on - r.run_out_on) as gap_days,
      ceil(greatest(r.likely_on - r.run_out_on, 0) * r.daily)::int as units_short
    from rows r
  )
  select json_build_object(
    'checked', (select count(*) from rows),
    'unchecked', (select count(*) from calc where daily <= 0),
    'gaps', (select count(*) from gaps where gap_days > 0),
    'tight', (select count(*) from gaps where gap_days between -3 and 0),
    'units_short', coalesce((select sum(units_short) from gaps where gap_days > 0), 0),
    'value_short', coalesce((select round(sum(units_short * unit_cost), 2) from gaps where gap_days > 0), 0),
    'rows', coalesce((select json_agg(json_build_object(
        'item_id', g.item_id, 'name', g.name, 'sku', g.sku, 'unit', g.unit,
        'on_hand', g.on_hand, 'daily_demand', round(g.daily, 2), 'run_out_on', g.run_out_on,
        'po_id', g.po_id, 'po_number', g.po_number, 'po_status', g.po_status, 'vendor', g.vendor,
        'due_on', g.due_on, 'due_source', g.due_source, 'usual_late_days', round(g.usual_late, 1),
        'likely_on', g.likely_on, 'overdue_days', g.overdue_days,
        'inbound_qty', g.inbound_qty, 'inbound_orders', g.inbound_orders,
        'gap_days', g.gap_days, 'units_short', g.units_short, 'value_short', round(g.units_short * g.unit_cost, 2),
        'status', case when g.gap_days > 0 then 'gap' else 'tight' end)
      order by g.gap_days desc, g.name)
      from gaps g where g.gap_days >= -3), '[]'::json)
  ) into result;
  return result;
end;
$$;

revoke all on function inventory.supply_gaps(uuid) from public, anon;
grant execute on function inventory.supply_gaps(uuid) to authenticated;

notify pgrst, 'reload schema';
