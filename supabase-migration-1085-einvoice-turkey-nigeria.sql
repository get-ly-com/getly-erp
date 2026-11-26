-- 1085: E-invoicing for Turkey (GİB e-Fatura / e-Arşiv Fatura through a special integrator) and Nigeria
-- (NRS e-invoicing, the Merchant-Buyer Solution, through the official API or an accredited provider).
--
-- Why new tables and not einvoice.direct_submissions (Egypt/Kenya): that table holds one row per invoice
-- (UNIQUE tenant, scheme, environment, invoice_id), so a return invoice (Turkey IADE) or a credit note
-- (Nigeria 381) against the same invoice can't be stored, and Turkey needs a gap-free number per series
-- and year. So, three small tables:
--   einvoice.trng_profiles   one row per company and scheme ('efatura' Turkey, 'nrs' Nigeria): environment,
--                            non-secret settings (tax number, address, series, integrator), status, last check
--   einvoice.trng_documents  one row per invoice or credit note sent: the built XML / JSON, official number,
--                            UUID (ETTN) or IRN, QR text, integrator / NRS answers, errors
--   einvoice.trng_counters   Turkey's invoice number sequence per series and year (GTL2026000000001)
-- Secrets (integrator user and password or API key; NRS API key and secret and the crypto keys) live in
-- Vault under 'trng_<scheme>_<tenant>_<environment>_<kind>' and only come back from the srv_trng_* functions,
-- which need the server key (einvoice.require_server). The browser only learns whether each one is set.

INSERT INTO einvoice.schemes (code, country, country_name, name, authority, status, adapter, note, sort) VALUES
  ('efatura', 'TR', 'Türkiye', 'e-Fatura and e-Arşiv Fatura', 'Gelir İdaresi Başkanlığı (GİB)', 'live', 'efatura',
   'Invoices to companies on GİB''s e-Fatura list go as e-Fatura; everyone else gets an e-Arşiv invoice. Sent in UBL-TR 1.2 through a GİB-authorised special integrator, which signs with your financial seal.', 23),
  ('nrs', 'NG', 'Nigeria', 'NRS e-invoicing (MBS)', 'Nigeria Revenue Service', 'live', 'nrs',
   'Each invoice is validated and signed by the Nigeria Revenue Service, gets an IRN and a QR code, and is passed to the buyer.', 24)
ON CONFLICT (code) DO UPDATE SET country = EXCLUDED.country, country_name = EXCLUDED.country_name, name = EXCLUDED.name,
  authority = EXCLUDED.authority, status = EXCLUDED.status, adapter = EXCLUDED.adapter, note = EXCLUDED.note, sort = EXCLUDED.sort;

CREATE TABLE IF NOT EXISTS einvoice.trng_profiles (
  tenant_id    uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  scheme       text NOT NULL CHECK (scheme IN ('efatura', 'nrs')),
  environment  text NOT NULL DEFAULT 'sandbox' CHECK (environment IN ('sandbox', 'production')),
  status       text NOT NULL DEFAULT 'not_started' CHECK (status IN ('not_started', 'ready', 'active')),
  settings     jsonb NOT NULL DEFAULT '{}' CHECK (jsonb_typeof(settings) = 'object'),
  last_check   jsonb,
  created_at   timestamptz NOT NULL DEFAULT now(),
  updated_at   timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (tenant_id, scheme)
);

CREATE TABLE IF NOT EXISTS einvoice.trng_documents (
  id             uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id      uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  scheme         text NOT NULL CHECK (scheme IN ('efatura', 'nrs')),
  environment    text NOT NULL CHECK (environment IN ('sandbox', 'production')),
  source_type    text NOT NULL DEFAULT 'invoice' CHECK (source_type IN ('invoice', 'credit_note')),
  invoice_id     uuid NOT NULL REFERENCES accounting.invoices(id) ON DELETE CASCADE,
  credit_note_id uuid REFERENCES accounting.credit_notes(id) ON DELETE CASCADE,
  source_key     uuid GENERATED ALWAYS AS (coalesce(credit_note_id, invoice_id)) STORED,
  number         text NOT NULL CHECK (length(number) <= 100),
  kind           text CHECK (length(kind) <= 40),       -- TR profile (TEMELFATURA, TICARIFATURA, EARSIVFATURA); NG type code (380, 381)
  type_code      text CHECK (length(type_code) <= 40),  -- TR invoice type (SATIS, IADE, ISTISNA)
  uuid           uuid,                                  -- TR ETTN
  irn            text CHECK (length(irn) <= 200),       -- NG invoice reference number
  status         text NOT NULL DEFAULT 'queued' CHECK (status IN ('queued', 'submitting', 'sent', 'accepted', 'rejected', 'failed', 'cancelled', 'demo')),
  qr             text CHECK (length(qr) <= 4000),
  official       jsonb NOT NULL DEFAULT '{}' CHECK (jsonb_typeof(official) = 'object'),
  payload        text CHECK (length(payload) <= 3000000),
  response       jsonb,
  errors         jsonb NOT NULL DEFAULT '[]',
  attempts       int NOT NULL DEFAULT 0,
  claimed_at     timestamptz,
  submitted_at   timestamptz,
  created_by     uuid REFERENCES auth.users(id) ON DELETE SET NULL,
  created_at     timestamptz NOT NULL DEFAULT now(),
  updated_at     timestamptz NOT NULL DEFAULT now(),
  UNIQUE (tenant_id, scheme, environment, source_type, source_key),
  CHECK ((source_type = 'credit_note') = (credit_note_id IS NOT NULL))
);
CREATE INDEX IF NOT EXISTS trng_documents_tenant_idx ON einvoice.trng_documents (tenant_id, created_at DESC);
CREATE INDEX IF NOT EXISTS trng_documents_invoice_idx ON einvoice.trng_documents (invoice_id);
CREATE UNIQUE INDEX IF NOT EXISTS trng_documents_number_idx ON einvoice.trng_documents (tenant_id, scheme, environment, number);

CREATE TABLE IF NOT EXISTS einvoice.trng_counters (
  tenant_id   uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  scheme      text NOT NULL CHECK (scheme IN ('efatura', 'nrs')),
  environment text NOT NULL CHECK (environment IN ('sandbox', 'production')),
  series      text NOT NULL CHECK (series ~ '^[A-Z0-9]{3}$'),
  year        int NOT NULL CHECK (year BETWEEN 2000 AND 2999),
  next_number bigint NOT NULL DEFAULT 1 CHECK (next_number BETWEEN 1 AND 1000000000),
  PRIMARY KEY (tenant_id, scheme, environment, series, year)
);

ALTER TABLE einvoice.trng_profiles ENABLE ROW LEVEL SECURITY;
ALTER TABLE einvoice.trng_documents ENABLE ROW LEVEL SECURITY;
ALTER TABLE einvoice.trng_counters ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON einvoice.trng_profiles, einvoice.trng_documents, einvoice.trng_counters FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION einvoice.trng_secret(p_scheme text, p_tenant uuid, p_env text, p_kind text)
RETURNS text LANGUAGE sql IMMUTABLE SET search_path = '' AS
$$ SELECT 'trng_' || p_scheme || '_' || p_tenant::text || '_' || p_env || '_' || p_kind $$;

-- The secret kinds each scheme uses; anything else is refused
CREATE OR REPLACE FUNCTION einvoice.trng_secret_kinds(p_scheme text)
RETURNS text[] LANGUAGE sql IMMUTABLE SET search_path = '' AS $$
  SELECT CASE p_scheme
    WHEN 'efatura' THEN ARRAY['username', 'password', 'api_key']
    WHEN 'nrs' THEN ARRAY['api_key', 'api_secret', 'crypto_public_key', 'crypto_certificate']
    ELSE ARRAY[]::text[] END
$$;

CREATE OR REPLACE FUNCTION einvoice.trng_require_manager(p_tenant uuid)
RETURNS void LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF NOT EXISTS (SELECT 1 FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = auth.uid()
                  AND role IN ('owner', 'admin', 'manager')) THEN
    RAISE EXCEPTION 'Only an owner, admin or manager can change e-invoicing settings' USING ERRCODE = '42501';
  END IF;
END $$;

-- What the screen shows: settings, which secrets are set (never their values), documents sent,
-- invoices and credit notes that can be sent
CREATE OR REPLACE FUNCTION einvoice.trng_overview(p_tenant uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_role text; v jsonb;
BEGIN
  PERFORM einvoice.require_viewer(p_tenant);
  SELECT role INTO v_role FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = auth.uid();
  SELECT jsonb_build_object(
    'role', v_role,
    'is_demo', coalesce(demo.is_demo_tenant(p_tenant), false),
    'base_currency', accounting.base_currency(p_tenant),
    'profiles', coalesce((SELECT jsonb_object_agg(s.code, jsonb_build_object(
        'scheme', s.code, 'country', s.country, 'name', s.name, 'authority', s.authority,
        'environment', coalesce(p.environment, 'sandbox'), 'status', coalesce(p.status, 'not_started'),
        'settings', coalesce(p.settings, '{}'), 'last_check', p.last_check,
        'secrets', (SELECT jsonb_object_agg(k, einvoice.has_secret(einvoice.trng_secret(s.code, p_tenant, coalesce(p.environment, 'sandbox'), k)))
                      FROM unnest(einvoice.trng_secret_kinds(s.code)) k)))
      FROM einvoice.schemes s LEFT JOIN einvoice.trng_profiles p ON p.tenant_id = p_tenant AND p.scheme = s.code
      WHERE s.code IN ('efatura', 'nrs')), '{}'),
    'documents', coalesce((SELECT jsonb_agg(x ORDER BY x->>'created_at' DESC) FROM (
      SELECT jsonb_build_object('id', d.id, 'scheme', d.scheme, 'environment', d.environment, 'source_type', d.source_type,
        'invoice_id', d.invoice_id, 'credit_note_id', d.credit_note_id, 'number', d.number, 'kind', d.kind, 'type_code', d.type_code,
        'uuid', d.uuid, 'irn', d.irn, 'status', d.status, 'qr', d.qr, 'official', d.official, 'errors', d.errors, 'attempts', d.attempts,
        'submitted_at', d.submitted_at, 'created_at', d.created_at, 'updated_at', d.updated_at,
        'invoice_number', i.invoice_number, 'customer', i.customer_name,
        'amount', CASE WHEN d.source_type = 'credit_note' THEN c.amount ELSE i.amount END, 'currency', i.currency) x
      FROM einvoice.trng_documents d JOIN accounting.invoices i ON i.id = d.invoice_id
      LEFT JOIN accounting.credit_notes c ON c.id = d.credit_note_id
      WHERE d.tenant_id = p_tenant ORDER BY d.created_at DESC LIMIT 100) q), '[]'),
    'invoices', coalesce((SELECT jsonb_agg(jsonb_build_object('id', i.id, 'number', i.invoice_number, 'customer', i.customer_name,
        'amount', i.amount, 'currency', i.currency, 'date', coalesce(i.invoice_date, i.created_at::date)) ORDER BY i.created_at DESC)
      FROM (SELECT * FROM accounting.invoices WHERE tenant_id = p_tenant AND coalesce(status, '') NOT IN ('draft', 'void', 'cancelled')
            ORDER BY created_at DESC LIMIT 100) i), '[]'),
    'credit_notes', coalesce((SELECT jsonb_agg(jsonb_build_object('id', c.id, 'number', c.credit_number, 'invoice_id', c.invoice_id,
        'invoice_number', i.invoice_number, 'customer', i.customer_name, 'amount', c.amount, 'currency', i.currency, 'date', c.credit_date) ORDER BY c.created_at DESC)
      FROM (SELECT * FROM accounting.credit_notes WHERE tenant_id = p_tenant AND voided_at IS NULL ORDER BY created_at DESC LIMIT 100) c
      JOIN accounting.invoices i ON i.id = c.invoice_id), '[]'))
  INTO v;
  RETURN v;
END $$;

-- Saves the non-secret settings. A change of environment or tax number needs a fresh connection test.
CREATE OR REPLACE FUNCTION einvoice.trng_save_profile(p_tenant uuid, p_scheme text, p_environment text, p_settings jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM einvoice.trng_require_manager(p_tenant);
  IF p_scheme NOT IN ('efatura', 'nrs') THEN RAISE EXCEPTION 'Unknown e-invoicing system' USING ERRCODE = 'P0001'; END IF;
  IF p_environment NOT IN ('sandbox', 'production') THEN RAISE EXCEPTION 'Choose sandbox or production' USING ERRCODE = 'P0001'; END IF;
  IF p_settings IS NULL OR jsonb_typeof(p_settings) <> 'object' OR length(p_settings::text) > 20000 THEN
    RAISE EXCEPTION 'Those settings aren''t valid' USING ERRCODE = 'P0001';
  END IF;
  IF p_scheme = 'efatura' THEN
    IF coalesce(p_settings->>'vkn', '') !~ '^(\d{10}|\d{11})?$' THEN RAISE EXCEPTION 'The tax number is 10 digits (VKN), or 11 for a sole trader (TCKN)' USING ERRCODE = 'P0001'; END IF;
    IF coalesce(p_settings->>'series_efatura', 'GTL') !~ '^[A-Z0-9]{3}$' OR coalesce(p_settings->>'series_earsiv', 'GTA') !~ '^[A-Z0-9]{3}$' THEN
      RAISE EXCEPTION 'Each invoice series is 3 capital letters or digits' USING ERRCODE = 'P0001';
    END IF;
    IF coalesce(p_settings->>'series_efatura', 'GTL') = coalesce(p_settings->>'series_earsiv', 'GTA') THEN
      RAISE EXCEPTION 'Use different series for e-Fatura and e-Arşiv' USING ERRCODE = 'P0001';
    END IF;
  ELSE
    IF coalesce(p_settings->>'tin', '') !~ '^[0-9A-Za-z-]{0,20}$' THEN RAISE EXCEPTION 'That TIN doesn''t look right' USING ERRCODE = 'P0001'; END IF;
    IF coalesce(p_settings->>'service_id', '') !~ '^([0-9A-Za-z]{8})?$' THEN RAISE EXCEPTION 'The service ID NRS gave you is 8 letters or digits' USING ERRCODE = 'P0001'; END IF;
  END IF;
  INSERT INTO einvoice.trng_profiles (tenant_id, scheme, environment, settings, status)
  VALUES (p_tenant, p_scheme, p_environment, p_settings, 'not_started')
  ON CONFLICT (tenant_id, scheme) DO UPDATE SET environment = EXCLUDED.environment, settings = EXCLUDED.settings,
    status = CASE WHEN einvoice.trng_profiles.environment <> EXCLUDED.environment
                    OR einvoice.trng_profiles.settings->>'vkn' IS DISTINCT FROM EXCLUDED.settings->>'vkn'
                    OR einvoice.trng_profiles.settings->>'tin' IS DISTINCT FROM EXCLUDED.settings->>'tin'
                    OR einvoice.trng_profiles.settings->>'integrator' IS DISTINCT FROM EXCLUDED.settings->>'integrator'
                    OR einvoice.trng_profiles.settings->>'business_id' IS DISTINCT FROM EXCLUDED.settings->>'business_id'
                  THEN 'not_started' ELSE einvoice.trng_profiles.status END,
    updated_at = now();
  RETURN jsonb_build_object('ok', true);
END $$;

-- ---------------------------------------------------------------- server-only (need the server key)

CREATE OR REPLACE FUNCTION einvoice.srv_trng_context(p_key text, p_tenant uuid, p_scheme text)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE p einvoice.trng_profiles; v_secrets jsonb;
BEGIN
  PERFORM einvoice.require_server(p_key, p_tenant);
  SELECT * INTO p FROM einvoice.trng_profiles WHERE tenant_id = p_tenant AND scheme = p_scheme;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Add your company''s % details first', CASE p_scheme WHEN 'efatura' THEN 'e-Fatura' ELSE 'NRS e-invoicing' END USING ERRCODE = 'P0001';
  END IF;
  SELECT jsonb_object_agg(k, einvoice.get_secret(einvoice.trng_secret(p_scheme, p_tenant, p.environment, k)))
    INTO v_secrets FROM unnest(einvoice.trng_secret_kinds(p_scheme)) k;
  RETURN jsonb_build_object('profile', to_jsonb(p), 'secrets', v_secrets,
    'is_demo', coalesce(demo.is_demo_tenant(p_tenant), false),
    'company', (SELECT name FROM public.tenants WHERE id = p_tenant));
END $$;

-- Writes secrets (an empty value clears one). Managers only, through the server route.
CREATE OR REPLACE FUNCTION einvoice.srv_trng_secrets(p_key text, p_tenant uuid, p_scheme text, p_data jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE p einvoice.trng_profiles; k text;
BEGIN
  PERFORM einvoice.require_server(p_key, p_tenant);
  IF auth.uid() IS NOT NULL THEN PERFORM einvoice.trng_require_manager(p_tenant); END IF;
  SELECT * INTO p FROM einvoice.trng_profiles WHERE tenant_id = p_tenant AND scheme = p_scheme;
  IF NOT FOUND THEN RAISE EXCEPTION 'Save the company details first' USING ERRCODE = 'P0001'; END IF;
  IF p_data IS NULL OR jsonb_typeof(p_data) <> 'object' THEN RAISE EXCEPTION 'Nothing to save' USING ERRCODE = 'P0001'; END IF;
  FOR k IN SELECT jsonb_object_keys(p_data) LOOP
    IF NOT k = ANY (einvoice.trng_secret_kinds(p_scheme)) THEN RAISE EXCEPTION 'Unknown secret %', k USING ERRCODE = 'P0001'; END IF;
    IF length(coalesce(p_data->>k, '')) > 20000 THEN RAISE EXCEPTION 'That value is too long' USING ERRCODE = 'P0001'; END IF;
    PERFORM einvoice.put_secret(einvoice.trng_secret(p_scheme, p_tenant, p.environment, k), nullif(p_data->>k, ''));
  END LOOP;
  UPDATE einvoice.trng_profiles SET status = 'not_started', updated_at = now() WHERE tenant_id = p_tenant AND scheme = p_scheme AND status = 'active';
  RETURN jsonb_build_object('ok', true);
END $$;

-- Records a connection test (and marks the profile active when it passed)
CREATE OR REPLACE FUNCTION einvoice.srv_trng_setup(p_key text, p_tenant uuid, p_scheme text, p_data jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM einvoice.require_server(p_key, p_tenant);
  UPDATE einvoice.trng_profiles SET
    status = CASE WHEN p_data->>'status' IN ('not_started', 'ready', 'active') THEN p_data->>'status' ELSE status END,
    settings = CASE WHEN jsonb_typeof(p_data->'settings') = 'object' THEN settings || (p_data->'settings') ELSE settings END,
    last_check = coalesce(p_data->'check', last_check),
    updated_at = now()
  WHERE tenant_id = p_tenant AND scheme = p_scheme;
  IF p_data ? 'check' THEN
    INSERT INTO einvoice.events (tenant_id, step, ok, message, detail, created_by)
    VALUES (p_tenant, p_scheme || ':' || coalesce(p_data->'check'->>'step', 'check'), coalesce((p_data->'check'->>'ok')::boolean, false),
            left(coalesce(p_data->'check'->>'message', ''), 1000), p_data->'check'->'detail', auth.uid());
  END IF;
  RETURN jsonb_build_object('ok', true);
END $$;

-- The invoice (or a credit note against it) in the neutral shape from einvoice.gateway_canonical, plus the
-- customer's tax number, address and contact, the exchange rate and, for a credit note, the original invoice's
-- official number, ETTN or IRN and date
CREATE OR REPLACE FUNCTION einvoice.srv_trng_source(p_key text, p_tenant uuid, p_scheme text, p_invoice uuid, p_credit_note uuid)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v jsonb; inv accounting.invoices; cn accounting.credit_notes; cu accounting.customers; orig einvoice.trng_documents;
BEGIN
  PERFORM einvoice.require_server(p_key, p_tenant);
  SELECT * INTO inv FROM accounting.invoices WHERE id = p_invoice AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Not found' USING ERRCODE = 'P0001'; END IF;
  v := einvoice.gateway_canonical(p_tenant, p_invoice);
  SELECT * INTO cu FROM accounting.customers WHERE id = inv.customer_id;
  v := v || jsonb_build_object('created_at', inv.created_at, 'exchange_rate', inv.exchange_rate, 'status', inv.status,
    'customer_tax_number', cu.tax_number, 'customer_phone', cu.phone, 'customer_address', cu.address, 'customer_email', coalesce(cu.email, inv.customer_email));
  IF p_credit_note IS NOT NULL THEN
    SELECT * INTO cn FROM accounting.credit_notes WHERE id = p_credit_note AND tenant_id = p_tenant AND invoice_id = p_invoice;
    IF NOT FOUND THEN RAISE EXCEPTION 'That credit note isn''t against this invoice' USING ERRCODE = 'P0001'; END IF;
    IF cn.voided_at IS NOT NULL THEN RAISE EXCEPTION 'That credit note was voided' USING ERRCODE = 'P0001'; END IF;
    SELECT * INTO orig FROM einvoice.trng_documents WHERE tenant_id = p_tenant AND scheme = p_scheme AND invoice_id = p_invoice
       AND source_type = 'invoice' AND status IN ('sent', 'accepted', 'demo') ORDER BY created_at DESC LIMIT 1;
    v := v || jsonb_build_object('credit_note', jsonb_build_object('id', cn.id, 'number', cn.credit_number, 'date', cn.credit_date,
      'amount', cn.amount, 'tax', coalesce(cn.tax_amount, 0), 'reason', cn.reason),
      'original', CASE WHEN orig.id IS NULL THEN NULL ELSE jsonb_build_object('number', orig.number, 'uuid', orig.uuid, 'irn', orig.irn,
        'kind', orig.kind, 'issue_date', coalesce(orig.official->>'issue_date', inv.invoice_date::text)) END);
  END IF;
  RETURN v;
END $$;

-- Takes the document row for an invoice or credit note (creating it) so two clicks can't send it twice.
-- Turkey: the GİB number comes from the series' counter for that year, once, and is kept for every retry.
CREATE OR REPLACE FUNCTION einvoice.srv_trng_claim(p_key text, p_tenant uuid, p_scheme text, p_invoice uuid, p_credit_note uuid,
  p_series text, p_year int, p_number text, p_kind text, p_type text)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE p einvoice.trng_profiles; d einvoice.trng_documents; v_seq bigint; v_number text; v_src text := CASE WHEN p_credit_note IS NULL THEN 'invoice' ELSE 'credit_note' END;
BEGIN
  PERFORM einvoice.require_server(p_key, p_tenant);
  SELECT * INTO p FROM einvoice.trng_profiles WHERE tenant_id = p_tenant AND scheme = p_scheme FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Set up e-invoicing first' USING ERRCODE = 'P0001'; END IF;
  SELECT * INTO d FROM einvoice.trng_documents WHERE tenant_id = p_tenant AND scheme = p_scheme AND environment = p.environment
     AND source_type = v_src AND source_key = coalesce(p_credit_note, p_invoice) FOR UPDATE;
  IF FOUND THEN
    IF d.status IN ('sent', 'accepted', 'demo') THEN RAISE EXCEPTION 'This one has already gone through' USING ERRCODE = 'P0001'; END IF;
    IF d.status = 'submitting' AND d.claimed_at > now() - interval '2 minutes' THEN RAISE EXCEPTION 'This one is being sent right now' USING ERRCODE = 'P0001'; END IF;
    UPDATE einvoice.trng_documents SET status = 'submitting', claimed_at = now(), attempts = attempts + 1, updated_at = now(),
      kind = coalesce(p_kind, kind), type_code = coalesce(p_type, type_code)
     WHERE id = d.id RETURNING * INTO d;
    RETURN to_jsonb(d);
  END IF;
  IF p_series IS NOT NULL THEN
    IF p_series !~ '^[A-Z0-9]{3}$' OR p_year IS NULL THEN RAISE EXCEPTION 'Invoice series isn''t valid' USING ERRCODE = 'P0001'; END IF;
    INSERT INTO einvoice.trng_counters (tenant_id, scheme, environment, series, year) VALUES (p_tenant, p_scheme, p.environment, p_series, p_year)
    ON CONFLICT DO NOTHING;
    UPDATE einvoice.trng_counters SET next_number = next_number + 1
     WHERE tenant_id = p_tenant AND scheme = p_scheme AND environment = p.environment AND series = p_series AND year = p_year
     RETURNING next_number - 1 INTO v_seq;
    v_number := p_series || p_year::text || lpad(v_seq::text, 9, '0');
  ELSE
    v_number := left(coalesce(nullif(btrim(p_number), ''), 'INV-' || left(p_invoice::text, 8)), 100);
  END IF;
  INSERT INTO einvoice.trng_documents (tenant_id, scheme, environment, source_type, invoice_id, credit_note_id, number, kind, type_code,
    uuid, status, claimed_at, attempts, created_by)
  VALUES (p_tenant, p_scheme, p.environment, v_src, p_invoice, p_credit_note, v_number, p_kind, p_type,
    CASE WHEN p_scheme = 'efatura' THEN gen_random_uuid() END, 'submitting', now(), 1, auth.uid())
  RETURNING * INTO d;
  RETURN to_jsonb(d);
END $$;

-- Stores the outcome of one step (built, sent, accepted, rejected, failed)
CREATE OR REPLACE FUNCTION einvoice.srv_trng_result(p_key text, p_tenant uuid, p_id uuid, p_data jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE d einvoice.trng_documents;
BEGIN
  PERFORM einvoice.require_server(p_key, p_tenant);
  IF p_data->>'status' IS NOT NULL AND p_data->>'status' NOT IN ('queued', 'submitting', 'sent', 'accepted', 'rejected', 'failed', 'cancelled', 'demo') THEN
    RAISE EXCEPTION 'Unknown status' USING ERRCODE = 'P0001';
  END IF;
  UPDATE einvoice.trng_documents SET
    status       = coalesce(p_data->>'status', status),
    payload      = CASE WHEN p_data ? 'payload' THEN p_data->>'payload' ELSE payload END,
    irn          = coalesce(p_data->>'irn', irn),
    qr           = coalesce(p_data->>'qr', qr),
    official     = CASE WHEN jsonb_typeof(p_data->'official') = 'object' THEN official || (p_data->'official') ELSE official END,
    response     = CASE WHEN p_data ? 'response' THEN p_data->'response' ELSE response END,
    errors       = CASE WHEN p_data ? 'errors' THEN coalesce(p_data->'errors', '[]') ELSE errors END,
    submitted_at = CASE WHEN p_data->>'status' IN ('sent', 'accepted') AND submitted_at IS NULL THEN now() ELSE submitted_at END,
    claimed_at   = NULL,
    updated_at   = now()
  WHERE id = p_id AND tenant_id = p_tenant RETURNING * INTO d;
  IF NOT FOUND THEN RAISE EXCEPTION 'Not found' USING ERRCODE = 'P0001'; END IF;
  RETURN jsonb_build_object('id', d.id, 'status', d.status);
END $$;

CREATE OR REPLACE FUNCTION einvoice.srv_trng_get(p_key text, p_tenant uuid, p_id uuid)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE d einvoice.trng_documents;
BEGIN
  PERFORM einvoice.require_server(p_key, p_tenant);
  SELECT * INTO d FROM einvoice.trng_documents WHERE id = p_id AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Not found' USING ERRCODE = 'P0001'; END IF;
  RETURN to_jsonb(d);
END $$;

REVOKE ALL ON FUNCTION einvoice.trng_secret(text, uuid, text, text), einvoice.trng_secret_kinds(text), einvoice.trng_require_manager(uuid) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION einvoice.trng_overview(uuid), einvoice.trng_save_profile(uuid, text, text, jsonb),
  einvoice.srv_trng_context(text, uuid, text), einvoice.srv_trng_secrets(text, uuid, text, jsonb), einvoice.srv_trng_setup(text, uuid, text, jsonb),
  einvoice.srv_trng_source(text, uuid, text, uuid, uuid), einvoice.srv_trng_claim(text, uuid, text, uuid, uuid, text, int, text, text, text),
  einvoice.srv_trng_result(text, uuid, uuid, jsonb), einvoice.srv_trng_get(text, uuid, uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION einvoice.trng_overview(uuid), einvoice.trng_save_profile(uuid, text, text, jsonb),
  einvoice.srv_trng_context(text, uuid, text), einvoice.srv_trng_secrets(text, uuid, text, jsonb), einvoice.srv_trng_setup(text, uuid, text, jsonb),
  einvoice.srv_trng_source(text, uuid, text, uuid, uuid), einvoice.srv_trng_claim(text, uuid, text, uuid, uuid, text, int, text, text, text),
  einvoice.srv_trng_result(text, uuid, uuid, jsonb), einvoice.srv_trng_get(text, uuid, uuid) TO authenticated;
