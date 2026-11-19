-- 141: Limits on how much each agent may do on its own.
--
-- brain.agent_policies holds, per company and agent (collections, purchasing, close, cash):
--   mode               'off' (never runs), 'suggest' (prepares proposals, a person always approves)
--                      or 'auto' (approves on its own when the proposal is below auto_approve_below)
--   daily_action_cap   most items it may carry out on its own in a day
--   daily_spend_cap    most value it may approve on its own in a day
--   paused             stops it running and stops anything it prepared being carried out
-- brain.agent_blocks logs every time a limit held something back.
--
-- Enforced in planning.run_agent (auto-approval), planning.decide_agent (carrying out) and
-- planning.run_agents_scheduled (the morning run). With no policy row an agent behaves exactly as
-- before (planning.agent_settings auto-run and limit).

CREATE TABLE IF NOT EXISTS brain.agent_policies (
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  agent TEXT NOT NULL CHECK (agent IN ('collections', 'purchasing', 'close', 'cash')),
  mode TEXT NOT NULL DEFAULT 'suggest' CHECK (mode IN ('off', 'suggest', 'auto')),
  auto_approve_below NUMERIC CHECK (auto_approve_below IS NULL OR auto_approve_below > 0),
  daily_action_cap INT CHECK (daily_action_cap IS NULL OR daily_action_cap >= 0),
  daily_spend_cap NUMERIC CHECK (daily_spend_cap IS NULL OR daily_spend_cap >= 0),
  paused BOOLEAN NOT NULL DEFAULT false,
  updated_by UUID,
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  PRIMARY KEY (tenant_id, agent)
);

CREATE TABLE IF NOT EXISTS brain.agent_blocks (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  agent TEXT NOT NULL,
  proposal_id UUID,
  rule TEXT NOT NULL CHECK (rule IN ('paused', 'off', 'suggest_only', 'over_amount', 'action_cap', 'spend_cap', 'no_manager')),
  message TEXT NOT NULL,
  detail JSONB NOT NULL DEFAULT '{}'::jsonb,
  at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS agent_blocks_tenant_at ON brain.agent_blocks (tenant_id, at DESC);

ALTER TABLE brain.agent_policies ENABLE ROW LEVEL SECURITY;
ALTER TABLE brain.agent_blocks ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS tenant_rows ON brain.agent_policies;
DROP POLICY IF EXISTS tenant_rows ON brain.agent_blocks;
CREATE POLICY tenant_rows ON brain.agent_policies FOR SELECT TO authenticated USING (brain.is_member(tenant_id));
CREATE POLICY tenant_rows ON brain.agent_blocks FOR SELECT TO authenticated USING (brain.is_member(tenant_id));
REVOKE ALL ON brain.agent_policies, brain.agent_blocks FROM PUBLIC, anon;
GRANT SELECT ON brain.agent_policies, brain.agent_blocks TO authenticated;

-- ---- Internal helpers ----
CREATE OR REPLACE FUNCTION brain.log_agent_block(p_tenant UUID, p_agent TEXT, p_proposal UUID, p_rule TEXT, p_message TEXT, p_detail JSONB DEFAULT '{}')
RETURNS void LANGUAGE sql SECURITY DEFINER SET search_path = '' AS $$
  INSERT INTO brain.agent_blocks (tenant_id, agent, proposal_id, rule, message, detail)
  VALUES (p_tenant, p_agent, p_proposal, p_rule, p_message, coalesce(p_detail, '{}'::jsonb));
$$;

-- True (and logged) when the agent is paused or switched off in its limits
CREATE OR REPLACE FUNCTION brain.agent_stopped(p_tenant UUID, p_agent TEXT, p_proposal UUID)
RETURNS BOOLEAN LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE pol brain.agent_policies;
BEGIN
  SELECT * INTO pol FROM brain.agent_policies WHERE tenant_id = p_tenant AND agent = p_agent;
  IF NOT FOUND THEN RETURN false; END IF;
  IF pol.paused THEN
    PERFORM brain.log_agent_block(p_tenant, p_agent, p_proposal, 'paused',
      CASE WHEN p_proposal IS NULL THEN 'Didn''t run because the agent is paused' ELSE 'Not carried out because the agent is paused' END);
    RETURN true;
  END IF;
  IF pol.mode = 'off' THEN
    PERFORM brain.log_agent_block(p_tenant, p_agent, p_proposal, 'off',
      CASE WHEN p_proposal IS NULL THEN 'Didn''t run because the agent is set to off' ELSE 'Not carried out because the agent is set to off' END);
    RETURN true;
  END IF;
  RETURN false;
END;
$$;

-- May this new proposal be approved without a person? p_legacy is the old auto-run answer,
-- used when the company hasn't set limits for this agent.
CREATE OR REPLACE FUNCTION brain.agent_auto_ok(p_tenant UUID, p_agent TEXT, p_proposal UUID, p_total NUMERIC, p_count INT, p_legacy BOOLEAN)
RETURNS BOOLEAN LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  pol brain.agent_policies;
  done_actions INT; done_spend NUMERIC;
  amt NUMERIC := coalesce(p_total, 0);
BEGIN
  SELECT * INTO pol FROM brain.agent_policies WHERE tenant_id = p_tenant AND agent = p_agent;
  IF NOT FOUND THEN RETURN coalesce(p_legacy, false); END IF;

  IF pol.paused OR pol.mode = 'off' THEN RETURN false; END IF;  -- run_agent already stopped it
  IF pol.mode = 'suggest' THEN
    IF coalesce(p_legacy, false) THEN
      PERFORM brain.log_agent_block(p_tenant, p_agent, p_proposal, 'suggest_only',
        'Held for approval: the agent is set to suggest only', jsonb_build_object('total', amt));
    END IF;
    RETURN false;
  END IF;

  -- Auto mode acts as the owner or admin who set it, and only when that person is running it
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
$$;

REVOKE ALL ON FUNCTION brain.log_agent_block(UUID, TEXT, UUID, TEXT, TEXT, JSONB) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION brain.agent_stopped(UUID, TEXT, UUID) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION brain.agent_auto_ok(UUID, TEXT, UUID, NUMERIC, INT, BOOLEAN) FROM PUBLIC, anon, authenticated;

-- ---- Called from the Agents page ----
CREATE OR REPLACE FUNCTION brain.agent_policies_list(p_tenant UUID)
RETURNS JSON LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  IF NOT brain.is_member(p_tenant) THEN RAISE EXCEPTION 'Company not found'; END IF;
  RETURN json_build_object(
    'policies', coalesce((SELECT json_agg(json_build_object('agent', a.agent, 'mode', a.mode, 'auto_approve_below', a.auto_approve_below,
        'daily_action_cap', a.daily_action_cap, 'daily_spend_cap', a.daily_spend_cap, 'paused', a.paused,
        'updated_at', a.updated_at, 'updated_by_email', u.email))
      FROM brain.agent_policies a LEFT JOIN auth.users u ON u.id = a.updated_by WHERE a.tenant_id = p_tenant), '[]'::json),
    'blocks', coalesce((SELECT json_agg(x ORDER BY x.at DESC) FROM (
      SELECT b.id, b.agent, b.proposal_id, b.rule, b.message, b.detail, b.at FROM brain.agent_blocks b
      WHERE b.tenant_id = p_tenant ORDER BY b.at DESC LIMIT 50) x), '[]'::json));
END;
$$;

CREATE OR REPLACE FUNCTION brain.save_agent_policy(p_tenant UUID, p_agent TEXT, p_mode TEXT, p_auto_approve_below NUMERIC,
  p_daily_action_cap INT, p_daily_spend_cap NUMERIC, p_paused BOOLEAN)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF p_agent NOT IN ('collections', 'purchasing', 'close', 'cash') THEN RAISE EXCEPTION 'Agent not found'; END IF;
  IF p_mode NOT IN ('off', 'suggest', 'auto') THEN RAISE EXCEPTION 'Choose off, suggest only or auto'; END IF;
  IF p_mode = 'auto' AND p_agent NOT IN ('collections', 'purchasing') THEN
    RAISE EXCEPTION 'Only the collections and purchasing agents can approve on their own';
  END IF;
  IF p_mode = 'auto' AND (p_auto_approve_below IS NULL OR p_auto_approve_below <= 0) THEN
    RAISE EXCEPTION 'Set the amount it may approve below before choosing auto';
  END IF;
  IF p_auto_approve_below IS NOT NULL AND (p_auto_approve_below <= 0 OR p_auto_approve_below > 1e9) THEN RAISE EXCEPTION 'Enter an amount above zero'; END IF;
  IF p_daily_action_cap IS NOT NULL AND (p_daily_action_cap < 0 OR p_daily_action_cap > 100000) THEN RAISE EXCEPTION 'Enter a daily action limit of zero or more'; END IF;
  IF p_daily_spend_cap IS NOT NULL AND (p_daily_spend_cap < 0 OR p_daily_spend_cap > 1e10) THEN RAISE EXCEPTION 'Enter a daily spend limit of zero or more'; END IF;

  INSERT INTO brain.agent_policies (tenant_id, agent, mode, auto_approve_below, daily_action_cap, daily_spend_cap, paused, updated_by)
    VALUES (p_tenant, p_agent, p_mode, p_auto_approve_below, p_daily_action_cap, p_daily_spend_cap, coalesce(p_paused, false), auth.uid())
    ON CONFLICT (tenant_id, agent) DO UPDATE SET mode = excluded.mode, auto_approve_below = excluded.auto_approve_below,
      daily_action_cap = excluded.daily_action_cap, daily_spend_cap = excluded.daily_spend_cap, paused = excluded.paused,
      updated_by = excluded.updated_by, updated_at = now();
  PERFORM planning.audit(p_tenant, NULL, p_agent, 'limits', jsonb_build_object('mode', p_mode, 'auto_approve_below', p_auto_approve_below,
    'daily_action_cap', p_daily_action_cap, 'daily_spend_cap', p_daily_spend_cap, 'paused', coalesce(p_paused, false)));
END;
$$;

REVOKE ALL ON FUNCTION brain.agent_policies_list(UUID) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION brain.save_agent_policy(UUID, TEXT, TEXT, NUMERIC, INT, NUMERIC, BOOLEAN) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION brain.agent_policies_list(UUID) TO authenticated;
GRANT EXECUTE ON FUNCTION brain.save_agent_policy(UUID, TEXT, TEXT, NUMERIC, INT, NUMERIC, BOOLEAN) TO authenticated;

-- ---- Wire the limits into the existing agent functions ----
-- Small, checked text edits to the live definitions so nothing else in them changes.
DO $mig$
DECLARE
  def TEXT; head TEXT; cond TEXT; s INT; e INT;
  anchor_on TEXT := 'IF NOT st.enabled THEN RAISE EXCEPTION ''This agent is switched off for your company''; END IF;';
  auto_start TEXT := '  IF st.auto_run AND st.updated_by IS NOT NULL';
  auto_then TEXT := ' THEN' || chr(10) || '    PERFORM planning.decide_agent(p_tenant, new_id, true,';
  decide_anchor TEXT := 'IF p.status <> ''pending'' THEN RAISE EXCEPTION ''This proposal was already %'', p.status; END IF;';
BEGIN
  -- run_agent: stop when paused/off, and route auto-approval through the limits
  def := pg_get_functiondef('planning.run_agent(uuid,text)'::regprocedure);
  IF position('brain.agent_auto_ok' IN def) = 0 THEN
    IF position(anchor_on IN def) = 0 OR position(auto_start IN def) = 0 OR position(auto_then IN def) = 0 THEN
      RAISE EXCEPTION 'planning.run_agent has changed; update migration 141';
    END IF;
    def := replace(def, anchor_on, anchor_on || chr(10) ||
      '  IF brain.agent_stopped(p_tenant, p_agent, NULL) THEN' || chr(10) ||
      '    RETURN json_build_object(''proposal'', NULL, ''found'', 0, ''message'', ''This agent is paused or set to off in its limits, so it didn''''t run.'');' || chr(10) ||
      '  END IF;');
    s := position(auto_start IN def);
    e := position(auto_then IN def);
    cond := substring(def FROM s + length('  IF ') FOR e - s - length('  IF '));
    def := substring(def FROM 1 FOR s - 1)
      || '  IF brain.agent_auto_ok(p_tenant, p_agent, new_id, total, jsonb_array_length(items), (' || cond || '))'
      || substring(def FROM e);
    EXECUTE def;
  END IF;

  -- decide_agent: nothing is carried out while the agent is paused or off
  def := pg_get_functiondef('planning.decide_agent(uuid,uuid,boolean,text,text[])'::regprocedure);
  IF position('brain.agent_stopped' IN def) = 0 THEN
    IF position(decide_anchor IN def) = 0 THEN RAISE EXCEPTION 'planning.decide_agent has changed; update migration 141'; END IF;
    def := replace(def, decide_anchor, decide_anchor || chr(10) ||
      '  IF p_approve AND brain.agent_stopped(p_tenant, p.agent, p_proposal) THEN' || chr(10) ||
      '    RETURN json_build_object(''status'', ''blocked'', ''result'', json_build_object(''error'', ''This agent is paused or set to off, so nothing it prepared can be carried out. Change its limits first.''));' || chr(10) ||
      '  END IF;');
    EXECUTE def;
  END IF;
END
$mig$;

-- The morning run: agents with auto-run in their old settings or auto mode in their limits,
-- skipping any that are paused, off or set to suggest only.
CREATE OR REPLACE FUNCTION planning.run_agents_scheduled()
RETURNS integer LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE s RECORD; n INT := 0;
BEGIN
  FOR s IN
    SELECT DISTINCT ON (q.tenant_id, q.agent) q.tenant_id, q.agent, q.run_as FROM (
      SELECT st.tenant_id, st.agent, st.updated_by AS run_as, 2 AS pick
        FROM planning.agent_settings st
        WHERE st.enabled AND st.auto_run AND NOT EXISTS (SELECT 1 FROM brain.agent_policies bp WHERE bp.tenant_id = st.tenant_id AND bp.agent = st.agent)
      UNION ALL
      SELECT bp.tenant_id, bp.agent, bp.updated_by, 1
        FROM brain.agent_policies bp
        WHERE bp.mode = 'auto' AND NOT bp.paused
          AND (planning.agent_setting(bp.tenant_id, bp.agent)).enabled
    ) q
    WHERE q.agent IN ('collections', 'purchasing') AND q.run_as IS NOT NULL
      AND NOT coalesce(demo.is_demo_tenant(q.tenant_id), false)
      AND EXISTS (SELECT 1 FROM public.tenant_members m WHERE m.tenant_id = q.tenant_id AND m.user_id = q.run_as AND m.role IN ('owner', 'admin'))
    ORDER BY q.tenant_id, q.agent, q.pick
  LOOP
    BEGIN
      PERFORM set_config('request.jwt.claims', json_build_object('sub', s.run_as, 'role', 'authenticated',
        'email', (SELECT email FROM auth.users WHERE id = s.run_as))::text, true);
      PERFORM planning.run_agent(s.tenant_id, s.agent);
      n := n + 1;
    EXCEPTION WHEN OTHERS THEN
      RAISE WARNING 'Agent % for % failed: %', s.agent, s.tenant_id, SQLERRM;
    END;
  END LOOP;
  PERFORM set_config('request.jwt.claims', '', true);
  RETURN n;
END;
$$;

NOTIFY pgrst, 'reload schema';
