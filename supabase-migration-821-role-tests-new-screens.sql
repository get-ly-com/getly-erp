-- 821: Role tests for the screens added on 2026-11-20 (calls, email inbox, custom fields, succession,
-- benefits enrolment, shop look and pickup, company data export). Runs inside sysadmin.role_tests_body,
-- so every deploy and the hourly run check them. Also see 820 (removed PUBLIC/anon execute on new helpers).

CREATE OR REPLACE FUNCTION sysadmin.role_tests_new_screens(t_a uuid, owner_a uuid, viewer uuid, outsider_b uuid,
  INOUT passed int, INOUT failed text)
LANGUAGE plpgsql SET search_path = ''
AS $$
DECLARE
  chk record;
  blocked boolean;
BEGIN
  -- A viewer may read but never change or export
  PERFORM set_config('request.jwt.claims', json_build_object('sub', viewer, 'role', 'authenticated', 'aal', 'aal1')::text, true);
  FOR chk IN SELECT * FROM (VALUES
    ('viewer logs a CRM call', 'SELECT crm.log_call($1, ''{"direction":"outbound","outcome":"connected","phone":"+15550000","notes":"t"}''::jsonb)'),
    ('viewer changes email inbox settings', 'SELECT chat.email_settings_save($1, ''{"address":"t@x.test"}''::jsonb)'),
    ('viewer makes a new inbox token', 'SELECT chat.email_new_token($1)'),
    ('viewer adds a custom field', 'SELECT core.record_field_save($1, ''{"entity":"customer","label":"T","type":"text"}''::jsonb)'),
    ('viewer opens succession plans', 'SELECT hr.succession_overview($1)'),
    ('viewer adds a key role', 'SELECT hr.key_role_save($1, ''{"title":"T","importance":"high"}''::jsonb)'),
    ('viewer opens benefits enrolment admin', 'SELECT comp.enrolment_admin($1)'),
    ('viewer opens the data export', 'SELECT accounting.export_catalog($1)'),
    ('viewer downloads company rows', 'SELECT accounting.export_rows($1, ''customers'')'),
    ('viewer changes shop look and pickup', 'SELECT commerce.save_storefront_brand($1, ''{"brand_color":"#000000","delivery_enabled":true}''::jsonb)')
  ) v(label, q) LOOP
    blocked := false;
    BEGIN EXECUTE chk.q USING t_a; EXCEPTION WHEN others THEN blocked := true; END;
    IF blocked THEN passed := passed + 1; ELSE failed := failed || E'\n- ' || chk.label || ' was allowed'; END IF;
  END LOOP;

  -- Someone outside the company sees nothing of it
  IF outsider_b IS NOT NULL THEN
    PERFORM set_config('request.jwt.claims', json_build_object('sub', outsider_b, 'role', 'authenticated', 'aal', 'aal1')::text, true);
    FOR chk IN SELECT * FROM (VALUES
      ('outsider lists calls', 'SELECT crm.list_calls($1)'),
      ('outsider reads the email inbox', 'SELECT chat.email_inbox($1)'),
      ('outsider downloads company rows', 'SELECT accounting.export_rows($1, ''customers'')'),
      ('outsider reads custom fields', 'SELECT core.record_fields_list($1)')
    ) v(label, q) LOOP
      blocked := false;
      BEGIN EXECUTE chk.q USING t_a; EXCEPTION WHEN others THEN blocked := true; END;
      IF blocked THEN passed := passed + 1; ELSE failed := failed || E'\n- ' || chk.label || ' was allowed'; END IF;
    END LOOP;
  END IF;

  -- The owner can use the admin screens
  PERFORM set_config('request.jwt.claims', json_build_object('sub', owner_a, 'role', 'authenticated', 'aal', 'aal2')::text, true);
  BEGIN PERFORM accounting.export_catalog(t_a); PERFORM hr.succession_overview(t_a); PERFORM comp.enrolment_admin(t_a); passed := passed + 1;
  EXCEPTION WHEN others THEN failed := failed || E'\n- owner refused on export/succession/enrolment admin: ' || sqlerrm; END;

  -- Anonymous callers can't run any of the private functions
  IF EXISTS (SELECT 1 FROM unnest(ARRAY[
      'crm.list_calls(uuid,jsonb)', 'crm.log_call(uuid,jsonb)', 'chat.email_inbox(uuid)', 'chat.email_reply(uuid,uuid,text,text)',
      'core.record_field_save(uuid,jsonb)', 'hr.succession_overview(uuid)', 'comp.my_benefits(uuid)', 'comp.enrolment_admin(uuid)',
      'accounting.export_rows(uuid,text,integer,integer)', 'accounting.export_catalog(uuid)',
      'commerce.storefront_brand(uuid)', 'commerce.save_storefront_brand(uuid,jsonb)', 'hr.benefit_costs(uuid,uuid,date,date,numeric)']) f
    WHERE has_function_privilege('anon', f::regprocedure, 'execute'))
  THEN failed := failed || E'\n- anon can execute a private function from the 2026-11-20 screens';
  ELSE passed := passed + 1; END IF;
END $$;
REVOKE ALL ON FUNCTION sysadmin.role_tests_new_screens(uuid, uuid, uuid, uuid, int, text) FROM PUBLIC, anon, authenticated;

-- Call it from the suite, just before the result is reported
DO $m$
DECLARE d text; n text;
BEGIN
  d := pg_get_functiondef('sysadmin.role_tests_body()'::regprocedure);
  IF position('role_tests_new_screens' IN d) > 0 THEN RETURN; END IF;
  n := replace(d, E'  IF failed <> \'\' THEN\n    RAISE EXCEPTION \'ROLE TESTS FAILED',
    E'  SELECT x.passed, x.failed INTO passed, failed FROM sysadmin.role_tests_new_screens(t_a, owner_a, viewer,\n'
    || E'    (SELECT tm.user_id FROM public.tenant_members tm WHERE tm.tenant_id = t_b AND tm.user_id NOT IN (SELECT user_id FROM public.tenant_members WHERE tenant_id = t_a) LIMIT 1),\n'
    || E'    passed, failed) x;\n\n  IF failed <> \'\' THEN\n    RAISE EXCEPTION \'ROLE TESTS FAILED');
  IF n = d THEN RAISE EXCEPTION 'could not find where to add the new checks'; END IF;
  EXECUTE n;
END $m$;
