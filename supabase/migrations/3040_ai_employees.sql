-- 3040: AI employees and one human + AI workforce view.
-- Each company can give any of its agents (the 7 AI team agents in core.ai_agents, or the planning agents
-- behind Brain -> Agents) an employee record: a name clearly marked AI, department, job title, manager
-- (a person or another AI employee), goals, and a status. Pausing or stopping writes to the SAME switches the
-- agents already obey (core.ai_agent_settings, brain.agent_policies, planning.agent_settings), so it really
-- stops the agent. Performance comes only from the agents' own records (proposals, decisions, outcomes,
-- blocks, runs, metered AI cost). There is no score that compares people with AI, and nothing here makes or
-- suggests decisions about people's jobs.
-- People can take over an AI employee's pending item (hand-off) and give it back.
-- Additive only: two new tables and new functions. Undo: supabase/rollback/3040_ai_employees_down.sql

create table if not exists core.ai_employees (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  agent_kind text not null check (agent_kind in ('team', 'planning')),
  agent text not null check (length(agent) between 1 and 40),
  display_name text not null check (length(btrim(display_name)) between 1 and 80),
  job_title text check (length(job_title) <= 80),
  department_id uuid references hr.departments(id) on delete set null,
  manager_employee_id uuid references hr.employees(id) on delete set null,
  manager_ai_id uuid references core.ai_employees(id) on delete set null,
  may_execute boolean not null default false,
  goal text check (length(goal) <= 300),
  target_per_month integer check (target_per_month between 1 and 10000),
  quality_min_pct integer check (quality_min_pct between 1 and 100),
  cost_cap_usd numeric check (cost_cap_usd >= 0 and cost_cap_usd <= 1000000),
  cost_features text[] not null default '{}' check (cardinality(cost_features) <= 10),
  status text not null default 'active' check (status in ('active', 'paused', 'stopped')),
  status_changed_by uuid,
  status_changed_at timestamptz,
  created_by uuid,
  created_at timestamptz not null default now(),
  updated_by uuid,
  updated_at timestamptz not null default now(),
  check (manager_employee_id is null or manager_ai_id is null),
  check (manager_ai_id is distinct from id),
  unique (tenant_id, agent_kind, agent)
);
create index if not exists ai_employees_dept_idx on core.ai_employees (department_id);
create index if not exists ai_employees_mgr_emp_idx on core.ai_employees (manager_employee_id);
create index if not exists ai_employees_mgr_ai_idx on core.ai_employees (manager_ai_id);

create table if not exists core.ai_handoffs (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  ai_employee_id uuid not null references core.ai_employees(id) on delete cascade,
  item_type text not null check (item_type in ('output', 'planning')),
  item_id uuid not null,
  item_title text not null check (length(item_title) <= 200),
  to_employee_id uuid not null references hr.employees(id) on delete cascade,
  status text not null default 'with_person' check (status in ('with_person', 'returned', 'done')),
  note text check (length(note) <= 1000),
  handed_by uuid,
  handed_at timestamptz not null default now(),
  finished_by uuid,
  finished_at timestamptz,
  finish_note text check (length(finish_note) <= 1000)
);
create unique index if not exists ai_handoffs_one_open on core.ai_handoffs (tenant_id, item_type, item_id) where status = 'with_person';
create index if not exists ai_handoffs_emp_idx on core.ai_handoffs (ai_employee_id, status);
create index if not exists ai_handoffs_to_idx on core.ai_handoffs (to_employee_id, status);

-- Read and written only through the functions below.
alter table core.ai_employees enable row level security;
alter table core.ai_handoffs enable row level security;
revoke all on core.ai_employees, core.ai_handoffs from public, anon, authenticated;

-- ---------- internal helpers (not callable by users) ----------

-- Plain name of an agent, as the Agents and AI team pages show it.
create or replace function core.ai_agent_label(p_kind text, p_agent text)
returns text language sql stable security definer set search_path to '' as $$
  select case when p_kind = 'team' then (select a.name from core.ai_agents a where a.code = p_agent)
  else coalesce((select r.name from planning.agent_registry r where r.key = p_agent), case p_agent
    when 'collections' then 'Collections' when 'purchasing' then 'Purchasing' when 'banking' then 'Bank matching'
    when 'triage' then 'Ticket triage' when 'bills' then 'Supplier bills' when 'expenses' then 'Expense claims'
    when 'payroll' then 'Payroll check' when 'credit' then 'Customer credit' when 'stock' then 'Stock balancing'
    when 'chase' then 'Late deliveries' when 'renewals' then 'Contract renewals' when 'season' then 'Seasonal buying'
    when 'ship' then 'Late shipments' when 'winback' then 'Quiet customers' when 'margin' then 'Margin leaks'
    when 'billcheck' then 'Bill check' when 'prepay' then 'Payments at risk' when 'markdown' then 'Slow stock'
    when 'payready' then 'Payroll readiness' when 'cashwatch' then 'Cash shortfall' when 'quotes' then 'Cold quotes'
    when 'close' then 'Month-end close' when 'cash' then 'Cash' else initcap(p_agent) end) end;
$$;

create or replace function core.ai_agent_exists(p_kind text, p_agent text)
returns boolean language sql stable security definer set search_path to '' as $$
  select case p_kind when 'team' then exists (select 1 from core.ai_agents a where a.code = p_agent)
    when 'planning' then p_agent = any (planning.agent_keys(true)) else false end;
$$;

-- What the agent's own switches say right now: active, paused or stopped.
create or replace function core.ai_agent_state(p_tenant uuid, p_kind text, p_agent text)
returns text language plpgsql stable security definer set search_path to '' as $$
declare s core.ai_agent_settings; pol brain.agent_policies; ps planning.agent_settings;
begin
  select * into pol from brain.agent_policies where tenant_id = p_tenant and agent = p_agent;
  if p_kind = 'team' then
    select * into s from core.ai_agent_settings where tenant_id = p_tenant and agent = p_agent;
    if coalesce(s.mode, 'suggest') = 'off' or coalesce(pol.mode, 'suggest') = 'off' then return 'stopped'; end if;
    if coalesce(s.paused, false) or coalesce(pol.paused, false) then return 'paused'; end if;
    return 'active';
  end if;
  ps := planning.agent_setting(p_tenant, p_agent);
  if not coalesce(ps.enabled, true) or coalesce(pol.mode, 'suggest') = 'off' then return 'stopped'; end if;
  if coalesce(pol.paused, false) then return 'paused'; end if;
  return 'active';
end;
$$;

-- Items the agent prepared that still wait for a decision (one row per item).
create or replace function core.ai_employee_items(p_tenant uuid, p_kind text, p_agent text)
returns table (item_type text, item_id uuid, title text, created_at timestamptz, link text)
language sql stable security definer set search_path to '' as $$
  select 'output'::text, o.id, o.title, o.created_at, coalesce(o.link, '/dashboard/workforce-ai')
  from core.ai_agent_outputs o left join brain.proposals b on b.id = o.brain_proposal_id
  where p_kind = 'team' and o.tenant_id = p_tenant and o.agent = p_agent
    and case when o.brain_proposal_id is null then o.status = 'open' else b.status in ('pending', 'changes_requested') end
  union all
  select 'planning'::text, p.id, p.title, p.created_at, '/dashboard/brain/agents'
  from planning.agent_proposals p
  where p_kind = 'planning' and p.tenant_id = p_tenant and p.agent = p_agent and p.status = 'pending';
$$;

-- Open work a person holds, from the places work is assigned to a login, plus AI items handed to them.
create or replace function core.ai_person_open(p_tenant uuid, p_employee uuid, p_user uuid)
returns jsonb language sql stable security definer set search_path to '' as $$
  select jsonb_build_object(
    'hr_tasks', (select count(*) from hr.employee_tasks t where t.tenant_id = p_tenant and p_user is not null and t.owner_id = p_user and t.done_at is null),
    'close_tasks', (select count(*) from accounting.close_tasks t where t.tenant_id = p_tenant and p_user is not null and t.owner_id = p_user and t.status = 'open'),
    'tickets', (select count(*) from chat.tickets t where t.tenant_id = p_tenant and p_user is not null and t.assigned_to = p_user
                  and t.status not in ('solved', 'closed') and t.merged_into is null),
    'project_tasks', (select count(*) from workspace.tasks t where t.tenant_id = p_tenant and p_user is not null and t.assigned_to = p_user
                  and t.completed_date is null and lower(coalesce(t.status, '')) not in ('done', 'completed', 'cancelled', 'closed')),
    'from_ai', (select count(*) from core.ai_handoffs h where h.tenant_id = p_tenant and h.to_employee_id = p_employee and h.status = 'with_person'));
$$;

revoke all on function core.ai_agent_label(text, text), core.ai_agent_exists(text, text), core.ai_agent_state(uuid, text, text),
  core.ai_employee_items(uuid, text, text), core.ai_person_open(uuid, uuid, uuid) from public, anon, authenticated;

-- ---------- the workforce view: people and AI employees together ----------

create or replace function core.ai_workforce_people(p_tenant uuid)
returns json language plpgsql stable security definer set search_path to '' as $$
declare v_role text := core.ai_role(p_tenant); v_mgr boolean;
begin
  perform accounting.require_member(p_tenant);
  v_mgr := v_role in ('owner', 'admin');
  return (
    with people as (
      select e.id, btrim(coalesce(e.first_name, '') || ' ' || coalesce(e.last_name, '')) as name, e.job_title, e.department_id,
        e.manager_id, e.user_id,
        case when v_mgr then core.ai_person_open(p_tenant, e.id, e.user_id) end as open
      from hr.employees e
      where e.tenant_id = p_tenant and (e.end_date is null or e.end_date >= current_date)
      order by e.first_name, e.last_name limit 2000
    ), ais as (
      select a.*, core.ai_agent_label(a.agent_kind, a.agent) as agent_name, core.ai_agent_state(p_tenant, a.agent_kind, a.agent) as state,
        (select count(*) from core.ai_employee_items(p_tenant, a.agent_kind, a.agent) i
          where not exists (select 1 from core.ai_handoffs h where h.tenant_id = p_tenant and h.item_type = i.item_type and h.item_id = i.item_id and h.status = 'with_person')) as open,
        (select count(*) from core.ai_handoffs h where h.ai_employee_id = a.id and h.status = 'with_person') as with_people
      from core.ai_employees a where a.tenant_id = p_tenant
    ), depts as (
      select d.id, d.name from hr.departments d where d.tenant_id = p_tenant
    )
    select json_build_object(
      'manager', v_mgr,
      'departments', coalesce((select json_agg(json_build_object('id', d.id, 'name', d.name) order by d.name) from depts d), '[]'),
      'people', coalesce((select json_agg(json_build_object('id', p.id, 'name', nullif(p.name, ''), 'job_title', p.job_title,
          'department_id', p.department_id, 'manager_id', p.manager_id, 'has_login', p.user_id is not null,
          'open', case when p.open is null then null else (select sum(v::int) from jsonb_each_text(p.open) x(k, v)) end,
          'open_detail', p.open)) from people p), '[]'),
      'ai', coalesce((select json_agg(json_build_object('id', a.id, 'kind', a.agent_kind, 'agent', a.agent, 'agent_name', a.agent_name,
          'display_name', a.display_name, 'job_title', a.job_title, 'department_id', a.department_id,
          'manager_employee_id', a.manager_employee_id, 'manager_ai_id', a.manager_ai_id, 'status', a.status, 'state', a.state,
          'open', a.open, 'with_people', a.with_people, 'goal', a.goal) order by a.display_name) from ais a), '[]'),
      'catalog', (select json_agg(json_build_object('kind', c.kind, 'agent', c.agent, 'name', core.ai_agent_label(c.kind, c.agent),
          'hired', exists (select 1 from core.ai_employees a where a.tenant_id = p_tenant and a.agent_kind = c.kind and a.agent = c.agent))
          order by c.kind desc, c.agent)
        from (select 'team'::text as kind, a.code as agent from core.ai_agents a
              union all select 'planning', k from unnest(planning.agent_keys(true)) k) c),
      'capacity', coalesce((select json_agg(x order by x.name nulls last) from (
          select d.id as department_id, d.name,
            (select count(*) from people p where p.department_id is not distinct from d.id) as people,
            (select count(*) from ais a where a.department_id is not distinct from d.id) as ai,
            case when v_mgr then (select coalesce(sum((select sum(v::int) from jsonb_each_text(p.open) x(k, v))), 0) from people p where p.department_id is not distinct from d.id) end as open_people,
            (select coalesce(sum(a.open), 0) from ais a where a.department_id is not distinct from d.id) as open_ai
          from (select id, name from depts union all select null::uuid, null::text) d) x
          where x.people > 0 or x.ai > 0), '[]'))
  );
end;
$$;

-- ---------- one AI employee: record, access, goals, performance, pending items ----------

create or replace function core.ai_employee_profile(p_tenant uuid, p_id uuid, p_days integer default 90)
returns json language plpgsql stable security definer set search_path to '' as $$
declare
  e core.ai_employees; v_mgr boolean; v_days int := least(greatest(coalesce(p_days, 90), 7), 365);
  v_from timestamptz; ag core.ai_agents; pol brain.agent_policies; perf jsonb; v_cost numeric; v_cost_month numeric;
  v_made30 int; v_decided int; v_asis int;
begin
  perform accounting.require_member(p_tenant);
  v_mgr := core.ai_role(p_tenant) in ('owner', 'admin');
  select * into e from core.ai_employees where id = p_id and tenant_id = p_tenant;
  if not found then raise exception 'Not found'; end if;
  v_from := now() - make_interval(days => v_days);
  select * into ag from core.ai_agents where code = e.agent and e.agent_kind = 'team';
  select * into pol from brain.agent_policies where tenant_id = p_tenant and agent = e.agent;

  if e.agent_kind = 'team' then
    with o as (
      select o.created_at,
        case when o.brain_proposal_id is null then case o.status when 'accepted' then 'approved' when 'dismissed' then 'rejected' else o.status end
        else case when b.status in ('approved', 'executing', 'done', 'failed') then 'approved' when b.status = 'pending' then 'open' else b.status end end as st,
        o.brain_proposal_id
      from core.ai_agent_outputs o left join brain.proposals b on b.id = o.brain_proposal_id
      where o.tenant_id = p_tenant and o.agent = e.agent and o.created_at >= v_from
    )
    select jsonb_build_object(
      'made', count(*), 'open', count(*) filter (where st = 'open'),
      'approved_as_is', count(*) filter (where st = 'approved'), 'approved_after_changes', null,
      'sent_back', count(*) filter (where st = 'changes_requested'),
      'rejected', count(*) filter (where st = 'rejected'), 'expired', count(*) filter (where st = 'expired'),
      'outcomes', (select jsonb_build_object('worked', count(*) filter (where c.verdict = 'worked'), 'partly', count(*) filter (where c.verdict = 'partly'),
          'didnt', count(*) filter (where c.verdict = 'didnt'))
        from brain.outcomes c where c.tenant_id = p_tenant and c.proposal_id in (select brain_proposal_id from o where brain_proposal_id is not null)),
      'failed_runs', (select count(*) from core.ai_agent_runs r where r.tenant_id = p_tenant and r.agent = e.agent and r.status = 'failed' and r.started_at >= v_from),
      'runs', (select count(*) from core.ai_agent_runs r where r.tenant_id = p_tenant and r.agent = e.agent and r.started_at >= v_from))
    into perf from o;
  else
    select jsonb_build_object(
      'made', count(*), 'open', count(*) filter (where p.status = 'pending'),
      'approved_as_is', count(*) filter (where p.status in ('approved', 'done', 'failed') and coalesce(cardinality(p.skipped), 0) = 0),
      'approved_after_changes', count(*) filter (where p.status in ('approved', 'done', 'failed') and coalesce(cardinality(p.skipped), 0) > 0),
      'sent_back', null,
      'rejected', count(*) filter (where p.status = 'rejected'), 'expired', count(*) filter (where p.status = 'expired'),
      'outcomes', (select jsonb_build_object('worked', count(*) filter (where c.outcome = 'worked'),
          'partly', null, 'didnt', count(*) filter (where c.outcome <> 'worked'))
        from planning.agent_outcomes c where c.tenant_id = p_tenant and c.agent = e.agent and c.measured_at >= v_from),
      'failed_runs', count(*) filter (where p.status = 'failed'),
      'runs', null)
    into perf from planning.agent_proposals p where p.tenant_id = p_tenant and p.agent = e.agent and p.created_at >= v_from;
  end if;

  perf := perf || jsonb_build_object(
    'blocked', (select count(*) from brain.agent_blocks k where k.tenant_id = p_tenant and k.agent = e.agent and k.at >= v_from),
    'handed_to_people', (select count(*) from core.ai_handoffs h where h.ai_employee_id = e.id and h.handed_at >= v_from),
    'handed_back', (select count(*) from core.ai_handoffs h where h.ai_employee_id = e.id and h.status = 'returned' and h.finished_at >= v_from));

  select coalesce(sum(greatest(coalesce(u.charge_usd, 0), coalesce(u.provider_cost_usd, 0))), 0) into v_cost
    from core.ai_usage u where u.tenant_id = p_tenant and u.feature = any (e.cost_features) and u.created_at >= v_from;
  select coalesce(sum(greatest(coalesce(u.charge_usd, 0), coalesce(u.provider_cost_usd, 0))), 0) into v_cost_month
    from core.ai_usage u where u.tenant_id = p_tenant and u.feature = any (e.cost_features) and u.created_at >= date_trunc('month', now());

  -- Goals, measured with the same records. Quality needs at least 5 decisions before it says met or not.
  if e.agent_kind = 'team' then
    select count(*) into v_made30 from core.ai_agent_outputs o where o.tenant_id = p_tenant and o.agent = e.agent and o.created_at >= now() - interval '30 days';
  else
    select count(*) into v_made30 from planning.agent_proposals p where p.tenant_id = p_tenant and p.agent = e.agent and p.created_at >= now() - interval '30 days';
  end if;
  v_asis := coalesce((perf->>'approved_as_is')::int, 0);
  v_decided := v_asis + coalesce((perf->>'approved_after_changes')::int, 0) + coalesce((perf->>'sent_back')::int, 0) + coalesce((perf->>'rejected')::int, 0);

  return json_build_object(
    'manager', v_mgr, 'days', v_days,
    'employee', json_build_object('id', e.id, 'kind', e.agent_kind, 'agent', e.agent, 'agent_name', core.ai_agent_label(e.agent_kind, e.agent),
      'display_name', e.display_name, 'job_title', e.job_title, 'department_id', e.department_id,
      'department', (select d.name from hr.departments d where d.id = e.department_id),
      'manager_employee_id', e.manager_employee_id, 'manager_ai_id', e.manager_ai_id,
      'manager_name', coalesce((select btrim(coalesce(m.first_name, '') || ' ' || coalesce(m.last_name, '')) from hr.employees m where m.id = e.manager_employee_id),
        (select m.display_name || ' (AI)' from core.ai_employees m where m.id = e.manager_ai_id)),
      'may_execute', e.may_execute, 'goal', e.goal, 'target_per_month', e.target_per_month, 'quality_min_pct', e.quality_min_pct,
      'cost_cap_usd', case when v_mgr then e.cost_cap_usd end, 'cost_features', e.cost_features,
      'status', e.status, 'state', core.ai_agent_state(p_tenant, e.agent_kind, e.agent), 'status_changed_at', e.status_changed_at,
      'created_at', e.created_at),
    'agent', json_build_object('responsibility', ag.responsibility, 'cadence', ag.cadence, 'approval_rule', ag.approval_rule,
      'module', (select r.module from planning.agent_registry r where r.key = e.agent)),
    'access', json_build_object(
      'reads', coalesce(to_json(ag.data_scope), '[]'::json),
      'prepares', case when e.agent_kind = 'team' then coalesce(to_json(ag.tools), '[]'::json) else json_build_array('Proposals on Brain -> Agents') end,
      'executes', case when e.agent_kind = 'planning' and pol.mode = 'auto' and e.may_execute
        then json_build_object('below', pol.auto_approve_below, 'daily_actions', pol.daily_action_cap, 'daily_spend', pol.daily_spend_cap) end,
      'execute_possible', e.agent_kind = 'planning' and e.agent in ('collections', 'purchasing', 'banking', 'triage', 'bills', 'stock'),
      'needs_approval', not (e.agent_kind = 'planning' and pol.mode = 'auto' and e.may_execute)),
    'performance', perf,
    'cost', case when v_mgr then json_build_object('period_usd', round(v_cost, 4), 'month_usd', round(v_cost_month, 4), 'linked', cardinality(e.cost_features) > 0) end,
    'goals', json_build_object(
      'made_30d', v_made30,
      'target_met', case when e.target_per_month is null then null else v_made30 >= e.target_per_month end,
      'quality_pct', case when v_decided = 0 then null else round(100.0 * v_asis / v_decided)::int end,
      'decided', v_decided,
      'quality_met', case when e.quality_min_pct is null or v_decided < 5 then null else round(100.0 * v_asis / v_decided) >= e.quality_min_pct end,
      'cost_met', case when not v_mgr or e.cost_cap_usd is null then null else v_cost_month <= e.cost_cap_usd end),
    'items', coalesce((select json_agg(json_build_object('type', i.item_type, 'id', i.item_id, 'title', i.title, 'created_at', i.created_at, 'link', i.link,
        'handoff', (select json_build_object('id', h.id, 'to_employee_id', h.to_employee_id,
            'to_name', (select btrim(coalesce(m.first_name, '') || ' ' || coalesce(m.last_name, '')) from hr.employees m where m.id = h.to_employee_id),
            'at', h.handed_at, 'note', h.note)
          from core.ai_handoffs h where h.tenant_id = p_tenant and h.item_type = i.item_type and h.item_id = i.item_id and h.status = 'with_person'))
        order by i.created_at desc)
      from (select * from core.ai_employee_items(p_tenant, e.agent_kind, e.agent) order by created_at desc limit 50) i), '[]'),
    'handoffs', coalesce((select json_agg(json_build_object('id', h.id, 'title', h.item_title, 'status', h.status, 'at', h.handed_at, 'finished_at', h.finished_at,
        'to_name', (select btrim(coalesce(m.first_name, '') || ' ' || coalesce(m.last_name, '')) from hr.employees m where m.id = h.to_employee_id),
        'note', h.note, 'finish_note', h.finish_note) order by h.handed_at desc)
      from (select * from core.ai_handoffs h where h.ai_employee_id = e.id order by h.handed_at desc limit 20) h), '[]'));
end;
$$;

-- ---------- create / change an AI employee ----------

create or replace function core.ai_employee_save(p_tenant uuid, p_id uuid, p_data jsonb)
returns json language plpgsql security definer set search_path to '' as $$
declare
  e core.ai_employees; v_kind text; v_agent text; v_name text; v_dept uuid; v_mgr_emp uuid; v_mgr_ai uuid; v_exec boolean;
  v_features text[]; v_target int; v_quality int; v_cap numeric; v_goal text; v_title text; pol brain.agent_policies;
begin
  perform accounting.require_manager(p_tenant);
  if p_data is null or jsonb_typeof(p_data) <> 'object' then raise exception 'Nothing to save'; end if;

  if p_id is null then
    v_kind := p_data->>'kind'; v_agent := p_data->>'agent';
    if not coalesce(core.ai_agent_exists(v_kind, v_agent), false) then raise exception 'Pick one of the agents in the list'; end if;
    if exists (select 1 from core.ai_employees where tenant_id = p_tenant and agent_kind = v_kind and agent = v_agent) then
      raise exception 'This agent already has an employee record';
    end if;
  else
    select * into e from core.ai_employees where id = p_id and tenant_id = p_tenant for update;
    if not found then raise exception 'Not found'; end if;
    v_kind := e.agent_kind; v_agent := e.agent;
  end if;

  v_name := btrim(coalesce(p_data->>'display_name', e.display_name, core.ai_agent_label(v_kind, v_agent)));
  if v_name = '' or length(v_name) > 80 then raise exception 'Give it a name of up to 80 characters'; end if;
  v_dept := case when p_data ? 'department_id' then nullif(p_data->>'department_id', '')::uuid else e.department_id end;
  if v_dept is not null and not exists (select 1 from hr.departments where id = v_dept and tenant_id = p_tenant) then raise exception 'Department not found'; end if;
  -- Either manager key replaces both, so switching from a person to an AI manager is one save.
  if p_data ? 'manager_employee_id' or p_data ? 'manager_ai_id' then
    v_mgr_emp := nullif(p_data->>'manager_employee_id', '')::uuid;
    v_mgr_ai := nullif(p_data->>'manager_ai_id', '')::uuid;
  else
    v_mgr_emp := e.manager_employee_id; v_mgr_ai := e.manager_ai_id;
  end if;
  if v_mgr_emp is not null and v_mgr_ai is not null then raise exception 'Pick one manager: a person or an AI employee'; end if;
  if v_mgr_emp is not null and not exists (select 1 from hr.employees where id = v_mgr_emp and tenant_id = p_tenant
      and (end_date is null or end_date >= current_date)) then raise exception 'Manager not found'; end if;
  if v_mgr_ai is not null then
    if not exists (select 1 from core.ai_employees where id = v_mgr_ai and tenant_id = p_tenant) then raise exception 'Manager not found'; end if;
    if p_id is not null and (v_mgr_ai = p_id or exists (
        with recursive up as (
          select m.id, m.manager_ai_id, 1 as depth from core.ai_employees m where m.id = v_mgr_ai
          union all select m.id, m.manager_ai_id, up.depth + 1 from core.ai_employees m join up on m.id = up.manager_ai_id where up.depth < 50)
        select 1 from up where up.id = p_id)) then
      raise exception 'That would make it its own manager';
    end if;
  end if;

  -- A new record keeps what the agent may do today: if it already carries out work on its own, that stays.
  v_exec := coalesce((p_data->>'may_execute')::boolean, e.may_execute,
    v_kind = 'planning' and (exists (select 1 from brain.agent_policies b where b.tenant_id = p_tenant and b.agent = v_agent and b.mode = 'auto')
      or (planning.agent_setting(p_tenant, v_agent)).auto_run), false);
  if v_exec and not (v_kind = 'planning' and v_agent in ('collections', 'purchasing', 'banking', 'triage', 'bills', 'stock')) then
    raise exception 'This agent can only prepare work. A person always approves it.';
  end if;
  v_target := case when p_data ? 'target_per_month' then nullif(p_data->>'target_per_month', '')::int else e.target_per_month end;
  if v_target is not null and (v_target < 1 or v_target > 10000) then raise exception 'Set a monthly target between 1 and 10000'; end if;
  v_quality := case when p_data ? 'quality_min_pct' then nullif(p_data->>'quality_min_pct', '')::int else e.quality_min_pct end;
  if v_quality is not null and (v_quality < 1 or v_quality > 100) then raise exception 'Set the quality bar between 1 and 100%%'; end if;
  v_cap := case when p_data ? 'cost_cap_usd' then nullif(p_data->>'cost_cap_usd', '')::numeric else e.cost_cap_usd end;
  if v_cap is not null and (v_cap < 0 or v_cap > 1000000) then raise exception 'Set a monthly AI cost limit of zero or more'; end if;
  if p_data ? 'cost_features' then
    if jsonb_typeof(p_data->'cost_features') <> 'array' then raise exception 'Cost features must be a list'; end if;
    select coalesce(array_agg(distinct btrim(f.v)) filter (where btrim(f.v) <> ''), '{}') into v_features from jsonb_array_elements_text(p_data->'cost_features') f(v);
    if cardinality(v_features) > 10 or exists (select 1 from unnest(v_features) f where length(f) > 60) then raise exception 'Up to 10 features, each up to 60 characters'; end if;
  else
    v_features := coalesce(e.cost_features, case when v_kind = 'planning' and v_agent = 'banking' then array['bank_matching'] else '{}'::text[] end);
  end if;
  v_goal := case when p_data ? 'goal' then nullif(btrim(p_data->>'goal'), '') else e.goal end;
  v_title := case when p_data ? 'job_title' then nullif(btrim(p_data->>'job_title'), '') else e.job_title end;
  if length(v_goal) > 300 then raise exception 'Keep the goal under 300 characters'; end if;
  if length(v_title) > 80 then raise exception 'Keep the job title under 80 characters'; end if;

  if p_id is null then
    insert into core.ai_employees (tenant_id, agent_kind, agent, display_name, job_title, department_id, manager_employee_id, manager_ai_id,
        may_execute, goal, target_per_month, quality_min_pct, cost_cap_usd, cost_features, status, created_by, updated_by)
      values (p_tenant, v_kind, v_agent, v_name, v_title, v_dept, v_mgr_emp, v_mgr_ai,
        v_exec, v_goal, v_target, v_quality, v_cap, v_features,
        core.ai_agent_state(p_tenant, v_kind, v_agent), auth.uid(), auth.uid())
      returning * into e;
  else
    update core.ai_employees set display_name = v_name, job_title = v_title, department_id = v_dept,
        manager_employee_id = v_mgr_emp, manager_ai_id = v_mgr_ai, may_execute = v_exec, goal = v_goal,
        target_per_month = v_target, quality_min_pct = v_quality, cost_cap_usd = v_cap, cost_features = v_features,
        updated_by = auth.uid(), updated_at = now()
      where id = p_id returning * into e;
  end if;

  -- Not allowed to carry out work: if its limits say "auto", take it back to "suggest only" so a person approves.
  if not v_exec and v_kind = 'planning' then
    select * into pol from brain.agent_policies where tenant_id = p_tenant and agent = v_agent for update;
    if found and pol.mode = 'auto' then
      update brain.agent_policies set mode = 'suggest', updated_by = auth.uid(), updated_at = now() where tenant_id = p_tenant and agent = v_agent;
      perform planning.audit(p_tenant, null, v_agent, 'limits', jsonb_build_object('mode', 'suggest', 'why', 'AI employee may not carry out work'));
    end if;
    update planning.agent_settings set auto_run = false, updated_by = auth.uid(), updated_at = now()
      where tenant_id = p_tenant and agent = v_agent and auto_run;
  end if;
  return json_build_object('id', e.id);
end;
$$;

-- ---------- pause / stop / resume: writes the switches the agents obey ----------

create or replace function core.ai_employee_set_status(p_tenant uuid, p_id uuid, p_status text)
returns json language plpgsql security definer set search_path to '' as $$
declare e core.ai_employees;
begin
  perform accounting.require_manager(p_tenant);
  if p_status not in ('active', 'paused', 'stopped') then raise exception 'Choose active, paused or stopped'; end if;
  select * into e from core.ai_employees where id = p_id and tenant_id = p_tenant for update;
  if not found then raise exception 'Not found'; end if;

  if e.agent_kind = 'team' then
    insert into core.ai_agent_settings as s (tenant_id, agent, mode, paused, max_per_run, updated_by, updated_at)
      values (p_tenant, e.agent, case when p_status = 'stopped' then 'off' else 'suggest' end, p_status = 'paused', 8, auth.uid(), now())
      on conflict (tenant_id, agent) do update set
        mode = case when p_status = 'stopped' then 'off' when p_status = 'active' then 'suggest' else s.mode end,
        paused = (p_status = 'paused'), updated_by = auth.uid(), updated_at = now();
    if p_status = 'active' then
      update brain.agent_policies set paused = false, mode = case when mode = 'off' then 'suggest' else mode end, updated_by = auth.uid(), updated_at = now()
        where tenant_id = p_tenant and agent = e.agent;
    end if;
  else
    insert into brain.agent_policies as b (tenant_id, agent, mode, paused, updated_by)
      values (p_tenant, e.agent, case when p_status = 'stopped' then 'off' else 'suggest' end, p_status = 'paused', auth.uid())
      on conflict (tenant_id, agent) do update set
        mode = case when p_status = 'stopped' then 'off' when p_status = 'active' and b.mode = 'off' then 'suggest' else b.mode end,
        paused = (p_status = 'paused'), updated_by = auth.uid(), updated_at = now();
    insert into planning.agent_settings as s (tenant_id, agent, enabled, auto_run, updated_by)
      values (p_tenant, e.agent, p_status <> 'stopped', false, auth.uid())
      on conflict (tenant_id, agent) do update set enabled = (p_status <> 'stopped'),
        auto_run = case when p_status = 'stopped' then false else s.auto_run end, updated_by = auth.uid(), updated_at = now();
    perform planning.audit(p_tenant, null, e.agent, 'limits', jsonb_build_object('ai_employee_status', p_status));
  end if;

  update core.ai_employees set status = p_status, status_changed_by = auth.uid(), status_changed_at = now(), updated_at = now() where id = e.id;
  return json_build_object('status', p_status, 'state', core.ai_agent_state(p_tenant, e.agent_kind, e.agent));
end;
$$;

-- ---------- hand-off: a person takes over a pending item, and can give it back ----------

create or replace function core.ai_employee_handoff(p_tenant uuid, p_id uuid, p_item_type text, p_item_id uuid, p_to_employee uuid, p_note text)
returns json language plpgsql security definer set search_path to '' as $$
declare e core.ai_employees; v_title text; v_id uuid;
begin
  perform accounting.require_manager(p_tenant);
  if length(p_note) > 1000 then raise exception 'Keep the note under 1000 characters'; end if;
  select * into e from core.ai_employees where id = p_id and tenant_id = p_tenant;
  if not found then raise exception 'Not found'; end if;
  select i.title into v_title from core.ai_employee_items(p_tenant, e.agent_kind, e.agent) i where i.item_type = p_item_type and i.item_id = p_item_id;
  if v_title is null then raise exception 'That item is no longer waiting'; end if;
  if not exists (select 1 from hr.employees where id = p_to_employee and tenant_id = p_tenant and (end_date is null or end_date >= current_date)) then
    raise exception 'Person not found';
  end if;
  if exists (select 1 from core.ai_handoffs where tenant_id = p_tenant and item_type = p_item_type and item_id = p_item_id and status = 'with_person') then
    raise exception 'Someone already has this item';
  end if;
  insert into core.ai_handoffs (tenant_id, ai_employee_id, item_type, item_id, item_title, to_employee_id, note, handed_by)
    values (p_tenant, e.id, p_item_type, p_item_id, left(v_title, 200), p_to_employee, nullif(btrim(coalesce(p_note, '')), ''), auth.uid())
    returning id into v_id;
  return json_build_object('id', v_id);
end;
$$;

-- p_result: 'returned' gives it back to the AI employee's queue; 'done' means the person dealt with it.
create or replace function core.ai_handoff_finish(p_tenant uuid, p_handoff uuid, p_result text, p_note text)
returns json language plpgsql security definer set search_path to '' as $$
declare h core.ai_handoffs; v_holder uuid;
begin
  perform accounting.require_member(p_tenant);
  if p_result not in ('returned', 'done') then raise exception 'Choose returned or done'; end if;
  if length(p_note) > 1000 then raise exception 'Keep the note under 1000 characters'; end if;
  select * into h from core.ai_handoffs where id = p_handoff and tenant_id = p_tenant for update;
  if not found then raise exception 'Not found'; end if;
  if h.status <> 'with_person' then raise exception 'This was already %', case h.status when 'returned' then 'given back' else 'done' end; end if;
  select user_id into v_holder from hr.employees where id = h.to_employee_id;
  if coalesce(core.ai_role(p_tenant), '') not in ('owner', 'admin') and v_holder is distinct from auth.uid() then
    raise exception 'Only the person holding it, or an owner or admin, can do that';
  end if;
  update core.ai_handoffs set status = p_result, finished_by = auth.uid(), finished_at = now(), finish_note = nullif(btrim(coalesce(p_note, '')), '')
    where id = h.id;
  return json_build_object('status', p_result);
end;
$$;

revoke all on function core.ai_workforce_people(uuid), core.ai_employee_profile(uuid, uuid, integer), core.ai_employee_save(uuid, uuid, jsonb),
  core.ai_employee_set_status(uuid, uuid, text), core.ai_employee_handoff(uuid, uuid, text, uuid, uuid, text),
  core.ai_handoff_finish(uuid, uuid, text, text) from public, anon;
grant execute on function core.ai_workforce_people(uuid), core.ai_employee_profile(uuid, uuid, integer), core.ai_employee_save(uuid, uuid, jsonb),
  core.ai_employee_set_status(uuid, uuid, text), core.ai_employee_handoff(uuid, uuid, text, uuid, uuid, text),
  core.ai_handoff_finish(uuid, uuid, text, text) to authenticated;

notify pgrst, 'reload schema';
