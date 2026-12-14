-- 5401 Price creep folded into wave 4's Supplier price rises (Inventory, 5330)
-- procure.price_creep (5330) already covers stock items from purchase orders and bills. This adds
-- p_services_only to analytics.price_creep (5400): when true it skips lines that name a stock item, so the
-- Inventory screen can show rises on everything else (services, contracts, supplies booked to expense)
-- without listing a stock item twice. The old three-argument version is dropped so calls are not ambiguous.

drop function if exists analytics.price_creep(uuid, int, numeric);

create or replace function analytics.price_creep(p_tenant uuid, p_months int default 12, p_min_pct numeric default 3, p_services_only boolean default false)
returns jsonb
language plpgsql
stable security definer
set search_path to ''
as $$
declare
  v_role text := analytics.ceo_role(p_tenant);
  v_from date;
  v_items jsonb;
begin
  if p_months is null or p_months not between 3 and 60 then
    raise exception 'Look back between 3 and 60 months' using errcode = '22023';
  end if;
  if p_min_pct is null or p_min_pct not between 0 and 100 then
    raise exception 'Pick a rise threshold between 0%% and 100%%' using errcode = '22023';
  end if;
  v_from := current_date - (p_months || ' months')::interval;

  with lines as (
    select b.vendor_id, b.id bill_id, b.bill_number, b.bill_date,
           coalesce(nullif(x->>'item_id', ''), lower(regexp_replace(btrim(x->>'description'), '\s+', ' ', 'g'))) item_key,
           coalesce(nullif(btrim(x->>'description'), ''), it.name) label,
           greatest(coalesce(nullif(x->>'quantity', '')::numeric, 1), 0.0001) qty,
           (x->>'amount')::numeric * coalesce(nullif(b.exchange_rate, 0), 1) line_total
    from accounting.bills b
    cross join lateral jsonb_array_elements(case when jsonb_typeof(b.line_items) = 'array' then b.line_items else '[]'::jsonb end) x
    left join inventory.items it on it.id::text = x->>'item_id' and it.tenant_id = b.tenant_id
    where b.tenant_id = p_tenant and b.bill_date >= v_from and b.vendor_id is not null
      and coalesce(b.status, '') not in ('void', 'cancelled', 'draft')
      and coalesce(x->>'amount', '') ~ '^-?[0-9]+(\.[0-9]+)?$'
      and coalesce(x->>'quantity', '1') ~ '^[0-9]+(\.[0-9]+)?$'
      and coalesce(nullif(x->>'item_id', ''), btrim(x->>'description'), '') <> ''
      and (not coalesce(p_services_only, false) or coalesce(x->>'item_id', '') = '')
  ), priced as (
    select *, round(line_total / qty, 4) unit,
           row_number() over (partition by vendor_id, item_key order by bill_date, bill_id) rn_first,
           row_number() over (partition by vendor_id, item_key order by bill_date desc, bill_id desc) rn_last
    from lines where line_total > 0
  ), per_item as (
    select vendor_id, item_key,
           max(label) filter (where rn_last = 1) label,
           count(distinct bill_id) bills,
           max(unit) filter (where rn_first = 1) first_unit,
           max(bill_date) filter (where rn_first = 1) first_date,
           max(unit) filter (where rn_last = 1) last_unit,
           max(bill_date) filter (where rn_last = 1) last_date,
           max(bill_number) filter (where rn_last = 1) last_bill,
           sum(qty) qty_in_window
    from priced group by vendor_id, item_key
    having count(distinct bill_id) >= 2
  ), extra as (
    select p.vendor_id, p.item_key,
           sum(greatest(p.unit - i.first_unit, 0) * p.qty) extra_so_far
    from priced p join per_item i using (vendor_id, item_key)
    group by p.vendor_id, p.item_key
  ), best as (
    select item_key, min(unit) best_unit from priced group by item_key
  ), best_vendor as (
    select distinct on (p.item_key) p.item_key, v.name best_vendor
    from priced p join best b on b.item_key = p.item_key and p.unit = b.best_unit
    left join accounting.vendors v on v.id = p.vendor_id
    order by p.item_key, p.bill_date desc
  ), flagged as (
    select i.*, e.extra_so_far, b.best_unit, bv.best_vendor, v.name vendor_name, v.email vendor_email,
           round((i.last_unit - i.first_unit) / nullif(i.first_unit, 0) * 100, 1) rise_pct,
           round((i.last_unit - i.first_unit) * i.qty_in_window * 12.0 / p_months, 2) next_year
    from per_item i
    join extra e using (vendor_id, item_key)
    join best b using (item_key)
    left join best_vendor bv using (item_key)
    left join accounting.vendors v on v.id = i.vendor_id
    where i.first_unit > 0 and (i.last_unit - i.first_unit) / i.first_unit * 100 >= p_min_pct
  )
  select coalesce(jsonb_agg(jsonb_build_object(
           'vendor_id', vendor_id, 'vendor', coalesce(vendor_name, 'Unnamed supplier'), 'vendor_email', vendor_email,
           'item', coalesce(label, item_key), 'bills', bills,
           'first_unit', first_unit, 'first_date', first_date,
           'last_unit', last_unit, 'last_date', last_date, 'last_bill', last_bill,
           'rise_pct', rise_pct, 'extra_so_far', round(extra_so_far, 2), 'next_year', next_year,
           'best_unit', best_unit, 'best_vendor', best_vendor)
         order by next_year desc), '[]'::jsonb)
    into v_items
  from (select * from flagged order by next_year desc limit 100) f;

  return jsonb_build_object(
    'role', v_role,
    'base', accounting.base_currency(p_tenant),
    'from', v_from,
    'months', p_months,
    'min_pct', p_min_pct,
    'items', v_items,
    'total_so_far', (select coalesce(sum((e->>'extra_so_far')::numeric), 0) from jsonb_array_elements(v_items) e),
    'total_next_year', (select coalesce(sum((e->>'next_year')::numeric), 0) from jsonb_array_elements(v_items) e),
    'suppliers', (select count(distinct e->>'vendor_id') from jsonb_array_elements(v_items) e)
  );
end $$;

revoke all on function analytics.price_creep(uuid, int, numeric, boolean) from public, anon;
grant execute on function analytics.price_creep(uuid, int, numeric, boolean) to authenticated;
