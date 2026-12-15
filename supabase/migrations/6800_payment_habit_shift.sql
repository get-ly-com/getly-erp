-- 6800 Payment habit shift.
--
-- Catches customers who are now paying much slower than their OWN past average, early, before the money turns into bad debt.
--
-- Why this is not the same as the 6240 payment habit trend (build/pay-habit) or the 6500 bad debt provision (build/bad-debt):
--   * 6240 compares the speed of payments that HAVE arrived (last 90 days against the 90 before). A customer who has quietly
--     stopped paying has no recent payments, so a payments-only trend cannot see him. Here the "now" side also counts every
--     open invoice that is already older than the customer's usual days to pay, at its age so far (a floor: it can only get
--     later). That is the earliest moment the shift is visible.
--   * 6500 works per ageing bucket for the whole ledger (how much of 91-180 days old money is lost). This works per customer,
--     against his own history, and deliberately flags him while the money is still young enough to collect.
--   Neither branch is in the base (build/decision-diary), so nothing here calls them; the same sources are read the same way.
--
-- Reused, not rebuilt:
--   accounting.payments + accounting.invoices read with the same filters as 6240 (not voided, not write-offs, sent/part/paid,
--     paid on or after the invoice date, weighted by the base-currency amount);
--   accounting.coll_open_items (collections) for open invoices, balances and disputed flags;
--   analytics.ceo_role for access; crm.notifications with dedupe_key for the nudge.
-- No new tables, rules only, no AI. Nothing is written except notifications.
--
-- Rules (all thresholds in analytics.ps6800_rules):
--   baseline   payments 91-455 days ago (a full year that ends before the recent window). Payment-weighted days to pay
--              (payment date - invoice date). Needs 3 payments.
--   now        payments in the last 90 days (days to pay), plus open, not disputed invoices whose age today is already past
--              the baseline (age so far). Weighted by money. Needs at least 1 such signal.
--   shift      now >= baseline + 15 days AND now >= baseline x 1.5. 'strong' when now >= baseline x 2 or + 45 days.
--   stage      'early' while no open invoice of the customer is more than 90 days past due; 'late' once one is (already in
--              the bad-debt zone; still listed, sorted after the early ones because the card is about catching it early).
--   at risk    the open balance of invoices already past the customer's usual days to pay.
--              Disputed invoices are left out (collections handles them as disputes).

create or replace function analytics.ps6800_rules()
returns jsonb language sql immutable set search_path to '' as $$
  select '{"recent_days":90,"base_days":365,"min_base":3,"min_extra_days":15,"min_ratio":1.5,"strong_ratio":2.0,"strong_extra":45,"late_past_due":90}'::jsonb
$$;

-- Payment rows with days to pay. No role check (callers do it).
create or replace function analytics.ps6800_events(p_tenant uuid, p_today date)
returns table (customer_id uuid, paid_d date, dtp int, w numeric)
language sql stable security definer set search_path to '' as $$
  select e.customer_id, e.paid_d, (e.paid_d - e.inv_d)::int, e.w
    from (
      select i.customer_id, coalesce(i.invoice_date, i.created_at::date) inv_d, p.payment_date paid_d,
             coalesce(nullif(p.base_amount, 0), p.amount * coalesce(nullif(p.exchange_rate, 0), 1)) w
        from accounting.payments p
        join accounting.invoices i on i.id = p.invoice_id and i.tenant_id = p_tenant
       where p.tenant_id = p_tenant and p.voided_at is null and not coalesce(p.is_write_off, false)
         and i.status in ('sent', 'partial', 'paid') and i.customer_id is not null
         and p.payment_date > p_today - ((analytics.ps6800_rules()->>'recent_days')::int + (analytics.ps6800_rules()->>'base_days')::int)
         and p.payment_date <= p_today) e
   where e.paid_d >= e.inv_d and e.w > 0
$$;

-- One row per customer with a baseline. No role check.
create or replace function analytics.ps6800_compute(p_tenant uuid, p_today date default current_date)
returns table (customer_id uuid, name text, base_n int, base_days numeric, recent_n int, recent_days numeric,
               open_past_n int, now_days numeric, extra_days numeric, ratio numeric, shifted boolean, strength text,
               stage text, owed numeric, at_risk numeric, oldest_open_days int, max_past_due int)
language sql stable security definer set search_path to '' as $$
  with r as (select analytics.ps6800_rules() j),
  ev as (select * from analytics.ps6800_events(p_tenant, p_today)),
  b as (
    select e.customer_id, count(*)::int n, sum(e.dtp * e.w) / sum(e.w) avg_d
      from ev e cross join r where e.paid_d <= p_today - (r.j->>'recent_days')::int
     group by e.customer_id having count(*) >= (select (j->>'min_base')::int from r)),
  oi as (select o.* from accounting.coll_open_items(p_tenant) o where coalesce(o.base_balance, 0) > 0.004),
  sig as (  -- the "now" side: recent payments and open invoices already past the baseline
    select e.customer_id, e.dtp::numeric d, e.w, false is_open
      from ev e cross join r where e.paid_d > p_today - (r.j->>'recent_days')::int
    union all
    select o.customer_id, (p_today - o.invoice_date)::numeric, o.base_balance, true
      from oi o join b on b.customer_id = o.customer_id
     where not coalesce(o.disputed, false) and p_today - o.invoice_date > b.avg_d),
  nw as (
    select s.customer_id, count(*) filter (where not s.is_open)::int rn,
           sum(s.d * s.w) filter (where not s.is_open) / nullif(sum(s.w) filter (where not s.is_open), 0) ravg,
           count(*) filter (where s.is_open)::int on_, sum(s.d * s.w) / sum(s.w) now_d
      from sig s group by s.customer_id),
  ow as (
    select o.customer_id, sum(o.base_balance) owed,
           sum(o.base_balance) filter (where p_today - o.invoice_date > b.avg_d and not coalesce(o.disputed, false)) at_risk,
           max(p_today - o.invoice_date)::int oldest, max(p_today - o.due_date)::int max_pd
      from oi o join b on b.customer_id = o.customer_id group by o.customer_id)
  select c.id, c.name, b.n, round(b.avg_d, 1), coalesce(nw.rn, 0), round(nw.ravg, 1), coalesce(nw.on_, 0),
         round(nw.now_d, 1), round(nw.now_d - b.avg_d, 1), round(nw.now_d / nullif(b.avg_d, 0), 2),
         coalesce(nw.now_d >= b.avg_d + (r.j->>'min_extra_days')::numeric
                  and nw.now_d >= b.avg_d * (r.j->>'min_ratio')::numeric, false),
         case when nw.now_d >= b.avg_d + (r.j->>'min_extra_days')::numeric and nw.now_d >= b.avg_d * (r.j->>'min_ratio')::numeric then
           case when nw.now_d >= b.avg_d * (r.j->>'strong_ratio')::numeric or nw.now_d >= b.avg_d + (r.j->>'strong_extra')::numeric
                then 'strong' else 'clear' end end,
         case when coalesce(ow.max_pd, 0) > (r.j->>'late_past_due')::int then 'late' else 'early' end,
         round(coalesce(ow.owed, 0), 2), round(coalesce(ow.at_risk, 0), 2), ow.oldest, ow.max_pd
    from b
    join accounting.customers c on c.id = b.customer_id and c.tenant_id = p_tenant
    cross join r
    left join nw on nw.customer_id = b.customer_id
    left join ow on ow.customer_id = b.customer_id
   where c.is_active
$$;

-- What the card reads. Owners, admins and accountants only.
create or replace function analytics.ps6800_payment_shift(p_tenant uuid, p_limit int default 50)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare v_out jsonb;
begin
  perform analytics.ceo_role(p_tenant);
  p_limit := least(greatest(coalesce(p_limit, 50), 1), 200);
  with c as (select * from analytics.ps6800_compute(p_tenant, current_date)),
  s as (select c.*, row_number() over (order by (c.stage = 'early') desc, (c.strength = 'strong') desc, c.at_risk desc,
                                               c.extra_days desc, c.customer_id) rn
          from c where c.shifted)
  select jsonb_build_object(
    'base', coalesce(accounting.base_currency(p_tenant), 'USD'), 'as_of', current_date, 'rules', analytics.ps6800_rules(),
    'totals', jsonb_build_object(
        'with_baseline', (select count(*) from c),
        'shifted', (select count(*) from s), 'strong', (select count(*) from s where strength = 'strong'),
        'early', (select count(*) from s where stage = 'early'),
        'at_risk', coalesce((select sum(at_risk) from s), 0),
        'at_risk_early', coalesce((select sum(at_risk) from s where stage = 'early'), 0)),
    'customers', coalesce((select jsonb_agg(jsonb_build_object(
        'id', s.customer_id, 'name', s.name, 'usual_days', s.base_days, 'usual_payments', s.base_n,
        'now_days', s.now_days, 'recent_payments', s.recent_n, 'recent_days', s.recent_days, 'open_past_usual', s.open_past_n,
        'extra_days', s.extra_days, 'ratio', s.ratio, 'strength', s.strength, 'stage', s.stage,
        'owed', s.owed, 'at_risk', s.at_risk, 'oldest_open_days', s.oldest_open_days, 'max_past_due', s.max_past_due)
        order by s.rn) from s where s.rn <= p_limit), '[]'::jsonb))
  into v_out;
  return v_out;
end $$;

-- Daily: tell owners about early-stage shifts with money at risk, up to three per company, once per customer per month.
create or replace function analytics.ps6800_notify_all()
returns int language plpgsql volatile security definer set search_path to '' as $$
declare t record; c record; n int := 0; k int; failed int := 0; v_base text;
begin
  for t in select distinct o.tenant_id from accounting.invoices o where o.status in ('sent', 'partial') loop
    begin
      v_base := coalesce(accounting.base_currency(t.tenant_id), 'USD');
      for c in
        select v.* from analytics.ps6800_compute(t.tenant_id, current_date) v
         where v.shifted and v.stage = 'early' and v.at_risk > 0
         order by (v.strength = 'strong') desc, v.at_risk desc limit 3
      loop
        insert into crm.notifications (tenant_id, user_id, title, body, link, dedupe_key, category)
        select t.tenant_id, m.user_id, 'Paying much slower than usual: ' || left(c.name, 150),
               left(c.name || ' usually pays in about ' || round(c.base_days) || ' days. Lately it is about ' || round(c.now_days)
                    || ' days and still rising. ' || round(c.at_risk) || ' ' || v_base
                    || ' is already past their usual. Call now, before it becomes bad debt.', 2000),
               '/dashboard/accounting/collections#pay-shift',
               'payshift:' || c.customer_id || ':' || to_char(current_date, 'YYYY-MM'), 'insights'
          from public.tenant_members m where m.tenant_id = t.tenant_id and m.role = 'owner'
        on conflict do nothing;
        get diagnostics k = row_count;
        n := n + k;
      end loop;
    exception when others then
      failed := failed + 1;
      raise warning 'ps6800_notify_all: company % skipped: %', t.tenant_id, sqlerrm;
    end;
  end loop;
  return n;
end $$;

revoke all on function analytics.ps6800_rules(), analytics.ps6800_events(uuid, date), analytics.ps6800_compute(uuid, date),
  analytics.ps6800_notify_all() from public, anon, authenticated;
revoke all on function analytics.ps6800_payment_shift(uuid, int) from public, anon;
grant execute on function analytics.ps6800_payment_shift(uuid, int) to authenticated;

select cron.schedule('ps6800-payment-shift-daily', '30 12 * * *', 'select analytics.ps6800_notify_all()')
 where not exists (select 1 from cron.job where jobname = 'ps6800-payment-shift-daily');
