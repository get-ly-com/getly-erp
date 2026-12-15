-- 7010 Freight Cost Share.
--
-- "How much of each order goes to the courier, and which orders did delivery turn from a profit into a loss?"
-- The shipping screen (commerce.courier_data) shows each courier fee one parcel at a time. Channel profit (6040) counts
-- shipping CHARGED as sales but never the courier fee paid; small order cost (6680) uses one flat handling cost per invoice;
-- the order combiner (6130) is about delivery charged by SUPPLIERS on purchases. None of them sets the real courier fee
-- against the order it carried. This does, for shop and till orders that were sent with a courier.
--
-- Inputs (nothing new):
--   orders        commerce.orders, not cancelled, placed in the last p_days (default 90), with at least one shipment
--   freight cost  commerce.shipments.courier_fee of the order's shipments that went out (booked, delivered, returned).
--                 Cancelled shipments are left out. A returned parcel keeps its fee: the courier was still paid.
--   charged       commerce.orders.shipping (what the customer paid for delivery); 0 if shipping_refunded
--   net sales     subtotal - discount - loyalty points used - money refunded (the 6040 channel profit rule)
--   cost of goods the 6040 / 1519 rule: stock cost booked against the order's invoice (inventory.movements, sales are negative
--                 changes) less stock put back by refunds; if none, quantity kept x the item's average cost.
--                 Orders with no known cost of goods are shown but never called "freight ate the margin".
-- Amounts are in the order's own currency, as on the shipping screen and in 6040.
-- Rules, no AI:
--   freight share           = freight cost / (net sales + charged)
--   goods margin            = net sales - cost of goods
--   margin after freight    = goods margin + charged - freight cost
--   FREIGHT ATE THE MARGIN  = goods margin > 0, and margin after freight < 0 (cost of goods known)
--   HEAVY FREIGHT           = freight share >= 15% (fs7010_heavy_pct), and not already "ate the margin"
-- Owners, admins and accountants (analytics.ceo_role), like the CEO view and channel profit.

create or replace function analytics.fs7010_heavy_pct()
returns numeric language sql immutable set search_path to '' as $$ select 15::numeric $$;

-- One row per shipped order in the window
create or replace function analytics.fs7010_orders(p_tenant uuid, p_from date, p_to date)
returns table (order_id uuid, number int, placed date, channel text, customer text, currency text, couriers text,
               parcels int, net_sales numeric, charged numeric, freight numeric, cogs numeric, cost_known boolean)
language sql stable security definer set search_path to '' as $$
  with sh as (
    select s.order_id, sum(s.courier_fee) fee, count(*)::int n, string_agg(distinct c.name, ', ') couriers
      from commerce.shipments s
      left join commerce.couriers c on c.id = s.courier_id and c.tenant_id = p_tenant
     where s.tenant_id = p_tenant and s.status in ('booked', 'delivered', 'returned')
     group by s.order_id
  )
  select o.id, o.number, o.created_at::date, o.channel, o.customer_name, o.currency, sh.couriers, sh.n,
         coalesce(o.subtotal, 0) - coalesce(o.discount, 0) - coalesce(o.points_value, 0) - coalesce(o.refunded, 0),
         case when o.shipping_refunded then 0 else coalesce(o.shipping, 0) end,
         coalesce(sh.fee, 0),
         case when coalesce(mv.cost, 0) > 0 then greatest(mv.cost - coalesce(rs.sc, 0), 0) else coalesce(est.cost, 0) end,
         coalesce(mv.cost, 0) > 0 or coalesce(est.cost, 0) > 0
    from commerce.orders o
    join sh on sh.order_id = o.id
    left join lateral (
      select sum(abs(mm.cost)) cost from inventory.movements mm
       where o.invoice_id is not null and mm.tenant_id = p_tenant and mm.invoice_id = o.invoice_id and mm.change < 0) mv on true
    left join lateral (
      select sum((l.quantity - l.returned) * coalesce(i.avg_cost, 0)) cost
        from commerce.order_lines l join inventory.items i on i.id = l.item_id
       where l.order_id = o.id and l.tenant_id = p_tenant) est on true
    left join lateral (
      select sum(r.stock_cost) filter (where r.restocked) sc from commerce.refunds r
       where r.order_id = o.id and r.tenant_id = p_tenant) rs on true
   where o.tenant_id = p_tenant and o.status <> 'cancelled'
     and o.created_at >= p_from and o.created_at < p_to + 1
$$;

-- The whole answer for one company. No role check: callers are freight_share (checks) and the daily job.
create or replace function analytics.fs7010_build(p_tenant uuid, p_days int default 90, p_today date default current_date)
returns jsonb language plpgsql volatile security definer set search_path to '' as $$
declare
  v_days int := least(greatest(coalesce(p_days, 90), 7), 365);
  v_from date := p_today - v_days + 1;
  v_heavy numeric := analytics.fs7010_heavy_pct();
  v_sum jsonb; v_cour jsonb; v_chan jsonb; v_list jsonb; v_cur text; v_sentence text;
  v_orders int; v_ate int; v_heavyn int; v_freight numeric; v_charged numeric; v_value numeric; v_lost numeric;
begin
  if to_regclass('pg_temp.fs7010_tmp') is null then
  create temp table fs7010_tmp (
    order_id uuid, number int, placed date, channel text, customer text, currency text, couriers text, parcels int,
    net_sales numeric, charged numeric, freight numeric, cogs numeric, cost_known boolean,
    value numeric, share numeric, goods_margin numeric, after_freight numeric, flag text) on commit drop;
  end if;
  truncate fs7010_tmp;
  insert into fs7010_tmp
  select r.*, r.net_sales + r.charged,
         case when r.net_sales + r.charged > 0 then round(100 * r.freight / (r.net_sales + r.charged), 1) end,
         r.net_sales - r.cogs, r.net_sales - r.cogs + r.charged - r.freight,
         case
           when r.cost_known and r.net_sales - r.cogs > 0 and r.net_sales - r.cogs + r.charged - r.freight < 0 then 'ate_margin'
           when r.net_sales + r.charged > 0 and 100 * r.freight / (r.net_sales + r.charged) >= v_heavy then 'heavy'
           else 'ok' end
    from analytics.fs7010_orders(p_tenant, v_from, p_today) r;

  select count(*), count(*) filter (where flag = 'ate_margin'), count(*) filter (where flag = 'heavy'),
         coalesce(sum(freight), 0), coalesce(sum(charged), 0), coalesce(sum(value), 0),
         coalesce(sum(-after_freight) filter (where flag = 'ate_margin'), 0)
    into v_orders, v_ate, v_heavyn, v_freight, v_charged, v_value, v_lost
    from fs7010_tmp;

  select coalesce(jsonb_agg(jsonb_build_object('courier', x.k, 'orders', x.n, 'freight', round(x.f, 2), 'charged', round(x.c, 2),
           'share_pct', case when x.v > 0 then round(100 * x.f / x.v, 1) end, 'ate_margin', x.a) order by x.f desc), '[]'::jsonb)
    into v_cour
    from (select coalesce(couriers, 'Unknown courier') k, count(*)::int n, sum(freight) f, sum(charged) c, sum(value) v,
                 count(*) filter (where flag = 'ate_margin')::int a
            from fs7010_tmp group by 1) x;

  select coalesce(jsonb_agg(jsonb_build_object('channel', x.k, 'orders', x.n, 'freight', round(x.f, 2), 'charged', round(x.c, 2),
           'share_pct', case when x.v > 0 then round(100 * x.f / x.v, 1) end, 'ate_margin', x.a) order by x.f desc), '[]'::jsonb)
    into v_chan
    from (select case when channel = 'pos' then 'Till' else 'Online shop' end k, count(*)::int n, sum(freight) f, sum(charged) c,
                 sum(value) v, count(*) filter (where flag = 'ate_margin')::int a
            from fs7010_tmp group by 1) x;

  select coalesce(jsonb_agg(jsonb_build_object('order_id', t.order_id, 'number', t.number, 'placed', t.placed, 'customer', t.customer,
           'currency', t.currency, 'courier', t.couriers, 'parcels', t.parcels, 'value', round(t.value, 2), 'charged', round(t.charged, 2),
           'freight', round(t.freight, 2), 'share_pct', t.share, 'goods_margin', round(t.goods_margin, 2),
           'after_freight', round(t.after_freight, 2), 'flag', t.flag)
           order by (t.flag = 'ate_margin') desc, t.after_freight, t.share desc nulls last), '[]'::jsonb)
    into v_list
    from (select * from fs7010_tmp where flag <> 'ok' order by (flag = 'ate_margin') desc, after_freight, share desc nulls last limit 25) t;

  v_cur := coalesce(accounting.base_currency(p_tenant), 'USD');
  v_sentence := case
    when v_orders = 0 then format('No orders went out with a courier in the last %s days.', v_days)
    else format('Delivery cost %s on %s shipped %s in the last %s days, %s%% of what those orders were worth; customers paid %s of it.',
                to_char(v_freight, 'FM999,999,999,990'), v_orders, case when v_orders = 1 then 'order' else 'orders' end, v_days,
                case when v_value > 0 then round(100 * v_freight / v_value, 1)::text else '-' end,
                to_char(v_charged, 'FM999,999,999,990'))
      || case when v_ate > 0 then format(' On %s %s the courier fee turned a profit into a loss (%s lost).', v_ate,
                case when v_ate = 1 then 'order' else 'orders' end, to_char(v_lost, 'FM999,999,999,990')) else '' end
  end;

  return jsonb_build_object(
    'currency', v_cur, 'days', v_days, 'from', v_from, 'to', p_today, 'heavy_pct', v_heavy,
    'orders', v_orders, 'freight', round(v_freight, 2), 'charged', round(v_charged, 2), 'net_freight', round(v_freight - v_charged, 2),
    'order_value', round(v_value, 2), 'share_pct', case when v_value > 0 then round(100 * v_freight / v_value, 1) end,
    'recovered_pct', case when v_freight > 0 then round(100 * v_charged / v_freight, 1) end,
    'ate_margin', v_ate, 'heavy', v_heavyn, 'margin_lost', round(v_lost, 2),
    'by_courier', v_cour, 'by_channel', v_chan, 'orders_to_check', v_list, 'sentence', v_sentence);
end $$;

-- What the card calls
create or replace function analytics.freight_share(p_tenant uuid, p_days int default 90)
returns jsonb language plpgsql volatile security definer set search_path to '' as $$
begin
  perform analytics.ceo_role(p_tenant);
  return analytics.fs7010_build(p_tenant, p_days, current_date);
end $$;

-- Daily: tell the owners once a month when 3 or more orders in the last 30 days lost money to the courier fee.
create or replace function analytics.fs7010_notify_all()
returns int language plpgsql volatile security definer set search_path to '' as $$
declare t record; g jsonb; n int := 0; v_key text := to_char(current_date, 'YYYY-MM');
begin
  for t in
    select distinct s.tenant_id from commerce.shipments s
     where s.created_at >= current_date - 30 and s.courier_fee > 0
       and exists (select 1 from public.tenant_members o where o.tenant_id = s.tenant_id and o.role = 'owner')
  loop
    begin
      g := analytics.fs7010_build(t.tenant_id, 30, current_date);
      if (g->>'ate_margin')::int >= 3 then
        insert into crm.notifications (tenant_id, user_id, title, body, link, dedupe_key, category)
        select t.tenant_id, o.user_id, (g->>'ate_margin') || ' orders lost money on delivery', g->>'sentence',
               '/dashboard/shop/shipping#freight-share', 'freight-share:' || v_key, 'insights'
          from public.tenant_members o where o.tenant_id = t.tenant_id and o.role = 'owner'
        on conflict do nothing;
        n := n + 1;
      end if;
    exception when others then
      null; -- one company's broken data must not stop the others
    end;
  end loop;
  return n;
end $$;

revoke all on function analytics.fs7010_heavy_pct(), analytics.fs7010_orders(uuid, date, date),
  analytics.fs7010_build(uuid, int, date), analytics.fs7010_notify_all() from public, anon, authenticated;
revoke all on function analytics.freight_share(uuid, int) from public, anon;
grant execute on function analytics.freight_share(uuid, int) to authenticated;

select cron.schedule('freight-share-daily', '33 13 * * *', 'select analytics.fs7010_notify_all()')
 where not exists (select 1 from cron.job where jobname = 'freight-share-daily');
