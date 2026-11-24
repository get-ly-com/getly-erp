-- 1000: Direct government e-invoicing for Egypt (ETA e-invoice) and Kenya (KRA eTIMS OSCU)
--
-- No third-party provider: the Get-ly server talks to the tax authority itself, the same way the
-- ZATCA integration does. The ZATCA tables (einvoice.documents, profiles) are built around the
-- Saudi hash chain (ICV, previous hash, UBL kinds 388/381/383), so Egypt and Kenya get their own two
-- small tables here:
--   einvoice.direct_profiles     one row per company and scheme: environment, non-secret settings
--                                (tax number, branch, address, device), status and the last test
--   einvoice.direct_submissions  one row per invoice sent: payload, the authority's ids (ETA uuid
--                                and long id, eTIMS receipt number and signature), QR link, errors
--   einvoice.direct_item_codes   the item code each stock item is registered under with the authority
--                                (ETA GS1/EGS code, eTIMS item code and classification)
-- Secrets (ETA client secret, eTIMS communication key, signer token, PEM private key) live in Vault
-- under 'direct_<scheme>_<tenant>_<environment>_<kind>' and are only returned by the srv_direct_*
-- functions, which need the server key (einvoice.require_server). The browser only ever sees whether
-- each secret is set.

INSERT INTO einvoice.schemes (code, country, country_name, name, authority, status, adapter, note, sort) VALUES
  ('eta', 'EG', 'Egypt', 'ETA e-invoicing', 'Egyptian Tax Authority', 'live', 'eta',
   'Every B2B and B2G invoice is submitted to the ETA, signed with the company''s e-signature certificate, and gets an ETA id and QR link.', 8),
  ('etims', 'KE', 'Kenya', 'KRA eTIMS', 'Kenya Revenue Authority', 'live', 'etims',
   'Every sale is sent to eTIMS and comes back with a KRA receipt number, signature and QR. Costs without an eTIMS invoice can''t be claimed against tax.', 9)
ON CONFLICT (code) DO UPDATE SET country = EXCLUDED.country, country_name = EXCLUDED.country_name, name = EXCLUDED.name,
  authority = EXCLUDED.authority, status = EXCLUDED.status, adapter = EXCLUDED.adapter, note = EXCLUDED.note;

CREATE TABLE IF NOT EXISTS einvoice.direct_profiles (
  tenant_id    uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  scheme       text NOT NULL CHECK (scheme IN ('eta', 'etims')),
  environment  text NOT NULL DEFAULT 'sandbox' CHECK (environment IN ('sandbox', 'production')),
  status       text NOT NULL DEFAULT 'not_started' CHECK (status IN ('not_started', 'ready', 'active')),
  settings     jsonb NOT NULL DEFAULT '{}' CHECK (jsonb_typeof(settings) = 'object'),
  device       jsonb NOT NULL DEFAULT '{}' CHECK (jsonb_typeof(device) = 'object'),
  next_number  bigint NOT NULL DEFAULT 1,
  last_check   jsonb,
  created_at   timestamptz NOT NULL DEFAULT now(),
  updated_at   timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (tenant_id, scheme)
);

CREATE TABLE IF NOT EXISTS einvoice.direct_submissions (
  id            uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id     uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  scheme        text NOT NULL CHECK (scheme IN ('eta', 'etims')),
  environment   text NOT NULL CHECK (environment IN ('sandbox', 'production')),
  invoice_id    uuid NOT NULL REFERENCES accounting.invoices(id) ON DELETE CASCADE,
  number        text NOT NULL,
  seq_no        bigint,
  status        text NOT NULL DEFAULT 'queued' CHECK (status IN ('queued', 'awaiting_signature', 'submitting', 'submitted', 'valid', 'invalid', 'rejected', 'failed', 'cancelled', 'demo')),
  official_id   text CHECK (length(official_id) <= 200),
  long_id       text CHECK (length(long_id) <= 200),
  submission_id text CHECK (length(submission_id) <= 200),
  qr            text CHECK (length(qr) <= 2000),
  receipt       jsonb,
  payload       jsonb,
  to_sign       text CHECK (length(to_sign) <= 2000000),
  response      jsonb,
  errors        jsonb NOT NULL DEFAULT '[]',
  attempts      int NOT NULL DEFAULT 0,
  claimed_at    timestamptz,
  submitted_at  timestamptz,
  created_by    uuid REFERENCES auth.users(id) ON DELETE SET NULL,
  created_at    timestamptz NOT NULL DEFAULT now(),
  updated_at    timestamptz NOT NULL DEFAULT now(),
  UNIQUE (tenant_id, scheme, environment, invoice_id)
);
CREATE INDEX IF NOT EXISTS direct_submissions_tenant_idx ON einvoice.direct_submissions (tenant_id, created_at DESC);
CREATE UNIQUE INDEX IF NOT EXISTS direct_submissions_seq_idx ON einvoice.direct_submissions (tenant_id, scheme, environment, seq_no) WHERE seq_no IS NOT NULL;

CREATE TABLE IF NOT EXISTS einvoice.direct_item_codes (
  tenant_id   uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  scheme      text NOT NULL CHECK (scheme IN ('eta', 'etims')),
  item_key    text NOT NULL CHECK (length(item_key) BETWEEN 1 AND 100),   -- inventory item id, or '*' for the default
  label       text CHECK (length(label) <= 200),
  codes       jsonb NOT NULL DEFAULT '{}' CHECK (jsonb_typeof(codes) = 'object'),
  updated_at  timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (tenant_id, scheme, item_key)
);

ALTER TABLE einvoice.direct_profiles ENABLE ROW LEVEL SECURITY;
ALTER TABLE einvoice.direct_submissions ENABLE ROW LEVEL SECURITY;
ALTER TABLE einvoice.direct_item_codes ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON einvoice.direct_profiles, einvoice.direct_submissions, einvoice.direct_item_codes FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION einvoice.direct_secret(p_scheme text, p_tenant uuid, p_env text, p_kind text)
RETURNS text LANGUAGE sql IMMUTABLE SET search_path = '' AS
$$ SELECT 'direct_' || p_scheme || '_' || p_tenant::text || '_' || p_env || '_' || p_kind $$;

CREATE OR REPLACE FUNCTION einvoice.direct_require_manager(p_tenant uuid)
RETURNS void LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF NOT EXISTS (SELECT 1 FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = auth.uid()
                  AND role IN ('owner', 'admin', 'manager')) THEN
    RAISE EXCEPTION 'Only an owner, admin or manager can change e-invoicing settings' USING ERRCODE = '42501';
  END IF;
END $$;

-- The secret kinds each scheme uses; anything else is refused
CREATE OR REPLACE FUNCTION einvoice.direct_secret_kinds(p_scheme text)
RETURNS text[] LANGUAGE sql IMMUTABLE SET search_path = '' AS $$
  SELECT CASE p_scheme
    WHEN 'eta' THEN ARRAY['client_id', 'client_secret', 'signer_token', 'signing_key', 'pos_key']
    WHEN 'etims' THEN ARRAY['cmc_key', 'api_key', 'api_secret']
    ELSE ARRAY[]::text[] END
$$;

-- What the Accounting screen shows: settings, which secrets are set (never their values), recent
-- submissions and invoices that can be sent
CREATE OR REPLACE FUNCTION einvoice.direct_overview(p_tenant uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_role text; v jsonb;
BEGIN
  PERFORM einvoice.require_viewer(p_tenant);
  SELECT role INTO v_role FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = auth.uid();
  SELECT jsonb_build_object(
    'role', v_role,
    'is_demo', coalesce(demo.is_demo_tenant(p_tenant), false),
    'profiles', coalesce((SELECT jsonb_object_agg(s.code, jsonb_build_object(
        'scheme', s.code, 'country', s.country, 'name', s.name, 'authority', s.authority,
        'environment', coalesce(p.environment, 'sandbox'), 'status', coalesce(p.status, 'not_started'),
        'settings', coalesce(p.settings, '{}'), 'device', coalesce(p.device, '{}') - 'cmc_key',
        'last_check', p.last_check, 'next_number', coalesce(p.next_number, 1),
        'secrets', (SELECT jsonb_object_agg(k, einvoice.has_secret(einvoice.direct_secret(s.code, p_tenant, coalesce(p.environment, 'sandbox'), k)))
                      FROM unnest(einvoice.direct_secret_kinds(s.code)) k)))
      FROM einvoice.schemes s LEFT JOIN einvoice.direct_profiles p ON p.tenant_id = p_tenant AND p.scheme = s.code
      WHERE s.code IN ('eta', 'etims')), '{}'),
    'item_codes', coalesce((SELECT jsonb_agg(jsonb_build_object('scheme', c.scheme, 'item_key', c.item_key, 'label', c.label, 'codes', c.codes) ORDER BY c.scheme, c.item_key)
      FROM einvoice.direct_item_codes c WHERE c.tenant_id = p_tenant), '[]'),
    'submissions', coalesce((SELECT jsonb_agg(x ORDER BY x->>'created_at' DESC) FROM (
      SELECT jsonb_build_object('id', d.id, 'scheme', d.scheme, 'environment', d.environment, 'invoice_id', d.invoice_id, 'number', d.number,
        'seq_no', d.seq_no, 'status', d.status, 'official_id', d.official_id, 'long_id', d.long_id, 'qr', d.qr, 'receipt', d.receipt,
        'errors', d.errors, 'attempts', d.attempts, 'submitted_at', d.submitted_at, 'created_at', d.created_at, 'updated_at', d.updated_at,
        'customer', i.customer_name, 'amount', i.amount, 'currency', i.currency) x
      FROM einvoice.direct_submissions d JOIN accounting.invoices i ON i.id = d.invoice_id
      WHERE d.tenant_id = p_tenant ORDER BY d.created_at DESC LIMIT 100) q), '[]'),
    'invoices', coalesce((SELECT jsonb_agg(jsonb_build_object('id', i.id, 'number', i.invoice_number, 'customer', i.customer_name,
        'amount', i.amount, 'currency', i.currency, 'date', coalesce(i.invoice_date, i.created_at::date)) ORDER BY i.created_at DESC)
      FROM (SELECT * FROM accounting.invoices WHERE tenant_id = p_tenant AND coalesce(status, '') NOT IN ('draft', 'void', 'cancelled')
            ORDER BY created_at DESC LIMIT 100) i), '[]'))
  INTO v;
  RETURN v;
END $$;

-- Saves the non-secret settings (tax number, branch, address, device serial, default codes)
CREATE OR REPLACE FUNCTION einvoice.direct_save_profile(p_tenant uuid, p_scheme text, p_environment text, p_settings jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM einvoice.direct_require_manager(p_tenant);
  IF p_scheme NOT IN ('eta', 'etims') THEN RAISE EXCEPTION 'Unknown e-invoicing system'; END IF;
  IF p_environment NOT IN ('sandbox', 'production') THEN RAISE EXCEPTION 'Choose sandbox or production'; END IF;
  IF p_settings IS NULL OR jsonb_typeof(p_settings) <> 'object' OR length(p_settings::text) > 20000 THEN RAISE EXCEPTION 'Those settings aren''t valid'; END IF;
  INSERT INTO einvoice.direct_profiles (tenant_id, scheme, environment, settings, status)
  VALUES (p_tenant, p_scheme, p_environment, p_settings, 'not_started')
  ON CONFLICT (tenant_id, scheme) DO UPDATE SET environment = EXCLUDED.environment, settings = EXCLUDED.settings,
    -- a new environment, KRA PIN, branch or device needs a fresh check / initialisation
    status = CASE WHEN einvoice.direct_profiles.environment <> EXCLUDED.environment
                    OR einvoice.direct_profiles.settings->>'tin' IS DISTINCT FROM EXCLUDED.settings->>'tin'
                    OR einvoice.direct_profiles.settings->>'bhf_id' IS DISTINCT FROM EXCLUDED.settings->>'bhf_id'
                    OR einvoice.direct_profiles.settings->>'device_serial' IS DISTINCT FROM EXCLUDED.settings->>'device_serial'
                    OR einvoice.direct_profiles.settings->>'rin' IS DISTINCT FROM EXCLUDED.settings->>'rin'
                  THEN 'not_started' ELSE einvoice.direct_profiles.status END,
    device = CASE WHEN einvoice.direct_profiles.environment <> EXCLUDED.environment
                    OR einvoice.direct_profiles.settings->>'tin' IS DISTINCT FROM EXCLUDED.settings->>'tin'
                    OR einvoice.direct_profiles.settings->>'bhf_id' IS DISTINCT FROM EXCLUDED.settings->>'bhf_id'
                    OR einvoice.direct_profiles.settings->>'device_serial' IS DISTINCT FROM EXCLUDED.settings->>'device_serial'
                  THEN '{}' ELSE einvoice.direct_profiles.device END,
    updated_at = now();
  RETURN jsonb_build_object('ok', true);
END $$;

CREATE OR REPLACE FUNCTION einvoice.direct_save_item_code(p_tenant uuid, p_scheme text, p_item_key text, p_label text, p_codes jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM einvoice.direct_require_manager(p_tenant);
  IF p_scheme NOT IN ('eta', 'etims') THEN RAISE EXCEPTION 'Unknown e-invoicing system'; END IF;
  IF coalesce(btrim(p_item_key), '') = '' THEN RAISE EXCEPTION 'Choose an item, or * for the default'; END IF;
  IF p_codes IS NULL THEN
    DELETE FROM einvoice.direct_item_codes WHERE tenant_id = p_tenant AND scheme = p_scheme AND item_key = btrim(p_item_key);
    RETURN jsonb_build_object('ok', true);
  END IF;
  IF jsonb_typeof(p_codes) <> 'object' OR length(p_codes::text) > 4000 THEN RAISE EXCEPTION 'Those codes aren''t valid'; END IF;
  INSERT INTO einvoice.direct_item_codes (tenant_id, scheme, item_key, label, codes)
  VALUES (p_tenant, p_scheme, btrim(p_item_key), left(p_label, 200), p_codes)
  ON CONFLICT (tenant_id, scheme, item_key) DO UPDATE SET label = EXCLUDED.label, codes = EXCLUDED.codes, updated_at = now();
  RETURN jsonb_build_object('ok', true);
END $$;

-- ---------------------------------------------------------------- server-only (need the server key)

-- Everything the server needs for one scheme, secrets included
CREATE OR REPLACE FUNCTION einvoice.srv_direct_context(p_key text, p_tenant uuid, p_scheme text)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE p einvoice.direct_profiles; v_secrets jsonb;
BEGIN
  PERFORM einvoice.require_server(p_key, p_tenant);
  SELECT * INTO p FROM einvoice.direct_profiles WHERE tenant_id = p_tenant AND scheme = p_scheme;
  IF NOT FOUND THEN RAISE EXCEPTION 'Add your company''s % details first', CASE p_scheme WHEN 'eta' THEN 'ETA' ELSE 'eTIMS' END USING ERRCODE = 'P0001'; END IF;
  SELECT jsonb_object_agg(k, einvoice.get_secret(einvoice.direct_secret(p_scheme, p_tenant, p.environment, k)))
    INTO v_secrets FROM unnest(einvoice.direct_secret_kinds(p_scheme)) k;
  RETURN jsonb_build_object('profile', to_jsonb(p), 'secrets', v_secrets,
    'is_demo', coalesce(demo.is_demo_tenant(p_tenant), false),
    'company', (SELECT name FROM public.tenants WHERE id = p_tenant));
END $$;

-- Writes secrets (null clears one). Only managers, through the server route.
CREATE OR REPLACE FUNCTION einvoice.srv_direct_secrets(p_key text, p_tenant uuid, p_scheme text, p_data jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE p einvoice.direct_profiles; k text;
BEGIN
  PERFORM einvoice.require_server(p_key, p_tenant);
  IF auth.uid() IS NOT NULL THEN PERFORM einvoice.direct_require_manager(p_tenant); END IF;
  SELECT * INTO p FROM einvoice.direct_profiles WHERE tenant_id = p_tenant AND scheme = p_scheme;
  IF NOT FOUND THEN RAISE EXCEPTION 'Save the company details first' USING ERRCODE = 'P0001'; END IF;
  FOR k IN SELECT jsonb_object_keys(p_data) LOOP
    IF NOT k = ANY (einvoice.direct_secret_kinds(p_scheme)) THEN RAISE EXCEPTION 'Unknown secret %', k USING ERRCODE = 'P0001'; END IF;
    IF length(coalesce(p_data->>k, '')) > 20000 THEN RAISE EXCEPTION 'That value is too long' USING ERRCODE = 'P0001'; END IF;
    PERFORM einvoice.put_secret(einvoice.direct_secret(p_scheme, p_tenant, p.environment, k), nullif(p_data->>k, ''));
  END LOOP;
  RETURN jsonb_build_object('ok', true);
END $$;

-- Records a setup step: connection test, eTIMS device initialisation (device info, status)
CREATE OR REPLACE FUNCTION einvoice.srv_direct_setup(p_key text, p_tenant uuid, p_scheme text, p_data jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM einvoice.require_server(p_key, p_tenant);
  UPDATE einvoice.direct_profiles SET
    status = coalesce(p_data->>'status', status),
    device = CASE WHEN p_data ? 'device' THEN coalesce(p_data->'device', '{}') ELSE device END,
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

-- The invoice in a neutral shape (einvoice.gateway_canonical) plus the item codes for each line and
-- the customer's tax number
CREATE OR REPLACE FUNCTION einvoice.srv_direct_source(p_key text, p_tenant uuid, p_scheme text, p_invoice uuid)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v jsonb; inv accounting.invoices; v_codes jsonb;
BEGIN
  PERFORM einvoice.require_server(p_key, p_tenant);
  SELECT * INTO inv FROM accounting.invoices WHERE id = p_invoice AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Not found' USING ERRCODE = 'P0001'; END IF;
  v := einvoice.gateway_canonical(p_tenant, p_invoice);
  -- codes by line position: the line's inventory item, else the company default ('*')
  SELECT coalesce(jsonb_agg(coalesce(c.codes || jsonb_build_object('item_key', c.item_key), d.codes || jsonb_build_object('item_key', '*'),
                                     '{}'::jsonb) || jsonb_build_object('item_id', l->>'item_id') ORDER BY ord), '[]')
    INTO v_codes
  FROM jsonb_array_elements(CASE WHEN jsonb_typeof(inv.line_items) = 'array' THEN inv.line_items ELSE '[]' END) WITH ORDINALITY x(l, ord)
  LEFT JOIN einvoice.direct_item_codes c ON c.tenant_id = p_tenant AND c.scheme = p_scheme AND c.item_key = l->>'item_id'
  LEFT JOIN einvoice.direct_item_codes d ON d.tenant_id = p_tenant AND d.scheme = p_scheme AND d.item_key = '*';
  IF jsonb_array_length(v_codes) = 0 THEN
    SELECT coalesce(d.codes || jsonb_build_object('item_key', '*'), '{}') INTO v_codes
      FROM (SELECT 1) one LEFT JOIN einvoice.direct_item_codes d ON d.tenant_id = p_tenant AND d.scheme = p_scheme AND d.item_key = '*';
    v_codes := jsonb_build_array(v_codes);
  END IF;
  RETURN v || jsonb_build_object('line_codes', v_codes, 'created_at', inv.created_at,
    'customer_tax_number', (SELECT c.tax_number FROM accounting.customers c WHERE c.id = inv.customer_id),
    'customer_phone', (SELECT c.phone FROM accounting.customers c WHERE c.id = inv.customer_id),
    'customer_address', (SELECT c.address FROM accounting.customers c WHERE c.id = inv.customer_id),
    'exchange_rate', inv.exchange_rate);
END $$;

-- Takes the submission row for an invoice (creating it), so two clicks can't send it twice. eTIMS
-- needs a gap-free invoice number per branch: it is taken once and kept for every retry.
CREATE OR REPLACE FUNCTION einvoice.srv_direct_claim(p_key text, p_tenant uuid, p_scheme text, p_invoice uuid, p_number text, p_seq boolean)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE p einvoice.direct_profiles; d einvoice.direct_submissions; v_seq bigint;
BEGIN
  PERFORM einvoice.require_server(p_key, p_tenant);
  SELECT * INTO p FROM einvoice.direct_profiles WHERE tenant_id = p_tenant AND scheme = p_scheme FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Set up e-invoicing first' USING ERRCODE = 'P0001'; END IF;
  SELECT * INTO d FROM einvoice.direct_submissions WHERE tenant_id = p_tenant AND scheme = p_scheme AND environment = p.environment AND invoice_id = p_invoice FOR UPDATE;
  IF FOUND THEN
    IF d.status IN ('valid', 'submitted', 'demo') THEN RAISE EXCEPTION 'This invoice has already gone through' USING ERRCODE = 'P0001'; END IF;
    IF d.status = 'submitting' AND d.claimed_at > now() - interval '2 minutes' THEN RAISE EXCEPTION 'This one is being sent right now' USING ERRCODE = 'P0001'; END IF;
    UPDATE einvoice.direct_submissions SET status = 'submitting', claimed_at = now(), attempts = attempts + 1, updated_at = now()
     WHERE id = d.id RETURNING * INTO d;
  ELSE
    IF p_seq THEN
      v_seq := p.next_number;
      UPDATE einvoice.direct_profiles SET next_number = next_number + 1, updated_at = now() WHERE tenant_id = p_tenant AND scheme = p_scheme;
    END IF;
    INSERT INTO einvoice.direct_submissions (tenant_id, scheme, environment, invoice_id, number, seq_no, status, claimed_at, attempts, created_by)
    VALUES (p_tenant, p_scheme, p.environment, p_invoice, left(coalesce(p_number, ''), 100), v_seq, 'submitting', now(), 1, auth.uid())
    RETURNING * INTO d;
  END IF;
  RETURN to_jsonb(d);
END $$;

-- Stores the outcome of one step (built, waiting for a signature, sent, accepted, rejected)
CREATE OR REPLACE FUNCTION einvoice.srv_direct_result(p_key text, p_tenant uuid, p_id uuid, p_data jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE d einvoice.direct_submissions;
BEGIN
  PERFORM einvoice.require_server(p_key, p_tenant);
  UPDATE einvoice.direct_submissions SET
    status        = coalesce(p_data->>'status', status),
    payload       = CASE WHEN p_data ? 'payload' THEN p_data->'payload' ELSE payload END,
    to_sign       = CASE WHEN p_data ? 'to_sign' THEN p_data->>'to_sign' ELSE to_sign END,
    official_id   = coalesce(p_data->>'official_id', official_id),
    long_id       = coalesce(p_data->>'long_id', long_id),
    submission_id = coalesce(p_data->>'submission_id', submission_id),
    qr            = coalesce(p_data->>'qr', qr),
    receipt       = coalesce(p_data->'receipt', receipt),
    response      = CASE WHEN p_data ? 'response' THEN p_data->'response' ELSE response END,
    errors        = CASE WHEN p_data ? 'errors' THEN coalesce(p_data->'errors', '[]') ELSE errors END,
    submitted_at  = CASE WHEN p_data->>'status' IN ('submitted', 'valid') AND submitted_at IS NULL THEN now() ELSE submitted_at END,
    claimed_at    = NULL,
    updated_at    = now()
  WHERE id = p_id AND tenant_id = p_tenant RETURNING * INTO d;
  IF NOT FOUND THEN RAISE EXCEPTION 'Not found' USING ERRCODE = 'P0001'; END IF;
  RETURN jsonb_build_object('id', d.id, 'status', d.status);
END $$;

CREATE OR REPLACE FUNCTION einvoice.srv_direct_get(p_key text, p_tenant uuid, p_id uuid)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE d einvoice.direct_submissions;
BEGIN
  PERFORM einvoice.require_server(p_key, p_tenant);
  SELECT * INTO d FROM einvoice.direct_submissions WHERE id = p_id AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Not found' USING ERRCODE = 'P0001'; END IF;
  RETURN to_jsonb(d);
END $$;

-- The printed invoice shows the authority's QR: ZATCA first (unchanged), else ETA / eTIMS
CREATE OR REPLACE FUNCTION accounting.document_einvoice(p_tenant uuid, p_invoice uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE r jsonb;
BEGIN
  IF NOT accounting.is_member_of(p_tenant) THEN RAISE EXCEPTION 'Not found'; END IF;
  SELECT jsonb_build_object('number', d.number, 'status', d.status, 'qr', d.qr, 'uuid', d.uuid, 'issued_at', d.issue_at)
    INTO r FROM einvoice.documents d
   WHERE d.tenant_id = p_tenant AND d.source_type = 'invoice' AND d.source_id = p_invoice
     AND d.status IN ('cleared', 'reported', 'demo') AND d.qr IS NOT NULL
   ORDER BY d.created_at DESC LIMIT 1;
  IF r IS NULL THEN
    SELECT jsonb_build_object('number', CASE s.scheme WHEN 'etims' THEN 'KRA ' || coalesce(s.receipt->>'rcpt_no', s.official_id) ELSE 'ETA ' || s.official_id END,
             'status', s.status, 'qr', s.qr, 'uuid', s.official_id, 'issued_at', s.submitted_at, 'scheme', s.scheme)
      INTO r FROM einvoice.direct_submissions s
     WHERE s.tenant_id = p_tenant AND s.invoice_id = p_invoice AND s.status IN ('valid', 'submitted', 'demo') AND s.qr IS NOT NULL
     ORDER BY s.updated_at DESC LIMIT 1;
  END IF;
  RETURN r;
END $$;

REVOKE ALL ON FUNCTION einvoice.direct_secret(text, uuid, text, text), einvoice.direct_secret_kinds(text),
  einvoice.direct_require_manager(uuid) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION einvoice.direct_overview(uuid), einvoice.direct_save_profile(uuid, text, text, jsonb),
  einvoice.direct_save_item_code(uuid, text, text, text, jsonb),
  einvoice.srv_direct_context(text, uuid, text), einvoice.srv_direct_secrets(text, uuid, text, jsonb),
  einvoice.srv_direct_setup(text, uuid, text, jsonb), einvoice.srv_direct_source(text, uuid, text, uuid),
  einvoice.srv_direct_claim(text, uuid, text, uuid, text, boolean), einvoice.srv_direct_result(text, uuid, uuid, jsonb),
  einvoice.srv_direct_get(text, uuid, uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION einvoice.direct_overview(uuid), einvoice.direct_save_profile(uuid, text, text, jsonb),
  einvoice.direct_save_item_code(uuid, text, text, text, jsonb),
  einvoice.srv_direct_context(text, uuid, text), einvoice.srv_direct_secrets(text, uuid, text, jsonb),
  einvoice.srv_direct_setup(text, uuid, text, jsonb), einvoice.srv_direct_source(text, uuid, text, uuid),
  einvoice.srv_direct_claim(text, uuid, text, uuid, text, boolean), einvoice.srv_direct_result(text, uuid, uuid, jsonb),
  einvoice.srv_direct_get(text, uuid, uuid) TO authenticated;
