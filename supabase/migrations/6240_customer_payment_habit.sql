-- 6240 Customer payment habit.
--
-- How long does each customer REALLY take to pay, against the terms they were given? Terms say "30 days"; the habit
-- says "52, and getting slower". This reads real payments, weights each by the money it brought in (so a big invoice
-- settled in 60 days counts for more than a small one settled in 5), compares the result with the customer's terms,
-- shows six months of trend, flags payers who are slowing down, and gives every open invoice an expected pay date.
--
-- Reused, not rebuilt:
--   accounting.customer_credit_terms.terms_days, then accounting.collection_settings.default_terms_days (credit control
--     1101), else the median of due date minus invoice date on the customer's own invoices (same fallback order as the
--     5730 credit terms advisor);
--   accounting.coll_open_items (collections) for the open invoices and their balances;
--   the 1646 forecast and 5430 cash weather already move invoices by each customer's average days late; this adds the
--     payment-weighted number, the trend and the per-invoice date, and changes none of them;
--   analytics.ceo_role for access; crm.notifications for the weekly nudge.
-- No new tables, rules only, no AI. Nothing is written except a weekly notification.
--
-- Rules (thresholds live in analytics.ph_rules so they change in one place):
--   history       payments on sent, part-paid or paid invoices in the last 12 months, not voided, not write-offs,
--                 paid on or after the invoice date. A customer needs 3 such payments for an average.
--   days to pay   payment date minus invoice date, weighted by the payment amount in the company currency.
--   on time       share of the money that arrived on or before the due date.
--   gap           average days to pay minus the terms in days (positive = slower than the terms).
--   trend         last 90 days against the 90 days before, each side needing 2 payments. Slowing = 5+ days slower,
--                 faster = 5+ days quicker. The last six calendar months are returned for the little chart.
--   expected date open invoice date + the customer's habit (last-90-day average if 2+ payments, else the 12-month one),
--                 never earlier than today ("beyond_habit" when they are already past their usual); customers without
--                 enough history are expected on the due date.

create or replace function analytics.ph_rules()
returns jsonb language sql immutable set search_path to '' as $$
  select '{"months":12,"min_payments":3,"window_days":90,"window_min":2,"trend_days":5,"late_gap":7,"horizon_days":30}'::jsonb
$$;

-- Payment-level rows. No role check (the callers do it).
create or replace function analytics.ph_events(p_tenant uuid, p_today date default current_date)
returns table (customer_id uuid, invoice_id uuid, inv_d date, due_d date, paid_d date, dtp int, late int, w numeric)
language sql stable security definer set search_path to '' as $$
  select e.customer_id, e.invoice_id, e.inv_d, e.due_d, e.paid_d, (e.paid_d - e.inv_d)::int, (e.paid_d - e.due_d)::int, e.w
    from (
      select i.customer_id, i.id invoice_id, coalesce(i.invoice_date, i.created_at::date) inv_d,
             coalesce(i.due_date, i.invoice_date, i.created_at::date) due_d, p.payment_date paid_d,
             coalesce(nullif(p.base_amount, 0), p.amount * coalesce(nullif(p.exchange_rate, 0), 1)) w
        from accounting.payments p
        join accounting.invoices i on i.id = p.invoice_id and i.tenant_id = p_tenant
       where p.tenant_id = p_tenant and p.voided_at is null and not coalesce(p.is_write_off, false)
         and i.status in ('sent', 'partial', 'paid') and i.customer_id is not null
         and p.payment_date > p_today - ((analytics.ph_rules()->>'months')::int * 30)
         and p.payment_date <= p_today) e
   where e.paid_d >= e.inv_d and e.w > 0
$$;

-- One row per active customer that has payment history or owes money now. No role check.
create or replace function analytics.ph_compute(p_tenant uuid, p_today date default current_date)
returns table (customer_id uuid, name text, pay_n int, inv_n int, avg_days numeric, terms int, terms_source text, gap numeric,
               on_time_pct numeric, recent_n int, recent_avg numeric, prior_n int, prior_avg numeric, change numeric,
               trend text, habit_days int, months jsonb, open_n int, owed numeric, owed_late numeric)
language sql stable security definer set search_path to '' as $$
  with r as (select analytics.ph_rules() j),
  ev as (select * from analytics.ph_events(p_tenant, p_today)),
  h as (
    select e.customer_id, count(*)::int pay_n, count(distinct e.invoice_id)::int inv_n,
           sum(e.dtp * e.w) / sum(e.w) avg_days,
           100.0 * coalesce(sum(e.w) filter (where e.late <= 0), 0) / sum(e.w) on_time,
           (percentile_cont(0.5) within group (order by e.due_d - e.inv_d))::numeric given_med,
           count(*) filter (where e.paid_d > p_today - (r.j->>'window_days')::int)::int rn,
           sum(e.dtp * e.w) filter (where e.paid_d > p_today - (r.j->>'window_days')::int)
             / nullif(sum(e.w) filter (where e.paid_d > p_today - (r.j->>'window_days')::int), 0) ravg,
           count(*) filter (where e.paid_d <= p_today - (r.j->>'window_days')::int
                              and e.paid_d > p_today - 2 * (r.j->>'window_days')::int)::int pn,
           sum(e.dtp * e.w) filter (where e.paid_d <= p_today - (r.j->>'window_days')::int
                                      and e.paid_d > p_today - 2 * (r.j->>'window_days')::int)
             / nullif(sum(e.w) filter (where e.paid_d <= p_today - (r.j->>'window_days')::int
                                         and e.paid_d > p_today - 2 * (r.j->>'window_days')::int), 0) pavg
      from ev e cross join r group by e.customer_id, r.j),
  mo as (
    select e.customer_id, k.k, count(*)::int n, sum(e.dtp * e.w) / sum(e.w) a
      from ev e
      cross join lateral (select ((extract(year from p_today) * 12 + extract(month from p_today))
                                  - (extract(year from e.paid_d) * 12 + extract(month from e.paid_d)))::int k) k
     where k.k between 0 and 5 group by e.customer_id, k.k),
  ms as (
    select c.customer_id,
           jsonb_agg(jsonb_build_object('month', to_char(date_trunc('month', p_today) - (g.k || ' months')::interval, 'YYYY-MM'),
                                        'avg_days', case when mo.n is null then null else round(mo.a, 1) end, 'payments', coalesce(mo.n, 0))
                     order by g.k desc) months
      from (select distinct customer_id from ev) c
      cross join generate_series(0, 5) g(k)
      left join mo on mo.customer_id = c.customer_id and mo.k = g.k
     group by c.customer_id),
  oi as (
    select o.customer_id, count(*)::int n, sum(o.base_balance) owed,
           sum(o.base_balance) filter (where o.due_date < p_today) owed_late
      from accounting.coll_open_items(p_tenant) o group by o.customer_id),
  x as (
    select c.id cid, c.name, h.pay_n, h.inv_n, h.avg_days, h.on_time, h.rn, h.ravg, h.pn, h.pavg, h.given_med,
           coalesce(ct.terms_days, cs.default_terms_days, round(h.given_med)::int) terms,
           case when ct.terms_days is not null then 'customer' when cs.default_terms_days is not null then 'company default'
                when h.given_med is not null then 'invoices' end terms_source,
           ms.months, coalesce(oi.n, 0) open_n, coalesce(oi.owed, 0) owed, coalesce(oi.owed_late, 0) owed_late
      from accounting.customers c
      left join h on h.customer_id = c.id
      left join oi on oi.customer_id = c.id
      left join ms on ms.customer_id = c.id
      left join accounting.customer_credit_terms ct on ct.customer_id = c.id and ct.tenant_id = p_tenant
      left join accounting.collection_settings cs on cs.tenant_id = p_tenant
     where c.tenant_id = p_tenant and c.is_active and (h.customer_id is not null or oi.customer_id is not null))
  select x.cid, x.name, coalesce(x.pay_n, 0), coalesce(x.inv_n, 0),
         case when x.pay_n >= (r.j->>'min_payments')::int then round(x.avg_days, 1) end,
         x.terms, x.terms_source,
         case when x.pay_n >= (r.j->>'min_payments')::int and x.terms is not null then round(x.avg_days - x.terms, 1) end,
         case when x.pay_n >= (r.j->>'min_payments')::int then round(x.on_time, 0) end,
         coalesce(x.rn, 0), case when x.rn >= (r.j->>'window_min')::int then round(x.ravg, 1) end,
         coalesce(x.pn, 0), case when x.pn >= (r.j->>'window_min')::int then round(x.pavg, 1) end,
         case when x.rn >= (r.j->>'window_min')::int and x.pn >= (r.j->>'window_min')::int then round(x.ravg - x.pavg, 1) end,
         case when x.rn >= (r.j->>'window_min')::int and x.pn >= (r.j->>'window_min')::int then
                case when x.ravg - x.pavg >= (r.j->>'trend_days')::numeric then 'slowing'
                     when x.pavg - x.ravg >= (r.j->>'trend_days')::numeric then 'faster' else 'steady' end end,
         case when x.pay_n >= (r.j->>'min_payments')::int
              then round(case when x.rn >= (r.j->>'window_min')::int then x.ravg else x.avg_days end)::int end,
         coalesce(x.months, '[]'::jsonb), x.open_n, round(x.owed, 2), round(x.owed_late, 2)
    from x cross join r
$$;

-- Open invoices with the day money is expected. No role check.
create or replace function analytics.ph_expected(p_tenant uuid, p_today date default current_date)
returns table (invoice_id uuid, customer_id uuid, invoice_number text, due_date date, balance numeric, expected date,
               basis text, beyond_habit boolean, days_after_due int)
language sql stable security definer set search_path to '' as $$
  select o.invoice_id, o.customer_id, o.invoice_number, o.due_date, o.base_balance,
         case when c.habit_days is null then greatest(o.due_date, p_today)
              else greatest(o.invoice_date + c.habit_days, p_today) end,
         case when c.habit_days is null then 'due date' else 'habit' end,
         c.habit_days is not null and o.invoice_date + c.habit_days < p_today,
         (case when c.habit_days is null then greatest(o.due_date, p_today)
               else greatest(o.invoice_date + c.habit_days, p_today) end - o.due_date)::int
    from accounting.coll_open_items(p_tenant) o
    left join analytics.ph_compute(p_tenant, p_today) c on c.customer_id = o.customer_id
$$;

-- What the card reads. Owners, admins and accountants only (same gate as the CEO view).
create or replace function analytics.customer_payment_habit(p_tenant uuid, p_limit int default 200)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare v_out jsonb; v_h int;
begin
  perform analytics.ceo_role(p_tenant);
  p_limit := least(greatest(coalesce(p_limit, 200), 1), 500);
  v_h := (analytics.ph_rules()->>'horizon_days')::int;
  with c as (
    select v.*, row_number() over (order by (v.trend = 'slowing') desc nulls last, v.owed desc, v.gap desc nulls last, v.customer_id) rn
      from analytics.ph_compute(p_tenant, current_date) v),
  e as (select x.*, row_number() over (partition by x.customer_id order by x.expected, x.invoice_number) rk
          from analytics.ph_expected(p_tenant, current_date) x)
  select jsonb_build_object(
    'base', accounting.base_currency(p_tenant), 'as_of', current_date,
    'totals', jsonb_build_object('customers', (select count(*) from c),
        'with_history', (select count(*) from c where avg_days is not null),
        'slowing', (select count(*) from c where trend = 'slowing'),
        'faster', (select count(*) from c where trend = 'faster'),
        'paying_late', (select count(*) from c where gap >= (analytics.ph_rules()->>'late_gap')::numeric),
        'open_invoices', (select count(*) from e), 'open_amount', coalesce((select sum(balance) from e), 0),
        'expected_in_days', v_h,
        'expected_soon', coalesce((select sum(balance) from e where expected <= current_date + v_h), 0),
        'expected_soon_count', (select count(*) from e where expected <= current_date + v_h)),
    'customers', coalesce((select jsonb_agg(jsonb_build_object(
        'id', c.customer_id, 'name', c.name, 'payments', c.pay_n, 'invoices_paid', c.inv_n, 'avg_days_to_pay', c.avg_days,
        'terms', c.terms, 'terms_source', c.terms_source, 'gap', c.gap, 'on_time_pct', c.on_time_pct,
        'recent_avg', c.recent_avg, 'prior_avg', c.prior_avg, 'change', c.change, 'trend', c.trend,
        'habit_days', c.habit_days, 'months', c.months, 'open_invoices', c.open_n, 'owed', c.owed, 'owed_late', c.owed_late,
        'next', coalesce((select jsonb_agg(jsonb_build_object('id', e.invoice_id, 'number', e.invoice_number, 'due', e.due_date,
                    'amount', e.balance, 'expected', e.expected, 'basis', e.basis, 'beyond_habit', e.beyond_habit,
                    'days_after_due', e.days_after_due) order by e.rk)
                    from e where e.customer_id = c.customer_id and e.rk <= 5), '[]'::jsonb)) order by c.rn)
        from c where c.rn <= p_limit), '[]'::jsonb))
  into v_out;
  return v_out;
end $$;

-- Weekly (Monday): tell owners about customers whose payments are slowing and who still owe money, up to three per
-- company, once per customer per month.
create or replace function analytics.pay_habit_tick()
returns int language plpgsql volatile security definer set search_path to '' as $$
declare t record; c record; n int := 0; k int; failed int := 0; v_base text;
begin
  for t in select distinct o.tenant_id from accounting.invoices o where o.status in ('sent', 'partial') and o.amount > 0 loop
    begin
      v_base := coalesce((select s.base_currency from accounting.settings s where s.tenant_id = t.tenant_id), 'USD');
      for c in
        select v.customer_id, v.name, v.recent_avg, v.prior_avg, v.terms, v.owed
          from analytics.ph_compute(t.tenant_id, current_date) v
         where v.trend = 'slowing' and v.owed > 0
         order by v.owed desc limit 3
      loop
        insert into crm.notifications (tenant_id, user_id, title, body, link, dedupe_key, category)
        select t.tenant_id, m.user_id, 'Paying slower: ' || left(c.name, 150),
               left(c.name || ' has taken about ' || round(c.recent_avg) || ' days to pay lately, up from about ' || round(c.prior_avg)
                    || ' before' || case when c.terms is not null then ' (their terms are ' || c.terms || ' days)' else '' end
                    || '. They owe ' || round(c.owed) || ' ' || v_base || '. Worth a friendly call before it grows.', 2000),
               '/dashboard/accounting/collections#pay-habit',
               'payhabit:' || c.customer_id || ':' || to_char(current_date, 'YYYY-MM'), 'insights'
          from public.tenant_members m where m.tenant_id = t.tenant_id and m.role = 'owner'
        on conflict do nothing;
        get diagnostics k = row_count;
        n := n + k;
      end loop;
    exception when others then
      failed := failed + 1;
      raise warning 'pay_habit_tick: company % skipped: %', t.tenant_id, sqlerrm;
    end;
  end loop;
  if failed > 0 then raise warning 'pay_habit_tick: % companies skipped', failed; end if;
  return n;
end $$;

revoke all on function analytics.ph_rules(), analytics.ph_events(uuid, date), analytics.ph_compute(uuid, date),
  analytics.ph_expected(uuid, date), analytics.pay_habit_tick() from public, anon, authenticated;
revoke all on function analytics.customer_payment_habit(uuid, int) from public, anon;
grant execute on function analytics.customer_payment_habit(uuid, int) to authenticated;

select cron.schedule('pay-habit-weekly', '38 9 * * 1', 'select analytics.pay_habit_tick()')
 where not exists (select 1 from cron.job where jobname = 'pay-habit-weekly');
