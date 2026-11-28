-- 1594: Price history for purchase requests.
-- For each stock item on a request, show what this company paid for it before: the last price and
-- supplier, the average and the lowest price over the last 12 months, and the last price from each
-- supplier. Read from this company's own purchase orders only. Rules only, no AI, no other companies.
-- Rebuilt from the Nov 26 "supplier intelligence / market benchmark" idea, which needed other
-- companies' data (none exist) and made-up scores.
-- Additive only: one new read-only function. Undo: supabase/rollback/1594_procure_price_history_down.sql

create or replace function procure.price_history(p_tenant uuid, p_items jsonb)
returns json
language plpgsql
stable security definer
set search_path to ''
as $$
declare
  ids uuid[];
  result json;
begin
  perform procure.require_read(p_tenant);
  if jsonb_typeof(p_items) is distinct from 'array' then return '[]'::json; end if;
  select array_agg(distinct x::uuid) into ids
  from jsonb_array_elements_text(p_items) x
  where procure.is_uuid(x);
  if ids is null then return '[]'::json; end if;
  if array_length(ids, 1) > 100 then raise exception 'Ask for 100 items or fewer at a time'; end if;

  with buys as (
    -- Orders that were really placed: not drafts, not waiting, not turned down or cancelled.
    -- Prices are turned into the company's own currency with the order's exchange rate.
    select (l->>'item_id')::uuid as item_id, p.vendor_id, v.name as vendor, p.po_number, p.order_date,
      round((l->>'unit_price')::numeric * coalesce(nullif(p.exchange_rate, 0), 1), 4) as price,
      (l->>'quantity')::numeric as quantity
    from accounting.purchase_orders p
    cross join lateral jsonb_array_elements(case when jsonb_typeof(p.line_items) = 'array' then p.line_items else '[]'::jsonb end) l
    left join accounting.vendors v on v.id = p.vendor_id and v.tenant_id = p_tenant
    where p.tenant_id = p_tenant
      and p.status not in ('draft', 'pending', 'rejected', 'cancelled')
      and procure.is_uuid(l->>'item_id') and (l->>'item_id')::uuid = any(ids)
      and coalesce(l->>'unit_price', '') ~ '^\d+(\.\d+)?$'
      and coalesce(l->>'quantity', '') ~ '^\d+(\.\d+)?$'
      and (l->>'unit_price')::numeric > 0
  ), last_buy as (
    select distinct on (item_id) * from buys order by item_id, order_date desc, po_number desc
  ), best_buy as (
    select distinct on (item_id) * from buys where order_date >= current_date - 365
    order by item_id, price, order_date desc
  ), year_avg as (
    select item_id, round(sum(price * quantity) / nullif(sum(quantity), 0), 4) as avg_price, count(*) as orders
    from buys where order_date >= current_date - 365 group by item_id
  ), per_vendor as (
    select distinct on (item_id, vendor_id) item_id, vendor_id, vendor, price, order_date, po_number
    from buys where vendor_id is not null order by item_id, vendor_id, order_date desc, po_number desc
  ), counts as (
    select item_id, count(*) as orders from buys group by item_id
  )
  select coalesce(json_agg(json_build_object(
      'item_id', lb.item_id,
      'orders', c.orders,
      'last', json_build_object('price', lb.price, 'vendor_id', lb.vendor_id, 'vendor', lb.vendor, 'date', lb.order_date, 'po_number', lb.po_number),
      'year_orders', coalesce(ya.orders, 0),
      'year_avg', ya.avg_price,
      'year_best', case when bb.item_id is null then null
        else json_build_object('price', bb.price, 'vendor_id', bb.vendor_id, 'vendor', bb.vendor, 'date', bb.order_date, 'po_number', bb.po_number) end,
      'by_vendor', (select coalesce(json_agg(json_build_object('vendor_id', pv.vendor_id, 'vendor', pv.vendor, 'price', pv.price,
          'date', pv.order_date, 'po_number', pv.po_number) order by pv.price), '[]'::json)
        from per_vendor pv where pv.item_id = lb.item_id)
    ) order by lb.item_id), '[]'::json)
  into result
  from last_buy lb
  join counts c on c.item_id = lb.item_id
  left join year_avg ya on ya.item_id = lb.item_id
  left join best_buy bb on bb.item_id = lb.item_id;

  return result;
end;
$$;

revoke all on function procure.price_history(uuid, jsonb) from public, anon;
grant execute on function procure.price_history(uuid, jsonb) to authenticated;

notify pgrst, 'reload schema';
