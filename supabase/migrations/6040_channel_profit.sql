-- 6040 Channel profit.
--
-- "Which way of selling actually makes money?" The shop home (1519) shows online against in store with the cost of goods
-- but not the fees; the margin map (5342) and customer profit (1108) cut profit by branch and customer. Nothing cut it by
-- SALES CHANNEL after the costs that belong to the channel: payment and marketplace fees, discounts and returns.
--
-- Four channels, 12 months (this month so far plus the 11 before it), by month:
--   till         commerce.orders made at the register (channel 'pos')
--   shop         commerce.orders made on the online shop (channel 'online')
--   invoices     accounting.invoices sent to business customers that are not the invoice of a shop or register order
--   marketplace  commerce.orders that came in through a connected marketplace or delivery app (commerce.channel_orders)
-- Per channel and month:
--   sales        before tax, before discounts: order subtotal + shipping charged; invoice net amount (subtotal)
--   discounts    order discount + loyalty points paid. Invoice lines carry no discount field, so invoices show none.
--   returns      money refunded on the order (commerce.orders.refunded, the same figure the shop profit page 1519 uses);
--                credit notes against the invoice (accounting.credit_notes, before tax, not voided)
--   cost of goods  the 1519 / 1108 cost rule that the margin map builds on: the stock cost the stock ledger booked against the
--                order's or invoice's invoice (inventory.movements, sales are negative changes); if none yet, quantity kept x
--                today's average cost. Goods put back on the shelf by a refund (commerce.refunds.stock_cost) come off again.
--   fees         marketplace commission booked on the order (commerce.channel_orders.commission) plus the gateway fee on the
--                payout line matched to the order (commerce.payout_lines.fee). Fees are only what was actually recorded:
--                a card fee is not guessed, and invoices paid by link carry no matched fee line, so they show none.
--   profit       sales - discounts - returns - cost of goods - fees; margin = profit / (sales - discounts)
-- Everything is attributed to the month of the sale (order date, invoice date). Cancelled orders and draft or void invoices are
-- left out. Orders and invoices with no stock cost at all are counted in "cost known for x% of sales" so a service-only
-- channel is not mistaken for a 100% margin. Rules only, no AI. Read only: no new tables.
-- Owners, admins and accountants (analytics.ceo_role), like the CEO view.

-- Raw rows: one per month and channel (base currency)
create or replace function analytics.cp_rows(p_tenant uuid, p_from date, p_to date)
returns table (m date, channel text, orders int, estimated int, sales numeric, discounts numeric, returned numeric,
               cogs numeric, fees numeric, costed numeric)
language sql stable security definer set search_path to '' as $$
  with fee_lines as (
    select pl.order_id, sum(pl.fee) fee
      from commerce.payout_lines pl
     where pl.tenant_id = p_tenant and pl.order_id is not null and coalesce(pl.fee, 0) <> 0
     group by pl.order_id
  ), ord as (
    select date_trunc('month', o.created_at)::date m,
           case when co.n > 0 then 'marketplace' when o.channel = 'pos' then 'till' else 'shop' end ch,
           coalesce(o.subtotal, 0) + coalesce(o.shipping, 0) sales,
           coalesce(o.discount, 0) + coalesce(o.points_value, 0) disc,
           coalesce(o.refunded, 0) ret,
           coalesce(mv.cost, 0) moved, coalesce(est.cost, 0) est, coalesce(rs.sc, 0) restocked,
           coalesce(co.commission, 0) + coalesce(fl.fee, 0) fees
      from commerce.orders o
      left join lateral (
        select count(*) n, coalesce(sum(c.commission), 0) commission from commerce.channel_orders c
         where c.tenant_id = p_tenant and c.order_id = o.id and c.status = 'created') co on true
      left join fee_lines fl on fl.order_id = o.id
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
  ), ord_c as (
    select m, ch, sales, disc, ret, fees, moved = 0 estimated,
           case when moved > 0 then greatest(moved - restocked, 0) else est end cogs
      from ord
  ), inv as (
    select date_trunc('month', coalesce(i.invoice_date, i.created_at::date))::date m, i.id,
           coalesce(nullif(i.base_amount, 0) / nullif(i.amount, 0), coalesce(nullif(i.exchange_rate, 0), 1)) fx,
           coalesce(nullif(i.subtotal, 0), i.amount) net, i.line_items
      from accounting.invoices i
     where i.tenant_id = p_tenant and i.status in ('sent', 'partial', 'paid') and i.amount > 0
       and coalesce(i.invoice_date, i.created_at::date) between p_from and p_to
       and not exists (select 1 from commerce.orders oo where oo.tenant_id = p_tenant and oo.invoice_id = i.id)
  ), inv_c as (
    select inv.m, 'invoices'::text ch, inv.net * inv.fx sales, 0::numeric disc,
           coalesce(cn.v, 0) ret, 0::numeric fees,
           mv.cost is null estimated,
           coalesce(mv.cost, lc.cost, 0)  cogs
      from inv
      left join lateral (
        select sum(abs(mm.cost)) cost from inventory.movements mm
         where mm.tenant_id = p_tenant and mm.invoice_id = inv.id and mm.change < 0) mv on true
      left join lateral (
        select sum(q.qty * coalesce(it.avg_cost, 0)) cost
          from (select case when x->>'item_id' ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' then (x->>'item_id')::uuid end item_id,
                       case when x->>'quantity' ~ '^[0-9]{1,9}(\.[0-9]+)?$' then (x->>'quantity')::numeric else 1 end qty
                  from jsonb_array_elements(case when jsonb_typeof(inv.line_items) = 'array' then inv.line_items else '[]'::jsonb end) x) q
          join inventory.items it on it.id = q.item_id and it.tenant_id = p_tenant) lc on true
      left join lateral (
        select sum(greatest(coalesce(nullif(c.base_amount, 0), c.amount * inv.fx) - coalesce(c.tax_amount, 0) * inv.fx, 0)) v
          from accounting.credit_notes c where c.tenant_id = p_tenant and c.invoice_id = inv.id and c.voided_at is null) cn on true
  ), allrows as (
    select m, ch, sales, disc, ret, fees, estimated, cogs from ord_c
    union all
    select m, ch, sales, disc, ret, fees, estimated, cogs from inv_c
  )
  select m, ch, count(*)::int, count(*) filter (where estimated)::int,
         coalesce(sum(sales), 0), coalesce(sum(disc), 0), coalesce(sum(ret), 0), coalesce(sum(cogs), 0), coalesce(sum(fees), 0),
         coalesce(sum(sales - disc) filter (where cogs > 0), 0)
    from allrows group by m, ch
$$;

-- The whole answer for one company. No role check: callers are channel_profit (checks) and the monthly job.
create or replace function analytics.cp_build(p_tenant uuid, p_today date default current_date)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare
  c_min_revenue constant numeric := 500;   -- smaller months are too small to call a loss or a fall
  c_min_orders constant int := 5;
  c_drop_pts constant numeric := 10;       -- margin points lost against the 3 months before
  v_cur_month date := date_trunc('month', p_today)::date;
  v_from date := (date_trunc('month', p_today) - interval '11 months')::date;
  v_closed date := (date_trunc('month', p_today) - interval '1 month')::date;
  v_cur text := coalesce(accounting.base_currency(p_tenant), 'USD');
  v_channels jsonb; v_total jsonb; v_alerts jsonb; v_months jsonb;
  v_best text; v_worst text; v_sentence text; v_n int;
begin
  select coalesce(jsonb_agg(d::date order by d), '[]'::jsonb) into v_months from generate_series(v_from, v_cur_month, interval '1 month') d;

  with r as (select * from analytics.cp_rows(p_tenant, v_from, p_today)),
  defs(k, label, ord) as (values
    ('till', 'Till (point of sale)', 1), ('shop', 'Online shop', 2),
    ('invoices', 'Invoices to business customers', 3), ('marketplace', 'Marketplaces and delivery apps', 4)),
  tot as (
    select channel, sum(orders) orders, sum(estimated) estimated, sum(sales) sales, sum(discounts) disc, sum(returned) ret,
           sum(cogs) cogs, sum(fees) fees, sum(costed) costed
      from r group by channel),
  mon as (
    select d.k, g::date m, coalesce(r.sales - r.discounts, 0) rev, coalesce(r.sales - r.discounts - r.returned - r.cogs - r.fees, 0) profit,
           coalesce(r.orders, 0) orders
      from defs d cross join generate_series(v_from, v_cur_month, interval '1 month') g
      left join r on r.channel = d.k and r.m = g::date),
  trend as (
    select k,
      jsonb_agg(jsonb_build_object('month', m, 'revenue', round(rev, 2), 'profit', round(profit, 2),
        'margin_pct', case when rev > 0 then round(profit / rev * 100, 1) end) order by m) t,
      sum(rev) filter (where m between v_closed - interval '2 months' and v_closed) rec_rev,
      sum(profit) filter (where m between v_closed - interval '2 months' and v_closed) rec_profit,
      sum(rev) filter (where m between v_closed - interval '5 months' and v_closed - interval '3 months') old_rev,
      sum(profit) filter (where m between v_closed - interval '5 months' and v_closed - interval '3 months') old_profit,
      sum(rev) filter (where m between v_closed - interval '3 months' and v_closed - interval '1 month') pre_rev,
      sum(profit) filter (where m between v_closed - interval '3 months' and v_closed - interval '1 month') pre_profit,
      sum(rev) filter (where m = v_closed) cm_rev, sum(profit) filter (where m = v_closed) cm_profit,
      sum(orders) filter (where m = v_closed) cm_orders
      from mon group by k),
  calc as (
    select d.k, d.label, d.ord, t.*, tr.t trend_json, tr.rec_rev, tr.rec_profit, tr.old_rev, tr.old_profit, tr.pre_rev, tr.pre_profit,
           tr.cm_rev, tr.cm_profit, tr.cm_orders,
           t.sales - t.disc rev, t.sales - t.disc - t.ret - t.cogs - t.fees profit,
           (t.sales - t.disc) / nullif(sum(t.sales - t.disc) over (), 0) * 100 share
      from defs d join tot t on t.channel = d.k join trend tr on tr.k = d.k)
  select
    coalesce(jsonb_agg(jsonb_build_object(
      'key', k, 'label', label, 'orders', orders, 'estimated_orders', estimated,
      'sales', round(sales, 2), 'discounts', round(disc, 2), 'returns', round(ret, 2), 'revenue', round(rev, 2),
      'cost_of_goods', round(cogs, 2), 'fees', round(fees, 2), 'profit', round(profit, 2),
      'margin_pct', case when rev > 0 then round(profit / rev * 100, 1) end,
      'fees_pct', case when rev > 0 then round(fees / rev * 100, 1) end,
      'returns_pct', case when sales > 0 then round(ret / sales * 100, 1) end,
      'discount_pct', case when sales > 0 then round(disc / sales * 100, 1) end,
      'cost_known_pct', case when rev > 0 then round(least(costed / rev * 100, 100)) end,
      'share_pct', round(share, 1),
      'recent_margin_pct', case when rec_rev > 0 then round(rec_profit / rec_rev * 100, 1) end,
      'earlier_margin_pct', case when old_rev > 0 then round(old_profit / old_rev * 100, 1) end,
      'change_pts', case when rec_rev > 0 and old_rev > 0 then round(rec_profit / rec_rev * 100 - old_profit / old_rev * 100, 1) end,
      'direction', case when rec_rev > 0 and old_rev > 0 then
          case when rec_profit / rec_rev * 100 - old_profit / old_rev * 100 >= 3 then 'up'
               when rec_profit / rec_rev * 100 - old_profit / old_rev * 100 <= -3 then 'down' else 'flat' end end,
      'trend', trend_json) order by ord), '[]'::jsonb),
    jsonb_build_object(
      'orders', coalesce(sum(orders), 0), 'sales', round(coalesce(sum(sales), 0), 2), 'discounts', round(coalesce(sum(disc), 0), 2),
      'returns', round(coalesce(sum(ret), 0), 2), 'revenue', round(coalesce(sum(rev), 0), 2),
      'cost_of_goods', round(coalesce(sum(cogs), 0), 2), 'fees', round(coalesce(sum(fees), 0), 2),
      'profit', round(coalesce(sum(profit), 0), 2),
      'margin_pct', case when sum(rev) > 0 then round(sum(profit) / sum(rev) * 100, 1) end),
    coalesce(jsonb_agg(jsonb_build_object('channel', k, 'label', label, 'month', v_closed, 'kind',
        case when cm_profit < 0 then 'loss' else 'margin_drop' end,
        'profit', round(cm_profit, 2), 'margin_pct', round(cm_profit / nullif(cm_rev, 0) * 100, 1),
        'was_pct', case when pre_rev > 0 then round(pre_profit / pre_rev * 100, 1) end) order by ord)
      filter (where coalesce(cm_rev, 0) >= c_min_revenue and coalesce(cm_orders, 0) >= c_min_orders
                and (cm_profit < 0 or (coalesce(pre_rev, 0) >= c_min_revenue
                     and cm_profit / nullif(cm_rev, 0) * 100 <= pre_profit / nullif(pre_rev, 0) * 100 - c_drop_pts))), '[]'::jsonb),
    (select k from calc c2 where c2.rev >= c_min_revenue order by c2.profit / c2.rev desc limit 1),
    (select k from calc c2 where c2.rev >= c_min_revenue order by c2.profit / c2.rev limit 1),
    count(*)
  into v_channels, v_total, v_alerts, v_best, v_worst, v_n
  from calc;

  if v_n = 0 then
    return jsonb_build_object('currency', v_cur, 'today', p_today, 'from', v_from, 'months', v_months, 'channels', '[]'::jsonb,
      'has_data', false);
  end if;

  v_sentence := case
    when v_n = 1 then format('All sales in the last 12 months came through one channel: %s.',
      (v_channels->0->>'label'))
    when v_best is not null and v_worst is not null and v_best <> v_worst then format(
      '%s earns the most per sale (%s%% margin); %s earns the least (%s%%).',
      (select x->>'label' from jsonb_array_elements(v_channels) x where x->>'key' = v_best),
      (select x->>'margin_pct' from jsonb_array_elements(v_channels) x where x->>'key' = v_best),
      (select x->>'label' from jsonb_array_elements(v_channels) x where x->>'key' = v_worst),
      (select x->>'margin_pct' from jsonb_array_elements(v_channels) x where x->>'key' = v_worst))
    else 'Not enough sales in any channel yet to compare them.' end;

  return jsonb_build_object('has_data', true, 'currency', v_cur, 'today', p_today, 'from', v_from, 'closed_month', v_closed,
    'months', v_months, 'channels', v_channels, 'total', v_total, 'alerts', v_alerts,
    'best', v_best, 'worst', v_worst, 'sentence', v_sentence);
end $$;

-- What the card calls
create or replace function analytics.channel_profit(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
begin
  perform analytics.ceo_role(p_tenant);
  return analytics.cp_build(p_tenant, current_date);
end $$;

-- Monthly (1st, 08:38 UTC): tell the owners once if a channel lost money last month or its margin fell sharply.
create or replace function analytics.channel_profit_notify_all()
returns int language plpgsql volatile security definer set search_path to '' as $$
declare t record; g jsonb; a jsonb; n int := 0; v_key text := to_char(current_date, 'YYYY-MM'); v_body text;
begin
  for t in
    select distinct m2.tenant_id from public.tenant_members m2
     where m2.role = 'owner'
       and (exists (select 1 from commerce.orders o where o.tenant_id = m2.tenant_id and o.created_at >= current_date - 45)
         or exists (select 1 from accounting.invoices i where i.tenant_id = m2.tenant_id and i.created_at >= current_date - 45))
  loop
    begin
      g := analytics.cp_build(t.tenant_id, current_date);
      a := g->'alerts';
      if jsonb_typeof(a) = 'array' and jsonb_array_length(a) > 0 then
        select string_agg(case x->>'kind'
            when 'loss' then format('%s lost %s last month.', x->>'label', to_char(-(x->>'profit')::numeric, 'FM999,999,999,990'))
            else format('%s margin fell to %s%% from %s%% over the 3 months before.', x->>'label', x->>'margin_pct', x->>'was_pct') end,
          ' ') into v_body from jsonb_array_elements(a) x;
        insert into crm.notifications (tenant_id, user_id, title, body, link, dedupe_key, category)
        select t.tenant_id, o.user_id, 'A sales channel is losing profit', left(v_body, 500),
               '/dashboard/analytics/ceo#channel-profit', 'channel-profit:' || v_key, 'insights'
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

revoke all on function analytics.cp_rows(uuid, date, date), analytics.cp_build(uuid, date),
  analytics.channel_profit_notify_all() from public, anon, authenticated;
revoke all on function analytics.channel_profit(uuid) from public, anon;
grant execute on function analytics.channel_profit(uuid) to authenticated;

select cron.schedule('channel-profit-monthly', '38 8 1 * *', 'select analytics.channel_profit_notify_all()')
 where not exists (select 1 from cron.job where jobname = 'channel-profit-monthly');
