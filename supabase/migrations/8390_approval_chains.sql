-- 8390 Approval chains with time limits and escalation (Workflow Automation gap).
--
-- An approval chain is a list of steps, each "someone with this role approves, within N hours". A request
-- (for anything: a refund, a discount, a new supplier, a spend) walks the steps in order. Each step has a
-- time limit; when it runs out the request is marked escalated, the escalation role is told, and from then
-- on that role may also decide the step. Every start, decision, escalation and cancel is kept in a log.
--
-- Rules only, no AI. Every request says in plain words who it waits on and when that step is due.
-- Who may decide a step: the step's role, an owner, or (once escalated) the escalation role. Nobody may
-- approve their own request. Tables are read and written only through the functions below.
-- Escalation runs when the overview is opened and hourly via pg_cron (when pg_cron is available).
-- New objects only. Undo: supabase/rollback/8390_approval_chains_down.sql

create table if not exists core.ac8390_chains (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  name text not null check (length(name) between 1 and 120),
  applies_to text not null default 'Anything' check (length(applies_to) between 1 and 80),
  min_amount numeric not null default 0 check (min_amount >= 0),
  steps jsonb not null check (jsonb_typeof(steps) = 'array'),
  escalate_role text not null default 'owner' check (escalate_role in ('owner', 'admin', 'accountant', 'member')),
  is_active boolean not null default true,
  created_by uuid,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (tenant_id, name)
);

create table if not exists core.ac8390_requests (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  chain_id uuid not null references core.ac8390_chains(id) on delete cascade,
  title text not null check (length(title) between 1 and 200),
  reference text,
  amount numeric not null default 0 check (amount >= 0),
  status text not null default 'waiting' check (status in ('waiting', 'approved', 'rejected', 'cancelled')),
  step int not null default 1 check (step > 0),
  step_started_at timestamptz not null default now(),
  due_at timestamptz not null,
  escalated_at timestamptz,
  requested_by uuid not null,
  created_at timestamptz not null default now(),
  closed_at timestamptz
);
create index if not exists ac8390_requests_tenant_idx on core.ac8390_requests (tenant_id, status, due_at);

create table if not exists core.ac8390_log (
  id bigint generated always as identity primary key,
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  request_id uuid not null references core.ac8390_requests(id) on delete cascade,
  step int not null,
  action text not null check (action in ('started', 'approved', 'rejected', 'escalated', 'cancelled')),
  by_user uuid,
  note text,
  at timestamptz not null default now()
);
create index if not exists ac8390_log_request_idx on core.ac8390_log (tenant_id, request_id, at);

alter table core.ac8390_chains enable row level security;
alter table core.ac8390_requests enable row level security;
alter table core.ac8390_log enable row level security;
revoke all on core.ac8390_chains, core.ac8390_requests, core.ac8390_log from public, anon, authenticated;

-- Caller's role in the tenant; raises when the caller is not a member.
create or replace function core.ac8390_role(p_tenant uuid)
returns text language plpgsql stable security definer set search_path to '' as $$
declare v_role text;
begin
  select m.role into v_role from public.tenant_members m where m.tenant_id = p_tenant and m.user_id = auth.uid();
  if v_role is null then raise exception 'Not allowed' using errcode = '42501'; end if;
  return v_role;
end $$;

-- Hours allowed for step p_step of a chain's steps array (defaults to 24).
create or replace function core.ac8390_sla(p_steps jsonb, p_step int)
returns int language sql immutable set search_path to '' as $$
  select coalesce((p_steps -> (p_step - 1) ->> 'sla_hours')::int, 24)
$$;

-- Tell every member holding p_role (best effort; skipped when notifications are not installed).
create or replace function core.ac8390_notify(p_tenant uuid, p_role text, p_title text, p_body text, p_key text)
returns void language plpgsql security definer set search_path to '' as $$
begin
  if to_regclass('crm.notifications') is null then return; end if;
  insert into crm.notifications (tenant_id, user_id, title, body, link, dedupe_key, category)
  select p_tenant, m.user_id, left(p_title, 200), left(p_body, 500), '/dashboard/integrations/approval-chains', p_key || ':' || m.user_id, 'approvals'
    from public.tenant_members m where m.tenant_id = p_tenant and m.role = p_role
  on conflict do nothing;
exception when others then null; -- a notice must never block an approval
end $$;

create or replace function core.ac8390_chain_save(p_tenant uuid, p_id uuid, p_data jsonb)
returns uuid language plpgsql security definer set search_path to '' as $$
declare v_role text := core.ac8390_role(p_tenant); v_steps jsonb := coalesce(p_data -> 'steps', '[]'::jsonb); v_id uuid; s jsonb;
begin
  if v_role not in ('owner', 'admin') then raise exception 'Only an owner or admin can change approval chains' using errcode = '42501'; end if;
  if jsonb_typeof(v_steps) <> 'array' or jsonb_array_length(v_steps) not between 1 and 6 then
    raise exception 'A chain needs between 1 and 6 steps'; end if;
  for s in select * from jsonb_array_elements(v_steps) loop
    if coalesce(s ->> 'role', '') not in ('owner', 'admin', 'accountant', 'member') then raise exception 'Each step needs a role'; end if;
    if coalesce((s ->> 'sla_hours')::int, 0) not between 1 and 720 then raise exception 'Each step needs a time limit between 1 and 720 hours'; end if;
  end loop;
  v_steps := (select jsonb_agg(jsonb_build_object('role', e ->> 'role', 'sla_hours', (e ->> 'sla_hours')::int)) from jsonb_array_elements(v_steps) e);
  if p_id is null then
    insert into core.ac8390_chains (tenant_id, name, applies_to, min_amount, steps, escalate_role, is_active, created_by)
    values (p_tenant, trim(p_data ->> 'name'), coalesce(nullif(trim(p_data ->> 'applies_to'), ''), 'Anything'),
            coalesce((p_data ->> 'min_amount')::numeric, 0), v_steps, coalesce(p_data ->> 'escalate_role', 'owner'),
            coalesce((p_data ->> 'is_active')::boolean, true), auth.uid())
    returning id into v_id;
  else
    update core.ac8390_chains set name = trim(p_data ->> 'name'),
           applies_to = coalesce(nullif(trim(p_data ->> 'applies_to'), ''), 'Anything'),
           min_amount = coalesce((p_data ->> 'min_amount')::numeric, 0), steps = v_steps,
           escalate_role = coalesce(p_data ->> 'escalate_role', 'owner'),
           is_active = coalesce((p_data ->> 'is_active')::boolean, true), updated_at = now()
     where id = p_id and tenant_id = p_tenant returning id into v_id;
    if v_id is null then raise exception 'Chain not found'; end if;
  end if;
  return v_id;
end $$;

create or replace function core.ac8390_chain_delete(p_tenant uuid, p_id uuid)
returns void language plpgsql security definer set search_path to '' as $$
begin
  if core.ac8390_role(p_tenant) not in ('owner', 'admin') then raise exception 'Only an owner or admin can change approval chains' using errcode = '42501'; end if;
  if exists (select 1 from core.ac8390_requests r where r.chain_id = p_id and r.tenant_id = p_tenant and r.status = 'waiting') then
    raise exception 'This chain has requests still waiting. Finish or cancel them first, or switch the chain off.'; end if;
  delete from core.ac8390_chains where id = p_id and tenant_id = p_tenant;
end $$;

create or replace function core.ac8390_start(p_tenant uuid, p_chain uuid, p_title text, p_reference text default null, p_amount numeric default 0)
returns uuid language plpgsql security definer set search_path to '' as $$
declare v_role text := core.ac8390_role(p_tenant); c core.ac8390_chains; v_id uuid;
begin
  if v_role = 'viewer' then raise exception 'Viewers cannot start requests' using errcode = '42501'; end if;
  select * into c from core.ac8390_chains where id = p_chain and tenant_id = p_tenant and is_active;
  if c.id is null then raise exception 'That approval chain is not available'; end if;
  if coalesce(p_amount, 0) < c.min_amount then raise exception 'This chain is for amounts of % or more', c.min_amount; end if;
  insert into core.ac8390_requests (tenant_id, chain_id, title, reference, amount, due_at, requested_by)
  values (p_tenant, c.id, left(trim(p_title), 200), nullif(left(trim(coalesce(p_reference, '')), 120), ''), coalesce(p_amount, 0),
          now() + make_interval(hours => core.ac8390_sla(c.steps, 1)), auth.uid())
  returning id into v_id;
  insert into core.ac8390_log (tenant_id, request_id, step, action, by_user) values (p_tenant, v_id, 1, 'started', auth.uid());
  perform core.ac8390_notify(p_tenant, c.steps -> 0 ->> 'role', 'Approval needed: ' || p_title,
    'Step 1 of ' || c.name || ' waits on you.', 'ac8390:' || v_id || ':1');
  return v_id;
end $$;

create or replace function core.ac8390_decide(p_tenant uuid, p_request uuid, p_approve boolean, p_note text default null)
returns text language plpgsql security definer set search_path to '' as $$
declare v_role text := core.ac8390_role(p_tenant); r core.ac8390_requests; c core.ac8390_chains; v_step_role text; v_total int;
begin
  select * into r from core.ac8390_requests where id = p_request and tenant_id = p_tenant for update;
  if r.id is null or r.status <> 'waiting' then raise exception 'This request is not waiting for a decision'; end if;
  if r.requested_by = auth.uid() then raise exception 'You cannot decide your own request' using errcode = '42501'; end if;
  select * into c from core.ac8390_chains where id = r.chain_id;
  v_step_role := c.steps -> (r.step - 1) ->> 'role';
  v_total := jsonb_array_length(c.steps);
  if not (v_role = 'owner' or v_role = v_step_role or (r.escalated_at is not null and v_role = c.escalate_role)) then
    raise exception 'This step waits on a %', v_step_role using errcode = '42501'; end if;
  insert into core.ac8390_log (tenant_id, request_id, step, action, by_user, note)
  values (p_tenant, r.id, r.step, case when p_approve then 'approved' else 'rejected' end, auth.uid(), nullif(left(trim(coalesce(p_note, '')), 500), ''));
  if not p_approve then
    update core.ac8390_requests set status = 'rejected', closed_at = now() where id = r.id;
    return 'rejected';
  end if;
  if r.step >= v_total then
    update core.ac8390_requests set status = 'approved', closed_at = now() where id = r.id;
    return 'approved';
  end if;
  update core.ac8390_requests set step = r.step + 1, step_started_at = now(), escalated_at = null,
         due_at = now() + make_interval(hours => core.ac8390_sla(c.steps, r.step + 1)) where id = r.id;
  perform core.ac8390_notify(p_tenant, c.steps -> r.step ->> 'role', 'Approval needed: ' || r.title,
    'Step ' || (r.step + 1) || ' of ' || c.name || ' waits on you.', 'ac8390:' || r.id || ':' || (r.step + 1));
  return 'next step';
end $$;

create or replace function core.ac8390_cancel(p_tenant uuid, p_request uuid)
returns void language plpgsql security definer set search_path to '' as $$
declare v_role text := core.ac8390_role(p_tenant); r core.ac8390_requests;
begin
  select * into r from core.ac8390_requests where id = p_request and tenant_id = p_tenant for update;
  if r.id is null or r.status <> 'waiting' then raise exception 'This request is not waiting'; end if;
  if r.requested_by <> auth.uid() and v_role not in ('owner', 'admin') then raise exception 'Only the person who asked, an owner or an admin can cancel' using errcode = '42501'; end if;
  update core.ac8390_requests set status = 'cancelled', closed_at = now() where id = r.id;
  insert into core.ac8390_log (tenant_id, request_id, step, action, by_user) values (p_tenant, r.id, r.step, 'cancelled', auth.uid());
end $$;

-- Escalate every waiting request whose step is past its time limit (once per step). Internal.
create or replace function core.ac8390_sweep(p_tenant uuid)
returns int language plpgsql security definer set search_path to '' as $$
declare x record; n int := 0;
begin
  for x in select r.id, r.step, r.title, c.name, c.escalate_role from core.ac8390_requests r join core.ac8390_chains c on c.id = r.chain_id
            where r.tenant_id = p_tenant and r.status = 'waiting' and r.escalated_at is null and r.due_at < now() for update of r loop
    update core.ac8390_requests set escalated_at = now() where id = x.id;
    insert into core.ac8390_log (tenant_id, request_id, step, action, note)
    values (p_tenant, x.id, x.step, 'escalated', 'Step time limit ran out; passed to ' || x.escalate_role || ' as well');
    perform core.ac8390_notify(p_tenant, x.escalate_role, 'Overdue approval: ' || x.title,
      'Step ' || x.step || ' of ' || x.name || ' is past its time limit. You can now decide it.', 'ac8390esc:' || x.id || ':' || x.step);
    n := n + 1;
  end loop;
  return n;
end $$;

create or replace function core.ac8390_sweep_all()
returns int language plpgsql security definer set search_path to '' as $$
declare t uuid; n int := 0;
begin
  for t in select distinct tenant_id from core.ac8390_requests where status = 'waiting' and escalated_at is null and due_at < now() loop
    n := n + core.ac8390_sweep(t);
  end loop;
  return n;
end $$;

create or replace function core.ac8390_overview(p_tenant uuid)
returns jsonb language plpgsql security definer set search_path to '' as $$
declare v_role text := core.ac8390_role(p_tenant);
begin
  perform core.ac8390_sweep(p_tenant);
  return jsonb_build_object(
    'role', v_role,
    'chains', coalesce((select jsonb_agg(jsonb_build_object('id', c.id, 'name', c.name, 'applies_to', c.applies_to, 'min_amount', c.min_amount,
        'steps', c.steps, 'escalate_role', c.escalate_role, 'is_active', c.is_active,
        'waiting', (select count(*) from core.ac8390_requests r where r.chain_id = c.id and r.status = 'waiting')) order by c.name)
      from core.ac8390_chains c where c.tenant_id = p_tenant), '[]'::jsonb),
    'requests', coalesce((select jsonb_agg(q order by (q ->> 'sort')::int, q ->> 'created_at' desc) from (
      select jsonb_build_object('id', r.id, 'title', r.title, 'reference', r.reference, 'amount', r.amount, 'status', r.status,
        'chain', c.name, 'step', r.step, 'steps', jsonb_array_length(c.steps), 'step_role', c.steps -> (r.step - 1) ->> 'role',
        'escalate_role', c.escalate_role, 'due_at', r.due_at, 'escalated_at', r.escalated_at, 'created_at', r.created_at,
        'closed_at', r.closed_at, 'mine', r.requested_by = auth.uid(),
        'requested_by', coalesce((select u.email from auth.users u where u.id = r.requested_by), 'someone'),
        'can_decide', r.status = 'waiting' and r.requested_by <> auth.uid() and (v_role = 'owner'
          or v_role = c.steps -> (r.step - 1) ->> 'role' or (r.escalated_at is not null and v_role = c.escalate_role)),
        'sort', case r.status when 'waiting' then 0 else 1 end) q
      from core.ac8390_requests r join core.ac8390_chains c on c.id = r.chain_id
      where r.tenant_id = p_tenant and (r.status = 'waiting' or r.closed_at > now() - interval '90 days')
      order by r.created_at desc limit 300) s), '[]'::jsonb),
    'log', coalesce((select jsonb_agg(jsonb_build_object('request_id', l.request_id, 'step', l.step, 'action', l.action, 'note', l.note, 'at', l.at,
        'by', coalesce((select u.email from auth.users u where u.id = l.by_user), 'ErpJoy')) order by l.at)
      from core.ac8390_log l where l.tenant_id = p_tenant and l.at > now() - interval '90 days'), '[]'::jsonb)
  );
end $$;

revoke all on function core.ac8390_role(uuid), core.ac8390_sla(jsonb, int), core.ac8390_notify(uuid, text, text, text, text),
  core.ac8390_sweep(uuid), core.ac8390_sweep_all() from public, anon, authenticated;
revoke all on function core.ac8390_chain_save(uuid, uuid, jsonb), core.ac8390_chain_delete(uuid, uuid),
  core.ac8390_start(uuid, uuid, text, text, numeric), core.ac8390_decide(uuid, uuid, boolean, text),
  core.ac8390_cancel(uuid, uuid), core.ac8390_overview(uuid) from public, anon;
grant execute on function core.ac8390_chain_save(uuid, uuid, jsonb), core.ac8390_chain_delete(uuid, uuid),
  core.ac8390_start(uuid, uuid, text, text, numeric), core.ac8390_decide(uuid, uuid, boolean, text),
  core.ac8390_cancel(uuid, uuid), core.ac8390_overview(uuid) to authenticated;

-- Hourly escalation sweep, when pg_cron is installed.
do $$
begin
  if exists (select 1 from pg_extension where extname = 'pg_cron')
     and not exists (select 1 from cron.job where jobname = 'approval-chains-escalate') then
    perform cron.schedule('approval-chains-escalate', '7 * * * *', 'select core.ac8390_sweep_all()');
  end if;
end $$;
