-- 8120 OKRs (objectives and key results).
--
-- An objective is something the company, a team or one person wants to achieve this period ("Make customers happier
-- in Q1"). Each has 1-5 key results that are measured ("Raise repeat orders from 20% to 30%"). An objective can sit
-- under a bigger one, so a person's objective rolls up into the company's.
--
--   key result progress   (current - start) / (target - start), kept between 0 and 100. Works for "lower is better"
--                         too (start 40, target 10).
--   objective score       the average progress of its key results.
--   status (rules)        done when every key result is at 100%; behind when the period is more than a third gone and
--                         progress trails the share of the period used by 25+ points; at risk by 10+ points; else on
--                         track. The overview says why in plain words.
--
-- Reused: hr.employees, hr.is_member / hr.is_manager (023), hr.person_name (721). Owners and admins set company and
-- team objectives; anyone can set and update their own; a manager can update their reports'. Rules only, no AI.

create table if not exists hr.okr_objectives (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  title text not null check (length(btrim(title)) between 1 and 200),
  level text not null default 'person' check (level in ('company', 'team', 'person')),
  owner_employee_id uuid references hr.employees(id) on delete set null,
  parent_id uuid references hr.okr_objectives(id) on delete set null,
  period_start date not null,
  period_end date not null,
  closed boolean not null default false,
  created_by uuid default auth.uid(),
  created_at timestamptz not null default now(),
  check (period_end >= period_start),
  check (parent_id is null or parent_id <> id)
);
create index if not exists okr_objectives_tenant_idx on hr.okr_objectives (tenant_id, period_end desc);

create table if not exists hr.okr_key_results (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  objective_id uuid not null references hr.okr_objectives(id) on delete cascade,
  title text not null check (length(btrim(title)) between 1 and 200),
  start_value numeric not null default 0,
  target_value numeric not null default 100,
  current_value numeric not null default 0,
  unit text check (length(unit) <= 30),
  updated_at timestamptz not null default now(),
  check (target_value <> start_value)
);
create index if not exists okr_key_results_obj_idx on hr.okr_key_results (objective_id);

alter table hr.okr_objectives enable row level security;
alter table hr.okr_key_results enable row level security;
revoke all on hr.okr_objectives, hr.okr_key_results from anon, authenticated;
create policy okr_objectives_read on hr.okr_objectives for select to authenticated using (hr.is_member(tenant_id));
create policy okr_key_results_read on hr.okr_key_results for select to authenticated using (hr.is_member(tenant_id));
grant select on hr.okr_objectives, hr.okr_key_results to authenticated;

-- May the caller change this objective? Admins any; the owner; the owner's line manager.
create or replace function hr.okr8120_can_edit(p_tenant uuid, p_objective uuid)
returns boolean language sql stable security definer set search_path = '' as $$
  select hr.is_manager(p_tenant) or exists (
    select 1 from hr.okr_objectives o join hr.employees e on e.id = o.owner_employee_id
     where o.id = p_objective and o.tenant_id = p_tenant
       and (e.user_id = auth.uid()
            or exists (select 1 from hr.employees m where m.id = e.manager_id and m.user_id = auth.uid())));
$$;

create or replace function hr.okr8120_progress(p_start numeric, p_target numeric, p_current numeric)
returns numeric language sql immutable set search_path = '' as $$
  select round(greatest(0, least(100, (p_current - p_start) / nullif(p_target - p_start, 0) * 100)), 1);
$$;

create or replace function hr.okr_overview(p_tenant uuid, p_on date default current_date)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare v_me uuid;
begin
  if not hr.is_member(p_tenant) then raise exception 'You are not a member of this workspace' using errcode = '42501'; end if;
  select id into v_me from hr.employees where tenant_id = p_tenant and user_id = auth.uid() limit 1;
  return jsonb_build_object(
    'is_admin', hr.is_manager(p_tenant), 'me', v_me,
    'people', coalesce((select jsonb_agg(jsonb_build_object('id', e.id, 'name', hr.person_name(e.id)) order by e.first_name)
       from hr.employees e where e.tenant_id = p_tenant and e.end_date is null), '[]'::jsonb),
    'objectives', coalesce((select jsonb_agg(x order by x->>'level', x->>'title') from (
      select jsonb_build_object('id', o.id, 'title', o.title, 'level', o.level, 'owner_id', o.owner_employee_id,
        'owner', hr.person_name(o.owner_employee_id), 'parent_id', o.parent_id, 'period_start', o.period_start,
        'period_end', o.period_end, 'closed', o.closed, 'score', s.score, 'expected', s.expected,
        'status', case when s.krs = 0 then 'no_results' when s.score >= 100 then 'done'
                       when s.expected > 33 and s.expected - s.score >= 25 then 'behind'
                       when s.expected > 33 and s.expected - s.score >= 10 then 'at_risk' else 'on_track' end,
        'why', case when s.krs = 0 then 'Add a key result so progress can be measured.'
                    when s.score >= 100 then 'Every key result has reached its target.'
                    else round(s.expected) || '% of the period has gone and progress is ' || round(s.score) || '%.' ||
                      case when s.expected > 33 and s.expected - s.score >= 10 then ' It is ' || round(s.expected - s.score) || ' points behind pace.'
                           when s.expected <= 33 then ' Too early in the period to judge pace.' else ' That is on pace.' end end,
        'can_edit', hr.okr8120_can_edit(p_tenant, o.id),
        'key_results', coalesce((select jsonb_agg(jsonb_build_object('id', k.id, 'title', k.title, 'start_value', k.start_value,
            'target_value', k.target_value, 'current_value', k.current_value, 'unit', k.unit,
            'progress', hr.okr8120_progress(k.start_value, k.target_value, k.current_value)) order by k.title)
          from hr.okr_key_results k where k.objective_id = o.id), '[]'::jsonb)) x
      from hr.okr_objectives o
      cross join lateral (
        select count(k.id) krs, coalesce(round(avg(hr.okr8120_progress(k.start_value, k.target_value, k.current_value)), 1), 0) score,
               round(greatest(0, least(100, (p_on - o.period_start)::numeric / greatest(o.period_end - o.period_start, 1) * 100)), 1) expected
          from hr.okr_key_results k where k.objective_id = o.id) s
      where o.tenant_id = p_tenant and p_on between o.period_start - 90 and o.period_end + 90) q), '[]'::jsonb));
end $$;

create or replace function hr.okr_objective_save(p_tenant uuid, p_data jsonb)
returns uuid language plpgsql security definer set search_path = '' as $$
declare v_id uuid := nullif(p_data->>'id', '')::uuid; v_title text := btrim(left(coalesce(p_data->>'title', ''), 200));
  v_level text := coalesce(nullif(p_data->>'level', ''), 'person'); v_owner uuid := nullif(p_data->>'owner_employee_id', '')::uuid;
  v_parent uuid := nullif(p_data->>'parent_id', '')::uuid;
  v_from date := nullif(p_data->>'period_start', '')::date; v_to date := nullif(p_data->>'period_end', '')::date;
  v_me uuid; v_admin boolean := hr.is_manager(p_tenant);
begin
  if not hr.is_member(p_tenant) then raise exception 'You are not a member of this workspace' using errcode = '42501'; end if;
  if v_title = '' then raise exception 'Write the objective'; end if;
  if v_level not in ('company', 'team', 'person') then raise exception 'Choose company, team or person'; end if;
  if v_from is null or v_to is null or v_to < v_from then raise exception 'Choose the period the objective covers'; end if;
  select id into v_me from hr.employees where tenant_id = p_tenant and user_id = auth.uid() limit 1;
  if v_level <> 'person' and not v_admin then raise exception 'Only owners and admins can set company or team objectives' using errcode = '42501'; end if;
  if v_level = 'person' then
    v_owner := coalesce(v_owner, v_me);
    if v_owner is null then raise exception 'Choose whose objective this is'; end if;
    if not v_admin and v_owner <> v_me and not exists (select 1 from hr.employees e join hr.employees m on m.id = e.manager_id
        where e.id = v_owner and e.tenant_id = p_tenant and m.user_id = auth.uid()) then
      raise exception 'You can set objectives for yourself and the people who report to you' using errcode = '42501';
    end if;
  end if;
  if v_owner is not null and not exists (select 1 from hr.employees where id = v_owner and tenant_id = p_tenant) then raise exception 'That person was not found'; end if;
  if v_parent is not null and not exists (select 1 from hr.okr_objectives where id = v_parent and tenant_id = p_tenant) then raise exception 'That parent objective was not found'; end if;
  if v_id is null then
    insert into hr.okr_objectives (tenant_id, title, level, owner_employee_id, parent_id, period_start, period_end)
      values (p_tenant, v_title, v_level, v_owner, v_parent, v_from, v_to) returning id into v_id;
  else
    if not hr.okr8120_can_edit(p_tenant, v_id) then raise exception 'You cannot change this objective' using errcode = '42501'; end if;
    if v_parent = v_id then raise exception 'An objective cannot sit under itself'; end if;
    update hr.okr_objectives set title = v_title, level = v_level, owner_employee_id = v_owner, parent_id = v_parent,
      period_start = v_from, period_end = v_to, closed = coalesce((p_data->>'closed')::boolean, closed)
      where id = v_id and tenant_id = p_tenant;
  end if;
  return v_id;
end $$;

create or replace function hr.okr_objective_delete(p_tenant uuid, p_id uuid)
returns void language plpgsql security definer set search_path = '' as $$
begin
  if not hr.okr8120_can_edit(p_tenant, p_id) then raise exception 'You cannot delete this objective' using errcode = '42501'; end if;
  delete from hr.okr_objectives where id = p_id and tenant_id = p_tenant;
end $$;

create or replace function hr.okr_key_result_save(p_tenant uuid, p_data jsonb)
returns uuid language plpgsql security definer set search_path = '' as $$
declare v_id uuid := nullif(p_data->>'id', '')::uuid; v_obj uuid := nullif(p_data->>'objective_id', '')::uuid;
  v_title text := btrim(left(coalesce(p_data->>'title', ''), 200));
  v_start numeric := coalesce(nullif(p_data->>'start_value', '')::numeric, 0);
  v_target numeric := nullif(p_data->>'target_value', '')::numeric;
  v_current numeric := nullif(p_data->>'current_value', '')::numeric;
begin
  if v_id is not null then select objective_id into v_obj from hr.okr_key_results where id = v_id and tenant_id = p_tenant; end if;
  if v_obj is null or not exists (select 1 from hr.okr_objectives where id = v_obj and tenant_id = p_tenant) then raise exception 'That objective was not found'; end if;
  if not hr.okr8120_can_edit(p_tenant, v_obj) then raise exception 'You cannot change this objective' using errcode = '42501'; end if;
  if v_title = '' then raise exception 'Write the key result'; end if;
  if v_target is null or v_target = v_start then raise exception 'The target must differ from the starting value'; end if;
  if v_id is null then
    if (select count(*) from hr.okr_key_results where objective_id = v_obj) >= 5 then raise exception 'Keep to five key results or fewer'; end if;
    insert into hr.okr_key_results (tenant_id, objective_id, title, start_value, target_value, current_value, unit)
      values (p_tenant, v_obj, v_title, v_start, v_target, coalesce(v_current, v_start), nullif(btrim(left(p_data->>'unit', 30)), ''))
      returning id into v_id;
  else
    update hr.okr_key_results set title = v_title, start_value = v_start, target_value = v_target,
      current_value = coalesce(v_current, current_value), unit = nullif(btrim(left(p_data->>'unit', 30)), ''), updated_at = now()
      where id = v_id and tenant_id = p_tenant;
  end if;
  return v_id;
end $$;

create or replace function hr.okr_key_result_delete(p_tenant uuid, p_id uuid)
returns void language plpgsql security definer set search_path = '' as $$
declare v_obj uuid;
begin
  select objective_id into v_obj from hr.okr_key_results where id = p_id and tenant_id = p_tenant;
  if v_obj is null then raise exception 'That key result was not found'; end if;
  if not hr.okr8120_can_edit(p_tenant, v_obj) then raise exception 'You cannot change this objective' using errcode = '42501'; end if;
  delete from hr.okr_key_results where id = p_id and tenant_id = p_tenant;
end $$;

revoke all on function hr.okr8120_can_edit(uuid, uuid), hr.okr8120_progress(numeric, numeric, numeric) from public, anon, authenticated;
revoke all on function hr.okr_overview(uuid, date), hr.okr_objective_save(uuid, jsonb), hr.okr_objective_delete(uuid, uuid),
  hr.okr_key_result_save(uuid, jsonb), hr.okr_key_result_delete(uuid, uuid) from public, anon;
grant execute on function hr.okr_overview(uuid, date), hr.okr_objective_save(uuid, jsonb), hr.okr_objective_delete(uuid, uuid),
  hr.okr_key_result_save(uuid, jsonb), hr.okr_key_result_delete(uuid, uuid) to authenticated;
