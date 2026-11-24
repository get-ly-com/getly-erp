-- 1143b: the hand-worked rule checks (1143) join the deploy gate's suites. Since 1145 the gate runs the suites as a
-- background job through sysadmin.report_tests_result(), so the new suite is added there.
CREATE OR REPLACE FUNCTION sysadmin.report_tests_result()
 RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE a jsonb; b jsonb; o jsonb; m jsonb; r jsonb;
BEGIN
  a := sysadmin.report_tests(25); b := sysadmin.payroll_tests(); o := sysadmin.official_checks(); m := sysadmin.official_checks_more();
  r := sysadmin.rule_checks();
  RETURN jsonb_build_object('ok', (a->>'ok')::boolean AND (b->>'ok')::boolean AND (o->>'ok')::boolean AND (m->>'ok')::boolean AND (r->>'ok')::boolean,
    'passed', (a->>'passed')::int + (b->>'passed')::int + (o->>'passed')::int + (m->>'passed')::int + (r->>'passed')::int,
    'failed', (a->>'failed')::int + (b->>'failed')::int + (o->>'failed')::int + (m->>'failed')::int + (r->>'failed')::int,
    'companies', a->'companies', 'countries', b->'countries', 'official', (o->>'passed')::int + (m->>'passed')::int, 'rule_checks', (r->>'passed')::int,
    'failures', (a->'failures') || (b->'failures') || (o->'failures') || (m->'failures') || (r->'failures'),
    'warnings', sysadmin.tax_table_status(60));
END;
$function$;
REVOKE ALL ON FUNCTION sysadmin.report_tests_result() FROM PUBLIC, anon, authenticated;
