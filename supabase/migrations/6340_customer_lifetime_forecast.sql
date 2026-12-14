-- 6340 Customer Lifetime Forecast.
--
-- "How much will my existing customers bring in over the next 12 months, and is that enough for the plan?"
-- Per customer, from invoices already booked (no new inputs, no AI), rules only:
--   expected next 12 months = average order x orders a year x survival x evidence
--   orders a year   reused from the Customer Value Map (5680, analytics.cv_compute): 365 / average days between orders, max 52
--   average order   reused from analytics.cv_compute (lifetime sales net of tax and credit notes / invoices)
--   survival        from recency, in units of THEIR OWN gap (the same 1.5x / 2.5x / 4x steps as the Churn Radar, 5600):
--                   quiet for up to 1.5 gaps 0.90 (on rhythm; 10% is normal turnover), up to 2.5 gaps 0.60 (slowing),
--                   up to 4 gaps 0.30 (quiet), more than 4 gaps 0.05 (gone), no order for 2 years 0
--                   (one order only: no rhythm is known, so a gap of 180 days is assumed)
--   evidence        how far to trust the rhythm: 1 order 0.40, 2 orders 0.70, 3 orders 0.85, 4 or more 1.00
--   at risk         what slowing down costs: average order x orders a year x evidence x (0.90 - survival), when survival < 0.90
-- The total is set against the sales plan if there is one: the monthly revenue goals (analytics.goals, which the Goal
-- Ladder 5670 also writes) and/or the latest approved or locked budget (planning.versions / planning.lines, revenue
-- accounts). Both are cut to the same days as the forecast window (tomorrow for 365 days), month by month, and the
-- forecast is cut to the days the plan covers, so the two are compared like for like. The forecast counts EXISTING
-- customers only, so a shortfall against plan is what has to come from new customers or growth.
-- A monthly job (1st, 10:08 UTC) keeps one total per company per month and warns owners once a month when the
-- forecast is more than 10% under plan, or has dropped 15% from last month.
-- Needs 5680 (analytics.cv_compute) applied first.

do $$ begin
  if to_regprocedure('analytics.cv_compute(uuid,date)') is null then
    raise exception '6340 needs 5680 (customer value map) applied first';
  end if;
end $$;

create table if not exists analytics.ltv_forecast_snapshots (
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  as_of date not null,
  customers int not null,
  forecast numeric not null,
  at_risk numeric not null,
  plan numeric,
  plan_source text,
  covered_days int,
  forecast_same_days numeric,
  primary key (tenant_id, as_of)
);
alter table analytics.ltv_forecast_snapshots enable row level security;
revoke all on analytics.ltv_forecast_snapshots from public, anon, authenticated;

-- All thresholds in one place
create or replace function analytics.ltv_rules()
returns jsonb language sql immutable set search_path to '' as $$
  select '{"normal_keep":0.9,"slowing_at":1.5,"quiet_at":2.5,"gone_at":4,"keep_slowing":0.6,"keep_quiet":0.3,"keep_gone":0.05,
           "forget_days":730,"single_gap":180,"min_gap":30,"window_days":365,
           "evidence":{"1":0.4,"2":0.7,"3":0.85,"4":1},"under_plan":0.9,"drop":0.85,"min_customers":3}'::jsonb
$$;

-- One row per customer with sales. No role check (callers are the checked view and the monthly job).
create or replace function analytics.ltv_compute(p_tenant uuid, p_today date default current_date)
returns table (customer_id uuid, name text, invoices int, last_on date, days_quiet int, usual_gap numeric, orders_per_year numeric,
               avg_order numeric, survival numeric, evidence numeric, state text, potential numeric, expected numeric, at_risk numeric)
language sql stable security definer set search_path to '' as $$
  with r as (select analytics.ltv_rules() j),
  b as (
    select v.customer_id, v.name, v.invoices, v.last_on, (p_today - v.last_on) since, v.orders_per_year, v.avg_order,
           case when v.invoices > 1 then greatest((v.last_on - v.first_on)::numeric / (v.invoices - 1), (r.j->>'min_gap')::numeric)
                else (r.j->>'single_gap')::numeric end gap,
           (r.j->'evidence'->>least(v.invoices, 4)::text)::numeric ev
      from analytics.cv_compute(p_tenant, p_today) v cross join r),
  s as (
    select b.*, b.since / b.gap ratio,
           case when b.since > (r.j->>'forget_days')::int then 0
                when b.since / b.gap <= (r.j->>'slowing_at')::numeric then (r.j->>'normal_keep')::numeric
                when b.since / b.gap <= (r.j->>'quiet_at')::numeric then (r.j->>'keep_slowing')::numeric
                when b.since / b.gap <= (r.j->>'gone_at')::numeric then (r.j->>'keep_quiet')::numeric
                else (r.j->>'keep_gone')::numeric end surv
      from b cross join r),
  p as (select s.*, s.avg_order * s.orders_per_year * s.ev pot from s)
  select p.customer_id, p.name, p.invoices, p.last_on, p.since::int, round(p.gap, 1), p.orders_per_year, p.avg_order,
         p.surv, p.ev,
         case when p.since > (r.j->>'forget_days')::int or p.ratio > (r.j->>'gone_at')::numeric then 'gone'
              when p.ratio > (r.j->>'quiet_at')::numeric then 'quiet'
              when p.ratio > (r.j->>'slowing_at')::numeric then 'slowing' else 'on_rhythm' end,
         round(p.pot, 2), round(p.pot * p.surv, 2),
         -- a customer already past the forget limit is lost, not at risk
         round(case when p.surv < (r.j->>'normal_keep')::numeric and p.since <= (r.j->>'forget_days')::int
                    then p.pot * ((r.j->>'normal_keep')::numeric - p.surv) else 0 end, 2)
    from p cross join r
$$;

-- The plan(s) to set the forecast against, cut to the forecast window [today+1, today+365].
-- Each: source, label, plan (money inside the window, months pro-rated by days), covered_days (days that have a plan figure).
create or replace function analytics.ltv_plans(p_tenant uuid, p_today date default current_date)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare
  w0 date := p_today + 1;
  w1 date := p_today + 1 + ((analytics.ltv_rules()->>'window_days')::int);
  v_out jsonb := '[]'::jsonb;
  v_ver record;
  rg record;
  rb record;
begin
  select coalesce(sum(g.target * ov.d::numeric / md.d), 0) plan, coalesce(sum(ov.d), 0)::int days
    into rg
    from analytics.goals g
    cross join lateral (select (g.month + interval '1 month')::date - g.month d) md
    cross join lateral (select greatest(0, least(w1, (g.month + interval '1 month')::date) - greatest(w0, g.month)) d) ov
   where g.tenant_id = p_tenant and g.metric = 'revenue' and ov.d > 0;
  if rg.days > 0 then
    v_out := v_out || jsonb_build_array(jsonb_build_object('source', 'goals', 'label', 'Monthly sales goals',
                                         'plan', round(rg.plan, 2), 'covered_days', rg.days));
  end if;

  select v.id, v.name into v_ver
    from planning.versions v
   where v.tenant_id = p_tenant and v.kind = 'budget' and v.status in ('approved', 'locked')
     and exists (select 1 from planning.lines l join accounting.accounts a on a.id = l.account_id
                  where l.version_id = v.id and l.tenant_id = p_tenant and l.source <> 'actual' and a.type = 'revenue'
                    and l.month < w1 and (l.month + interval '1 month')::date > w0)
   order by v.start_month desc, v.created_at desc limit 1;
  if v_ver.id is not null then
    select coalesce(sum(m.amt * ov.d::numeric / md.d), 0) plan, coalesce(sum(ov.d), 0)::int days
      into rb
      from (select l.month, sum(l.amount) amt
              from planning.lines l join accounting.accounts a on a.id = l.account_id
             where l.version_id = v_ver.id and l.tenant_id = p_tenant and l.source <> 'actual' and a.type = 'revenue'
             group by l.month) m
      cross join lateral (select (m.month + interval '1 month')::date - m.month d) md
      cross join lateral (select greatest(0, least(w1, (m.month + interval '1 month')::date) - greatest(w0, m.month)) d) ov
     where ov.d > 0;
    if rb.days > 0 then
      v_out := v_out || jsonb_build_array(jsonb_build_object('source', 'budget', 'label', 'Budget: ' || left(v_ver.name, 80),
                                           'plan', round(rb.plan, 2), 'covered_days', rb.days));
    end if;
  end if;
  return v_out;
end $$;

-- What the screen reads. Owners, admins and accountants only (same as the CEO view).
create or replace function analytics.ltv_forecast(p_tenant uuid, p_limit int default 10)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare
  v_today date := current_date;
  v_days int := (analytics.ltv_rules()->>'window_days')::int;
  v_out jsonb;
begin
  perform analytics.ceo_role(p_tenant);
  p_limit := least(greatest(coalesce(p_limit, 10), 1), 100);

  with c as (select * from analytics.ltv_compute(p_tenant, v_today)),
  tot as (
    select count(*)::int n, coalesce(round(sum(expected), 2), 0) forecast, coalesce(round(sum(potential), 2), 0) potential,
           coalesce(round(sum(at_risk), 2), 0) at_risk
      from c),
  top10 as (select coalesce(sum(expected), 0) s from (select expected from c order by expected desc limit 10) x),
  -- what these customers' sales actually were in the last 365 days (same net-of-tax, net-of-credit rule as 5680)
  inv as (
    select i.id, coalesce(nullif(i.base_amount, 0), i.amount * coalesce(nullif(i.exchange_rate, 0), 1)) bb, i.amount, i.subtotal
      from accounting.invoices i
     where i.tenant_id = p_tenant and i.status in ('sent', 'partial', 'paid') and i.amount > 0
       and coalesce(i.invoice_date, i.created_at::date) > v_today - v_days
       and coalesce(i.invoice_date, i.created_at::date) <= v_today),
  cn as (
    select x.invoice_id, sum(coalesce(nullif(x.base_amount, 0), x.amount)) v
      from accounting.credit_notes x join inv on inv.id = x.invoice_id
     where x.tenant_id = p_tenant and x.voided_at is null group by x.invoice_id),
  last12 as (
    select coalesce(round(sum(inv.bb * coalesce(nullif(inv.subtotal, 0), inv.amount) / inv.amount) - coalesce(sum(cn.v), 0), 2), 0) v
      from inv left join cn on cn.invoice_id = inv.id),
  plans as (
    select pl.value ->> 'source' source, pl.value ->> 'label' label, (pl.value ->> 'plan')::numeric plan,
           (pl.value ->> 'covered_days')::int covered_days
      from jsonb_array_elements(analytics.ltv_plans(p_tenant, v_today)) pl),
  prev as (
    select s.as_of, s.forecast from analytics.ltv_forecast_snapshots s
     where s.tenant_id = p_tenant and s.as_of <= v_today - 25 order by s.as_of desc limit 1)
  select jsonb_build_object(
    'base', accounting.base_currency(p_tenant), 'as_of', v_today, 'from', v_today + 1, 'to', v_today + v_days,
    'totals', jsonb_build_object('customers', tot.n, 'forecast', tot.forecast, 'potential', tot.potential, 'at_risk', tot.at_risk,
        'last_12m', last12.v,
        'change_pct', case when last12.v > 0 then round((tot.forecast - last12.v) / last12.v * 100, 1) end,
        'top10_share_pct', case when tot.forecast > 0 then round(top10.s / tot.forecast * 100, 1) end),
    'states', coalesce((select jsonb_agg(jsonb_build_object('state', st, 'customers', n, 'forecast', f, 'at_risk', r) order by o)
                          from (select state st, case state when 'on_rhythm' then 1 when 'slowing' then 2 when 'quiet' then 3 else 4 end o,
                                       count(*)::int n, round(sum(expected), 2) f, round(sum(at_risk), 2) r from c group by state) z), '[]'::jsonb),
    'plans', coalesce((select jsonb_agg(jsonb_build_object('source', source, 'label', label, 'plan', round(plan, 2),
                'covered_days', covered_days,
                'forecast_same_days', round(tot.forecast * covered_days / v_days, 2),
                'gap', round(tot.forecast * covered_days / v_days - plan, 2),
                'pct_of_plan', case when plan > 0 then round(tot.forecast * covered_days / v_days / plan * 100, 1) end)
                order by case source when 'goals' then 1 else 2 end) from plans), '[]'::jsonb),
    'previous', (select jsonb_build_object('as_of', prev.as_of, 'forecast', prev.forecast) from prev),
    'top', coalesce((select jsonb_agg(row_to_json(t)::jsonb order by t.expected desc, t.customer_id)
                       from (select customer_id, name, invoices, last_on, days_quiet, usual_gap, orders_per_year, avg_order,
                                    survival, state, expected, at_risk
                               from c order by expected desc, customer_id limit p_limit) t), '[]'::jsonb),
    'at_risk_top', coalesce((select jsonb_agg(row_to_json(t)::jsonb order by t.at_risk desc, t.customer_id)
                       from (select customer_id, name, invoices, last_on, days_quiet, usual_gap, orders_per_year, avg_order,
                                    survival, state, expected, at_risk
                               from c where at_risk > 0 order by at_risk desc, customer_id limit 5) t), '[]'::jsonb))
  into v_out from tot, top10, last12;
  return v_out;
end $$;

-- Monthly: one total per company, then at most two warnings per company per month (under plan, big drop).
create or replace function analytics.ltv_forecast_tick()
returns int language plpgsql volatile security definer set search_path to '' as $$
declare
  t record; v_n int; v_forecast numeric; v_risk numeric; v_plans jsonb; v_pl jsonb; v_same numeric; v_prev numeric;
  v_rules jsonb := analytics.ltv_rules(); v_days int; k int; n int := 0; failed int := 0; v_month text := to_char(current_date, 'YYYY-MM');
  v_base text;
begin
  v_days := (v_rules->>'window_days')::int;
  for t in select distinct i.tenant_id from accounting.invoices i where i.status in ('sent', 'partial', 'paid') and i.amount > 0 loop
    begin
      select count(*), coalesce(sum(expected), 0), coalesce(sum(at_risk), 0) into v_n, v_forecast, v_risk
        from analytics.ltv_compute(t.tenant_id, current_date);
      v_plans := analytics.ltv_plans(t.tenant_id, current_date);
      v_pl := v_plans -> 0;
      v_same := case when v_pl is not null then v_forecast * (v_pl->>'covered_days')::int / v_days end;
      insert into analytics.ltv_forecast_snapshots (tenant_id, as_of, customers, forecast, at_risk, plan, plan_source, covered_days, forecast_same_days)
      values (t.tenant_id, current_date, v_n, round(v_forecast, 2), round(v_risk, 2), (v_pl->>'plan')::numeric, v_pl->>'source',
              (v_pl->>'covered_days')::int, round(v_same, 2))
      on conflict (tenant_id, as_of) do update
        set customers = excluded.customers, forecast = excluded.forecast, at_risk = excluded.at_risk, plan = excluded.plan,
            plan_source = excluded.plan_source, covered_days = excluded.covered_days, forecast_same_days = excluded.forecast_same_days;

      if v_n < (v_rules->>'min_customers')::int then continue; end if;
      v_base := accounting.base_currency(t.tenant_id);

      -- under plan by more than 10%, on at least 3 months of the plan
      if v_pl is not null and (v_pl->>'covered_days')::int >= 90 and (v_pl->>'plan')::numeric > 0
         and v_same < (v_pl->>'plan')::numeric * (v_rules->>'under_plan')::numeric then
        insert into crm.notifications (tenant_id, user_id, title, body, link, dedupe_key, category)
        select t.tenant_id, m.user_id, 'Your customers are on track for less than your plan',
               left('At their usual rhythm your current customers will bring in about ' || round(v_same) || ' ' || v_base
                    || ' over the next ' || (v_pl->>'covered_days') || ' days, against ' || round((v_pl->>'plan')::numeric) || ' in your '
                    || lower(v_pl->>'label') || '. The ' || round((v_pl->>'plan')::numeric - v_same) || ' difference has to come from new customers or growth.', 2000),
               '/dashboard/analytics/ceo#ltv-forecast', 'ltvfc:plan:' || v_month, 'insights'
          from public.tenant_members m where m.tenant_id = t.tenant_id and m.role = 'owner'
        on conflict do nothing;
        get diagnostics k = row_count; n := n + k;
      end if;

      -- 15% or more below last month's forecast
      select s.forecast into v_prev from analytics.ltv_forecast_snapshots s
       where s.tenant_id = t.tenant_id and s.as_of between current_date - 70 and current_date - 20 order by s.as_of desc limit 1;
      if v_prev is not null and v_prev > 0 and v_forecast < v_prev * (v_rules->>'drop')::numeric then
        insert into crm.notifications (tenant_id, user_id, title, body, link, dedupe_key, category)
        select t.tenant_id, m.user_id, 'Expected sales from your customers fell this month',
               left('The 12-month forecast from your current customers is ' || round(v_forecast) || ' ' || v_base || ', down '
                    || round((v_prev - v_forecast) / v_prev * 100) || '% from last month (' || round(v_prev) || '). Look at who has slowed down.', 2000),
               '/dashboard/analytics/ceo#ltv-forecast', 'ltvfc:drop:' || v_month, 'insights'
          from public.tenant_members m where m.tenant_id = t.tenant_id and m.role = 'owner'
        on conflict do nothing;
        get diagnostics k = row_count; n := n + k;
      end if;
    exception when others then
      failed := failed + 1;
      raise warning 'ltv_forecast_tick: company % skipped: %', t.tenant_id, sqlerrm;
    end;
  end loop;
  delete from analytics.ltv_forecast_snapshots where as_of < current_date - 800;
  if failed > 0 then raise warning 'ltv_forecast_tick: % companies skipped', failed; end if;
  return n;
end $$;

revoke all on function analytics.ltv_rules(), analytics.ltv_compute(uuid, date), analytics.ltv_plans(uuid, date),
  analytics.ltv_forecast_tick() from public, anon, authenticated;
revoke all on function analytics.ltv_forecast(uuid, int) from public, anon;
grant execute on function analytics.ltv_forecast(uuid, int) to authenticated;

select cron.schedule('ltv-forecast-monthly', '8 10 1 * *', 'select analytics.ltv_forecast_tick()')
 where not exists (select 1 from cron.job where jobname = 'ltv-forecast-monthly');
