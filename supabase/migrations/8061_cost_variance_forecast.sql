-- 8061 Cost variance by center with reasons, and a cost forecast.
--
-- Competitor gap (register section 7): variance analysis ("AI"), cost forecasting. Rules only, no AI: every flag and
-- every forecast carries a plain Why? line that says how it was worked out.
--
-- Variance  accounting.cost_variance(tenant, year, month)
--   plan     the department budget (accounting.budget_department_lines) of the most recently created budget for that
--            year with department lines, expense accounts only. Same choice of budget as 6990 budget overrun.
--   actual   posted expense lines tagged with the center (debit - credit), closing entries left out.
--   shown    for the month and for the year to date. Over = actual more than 10 percent and more than 1 unit above plan;
--            under = more than 10 percent below; otherwise on plan. The reason names the account that moved most against
--            its own plan line in that month (or that had no plan at all).
--   Centers with spending but no plan are listed too ("no plan"), since that is the variance nobody sees.
--
-- Forecast  accounting.cost_forecast(tenant, months ahead 1-12)
--   history  the last 12 full months of expense per center (plus one row for lines with no center).
--   method   base = average of the last 3 full months; trend = straight-line slope over the last 6 months, used only when
--            at least 4 of those 6 had spending, and capped at 10 percent of the base per month so one odd month cannot run
--            away. Forecast month k = base + trend x k, never below zero.
--   steadiness  how much the last 6 months jump about (standard deviation / average): steady under 20 percent,
--            jumpy from 50 percent; shown so the owner knows how much to trust the number.
--
-- Reused, not rebuilt: budget tables and ledger filters from accounting.budget_month_variance / 6990 (that card covers the
-- current month by account; this is any month by center, plus reasons and a forward view). 8060 adds the center tree.
-- Owners, admins and accountants (analytics.ceo_role). No new tables, read only.
-- Undo: supabase/rollback/8061_cost_variance_forecast_down.sql

create or replace function accounting.cost_variance(p_tenant uuid, p_year int default null, p_month int default null)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare v_y int := coalesce(p_year, extract(year from current_date)::int);
  v_m int := coalesce(p_month, extract(month from current_date)::int);
  v_budget uuid; v_budget_name text; v_ms date; v_me date; v_ys date; v_out jsonb;
begin
  perform analytics.ceo_role(p_tenant);
  if v_m not between 1 and 12 or v_y not between 2000 and 2100 then
    raise exception 'Pick a month between 1 and 12 and a year between 2000 and 2100' using errcode = '22023';
  end if;
  v_ms := make_date(v_y, v_m, 1);
  v_me := (v_ms + interval '1 month - 1 day')::date;
  v_ys := make_date(v_y, 1, 1);

  select bu.id, bu.name into v_budget, v_budget_name
    from accounting.budgets bu
   where bu.tenant_id = p_tenant and bu.fiscal_year = v_y
     and exists (select 1 from accounting.budget_department_lines l where l.budget_id = bu.id)
   order by bu.created_at desc nulls last limit 1;

  with plan as (
    select l.cost_center_id cid, l.account_id aid,
           coalesce(sum(l.amount) filter (where l.month = v_m), 0) pm, coalesce(sum(l.amount), 0) py
      from accounting.budget_department_lines l
      join accounting.accounts a on a.id = l.account_id and a.type = 'expense'
     where l.budget_id = v_budget and l.tenant_id = p_tenant and l.cost_center_id is not null and l.month <= v_m
     group by l.cost_center_id, l.account_id
  ), act as (
    select jl.cost_center_id cid, jl.account_id aid,
           coalesce(sum(jl.debit - jl.credit) filter (where e.entry_date >= v_ms), 0) am,
           coalesce(sum(jl.debit - jl.credit), 0) ay
      from accounting.journal_lines jl
      join accounting.journal_entries e on e.id = jl.entry_id
      join accounting.accounts a on a.id = jl.account_id and a.type = 'expense'
     where jl.tenant_id = p_tenant and e.tenant_id = p_tenant and e.source_type <> 'closing'
       and jl.cost_center_id is not null and e.entry_date between v_ys and v_me
     group by jl.cost_center_id, jl.account_id
  ), lines as (
    select coalesce(p.cid, x.cid) cid, coalesce(p.aid, x.aid) aid,
           coalesce(p.pm, 0) pm, coalesce(p.py, 0) py, coalesce(x.am, 0) am, coalesce(x.ay, 0) ay
      from plan p full join act x on x.cid = p.cid and x.aid = p.aid
  ), drv as (   -- the account that moved most against plan this month, per center
    select distinct on (l.cid) l.cid, a.code, a.name, l.am - l.pm diff, l.pm
      from lines l join accounting.accounts a on a.id = l.aid
     order by l.cid, abs(l.am - l.pm) desc, a.code
  ), c as (
    select l.cid, sum(l.pm) pm, sum(l.py) py, sum(l.am) am, sum(l.ay) ay from lines l group by l.cid
  ), s as (
    select c.*, cc.code, cc.name, d.code dcode, d.name dname, d.diff ddiff, d.pm dpm,
           case when c.pm = 0 and c.am > 0 then 'no plan'
                when c.am - c.pm > greatest(0.10 * c.pm, 1) then 'over'
                when c.pm - c.am > 0.10 * c.pm and c.pm > 0 then 'under'
                else 'on plan' end status
      from c join accounting.cost_centers cc on cc.id = c.cid and cc.tenant_id = p_tenant
      left join drv d on d.cid = c.cid
     where c.pm <> 0 or c.am <> 0 or c.py <> 0 or c.ay <> 0
  )
  select jsonb_build_object(
    'currency', coalesce(accounting.base_currency(p_tenant), 'USD'), 'year', v_y, 'month', v_m,
    'budget', case when v_budget is null then null else jsonb_build_object('id', v_budget, 'name', v_budget_name) end,
    'totals', jsonb_build_object('plan_month', coalesce(round(sum(s.pm), 2), 0), 'actual_month', coalesce(round(sum(s.am), 2), 0),
        'plan_ytd', coalesce(round(sum(s.py), 2), 0), 'actual_ytd', coalesce(round(sum(s.ay), 2), 0),
        'over', count(*) filter (where s.status = 'over'), 'no_plan', count(*) filter (where s.status = 'no plan')),
    'centers', coalesce(jsonb_agg(jsonb_build_object(
        'id', s.cid, 'code', s.code, 'name', s.name, 'status', s.status,
        'plan_month', round(s.pm, 2), 'actual_month', round(s.am, 2), 'variance_month', round(s.am - s.pm, 2),
        'variance_pct', case when s.pm <> 0 then round(100 * (s.am - s.pm) / s.pm, 1) end,
        'plan_ytd', round(s.py, 2), 'actual_ytd', round(s.ay, 2), 'variance_ytd', round(s.ay - s.py, 2),
        'why', case s.status
          when 'no plan' then 'Money was spent here this month but the budget has nothing for this center.'
          when 'on plan' then 'Within 10 percent of plan this month.'
          else format('%s %s %s plan this month (%s percent).',
                 'Spent',
                 to_char(abs(s.am - s.pm), 'FM999,999,999,990.00'),
                 case when s.status = 'over' then 'more than' else 'less than' end,
                 round(100 * (s.am - s.pm) / s.pm, 1)) end
          || case when s.status <> 'on plan' and s.dcode is not null and s.ddiff <> 0 then
               format(' Biggest mover: %s %s, %s %s %s.', s.dcode, s.dname,
                 to_char(abs(s.ddiff), 'FM999,999,999,990.00'),
                 case when s.ddiff > 0 then 'over' else 'under' end,
                 case when s.dpm = 0 then 'with no plan line' else 'its plan line' end)
             else '' end)
      order by case s.status when 'over' then 0 when 'no plan' then 1 when 'under' then 2 else 3 end, s.am - s.pm desc), '[]'::jsonb))
    into v_out from s;
  return v_out || jsonb_build_object('note', case when v_budget is null
    then format('No budget with department lines for %s. Every center with spending shows as "no plan". Add one under Budgets.', v_y) end);
end $$;

create or replace function accounting.cost_forecast(p_tenant uuid, p_months int default 3)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare v_n int := least(greatest(coalesce(p_months, 3), 1), 12);
  v_ms date := date_trunc('month', current_date)::date; v_out jsonb;
begin
  perform analytics.ceo_role(p_tenant);
  with m as (   -- the last 12 full months, oldest = 1
    select g::date ms, row_number() over (order by g) idx
      from generate_series(v_ms - interval '12 months', v_ms - interval '1 month', interval '1 month') g
  ), led as (
    select jl.cost_center_id cid, date_trunc('month', e.entry_date)::date ms, sum(jl.debit - jl.credit) amt
      from accounting.journal_lines jl
      join accounting.journal_entries e on e.id = jl.entry_id
      join accounting.accounts a on a.id = jl.account_id and a.type = 'expense'
     where jl.tenant_id = p_tenant and e.tenant_id = p_tenant and e.source_type <> 'closing'
       and e.entry_date >= v_ms - interval '12 months' and e.entry_date < v_ms
     group by jl.cost_center_id, date_trunc('month', e.entry_date)::date
  ), keys as (select distinct led.cid from led
  ), grid as (
    select k.cid, m.ms, m.idx, coalesce(l.amt, 0) amt
      from keys k cross join m left join led l on l.ms = m.ms and l.cid is not distinct from k.cid
  ), st as (
    select g.cid,
           avg(g.amt) filter (where g.idx > 9) base,
           regr_slope(g.amt, g.idx) filter (where g.idx > 6) slope,
           count(*) filter (where g.idx > 6 and g.amt <> 0) active6,
           avg(g.amt) filter (where g.idx > 6) avg6,
           stddev_samp(g.amt) filter (where g.idx > 6) sd6,
           sum(g.amt) total12,
           jsonb_agg(jsonb_build_object('month', g.ms, 'amount', round(g.amt, 2)) order by g.ms) history
      from grid g group by g.cid
  ), f0 as (
    select st.*,
           case when st.active6 >= 4 then greatest(least(coalesce(st.slope, 0), 0.10 * abs(st.base)), -0.10 * abs(st.base)) else 0 end trend,
           case when coalesce(st.avg6, 0) = 0 then 'jumpy'
                when coalesce(st.sd6, 0) / abs(st.avg6) < 0.20 then 'steady'
                when coalesce(st.sd6, 0) / abs(st.avg6) < 0.50 then 'some ups and downs'
                else 'jumpy' end steadiness
      from st
  ), f as (
    select f0.*,
           (select jsonb_agg(jsonb_build_object('month', (v_ms + make_interval(months => k - 1))::date,
                     'amount', round(greatest(f0.base + f0.trend * k, 0), 2)) order by k) from generate_series(1, v_n) k) fc,
           (select sum(greatest(f0.base + f0.trend * k, 0)) from generate_series(1, v_n) k) fct
      from f0
  )
  select jsonb_build_object(
    'currency', coalesce(accounting.base_currency(p_tenant), 'USD'), 'months_ahead', v_n, 'from', v_ms,
    'centers', coalesce(jsonb_agg(jsonb_build_object(
        'id', f.cid, 'code', coalesce(cc.code, '-'), 'name', coalesce(cc.name, 'Not tagged to a center'),
        'history', f.history, 'base', round(f.base, 2), 'trend_per_month', round(f.trend, 2), 'steadiness', f.steadiness,
        'forecast', f.fc, 'forecast_total', round(f.fct, 2),
        'why', format('Average of the last 3 months is %s.', to_char(f.base, 'FM999,999,999,990.00'))
          || case when f.trend > 0 then format(' Costs have been rising about %s a month over the last 6 months, so that is added each month.', to_char(f.trend, 'FM999,999,999,990.00'))
                  when f.trend < 0 then format(' Costs have been falling about %s a month over the last 6 months, so that is taken off each month.', to_char(abs(f.trend), 'FM999,999,999,990.00'))
                  when f.active6 < 4 then ' Too few months with spending to trust a trend, so none is used.'
                  else ' No clear trend.' end
          || format(' Monthly spending has been %s.', f.steadiness))
      order by f.total12 desc), '[]'::jsonb))
    into v_out
    from f left join accounting.cost_centers cc on cc.id = f.cid and cc.tenant_id = p_tenant
   where f.total12 <> 0;
  return v_out;
end $$;

revoke all on function accounting.cost_variance(uuid, int, int), accounting.cost_forecast(uuid, int) from public, anon;
grant execute on function accounting.cost_variance(uuid, int, int), accounting.cost_forecast(uuid, int) to authenticated;
