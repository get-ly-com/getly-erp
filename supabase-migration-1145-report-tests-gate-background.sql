-- 1145: the report-tests deploy gate no longer runs the suites inside the web request.
-- Like the role tests (1142): deploy.mjs calls public.report_tests_gate with the public key, so it runs as
-- anon with a 3s statement limit. The report, payroll and official-check suites grew past that and deploys
-- stopped with "canceling statement due to statement timeout".
-- Now:
--   sysadmin.report_tests_result()  runs every suite and builds the result (ADD NEW SUITES HERE, not in the gate)
--   sysadmin.report_tests_job()     one-off pg_cron job: runs it with no 3s limit, saves it, removes itself
--   public.report_tests_gate()      returns a result from the last minute, or starts the job and says pending

CREATE TABLE IF NOT EXISTS sysadmin.report_test_runs (
  id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  at timestamptz NOT NULL DEFAULT now(),
  result jsonb NOT NULL
);
ALTER TABLE sysadmin.report_test_runs ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON sysadmin.report_test_runs FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION sysadmin.report_tests_result()
 RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE a jsonb; b jsonb; o jsonb; m jsonb;
BEGIN
  a := sysadmin.report_tests(25); b := sysadmin.payroll_tests(); o := sysadmin.official_checks(); m := sysadmin.official_checks_more();
  RETURN jsonb_build_object('ok', (a->>'ok')::boolean AND (b->>'ok')::boolean AND (o->>'ok')::boolean AND (m->>'ok')::boolean,
    'passed', (a->>'passed')::int + (b->>'passed')::int + (o->>'passed')::int + (m->>'passed')::int,
    'failed', (a->>'failed')::int + (b->>'failed')::int + (o->>'failed')::int + (m->>'failed')::int,
    'companies', a->'companies', 'countries', b->'countries', 'official', (o->>'passed')::int + (m->>'passed')::int,
    'failures', (a->'failures') || (b->'failures') || (o->'failures') || (m->'failures'),
    'warnings', sysadmin.tax_table_status(60));
END;
$function$;

CREATE OR REPLACE FUNCTION sysadmin.report_tests_job()
 RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE v jsonb;
BEGIN
  IF pg_try_advisory_lock(hashtext('report_tests_job')) THEN
    BEGIN
      IF NOT EXISTS (SELECT 1 FROM sysadmin.report_test_runs WHERE at > now() - interval '30 seconds') THEN
        BEGIN
          v := sysadmin.report_tests_result();
        EXCEPTION WHEN others THEN
          v := jsonb_build_object('ok', false, 'passed', 0, 'failed', 1, 'failures', jsonb_build_array(jsonb_build_object('report', 'suite', 'check', 'the report tests stopped: ' || left(SQLERRM, 300))));
        END;
        INSERT INTO sysadmin.report_test_runs (result) VALUES (v);
      END IF;
    EXCEPTION WHEN others THEN
      PERFORM pg_advisory_unlock(hashtext('report_tests_job'));
      RAISE;
    END;
    PERFORM pg_advisory_unlock(hashtext('report_tests_job'));
  END IF;
  PERFORM cron.unschedule(jobid) FROM cron.job WHERE jobname = 'report-tests-on-request';
END;
$function$;
REVOKE ALL ON FUNCTION sysadmin.report_tests_job() FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION sysadmin.report_tests_result() FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION public.report_tests_gate(p_key text DEFAULT NULL::text)
 RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE r sysadmin.report_test_runs;
BEGIN
  IF coalesce(auth.role(), '') <> 'service_role' AND NOT EXISTS (
       SELECT 1 FROM sysadmin.deploy_gate_keys WHERE key_hash = encode(extensions.digest(coalesce(p_key, ''), 'sha256'), 'hex')) THEN
    RAISE EXCEPTION 'Not allowed: a deploy gate key is needed' USING ERRCODE = '42501';
  END IF;
  PERFORM pg_advisory_xact_lock(hashtext('report_tests_gate'));
  SELECT * INTO r FROM sysadmin.report_test_runs ORDER BY at DESC LIMIT 1;
  IF r.id IS NOT NULL AND r.at > now() - interval '1 minute' THEN
    RETURN r.result || jsonb_build_object('at', r.at);
  END IF;
  IF NOT EXISTS (SELECT 1 FROM cron.job WHERE jobname = 'report-tests-on-request') THEN
    PERFORM cron.schedule('report-tests-on-request', '2 seconds', 'SELECT sysadmin.report_tests_job()');
  END IF;
  RETURN jsonb_build_object('pending', true, 'last_at', r.at);
END;
$function$;
