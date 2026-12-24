-- 9430: screens and saves that failed on live (audit of 2026-12-23).
--
-- 1. HR > OKRs. 8120 was never applied: live already had 6250's OKR tables, with other columns. This adds the functions the
--    screen calls, written for the tables that are there.
-- 2. Projects > Work breakdown, Schedule, Baselines. 8290-8292 were never applied. Health and levelling (8293, live) use the
--    same baselines and schedule, so they failed too. "Under" in the work breakdown is its own link (parent_task_id): the
--    subtasks of 8640 (parent_id) go one level deep and are deleted with their task, which a work breakdown must not do.
-- 3. Copy a company, and the partner Autopilot settings: calls from the app may not change a table without a "where".
-- 4. Live sheet feeds and bills sent in by email or WhatsApp: they asked for the full-access database key, which the app
--    server does not have on purpose. They now use the limited "automations" server key.
--
-- Undo: supabase/rollback/9430_audit_faults_down.sql

-- 1. OKRs ------------------------------------------------------------------------------------------------------------

alter table hr.okr_objectives add column if not exists closed boolean not null default false;

-- May the caller change this objective? Admins any; the owner; the owner's line manager.
create or replace function hr.okr8120_can_edit(p_tenant uuid, p_objective uuid)
returns boolean language sql stable security definer set search_path = '' as $$
  select hr.is_manager(p_tenant) or (hr.is_member(p_tenant) and exists (
    select 1 from hr.okr_objectives o join hr.employees e on e.id = o.owner_employee_id
     where o.id = p_objective and o.tenant_id = p_tenant and o.level = 'person' -- company and team goals: owners and admins only
       and (e.user_id = auth.uid()
            or exists (select 1 from hr.employees m where m.id = e.manager_id and m.user_id = auth.uid()))));
$$;

create or replace function hr.okr8120_progress(p_direction text, p_start numeric, p_target numeric, p_current numeric)
returns numeric language sql immutable set search_path = '' as $$
  select case when p_target = p_start then case when (p_direction = 'down' and p_current <= p_target) or (p_direction <> 'down' and p_current >= p_target) then 100 else 0 end
    else round(greatest(0, least(100, (p_current - p_start) / (p_target - p_start) * 100)), 1) end;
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
            'progress', hr.okr8120_progress(k.direction, k.start_value, k.target_value, k.current_value)) order by k.title)
          from hr.okr_key_results k where k.objective_id = o.id), '[]'::jsonb)) x
      from hr.okr_objectives o
      cross join lateral (
        select count(k.id) krs, coalesce(round(sum(k.weight * hr.okr8120_progress(k.direction, k.start_value, k.target_value, k.current_value)) / sum(k.weight), 1), 0) score,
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
    if not v_admin and v_owner is distinct from v_me and not exists (select 1 from hr.employees e join hr.employees m on m.id = e.manager_id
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
      period_start = v_from, period_end = v_to, updated_at = now(), closed = coalesce((p_data->>'closed')::boolean, closed)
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
    insert into hr.okr_key_results (tenant_id, objective_id, title, direction, start_value, target_value, current_value, unit)
      values (p_tenant, v_obj, v_title, case when v_target < v_start then 'down' else 'up' end, v_start, v_target, coalesce(v_current, v_start), nullif(btrim(left(p_data->>'unit', 30)), ''))
      returning id into v_id;
  else
    update hr.okr_key_results set title = v_title, direction = case when v_target < v_start then 'down' else 'up' end, start_value = v_start, target_value = v_target,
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

revoke all on function hr.okr8120_can_edit(uuid, uuid), hr.okr8120_progress(text, numeric, numeric, numeric) from public, anon, authenticated;
revoke all on function hr.okr_overview(uuid, date), hr.okr_objective_save(uuid, jsonb), hr.okr_objective_delete(uuid, uuid),
  hr.okr_key_result_save(uuid, jsonb), hr.okr_key_result_delete(uuid, uuid) from public, anon;
grant execute on function hr.okr_overview(uuid, date), hr.okr_objective_save(uuid, jsonb), hr.okr_objective_delete(uuid, uuid),
  hr.okr_key_result_save(uuid, jsonb), hr.okr_key_result_delete(uuid, uuid) to authenticated;

-- 2. Projects --------------------------------------------------------------------------------------------------------

alter table projects.tasks add column if not exists parent_task_id uuid references projects.tasks(id) on delete set null;
create index if not exists tasks_parent_8290 on projects.tasks (parent_task_id) where parent_task_id is not null;

-- Whole tree for one project, in outline order, with rolled-up figures.
create or replace function projects.wbs_tree(p_tenant uuid, p_project uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare v_rows jsonb;
begin
  perform projects.require_member(p_tenant);
  if not exists (select 1 from projects.projects where id = p_project and tenant_id = p_tenant) then
    raise exception 'Project not found';
  end if;

  with recursive t as (
    select k.id, coalesce(k.parent_task_id, k.parent_id) parent_task_id, k.title, k.start_date, k.due_date, coalesce(k.estimated_hours, 0) est,
           coalesce(s.is_done, false) done, k.position, k.created_at
      from projects.tasks k left join projects.stages s on s.id = k.stage_id
     where k.project_id = p_project and k.tenant_id = p_tenant),
  logged as (
    select e.task_id, sum(e.hours) h from projects.time_entries e
     where e.tenant_id = p_tenant and e.project_id = p_project and e.status <> 'rejected' and e.task_id is not null
     group by e.task_id),
  -- a parent outside this project (should not happen) counts as top level
  base as (
    select t.*, case when t.parent_task_id is not null and exists (select 1 from t p where p.id = t.parent_task_id)
                     then t.parent_task_id end parent,
           coalesce(l.h, 0) logged
      from t left join logged l on l.task_id = t.id),
  numbered as (
    select b.*, row_number() over (partition by b.parent order by b.position nulls last, b.created_at) n from base b),
  tree as (
    select n.id, n.parent, 1 depth, array[n.n]::int[] path, array[n.id] anc
      from numbered n where n.parent is null
    union all
    select c.id, c.parent, tr.depth + 1, tr.path || c.n::int, tr.anc || c.id
      from numbered c join tree tr on c.parent = tr.id
     where tr.depth < 20 and not c.id = any (tr.anc)),
  rolled as (
    select tr.id,
           sum(n2.est) est_total, sum(n2.logged) logged_total, count(*) tasks_total,
           count(*) filter (where n2.done) tasks_done, min(n2.start_date) first_start, max(n2.due_date) last_due
      from tree tr
      join tree d on tr.id = any (d.anc)
      join numbered n2 on n2.id = d.id
     group by tr.id)
  select coalesce(jsonb_agg(jsonb_build_object(
           'id', n.id, 'parent_id', tr.parent, 'title', n.title, 'depth', tr.depth,
           'code', array_to_string(tr.path, '.'), 'is_done', n.done,
           'own_hours', n.est, 'own_logged', n.logged,
           'hours', r.est_total, 'logged', r.logged_total,
           'tasks', r.tasks_total, 'done', r.tasks_done,
           'pct', case when r.tasks_total > 0 then round(100.0 * r.tasks_done / r.tasks_total) end,
           'start_date', r.first_start, 'due_date', r.last_due,
           'children', r.tasks_total - 1) order by tr.path), '[]'::jsonb)
    into v_rows
    from tree tr join numbered n on n.id = tr.id join rolled r on r.id = tr.id;

  return jsonb_build_object('rows', v_rows,
    'can_edit', projects.is_manager(p_tenant) or coalesce(projects.role_of(p_tenant), 'viewer') <> 'viewer');
end $$;

-- Put a task under another task (or back to top level with p_parent null).
create or replace function projects.wbs_set_parent(p_tenant uuid, p_task uuid, p_parent uuid)
returns jsonb language plpgsql volatile security definer set search_path to '' as $$
declare k projects.tasks; v_par projects.tasks;
begin
  perform projects.require_editor(p_tenant);
  select * into k from projects.tasks where id = p_task and tenant_id = p_tenant for update;
  if not found then raise exception 'Task not found'; end if;
  if k.parent_id is not null then raise exception 'This is a subtask, so it stays with its task. Move the task instead'; end if;
  if p_parent is not null then
    if p_parent = p_task then raise exception 'A task cannot sit under itself'; end if;
    select * into v_par from projects.tasks where id = p_parent and tenant_id = p_tenant;
    if not found or v_par.project_id <> k.project_id then raise exception 'Pick a task from the same project'; end if;
    -- refuse loops: the new parent must not already sit somewhere under this task
    if exists (
      with recursive up as (
        select v_par.id id, coalesce(v_par.parent_task_id, v_par.parent_id) par, 1 lvl
        union all
        select t.id, coalesce(t.parent_task_id, t.parent_id), up.lvl + 1 from projects.tasks t join up on t.id = up.par where up.lvl < 50)
      select 1 from up where up.id = p_task) then
      raise exception 'That would put the task under one of its own sub-tasks';
    end if;
  end if;
  update projects.tasks set parent_task_id = p_parent where id = p_task;
  return jsonb_build_object('success', true);
end $$;

revoke all on function projects.wbs_tree(uuid, uuid), projects.wbs_set_parent(uuid, uuid, uuid) from public, anon;
grant execute on function projects.wbs_tree(uuid, uuid), projects.wbs_set_parent(uuid, uuid, uuid) to authenticated;

create table if not exists projects.task_estimates (
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  task_id uuid primary key references projects.tasks(id) on delete cascade,
  best_days numeric not null check (best_days > 0 and best_days <= 1000),
  likely_days numeric not null check (likely_days > 0 and likely_days <= 1000),
  worst_days numeric not null check (worst_days > 0 and worst_days <= 1000),
  updated_by uuid,
  updated_at timestamptz not null default now(),
  check (best_days <= likely_days and likely_days <= worst_days)
);
create index if not exists task_estimates_tenant on projects.task_estimates (tenant_id);
alter table projects.task_estimates enable row level security;
-- read and changed only through the functions below
revoke all on projects.task_estimates from public, anon, authenticated;

-- Standard normal cumulative probability (Abramowitz-Stegun 7.1.26), for the PERT finish chance.
create or replace function projects.cp_normal_cdf(z numeric)
returns numeric language plpgsql immutable set search_path to '' as $$
declare x numeric := abs(z) / sqrt(2); t numeric; e numeric;
begin
  t := 1 / (1 + 0.3275911 * x);
  e := 1 - (((((1.061405429 * t - 1.453152027) * t) + 1.421413741) * t - 0.284496736) * t + 0.254829592) * t * exp(-x * x);
  return case when z >= 0 then 0.5 * (1 + e) else 0.5 * (1 - e) end;
end $$;

-- The schedule itself. No role check (callers do it).
create or replace function projects.cp_compute(p_tenant uuid, p_project uuid)
returns jsonb language plpgsql volatile security definer set search_path to '' as $$
declare
  p projects.projects;
  v_anchor date;
  v_n int; v_pass int := 0; v_changed boolean := true;
  es jsonb := '{}'; lf jsonb := '{}';
  r record; v_val int; v_end int;
  v_rows jsonb; v_var numeric; v_has_pert boolean; v_chance numeric; v_target int;
begin
  select * into p from projects.projects where id = p_project and tenant_id = p_tenant;
  if not found then raise exception 'Project not found'; end if;
  v_anchor := greatest(current_date, coalesce(p.start_date, current_date));

  create temp table if not exists cp_t (id uuid primary key, title text, done boolean, dur int, preds uuid[],
    start_date date, due_date date, pert boolean, variance numeric, assignees text[], est numeric) on commit drop;
  truncate pg_temp.cp_t;
  insert into pg_temp.cp_t
  select k.id, k.title, coalesce(s.is_done, false),
         case when coalesce(s.is_done, false) then 0
              when e.task_id is not null then ceil((e.best_days + 4 * e.likely_days + e.worst_days) / 6)::int
              when k.start_date is not null and k.due_date is not null and k.due_date >= k.start_date then (k.due_date - k.start_date) + 1
              when coalesce(k.estimated_hours, 0) > 0 then greatest(1, ceil(k.estimated_hours / 8))::int
              else 1 end,
         coalesce((select array_agg(b.id) from projects.tasks b
                    where b.project_id = p_project and b.tenant_id = p_tenant
                      and b.id::text in (select x::text from unnest(k.blocked_by) x)), '{}'),
         k.start_date, k.due_date, e.task_id is not null,
         case when e.task_id is not null then power((e.worst_days - e.best_days) / 6, 2) else 0 end,
         coalesce((select array_agg(a::text) from unnest(k.assignees) a), '{}'), coalesce(k.estimated_hours, 0)
    from projects.tasks k
    left join projects.stages s on s.id = k.stage_id
    left join projects.task_estimates e on e.task_id = k.id
   where k.project_id = p_project and k.tenant_id = p_tenant;
  select count(*) into v_n from pg_temp.cp_t;
  if v_n = 0 then return jsonb_build_object('rows', '[]'::jsonb, 'anchor', v_anchor, 'tasks', 0); end if;
  if v_n > 1500 then raise exception 'This project has more than 1,500 tasks; the schedule is too big to work out here'; end if;

  -- forward pass. An open task with its own start date in the future does not start before it.
  for r in select id, start_date, done from pg_temp.cp_t loop
    es := es || jsonb_build_object(r.id::text,
      case when not r.done and r.start_date is not null and r.start_date > v_anchor then r.start_date - v_anchor else 0 end);
  end loop;
  while v_changed loop
    v_pass := v_pass + 1;
    if v_pass > v_n + 1 then raise exception 'Some tasks wait on each other in a loop. Fix "Waits on" and try again'; end if;
    v_changed := false;
    for r in select c.id, (select max((es->>q.id::text)::int + q.dur) from pg_temp.cp_t q where q.id = any (c.preds)) m from pg_temp.cp_t c loop
      if r.m is not null and r.m > (es->>r.id::text)::int then
        es := es || jsonb_build_object(r.id::text, r.m); v_changed := true;
      end if;
    end loop;
  end loop;
  select max((es->>id::text)::int + dur) into v_end from pg_temp.cp_t;

  -- backward pass
  for r in select id from pg_temp.cp_t loop lf := lf || jsonb_build_object(r.id::text, v_end); end loop;
  v_changed := true; v_pass := 0;
  while v_changed loop
    v_pass := v_pass + 1;
    exit when v_pass > v_n + 1;
    v_changed := false;
    for r in select c.id, (select min((lf->>q.id::text)::int - q.dur) from pg_temp.cp_t q where c.id = any (q.preds)) m from pg_temp.cp_t c loop
      if r.m is not null and r.m < (lf->>r.id::text)::int then
        lf := lf || jsonb_build_object(r.id::text, r.m); v_changed := true;
      end if;
    end loop;
  end loop;

  select coalesce(jsonb_agg(jsonb_build_object(
           'id', c.id, 'title', c.title, 'is_done', c.done, 'days', c.dur, 'three_point', c.pert,
           'waits_on', to_jsonb(c.preds), 'assignees', to_jsonb(c.assignees), 'hours', c.est,
           'early_start', v_anchor + (es->>c.id::text)::int,
           'early_finish', v_anchor + (es->>c.id::text)::int + greatest(c.dur, 1) - 1,
           'late_start', v_anchor + (lf->>c.id::text)::int - c.dur,
           'late_finish', v_anchor + (lf->>c.id::text)::int - 1,
           'slack', (lf->>c.id::text)::int - c.dur - (es->>c.id::text)::int,
           'critical', not c.done and (lf->>c.id::text)::int - c.dur - (es->>c.id::text)::int = 0,
           'due_date', c.due_date,
           'misses_due', not c.done and c.due_date is not null and v_anchor + (es->>c.id::text)::int + greatest(c.dur, 1) - 1 > c.due_date)
         order by (es->>c.id::text)::int, c.title), '[]'::jsonb),
         coalesce(sum(c.variance) filter (where not c.done and (lf->>c.id::text)::int - c.dur = (es->>c.id::text)::int), 0),
         bool_or(c.pert and not c.done and (lf->>c.id::text)::int - c.dur = (es->>c.id::text)::int)
    into v_rows, v_var, v_has_pert
    from pg_temp.cp_t c;

  if p.end_date is not null and coalesce(v_has_pert, false) and v_var > 0 then
    v_target := (p.end_date - v_anchor) + 1;
    v_chance := round(100 * projects.cp_normal_cdf((v_target - v_end) / sqrt(v_var)));
  end if;

  return jsonb_build_object(
    'rows', v_rows, 'anchor', v_anchor, 'tasks', v_n,
    'plan_end', v_anchor + greatest(v_end, 1) - 1, 'project_end', p.end_date,
    'days_late', case when p.end_date is not null then greatest(0, (v_anchor + greatest(v_end, 1) - 1) - p.end_date) end,
    'finish_chance', v_chance,
    'why', concat_ws(' ',
      'Lengths come from three-point estimates where given, else start to due date, else estimated hours / 8, else 1 day.',
      'Tasks wait for everything in their "Waits on" list.',
      case when v_chance is not null then 'Finish chance uses the spread of three-point estimates on the critical path.' end));
end $$;

create or replace function projects.critical_path(p_tenant uuid, p_project uuid)
returns jsonb language plpgsql volatile security definer set search_path to '' as $$
begin
  perform projects.require_member(p_tenant);
  return projects.cp_compute(p_tenant, p_project)
    || jsonb_build_object('can_edit', projects.is_manager(p_tenant) or coalesce(projects.role_of(p_tenant), 'viewer') <> 'viewer');
end $$;

-- Save or clear (all nulls) a three-point estimate.
create or replace function projects.task_estimate_save(p_tenant uuid, p_task uuid, p_best numeric, p_likely numeric, p_worst numeric)
returns jsonb language plpgsql volatile security definer set search_path to '' as $$
begin
  perform projects.require_editor(p_tenant);
  if not exists (select 1 from projects.tasks where id = p_task and tenant_id = p_tenant) then raise exception 'Task not found'; end if;
  if p_best is null and p_likely is null and p_worst is null then
    delete from projects.task_estimates where task_id = p_task and tenant_id = p_tenant;
    return jsonb_build_object('success', true);
  end if;
  if p_best is null or p_likely is null or p_worst is null then raise exception 'Give best, likely and worst days, or clear all three'; end if;
  if p_best <= 0 or p_worst > 1000 then raise exception 'Use days from more than 0 up to 1,000'; end if;
  if not (p_best <= p_likely and p_likely <= p_worst) then raise exception 'Best must be no more than likely, and likely no more than worst'; end if;
  insert into projects.task_estimates (tenant_id, task_id, best_days, likely_days, worst_days, updated_by)
  values (p_tenant, p_task, p_best, p_likely, p_worst, auth.uid())
  on conflict (task_id) do update set best_days = excluded.best_days, likely_days = excluded.likely_days,
    worst_days = excluded.worst_days, updated_by = excluded.updated_by, updated_at = now();
  return jsonb_build_object('success', true);
end $$;

revoke all on function projects.cp_compute(uuid, uuid) from public, anon, authenticated;
revoke all on function projects.cp_normal_cdf(numeric), projects.critical_path(uuid, uuid),
  projects.task_estimate_save(uuid, uuid, numeric, numeric, numeric) from public, anon;
grant execute on function projects.cp_normal_cdf(numeric), projects.critical_path(uuid, uuid),
  projects.task_estimate_save(uuid, uuid, numeric, numeric, numeric) to authenticated;

create table if not exists projects.baselines (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  project_id uuid not null references projects.projects(id) on delete cascade,
  name text not null check (length(btrim(name)) between 1 and 120),
  note text check (note is null or length(note) <= 1000),
  project_end date,
  plan_end date,
  is_primary boolean not null default false,
  created_by uuid,
  created_at timestamptz not null default now()
);
create index if not exists baselines_project on projects.baselines (tenant_id, project_id, created_at desc);

create table if not exists projects.baseline_tasks (
  baseline_id uuid not null references projects.baselines(id) on delete cascade,
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  task_id uuid not null,
  title text not null,
  start_date date,
  due_date date,
  estimated_hours numeric,
  primary key (baseline_id, task_id)
);
create index if not exists baseline_tasks_tenant on projects.baseline_tasks (tenant_id);

alter table projects.baselines enable row level security;
alter table projects.baseline_tasks enable row level security;
revoke all on projects.baselines, projects.baseline_tasks from public, anon, authenticated;

create or replace function projects.baseline_save(p_tenant uuid, p_project uuid, p_name text, p_note text default null)
returns jsonb language plpgsql volatile security definer set search_path to '' as $$
declare v_id uuid; v_plan jsonb; p projects.projects;
begin
  perform projects.require_member(p_tenant);
  if not projects.is_manager(p_tenant) then raise exception 'Only managers can save a baseline' using errcode = '42501'; end if;
  select * into p from projects.projects where id = p_project and tenant_id = p_tenant;
  if not found then raise exception 'Project not found'; end if;
  if length(btrim(coalesce(p_name, ''))) = 0 then raise exception 'Give the baseline a name'; end if;
  if (select count(*) from projects.baselines where project_id = p_project and tenant_id = p_tenant) >= 20 then
    raise exception 'A project keeps up to 20 baselines. Delete an old one first';
  end if;
  begin
    v_plan := projects.cp_compute(p_tenant, p_project);
  exception when others then
    v_plan := '{}'::jsonb; -- a loop in "Waits on" must not stop the save; plan end is left empty
  end;
  insert into projects.baselines (tenant_id, project_id, name, note, project_end, plan_end, created_by)
  values (p_tenant, p_project, left(btrim(p_name), 120), nullif(left(btrim(coalesce(p_note, '')), 1000), ''),
          p.end_date, nullif(v_plan->>'plan_end', '')::date, auth.uid())
  returning id into v_id;
  insert into projects.baseline_tasks (baseline_id, tenant_id, task_id, title, start_date, due_date, estimated_hours)
  select v_id, p_tenant, k.id, k.title, k.start_date, k.due_date, k.estimated_hours
    from projects.tasks k where k.project_id = p_project and k.tenant_id = p_tenant;
  return jsonb_build_object('success', true, 'id', v_id);
end $$;

create or replace function projects.baseline_set_primary(p_tenant uuid, p_baseline uuid)
returns jsonb language plpgsql volatile security definer set search_path to '' as $$
declare v_project uuid;
begin
  perform projects.require_member(p_tenant);
  if not projects.is_manager(p_tenant) then raise exception 'Only managers can change baselines' using errcode = '42501'; end if;
  select project_id into v_project from projects.baselines where id = p_baseline and tenant_id = p_tenant;
  if v_project is null then raise exception 'Baseline not found'; end if;
  update projects.baselines set is_primary = (id = p_baseline) where project_id = v_project and tenant_id = p_tenant;
  return jsonb_build_object('success', true);
end $$;

create or replace function projects.baseline_delete(p_tenant uuid, p_baseline uuid)
returns jsonb language plpgsql volatile security definer set search_path to '' as $$
begin
  perform projects.require_member(p_tenant);
  if not projects.is_manager(p_tenant) then raise exception 'Only managers can delete a baseline' using errcode = '42501'; end if;
  delete from projects.baselines where id = p_baseline and tenant_id = p_tenant;
  if not found then raise exception 'Baseline not found'; end if;
  return jsonb_build_object('success', true);
end $$;

-- Baselines of a project, plus a comparison with one of them (p_baseline, else the primary, else the newest).
create or replace function projects.baseline_compare(p_tenant uuid, p_project uuid, p_baseline uuid default null)
returns jsonb language plpgsql volatile security definer set search_path to '' as $$
declare b projects.baselines; v_list jsonb; v_rows jsonb; v_plan jsonb; v_sum jsonb;
begin
  perform projects.require_member(p_tenant);
  if not exists (select 1 from projects.projects where id = p_project and tenant_id = p_tenant) then raise exception 'Project not found'; end if;
  select coalesce(jsonb_agg(jsonb_build_object('id', x.id, 'name', x.name, 'note', x.note, 'created_at', x.created_at,
           'is_primary', x.is_primary, 'project_end', x.project_end, 'plan_end', x.plan_end,
           'tasks', (select count(*) from projects.baseline_tasks t where t.baseline_id = x.id)) order by x.created_at desc), '[]'::jsonb)
    into v_list from projects.baselines x where x.project_id = p_project and x.tenant_id = p_tenant;

  select * into b from projects.baselines x
   where x.project_id = p_project and x.tenant_id = p_tenant and (p_baseline is null or x.id = p_baseline)
   order by (x.id = p_baseline) desc nulls last, x.is_primary desc, x.created_at desc limit 1;
  if not found then
    return jsonb_build_object('baselines', v_list, 'baseline', null, 'can_edit', projects.is_manager(p_tenant));
  end if;

  with cur as (
    select k.id, k.title, k.start_date, k.due_date, k.estimated_hours from projects.tasks k
     where k.project_id = p_project and k.tenant_id = p_tenant),
  bt as (select * from projects.baseline_tasks where baseline_id = b.id),
  j as (
    select coalesce(c.id, t.task_id) id, coalesce(c.title, t.title) title,
           t.start_date b_start, t.due_date b_due, t.estimated_hours b_hours,
           c.start_date c_start, c.due_date c_due, c.estimated_hours c_hours,
           case when t.task_id is null then 'added' when c.id is null then 'removed' else 'kept' end state
      from cur c full join bt t on t.task_id = c.id)
  select coalesce(jsonb_agg(jsonb_build_object('id', j.id, 'title', j.title, 'state', j.state,
           'baseline_start', j.b_start, 'baseline_due', j.b_due, 'baseline_hours', j.b_hours,
           'start_date', j.c_start, 'due_date', j.c_due, 'hours', j.c_hours,
           'slip_days', case when j.b_due is not null and j.c_due is not null then j.c_due - j.b_due end,
           'hours_change', case when j.b_hours is not null and j.c_hours is not null then j.c_hours - j.b_hours end)
           order by (j.state <> 'kept') desc, coalesce(j.c_due - j.b_due, 0) desc, j.title), '[]'::jsonb),
         jsonb_build_object(
           'slipped', count(*) filter (where j.c_due > j.b_due),
           'earlier', count(*) filter (where j.c_due < j.b_due),
           'added', count(*) filter (where j.state = 'added'),
           'removed', count(*) filter (where j.state = 'removed'),
           'worst_slip', coalesce(max(j.c_due - j.b_due), 0),
           'hours_then', coalesce(sum(j.b_hours), 0), 'hours_now', coalesce(sum(j.c_hours), 0))
    into v_rows, v_sum from j;

  begin
    v_plan := projects.cp_compute(p_tenant, p_project);
  exception when others then
    v_plan := '{}'::jsonb;
  end;

  return jsonb_build_object('baselines', v_list, 'can_edit', projects.is_manager(p_tenant),
    'baseline', jsonb_build_object('id', b.id, 'name', b.name, 'created_at', b.created_at, 'project_end', b.project_end, 'plan_end', b.plan_end),
    'rows', v_rows, 'summary', v_sum || jsonb_build_object(
      'plan_end_now', v_plan->'plan_end',
      'end_moved_days', case when b.plan_end is not null and nullif(v_plan->>'plan_end', '') is not null
                             then (v_plan->>'plan_end')::date - b.plan_end end));
end $$;

revoke all on function projects.baseline_save(uuid, uuid, text, text), projects.baseline_set_primary(uuid, uuid),
  projects.baseline_delete(uuid, uuid), projects.baseline_compare(uuid, uuid, uuid) from public, anon;
grant execute on function projects.baseline_save(uuid, uuid, text, text), projects.baseline_set_primary(uuid, uuid),
  projects.baseline_delete(uuid, uuid), projects.baseline_compare(uuid, uuid, uuid) to authenticated;

-- 3. Saves refused for having no "where" ----------------------------------------------------------------------------------

-- Changes one line of a function that is already live and stops if that line is not there exactly once
create or replace function pg_temp.patch(p_fn regprocedure, p_old text, p_new text) returns void language plpgsql as $$
declare d text := replace(pg_get_functiondef(p_fn), e'\r', '');
begin
  if position(p_new in d) > 0 then return; end if;
  if (length(d) - length(replace(d, p_old, ''))) <> length(p_old) then raise exception '% is not the version 9430 expects', p_fn; end if;
  execute replace(d, p_old, p_new);
end $$;

select pg_temp.patch('core.clone_company(uuid, text, text, text, text[])', 'DELETE FROM clone_map;', 'DELETE FROM clone_map WHERE true;');
select pg_temp.patch('distribution.admin_save_settings(jsonb)', 'updated_at = now();', 'updated_at = now() where true;');

-- 4. Sheet feeds and incoming bills with a limited key --------------------------------------------------------------------
-- These sit in planning, with the other server functions: calls without a sign-in can't reach the accounting schema, and should not.

create or replace function planning.sheet_feed_srv_serve(p_key text, p_token_hash text, p_ip text default null)
returns jsonb language plpgsql volatile security definer set search_path = '' as $$
begin
  perform einvoice.require_server(p_key, null);
  return accounting.sheet_feed_serve(p_token_hash, p_ip);
end $$;

-- One upload place per incoming file. The server asks for it with its key; storage then takes one file at exactly that path.
create table if not exists accounting.bill_inbox_slots (
  path text primary key,
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  ref text, -- which message and file this is, so a message sent again is not filed twice
  capture_id uuid, -- set once the file is in the inbox
  created_at timestamptz not null default now(),
  unique (tenant_id, ref)
);
alter table accounting.bill_inbox_slots enable row level security;
revoke all on accounting.bill_inbox_slots from public, anon, authenticated;

create or replace function planning.bill_inbox_slot_open(p_name text)
returns boolean language sql stable security definer set search_path = '' as $$
  select exists (select 1 from accounting.bill_inbox_slots s where s.path = p_name and s.capture_id is null and s.created_at > now() - interval '15 minutes')
     and not exists (select 1 from storage.objects o where o.bucket_id = 'bill-inbox' and o.name = p_name);
$$;

drop policy if exists bill_inbox_server_upload on storage.objects;
create policy bill_inbox_server_upload on storage.objects for insert to anon
  with check (bucket_id = 'bill-inbox' and planning.bill_inbox_slot_open(name));

-- Whose inbox: by the code in the email address, or by a phone number the company added
create or replace function planning.bill_inbox_srv_find(p_key text, p_token text default null, p_phone text default null)
returns uuid language plpgsql stable security definer set search_path = '' as $$
begin
  perform einvoice.require_server(p_key, null);
  if nullif(btrim(p_token), '') is not null then return accounting.bill_capture_srv_tenant_by_token(btrim(p_token)); end if;
  if nullif(btrim(p_phone), '') is not null then return accounting.bill_capture_srv_tenant_by_phone(p_phone); end if;
  return null;
end $$;

-- Null when this file of this message is already in the inbox
create or replace function planning.bill_inbox_srv_slot(p_key text, p_tenant uuid, p_name text, p_ref text)
returns text language plpgsql volatile security definer set search_path = '' as $$
declare v_path text;
begin
  perform einvoice.require_server(p_key, p_tenant);
  if coalesce(p_ref, '') !~ '^[0-9a-f]{64}$' then raise exception 'Name the message this file came in'; end if;
  if exists (select 1 from accounting.bill_inbox_slots where tenant_id = p_tenant and ref = p_ref and capture_id is not null) then return null; end if;
  if (select coalesce(sum((o.metadata->>'size')::bigint), 0) from storage.objects o
       where o.bucket_id = 'bill-inbox' and starts_with(o.name, p_tenant::text || '/')) >= 1073741824 then
    raise exception 'This company''s bill inbox is full';
  end if;
  delete from accounting.bill_inbox_slots where created_at < now() - case when capture_id is null then interval '1 day' else interval '30 days' end;
  v_path := p_tenant::text || '/' || gen_random_uuid() || '-'
    || coalesce(nullif(right(regexp_replace(coalesce(p_name, ''), '[^A-Za-z0-9._-]+', '-', 'g'), 80), ''), 'bill');
  insert into accounting.bill_inbox_slots as s (path, tenant_id, ref) values (v_path, p_tenant, p_ref)
    on conflict (tenant_id, ref) do update set path = excluded.path, created_at = now() where s.capture_id is null
    returning s.path into v_path;
  return case when found then v_path end;
end $$;

create or replace function planning.bill_inbox_srv_add(p_key text, p_tenant uuid, p_path text, p_name text, p_source text, p_sender text)
returns uuid language plpgsql volatile security definer set search_path = '' as $$
declare v_id uuid;
begin
  perform einvoice.require_server(p_key, p_tenant);
  perform 1 from accounting.bill_inbox_slots where path = p_path and tenant_id = p_tenant and capture_id is null for update;
  if not found then raise exception 'Ask for an upload place first'; end if;
  v_id := (accounting.bill_capture_srv_add(p_tenant, p_path, p_name, p_source, p_sender)->>'id')::uuid;
  update accounting.bill_inbox_slots set capture_id = v_id where path = p_path;
  return v_id;
end $$;

create or replace function planning.bill_inbox_srv_save(p_key text, p_tenant uuid, p_capture uuid, p_data jsonb, p_confidence jsonb, p_error text, p_kind text default 'bill')
returns void language plpgsql volatile security definer set search_path = '' as $$
begin
  perform einvoice.require_server(p_key, p_tenant);
  perform accounting.bill_capture_srv_save(p_tenant, p_capture, p_data, p_confidence, p_error);
  if p_kind = 'expense' then update accounting.bill_captures set kind = 'expense' where id = p_capture and tenant_id = p_tenant; end if;
end $$;

revoke all on function planning.sheet_feed_srv_serve(text, text, text), planning.bill_inbox_srv_find(text, text, text),
  planning.bill_inbox_srv_slot(text, uuid, text, text), planning.bill_inbox_srv_add(text, uuid, text, text, text, text),
  planning.bill_inbox_srv_save(text, uuid, uuid, jsonb, jsonb, text, text), planning.bill_inbox_slot_open(text) from public, authenticated;
grant execute on function planning.sheet_feed_srv_serve(text, text, text), planning.bill_inbox_srv_find(text, text, text),
  planning.bill_inbox_srv_slot(text, uuid, text, text), planning.bill_inbox_srv_add(text, uuid, text, text, text, text),
  planning.bill_inbox_srv_save(text, uuid, uuid, jsonb, jsonb, text, text), planning.bill_inbox_slot_open(text) to anon;

update sysadmin.server_keys k set scopes = k.scopes || array(select x from unnest(array['planning.sheet_feed_srv_', 'planning.bill_inbox_srv_']) x where x <> all (k.scopes))
 where k.name = 'automations';

-- Plans: the new calls and tables follow the lock of their module (9180). critical_path and baseline_compare stay off the list on purpose:
-- they save nothing, and the lock's read-only mode would refuse their working table, so a locked plan's preview would show an error.
insert into sysadmin.module_calls (schema_name, name, kind, modules)
select v.s, v.n, v.k, array[v.m] from (values
  ('hr', 'okr_overview', 'f', 'hr'), ('hr', 'okr_objective_save', 'f', 'hr'), ('hr', 'okr_objective_delete', 'f', 'hr'),
  ('hr', 'okr_key_result_save', 'f', 'hr'), ('hr', 'okr_key_result_delete', 'f', 'hr'),
  ('projects', 'wbs_tree', 'f', 'projects'), ('projects', 'wbs_set_parent', 'f', 'projects'),
  ('projects', 'task_estimate_save', 'f', 'projects'), ('projects', 'baseline_save', 'f', 'projects'), ('projects', 'baseline_set_primary', 'f', 'projects'),
  ('projects', 'baseline_delete', 'f', 'projects'),
  ('projects', 'baselines', 't', 'projects'), ('projects', 'baseline_tasks', 't', 'projects'), ('projects', 'task_estimates', 't', 'projects')) v(s, n, k, m)
 where not exists (select 1 from sysadmin.module_calls c where c.schema_name = v.s and c.name = v.n and c.kind = v.k);

notify pgrst, 'reload schema';
