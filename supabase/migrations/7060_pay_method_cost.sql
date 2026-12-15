-- 7060 Payment method cost.
--
-- "What does each way my customers pay actually cost me?" Card and gateway fees and cash-on-delivery courier fees, by payment
-- method and sales channel, as a share of the sales taken that way. Rules only, no AI. Read only: no new tables.
-- Owners, admins and accountants (analytics.ceo_role), like the CEO view.
--
-- What it reuses and what it leaves to others (so nothing is counted in two places on one screen):
--   gateway fee     commerce.payout_lines.fee on the payout line matched to the order (payout page, 1510/1516). The same
--                   source channel profit (6040), the gross-to-net bridge (6350) and the fee finder (5810) use; those cut it by
--                   channel, by month and by provider. This cuts it by HOW THE CUSTOMER PAID, inside each channel.
--   provider        the gateway that approved the card payment (commerce.card_payments, the gateways of 1552-1553), as 5810 does.
--   courier fee     commerce.cod_remittance_lines.fee (COD remittances) through commerce.shipments.order_id: what the courier
--                   kept for collecting cash on delivery. Not in 5810, 6040 or 6350.
--   left out        marketplace commission (a channel cost, shown by 6040), bank charges and fees booked only in the ledger
--                   (no order or method behind them, shown by 5810), invoices paid by link (no fee line is matched to them).
--
-- Sales, per order (shop and till orders, cancelled left out, by order date):
--   channel   'marketplace' when the order came in through a connected marketplace (commerce.channel_orders), 'till' for the
--             register (channel 'pos'), else 'shop' - the 6040 rule.
--   method    the tenders on the order (commerce.order_payments, split payments kept apart); an order with no tender rows
--             counts once under commerce.orders.payment_method for its total. Names are folded (analytics.pmc7060_method):
--             card -> card_in_store, card_online / online -> card_online, bank -> bank_transfer, pay_on_delivery / cod -> cash_on_delivery.
--   sales     the tender amount (what went through that method, tax included, because that is what fees are charged on).
--   fees      gateway fee goes to the order's card tenders (to all its tenders by amount when it has none); courier fee goes to
--             its cash-on-delivery tenders (to all by amount when it has none).
--   fee known sales of the orders that carry a recorded fee. A card method with fees on only part of its sales shows its rate on
--             that part ("when the fee is known") and the share known, so a half-imported month is not read as cheap.
--
-- Window: this month so far and the 5 before it, split into the last 3 months and the 3 before.
-- Flags (methods with 10+ orders in the window part they are judged on):
--   costly    a method + channel whose known-fee rate in the last 3 months is 1 point or more above the company's own average
--             rate over all fee-carrying sales; the saving is what the same sales would have cost at that average.
--   rising    a method + channel whose known-fee rate went up 0.5 points or more against the 3 months before.
-- Daily job (13:48 UTC) tells the owners once a month per flag.

-- Fold the many spellings of a payment method into one
create or replace function analytics.pmc7060_method(p_method text)
returns text language sql immutable set search_path to '' as $$
  select case
    when p_method is null or btrim(p_method) = '' then 'unknown'
    when lower(p_method) in ('card', 'card_present', 'card_in_store', 'pos_card', 'debit_card', 'credit_card') then 'card_in_store'
    when lower(p_method) in ('card_online', 'online', 'online_card', 'payment_link', 'link') then 'card_online'
    when lower(p_method) in ('bank', 'bank_transfer', 'transfer', 'wire') then 'bank_transfer'
    when lower(p_method) in ('pay_on_delivery', 'cod', 'cash_on_delivery') then 'cash_on_delivery'
    else lower(btrim(p_method)) end
$$;

-- Does this method carry a card or gateway fee?
create or replace function analytics.pmc7060_is_card(p_method text)
returns boolean language sql immutable set search_path to '' as $$
  select p_method in ('card_in_store', 'card_online', 'wallet', 'apple_pay', 'google_pay', 'bnpl', 'tabby', 'tamara', 'klarna')
$$;

-- One row per month, channel, method and provider (base currency)
create or replace function analytics.pmc7060_rows(p_tenant uuid, p_from date, p_to date)
returns table (m date, channel text, method text, provider text, orders int, sales numeric, gateway_fee numeric,
               courier_fee numeric, known_sales numeric, fee_orders int)
language sql stable security definer set search_path to '' as $$
  with ord as (
    select o.id, date_trunc('month', o.created_at)::date mo,
           case when exists (select 1 from commerce.channel_orders c
                              where c.tenant_id = p_tenant and c.order_id = o.id and c.status = 'created') then 'marketplace'
                when o.channel = 'pos' then 'till' else 'shop' end ch,
           coalesce(o.total, 0) total, o.payment_method
      from commerce.orders o
     where o.tenant_id = p_tenant and o.status <> 'cancelled'
       and o.created_at >= p_from and o.created_at < p_to + 1
  ), tender as (
    select o.id, o.mo, o.ch, analytics.pmc7060_method(op.method) meth, sum(op.amount) amt
      from ord o join commerce.order_payments op on op.order_id = o.id and op.tenant_id = p_tenant
     where coalesce(op.amount, 0) > 0
     group by 1, 2, 3, 4
    union all
    select o.id, o.mo, o.ch, analytics.pmc7060_method(o.payment_method), o.total
      from ord o
     where o.total > 0
       and not exists (select 1 from commerce.order_payments op
                        where op.order_id = o.id and op.tenant_id = p_tenant and coalesce(op.amount, 0) > 0)
  ), share as (
    select t.*,
           sum(t.amt) over (partition by t.id) all_amt,
           sum(t.amt) filter (where analytics.pmc7060_is_card(t.meth)) over (partition by t.id) card_amt,
           sum(t.amt) filter (where t.meth = 'cash_on_delivery') over (partition by t.id) cod_amt
      from tender t
  ), gw as (
    select pl.order_id, sum(pl.fee) fee
      from commerce.payout_lines pl
     where pl.tenant_id = p_tenant and pl.order_id is not null and coalesce(pl.fee, 0) <> 0
     group by 1
  ), cod as (
    select s.order_id, sum(l.fee) fee
      from commerce.cod_remittance_lines l
      join commerce.shipments s on s.id = l.shipment_id and s.tenant_id = p_tenant
     where l.tenant_id = p_tenant and s.order_id is not null and coalesce(l.fee, 0) <> 0
     group by 1
  ), prov as (
    select distinct on (c.order_id) c.order_id, c.provider
      from commerce.card_payments c
     where c.tenant_id = p_tenant and c.status = 'approved' and c.order_id is not null
     order by c.order_id, c.created_at desc
  ), line as (
    select s.id, s.mo, s.ch, s.meth,
           case when analytics.pmc7060_is_card(s.meth) then coalesce(p.provider, '') else '' end prov,
           s.amt,
           coalesce(g.fee, 0) * case when coalesce(s.card_amt, 0) > 0
                                     then case when analytics.pmc7060_is_card(s.meth) then s.amt / s.card_amt else 0 end
                                     else s.amt / nullif(s.all_amt, 0) end gfee,
           coalesce(k.fee, 0) * case when coalesce(s.cod_amt, 0) > 0
                                     then case when s.meth = 'cash_on_delivery' then s.amt / s.cod_amt else 0 end
                                     else s.amt / nullif(s.all_amt, 0) end cfee,
           (g.order_id is not null or k.order_id is not null) has_fee
      from share s
      left join gw g on g.order_id = s.id
      left join cod k on k.order_id = s.id
      left join prov p on p.order_id = s.id
  )
  select mo, ch, meth, prov, count(distinct id)::int, sum(amt), coalesce(sum(gfee), 0), coalesce(sum(cfee), 0),
         coalesce(sum(amt) filter (where has_fee), 0), (count(distinct id) filter (where has_fee))::int
    from line
   group by mo, ch, meth, prov
$$;

-- The whole answer for one company. No role check: callers are pay_method_cost (checks) and the daily job.
create or replace function analytics.pmc7060_build(p_tenant uuid, p_today date default current_date)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare
  c_min_orders constant int := 10;
  c_costly_pp constant numeric := 1.0;
  c_rising_pp constant numeric := 0.5;
  v_from date := (date_trunc('month', p_today) - interval '5 months')::date;
  v_mid date := (date_trunc('month', p_today) - interval '2 months')::date;
  v_cur text; v_rows jsonb; v_methods jsonb; v_months jsonb; v_flags jsonb; v_avg numeric;
  v_sales numeric; v_fees numeric; v_known numeric; v_sentence text; v_top jsonb; v_providers jsonb;
begin
  v_cur := coalesce(accounting.base_currency(p_tenant), 'USD');
  select coalesce(jsonb_agg(to_jsonb(r)), '[]'::jsonb) into v_rows from analytics.pmc7060_rows(p_tenant, v_from, p_today) r;

  -- method + channel, last 3 months against the 3 before
  with x as (
    select * from jsonb_to_recordset(v_rows) as x(m date, channel text, method text, provider text, orders int, sales numeric,
                                                 gateway_fee numeric, courier_fee numeric, known_sales numeric, fee_orders int)
  ), g as (
    select method, channel,
           sum(orders) filter (where m >= v_mid) n, sum(sales) filter (where m >= v_mid) sales,
           sum(gateway_fee + courier_fee) filter (where m >= v_mid) fees,
           sum(gateway_fee) filter (where m >= v_mid) gfee, sum(courier_fee) filter (where m >= v_mid) cfee,
           sum(known_sales) filter (where m >= v_mid) known, sum(fee_orders) filter (where m >= v_mid) fee_n,
           sum(orders) filter (where m < v_mid) pn, sum(gateway_fee + courier_fee) filter (where m < v_mid) pfees,
           sum(known_sales) filter (where m < v_mid) pknown, sum(fee_orders) filter (where m < v_mid) pfee_n
      from x group by method, channel
  )
  select coalesce(jsonb_agg(jsonb_build_object(
           'method', method, 'channel', channel, 'orders', coalesce(n, 0), 'sales', round(coalesce(sales, 0), 2),
           'fees', round(coalesce(fees, 0), 2), 'gateway_fees', round(coalesce(gfee, 0), 2), 'courier_fees', round(coalesce(cfee, 0), 2),
           'fee_pct', case when sales > 0 then round(100 * coalesce(fees, 0) / sales, 2) end,
           'known_pct', case when sales > 0 then round(100 * coalesce(known, 0) / sales, 1) end,
           'rate_known', case when known > 0 then round(100 * fees / known, 2) end,
           'fee_orders', coalesce(fee_n, 0),
           'prev_orders', coalesce(pn, 0), 'prev_fee_orders', coalesce(pfee_n, 0),
           'prev_rate_known', case when pknown > 0 then round(100 * pfees / pknown, 2) end)
         order by coalesce(fees, 0) desc, coalesce(sales, 0) desc), '[]'::jsonb)
    into v_methods from g where coalesce(n, 0) > 0 or coalesce(pn, 0) > 0;

  select coalesce(sum((e->>'sales')::numeric), 0), coalesce(sum((e->>'fees')::numeric), 0)
    into v_sales, v_fees from jsonb_array_elements(v_methods) e;
  -- the company's own rate over sales that carry a recorded fee, last 3 months
  select case when sum(known_sales) > 0 then 100 * sum(gateway_fee + courier_fee) / sum(known_sales) end, coalesce(sum(known_sales), 0)
    into v_avg, v_known
    from jsonb_to_recordset(v_rows) as x(m date, gateway_fee numeric, courier_fee numeric, known_sales numeric) where x.m >= v_mid;

  select coalesce(jsonb_agg(f order by (f->>'cost')::numeric desc nulls last), '[]'::jsonb) into v_flags from (
    select jsonb_build_object('kind', 'costly', 'method', e->>'method', 'channel', e->>'channel',
             'rate', (e->>'rate_known')::numeric, 'average', round(v_avg, 2),
             'cost', round(((e->>'rate_known')::numeric - v_avg) / 100 * (e->>'sales')::numeric * (e->>'known_pct')::numeric / 100, 2)) f
      from jsonb_array_elements(v_methods) e
     where v_avg is not null and (e->>'fee_orders')::int >= c_min_orders
       and (e->>'rate_known')::numeric >= v_avg + c_costly_pp
    union all
    select jsonb_build_object('kind', 'rising', 'method', e->>'method', 'channel', e->>'channel',
             'rate', (e->>'rate_known')::numeric, 'before', (e->>'prev_rate_known')::numeric,
             'cost', round(((e->>'rate_known')::numeric - (e->>'prev_rate_known')::numeric) / 100
                           * (e->>'sales')::numeric * (e->>'known_pct')::numeric / 100, 2))
      from jsonb_array_elements(v_methods) e
     where (e->>'fee_orders')::int >= c_min_orders and (e->>'prev_fee_orders')::int >= c_min_orders
       and (e->>'rate_known')::numeric >= (e->>'prev_rate_known')::numeric + c_rising_pp) z;

  -- month by month, all methods
  select coalesce(jsonb_agg(jsonb_build_object('month', g::date, 'sales', round(coalesce(s.sales, 0), 2), 'fees', round(coalesce(s.fees, 0), 2),
           'fee_pct', case when s.sales > 0 then round(100 * s.fees / s.sales, 2) end) order by g), '[]'::jsonb)
    into v_months
    from generate_series(v_from, date_trunc('month', p_today)::date, interval '1 month') g
    left join (select m, sum(sales) sales, sum(gateway_fee + courier_fee) fees
                 from jsonb_to_recordset(v_rows) as x(m date, sales numeric, gateway_fee numeric, courier_fee numeric) group by m) s on s.m = g::date;

  -- card fees by gateway, last 3 months
  select coalesce(jsonb_agg(jsonb_build_object('provider', provider, 'fees', round(fees, 2), 'sales', round(sales, 2),
           'rate_known', case when known > 0 then round(100 * fees / known, 2) end) order by fees desc), '[]'::jsonb)
    into v_providers
    from (select coalesce(nullif(provider, ''), 'Gateway not recorded') provider, sum(gateway_fee) fees, sum(sales) sales, sum(known_sales) known
            from jsonb_to_recordset(v_rows) as x(m date, method text, provider text, sales numeric, gateway_fee numeric, known_sales numeric)
           where x.m >= v_mid and analytics.pmc7060_is_card(x.method)
           group by 1 having sum(gateway_fee) <> 0) p;

  v_top := case when jsonb_array_length(v_methods) > 0 and v_fees > 0 then v_methods->0 end;
  v_sentence := case
    when v_sales <= 0 then 'No shop or till sales in the last 3 months.'
    when v_fees <= 0 then 'No card, gateway or courier fees are recorded against last 3 months'' sales. Import your gateway payouts to see them.'
    else format('Taking payment cost %s, %s%% of %s sales in the last 3 months. The most expensive is %s at %s%%.',
           to_char(v_fees, 'FM999,999,999,990'), to_char(round(100 * v_fees / v_sales, 2), 'FM990.00'),
           to_char(v_sales, 'FM999,999,999,990'),
           replace(v_top->>'method', '_', ' ') || ' (' || (v_top->>'channel') || ')',
           to_char(coalesce((v_top->>'rate_known')::numeric, (v_top->>'fee_pct')::numeric), 'FM990.00'))
    end;

  return jsonb_build_object(
    'currency', v_cur, 'today', p_today, 'from', v_from, 'recent_from', v_mid,
    'sales', round(v_sales, 2), 'fees', round(v_fees, 2),
    'fee_pct', case when v_sales > 0 then round(100 * v_fees / v_sales, 2) end,
    'average_rate_known', round(v_avg, 2), 'known_sales', round(v_known, 2),
    'methods', v_methods, 'months', v_months, 'providers', v_providers, 'flags', v_flags,
    'sentence', v_sentence);
end $$;

-- What the card calls
create or replace function analytics.pay_method_cost(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
begin
  perform analytics.ceo_role(p_tenant);
  return analytics.pmc7060_build(p_tenant, current_date);
end $$;

-- Daily: tell the owners once a month about each costly or rising payment method
create or replace function analytics.pmc7060_notify_all()
returns int language plpgsql volatile security definer set search_path to '' as $$
declare t record; g jsonb; f jsonb; n int := 0; v_key text := to_char(current_date, 'YYYY-MM'); v_label text;
begin
  for t in
    select distinct o.tenant_id from commerce.orders o
     where o.created_at >= current_date - 95
       and exists (select 1 from public.tenant_members m where m.tenant_id = o.tenant_id and m.role = 'owner')
       and (exists (select 1 from commerce.payout_lines pl where pl.tenant_id = o.tenant_id and pl.paid_on >= current_date - 120)
            or exists (select 1 from commerce.cod_remittance_lines l where l.tenant_id = o.tenant_id))
  loop
    begin
      g := analytics.pmc7060_build(t.tenant_id, current_date);
      for f in select * from jsonb_array_elements(g->'flags') loop
        v_label := initcap(replace(f->>'method', '_', ' ')) || ' (' || (f->>'channel') || ')';
        insert into crm.notifications (tenant_id, user_id, title, body, link, dedupe_key, category)
        select t.tenant_id, o.user_id,
               case f->>'kind' when 'costly' then v_label || ' costs more to take' else v_label || ' fees went up' end,
               case f->>'kind'
                 when 'costly' then format('%s takes %s%% of its sales in fees against your average of %s%%. At the average it would have cost about %s less in the last 3 months.',
                                           v_label, f->>'rate', f->>'average', to_char((f->>'cost')::numeric, 'FM999,999,990'))
                 else format('%s fees are %s%% of its sales in the last 3 months, up from %s%% the 3 months before (about %s more).',
                             v_label, f->>'rate', f->>'before', to_char((f->>'cost')::numeric, 'FM999,999,990')) end,
               '/dashboard/shop/payouts#pay-method-cost',
               'pmc7060:' || (f->>'kind') || ':' || (f->>'method') || ':' || (f->>'channel') || ':' || v_key, 'insights'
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

revoke all on function analytics.pmc7060_method(text), analytics.pmc7060_is_card(text),
  analytics.pmc7060_rows(uuid, date, date), analytics.pmc7060_build(uuid, date),
  analytics.pmc7060_notify_all() from public, anon, authenticated;
revoke all on function analytics.pay_method_cost(uuid) from public, anon;
grant execute on function analytics.pay_method_cost(uuid) to authenticated;

select cron.schedule('pay-method-cost-daily', '48 13 * * *', 'select analytics.pmc7060_notify_all()')
 where not exists (select 1 from cron.job where jobname = 'pay-method-cost-daily');
