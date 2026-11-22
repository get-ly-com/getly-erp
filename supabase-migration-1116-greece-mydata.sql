-- 1116: Greece AADE myDATA, ERP channel, direct (lib/einvoiceDirect/mydata.ts, /api/einvoice/mydata).
-- Same shared direct tables as Egypt, Kenya and Spain (1000, 1115):
--   settings  afm (9-digit tax number), branch, series, payment_type, exemption_category, b2b_direct
--   secrets   user_id and subscription_key from the myDATA REST API registration, in Vault
-- B2B invoices are blocked from the direct channel unless b2b_direct is on, because mandatory B2B e-invoicing
-- (Law 5222/2025) may require a certified provider; retail receipts (type 11.1) go direct.

INSERT INTO einvoice.schemes (code, country, country_name, name, authority, status, adapter, note, sort) VALUES
  ('mydata', 'GR', 'Greece', 'myDATA', 'Independent Authority for Public Revenue (AADE)', 'live', 'mydata',
   'Each invoice is sent to AADE myDATA and gets a MARK number and QR link. Business-to-business e-invoices may need a certified provider under Law 5222/2025; retail receipts go direct.', 21)
ON CONFLICT (code) DO UPDATE SET country = EXCLUDED.country, country_name = EXCLUDED.country_name, name = EXCLUDED.name,
  authority = EXCLUDED.authority, status = EXCLUDED.status, adapter = EXCLUDED.adapter, note = EXCLUDED.note;

DO $c$
DECLARE r record; v_new text;
BEGIN
  FOR r IN SELECT c.conrelid::regclass::text t, c.conname, pg_get_constraintdef(c.oid) d FROM pg_constraint c
           WHERE c.conrelid IN ('einvoice.direct_profiles'::regclass, 'einvoice.direct_submissions'::regclass, 'einvoice.direct_item_codes'::regclass)
             AND c.contype = 'c' AND c.conname LIKE '%scheme_check' LOOP
    IF position('mydata' IN r.d) = 0 THEN
      v_new := replace(r.d, $q$'verifactu'::text$q$, $q$'verifactu'::text, 'mydata'::text$q$);
      IF v_new = r.d THEN RAISE EXCEPTION '1116: unexpected scheme check on %: %', r.t, r.d; END IF;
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
  IF position('mydata' IN d) = 0 THEN
    d := replace(d, $q$    WHEN 'verifactu' THEN ARRAY['cert_pfx', 'cert_password']$q$, $q$    WHEN 'verifactu' THEN ARRAY['cert_pfx', 'cert_password']
    WHEN 'mydata' THEN ARRAY['user_id', 'subscription_key']$q$);
    IF position('mydata' IN d) = 0 THEN RAISE EXCEPTION '1116: direct_secret_kinds patch did not apply'; END IF;
    EXECUTE d;
  END IF;
  d := pg_get_functiondef('einvoice.direct_save_profile(uuid,text,text,jsonb)'::regprocedure);
  IF position('mydata' IN d) = 0 THEN
    d := replace(d, $q$IF p_scheme NOT IN ('eta', 'etims', 'verifactu') THEN$q$, $q$IF p_scheme NOT IN ('eta', 'etims', 'verifactu', 'mydata') THEN$q$);
    d := replace(d, $q$OR einvoice.direct_profiles.settings->>'nif' IS DISTINCT FROM EXCLUDED.settings->>'nif'$q$,
                    $q$OR einvoice.direct_profiles.settings->>'nif' IS DISTINCT FROM EXCLUDED.settings->>'nif'
                    OR einvoice.direct_profiles.settings->>'afm' IS DISTINCT FROM EXCLUDED.settings->>'afm'$q$);
    IF position('mydata' IN d) = 0 OR position($q$settings->>'afm'$q$ IN d) = 0 THEN RAISE EXCEPTION '1116: direct_save_profile patch did not apply'; END IF;
    EXECUTE d;
  END IF;
  d := pg_get_functiondef('einvoice.srv_direct_context(text,uuid,text)'::regprocedure);
  IF position('myDATA' IN d) = 0 THEN
    d := replace(d, $q$WHEN 'verifactu' THEN 'VERI*FACTU'$q$, $q$WHEN 'verifactu' THEN 'VERI*FACTU' WHEN 'mydata' THEN 'myDATA'$q$);
    IF position('myDATA' IN d) = 0 THEN RAISE EXCEPTION '1116: srv_direct_context patch did not apply'; END IF;
    EXECUTE d;
  END IF;
  d := pg_get_functiondef('einvoice.direct_overview(uuid)'::regprocedure);
  IF position($q$'mydata'$q$ IN d) = 0 THEN
    d := replace(d, $q$WHERE s.code IN ('eta', 'etims', 'verifactu')$q$, $q$WHERE s.code IN ('eta', 'etims', 'verifactu', 'mydata')$q$);
    IF position($q$'mydata'$q$ IN d) = 0 THEN RAISE EXCEPTION '1116: direct_overview patch did not apply'; END IF;
    EXECUTE d;
  END IF;
  d := pg_get_functiondef('intelligence.go_live_core(uuid)'::regprocedure);
  IF position($q$'mydata'$q$ IN d) = 0 THEN
    d := replace(d, $q$  elsif ctry = 'ES' then$q$, $q$  elsif ctry = 'GR' then
    select count(*) > 0, bool_or(environment = 'production' and status = 'active') into prof, prod from einvoice.direct_profiles
      where tenant_id = p_tenant and scheme = 'mydata';
    v_link := '/saas/accounting/mydata';
  elsif ctry = 'ES' then$q$);
    IF position($q$'mydata'$q$ IN d) = 0 THEN RAISE EXCEPTION '1116: go_live_core patch did not apply'; END IF;
    EXECUTE d;
  END IF;
END
$do$;

NOTIFY pgrst, 'reload schema';
