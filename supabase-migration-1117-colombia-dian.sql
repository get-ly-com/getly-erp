-- 1117: Colombia DIAN Factura Electrónica de Venta, direct as "software propio" (lib/dian/*, /api/einvoice/dian).
-- Shared direct tables from 1000 / 1115 / 1116:
--   settings  nit, dv, legal_name, trade_name, account_type (1 company / 2 person), tax_level, municipality_code, city,
--             department, department_code, address_line, email, software_id, provider_nit, provider_dv, prefix,
--             resolution, range_from, range_to, valid_from, valid_to, test_set_id, payment_means
--   secrets   cert_pem and key_pem (the signing certificate and its unencrypted private key), software_pin,
--             technical_key (ClTec of the numbering range), in Vault
--   next_number  DIAN consecutive within the authorised range (number = range_from + seq - 1) and the file counter
-- environment: sandbox = DIAN habilitación (ProfileExecutionID 2), production = 1.

INSERT INTO einvoice.schemes (code, country, country_name, name, authority, status, adapter, note, sort) VALUES
  ('dian', 'CO', 'Colombia', 'DIAN factura electrónica', 'Dirección de Impuestos y Aduanas Nacionales (DIAN)', 'live', 'dian',
   'Each invoice is signed (XAdES-EPES), gets a CUFE and is validated by DIAN before it goes to the customer. The software must first pass DIAN''s test set (habilitación).', 22)
ON CONFLICT (code) DO UPDATE SET country = EXCLUDED.country, country_name = EXCLUDED.country_name, name = EXCLUDED.name,
  authority = EXCLUDED.authority, status = EXCLUDED.status, adapter = EXCLUDED.adapter, note = EXCLUDED.note;

DO $c$
DECLARE r record; v_new text;
BEGIN
  FOR r IN SELECT c.conrelid::regclass::text t, c.conname, pg_get_constraintdef(c.oid) d FROM pg_constraint c
           WHERE c.conrelid IN ('einvoice.direct_profiles'::regclass, 'einvoice.direct_submissions'::regclass, 'einvoice.direct_item_codes'::regclass)
             AND c.contype = 'c' AND c.conname LIKE '%scheme_check' LOOP
    IF position('''dian''' IN r.d) = 0 THEN
      v_new := replace(r.d, $q$'mydata'::text$q$, $q$'mydata'::text, 'dian'::text$q$);
      IF v_new = r.d THEN RAISE EXCEPTION '1117: unexpected scheme check on %: %', r.t, r.d; END IF;
      EXECUTE format('ALTER TABLE %s DROP CONSTRAINT %I', r.t, r.conname);
      EXECUTE format('ALTER TABLE %s ADD CONSTRAINT %I %s', r.t, r.conname, v_new);
    END IF;
  END LOOP;
END
$c$;

DO $do$
DECLARE d text;
BEGIN
  d := pg_get_functiondef('einvoice.direct_secret_kinds(text)'::regprocedure);
  IF position($q$'dian'$q$ IN d) = 0 THEN
    d := replace(d, $q$    WHEN 'mydata' THEN ARRAY['user_id', 'subscription_key']$q$, $q$    WHEN 'mydata' THEN ARRAY['user_id', 'subscription_key']
    WHEN 'dian' THEN ARRAY['cert_pem', 'key_pem', 'software_pin', 'technical_key']$q$);
    IF position($q$'dian'$q$ IN d) = 0 THEN RAISE EXCEPTION '1117: direct_secret_kinds patch did not apply'; END IF;
    EXECUTE d;
  END IF;
  d := pg_get_functiondef('einvoice.direct_save_profile(uuid,text,text,jsonb)'::regprocedure);
  IF position($q$'dian'$q$ IN d) = 0 THEN
    d := replace(d, $q$IF p_scheme NOT IN ('eta', 'etims', 'verifactu', 'mydata') THEN$q$, $q$IF p_scheme NOT IN ('eta', 'etims', 'verifactu', 'mydata', 'dian') THEN$q$);
    d := replace(d, $q$OR einvoice.direct_profiles.settings->>'afm' IS DISTINCT FROM EXCLUDED.settings->>'afm'$q$,
                    $q$OR einvoice.direct_profiles.settings->>'afm' IS DISTINCT FROM EXCLUDED.settings->>'afm'
                    OR einvoice.direct_profiles.settings->>'software_id' IS DISTINCT FROM EXCLUDED.settings->>'software_id'$q$);
    IF position($q$'dian'$q$ IN d) = 0 OR position($q$settings->>'software_id'$q$ IN d) = 0 THEN RAISE EXCEPTION '1117: direct_save_profile patch did not apply'; END IF;
    EXECUTE d;
  END IF;
  d := pg_get_functiondef('einvoice.srv_direct_context(text,uuid,text)'::regprocedure);
  IF position($q$'DIAN'$q$ IN d) = 0 THEN
    d := replace(d, $q$WHEN 'mydata' THEN 'myDATA'$q$, $q$WHEN 'mydata' THEN 'myDATA' WHEN 'dian' THEN 'DIAN'$q$);
    IF position($q$'DIAN'$q$ IN d) = 0 THEN RAISE EXCEPTION '1117: srv_direct_context patch did not apply'; END IF;
    EXECUTE d;
  END IF;
  d := pg_get_functiondef('einvoice.direct_overview(uuid)'::regprocedure);
  IF position($q$'dian'$q$ IN d) = 0 THEN
    d := replace(d, $q$WHERE s.code IN ('eta', 'etims', 'verifactu', 'mydata')$q$, $q$WHERE s.code IN ('eta', 'etims', 'verifactu', 'mydata', 'dian')$q$);
    IF position($q$'dian'$q$ IN d) = 0 THEN RAISE EXCEPTION '1117: direct_overview patch did not apply'; END IF;
    EXECUTE d;
  END IF;
  d := pg_get_functiondef('intelligence.go_live_core(uuid)'::regprocedure);
  IF position($q$'dian'$q$ IN d) = 0 THEN
    d := replace(d, $q$  elsif ctry = 'GR' then$q$, $q$  elsif ctry = 'CO' then
    select count(*) > 0, bool_or(environment = 'production' and status = 'active') into prof, prod from einvoice.direct_profiles
      where tenant_id = p_tenant and scheme = 'dian';
    v_link := '/saas/accounting/dian';
  elsif ctry = 'GR' then$q$);
    IF position($q$'dian'$q$ IN d) = 0 THEN RAISE EXCEPTION '1117: go_live_core patch did not apply'; END IF;
    EXECUTE d;
  END IF;
END
$do$;

NOTIFY pgrst, 'reload schema';
