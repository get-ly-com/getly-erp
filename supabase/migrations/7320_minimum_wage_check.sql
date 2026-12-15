-- 7320: Minimum Wage Check (innovation #173).
-- Per employee, monthly pay against the legal minimum wage of the company's home country, using ONLY a
-- minimum-wage figure already written in that country's pack (accounting.country_packs.pack). No figure is
-- typed in here: the pack text is read at run time, so a pack update changes the check. When the pack has
-- no figure, the answer is "no rule" and nobody is flagged.
--
-- Reused, not rebuilt:
--  * country packs (accounting.country_packs, the payroll country packs from 957 / 1665-1666) as the only source;
--    hr.rule_params_for min_wage keys are social-security contribution floors (GOSI/GPSSA "lowest wage
--    counted"), NOT the legal minimum wage, so they are deliberately not used.
--  * monthly pay = the payroll engine's own basis (hr.rule_calc): payroll_profiles.basic_monthly, else a
--    salary compensation amount / 12, plus housing, transport and other allowances. Hourly staff:
--    rate x hours_per_week x 52 / 12 (the same 52-week basis as hr.overtime_hourly_rate).
--  * home country from core.tenant_countries (as 4901), currency from accounting.base_currency (as 5690),
--    access from hr.require_payroll (as 5360), crm.notifications dedupe (as 5690).
-- Read only: never changes employee, pay or pack records. Rules, no AI.
-- Undo: supabase/rollback/7320_minimum_wage_check_down.sql

-- A pack line reads e.g. "floor minimum wage GNF 550,000" or "Minimum wage 1405: IRR 5,541,850/day".
-- Only "minimum wage" directly followed by a currency code and an amount counts, so "5x minimum wage",
-- "% of minimum wage" or "floor = minimum wage, ceiling GNF 2,500,000" are not read as a figure.
create or replace function analytics.mw7320_floor(p_country text)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare v_pack jsonb; v_cur text; m text[]; v_amt numeric; v_per text; v_quote text;
begin
  select p.pack into v_pack from accounting.country_packs p where upper(p.country) = upper(p_country) limit 1;
  if v_pack is null then return null; end if;
  select upper(c.currency) into v_cur from core.country_packs c where upper(c.code) = upper(p_country);

  select x into m from regexp_matches(v_pack::text,
      '([Mm]inimum [Ww]age[ :0-9]{0,8}([A-Z]{3}) ?([0-9]{1,3}(,[0-9]{3})*(\.[0-9]+)?|[0-9]+(\.[0-9]+)?)( ?/ ?(hour|day|week|month|year))?)', 'g') x
   where v_cur is null or x[2] = v_cur
   limit 1;
  if m is null then return null; end if;

  v_amt := replace(m[3], ',', '')::numeric;
  v_per := coalesce(m[8], 'month');
  v_quote := m[1];
  if v_amt <= 0 then return null; end if;
  return jsonb_build_object('currency', m[2], 'amount', v_amt, 'per', v_per,
    'per_stated', m[8] is not null, 'quote', v_quote);
end $$;

create or replace function analytics.mw7320_build(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare
  v_country text; v_floor jsonb; v_cur text; v_amt numeric; v_per text;
  v_rows jsonb; v_below int; v_check int; v_ok int; v_total int; v_short numeric;
begin
  select upper(c.country) into v_country from core.tenant_countries c
   where c.tenant_id = p_tenant and c.is_home order by c.country limit 1;
  v_cur := coalesce(accounting.base_currency(p_tenant), 'USD');
  if v_country is null then
    return jsonb_build_object('status', 'no_country', 'currency', v_cur,
      'sentence', 'No home country is set, so there is no minimum wage to check against.');
  end if;

  v_floor := analytics.mw7320_floor(v_country);
  if v_floor is null then
    return jsonb_build_object('status', 'no_rule', 'country', v_country, 'currency', v_cur,
      'sentence', format('No rule: the %s country pack has no minimum wage figure, so pay is not checked.', v_country));
  end if;
  if upper(v_floor->>'currency') <> upper(v_cur) then
    return jsonb_build_object('status', 'currency_differs', 'country', v_country, 'currency', v_cur, 'rule', v_floor,
      'sentence', format('The %s minimum wage is in %s but the books are in %s, so pay is not compared.',
                         v_country, v_floor->>'currency', v_cur));
  end if;
  v_amt := (v_floor->>'amount')::numeric;
  v_per := v_floor->>'per';

  with staff as (
    select e.id, trim(e.first_name || ' ' || coalesce(e.last_name, '')) as name, e.job_title, e.employment_type,
           coalesce(c.pay_type, 'salary') as pay_type, coalesce(c.hours_per_week, 40) as hpw,
           case when coalesce(c.pay_type, 'salary') = 'hourly' then coalesce(c.amount, 0) * coalesce(c.hours_per_week, 40) * 52 / 12
                else coalesce(p.basic_monthly, coalesce(c.amount, 0) / 12)
                     + coalesce(p.housing_allowance, 0) + coalesce(p.transport_allowance, 0) + coalesce(p.other_allowance, 0)
           end as monthly_pay,
           (c.employee_id is not null or p.basic_monthly is not null) as has_pay
      from hr.employees e
      left join hr.compensation c on c.employee_id = e.id and c.tenant_id = p_tenant
      left join hr.payroll_profiles p on p.employee_id = e.id and p.tenant_id = p_tenant
     where e.tenant_id = p_tenant and (e.end_date is null or e.end_date >= current_date)
  ), judged as (
    select s.*,
           round(case v_per when 'hour' then v_amt * s.hpw * 52 / 12 when 'day' then v_amt * 30
                            when 'week' then v_amt * 52 / 12 when 'year' then v_amt / 12 else v_amt end, 2) as floor_monthly
      from staff s where s.has_pay and s.monthly_pay > 0
  ), flagged as (
    select j.*, case when j.monthly_pay >= j.floor_monthly then 'ok'
                     when j.employment_type = 'full_time' or j.pay_type = 'hourly' then 'below'
                     else 'check' end as verdict
      from judged j
  )
  select count(*) filter (where verdict = 'below'), count(*) filter (where verdict = 'check'),
         count(*) filter (where verdict = 'ok'), count(*),
         coalesce(sum(floor_monthly - monthly_pay) filter (where verdict = 'below'), 0),
         coalesce(jsonb_agg(jsonb_build_object('employee_id', id, 'name', name, 'job_title', job_title,
             'employment_type', employment_type, 'pay_type', pay_type, 'monthly_pay', round(monthly_pay, 2),
             'floor_monthly', floor_monthly, 'short_by', round(floor_monthly - monthly_pay, 2), 'verdict', verdict)
           order by verdict, floor_monthly - monthly_pay desc) filter (where verdict <> 'ok'), '[]'::jsonb)
    into v_below, v_check, v_ok, v_total, v_short, v_rows
    from flagged;

  return jsonb_build_object(
    'status', case when v_total = 0 then 'no_pay' when v_below > 0 then 'below' when v_check > 0 then 'check' else 'ok' end,
    'country', v_country, 'currency', v_cur, 'rule', v_floor,
    'checked', v_total, 'below', v_below, 'to_check', v_check, 'ok', v_ok,
    'monthly_shortfall', round(v_short, 2),
    'employees', (select coalesce(jsonb_agg(x), '[]'::jsonb) from (select x from jsonb_array_elements(v_rows) x limit 50) t),
    'sentence', case
      when v_total = 0 then 'No current employee has pay set, so there is nothing to check.'
      when v_below > 0 then format('%s employee%s paid below the %s minimum wage (%s %s a %s), %s %s a month short in total.',
          v_below, case when v_below = 1 then ' is' else 's are' end, v_country, v_floor->>'currency',
          to_char(v_amt, 'FM999,999,999,990.##'), v_per, v_floor->>'currency', to_char(v_short, 'FM999,999,999,990'))
      when v_check > 0 then format('%s part-time employee%s below the full-time %s minimum: check hours.',
          v_check, case when v_check = 1 then ' is' else 's are' end, v_country)
      else format('All %s employees with pay set are at or above the %s minimum wage.', v_total, v_country) end);
end $$;

create or replace function analytics.mw7320_check(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
begin
  perform hr.require_payroll(p_tenant);
  return analytics.mw7320_build(p_tenant);
end $$;

create or replace function analytics.mw7320_notify_all()
returns int language plpgsql volatile security definer set search_path to '' as $$
declare t record; g jsonb; n int := 0; v_key text := to_char(current_date, 'YYYY-MM');
begin
  for t in
    select distinct c.tenant_id from core.tenant_countries c
     where c.is_home and exists (select 1 from hr.employees e where e.tenant_id = c.tenant_id)
       and analytics.mw7320_floor(upper(c.country)) is not null
  loop
    begin
      g := analytics.mw7320_build(t.tenant_id);
      if g->>'status' = 'below' then
        insert into crm.notifications (tenant_id, user_id, title, body, link, dedupe_key, category)
        select t.tenant_id, o.user_id, 'Pay below the minimum wage', g->>'sentence',
               '/dashboard/hr/one-tap-payroll#min-wage', 'minwage:below:' || v_key, 'insights'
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

revoke all on function analytics.mw7320_floor(text), analytics.mw7320_build(uuid), analytics.mw7320_notify_all()
  from public, anon, authenticated;
revoke all on function analytics.mw7320_check(uuid) from public, anon;
grant execute on function analytics.mw7320_check(uuid) to authenticated;

select cron.schedule('minimum-wage-check-daily', '6 15 * * *', 'select analytics.mw7320_notify_all()')
 where not exists (select 1 from cron.job where jobname = 'minimum-wage-check-daily');
