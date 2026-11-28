-- 1649: Agent learning: an evidence-based capability level per agent, level changes that only a person
-- approves (and can roll back), and a reviewed learning record for agent lessons.
--
-- Level = evidence, not permission. The level is counted from the agent's own record in this company over
-- the last 90 days (human decisions on its proposals, edits, rejections, measured outcomes, tasks accepted).
-- A level only makes an agent ELIGIBLE for more autonomy. What an agent may actually do (auto on,
-- auto_approve_below, spend caps) is still set on the existing limits screen (brain.save_agent_policy) by an
-- owner or admin. This migration does not change any limit.
--
-- Levels (all counts over the last 90 days; each level also needs everything the level below needs):
--   1 Beginner             fewer than 10 human decisions ("not enough history"), or below Intermediate
--   2 Intermediate         10+ decisions, 60%+ approved (as-is or after edit)
--   3 Expert               25+ decisions, 75%+ approved as-is, rejected 15% or less
--   4 Pro                  50+ decisions, 85%+ as-is, rejected 10% or less, 10+ measured outcomes with 60%+ worked
--   5 Ultra Pro            100+ decisions, 90%+ as-is, rejected 5% or less, 25+ outcomes with 70%+ worked,
--                          3+ tasks accepted and 10% or less of decided tasks sent back
--   6 Advanced Autonomous  200+ decisions, 95%+ as-is, rejected 3% or less, 50+ outcomes with 80%+ worked,
--                          10+ tasks accepted, 5% or less sent back, failed runs 2% or less of approved
-- Decisions = proposals a person approved (as-is or with items taken out) or rejected; auto runs are not
-- decisions. AI workforce agents: accepted outputs count as approved as-is, dismissed as rejected; they have
-- no edits or measured outcomes here, so they stop at Expert until they do.
--
-- Granted level: starts at Beginner. A request is raised when the evidence level is above the granted level;
-- an owner or admin approves or declines it. Owners/admins can also lower a level or roll back to the
-- previous one. Nobody can set a granted level above the evidence level at that moment. An agent run
-- (planning.run_agent) can never approve, grant or roll back (brain.in_agent_run from 1642, same rule as 1640).
-- Every change is a new history row; nothing is overwritten.
--
-- Lessons: planning.lesson_records is a reviewed record on top of the existing automatic lessons
-- (planning.agent_lessons). Each record has its source (this company's own decisions and/or outcomes),
-- the evidence ids (proposals / outcomes of this company and this agent only), confidence from the sample
-- size (under 5 low, 5-19 medium, 20+ high), a status (proposed -> approved -> active -> retired) and a
-- version history. Only an approved record can be made active. When a record is linked to an automatic
-- lesson, that lesson only becomes 'active' through the record (a new trigger keeps it at 'learning'
-- otherwise); pinned/off set by a manager are unchanged. Strictly per company: no cross-company reads.
--
-- Rules only, no AI. Requires 1639 (brain.agent_catalog) and 1642 (brain.agent_tasks, brain.in_agent_run).
-- Additive only: new tables, new functions, one new trigger. Undo: supabase/rollback/1649_agent_learning_down.sql

set local lock_timeout = '10s';

-- ---------------------------------------------------------------- levels

create table if not exists brain.agent_level_requests (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  agent text not null check (length(agent) between 1 and 40),
  from_level int not null check (from_level between 1 and 6),
  to_level int not null check (to_level between 1 and 6),
  evidence jsonb not null,
  status text not null default 'pending' check (status in ('pending', 'approved', 'declined', 'replaced')),
  note text check (note is null or length(note) <= 500),
  requested_by uuid,
  requested_at timestamptz not null default now(),
  decided_by uuid,
  decided_at timestamptz,
  decision_note text check (decision_note is null or length(decision_note) <= 500),
  check (to_level > from_level)
);
create unique index if not exists agent_level_requests_one_pending on brain.agent_level_requests (tenant_id, agent) where status = 'pending';
alter table brain.agent_level_requests enable row level security;
revoke all on brain.agent_level_requests from public, anon, authenticated;

create table if not exists brain.agent_level_grants (
  id uuid primary key default gen_random_uuid(),
  seq bigint generated always as identity,
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  agent text not null check (length(agent) between 1 and 40),
  level int not null check (level between 1 and 6),
  previous_level int not null check (previous_level between 1 and 6),
  evidence_level int not null check (evidence_level between 1 and 6),
  evidence jsonb not null,
  kind text not null check (kind in ('grant', 'lower', 'rollback')),
  request_id uuid references brain.agent_level_requests(id) on delete set null,
  note text check (note is null or length(note) <= 500),
  granted_by uuid not null,
  granted_at timestamptz not null default now(),
  check (level <= evidence_level)
);
create index if not exists agent_level_grants_idx on brain.agent_level_grants (tenant_id, agent, seq desc);
alter table brain.agent_level_grants enable row level security;
revoke all on brain.agent_level_grants from public, anon, authenticated;

create or replace function brain.agent_level_name(p_level int)
returns text language sql immutable set search_path to '' as $$
  select (array['Beginner', 'Intermediate', 'Expert', 'Pro', 'Ultra Pro', 'Advanced Autonomous'])[p_level];
$$;

-- The agent's record in this company over the last 90 days, counted from its own history only.
create or replace function brain.agent_level_counts(p_tenant uuid, p_agent text)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare
  v_since timestamptz := now() - interval '90 days';
  v_family text;
  r jsonb;
begin
  select c.family into v_family from brain.agent_catalog() c where c.agent = p_agent;
  if v_family = 'workforce' then
    select jsonb_build_object(
      'as_is', count(*) filter (where status in ('accepted', 'failed')),
      'edited', 0,
      'rejected', count(*) filter (where status = 'dismissed'),
      'failed', count(*) filter (where status = 'failed'),
      'worked', 0, 'no_result', 0)
    into r from core.ai_agent_outputs
    where tenant_id = p_tenant and agent = p_agent and coalesce(decided_at, created_at) >= v_since;
  else
    select jsonb_build_object(
      'as_is', count(*) filter (where status in ('approved', 'done', 'failed') and not coalesce(auto, false) and coalesce(cardinality(skipped), 0) = 0),
      'edited', count(*) filter (where status in ('approved', 'done', 'failed') and not coalesce(auto, false) and coalesce(cardinality(skipped), 0) > 0),
      'rejected', count(*) filter (where status = 'rejected' and not coalesce(auto, false)),
      'failed', count(*) filter (where status = 'failed'))
    into r from planning.agent_proposals
    where tenant_id = p_tenant and agent = p_agent and coalesce(decided_at, created_at) >= v_since;
    r := r || (select jsonb_build_object('worked', count(*) filter (where outcome = 'worked'), 'no_result', count(*) filter (where outcome = 'no_result'))
               from planning.agent_outcomes where tenant_id = p_tenant and agent = p_agent and measured_at >= v_since);
  end if;
  r := r || (select jsonb_build_object('tasks_accepted', count(*) filter (where status = 'done'), 'tasks_sent_back', count(*) filter (where status = 'rejected'))
             from brain.agent_tasks where tenant_id = p_tenant and agent = p_agent and decided_at >= v_since);
  return r || jsonb_build_object('family', v_family, 'days', 90,
    'decisions', (r->>'as_is')::int + (r->>'edited')::int + (r->>'rejected')::int,
    'measured', (r->>'worked')::int + (r->>'no_result')::int);
end $$;

-- What a level needs that this record doesn't have yet (empty = meets it). Level 1 needs nothing.
create or replace function brain.agent_level_unmet(e jsonb, p_level int)
returns text[] language plpgsql immutable set search_path to '' as $$
declare
  n int := (e->>'decisions')::int; a int := (e->>'as_is')::int; ed int := (e->>'edited')::int; rj int := (e->>'rejected')::int;
  m int := (e->>'measured')::int; w int := (e->>'worked')::int; f int := (e->>'failed')::int;
  ta int := (e->>'tasks_accepted')::int; tb int := (e->>'tasks_sent_back')::int;
  out text[] := '{}';
  need_n int; need_asis int; max_rej int; need_m int; need_w int; need_ta int; max_tb int; max_f int;
begin
  if p_level <= 1 then return out; end if;
  if p_level = 2 then
    if n < 10 then out := out || format('%s decisions (has %s)', 10, n); end if;
    if n > 0 and (a + ed) * 100 < 60 * n then out := out || format('60%% approved (has %s%%)', round(100.0 * (a + ed) / n)); end if;
    if n = 0 then out := out || '60% approved (no decisions yet)'::text; end if;
    return out;
  end if;
  need_n := (array[0, 0, 25, 50, 100, 200])[p_level];
  need_asis := (array[0, 0, 75, 85, 90, 95])[p_level];
  max_rej := (array[0, 0, 15, 10, 5, 3])[p_level];
  need_m := (array[0, 0, 0, 10, 25, 50])[p_level];
  need_w := (array[0, 0, 0, 60, 70, 80])[p_level];
  need_ta := (array[0, 0, 0, 0, 3, 10])[p_level];
  max_tb := (array[100, 100, 100, 100, 10, 5])[p_level];
  max_f := (array[100, 100, 100, 100, 100, 2])[p_level];
  if n < need_n then out := out || format('%s decisions (has %s)', need_n, n); end if;
  if n = 0 or a * 100 < need_asis * n then out := out || format('%s%% approved as-is (has %s%%)', need_asis, case when n = 0 then 0 else round(100.0 * a / n) end); end if;
  if n > 0 and rj * 100 > max_rej * n then out := out || format('at most %s%% rejected (has %s%%)', max_rej, round(100.0 * rj / n)); end if;
  if need_m > 0 then
    if m < need_m then out := out || format('%s measured outcomes (has %s)', need_m, m); end if;
    if m = 0 or w * 100 < need_w * m then out := out || format('%s%% of outcomes worked (has %s%%)', need_w, case when m = 0 then 0 else round(100.0 * w / m) end); end if;
  end if;
  if need_ta > 0 then
    if ta < need_ta then out := out || format('%s tasks accepted (has %s)', need_ta, ta); end if;
    if ta + tb > 0 and tb * 100 > max_tb * (ta + tb) then out := out || format('at most %s%% of tasks sent back (has %s%%)', max_tb, round(100.0 * tb / (ta + tb))); end if;
  end if;
  if max_f < 100 and (a + ed) > 0 and f * 100 > max_f * (a + ed) then out := out || format('at most %s%% failed runs (has %s%%)', max_f, round(100.0 * f / (a + ed))); end if;
  return out;
end $$;

-- Evidence level with the reason, and what the next level still needs.
create or replace function brain.agent_level_evidence(p_tenant uuid, p_agent text)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare e jsonb := brain.agent_level_counts(p_tenant, p_agent); lvl int := 1; i int; n int; why text;
begin
  for i in 2..6 loop
    exit when cardinality(brain.agent_level_unmet(e, i)) > 0;
    lvl := i;
  end loop;
  n := (e->>'decisions')::int;
  if n < 10 then
    why := format('Not enough history: %s %s in %s days (needs 10)', n, case when n = 1 then 'decision' else 'decisions' end, e->>'days');
  else
    why := format('%s decisions, %s%% approved as-is, %s edited, %s rejected', n, round(100.0 * (e->>'as_is')::int / n), e->>'edited', e->>'rejected')
      || case when (e->>'measured')::int > 0 then format(', %s of %s measured outcomes worked', e->>'worked', e->>'measured') else '' end
      || case when (e->>'tasks_accepted')::int + (e->>'tasks_sent_back')::int > 0 then format(', %s tasks accepted', e->>'tasks_accepted') else '' end
      || format(' in %s days', e->>'days');
  end if;
  return e || jsonb_build_object('level', lvl, 'level_name', brain.agent_level_name(lvl),
    'why', why || ' → ' || brain.agent_level_name(lvl),
    'next_needs', case when lvl < 6 then to_jsonb(brain.agent_level_unmet(e, lvl + 1)) else '[]'::jsonb end);
end $$;

create or replace function brain.agent_granted_level(p_tenant uuid, p_agent text)
returns int language sql stable security definer set search_path to '' as $$
  select coalesce((select g.level from brain.agent_level_grants g where g.tenant_id = p_tenant and g.agent = p_agent
                   order by g.seq desc limit 1), 1);
$$;

-- Every agent: evidence level and why, granted level, pending request, history. Any member can read it.
create or replace function brain.agent_levels(p_tenant uuid)
returns json language plpgsql stable security definer set search_path to '' as $$
declare v_role text := brain.role_in(p_tenant);
begin
  if auth.uid() is null or v_role is null then raise exception 'Company not found' using errcode = '42501'; end if;
  return json_build_object('role', v_role, 'can_decide', v_role in ('owner', 'admin'),
    'agents', coalesce((select json_agg(json_build_object(
        'agent', x.agent, 'family', x.family, 'name', x.name,
        'evidence', x.ev, 'evidence_level', (x.ev->>'level')::int, 'granted_level', x.granted,
        'granted_name', brain.agent_level_name(x.granted),
        'eligible', (x.ev->>'level')::int > x.granted,
        'above_evidence', x.granted > (x.ev->>'level')::int,
        'pending', (select json_build_object('id', q.id, 'from_level', q.from_level, 'to_level', q.to_level,
            'to_name', brain.agent_level_name(q.to_level), 'requested_at', q.requested_at, 'note', q.note)
          from brain.agent_level_requests q where q.tenant_id = p_tenant and q.agent = x.agent and q.status = 'pending'),
        'history', coalesce((select json_agg(json_build_object('id', g.id, 'level', g.level, 'level_name', brain.agent_level_name(g.level),
            'previous_level', g.previous_level, 'kind', g.kind, 'note', g.note, 'evidence_why', g.evidence->>'why',
            'by', u.email, 'at', g.granted_at) order by g.seq desc)
          from (select * from brain.agent_level_grants g0 where g0.tenant_id = p_tenant and g0.agent = x.agent order by g0.seq desc limit 20) g
          left join auth.users u on u.id = g.granted_by), '[]'::json))
        order by (x.ev->>'decisions')::int desc, x.name)
      from (select c.agent, c.family, c.name, brain.agent_level_evidence(p_tenant, c.agent) ev, brain.agent_granted_level(p_tenant, c.agent) granted
            from brain.agent_catalog() c) x), '[]'::json));
end $$;

-- Raise a request for one agent (p_agent) or every eligible agent (p_agent null). Any member may ask,
-- and so may an agent run on behalf of a person; only an owner or admin decides.
create or replace function brain.request_agent_level(p_tenant uuid, p_agent text default null, p_note text default null)
returns json language plpgsql security definer set search_path to '' as $$
declare c record; e jsonb; g int; v_n int := 0; v_note text := nullif(btrim(coalesce(p_note, '')), '');
begin
  if auth.uid() is null or brain.role_in(p_tenant) is null then raise exception 'Company not found' using errcode = '42501'; end if;
  if length(v_note) > 500 then raise exception 'Keep the note under 500 characters'; end if;
  if p_agent is not null and not exists (select 1 from brain.agent_catalog() x where x.agent = p_agent) then raise exception 'Agent not found'; end if;
  for c in select x.agent from brain.agent_catalog() x where p_agent is null or x.agent = p_agent loop
    e := brain.agent_level_evidence(p_tenant, c.agent);
    g := brain.agent_granted_level(p_tenant, c.agent);
    if (e->>'level')::int <= g then
      if p_agent is not null then raise exception 'Not eligible: the record supports % and % is already granted', e->>'level_name', brain.agent_level_name(g); end if;
      continue;
    end if;
    -- A newer request replaces an older pending one with the latest evidence
    update brain.agent_level_requests set status = 'replaced', decided_at = now()
      where tenant_id = p_tenant and agent = c.agent and status = 'pending';
    insert into brain.agent_level_requests (tenant_id, agent, from_level, to_level, evidence, note, requested_by)
      values (p_tenant, c.agent, g, (e->>'level')::int, e, v_note, auth.uid());
    v_n := v_n + 1;
  end loop;
  return json_build_object('requested', v_n);
end $$;

-- Owner or admin approves or declines. The evidence is counted again now; approval never goes above it.
create or replace function brain.decide_agent_level(p_tenant uuid, p_request uuid, p_approve boolean, p_note text default null)
returns json language plpgsql security definer set search_path to '' as $$
declare q brain.agent_level_requests; e jsonb; g int; v_note text := nullif(btrim(coalesce(p_note, '')), '');
begin
  perform accounting.require_manager(p_tenant);
  if brain.in_agent_run() then raise exception 'An agent can''t approve a level; a person decides'; end if;
  if length(v_note) > 500 then raise exception 'Keep the note under 500 characters'; end if;
  select * into q from brain.agent_level_requests where id = p_request and tenant_id = p_tenant for update;
  if q.id is null then raise exception 'Request not found'; end if;
  if q.status <> 'pending' then raise exception 'This request is already %', q.status; end if;
  if not coalesce(p_approve, false) then
    update brain.agent_level_requests set status = 'declined', decided_by = auth.uid(), decided_at = now(), decision_note = v_note where id = q.id;
    return json_build_object('id', q.id, 'status', 'declined');
  end if;
  e := brain.agent_level_evidence(p_tenant, q.agent);
  g := brain.agent_granted_level(p_tenant, q.agent);
  if q.to_level > (e->>'level')::int then
    raise exception 'The record now supports only % (%), so % can''t be granted', e->>'level_name', e->>'why', brain.agent_level_name(q.to_level);
  end if;
  if q.to_level <= g then raise exception '% is already granted', brain.agent_level_name(g); end if;
  insert into brain.agent_level_grants (tenant_id, agent, level, previous_level, evidence_level, evidence, kind, request_id, note, granted_by)
    values (p_tenant, q.agent, q.to_level, g, (e->>'level')::int, e, 'grant', q.id, v_note, auth.uid());
  update brain.agent_level_requests set status = 'approved', decided_by = auth.uid(), decided_at = now(), decision_note = v_note where id = q.id;
  perform planning.audit(p_tenant, null, q.agent, 'level', jsonb_build_object('level', brain.agent_level_name(q.to_level), 'from', brain.agent_level_name(g), 'why', e->>'why'));
  return json_build_object('id', q.id, 'status', 'approved', 'level', q.to_level, 'level_name', brain.agent_level_name(q.to_level));
end $$;

-- Owner or admin sets a level directly (usually to lower it). Never above the evidence level.
create or replace function brain.set_agent_level(p_tenant uuid, p_agent text, p_level int, p_note text)
returns json language plpgsql security definer set search_path to '' as $$
declare e jsonb; g int; v_note text := nullif(btrim(coalesce(p_note, '')), '');
begin
  perform accounting.require_manager(p_tenant);
  if brain.in_agent_run() then raise exception 'An agent can''t change a level; a person decides'; end if;
  if not exists (select 1 from brain.agent_catalog() x where x.agent = p_agent) then raise exception 'Agent not found'; end if;
  if p_level is null or p_level not between 1 and 6 then raise exception 'Choose a level from 1 to 6'; end if;
  if v_note is null or length(v_note) < 3 then raise exception 'Say why the level changes'; end if;
  if length(v_note) > 500 then raise exception 'Keep the note under 500 characters'; end if;
  e := brain.agent_level_evidence(p_tenant, p_agent);
  g := brain.agent_granted_level(p_tenant, p_agent);
  if p_level > (e->>'level')::int then
    raise exception 'The record supports % (%); a level above that can''t be granted', e->>'level_name', e->>'why';
  end if;
  if p_level = g then raise exception '% is already the level', brain.agent_level_name(g); end if;
  insert into brain.agent_level_grants (tenant_id, agent, level, previous_level, evidence_level, evidence, kind, note, granted_by)
    values (p_tenant, p_agent, p_level, g, (e->>'level')::int, e, case when p_level < g then 'lower' else 'grant' end, v_note, auth.uid());
  update brain.agent_level_requests set status = 'replaced', decided_at = now()
    where tenant_id = p_tenant and agent = p_agent and status = 'pending' and to_level <= p_level;
  perform planning.audit(p_tenant, null, p_agent, 'level', jsonb_build_object('level', brain.agent_level_name(p_level), 'from', brain.agent_level_name(g), 'note', v_note));
  return json_build_object('agent', p_agent, 'level', p_level, 'level_name', brain.agent_level_name(p_level), 'previous_level', g);
end $$;

-- Owner or admin rolls back the last change, back to the level before it (as a new history row).
create or replace function brain.rollback_agent_level(p_tenant uuid, p_agent text, p_note text default null)
returns json language plpgsql security definer set search_path to '' as $$
declare last brain.agent_level_grants; e jsonb; v_note text := nullif(btrim(coalesce(p_note, '')), '');
begin
  perform accounting.require_manager(p_tenant);
  if brain.in_agent_run() then raise exception 'An agent can''t roll back a level; a person decides'; end if;
  if length(v_note) > 500 then raise exception 'Keep the note under 500 characters'; end if;
  select * into last from brain.agent_level_grants where tenant_id = p_tenant and agent = p_agent order by seq desc limit 1;
  if last.id is null then raise exception 'Nothing to roll back: this agent is at the starting level'; end if;
  e := brain.agent_level_evidence(p_tenant, p_agent);
  if last.previous_level > (e->>'level')::int then
    raise exception 'The previous level (%) is above what the record now supports (%)', brain.agent_level_name(last.previous_level), e->>'level_name';
  end if;
  insert into brain.agent_level_grants (tenant_id, agent, level, previous_level, evidence_level, evidence, kind, note, granted_by)
    values (p_tenant, p_agent, last.previous_level, last.level, (e->>'level')::int, e, 'rollback', coalesce(v_note, 'Rolled back'), auth.uid());
  perform planning.audit(p_tenant, null, p_agent, 'level', jsonb_build_object('level', brain.agent_level_name(last.previous_level), 'from', brain.agent_level_name(last.level), 'rollback', true));
  return json_build_object('agent', p_agent, 'level', last.previous_level, 'level_name', brain.agent_level_name(last.previous_level), 'previous_level', last.level);
end $$;

-- ---------------------------------------------------------------- lessons

create table if not exists planning.lesson_records (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  agent text not null check (length(agent) between 1 and 40),
  lesson_id uuid references planning.agent_lessons(id) on delete set null,
  statement text not null check (length(statement) between 5 and 500),
  source text not null check (source in ('decisions', 'outcomes', 'decisions_and_outcomes')),
  evidence_proposals uuid[] not null default '{}',
  evidence_outcomes uuid[] not null default '{}',
  sample int not null check (sample >= 1),
  confidence text not null check (confidence in ('low', 'medium', 'high')),
  status text not null default 'proposed' check (status in ('proposed', 'approved', 'active', 'retired')),
  version int not null default 1,
  created_by uuid not null,
  created_at timestamptz not null default now(),
  updated_by uuid,
  updated_at timestamptz not null default now()
);
create index if not exists lesson_records_idx on planning.lesson_records (tenant_id, agent, status);
create unique index if not exists lesson_records_one_per_lesson on planning.lesson_records (lesson_id) where lesson_id is not null and status <> 'retired';
alter table planning.lesson_records enable row level security;
revoke all on planning.lesson_records from public, anon, authenticated;

create table if not exists planning.lesson_record_versions (
  id uuid primary key default gen_random_uuid(),
  seq bigint generated always as identity,
  record_id uuid not null references planning.lesson_records(id) on delete cascade,
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  version int not null,
  status text not null,
  statement text not null,
  evidence_proposals uuid[] not null,
  evidence_outcomes uuid[] not null,
  confidence text not null,
  action text not null check (action in ('proposed', 'revised', 'approved', 'activated', 'retired')),
  note text check (note is null or length(note) <= 500),
  changed_by uuid not null,
  changed_at timestamptz not null default now()
);
create index if not exists lesson_record_versions_idx on planning.lesson_record_versions (record_id, seq);
alter table planning.lesson_record_versions enable row level security;
revoke all on planning.lesson_record_versions from public, anon, authenticated;

create or replace function planning.lesson_version(r planning.lesson_records, p_action text, p_note text)
returns void language sql security definer set search_path to '' as $$
  insert into planning.lesson_record_versions (record_id, tenant_id, version, status, statement, evidence_proposals, evidence_outcomes, confidence, action, note, changed_by)
  values (r.id, r.tenant_id, r.version, r.status, r.statement, r.evidence_proposals, r.evidence_outcomes, r.confidence, p_action, p_note, auth.uid());
$$;

-- Checks the evidence belongs to this company and this agent. Returns source, sample and confidence.
create or replace function planning.lesson_evidence_check(p_tenant uuid, p_agent text, p_proposals uuid[], p_outcomes uuid[])
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare np int := coalesce(cardinality(p_proposals), 0); v_no int := coalesce(cardinality(p_outcomes), 0); n int;
begin
  if np + v_no = 0 then raise exception 'Point the lesson at at least one proposal or measured outcome'; end if;
  if np > 500 or v_no > 500 then raise exception 'Too much evidence in one lesson (500 each at most)'; end if;
  if exists (select 1 from unnest(coalesce(p_proposals, '{}')) d
             where not exists (select 1 from planning.agent_proposals p where p.id = d and p.tenant_id = p_tenant and p.agent = p_agent)) then
    raise exception 'Every proposal must be one of this company''s % proposals', p_agent;
  end if;
  if exists (select 1 from unnest(coalesce(p_outcomes, '{}')) d
             where not exists (select 1 from planning.agent_outcomes o where o.id = d and o.tenant_id = p_tenant and o.agent = p_agent)) then
    raise exception 'Every outcome must be one of this company''s % outcomes', p_agent;
  end if;
  n := (select count(distinct d) from unnest(coalesce(p_proposals, '{}') || coalesce(p_outcomes, '{}')) d);
  return jsonb_build_object('sample', n,
    'source', case when np > 0 and v_no > 0 then 'decisions_and_outcomes' when np > 0 then 'decisions' else 'outcomes' end,
    'confidence', case when n >= 20 then 'high' when n >= 5 then 'medium' else 'low' end);
end $$;

-- An automatic lesson only becomes active through an approved record. Pinned / off / learning unchanged.
create or replace function planning.lesson_active_needs_approval()
returns trigger language plpgsql security definer set search_path to '' as $$
begin
  if new.status = 'active' and (tg_op = 'INSERT' or old.status is distinct from 'active')
     and not exists (select 1 from planning.lesson_records r where r.lesson_id = new.id and r.tenant_id = new.tenant_id and r.status in ('approved', 'active')) then
    new.status := 'learning';
  end if;
  return new;
end $$;
create or replace trigger lesson_active_needs_approval before insert or update of status on planning.agent_lessons
  for each row execute function planning.lesson_active_needs_approval();

create or replace function planning.can_see_money(p_tenant uuid)
returns boolean language sql stable security definer set search_path to '' as $$
  select coalesce(planning.role_in(p_tenant) in ('owner', 'admin', 'accountant') and access.gate(p_tenant, 'accounting.view') <> 'deny', false);
$$;

-- Lessons with evidence and history. Any member reads; text with money figures is hidden from members
-- without finance access (same rule as 1648).
create or replace function planning.lesson_records_list(p_tenant uuid)
returns json language plpgsql stable security definer set search_path to '' as $$
declare v_role text := brain.role_in(p_tenant); fin boolean;
begin
  if auth.uid() is null or v_role is null then raise exception 'Company not found' using errcode = '42501'; end if;
  fin := planning.can_see_money(p_tenant);
  return json_build_object('can_decide', v_role in ('owner', 'admin'),
    'auto_lessons', coalesce((select json_agg(json_build_object('id', l.id, 'agent', l.agent, 'kind', l.kind, 'subject', l.subject_label,
        'value', l.value_label, 'hits', l.hits, 'status', l.status,
        'record_id', (select r.id from planning.lesson_records r where r.lesson_id = l.id and r.status <> 'retired')) order by l.last_seen desc)
      from (select * from planning.agent_lessons where tenant_id = p_tenant and kind <> 'reason' order by last_seen desc limit 100) l), '[]'::json),
    'records', coalesce((select json_agg(json_build_object('id', r.id, 'agent', r.agent, 'lesson_id', r.lesson_id,
        'statement', case when fin or not (r.statement ~ '\d[\d,]*\.\d{1,2}(\D|$)' or r.statement ~ '[$€£¥₹]\s?\d' or r.statement ~ '\m[A-Z]{3}(\s-?|)\d' or r.statement ~ '\d\s?[A-Z]{3}\M')
          then r.statement else 'Hidden: includes money figures. Ask someone with finance access.' end,
        'source', r.source, 'sample', r.sample, 'confidence', r.confidence, 'status', r.status, 'version', r.version,
        'evidence_proposals', r.evidence_proposals, 'evidence_outcomes', r.evidence_outcomes, 'updated_at', r.updated_at,
        'history', (select json_agg(json_build_object('version', v.version, 'action', v.action, 'status', v.status, 'note', v.note,
            'by', u.email, 'at', v.changed_at) order by v.seq)
          from planning.lesson_record_versions v left join auth.users u on u.id = v.changed_by where v.record_id = r.id))
        order by r.status = 'retired', r.updated_at desc)
      from planning.lesson_records r where r.tenant_id = p_tenant), '[]'::json));
end $$;

-- Owner or admin writes down a lesson with its evidence (optionally for an automatic lesson). Starts as proposed.
create or replace function planning.propose_lesson(p_tenant uuid, p_agent text, p_statement text, p_proposals uuid[] default '{}',
  p_outcomes uuid[] default '{}', p_lesson uuid default null)
returns json language plpgsql security definer set search_path to '' as $$
declare ev jsonb; r planning.lesson_records; v_text text := btrim(coalesce(p_statement, ''));
begin
  perform accounting.require_manager(p_tenant);
  if not exists (select 1 from brain.agent_catalog() x where x.agent = p_agent) then raise exception 'Agent not found'; end if;
  if length(v_text) not between 5 and 500 then raise exception 'Write the lesson in 5 to 500 characters'; end if;
  if p_lesson is not null and not exists (select 1 from planning.agent_lessons l where l.id = p_lesson and l.tenant_id = p_tenant and l.agent = p_agent) then
    raise exception 'That automatic lesson is not one of this company''s % lessons', p_agent;
  end if;
  ev := planning.lesson_evidence_check(p_tenant, p_agent, p_proposals, p_outcomes);
  insert into planning.lesson_records (tenant_id, agent, lesson_id, statement, source, evidence_proposals, evidence_outcomes, sample, confidence, created_by, updated_by)
    values (p_tenant, p_agent, p_lesson, v_text, ev->>'source', coalesce(p_proposals, '{}'), coalesce(p_outcomes, '{}'), (ev->>'sample')::int, ev->>'confidence', auth.uid(), auth.uid())
    returning * into r;
  perform planning.lesson_version(r, 'proposed', null);
  return json_build_object('id', r.id, 'status', r.status, 'confidence', r.confidence, 'sample', r.sample, 'source', r.source);
end $$;

-- Owner or admin moves a lesson on: approve (proposed -> approved), activate (approved -> active),
-- retire (any -> retired), revise (new text/evidence, new version, back to proposed). Never from an agent run.
create or replace function planning.review_lesson(p_tenant uuid, p_record uuid, p_action text, p_note text default null,
  p_statement text default null, p_proposals uuid[] default null, p_outcomes uuid[] default null)
returns json language plpgsql security definer set search_path to '' as $$
declare r planning.lesson_records; ev jsonb; v_note text := nullif(btrim(coalesce(p_note, '')), ''); v_text text;
begin
  perform accounting.require_manager(p_tenant);
  if brain.in_agent_run() then raise exception 'An agent can''t approve or change a lesson; a person decides'; end if;
  if length(v_note) > 500 then raise exception 'Keep the note under 500 characters'; end if;
  select * into r from planning.lesson_records where id = p_record and tenant_id = p_tenant for update;
  if r.id is null then raise exception 'Lesson not found'; end if;
  if r.status = 'retired' then raise exception 'This lesson is retired; write a new one'; end if;
  if p_action = 'approve' then
    if r.status <> 'proposed' then raise exception 'Only a proposed lesson can be approved (this one is %)', r.status; end if;
    update planning.lesson_records set status = 'approved', updated_by = auth.uid(), updated_at = now() where id = r.id returning * into r;
    perform planning.lesson_version(r, 'approved', v_note);
  elsif p_action = 'activate' then
    if r.status <> 'approved' then raise exception 'Approve the lesson before making it active (this one is %)', r.status; end if;
    update planning.lesson_records set status = 'active', updated_by = auth.uid(), updated_at = now() where id = r.id returning * into r;
    perform planning.lesson_version(r, 'activated', v_note);
    if r.lesson_id is not null then
      update planning.agent_lessons set status = 'active' where id = r.lesson_id and tenant_id = p_tenant and status in ('learning', 'active');
    end if;
  elsif p_action = 'retire' then
    if v_note is null then raise exception 'Say why the lesson is retired'; end if;
    update planning.lesson_records set status = 'retired', updated_by = auth.uid(), updated_at = now() where id = r.id returning * into r;
    perform planning.lesson_version(r, 'retired', v_note);
    if r.lesson_id is not null then
      update planning.agent_lessons set status = 'off' where id = r.lesson_id and tenant_id = p_tenant and status = 'active';
    end if;
  elsif p_action = 'revise' then
    v_text := btrim(coalesce(p_statement, r.statement));
    if length(v_text) not between 5 and 500 then raise exception 'Write the lesson in 5 to 500 characters'; end if;
    ev := planning.lesson_evidence_check(p_tenant, r.agent, coalesce(p_proposals, r.evidence_proposals), coalesce(p_outcomes, r.evidence_outcomes));
    update planning.lesson_records set statement = v_text, evidence_proposals = coalesce(p_proposals, r.evidence_proposals),
      evidence_outcomes = coalesce(p_outcomes, r.evidence_outcomes), source = ev->>'source', sample = (ev->>'sample')::int,
      confidence = ev->>'confidence', status = 'proposed', version = r.version + 1, updated_by = auth.uid(), updated_at = now()
      where id = r.id returning * into r;
    perform planning.lesson_version(r, 'revised', v_note);
    if r.lesson_id is not null then
      update planning.agent_lessons set status = 'learning' where id = r.lesson_id and tenant_id = p_tenant and status = 'active';
    end if;
  else
    raise exception 'Action must be approve, activate, retire or revise';
  end if;
  perform planning.audit(p_tenant, null, r.agent, 'lesson', jsonb_build_object('record', r.id, 'action', p_action, 'status', r.status, 'version', r.version));
  return json_build_object('id', r.id, 'status', r.status, 'version', r.version);
end $$;

-- ---------------------------------------------------------------- grants

revoke all on function brain.agent_level_name(int) from public, anon, authenticated;
revoke all on function brain.agent_level_counts(uuid, text) from public, anon, authenticated;
revoke all on function brain.agent_level_unmet(jsonb, int) from public, anon, authenticated;
revoke all on function brain.agent_level_evidence(uuid, text) from public, anon, authenticated;
revoke all on function brain.agent_granted_level(uuid, text) from public, anon, authenticated;
revoke all on function planning.lesson_version(planning.lesson_records, text, text) from public, anon, authenticated;
revoke all on function planning.lesson_evidence_check(uuid, text, uuid[], uuid[]) from public, anon, authenticated;
revoke all on function planning.lesson_active_needs_approval() from public, anon, authenticated;
revoke all on function planning.can_see_money(uuid) from public, anon, authenticated;

revoke all on function brain.agent_levels(uuid) from public, anon;
revoke all on function brain.request_agent_level(uuid, text, text) from public, anon;
revoke all on function brain.decide_agent_level(uuid, uuid, boolean, text) from public, anon;
revoke all on function brain.set_agent_level(uuid, text, int, text) from public, anon;
revoke all on function brain.rollback_agent_level(uuid, text, text) from public, anon;
revoke all on function planning.lesson_records_list(uuid) from public, anon;
revoke all on function planning.propose_lesson(uuid, text, text, uuid[], uuid[], uuid) from public, anon;
revoke all on function planning.review_lesson(uuid, uuid, text, text, text, uuid[], uuid[]) from public, anon;
grant execute on function brain.agent_levels(uuid) to authenticated;
grant execute on function brain.request_agent_level(uuid, text, text) to authenticated;
grant execute on function brain.decide_agent_level(uuid, uuid, boolean, text) to authenticated;
grant execute on function brain.set_agent_level(uuid, text, int, text) to authenticated;
grant execute on function brain.rollback_agent_level(uuid, text, text) to authenticated;
grant execute on function planning.lesson_records_list(uuid) to authenticated;
grant execute on function planning.propose_lesson(uuid, text, text, uuid[], uuid[], uuid) to authenticated;
grant execute on function planning.review_lesson(uuid, uuid, text, text, text, uuid[], uuid[]) to authenticated;

notify pgrst, 'reload schema';
