-- 8114 Benefits cost projection.
--
-- What will benefits cost over the next months? Takes every approved enrolment that is still running (fixed monthly
-- cost) and, optionally, the enrolments still waiting for approval, and projects the monthly cost forward.
--   rise     the expected price rise at each renewal, in percent (default 8). Applied once every 12 months from now.
--   months   how far ahead, 1 to 36 (default 12).
-- Shown per plan (who pays what now) and per month (company, staff, total). Read only, rules only, no new tables.
--
-- Reused, not rebuilt: comp.enrollments, comp.benefit_plans, comp.require_hr, comp.base_currency.

create or replace function comp.bn8114_projection(p_tenant uuid, p_months int default 12, p_rise_pct numeric default 8,
                                                  p_include_pending boolean default false)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare
  c_months_per_renewal constant int := 12;
  v_months int := least(greatest(coalesce(p_months, 12), 1), 36);
  v_rise numeric := coalesce(p_rise_pct, 8);
  v_staff numeric; v_company numeric; v_plans jsonb; v_series jsonb;
begin
  perform comp.require_hr(p_tenant);
  if v_rise < 0 or v_rise > 50 then raise exception 'Give a yearly rise between 0 and 50 percent'; end if;

  with e as (
    select en.plan_id, en.status, coalesce(en.employee_cost, 0) ec, coalesce(en.employer_cost, 0) rc
      from comp.enrollments en
     where en.tenant_id = p_tenant and en.cost_basis = 'fixed'
       and (en.status = 'approved' or (p_include_pending and en.status = 'pending'))
       and (en.coverage_end is null or en.coverage_end >= current_date))
  select coalesce(sum(e.ec), 0), coalesce(sum(e.rc), 0),
         coalesce((select jsonb_agg(jsonb_build_object('plan', b.name, 'kind', b.kind, 'people', g.n, 'pending', g.pend,
                     'staff_monthly', g.ec, 'company_monthly', g.rc, 'total_monthly', g.ec + g.rc) order by g.ec + g.rc desc)
                     from (select e2.plan_id, count(*) n, count(*) filter (where e2.status = 'pending') pend,
                                  sum(e2.ec) ec, sum(e2.rc) rc from e e2 group by e2.plan_id) g
                     join comp.benefit_plans b on b.id = g.plan_id), '[]'::jsonb)
    into v_staff, v_company, v_plans from e;

  select jsonb_agg(jsonb_build_object('month', to_char(date_trunc('month', current_date) + make_interval(months => m), 'YYYY-MM'),
           'staff', round(v_staff * f, 2), 'company', round(v_company * f, 2), 'total', round((v_staff + v_company) * f, 2),
           'renewal', m > 0 and m % c_months_per_renewal = 0) order by m)
    into v_series
    from (select m, power(1 + v_rise / 100, m / c_months_per_renewal) f from generate_series(0, v_months - 1) m) s;

  return jsonb_build_object('currency', comp.base_currency(p_tenant), 'months', v_months, 'rise_pct', v_rise,
    'include_pending', coalesce(p_include_pending, false),
    'staff_monthly', v_staff, 'company_monthly', v_company,
    'period_total', (select coalesce(sum((x->>'total')::numeric), 0) from jsonb_array_elements(v_series) x),
    'period_company', (select coalesce(sum((x->>'company')::numeric), 0) from jsonb_array_elements(v_series) x),
    'plans', v_plans, 'series', coalesce(v_series, '[]'::jsonb),
    'why', format('Today''s monthly cost of running enrolments%s, repeated each month, going up %s%% at each 12-month renewal.',
                  case when p_include_pending then ' (including ones waiting for approval)' else '' end, v_rise));
end $$;

revoke all on function comp.bn8114_projection(uuid, int, numeric, boolean) from public, anon;
grant execute on function comp.bn8114_projection(uuid, int, numeric, boolean) to authenticated;
