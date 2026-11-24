-- 995: Poland KSeF (Krajowy System e-Faktur) direct connection.
-- A Polish company sends its invoices and credit notes straight to KSeF 2.0 as FA(3) XML and gets the
-- KSeF number and the UPO receipt back, with no third-party provider. Built like the ZATCA connection:
--   * each company's KSeF token lives in Vault ('ksef_<tenant>_<environment>_token') and is read only
--     by SECURITY DEFINER srv_* functions that need the server key (einvoice.require_server), so it
--     never reaches the browser;
--   * the Next.js routes /api/einvoice/ksef (connect, send, check) and /api/einvoice/ksef-queue
--     (retries and status checks, woken by pg_cron through einvoice.ksef_kick) do the KSeF calls;
--   * the einvoice.documents table is ZATCA-shaped (ICV, hash chain, clearance flow), so KSeF keeps
--     its own einvoice.ksef_documents with the session and invoice reference numbers, KSeF number and UPO.
-- Environments: test (api-test.ksef.mf.gov.pl), demo (pre-production), production. Demo companies can
-- only use test.

CREATE TABLE IF NOT EXISTS einvoice.ksef_settings (
  tenant_id     UUID PRIMARY KEY REFERENCES public.tenants(id) ON DELETE CASCADE,
  environment   TEXT NOT NULL DEFAULT 'test' CHECK (environment IN ('test', 'demo', 'production')),
  nip           TEXT NOT NULL CHECK (nip ~ '^\d{10}$'),
  seller_name   TEXT NOT NULL,
  address_l1    TEXT NOT NULL,
  address_l2    TEXT,
  email         TEXT,
  phone         TEXT,
  bank_account  TEXT,
  token_hint    JSONB NOT NULL DEFAULT '{}'::jsonb,   -- per environment: last 4 characters, when connected, test token or pasted
  last_checked_at TIMESTAMPTZ,
  last_error    TEXT,
  created_at    TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at    TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS einvoice.ksef_documents (
  id              UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id       UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  environment     TEXT NOT NULL CHECK (environment IN ('test', 'demo', 'production')),
  source_type     TEXT NOT NULL CHECK (source_type IN ('invoice', 'credit_note')),
  source_id       UUID NOT NULL,
  kind            TEXT NOT NULL CHECK (kind IN ('VAT', 'KOR')),
  number          TEXT NOT NULL,
  customer_name   TEXT,
  issue_date      DATE,
  currency        TEXT,
  total_net       NUMERIC(18,2),
  total_vat       NUMERIC(18,2),
  total           NUMERIC(18,2),
  xml             TEXT NOT NULL,
  invoice_hash    TEXT,
  status          TEXT NOT NULL DEFAULT 'queued' CHECK (status IN ('queued', 'sending', 'processing', 'accepted', 'rejected', 'failed')),
  session_ref     TEXT,
  invoice_ref     TEXT,
  ksef_number     TEXT,
  acquired_at     TIMESTAMPTZ,
  upo_xml         TEXT,
  status_code     INTEGER,
  message         TEXT,          -- plain-English summary of the latest answer
  errors          JSONB NOT NULL DEFAULT '[]'::jsonb,
  response        JSONB,
  attempts        INTEGER NOT NULL DEFAULT 0,
  next_attempt_at TIMESTAMPTZ,
  claimed_at      TIMESTAMPTZ,
  sent_at         TIMESTAMPTZ,
  created_by      UUID DEFAULT auth.uid(),
  created_at      TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at      TIMESTAMPTZ NOT NULL DEFAULT now()
);

-- One live KSeF document per invoice or credit note and environment; a rejected one can be fixed and sent again
CREATE UNIQUE INDEX IF NOT EXISTS ksef_documents_live ON einvoice.ksef_documents (tenant_id, environment, source_type, source_id) WHERE status <> 'rejected';
CREATE INDEX IF NOT EXISTS ksef_documents_tenant ON einvoice.ksef_documents (tenant_id, created_at DESC);
CREATE INDEX IF NOT EXISTS ksef_documents_due ON einvoice.ksef_documents (status, next_attempt_at) WHERE status IN ('queued', 'failed', 'sending', 'processing');

ALTER TABLE einvoice.ksef_settings ENABLE ROW LEVEL SECURITY;
ALTER TABLE einvoice.ksef_documents ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON einvoice.ksef_settings, einvoice.ksef_documents FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION einvoice.ksef_secret_name(p_tenant UUID, p_env TEXT)
RETURNS TEXT LANGUAGE sql IMMUTABLE SET search_path = '' AS
$$ SELECT 'ksef_' || p_tenant::text || '_' || p_env || '_token' $$;

-- ---------- For the page (signed-in members) ----------

CREATE OR REPLACE FUNCTION einvoice.ksef_overview(p_tenant UUID)
RETURNS JSON LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  s einvoice.ksef_settings;
  v_role TEXT;
  v_env TEXT;
BEGIN
  PERFORM einvoice.require_viewer(p_tenant);
  SELECT role INTO v_role FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = auth.uid();
  SELECT * INTO s FROM einvoice.ksef_settings WHERE tenant_id = p_tenant;
  v_env := coalesce(s.environment, 'test');
  RETURN json_build_object(
    'role', v_role,
    'is_demo', coalesce(demo.is_demo_tenant(p_tenant), false),
    'base_currency', accounting.base_currency(p_tenant),
    'settings', CASE WHEN s.tenant_id IS NULL THEN NULL ELSE json_build_object(
      'environment', s.environment, 'nip', s.nip, 'seller_name', s.seller_name, 'address_l1', s.address_l1, 'address_l2', s.address_l2,
      'email', s.email, 'phone', s.phone, 'bank_account', s.bank_account, 'token_hint', s.token_hint,
      'last_checked_at', s.last_checked_at, 'last_error', s.last_error) END,
    'connected', s.tenant_id IS NOT NULL AND einvoice.has_secret(einvoice.ksef_secret_name(p_tenant, v_env)),
    'counts', (SELECT coalesce(json_object_agg(status, n), '{}'::json) FROM (
       SELECT status, count(*) n FROM einvoice.ksef_documents WHERE tenant_id = p_tenant AND environment = v_env GROUP BY status) c),
    'documents', coalesce((SELECT json_agg(json_build_object(
       'id', d.id, 'environment', d.environment, 'source_type', d.source_type, 'source_id', d.source_id, 'kind', d.kind, 'number', d.number,
       'customer_name', d.customer_name, 'issue_date', d.issue_date, 'currency', d.currency, 'total', d.total, 'status', d.status,
       'ksef_number', d.ksef_number, 'acquired_at', d.acquired_at, 'has_upo', d.upo_xml IS NOT NULL, 'message', d.message,
       'errors', d.errors, 'attempts', d.attempts, 'next_attempt_at', d.next_attempt_at, 'sent_at', d.sent_at, 'created_at', d.created_at) ORDER BY d.created_at DESC)
     FROM (SELECT * FROM einvoice.ksef_documents WHERE tenant_id = p_tenant ORDER BY created_at DESC LIMIT 200) d), '[]'::json),
    -- Invoices and credit notes from the last 6 months that could go to KSeF, with where they stand
    'candidates', coalesce((SELECT json_agg(x ORDER BY x.date DESC, x.number DESC) FROM (
       SELECT 'invoice' AS source_type, i.id AS source_id, i.invoice_number AS number, i.invoice_date AS date,
              coalesce(c.name, i.customer_name) AS customer, i.amount AS total, i.currency,
              (SELECT d.status FROM einvoice.ksef_documents d WHERE d.tenant_id = p_tenant AND d.environment = v_env AND d.source_type = 'invoice' AND d.source_id = i.id ORDER BY d.created_at DESC LIMIT 1) AS ksef_status
       FROM accounting.invoices i LEFT JOIN accounting.customers c ON c.id = i.customer_id
       WHERE i.tenant_id = p_tenant AND i.status IN ('sent', 'partial', 'paid') AND i.invoice_date >= current_date - 183
       UNION ALL
       SELECT 'credit_note', n.id, n.credit_number, n.credit_date, coalesce(c.name, i.customer_name), -n.amount, i.currency,
              (SELECT d.status FROM einvoice.ksef_documents d WHERE d.tenant_id = p_tenant AND d.environment = v_env AND d.source_type = 'credit_note' AND d.source_id = n.id ORDER BY d.created_at DESC LIMIT 1)
       FROM accounting.credit_notes n JOIN accounting.invoices i ON i.id = n.invoice_id LEFT JOIN accounting.customers c ON c.id = i.customer_id
       WHERE n.tenant_id = p_tenant AND n.voided_at IS NULL AND n.credit_date >= current_date - 183
       ORDER BY 4 DESC LIMIT 300) x), '[]'::json));
END;
$$;

CREATE OR REPLACE FUNCTION einvoice.ksef_document(p_tenant UUID, p_id UUID)
RETURNS JSON LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE d einvoice.ksef_documents;
BEGIN
  PERFORM einvoice.require_viewer(p_tenant);
  SELECT * INTO d FROM einvoice.ksef_documents WHERE id = p_id AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
  RETURN json_build_object('id', d.id, 'number', d.number, 'kind', d.kind, 'status', d.status, 'environment', d.environment,
    'ksef_number', d.ksef_number, 'session_ref', d.session_ref, 'invoice_ref', d.invoice_ref, 'acquired_at', d.acquired_at,
    'message', d.message, 'errors', d.errors, 'xml', d.xml, 'upo_xml', d.upo_xml, 'invoice_hash', d.invoice_hash);
END;
$$;

CREATE OR REPLACE FUNCTION einvoice.ksef_save_settings(p_tenant UUID, p_data JSONB)
RETURNS JSON LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  v_env TEXT := coalesce(nullif(p_data->>'environment', ''), 'test');
  v_nip TEXT := regexp_replace(upper(coalesce(p_data->>'nip', '')), '^PL|[\s-]', '', 'g');
  v_sum INT := 0;
  w INT[] := ARRAY[6, 5, 7, 2, 3, 4, 5, 6, 7];
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF v_env NOT IN ('test', 'demo', 'production') THEN RAISE EXCEPTION 'Choose test, demo or production'; END IF;
  IF v_env <> 'test' AND coalesce(demo.is_demo_tenant(p_tenant), false) THEN
    RAISE EXCEPTION 'Demo companies can only use the KSeF test environment';
  END IF;
  IF v_nip !~ '^\d{10}$' THEN RAISE EXCEPTION 'The NIP should be 10 digits'; END IF;
  FOR i IN 1..9 LOOP v_sum := v_sum + w[i] * substr(v_nip, i, 1)::int; END LOOP;
  IF v_sum % 11 = 10 OR v_sum % 11 <> substr(v_nip, 10, 1)::int THEN RAISE EXCEPTION 'That NIP isn’t valid. Check the digits.'; END IF;
  IF btrim(coalesce(p_data->>'seller_name', '')) = '' THEN RAISE EXCEPTION 'Add the company’s legal name'; END IF;
  IF btrim(coalesce(p_data->>'address_l1', '')) = '' THEN RAISE EXCEPTION 'Add the company’s street address'; END IF;
  INSERT INTO einvoice.ksef_settings AS s (tenant_id, environment, nip, seller_name, address_l1, address_l2, email, phone, bank_account)
  VALUES (p_tenant, v_env, v_nip, btrim(p_data->>'seller_name'), btrim(p_data->>'address_l1'), nullif(btrim(p_data->>'address_l2'), ''),
          nullif(btrim(p_data->>'email'), ''), nullif(btrim(p_data->>'phone'), ''), nullif(regexp_replace(coalesce(p_data->>'bank_account', ''), '\s', '', 'g'), ''))
  ON CONFLICT (tenant_id) DO UPDATE SET environment = excluded.environment, nip = excluded.nip, seller_name = excluded.seller_name,
    address_l1 = excluded.address_l1, address_l2 = excluded.address_l2, email = excluded.email, phone = excluded.phone,
    bank_account = excluded.bank_account, updated_at = now(),
    -- A token belongs to one NIP: changing the NIP disconnects every environment
    token_hint = CASE WHEN s.nip = excluded.nip THEN s.token_hint ELSE '{}'::jsonb END;
  IF EXISTS (SELECT 1 FROM einvoice.ksef_settings WHERE tenant_id = p_tenant AND token_hint = '{}'::jsonb) THEN
    PERFORM einvoice.put_secret(einvoice.ksef_secret_name(p_tenant, e), NULL) FROM unnest(ARRAY['test', 'demo', 'production']) e;
  END IF;
  RETURN json_build_object('ok', true);
END;
$$;

CREATE OR REPLACE FUNCTION einvoice.ksef_disconnect(p_tenant UUID, p_env TEXT)
RETURNS JSON LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF p_env NOT IN ('test', 'demo', 'production') THEN RAISE EXCEPTION 'Choose test, demo or production'; END IF;
  PERFORM einvoice.put_secret(einvoice.ksef_secret_name(p_tenant, p_env), NULL);
  UPDATE einvoice.ksef_settings SET token_hint = token_hint - p_env, updated_at = now() WHERE tenant_id = p_tenant;
  RETURN json_build_object('ok', true);
END;
$$;

-- ---------- For the server routes (need the server key) ----------

CREATE OR REPLACE FUNCTION einvoice.srv_ksef_context(p_key TEXT, p_tenant UUID)
RETURNS JSON LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE s einvoice.ksef_settings;
BEGIN
  PERFORM einvoice.require_server(p_key, p_tenant);
  SELECT * INTO s FROM einvoice.ksef_settings WHERE tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Save the company’s KSeF details first (NIP, name and address)'; END IF;
  RETURN json_build_object('settings', to_jsonb(s) - 'token_hint', 'is_demo', coalesce(demo.is_demo_tenant(p_tenant), false),
    'token', einvoice.get_secret(einvoice.ksef_secret_name(p_tenant, s.environment)));
END;
$$;

CREATE OR REPLACE FUNCTION einvoice.srv_ksef_set_token(p_key TEXT, p_tenant UUID, p_env TEXT, p_token TEXT, p_kind TEXT)
RETURNS JSON LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM einvoice.require_server(p_key, p_tenant);
  IF auth.uid() IS NOT NULL THEN PERFORM accounting.require_manager(p_tenant); END IF;
  IF p_env NOT IN ('test', 'demo', 'production') THEN RAISE EXCEPTION 'Choose test, demo or production'; END IF;
  IF p_env <> 'test' AND coalesce(demo.is_demo_tenant(p_tenant), false) THEN RAISE EXCEPTION 'Demo companies can only use the KSeF test environment'; END IF;
  IF p_token IS NULL OR length(p_token) < 20 OR length(p_token) > 400 THEN RAISE EXCEPTION 'That doesn’t look like a KSeF token'; END IF;
  PERFORM einvoice.put_secret(einvoice.ksef_secret_name(p_tenant, p_env), p_token);
  UPDATE einvoice.ksef_settings SET
    token_hint = token_hint || jsonb_build_object(p_env, jsonb_build_object('last4', right(p_token, 4), 'kind', coalesce(p_kind, 'pasted'), 'connected_at', now())),
    last_checked_at = now(), last_error = NULL, updated_at = now()
  WHERE tenant_id = p_tenant;
  RETURN json_build_object('ok', true);
END;
$$;

CREATE OR REPLACE FUNCTION einvoice.srv_ksef_checked(p_key TEXT, p_tenant UUID, p_error TEXT)
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM einvoice.require_server(p_key, p_tenant);
  UPDATE einvoice.ksef_settings SET last_checked_at = now(), last_error = p_error WHERE tenant_id = p_tenant;
END;
$$;

-- The invoice or credit note as the FA(3) builder needs it (reuses einvoice.srv_source), plus the
-- customer's tax number and the KSeF number of the invoice a credit note corrects
CREATE OR REPLACE FUNCTION einvoice.srv_ksef_source(p_key TEXT, p_tenant UUID, p_type TEXT, p_id UUID)
RETURNS JSON LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  src JSONB := einvoice.srv_source(p_key, p_tenant, p_type, p_id)::jsonb;
  v_env TEXT := (SELECT environment FROM einvoice.ksef_settings WHERE tenant_id = p_tenant);
  v_invoice UUID := (src->'invoice'->>'id')::uuid;
BEGIN
  IF src->'customer' IS NOT NULL AND src->'customer'->>'id' IS NOT NULL THEN
    -- coalesce: jsonb_set with a NULL value would blank the whole result
    src := jsonb_set(src, '{customer,tax_number}', coalesce(to_jsonb((SELECT tax_number FROM accounting.customers WHERE id = (src->'customer'->>'id')::uuid)), 'null'::jsonb));
  END IF;
  RETURN (src - 'original' - 'sar_rate') || jsonb_build_object(
    'original_ksef_number', (SELECT d.ksef_number FROM einvoice.ksef_documents d
       WHERE d.tenant_id = p_tenant AND d.environment = v_env AND d.source_type = 'invoice' AND d.source_id = v_invoice AND d.status = 'accepted'
       ORDER BY d.created_at DESC LIMIT 1),
    'existing', (SELECT jsonb_build_object('id', d.id, 'status', d.status, 'ksef_number', d.ksef_number) FROM einvoice.ksef_documents d
       WHERE d.tenant_id = p_tenant AND d.environment = v_env AND d.source_type = p_type AND d.source_id = p_id AND d.status <> 'rejected' LIMIT 1));
END;
$$;

CREATE OR REPLACE FUNCTION einvoice.srv_ksef_reserve(p_key TEXT, p_tenant UUID, p_data JSONB)
RETURNS JSON LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  v_env TEXT := (SELECT environment FROM einvoice.ksef_settings WHERE tenant_id = p_tenant);
  v_id UUID;
BEGIN
  PERFORM einvoice.require_server(p_key, p_tenant);
  IF v_env IS NULL THEN RAISE EXCEPTION 'Save the company’s KSeF details first'; END IF;
  INSERT INTO einvoice.ksef_documents (tenant_id, environment, source_type, source_id, kind, number, customer_name, issue_date, currency,
    total_net, total_vat, total, xml, invoice_hash, status, next_attempt_at, created_by)
  VALUES (p_tenant, v_env, p_data->>'source_type', (p_data->>'source_id')::uuid, p_data->>'kind', p_data->>'number', p_data->>'customer_name',
    (p_data->>'issue_date')::date, p_data->>'currency', (p_data->>'total_net')::numeric, (p_data->>'total_vat')::numeric, (p_data->>'total')::numeric,
    p_data->>'xml', p_data->>'invoice_hash', 'queued', now(), auth.uid())
  ON CONFLICT (tenant_id, environment, source_type, source_id) WHERE status <> 'rejected' DO NOTHING
  RETURNING id INTO v_id;
  IF v_id IS NULL THEN RAISE EXCEPTION 'This one is already with KSeF. Check its status in the list.'; END IF;
  INSERT INTO einvoice.events (tenant_id, document_id, step, ok, message, created_by)
  VALUES (p_tenant, NULL, 'ksef_built', true, 'KSeF FA(3) built for ' || (p_data->>'number'), auth.uid());
  RETURN json_build_object('id', v_id, 'environment', v_env);
END;
$$;

CREATE OR REPLACE FUNCTION einvoice.srv_ksef_claim(p_key TEXT, p_tenant UUID, p_doc UUID)
RETURNS JSON LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE d einvoice.ksef_documents;
BEGIN
  PERFORM einvoice.require_server(p_key, p_tenant);
  -- Not yet sent: claim it to send. Already sent and being verified: claim it to check its status.
  UPDATE einvoice.ksef_documents SET status = CASE WHEN invoice_ref IS NULL THEN 'sending' ELSE status END, claimed_at = now(), updated_at = now()
  WHERE id = p_doc AND tenant_id = p_tenant
    AND ((status IN ('queued', 'failed') AND invoice_ref IS NULL)
      OR (status = 'sending' AND claimed_at < now() - interval '3 minutes')
      OR (status IN ('processing', 'failed') AND invoice_ref IS NOT NULL AND (claimed_at IS NULL OR claimed_at < now() - interval '30 seconds')))
  RETURNING * INTO d;
  IF NOT FOUND THEN RETURN NULL; END IF;
  RETURN json_build_object('id', d.id, 'environment', d.environment, 'status', d.status, 'xml', d.xml, 'number', d.number,
    'session_ref', d.session_ref, 'invoice_ref', d.invoice_ref, 'ksef_number', d.ksef_number, 'attempts', d.attempts, 'has_upo', d.upo_xml IS NOT NULL);
END;
$$;

-- Records what KSeF said. p_data: status, session_ref, invoice_ref, invoice_hash, ksef_number, acquired_at,
-- upo_xml, status_code, message, errors, response, attempt (true when this was a send attempt)
CREATE OR REPLACE FUNCTION einvoice.srv_ksef_result(p_key TEXT, p_tenant UUID, p_doc UUID, p_data JSONB)
RETURNS JSON LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  v_status TEXT := p_data->>'status';
  d einvoice.ksef_documents;
BEGIN
  PERFORM einvoice.require_server(p_key, p_tenant);
  IF v_status NOT IN ('queued', 'processing', 'accepted', 'rejected', 'failed') THEN RAISE EXCEPTION 'Unknown status'; END IF;
  UPDATE einvoice.ksef_documents SET
    status = v_status,
    session_ref = coalesce(p_data->>'session_ref', session_ref),
    invoice_ref = coalesce(p_data->>'invoice_ref', invoice_ref),
    invoice_hash = coalesce(p_data->>'invoice_hash', invoice_hash),
    ksef_number = coalesce(p_data->>'ksef_number', ksef_number),
    acquired_at = coalesce((p_data->>'acquired_at')::timestamptz, acquired_at),
    upo_xml = coalesce(p_data->>'upo_xml', upo_xml),
    status_code = coalesce((p_data->>'status_code')::int, status_code),
    message = coalesce(p_data->>'message', message),
    errors = coalesce(p_data->'errors', errors),
    response = coalesce(p_data->'response', response),
    attempts = attempts + CASE WHEN (p_data->>'attempt')::boolean THEN 1 ELSE 0 END,
    sent_at = CASE WHEN p_data->>'invoice_ref' IS NOT NULL AND sent_at IS NULL THEN now() ELSE sent_at END,
    -- Retries back off: 1, 2, 4 ... minutes, at most every 2 hours, and stop after 12 tries (send again by hand)
    next_attempt_at = CASE
      WHEN v_status = 'failed' AND attempts + 1 < 12 THEN now() + least(interval '2 hours', interval '1 minute' * power(2, attempts))
      WHEN v_status = 'processing' THEN now() + interval '1 minute'
      ELSE NULL END,
    claimed_at = NULL,
    updated_at = now()
  WHERE id = p_doc AND tenant_id = p_tenant
  RETURNING * INTO d;
  IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
  IF v_status IN ('accepted', 'rejected') THEN
    INSERT INTO einvoice.events (tenant_id, document_id, step, ok, message, detail)
    VALUES (p_tenant, NULL, 'ksef_' || v_status, v_status = 'accepted', coalesce(d.ksef_number, d.message), jsonb_build_object('ksef_document', d.id, 'number', d.number));
  END IF;
  RETURN json_build_object('id', d.id, 'status', d.status, 'ksef_number', d.ksef_number);
END;
$$;

CREATE OR REPLACE FUNCTION einvoice.srv_ksef_due(p_key TEXT, p_limit INTEGER)
RETURNS JSON LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM einvoice.require_server(p_key, NULL);
  RETURN coalesce((SELECT json_agg(json_build_object('id', d.id, 'tenant_id', d.tenant_id)) FROM (
    SELECT d.id, d.tenant_id FROM einvoice.ksef_documents d
    WHERE ((d.status IN ('queued', 'failed', 'processing') AND d.next_attempt_at <= now())
        OR (d.status = 'sending' AND d.claimed_at < now() - interval '3 minutes')
        -- accepted but the UPO wasn't ready yet
        OR (d.status = 'accepted' AND d.upo_xml IS NULL AND d.updated_at < now() - interval '2 minutes' AND d.updated_at > now() - interval '3 days'))
      AND (d.environment = 'test' OR NOT coalesce(demo.is_demo_tenant(d.tenant_id), false))
    ORDER BY d.next_attempt_at NULLS LAST
    LIMIT least(greatest(coalesce(p_limit, 25), 1), 100)) d), '[]'::json);
END;
$$;

-- An accepted document whose UPO is missing: claim it to fetch the UPO
CREATE OR REPLACE FUNCTION einvoice.srv_ksef_claim_upo(p_key TEXT, p_tenant UUID, p_doc UUID)
RETURNS JSON LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE d einvoice.ksef_documents;
BEGIN
  PERFORM einvoice.require_server(p_key, p_tenant);
  UPDATE einvoice.ksef_documents SET updated_at = now()
  WHERE id = p_doc AND tenant_id = p_tenant AND status = 'accepted' AND upo_xml IS NULL AND ksef_number IS NOT NULL
  RETURNING * INTO d;
  IF NOT FOUND THEN RETURN NULL; END IF;
  RETURN json_build_object('id', d.id, 'environment', d.environment, 'session_ref', d.session_ref, 'ksef_number', d.ksef_number);
END;
$$;

-- Wakes the KSeF queue route when something is waiting (pg_cron, every 5 minutes)
CREATE OR REPLACE FUNCTION einvoice.ksef_kick()
RETURNS BOOLEAN LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE k TEXT := einvoice.get_secret('einvoice_server_key');
BEGIN
  IF k IS NULL OR NOT EXISTS (
    SELECT 1 FROM einvoice.ksef_documents d
    WHERE (d.status IN ('queued', 'failed', 'processing') AND d.next_attempt_at <= now())
       OR (d.status = 'sending' AND d.claimed_at < now() - interval '3 minutes')
       OR (d.status = 'accepted' AND d.upo_xml IS NULL AND d.updated_at < now() - interval '2 minutes' AND d.updated_at > now() - interval '3 days')
  ) THEN
    RETURN false;
  END IF;
  PERFORM net.http_post(
    url := accounting.app_url() || '/api/einvoice/ksef-queue',
    headers := jsonb_build_object('Content-Type', 'application/json', 'X-Einvoice-Key', k),
    body := '{}'::jsonb,
    timeout_milliseconds := 55000);
  RETURN true;
END;
$$;

DO $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM cron.job WHERE jobname = 'ksef-queue') THEN
    PERFORM cron.schedule('ksef-queue', '*/5 * * * *', 'SELECT einvoice.ksef_kick()');
  END IF;
END $$;

-- KSeF is now a live direct connection
UPDATE einvoice.schemes SET status = 'live', adapter = 'ksef',
  name = 'KSeF 2.0 (Krajowy System e-Faktur)',
  note = 'Invoices go straight to KSeF as FA(3) XML and come back with a KSeF number and UPO receipt. Mandatory from 1 February 2026 (sales over PLN 200 million in 2024) and 1 April 2026 for everyone else; firms invoicing up to PLN 10,000 a month may stay outside KSeF until 31 December 2026.'
WHERE code = 'ksef';

REVOKE ALL ON FUNCTION einvoice.ksef_secret_name(UUID, TEXT), einvoice.ksef_overview(UUID), einvoice.ksef_document(UUID, UUID),
  einvoice.ksef_save_settings(UUID, JSONB), einvoice.ksef_disconnect(UUID, TEXT), einvoice.srv_ksef_context(TEXT, UUID),
  einvoice.srv_ksef_set_token(TEXT, UUID, TEXT, TEXT, TEXT), einvoice.srv_ksef_checked(TEXT, UUID, TEXT), einvoice.srv_ksef_source(TEXT, UUID, TEXT, UUID),
  einvoice.srv_ksef_reserve(TEXT, UUID, JSONB), einvoice.srv_ksef_claim(TEXT, UUID, UUID), einvoice.srv_ksef_result(TEXT, UUID, UUID, JSONB),
  einvoice.srv_ksef_due(TEXT, INTEGER), einvoice.srv_ksef_claim_upo(TEXT, UUID, UUID), einvoice.ksef_kick() FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION einvoice.ksef_overview(UUID), einvoice.ksef_document(UUID, UUID), einvoice.ksef_save_settings(UUID, JSONB),
  einvoice.ksef_disconnect(UUID, TEXT) TO authenticated;
-- The srv_* functions refuse to run without the server key; the queue calls them with no one signed in
GRANT EXECUTE ON FUNCTION einvoice.srv_ksef_context(TEXT, UUID), einvoice.srv_ksef_set_token(TEXT, UUID, TEXT, TEXT, TEXT),
  einvoice.srv_ksef_checked(TEXT, UUID, TEXT), einvoice.srv_ksef_source(TEXT, UUID, TEXT, UUID), einvoice.srv_ksef_reserve(TEXT, UUID, JSONB),
  einvoice.srv_ksef_claim(TEXT, UUID, UUID), einvoice.srv_ksef_result(TEXT, UUID, UUID, JSONB), einvoice.srv_ksef_due(TEXT, INTEGER),
  einvoice.srv_ksef_claim_upo(TEXT, UUID, UUID) TO anon, authenticated;
