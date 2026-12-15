-- 5690 Break-even clock.
--
-- Real Profit Today (5301) answers "have I made money this month". This answers the question behind it: "which day of the
-- month did the company earn enough to pay its fixed costs, and is that earlier or later than last month?"
--
-- Every sales and cost line comes from the posted ledger (accounting.journal_lines), with the same filters as
-- accounting.profit_and_loss (revenue and expense accounts, closing entries left out). The chart of accounts only has the
-- types revenue and expense, so each expense account is sorted by its name and code (analytics.be_class), the same way the
-- business simulator (1631) sorts them:
--   variable  cost of goods, materials, commissions, delivery, freight, subcontractors, stock adjustments, code 5xxx
--   fixed     everything else that recurs: salaries and payroll costs, rent, utilities, software and hosting, insurance, loan interest...
--   ignored   depreciation, impairment, bad debts, provisions, exchange and disposal gains or losses, income tax (not cash costs of running the month)
-- Contribution = sales - variable costs, added up day by day. The clock stops on the first day the running total reaches the
-- fixed costs. Fixed costs for a month still in progress are the larger of what is booked so far and the average of the last 3
-- closed months, because payroll and rent are often booked late in the month. Past months use what was actually booked.
-- If the day has not come yet, the day is projected from the average contribution per day so far. Rules only, no AI.
-- Read only: no new tables. Owners, admins and accountants (analytics.ceo_role), like the CEO view.

-- Where an account belongs
create or replace function analytics.be_class(p_type text, p_name text, p_code text)
returns text language sql immutable set search_path to '' as $$
  select case
    when p_type = 'revenue' then
      case when p_name ~* '(\minterest\M|\mdividend|\mgain\M|other income)' then 'ignore' else 'revenue' end
    when p_type <> 'expense' then 'ignore'
    when p_name ~* '(depreciat|amorti[sz]|impairment|bad debt|expected credit|loss provision|provisions? expense|exchange gain|exchange loss|gain or loss|hedge|income tax|cash over)' then 'ignore'
    when left(p_code, 1) = '5'
      or p_name ~* '(cost of (goods|sales|revenue)|\mcogs\M|purchases|\mmaterials?\M|ingredients|food cost|\mcommission|processing fees|marketplace fees|courier|delivery|freight|customs duty|packaging|subcontract|freelanc|direct labour|parts used|reagents|medical supplies|lab fees|\mseed\M|\mfeed\M|shrink|spoilage|expired stock|markdown|returns and exchanges|warranty|stock adjust|write-?downs?|trade discounts|fabric|paper and ink|livestock|grower payments|site materials)'
      then 'variable'
    else 'fixed' end
$$;

-- What a fixed cost is, for the breakdown
create or replace function analytics.be_fixed_group(p_name text)
returns text language sql immutable set search_path to '' as $$
  select case
    when p_name ~* '(salar|wage|payroll|staff|employee|end of service|bonus|pension|benefit)' then 'People'
    when p_name ~* '(\mrent\M|\mlease|premises|utilit|occupancy|electric|water)' then 'Rent and utilities'
    when p_name ~* '(hosting|subscription|software|licen[sc]e|saas|internet|telephone|phone)' then 'Subscriptions'
    else 'Other fixed' end
$$;

-- One row per day that has entries: sales, variable costs, fixed costs (base currency)
create or replace function analytics.be_daily(p_tenant uuid, p_from date, p_to date)
returns table (d date, revenue numeric, variable numeric, fixed numeric)
language sql stable security definer set search_path to '' as $$
  select e.entry_date,
    coalesce(sum(case when x.cls = 'revenue' then jl.credit - jl.debit end), 0),
    coalesce(sum(case when x.cls = 'variable' then jl.debit - jl.credit end), 0),
    coalesce(sum(case when x.cls = 'fixed' then jl.debit - jl.credit end), 0)
  from accounting.journal_lines jl
  join accounting.journal_entries e on e.id = jl.entry_id
  join accounting.accounts a on a.id = jl.account_id,
  lateral (select analytics.be_class(a.type, a.name, a.code) cls) x
  where jl.tenant_id = p_tenant and e.tenant_id = p_tenant
    and e.entry_date between p_from and p_to and e.source_type <> 'closing'
    and a.type in ('revenue', 'expense') and x.cls <> 'ignore'
  group by e.entry_date
$$;

-- Fixed cost lines (per account) in a date range
create or replace function analytics.be_fixed_lines(p_tenant uuid, p_from date, p_to date)
returns table (code text, name text, grp text, amount numeric, months int)
language sql stable security definer set search_path to '' as $$
  select a.code, a.name, analytics.be_fixed_group(a.name), sum(jl.debit - jl.credit),
         count(distinct date_trunc('month', e.entry_date))::int
  from accounting.journal_lines jl
  join accounting.journal_entries e on e.id = jl.entry_id
  join accounting.accounts a on a.id = jl.account_id
  where jl.tenant_id = p_tenant and e.tenant_id = p_tenant
    and e.entry_date between p_from and p_to and e.source_type <> 'closing'
    and a.type = 'expense' and analytics.be_class(a.type, a.name, a.code) = 'fixed'
  group by a.code, a.name
  having sum(jl.debit - jl.credit) <> 0
$$;

-- One month: how much was earned, what the fixed costs are, and the day they were (or will be) covered
create or replace function analytics.be_month(p_tenant uuid, p_from date, p_today date, p_fixed_floor numeric)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare
  v_end date := (p_from + interval '1 month' - interval '1 day')::date;
  v_dim int := extract(day from v_end)::int;
  v_thru date := least(v_end, p_today);
  v_el int := greatest(v_thru - p_from + 1, 0);
  v_rev numeric; v_var numeric; v_fix numeric; v_contrib numeric; v_target numeric; v_rate numeric;
  v_cov int; v_proj int; v_status text;
begin
  select coalesce(sum(revenue), 0), coalesce(sum(variable), 0), coalesce(sum(fixed), 0) into v_rev, v_var, v_fix
    from analytics.be_daily(p_tenant, p_from, v_thru);
  v_contrib := v_rev - v_var;
  v_target := greatest(v_fix, coalesce(p_fixed_floor, 0));

  if v_target > 0 then
    select min(c.dom) into v_cov
      from (select extract(day from t.d)::int dom, sum(t.revenue - t.variable) over (order by t.d) cum
              from analytics.be_daily(p_tenant, p_from, v_thru) t) c
     where c.cum >= v_target;
  end if;

  if v_target <= 0 then v_status := 'no_fixed';
  elsif v_cov is not null then v_status := 'covered';
  elsif v_thru >= v_end then v_status := 'missed';
  elsif v_rev <= 0 then v_status := 'no_sales';
  elsif v_contrib <= 0 or v_el = 0 then v_status := 'no_margin';
  else
    v_rate := v_contrib / v_el;
    v_proj := v_el + ceil((v_target - v_contrib) / v_rate)::int;
    v_status := case when v_proj <= v_dim then 'on_track' else 'behind' end;
    if v_proj > 366 then v_proj := null; end if;
  end if;

  return jsonb_build_object(
    'month', p_from, 'days_in_month', v_dim, 'days_so_far', v_el, 'status', v_status,
    'revenue', round(v_rev, 2), 'variable_costs', round(v_var, 2), 'contribution', round(v_contrib, 2),
    'cm_pct', case when v_rev > 0 then round(100 * v_contrib / v_rev, 1) end,
    'fixed_booked', round(v_fix, 2), 'fixed_costs', round(v_target, 2),
    'covered_pct', case when v_target > 0 then round(least(100, greatest(0, 100 * v_contrib / v_target)), 1) end,
    'covered_day', v_cov, 'covered_on', case when v_cov is not null then p_from + v_cov - 1 end,
    'projected_day', v_proj, 'projected_on', case when v_proj is not null then p_from + v_proj - 1 end);
end $$;

-- The whole answer for one company. No role check: callers are breakeven_clock (checks) and the daily job.
create or replace function analytics.be_build(p_tenant uuid, p_today date default current_date)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare
  v_from date := date_trunc('month', p_today)::date;
  v_last_from date := (v_from - interval '1 month')::date;
  v_hist_from date := (v_from - interval '3 months')::date;
  v_floor numeric; v_lines jsonb; v_hist_months int;
  v_this jsonb; v_last jsonb; v_cur text;
  a int; b int; v_delta int; v_sentence text; v_fixed numeric; v_day int;
begin
  -- run rate of fixed costs over the last 3 closed months (months with any fixed cost)
  select coalesce(sum(amount), 0), coalesce(max(months), 0) into v_floor, v_hist_months
    from analytics.be_fixed_lines(p_tenant, v_hist_from, v_from - 1);
  v_floor := case when v_hist_months > 0 then v_floor / v_hist_months else 0 end;

  select coalesce(jsonb_agg(jsonb_build_object('name', t.name, 'group', t.grp, 'monthly', t.m) order by t.m desc), '[]'::jsonb) into v_lines
    from (select name, grp, round(case when v_hist_months > 0 then amount / v_hist_months else amount end, 2) m
            from analytics.be_fixed_lines(p_tenant, case when v_hist_months > 0 then v_hist_from else v_from end,
                                          case when v_hist_months > 0 then v_from - 1 else p_today end)
           order by 3 desc limit 6) t;

  v_this := analytics.be_month(p_tenant, v_from, p_today, v_floor);
  v_last := analytics.be_month(p_tenant, v_last_from, v_from - 1, 0);
  v_cur := coalesce(accounting.base_currency(p_tenant), 'USD');
  v_fixed := (v_this->>'fixed_costs')::numeric;

  v_day := coalesce((v_this->>'covered_day')::int, (v_this->>'projected_day')::int);
  a := v_day;
  b := (v_last->>'covered_day')::int;
  -- positive: earlier than last month. Only compared when this month's day is real or inside the month.
  v_delta := case when a is not null and b is not null and v_this->>'status' in ('covered', 'on_track') then b - a end;

  v_sentence := case v_this->>'status'
    when 'covered' then format('Fixed costs of %s were covered on day %s (%s).', to_char(v_fixed, 'FM999,999,999,990'), a, to_char((v_this->>'covered_on')::date, 'FMDD Mon'))
    when 'on_track' then format('At this pace you cover fixed costs of %s on day %s (%s).', to_char(v_fixed, 'FM999,999,999,990'), a, to_char((v_this->>'projected_on')::date, 'FMDD Mon'))
    when 'behind' then format('At this pace you will not cover fixed costs of %s this month%s.', to_char(v_fixed, 'FM999,999,999,990'),
        case when (v_this->>'projected_on') is not null then ' (about ' || to_char((v_this->>'projected_on')::date, 'FMDD Mon') || ')' else '' end)
    when 'no_sales' then format('No sales are booked yet this month. Fixed costs of %s still need covering.', to_char(v_fixed, 'FM999,999,999,990'))
    when 'no_margin' then 'Sales so far do not cover their own variable costs, so fixed costs cannot be covered at this pace.'
    when 'missed' then 'Fixed costs were not covered this month.'
    else 'No fixed costs are booked yet, so there is nothing to cover.' end
    || case
        when v_delta is not null and v_delta > 0 then format(' That is %s day%s earlier than last month (day %s).', v_delta, case when v_delta = 1 then '' else 's' end, b)
        when v_delta is not null and v_delta < 0 then format(' That is %s day%s later than last month (day %s).', -v_delta, case when v_delta = -1 then '' else 's' end, b)
        when v_delta = 0 then format(' Same day as last month (day %s).', b)
        when v_this->>'status' = 'behind' and b is not null then format(' Last month it was day %s.', b)
        when b is null and v_last->>'status' in ('missed', 'no_sales', 'no_margin') then ' Last month fixed costs were not covered.'
        else '' end;

  return jsonb_build_object(
    'currency', v_cur, 'today', p_today, 'day_of_month', extract(day from p_today)::int,
    'this_month', v_this, 'last_month', v_last,
    'days_ahead', v_delta,
    'fixed_lines', v_lines,
    'fixed_basis', case when v_hist_months > 0 then 'last_3_months' else 'this_month' end,
    'sentence', v_sentence);
end $$;

-- What the card calls
create or replace function analytics.breakeven_clock(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
begin
  perform analytics.ceo_role(p_tenant);
  return analytics.be_build(p_tenant, current_date);
end $$;

-- Daily: tell the owners once a month when fixed costs are covered, and once if day 20 has passed and they will not be.
create or replace function analytics.breakeven_notify_all()
returns int language plpgsql volatile security definer set search_path to '' as $$
declare t record; g jsonb; m jsonb; n int := 0; v_key text := to_char(current_date, 'YYYY-MM');
begin
  for t in
    select distinct m2.tenant_id from public.tenant_members m2
     where m2.role = 'owner'
       and exists (select 1 from accounting.journal_entries e where e.tenant_id = m2.tenant_id and e.entry_date >= current_date - 40)
  loop
    begin
      g := analytics.be_build(t.tenant_id, current_date);
      m := g->'this_month';
      if m->>'status' = 'covered' then
        insert into crm.notifications (tenant_id, user_id, title, body, link, dedupe_key, category)
        select t.tenant_id, o.user_id, 'Fixed costs covered on day ' || (m->>'covered_day'), g->>'sentence',
               '/dashboard/today#breakeven', 'breakeven:covered:' || v_key, 'insights'
          from public.tenant_members o where o.tenant_id = t.tenant_id and o.role = 'owner'
        on conflict do nothing;
        n := n + 1;
      elsif m->>'status' = 'behind' and extract(day from current_date) >= 20 then
        insert into crm.notifications (tenant_id, user_id, title, body, link, dedupe_key, category)
        select t.tenant_id, o.user_id, 'Fixed costs not covered yet this month', g->>'sentence',
               '/dashboard/today#breakeven', 'breakeven:late:' || v_key, 'insights'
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

revoke all on function analytics.be_class(text, text, text), analytics.be_fixed_group(text),
  analytics.be_daily(uuid, date, date), analytics.be_fixed_lines(uuid, date, date),
  analytics.be_month(uuid, date, date, numeric), analytics.be_build(uuid, date),
  analytics.breakeven_notify_all() from public, anon, authenticated;
revoke all on function analytics.breakeven_clock(uuid) from public, anon;
grant execute on function analytics.breakeven_clock(uuid) to authenticated;

select cron.schedule('breakeven-clock-daily', '30 6 * * *', 'select analytics.breakeven_notify_all()')
 where not exists (select 1 from cron.job where jobname = 'breakeven-clock-daily');
