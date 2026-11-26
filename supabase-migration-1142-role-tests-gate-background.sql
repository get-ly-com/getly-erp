-- 1142: the deploy gate no longer runs the role tests inside the web request.
-- deploy.mjs calls public.role_tests_gate with the site's public key, so the call runs as anon, whose
-- statement_timeout is 3s. The suite grew to about 3s and deploys began failing with "canceling statement
-- due to statement timeout". Now the gate starts a one-off pg_cron job (no 3s limit) and answers
-- {pending: true} at once; the job runs the suite, records it in sysadmin.role_test_runs and removes
-- itself. deploy.mjs asks again every few seconds until a run newer than its request is there.
-- A run from the last minute is still returned straight away, as before.

CREATE OR REPLACE FUNCTION sysadmin.role_tests_job()
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
BEGIN
  -- One run at a time; a run from the last 30 seconds already answers the request
  IF pg_try_advisory_lock(hashtext('role_tests_job')) THEN
    BEGIN
      IF NOT EXISTS (SELECT 1 FROM sysadmin.role_test_runs WHERE at > now() - interval '30 seconds') THEN
        PERFORM sysadmin.run_role_tests('deploy');
      END IF;
    EXCEPTION WHEN others THEN
      PERFORM pg_advisory_unlock(hashtext('role_tests_job'));
      RAISE;
    END;
    PERFORM pg_advisory_unlock(hashtext('role_tests_job'));
  END IF;
  PERFORM cron.unschedule(jobid) FROM cron.job WHERE jobname = 'role-tests-on-request';
END;
$function$;

REVOKE ALL ON FUNCTION sysadmin.role_tests_job() FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION public.role_tests_gate(p_key text DEFAULT NULL::text)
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
    RETURN jsonb_build_object('ok', r.ok, 'passed', r.passed, 'failed', to_jsonb(r.failed), 'at', r.at, 'fresh', r.at > now() - interval '15 seconds');
  END IF;
  IF NOT EXISTS (SELECT 1 FROM cron.job WHERE jobname = 'role-tests-on-request') THEN
    PERFORM cron.schedule('role-tests-on-request', '2 seconds', 'SELECT sysadmin.role_tests_job()');
  END IF;
  RETURN jsonb_build_object('pending', true, 'last_at', r.at);
END;
$function$;
