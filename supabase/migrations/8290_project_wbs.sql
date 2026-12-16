-- 8290 Work breakdown (WBS) with roll-ups.
--
-- A project's tasks were a flat list per stage. This lets a task sit under another task (a "parent"), so a project
-- breaks down into deliverables, work packages and steps. Each line gets an outline number (1, 1.2, 1.2.3) and its
-- figures roll up: hours estimated and logged, tasks done, earliest start and latest due date across everything below it.
--
-- Reused: projects.tasks, projects.stages (is_done), projects.time_entries (task_id, hours, status),
-- projects.require_member, projects.is_manager, projects.role_of. One new column, no new tables. Rules only.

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
    select k.id, k.parent_task_id, k.title, k.start_date, k.due_date, coalesce(k.estimated_hours, 0) est,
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
  perform projects.require_member(p_tenant);
  if not (projects.is_manager(p_tenant) or coalesce(projects.role_of(p_tenant), 'viewer') <> 'viewer') then
    raise exception 'You can only view this project' using errcode = '42501';
  end if;
  select * into k from projects.tasks where id = p_task and tenant_id = p_tenant for update;
  if not found then raise exception 'Task not found'; end if;
  if p_parent is not null then
    if p_parent = p_task then raise exception 'A task cannot sit under itself'; end if;
    select * into v_par from projects.tasks where id = p_parent and tenant_id = p_tenant;
    if not found or v_par.project_id <> k.project_id then raise exception 'Pick a task from the same project'; end if;
    -- refuse loops: the new parent must not already sit somewhere under this task
    if exists (
      with recursive up as (
        select v_par.id id, v_par.parent_task_id par, 1 lvl
        union all
        select t.id, t.parent_task_id, up.lvl + 1 from projects.tasks t join up on t.id = up.par where up.lvl < 50)
      select 1 from up where up.id = p_task) then
      raise exception 'That would put the task under one of its own sub-tasks';
    end if;
  end if;
  update projects.tasks set parent_task_id = p_parent where id = p_task;
  return jsonb_build_object('success', true);
end $$;

revoke all on function projects.wbs_tree(uuid, uuid), projects.wbs_set_parent(uuid, uuid, uuid) from public, anon;
grant execute on function projects.wbs_tree(uuid, uuid), projects.wbs_set_parent(uuid, uuid, uuid) to authenticated;

notify pgrst, 'reload schema';
