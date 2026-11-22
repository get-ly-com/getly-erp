-- 1115: Spain VERI*FACTU, direct to the AEAT (lib/einvoiceDirect/verifactu.ts, /api/einvoice/verifactu).
-- Uses the shared direct e-invoicing tables from 1000 (direct_profiles, direct_submissions, Vault secrets):
--   settings  nif, legal_name, simplified_below (F2 for invoices without a buyer NIF), exempt_cause (E1..E6 for
--             exempt lines), seal (true when the certificate is a "certificado de sello")
--   secrets   cert_pfx (the company's certificate as base64 PKCS#12) and cert_password, in Vault
--   device    last: the record the next one chains to {nif, number, date, huella}; lease_until: send lock
-- Every record's huella includes the previous record's, so records must go one at a time per company:
-- srv_vf_begin takes a 2-minute lock and returns the record to chain to; srv_vf_commit moves the chain on
-- (only when the AEAT accepted the record: Correcto or AceptadoConErrores) and releases the lock.

INSERT INTO einvoice.schemes (code, country, country_name, name, authority, status, adapter, note, sort) VALUES
  ('verifactu', 'ES', 'Spain', 'VERI*FACTU', 'Agencia Tributaria (AEAT)', 'live', 'verifactu',
   'Every invoice record is chained to the one before with a SHA-256 hash and sent to the AEAT as it is issued. Mandatory from 1 January 2027 for companies paying corporate tax and 1 July 2027 for everyone else.', 20)
ON CONFLICT (code) DO UPDATE SET country = EXCLUDED.country, country_name = EXCLUDED.country_name, name = EXCLUDED.name,
  authority = EXCLUDED.authority, status = EXCLUDED.status, adapter = EXCLUDED.adapter, note = EXCLUDED.note;

DO $c$
DECLARE r record; v_def text; v_new text;
BEGIN
  FOR r IN SELECT c.conrelid::regclass::text t, c.conname, pg_get_constraintdef(c.oid) d FROM pg_constraint c
           WHERE c.conrelid IN ('einvoice.direct_profiles'::regclass, 'einvoice.direct_submissions'::regclass, 'einvoice.direct_item_codes'::regclass)
             AND c.contype = 'c' AND c.conname LIKE '%scheme_check' LOOP
    IF position('verifactu' IN r.d) = 0 THEN
      v_new := replace(r.d, $q$'etims'::text$q$, $q$'etims'::text, 'verifactu'::text$q$);
      IF v_new = r.d THEN RAISE EXCEPTION '1115: unexpected scheme check on %: %', r.t, r.d; END IF;
      EXECUTE format('ALTER TABLE %s DROP CONSTRAINT %I', r.t, r.conname);
      EXECUTE format('ALTER TABLE %s ADD CONSTRAINT %I %s', r.t, r.conname, v_new);
    END IF;
  END LOOP;
END
$c$;

-- Secret kinds and the save check learn the new scheme (patched so other schemes stay exactly as they are)
DO $do$
DECLARE d text;
BEGIN
  d := pg_get_functiondef('einvoice.direct_secret_kinds(text)'::regprocedure);
  IF position('verifactu' IN d) = 0 THEN
    d := replace(d, $q$    ELSE ARRAY[]::text[] END$q$, $q$    WHEN 'verifactu' THEN ARRAY['cert_pfx', 'cert_password']
    ELSE ARRAY[]::text[] END$q$);
    IF position('verifactu' IN d) = 0 THEN RAISE EXCEPTION '1115: direct_secret_kinds patch did not apply'; END IF;
    EXECUTE d;
  END IF;
  d := pg_get_functiondef('einvoice.direct_save_profile(uuid,text,text,jsonb)'::regprocedure);
  IF position('verifactu' IN d) = 0 THEN
    d := replace(d, $q$IF p_scheme NOT IN ('eta', 'etims') THEN$q$, $q$IF p_scheme NOT IN ('eta', 'etims', 'verifactu') THEN$q$);
    d := replace(d, $q$OR einvoice.direct_profiles.settings->>'rin' IS DISTINCT FROM EXCLUDED.settings->>'rin'$q$,
                    $q$OR einvoice.direct_profiles.settings->>'rin' IS DISTINCT FROM EXCLUDED.settings->>'rin'
                    OR einvoice.direct_profiles.settings->>'nif' IS DISTINCT FROM EXCLUDED.settings->>'nif'$q$);
    IF position('verifactu' IN d) = 0 OR position($q$settings->>'nif'$q$ IN d) = 0 THEN RAISE EXCEPTION '1115: direct_save_profile patch did not apply'; END IF;
    EXECUTE d;
  END IF;
  d := pg_get_functiondef('einvoice.srv_direct_context(text,uuid,text)'::regprocedure);
  IF position('VERI*FACTU' IN d) = 0 THEN
    d := replace(d, $q$CASE p_scheme WHEN 'eta' THEN 'ETA' ELSE 'eTIMS' END$q$, $q$CASE p_scheme WHEN 'eta' THEN 'ETA' WHEN 'verifactu' THEN 'VERI*FACTU' ELSE 'eTIMS' END$q$);
    IF position('VERI*FACTU' IN d) = 0 THEN RAISE EXCEPTION '1115: srv_direct_context patch did not apply'; END IF;
    EXECUTE d;
  END IF;
END
$do$;

-- Chain lock: returns the record to chain to, or refuses if another record is being sent
CREATE OR REPLACE FUNCTION einvoice.srv_vf_begin(p_key text, p_tenant uuid)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE p einvoice.direct_profiles;
BEGIN
  PERFORM einvoice.require_server(p_key, p_tenant);
  SELECT * INTO p FROM einvoice.direct_profiles WHERE tenant_id = p_tenant AND scheme = 'verifactu' FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Set up VERI*FACTU first' USING ERRCODE = 'P0001'; END IF;
  IF (p.device->>'lease_until')::timestamptz > now() THEN
    RAISE EXCEPTION 'Another invoice is being sent to the AEAT right now. Try again in a minute.' USING ERRCODE = 'P0001';
  END IF;
  UPDATE einvoice.direct_profiles SET device = device || jsonb_build_object('lease_until', now() + interval '2 minutes'), updated_at = now()
   WHERE tenant_id = p_tenant AND scheme = 'verifactu';
  RETURN coalesce(p.device->(p.environment || '_last'), 'null'::jsonb);
END $$;

-- Moves the chain on (p_last not null) and releases the lock
CREATE OR REPLACE FUNCTION einvoice.srv_vf_commit(p_key text, p_tenant uuid, p_last jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE env text;
BEGIN
  PERFORM einvoice.require_server(p_key, p_tenant);
  SELECT environment INTO env FROM einvoice.direct_profiles WHERE tenant_id = p_tenant AND scheme = 'verifactu' FOR UPDATE;
  IF p_last IS NOT NULL AND (jsonb_typeof(p_last) <> 'object' OR coalesce(p_last->>'huella', '') !~ '^[0-9A-F]{64}$') THEN
    RAISE EXCEPTION 'Bad chain record' USING ERRCODE = 'P0001';
  END IF;
  UPDATE einvoice.direct_profiles
     SET device = (device - 'lease_until') || CASE WHEN p_last IS NULL THEN '{}'::jsonb ELSE jsonb_build_object(env || '_last', p_last) END,
         status = CASE WHEN p_last IS NOT NULL THEN 'active' ELSE status END, updated_at = now()
   WHERE tenant_id = p_tenant AND scheme = 'verifactu';
  RETURN jsonb_build_object('ok', true);
END $$;

REVOKE ALL ON FUNCTION einvoice.srv_vf_begin(text, uuid), einvoice.srv_vf_commit(text, uuid, jsonb) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION einvoice.srv_vf_begin(text, uuid), einvoice.srv_vf_commit(text, uuid, jsonb) TO authenticated;

-- The shared overview (Settings screens) includes the Spain profile
DO $do$
DECLARE d text := pg_get_functiondef('einvoice.direct_overview(uuid)'::regprocedure);
BEGIN
  IF position($q$'verifactu'$q$ IN d) = 0 THEN
    d := replace(d, $q$WHERE s.code IN ('eta', 'etims')$q$, $q$WHERE s.code IN ('eta', 'etims', 'verifactu')$q$);
    IF position($q$'verifactu'$q$ IN d) = 0 THEN RAISE EXCEPTION '1115: direct_overview patch did not apply'; END IF;
    EXECUTE d;
  END IF;
END
$do$;

-- Go-live checklist (1114): Spain points at this scheme and its page
DO $do$
DECLARE d text := pg_get_functiondef('intelligence.go_live_core(uuid)'::regprocedure);
BEGIN
  IF position($q$'verifactu'$q$ IN d) = 0 THEN
    d := replace(d, $q$  elsif exists (select 1 from einvoice.schemes where country = ctry) then$q$,
$q$  elsif ctry = 'ES' then
    select count(*) > 0, bool_or(environment = 'production' and status = 'active') into prof, prod from einvoice.direct_profiles
      where tenant_id = p_tenant and scheme = 'verifactu';
    v_link := '/saas/accounting/verifactu';
  elsif exists (select 1 from einvoice.schemes where country = ctry) then$q$);
    IF position($q$'verifactu'$q$ IN d) = 0 THEN RAISE EXCEPTION '1115: go_live_core patch did not apply'; END IF;
    EXECUTE d;
  END IF;
END
$do$;

NOTIFY pgrst, 'reload schema';
