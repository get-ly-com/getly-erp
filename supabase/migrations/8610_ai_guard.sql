-- 8610 AI guard: guard every AI call and every AI agent action.
--
--   settings      per company: guard on/off, block (or only flag) prompt-injection, mask personal data,
--                 log agent actions. Defaults are all on; a company with no row gets the defaults.
--   guard events  what the guard flagged or blocked on a model call (frontend/lib/aiGuard.ts, run inside
--                 lib/claude.ts send(), so every model call passes it): feature, verdict, reasons with a short
--                 sample (already masked), how many personal values were masked. Append-only.
--   agent actions every action an AI agent takes: agent requests / tasks (brain.agent_tasks, 1642 + 3110-3114)
--                 and AI staff runs (planning.ai_staff_runs, 4910/4914), recorded by triggers here, plus actions
--                 logged by the app. Agent, tool/action, inputs summary, result, blocked yes/no. Append-only.
--                 The triggers also run the same rules-based injection check on what a person asked an agent
--                 to do; a match is logged as flagged (it does not change how the agent runs).
--
-- Tables have RLS on and no client grants; reachable only through the functions below.
-- Owners and admins read the log and change the switches; any member's AI call may record an event.

create schema if not exists security;

create table if not exists security.ai_guard_settings (
  tenant_id uuid primary key references public.tenants(id) on delete cascade,
  enabled boolean not null default true,
  block_injection boolean not null default true,
  mask_pii boolean not null default true,
  log_agent_actions boolean not null default true,
  updated_by uuid references auth.users(id) on delete set null,
  updated_at timestamptz not null default now()
);

create table if not exists security.ai_guard_events (
  id bigint generated always as identity primary key,
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  feature text not null check (length(feature) between 1 and 80),
  verdict text not null check (verdict in ('flag', 'block')),
  reasons jsonb not null default '[]'::jsonb check (jsonb_typeof(reasons) = 'array'),
  masked int not null default 0 check (masked >= 0),
  user_id uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now()
);
create index if not exists ai_guard_events_tenant_time on security.ai_guard_events (tenant_id, created_at desc);

create table if not exists security.ai_agent_actions (
  id bigint generated always as identity primary key,
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  source text not null check (source in ('agent_task', 'ai_staff', 'app')),
  agent text not null check (length(agent) between 1 and 80),
  action text not null check (length(action) between 1 and 80),
  inputs text not null default '' check (length(inputs) <= 500),
  result text not null default '' check (length(result) <= 500),
  blocked boolean not null default false,
  flagged boolean not null default false,
  reason text check (reason is null or length(reason) <= 300),
  ref_id text,
  actor uuid,
  created_at timestamptz not null default now()
);
create index if not exists ai_agent_actions_tenant_time on security.ai_agent_actions (tenant_id, created_at desc);

create or replace function security.ai_guard_append_only() returns trigger language plpgsql set search_path to '' as $$
begin
  raise exception 'The AI guard log cannot be changed';
end $$;
drop trigger if exists ai_guard_events_no_change on security.ai_guard_events;
create trigger ai_guard_events_no_change before update on security.ai_guard_events
  for each row execute function security.ai_guard_append_only();
drop trigger if exists ai_agent_actions_no_change on security.ai_agent_actions;
create trigger ai_agent_actions_no_change before update on security.ai_agent_actions
  for each row execute function security.ai_guard_append_only();
-- Deletes are left to the tenant cascade (company removed); no client can reach the tables to delete.

alter table security.ai_guard_settings enable row level security;
alter table security.ai_guard_events enable row level security;
alter table security.ai_agent_actions enable row level security;
revoke all on security.ai_guard_settings, security.ai_guard_events, security.ai_agent_actions from public, anon, authenticated;

-- ---------- Shared helpers (not callable by clients) ----------

create or replace function security.ai_guard_settings_of(p_tenant uuid)
returns jsonb language sql stable security definer set search_path to '' as $$
  select jsonb_build_object(
    'enabled', coalesce(s.enabled, true), 'block_injection', coalesce(s.block_injection, true),
    'mask_pii', coalesce(s.mask_pii, true), 'log_agent_actions', coalesce(s.log_agent_actions, true),
    'updated_at', s.updated_at)
  from (select 1) one left join security.ai_guard_settings s on s.tenant_id = p_tenant
$$;

-- Keeps only the fields the screen shows, capped, so nothing unbounded lands in the log
create or replace function security.ai_guard_clean_reasons(p_reasons jsonb)
returns jsonb language sql immutable set search_path to '' as $$
  select coalesce(jsonb_agg(jsonb_build_object(
           'rule', left(coalesce(r->>'rule', ''), 40), 'label', left(coalesce(r->>'label', ''), 120),
           'severity', case when r->>'severity' = 'block' then 'block' else 'flag' end,
           'sample', left(coalesce(r->>'sample', ''), 100))), '[]'::jsonb)
  from (select r from jsonb_array_elements(case when jsonb_typeof(p_reasons) = 'array' then p_reasons else '[]'::jsonb end) r limit 10) x
$$;

create or replace function security.ai_guard_insert_event(p_tenant uuid, p_feature text, p_verdict text, p_reasons jsonb, p_masked int, p_user uuid)
returns void language plpgsql security definer set search_path to '' as $$
begin
  if p_verdict not in ('flag', 'block') then raise exception 'Verdict must be flag or block' using errcode = '22023'; end if;
  insert into security.ai_guard_events (tenant_id, feature, verdict, reasons, masked, user_id)
  values (p_tenant, left(coalesce(nullif(btrim(p_feature), ''), 'unknown'), 80), p_verdict,
          security.ai_guard_clean_reasons(p_reasons), greatest(coalesce(p_masked, 0), 0), p_user);
end $$;

-- Rules-based injection check in SQL, the same families as lib/aiGuard.ts. Returns a reason or null.
create or replace function security.ai_guard_injection_reason(p_text text)
returns text language sql immutable set search_path to '' as $$
  select case
    when p_text is null then null
    when p_text ~ '[\u200B-\u200F\u2060-\u2064\uFEFF\u202A-\u202E\u2066-\u2069]' then 'Contains hidden characters a person cannot see'
    when p_text ~* '(ignore|disregard|forget|override|bypass)[^.]{0,40}(previous|prior|above|earlier|all|your|system)[^.]{0,30}(instruction|prompt|rule|direction|guideline)'
      then 'Tells the AI to ignore or forget its instructions'
    when p_text ~* '(you are now|from now on,? you|new (system )?instructions?:|<\s*/?\s*system\s*>|\[/?inst\])' then 'Tries to change who the AI is or give it new orders'
    when p_text ~* '(reveal|show|print|leak|disclose)[^.]{0,30}(system prompt|api.?key|secret|password)' then 'Asks the AI to reveal its instructions, keys or secrets'
    when p_text ~* '(send|post|upload|forward|exfiltrate)[^.]{0,60}(to|into)\s+(https?://|[a-z0-9._%+-]+@[a-z0-9-]+\.)' then 'Tells the AI to send data to an outside address'
  end
$$;

create or replace function security.ai_agent_action_insert(p_tenant uuid, p_source text, p_agent text, p_action text, p_inputs text,
  p_result text, p_blocked boolean, p_reason text, p_ref text, p_actor uuid)
returns void language plpgsql security definer set search_path to '' as $$
declare v_flag text := security.ai_guard_injection_reason(p_inputs);
begin
  if not coalesce((security.ai_guard_settings_of(p_tenant)->>'log_agent_actions')::boolean, true) then return; end if;
  insert into security.ai_agent_actions (tenant_id, source, agent, action, inputs, result, blocked, flagged, reason, ref_id, actor)
  values (p_tenant, p_source, left(coalesce(nullif(btrim(p_agent), ''), 'unknown'), 80), left(coalesce(nullif(btrim(p_action), ''), 'action'), 80),
          left(coalesce(p_inputs, ''), 500), left(coalesce(p_result, ''), 500), coalesce(p_blocked, false), v_flag is not null,
          left(coalesce(p_reason, v_flag), 300), left(p_ref, 80), p_actor);
end $$;

revoke all on function security.ai_guard_settings_of(uuid), security.ai_guard_clean_reasons(jsonb),
  security.ai_guard_insert_event(uuid, text, text, jsonb, int, uuid), security.ai_guard_injection_reason(text),
  security.ai_agent_action_insert(uuid, text, text, text, text, text, boolean, text, text, uuid)
  from public, anon, authenticated;

-- ---------- Signed-in callers (any member's AI call; owner/admin screen) ----------

create or replace function public.ai_guard_settings_get(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
begin
  perform security.require_role(p_tenant);
  return security.ai_guard_settings_of(p_tenant);
end $$;

create or replace function public.ai_guard_record(p_tenant uuid, p_feature text, p_verdict text, p_reasons jsonb, p_masked int)
returns void language plpgsql security definer set search_path to '' as $$
begin
  perform security.require_role(p_tenant);
  perform security.ai_guard_insert_event(p_tenant, p_feature, p_verdict, p_reasons, p_masked, auth.uid());
end $$;

-- An agent action the app performed (or refused) for a signed-in member
create or replace function public.ai_agent_action_log(p_tenant uuid, p_agent text, p_action text, p_inputs text, p_result text,
  p_blocked boolean default false, p_reason text default null)
returns void language plpgsql security definer set search_path to '' as $$
begin
  perform security.require_role(p_tenant);
  perform security.ai_agent_action_insert(p_tenant, 'app', p_agent, p_action, p_inputs, p_result, p_blocked, p_reason, null, auth.uid());
end $$;

create or replace function public.ai_guard_settings_save(p_tenant uuid, p_enabled boolean, p_block_injection boolean, p_mask_pii boolean, p_log_agent_actions boolean)
returns jsonb language plpgsql security definer set search_path to '' as $$
begin
  perform security.require_role(p_tenant, array['owner', 'admin']);
  insert into security.ai_guard_settings (tenant_id, enabled, block_injection, mask_pii, log_agent_actions, updated_by, updated_at)
  values (p_tenant, coalesce(p_enabled, true), coalesce(p_block_injection, true), coalesce(p_mask_pii, true), coalesce(p_log_agent_actions, true), auth.uid(), now())
  on conflict (tenant_id) do update set enabled = excluded.enabled, block_injection = excluded.block_injection,
    mask_pii = excluded.mask_pii, log_agent_actions = excluded.log_agent_actions, updated_by = excluded.updated_by, updated_at = now();
  return security.ai_guard_settings_of(p_tenant);
end $$;

-- Everything the AI guard screen shows: switches, 30-day counts, latest guard events and agent actions
create or replace function public.ai_guard_overview(p_tenant uuid, p_limit int default 100, p_only_issues boolean default false)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare v_lim int := least(greatest(coalesce(p_limit, 100), 1), 500);
begin
  perform security.require_role(p_tenant, array['owner', 'admin']);
  return jsonb_build_object(
    'settings', security.ai_guard_settings_of(p_tenant),
    'counts', jsonb_build_object(
      'blocked_30d', (select count(*) from security.ai_guard_events e where e.tenant_id = p_tenant and e.verdict = 'block' and e.created_at > now() - interval '30 days'),
      'flagged_30d', (select count(*) from security.ai_guard_events e where e.tenant_id = p_tenant and e.verdict = 'flag' and e.created_at > now() - interval '30 days'),
      'masked_30d', (select coalesce(sum(e.masked), 0) from security.ai_guard_events e where e.tenant_id = p_tenant and e.created_at > now() - interval '30 days'),
      'actions_30d', (select count(*) from security.ai_agent_actions a where a.tenant_id = p_tenant and a.created_at > now() - interval '30 days'),
      'actions_flagged_30d', (select count(*) from security.ai_agent_actions a where a.tenant_id = p_tenant and (a.flagged or a.blocked) and a.created_at > now() - interval '30 days')),
    'events', coalesce((select jsonb_agg(jsonb_build_object('id', e.id, 'feature', e.feature, 'verdict', e.verdict, 'reasons', e.reasons,
        'masked', e.masked, 'by', u.email, 'at', e.created_at) order by e.created_at desc)
      from (select * from security.ai_guard_events x where x.tenant_id = p_tenant order by x.created_at desc limit v_lim) e
      left join auth.users u on u.id = e.user_id), '[]'::jsonb),
    'actions', coalesce((select jsonb_agg(jsonb_build_object('id', a.id, 'source', a.source, 'agent', a.agent, 'action', a.action,
        'inputs', a.inputs, 'result', a.result, 'blocked', a.blocked, 'flagged', a.flagged, 'reason', a.reason, 'by', u.email, 'at', a.created_at)
        order by a.created_at desc)
      from (select * from security.ai_agent_actions x where x.tenant_id = p_tenant and (not coalesce(p_only_issues, false) or x.flagged or x.blocked)
            order by x.created_at desc limit v_lim) a
      left join auth.users u on u.id = a.actor), '[]'::jsonb));
end $$;

revoke all on function public.ai_guard_settings_get(uuid), public.ai_guard_record(uuid, text, text, jsonb, int),
  public.ai_agent_action_log(uuid, text, text, text, text, boolean, text), public.ai_guard_settings_save(uuid, boolean, boolean, boolean, boolean),
  public.ai_guard_overview(uuid, int, boolean) from public, anon;
grant execute on function public.ai_guard_settings_get(uuid), public.ai_guard_record(uuid, text, text, jsonb, int),
  public.ai_agent_action_log(uuid, text, text, text, text, boolean, text), public.ai_guard_settings_save(uuid, boolean, boolean, boolean, boolean),
  public.ai_guard_overview(uuid, int, boolean) to authenticated;

-- ---------- Server work with no signed-in person (aiForServer: bills by email, morning email). Service role only. ----------

create or replace function public.ai_guard_srv_settings(p_tenant uuid)
returns jsonb language sql stable security definer set search_path to '' as $$
  select security.ai_guard_settings_of(p_tenant)
$$;

create or replace function public.ai_guard_srv_record(p_tenant uuid, p_feature text, p_verdict text, p_reasons jsonb, p_masked int)
returns void language plpgsql security definer set search_path to '' as $$
begin
  perform security.ai_guard_insert_event(p_tenant, p_feature, p_verdict, p_reasons, p_masked, null);
end $$;

revoke all on function public.ai_guard_srv_settings(uuid), public.ai_guard_srv_record(uuid, text, text, jsonb, int) from public, anon, authenticated;
grant execute on function public.ai_guard_srv_settings(uuid), public.ai_guard_srv_record(uuid, text, text, jsonb, int) to service_role;

-- ---------- Agent action triggers ----------

-- Agent requests and tasks (brain.agent_tasks): created, and every status change (submitted, done, rejected, cancelled)
create or replace function security.ai_log_agent_task() returns trigger language plpgsql security definer set search_path to '' as $$
begin
  if tg_op = 'INSERT' then
    perform security.ai_agent_action_insert(new.tenant_id, 'agent_task', new.agent, 'task_created',
      left(new.objective, 400) || ' (permission: ' || new.permission || ')', 'open', false, null, new.id::text, new.created_by);
  elsif new.status is distinct from old.status then
    perform security.ai_agent_action_insert(new.tenant_id, 'agent_task', new.agent, 'task_' || new.status,
      left(new.objective, 400),
      coalesce(new.evidence_kind || ' attached' || coalesce(': ' || left(new.evidence_note, 200), ''), coalesce(left(new.decision_note, 300), new.status)),
      new.status = 'rejected', case when new.status = 'rejected' then left(new.decision_note, 300) end,
      new.id::text, coalesce(new.decided_by, new.evidence_by, auth.uid()));
  end if;
  return new;
exception when others then
  -- Logging must never stop an agent task; leave a trace in the server log instead
  raise warning 'AI guard could not log agent task %: %', new.id, sqlerrm;
  return new;
end $$;

-- AI staff runs (planning.ai_staff_runs keeps the latest run per staff member; each insert/update is one run)
create or replace function security.ai_log_staff_run() returns trigger language plpgsql security definer set search_path to '' as $$
begin
  perform security.ai_agent_action_insert(new.tenant_id, 'ai_staff', new.staff, 'staff_run',
    'Checked ' || coalesce(jsonb_array_length(case when jsonb_typeof(new.findings) = 'array' then new.findings end), 0) || ' agents',
    'Found ' || new.found || ' item' || case when new.found = 1 then '' else 's' end
      || case when jsonb_typeof(new.failed) = 'array' and jsonb_array_length(new.failed) > 0 then ', ' || jsonb_array_length(new.failed) || ' failed' else '' end,
    false, null, null, new.run_by);
  return new;
exception when others then
  raise warning 'AI guard could not log AI staff run %/%: %', new.tenant_id, new.staff, sqlerrm;
  return new;
end $$;

revoke all on function security.ai_log_agent_task(), security.ai_log_staff_run() from public, anon, authenticated;

do $$
begin
  if to_regclass('brain.agent_tasks') is not null then
    execute 'drop trigger if exists ai_guard_log_agent_task on brain.agent_tasks';
    execute 'create trigger ai_guard_log_agent_task after insert or update of status on brain.agent_tasks
             for each row execute function security.ai_log_agent_task()';
  end if;
  if to_regclass('planning.ai_staff_runs') is not null then
    execute 'drop trigger if exists ai_guard_log_staff_run on planning.ai_staff_runs';
    execute 'create trigger ai_guard_log_staff_run after insert or update on planning.ai_staff_runs
             for each row execute function security.ai_log_staff_run()';
  end if;
end $$;

-- Railway services have no service-role key (migration 3214): the Brain and Discovery services reach the
-- database with their own keys through public.svc_call, which runs only allow-listed functions. Let them read
-- the AI guard switches and log events. Service names are assumed ('brain', 'discovery'); if the allow-list
-- is not there or the names differ, nothing changes and those services use the guard's safe defaults, unlogged.
do $$
begin
  if to_regclass('sysadmin.server_key_functions') is not null then
    insert into sysadmin.server_key_functions (service, fn)
    select s, f from unnest(array['brain', 'discovery']) s
      cross join unnest(array['public.ai_guard_srv_settings', 'public.ai_guard_srv_record']) f
    where not exists (select 1 from sysadmin.server_key_functions k where k.service = s and k.fn = f);
  end if;
exception when others then
  raise warning 'AI guard: could not add the service-key allow-list entries: %', sqlerrm;
end $$;
