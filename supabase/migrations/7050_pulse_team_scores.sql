-- 7050: Pulse surveys, the missing parts (Workday HCM "employee listening" gap).
--
-- Already live (hr.survey_* from earlier waves): HR builds recurring surveys (repeat_weeks, rounds in a
-- series), scale/eNPS/choice/text questions, anonymous by default, staff answer from "Surveys for you",
-- results hidden below hr.survey_k() = 5 for the survey, each question, department and location, and a
-- trend over rounds. This migration adds only what was missing:
--   1. A team tag on each answer: the submitter's line manager, stamped only when that manager has at
--      least 5 active reports with a login. Smaller teams are never tagged, so a team score can never
--      narrow an answer down below 5 people. Like department/location, no person is stored.
--   2. hr.pulse_team: a manager sees their own team's scores per round (HR can pick any manager),
--      hidden when fewer than 5 of the team answered that round.
--   3. hr.pulse_actions: a manager logs what they will do about the scores, and marks it done.
--
-- NOT APPLIED. The parent session batches live applies.
-- Undo:
--   drop function if exists hr.pulse_action_set_status(uuid, uuid, text);
--   drop function if exists hr.pulse_action_save(uuid, jsonb);
--   drop function if exists hr.pulse_team(uuid, uuid);
--   drop function if exists hr.pulse_target(uuid, uuid);
--   drop table if exists hr.pulse_actions;
--   drop trigger if exists survey_response_team on hr.survey_responses;
--   drop function if exists hr.survey_response_team();
--   drop function if exists hr.pulse_team_size(uuid, uuid);
--   alter table hr.survey_responses drop column if exists team_manager_id;

alter table hr.survey_responses add column if not exists team_manager_id uuid references hr.employees(id) on delete set null;
create index if not exists survey_responses_team_idx on hr.survey_responses (survey_id, team_manager_id);

-- Active reports of a manager who could answer (they have a login).
create or replace function hr.pulse_team_size(p_tenant uuid, p_manager uuid)
returns integer language sql stable security definer set search_path = '' as $$
  select count(*)::int from hr.employees e
  where e.tenant_id = p_tenant and e.manager_id = p_manager and e.user_id is not null
    and (e.end_date is null or e.end_date >= current_date);
$$;

-- Stamps the submitter's manager on a new response, only for teams of 5 or more. Runs inside
-- hr.survey_submit, so auth.uid() is the person answering even when user_id has been blanked.
create or replace function hr.survey_response_team()
returns trigger language plpgsql security definer set search_path = '' as $$
declare v_mgr uuid;
begin
  new.team_manager_id := null;
  select e.manager_id into v_mgr from hr.employees e
  where e.tenant_id = new.tenant_id and e.user_id = auth.uid() and (e.end_date is null or e.end_date >= current_date)
  order by e.updated_at desc nulls last limit 1;
  if v_mgr is not null and hr.pulse_team_size(new.tenant_id, v_mgr) >= hr.survey_k() then
    new.team_manager_id := v_mgr;
  end if;
  return new;
end $$;

drop trigger if exists survey_response_team on hr.survey_responses;
create trigger survey_response_team before insert on hr.survey_responses
  for each row execute function hr.survey_response_team();

-- Actions a manager commits to after reading their team's pulse.
create table if not exists hr.pulse_actions (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  manager_id uuid not null references hr.employees(id) on delete cascade,
  survey_id uuid references hr.surveys(id) on delete set null,
  body text not null check (length(btrim(body)) between 1 and 1000),
  due_on date,
  status text not null default 'open' check (status in ('open', 'done')),
  created_by uuid default auth.uid(),
  created_at timestamptz not null default now(),
  done_at timestamptz
);
create index if not exists pulse_actions_manager_idx on hr.pulse_actions (tenant_id, manager_id, created_at desc);
alter table hr.pulse_actions enable row level security;
revoke all on hr.pulse_actions from anon, authenticated;
-- No policies: reached only through the functions below.

-- Which manager the caller may look at: their own staff record, or any manager if HR.
create or replace function hr.pulse_target(p_tenant uuid, p_manager uuid)
returns uuid language plpgsql stable security definer set search_path = '' as $$
declare v_me uuid;
begin
  if not hr.is_member(p_tenant) then raise exception 'You are not a member of this workspace' using errcode = '42501'; end if;
  select id into v_me from hr.employees where tenant_id = p_tenant and user_id = auth.uid()
    and (end_date is null or end_date >= current_date) limit 1;
  if p_manager is not null and p_manager is distinct from v_me then
    if not hr.is_manager(p_tenant) then raise exception 'Only HR can open another manager''s team' using errcode = '42501'; end if;
    if not exists (select 1 from hr.employees where id = p_manager and tenant_id = p_tenant) then raise exception 'Manager not found'; end if;
    return p_manager;
  end if;
  return v_me;
end $$;

create or replace function hr.pulse_team(p_tenant uuid, p_manager uuid default null)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare v_target uuid; v_k int := hr.survey_k(); v_hr boolean;
begin
  v_target := hr.pulse_target(p_tenant, p_manager);
  v_hr := hr.is_manager(p_tenant);
  return jsonb_build_object(
    'k', v_k, 'is_hr', v_hr,
    'manager', (select jsonb_build_object('id', e.id, 'name', concat_ws(' ', e.first_name, e.last_name)) from hr.employees e where e.id = v_target),
    'team_size', case when v_target is null then 0 else hr.pulse_team_size(p_tenant, v_target) end,
    'rounds', coalesce((
      select jsonb_agg(x.j order by x.opens_on desc, x.round desc) from (
        select s.opens_on, s.round, case when t.n >= v_k then jsonb_build_object(
            'id', s.id, 'series_id', s.series_id, 'title', s.title, 'round', s.round, 'opens_on', s.opens_on, 'closes_on', s.closes_on,
            'state', hr.survey_state(s), 'hidden', false, 'responses', t.n,
            'favourable', (select case when count(*) >= v_k then round(100.0 * count(*) filter (where a.score >= 4) / count(*)) end
                           from hr.survey_answers a join hr.survey_questions q on q.id = a.question_id
                           join hr.survey_responses r on r.id = a.response_id
                           where r.survey_id = s.id and r.team_manager_id = v_target and q.kind = 'scale' and a.score is not null),
            'enps', hr.survey_enps((select array_agg(a.score) from hr.survey_answers a join hr.survey_responses r on r.id = a.response_id
                           where r.survey_id = s.id and r.team_manager_id = v_target and a.score is not null
                             and a.question_id = (select q.id from hr.survey_questions q where q.survey_id = s.id and q.kind = 'enps' order by q.position limit 1))),
            'questions', coalesce((select jsonb_agg(jsonb_build_object('id', z.id, 'body', z.body, 'average', z.avg) order by z.position) from (
                select q.id, q.body, q.position, case when count(a.score) >= v_k then round(avg(a.score), 2) end as avg
                from hr.survey_questions q
                left join hr.survey_answers a on a.question_id = q.id and a.score is not null
                  and a.response_id in (select r.id from hr.survey_responses r where r.survey_id = s.id and r.team_manager_id = v_target)
                where q.survey_id = s.id and q.kind = 'scale' group by q.id) z), '[]'::jsonb))
          else jsonb_build_object('id', s.id, 'series_id', s.series_id, 'title', s.title, 'round', s.round, 'opens_on', s.opens_on,
            'closes_on', s.closes_on, 'state', hr.survey_state(s), 'hidden', true) end as j
        from hr.surveys s
        cross join lateral (select count(*)::int as n from hr.survey_responses r where r.survey_id = s.id and r.team_manager_id = v_target) t
        where s.tenant_id = p_tenant and s.status <> 'draft' and v_target is not null
        order by s.opens_on desc limit 24) x), '[]'::jsonb),
    'actions', coalesce((select jsonb_agg(jsonb_build_object('id', a.id, 'body', a.body, 'due_on', a.due_on, 'status', a.status,
        'survey_id', a.survey_id, 'survey', (select s.title || ' #' || s.round from hr.surveys s where s.id = a.survey_id),
        'created_at', a.created_at, 'done_at', a.done_at) order by a.status, a.created_at desc)
      from hr.pulse_actions a where a.tenant_id = p_tenant and a.manager_id = v_target), '[]'::jsonb),
    'managers', case when v_hr then (select coalesce(jsonb_agg(jsonb_build_object('id', m.id, 'name', concat_ws(' ', m.first_name, m.last_name),
        'reports', hr.pulse_team_size(p_tenant, m.id)) order by m.first_name, m.last_name), '[]'::jsonb)
      from hr.employees m where m.tenant_id = p_tenant and (m.end_date is null or m.end_date >= current_date)
        and exists (select 1 from hr.employees c where c.manager_id = m.id and (c.end_date is null or c.end_date >= current_date)))
      else '[]'::jsonb end);
end $$;

-- Log an action for a team. Only the manager of that team, or HR, may do it.
create or replace function hr.pulse_action_save(p_tenant uuid, p_data jsonb)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_target uuid; v_body text := nullif(btrim(p_data->>'body'), ''); v_survey uuid := nullif(p_data->>'survey_id', '')::uuid; v_id uuid;
begin
  v_target := hr.pulse_target(p_tenant, nullif(p_data->>'manager_id', '')::uuid);
  if v_target is null then raise exception 'Your login is not linked to a staff record'; end if;
  if v_body is null then raise exception 'Say what you will do'; end if;
  if length(v_body) > 1000 then raise exception 'Keep it under 1,000 characters'; end if;
  if v_survey is not null and not exists (select 1 from hr.surveys where id = v_survey and tenant_id = p_tenant) then
    raise exception 'That survey was not found'; end if;
  insert into hr.pulse_actions (tenant_id, manager_id, survey_id, body, due_on)
    values (p_tenant, v_target, v_survey, v_body, nullif(p_data->>'due_on', '')::date)
    returning id into v_id;
  return jsonb_build_object('id', v_id);
end $$;

create or replace function hr.pulse_action_set_status(p_tenant uuid, p_id uuid, p_status text)
returns void language plpgsql security definer set search_path = '' as $$
declare v_mgr uuid;
begin
  if p_status not in ('open', 'done') then raise exception 'Status must be open or done'; end if;
  select manager_id into v_mgr from hr.pulse_actions where id = p_id and tenant_id = p_tenant;
  if v_mgr is null then raise exception 'That action was not found'; end if;
  perform hr.pulse_target(p_tenant, v_mgr);  -- raises unless caller is that manager or HR
  update hr.pulse_actions set status = p_status, done_at = case when p_status = 'done' then now() end where id = p_id;
end $$;

revoke all on function hr.pulse_team_size(uuid, uuid), hr.survey_response_team(), hr.pulse_target(uuid, uuid) from public, anon, authenticated;
revoke all on function hr.pulse_team(uuid, uuid), hr.pulse_action_save(uuid, jsonb), hr.pulse_action_set_status(uuid, uuid, text) from public, anon;
grant execute on function hr.pulse_team(uuid, uuid), hr.pulse_action_save(uuid, jsonb), hr.pulse_action_set_status(uuid, uuid, text) to authenticated;

notify pgrst, 'reload schema';
