-- 6350 Gross-to-net revenue bridge.
--
-- "I sold 100, how much did I really keep?" For each of the last 12 months (this month so far plus the 11 before it) the bridge walks
-- from the revenue at the prices charged down to the cash that reached the company, one step at a time, and names the biggest leak:
--   list revenue       before tax, before discounts: shop and till orders (order subtotal + shipping), invoices not made by a shop or
--                      till order (invoice amount before tax, at the invoice-date exchange rate)
--   - discounts        order discount + loyalty points paid (commerce.orders). Invoice lines carry no discount field: none shown.
--   - returns          money handed back, before tax: shop and till refunds (commerce.refunds), credited customer returns
--                      (revenue.returns) and plain credit notes on invoices (accounting.credit_notes, voided left out, and left out
--                      when a refund or return already points at the same credit note). Same three sources as the returns analyzer (5880).
--   = net revenue
--   - payment fees     what the payment side kept: marketplace commission (commerce.channel_orders) and the gateway fee on each
--                      imported payout line (commerce.payout_lines). Same sources as the fee finder (5810). Only recorded fees count;
--                      a card fee is never guessed, and bank charges and ledger-only fee accounts stay with the fee finder.
--   - bad debt         invoice balances written off (accounting.payments marked as a write-off, not voided), before tax
--   +/- exchange       realised exchange difference on invoice receipts: money received in base currency minus the base value the
--                      invoice was carrying (accounting.payments base_amount - control_amount). Gains add, losses subtract.
--   = expected cash
--   +/- tax and timing the rest: sales tax collected, customers who have not paid yet, and money that came in for an earlier month.
--                      Shown as the gap it is, never counted as a leak.
--   = cash received    money in: orders paid (paid_amount) and invoice payments (base currency, write-offs and voided left out),
--                      less refunds paid out, less the fees above that were taken from payouts.
-- Every step is put in the month it HAPPENED (order or invoice date for sales, refund or credit date for returns, payout date for
-- fees, payment date for cash), so months add up to the 12-month total. Cancelled orders and draft or void invoices are left out.
-- The leak steps are discounts, returns, fees, bad debt and an exchange LOSS. The biggest of them (by 12-month total) is named, with
-- its share of list revenue. Rules only, no AI. Read only: no new tables.
-- Owners, admins and accountants (analytics.ceo_role), like the CEO view. Monthly job tells owners once if the leak share of last
-- month ran well above the 3 months before.

-- One row per month: every step of the bridge (base currency). p_from is the first of a month.
create or replace function analytics.gn_rows(p_tenant uuid, p_from date, p_to date)
returns table (m date, list_rev numeric, discounts numeric, returned numeric, fees numeric, bad_debt numeric, fx numeric,
               cash numeric, sale_docs int)
language sql stable security definer set search_path to '' as $$
  with months as (
    select g::date m from generate_series(p_from, date_trunc('month', p_to)::date, interval '1 month') g
  ), ord as (
    select date_trunc('month', o.created_at)::date m,
           count(*) n,
           sum(coalesce(o.subtotal, 0) + coalesce(o.shipping, 0)) list_rev,
           sum(coalesce(o.discount, 0) + coalesce(o.points_value, 0)) disc
      from commerce.orders o
     where o.tenant_id = p_tenant and o.status <> 'cancelled'
       and o.created_at >= p_from and o.created_at < p_to + 1
     group by 1
  ), inv as (
    select date_trunc('month', coalesce(i.invoice_date, i.created_at::date))::date m, count(*) n,
           sum(coalesce(nullif(i.subtotal, 0), i.amount)
               * coalesce(nullif(i.base_amount, 0) / nullif(i.amount, 0), coalesce(nullif(i.exchange_rate, 0), 1))) list_rev
      from accounting.invoices i
     where i.tenant_id = p_tenant and i.status in ('sent', 'partial', 'paid') and i.amount > 0
       and coalesce(i.invoice_date, i.created_at::date) between p_from and p_to
       and not exists (select 1 from commerce.orders oo where oo.tenant_id = p_tenant and oo.invoice_id = i.id)
     group by 1
  ), ret as (
    select m, sum(amt) amt from (
      select date_trunc('month', r.created_at)::date m,
             r.amount * case when o.total > 0 then greatest(o.total - coalesce(o.tax, 0), 0) / o.total else 1 end amt
        from commerce.refunds r join commerce.orders o on o.id = r.order_id and o.tenant_id = p_tenant
       where r.tenant_id = p_tenant and r.created_at >= p_from and r.created_at < p_to + 1 and r.amount > 0
      union all
      select date_trunc('month', coalesce(t.received_on, t.requested_on))::date, t.credit_amount
        from revenue.returns t
       where t.tenant_id = p_tenant and t.status = 'credited' and t.credit_amount > 0
         and coalesce(t.received_on, t.requested_on) between p_from and p_to
      union all
      select date_trunc('month', n.credit_date)::date,
             greatest(coalesce(n.base_amount, n.amount, 0) - coalesce(n.tax_amount, 0), 0)
        from accounting.credit_notes n
       where n.tenant_id = p_tenant and n.voided_at is null and n.credit_date between p_from and p_to
         and coalesce(n.base_amount, n.amount, 0) > 0
         and not exists (select 1 from commerce.refunds x where x.credit_note_id = n.id and x.tenant_id = p_tenant)
         and not exists (select 1 from revenue.returns x where x.credit_note_id = n.id and x.tenant_id = p_tenant)
    ) q group by m
  ), pay_fee as (
    select date_trunc('month', pl.paid_on)::date m, sum(pl.fee) fee
      from commerce.payout_lines pl
     where pl.tenant_id = p_tenant and pl.paid_on between p_from and p_to and coalesce(pl.fee, 0) <> 0
     group by 1
  ), mkt_fee as (
    select date_trunc('month', c.received_at)::date m, sum(c.commission) fee
      from commerce.channel_orders c
     where c.tenant_id = p_tenant and c.status = 'created' and coalesce(c.commission, 0) <> 0
       and c.received_at >= p_from and c.received_at < p_to + 1
     group by 1
  ), bad as (
    select date_trunc('month', p.payment_date)::date m,
           sum(p.base_amount * least(coalesce(nullif(i.subtotal, 0) / nullif(i.amount, 0), 1), 1)) amt
      from accounting.payments p
      left join accounting.invoices i on i.id = p.invoice_id and i.tenant_id = p_tenant
     where p.tenant_id = p_tenant and p.is_write_off and p.voided_at is null and p.payment_date between p_from and p_to
     group by 1
  ), fxd as (
    select date_trunc('month', p.payment_date)::date m, sum(p.base_amount - p.control_amount) amt
      from accounting.payments p
     where p.tenant_id = p_tenant and p.voided_at is null and not coalesce(p.is_write_off, false)
       and p.invoice_id is not null and p.control_amount is not null and p.payment_date between p_from and p_to
     group by 1
  ), cash_o as (
    select date_trunc('month', coalesce(o.paid_at, o.created_at))::date m, sum(coalesce(o.paid_amount, 0)) amt
      from commerce.orders o
     where o.tenant_id = p_tenant and o.status <> 'cancelled' and coalesce(o.paid_amount, 0) > 0
       and coalesce(o.paid_at, o.created_at) >= p_from and coalesce(o.paid_at, o.created_at) < p_to + 1
     group by 1
  ), cash_i as (
    select date_trunc('month', p.payment_date)::date m, sum(p.base_amount) amt
      from accounting.payments p
      join accounting.invoices i on i.id = p.invoice_id and i.tenant_id = p_tenant
     where p.tenant_id = p_tenant and p.voided_at is null and not coalesce(p.is_write_off, false)
       and p.payment_date between p_from and p_to
       and not exists (select 1 from commerce.orders oo where oo.tenant_id = p_tenant and oo.invoice_id = i.id)
     group by 1
  ), cash_r as (
    select date_trunc('month', r.created_at)::date m, sum(r.amount) amt
      from commerce.refunds r
     where r.tenant_id = p_tenant and r.created_at >= p_from and r.created_at < p_to + 1 and r.amount > 0
     group by 1
  )
  select mo.m,
         coalesce(o.list_rev, 0) + coalesce(v.list_rev, 0),
         coalesce(o.disc, 0),
         coalesce(rt.amt, 0),
         coalesce(pf.fee, 0) + coalesce(mf.fee, 0),
         coalesce(b.amt, 0),
         coalesce(x.amt, 0),
         coalesce(co.amt, 0) + coalesce(ci.amt, 0) - coalesce(cr.amt, 0) - coalesce(pf.fee, 0) - coalesce(mf.fee, 0),
         (coalesce(o.n, 0) + coalesce(v.n, 0))::int
    from months mo
    left join ord o on o.m = mo.m left join inv v on v.m = mo.m left join ret rt on rt.m = mo.m
    left join pay_fee pf on pf.m = mo.m left join mkt_fee mf on mf.m = mo.m left join bad b on b.m = mo.m
    left join fxd x on x.m = mo.m left join cash_o co on co.m = mo.m left join cash_i ci on ci.m = mo.m
    left join cash_r cr on cr.m = mo.m
    order by mo.m
$$;

-- The whole answer for one company. No role check: callers are gross_to_net (checks) and the monthly job.
create or replace function analytics.gn_build(p_tenant uuid, p_today date default current_date)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare
  c_min_list constant numeric := 500;      -- a smaller month is too small to judge
  c_min_docs constant int := 5;
  c_rise_pts constant numeric := 5;        -- leak share of list revenue, points above the 3 months before
  c_rise_ratio constant numeric := 1.5;    -- and at least this many times the average of the 3 months before
  c_min_step_money constant numeric := 1000; -- and the step that moved most must be worth this much in base currency
  v_cur_month date := date_trunc('month', p_today)::date;
  v_from date := (date_trunc('month', p_today) - interval '11 months')::date;
  v_closed date := (date_trunc('month', p_today) - interval '1 month')::date;
  v_cur text := coalesce(accounting.base_currency(p_tenant), 'USD');
  v_months jsonb; v_total jsonb; v_steps jsonb; v_alert jsonb; v_biggest jsonb; v_sentence text;
  v_docs int; v_list numeric;
begin
  with r as (select * from analytics.gn_rows(p_tenant, v_from, p_today)),
  calc as (
    select m, list_rev, discounts, returned, fees, bad_debt, fx, cash, sale_docs,
           list_rev - discounts - returned net_rev,
           list_rev - discounts - returned - fees - bad_debt + fx expected,
           discounts + returned + fees + bad_debt + greatest(-fx, 0) leak
      from r)
  select coalesce(jsonb_agg(jsonb_build_object(
           'month', m, 'list_revenue', round(list_rev, 2), 'discounts', round(discounts, 2), 'returns', round(returned, 2),
           'net_revenue', round(net_rev, 2), 'fees', round(fees, 2), 'bad_debt', round(bad_debt, 2), 'fx', round(fx, 2),
           'expected_cash', round(expected, 2), 'timing', round(cash - expected, 2), 'cash', round(cash, 2),
           'leak', round(leak, 2), 'leak_pct', case when list_rev > 0 then round(leak / list_rev * 100, 1) end,
           'docs', sale_docs) order by m), '[]'::jsonb),
         jsonb_build_object(
           'list_revenue', round(coalesce(sum(list_rev), 0), 2), 'discounts', round(coalesce(sum(discounts), 0), 2),
           'returns', round(coalesce(sum(returned), 0), 2), 'net_revenue', round(coalesce(sum(net_rev), 0), 2),
           'fees', round(coalesce(sum(fees), 0), 2), 'bad_debt', round(coalesce(sum(bad_debt), 0), 2),
           'fx', round(coalesce(sum(fx), 0), 2), 'expected_cash', round(coalesce(sum(expected), 0), 2),
           'timing', round(coalesce(sum(cash - expected), 0), 2), 'cash', round(coalesce(sum(cash), 0), 2),
           'leak', round(coalesce(sum(leak), 0), 2),
           'leak_pct', case when sum(list_rev) > 0 then round(sum(leak) / sum(list_rev) * 100, 1) end,
           'kept_pct', case when sum(list_rev) > 0 then round((sum(list_rev) - sum(leak)) / sum(list_rev) * 100, 1) end),
         coalesce(sum(sale_docs), 0), coalesce(sum(list_rev), 0)
    into v_months, v_total, v_docs, v_list
    from calc;

  if v_docs = 0 or v_list <= 0 then
    return jsonb_build_object('has_data', false, 'currency', v_cur, 'today', p_today, 'from', v_from);
  end if;

  -- the five leak steps, biggest first, as a share of list revenue
  select jsonb_agg(jsonb_build_object('key', k, 'label', label, 'amount', round(amt, 2),
           'pct_of_list', round(amt / v_list * 100, 1)) order by amt desc)
    into v_steps
    from (values
      ('discounts', 'Discounts and loyalty points', (v_total->>'discounts')::numeric),
      ('returns', 'Returns and credit notes', (v_total->>'returns')::numeric),
      ('fees', 'Payment and marketplace fees', (v_total->>'fees')::numeric),
      ('bad_debt', 'Bad debt written off', (v_total->>'bad_debt')::numeric),
      ('fx', 'Exchange-rate losses', greatest(-(v_total->>'fx')::numeric, 0))) s(k, label, amt)
   where amt > 0;

  v_biggest := v_steps->0;
  if v_biggest is not null then
    v_sentence := format('Of every 100 of list revenue, %s is kept after the leaks. The biggest leak is %s: %s (%s%% of list revenue).',
      to_char((v_total->>'kept_pct')::numeric, 'FM990.0'), lower(v_biggest->>'label'),
      to_char((v_biggest->>'amount')::numeric, 'FM999,999,999,990'), v_biggest->>'pct_of_list');
  else
    v_sentence := 'No leaks recorded: no discounts, returns, fees, bad debt or exchange losses in the last 12 months.';
  end if;

  -- last closed month against the 3 before it: leak share jumped, and which step moved most
  select jsonb_build_object('month', v_closed, 'leak_pct', cm.pct, 'was_pct', pre.pct, 'step', st.k, 'step_label', st.label,
           'step_pct', st.now_pct, 'step_was_pct', st.was_pct, 'step_amount', round(st.now_pct * cm.lr / 100, 2))
    into v_alert
    from (select (x->>'leak_pct')::numeric pct, (x->>'list_revenue')::numeric lr, (x->>'docs')::int docs
            from jsonb_array_elements(v_months) x where (x->>'month')::date = v_closed) cm,
         lateral (select sum((x->>'leak')::numeric) / nullif(sum((x->>'list_revenue')::numeric), 0) * 100 pct,
                         sum((x->>'list_revenue')::numeric) lr
                    from jsonb_array_elements(v_months) x
                   where (x->>'month')::date between v_closed - interval '3 months' and v_closed - interval '1 month') pre,
         lateral (select k, label, now_pct, was_pct
                    from (select s.k, s.label,
                                 (select (x->>s.key)::numeric from jsonb_array_elements(v_months) x where (x->>'month')::date = v_closed)
                                   / nullif(cm.lr, 0) * 100 now_pct,
                                 (select sum((x->>s.key)::numeric) from jsonb_array_elements(v_months) x
                                   where (x->>'month')::date between v_closed - interval '3 months' and v_closed - interval '1 month')
                                   / nullif(pre.lr, 0) * 100 was_pct
                            from (values ('discounts', 'Discounts', 'discounts'), ('returns', 'Returns', 'returns'),
                                         ('fees', 'Payment fees', 'fees'), ('bad_debt', 'Bad debt', 'bad_debt')) s(k, label, key)) z
                   order by coalesce(now_pct, 0) - coalesce(was_pct, 0) desc limit 1) st
   where cm.lr >= c_min_list and cm.docs >= c_min_docs and coalesce(pre.lr, 0) >= c_min_list
     and cm.pct >= pre.pct + c_rise_pts and cm.pct >= pre.pct * c_rise_ratio
     and coalesce(st.now_pct, 0) * cm.lr / 100 >= c_min_step_money;

  return jsonb_build_object('has_data', true, 'currency', v_cur, 'today', p_today, 'from', v_from, 'closed_month', v_closed,
    'months', v_months, 'total', v_total, 'steps', coalesce(v_steps, '[]'::jsonb), 'biggest', v_biggest,
    'sentence', v_sentence, 'alert', v_alert);
end $$;

-- What the card calls
create or replace function analytics.gross_to_net(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
begin
  perform analytics.ceo_role(p_tenant);
  return analytics.gn_build(p_tenant, current_date);
end $$;

-- Monthly (1st, 10:10 UTC): tell the owners once if last month's leak share ran 5+ points AND 1.5x above the 3 months before AND the
-- step that moved most is worth 1,000 or more in base currency.
create or replace function analytics.gross_to_net_notify_all()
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
      g := analytics.gn_build(t.tenant_id, current_date);
      a := g->'alert';
      if a is not null and jsonb_typeof(a) = 'object' then
        v_body := format('Last month %s%% of list revenue leaked away before it became cash, against %s%% over the 3 months before. %s went from %s%% to %s%% of list revenue.',
          a->>'leak_pct', to_char((a->>'was_pct')::numeric, 'FM990.0'), a->>'step_label',
          coalesce(to_char((a->>'step_was_pct')::numeric, 'FM990.0'), '0'), coalesce(to_char((a->>'step_pct')::numeric, 'FM990.0'), '0'));
        insert into crm.notifications (tenant_id, user_id, title, body, link, dedupe_key, category)
        select t.tenant_id, o.user_id, 'More of your sales are leaking away', left(v_body, 500),
               '/dashboard/analytics/ceo#gross-to-net', 'gross-to-net:' || v_key, 'insights'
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

revoke all on function analytics.gn_rows(uuid, date, date), analytics.gn_build(uuid, date),
  analytics.gross_to_net_notify_all() from public, anon, authenticated;
revoke all on function analytics.gross_to_net(uuid) from public, anon;
grant execute on function analytics.gross_to_net(uuid) to authenticated;

select cron.schedule('gross-to-net-monthly', '10 10 1 * *', 'select analytics.gross_to_net_notify_all()')
 where not exists (select 1 from cron.job where jobname = 'gross-to-net-monthly');
