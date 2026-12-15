-- 8291 Critical path and three-point (PERT) estimates.
--
-- Uses the "Waits on" links tasks already have (projects.tasks.blocked_by) to work out, for every open task:
--   length     working days: a three-point estimate when one is given ((best + 4 x likely + worst) / 6, rounded up),
--              else the days between its start and due date, else its estimated hours / 8, else 1 day
--   earliest start/finish   a forward pass from today (or the project start, if later), after everything it waits on
--   latest start/finish     a backward pass from the plan end, the latest it can slip without moving the end
--   slack      latest start - earliest start. Slack 0 = on the critical path: any delay moves the end date.
-- Done tasks count as finished (length 0). The plan end is compared with the project's own end date.
-- With three-point estimates on critical tasks, the chance of finishing by the project end date is the normal
-- approximation used by PERT: z = (end date - plan end) / sqrt(sum of critical variances), variance = ((worst - best)/6)^2.
-- Days are calendar days (no holiday calendar). A loop in "Waits on" is reported, not guessed around.
--
-- New table: projects.task_estimates (best / likely / worst days per task). Rules only.

create table if not exists projects.task_estimates (
  tenant_id uuid not null,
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
drop policy if exists task_estimates_read on projects.task_estimates;
create policy task_estimates_read on projects.task_estimates for select to authenticated
  using (tenant_id in (select m.tenant_id from public.tenant_members m where m.user_id = auth.uid()));
revoke all on projects.task_estimates from public, anon;
grant select on projects.task_estimates to authenticated;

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
  perform projects.require_member(p_tenant);
  if not (projects.is_manager(p_tenant) or coalesce(projects.role_of(p_tenant), 'viewer') <> 'viewer') then
    raise exception 'You can only view this project' using errcode = '42501';
  end if;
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

notify pgrst, 'reload schema';
