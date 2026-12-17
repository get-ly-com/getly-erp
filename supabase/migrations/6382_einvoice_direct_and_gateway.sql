-- E-invoicing: generic "direct" tax-authority framework (ETA/Egypt, eTIMS/Kenya, VERI*FACTU/Spain,
-- myDATA/Greece, DIAN/Colombia) + the generic AS4/Peppol-style "gateway" framework (third-party
-- gateway providers routed by buyer country).
-- Migration 6382. Sibling of 6381 -- see that file's header for the full repo-parity explanation.
--
-- ALREADY LIVE, NOT APPLIED BY THIS CHANGE. Idempotent / safe no-op, same as 6381.
-- NOT A SUBMISSION WORKER: einvoice.direct_kick below calls this app's own
-- /api/einvoice/direct-queue over net.http_post; no government or gateway-provider API is called
-- from this schema, and no confirmed worker consumes the queue.
--
-- "direct" tables: einvoice.direct_profiles (one row per tenant per scheme/environment -- device
-- registration for eTIMS, AEAT credentials for VERI*FACTU, etc.), einvoice.direct_submissions (the
-- queue/claim/result cycle, shared by all five schemes, discriminated by `scheme`), and
-- einvoice.direct_item_codes (per-scheme item/commodity code mappings, e.g. eTIMS item classes).
--
-- "gateway" tables: einvoice.gateway_settings (which provider, which environment),
-- einvoice.gateway_routes (per-buyer-country provider routing), einvoice.gateway_submissions (the
-- queue/result cycle) and einvoice.gateway_inbound (received documents from the gateway).
--
-- Functions reproduced in full: einvoice.direct_overview, einvoice.direct_kick,
-- einvoice.srv_direct_due, einvoice.srv_direct_claim, einvoice.gateway_overview,
-- einvoice.gateway_queue, einvoice.gateway_retry, einvoice.gateway_update_status.
--
-- Functions intentionally NOT reproduced (exist live, documented gap): einvoice.direct_items,
-- einvoice.direct_require_manager, einvoice.direct_save_item_code, einvoice.direct_save_profile,
-- einvoice.direct_secret, einvoice.direct_secret_kinds, einvoice.direct_to_sign,
-- einvoice.srv_direct_claim_doc, einvoice.srv_direct_context, einvoice.srv_direct_credit_source,
-- einvoice.srv_direct_get, einvoice.srv_direct_result, einvoice.srv_direct_secrets,
-- einvoice.srv_direct_setup, einvoice.srv_direct_source, einvoice.srv_vf_begin,
-- einvoice.srv_vf_commit (VERI*FACTU-specific chaining), einvoice.gateway_canonical,
-- einvoice.gateway_get, einvoice.gateway_inbound_add, einvoice.gateway_inbound_list,
-- einvoice.gateway_inbound_mark, einvoice.gateway_inbound_to_capture, einvoice.gateway_route,
-- einvoice.gateway_save_settings, einvoice.gateway_set_route, einvoice.gateway_submissions_list,
-- einvoice.gateway_webhook_status.

-- 1. "direct" scheme profile: device/credential registration state per tenant per scheme.
CREATE TABLE IF NOT EXISTS einvoice.direct_profiles (
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  scheme TEXT NOT NULL,
  environment TEXT NOT NULL DEFAULT 'sandbox',
  status TEXT NOT NULL DEFAULT 'not_started',
  settings JSONB NOT NULL DEFAULT '{}'::jsonb,
  device JSONB NOT NULL DEFAULT '{}'::jsonb,
  next_number BIGINT NOT NULL DEFAULT 1,
  last_check JSONB,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  PRIMARY KEY (tenant_id, scheme)
);

ALTER TABLE einvoice.direct_profiles ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS tenant_rows ON einvoice.direct_profiles;
CREATE POLICY tenant_rows ON einvoice.direct_profiles FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT tenant_members.tenant_id FROM tenant_members WHERE tenant_members.user_id = (SELECT auth.uid())));
DROP POLICY IF EXISTS access_view ON einvoice.direct_profiles;
CREATE POLICY access_view ON einvoice.direct_profiles FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT access.readable_tenants('einvoice.view'::text)));

-- 2. "direct" submissions: shared queue/claim/result cycle for ETA/eTIMS/VERI*FACTU/myDATA/DIAN.
CREATE TABLE IF NOT EXISTS einvoice.direct_submissions (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  scheme TEXT NOT NULL,
  environment TEXT NOT NULL,
  invoice_id UUID NOT NULL,
  number TEXT NOT NULL,
  seq_no BIGINT,
  status TEXT NOT NULL DEFAULT 'queued',
  official_id TEXT,
  long_id TEXT,
  submission_id TEXT,
  qr TEXT,
  receipt JSONB,
  payload JSONB,
  to_sign TEXT,
  response JSONB,
  errors JSONB NOT NULL DEFAULT '[]'::jsonb,
  attempts INTEGER NOT NULL DEFAULT 0,
  claimed_at TIMESTAMPTZ,
  submitted_at TIMESTAMPTZ,
  created_by UUID,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  kind TEXT NOT NULL DEFAULT 'invoice',
  credit_note_id UUID,
  next_attempt_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE INDEX IF NOT EXISTS direct_submissions_tenant_idx ON einvoice.direct_submissions (tenant_id, scheme, status);

ALTER TABLE einvoice.direct_submissions ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS tenant_rows ON einvoice.direct_submissions;
CREATE POLICY tenant_rows ON einvoice.direct_submissions FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT tenant_members.tenant_id FROM tenant_members WHERE tenant_members.user_id = (SELECT auth.uid())));
DROP POLICY IF EXISTS access_view ON einvoice.direct_submissions;
CREATE POLICY access_view ON einvoice.direct_submissions FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT access.readable_tenants('einvoice.view'::text)));

-- 3. "direct" per-scheme item/commodity code mapping (e.g. eTIMS item classification codes).
CREATE TABLE IF NOT EXISTS einvoice.direct_item_codes (
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  scheme TEXT NOT NULL,
  item_key TEXT NOT NULL,
  label TEXT,
  codes JSONB NOT NULL DEFAULT '{}'::jsonb,
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  PRIMARY KEY (tenant_id, scheme, item_key)
);

ALTER TABLE einvoice.direct_item_codes ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS tenant_rows ON einvoice.direct_item_codes;
CREATE POLICY tenant_rows ON einvoice.direct_item_codes FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT tenant_members.tenant_id FROM tenant_members WHERE tenant_members.user_id = (SELECT auth.uid())));
DROP POLICY IF EXISTS access_view ON einvoice.direct_item_codes;
CREATE POLICY access_view ON einvoice.direct_item_codes FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT access.readable_tenants('einvoice.view'::text)));

-- 4. Gateway settings: which third-party gateway provider this tenant uses, and in which environment.
CREATE TABLE IF NOT EXISTS einvoice.gateway_settings (
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  provider TEXT NOT NULL DEFAULT 'sandbox',
  enabled BOOLEAN NOT NULL DEFAULT false,
  environment TEXT NOT NULL DEFAULT 'sandbox',
  seller_country TEXT,
  sender_ids JSONB NOT NULL DEFAULT '{}'::jsonb,
  inbound_since TIMESTAMPTZ,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  PRIMARY KEY (tenant_id)
);

ALTER TABLE einvoice.gateway_settings ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS tenant_rows ON einvoice.gateway_settings;
CREATE POLICY tenant_rows ON einvoice.gateway_settings FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT tm.tenant_id FROM tenant_members tm WHERE tm.user_id = (SELECT auth.uid())));
DROP POLICY IF EXISTS access_view ON einvoice.gateway_settings;
CREATE POLICY access_view ON einvoice.gateway_settings FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT access.readable_tenants('einvoice.view'::text)));

-- 5. Per-buyer-country gateway provider routing.
CREATE TABLE IF NOT EXISTS einvoice.gateway_routes (
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  country TEXT NOT NULL,
  provider TEXT NOT NULL,
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  PRIMARY KEY (tenant_id, country)
);

ALTER TABLE einvoice.gateway_routes ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS tenant_rows ON einvoice.gateway_routes;
CREATE POLICY tenant_rows ON einvoice.gateway_routes FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT tm.tenant_id FROM tenant_members tm WHERE tm.user_id = (SELECT auth.uid())));
DROP POLICY IF EXISTS access_view ON einvoice.gateway_routes;
CREATE POLICY access_view ON einvoice.gateway_routes FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT access.readable_tenants('einvoice.view'::text)));

-- 6. Gateway submissions: the queue/result cycle for outbound invoices sent via the gateway.
CREATE TABLE IF NOT EXISTS einvoice.gateway_submissions (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  invoice_id UUID NOT NULL,
  provider TEXT NOT NULL,
  environment TEXT NOT NULL DEFAULT 'sandbox',
  buyer_country TEXT,
  invoice_number TEXT,
  status TEXT NOT NULL DEFAULT 'queued',
  provider_ref TEXT,
  payload JSONB,
  xml TEXT,
  response JSONB,
  errors JSONB NOT NULL DEFAULT '[]'::jsonb,
  attempts INTEGER NOT NULL DEFAULT 0,
  last_attempt_at TIMESTAMPTZ,
  created_by UUID DEFAULT auth.uid(),
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE INDEX IF NOT EXISTS gateway_submissions_tenant_idx ON einvoice.gateway_submissions (tenant_id, status);

ALTER TABLE einvoice.gateway_submissions ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS tenant_rows ON einvoice.gateway_submissions;
CREATE POLICY tenant_rows ON einvoice.gateway_submissions FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT tm.tenant_id FROM tenant_members tm WHERE tm.user_id = (SELECT auth.uid())));
DROP POLICY IF EXISTS access_view ON einvoice.gateway_submissions;
CREATE POLICY access_view ON einvoice.gateway_submissions FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT access.readable_tenants('einvoice.view'::text)));

-- 7. Gateway inbound: documents received through the gateway from other suppliers.
CREATE TABLE IF NOT EXISTS einvoice.gateway_inbound (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  provider TEXT NOT NULL,
  provider_ref TEXT NOT NULL,
  sender_id TEXT,
  supplier_name TEXT,
  supplier_tax_id TEXT,
  document_number TEXT,
  issue_date DATE,
  due_date DATE,
  currency TEXT,
  total NUMERIC,
  document JSONB NOT NULL DEFAULT '{}'::jsonb,
  xml TEXT,
  status TEXT NOT NULL DEFAULT 'received',
  capture_id UUID,
  received_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

ALTER TABLE einvoice.gateway_inbound ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS tenant_rows ON einvoice.gateway_inbound;
CREATE POLICY tenant_rows ON einvoice.gateway_inbound FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT tm.tenant_id FROM tenant_members tm WHERE tm.user_id = (SELECT auth.uid())));
DROP POLICY IF EXISTS access_view ON einvoice.gateway_inbound;
CREATE POLICY access_view ON einvoice.gateway_inbound FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT access.readable_tenants('einvoice.view'::text)));

-- 8. Functions.
CREATE OR REPLACE FUNCTION einvoice.direct_overview(p_tenant uuid)
 RETURNS jsonb
 LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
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
      WHERE s.code IN ('eta', 'etims', 'verifactu', 'mydata', 'dian')), '{}'),
    'item_codes', coalesce((SELECT jsonb_agg(jsonb_build_object('scheme', c.scheme, 'item_key', c.item_key, 'label', c.label, 'codes', c.codes) ORDER BY c.scheme, c.item_key)
      FROM einvoice.direct_item_codes c WHERE c.tenant_id = p_tenant), '[]'),
    'submissions', coalesce((SELECT jsonb_agg(x ORDER BY x->>'created_at' DESC) FROM (
      SELECT jsonb_build_object('id', d.id, 'scheme', d.scheme, 'environment', d.environment, 'invoice_id', d.invoice_id, 'number', d.number,
        'seq_no', d.seq_no, 'status', d.status, 'official_id', d.official_id, 'long_id', d.long_id, 'qr', d.qr, 'receipt', d.receipt,
        'errors', d.errors, 'attempts', d.attempts, 'submitted_at', d.submitted_at, 'created_at', d.created_at, 'updated_at', d.updated_at,
        'customer', i.customer_name, 'amount', i.amount, 'currency', i.currency, 'kind', d.kind, 'credit_note_id', d.credit_note_id) x
      FROM einvoice.direct_submissions d JOIN accounting.invoices i ON i.id = d.invoice_id
      WHERE d.tenant_id = p_tenant ORDER BY d.created_at DESC LIMIT 100) q), '[]'),
    'credit_notes', coalesce((SELECT jsonb_agg(jsonb_build_object('id', c.id, 'invoice_id', c.invoice_id, 'number', c.credit_number,
        'amount', c.amount, 'date', c.credit_date, 'reason', c.reason, 'invoice_number', i.invoice_number, 'currency', i.currency) ORDER BY c.created_at DESC)
      FROM (SELECT * FROM accounting.credit_notes WHERE tenant_id = p_tenant AND voided_at IS NULL ORDER BY created_at DESC LIMIT 100) c
      JOIN accounting.invoices i ON i.id = c.invoice_id), '[]'),
    'invoices', coalesce((SELECT jsonb_agg(jsonb_build_object('id', i.id, 'number', i.invoice_number, 'customer', i.customer_name,
        'amount', i.amount, 'currency', i.currency, 'date', coalesce(i.invoice_date, i.created_at::date)) ORDER BY i.created_at DESC)
      FROM (SELECT * FROM accounting.invoices WHERE tenant_id = p_tenant AND coalesce(status, '') NOT IN ('draft', 'void', 'cancelled')
            ORDER BY created_at DESC LIMIT 100) i), '[]'))
  INTO v;
  RETURN v;
END $function$;

CREATE OR REPLACE FUNCTION einvoice.direct_kick()
 RETURNS boolean
 LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE k text := einvoice.get_secret('einvoice_server_key');
BEGIN
  IF k IS NULL OR NOT EXISTS (
    SELECT 1 FROM einvoice.direct_submissions d
    WHERE d.scheme IN ('verifactu', 'mydata', 'dian') AND d.attempts < 12
      AND ((d.status IN ('queued', 'failed') AND d.next_attempt_at <= now())
        OR (d.status = 'submitted' AND d.scheme = 'dian' AND d.next_attempt_at <= now())
        OR (d.status = 'submitting' AND d.claimed_at < now() - interval '2 minutes'))) THEN
    RETURN false;
  END IF;
  PERFORM net.http_post(
    url := accounting.app_url() || '/api/einvoice/direct-queue',
    headers := jsonb_build_object('Content-Type', 'application/json', 'X-Einvoice-Key', k),
    body := '{}'::jsonb, timeout_milliseconds := 55000);
  RETURN true;
END $function$;

CREATE OR REPLACE FUNCTION einvoice.srv_direct_due(p_key text, p_limit integer DEFAULT 25)
 RETURNS jsonb
 LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
BEGIN
  PERFORM einvoice.require_server(p_key, NULL);
  RETURN (SELECT coalesce(jsonb_agg(jsonb_build_object('id', d.id, 'tenant_id', d.tenant_id, 'scheme', d.scheme, 'status', d.status,
      'invoice_id', d.invoice_id, 'credit_note_id', d.credit_note_id) ORDER BY d.next_attempt_at), '[]') FROM (
    SELECT d.* FROM einvoice.direct_submissions d
    JOIN einvoice.direct_profiles p ON p.tenant_id = d.tenant_id AND p.scheme = d.scheme AND p.environment = d.environment
    WHERE d.scheme IN ('verifactu', 'mydata', 'dian')
      AND ((d.status IN ('queued', 'failed') AND d.next_attempt_at <= now())
        OR (d.status = 'submitted' AND d.scheme = 'dian' AND d.next_attempt_at <= now())
        OR (d.status = 'submitting' AND d.claimed_at < now() - interval '2 minutes'))
      AND d.attempts < 12
    ORDER BY d.next_attempt_at LIMIT greatest(1, least(coalesce(p_limit, 25), 100))) d);
END $function$;

CREATE OR REPLACE FUNCTION einvoice.srv_direct_claim(p_key text, p_tenant uuid, p_scheme text, p_invoice uuid, p_number text, p_seq boolean)
 RETURNS jsonb
 LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE p einvoice.direct_profiles; d einvoice.direct_submissions; v_seq bigint;
BEGIN
  PERFORM einvoice.require_server(p_key, p_tenant);
  SELECT * INTO p FROM einvoice.direct_profiles WHERE tenant_id = p_tenant AND scheme = p_scheme FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Set up e-invoicing first' USING ERRCODE = 'P0001'; END IF;
  SELECT * INTO d FROM einvoice.direct_submissions WHERE tenant_id = p_tenant AND scheme = p_scheme AND environment = p.environment AND invoice_id = p_invoice AND credit_note_id IS NULL FOR UPDATE;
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
END $function$;

CREATE OR REPLACE FUNCTION einvoice.gateway_overview(p_tenant uuid)
 RETURNS json
 LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
BEGIN
  PERFORM accounting.require_member(p_tenant);
  RETURN json_build_object(
    'role', (SELECT tm.role FROM public.tenant_members tm WHERE tm.tenant_id = p_tenant AND tm.user_id = auth.uid() LIMIT 1),
    'settings', (SELECT row_to_json(s) FROM einvoice.gateway_settings s WHERE s.tenant_id = p_tenant),
    'routes', (SELECT coalesce(json_agg(json_build_object('country', r.country, 'provider', r.provider) ORDER BY r.country), '[]')
      FROM einvoice.gateway_routes r WHERE r.tenant_id = p_tenant),
    'counts', (SELECT coalesce(json_object_agg(status, n), '{}') FROM (
      SELECT status, count(*) n FROM einvoice.gateway_submissions WHERE tenant_id = p_tenant GROUP BY status) x),
    'invoices', (SELECT coalesce(json_agg(json_build_object('id', i.id, 'number', i.invoice_number,
        'customer', i.customer_name, 'amount', i.amount, 'currency', i.currency, 'date', i.invoice_date) ORDER BY i.created_at DESC), '[]')
      FROM (SELECT * FROM accounting.invoices WHERE tenant_id = p_tenant AND status IN ('sent', 'partial', 'paid')
            ORDER BY created_at DESC LIMIT 100) i));
END;
$function$;

CREATE OR REPLACE FUNCTION einvoice.gateway_queue(p_tenant uuid, p_invoice uuid, p_provider text DEFAULT NULL::text)
 RETURNS json
 LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  inv accounting.invoices;
  v_doc jsonb;
  v_provider text;
  v_env text;
  v_id uuid;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF public.is_test_company(p_tenant) AND coalesce(p_provider, '') <> 'sandbox' THEN
    RAISE EXCEPTION 'This is a test company copy: e-invoices can only go to the sandbox provider.';
  END IF;
  SELECT * INTO inv FROM accounting.invoices WHERE id = p_invoice AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
  IF inv.status NOT IN ('sent', 'partial', 'paid') THEN RAISE EXCEPTION 'Send the invoice first. Drafts and void invoices aren''t e-invoiced.'; END IF;
  v_doc := einvoice.gateway_canonical(p_tenant, p_invoice);
  IF p_provider = 'sandbox' THEN
    v_provider := 'sandbox'; v_env := 'sandbox';
  ELSE
    v_provider := einvoice.gateway_route(p_tenant, v_doc#>>'{buyer,country}');
    IF v_provider IS NULL THEN RAISE EXCEPTION 'The e-invoicing gateway is off. Choose a provider and turn it on first.'; END IF;
    IF p_provider IS NOT NULL AND p_provider <> v_provider AND NOT EXISTS (
      SELECT 1 FROM einvoice.gateway_routes WHERE tenant_id = p_tenant AND provider = p_provider) THEN
      RAISE EXCEPTION 'That provider isn''t set up for this company';
    END IF;
    v_provider := coalesce(p_provider, v_provider);
    v_env := coalesce((SELECT environment FROM einvoice.gateway_settings WHERE tenant_id = p_tenant), 'sandbox');
  END IF;
  SELECT id INTO v_id FROM einvoice.gateway_submissions
  WHERE tenant_id = p_tenant AND invoice_id = p_invoice AND provider = v_provider AND environment = v_env
    AND status NOT IN ('rejected', 'cancelled');
  IF v_id IS NOT NULL THEN
    IF (SELECT status FROM einvoice.gateway_submissions WHERE id = v_id) <> 'queued' THEN
      RAISE EXCEPTION 'This invoice has already been sent through %', v_provider;
    END IF;
    UPDATE einvoice.gateway_submissions SET payload = v_doc, updated_at = now() WHERE id = v_id;
  ELSE
    INSERT INTO einvoice.gateway_submissions (tenant_id, invoice_id, provider, environment, buyer_country, invoice_number, payload)
    VALUES (p_tenant, p_invoice, v_provider, v_env, v_doc#>>'{buyer,country}', inv.invoice_number, v_doc)
    RETURNING id INTO v_id;
  END IF;
  RETURN json_build_object('id', v_id, 'provider', v_provider, 'environment', v_env, 'status', 'queued', 'invoice', v_doc);
END;
$function$;

CREATE OR REPLACE FUNCTION einvoice.gateway_retry(p_tenant uuid, p_submission uuid)
 RETURNS json
 LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  g einvoice.gateway_submissions;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  SELECT * INTO g FROM einvoice.gateway_submissions WHERE id = p_submission AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
  IF g.status IN ('accepted', 'cancelled', 'submitted') THEN RAISE EXCEPTION 'Only queued or rejected submissions can be retried'; END IF;
  IF g.status = 'rejected' AND EXISTS (SELECT 1 FROM einvoice.gateway_submissions o WHERE o.tenant_id = p_tenant
      AND o.invoice_id = g.invoice_id AND o.provider = g.provider AND o.environment = g.environment
      AND o.id <> g.id AND o.status NOT IN ('rejected', 'cancelled')) THEN
    RAISE EXCEPTION 'This invoice already has a newer submission';
  END IF;
  UPDATE einvoice.gateway_submissions SET status = 'queued', provider_ref = NULL,
    payload = einvoice.gateway_canonical(p_tenant, g.invoice_id), updated_at = now() WHERE id = g.id;
  RETURN (SELECT json_build_object('id', id, 'provider', provider, 'environment', environment, 'status', status, 'invoice', payload)
          FROM einvoice.gateway_submissions WHERE id = g.id);
END;
$function$;

CREATE OR REPLACE FUNCTION einvoice.gateway_update_status(p_tenant uuid, p_submission uuid, p_status text, p_provider_ref text DEFAULT NULL::text, p_response jsonb DEFAULT NULL::jsonb, p_error text DEFAULT NULL::text, p_xml text DEFAULT NULL::text, p_attempt boolean DEFAULT false)
 RETURNS json
 LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  g einvoice.gateway_submissions;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF p_status NOT IN ('queued', 'submitted', 'accepted', 'rejected', 'cancelled') THEN RAISE EXCEPTION 'Unknown status'; END IF;
  SELECT * INTO g FROM einvoice.gateway_submissions WHERE id = p_submission AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
  IF g.status IN ('rejected', 'cancelled') AND p_status <> g.status THEN
    RAISE EXCEPTION 'This submission is already %', g.status;
  END IF;
  UPDATE einvoice.gateway_submissions SET
    status = p_status,
    provider_ref = coalesce(left(p_provider_ref, 200), provider_ref),
    response = coalesce(p_response, response),
    xml = coalesce(p_xml, xml),
    errors = CASE WHEN p_error IS NULL THEN errors
      ELSE (errors || jsonb_build_array(jsonb_build_object('at', now(), 'message', left(p_error, 1000))))
        - (CASE WHEN jsonb_array_length(errors) >= 20 THEN 0 ELSE 999999 END) END,
    attempts = attempts + CASE WHEN p_attempt THEN 1 ELSE 0 END,
    last_attempt_at = CASE WHEN p_attempt THEN now() ELSE last_attempt_at END,
    updated_at = now()
  WHERE id = g.id;
  RETURN (SELECT json_build_object('id', id, 'status', status, 'provider_ref', provider_ref, 'attempts', attempts)
          FROM einvoice.gateway_submissions WHERE id = g.id);
END;
$function$;
