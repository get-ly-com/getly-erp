-- 8101: Diversity analytics for hiring.
-- Applicants can share optional, self-described details (gender, age band, disability, ethnic group).
-- Stored apart from the application and never shown per person; only owners and admins see totals.
-- Groups under 5 people are hidden so nobody can be picked out.
-- Rule: the four-fifths rule. A group whose pass rate at a stage is below 80% of the best group's rate is flagged,
-- with a plain reason. It is a prompt to look closer, not proof of bias.
-- Additive only. Undo: supabase/rollback/8101_hr_diversity_analytics_down.sql

create table if not exists hr.applicant_self_id (
  applicant_id uuid primary key references hr.applicants(id) on delete cascade,
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  gender text check (gender is null or gender in ('woman', 'man', 'non_binary', 'self_described', 'prefer_not')),
  age_band text check (age_band is null or age_band in ('under_25', '25_34', '35_44', '45_54', '55_plus', 'prefer_not')),
  disability text check (disability is null or disability in ('yes', 'no', 'prefer_not')),
  ethnic_group text check (ethnic_group is null or length(ethnic_group) <= 60),
  recorded_at timestamptz not null default now()
);
create index if not exists applicant_self_id_tenant_idx on hr.applicant_self_id (tenant_id);

alter table hr.applicant_self_id enable row level security;
revoke all on hr.applicant_self_id from public, anon, authenticated;

create or replace function hr.save_applicant_self_id(p_tenant uuid, p_applicant uuid, p_data jsonb)
returns json language plpgsql security definer set search_path to '' as $$
declare
  person hr.applicants := hr.require_applicant(p_tenant, p_applicant);
begin
  if not hr.is_manager(p_tenant) then
    raise exception 'Only owners and admins can record these details';
  end if;
  insert into hr.applicant_self_id (applicant_id, tenant_id, gender, age_band, disability, ethnic_group)
  values (person.id, p_tenant, nullif(p_data->>'gender', ''), nullif(p_data->>'age_band', ''), nullif(p_data->>'disability', ''),
    nullif(btrim(coalesce(p_data->>'ethnic_group', '')), ''))
  on conflict (applicant_id) do update set gender = excluded.gender, age_band = excluded.age_band,
    disability = excluded.disability, ethnic_group = excluded.ethnic_group, recorded_at = now();
  return json_build_object('success', true);
end;
$$;

-- p_dimension: gender | age_band | disability | ethnic_group
create or replace function hr.diversity_report(p_tenant uuid, p_dimension text, p_from date, p_to date)
returns json language plpgsql stable security definer set search_path to '' as $$
declare
  min_group constant int := 5;
  result json;
begin
  if not hr.is_manager(p_tenant) then
    raise exception 'Only owners and admins can see diversity totals';
  end if;
  if p_dimension not in ('gender', 'age_band', 'disability', 'ethnic_group') then
    raise exception 'Pick gender, age band, disability or ethnic group';
  end if;
  with base as (
    select a.id, a.stage,
      coalesce(case p_dimension when 'gender' then s.gender when 'age_band' then s.age_band
        when 'disability' then s.disability else s.ethnic_group end, 'not_shared') as grp
    from hr.applicants a left join hr.applicant_self_id s on s.applicant_id = a.id
    where a.tenant_id = p_tenant and a.created_at::date between coalesce(p_from, '1900-01-01') and coalesce(p_to, current_date)
  ), g as (
    select grp, count(*) as applied,
      count(*) filter (where stage in ('interview', 'offer', 'hired')) as interviewed,
      count(*) filter (where stage in ('offer', 'hired')) as offered,
      count(*) filter (where stage = 'hired') as hired
    from base group by grp
  ), shown as (
    select g.*, applied >= min_group as visible,
      case when applied >= min_group then round(interviewed::numeric / applied, 3) end as interview_rate,
      case when applied >= min_group then round(hired::numeric / applied, 3) end as hire_rate
    from g
  ), best as (
    select max(interview_rate) filter (where grp not in ('not_shared', 'prefer_not')) as bi,
      max(hire_rate) filter (where grp not in ('not_shared', 'prefer_not')) as bh from shown
  )
  select json_build_object(
    'dimension', p_dimension, 'min_group', min_group,
    'total', (select count(*) from base),
    'shared', (select count(*) from base where grp <> 'not_shared'),
    'hidden_groups', (select count(*) from shown where not visible),
    'recent', coalesce((select json_agg(r) from (
        select a.id, a.full_name, j.title as job, exists (select 1 from hr.applicant_self_id s where s.applicant_id = a.id) as shared
        from hr.applicants a join hr.jobs j on j.id = a.job_id
        where a.tenant_id = p_tenant order by a.created_at desc limit 200) r), '[]'::json),
    'groups', coalesce((select json_agg(json_build_object(
        'group', s.grp, 'visible', s.visible,
        'applied', case when s.visible then s.applied end,
        'interviewed', case when s.visible then s.interviewed end,
        'offered', case when s.visible then s.offered end,
        'hired', case when s.visible then s.hired end,
        'interview_rate', s.interview_rate, 'hire_rate', s.hire_rate,
        'flag', s.visible and s.grp not in ('not_shared', 'prefer_not') and (
          (b.bi > 0 and s.interview_rate < 0.8 * b.bi) or (b.bh > 0 and s.hire_rate < 0.8 * b.bh)),
        'why', case
          when not s.visible then 'Fewer than ' || min_group || ' people, so hidden to protect privacy.'
          when s.grp in ('not_shared', 'prefer_not') then 'Not compared: these people did not share this detail.'
          when b.bh > 0 and s.hire_rate < 0.8 * b.bh then 'Hire rate ' || round(s.hire_rate * 100) || '% is below 80% of the best group''s ' || round(b.bh * 100) || '%.'
          when b.bi > 0 and s.interview_rate < 0.8 * b.bi then 'Interview rate ' || round(s.interview_rate * 100) || '% is below 80% of the best group''s ' || round(b.bi * 100) || '%.'
          else 'Within 80% of the best group at every stage.' end)
      order by s.applied desc) from shown s cross join best b), '[]'::json))
  into result;
  return result;
end;
$$;

revoke all on function hr.save_applicant_self_id(uuid, uuid, jsonb), hr.diversity_report(uuid, text, date, date) from public, anon;
grant execute on function hr.save_applicant_self_id(uuid, uuid, jsonb), hr.diversity_report(uuid, text, date, date) to authenticated;

notify pgrst, 'reload schema';
