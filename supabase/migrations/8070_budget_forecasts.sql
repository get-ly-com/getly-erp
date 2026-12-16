-- 8070 Budget forecasts: rolling forecast, forecast accuracy, budget suggestions and drill-down.
--
-- Built on the existing budget tables (accounting.budgets, accounting.budget_lines) and the posted ledger
-- (accounting.journal_entries / journal_lines, closing entries left out, same as 6990 and accounting.budget_vs_actual).
-- Rules only, no AI. Every number carries a plain "why".
--
--   1. Rolling forecast (analytics.budget_rolling_forecast). Always the next N months from this month, per revenue and
--      expense account:
--        base   = average of the last 3 full months
--        growth = monthly growth from the 3 months before that to the last 3, only when both have spending, capped at
--                 plus or minus 5 percent a month so one odd quarter cannot run away
--        month k ahead = base * (1 + growth)^k
--      Shown next to the budget for that month (the latest budget for that calendar year), when there is one.
--   2. Forecast accuracy. A "snapshot" saves today's rolling forecast (one per day; saving again the same day replaces it).
--      Once a forecast month has closed it is compared with what was really posted:
--        accuracy = 100 - (sum of |forecast - actual| / sum of |actual|) * 100, never below 0
--      overall, by how many months ahead the forecast was made, and the accounts that were furthest out.
--   3. Budget suggestions for this year's budget, from the closed months of the year (at least 3):
--        trim        expense under 80 percent of budget in 3 or more months  -> lower the remaining months to the average
--                    actual plus 5 percent
--        raise       expense more than 10 percent over budget in 3 or more months -> raise to the average actual, or control it
--        revenue     income more than 10 percent under budget in 3 or more months -> lower the expectation
--        unbudgeted  expense posted in 3 or more closed months with no budget at all -> add a budget line
--      Owners and admins can apply a suggestion: it sets the remaining months of the year (after this month) to the amount.
--   4. Drill-down: one account in one budget year, month by month, then the entries behind any month, and the split
--      by department (cost centre) for that month.
--
-- Overlap: 6990 (month overrun) and 5830 (next-year draft and monthly gap reasons) answer other questions; nothing here
-- writes to those. Who: owners, admins and accountants (analytics.ceo_role). Undo: supabase/rollback/8070_budget_forecasts_down.sql

create table if not exists accounting.forecast_snapshots (
  id          uuid primary key default gen_random_uuid(),
  tenant_id   uuid not null references public.tenants(id) on delete cascade,
  taken_on    date not null default current_date,
  month       date not null check (month = date_trunc('month', month)::date),
  account_id  uuid not null references accounting.accounts(id) on delete cascade,
  amount      numeric(14, 2) not null,
  taken_by    uuid references auth.users(id) on delete set null,
  unique (tenant_id, taken_on, month, account_id)
);
create index if not exists ix_forecast_snapshots_tenant_month on accounting.forecast_snapshots (tenant_id, month);
alter table accounting.forecast_snapshots enable row level security;
revoke all on accounting.forecast_snapshots from public, anon, authenticated;
grant select on accounting.forecast_snapshots to authenticated;
drop policy if exists forecast_snapshots_read on accounting.forecast_snapshots;
create policy forecast_snapshots_read on accounting.forecast_snapshots for select to authenticated
  using (tenant_id in (select m.tenant_id from public.tenant_members m where m.user_id = (select auth.uid())));

-- Posted amounts per revenue/expense account per month, signed so that both income and spending are positive.
create or replace function analytics.bm8070_actuals(p_tenant uuid, p_from date, p_to date)
returns table (account_id uuid, month date, amount numeric)
language sql stable security definer set search_path to '' as $$
  select jl.account_id, date_trunc('month', e.entry_date)::date,
         sum(case when a.type = 'revenue' then jl.credit - jl.debit else jl.debit - jl.credit end)
    from accounting.journal_lines jl
    join accounting.journal_entries e on e.id = jl.entry_id
    join accounting.accounts a on a.id = jl.account_id and a.type in ('revenue', 'expense')
   where jl.tenant_id = p_tenant and e.tenant_id = p_tenant and e.source_type <> 'closing'
     and e.entry_date between p_from and p_to
   group by jl.account_id, date_trunc('month', e.entry_date)
$$;

-- The rolling forecast rows (no role check; callers check).
create or replace function analytics.bm8070_forecast(p_tenant uuid, p_months int, p_today date default current_date)
returns table (account_id uuid, month date, amount numeric, base numeric, growth numeric)
language sql stable security definer set search_path to '' as $$
  with d as (select date_trunc('month', p_today)::date ms),
  h as (
    select x.account_id,
           coalesce(sum(x.amount) filter (where x.month >= (d.ms - interval '3 months')::date), 0) / 3 last3,
           coalesce(sum(x.amount) filter (where x.month <  (d.ms - interval '3 months')::date), 0) / 3 prev3
      from d, analytics.bm8070_actuals(p_tenant, (d.ms - interval '6 months')::date, (d.ms - interval '1 day')::date) x
     group by x.account_id
  ), g as (
    select h.account_id, h.last3,
           case when h.last3 > 0 and h.prev3 > 0
                then least(0.05, greatest(-0.05, power(h.last3 / h.prev3, 1.0 / 3) - 1)) else 0 end gr
      from h where h.last3 > 0
  )
  select g.account_id, (d.ms + make_interval(months => k))::date,
         round(g.last3 * power(1 + g.gr, k + 1), 2), round(g.last3, 2), round(g.gr, 4)
    from g, d, generate_series(0, greatest(1, least(p_months, 24)) - 1) k
$$;

create or replace function analytics.budget_rolling_forecast(p_tenant uuid, p_months int default 12)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare v_rows jsonb; v_totals jsonb;
begin
  perform analytics.ceo_role(p_tenant);
  with f as (select * from analytics.bm8070_forecast(p_tenant, p_months)),
  bud as (
    select distinct on (bu.fiscal_year, l.account_id, l.month) bu.fiscal_year, l.account_id, l.month, l.amount
      from accounting.budgets bu join accounting.budget_lines l on l.budget_id = bu.id
     where bu.tenant_id = p_tenant
     order by bu.fiscal_year, l.account_id, l.month, bu.created_at desc nulls last
  ), j as (
    select f.*, b.amount budget from f
      left join bud b on b.account_id = f.account_id and b.fiscal_year = extract(year from f.month)::int
                     and b.month = extract(month from f.month)::int
  )
  select coalesce(jsonb_agg(r order by r->>'type' desc, (r->>'total')::numeric desc), '[]'::jsonb) into v_rows from (
    select jsonb_build_object('account_id', a.id, 'code', a.code, 'name', a.name, 'type', a.type,
      'base', max(j.base), 'growth_pct', round(max(j.growth) * 100, 1), 'total', sum(j.amount),
      'months', jsonb_agg(jsonb_build_object('month', j.month, 'forecast', j.amount, 'budget', j.budget) order by j.month),
      'why', format('Average of the last 3 full months is %s. %s', to_char(max(j.base), 'FM999,999,990.00'),
        case when max(j.growth) = 0 then 'No growth applied: not enough history, or flat.'
             else format('Growing %s%% a month, from the 3 months before (capped at 5%%).', round(max(j.growth) * 100, 1)) end)) r
      from j join accounting.accounts a on a.id = j.account_id
     group by a.id, a.code, a.name, a.type
  ) s;
  select coalesce(jsonb_agg(jsonb_build_object('month', m, 'revenue', rev, 'expense', exp, 'profit', rev - exp,
           'budget_revenue', brev, 'budget_expense', bexp) order by m), '[]'::jsonb) into v_totals
    from (select (x->>'month')::date m,
                 coalesce(sum((x->>'forecast')::numeric) filter (where r->>'type' = 'revenue'), 0) rev,
                 coalesce(sum((x->>'forecast')::numeric) filter (where r->>'type' = 'expense'), 0) exp,
                 sum((x->>'budget')::numeric) filter (where r->>'type' = 'revenue') brev,
                 sum((x->>'budget')::numeric) filter (where r->>'type' = 'expense') bexp
            from jsonb_array_elements(v_rows) r, jsonb_array_elements(r->'months') x group by 1) t;
  return jsonb_build_object('currency', coalesce(accounting.base_currency(p_tenant), 'USD'),
    'months', greatest(1, least(p_months, 24)), 'rows', v_rows,
    'totals', v_totals,
    'last_snapshot', (select max(taken_on) from accounting.forecast_snapshots where tenant_id = p_tenant));
end $$;

create or replace function analytics.budget_forecast_snapshot(p_tenant uuid)
returns jsonb language plpgsql volatile security definer set search_path to '' as $$
declare n int;
begin
  perform analytics.ceo_role(p_tenant);
  delete from accounting.forecast_snapshots where tenant_id = p_tenant and taken_on = current_date;
  insert into accounting.forecast_snapshots (tenant_id, taken_on, month, account_id, amount, taken_by)
  select p_tenant, current_date, f.month, f.account_id, f.amount, (select auth.uid())
    from analytics.bm8070_forecast(p_tenant, 12) f;
  get diagnostics n = row_count;
  return jsonb_build_object('saved', n, 'taken_on', current_date);
end $$;

create or replace function analytics.budget_forecast_accuracy(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare v_from date; v_to date := (date_trunc('month', current_date) - interval '1 day')::date; v jsonb;
begin
  perform analytics.ceo_role(p_tenant);
  select min(month) into v_from from accounting.forecast_snapshots where tenant_id = p_tenant and month <= v_to;
  if v_from is null then
    return jsonb_build_object('checked', 0, 'sentence', 'No forecast month has closed yet. Save a snapshot, then come back after the month ends.');
  end if;
  with s as (
    select s.*, ((extract(year from s.month) - extract(year from s.taken_on)) * 12
                 + extract(month from s.month) - extract(month from s.taken_on))::int ahead
      from accounting.forecast_snapshots s where s.tenant_id = p_tenant and s.month <= v_to
  ), j as (
    select s.*, coalesce(a.amount, 0) actual
      from s left join analytics.bm8070_actuals(p_tenant, v_from, v_to) a on a.account_id = s.account_id and a.month = s.month
  ), acc as (
    select j.account_id, sum(abs(j.amount - j.actual)) err, sum(abs(j.actual)) act, sum(j.amount) fc, sum(j.actual) real
      from j group by j.account_id
  )
  select jsonb_build_object(
    'checked', (select count(*) from j),
    'accuracy', (select case when sum(act) > 0 then greatest(0, round(100 - 100 * sum(err) / sum(act), 1)) end from acc),
    'by_ahead', (select coalesce(jsonb_agg(jsonb_build_object('ahead', ahead, 'accuracy', acc_pct, 'count', n) order by ahead), '[]'::jsonb)
                   from (select ahead, count(*) n, case when sum(abs(actual)) > 0
                           then greatest(0, round(100 - 100 * sum(abs(amount - actual)) / sum(abs(actual)), 1)) end acc_pct
                           from j group by ahead) b),
    'worst', (select coalesce(jsonb_agg(w order by (w->>'off')::numeric desc), '[]'::jsonb) from (
                select jsonb_build_object('account_id', acc.account_id, 'code', a.code, 'name', a.name,
                  'forecast', round(acc.fc, 2), 'actual', round(acc.real, 2), 'off', round(acc.err, 2),
                  'why', case when acc.fc > acc.real then 'Forecast was too high: less came in or went out than the last 3 months suggested.'
                              else 'Forecast was too low: more came in or went out than the last 3 months suggested.' end) w
                  from acc join accounting.accounts a on a.id = acc.account_id
                 order by acc.err desc limit 8) t),
    'sentence', 'Accuracy = 100 minus the total difference between forecast and actual, as a share of actual.') into v;
  return v;
end $$;

-- Suggestion rows for this year's budget (no role check).
create or replace function analytics.bm8070_suggest(p_tenant uuid, p_today date default current_date)
returns table (budget_id uuid, account_id uuid, kind text, months_checked int, avg_budget numeric, avg_actual numeric,
               suggested numeric, yearly_effect numeric, why text)
language sql stable security definer set search_path to '' as $$
  with d as (select extract(year from p_today)::int y, extract(month from p_today)::int m),
  b as (select bu.id from accounting.budgets bu, d where bu.tenant_id = p_tenant and bu.fiscal_year = d.y
         order by bu.created_at desc nulls last limit 1),
  act as (select x.account_id, extract(month from x.month)::int mo, x.amount
            from d, analytics.bm8070_actuals(p_tenant, make_date(d.y, 1, 1), (date_trunc('month', p_today) - interval '1 day')::date) x),
  bl as (select l.account_id, l.month mo, l.amount from accounting.budget_lines l join b on b.id = l.budget_id, d where l.month < d.m),
  per as (
    select coalesce(bl.account_id, act.account_id) account_id, coalesce(bl.mo, act.mo) mo,
           coalesce(bl.amount, 0) bud, coalesce(act.amount, 0) actual, bl.account_id is not null has_budget
      from bl full join act on act.account_id = bl.account_id and act.mo = bl.mo
  ), agg as (
    select p.account_id, a.type, count(*) n, avg(p.bud) ab, avg(p.actual) aa, bool_or(p.has_budget) budgeted,
           count(*) filter (where p.has_budget and p.bud > 0 and p.actual < p.bud * 0.8) under80,
           count(*) filter (where p.has_budget and p.bud > 0 and p.actual > p.bud * 1.1) over10,
           count(*) filter (where p.has_budget and p.bud > 0 and p.actual < p.bud * 0.9) under10,
           count(*) filter (where p.actual > 0) active
      from per p join accounting.accounts a on a.id = p.account_id group by p.account_id, a.type
  ), k as (
    select agg.*, case
        when type = 'expense' and budgeted and under80 >= 3 then 'trim'
        when type = 'expense' and budgeted and over10 >= 3 then 'raise'
        when type = 'revenue' and budgeted and under10 >= 3 then 'revenue'
        when type = 'expense' and not budgeted and active >= 3 then 'unbudgeted' end kind
      from agg
  )
  select (select id from b), k.account_id, k.kind, k.n::int, round(k.ab, 2), round(k.aa, 2),
         round(case when k.kind = 'trim' then k.aa * 1.05 else k.aa end, 2),
         round((case when k.kind = 'trim' then k.aa * 1.05 else k.aa end - k.ab) * (12 - d.m), 2),
         case k.kind
           when 'trim' then format('Spent under 80%% of budget in %s of %s closed months (average %s against %s). The money can go elsewhere.', k.under80, k.n, round(k.aa), round(k.ab))
           when 'raise' then format('More than 10%% over budget in %s of %s closed months (average %s against %s). Raise the budget or cut the spending.', k.over10, k.n, round(k.aa), round(k.ab))
           when 'revenue' then format('Income more than 10%% under budget in %s of %s closed months (average %s against %s). Lower the expectation or plan how to close the gap.', k.under10, k.n, round(k.aa), round(k.ab))
           else format('Spending posted in %s closed months (average %s a month) but nothing budgeted.', k.active, round(k.aa)) end
    from k, d where k.kind is not null and d.m > 3
$$;

create or replace function analytics.budget_suggestions(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare v_role text := analytics.ceo_role(p_tenant);
begin
  return jsonb_build_object('can_apply', v_role in ('owner', 'admin'),
    'currency', coalesce(accounting.base_currency(p_tenant), 'USD'),
    'year', extract(year from current_date)::int, 'from_month', extract(month from current_date)::int + 1,
    'note', case when extract(month from current_date) <= 3 then 'Suggestions start once 3 months of this year have closed.' end,
    'rows', (select coalesce(jsonb_agg(jsonb_build_object('budget_id', s.budget_id, 'account_id', s.account_id, 'code', a.code,
               'name', a.name, 'kind', s.kind, 'months_checked', s.months_checked, 'avg_budget', s.avg_budget,
               'avg_actual', s.avg_actual, 'suggested', s.suggested, 'yearly_effect', s.yearly_effect, 'why', s.why)
               order by abs(s.yearly_effect) desc), '[]'::jsonb)
               from analytics.bm8070_suggest(p_tenant) s join accounting.accounts a on a.id = s.account_id));
end $$;

create or replace function analytics.budget_suggestion_apply(p_tenant uuid, p_account uuid, p_amount numeric)
returns jsonb language plpgsql volatile security definer set search_path to '' as $$
declare v_role text := analytics.ceo_role(p_tenant); v_budget uuid; v_m int := extract(month from current_date)::int; n int;
begin
  if v_role not in ('owner', 'admin') then
    raise exception 'Only owners and admins can change the budget' using errcode = '42501';
  end if;
  if p_amount is null or p_amount < 0 or p_amount > 1e11 then raise exception 'Enter an amount of zero or more'; end if;
  if not exists (select 1 from accounting.accounts where id = p_account and tenant_id = p_tenant and type in ('revenue', 'expense')) then
    raise exception 'Account not found';
  end if;
  select id into v_budget from accounting.budgets where tenant_id = p_tenant and fiscal_year = extract(year from current_date)::int
   order by created_at desc nulls last limit 1;
  if v_budget is null then raise exception 'There is no budget for this year'; end if;
  if v_m >= 12 then raise exception 'No months left in this year to change'; end if;
  insert into accounting.budget_lines (tenant_id, budget_id, account_id, month, amount)
  select p_tenant, v_budget, p_account, mo, round(p_amount, 2) from generate_series(v_m + 1, 12) mo
  on conflict (budget_id, account_id, month) do update set amount = excluded.amount;
  get diagnostics n = row_count;
  return jsonb_build_object('months_changed', n);
end $$;

create or replace function analytics.budget_drill(p_tenant uuid, p_account uuid, p_year int, p_month int default null)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare v_budget uuid; v_acc record;
begin
  perform analytics.ceo_role(p_tenant);
  select id, code, name, type into v_acc from accounting.accounts where id = p_account and tenant_id = p_tenant;
  if not found then raise exception 'Account not found'; end if;
  if p_year not between 2000 and 2100 or (p_month is not null and p_month not between 1 and 12) then raise exception 'Pick a valid month'; end if;
  select id into v_budget from accounting.budgets where tenant_id = p_tenant and fiscal_year = p_year
   order by created_at desc nulls last limit 1;
  return jsonb_build_object('account', jsonb_build_object('id', v_acc.id, 'code', v_acc.code, 'name', v_acc.name, 'type', v_acc.type),
    'year', p_year, 'month', p_month,
    'months', (select jsonb_agg(jsonb_build_object('month', mo,
                 'budget', coalesce((select l.amount from accounting.budget_lines l where l.budget_id = v_budget and l.account_id = p_account and l.month = mo), 0),
                 'actual', coalesce((select x.amount from analytics.bm8070_actuals(p_tenant, make_date(p_year, mo, 1), (make_date(p_year, mo, 1) + interval '1 month - 1 day')::date) x where x.account_id = p_account), 0))
                 order by mo) from generate_series(1, 12) mo),
    'entries', case when p_month is null then '[]'::jsonb else (
      select coalesce(jsonb_agg(jsonb_build_object('entry_id', e.id, 'number', e.entry_number, 'date', e.entry_date, 'memo', e.memo,
               'source', e.source_type, 'department', c.name,
               'amount', case when v_acc.type = 'revenue' then jl.credit - jl.debit else jl.debit - jl.credit end)
               order by e.entry_date, e.entry_number), '[]'::jsonb)
        from (select jl.* from accounting.journal_lines jl join accounting.journal_entries e2 on e2.id = jl.entry_id
               where jl.tenant_id = p_tenant and jl.account_id = p_account and e2.source_type <> 'closing'
                 and e2.entry_date between make_date(p_year, p_month, 1) and (make_date(p_year, p_month, 1) + interval '1 month - 1 day')::date
               order by e2.entry_date desc limit 300) jl
        join accounting.journal_entries e on e.id = jl.entry_id
        left join accounting.cost_centers c on c.id = jl.cost_center_id) end,
    'departments', case when p_month is null then '[]'::jsonb else (
      select coalesce(jsonb_agg(jsonb_build_object('department', coalesce(dn, 'No department'), 'amount', amt) order by amt desc), '[]'::jsonb)
        from (select c.name dn, sum(case when v_acc.type = 'revenue' then jl.credit - jl.debit else jl.debit - jl.credit end) amt
                from accounting.journal_lines jl join accounting.journal_entries e on e.id = jl.entry_id
                left join accounting.cost_centers c on c.id = jl.cost_center_id
               where jl.tenant_id = p_tenant and jl.account_id = p_account and e.source_type <> 'closing'
                 and e.entry_date between make_date(p_year, p_month, 1) and (make_date(p_year, p_month, 1) + interval '1 month - 1 day')::date
               group by c.name) t) end);
end $$;

revoke all on function analytics.bm8070_actuals(uuid, date, date), analytics.bm8070_forecast(uuid, int, date),
  analytics.bm8070_suggest(uuid, date) from public, anon, authenticated;
revoke all on function analytics.budget_rolling_forecast(uuid, int), analytics.budget_forecast_snapshot(uuid),
  analytics.budget_forecast_accuracy(uuid), analytics.budget_suggestions(uuid),
  analytics.budget_suggestion_apply(uuid, uuid, numeric), analytics.budget_drill(uuid, uuid, int, int) from public, anon;
grant execute on function analytics.budget_rolling_forecast(uuid, int), analytics.budget_forecast_snapshot(uuid),
  analytics.budget_forecast_accuracy(uuid), analytics.budget_suggestions(uuid),
  analytics.budget_suggestion_apply(uuid, uuid, numeric), analytics.budget_drill(uuid, uuid, int, int) to authenticated;
