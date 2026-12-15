-- 6400 Overhead creep.
--
-- Fixed costs (rent, software, support-staff pay, insurance...) tend to grow a little every year and nobody notices, because
-- no single month looks wrong. This sets the last 12 full months of each fixed cost account against the 12 before it, and
-- against how much sales grew over the same time. An account is "creeping" when it grew at least 10 points faster than
-- sales; the growth gap in money is what it cost over the last 12 months beyond the growth that sales alone would explain:
--     gap = last 12 months - (the 12 before x (1 + sales growth))
-- Sales growth below zero counts as zero, so a falling year does not make a flat cost look like creep.
--
-- Rules, so no false alarms:
--   * needs sales in at least 6 months of the earlier 12 (otherwise the company is too young to compare: nothing is drawn)
--   * the gap must also be at least 0.25 percent of the last 12 months of sales
--   * "one big month": if an account active in 3 or more months rose mostly because of one month (that month alone is 70
--     percent or more of the rise), it is shown as a one-off, not as creep, and is left out of the headline gap
--   * "new cost": no spend at all in the earlier 12 months and 3 or more active months in the last 12; shown separately
-- Each creeping account gets a plain sentence: how much it rose, against sales, the gap in money, and whether it stepped up in
-- one month (and which) or crept up through the year.
--
-- Reused, not duplicated:
--   5690 break-even clock: analytics.be_class sorts accounts into fixed, variable and ignored, be_fixed_group names the kind of
--        fixed cost, be_daily gives the sales (same sales definition as the clock). This migration needs 5690 applied first.
--        The clock answers "which day do fixed costs get covered this month"; this answers "which fixed costs are outgrowing sales".
--   5830 budget autopilot: it already works out growth per account for next year's BUDGET (capped at 30 percent, all accounts).
--        This looks backward at fixed costs only, against sales growth, and puts the gap in money. It reads the same ledger tables.
--   5640 recurring spend audit: it finds repeating supplier bills and expenses and their creep since first seen, per supplier or
--        description, with cancel or keep flags. This reads the ledger per account and compares with sales, so it also covers
--        payroll and rent that never pass through a bill. Items can overlap in subject but not in the question asked.
-- No new tables. Owners, admins and accountants (analytics.ceo_role), like the CEO view.
-- Monthly job at 10:30 UTC on the 5th (the previous month is closed by then): tells owners once a month when something is creeping.
-- Undo: supabase/rollback/6400_overhead_creep_down.sql

do $$
begin
  if to_regprocedure('analytics.be_class(text,text,text)') is null
     or to_regprocedure('analytics.be_daily(uuid,date,date)') is null
     or to_regprocedure('analytics.be_fixed_group(text)') is null then
    raise exception '6400 needs migration 5690 (break-even clock) applied first';
  end if;
end $$;

-- The whole answer for one company. No role check: callers are overhead_creep (checks) and the monthly job.
create or replace function analytics.oc_build(p_tenant uuid, p_today date default current_date)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare
  v_te date := date_trunc('month', p_today)::date - 1;
  v_cs date := (date_trunc('month', p_today) - interval '12 months')::date;
  v_ps date := (date_trunc('month', p_today) - interval '24 months')::date;
  v_pe date := (date_trunc('month', p_today) - interval '12 months')::date - 1;
  v_rev_c numeric; v_rev_p numeric; v_rev_pm int;
  v_g numeric; v_gf numeric; v_min numeric;
  v_cur text := coalesce(accounting.base_currency(p_tenant), 'USD');
  v_items jsonb; v_sentence text;
  v_oh_c numeric; v_oh_p numeric; v_gap numeric; v_n_creep int; v_new numeric; v_n_new int; v_n_one int; v_n_acct int;
begin
  select coalesce(sum(revenue), 0) into v_rev_c from analytics.be_daily(p_tenant, v_cs, v_te);
  select coalesce(sum(t.revenue), 0), count(distinct date_trunc('month', t.d)) filter (where t.revenue > 0)
    into v_rev_p, v_rev_pm from analytics.be_daily(p_tenant, v_ps, v_pe) t;

  if v_rev_p <= 0 or v_rev_pm < 6 or v_rev_c <= 0 then
    return jsonb_build_object('status', 'not_enough_history', 'currency', v_cur, 'from', v_cs, 'to', v_te,
      'sentence', 'There is not enough sales history yet (6 months in the year before the last 12) to compare fixed costs with sales.');
  end if;

  v_g := v_rev_c / v_rev_p - 1;
  v_gf := greatest(v_g, 0);
  v_min := 0.0025 * v_rev_c;

  with m as (
    select a.id, a.code, a.name, date_trunc('month', e.entry_date)::date as mth, (e.entry_date >= v_cs) as cur,
           sum(jl.debit - jl.credit) as amt
      from accounting.journal_lines jl
      join accounting.journal_entries e on e.id = jl.entry_id
      join accounting.accounts a on a.id = jl.account_id
     where jl.tenant_id = p_tenant and e.tenant_id = p_tenant and e.source_type <> 'closing'
       and e.entry_date between v_ps and v_te
       and a.type = 'expense' and analytics.be_class(a.type, a.name, a.code) = 'fixed'
     group by a.id, a.code, a.name, date_trunc('month', e.entry_date), (e.entry_date >= v_cs)
  ), acct as (
    select id, code, name,
           coalesce(sum(amt) filter (where cur), 0) as cur_amt,
           coalesce(sum(amt) filter (where not cur), 0) as prior_amt,
           count(*) filter (where cur and amt > 0) as c_act,
           count(*) filter (where not cur and amt > 0) as p_act,
           coalesce(max(amt) filter (where cur), 0) as c_max
      from m group by id, code, name
  ), suf as (
    select m.id, m.mth,
           bool_and(m.amt >= 1.1 * (ac.prior_amt / ac.p_act)) over (partition by m.id order by m.mth
             rows between current row and unbounded following) as ok
      from m join acct ac on ac.id = m.id
     where m.cur and m.amt > 0 and ac.p_act > 0 and ac.prior_amt > 0
  ), step as (
    select id, min(mth) filter (where ok) as step_m, min(mth) as first_m from suf group by id
  ), cls as (
    select ac.*, st.step_m, st.first_m,
           ac.prior_amt * (1 + v_gf) as bench,
           ac.cur_amt - ac.prior_amt * (1 + v_gf) as gap,
           case when ac.prior_amt > 0 then ac.cur_amt / ac.prior_amt - 1 end as g_acct,
           (ac.prior_amt > 0 and ac.cur_amt > ac.prior_amt
              and (ac.cur_amt / ac.prior_amt - 1) - v_gf >= 0.10
              and ac.cur_amt - ac.prior_amt * (1 + v_gf) >= v_min) as grows,
           (ac.c_act >= 3 and ac.cur_amt > ac.prior_amt
              and (ac.c_max - ac.prior_amt / greatest(ac.p_act, 1)) >= 0.7 * (ac.cur_amt - ac.prior_amt)) as lump
      from acct ac left join step st on st.id = ac.id
  ), typed as (
    select c.*,
           case when c.prior_amt <= 0 and c.cur_amt >= v_min and c.c_act >= 3 then 'new'
                when c.grows and c.lump then 'one_off'
                when c.grows then 'creep'
                else 'ok' end as status
      from cls c
  )
  select coalesce(jsonb_agg(jsonb_build_object(
           'account_id', t.id, 'code', t.code, 'account', t.name, 'group', analytics.be_fixed_group(t.name),
           'status', t.status, 'last_12m', round(t.cur_amt, 2), 'prior_12m', round(t.prior_amt, 2),
           'growth_pct', case when t.g_acct is not null then round(100 * t.g_acct, 1) end,
           'expected', round(t.bench, 2), 'gap', round(case when t.status = 'new' then t.cur_amt else t.gap end, 2),
           'step_month', case when t.status = 'creep' and t.step_m is not null and t.step_m > t.first_m then t.step_m end,
           'why', case t.status
             when 'creep' then format('%s rose %s%% (%s to %s) while sales rose %s%%, so %s of the last 12 months is more than sales growth explains%s.',
                t.name, to_char(round(100 * t.g_acct), 'FM999,990'), to_char(round(t.prior_amt), 'FM999,999,999,990'),
                to_char(round(t.cur_amt), 'FM999,999,999,990'), to_char(round(100 * v_g), 'FM999,990'),
                to_char(round(t.gap), 'FM999,999,999,990'),
                case when t.step_m is null then ', creeping up through the year'
                     when t.step_m = t.first_m then ', and has run higher all year'
                     else ', stepping up in ' || to_char(t.step_m, 'FMMon YYYY') end)
             when 'one_off' then format('%s rose %s%% (%s to %s), but mostly in one month, so it looks like a one-off and not creep.',
                t.name, to_char(round(100 * t.g_acct), 'FM999,990'), to_char(round(t.prior_amt), 'FM999,999,999,990'),
                to_char(round(t.cur_amt), 'FM999,999,999,990'))
             else format('%s is new: nothing in the 12 months before, %s in the last 12 across %s months.',
                t.name, to_char(round(t.cur_amt), 'FM999,999,999,990'), t.c_act) end
         ) order by case t.status when 'creep' then 0 when 'new' then 1 else 2 end,
                    case when t.status = 'new' then t.cur_amt else t.gap end desc) filter (where t.status <> 'ok'), '[]'::jsonb),
         coalesce(sum(t.cur_amt), 0), coalesce(sum(t.prior_amt), 0),
         coalesce(sum(t.gap) filter (where t.status = 'creep'), 0),
         (count(*) filter (where t.status = 'creep'))::int,
         coalesce(sum(t.cur_amt) filter (where t.status = 'new'), 0),
         (count(*) filter (where t.status = 'new'))::int,
         (count(*) filter (where t.status = 'one_off'))::int,
         count(*)::int
    into v_items, v_oh_c, v_oh_p, v_gap, v_n_creep, v_new, v_n_new, v_n_one, v_n_acct
    from typed t;

  v_sentence := case
    when v_n_acct = 0 then 'No fixed costs are booked in the last 24 months.'
    when v_n_creep = 0 then format('Sales grew %s%% and fixed costs grew %s%%. No fixed cost account is growing faster than sales.',
         to_char(round(100 * v_g), 'FM999,990'), to_char(round(100 * (case when v_oh_p > 0 then v_oh_c / v_oh_p - 1 else 0 end)), 'FM999,990'))
    else format('%s fixed cost account%s grew faster than sales (up %s%%) and cost %s more than sales growth explains over the last 12 months.',
         v_n_creep, case when v_n_creep = 1 then '' else 's' end, to_char(round(100 * v_g), 'FM999,990'),
         to_char(round(v_gap), 'FM999,999,999,990')) end;

  return jsonb_build_object(
    'status', case when v_n_acct = 0 then 'no_overhead' else 'ok' end, 'currency', v_cur,
    'from', v_cs, 'to', v_te, 'prior_from', v_ps, 'prior_to', v_pe,
    'revenue_last_12m', round(v_rev_c, 2), 'revenue_prior_12m', round(v_rev_p, 2), 'revenue_growth_pct', round(100 * v_g, 1),
    'overhead_last_12m', round(v_oh_c, 2), 'overhead_prior_12m', round(v_oh_p, 2),
    'overhead_growth_pct', case when v_oh_p > 0 then round(100 * (v_oh_c / v_oh_p - 1), 1) end,
    'overhead_pct_of_sales', round(100 * v_oh_c / v_rev_c, 1),
    'overhead_pct_of_sales_prior', round(100 * v_oh_p / v_rev_p, 1),
    'creep_gap', round(v_gap, 2), 'creep_count', v_n_creep, 'new_cost', round(v_new, 2), 'new_count', v_n_new,
    'one_off_count', v_n_one, 'accounts', v_n_acct, 'items', v_items, 'sentence', v_sentence);
end $$;

-- What the card calls
create or replace function analytics.overhead_creep(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
begin
  perform analytics.ceo_role(p_tenant);
  return analytics.oc_build(p_tenant, current_date);
end $$;

-- Monthly: tell the owners once a month when fixed costs are creeping past sales growth.
create or replace function analytics.overhead_creep_notify_all()
returns int language plpgsql volatile security definer set search_path to '' as $$
declare t record; g jsonb; n int := 0; v_key text := to_char(current_date, 'YYYY-MM');
begin
  for t in
    select distinct m2.tenant_id from public.tenant_members m2
     where m2.role = 'owner'
       and exists (select 1 from accounting.journal_entries e where e.tenant_id = m2.tenant_id and e.entry_date >= current_date - 40)
  loop
    begin
      g := analytics.oc_build(t.tenant_id, current_date);
      if g->>'status' = 'ok' and (g->>'creep_count')::int > 0 then
        insert into crm.notifications (tenant_id, user_id, title, body, link, dedupe_key, category)
        select t.tenant_id, o.user_id, 'Fixed costs are growing faster than sales', g->>'sentence',
               '/dashboard/analytics/ceo#overhead-creep', 'overhead-creep:' || v_key, 'insights'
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

revoke all on function analytics.oc_build(uuid, date), analytics.overhead_creep_notify_all() from public, anon, authenticated;
revoke all on function analytics.overhead_creep(uuid) from public, anon;
grant execute on function analytics.overhead_creep(uuid) to authenticated;

select cron.schedule('overhead-creep-monthly', '30 10 5 * *', 'select analytics.overhead_creep_notify_all()')
 where not exists (select 1 from cron.job where jobname = 'overhead-creep-monthly');
