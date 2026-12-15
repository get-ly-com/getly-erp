-- 7390 Unrecovered shipping (innovation #180).
--
-- Orders that went out for delivery where the shop's own delivery rules say the customer should have paid for delivery,
-- but the order was charged nothing or less. Rules only, no AI. Read only: no new tables, no records changed.
--
-- Reused, not rebuilt:
--   * commerce.shipping_options (1512 zones and rates): the cheapest rate the checkout would have offered for the order's
--     country, postcode, subtotal and parcel weight, with each rate's own "free over" threshold applied.
--   * commerce.settings shipping_fee / free_shipping_over: the flat fee when zones are off, worked out the same way as the
--     storefront checkout (1550): free when the subtotal reaches the threshold, otherwise the flat fee.
--   * Pickup test from the dispute pack (1517): a note starting "PICKUP" or a click-and-collect row means no delivery.
--   * commerce.discount_redemptions.shipping_saved (1550): a free-shipping code is a deliberate give-away, not a leak.
--   * commerce.shipments.courier_fee (courier labels): what the delivery actually cost us, shown as evidence.
-- Freight Cost Share (7010) asks "how much of each order did delivery eat"; this asks "which orders should have been
-- charged for delivery and were not". Leak detector (5332) covers staff discounts and refunds, not delivery fees.
--
-- An order counts as delivered when a courier shipment was booked for it, or it is a non-till order that was shipped
-- (shipped_at or a tracking number). Cancelled orders, pickup orders and till sales with no shipment are left out.
-- Expected charge unknown (zones on but no zone covers the address) = left out, never guessed.

-- Delivered orders in the window with what should have been charged. Internal: callers check the role.
create or replace function commerce.sr7390_rows(p_tenant uuid, p_from timestamptz)
returns table (order_id uuid, number int, created_at timestamptz, customer_name text, channel text, currency text,
               subtotal numeric, charged numeric, expected numeric, gap numeric, courier_fee numeric, basis text)
language plpgsql stable security definer set search_path to '' as $$
#variable_conflict use_column
declare s commerce.settings; v_zones boolean;
begin
  select * into s from commerce.settings st where st.tenant_id = p_tenant;
  v_zones := coalesce(commerce.shipping_zones_on(p_tenant), false);
  return query
  with o as (
    select o.*, sh.courier_fee as fee, sh.weight_kg as kg
      from commerce.orders o
      left join lateral (select sum(x.courier_fee) courier_fee, sum(x.weight_kg) weight_kg, count(*) n
                           from commerce.shipments x
                          where x.order_id = o.id and x.tenant_id = p_tenant
                            and coalesce(x.status, '') not in ('cancelled')) sh on true
     where o.tenant_id = p_tenant and o.created_at >= p_from
       and coalesce(o.status, '') <> 'cancelled'
       and coalesce(o.note, '') !~* '^PICKUP'
       and not exists (select 1 from commerce.cc_orders c where c.order_id = o.id and c.tenant_id = p_tenant)
       and (coalesce(sh.n, 0) > 0
            or (coalesce(o.channel, '') <> 'pos' and (o.shipped_at is not null or nullif(btrim(o.tracking), '') is not null)))
       and not exists (select 1 from commerce.discount_redemptions d
                        where d.order_id = o.id and d.tenant_id = p_tenant and coalesce(d.shipping_saved, 0) > 0)
  ), e as (
    select o.*,
      case
        when v_zones then (
          select min((r->>'price')::numeric)
            from jsonb_array_elements(commerce.shipping_options(p_tenant, o.country, o.postcode, o.subtotal, o.kg)->'rates') r)
        when coalesce(s.shipping_fee, 0) > 0 then
          case when s.free_shipping_over is not null and coalesce(o.subtotal, 0) >= s.free_shipping_over then 0 else s.shipping_fee end
      end as exp_fee
    from o
  )
  select e.id, e.number, e.created_at, e.customer_name, e.channel, coalesce(e.currency, s.currency),
         coalesce(e.subtotal, 0), coalesce(e.shipping, 0), e.exp_fee,
         round(e.exp_fee - coalesce(e.shipping, 0), 2), e.fee,
         case when v_zones then 'zone_rate' else 'flat_fee' end
    from e
   where e.exp_fee is not null and e.exp_fee - coalesce(e.shipping, 0) >= 0.01;
end $$;

-- The whole answer for one company. No role check: callers are shipping_recovery (checks) and the daily job.
create or replace function commerce.sr7390_build(p_tenant uuid, p_days int default 90)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare v_days int := least(greatest(coalesce(p_days, 90), 7), 365);
        v_from timestamptz := now() - make_interval(days => v_days);
        v_cur text; r jsonb;
begin
  select coalesce(st.currency, 'USD') into v_cur from commerce.settings st where st.tenant_id = p_tenant;
  with x as (select * from commerce.sr7390_rows(p_tenant, v_from))
  select jsonb_build_object(
      'days', v_days, 'currency', coalesce(v_cur, 'USD'),
      'orders', count(*),
      'not_charged', count(*) filter (where charged = 0),
      'under_charged', count(*) filter (where charged > 0),
      'missed', coalesce(round(sum(gap), 2), 0),
      'courier_paid', coalesce(round(sum(courier_fee), 2), 0),
      'top', coalesce((select jsonb_agg(jsonb_build_object(
                'order_id', y.order_id, 'number', y.number, 'on', y.created_at, 'customer', y.customer_name,
                'channel', y.channel, 'subtotal', round(y.subtotal, 2), 'charged', round(y.charged, 2),
                'expected', round(y.expected, 2), 'gap', y.gap, 'courier_fee', round(y.courier_fee, 2), 'basis', y.basis)
                order by y.gap desc, y.created_at desc)
              from (select * from x order by gap desc, created_at desc limit 20) y), '[]'::jsonb))
    into r from x;
  return r;
end $$;

-- What the card calls
create or replace function commerce.shipping_recovery(p_tenant uuid, p_days int default 90)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
begin
  perform analytics.ceo_role(p_tenant);
  return commerce.sr7390_build(p_tenant, p_days);
end $$;

-- Daily: tell owners once a week when delivery fees went uncharged in the last 7 days.
create or replace function commerce.sr7390_notify_all()
returns int language plpgsql volatile security definer set search_path to '' as $$
declare t record; g jsonb; n int := 0; v_key text := to_char(current_date, 'IYYY-IW');
begin
  for t in
    select distinct m.tenant_id from public.tenant_members m
     where m.role = 'owner'
       and exists (select 1 from commerce.orders o where o.tenant_id = m.tenant_id and o.created_at >= now() - interval '7 days')
  loop
    begin
      g := commerce.sr7390_build(t.tenant_id, 7);
      if (g->>'orders')::int > 0 then
        insert into crm.notifications (tenant_id, user_id, title, body, link, dedupe_key, category)
        select t.tenant_id, o.user_id,
               format('Delivery not charged on %s order%s', g->>'orders', case when (g->>'orders')::int = 1 then '' else 's' end),
               format('%s %s in delivery fees were not charged in the last 7 days under your own shipping rules.',
                      g->>'currency', to_char((g->>'missed')::numeric, 'FM999,999,990.00')),
               '/dashboard/shop/shipping#shipping-recovery', 'shipping-recovery:' || v_key, 'insights'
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

revoke all on function commerce.sr7390_rows(uuid, timestamptz), commerce.sr7390_build(uuid, int),
  commerce.sr7390_notify_all() from public, anon, authenticated;
revoke all on function commerce.shipping_recovery(uuid, int) from public, anon;
grant execute on function commerce.shipping_recovery(uuid, int) to authenticated;

select cron.schedule('shipping-recovery-daily', '27 15 * * *', 'select commerce.sr7390_notify_all()')
 where not exists (select 1 from cron.job where jobname = 'shipping-recovery-daily');
