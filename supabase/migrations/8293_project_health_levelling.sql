-- 8293 Project health score and resource levelling.
--
-- Health (every active project, up to 60): a 0-100 score built from plain rules, each with its reason ("Why?"):
--   forecast end after the project end date (8291 critical path)   -2 per day late, up to -30
--   open tasks past their due date                                -30 x share late, up to -30
--   hours logged beyond the hour budget                           -1 per % over, up to -20; -5 when 90%+ used
--   plan slipped against the main baseline (8292)                 -1 per day the forecast end moved, up to -15
--   nothing logged for 14+ days on an active project              -10
--   Bands: 80+ healthy, 60-79 watch, below 60 at risk.
-- Levelling (one project): spreads each open task's estimated hours evenly over its scheduled days (8291 early dates),
-- split between its assignees, and adds it up per person per week against their working week (projects.weekly_hours).
-- For an overloaded week it suggests moving tasks that have slack (not critical), by no more than their slack, so the
-- end date does not move. Applying a suggestion shifts the task's start and due dates; managers only.
-- Reused: 8291 projects.cp_compute, 8292 projects.baselines, projects.time_entries, projects.weekly_hours. Rules only.

create or replace function projects.health_one(p_tenant uuid, p_project uuid)
returns jsonb language plpgsql volatile security definer set search_path to '' as $$
declare
  p projects.projects; v_plan jsonb; v_score int := 100; v_why jsonb := '[]'; v_pen int;
  v_open int; v_late int; v_hours numeric; v_last date; v_base date; v_moved int;
begin
  select * into p from projects.projects where id = p_project and tenant_id = p_tenant;
  begin v_plan := projects.cp_compute(p_tenant, p_project); exception when others then v_plan := '{}'::jsonb; end;

  if coalesce((v_plan->>'days_late')::int, 0) > 0 then
    v_pen := least(30, 2 * (v_plan->>'days_late')::int); v_score := v_score - v_pen;
    v_why := v_why || jsonb_build_array(jsonb_build_object('points', -v_pen,
      'text', format('The schedule finishes %s days after the end date', v_plan->>'days_late')));
  end if;

  select count(*) filter (where not coalesce(s.is_done, false)),
         count(*) filter (where not coalesce(s.is_done, false) and k.due_date < current_date)
    into v_open, v_late
    from projects.tasks k left join projects.stages s on s.id = k.stage_id
   where k.project_id = p_project and k.tenant_id = p_tenant;
  if v_late > 0 then
    v_pen := least(30, ceil(30.0 * v_late / greatest(v_open, 1))::int); v_score := v_score - v_pen;
    v_why := v_why || jsonb_build_array(jsonb_build_object('points', -v_pen,
      'text', format('%s of %s open tasks are past their due date', v_late, v_open)));
  end if;

  select coalesce(sum(e.hours), 0), max(e.entry_date) into v_hours, v_last
    from projects.time_entries e where e.project_id = p_project and e.tenant_id = p_tenant and e.status <> 'rejected';
  if coalesce(p.budget_hours, 0) > 0 then
    if v_hours > p.budget_hours then
      v_pen := least(20, ceil(100 * (v_hours - p.budget_hours) / p.budget_hours)::int); v_score := v_score - v_pen;
      v_why := v_why || jsonb_build_array(jsonb_build_object('points', -v_pen,
        'text', format('%s hours logged against a budget of %s', round(v_hours, 1), p.budget_hours)));
    elsif v_hours >= 0.9 * p.budget_hours then
      v_score := v_score - 5;
      v_why := v_why || jsonb_build_array(jsonb_build_object('points', -5,
        'text', format('%s%% of the hour budget is used', round(100 * v_hours / p.budget_hours))));
    end if;
  end if;

  select b.plan_end into v_base from projects.baselines b
   where b.project_id = p_project and b.tenant_id = p_tenant order by b.is_primary desc, b.created_at desc limit 1;
  if v_base is not null and nullif(v_plan->>'plan_end', '') is not null then
    v_moved := (v_plan->>'plan_end')::date - v_base;
    if v_moved > 0 then
      v_pen := least(15, v_moved); v_score := v_score - v_pen;
      v_why := v_why || jsonb_build_array(jsonb_build_object('points', -v_pen,
        'text', format('The forecast end moved %s days since the baseline', v_moved)));
    end if;
  end if;

  if v_open > 0 and (v_last is null or v_last < current_date - 14) and coalesce(p.start_date, current_date) < current_date - 14 then
    v_score := v_score - 10;
    v_why := v_why || jsonb_build_array(jsonb_build_object('points', -10, 'text', 'No time logged in the last 14 days'));
  end if;

  v_score := greatest(0, v_score);
  return jsonb_build_object('id', p.id, 'name', p.name, 'number', p.number, 'score', v_score,
    'band', case when v_score >= 80 then 'healthy' when v_score >= 60 then 'watch' else 'at_risk' end,
    'open_tasks', v_open, 'late_tasks', v_late, 'plan_end', v_plan->'plan_end', 'end_date', p.end_date,
    'finish_chance', v_plan->'finish_chance', 'hours', v_hours, 'budget_hours', p.budget_hours,
    'why', case when jsonb_array_length(v_why) = 0 then jsonb_build_array(jsonb_build_object('points', 0, 'text', 'Nothing is pulling the score down')) else v_why end);
end $$;

create or replace function projects.health_board(p_tenant uuid)
returns jsonb language plpgsql volatile security definer set search_path to '' as $$
declare v_rows jsonb := '[]'; r record;
begin
  perform projects.require_member(p_tenant);
  for r in select id from projects.projects where tenant_id = p_tenant and status = 'active'
            order by end_date nulls last, created_at limit 60 loop
    v_rows := v_rows || jsonb_build_array(projects.health_one(p_tenant, r.id));
  end loop;
  return jsonb_build_object('rows', coalesce((select jsonb_agg(x order by (x->>'score')::int, x->>'name') from jsonb_array_elements(v_rows) x), '[]'::jsonb),
    'how', 'Starts at 100. Points come off for a late forecast end, overdue tasks, hours over budget, slip against the baseline and no recent time logged.');
end $$;

create or replace function projects.levelling(p_tenant uuid, p_project uuid)
returns jsonb language plpgsql volatile security definer set search_path to '' as $$
declare v_plan jsonb; v_load jsonb; v_moves jsonb;
begin
  perform projects.require_member(p_tenant);
  v_plan := projects.cp_compute(p_tenant, p_project);

  with t as (
    select (x->>'id')::uuid id, x->>'title' title, (x->>'early_start')::date es, (x->>'early_finish')::date ef,
           (x->>'slack')::int slack, (x->>'critical')::boolean crit, (x->>'hours')::numeric hours,
           array(select jsonb_array_elements_text(x->'assignees')) who
      from jsonb_array_elements(v_plan->'rows') x
     where not (x->>'is_done')::boolean and (x->>'hours')::numeric > 0 and jsonb_array_length(x->'assignees') > 0),
  d as (  -- hours per person per day
    select t.id, a.who, g::date day, t.hours / ((t.ef - t.es) + 1) / cardinality(t.who) h
      from t cross join lateral unnest(t.who) a(who) cross join lateral generate_series(t.es, t.ef, interval '1 day') g),
  w as (
    select d.who, date_trunc('week', d.day)::date wk, sum(d.h) h from d group by d.who, date_trunc('week', d.day)),
  cap as (
    select distinct w.who, coalesce(projects.weekly_hours(p_tenant, w.who::uuid), 40) cap from w),
  over as (
    select w.who, w.wk, round(w.h, 1) h, c.cap from w join cap c on c.who = w.who),
  hot as (select * from over where h > cap),
  mv as (  -- tasks with slack running in an overloaded week of one of their people
    select distinct on (t.id) t.id, t.title, hot.who, hot.wk, hot.h, hot.cap, t.slack,
           least(t.slack, greatest(1, (hot.wk + 7) - t.es)) days
      from hot join d on d.who = hot.who and date_trunc('week', d.day)::date = hot.wk
      join t on t.id = d.id
     where not t.crit and t.slack > 0
     order by t.id, hot.h - hot.cap desc)
  select (select coalesce(jsonb_agg(jsonb_build_object('user_id', o.who, 'week', o.wk, 'hours', o.h, 'capacity', o.cap,
                   'overloaded', o.h > o.cap) order by o.who, o.wk), '[]'::jsonb) from over o),
         (select coalesce(jsonb_agg(jsonb_build_object('task_id', m.id, 'title', m.title, 'user_id', m.who, 'week', m.wk,
                   'days', m.days, 'slack', m.slack,
                   'why', format('%s hours booked that week against %s available. This task has %s days of slack, so moving it %s days does not change the end date.',
                                 m.h, m.cap, m.slack, m.days)) order by m.wk), '[]'::jsonb) from mv m)
    into v_load, v_moves;

  return jsonb_build_object('load', v_load, 'moves', v_moves, 'plan_end', v_plan->'plan_end',
    'can_edit', projects.is_manager(p_tenant),
    'how', 'Each open task''s estimated hours are spread evenly over its scheduled days and split between the people on it.');
end $$;

-- Move a task later by p_days (start and due date), only within its slack.
create or replace function projects.levelling_apply(p_tenant uuid, p_task uuid, p_days int)
returns jsonb language plpgsql volatile security definer set search_path to '' as $$
declare k projects.tasks; v_plan jsonb; v_row jsonb;
begin
  perform projects.require_member(p_tenant);
  if not projects.is_manager(p_tenant) then raise exception 'Only managers can move tasks for levelling' using errcode = '42501'; end if;
  if p_days is null or p_days < 1 or p_days > 365 then raise exception 'Move by 1 to 365 days'; end if;
  select * into k from projects.tasks where id = p_task and tenant_id = p_tenant for update;
  if not found then raise exception 'Task not found'; end if;
  v_plan := projects.cp_compute(p_tenant, k.project_id);
  select x into v_row from jsonb_array_elements(v_plan->'rows') x where (x->>'id')::uuid = p_task;
  if v_row is null or (v_row->>'slack')::int < p_days then
    raise exception 'This task only has % days of slack; moving it further would push the end date', coalesce(v_row->>'slack', '0');
  end if;
  update projects.tasks
     set start_date = coalesce(start_date, (v_row->>'early_start')::date) + p_days,
         due_date = coalesce(due_date, (v_row->>'early_finish')::date) + p_days
   where id = p_task;
  return jsonb_build_object('success', true);
end $$;

revoke all on function projects.health_one(uuid, uuid) from public, anon, authenticated;
revoke all on function projects.health_board(uuid), projects.levelling(uuid, uuid), projects.levelling_apply(uuid, uuid, int) from public, anon;
grant execute on function projects.health_board(uuid), projects.levelling(uuid, uuid), projects.levelling_apply(uuid, uuid, int) to authenticated;

notify pgrst, 'reload schema';
