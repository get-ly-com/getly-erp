-- 3020: Autopilot autonomy levels (L0-L5) per company x agent x action kind, earned promotion with an
-- owner's acceptance, automatic demotion, independent verification of what an action really did, and
-- learned threshold rules. Rules only, no AI.
--
-- Levels
--   L0 Observe   the agent runs and shows what it found; nothing can be approved or accepted
--   L1 Recommend proposals can be accepted as advice; Get-ly carries nothing out (a person does it)
--   L2 Prepare   like L1, except agents whose only effect is drafts (draft POs, draft bills, ...) may run
--   L3 Execute after approval   a person approves each proposal and Get-ly carries it out (today's default)
--   L4 Execute within limits, then notify   may approve on its own inside the limits set on the Agents
--                page (brain.agent_policies / agent_settings); owners and admins are notified each time
--   L5 Execute fully within policy   same limits, no per-run notice (it still shows in the history)
--   Not set      nothing changes: the agent works exactly as before this migration.
--
-- Caps: money-moving, outside-message and delete kinds never go above L3 unless an OWNER explicitly
-- raises them, and never above L4. Agents with no self-approval path today (and every Business Brain
-- idea) stop at L3. brain.autonomy_level_of() always applies the cap, so a stale row cannot exceed it.
--
-- Where it is enforced (additive):
--   * brain.agent_auto_ok (called by planning.run_agent before auto-approving) becomes a thin wrapper:
--     brain.autonomy_auto_ok() first, then the original body, kept unchanged as brain.agent_auto_ok_base.
--     Holds are logged in the existing brain.agent_blocks list.
--   * a BEFORE UPDATE trigger on planning.agent_proposals refuses pending -> approved below L3 (L2 lets
--     drafts-only agents through), whatever function does the approving.
--   * brain.autonomy_step_allowed() is called by the brain-service before each Business Brain step.
-- Earned autonomy: brain.autonomy_suggest() proposes one level up after N approvals without edits and
--   M passed verifications since the last change (no rejections, no failed checks); only an owner can
--   accept. A rejected proposal or a failed verification lowers the level by one (never below L1; L0 is
--   only set by a person). Every change writes a brain.autonomy_history row (who or "automatic", why).
-- Verification: when a proposal finishes (done/failed) a check row is queued; pg_cron runs the checks
--   every 15 minutes. Each check reads the business tables directly (separate from the agent's own
--   report) and records pass / fail / nothing to check / no automatic check yet.
-- Learnings: per action kind, the largest total and item count a person approved without edits
--   (5+ such decisions in 180 days) become rules that hold auto-approval above them. They can only
--   hold more for a person, never allow more. Rejection reasons and edit counts are kept as evidence.
--
-- Undo: supabase/rollback/3020_autopilot_autonomy_levels_down.sql

set local lock_timeout = '10s';

-- ------------------------------------------------------------------ tables

create table if not exists brain.autonomy_kinds (
  agent text not null check (length(agent) between 1 and 40),
  kind text not null check (length(kind) between 1 and 60),
  label text not null check (length(label) between 1 and 200),
  risk_class text not null check (risk_class in ('internal', 'money', 'outside_message', 'delete')),
  drafts_only boolean not null default false,
  max_level int not null check (max_level between 0 and 5),
  has_check boolean not null default false,
  primary key (agent, kind)
);
alter table brain.autonomy_kinds enable row level security;
revoke all on brain.autonomy_kinds from public, anon, authenticated;

create table if not exists brain.autonomy_levels (
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  agent text not null,
  kind text not null,
  level int not null check (level between 0 and 5),
  owner_raised boolean not null default false,
  updated_by uuid,
  updated_at timestamptz not null default now(),
  primary key (tenant_id, agent, kind),
  foreign key (agent, kind) references brain.autonomy_kinds(agent, kind) on delete cascade
);
alter table brain.autonomy_levels enable row level security;
revoke all on brain.autonomy_levels from public, anon, authenticated;

create table if not exists brain.autonomy_history (
  id uuid primary key default gen_random_uuid(),
  seq bigint generated always as identity,
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  agent text not null,
  kind text not null,
  from_level int check (from_level between 0 and 5),
  to_level int check (to_level between 0 and 5),
  reason text not null check (reason in ('set', 'cleared', 'promotion_accepted', 'demoted_rejected', 'demoted_failed_check')),
  note text check (note is null or length(note) <= 500),
  proposal_id uuid,
  verification_id uuid,
  suggestion_id uuid,
  changed_by uuid,
  at timestamptz not null default now()
);
create index if not exists autonomy_history_idx on brain.autonomy_history (tenant_id, seq desc);
alter table brain.autonomy_history enable row level security;
revoke all on brain.autonomy_history from public, anon, authenticated;

create table if not exists brain.autonomy_suggestions (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  agent text not null,
  kind text not null,
  from_level int not null check (from_level between 0 and 5),
  to_level int not null check (to_level between 0 and 5),
  evidence jsonb not null,
  status text not null default 'pending' check (status in ('pending', 'accepted', 'declined', 'replaced')),
  created_at timestamptz not null default now(),
  decided_by uuid,
  decided_at timestamptz,
  decision_note text check (decision_note is null or length(decision_note) <= 500),
  check (to_level = from_level + 1)
);
create unique index if not exists autonomy_suggestions_one_pending on brain.autonomy_suggestions (tenant_id, agent, kind) where status = 'pending';
alter table brain.autonomy_suggestions enable row level security;
revoke all on brain.autonomy_suggestions from public, anon, authenticated;

create table if not exists brain.autonomy_verifications (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  source text not null check (source in ('agent', 'brain')),
  proposal_id uuid not null,
  run_id uuid,
  agent text not null,
  kind text not null,
  status text not null default 'pending' check (status in ('pending', 'pass', 'fail', 'nothing', 'no_check')),
  expected jsonb,
  found jsonb,
  note text check (note is null or length(note) <= 1000),
  attempts int not null default 0,
  created_at timestamptz not null default now(),
  due_at timestamptz not null default now(),
  checked_at timestamptz
);
create unique index if not exists autonomy_verifications_once on brain.autonomy_verifications
  (proposal_id, coalesce(run_id, '00000000-0000-0000-0000-000000000000'::uuid));
create index if not exists autonomy_verifications_due on brain.autonomy_verifications (due_at) where status = 'pending';
create index if not exists autonomy_verifications_tenant on brain.autonomy_verifications (tenant_id, created_at desc);
alter table brain.autonomy_verifications enable row level security;
revoke all on brain.autonomy_verifications from public, anon, authenticated;

create table if not exists brain.autonomy_rules (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  agent text not null,
  kind text not null,
  rule text not null check (rule in ('max_total', 'max_items')),
  value numeric not null check (value >= 0),
  sample int not null check (sample >= 1),
  evidence jsonb not null default '{}'::jsonb,
  status text not null default 'active' check (status in ('active', 'off')),
  computed_at timestamptz not null default now(),
  updated_by uuid,
  updated_at timestamptz,
  unique (tenant_id, agent, kind, rule)
);
alter table brain.autonomy_rules enable row level security;
revoke all on brain.autonomy_rules from public, anon, authenticated;

-- ------------------------------------------------------------------ catalogue of action kinds
-- One kind per planning agent (what its approval does in planning.decide_agent), plus the Business
-- Brain's action catalogue (backend/services/brain-service/lib/catalog.js) under agent 'brain'.

insert into brain.autonomy_kinds (agent, kind, label, risk_class, drafts_only, max_level, has_check) values
  ('collections', 'send_reminders', 'Send payment reminders to customers', 'outside_message', false, 5, true),
  ('purchasing', 'draft_purchase_orders', 'Make draft purchase orders to restock', 'internal', true, 5, true),
  ('banking', 'match_bank_lines', 'Match bank lines to the books', 'internal', false, 5, true),
  ('triage', 'triage_tickets', 'Set ticket priority, type and team', 'internal', false, 5, true),
  ('bills', 'draft_bills', 'Turn read supplier bills into draft bills', 'internal', true, 5, true),
  ('stock', 'transfer_stock', 'Move stock between locations', 'internal', false, 5, true),
  ('close', 'close_checklist', 'Accept the month-end checklist', 'internal', true, 3, false),
  ('cash', 'spare_cash', 'Spare cash decisions (you place any order yourself)', 'money', false, 3, false),
  ('expenses', 'approve_expenses', 'Approve expense claims', 'money', false, 3, true),
  ('payroll', 'approve_pay_runs', 'Approve pay runs', 'money', false, 3, true),
  ('credit', 'invoice_orders', 'Invoice sales orders', 'money', false, 3, true),
  ('chase', 'record_supplier_chases', 'Record supplier chases (you send the email)', 'outside_message', true, 3, true),
  ('renewals', 'contract_renewals', 'Contract renewal decisions', 'money', false, 3, false),
  ('quotes', 'quote_followups', 'Follow up quotes going cold', 'outside_message', false, 3, false),
  ('season', 'seasonal_requests', 'Purchase requests ahead of busy months', 'internal', true, 3, false),
  ('ship', 'late_order_notes', 'Late-order notes to customers (you send them)', 'outside_message', true, 3, false),
  ('winback', 'quiet_customer_checkins', 'Check-ins with quiet customers (you send them)', 'outside_message', true, 3, false),
  ('margin', 'raise_prices', 'Raise prices that leak margin', 'money', false, 3, true),
  ('billcheck', 'hold_bills', 'Hold suspicious bills for approval', 'internal', false, 3, true),
  ('prepay', 'pre_due_reminders', 'Reminders before the due date (you send them)', 'outside_message', true, 3, false),
  ('markdown', 'lower_prices', 'Lower prices on slow stock', 'money', false, 3, true),
  ('payready', 'approve_hours', 'Approve worked hours before payroll', 'money', false, 3, false),
  ('cashwatch', 'cash_forecast_changes', 'Cash forecast adjustments', 'internal', false, 3, false),
  ('brain', 'create_follow_up', 'Business Brain: add a follow-up task in CRM', 'internal', false, 3, true),
  ('brain', 'create_lead', 'Business Brain: add a lead in CRM', 'internal', false, 3, true),
  ('brain', 'create_payment_link', 'Business Brain: make a payment link for an invoice (you send it)', 'outside_message', true, 3, false),
  ('brain', 'create_draft_reorder', 'Business Brain: draft purchase orders to restock', 'internal', true, 3, true),
  ('brain', 'create_draft_social_post', 'Business Brain: draft a social post (nothing is published)', 'outside_message', true, 3, false),
  ('brain', 'create_goal', 'Business Brain: set a monthly goal', 'internal', false, 3, false),
  ('brain', 'assign_chat', 'Business Brain: give a waiting chat to someone', 'internal', false, 3, false)
on conflict (agent, kind) do nothing;

-- Registry agents (planning.act_registry) add to-do tasks in CRM
insert into brain.autonomy_kinds (agent, kind, label, risk_class, drafts_only, max_level, has_check)
select r.key, 'follow_up_tasks', left('Add to-do tasks: ' || r.name, 200), 'internal', false, 3, true
from planning.agent_registry r
on conflict (agent, kind) do nothing;

-- ------------------------------------------------------------------ helpers

create or replace function brain.autonomy_level_name(p_level int)
returns text language sql immutable set search_path to '' as $$
  select case p_level when 0 then 'L0 Observe' when 1 then 'L1 Recommend' when 2 then 'L2 Prepare'
    when 3 then 'L3 Execute after approval' when 4 then 'L4 Execute within limits, then notify'
    when 5 then 'L5 Execute fully within policy' else 'Not set' end;
$$;

-- The highest level a kind may have in a company right now
create or replace function brain.autonomy_cap(p_max int, p_class text, p_owner_raised boolean)
returns int language sql immutable set search_path to '' as $$
  select least(p_max, case when p_class = 'internal' then 5 when coalesce(p_owner_raised, false) then 4 else 3 end);
$$;

-- The one action kind of a planning agent (null = not in the catalogue: works as before)
create or replace function brain.autonomy_kind_for(p_agent text)
returns text language sql stable security definer set search_path to '' as $$
  select k.kind from brain.autonomy_kinds k where k.agent = p_agent and p_agent <> 'brain' order by k.kind limit 1;
$$;

-- Effective level (cap applied), or null when nobody has set one
create or replace function brain.autonomy_level_of(p_tenant uuid, p_agent text, p_kind text)
returns int language sql stable security definer set search_path to '' as $$
  select least(l.level, brain.autonomy_cap(k.max_level, k.risk_class, l.owner_raised))
  from brain.autonomy_levels l join brain.autonomy_kinds k on k.agent = l.agent and k.kind = l.kind
  where l.tenant_id = p_tenant and l.agent = p_agent and l.kind = p_kind;
$$;

create or replace function brain.autonomy_notify(p_tenant uuid, p_title text, p_body text, p_dedupe text)
returns void language sql security definer set search_path to '' as $$
  insert into crm.notifications (tenant_id, user_id, title, body, link, dedupe_key)
  select p_tenant, m.user_id, left(p_title, 200), left(p_body, 1000), '/dashboard/brain/autopilot', left(p_dedupe, 200)
  from public.tenant_members m where m.tenant_id = p_tenant and m.role in ('owner', 'admin')
  on conflict (tenant_id, user_id, dedupe_key) where dedupe_key is not null do nothing;
$$;

-- An agent's record for one kind since a moment: decisions by people and independent checks
create or replace function brain.autonomy_record(p_tenant uuid, p_agent text, p_kind text, p_since timestamptz)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare r jsonb;
begin
  if p_agent = 'brain' then
    select jsonb_build_object(
      'clean', count(*) filter (where p.status in ('approved', 'executing', 'done', 'failed')),
      'edited', count(*) filter (where p.status = 'changes_requested'),
      'rejected', count(*) filter (where p.status = 'rejected'))
    into r from brain.proposals p
    where p.tenant_id = p_tenant and p.decided_at > p_since and p.decided_by is not null
      and exists (select 1 from jsonb_array_elements(p.actions) a where a->>'type' = p_kind);
  else
    select jsonb_build_object(
      'clean', count(*) filter (where p.status in ('approved', 'done') and coalesce(cardinality(p.skipped), 0) = 0),
      'edited', count(*) filter (where p.status in ('approved', 'done', 'failed') and coalesce(cardinality(p.skipped), 0) > 0),
      'rejected', count(*) filter (where p.status = 'rejected'))
    into r from planning.agent_proposals p
    where p.tenant_id = p_tenant and p.agent = p_agent and p.decided_at > p_since
      and not coalesce(p.auto, false) and p.decided_by is not null;
  end if;
  return r || (select jsonb_build_object(
      'pass', count(*) filter (where v.status = 'pass'),
      'fail', count(*) filter (where v.status = 'fail'),
      'pending', count(*) filter (where v.status = 'pending'))
    from brain.autonomy_verifications v
    where v.tenant_id = p_tenant and v.agent = p_agent and v.kind = p_kind and v.created_at > p_since);
end $$;

-- What a step up to p_target needs: approvals without edits and passed checks since the last change
create or replace function brain.autonomy_needs(p_target int)
returns jsonb language sql immutable set search_path to '' as $$
  select case p_target
    when 2 then '{"clean": 5, "pass": 0}'::jsonb
    when 3 then '{"clean": 10, "pass": 0}'::jsonb
    when 4 then '{"clean": 20, "pass": 5}'::jsonb
    when 5 then '{"clean": 40, "pass": 15}'::jsonb
    else null end;
$$;

-- ------------------------------------------------------------------ enforcement: auto-approval

-- The original brain.agent_auto_ok body, unchanged, under a new name
create or replace function brain.agent_auto_ok_base(p_tenant uuid, p_agent text, p_proposal uuid, p_total numeric, p_count integer, p_legacy boolean)
 RETURNS boolean
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  pol brain.agent_policies;
  done_actions INT; done_spend NUMERIC;
  amt NUMERIC := coalesce(p_total, 0);
BEGIN
  SELECT * INTO pol FROM brain.agent_policies WHERE tenant_id = p_tenant AND agent = p_agent;
  IF NOT FOUND THEN RETURN coalesce(p_legacy, false); END IF;

  IF pol.paused OR pol.mode = 'off' THEN RETURN false; END IF;
  IF pol.mode = 'suggest' THEN
    IF coalesce(p_legacy, false) THEN
      PERFORM brain.log_agent_block(p_tenant, p_agent, p_proposal, 'suggest_only',
        'Held for approval: the agent is set to suggest only', jsonb_build_object('total', amt));
    END IF;
    RETURN false;
  END IF;

  IF pol.updated_by IS NULL OR auth.uid() IS DISTINCT FROM pol.updated_by
     OR NOT EXISTS (SELECT 1 FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = pol.updated_by AND role IN ('owner', 'admin')) THEN
    PERFORM brain.log_agent_block(p_tenant, p_agent, p_proposal, 'no_manager',
      'Held for approval: only the owner or admin who turned on auto mode can have it approve on its own');
    RETURN false;
  END IF;

  IF pol.auto_approve_below IS NULL OR amt >= pol.auto_approve_below THEN
    PERFORM brain.log_agent_block(p_tenant, p_agent, p_proposal, 'over_amount',
      'Held for approval: the total is over the auto-approve limit',
      jsonb_build_object('total', amt, 'limit', pol.auto_approve_below));
    RETURN false;
  END IF;

  SELECT coalesce(sum(jsonb_array_length(items) - coalesce(cardinality(skipped), 0)), 0), coalesce(sum(total), 0)
    INTO done_actions, done_spend
    FROM planning.agent_proposals
    WHERE tenant_id = p_tenant AND agent = p_agent AND auto AND status = 'done' AND executed_at >= date_trunc('day', now());

  IF pol.daily_action_cap IS NOT NULL AND done_actions + p_count > pol.daily_action_cap THEN
    PERFORM brain.log_agent_block(p_tenant, p_agent, p_proposal, 'action_cap',
      'Held for approval: this would go over the daily action limit',
      jsonb_build_object('today', done_actions, 'this_run', p_count, 'limit', pol.daily_action_cap));
    RETURN false;
  END IF;
  IF pol.daily_spend_cap IS NOT NULL AND done_spend + amt > pol.daily_spend_cap THEN
    PERFORM brain.log_agent_block(p_tenant, p_agent, p_proposal, 'spend_cap',
      'Held for approval: this would go over the daily spend limit',
      jsonb_build_object('today', done_spend, 'this_run', amt, 'limit', pol.daily_spend_cap));
    RETURN false;
  END IF;
  RETURN true;
END;
$function$;

-- The autonomy check before any self-approval. Null = no level set (no opinion); false = held.
create or replace function brain.autonomy_auto_ok(p_tenant uuid, p_agent text, p_proposal uuid, p_total numeric, p_count int)
returns boolean language plpgsql security definer set search_path to '' as $$
declare v_kind text := brain.autonomy_kind_for(p_agent); v_level int; r record;
begin
  if v_kind is null then return null; end if;
  v_level := brain.autonomy_level_of(p_tenant, p_agent, v_kind);
  if v_level is null then return null; end if;
  if v_level < 4 then
    perform brain.log_agent_block(p_tenant, p_agent, p_proposal, 'suggest_only',
      format('Held for approval: the autonomy level is %s, so a person approves each run', brain.autonomy_level_name(v_level)),
      jsonb_build_object('autonomy_level', v_level, 'total', coalesce(p_total, 0)));
    return false;
  end if;
  for r in select x.rule, x.value from brain.autonomy_rules x
           where x.tenant_id = p_tenant and x.agent = p_agent and x.kind = v_kind and x.status = 'active' loop
    if r.rule = 'max_total' and coalesce(p_total, 0) > r.value then
      perform brain.log_agent_block(p_tenant, p_agent, p_proposal, 'over_amount',
        'Held for approval: the total is above the largest run you approved without changes (learned rule)',
        jsonb_build_object('total', coalesce(p_total, 0), 'learned_limit', r.value));
      return false;
    elsif r.rule = 'max_items' and coalesce(p_count, 0) > r.value then
      perform brain.log_agent_block(p_tenant, p_agent, p_proposal, 'action_cap',
        'Held for approval: more items than any run you approved without changes (learned rule)',
        jsonb_build_object('this_run', coalesce(p_count, 0), 'learned_limit', r.value));
      return false;
    end if;
  end loop;
  return true;
end $$;

-- Same name and arguments planning.run_agent already calls: autonomy first, then the original rules
create or replace function brain.agent_auto_ok(p_tenant uuid, p_agent text, p_proposal uuid, p_total numeric, p_count integer, p_legacy boolean)
 RETURNS boolean
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
BEGIN
  IF brain.autonomy_auto_ok(p_tenant, p_agent, p_proposal, p_total, p_count) IS FALSE THEN
    RETURN false;
  END IF;
  RETURN brain.agent_auto_ok_base(p_tenant, p_agent, p_proposal, p_total, p_count, p_legacy);
END;
$function$;

-- ------------------------------------------------------------------ enforcement: approving

create or replace function brain.autonomy_guard_approve()
returns trigger language plpgsql security definer set search_path to '' as $$
declare v_kind text; v_level int; k brain.autonomy_kinds;
begin
  if old.status <> 'pending' or new.status <> 'approved' then return new; end if;
  v_kind := brain.autonomy_kind_for(new.agent);
  if v_kind is null then return new; end if;
  v_level := brain.autonomy_level_of(new.tenant_id, new.agent, v_kind);
  if v_level is null or v_level >= 3 then return new; end if;
  select * into k from brain.autonomy_kinds where agent = new.agent and kind = v_kind;
  if v_level = 2 and k.drafts_only then return new; end if;
  if v_level in (1, 2) and current_setting('brain.autonomy_accept', true) = new.id::text then return new; end if;
  if v_level = 0 then
    raise exception '% is set to L0 Observe: what it finds can''t be approved. Raise its level on the Autopilot page first.', k.label
      using errcode = '42501';
  end if;
  raise exception '% is set to %: Get-ly doesn''t carry this out. Accept it as advice on the Autopilot page (you do the work), or raise the level to L3.',
    k.label, brain.autonomy_level_name(v_level) using errcode = '42501';
end $$;

-- ------------------------------------------------------------------ demotion

create or replace function brain.autonomy_demote(p_tenant uuid, p_agent text, p_kind text, p_reason text, p_note text, p_proposal uuid, p_verification uuid)
returns void language plpgsql security definer set search_path to '' as $$
declare l brain.autonomy_levels; eff int; k brain.autonomy_kinds;
begin
  select * into l from brain.autonomy_levels where tenant_id = p_tenant and agent = p_agent and kind = p_kind for update;
  if l.tenant_id is null then return; end if;                -- not set: works as before, nothing to lower
  select * into k from brain.autonomy_kinds where agent = p_agent and kind = p_kind;
  eff := least(l.level, brain.autonomy_cap(k.max_level, k.risk_class, l.owner_raised));
  if eff <= 1 then return; end if;                            -- never below L1 automatically
  update brain.autonomy_levels set level = eff - 1, updated_by = null, updated_at = now()
    where tenant_id = p_tenant and agent = p_agent and kind = p_kind;
  insert into brain.autonomy_history (tenant_id, agent, kind, from_level, to_level, reason, note, proposal_id, verification_id, changed_by)
    values (p_tenant, p_agent, p_kind, eff, eff - 1, p_reason, left(p_note, 500), p_proposal, p_verification, null);
  update brain.autonomy_suggestions set status = 'replaced', decided_at = now()
    where tenant_id = p_tenant and agent = p_agent and kind = p_kind and status = 'pending';
  perform brain.autonomy_notify(p_tenant, left(k.label, 120) || ': lowered to ' || brain.autonomy_level_name(eff - 1),
    coalesce(p_note, '') || ' Raise it again on the Autopilot page when you are ready.',
    'autonomy:demote:' || p_agent || ':' || p_kind || ':' || to_char(now(), 'YYYYMMDDHH24MISS'));
end $$;

-- ------------------------------------------------------------------ triggers on agent proposals

create or replace function brain.autonomy_after_agent_status()
returns trigger language plpgsql security definer set search_path to '' as $$
declare v_kind text; v_id uuid; v_note text;
begin
  if new.status is not distinct from old.status then return null; end if;
  v_kind := brain.autonomy_kind_for(new.agent);
  if v_kind is null then return null; end if;
  if new.status = 'rejected' and old.status = 'pending' and not coalesce(new.auto, false) then
    perform brain.autonomy_demote(new.tenant_id, new.agent, v_kind, 'demoted_rejected',
      'Turned down: ' || coalesce(new.title, 'a proposal')
        || coalesce(' (' || nullif(btrim(coalesce(new.reject_reason, new.decision_note, '')), '') || ')', '') || '.',
      new.id, null);
  elsif new.status in ('done', 'failed') then
    if new.status = 'failed' then
      v_note := left('The run itself failed: ' || coalesce(new.result->>'error', 'no reason given'), 1000);
    end if;
    insert into brain.autonomy_verifications (tenant_id, source, proposal_id, agent, kind, status, note, due_at, checked_at)
      values (new.tenant_id, 'agent', new.id, new.agent, v_kind,
        case when new.status = 'failed' then 'fail' else 'pending' end, v_note,
        now() + interval '15 minutes', case when new.status = 'failed' then now() end)
      on conflict do nothing
      returning id into v_id;
    if new.status = 'failed' and v_id is not null then
      perform brain.autonomy_demote(new.tenant_id, new.agent, v_kind, 'demoted_failed_check', v_note, new.id, v_id);
    end if;
  end if;
  return null;
end $$;

-- L4: tell owners and admins each time the agent approved on its own
create or replace function brain.autonomy_after_agent_auto()
returns trigger language plpgsql security definer set search_path to '' as $$
declare v_kind text; k brain.autonomy_kinds;
begin
  if not coalesce(new.auto, false) or coalesce(old.auto, false) then return null; end if;
  v_kind := brain.autonomy_kind_for(new.agent);
  if v_kind is null or brain.autonomy_level_of(new.tenant_id, new.agent, v_kind) is distinct from 4 then return null; end if;
  select * into k from brain.autonomy_kinds where agent = new.agent and kind = v_kind;
  perform brain.autonomy_notify(new.tenant_id, left(k.label, 150) || ': done on its own',
    coalesce(new.result->>'message', new.title, 'The agent carried out a run within its limits.')
      || ' A check of the result runs within 15 minutes.',
    'autonomy:auto:' || new.id);
  return null;
end $$;

-- Business Brain ideas: rejection lowers each action kind in it; finished runs queue checks per step
create or replace function brain.autonomy_after_brain_status()
returns trigger language plpgsql security definer set search_path to '' as $$
declare r record; v_id uuid;
begin
  if new.status is not distinct from old.status then return null; end if;
  if new.status = 'rejected' and old.status in ('pending', 'changes_requested') then
    for r in select distinct k.kind from jsonb_array_elements(new.actions) a
             join brain.autonomy_kinds k on k.agent = 'brain' and k.kind = a->>'type' loop
      perform brain.autonomy_demote(new.tenant_id, 'brain', r.kind, 'demoted_rejected',
        left('Idea turned down: ' || new.title || coalesce(' (' || nullif(btrim(coalesce(new.decision_note, '')), '') || ')', '') || '.', 500), null, null);
    end loop;
  elsif new.status in ('done', 'failed') and old.status = 'executing' then
    for r in select ar.id, ar.action, ar.status, ar.error from brain.action_runs ar
             join brain.autonomy_kinds k on k.agent = 'brain' and k.kind = ar.action
             where ar.proposal_id = new.id and ar.tenant_id = new.tenant_id and ar.status in ('done', 'failed') loop
      v_id := null;
      insert into brain.autonomy_verifications (tenant_id, source, proposal_id, run_id, agent, kind, status, note, due_at, checked_at)
        values (new.tenant_id, 'brain', new.id, r.id, 'brain', r.action,
          case when r.status = 'failed' then 'fail' else 'pending' end,
          case when r.status = 'failed' then left('The step itself failed: ' || coalesce(r.error, 'no reason given'), 1000) end,
          now() + interval '5 minutes', case when r.status = 'failed' then now() end)
        on conflict do nothing
        returning id into v_id;
      if r.status = 'failed' and v_id is not null then
        perform brain.autonomy_demote(new.tenant_id, 'brain', r.action, 'demoted_failed_check',
          left('The step itself failed: ' || coalesce(r.error, 'no reason given'), 500), null, v_id);
      end if;
    end loop;
  end if;
  return null;
end $$;

drop trigger if exists autonomy_guard_approve on planning.agent_proposals;
create trigger autonomy_guard_approve before update of status on planning.agent_proposals
  for each row execute function brain.autonomy_guard_approve();
drop trigger if exists autonomy_after_status on planning.agent_proposals;
create trigger autonomy_after_status after update of status on planning.agent_proposals
  for each row execute function brain.autonomy_after_agent_status();
drop trigger if exists autonomy_after_auto on planning.agent_proposals;
create trigger autonomy_after_auto after update of auto on planning.agent_proposals
  for each row execute function brain.autonomy_after_agent_auto();
drop trigger if exists autonomy_after_status on brain.proposals;
create trigger autonomy_after_status after update of status on brain.proposals
  for each row execute function brain.autonomy_after_brain_status();

-- ------------------------------------------------------------------ independent verification
-- Reads the business tables only; never the agent's own scan. Returns status, expected, found, note.

create or replace function brain.autonomy_check(p_id uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare
  v brain.autonomy_verifications; p planning.agent_proposals; ar brain.action_runs;
  t0 timestamptz; items jsonb; claimed int; found int; n2 int; n3 int; ids text[];
begin
  select * into v from brain.autonomy_verifications where id = p_id;
  if v.id is null then return jsonb_build_object('status', 'fail', 'note', 'Check not found'); end if;

  if v.source = 'brain' then
    select * into ar from brain.action_runs where id = v.run_id and tenant_id = v.tenant_id;
    if ar.id is null then return jsonb_build_object('status', 'fail', 'note', 'The step record is missing'); end if;
    if v.kind = 'create_follow_up' then
      if ar.result->>'id' is null then return jsonb_build_object('status', 'fail', 'note', 'The step did not return the task it made'); end if;
      found := (select count(*) from crm.activities a where a.tenant_id = v.tenant_id and a.id::text = ar.result->>'id');
      return jsonb_build_object('status', case when found = 1 then 'pass' else 'fail' end, 'expected', jsonb_build_object('task', ar.result->>'id'),
        'found', jsonb_build_object('tasks', found), 'note', case when found = 1 then 'The follow-up task is in CRM' else 'The follow-up task is not in CRM' end);
    elsif v.kind = 'create_lead' then
      if ar.result->>'id' is null then return jsonb_build_object('status', 'fail', 'note', 'The step did not return the lead it made'); end if;
      found := (select count(*) from crm.leads l where l.tenant_id = v.tenant_id and l.id::text = ar.result->>'id');
      return jsonb_build_object('status', case when found = 1 then 'pass' else 'fail' end, 'expected', jsonb_build_object('lead', ar.result->>'id'),
        'found', jsonb_build_object('leads', found), 'note', case when found = 1 then 'The lead is in CRM' else 'The lead is not in CRM' end);
    elsif v.kind = 'create_draft_reorder' then
      ids := array(select jsonb_array_elements_text(coalesce(ar.result->'ids', '[]'::jsonb)));
      claimed := cardinality(ids);
      if claimed = 0 then return jsonb_build_object('status', 'fail', 'note', 'The step did not return any purchase order'); end if;
      found := (select count(*) from accounting.purchase_orders po where po.tenant_id = v.tenant_id and po.id::text = any(ids));
      return jsonb_build_object('status', case when found = claimed then 'pass' else 'fail' end, 'expected', jsonb_build_object('orders', claimed),
        'found', jsonb_build_object('orders', found), 'note', format('%s of %s draft purchase orders are in Purchase orders', found, claimed));
    end if;
    return jsonb_build_object('status', 'no_check', 'note', 'No automatic check for this step yet');
  end if;

  select * into p from planning.agent_proposals where id = v.proposal_id and tenant_id = v.tenant_id;
  if p.id is null then return jsonb_build_object('status', 'fail', 'note', 'The proposal is missing'); end if;
  if p.status = 'failed' then
    return jsonb_build_object('status', 'fail', 'note', left('The run itself failed: ' || coalesce(p.result->>'error', 'no reason given'), 1000));
  end if;
  t0 := coalesce(p.decided_at, p.executed_at, v.created_at) - interval '1 minute';
  select coalesce(jsonb_agg(x), '[]'::jsonb) into items
    from jsonb_array_elements(p.items) x where not (coalesce(x->>'key', '') = any(coalesce(p.skipped, '{}')));

  if p.agent = 'collections' then
    claimed := coalesce((p.result->>'emails_queued')::int, 0);
    if claimed = 0 then
      return jsonb_build_object('status', 'nothing', 'expected', jsonb_build_object('emails_queued', 0),
        'note', 'No email was queued (email not connected or nothing new to send), so there is nothing to confirm');
    end if;
    select count(*), count(*) filter (where r.status = 'sent'), count(*) filter (where r.status = 'failed')
      into found, n2, n3
      from accounting.reminder_log r
      where r.tenant_id = v.tenant_id and r.created_at >= t0
        and r.invoice_id::text in (select x->>'invoice_id' from jsonb_array_elements(items) x);
    return jsonb_build_object(
      'status', case when found < claimed or n3 > 0 then 'fail' when n2 < found then 'pending' else 'pass' end,
      'expected', jsonb_build_object('emails_queued', claimed), 'found', jsonb_build_object('in_send_log', found, 'sent', n2, 'failed', n3),
      'note', case when found < claimed then format('%s reminders were reported queued but only %s are in the send log', claimed, found)
                   when n3 > 0 then format('%s of %s reminders failed to send', n3, found)
                   when n2 < found then format('%s of %s reminders sent so far', n2, found)
                   else format('All %s reminders were sent', found) end);

  elsif p.agent = 'purchasing' then
    ids := array(select o->>'id' from jsonb_array_elements(coalesce(p.result->'orders', '[]'::jsonb)) o);
    claimed := cardinality(ids);
    if claimed = 0 then return jsonb_build_object('status', 'fail', 'note', 'No purchase order was reported'); end if;
    found := (select count(*) from accounting.purchase_orders po where po.tenant_id = v.tenant_id and po.id::text = any(ids));
    n2 := (select count(*) from jsonb_array_elements(items) x
           where x->>'vendor_id' is not null and coalesce((x->>'quantity')::numeric, 0) > 0
             and not exists (select 1 from accounting.purchase_orders po, jsonb_array_elements(po.line_items) li
                             where po.tenant_id = v.tenant_id and po.id::text = any(ids)
                               and li->>'item_id' = x->>'item_id' and (li->>'quantity')::numeric = (x->>'quantity')::numeric));
    return jsonb_build_object('status', case when found = claimed and n2 = 0 then 'pass' else 'fail' end,
      'expected', jsonb_build_object('orders', claimed), 'found', jsonb_build_object('orders', found, 'lines_missing', n2),
      'note', case when found < claimed then format('Only %s of %s purchase orders exist', found, claimed)
                   when n2 > 0 then format('%s ordered items are missing from the purchase orders or have another quantity', n2)
                   else format('%s purchase orders exist with every item and quantity', found) end);

  elsif p.agent = 'banking' then
    claimed := coalesce((p.result->>'matched')::int, 0);
    if claimed = 0 then return jsonb_build_object('status', 'nothing', 'note', 'No bank line was reported matched'); end if;
    found := (select count(*) from jsonb_array_elements(items) x join accounting.bank_lines b
                on b.id::text = x->>'bank_line_id' and b.tenant_id = v.tenant_id
              where b.journal_line_id::text = x->>'journal_line_id');
    return jsonb_build_object('status', case when found >= claimed then 'pass' else 'fail' end,
      'expected', jsonb_build_object('matched', claimed), 'found', jsonb_build_object('matched', found),
      'note', format('%s of %s bank lines are matched to the proposed ledger line', found, claimed));

  elsif p.agent = 'triage' then
    claimed := coalesce((p.result->>'triaged')::int, 0);
    if claimed = 0 then return jsonb_build_object('status', 'nothing', 'note', 'No ticket was reported changed'); end if;
    found := (select count(*) from jsonb_array_elements(items) x join chat.tickets t on t.id::text = x->>'ticket_id' and t.tenant_id = v.tenant_id
              where t.priority = x->'to'->>'priority' and t.type = x->'to'->>'type');
    return jsonb_build_object('status', case when found >= claimed then 'pass' else 'fail' end,
      'expected', jsonb_build_object('triaged', claimed), 'found', jsonb_build_object('triaged', found),
      'note', format('%s of %s tickets have the proposed priority and type', found, claimed));

  elsif p.agent = 'bills' then
    claimed := coalesce((p.result->>'bills')::int, 0);
    if claimed = 0 then return jsonb_build_object('status', 'nothing', 'note', 'No bill was reported created'); end if;
    found := (select count(*) from jsonb_array_elements(items) x join accounting.bill_captures c on c.id::text = x->>'capture_id' and c.tenant_id = v.tenant_id
              join accounting.bills b on b.id = c.bill_id and b.tenant_id = v.tenant_id);
    return jsonb_build_object('status', case when found >= claimed then 'pass' else 'fail' end,
      'expected', jsonb_build_object('bills', claimed), 'found', jsonb_build_object('bills', found),
      'note', format('%s of %s inbox documents are linked to a bill', found, claimed));

  elsif p.agent = 'expenses' then
    claimed := coalesce((p.result->>'approved')::int, 0);
    if claimed = 0 then return jsonb_build_object('status', 'nothing', 'note', 'No claim was reported approved'); end if;
    found := (select count(*) from jsonb_array_elements(items) x join hr.expense_claims c on c.id::text = x->>'claim_id' and c.tenant_id = v.tenant_id
              where c.status in ('approved', 'paid') and c.decided_at >= t0);
    return jsonb_build_object('status', case when found >= claimed then 'pass' else 'fail' end,
      'expected', jsonb_build_object('approved', claimed), 'found', jsonb_build_object('approved', found),
      'note', format('%s of %s expense claims are approved', found, claimed));

  elsif p.agent = 'payroll' then
    claimed := coalesce((p.result->>'approved')::int, 0);
    if claimed = 0 then return jsonb_build_object('status', 'nothing', 'note', 'No pay run was reported approved'); end if;
    found := (select count(*) from jsonb_array_elements(items) x join hr.pay_runs r on r.id::text = x->>'run_id' and r.tenant_id = v.tenant_id
              where r.status in ('approved', 'paid') and r.approved_at >= t0);
    return jsonb_build_object('status', case when found >= claimed then 'pass' else 'fail' end,
      'expected', jsonb_build_object('approved', claimed), 'found', jsonb_build_object('approved', found),
      'note', format('%s of %s pay runs are approved', found, claimed));

  elsif p.agent = 'credit' then
    claimed := coalesce((p.result->>'invoiced')::int, 0);
    if claimed = 0 then return jsonb_build_object('status', 'nothing', 'note', 'No order was reported invoiced'); end if;
    found := (select count(*) from jsonb_array_elements(items) x join revenue.orders o on o.id::text = x->>'order_id' and o.tenant_id = v.tenant_id
              join accounting.invoices i on i.id = o.invoice_id and i.tenant_id = v.tenant_id);
    return jsonb_build_object('status', case when found >= claimed then 'pass' else 'fail' end,
      'expected', jsonb_build_object('invoiced', claimed), 'found', jsonb_build_object('invoiced', found),
      'note', format('%s of %s orders have an invoice', found, claimed));

  elsif p.agent = 'stock' then
    claimed := coalesce((p.result->>'moved')::int, 0);
    if claimed = 0 then return jsonb_build_object('status', 'nothing', 'note', 'No stock move was reported'); end if;
    found := (select count(*) from inventory.transfers t where t.tenant_id = v.tenant_id and t.created_at >= t0 and t.note like 'Stock agent:%');
    return jsonb_build_object('status', case when found >= 1 then 'pass' else 'fail' end,
      'expected', jsonb_build_object('item_moves', claimed), 'found', jsonb_build_object('transfers', found),
      'note', format('%s stock transfers made by the agent are in Inventory', found));

  elsif p.agent in ('markdown', 'margin') then
    claimed := coalesce((p.result->>(case when p.agent = 'markdown' then 'marked_down' else 'repriced' end))::int, 0);
    found := (select count(*) from jsonb_array_elements(items) x join inventory.items i on i.id::text = x->>'item_id' and i.tenant_id = v.tenant_id
              where x->>'new_price' is not null and (p.agent = 'markdown' or x->>'kind' = 'stale_price')
                and i.price = (x->>'new_price')::numeric);
    n2 := coalesce((p.result->>'tasks')::int, 0);
    n3 := case when n2 > 0 then (select count(*) from crm.activities a where a.tenant_id = v.tenant_id and a.created_at >= t0 and a.subject like 'Fix pricing:%') else 0 end;
    if claimed = 0 and n2 = 0 then return jsonb_build_object('status', 'nothing', 'note', 'No price or task was reported changed'); end if;
    return jsonb_build_object('status', case when found >= claimed and n3 >= n2 then 'pass' else 'fail' end,
      'expected', jsonb_build_object('prices', claimed, 'tasks', n2), 'found', jsonb_build_object('prices', found, 'tasks', n3),
      'note', format('%s of %s prices are at the new price', found, claimed) || case when n2 > 0 then format('; %s of %s pricing tasks exist', n3, n2) else '' end);

  elsif p.agent = 'billcheck' then
    claimed := coalesce((p.result->>'held')::int, 0);
    if claimed = 0 then return jsonb_build_object('status', 'nothing', 'note', 'No bill was reported held'); end if;
    found := (select count(*) from jsonb_array_elements(items) x join accounting.ap_bill_approvals a on a.bill_id::text = x->>'bill_id' and a.tenant_id = v.tenant_id);
    return jsonb_build_object('status', case when found >= claimed then 'pass' else 'fail' end,
      'expected', jsonb_build_object('held', claimed), 'found', jsonb_build_object('in_bill_approvals', found),
      'note', format('%s of %s bills are in Bill approvals', found, claimed));

  elsif p.agent = 'chase' then
    claimed := coalesce((p.result->>'chased')::int, 0);
    if claimed = 0 then return jsonb_build_object('status', 'nothing', 'note', 'No chase was reported recorded'); end if;
    found := (select count(*) from planning.supplier_chases s where s.tenant_id = v.tenant_id and s.created_at >= t0
              and s.po_id::text in (select x->>'po_id' from jsonb_array_elements(items) x));
    return jsonb_build_object('status', case when found >= claimed then 'pass' else 'fail' end,
      'expected', jsonb_build_object('chased', claimed), 'found', jsonb_build_object('chases', found),
      'note', format('%s of %s supplier chases are recorded', found, claimed));

  elsif p.agent in (select r.key from planning.agent_registry r) then
    claimed := coalesce((p.result->>'tasks')::int, 0);
    if claimed = 0 then return jsonb_build_object('status', 'nothing', 'note', 'No new task was reported (they were already on the list)'); end if;
    found := (select count(*) from crm.activities a where a.tenant_id = v.tenant_id and a.kind = 'task' and a.created_at >= t0
              and a.subject in (select left(coalesce(nullif(btrim(x->>'task'), ''), x->>'title', 'Follow up'), 200) from jsonb_array_elements(items) x));
    return jsonb_build_object('status', case when found >= claimed then 'pass' else 'fail' end,
      'expected', jsonb_build_object('tasks', claimed), 'found', jsonb_build_object('tasks', found),
      'note', format('%s of %s to-do tasks are in CRM', found, claimed));
  end if;
  return jsonb_build_object('status', 'no_check', 'note', 'No automatic check for this agent yet');
end $$;

-- Runs one check and stores the result. Still pending after 24 hours counts as failed.
create or replace function brain.autonomy_apply_check(p_id uuid)
returns text language plpgsql security definer set search_path to '' as $$
declare v brain.autonomy_verifications; r jsonb; st text; nt text;
begin
  select * into v from brain.autonomy_verifications where id = p_id for update skip locked;
  if v.id is null or v.status <> 'pending' then return null; end if;
  begin
    r := brain.autonomy_check(p_id);
  exception when others then
    r := jsonb_build_object('status', 'pending', 'note', left('The check could not run: ' || sqlerrm, 900));
  end;
  st := r->>'status'; nt := r->>'note';
  if st = 'pending' and v.created_at < now() - interval '24 hours' then
    st := 'fail'; nt := 'Still not confirmed after 24 hours: ' || coalesce(nt, '');
  end if;
  if st = 'pending' then
    update brain.autonomy_verifications set attempts = attempts + 1, due_at = now() + interval '15 minutes',
      note = left(nt, 1000), found = r->'found', expected = coalesce(r->'expected', expected) where id = v.id;
    return st;
  end if;
  update brain.autonomy_verifications set status = st, note = left(nt, 1000), found = r->'found',
    expected = coalesce(r->'expected', expected), attempts = attempts + 1, checked_at = now() where id = v.id;
  if st = 'fail' then
    perform brain.autonomy_demote(v.tenant_id, v.agent, v.kind, 'demoted_failed_check', left('Check failed: ' || coalesce(nt, ''), 500),
      case when v.source = 'agent' then v.proposal_id end, v.id);
  end if;
  return st;
end $$;

-- pg_cron, every 15 minutes
create or replace function brain.autonomy_verify_due(p_limit int default 500)
returns json language plpgsql security definer set search_path to '' as $$
declare r record; st text; n int := 0; passed int := 0; failed int := 0;
begin
  for r in select id from brain.autonomy_verifications where status = 'pending' and due_at <= now()
           order by due_at limit least(greatest(coalesce(p_limit, 500), 1), 2000) loop
    st := brain.autonomy_apply_check(r.id);
    n := n + 1;
    if st = 'pass' then passed := passed + 1; elsif st = 'fail' then failed := failed + 1; end if;
  end loop;
  return json_build_object('checked', n, 'passed', passed, 'failed', failed);
end $$;

-- ------------------------------------------------------------------ learnings and promotion suggestions

-- Threshold rules from this company's own decisions over 180 days (5+ approvals without edits)
create or replace function brain.autonomy_learn(p_tenant uuid)
returns int language plpgsql security definer set search_path to '' as $$
declare r record; n int := 0;
begin
  for r in
    select p.agent, k.kind,
      count(*) filter (where p.status in ('approved', 'done') and coalesce(cardinality(p.skipped), 0) = 0) as clean,
      count(*) filter (where p.status in ('approved', 'done', 'failed') and coalesce(cardinality(p.skipped), 0) > 0) as edited,
      count(*) filter (where p.status = 'rejected') as rejected,
      max(p.total) filter (where p.status in ('approved', 'done') and coalesce(cardinality(p.skipped), 0) = 0) as max_total,
      max(jsonb_array_length(p.items)) filter (where p.status in ('approved', 'done') and coalesce(cardinality(p.skipped), 0) = 0) as max_items,
      coalesce(sum(coalesce(cardinality(p.skipped), 0)), 0) as items_taken_out,
      (select coalesce(jsonb_object_agg(z.reason, z.n), '{}'::jsonb) from (
         select coalesce(nullif(q.reject_reason, ''), 'no reason given') as reason, count(*) as n from planning.agent_proposals q
         where q.tenant_id = p_tenant and q.agent = p.agent and q.status = 'rejected' and not coalesce(q.auto, false)
           and q.decided_at > now() - interval '180 days' group by 1) z) as reasons
    from planning.agent_proposals p join brain.autonomy_kinds k on k.agent = p.agent and k.agent <> 'brain'
    where p.tenant_id = p_tenant and p.decided_at > now() - interval '180 days' and not coalesce(p.auto, false) and p.decided_by is not null
      and coalesce(p.result->>'advice', 'false') <> 'true'
    group by p.agent, k.kind
  loop
    continue when r.clean < 5;
    if coalesce(r.max_total, 0) > 0 then
      insert into brain.autonomy_rules (tenant_id, agent, kind, rule, value, sample, evidence, computed_at)
        values (p_tenant, r.agent, r.kind, 'max_total', r.max_total, r.clean,
          jsonb_build_object('clean', r.clean, 'edited', r.edited, 'rejected', r.rejected, 'items_taken_out', r.items_taken_out, 'reject_reasons', r.reasons, 'days', 180), now())
        on conflict (tenant_id, agent, kind, rule) do update set value = excluded.value, sample = excluded.sample, evidence = excluded.evidence, computed_at = now();
      n := n + 1;
    end if;
    insert into brain.autonomy_rules (tenant_id, agent, kind, rule, value, sample, evidence, computed_at)
      values (p_tenant, r.agent, r.kind, 'max_items', r.max_items, r.clean,
        jsonb_build_object('clean', r.clean, 'edited', r.edited, 'rejected', r.rejected, 'items_taken_out', r.items_taken_out, 'reject_reasons', r.reasons, 'days', 180), now())
      on conflict (tenant_id, agent, kind, rule) do update set value = excluded.value, sample = excluded.sample, evidence = excluded.evidence, computed_at = now();
    n := n + 1;
  end loop;
  return n;
end $$;

-- One level up when the record since the last change supports it; an owner accepts or declines
create or replace function brain.autonomy_suggest(p_tenant uuid)
returns int language plpgsql security definer set search_path to '' as $$
declare r record; eff int; cap int; rec jsonb; need jsonb; n int := 0; new_id uuid;
begin
  for r in select l.*, k.label, k.max_level, k.risk_class from brain.autonomy_levels l
           join brain.autonomy_kinds k on k.agent = l.agent and k.kind = l.kind where l.tenant_id = p_tenant loop
    cap := brain.autonomy_cap(r.max_level, r.risk_class, r.owner_raised);
    eff := least(r.level, cap);
    continue when eff = 0 or eff >= cap;
    need := brain.autonomy_needs(eff + 1);
    rec := brain.autonomy_record(p_tenant, r.agent, r.kind, r.updated_at);
    continue when (rec->>'rejected')::int > 0 or (rec->>'fail')::int > 0
      or (rec->>'clean')::int < (need->>'clean')::int or (rec->>'pass')::int < (need->>'pass')::int;
    continue when exists (select 1 from brain.autonomy_suggestions s where s.tenant_id = p_tenant and s.agent = r.agent
                          and s.kind = r.kind and s.status = 'pending' and s.to_level = eff + 1);
    update brain.autonomy_suggestions set status = 'replaced', decided_at = now()
      where tenant_id = p_tenant and agent = r.agent and kind = r.kind and status = 'pending';
    insert into brain.autonomy_suggestions (tenant_id, agent, kind, from_level, to_level, evidence)
      values (p_tenant, r.agent, r.kind, eff, eff + 1, rec || jsonb_build_object('needs', need, 'since', r.updated_at))
      returning id into new_id;
    perform brain.autonomy_notify(p_tenant, left(r.label, 120) || ': ready for ' || brain.autonomy_level_name(eff + 1),
      format('%s approvals without changes and %s passed checks since the last change, none turned down or failed. An owner can accept it on the Autopilot page.',
        rec->>'clean', rec->>'pass'), 'autonomy:suggest:' || new_id);
    n := n + 1;
  end loop;
  return n;
end $$;

-- pg_cron, daily after the agents and the outcome measuring have run
create or replace function brain.autonomy_daily()
returns json language plpgsql security definer set search_path to '' as $$
declare t uuid; learned int := 0; suggested int := 0; errors int := 0;
begin
  for t in select distinct x.tenant_id from (
             select tenant_id from brain.autonomy_levels
             union select tenant_id from planning.agent_proposals where decided_at > now() - interval '180 days') x loop
    begin
      learned := learned + brain.autonomy_learn(t);
      suggested := suggested + brain.autonomy_suggest(t);
    exception when others then errors := errors + 1;
    end;
  end loop;
  return json_build_object('rules', learned, 'suggestions', suggested, 'errors', errors);
end $$;

-- ------------------------------------------------------------------ what people call

create or replace function brain.autonomy_set_level(p_tenant uuid, p_agent text, p_kind text, p_level int, p_note text default null, p_allow_sensitive boolean default false)
returns json language plpgsql security definer set search_path to '' as $$
declare k brain.autonomy_kinds; l brain.autonomy_levels; v_role text; v_note text := nullif(btrim(coalesce(p_note, '')), '');
  v_old int; v_raised boolean := false;
begin
  perform accounting.require_manager(p_tenant);
  v_role := brain.role_in(p_tenant);
  if length(v_note) > 500 then raise exception 'Keep the note under 500 characters'; end if;
  select * into k from brain.autonomy_kinds where agent = p_agent and kind = p_kind;
  if k.agent is null then raise exception 'Action not found'; end if;
  select * into l from brain.autonomy_levels where tenant_id = p_tenant and agent = p_agent and kind = p_kind for update;
  if l.tenant_id is not null then v_old := least(l.level, brain.autonomy_cap(k.max_level, k.risk_class, l.owner_raised)); end if;

  if p_level is null then
    if l.tenant_id is null then raise exception 'No level is set for this action'; end if;
    delete from brain.autonomy_levels where tenant_id = p_tenant and agent = p_agent and kind = p_kind;
    insert into brain.autonomy_history (tenant_id, agent, kind, from_level, to_level, reason, note, changed_by)
      values (p_tenant, p_agent, p_kind, v_old, null, 'cleared', coalesce(v_note, 'Back to working as before (no level)'), auth.uid());
    update brain.autonomy_suggestions set status = 'replaced', decided_at = now()
      where tenant_id = p_tenant and agent = p_agent and kind = p_kind and status = 'pending';
    return json_build_object('agent', p_agent, 'kind', p_kind, 'level', null);
  end if;

  if p_level not between 0 and 5 then raise exception 'Choose a level from L0 to L5'; end if;
  if p_level > k.max_level then
    raise exception '% can go up to % at most: it has no way to act on its own', k.label, brain.autonomy_level_name(k.max_level);
  end if;
  if p_level > 3 then
    if v_role <> 'owner' then raise exception 'Only an owner can set a level above L3'; end if;
    if v_note is null or length(v_note) < 3 then raise exception 'Say why this may run on its own'; end if;
    if k.risk_class <> 'internal' then
      if p_level > 4 then raise exception 'Money, outside messages and deletes never go above L4'; end if;
      if not coalesce(p_allow_sensitive, false) then
        raise exception '% moves money, messages people outside or deletes: confirm that you, the owner, allow it above L3', k.label;
      end if;
      v_raised := true;
    end if;
  elsif l.tenant_id is not null and p_level = v_old and l.level = p_level then
    raise exception '% is already set', brain.autonomy_level_name(p_level);
  end if;

  insert into brain.autonomy_levels (tenant_id, agent, kind, level, owner_raised, updated_by, updated_at)
    values (p_tenant, p_agent, p_kind, p_level, v_raised, auth.uid(), now())
    on conflict (tenant_id, agent, kind) do update set level = excluded.level,
      owner_raised = case when excluded.level > 3 then excluded.owner_raised else false end,
      updated_by = excluded.updated_by, updated_at = now();
  insert into brain.autonomy_history (tenant_id, agent, kind, from_level, to_level, reason, note, changed_by)
    values (p_tenant, p_agent, p_kind, v_old, p_level, 'set',
      coalesce(v_note, case when v_old is null then 'Level set' when p_level < v_old then 'Lowered' else 'Raised' end)
        || case when v_raised then ' (owner allowed above L3)' else '' end, auth.uid());
  update brain.autonomy_suggestions set status = 'replaced', decided_at = now()
    where tenant_id = p_tenant and agent = p_agent and kind = p_kind and status = 'pending';
  return json_build_object('agent', p_agent, 'kind', p_kind, 'level', p_level, 'level_name', brain.autonomy_level_name(p_level), 'previous', v_old);
end $$;

create or replace function brain.autonomy_decide_suggestion(p_tenant uuid, p_suggestion uuid, p_accept boolean, p_note text default null)
returns json language plpgsql security definer set search_path to '' as $$
declare s brain.autonomy_suggestions; l brain.autonomy_levels; k brain.autonomy_kinds; eff int; v_note text := nullif(btrim(coalesce(p_note, '')), '');
begin
  perform accounting.require_manager(p_tenant);
  if brain.role_in(p_tenant) <> 'owner' then raise exception 'Only an owner can accept or decline a promotion'; end if;
  if length(v_note) > 500 then raise exception 'Keep the note under 500 characters'; end if;
  select * into s from brain.autonomy_suggestions where id = p_suggestion and tenant_id = p_tenant for update;
  if s.id is null then raise exception 'Suggestion not found'; end if;
  if s.status <> 'pending' then raise exception 'This suggestion is already %', s.status; end if;
  if not coalesce(p_accept, false) then
    update brain.autonomy_suggestions set status = 'declined', decided_by = auth.uid(), decided_at = now(), decision_note = v_note where id = s.id;
    return json_build_object('id', s.id, 'status', 'declined');
  end if;
  select * into k from brain.autonomy_kinds where agent = s.agent and kind = s.kind;
  select * into l from brain.autonomy_levels where tenant_id = p_tenant and agent = s.agent and kind = s.kind for update;
  if l.tenant_id is null then raise exception 'The level was cleared since; set it again first'; end if;
  eff := least(l.level, brain.autonomy_cap(k.max_level, k.risk_class, l.owner_raised));
  if eff <> s.from_level then raise exception 'The level changed since this was suggested; refresh the page'; end if;
  if s.to_level > brain.autonomy_cap(k.max_level, k.risk_class, l.owner_raised) then raise exception 'That level is above what this action may have'; end if;
  update brain.autonomy_levels set level = s.to_level, updated_by = auth.uid(), updated_at = now()
    where tenant_id = p_tenant and agent = s.agent and kind = s.kind;
  insert into brain.autonomy_history (tenant_id, agent, kind, from_level, to_level, reason, note, suggestion_id, changed_by)
    values (p_tenant, s.agent, s.kind, s.from_level, s.to_level, 'promotion_accepted',
      left(format('Earned: %s approvals without changes, %s passed checks', s.evidence->>'clean', s.evidence->>'pass') || coalesce('. ' || v_note, ''), 500),
      s.id, auth.uid());
  update brain.autonomy_suggestions set status = 'accepted', decided_by = auth.uid(), decided_at = now(), decision_note = v_note where id = s.id;
  return json_build_object('id', s.id, 'status', 'accepted', 'level', s.to_level, 'level_name', brain.autonomy_level_name(s.to_level));
end $$;

create or replace function brain.autonomy_set_rule(p_tenant uuid, p_rule uuid, p_on boolean)
returns json language plpgsql security definer set search_path to '' as $$
declare r brain.autonomy_rules;
begin
  perform accounting.require_manager(p_tenant);
  update brain.autonomy_rules set status = case when coalesce(p_on, false) then 'active' else 'off' end, updated_by = auth.uid(), updated_at = now()
    where id = p_rule and tenant_id = p_tenant returning * into r;
  if r.id is null then raise exception 'Rule not found'; end if;
  perform planning.audit(p_tenant, null, r.agent, 'limits', jsonb_build_object('learned_rule', r.rule, 'status', r.status));
  return json_build_object('id', r.id, 'status', r.status);
end $$;

-- L1/L2: record that a person accepts the recommendation. Nothing is carried out.
create or replace function brain.autonomy_accept(p_tenant uuid, p_proposal uuid, p_note text default null)
returns json language plpgsql security definer set search_path to '' as $$
declare p planning.agent_proposals; v_kind text; v_level int; k brain.autonomy_kinds; v_note text := nullif(btrim(coalesce(p_note, '')), ''); v_msg text;
begin
  perform accounting.require_manager(p_tenant);
  if length(v_note) > 1000 then raise exception 'Keep the note under 1000 characters'; end if;
  select * into p from planning.agent_proposals where id = p_proposal and tenant_id = p_tenant for update;
  if p.id is null then raise exception 'Proposal not found'; end if;
  if p.status <> 'pending' then raise exception 'This proposal was already %', p.status; end if;
  v_kind := brain.autonomy_kind_for(p.agent);
  v_level := case when v_kind is null then null else brain.autonomy_level_of(p_tenant, p.agent, v_kind) end;
  select * into k from brain.autonomy_kinds where agent = p.agent and kind = v_kind;
  if v_level is null or v_level >= 3 or (v_level = 2 and k.drafts_only) then
    raise exception 'This agent may carry the proposal out: approve it on the Agents page instead';
  end if;
  if v_level = 0 then raise exception '% is set to L0 Observe: nothing it finds can be accepted', k.label; end if;
  v_msg := format('Accepted as advice at %s. Get-ly did not carry anything out: do it from the links.', brain.autonomy_level_name(v_level));
  perform set_config('brain.autonomy_accept', p.id::text, true);
  update planning.agent_proposals set status = 'approved', decided_by = auth.uid(), decided_at = now(), decision_note = v_note,
    result = jsonb_build_object('advice', true, 'autonomy_level', v_level, 'message', v_msg)
    where id = p.id;
  perform set_config('brain.autonomy_accept', '', true);
  perform planning.audit(p_tenant, p.id, p.agent, 'approved', jsonb_build_object('note', v_note, 'advice', true, 'autonomy_level', v_level));
  return json_build_object('status', 'approved', 'advice', true, 'message', v_msg);
end $$;

-- Owner or admin: re-learn rules, look for promotions and run this company's pending checks now
create or replace function brain.autonomy_refresh(p_tenant uuid)
returns json language plpgsql security definer set search_path to '' as $$
declare r record; st text; checked int := 0;
begin
  perform accounting.require_manager(p_tenant);
  for r in select id from brain.autonomy_verifications where tenant_id = p_tenant and status = 'pending' order by created_at limit 200 loop
    st := brain.autonomy_apply_check(r.id);
    if st is not null then checked := checked + 1; end if;
  end loop;
  return json_build_object('checked', checked, 'rules', brain.autonomy_learn(p_tenant), 'suggestions', brain.autonomy_suggest(p_tenant));
end $$;

-- brain-service (service role) asks before each Business Brain step
create or replace function brain.autonomy_step_allowed(p_tenant uuid, p_agent text, p_kind text)
returns json language plpgsql stable security definer set search_path to '' as $$
declare v_level int := brain.autonomy_level_of(p_tenant, p_agent, p_kind); k brain.autonomy_kinds;
begin
  if v_level is null or v_level >= 3 then return json_build_object('allowed', true, 'level', v_level); end if;
  select * into k from brain.autonomy_kinds where agent = p_agent and kind = p_kind;
  if v_level = 2 and k.drafts_only then return json_build_object('allowed', true, 'level', v_level); end if;
  return json_build_object('allowed', false, 'level', v_level,
    'reason', format('Held: this step is set to %s, so Get-ly doesn''t carry it out. Do it yourself or raise the level on the Autopilot page.', brain.autonomy_level_name(v_level)));
end $$;

-- Everything the Autopilot page shows. Any member reads; amounts in learned rules only for owners/admins.
create or replace function brain.autonomy_overview(p_tenant uuid)
returns json language plpgsql stable security definer set search_path to '' as $$
declare v_role text := brain.role_in(p_tenant); v_mgr boolean;
begin
  if auth.uid() is null or v_role is null then raise exception 'Company not found' using errcode = '42501'; end if;
  v_mgr := v_role in ('owner', 'admin');
  return json_build_object(
    'role', v_role, 'can_manage', v_mgr, 'is_owner', v_role = 'owner',
    'kinds', coalesce((select json_agg(json_build_object(
        'agent', x.agent, 'kind', x.kind, 'label', x.label, 'risk_class', x.risk_class, 'drafts_only', x.drafts_only,
        'has_check', x.has_check, 'max_level', x.max_level, 'cap', x.cap,
        'owner_cap', least(x.max_level, case when x.risk_class = 'internal' then 5 else 4 end),
        'level', x.eff, 'owner_raised', coalesce(x.owner_raised, false), 'updated_at', x.updated_at,
        'updated_by', (select u.email from auth.users u where u.id = x.updated_by),
        'auto_configured', exists (select 1 from brain.agent_policies bp where bp.tenant_id = p_tenant and bp.agent = x.agent and bp.mode = 'auto' and not bp.paused)
                         or exists (select 1 from planning.agent_settings st where st.tenant_id = p_tenant and st.agent = x.agent and st.auto_run),
        'record', brain.autonomy_record(p_tenant, x.agent, x.kind, coalesce(x.updated_at, now() - interval '90 days')),
        'next_needs', case when x.eff is not null and x.eff between 1 and x.cap - 1 then brain.autonomy_needs(x.eff + 1) end)
        order by x.agent = 'brain', x.eff is null, x.label)
      from (select k.*, l.level, l.owner_raised, l.updated_at, l.updated_by,
              brain.autonomy_cap(k.max_level, k.risk_class, l.owner_raised) as cap,
              case when l.level is null then null   -- least() ignores nulls, so test explicitly
                   else least(l.level, brain.autonomy_cap(k.max_level, k.risk_class, l.owner_raised)) end as eff
            from brain.autonomy_kinds k
            left join brain.autonomy_levels l on l.tenant_id = p_tenant and l.agent = k.agent and l.kind = k.kind) x), '[]'::json),
    'suggestions', coalesce((select json_agg(json_build_object('id', s.id, 'agent', s.agent, 'kind', s.kind, 'label', k.label,
        'from_level', s.from_level, 'to_level', s.to_level, 'evidence', s.evidence, 'created_at', s.created_at) order by s.created_at desc)
      from brain.autonomy_suggestions s join brain.autonomy_kinds k on k.agent = s.agent and k.kind = s.kind
      where s.tenant_id = p_tenant and s.status = 'pending'), '[]'::json),
    'history', coalesce((select json_agg(json_build_object('id', h.id, 'agent', h.agent, 'kind', h.kind, 'label', k.label,
        'from_level', h.from_level, 'to_level', h.to_level, 'reason', h.reason, 'note', h.note, 'at', h.at,
        'by', case when h.changed_by is null then null else (select u.email from auth.users u where u.id = h.changed_by) end) order by h.seq desc)
      from (select * from brain.autonomy_history h0 where h0.tenant_id = p_tenant order by h0.seq desc limit 50) h
      join brain.autonomy_kinds k on k.agent = h.agent and k.kind = h.kind), '[]'::json),
    'verifications', coalesce((select json_agg(json_build_object('id', v.id, 'agent', v.agent, 'kind', v.kind, 'label', k.label,
        'source', v.source, 'proposal_id', v.proposal_id, 'status', v.status, 'note', v.note, 'found', v.found, 'expected', v.expected,
        'created_at', v.created_at, 'checked_at', v.checked_at, 'due_at', v.due_at,
        'title', case when v.source = 'agent' then (select ap.title from planning.agent_proposals ap where ap.id = v.proposal_id)
                      else (select bp.title from brain.proposals bp where bp.id = v.proposal_id) end) order by v.created_at desc)
      from (select * from brain.autonomy_verifications v0 where v0.tenant_id = p_tenant order by v0.created_at desc limit 50) v
      join brain.autonomy_kinds k on k.agent = v.agent and k.kind = v.kind), '[]'::json),
    'verification_counts', (select json_build_object(
        'pass', count(*) filter (where status = 'pass'), 'fail', count(*) filter (where status = 'fail'),
        'pending', count(*) filter (where status = 'pending'), 'other', count(*) filter (where status in ('nothing', 'no_check')))
      from brain.autonomy_verifications where tenant_id = p_tenant and created_at > now() - interval '30 days'),
    'rules', coalesce((select json_agg(json_build_object('id', r.id, 'agent', r.agent, 'kind', r.kind, 'label', k.label, 'rule', r.rule,
        'value', case when r.rule = 'max_total' and not v_mgr then null else r.value end, 'sample', r.sample,
        'evidence', case when v_mgr then r.evidence else r.evidence - 'reject_reasons' end, 'status', r.status, 'computed_at', r.computed_at)
        order by k.label, r.rule)
      from brain.autonomy_rules r join brain.autonomy_kinds k on k.agent = r.agent and k.kind = r.kind where r.tenant_id = p_tenant), '[]'::json),
    'awaiting', coalesce((select json_agg(json_build_object('id', p.id, 'agent', p.agent, 'title', p.title, 'summary', p.summary,
        'items', jsonb_array_length(p.items), 'total', case when v_mgr then p.total end, 'currency', p.currency,
        'created_at', p.created_at, 'level', y.eff, 'label', y.label) order by p.created_at desc)
      from planning.agent_proposals p
      join (select k.agent, k.label, k.drafts_only, least(l.level, brain.autonomy_cap(k.max_level, k.risk_class, l.owner_raised)) as eff
            from brain.autonomy_levels l join brain.autonomy_kinds k on k.agent = l.agent and k.kind = l.kind
            where l.tenant_id = p_tenant and k.agent <> 'brain') y on y.agent = p.agent
      where p.tenant_id = p_tenant and p.status = 'pending' and (y.eff < 2 or (y.eff = 2 and not y.drafts_only))), '[]'::json));
end $$;

-- ------------------------------------------------------------------ grants

revoke all on function brain.autonomy_level_name(int) from public, anon;
revoke all on function brain.autonomy_cap(int, text, boolean) from public, anon;
revoke all on function brain.autonomy_needs(int) from public, anon;
revoke all on function brain.autonomy_kind_for(text) from public, anon, authenticated;
revoke all on function brain.autonomy_level_of(uuid, text, text) from public, anon, authenticated;
revoke all on function brain.autonomy_notify(uuid, text, text, text) from public, anon, authenticated;
revoke all on function brain.autonomy_record(uuid, text, text, timestamptz) from public, anon, authenticated;
revoke all on function brain.agent_auto_ok_base(uuid, text, uuid, numeric, integer, boolean) from public, anon, authenticated;
revoke all on function brain.autonomy_auto_ok(uuid, text, uuid, numeric, int) from public, anon, authenticated;
revoke all on function brain.agent_auto_ok(uuid, text, uuid, numeric, integer, boolean) from public, anon, authenticated;
revoke all on function brain.autonomy_guard_approve() from public, anon, authenticated;
revoke all on function brain.autonomy_demote(uuid, text, text, text, text, uuid, uuid) from public, anon, authenticated;
revoke all on function brain.autonomy_after_agent_status() from public, anon, authenticated;
revoke all on function brain.autonomy_after_agent_auto() from public, anon, authenticated;
revoke all on function brain.autonomy_after_brain_status() from public, anon, authenticated;
revoke all on function brain.autonomy_check(uuid) from public, anon, authenticated;
revoke all on function brain.autonomy_apply_check(uuid) from public, anon, authenticated;
revoke all on function brain.autonomy_verify_due(int) from public, anon, authenticated;
revoke all on function brain.autonomy_learn(uuid) from public, anon, authenticated;
revoke all on function brain.autonomy_suggest(uuid) from public, anon, authenticated;
revoke all on function brain.autonomy_daily() from public, anon, authenticated;

revoke all on function brain.autonomy_set_level(uuid, text, text, int, text, boolean) from public, anon;
revoke all on function brain.autonomy_decide_suggestion(uuid, uuid, boolean, text) from public, anon;
revoke all on function brain.autonomy_set_rule(uuid, uuid, boolean) from public, anon;
revoke all on function brain.autonomy_accept(uuid, uuid, text) from public, anon;
revoke all on function brain.autonomy_refresh(uuid) from public, anon;
revoke all on function brain.autonomy_overview(uuid) from public, anon;
grant execute on function brain.autonomy_set_level(uuid, text, text, int, text, boolean) to authenticated;
grant execute on function brain.autonomy_decide_suggestion(uuid, uuid, boolean, text) to authenticated;
grant execute on function brain.autonomy_set_rule(uuid, uuid, boolean) to authenticated;
grant execute on function brain.autonomy_accept(uuid, uuid, text) to authenticated;
grant execute on function brain.autonomy_refresh(uuid) to authenticated;
grant execute on function brain.autonomy_overview(uuid) to authenticated;

revoke all on function brain.autonomy_step_allowed(uuid, text, text) from public, anon, authenticated;
grant execute on function brain.autonomy_step_allowed(uuid, text, text) to service_role;

-- ------------------------------------------------------------------ schedules

do $cron$
begin
  if exists (select 1 from cron.job where jobname = 'brain-autonomy-verify') then perform cron.unschedule('brain-autonomy-verify'); end if;
  if exists (select 1 from cron.job where jobname = 'brain-autonomy-daily') then perform cron.unschedule('brain-autonomy-daily'); end if;
  perform cron.schedule('brain-autonomy-verify', '*/15 * * * *', 'select brain.autonomy_verify_due(500)');
  perform cron.schedule('brain-autonomy-daily', '50 6 * * *', 'select brain.autonomy_daily()');
end $cron$;
