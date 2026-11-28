-- 1639: AI agent profiles and track record (human + AI workforce accountability).
-- Every AI agent (the Brain agents in planning.agent_proposals and the AI workforce agents in
-- core.ai_agents) can be given a department, a named human owner who answers for it, and a short
-- job description. What it may prepare is NOT stored here: it is read from the existing policy
-- (brain.agent_policies, planning.agent_settings, core.ai_agent_settings, core.ai_agents.tools).
-- The track record is counted from real history only (proposals, decisions, auto runs, outcomes).
-- Turning an agent to auto (brain.agent_policies mode 'auto', or the older auto-run switch) now
-- needs a named owner who is a member of the company.
-- Additive only: one new table, new functions, two new triggers. Undo: supabase/rollback/1639_ai_agent_profile_down.sql

create table if not exists brain.agent_profiles (
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  agent text not null check (length(agent) between 1 and 40),
  department_id uuid references hr.departments(id) on delete set null,
  owner_user uuid references auth.users(id) on delete set null,
  job text check (job is null or length(job) <= 500),
  updated_by uuid,
  updated_at timestamptz not null default now(),
  primary key (tenant_id, agent)
);
create index if not exists agent_profiles_owner_idx on brain.agent_profiles (owner_user);
create index if not exists agent_profiles_department_idx on brain.agent_profiles (department_id);

-- Read and written only through the functions below.
alter table brain.agent_profiles enable row level security;
revoke all on brain.agent_profiles from public, anon, authenticated;

-- Every AI agent a company can have: the Brain agents (planning) and the AI workforce (core).
-- Names for the built-in Brain agents match the Agents page.
create or replace function brain.agent_catalog()
returns table (agent text, family text, name text)
language sql stable security definer set search_path to '' as $$
  select k, 'brain', coalesce(r.name, case k
      when 'collections' then 'Collections' when 'purchasing' then 'Purchasing' when 'close' then 'Month-end close'
      when 'cash' then 'Spare cash' when 'banking' then 'Bank matching' when 'triage' then 'Ticket triage'
      when 'bills' then 'Supplier bills' when 'expenses' then 'Expense claims' when 'payroll' then 'Payroll check'
      when 'credit' then 'Customer credit' when 'stock' then 'Stock balancing' when 'chase' then 'Late deliveries'
      when 'renewals' then 'Contract renewals' when 'quotes' then 'Cold quotes' when 'season' then 'Seasonal buying'
      when 'ship' then 'Late shipments' when 'winback' then 'Quiet customers' when 'margin' then 'Margin leaks'
      when 'billcheck' then 'Bill check' when 'prepay' then 'Payments at risk' when 'markdown' then 'Slow stock'
      when 'payready' then 'Payroll readiness' when 'cashwatch' then 'Cash shortfall' else initcap(k) end)
  from unnest(planning.agent_keys(true)) k
  left join planning.agent_registry r on r.key = k
  union all
  select a.code, 'workforce', a.name from core.ai_agents a;
$$;

-- Track record for one agent since a date, counted from the agent's own history.
-- Brain agents: planning.agent_proposals (approved with items taken out = approved after edit;
-- auto = carried out under the auto limit) and planning.agent_outcomes.
-- AI workforce agents: core.ai_agent_outputs (they can't be edited or run on auto) and brain.outcomes
-- for the ones sent to Brain.
create or replace function brain.agent_track_record(p_tenant uuid, p_agent text, p_family text, p_since timestamptz)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare r jsonb;
begin
  if p_family = 'brain' then
    select jsonb_build_object(
      'made', count(*),
      'pending', count(*) filter (where status = 'pending'),
      'replaced', count(*) filter (where status = 'expired'),
      'approved_as_is', count(*) filter (where status in ('approved', 'done', 'failed') and not coalesce(auto, false) and coalesce(cardinality(skipped), 0) = 0),
      'approved_edited', count(*) filter (where status in ('approved', 'done', 'failed') and not coalesce(auto, false) and coalesce(cardinality(skipped), 0) > 0),
      'rejected', count(*) filter (where status = 'rejected'),
      'auto_done', count(*) filter (where coalesce(auto, false) and status in ('approved', 'done', 'failed')),
      'failed', count(*) filter (where status = 'failed'))
    into r
    from planning.agent_proposals
    where tenant_id = p_tenant and agent = p_agent and created_at >= p_since;
    r := r || jsonb_build_object('outcomes', coalesce((select jsonb_object_agg(outcome, n) from (
      select o.outcome, count(*) n from planning.agent_outcomes o
      where o.tenant_id = p_tenant and o.agent = p_agent and o.measured_at >= p_since group by o.outcome) x), '{}'::jsonb));
  else
    select jsonb_build_object(
      'made', count(*),
      'pending', count(*) filter (where status = 'open'),
      'replaced', count(*) filter (where status = 'expired'),
      'approved_as_is', count(*) filter (where status in ('accepted', 'failed')),
      'approved_edited', null,
      'rejected', count(*) filter (where status = 'dismissed'),
      'auto_done', 0,
      'failed', count(*) filter (where status = 'failed'))
    into r
    from core.ai_agent_outputs
    where tenant_id = p_tenant and agent = p_agent and created_at >= p_since;
    r := r || jsonb_build_object('outcomes', coalesce((select jsonb_object_agg(verdict, n) from (
      select b.verdict, count(*) n from core.ai_agent_outputs o join brain.outcomes b on b.proposal_id = o.brain_proposal_id
      where o.tenant_id = p_tenant and o.agent = p_agent and b.tenant_id = p_tenant and b.measured_at >= p_since
        and b.verdict is not null group by b.verdict) x), '{}'::jsonb));
  end if;
  -- Rates are only over what a person decided: approval = approved / (approved + rejected);
  -- edit = approved after edit / approved. Null when there is nothing to divide.
  r := r || jsonb_build_object(
    'approval_rate', case when (r->>'approved_as_is')::int + coalesce((r->>'approved_edited')::int, 0) + (r->>'rejected')::int = 0 then null
      else round(100.0 * ((r->>'approved_as_is')::int + coalesce((r->>'approved_edited')::int, 0))
        / ((r->>'approved_as_is')::int + coalesce((r->>'approved_edited')::int, 0) + (r->>'rejected')::int))::int end,
    'edit_rate', case when r->>'approved_edited' is null or (r->>'approved_as_is')::int + (r->>'approved_edited')::int = 0 then null
      else round(100.0 * (r->>'approved_edited')::int / ((r->>'approved_as_is')::int + (r->>'approved_edited')::int))::int end,
    'measured', (select coalesce(sum(value::int), 0) from jsonb_each_text(r->'outcomes')));
  return r;
end;
$$;

-- Every agent with its profile, what its policy lets it prepare, and its 30 and 90 day track record.
-- Any member can read it; the member list for choosing an owner goes to owners and admins only.
create or replace function brain.agent_profiles(p_tenant uuid)
returns json language plpgsql stable security definer set search_path to '' as $$
declare v_role text := brain.role_in(p_tenant);
begin
  if v_role is null then raise exception 'Company not found'; end if;
  return json_build_object(
    'role', v_role,
    'can_edit', v_role in ('owner', 'admin'),
    'departments', coalesce((select json_agg(json_build_object('id', d.id, 'name', d.name) order by d.name)
      from hr.departments d where d.tenant_id = p_tenant), '[]'::json),
    'members', case when v_role in ('owner', 'admin') then coalesce((select json_agg(json_build_object('user_id', m.user_id, 'email', u.email, 'role', m.role,
        'name', (select nullif(btrim(coalesce(e.first_name, '') || ' ' || coalesce(e.last_name, '')), '') from hr.employees e
                 where e.tenant_id = p_tenant and e.user_id = m.user_id order by e.end_date nulls first limit 1)) order by u.email)
      from public.tenant_members m join auth.users u on u.id = m.user_id where m.tenant_id = p_tenant), '[]'::json) else '[]'::json end,
    'agents', coalesce((select json_agg(json_build_object(
        'agent', c.agent, 'family', c.family, 'name', c.name,
        'department_id', pr.department_id, 'department', d.name,
        'owner_user', case when om.user_id is null then null else pr.owner_user end,
        'owner_email', case when om.user_id is null then null else ou.email end,
        'owner_name', case when om.user_id is null then null else oe.name end,
        'owner_employee_id', case when om.user_id is null then null else oe.id end,
        'owner_left', pr.owner_user is not null and om.user_id is null,
        'job', pr.job, 'updated_at', pr.updated_at,
        'policy', case when c.family = 'brain' then json_build_object(
            'mode', coalesce(ap.mode, case when st.auto_run then 'auto' else 'suggest' end), 'has_limits', ap.agent is not null,
            'paused', coalesce(ap.paused, false), 'enabled', coalesce(st.enabled, true),
            'auto_approve_below', coalesce(ap.auto_approve_below, case when ap.agent is null and st.auto_run then st.spend_limit end),
            'daily_action_cap', ap.daily_action_cap, 'daily_spend_cap', ap.daily_spend_cap)
          else json_build_object('mode', coalesce(ws.mode, 'suggest'), 'paused', coalesce(ws.paused, false), 'enabled', coalesce(ws.mode, 'suggest') <> 'off',
            'tools', wa.tools, 'approval_rule', wa.approval_rule) end,
        'd30', brain.agent_track_record(p_tenant, c.agent, c.family, now() - interval '30 days'),
        'd90', brain.agent_track_record(p_tenant, c.agent, c.family, now() - interval '90 days')) order by c.family, c.name)
      from brain.agent_catalog() c
      left join brain.agent_profiles pr on pr.tenant_id = p_tenant and pr.agent = c.agent
      left join hr.departments d on d.id = pr.department_id and d.tenant_id = p_tenant
      left join public.tenant_members om on om.tenant_id = p_tenant and om.user_id = pr.owner_user
      left join auth.users ou on ou.id = om.user_id
      left join lateral (select e.id, nullif(btrim(coalesce(e.first_name, '') || ' ' || coalesce(e.last_name, '')), '') as name from hr.employees e
        where e.tenant_id = p_tenant and e.user_id = om.user_id order by e.end_date nulls first limit 1) oe on true
      left join brain.agent_policies ap on c.family = 'brain' and ap.tenant_id = p_tenant and ap.agent = c.agent
      left join planning.agent_settings st on c.family = 'brain' and st.tenant_id = p_tenant and st.agent = c.agent
      left join core.ai_agent_settings ws on c.family = 'workforce' and ws.tenant_id = p_tenant and ws.agent = c.agent
      left join core.ai_agents wa on c.family = 'workforce' and wa.code = c.agent), '[]'::json));
end;
$$;

-- Owners and admins set an agent's department, human owner and job description.
-- The owner must be a member of the company. An agent on auto can't be left without an owner.
create or replace function brain.save_agent_profile(p_tenant uuid, p_agent text, p_department uuid, p_owner uuid, p_job text)
returns json language plpgsql security definer set search_path to '' as $$
declare
  v_family text;
  v_job text := nullif(btrim(coalesce(p_job, '')), '');
begin
  perform accounting.require_manager(p_tenant);
  select c.family into v_family from brain.agent_catalog() c where c.agent = p_agent;
  if v_family is null then raise exception 'Agent not found'; end if;
  if p_department is not null and not exists (select 1 from hr.departments d where d.id = p_department and d.tenant_id = p_tenant) then
    raise exception 'Choose one of this company''s departments';
  end if;
  if p_owner is not null and not exists (select 1 from public.tenant_members m where m.tenant_id = p_tenant and m.user_id = p_owner) then
    raise exception 'The owner must be a member of this company';
  end if;
  if length(v_job) > 500 then raise exception 'Keep the job description under 500 characters'; end if;
  if p_owner is null and v_family = 'brain' and (
      exists (select 1 from brain.agent_policies a where a.tenant_id = p_tenant and a.agent = p_agent and a.mode = 'auto')
      or exists (select 1 from planning.agent_settings s where s.tenant_id = p_tenant and s.agent = p_agent and s.auto_run
                 and not exists (select 1 from brain.agent_policies a where a.tenant_id = p_tenant and a.agent = p_agent))) then
    raise exception 'This agent runs on auto, so it needs a human owner. Turn auto off first.';
  end if;

  insert into brain.agent_profiles (tenant_id, agent, department_id, owner_user, job, updated_by, updated_at)
    values (p_tenant, p_agent, p_department, p_owner, v_job, auth.uid(), now())
    on conflict (tenant_id, agent) do update set department_id = excluded.department_id, owner_user = excluded.owner_user,
      job = excluded.job, updated_by = excluded.updated_by, updated_at = now();

  if v_family = 'brain' then
    perform planning.audit(p_tenant, null, p_agent, 'profile', jsonb_build_object('department_id', p_department, 'owner_user', p_owner,
      'owner_email', (select u.email from auth.users u where u.id = p_owner), 'job', v_job));
  end if;
  return json_build_object('agent', p_agent, 'department_id', p_department, 'owner_user', p_owner, 'job', v_job);
end;
$$;

-- Auto needs an accountable person: refuse switching an agent to auto (new limits, or the older
-- auto-run switch) unless it has an owner who is still a member. Only fires on the switch to auto,
-- so other edits of rows that are already on auto keep working.
create or replace function brain.agent_auto_needs_owner()
returns trigger language plpgsql security definer set search_path to '' as $$
declare v_on boolean; v_was boolean;
begin
  if tg_table_name = 'agent_policies' then
    v_on := new.mode = 'auto';
    v_was := tg_op = 'UPDATE' and old.mode = 'auto';
  else
    v_on := coalesce(new.auto_run, false);
    v_was := tg_op = 'UPDATE' and coalesce(old.auto_run, false);
  end if;
  if v_on and not v_was and not exists (
      select 1 from brain.agent_profiles pr join public.tenant_members m on m.tenant_id = pr.tenant_id and m.user_id = pr.owner_user
      where pr.tenant_id = new.tenant_id and pr.agent = new.agent) then
    raise exception 'Name a human owner for this agent (Owners and track record) before letting it run on auto' using errcode = '23514';
  end if;
  return new;
end;
$$;

-- create or replace (not drop + create) so the tables are never locked against reads.
create or replace trigger agent_auto_needs_owner before insert or update on brain.agent_policies
  for each row execute function brain.agent_auto_needs_owner();
create or replace trigger agent_auto_needs_owner before insert or update on planning.agent_settings
  for each row execute function brain.agent_auto_needs_owner();

revoke all on function brain.agent_catalog() from public, anon, authenticated;
revoke all on function brain.agent_track_record(uuid, text, text, timestamptz) from public, anon, authenticated;
revoke all on function brain.agent_auto_needs_owner() from public, anon, authenticated;
revoke all on function brain.agent_profiles(uuid) from public, anon;
revoke all on function brain.save_agent_profile(uuid, text, uuid, uuid, text) from public, anon;
grant execute on function brain.agent_profiles(uuid) to authenticated;
grant execute on function brain.save_agent_profile(uuid, text, uuid, uuid, text) to authenticated;

notify pgrst, 'reload schema';
