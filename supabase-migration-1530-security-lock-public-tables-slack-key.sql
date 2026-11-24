-- 1530: security audit 2026-11-24 (applied to production the same day)
-- 1. Enable row-level security and revoke anon/authenticated on every public table that had none
--    (74 unused commission, approvals, scheduling, manufacturing and billing draft tables).
-- 2. planning.slack_act now takes the server key (p_key) first; the old 4-argument form is dropped.
-- 3. workspace.calculate_project_profitability / update_project_progress: fixed search_path, no anon.

DO $$
DECLARE r record;
BEGIN
  FOR r IN
    SELECT c.oid::regclass AS t
    FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
    WHERE n.nspname = 'public' AND c.relkind IN ('r','p') AND NOT c.relrowsecurity
  LOOP
    EXECUTE format('ALTER TABLE %s ENABLE ROW LEVEL SECURITY', r.t);
    EXECUTE format('REVOKE ALL ON %s FROM anon, authenticated, PUBLIC', r.t);
  END LOOP;
END $$;

DROP FUNCTION IF EXISTS planning.slack_act(text, text, text, text);
CREATE OR REPLACE FUNCTION planning.slack_act(p_key text, p_token text, p_team text, p_slack_user text, p_decision text)
 RETURNS json LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE a planning.slack_actions; who UUID; result JSON;
BEGIN
  PERFORM einvoice.require_server(p_key, NULL);
  IF p_decision NOT IN ('approve', 'reject') THEN RAISE EXCEPTION 'Choose approve or reject'; END IF;
  SELECT * INTO a FROM planning.slack_actions WHERE token_hash = encode(extensions.digest(coalesce(p_token, ''), 'sha256'), 'hex') FOR UPDATE;
  IF a.token_hash IS NULL OR a.used_at IS NOT NULL OR a.expires_at < now() THEN RAISE EXCEPTION 'This button has expired. Open Get-ly to decide.'; END IF;
  IF NOT EXISTS (SELECT 1 FROM planning.account_links l WHERE l.tenant_id = a.tenant_id AND l.provider = 'slack' AND l.external_id = p_team) THEN
    RAISE EXCEPTION 'This Slack workspace is not connected to that company';
  END IF;
  SELECT user_id INTO who FROM planning.slack_people WHERE slack_team = p_team AND slack_user = p_slack_user AND tenant_id = a.tenant_id;
  IF who IS NULL THEN RAISE EXCEPTION 'Link your Slack user in Get-ly (Integrations, Connectors) before deciding from Slack'; END IF;
  PERFORM set_config('request.jwt.claims', json_build_object('sub', who, 'role', 'authenticated')::text, true);
  PERFORM set_config('request.jwt.claim.sub', who::text, true);
  result := brain.decide(a.proposal_id, p_decision, 'Decided in Slack');
  UPDATE planning.slack_actions SET used_at = now() WHERE proposal_id = a.proposal_id;
  RETURN result;
END;
$function$;
REVOKE ALL ON FUNCTION planning.slack_act(text, text, text, text, text) FROM PUBLIC, authenticated;
GRANT EXECUTE ON FUNCTION planning.slack_act(text, text, text, text, text) TO anon;

ALTER FUNCTION workspace.calculate_project_profitability(uuid, uuid) SET search_path TO '';
ALTER FUNCTION workspace.update_project_progress(uuid, uuid) SET search_path TO '';
REVOKE ALL ON FUNCTION workspace.calculate_project_profitability(uuid, uuid) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION workspace.update_project_progress(uuid, uuid) FROM PUBLIC, anon;

NOTIFY pgrst, 'reload schema';
