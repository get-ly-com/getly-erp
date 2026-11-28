-- 1584: Screening checklist for jobs.
-- Each job gets a short list of what it needs (required or nice to have). The hiring team ticks each
-- applicant against it, and the board shows how well every applicant matches. Rules only, no AI.
-- Rebuilt from the Nov 26 "AI recruiter" idea on the existing hr.jobs / hr.applicants tables
-- (the draft made a second recruitment schema and scored without real data).
-- Additive only: two new tables and new functions. Undo: supabase/rollback/1584_hr_screening_checklist_down.sql

create table if not exists hr.job_criteria (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  job_id uuid not null references hr.jobs(id) on delete cascade,
  label text not null check (length(btrim(label)) between 1 and 120),
  kind text not null default 'required' check (kind in ('required', 'preferred')),
  sort integer not null default 0,
  created_at timestamptz not null default now()
);
create index if not exists job_criteria_job_idx on hr.job_criteria (job_id, sort);
create index if not exists job_criteria_tenant_idx on hr.job_criteria (tenant_id);

create table if not exists hr.applicant_checks (
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  applicant_id uuid not null references hr.applicants(id) on delete cascade,
  criterion_id uuid not null references hr.job_criteria(id) on delete cascade,
  met boolean not null,
  checked_by uuid,
  checked_at timestamptz not null default now(),
  primary key (applicant_id, criterion_id)
);
create index if not exists applicant_checks_criterion_idx on hr.applicant_checks (criterion_id);
create index if not exists applicant_checks_tenant_idx on hr.applicant_checks (tenant_id);

-- Read and written only through the functions below.
alter table hr.job_criteria enable row level security;
alter table hr.applicant_checks enable row level security;
revoke all on hr.job_criteria, hr.applicant_checks from public, anon, authenticated;

-- Match for one applicant: required items count double. Items not ticked yet count as not met.
create or replace function hr.screening_match(p_applicant uuid, p_job uuid)
returns json language sql stable security definer set search_path to '' as $$
  select json_build_object(
    'total', count(*),
    'checked', count(k.met),
    'met', count(*) filter (where k.met),
    'missing_required', count(*) filter (where c.kind = 'required' and k.met is false),
    'pct', case when count(*) = 0 or count(k.met) = 0 then null
      else round(100.0 * sum(case when k.met then (case c.kind when 'required' then 2 else 1 end) else 0 end)
        / sum(case c.kind when 'required' then 2 else 1 end))::int end)
  from hr.job_criteria c
  left join hr.applicant_checks k on k.criterion_id = c.id and k.applicant_id = p_applicant
  where c.job_id = p_job;
$$;

create or replace function hr.job_criteria_list(p_tenant uuid, p_job uuid)
returns json language plpgsql stable security definer set search_path to '' as $$
declare
  job hr.jobs := hr.require_job(p_tenant, p_job);
  profile hr.role_profiles;
begin
  select * into profile from hr.role_profiles where id = job.role_profile_id and tenant_id = p_tenant;
  return json_build_object(
    'is_manager', hr.is_manager(p_tenant),
    'criteria', coalesce((select json_agg(json_build_object('id', id, 'label', label, 'kind', kind) order by sort, created_at)
      from hr.job_criteria where job_id = p_job), '[]'::json),
    'profile', case when profile.id is null then null else json_build_object('id', profile.id, 'title', profile.title,
      'items', jsonb_array_length(coalesce(profile.skills_required, '[]')) + jsonb_array_length(coalesce(profile.skills_preferred, '[]'))
        + jsonb_array_length(coalesce(profile.quals_required, '[]')) + jsonb_array_length(coalesce(profile.quals_preferred, '[]'))) end);
end;
$$;

-- Replaces the job's list. Items keep their ticks when their id is sent back; removed items lose them.
create or replace function hr.save_job_criteria(p_tenant uuid, p_job uuid, p_items jsonb)
returns json language plpgsql security definer set search_path to '' as $$
declare
  job hr.jobs := hr.require_job(p_tenant, p_job);
  item jsonb;
  n int := 0;
  keep uuid[] := '{}';
  v_id uuid;
  v_label text;
  v_kind text;
begin
  if not hr.is_manager(p_tenant) then
    raise exception 'Only owners and admins can change what this job needs';
  end if;
  if jsonb_typeof(coalesce(p_items, '[]')) <> 'array' then
    raise exception 'Send the list as an array';
  end if;
  if jsonb_array_length(coalesce(p_items, '[]')) > 30 then
    raise exception 'Keep it to 30 items or fewer';
  end if;
  for item in select value from jsonb_array_elements(coalesce(p_items, '[]')) loop
    v_label := btrim(coalesce(item->>'label', ''));
    continue when v_label = '';
    if length(v_label) > 120 then
      raise exception 'Keep each item under 120 characters';
    end if;
    v_kind := case when item->>'kind' = 'preferred' then 'preferred' else 'required' end;
    v_id := null;
    if item->>'id' ~ '^[0-9a-fA-F-]{36}$' then
      update hr.job_criteria set label = v_label, kind = v_kind, sort = n
        where id = (item->>'id')::uuid and job_id = p_job returning id into v_id;
    end if;
    if v_id is null then
      insert into hr.job_criteria (tenant_id, job_id, label, kind, sort)
        values (p_tenant, p_job, v_label, v_kind, n) returning id into v_id;
    end if;
    keep := keep || v_id;
    n := n + 1;
  end loop;
  delete from hr.job_criteria where job_id = p_job and not (id = any (keep));
  return hr.job_criteria_list(p_tenant, p_job);
end;
$$;

-- Adds the linked role profile's skills and qualifications, skipping ones already on the list.
create or replace function hr.copy_profile_criteria(p_tenant uuid, p_job uuid)
returns json language plpgsql security definer set search_path to '' as $$
declare
  job hr.jobs := hr.require_job(p_tenant, p_job);
  profile hr.role_profiles;
  start int;
begin
  if not hr.is_manager(p_tenant) then
    raise exception 'Only owners and admins can change what this job needs';
  end if;
  select * into profile from hr.role_profiles where id = job.role_profile_id and tenant_id = p_tenant;
  if profile.id is null then
    raise exception 'This job is not linked to a role profile';
  end if;
  select coalesce(max(sort) + 1, 0) into start from hr.job_criteria where job_id = p_job;
  insert into hr.job_criteria (tenant_id, job_id, label, kind, sort)
  select p_tenant, p_job, x.label, x.kind, start + row_number() over (order by x.grp, x.ord)
  from (
    select distinct on (lower(btrim(t.value))) left(btrim(t.value), 120) label, t.kind, t.grp, t.ord
    from (
      select value, 'required' kind, 1 grp, ord from jsonb_array_elements_text(coalesce(profile.skills_required, '[]')) with ordinality e(value, ord)
      union all select value, 'required', 2, ord from jsonb_array_elements_text(coalesce(profile.quals_required, '[]')) with ordinality e(value, ord)
      union all select value, 'preferred', 3, ord from jsonb_array_elements_text(coalesce(profile.skills_preferred, '[]')) with ordinality e(value, ord)
      union all select value, 'preferred', 4, ord from jsonb_array_elements_text(coalesce(profile.quals_preferred, '[]')) with ordinality e(value, ord)
    ) t
    where btrim(t.value) <> ''
    order by lower(btrim(t.value)), t.grp, t.ord
  ) x
  where not exists (select 1 from hr.job_criteria c where c.job_id = p_job and lower(c.label) = lower(x.label))
  limit greatest(0, 30 - (select count(*) from hr.job_criteria where job_id = p_job));
  return hr.job_criteria_list(p_tenant, p_job);
end;
$$;

create or replace function hr.applicant_screening(p_tenant uuid, p_applicant uuid)
returns json language plpgsql stable security definer set search_path to '' as $$
declare
  person hr.applicants := hr.require_applicant(p_tenant, p_applicant);
begin
  return json_build_object(
    'items', coalesce((select json_agg(json_build_object('id', c.id, 'label', c.label, 'kind', c.kind, 'met', k.met,
        'checked_by', hr.member_name(k.checked_by), 'checked_at', k.checked_at) order by c.sort, c.created_at)
      from hr.job_criteria c left join hr.applicant_checks k on k.criterion_id = c.id and k.applicant_id = person.id
      where c.job_id = person.job_id), '[]'::json),
    'match', hr.screening_match(person.id, person.job_id));
end;
$$;

-- p_met: true = meets it, false = does not, null = clear the tick.
create or replace function hr.set_applicant_check(p_tenant uuid, p_applicant uuid, p_criterion uuid, p_met boolean)
returns json language plpgsql security definer set search_path to '' as $$
declare
  person hr.applicants := hr.require_applicant(p_tenant, p_applicant);
begin
  if not exists (select 1 from hr.job_criteria where id = p_criterion and job_id = person.job_id) then
    raise exception 'That item is not on this job''s list';
  end if;
  if p_met is null then
    delete from hr.applicant_checks where applicant_id = person.id and criterion_id = p_criterion;
  else
    insert into hr.applicant_checks (tenant_id, applicant_id, criterion_id, met, checked_by)
      values (p_tenant, person.id, p_criterion, p_met, auth.uid())
      on conflict (applicant_id, criterion_id) do update set met = excluded.met, checked_by = excluded.checked_by, checked_at = now();
  end if;
  return hr.applicant_screening(p_tenant, p_applicant);
end;
$$;

-- Match for every applicant on a job, keyed by applicant id, for the board.
create or replace function hr.job_matches(p_tenant uuid, p_job uuid)
returns json language plpgsql stable security definer set search_path to '' as $$
declare
  job hr.jobs := hr.require_job(p_tenant, p_job);
begin
  return json_build_object(
    'criteria', (select count(*) from hr.job_criteria where job_id = p_job),
    'matches', coalesce((select json_object_agg(a.id, hr.screening_match(a.id, p_job))
      from hr.applicants a where a.job_id = p_job and a.tenant_id = p_tenant), '{}'::json));
end;
$$;

revoke all on function hr.screening_match(uuid, uuid) from public, anon, authenticated;
revoke all on function hr.job_criteria_list(uuid, uuid), hr.save_job_criteria(uuid, uuid, jsonb), hr.copy_profile_criteria(uuid, uuid),
  hr.applicant_screening(uuid, uuid), hr.set_applicant_check(uuid, uuid, uuid, boolean), hr.job_matches(uuid, uuid) from public, anon;
grant execute on function hr.job_criteria_list(uuid, uuid), hr.save_job_criteria(uuid, uuid, jsonb), hr.copy_profile_criteria(uuid, uuid),
  hr.applicant_screening(uuid, uuid), hr.set_applicant_check(uuid, uuid, uuid, boolean), hr.job_matches(uuid, uuid) to authenticated;

notify pgrst, 'reload schema';
