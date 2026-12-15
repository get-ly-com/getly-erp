-- 8100: Background and reference checks for applicants.
-- The hiring team logs each check (who runs it, status, result) and asks referees set questions.
-- Rule-based readiness: an applicant is "clear to hire" only when every check is done and none failed.
-- No outside provider is called; a provider name and reference number can be stored for a check run elsewhere.
-- Additive only. Undo: supabase/rollback/8100_hr_pre_hire_checks_down.sql

create table if not exists hr.pre_hire_checks (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  applicant_id uuid not null references hr.applicants(id) on delete cascade,
  kind text not null check (kind in ('criminal', 'employment', 'education', 'identity', 'right_to_work', 'credit', 'reference', 'other')),
  provider text check (provider is null or length(provider) <= 120),
  provider_ref text check (provider_ref is null or length(provider_ref) <= 120),
  referee_name text check (referee_name is null or length(referee_name) <= 120),
  referee_contact text check (referee_contact is null or length(referee_contact) <= 200),
  referee_relationship text check (referee_relationship is null or length(referee_relationship) <= 120),
  status text not null default 'not_started' check (status in ('not_started', 'in_progress', 'clear', 'concern', 'failed')),
  rating smallint check (rating is null or rating between 1 and 5),
  would_rehire boolean,
  notes text check (notes is null or length(notes) <= 2000),
  due_on date,
  done_at timestamptz,
  created_by uuid,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create index if not exists pre_hire_checks_applicant_idx on hr.pre_hire_checks (applicant_id);
create index if not exists pre_hire_checks_tenant_idx on hr.pre_hire_checks (tenant_id, status);

alter table hr.pre_hire_checks enable row level security;
revoke all on hr.pre_hire_checks from public, anon, authenticated;
drop policy if exists pre_hire_checks_member_read on hr.pre_hire_checks;
create policy pre_hire_checks_member_read on hr.pre_hire_checks for select to authenticated
  using (exists (select 1 from public.tenant_members m where m.tenant_id = pre_hire_checks.tenant_id and m.user_id = auth.uid()));

-- Readiness rule for one applicant, with a plain reason.
create or replace function hr.pre_hire_readiness(p_applicant uuid)
returns json language sql stable security definer set search_path to '' as $$
  select json_build_object(
    'total', count(*),
    'done', count(*) filter (where status in ('clear', 'concern', 'failed')),
    'failed', count(*) filter (where status = 'failed'),
    'concerns', count(*) filter (where status = 'concern'),
    'references', count(*) filter (where kind = 'reference'),
    'state', case
      when count(*) = 0 then 'none'
      when count(*) filter (where status = 'failed') > 0 then 'blocked'
      when count(*) filter (where status in ('not_started', 'in_progress')) > 0 then 'waiting'
      when count(*) filter (where status = 'concern') > 0 then 'review'
      else 'clear' end,
    'why', case
      when count(*) = 0 then 'No checks have been added yet.'
      when count(*) filter (where status = 'failed') > 0 then count(*) filter (where status = 'failed') || ' check(s) failed. Do not hire until this is resolved.'
      when count(*) filter (where status in ('not_started', 'in_progress')) > 0 then count(*) filter (where status in ('not_started', 'in_progress')) || ' of ' || count(*) || ' check(s) still open.'
      when count(*) filter (where status = 'concern') > 0 then 'All checks are back, but ' || count(*) filter (where status = 'concern') || ' raised a concern. Someone should read them before hiring.'
      else 'All ' || count(*) || ' check(s) came back clear.' end)
  from hr.pre_hire_checks where applicant_id = p_applicant;
$$;

-- Applicants at interview, offer or hired (last 90 days) with their checks.
create or replace function hr.pre_hire_board(p_tenant uuid)
returns json language plpgsql stable security definer set search_path to '' as $$
begin
  if not exists (select 1 from public.tenant_members m where m.tenant_id = p_tenant and m.user_id = auth.uid()) then
    raise exception 'Not found';
  end if;
  return json_build_object(
    'is_manager', hr.is_manager(p_tenant),
    'applicants', coalesce((select json_agg(x order by x.stage_order, x.full_name) from (
      select a.id, a.full_name, a.stage, j.id as job_id, j.title as job,
        case a.stage when 'offer' then 1 when 'interview' then 2 else 3 end as stage_order,
        hr.pre_hire_readiness(a.id) as readiness,
        coalesce((select json_agg(json_build_object('id', c.id, 'kind', c.kind, 'provider', c.provider, 'provider_ref', c.provider_ref,
            'referee_name', c.referee_name, 'referee_contact', c.referee_contact, 'referee_relationship', c.referee_relationship,
            'status', c.status, 'rating', c.rating, 'would_rehire', c.would_rehire, 'notes', c.notes, 'due_on', c.due_on,
            'done_at', c.done_at, 'overdue', c.due_on < current_date and c.status in ('not_started', 'in_progress'))
          order by c.created_at) from hr.pre_hire_checks c where c.applicant_id = a.id), '[]'::json) as checks
      from hr.applicants a join hr.jobs j on j.id = a.job_id
      where a.tenant_id = p_tenant
        and (a.stage in ('interview', 'offer') or (a.stage = 'hired' and a.stage_changed_at > now() - interval '90 days'))
      limit 300) x), '[]'::json));
end;
$$;

create or replace function hr.save_pre_hire_check(p_tenant uuid, p_applicant uuid, p_check uuid, p_data jsonb)
returns json language plpgsql security definer set search_path to '' as $$
declare
  person hr.applicants := hr.require_applicant(p_tenant, p_applicant);
  v_status text := coalesce(nullif(p_data->>'status', ''), 'not_started');
  v_kind text := coalesce(nullif(p_data->>'kind', ''), 'other');
  v_id uuid;
begin
  if not hr.is_manager(p_tenant) then
    raise exception 'Only owners and admins can record checks';
  end if;
  if v_status not in ('not_started', 'in_progress', 'clear', 'concern', 'failed') then
    raise exception 'Pick a valid status';
  end if;
  if v_kind = 'reference' and nullif(btrim(coalesce(p_data->>'referee_name', '')), '') is null then
    raise exception 'Add the referee''s name';
  end if;
  if p_check is null then
    insert into hr.pre_hire_checks (tenant_id, applicant_id, kind, provider, provider_ref, referee_name, referee_contact,
      referee_relationship, status, rating, would_rehire, notes, due_on, done_at, created_by)
    values (p_tenant, person.id, v_kind, nullif(btrim(p_data->>'provider'), ''), nullif(btrim(p_data->>'provider_ref'), ''),
      nullif(btrim(p_data->>'referee_name'), ''), nullif(btrim(p_data->>'referee_contact'), ''),
      nullif(btrim(p_data->>'referee_relationship'), ''), v_status, nullif(p_data->>'rating', '')::smallint,
      nullif(p_data->>'would_rehire', '')::boolean, nullif(btrim(p_data->>'notes'), ''), nullif(p_data->>'due_on', '')::date,
      case when v_status in ('clear', 'concern', 'failed') then now() end, auth.uid())
    returning id into v_id;
  else
    update hr.pre_hire_checks set
      provider = nullif(btrim(p_data->>'provider'), ''), provider_ref = nullif(btrim(p_data->>'provider_ref'), ''),
      referee_name = nullif(btrim(p_data->>'referee_name'), ''), referee_contact = nullif(btrim(p_data->>'referee_contact'), ''),
      referee_relationship = nullif(btrim(p_data->>'referee_relationship'), ''), status = v_status,
      rating = nullif(p_data->>'rating', '')::smallint, would_rehire = nullif(p_data->>'would_rehire', '')::boolean,
      notes = nullif(btrim(p_data->>'notes'), ''), due_on = nullif(p_data->>'due_on', '')::date,
      done_at = case when v_status in ('clear', 'concern', 'failed') then coalesce(done_at, now()) end, updated_at = now()
    where id = p_check and applicant_id = person.id and tenant_id = p_tenant
    returning id into v_id;
    if v_id is null then raise exception 'That check was not found'; end if;
  end if;
  return hr.pre_hire_readiness(person.id);
end;
$$;

create or replace function hr.delete_pre_hire_check(p_tenant uuid, p_check uuid)
returns json language plpgsql security definer set search_path to '' as $$
begin
  if not hr.is_manager(p_tenant) then
    raise exception 'Only owners and admins can remove checks';
  end if;
  delete from hr.pre_hire_checks where id = p_check and tenant_id = p_tenant;
  if not found then raise exception 'That check was not found'; end if;
  return json_build_object('success', true);
end;
$$;

revoke all on function hr.pre_hire_readiness(uuid) from public, anon, authenticated;
revoke all on function hr.pre_hire_board(uuid), hr.save_pre_hire_check(uuid, uuid, uuid, jsonb), hr.delete_pre_hire_check(uuid, uuid) from public, anon;
grant execute on function hr.pre_hire_board(uuid), hr.save_pre_hire_check(uuid, uuid, uuid, jsonb), hr.delete_pre_hire_check(uuid, uuid) to authenticated;

notify pgrst, 'reload schema';
