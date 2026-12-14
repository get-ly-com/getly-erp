-- 5830 Budget autopilot.
--
-- Two jobs, both on top of the budgets that already exist (accounting.budgets, accounting.budget_lines, accounting.save_budget,
-- accounting.budget_vs_actual and the Budgets page). No new tables, no new columns.
--
--   1. Draft next year's budget. One line per revenue and expense account from the last 12 full months of the posted ledger
--      (same filters as accounting.budget_vs_actual: revenue and expense accounts, closing entries left out), with a trend:
--        - trend   = last 12 months against the 12 before, only when the year before has at least 6 active months for that
--                    account. Capped at plus or minus 30 percent so one odd year cannot run away. Otherwise no growth.
--        - shape   = the same month-by-month pattern as the last 12 months when the account was active in at least 6 of them
--                    (busy and quiet months stay where they were). Otherwise the total is spread evenly over 12 months.
--        - a single month more than 2.5 times that account's median active month is cut back to that (only for accounts active in 6 or more months; in the trend as well
--          as in the plan), so a one-off bill is neither budgeted again nor read as growth.
--      The owner reviews the draft (account by account, with a plain sentence on how each number was reached) and accepts it.
--      Accepting saves it with accounting.save_budget as "Budget <year> (autopilot)" and it is then edited on the Budgets page.
--      It never saves a second budget for a year that already has one.
--
--   2. Each month, the top 5 gaps between budget and actual for the last closed month, in plain words. Rules only: the size and
--      direction of the gap, whether one entry caused most of it (named, with its date and memo), whether the month was unusual
--      against the previous three months or the budget looks set too high or too low, and the year to date.
--
-- Overlap, reused and not duplicated: 1679 already has two Brain agents on these budgets. budget_draft_next_year proposes a FLAT
-- draft (trailing 12 months / 12, no growth) through the agent approval queue; this adds the trend and the seasonal shape and a
-- review screen, and checks the same rule (never a second budget for the year). budget_overrun alerts when a line is over 100
-- percent; this is the monthly "why" for the biggest gaps in both directions. The save goes through accounting.save_budget and
-- the variance reads accounting.budgets and budget_lines exactly as accounting.budget_vs_actual does.
--
-- Who: owners, admins and accountants can read (analytics.ceo_role). Only owners and admins can accept a draft.
-- Daily job at 07:36 UTC: tells owners once when next year's draft is ready (from 1 October, no budget for next year yet) and
-- once a month when there are gaps worth a look. Undo: supabase/rollback/5830_budget_autopilot_down.sql

-- ---------------------------------------------------------------------------------------------------------------
-- The draft
-- ---------------------------------------------------------------------------------------------------------------
create or replace function analytics.ba_plan(p_tenant uuid, p_year int, p_today date default current_date)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare
  v_te date := date_trunc('month', p_today)::date - 1;
  v_ts date := (date_trunc('month', p_today) - interval '12 months')::date;
  v_ps date := (date_trunc('month', p_today) - interval '24 months')::date;
  v_out jsonb;
begin
  with hist0 as (
    select a.id, a.code, a.name, a.type, (e.entry_date >= v_ts) as cur_win, extract(month from e.entry_date)::int as m,
           sum(case when a.type = 'revenue' then l.credit - l.debit else l.debit - l.credit end) as amt
      from accounting.journal_lines l
      join accounting.journal_entries e on e.id = l.entry_id
      join accounting.accounts a on a.id = l.account_id and a.type in ('revenue', 'expense')
     where l.tenant_id = p_tenant and e.tenant_id = p_tenant and e.source_type <> 'closing'
       and e.entry_date between v_ps and v_te
     group by a.id, a.code, a.name, a.type, (e.entry_date >= v_ts), extract(month from e.entry_date)
  ), med as (
    select id, cur_win, (percentile_cont(0.5) within group (order by amt))::numeric as med from hist0 where amt > 0 group by id, cur_win having count(*) >= 6
  ), hist as (
    -- a month above 2.5 times that account's median active month is cut back to it (a one-off bill is not a trend); only for accounts active in 6 or more months of the window
    select h.*, case when h.amt > 0 and md.med > 0 then least(h.amt, 2.5 * md.med) else h.amt end as amt_c
      from hist0 h left join med md on md.id = h.id and md.cur_win = h.cur_win
  ), acct as (
    select id, code, name, type,
           coalesce(sum(amt) filter (where cur_win), 0) as cur,
           coalesce(sum(amt_c) filter (where cur_win), 0) as cur_c,
           coalesce(sum(amt_c) filter (where not cur_win), 0) as prior_c,
           count(*) filter (where not cur_win and amt > 0) as prior_months,
           count(*) filter (where cur_win and amt > 0) as active,
           coalesce(jsonb_object_agg(m, amt_c) filter (where cur_win), '{}'::jsonb) as bym,
           coalesce(bool_or(amt_c < amt) filter (where cur_win), false) as capped
      from hist group by id, code, name, type
  ), plan as (
    select a.*,
           (a.prior_months >= 6 and a.prior_c > 0 and a.cur_c > 0) as has_trend,
           case when a.prior_months >= 6 and a.prior_c > 0 and a.cur_c > 0
                then least(0.30, greatest(-0.30, a.cur_c / a.prior_c - 1)) else 0 end as g,
           (a.active >= 6) as seasonal
      from acct a where a.cur > 0 and a.cur_c > 0
  ), lines as (
    select p.*, s.m,
           case when p.seasonal
                then round(greatest(coalesce((p.bym ->> s.m::text)::numeric, 0), 0) * (1 + p.g), 2)
                when s.m = 12 then round(p.cur_c * (1 + p.g), 2) - 11 * round(p.cur_c * (1 + p.g) / 12, 2)
                else round(p.cur_c * (1 + p.g) / 12, 2) end as amt
      from plan p cross join generate_series(1, 12) s(m)
  ), roll as (
    select id, code, name, type, cur, prior_c, has_trend, g, seasonal, active, capped,
           array_agg(amt order by m) as monthly, sum(amt) as total
      from lines group by id, code, name, type, cur, prior_c, has_trend, g, seasonal, active, capped
  )
  select jsonb_build_object(
    'year', p_year, 'from', v_ts, 'to', v_te,
    'items', coalesce((select jsonb_agg(jsonb_build_object(
        'account_id', r.id, 'code', r.code, 'account', r.name, 'type', r.type,
        'trailing_12m', round(r.cur, 2), 'prior_12m', case when r.prior_c <> 0 then round(r.prior_c, 2) end,
        'growth_pct', round(100 * r.g, 1), 'trend', r.has_trend, 'seasonal', r.seasonal, 'capped', r.capped,
        'monthly', to_jsonb(r.monthly), 'total', r.total,
        'why', 'Last 12 months ' || to_char(round(r.cur), 'FM999,999,999,990')
          || case when r.has_trend
               then ', ' || case when r.g >= 0 then 'up ' else 'down ' end || abs(round(100 * r.g, 1))::text || '% on the 12 before, so '
                    || to_char(round(r.total), 'FM999,999,999,990') || ' next year'
               else ', not enough earlier history to see a trend, so repeated as it was (' || to_char(round(r.total), 'FM999,999,999,990') || ')' end
          || case when r.seasonal then ', with the same busy and quiet months'
                  else ', spread evenly because it was active in fewer than 6 of the 12 months' end
          || case when r.capped then '. One unusually large month was cut back so a one-off is not budgeted again' else '' end
        ) order by r.type desc, r.code) from roll r where r.total > 0), '[]'::jsonb),
    'left_out', coalesce((select jsonb_agg(a.code || ' ' || a.name order by a.code) from acct a where a.cur <= 0 or a.cur_c <= 0), '[]'::jsonb),
    'revenue', coalesce((select sum(r.total) from roll r where r.type = 'revenue'), 0),
    'costs', coalesce((select sum(r.total) from roll r where r.type = 'expense'), 0)
  ) into v_out;
  return v_out;
end $$;

-- What the card and the review screen call. Read only.
create or replace function analytics.budget_autopilot_plan(p_tenant uuid, p_year int default null)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare v_year int := coalesce(p_year, extract(year from current_date)::int + 1); v_plan jsonb; v_existing uuid;
begin
  perform analytics.ceo_role(p_tenant);
  if v_year < extract(year from current_date)::int or v_year > extract(year from current_date)::int + 1 then
    raise exception 'Pick this year or next year';
  end if;
  v_plan := analytics.ba_plan(p_tenant, v_year, current_date);
  select b.id into v_existing from accounting.budgets b where b.tenant_id = p_tenant and b.fiscal_year = v_year
    order by b.created_at desc limit 1;
  return v_plan || jsonb_build_object('has_budget', v_existing is not null, 'budget_id', v_existing,
    'currency', coalesce(accounting.base_currency(p_tenant), 'USD'));
end $$;

-- The owner accepts the draft: saved as a normal budget, minus any accounts they left out.
create or replace function analytics.budget_autopilot_accept(p_tenant uuid, p_year int, p_skip uuid[] default '{}')
returns jsonb language plpgsql volatile security definer set search_path to '' as $$
declare v_role text; v_plan jsonb; v_lines jsonb; v_id uuid; v_name text;
begin
  v_role := analytics.ceo_role(p_tenant);
  if v_role not in ('owner', 'admin') then
    raise exception 'Only owners and admins can accept a budget' using errcode = '42501';
  end if;
  if p_year is null or p_year < extract(year from current_date)::int or p_year > extract(year from current_date)::int + 1 then
    raise exception 'Pick this year or next year';
  end if;
  if exists (select 1 from accounting.budgets b where b.tenant_id = p_tenant and b.fiscal_year = p_year) then
    raise exception 'A % budget already exists. Edit it on the Budgets page, or delete it first.', p_year;
  end if;
  v_plan := analytics.ba_plan(p_tenant, p_year, current_date);
  select coalesce(jsonb_agg(jsonb_build_object('account_id', i.item ->> 'account_id', 'month', mm.ord, 'amount', mm.val)), '[]'::jsonb)
    into v_lines
    from jsonb_array_elements(v_plan -> 'items') i(item),
         lateral jsonb_array_elements_text(i.item -> 'monthly') with ordinality mm(val, ord)
   where not ((i.item ->> 'account_id')::uuid = any (coalesce(p_skip, '{}')));
  if jsonb_array_length(v_lines) = 0 then raise exception 'There is nothing to save'; end if;
  v_name := 'Budget ' || p_year || ' (autopilot)';
  v_id := accounting.save_budget(p_tenant, null, v_name, p_year, v_lines);
  return jsonb_build_object('ok', true, 'budget_id', v_id, 'year', p_year, 'name', v_name,
    'lines', (select count(*) from accounting.budget_lines l where l.budget_id = v_id),
    'total', (select coalesce(sum(l.amount), 0) from accounting.budget_lines l where l.budget_id = v_id));
end $$;

-- ---------------------------------------------------------------------------------------------------------------
-- The monthly gaps
-- ---------------------------------------------------------------------------------------------------------------
create or replace function analytics.ba_variance(p_tenant uuid, p_month date)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare
  v_m date := date_trunc('month', p_month)::date;
  v_next date := (date_trunc('month', p_month) + interval '1 month')::date;
  v_y int := extract(year from p_month)::int;
  v_mn int := extract(month from p_month)::int;
  v_p3 date := (date_trunc('month', p_month) - interval '3 months')::date;
  v_b record; r record; big record;
  v_gaps jsonb := '[]'::jsonb; v_n int := 0; v_total int := 0;
  v_gap numeric; v_pct numeric; v_text text; v_cause text; v_ytd text; v_word text; v_head text;
  v_bud_rev numeric := 0; v_act_rev numeric := 0; v_bud_cost numeric := 0; v_act_cost numeric := 0;
  fmt constant text := 'FM999,999,999,990';
begin
  select b.id, b.name into v_b from accounting.budgets b
   where b.tenant_id = p_tenant and b.fiscal_year = v_y order by b.created_at desc limit 1;
  if v_b.id is null then return jsonb_build_object('has_budget', false, 'month', v_m, 'year', v_y); end if;

  for r in
    with act as (
      select a.id, sum(case when a.type = 'revenue' then l.credit - l.debit else l.debit - l.credit end)
               filter (where e.entry_date >= v_m and e.entry_date < v_next) as actual,
             sum(case when a.type = 'revenue' then l.credit - l.debit else l.debit - l.credit end)
               filter (where e.entry_date >= v_p3 and e.entry_date < v_m) / 3 as prior3,
             sum(case when a.type = 'revenue' then l.credit - l.debit else l.debit - l.credit end)
               filter (where e.entry_date >= make_date(v_y, 1, 1) and e.entry_date < v_next) as ytd_actual
        from accounting.journal_lines l
        join accounting.journal_entries e on e.id = l.entry_id
        join accounting.accounts a on a.id = l.account_id and a.type in ('revenue', 'expense')
       where l.tenant_id = p_tenant and e.tenant_id = p_tenant and e.source_type <> 'closing'
         and e.entry_date >= least(v_p3, make_date(v_y, 1, 1)) and e.entry_date < v_next
       group by a.id
    ), bud as (
      select bl.account_id,
             coalesce(sum(bl.amount) filter (where bl.month = v_mn), 0) as budgeted,
             coalesce(sum(bl.amount) filter (where bl.month <= v_mn), 0) as ytd_budget
        from accounting.budget_lines bl where bl.budget_id = v_b.id group by bl.account_id
    )
    select a.id, a.code, a.name, a.type, coalesce(b.budgeted, 0) as budgeted, coalesce(x.actual, 0) as actual,
           x.prior3, coalesce(b.ytd_budget, 0) as ytd_budget, coalesce(x.ytd_actual, 0) as ytd_actual
      from accounting.accounts a
      left join bud b on b.account_id = a.id
      left join act x on x.id = a.id
     where a.tenant_id = p_tenant and a.type in ('revenue', 'expense')
       and (coalesce(b.budgeted, 0) > 0 or coalesce(x.actual, 0) > 0)
     order by abs(coalesce(x.actual, 0) - coalesce(b.budgeted, 0)) desc
  loop
    if r.type = 'revenue' then v_bud_rev := v_bud_rev + r.budgeted; v_act_rev := v_act_rev + r.actual;
    else v_bud_cost := v_bud_cost + r.budgeted; v_act_cost := v_act_cost + r.actual; end if;

    v_gap := r.actual - r.budgeted;
    v_pct := case when r.budgeted > 0 then round(100 * v_gap / r.budgeted, 1) end;
    -- a gap worth a line: at least 10 percent off the budget (or nothing budgeted) and at least 1 in money
    if abs(v_gap) < 1 or (r.budgeted > 0 and abs(v_pct) < 10) then continue; end if;
    v_total := v_total + 1;
    if v_n >= 5 then continue; end if;
    v_n := v_n + 1;

    -- the biggest single entry that month, and how many entries there were
    select e.entry_number, e.entry_date, e.memo, sum(case when r.type = 'revenue' then l.credit - l.debit else l.debit - l.credit end) as amt,
           count(*) over () as entries
      into big
      from accounting.journal_lines l join accounting.journal_entries e on e.id = l.entry_id
     where l.tenant_id = p_tenant and l.account_id = r.id and e.source_type <> 'closing'
       and e.entry_date >= v_m and e.entry_date < v_next
     group by e.id, e.entry_number, e.entry_date, e.memo
     order by abs(sum(case when r.type = 'revenue' then l.credit - l.debit else l.debit - l.credit end)) desc limit 1;

    v_word := case when r.type = 'revenue' then case when v_gap < 0 then 'short' else 'ahead' end
                   else case when v_gap > 0 then 'over' else 'under' end end;
    v_head := case when r.type = 'revenue' then 'Sales of ' else 'Spent ' end || to_char(round(r.actual), fmt)
      || ' against a budget of ' || to_char(round(r.budgeted), fmt) || ', ' || to_char(round(abs(v_gap)), fmt) || ' ' || v_word
      || case when v_pct is not null then ' (' || abs(v_pct)::text || '%)' else '' end || '.';

    v_cause := case
      when r.budgeted = 0 then ' Nothing was budgeted for this account.'
      when r.actual = 0 then ' Nothing was booked this month.'
      when big.amt is not null and sign(big.amt) = sign(v_gap) and abs(big.amt) >= 0.5 * abs(v_gap) and big.amt <> r.actual
        then ' Mostly one entry: ' || to_char(round(abs(big.amt)), fmt) || ' on ' || to_char(big.entry_date, 'FMDD Mon') || ' ("' || left(big.memo, 60) || '").'
      when big.amt is not null and big.amt = r.actual and big.entries = 1
        then ' It is one entry on ' || to_char(big.entry_date, 'FMDD Mon') || ' ("' || left(big.memo, 60) || '").'
      when r.prior3 is not null and r.prior3 > 0 and abs(r.actual - r.prior3) >= 0.2 * r.prior3
        then ' That is ' || abs(round(100 * (r.actual - r.prior3) / r.prior3))::text || '% '
             || case when r.actual > r.prior3 then 'above' else 'below' end
             || ' the average of the previous three months (' || to_char(round(r.prior3), fmt) || '), so this month was unusual.'
      when r.prior3 is not null and r.prior3 > 0
        then ' This is in line with the previous three months (average ' || to_char(round(r.prior3), fmt)
             || '), so the budget looks set too ' || case when v_gap > 0 then 'low' else 'high' end || ' for this account.'
      else ' There is too little earlier history to say why.' end;

    v_ytd := '';
    if r.ytd_budget > 0 and v_mn > 1 and abs(r.ytd_actual - r.ytd_budget) >= 0.05 * r.ytd_budget then
      v_ytd := ' Year to date: ' || to_char(round(abs(r.ytd_actual - r.ytd_budget)), fmt) || ' '
        || case when r.type = 'revenue' then case when r.ytd_actual < r.ytd_budget then 'short' else 'ahead' end
                else case when r.ytd_actual > r.ytd_budget then 'over' else 'under' end end || '.';
    end if;
    v_text := v_head || v_cause || v_ytd;

    v_gaps := v_gaps || jsonb_build_object(
      'account_id', r.id, 'code', r.code, 'account', r.name, 'type', r.type, 'budgeted', round(r.budgeted, 2), 'actual', round(r.actual, 2),
      'gap', round(v_gap, 2), 'gap_pct', v_pct,
      'bad', case when r.type = 'revenue' then v_gap < 0 else v_gap > 0 end,
      'explain', v_text);
  end loop;

  return jsonb_build_object('has_budget', true, 'month', v_m, 'year', v_y, 'budget_id', v_b.id, 'budget', v_b.name,
    'gaps', v_gaps, 'gaps_total', v_total,
    'revenue_budget', round(v_bud_rev, 2), 'revenue_actual', round(v_act_rev, 2),
    'cost_budget', round(v_bud_cost, 2), 'cost_actual', round(v_act_cost, 2));
end $$;

-- ---------------------------------------------------------------------------------------------------------------
-- The card: the draft when it is time, and last month's gaps when a budget exists
-- ---------------------------------------------------------------------------------------------------------------
create or replace function analytics.budget_autopilot(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare
  v_ny int := extract(year from current_date)::int + 1;
  v_last date := (date_trunc('month', current_date) - interval '1 month')::date;
  v_draft boolean; v_var jsonb;
begin
  perform analytics.ceo_role(p_tenant);
  v_draft := extract(month from current_date) >= 10
    and not exists (select 1 from accounting.budgets b where b.tenant_id = p_tenant and b.fiscal_year = v_ny);
  v_var := analytics.ba_variance(p_tenant, v_last);
  return jsonb_build_object('currency', coalesce(accounting.base_currency(p_tenant), 'USD'), 'today', current_date,
    'next_year', v_ny, 'draft_due', v_draft, 'variance', v_var);
end $$;

-- ---------------------------------------------------------------------------------------------------------------
-- Daily job: tell owners once
-- ---------------------------------------------------------------------------------------------------------------
create or replace function analytics.budget_autopilot_notify_all()
returns int language plpgsql volatile security definer set search_path to '' as $$
declare
  t record; v_plan jsonb; v_var jsonb; n int := 0;
  v_ny int := extract(year from current_date)::int + 1;
  v_last date := (date_trunc('month', current_date) - interval '1 month')::date;
  v_mkey text := to_char(v_last, 'YYYY-MM');
begin
  for t in
    select distinct m.tenant_id from public.tenant_members m
     where m.role = 'owner'
       and exists (select 1 from accounting.journal_entries e where e.tenant_id = m.tenant_id and e.entry_date >= current_date - 40)
  loop
    begin
      if extract(month from current_date) >= 10
         and not exists (select 1 from accounting.budgets b where b.tenant_id = t.tenant_id and b.fiscal_year = v_ny) then
        v_plan := analytics.ba_plan(t.tenant_id, v_ny, current_date);
        if jsonb_array_length(v_plan -> 'items') > 0 then
          insert into crm.notifications (tenant_id, user_id, title, body, link, dedupe_key, category)
          select t.tenant_id, o.user_id, 'Your ' || v_ny || ' budget is ready to review',
                 'Built from your last 12 months and trend: sales ' || to_char(round((v_plan ->> 'revenue')::numeric), 'FM999,999,999,990')
                 || ', costs ' || to_char(round((v_plan ->> 'costs')::numeric), 'FM999,999,999,990') || '. Look it over and accept it.',
                 '/dashboard/analytics/ceo#budget', 'budgetauto:draft:' || v_ny, 'insights'
            from public.tenant_members o where o.tenant_id = t.tenant_id and o.role = 'owner'
          on conflict do nothing;
          n := n + 1;
        end if;
      end if;

      if exists (select 1 from accounting.budgets b where b.tenant_id = t.tenant_id and b.fiscal_year = extract(year from v_last)::int) then
        v_var := analytics.ba_variance(t.tenant_id, v_last);
        if coalesce((v_var ->> 'gaps_total')::int, 0) > 0 then
          insert into crm.notifications (tenant_id, user_id, title, body, link, dedupe_key, category)
          select t.tenant_id, o.user_id,
                 'Budget check for ' || to_char(v_last, 'FMMonth') || ': ' || (v_var ->> 'gaps_total') || ' gap' || case when (v_var ->> 'gaps_total') = '1' then '' else 's' end || ' worth a look',
                 v_var -> 'gaps' -> 0 ->> 'explain', '/dashboard/analytics/ceo#budget', 'budgetauto:var:' || v_mkey, 'insights'
            from public.tenant_members o where o.tenant_id = t.tenant_id and o.role = 'owner'
          on conflict do nothing;
          n := n + 1;
        end if;
      end if;
    exception when others then
      null; -- one company's broken data must not stop the others
    end;
  end loop;
  return n;
end $$;

revoke all on function analytics.ba_plan(uuid, int, date), analytics.ba_variance(uuid, date),
  analytics.budget_autopilot_notify_all() from public, anon, authenticated;
revoke all on function analytics.budget_autopilot_plan(uuid, int), analytics.budget_autopilot_accept(uuid, int, uuid[]),
  analytics.budget_autopilot(uuid) from public, anon;
grant execute on function analytics.budget_autopilot_plan(uuid, int), analytics.budget_autopilot_accept(uuid, int, uuid[]),
  analytics.budget_autopilot(uuid) to authenticated;

select cron.schedule('budget-autopilot-daily', '36 7 * * *', 'select analytics.budget_autopilot_notify_all()')
 where not exists (select 1 from cron.job where jobname = 'budget-autopilot-daily');
