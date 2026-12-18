-- 7040: Pay equity for HR. For each job title (or grade), compare pay by gender, nationality or age band.
-- Reuses what already exists:
--   pay        hr.compensation (023): annual = salary, or hourly rate x hours_per_week x 52 (same rule as 6290 / 7430)
--   groups     hr.personal_details (882): gender ('prefer_not_to_say' counts as not given), nationality, date_of_birth
--   grade      comp.positions / comp.grades (081)
--   who        hr.is_manager (owners and admins, the HR roles); anyone else gets 42501
-- Adds one read-only function. Nothing is stored.
-- Privacy: any job group or category cell with fewer than 3 people is not shown, and nobody in a hidden cell is listed.
-- "Why" is rule-based only: shorter time here, fewer contracted hours, or a different contract type than the group.
-- Undo: drop function hr.pe7040_pay_equity(uuid, text, text, numeric);

create or replace function hr.pe7040_pay_equity(
  p_tenant uuid,
  p_group_by text default 'job_title',
  p_compare_by text default 'gender',
  p_range_pct numeric default 20
)
returns jsonb
language plpgsql
stable
security definer
set search_path to ''
as $$
declare
  c_min constant int := 3;
  v_result jsonb;
begin
  if not hr.is_manager(p_tenant) then
    raise exception 'Only HR can see pay equity' using errcode = '42501';
  end if;
  if p_group_by not in ('job_title', 'grade') then
    raise exception 'Group by job_title or grade' using errcode = '22023';
  end if;
  if p_compare_by not in ('gender', 'nationality', 'age_band') then
    raise exception 'Compare by gender, nationality or age_band' using errcode = '22023';
  end if;
  if p_range_pct is null or p_range_pct <= 0 or p_range_pct > 90 then
    raise exception 'Range must be above 0 and at most 90 percent' using errcode = '22023';
  end if;

  with people as (
    select e.id, btrim(coalesce(e.first_name, '') || ' ' || coalesce(e.last_name, '')) as name,
           case when p_group_by = 'grade' then nullif(btrim(g.code), '') else nullif(btrim(e.job_title), '') end as grp,
           case p_compare_by
             when 'gender' then nullif(nullif(btrim(pd.gender), ''), 'prefer_not_to_say')
             when 'nationality' then nullif(btrim(pd.nationality), '')
             else case
               when pd.date_of_birth is null then null
               when date_part('year', age(pd.date_of_birth)) < 30 then 'Under 30'
               when date_part('year', age(pd.date_of_birth)) < 40 then '30-39'
               when date_part('year', age(pd.date_of_birth)) < 50 then '40-49'
               else '50 and over' end
           end as cat,
           round(case when c.pay_type = 'hourly' then c.amount * coalesce(c.hours_per_week, 0) * 52 else c.amount end, 2) as annual,
           c.hours_per_week as hours,
           coalesce(nullif(btrim(e.employment_type), ''), 'not set') as contract,
           round((current_date - coalesce(e.start_date, current_date)) / 365.25, 1) as tenure
      from hr.employees e
      join hr.compensation c on c.employee_id = e.id and c.tenant_id = e.tenant_id
      left join hr.personal_details pd on pd.employee_id = e.id and pd.tenant_id = e.tenant_id
      left join comp.positions pos on pos.employee_id = e.id and pos.tenant_id = e.tenant_id
      left join comp.grades g on g.id = pos.grade_id and g.tenant_id = e.tenant_id
     where e.tenant_id = p_tenant
       and (e.end_date is null or e.end_date >= current_date)
       and c.amount > 0
  ),
  usable as (select * from people where grp is not null and annual > 0),
  grp_stats as (
    select grp, count(*)::int n,
           percentile_cont(0.5) within group (order by annual)::numeric median,
           percentile_cont(0.5) within group (order by tenure)::numeric tenure_mid,
           percentile_cont(0.5) within group (order by hours)::numeric hours_mid,
           mode() within group (order by contract) contract_mode
      from usable group by grp having count(*) >= c_min
  ),
  cells as (
    select u.grp, u.cat, count(*)::int n, percentile_cont(0.5) within group (order by u.annual)::numeric median
      from usable u join grp_stats s on s.grp = u.grp
     where u.cat is not null
     group by u.grp, u.cat
  ),
  shown as (select * from cells where n >= c_min),
  ref as (
    select distinct on (grp) grp, cat, median from shown order by grp, n desc, cat
  ),
  outside as (
    select u.*, s.median grp_median, s.tenure_mid, s.hours_mid, s.contract_mode,
           round(100 * (u.annual - s.median) / s.median, 1) gap_pct
      from usable u
      join grp_stats s on s.grp = u.grp
      left join shown sh on sh.grp = u.grp and sh.cat = u.cat
     where abs(u.annual - s.median) > s.median * p_range_pct / 100
       and (u.cat is null or sh.cat is not null)
  )
  select jsonb_build_object(
    'group_by', p_group_by,
    'compare_by', p_compare_by,
    'range_pct', p_range_pct,
    'min_size', c_min,
    'currency', accounting.base_currency(p_tenant),
    'people', (select count(*) from usable),
    'groups', coalesce((
      select jsonb_agg(jsonb_build_object(
        'group', s.grp, 'n', s.n, 'median', round(s.median, 2),
        'reference', r.cat,
        'hidden', s.n - coalesce((select sum(sh.n) from shown sh where sh.grp = s.grp), 0),
        'cells', coalesce((
          select jsonb_agg(jsonb_build_object(
            'category', sh.cat, 'n', sh.n, 'median', round(sh.median, 2),
            'gap_pct', case when r.median > 0 then round(100 * (r.median - sh.median) / r.median, 1) end
          ) order by sh.n desc, sh.cat)
          from shown sh where sh.grp = s.grp), '[]'::jsonb)
      ) order by s.grp)
      from grp_stats s left join ref r on r.grp = s.grp
    ), '[]'::jsonb),
    'outside', coalesce((
      select jsonb_agg(jsonb_build_object(
        'employee_id', o.id, 'name', o.name, 'group', o.grp, 'category', o.cat,
        'annual', o.annual, 'group_median', round(o.grp_median, 2), 'gap_pct', o.gap_pct,
        'tenure', o.tenure, 'hours', o.hours, 'contract', o.contract,
        'why', to_jsonb(array_remove(array[
          case when o.gap_pct < 0 and o.tenure_mid - o.tenure >= 2 then 'Shorter time here than the group (' || o.tenure || ' vs ' || round(o.tenure_mid, 1) || ' years)'
               when o.gap_pct > 0 and o.tenure - o.tenure_mid >= 2 then 'Longer time here than the group (' || o.tenure || ' vs ' || round(o.tenure_mid, 1) || ' years)' end,
          case when o.hours is not null and o.hours_mid > 0 and o.gap_pct < 0 and o.hours < o.hours_mid * 0.9 then 'Fewer contracted hours (' || o.hours || ' vs ' || round(o.hours_mid, 1) || ' a week)'
               when o.hours is not null and o.hours_mid > 0 and o.gap_pct > 0 and o.hours > o.hours_mid * 1.1 then 'More contracted hours (' || o.hours || ' vs ' || round(o.hours_mid, 1) || ' a week)' end,
          case when o.contract <> o.contract_mode then 'Different contract type (' || o.contract || ', most of the group is ' || o.contract_mode || ')' end
        ], null))
      ) order by abs(o.gap_pct) desc, o.name)
      from outside o
    ), '[]'::jsonb)
  ) into v_result;

  return v_result;
end;
$$;

revoke all on function hr.pe7040_pay_equity(uuid, text, text, numeric) from public, anon;
grant execute on function hr.pe7040_pay_equity(uuid, text, text, numeric) to authenticated;

notify pgrst, 'reload schema';
