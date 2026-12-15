-- 6490 Quote-to-cash speed.
--
-- For the deals the company won in the last 12 months: how many days each step really took, from the quote being sent
-- to the money arriving, which step is the slowest, how it differs by salesperson, and whether each step is getting
-- slower or quicker.
--
--   1 Sent to accepted        quote sent (core.events 'quote.sent', else the issue date) -> accepted_at
--   2 Accepted to order       accepted -> the sales order made from the quote (revenue.orders.quote_id, not cancelled)
--   3 Order to delivered      order (or acceptance when there is no order) -> first delivered delivery note
--   4 Delivered to invoiced   delivery (or the order, or acceptance, whichever came last) -> first live invoice
--   5 Invoiced to paid        first live invoice -> the day the last linked invoice was fully paid
--   0 Sent to paid            the whole way, only quotes that went all the way
-- A quote counts in a step only when both ends are recorded, so a quote with no order or no delivery simply skips those
-- steps; a step that would run backwards (invoice raised before delivery, say) is left out of that step, not forced to 0.
--
-- Reused, nothing duplicated (no new tables, no new columns):
--   crm.quotes, core.events 'quote.sent' (3010)   same "won" and "sent" definitions as the quote lab (5750) and the
--                                                  quote chase (6220); the chase covers what happens BEFORE an answer, this
--                                                  covers what happens AFTER it
--   revenue.orders / revenue.deliveries / accounting.proformas   the same links the unbilled work finder (5960) follows
--                                                  (quote -> proforma / order -> delivery -> invoice). The finder lists work
--                                                  waiting to be billed right now; this measures how long billing took
--   accounting.payments                            same filter as the customer payment habit (6240): not voided, not a
--                                                  write-off. 6240 is per customer against terms; this is the whole path
--   lead_to_cash (1630)                            already shows median days per stage from lead to paid in one flow with
--                                                  no delivery step, no salesperson and no trend; this adds those
--   crm.deals.owner_id (as the rep scoreboard 5940) else the quote's creator, for "by salesperson"
-- "Live invoice" = sent, part paid or paid (not draft, not void), the same as 1630. If a quote has several invoices (one
-- per delivery, say) "invoiced" is the first and "paid" the day the last one was fully paid; while one is still open the
-- quote has no paid date.
-- Trend: each step's median for steps that ENDED in the last 90 days against the 90 days before (a step counts on the day
-- it finished, so slow quotes still waiting for payment do not flatter the recent numbers). 5+ days is slower or quicker;
-- each side needs 3 steps. The slowest step needs 5 measured quotes; a salesperson's figure needs 3.
-- Owners, admins and accountants only (analytics.ceo_role). Monthly job on the 1st at 10:48 UTC tells owners once a month
-- when a step has got 5+ days slower. Rules only, no AI.
-- Undo: supabase/rollback/6490_quote_to_cash_down.sql

create or replace function analytics.q2c_rules()
returns jsonb language sql immutable set search_path to '' as $$
  select '{"months":12,"min_n":5,"window_min":3,"rep_min_n":3,"window_days":90,"trend_days":5}'::jsonb
$$;

-- One row per quote won in the window with the day each step happened. No role check (callers do it).
create or replace function analytics.q2c_quotes(p_tenant uuid, p_today date default current_date)
returns table (quote_id uuid, quote_number text, staff uuid, won_d date, sent_d date, acc_d date, ord_d date,
               del_d date, inv_d date, paid_d date, n_inv int)
language sql stable security definer set search_path to '' as $$
  with q as (
    select x.id, x.quote_number, x.invoice_id, x.accepted_at, x.issue_date, x.deal_id,
           coalesce(dl.owner_id, x.created_by) staff
      from crm.quotes x
      left join crm.deals dl on dl.id = x.deal_id and dl.tenant_id = p_tenant
     where x.tenant_id = p_tenant and x.status not in ('draft', 'declined')
       and (x.status = 'accepted' or x.invoice_id is not null)),
  sent as (
    select e.entity_id, (min(e.occurred_at) at time zone 'UTC')::date d
      from core.events e where e.tenant_id = p_tenant and e.event_type = 'quote.sent' group by e.entity_id),
  ord as (
    select o.quote_id, o.id order_id, o.order_date, o.invoice_id
      from revenue.orders o
     where o.tenant_id = p_tenant and o.quote_id is not null and o.status <> 'cancelled'),
  dlv as (
    select o.quote_id, d.id, coalesce(d.delivered_on, d.delivered_at::date) dd, d.invoice_id
      from revenue.deliveries d join ord o on o.order_id = d.order_id
     where d.tenant_id = p_tenant and d.status = 'delivered'),
  links as (
    select q.id quote_id, q.invoice_id inv from q where q.invoice_id is not null
    union select o.quote_id, o.invoice_id from ord o where o.invoice_id is not null
    union select d.quote_id, d.invoice_id from dlv d where d.invoice_id is not null
    union select f.quote_id, f.invoice_id from accounting.proformas f
           where f.tenant_id = p_tenant and f.quote_id is not null and f.invoice_id is not null and f.cancelled_at is null
    union select o.quote_id, f.invoice_id from accounting.proformas f join ord o on o.order_id = f.order_id
           where f.tenant_id = p_tenant and f.invoice_id is not null and f.cancelled_at is null),
  inv as (
    select l.quote_id, i.id, coalesce(i.invoice_date, i.created_at::date) idate,
           case when i.status = 'paid' then
             (select max(p.payment_date) from accounting.payments p
               where p.tenant_id = p_tenant and p.invoice_id = i.id and p.voided_at is null and not coalesce(p.is_write_off, false))
           end pdate
      from links l join accounting.invoices i on i.id = l.inv and i.tenant_id = p_tenant
     where i.status in ('sent', 'partial', 'paid')),
  ia as (
    select quote_id, count(*)::int n, min(idate) first_inv,
           case when count(*) = count(pdate) then max(pdate) end last_paid
      from inv group by quote_id)
  select q.id, q.quote_number, q.staff,
         coalesce(q.accepted_at::date, ia.first_inv), coalesce(s.d, q.issue_date), q.accepted_at::date,
         (select min(o.order_date) from ord o where o.quote_id = q.id),
         (select min(d.dd) from dlv d where d.quote_id = q.id),
         ia.first_inv, ia.last_paid, coalesce(ia.n, 0)
    from q
    left join sent s on s.entity_id = q.id
    left join ia on ia.quote_id = q.id
   where coalesce(q.accepted_at::date, ia.first_inv) > p_today - ((analytics.q2c_rules()->>'months')::int * 30)
     and coalesce(q.accepted_at::date, ia.first_inv) <= p_today
$$;

-- The whole answer for one company. No role check: callers are quote_to_cash (checks) and the monthly job.
create or replace function analytics.q2c_build(p_tenant uuid, p_today date default current_date)
returns jsonb language sql stable security definer set search_path to '' as $$
  with r as (select analytics.q2c_rules() j),
  p as (select (j->>'min_n')::int v_n, (j->>'window_days')::int v_w, (j->>'window_min')::int v_wm,
               (j->>'rep_min_n')::int v_rn, (j->>'trend_days')::numeric v_t, (j->>'months')::int v_m from r),
  m as materialized (select * from analytics.q2c_quotes(p_tenant, p_today)),
  s as materialized (
    select m.quote_id, m.staff, v.step, (v.t - v.f)::int days, v.t end_d
      from m cross join lateral (values
        (1, m.sent_d, m.acc_d), (2, m.acc_d, m.ord_d), (3, coalesce(m.ord_d, m.acc_d), m.del_d),
        (4, greatest(m.del_d, m.ord_d, m.acc_d), m.inv_d), (5, m.inv_d, m.paid_d), (0, m.sent_d, m.paid_d)) v(step, f, t)
     where v.f is not null and v.t is not null and v.t >= v.f and v.t <= p_today),
  sm as (
    select s.step, count(*)::int n, percentile_cont(0.5) within group (order by s.days) med,
           count(*) filter (where s.end_d > p_today - p.v_w)::int rn,
           percentile_cont(0.5) within group (order by s.days) filter (where s.end_d > p_today - p.v_w) rmed,
           count(*) filter (where s.end_d <= p_today - p.v_w and s.end_d > p_today - 2 * p.v_w)::int pn,
           percentile_cont(0.5) within group (order by s.days)
             filter (where s.end_d <= p_today - p.v_w and s.end_d > p_today - 2 * p.v_w) pmed
      from s cross join p group by s.step),
  st as (
    select g.step, coalesce(sm.n, 0) n, round(sm.med::numeric, 1) med, coalesce(sm.rn, 0) rn, round(sm.rmed::numeric, 1) rmed,
           coalesce(sm.pn, 0) pn, round(sm.pmed::numeric, 1) pmed,
           case when sm.rn >= p.v_wm and sm.pn >= p.v_wm then round((sm.rmed - sm.pmed)::numeric, 1) end change
      from generate_series(0, 5) g(step) cross join p left join sm on sm.step = g.step),
  steps as (
    select coalesce(jsonb_agg(jsonb_build_object(
      'step', st.step,
      'name', case st.step when 1 then 'Sent to accepted' when 2 then 'Accepted to order' when 3 then 'Order to delivered'
                           when 4 then 'Delivered to invoiced' when 5 then 'Invoiced to paid' else 'Sent to paid' end,
      'measured', st.n, 'median_days', st.med,
      'recent_n', st.rn, 'recent_median', case when st.rn >= p.v_wm then st.rmed end,
      'prior_n', st.pn, 'prior_median', case when st.pn >= p.v_wm then st.pmed end,
      'change', st.change,
      'trend', case when st.change is null then null when st.change >= p.v_t then 'slower'
                    when st.change <= -p.v_t then 'quicker' else 'steady' end) order by st.step), '[]'::jsonb) j
      from st cross join p),
  slow as (
    select jsonb_build_object('step', x.step, 'median_days', x.med, 'measured', x.n) j
      from st x cross join p where x.step between 1 and 5 and x.n >= p.v_n order by x.med desc, x.step limit 1),
  rs as (select s.staff, s.step, count(*)::int n, percentile_cont(0.5) within group (order by s.days) med from s group by s.staff, s.step),
  ok as (select rs.* from rs cross join p where rs.n >= p.v_rn),
  sl as (select distinct on (o.staff) o.staff, o.step, o.med from ok o where o.step between 1 and 5 order by o.staff, o.med desc, o.step),
  cm as (select med from sm where step = 0),
  won as (select m.staff, count(*)::int won_n from m group by m.staff),
  one as (
    select w.staff, w.won_n, u.email,
           coalesce((select jsonb_object_agg(o.step::text, jsonb_build_object('n', o.n, 'median_days', round(o.med::numeric, 1)))
                       from ok o where o.staff is not distinct from w.staff), '{}'::jsonb) steps,
           (select round(o.med::numeric, 1) from ok o where o.staff is not distinct from w.staff and o.step = 0) total_med,
           (select o.n from ok o where o.staff is not distinct from w.staff and o.step = 0) total_n,
           (select x.step from sl x where x.staff is not distinct from w.staff) slow_step,
           (select round(x.med::numeric, 1) from sl x where x.staff is not distinct from w.staff) slow_med
      from won w left join auth.users u on u.id = w.staff),
  reps as (
    select coalesce(jsonb_agg(jsonb_build_object(
      'user_id', one.staff, 'email', one.email, 'won', one.won_n, 'steps', one.steps,
      'total_median', one.total_med, 'total_measured', one.total_n,
      'vs_company', case when one.total_med is not null and (select med from cm) is not null
                         then round(one.total_med - (select med from cm)::numeric, 1) end,
      'slowest_step', one.slow_step, 'slowest_median', one.slow_med)
      order by one.won_n desc, one.staff nulls last), '[]'::jsonb) j from one),
  mo as (
    select to_char(date_trunc('month', s.end_d), 'YYYY-MM') mth, count(*)::int n, percentile_cont(0.5) within group (order by s.days) med
      from s where s.step = 0 group by 1),
  trend as (
    select coalesce(jsonb_agg(jsonb_build_object('month', k.mth, 'median_days', case when mo.n >= 1 then round(mo.med::numeric, 1) end,
                  'measured', coalesce(mo.n, 0)) order by k.ord desc), '[]'::jsonb) j
      from (select g.k ord, to_char(date_trunc('month', p_today) - (g.k || ' months')::interval, 'YYYY-MM') mth
              from generate_series(0, 11) g(k)) k
      left join mo on mo.mth = k.mth)
  select jsonb_build_object('as_of', p_today, 'months', p.v_m, 'min_measured', p.v_n, 'window_days', p.v_w,
    'totals', jsonb_build_object('won', (select count(*) from m), 'ordered', (select count(*) from m where ord_d is not null),
      'delivered', (select count(*) from m where del_d is not null), 'invoiced', (select count(*) from m where inv_d is not null),
      'paid', (select count(*) from m where paid_d is not null)),
    'steps', steps.j, 'slowest', (select j from slow), 'reps', reps.j, 'trend', trend.j,
    'waiting', jsonb_build_object(
      'to_invoice', (select count(*) from m where inv_d is null),
      'to_invoice_oldest_days', (select max(p_today - greatest(coalesce(del_d, ord_d, acc_d, won_d), won_d)) from m where inv_d is null),
      'to_pay', (select count(*) from m where inv_d is not null and paid_d is null),
      'to_pay_oldest_days', (select max(p_today - inv_d) from m where inv_d is not null and paid_d is null)))
    from p, steps, reps, trend
$$;

-- What the card reads. Owners, admins and accountants only (same gate as the CEO view).
create or replace function analytics.quote_to_cash(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
begin
  perform analytics.ceo_role(p_tenant);
  return analytics.q2c_build(p_tenant, current_date);
end $$;

-- Monthly (1st): tell owners when a step has got 5+ days slower (last 90 days against the 90 before). One note per company
-- per month, naming the slowest of them.
create or replace function analytics.quote_to_cash_tick()
returns int language plpgsql volatile security definer set search_path to '' as $$
declare t record; s jsonb; n int := 0; k int; failed int := 0;
begin
  for t in select distinct q.tenant_id from crm.quotes q where q.status = 'accepted' and q.accepted_at > now() - interval '12 months' loop
    begin
      select x into s from jsonb_array_elements(analytics.q2c_build(t.tenant_id, current_date)->'steps') x
       where x->>'trend' = 'slower' and (x->>'step')::int between 1 and 5
       order by (x->>'change')::numeric desc limit 1;
      if s is not null then
        insert into crm.notifications (tenant_id, user_id, title, body, link, dedupe_key, category)
        select t.tenant_id, m.user_id, 'A step in quote-to-cash is getting slower',
               left('"' || (s->>'name') || '" took about ' || round((s->>'recent_median')::numeric) || ' days over the last '
                    || (analytics.q2c_rules()->>'window_days') || ' days, up from about ' || round((s->>'prior_median')::numeric)
                    || ' before. See where the time goes on the CEO view.', 2000),
               '/dashboard/analytics/ceo#quote-to-cash',
               'q2c:' || to_char(current_date, 'YYYY-MM'), 'insights'
          from public.tenant_members m where m.tenant_id = t.tenant_id and m.role = 'owner'
        on conflict do nothing;
        get diagnostics k = row_count;
        n := n + k;
      end if;
    exception when others then
      failed := failed + 1;
      raise warning 'quote_to_cash_tick: company % skipped: %', t.tenant_id, sqlerrm;
    end;
  end loop;
  if failed > 0 then raise warning 'quote_to_cash_tick: % companies skipped', failed; end if;
  return n;
end $$;

revoke all on function analytics.q2c_rules(), analytics.q2c_quotes(uuid, date),
  analytics.q2c_build(uuid, date), analytics.quote_to_cash_tick() from public, anon, authenticated;
revoke all on function analytics.quote_to_cash(uuid) from public, anon;
grant execute on function analytics.quote_to_cash(uuid) to authenticated;

select cron.schedule('quote-to-cash-monthly', '48 10 1 * *', 'select analytics.quote_to_cash_tick()')
 where not exists (select 1 from cron.job where jobname = 'quote-to-cash-monthly');
