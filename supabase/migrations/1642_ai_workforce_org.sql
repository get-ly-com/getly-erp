-- 1642: AI workforce org: reporting lines between the existing agents, and delegated tasks with evidence.
-- Builds on 1639 (brain.agent_catalog, brain.agent_profiles): the agents are the existing 39 Brain agents
-- and the 7 AI workforce agents. No new agents are invented.
--
-- Reporting lines: every agent reports to another agent or to its human owner (brain.agent_profiles.owner_user).
-- A built-in default groups them under the workforce agents (for example Collections and Supplier bills under
-- the finance agent 'cfo'); owners and admins can change any line. A lead agent only orchestrates and advises:
-- it has no authority of its own and is not an officer of the company. The named human owner stays accountable.
--
-- Delegated tasks: an owner or admin gives an agent a task (objective, inputs, required output, deadline,
-- dependencies, acceptance criteria, permission level). A task can be delegated down to an agent that
-- reports (directly or not) to the parent task's agent, never with a higher permission level.
-- A task is done only when its evidence points at a real proposal (planning.agent_proposals) or output
-- (core.ai_agent_outputs) of this company from that agent or one below it, and an owner or admin accepts it.
-- An agent run (planning.run_agent) can never accept or reject a task; same rule as 1640 for money approvals.
--
-- Additive only: two new tables, new functions. Requires 1639. Undo: supabase/rollback/1642_ai_workforce_org_down.sql

create table if not exists brain.agent_reporting (
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  agent text not null check (length(agent) between 1 and 40),
  lead_agent text check (lead_agent is null or length(lead_agent) between 1 and 40),
  -- lead_agent null = reports to the agent's human owner
  updated_by uuid,
  updated_at timestamptz not null default now(),
  primary key (tenant_id, agent),
  check (lead_agent is null or lead_agent <> agent)
);
alter table brain.agent_reporting enable row level security;
revoke all on brain.agent_reporting from public, anon, authenticated;

create table if not exists brain.agent_tasks (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  parent_id uuid references brain.agent_tasks(id) on delete cascade,
  agent text not null check (length(agent) between 1 and 40),
  objective text not null check (length(objective) between 3 and 500),
  inputs jsonb not null default '{}'::jsonb check (jsonb_typeof(inputs) = 'object'),
  required_output text not null check (length(required_output) between 3 and 500),
  deadline timestamptz,
  depends_on uuid[] not null default '{}',
  acceptance jsonb not null default '[]'::jsonb check (jsonb_typeof(acceptance) = 'array'),
  permission text not null default 'prepare' check (permission in ('read', 'prepare', 'execute', 'approve')),
  status text not null default 'open' check (status in ('open', 'submitted', 'done', 'rejected', 'cancelled')),
  evidence_kind text check (evidence_kind in ('proposal', 'output')),
  evidence_id uuid,
  evidence_note text check (evidence_note is null or length(evidence_note) <= 500),
  evidence_by uuid,
  evidence_at timestamptz,
  decided_by uuid,
  decided_at timestamptz,
  decision_note text check (decision_note is null or length(decision_note) <= 500),
  created_by uuid not null,
  created_at timestamptz not null default now(),
  check ((evidence_kind is null) = (evidence_id is null)),
  check (status <> 'done' or (evidence_id is not null and decided_by is not null))
);
create index if not exists agent_tasks_tenant_idx on brain.agent_tasks (tenant_id, status, created_at desc);
create index if not exists agent_tasks_parent_idx on brain.agent_tasks (parent_id);
alter table brain.agent_tasks enable row level security;
revoke all on brain.agent_tasks from public, anon, authenticated;

-- Built-in grouping. Workforce 'ceo' reports to its human owner; the other workforce agents report to it;
-- each Brain agent reports to the workforce agent for its area. Unknown or new agents go to 'ceo'.
create or replace function brain.agent_default_lead(p_agent text)
returns text language sql immutable set search_path to '' as $$
  select case
    when p_agent = 'ceo' then null
    when p_agent in ('cfo', 'sales_ops', 'support', 'inventory', 'hr', 'tax') then 'ceo'
    when p_agent in ('collections', 'close', 'cash', 'banking', 'bills', 'expenses', 'credit', 'margin', 'billcheck', 'prepay', 'cashwatch') then 'cfo'
    when p_agent in ('einvfail') then 'tax'
    when p_agent in ('payroll', 'payready', 'payband', 'contractors', 'training') then 'hr'
    when p_agent in ('purchasing', 'stock', 'chase', 'season', 'markdown', 'mfglate', 'ship', 'shopship') then 'inventory'
    when p_agent in ('renewals', 'quotes', 'winback', 'bookings', 'mktdeliver', 'subsrisk') then 'sales_ops'
    when p_agent in ('triage', 'socialreply', 'fieldgaps') then 'support'
    else 'ceo' end;
$$;

-- The line in force: the company's own choice, else the default. Leads that aren't agents are dropped.
create or replace function brain.agent_lead(p_tenant uuid, p_agent text)
returns text language sql stable security definer set search_path to '' as $$
  select l from (select case when r.agent is not null then r.lead_agent else brain.agent_default_lead(p_agent) end l
    from (select 1) x left join brain.agent_reporting r on r.tenant_id = p_tenant and r.agent = p_agent) y
  where l is null or exists (select 1 from brain.agent_catalog() c where c.agent = l);
$$;

-- True when p_agent reports (directly or not) to p_lead. Stops after 60 steps.
create or replace function brain.agent_is_below(p_tenant uuid, p_agent text, p_lead text)
returns boolean language plpgsql stable security definer set search_path to '' as $$
declare v text := p_agent; i int := 0;
begin
  loop
    v := brain.agent_lead(p_tenant, v);
    i := i + 1;
    if v is null or i > 60 then return false; end if;
    if v = p_lead then return true; end if;
  end loop;
end $$;

-- The org: every agent, who it reports to, whether that's the default, and who answers for it.
create or replace function brain.workforce_org(p_tenant uuid)
returns json language plpgsql stable security definer set search_path to '' as $$
declare v_role text := brain.role_in(p_tenant);
begin
  if v_role is null then raise exception 'Company not found'; end if;
  return json_build_object('role', v_role, 'can_edit', v_role in ('owner', 'admin'),
    'agents', coalesce((select json_agg(json_build_object(
        'agent', c.agent, 'family', c.family, 'name', c.name,
        'lead_agent', brain.agent_lead(p_tenant, c.agent),
        'is_default', r.agent is null,
        'reports', (select count(*) from brain.agent_catalog() c2 where brain.agent_lead(p_tenant, c2.agent) = c.agent),
        'owner_user', case when m.user_id is null then null else pr.owner_user end,
        'owner_email', case when m.user_id is null then null else u.email end,
        'open_tasks', (select count(*) from brain.agent_tasks t where t.tenant_id = p_tenant and t.agent = c.agent and t.status in ('open', 'submitted', 'rejected')))
        order by c.family desc, c.name)
      from brain.agent_catalog() c
      left join brain.agent_reporting r on r.tenant_id = p_tenant and r.agent = c.agent
      left join brain.agent_profiles pr on pr.tenant_id = p_tenant and pr.agent = c.agent
      left join public.tenant_members m on m.tenant_id = p_tenant and m.user_id = pr.owner_user
      left join auth.users u on u.id = m.user_id), '[]'::json));
end $$;

-- Owners and admins change a line. p_lead null = reports to its human owner. p_reset = back to the default.
create or replace function brain.set_agent_reports_to(p_tenant uuid, p_agent text, p_lead text, p_reset boolean default false)
returns json language plpgsql security definer set search_path to '' as $$
declare v_lead text := nullif(btrim(coalesce(p_lead, '')), '');
begin
  perform accounting.require_manager(p_tenant);
  if not exists (select 1 from brain.agent_catalog() c where c.agent = p_agent) then raise exception 'Agent not found'; end if;
  if coalesce(p_reset, false) then
    delete from brain.agent_reporting where tenant_id = p_tenant and agent = p_agent;
    v_lead := brain.agent_lead(p_tenant, p_agent);
  else
    if v_lead is not null and not exists (select 1 from brain.agent_catalog() c where c.agent = v_lead) then
      raise exception 'Lead agent not found';
    end if;
    if v_lead = p_agent then raise exception 'An agent can''t report to itself'; end if;
    insert into brain.agent_reporting (tenant_id, agent, lead_agent, updated_by, updated_at)
      values (p_tenant, p_agent, v_lead, auth.uid(), now())
      on conflict (tenant_id, agent) do update set lead_agent = excluded.lead_agent, updated_by = excluded.updated_by, updated_at = now();
  end if;
  -- Checked after the write (inside this call), so a line that would loop is undone with the error
  if v_lead is not null and (v_lead = p_agent or brain.agent_is_below(p_tenant, v_lead, p_agent)) then
    raise exception 'That would make a loop: % already reports to %', v_lead, p_agent;
  end if;
  return json_build_object('agent', p_agent, 'lead_agent', v_lead, 'is_default', coalesce(p_reset, false));
end $$;

-- An agent run must never decide or create work for a person on its own (as in 1640)
create or replace function brain.in_agent_run()
returns boolean language plpgsql stable set search_path to '' as $$
declare v_ctx text;
begin
  get diagnostics v_ctx = pg_context;
  return v_ctx ~ 'function planning\.run_agent\(';
end $$;

create or replace function brain.create_agent_task(p_tenant uuid, p_agent text, p_objective text, p_required_output text,
  p_inputs jsonb default '{}'::jsonb, p_deadline timestamptz default null, p_depends_on uuid[] default '{}',
  p_acceptance jsonb default '[]'::jsonb, p_permission text default 'prepare', p_parent uuid default null)
returns json language plpgsql security definer set search_path to '' as $$
declare
  v_parent brain.agent_tasks;
  v_id uuid;
  v_rank jsonb := '{"read":1,"prepare":2,"execute":3,"approve":4}';
  v_deps uuid[] := array_remove(coalesce(p_depends_on, '{}'), null);
begin
  perform accounting.require_manager(p_tenant);
  if not exists (select 1 from brain.agent_catalog() c where c.agent = p_agent) then raise exception 'Agent not found'; end if;
  if coalesce(p_permission, '') not in ('read', 'prepare', 'execute', 'approve') then raise exception 'Permission must be read, prepare, execute or approve'; end if;
  if jsonb_typeof(coalesce(p_acceptance, '[]')) <> 'array' or jsonb_array_length(coalesce(p_acceptance, '[]')) = 0 then
    raise exception 'Give at least one acceptance criterion';
  end if;
  if jsonb_typeof(coalesce(p_inputs, '{}')) <> 'object' then raise exception 'Inputs must be an object'; end if;
  if p_deadline is not null and p_deadline < now() then raise exception 'The deadline is in the past'; end if;
  if exists (select 1 from unnest(v_deps) d where not exists (select 1 from brain.agent_tasks t where t.id = d and t.tenant_id = p_tenant)) then
    raise exception 'A dependency is not a task of this company';
  end if;
  if brain.in_agent_run() and p_parent is null then raise exception 'An agent can only delegate from a task it was given'; end if;

  if p_parent is not null then
    select * into v_parent from brain.agent_tasks t where t.id = p_parent and t.tenant_id = p_tenant;
    if v_parent.id is null then raise exception 'Parent task not found'; end if;
    if v_parent.status not in ('open', 'rejected') then raise exception 'The parent task is no longer open'; end if;
    if not brain.agent_is_below(p_tenant, p_agent, v_parent.agent) then
      raise exception 'Delegate only to an agent that reports to %', v_parent.agent;
    end if;
    if (v_rank->>p_permission)::int > (v_rank->>v_parent.permission)::int then
      raise exception 'A delegated task can''t have a higher permission than its parent (%)', v_parent.permission;
    end if;
  end if;

  insert into brain.agent_tasks (tenant_id, parent_id, agent, objective, inputs, required_output, deadline, depends_on, acceptance, permission, created_by)
    values (p_tenant, p_parent, p_agent, btrim(p_objective), coalesce(p_inputs, '{}'), btrim(p_required_output), p_deadline, v_deps,
      p_acceptance, p_permission, auth.uid())
    returning id into v_id;
  return json_build_object('id', v_id, 'agent', p_agent, 'parent_id', p_parent, 'status', 'open', 'permission', p_permission);
end $$;

-- Point a task at the proposal or output that fulfils it. It must be this company's, from the task's agent
-- or one that reports to it.
create or replace function brain.attach_task_evidence(p_tenant uuid, p_task uuid, p_kind text, p_ref uuid, p_note text default null)
returns json language plpgsql security definer set search_path to '' as $$
declare v_task brain.agent_tasks; v_agent text;
begin
  perform accounting.require_manager(p_tenant);
  select * into v_task from brain.agent_tasks t where t.id = p_task and t.tenant_id = p_tenant for update;
  if v_task.id is null then raise exception 'Task not found'; end if;
  if v_task.status not in ('open', 'submitted', 'rejected') then raise exception 'This task is already %', v_task.status; end if;
  if p_kind = 'proposal' then
    select agent into v_agent from planning.agent_proposals where id = p_ref and tenant_id = p_tenant;
  elsif p_kind = 'output' then
    select agent into v_agent from core.ai_agent_outputs where id = p_ref and tenant_id = p_tenant;
  else raise exception 'Evidence must be a proposal or an output';
  end if;
  if v_agent is null then raise exception 'No % with that id in this company', p_kind; end if;
  if v_agent <> v_task.agent and not brain.agent_is_below(p_tenant, v_agent, v_task.agent) then
    raise exception 'That % is from %, which doesn''t report to %', p_kind, v_agent, v_task.agent;
  end if;
  update brain.agent_tasks set evidence_kind = p_kind, evidence_id = p_ref, evidence_note = nullif(btrim(coalesce(p_note, '')), ''),
    evidence_by = auth.uid(), evidence_at = now(), status = 'submitted', decided_by = null, decided_at = null
    where id = p_task;
  return json_build_object('id', p_task, 'status', 'submitted', 'evidence_kind', p_kind, 'evidence_id', p_ref, 'from_agent', v_agent);
end $$;

-- A person (owner or admin) accepts or rejects. Never from an agent run.
create or replace function brain.decide_agent_task(p_tenant uuid, p_task uuid, p_accept boolean, p_note text default null)
returns json language plpgsql security definer set search_path to '' as $$
declare v_task brain.agent_tasks; v_ok boolean;
begin
  perform accounting.require_manager(p_tenant);
  if brain.in_agent_run() then raise exception 'An agent can''t accept or reject a task; a person decides'; end if;
  select * into v_task from brain.agent_tasks t where t.id = p_task and t.tenant_id = p_tenant for update;
  if v_task.id is null then raise exception 'Task not found'; end if;
  if v_task.status <> 'submitted' then raise exception 'Only a task with evidence waiting can be decided (this one is %)', v_task.status; end if;
  if p_accept then
    -- The evidence must still exist in this company
    v_ok := case v_task.evidence_kind
      when 'proposal' then exists (select 1 from planning.agent_proposals where id = v_task.evidence_id and tenant_id = p_tenant)
      when 'output' then exists (select 1 from core.ai_agent_outputs where id = v_task.evidence_id and tenant_id = p_tenant)
      else false end;
    if not v_ok then raise exception 'The evidence no longer exists'; end if;
    if exists (select 1 from unnest(v_task.depends_on) d join brain.agent_tasks t on t.id = d where t.status <> 'done') then
      raise exception 'Tasks this depends on aren''t done yet';
    end if;
  elsif nullif(btrim(coalesce(p_note, '')), '') is null then
    raise exception 'Say why it is rejected';
  end if;
  update brain.agent_tasks set status = case when p_accept then 'done' else 'rejected' end,
    decided_by = auth.uid(), decided_at = now(), decision_note = nullif(btrim(coalesce(p_note, '')), '')
    where id = p_task;
  return json_build_object('id', p_task, 'status', case when p_accept then 'done' else 'rejected' end);
end $$;

create or replace function brain.agent_tasks_list(p_tenant uuid, p_status text default null)
returns json language plpgsql stable security definer set search_path to '' as $$
declare v_role text := brain.role_in(p_tenant);
begin
  if v_role is null then raise exception 'Company not found'; end if;
  return json_build_object('can_decide', v_role in ('owner', 'admin'),
    'tasks', coalesce((select json_agg(json_build_object(
      'id', t.id, 'parent_id', t.parent_id, 'agent', t.agent, 'objective', t.objective, 'inputs', t.inputs,
      'required_output', t.required_output, 'deadline', t.deadline, 'depends_on', t.depends_on, 'acceptance', t.acceptance,
      'permission', t.permission, 'status', t.status, 'evidence_kind', t.evidence_kind, 'evidence_id', t.evidence_id,
      'evidence_title', case t.evidence_kind
        when 'proposal' then (select p.title from planning.agent_proposals p where p.id = t.evidence_id and p.tenant_id = p_tenant)
        when 'output' then (select o.title from core.ai_agent_outputs o where o.id = t.evidence_id and o.tenant_id = p_tenant) end,
      'evidence_note', t.evidence_note, 'decided_at', t.decided_at, 'decision_note', t.decision_note,
      'created_at', t.created_at, 'overdue', t.deadline is not null and t.deadline < now() and t.status not in ('done', 'cancelled'))
      order by t.created_at desc)
      from (select * from brain.agent_tasks where tenant_id = p_tenant and (p_status is null or status = p_status)
            order by created_at desc limit 300) t), '[]'::json));
end $$;

revoke all on function brain.agent_default_lead(text) from public, anon, authenticated;
revoke all on function brain.agent_lead(uuid, text) from public, anon, authenticated;
revoke all on function brain.agent_is_below(uuid, text, text) from public, anon, authenticated;
revoke all on function brain.in_agent_run() from public, anon, authenticated;
revoke all on function brain.workforce_org(uuid) from public, anon;
revoke all on function brain.set_agent_reports_to(uuid, text, text, boolean) from public, anon;
revoke all on function brain.create_agent_task(uuid, text, text, text, jsonb, timestamptz, uuid[], jsonb, text, uuid) from public, anon;
revoke all on function brain.attach_task_evidence(uuid, uuid, text, uuid, text) from public, anon;
revoke all on function brain.decide_agent_task(uuid, uuid, boolean, text) from public, anon;
revoke all on function brain.agent_tasks_list(uuid, text) from public, anon;
grant execute on function brain.workforce_org(uuid) to authenticated;
grant execute on function brain.set_agent_reports_to(uuid, text, text, boolean) to authenticated;
grant execute on function brain.create_agent_task(uuid, text, text, text, jsonb, timestamptz, uuid[], jsonb, text, uuid) to authenticated;
grant execute on function brain.attach_task_evidence(uuid, uuid, text, uuid, text) to authenticated;
grant execute on function brain.decide_agent_task(uuid, uuid, boolean, text) to authenticated;
grant execute on function brain.agent_tasks_list(uuid, text) to authenticated;

notify pgrst, 'reload schema';
