-- 943: fixes from the Supabase security advisor (2026-11-21)
--
-- 1. public.can_user_perform answered for ANY user id, and anon could call it, so anyone could probe how a
--    company's roles are set up. It now only answers for the signed-in caller (or the server), and anon
--    loses EXECUTE. RoleGate and ApprovalGate already pass the caller's own id, so they keep working.
-- 2. public.role_tests_gate could be started by anyone with the public key and returned the failing test
--    names. It now needs a private gate key (ROLE_TESTS_KEY in the git-ignored frontend/.env.local, used by
--    scripts/deploy.mjs). Only the key's sha256 is stored, in sysadmin.deploy_gate_keys.
-- 3. reports.seed_ceo_reports_for_module gets a fixed search_path; it is an admin seeding tool, so signed-in
--    users and PUBLIC lose EXECUTE.

BEGIN;

-- 1 ---------------------------------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.can_user_perform(p_user_id uuid, p_company_id bigint, p_resource text, p_action text)
 RETURNS TABLE(can_perform boolean, approval_gate_level integer, geo_required boolean)
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'setup', 'pg_temp'
AS $function$
  SELECT * FROM setup.can_user_perform(p_user_id, p_company_id, p_resource, p_action)
  WHERE p_user_id = auth.uid() OR coalesce(auth.role(), '') = 'service_role';
$function$;

REVOKE ALL ON FUNCTION public.can_user_perform(uuid, bigint, text, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.can_user_perform(uuid, bigint, text, text) TO authenticated, service_role;

-- 2 ---------------------------------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS sysadmin.deploy_gate_keys (
  key_hash   text PRIMARY KEY,
  label      text NOT NULL,
  created_at timestamptz NOT NULL DEFAULT now()
);
ALTER TABLE sysadmin.deploy_gate_keys ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON sysadmin.deploy_gate_keys FROM PUBLIC, anon, authenticated;

INSERT INTO sysadmin.deploy_gate_keys (key_hash, label)
VALUES ('32bf2daf65b9d1f12acbe5fe2cb670cebe7e5b3767a99db4e9aaa366f02a130e', 'deploy.mjs (founder machine)')
ON CONFLICT (key_hash) DO NOTHING;

DROP FUNCTION IF EXISTS public.role_tests_gate();

CREATE FUNCTION public.role_tests_gate(p_key text DEFAULT NULL)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  r sysadmin.role_test_runs;
BEGIN
  IF coalesce(auth.role(), '') <> 'service_role' AND NOT EXISTS (
       SELECT 1 FROM sysadmin.deploy_gate_keys
       WHERE key_hash = encode(extensions.digest(coalesce(p_key, ''), 'sha256'), 'hex')) THEN
    RAISE EXCEPTION 'Not allowed: a deploy gate key is needed' USING ERRCODE = '42501';
  END IF;

  PERFORM pg_advisory_xact_lock(hashtext('role_tests_gate'));
  SELECT * INTO r FROM sysadmin.role_test_runs ORDER BY at DESC LIMIT 1;
  IF r.id IS NOT NULL AND r.at > now() - interval '1 minute' THEN
    RETURN jsonb_build_object('ok', r.ok, 'passed', r.passed, 'failed', to_jsonb(r.failed), 'at', r.at, 'fresh', false);
  END IF;
  RETURN sysadmin.run_role_tests('deploy') || jsonb_build_object('fresh', true);
END;
$function$;

REVOKE ALL ON FUNCTION public.role_tests_gate(text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.role_tests_gate(text) TO anon, authenticated, service_role;

-- 3 ---------------------------------------------------------------------------------------------------
ALTER FUNCTION reports.seed_ceo_reports_for_module(text, text) SET search_path = '';
REVOKE ALL ON FUNCTION reports.seed_ceo_reports_for_module(text, text) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION reports.seed_ceo_reports_for_module(text, text) TO service_role;

COMMIT;

NOTIFY pgrst, 'reload schema';
