-- 8140 Compensation analytics and retention risk.
--
-- Two read-only reports on the compensation section, both built on comp.people (annual pay, grade, band, compa) so they
-- agree with the pay bands page. Rules only, no AI. Nothing is changed.
--
--   comp.ca8140_analytics   payroll cost by department and by grade, how people sit in their band (below, inside, above),
--                           average compa, the 10 widest-paid roles, and current equity still to vest.
--   comp.ca8140_retention   a transparent 0-100 "might leave over pay" score per current employee, with a Why? list.
--                           Points (capped at 100):
--                             compa below 0.80 ............................ 35   (paid well under the band middle)
--                             compa 0.80 to 0.90 .......................... 20
--                             more than 10% below the peer median (7430) .. 20   (same role, grade, employment type)
--                             no equity still vesting ...................... 10   (nothing holding them; only when the
--                                                                                  company grants equity at all)
--                             1 to 3 years in the job ..................... 15   (the usual window for moving on)
--                             no pay review applied in 18 months ......... 20   (last applied review proposal; only
--                                                                                  for people employed 18+ months)
--                           High 60+, medium 35-59, low below 35. Protected attributes (gender, age, nationality, ...)
--                           are never read.
--
-- Access: comp.require_payroll (owners, admins, payroll accountants), the same gate as the pay pages.

-- Per-person facts used by both reports. No role check: callers check.
create or replace function comp.ca8140_rows(p_tenant uuid)
returns table (employee_id uuid, name text, job_title text, department text, grade_code text, annual numeric,
               compa numeric, band_min numeric, band_max numeric, start_date date, peer_gap_pct numeric,
               vesting_units numeric, last_raise date)
language plpgsql stable security definer set search_path to '' as $$
declare v_peers boolean := to_regprocedure('comp.pe7430_rows(uuid)') is not null;
        v_props boolean := to_regclass('comp.proposals') is not null;
        v_peer jsonb := '{}'::jsonb; v_raise jsonb := '{}'::jsonb;
begin
  if v_peers then
    execute 'select coalesce(jsonb_object_agg(r.employee_id, r.gap_pct), ''{}''::jsonb) from comp.pe7430_rows($1) r'
      into v_peer using p_tenant;
  end if;
  if v_props then
    begin
      execute 'select coalesce(jsonb_object_agg(x.employee_id, x.d), ''{}''::jsonb) from (
                 select p.employee_id, max(p.applied_at)::date d
                   from comp.proposals p
                  where p.tenant_id = $1 and p.status = ''applied'' and p.applied_at is not null
                  group by p.employee_id) x'
        into v_raise using p_tenant;
    exception when undefined_column or undefined_table then
      v_raise := '{}'::jsonb;
    end;
  end if;
  return query
  select x.employee_id, x.name, x.job_title, x.department, x.grade_code, x.annual, x.compa, x.band_min, x.band_max,
         e.start_date, (v_peer->>x.employee_id::text)::numeric,
         coalesce((select sum(g.units) from comp.equity_grants g
                    where g.tenant_id = p_tenant and g.employee_id = x.employee_id and g.status = 'active'
                      and (g.vesting_start + make_interval(months => g.vesting_months))::date > current_date), 0),
         (v_raise->>x.employee_id::text)::date
    from comp.people(p_tenant) x
    join hr.employees e on e.id = x.employee_id and e.tenant_id = p_tenant
   where (x.end_date is null or x.end_date >= current_date) and coalesce(x.annual, 0) > 0;
end $$;

create or replace function comp.ca8140_analytics(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare v_out jsonb;
begin
  perform comp.require_payroll(p_tenant);
  with r as (select * from comp.ca8140_rows(p_tenant))
  select jsonb_build_object(
    'currency', accounting.base_currency(p_tenant), 'as_of', current_date,
    'totals', (select jsonb_build_object('people', count(*), 'payroll', coalesce(round(sum(annual), 2), 0),
                 'average', round(avg(annual), 2),
                 'median', round(percentile_cont(0.5) within group (order by annual)::numeric, 2),
                 'avg_compa', round(avg(compa), 2),
                 'below_band', count(*) filter (where band_min is not null and annual < band_min),
                 'in_band', count(*) filter (where band_min is not null and annual between band_min and band_max),
                 'above_band', count(*) filter (where band_max is not null and annual > band_max),
                 'no_band', count(*) filter (where band_min is null),
                 'cost_to_band_min', coalesce(round(sum(band_min - annual) filter (where annual < band_min), 2), 0),
                 'vesting_people', count(*) filter (where vesting_units > 0)) from r),
    'departments', coalesce((select jsonb_agg(jsonb_build_object('name', d.dept, 'people', d.n, 'payroll', d.tot,
                     'average', d.av, 'avg_compa', d.cp, 'share_pct', d.sh) order by d.tot desc)
                   from (select coalesce(nullif(btrim(department), ''), 'No department') dept, count(*) n,
                                round(sum(annual), 2) tot, round(avg(annual), 2) av, round(avg(compa), 2) cp,
                                round(100 * sum(annual) / nullif(sum(sum(annual)) over (), 0), 1) sh
                           from r group by 1) d), '[]'::jsonb),
    'grades', coalesce((select jsonb_agg(jsonb_build_object('grade', g.gc, 'people', g.n, 'payroll', g.tot,
                     'average', g.av, 'avg_compa', g.cp, 'below', g.lo, 'above', g.hi) order by g.gc)
                   from (select coalesce(grade_code, 'No grade') gc, count(*) n, round(sum(annual), 2) tot,
                                round(avg(annual), 2) av, round(avg(compa), 2) cp,
                                count(*) filter (where annual < band_min) lo, count(*) filter (where annual > band_max) hi
                           from r group by 1) g), '[]'::jsonb),
    'wide_roles', coalesce((select jsonb_agg(w) from (
                     select jsonb_build_object('role', job_title, 'people', count(*), 'low', min(annual), 'high', max(annual),
                            'spread_pct', round(100 * (max(annual) - min(annual)) / nullif(min(annual), 0), 1)) w
                       from r where nullif(btrim(job_title), '') is not null
                      group by job_title having count(*) >= 3
                      order by (max(annual) - min(annual)) / nullif(min(annual), 0) desc nulls last limit 10) z), '[]'::jsonb))
  into v_out;
  return v_out;
end $$;

-- Retention score per person, with the reasons
create or replace function comp.ca8140_retention_rows(p_tenant uuid)
returns table (employee_id uuid, name text, job_title text, department text, annual numeric, compa numeric,
               score int, level text, reasons jsonb)
language sql stable security definer set search_path to '' as $$
  with r as (select * from comp.ca8140_rows(p_tenant)),
  eq as (select exists (select 1 from comp.equity_grants g where g.tenant_id = p_tenant and g.status = 'active') any_eq),
  p as (
    select r.*, array_remove(array[
      case when r.compa < 0.8 then jsonb_build_object('points', 35, 'why', 'Paid well under the middle of their band (compa ' || round(r.compa, 2) || ')')
           when r.compa < 0.9 then jsonb_build_object('points', 20, 'why', 'Paid under the middle of their band (compa ' || round(r.compa, 2) || ')') end,
      case when r.peer_gap_pct < -10 then jsonb_build_object('points', 20, 'why', 'Paid ' || abs(round(r.peer_gap_pct)) || '% below others in the same role and grade') end,
      case when eq.any_eq and r.vesting_units = 0 then jsonb_build_object('points', 10, 'why', 'No equity still vesting') end,
      case when r.start_date between current_date - 1095 and current_date - 365 then jsonb_build_object('points', 15, 'why', 'Between 1 and 3 years in the job, when people most often move on') end,
      case when r.start_date < current_date - 548 and (r.last_raise is null or r.last_raise < current_date - 548)
           then jsonb_build_object('points', 20, 'why', 'No pay review applied in the last 18 months') end
    ]::jsonb[], null) parts
      from r cross join eq)
  select p.employee_id, p.name, p.job_title, p.department, p.annual, p.compa,
         least(100, coalesce((select sum((x->>'points')::int) from unnest(p.parts) x), 0))::int s,
         case when coalesce((select sum((x->>'points')::int) from unnest(p.parts) x), 0) >= 60 then 'high'
              when coalesce((select sum((x->>'points')::int) from unnest(p.parts) x), 0) >= 35 then 'medium' else 'low' end,
         coalesce(to_jsonb(p.parts), '[]'::jsonb)
    from p
$$;

create or replace function comp.ca8140_retention(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare v_out jsonb;
begin
  perform comp.require_payroll(p_tenant);
  select jsonb_build_object(
    'currency', accounting.base_currency(p_tenant), 'as_of', current_date,
    'high', count(*) filter (where level = 'high'), 'medium', count(*) filter (where level = 'medium'),
    'low', count(*) filter (where level = 'low'),
    'payroll_at_risk', coalesce(round(sum(annual) filter (where level = 'high'), 2), 0),
    'people', coalesce(jsonb_agg(jsonb_build_object('employee_id', employee_id, 'name', name, 'job_title', job_title,
        'department', department, 'annual', annual, 'compa', compa, 'score', score, 'level', level, 'reasons', reasons)
        order by score desc, name) filter (where score > 0), '[]'::jsonb))
  into v_out from comp.ca8140_retention_rows(p_tenant);
  return v_out;
end $$;

revoke all on function comp.ca8140_rows(uuid), comp.ca8140_retention_rows(uuid) from public, anon, authenticated;
revoke all on function comp.ca8140_analytics(uuid), comp.ca8140_retention(uuid) from public, anon;
grant execute on function comp.ca8140_analytics(uuid), comp.ca8140_retention(uuid) to authenticated;
