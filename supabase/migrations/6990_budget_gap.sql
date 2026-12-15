-- 6990 Budget overrun alert.
--
-- "Which accounts and departments are already over budget this month, and which will be by month end at this pace?"
--
-- The budget is the one for this calendar year (accounting.budgets.fiscal_year = this year). If a company has several,
-- the most recently created one with lines for this month is used. Plans come from the existing tables:
--   accounts     accounting.budget_lines            (account, month, amount)
--   departments  accounting.budget_department_lines (account, cost centre, month, amount), added up per cost centre
-- Only expense accounts count (overspending on income is not an overrun). Actuals come from the posted ledger with the same
-- filters as accounting.budget_month_variance (journal_lines, closing entries left out, debit - credit), and for departments
-- the line's cost_center_id.
--
-- Month-end forecast (rules, no AI), the largest of:
--   * spent so far                                   (can never be less than that)
--   * the average of the last 3 full months           (rent and payroll booked once a month are not projected twice)
--   * the pace so far (spent / share of month gone)   only from mid-month (48 percent of the month gone) and only when the
--                                                     spending fell on 3 or more days, so a one-off bill (rent, insurance)
--                                                     is never multiplied up
-- Status per line:
--   over      spent so far is above the month's budget
--   heading   not over yet, but the forecast is at least 5 percent and at least 1 unit of money above the budget
-- Lines with no budget for this month are left out (no budget = nothing to overrun).
--
-- Reused, not duplicated:
--   1679 close-and-budget agents: planning.budget_overrun_candidates already proposes review to-dos for accounts over budget
--        (year to date and month). It does not look at departments and has no month-end forecast; this card answers
--        "where will the month land". Same tables, same ledger filters.
--   accounting.budget_month_variance: per-budget variance table for a chosen month (the Budgets page report). This adds the
--        forecast and status on top, for the current month only.
--   5640 recurring spend audit, 6400 overhead creep, 5430 cash weather: none read the budget tables. 5640 is per supplier,
--        6400 compares 12 months against sales, 5430 forecasts cash. No overlap in the question asked.
-- No new tables. Owners, admins and accountants (analytics.ceo_role). Daily job 13:27 UTC: tells owners once a month when
-- something goes over and once when something is heading over. Undo: supabase/rollback/6990_budget_gap_down.sql

-- Every budgeted expense line this month (accounts and departments), with spent, forecast and status. No role check.
create or replace function analytics.bg6990_lines(p_tenant uuid, p_today date default current_date)
returns table (kind text, ref_id uuid, code text, name text, budget numeric, spent numeric, forecast numeric, status text)
language sql stable security definer set search_path to '' as $$
  with d as (
    select date_trunc('month', p_today)::date ms, p_today te,
      extract(month from p_today)::int m, extract(year from p_today)::int y,
      extract(day from p_today)::numeric / extract(day from (date_trunc('month', p_today) + interval '1 month - 1 day')) el
  ), b as (
    select bu.id from accounting.budgets bu, d
     where bu.tenant_id = p_tenant and bu.fiscal_year = d.y
       and (exists (select 1 from accounting.budget_lines l where l.budget_id = bu.id and l.month = d.m)
         or exists (select 1 from accounting.budget_department_lines l where l.budget_id = bu.id and l.month = d.m))
     order by bu.created_at desc nulls last limit 1
  ), plan as (
    select 'account'::text kind, l.account_id ref_id, sum(l.amount) amt
      from accounting.budget_lines l join b on b.id = l.budget_id
      join accounting.accounts a on a.id = l.account_id and a.type = 'expense', d
     where l.tenant_id = p_tenant and l.month = d.m group by l.account_id
    union all
    select 'department', l.cost_center_id, sum(l.amount)
      from accounting.budget_department_lines l join b on b.id = l.budget_id
      join accounting.accounts a on a.id = l.account_id and a.type = 'expense', d
     where l.tenant_id = p_tenant and l.month = d.m and l.cost_center_id is not null group by l.cost_center_id
  ), led as (
    select jl.account_id, jl.cost_center_id, e.entry_date, jl.debit - jl.credit amt
      from accounting.journal_lines jl
      join accounting.journal_entries e on e.id = jl.entry_id
      join accounting.accounts a on a.id = jl.account_id and a.type = 'expense', d
     where jl.tenant_id = p_tenant and e.tenant_id = p_tenant and e.source_type <> 'closing'
       and e.entry_date between (d.ms - interval '3 months')::date and d.te
  ), act as (
    select p.kind, p.ref_id, p.amt budget,
      coalesce(sum(l.amt) filter (where l.entry_date >= d.ms), 0) spent,
      coalesce(sum(l.amt) filter (where l.entry_date < d.ms), 0) / 3 hist, d.el,
      count(distinct l.entry_date) filter (where l.entry_date >= d.ms and l.amt > 0) days
      from plan p cross join d
      left join led l on (p.kind = 'account' and l.account_id = p.ref_id) or (p.kind = 'department' and l.cost_center_id = p.ref_id)
     where p.amt > 0
     group by p.kind, p.ref_id, p.amt, d.el
  ), f as (
    select act.*, greatest(spent, hist, case when el >= 0.48 and days >= 3 then spent / el else 0 end) fc from act
  )
  select f.kind, f.ref_id,
    coalesce(a.code, c.code), coalesce(a.name, c.name),
    round(f.budget, 2), round(f.spent, 2), round(f.fc, 2),
    case when f.spent > f.budget then 'over'
         when f.fc >= f.budget * 1.05 and f.fc - f.budget >= 1 then 'heading'
         else 'ok' end
    from f
    left join accounting.accounts a on f.kind = 'account' and a.id = f.ref_id
    left join accounting.cost_centers c on f.kind = 'department' and c.id = f.ref_id
$$;

-- The whole answer for one company. No role check: callers are budget_gap (checks) and the daily job.
create or replace function analytics.bg6990_build(p_tenant uuid, p_today date default current_date)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare v_rows jsonb; n_over int; n_head int; n_all int; v_gap numeric; v_sentence text; v_cur text;
begin
  select coalesce(jsonb_agg(jsonb_build_object('kind', kind, 'id', ref_id, 'code', code, 'name', name, 'budget', budget,
           'spent', spent, 'forecast', forecast, 'status', status, 'over_by', round(greatest(spent - budget, 0), 2),
           'forecast_over_by', round(greatest(forecast - budget, 0), 2),
           'used_pct', round(100 * spent / budget, 1))
           order by case status when 'over' then 0 else 1 end, forecast - budget desc) filter (where status <> 'ok'), '[]'::jsonb),
         count(*) filter (where status = 'over'), count(*) filter (where status = 'heading'), count(*),
         coalesce(sum(greatest(forecast - budget, 0)) filter (where status <> 'ok' and kind = 'account'), 0)
    into v_rows, n_over, n_head, n_all, v_gap
    from analytics.bg6990_lines(p_tenant, p_today);
  v_cur := coalesce(accounting.base_currency(p_tenant), 'USD');
  v_sentence := case
    when n_all = 0 then 'No budget for this month.'
    when n_over = 0 and n_head = 0 then format('All %s budgeted lines are on track for %s.', n_all, to_char(p_today, 'FMMonth'))
    else concat_ws(' ',
      case when n_over > 0 then format('%s line%s already over budget this month.', n_over, case when n_over = 1 then ' is' else 's are' end) end,
      case when n_head > 0 then format('%s more %s heading over by month end at this pace.', n_head, case when n_head = 1 then 'is' else 'are' end) end,
      case when v_gap > 0 then format('Accounts are forecast %s %s over budget in total.', v_cur, to_char(v_gap, 'FM999,999,999,990')) end)
  end;
  return jsonb_build_object('currency', v_cur, 'month', date_trunc('month', p_today)::date, 'day_of_month', extract(day from p_today)::int,
    'lines_budgeted', n_all, 'over', n_over, 'heading', n_head, 'forecast_gap', round(v_gap, 2), 'rows', v_rows, 'sentence', v_sentence);
end $$;

-- What the card calls
create or replace function analytics.budget_gap(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
begin
  perform analytics.ceo_role(p_tenant);
  return analytics.bg6990_build(p_tenant, current_date);
end $$;

-- Daily: tell owners once a month when something goes over, and once when something is heading over.
create or replace function analytics.bg6990_notify_all()
returns int language plpgsql volatile security definer set search_path to '' as $$
declare t record; g jsonb; n int := 0; v_key text := to_char(current_date, 'YYYY-MM'); v_kind text;
begin
  for t in
    select distinct bu.tenant_id from accounting.budgets bu
     where bu.fiscal_year = extract(year from current_date)::int
       and exists (select 1 from public.tenant_members o where o.tenant_id = bu.tenant_id and o.role = 'owner')
  loop
    begin
      g := analytics.bg6990_build(t.tenant_id, current_date);
      v_kind := case when (g->>'over')::int > 0 then 'over' when (g->>'heading')::int > 0 then 'heading' end;
      if v_kind is not null then
        insert into crm.notifications (tenant_id, user_id, title, body, link, dedupe_key, category)
        select t.tenant_id, o.user_id,
               case v_kind when 'over' then 'Over budget this month' else 'Heading over budget this month' end,
               g->>'sentence', '/dashboard/accounting/budgets#budget-gap', 'budget-gap:' || v_kind || ':' || v_key, 'insights'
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

revoke all on function analytics.bg6990_lines(uuid, date), analytics.bg6990_build(uuid, date),
  analytics.bg6990_notify_all() from public, anon, authenticated;
revoke all on function analytics.budget_gap(uuid) from public, anon;
grant execute on function analytics.budget_gap(uuid) to authenticated;

select cron.schedule('budget-gap-daily', '27 13 * * *', 'select analytics.bg6990_notify_all()')
 where not exists (select 1 from cron.job where jobname = 'budget-gap-daily');
