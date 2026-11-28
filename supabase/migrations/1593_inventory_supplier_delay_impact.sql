-- 1593: "What if this supplier is late?" for one supplier.
-- Read only. Adds one function and nothing else; no tables, no changes to existing objects.
-- Rules only, no AI: daily use = units that went out in the last 90 days / 90 (same moves stock aging counts),
-- delivery date = the supplier's promised date, else the PO expected date, else order date + lead days
-- (an overdue order is treated as arriving today at the earliest).
-- Items with no open order from the supplier use "order today": today + the supplier's lead days.
-- Alternatives are only other suppliers this company has already bought the item from (own bills and POs).

create or replace function inventory.supplier_delay_impact(p_tenant uuid, p_vendor uuid, p_delay_days integer default 14)
returns json
language plpgsql
stable security definer
set search_path to ''
as $function$
declare
  v_delay int := coalesce(p_delay_days, 14);
  v_name text;
  v_lead int;
  v_lead_source text;
  v_transit uuid;
begin
  perform procure.require_read(p_tenant);
  if v_delay < 1 or v_delay > 180 then raise exception 'Choose a delay between 1 and 180 days'; end if;
  select v.name into v_name from accounting.vendors v where v.id = p_vendor and v.tenant_id = p_tenant;
  if not found then raise exception 'Supplier not found'; end if;

  select t.lead_days into v_lead from procure.vendor_terms t where t.vendor_id = p_vendor and t.tenant_id = p_tenant;
  v_lead_source := 'supplier';
  if v_lead is null then
    select greatest(1, ceil(o.lead_days))::int into v_lead from procure.observed_lead_days(p_tenant) o where o.vendor_id = p_vendor;
    v_lead_source := 'observed';
  end if;
  if v_lead is null then
    v_lead := coalesce((procure.cfg(p_tenant)).default_lead_days, 14);
    v_lead_source := 'default';
  end if;

  select l.id into v_transit from inventory.locations l where l.tenant_id = p_tenant and l.kind = 'transit';

  return (
    with pol as (
      select p.id as po, p.po_number, p.vendor_id,
        coalesce(p.supplier_promised_date, p.expected_date, p.order_date + v_lead, current_date + v_lead) as due,
        (l->>'item_id')::uuid as item_id, sum((l->>'quantity')::numeric) as q
      from accounting.purchase_orders p, jsonb_array_elements(p.line_items) l
      where p.tenant_id = p_tenant and p.status in ('draft', 'pending', 'approved', 'billed') and procure.is_uuid(l->>'item_id')
      group by 1, 2, 3, 4, 5
    ), rec as (
      select rc.po_id as po, rl.item_id, sum(rl.quantity - rl.rejected) as q
      from procure.receipt_lines rl join procure.receipts rc on rc.id = rl.receipt_id
      where rc.tenant_id = p_tenant group by 1, 2
    ), bil as (
      select b.po_id as po, (l->>'item_id')::uuid as item_id, sum((l->>'quantity')::numeric) as q
      from accounting.bills b, jsonb_array_elements(b.line_items) l
      where b.tenant_id = p_tenant and b.po_id is not null and b.status in ('open', 'partial', 'paid') and procure.is_uuid(l->>'item_id')
      group by 1, 2
    ), open_lines as (
      select pol.po, pol.po_number, pol.vendor_id, pol.due, pol.item_id,
        greatest(pol.q - greatest(coalesce(rec.q, 0), coalesce(bil.q, 0)), 0) as left_qty
      from pol
      left join rec on rec.po = pol.po and rec.item_id = pol.item_id
      left join bil on bil.po = pol.po and bil.item_id = pol.item_id
    ), mine as (
      select i.id, i.name, i.sku, i.unit, greatest(i.quantity, 0) as on_hand, coalesce(i.price, 0) as price, coalesce(i.avg_cost, 0) as avg_cost
      from inventory.items i
      left join procure.item_plans ip on ip.item_id = i.id
      where i.tenant_id = p_tenant
        and (coalesce(ip.vendor_id, i.vendor_id) = p_vendor
          or exists (select 1 from open_lines o where o.item_id = i.id and o.vendor_id = p_vendor and o.left_qty > 0))
    ), use90 as (
      select m.item_id, -sum(m.change) / 90.0 as daily
      from inventory.movements m join mine on mine.id = m.item_id
      where m.tenant_id = p_tenant and m.change < 0 and m.transfer_id is null and m.count_id is null
        and m.location_id is distinct from v_transit and m.created_at >= now() - interval '90 days'
      group by 1
    ), next_po as (
      select distinct on (o.item_id) o.item_id, o.po, o.po_number, o.due, o.left_qty
      from open_lines o join mine on mine.id = o.item_id
      where o.vendor_id = p_vendor and o.left_qty > 0
      order by o.item_id, o.due, o.po_number
    ), base as (
      select mine.*, round(coalesce(u.daily, 0), 3) as daily,
        n.po, n.po_number, n.left_qty as on_order, n.due as po_due, coalesce(n.due < current_date, false) as overdue,
        greatest(coalesce(n.due, current_date + v_lead), current_date) as planned,
        greatest(coalesce(n.due, current_date + v_lead), current_date) + v_delay as delayed
      from mine left join use90 u on u.item_id = mine.id left join next_po n on n.item_id = mine.id
    ), calc as (
      select b.*,
        coalesce((select sum(o.left_qty) from open_lines o where o.item_id = b.id and o.vendor_id <> p_vendor and o.left_qty > 0 and o.due <= b.planned), 0) as other_by_planned,
        coalesce((select sum(o.left_qty) from open_lines o where o.item_id = b.id and o.vendor_id <> p_vendor and o.left_qty > 0 and o.due <= b.delayed), 0) as other_by_delayed
      from base b
    ), res as (
      select c.id as item_id, c.name, c.sku, c.unit, c.on_hand, c.daily, c.price, c.avg_cost,
        c.po, c.po_number, c.on_order, c.po_due, c.overdue, c.planned, c.delayed, c.other_by_delayed as other_incoming,
        case when c.po is null then 'reorder' else 'order' end as basis,
        case when c.daily > 0 then current_date + floor(c.on_hand / c.daily)::int end as runs_out,
        case when c.daily > 0 then greatest(0, c.planned - (current_date + floor((c.on_hand + c.other_by_planned) / c.daily)::int)) else 0 end as short_days_on_time,
        case when c.daily > 0 then greatest(0, c.delayed - (current_date + floor((c.on_hand + c.other_by_delayed) / c.daily)::int)) else 0 end as short_days
      from calc c
    ), fin as (
      select r.*,
        greatest(r.short_days - r.short_days_on_time, 0) as extra_days,
        ceil(r.short_days * r.daily)::int as units_short,
        round(ceil(r.short_days * r.daily) * r.price, 2) as sales_at_risk,
        case when r.daily = 0 then 'no_sales'
             when r.short_days = 0 then 'covered'
             when r.short_days_on_time > 0 then 'short_anyway'
             else 'short' end as status,
        coalesce((
          select json_agg(a order by a.last_date desc) from (
            select distinct on (x.vendor_id) x.vendor_id, v.name, x.unit_price, x.last_date
            from (
              select b.vendor_id, b.bill_date as last_date,
                round(coalesce(nullif((l->>'amount')::numeric, 0), (l->>'unit_price')::numeric * (l->>'quantity')::numeric) / nullif((l->>'quantity')::numeric, 0), 4) as unit_price
              from accounting.bills b, jsonb_array_elements(b.line_items) l
              where b.tenant_id = p_tenant and b.vendor_id <> p_vendor and b.status <> 'void'
                and procure.is_uuid(l->>'item_id') and (l->>'item_id')::uuid = r.item_id
              union all
              select p.vendor_id, p.order_date, (l->>'unit_price')::numeric
              from accounting.purchase_orders p, jsonb_array_elements(p.line_items) l
              where p.tenant_id = p_tenant and p.vendor_id <> p_vendor and p.status not in ('rejected', 'cancelled')
                and procure.is_uuid(l->>'item_id') and (l->>'item_id')::uuid = r.item_id
            ) x join accounting.vendors v on v.id = x.vendor_id and v.tenant_id = p_tenant
            where x.vendor_id is not null
            order by x.vendor_id, x.last_date desc nulls last
          ) a
        ), '[]'::json) as alternatives
      from res r
    )
    select json_build_object(
      'vendor_id', p_vendor, 'vendor', v_name, 'delay_days', v_delay,
      'lead_days', v_lead, 'lead_source', v_lead_source, 'today', current_date,
      'totals', (select json_build_object(
          'items', count(*),
          'short', count(*) filter (where status in ('short', 'short_anyway')),
          'caused_by_delay', count(*) filter (where extra_days > 0),
          'units_short', coalesce(sum(units_short), 0),
          'sales_at_risk', coalesce(sum(sales_at_risk), 0),
          'first_gap', min(greatest(runs_out, current_date)) filter (where short_days > 0)) from fin),
      'items', coalesce((select json_agg(f order by f.rank, f.runs_out nulls last, f.name) from (
          select fin.*, case fin.status when 'short' then 0 when 'short_anyway' then 1 when 'covered' then 2 else 3 end as rank
          from fin order by rank, runs_out nulls last, name limit 500) f), '[]'::json)
    )
  );
end;
$function$;

comment on function inventory.supplier_delay_impact(uuid, uuid, integer) is
  'What runs out if one supplier delivers p_delay_days late. Rules only: 90-day usage, open PO dates, own purchase history for alternatives.';

revoke all on function inventory.supplier_delay_impact(uuid, uuid, integer) from public, anon;
grant execute on function inventory.supplier_delay_impact(uuid, uuid, integer) to authenticated;

notify pgrst, 'reload schema';
