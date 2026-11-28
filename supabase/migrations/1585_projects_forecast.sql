-- 1585: Project forecast ("where is this heading?").
-- projects.stats already says whether a project is over budget or behind today. This adds the
-- forward look: at the pace of the last 28 days, when does the hour or money budget run out, what
-- will be used by the end date, and when will the open tasks be finished. Plain arithmetic on time
-- entries and finished tasks; rules only, no AI, no made-up confidence scores.
-- Rebuilt from the Nov 26 "APE autopilot" draft (1611-1617), which made a second projects schema,
-- hard-coded "AI confidence" numbers and let any caller read any company's projects.
-- Additive only: one new read-only function. Undo: supabase/rollback/1585_projects_forecast_down.sql

create or replace function projects.forecast(p_tenant uuid, p_project uuid)
returns jsonb
language plpgsql
stable security definer
set search_path to ''
as $$
declare
  my_role text := projects.require_member(p_tenant);
  p projects.projects := projects.get_project(p_tenant, p_project);
  window_days integer := 28;
  first_day date;
  days integer;
  logged numeric;
  spent numeric;
  recent_hours numeric;
  recent_spend numeric;
  open_tasks integer;
  done_recent integer;
  days_to_end integer;
  hour_pace numeric;
  money_pace numeric;
  task_pace numeric;
  hours_out date;
  money_out date;
  finish date;
  hours_at_end numeric;
  money_at_end numeric;
  notes text[] := '{}';
begin
  if p.status not in ('planned', 'active', 'on_hold') then
    return jsonb_build_object('open', false);
  end if;

  select coalesce(sum(e.hours), 0), coalesce(sum(e.hours * coalesce(e.rate, 0)), 0),
         coalesce(sum(e.hours) filter (where e.entry_date > current_date - window_days and e.entry_date <= current_date), 0),
         coalesce(sum(e.hours * coalesce(e.rate, 0)) filter (where e.entry_date > current_date - window_days and e.entry_date <= current_date), 0),
         min(e.entry_date)
    into logged, spent, recent_hours, recent_spend, first_day
    from projects.time_entries e
   where e.project_id = p.id;

  select count(*) filter (where not s.is_done),
         count(*) filter (where s.is_done and k.done_at::date > current_date - window_days)
    into open_tasks, done_recent
    from projects.tasks k join projects.stages s on s.id = k.stage_id
   where k.project_id = p.id;

  -- A young project is measured over the days it has actually run, not a full 28.
  first_day := least(coalesce(first_day, current_date), coalesce(p.start_date, current_date), (p.created_at)::date);
  days := greatest(1, least(window_days, current_date - first_day + 1));
  days_to_end := case when p.end_date is not null then p.end_date - current_date end;

  hour_pace := recent_hours / days;
  money_pace := recent_spend / days;
  task_pace := done_recent::numeric / days;

  if coalesce(p.budget_hours, 0) > 0 and hour_pace > 0 and logged < p.budget_hours then
    hours_out := current_date + ceil((p.budget_hours - logged) / hour_pace)::integer;
  end if;
  if coalesce(p.budget_amount, 0) > 0 and money_pace > 0 and spent < p.budget_amount then
    money_out := current_date + ceil((p.budget_amount - spent) / money_pace)::integer;
  end if;
  if days_to_end is not null and days_to_end > 0 then
    hours_at_end := round(logged + hour_pace * days_to_end, 1);
    money_at_end := round(spent + money_pace * days_to_end, 2);
  end if;
  if open_tasks > 0 and task_pace > 0 then
    finish := current_date + ceil(open_tasks / task_pace)::integer;
  end if;

  if hours_out is not null and (p.end_date is null or hours_out < p.end_date) then
    notes := array_append(notes, 'At this pace the hour budget runs out on ' || to_char(hours_out, 'FMDD Mon YYYY')
      || case when p.end_date is not null then ', ' || (p.end_date - hours_out) || ' days before the end date' else '' end);
  end if;
  if money_out is not null and (p.end_date is null or money_out < p.end_date) then
    notes := array_append(notes, 'At this pace the money budget runs out on ' || to_char(money_out, 'FMDD Mon YYYY')
      || case when p.end_date is not null then ', ' || (p.end_date - money_out) || ' days before the end date' else '' end);
  end if;
  if finish is not null and p.end_date is not null and finish > p.end_date then
    notes := array_append(notes, 'At the rate tasks are being finished, the open tasks finish on ' || to_char(finish, 'FMDD Mon YYYY')
      || ', ' || (finish - p.end_date) || ' days after the end date');
  end if;
  if open_tasks > 0 and task_pace = 0 and done_recent = 0 and days >= 14 then
    notes := array_append(notes, 'No task has been finished in the last ' || days || ' days');
  end if;

  return jsonb_build_object(
    'open', true,
    'window_days', days,
    'enough_data', recent_hours > 0 or done_recent > 0,
    'end_date', p.end_date,
    'days_to_end', days_to_end,
    'hours', jsonb_build_object('logged', logged, 'budget', p.budget_hours, 'per_week', round(hour_pace * 7, 1),
      'runs_out_on', hours_out, 'at_end_date', hours_at_end),
    'money', jsonb_build_object('spent', round(spent, 2), 'budget', p.budget_amount, 'per_week', round(money_pace * 7, 2),
      'runs_out_on', money_out, 'at_end_date', money_at_end),
    'tasks', jsonb_build_object('open', open_tasks, 'done_recently', done_recent, 'per_week', round(task_pace * 7, 1),
      'finish_on', finish),
    'warnings', to_jsonb(notes));
end;
$$;

revoke all on function projects.forecast(uuid, uuid) from public, anon;
grant execute on function projects.forecast(uuid, uuid) to authenticated;

notify pgrst, 'reload schema';
