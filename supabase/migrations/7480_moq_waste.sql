-- 7480 Minimum Order Waste (innovation #189).
--
-- A supplier minimum (minimum order quantity) or a fixed pack size makes you buy more of an item than you need. The extra
-- sits on the shelf as cash until it sells. This shows, per item, how much each order is forced above need, how much of the
-- last purchase is still sitting above the normal stock level because of it, the cash tied up, the days of extra cover and
-- the yearly cost of carrying it. Report only: it never changes items, suppliers or orders.
--
-- Reused, not rebuilt:
--   procure.item_plan (smart reorder engine, 1595 / 5341)  daily demand, reorder point, order-up-to level, EOQ, order method,
--                                                          unit cost, supplier, and the item's own min_order_qty and pack_size
--                                                          (procure.item_plans), so "need" means the same as on Smart reorder
--   procure._purchase_prices (5330)                       the last purchase of each item (approved/billed POs, direct bills)
--   procure.cfg().holding_rate_pct                        the company's yearly cost of holding stock
--   Same people as smart reorder: owners, admins and accountants.
-- Not duplicated: Order Combiner (6130, build/order-combiner) handles supplier minimum ORDER VALUE across items; this handles the
-- per-item minimum quantity and pack size. Stock Cover (6610) shows days of stock for every item; this only the part a supplier
-- minimum forced on you. Cash Unlock (5630) ranks slow stock in general.
--
-- Rules, no AI:
--   Need per order     the order the item would get with no minimum: EOQ when the item orders by EOQ, else order-up-to minus
--                      reorder point (one review cycle of demand); at least 1
--   Forced order       need raised to min_order_qty, then rounded up to the pack size (exactly what item_plan does)
--   Overbuy per order  forced - need (only items where this is above 0 are looked at)
--   Bought above need  last purchase in the last 365 days, capped at the forced order (anything above that was a choice),
--                      minus need
--   Still sitting      stock on hand above the order-up-to level, capped at "bought above need"
--   Cash tied up       still sitting x unit cost; extra cover days = still sitting / daily demand;
--                      carrying cost a year = cash tied up x holding rate
--   Status             tied_up (cash tied up > 0), used_up (overbuy, but the extra has already sold), not_bought (no purchase
--                      in a year). Items whose minimum is at or below need never show.

create or replace function procure.mw7480_role(p_tenant uuid)
returns void language plpgsql stable security definer set search_path to '' as $$
begin
  if not exists (select 1 from public.tenant_members t where t.tenant_id = p_tenant and t.user_id = (select auth.uid())
                 and t.role in ('owner', 'admin', 'accountant')) then
    raise exception 'Only owners, admins and accountants can see minimum order waste' using errcode = '42501';
  end if;
end $$;

-- One row per item that has a supplier minimum or pack size forcing orders above need
create or replace function procure.mw7480_items(p_tenant uuid)
returns table (item_id uuid, sku text, name text, vendor_id uuid, unit_cost numeric, daily numeric, on_hand numeric,
               order_up_to numeric, need numeric, min_qty numeric, pack numeric, forced numeric, overbuy numeric,
               last_qty numeric, last_on date, above_need numeric, sitting numeric)
language sql stable security definer set search_path to '' as $$
  with p as (
    select procure.item_plan(p_tenant, ip.item_id) j, ip.min_order_qty, ip.pack_size
    from procure.item_plans ip join inventory.items i on i.id = ip.item_id and i.tenant_id = p_tenant
    where ip.tenant_id = p_tenant and (coalesce(ip.min_order_qty, 0) > 0 or coalesce(ip.pack_size, 0) > 1)
  ), x as (
    select (j->>'item_id')::uuid id, j->>'sku' sku, j->>'name' nm, nullif(j->>'vendor_id', '')::uuid vid,
           coalesce((j->>'unit_cost')::numeric, 0) cost, coalesce((j->>'daily_demand')::numeric, 0) daily,
           coalesce((j->>'on_hand')::numeric, 0) oh, coalesce((j->>'reorder_point')::numeric, 0) rop,
           coalesce((j->>'order_up_to')::numeric, 0) upto, nullif(j->>'eoq', '')::numeric eoq, j->>'order_method' method,
           coalesce(p.min_order_qty, 0)::numeric minq, greatest(coalesce(p.pack_size, 1), 1)::numeric pk
    from p where j is not null and j->>'status' is distinct from 'no_history'
  ), y as (
    select x.*, greatest(case when method = 'eoq' and eoq is not null then eoq else upto - rop end, 1) nd from x
    where cost > 0 and daily > 0
  ), z as (
    select y.*, ceil(greatest(nd, minq) / pk) * pk frc from y
  ), lb as (
    select distinct on (pp.item_id) pp.item_id, pp.qty, pp.bought_on
    from procure._purchase_prices(p_tenant) pp
    where pp.bought_on >= current_date - 365 and pp.item_id in (select id from z)
    order by pp.item_id, pp.bought_on desc, pp.qty desc
  )
  select z.id, z.sku, z.nm, z.vid, z.cost, z.daily, z.oh, z.upto, z.nd, z.minq, z.pk, z.frc, z.frc - z.nd,
         lb.qty, lb.bought_on,
         greatest(least(coalesce(lb.qty, 0), z.frc) - z.nd, 0),
         least(greatest(z.oh - z.upto, 0), greatest(least(coalesce(lb.qty, 0), z.frc) - z.nd, 0))
  from z left join lb on lb.item_id = z.id
  where z.frc > z.nd
$$;

-- The whole answer for one company. No role check: callers are moq_waste (checks) and the daily job.
create or replace function procure.mw7480_build(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare
  v_hold numeric := (procure.cfg(p_tenant)).holding_rate_pct;
  v_cur text := coalesce(accounting.base_currency(p_tenant), 'USD');
  v_rows jsonb;
begin
  with r as (
    select it.*, round(it.sitting * it.unit_cost, 2) tied, round(it.sitting / it.daily, 0) extra_days,
           round(it.sitting * it.unit_cost * v_hold / 100, 2) carry,
           case when it.last_qty is null then 'not_bought' when it.sitting > 0 then 'tied_up' else 'used_up' end status
    from procure.mw7480_items(p_tenant) it
  )
  select coalesce(jsonb_agg(jsonb_build_object(
      'item_id', r.item_id, 'sku', r.sku, 'name', r.name, 'vendor_id', r.vendor_id,
      'vendor', (select v.name from accounting.vendors v where v.id = r.vendor_id and v.tenant_id = p_tenant),
      'status', r.status, 'unit_cost', r.unit_cost, 'daily_demand', r.daily,
      'need', r.need, 'min_order_qty', nullif(r.min_qty, 0), 'pack_size', nullif(r.pack, 1), 'forced', r.forced,
      'overbuy_per_order', r.overbuy, 'overbuy_value_per_order', round(r.overbuy * r.unit_cost, 2),
      'last_qty', r.last_qty, 'last_bought_on', r.last_on, 'bought_above_need', r.above_need,
      'still_sitting', r.sitting, 'cash_tied', r.tied, 'extra_days', r.extra_days, 'carry_cost_year', r.carry,
      'sentence', case r.status
        when 'tied_up' then format('You need about %s per order but the supplier minimum makes it %s. %s extra are still on the shelf: %s tied up, about %s days of extra stock, costing about %s a year to hold. Ask for a smaller minimum or buy this item less often from a supplier with no minimum.',
            r.need, r.forced, r.sitting, to_char(r.tied, 'FM999,999,999,990.00'), r.extra_days, to_char(r.carry, 'FM999,999,999,990.00'))
        when 'used_up' then format('Each order is %s above need because of the minimum (%s instead of %s), but the extra from the last order has already sold.',
            r.overbuy, r.forced, r.need)
        else format('Each order would be %s above need because of the minimum (%s instead of %s). No purchase in the last year.',
            r.overbuy, r.forced, r.need) end
    ) order by r.tied desc, r.overbuy * r.unit_cost desc, r.name), '[]'::jsonb)
  into v_rows from r;

  return jsonb_build_object(
    'currency', v_cur, 'holding_rate_pct', v_hold, 'items', v_rows,
    'items_count', jsonb_array_length(v_rows),
    'tied_count', (select count(*) from jsonb_array_elements(v_rows) x where x->>'status' = 'tied_up'),
    'cash_tied_total', (select coalesce(sum((x->>'cash_tied')::numeric), 0) from jsonb_array_elements(v_rows) x),
    'carry_cost_total', (select coalesce(sum((x->>'carry_cost_year')::numeric), 0) from jsonb_array_elements(v_rows) x),
    'overbuy_per_cycle_total', (select coalesce(sum((x->>'overbuy_value_per_order')::numeric), 0) from jsonb_array_elements(v_rows) x));
end $$;

-- What the card calls
create or replace function procure.moq_waste(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
begin
  perform procure.mw7480_role(p_tenant);
  return procure.mw7480_build(p_tenant);
end $$;

-- Daily: tell owners once a month per item when a supplier minimum has cash tied up. Only companies with minimums or packs set.
create or replace function procure.mw7480_notify_all()
returns int language plpgsql volatile security definer set search_path to '' as $$
declare t uuid; g jsonb; v jsonb; n int := 0; v_month text := to_char(current_date, 'YYYY-MM');
begin
  for t in select distinct ip.tenant_id from procure.item_plans ip
            where coalesce(ip.min_order_qty, 0) > 0 or coalesce(ip.pack_size, 0) > 1 loop
    begin
      g := procure.mw7480_build(t);
      for v in select x from jsonb_array_elements(g->'items') x
                where x->>'status' = 'tied_up' and (x->>'cash_tied')::numeric > 0
                order by (x->>'cash_tied')::numeric desc limit 3 loop
        insert into crm.notifications (tenant_id, user_id, title, body, link, dedupe_key, category)
        select t, m.user_id, left('Supplier minimum has cash tied up in ' || coalesce(v->>'name', 'an item'), 200), left(v->>'sentence', 2000),
               '/dashboard/inventory/smart-reorder#moq-waste', 'moqwaste:' || (v->>'item_id') || ':' || v_month, 'insights'
          from public.tenant_members m where m.tenant_id = t and m.role = 'owner'
        on conflict do nothing;
        n := n + 1;
      end loop;
    exception when others then
      raise warning 'minimum order waste % failed: %', t, sqlerrm;
    end;
  end loop;
  return n;
end $$;

revoke all on function procure.mw7480_role(uuid), procure.mw7480_items(uuid), procure.mw7480_build(uuid),
  procure.mw7480_notify_all() from public, anon, authenticated;
revoke all on function procure.moq_waste(uuid) from public, anon;
grant execute on function procure.moq_waste(uuid) to authenticated;

select cron.schedule('moq-waste-daily', '54 15 * * *', 'select procure.mw7480_notify_all()')
 where not exists (select 1 from cron.job where jobname = 'moq-waste-daily');
