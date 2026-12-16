-- 8292 Project baselines.
--
-- A baseline is a saved copy of the plan (each task's start, due date and estimated hours, plus the project end date)
-- taken when the plan is agreed. Later the live plan is compared with it: which tasks slipped, by how many days, which
-- were added since, which were removed, and how far the forecast end (8291 critical path) has moved.
-- Up to 20 baselines per project; one can be marked as the one to compare with by default (the newest otherwise).
-- Saving and deleting baselines is for managers (projects.is_manager); every member can view and compare.

create table if not exists projects.baselines (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null,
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
  tenant_id uuid not null,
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
drop policy if exists baselines_read on projects.baselines;
create policy baselines_read on projects.baselines for select to authenticated
  using (tenant_id in (select m.tenant_id from public.tenant_members m where m.user_id = auth.uid()));
drop policy if exists baseline_tasks_read on projects.baseline_tasks;
create policy baseline_tasks_read on projects.baseline_tasks for select to authenticated
  using (tenant_id in (select m.tenant_id from public.tenant_members m where m.user_id = auth.uid()));
revoke all on projects.baselines, projects.baseline_tasks from public, anon;
grant select on projects.baselines, projects.baseline_tasks to authenticated;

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

notify pgrst, 'reload schema';
