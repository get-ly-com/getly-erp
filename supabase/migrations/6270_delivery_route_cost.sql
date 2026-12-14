-- 6270 Delivery route cost.
--
-- Does the delivery fee the shop charges cover what delivery costs? Per order and per area (city), for orders sent in the last
-- N days (default 90), plus what the free-delivery threshold costs.
--
-- What is reused (nothing new is invented):
--   fee charged   commerce.orders.shipping (0 when shipping_refunded), the same field the shop profit view (1519) counts as revenue.
--   actual cost   commerce.shipments.courier_fee (courier booking, 1517), summed over the order's shipments that were not
--                 cancelled (a returned parcel still cost money).
--   area          commerce.orders.city, else the first part of the postcode, else the country.
--   threshold     commerce.settings.free_shipping_over (the shop's free-delivery limit) against subtotal - discount.
-- An order counts as sent when it has a shipped time or a shipment that is not cancelled. Cancelled orders and orders still
-- waiting to ship are left out (the cost has not happened yet). Only orders in the shop's own currency are added up; the rest
-- are counted and reported, not converted.
--
-- Where the cost is not recorded (courier_fee is 0 or there is no shipment), the order uses, in this order:
--   1. the owner's default for that area       (commerce.delivery_cost_defaults, area = lower-case city)
--   2. the owner's default for the whole shop  (commerce.delivery_cost_defaults, area = '')
--   3. the average real courier fee of the other orders in the same period
--   4. nothing: the order is counted as "cost unknown" and left out of the gap.
-- Each answer says how many orders used a real fee and how many used a default, so thin data is never hidden.
-- The shop's own vans and fuel (field.vehicles, field.fuel_logs) belong to field-service technicians, not to shop orders, so
-- they are not used here; an owner who delivers in their own van sets a default cost per delivery instead.
-- Rules only, no AI. Owners, admins and accountants (analytics.ceo_role) read; owners and admins change defaults.

create table if not exists commerce.delivery_cost_defaults (
  tenant_id  uuid not null references public.tenants(id) on delete cascade,
  area       text not null default '' check (area = lower(btrim(area)) and length(area) <= 80),  -- '' = the whole shop
  cost       numeric(12,2) not null check (cost >= 0 and cost <= 1000000),
  updated_by uuid,
  updated_at timestamptz not null default now(),
  primary key (tenant_id, area)
);
alter table commerce.delivery_cost_defaults enable row level security;
revoke all on commerce.delivery_cost_defaults from public, anon, authenticated;

-- The whole answer for one company. No role check: callers are delivery_cost (checks) and the monthly job.
create or replace function analytics.drc_build(p_tenant uuid, p_days int default 90, p_today date default current_date)
returns jsonb language plpgsql volatile security definer set search_path to '' as $$
declare
  v_days int := least(greatest(coalesce(p_days, 90), 7), 365);
  v_from date := p_today - (least(greatest(coalesce(p_days, 90), 7), 365) - 1);
  v_min constant int := 5;                    -- fewest orders before an area gets a verdict
  v_cur text; v_free numeric; v_company numeric; v_avg numeric;
  v_tot jsonb; v_areas jsonb; v_thr jsonb; v_defaults jsonb;
  v_orders int; v_known int; v_gap numeric; v_loss_n int; v_loss_sum numeric; v_sentence text; v_status text; v_basis text;
begin
  select s.currency, s.free_shipping_over into v_cur, v_free from commerce.settings_or_default(p_tenant) s;
  v_cur := coalesce(v_cur, 'USD');
  select d.cost into v_company from commerce.delivery_cost_defaults d where d.tenant_id = p_tenant and d.area = '';

  if to_regclass('pg_temp.dc_ord') is null then
    create temporary table dc_ord (
      akey text, aname text, same_cur boolean, fee numeric, is_free boolean, basket numeric, actual numeric, cost numeric, basis text
    ) on commit drop;
  else
    truncate pg_temp.dc_ord;
  end if;

  insert into pg_temp.dc_ord (akey, aname, same_cur, fee, is_free, basket, actual)
  select lower(btrim(x.area)), x.area, o.currency = v_cur,
         case when o.shipping_refunded then 0 else greatest(o.shipping, 0) end,
         o.shipping <= 0,
         greatest(o.subtotal - o.discount, 0),
         (select coalesce(sum(sh.courier_fee), 0) from commerce.shipments sh
           where sh.order_id = o.id and sh.tenant_id = p_tenant and sh.status <> 'cancelled')
    from commerce.orders o,
    lateral (select initcap(left(btrim(coalesce(nullif(btrim(o.city), ''), nullif(split_part(btrim(coalesce(o.postcode, '')), ' ', 1), ''),
                                         nullif(btrim(o.country), ''), 'Unknown')), 80)) area) x
   where o.tenant_id = p_tenant and o.status <> 'cancelled'
     and coalesce(o.shipped_at, o.created_at)::date between v_from and p_today
     and (o.shipped_at is not null or exists (select 1 from commerce.shipments sh
            where sh.order_id = o.id and sh.tenant_id = p_tenant and sh.status <> 'cancelled'));

  select avg(actual) into v_avg from pg_temp.dc_ord where same_cur and actual > 0;

  update pg_temp.dc_ord r
     set cost = case when r.actual > 0 then r.actual else coalesce(
                  (select d.cost from commerce.delivery_cost_defaults d where d.tenant_id = p_tenant and d.area = r.akey), v_company, v_avg) end,
         basis = case when r.actual > 0 then 'actual'
                      when exists (select 1 from commerce.delivery_cost_defaults d where d.tenant_id = p_tenant and d.area = r.akey) or v_company is not null then 'default'
                      when v_avg is not null then 'average' else 'unknown' end;

  select count(*) filter (where same_cur), count(*) filter (where same_cur and cost is not null)
    into v_orders, v_known from pg_temp.dc_ord;

  select jsonb_build_object(
      'orders', v_orders, 'orders_with_cost', v_known,
      'orders_actual', count(*) filter (where same_cur and basis = 'actual'),
      'orders_default', count(*) filter (where same_cur and basis = 'default'),
      'orders_average', count(*) filter (where same_cur and basis = 'average'),
      'orders_unknown', count(*) filter (where same_cur and basis = 'unknown'),
      'orders_other_currency', count(*) filter (where not same_cur),
      'fee_charged', round(coalesce(sum(fee) filter (where same_cur and cost is not null), 0), 2),
      'delivery_cost', round(coalesce(sum(cost) filter (where same_cur and cost is not null), 0), 2)),
    coalesce(sum(fee) filter (where same_cur and cost is not null), 0) - coalesce(sum(cost) filter (where same_cur and cost is not null), 0)
    into v_tot, v_gap from pg_temp.dc_ord;

  -- per area, worst first (areas with a verdict before small ones)
  select coalesce(jsonb_agg(to_jsonb(t) order by t.rank_loss, t.gap), '[]'::jsonb),
         count(*) filter (where t.verdict = 'loses'), coalesce(sum(t.gap) filter (where t.verdict = 'loses'), 0)
    into v_areas, v_loss_n, v_loss_sum
    from (
      select a.*, case when a.verdict = 'loses' then 0 when a.verdict = 'few' then 2 else 1 end rank_loss
        from (
          select max(aname) area, akey, count(*)::int orders,
                 count(*) filter (where basis = 'actual')::int real_cost_orders,
                 count(*) filter (where is_free)::int free_orders,
                 round(sum(fee), 2) fee_charged, round(sum(cost), 2) delivery_cost,
                 round(sum(fee) - sum(cost), 2) gap,
                 round((sum(fee) - sum(cost)) / count(*), 2) gap_per_order,
                 round(sum(cost) / count(*), 2) cost_per_order,
                 round(sum(fee) / count(*), 2) fee_per_order,
                 case when sum(fee) - sum(cost) < 0 then ceil(sum(cost) / count(*)) end suggested_fee,
                 case when count(*) < v_min then 'few'
                      when sum(fee) - sum(cost) < 0 then 'loses'
                      when sum(fee) - sum(cost) < 0.1 * sum(cost) then 'thin'
                      else 'covers' end verdict
            from pg_temp.dc_ord where same_cur and cost is not null group by akey
        ) a
    ) t;
  -- keep the card short: worst 12 only
  select coalesce(jsonb_agg(e.v), '[]'::jsonb) into v_areas
    from (select x v from jsonb_array_elements(v_areas) with ordinality f(x, n) where n <= 12 order by n) e;

  -- what the free-delivery limit costs
  select jsonb_build_object(
      'free_over', case when coalesce(v_free, 0) > 0 then v_free end,
      'free_orders', count(*) filter (where is_free),
      'free_cost', round(coalesce(sum(cost) filter (where is_free), 0), 2),
      'free_cost_per_order', round(coalesce(avg(cost) filter (where is_free), 0), 2),
      'free_basket_avg', round(coalesce(avg(basket) filter (where is_free), 0), 2),
      'free_cost_pct_of_basket', case when coalesce(sum(basket) filter (where is_free), 0) > 0
          then round(100 * sum(cost) filter (where is_free) / sum(basket) filter (where is_free), 1) end,
      'paid_orders', count(*) filter (where not is_free),
      'paid_basket_avg', round(coalesce(avg(basket) filter (where not is_free), 0), 2),
      'paid_gap_per_order', round(coalesce(avg(fee - cost) filter (where not is_free), 0), 2),
      'just_over_orders', case when coalesce(v_free, 0) > 0 then count(*) filter (where basket >= v_free and basket < v_free * 1.15) end)
    into v_thr from pg_temp.dc_ord where same_cur and cost is not null;

  select coalesce(jsonb_agg(jsonb_build_object('area', d.area, 'cost', d.cost) order by d.area) filter (where d.area <> ''), '[]'::jsonb)
    into v_defaults from commerce.delivery_cost_defaults d where d.tenant_id = p_tenant;

  v_basis := case when v_known = 0 then 'none'
                  when (v_tot->>'orders_actual')::int = v_known then 'actual'
                  when (v_tot->>'orders_actual')::int = 0 then 'estimated' else 'mixed' end;
  v_status := case when v_orders = 0 then 'no_orders' when v_known = 0 then 'needs_cost' else 'ok' end;

  v_sentence := case v_status
    when 'no_orders' then format('No shipped orders in the last %s days, so there is nothing to measure yet.', v_days)
    when 'needs_cost' then 'No courier fees are recorded yet. Enter what a delivery usually costs you and the gap will be worked out from that.'
    else format('Over %s days you charged %s for delivery and delivery cost %s, %s %s.', v_days,
            to_char((v_tot->>'fee_charged')::numeric, 'FM999,999,999,990'), to_char((v_tot->>'delivery_cost')::numeric, 'FM999,999,999,990'),
            case when v_gap < 0 then 'a loss of' else 'a surplus of' end, to_char(abs(v_gap), 'FM999,999,999,990'))
      || case when v_loss_n > 0 then format(' %s %s lose money on delivery (%s in all).', v_loss_n, case when v_loss_n = 1 then 'area' else 'areas' end, to_char(abs(v_loss_sum), 'FM999,999,999,990')) else '' end
      || case v_basis when 'estimated' then ' Every cost here is your default or an average, not a real courier fee.'
                      when 'mixed' then format(' %s of %s orders use a real courier fee; the rest use your default or an average.', v_tot->>'orders_actual', v_known)
                      else '' end
    end;

  return jsonb_build_object(
    'currency', v_cur, 'days', v_days, 'from', v_from, 'to', p_today, 'status', v_status, 'cost_basis', v_basis,
    'totals', v_tot || jsonb_build_object('gap', round(v_gap, 2), 'gap_per_order', case when v_known > 0 then round(v_gap / v_known, 2) end,
                                          'cost_per_order', case when v_known > 0 then round((v_tot->>'delivery_cost')::numeric / v_known, 2) end,
                                          'min_orders_for_verdict', v_min),
    'areas', v_areas, 'loss_areas', v_loss_n, 'loss_total', round(v_loss_sum, 2),
    'threshold', v_thr,
    'defaults', jsonb_build_object('shop', v_company, 'average_real_fee', round(v_avg, 2), 'areas', v_defaults),
    'sentence', v_sentence);
end $$;

-- What the card calls
create or replace function analytics.delivery_cost(p_tenant uuid, p_days int default 90)
returns jsonb language plpgsql volatile security definer set search_path to '' as $$
begin
  perform analytics.ceo_role(p_tenant);
  return analytics.drc_build(p_tenant, p_days, current_date);
end $$;

-- Owner types what a delivery costs when the courier fee is not recorded. p_area null or '' = the whole shop; p_cost null removes it.
create or replace function analytics.delivery_cost_default_save(p_tenant uuid, p_area text, p_cost numeric)
returns jsonb language plpgsql volatile security definer set search_path to '' as $$
declare v_role text := analytics.ceo_role(p_tenant); v_area text := lower(btrim(coalesce(p_area, '')));
begin
  if v_role not in ('owner', 'admin') then
    raise exception 'Only owners and admins can change delivery cost defaults' using errcode = '42501';
  end if;
  if length(v_area) > 80 then raise exception 'That area name is too long'; end if;
  if p_cost is null then
    delete from commerce.delivery_cost_defaults where tenant_id = p_tenant and area = v_area;
  else
    if p_cost < 0 or p_cost > 1000000 then raise exception 'Enter a cost from 0 to 1,000,000'; end if;
    insert into commerce.delivery_cost_defaults (tenant_id, area, cost, updated_by) values (p_tenant, v_area, round(p_cost, 2), auth.uid())
    on conflict (tenant_id, area) do update set cost = excluded.cost, updated_by = excluded.updated_by, updated_at = now();
  end if;
  return analytics.drc_build(p_tenant, 90, current_date);
end $$;

-- Monthly: tell the owners once a month when delivery loses money. Skips companies running only on guesses.
create or replace function analytics.delivery_cost_notify_all()
returns int language plpgsql volatile security definer set search_path to '' as $$
declare t record; g jsonb; n int := 0; v_key text := to_char(current_date, 'YYYY-MM');
begin
  for t in
    select distinct o.tenant_id from commerce.orders o
     where o.shipped_at >= now() - interval '90 days'
       and exists (select 1 from public.tenant_members m where m.tenant_id = o.tenant_id and m.role = 'owner')
  loop
    begin
      g := analytics.drc_build(t.tenant_id, 90, current_date);
      if g->>'status' = 'ok' and ((g->>'loss_areas')::int > 0 or (g->'totals'->>'gap')::numeric < 0) then
        insert into crm.notifications (tenant_id, user_id, title, body, link, dedupe_key, category)
        select t.tenant_id, m.user_id,
               case when (g->>'loss_areas')::int > 0 then 'Delivery loses money in ' || (g->>'loss_areas') || ' area(s)' else 'Delivery costs more than you charge' end,
               g->>'sentence', '/dashboard/shop/shipping#delivery-cost', 'delivery-cost:' || v_key, 'insights'
          from public.tenant_members m where m.tenant_id = t.tenant_id and m.role = 'owner'
        on conflict do nothing;
        n := n + 1;
      end if;
    exception when others then
      null; -- one company's broken data must not stop the others
    end;
  end loop;
  return n;
end $$;

revoke all on function analytics.drc_build(uuid, int, date), analytics.delivery_cost_notify_all() from public, anon, authenticated;
revoke all on function analytics.delivery_cost(uuid, int), analytics.delivery_cost_default_save(uuid, text, numeric) from public, anon;
grant execute on function analytics.delivery_cost(uuid, int), analytics.delivery_cost_default_save(uuid, text, numeric) to authenticated;

select cron.schedule('delivery-cost-monthly', '44 9 1 * *', 'select analytics.delivery_cost_notify_all()')
 where not exists (select 1 from cron.job where jobname = 'delivery-cost-monthly');
