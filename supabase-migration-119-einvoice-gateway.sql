-- Run after supabase-migration-067 (einvoice schema) and 107 (bill capture).
-- E-invoicing gateway: one provider-agnostic way to send and receive e-invoices through a
-- certified network (Pagero, Sovos, Avalara, ClearTax, any Peppol access point) so one
-- integration covers the 60+ countries those networks reach. ZATCA direct (067) stays as it is.
--
-- * einvoice.gateway_settings: per company, which provider, on/off (off by default), sandbox or
--   production, and the company's sender ids (Peppol participant id, VAT/TRN, NTN, GSTIN ...).
--   Provider keys are NEVER stored here: they are environment variables on the accounting service.
-- * einvoice.gateway_routes: buyer country -> provider. einvoice.gateway_route picks the provider.
-- * einvoice.gateway_submissions: one row per invoice sent through a provider, with status
--   queued | submitted | accepted | rejected | cancelled, the provider's reference and answer.
-- * einvoice.gateway_inbound: supplier e-invoices received through a provider. Each can become a
--   bill inbox row (107) with its fields filled in, so it goes through the normal review.
-- * The accounting service (backend/services/accounting-service/einvoice/) builds UBL 2.1 /
--   Peppol BIS 3 from einvoice.gateway_canonical and calls the provider.
-- * Provider webhooks have no signed-in user; they reach einvoice.gateway_webhook_status with the
--   service role only, after the service has checked the provider's signature.

-- Bill inbox rows can come from an e-invoice (XML, no picture)
ALTER TABLE accounting.bill_captures DROP CONSTRAINT IF EXISTS bill_captures_mime_type_check;
ALTER TABLE accounting.bill_captures ADD CONSTRAINT bill_captures_mime_type_check
  CHECK (mime_type IN ('application/pdf', 'image/jpeg', 'image/png', 'application/xml'));
ALTER TABLE accounting.bill_captures DROP CONSTRAINT IF EXISTS bill_captures_source_check;
ALTER TABLE accounting.bill_captures ADD CONSTRAINT bill_captures_source_check
  CHECK (source IN ('upload', 'email', 'einvoice'));

-- ---------- Tables ----------
CREATE TABLE einvoice.gateway_settings (
  tenant_id UUID PRIMARY KEY REFERENCES public.tenants(id) ON DELETE CASCADE,
  provider TEXT NOT NULL DEFAULT 'sandbox' CHECK (provider IN ('sandbox', 'pagero', 'sovos', 'avalara', 'cleartax', 'peppol_ap')),
  enabled BOOLEAN NOT NULL DEFAULT false,
  environment TEXT NOT NULL DEFAULT 'sandbox' CHECK (environment IN ('sandbox', 'production')),
  seller_country TEXT CHECK (seller_country IS NULL OR seller_country ~ '^[A-Z]{2}$'),
  -- {peppol_id: '0088:123...', vat: 'GB123', trn: '100...', ntn: '...', gstin: '...', street, city, postal_code}
  sender_ids JSONB NOT NULL DEFAULT '{}' CHECK (jsonb_typeof(sender_ids) = 'object'),
  inbound_since TIMESTAMPTZ,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE TABLE einvoice.gateway_routes (
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  country TEXT NOT NULL CHECK (country ~ '^[A-Z]{2}$'),
  provider TEXT NOT NULL CHECK (provider IN ('sandbox', 'pagero', 'sovos', 'avalara', 'cleartax', 'peppol_ap')),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  PRIMARY KEY (tenant_id, country)
);

CREATE TABLE einvoice.gateway_submissions (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  invoice_id UUID NOT NULL REFERENCES accounting.invoices(id) ON DELETE CASCADE,
  provider TEXT NOT NULL CHECK (provider IN ('sandbox', 'pagero', 'sovos', 'avalara', 'cleartax', 'peppol_ap')),
  environment TEXT NOT NULL DEFAULT 'sandbox' CHECK (environment IN ('sandbox', 'production')),
  buyer_country TEXT,
  invoice_number TEXT,
  status TEXT NOT NULL DEFAULT 'queued' CHECK (status IN ('queued', 'submitted', 'accepted', 'rejected', 'cancelled')),
  provider_ref TEXT CHECK (length(provider_ref) <= 200),
  payload JSONB,
  xml TEXT CHECK (length(xml) <= 2000000),
  response JSONB,
  errors JSONB NOT NULL DEFAULT '[]',
  attempts INT NOT NULL DEFAULT 0,
  last_attempt_at TIMESTAMPTZ,
  created_by UUID DEFAULT auth.uid() REFERENCES auth.users(id) ON DELETE SET NULL,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX idx_gateway_submissions_tenant ON einvoice.gateway_submissions (tenant_id, created_at DESC);
CREATE INDEX idx_gateway_submissions_invoice ON einvoice.gateway_submissions (invoice_id);
CREATE INDEX idx_gateway_submissions_created_by ON einvoice.gateway_submissions (created_by);
CREATE UNIQUE INDEX idx_gateway_submissions_ref ON einvoice.gateway_submissions (provider, provider_ref) WHERE provider_ref IS NOT NULL;
-- One live submission per invoice and provider; rejected or cancelled ones can be sent again
CREATE UNIQUE INDEX idx_gateway_submissions_one_live ON einvoice.gateway_submissions (tenant_id, invoice_id, provider, environment)
  WHERE status NOT IN ('rejected', 'cancelled');

CREATE TABLE einvoice.gateway_inbound (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  provider TEXT NOT NULL CHECK (provider IN ('sandbox', 'pagero', 'sovos', 'avalara', 'cleartax', 'peppol_ap')),
  provider_ref TEXT NOT NULL CHECK (length(provider_ref) BETWEEN 1 AND 200),
  sender_id TEXT,
  supplier_name TEXT,
  supplier_tax_id TEXT,
  document_number TEXT,
  issue_date DATE,
  due_date DATE,
  currency TEXT,
  total NUMERIC(14, 2),
  document JSONB NOT NULL DEFAULT '{}',
  xml TEXT CHECK (length(xml) <= 2000000),
  status TEXT NOT NULL DEFAULT 'received' CHECK (status IN ('received', 'captured', 'ignored')),
  capture_id UUID REFERENCES accounting.bill_captures(id) ON DELETE SET NULL,
  received_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (tenant_id, provider, provider_ref)
);
CREATE INDEX idx_gateway_inbound_tenant ON einvoice.gateway_inbound (tenant_id, received_at DESC);
CREATE INDEX idx_gateway_inbound_capture ON einvoice.gateway_inbound (capture_id);

DO $$
DECLARE t TEXT;
BEGIN
  FOREACH t IN ARRAY ARRAY['gateway_settings', 'gateway_routes', 'gateway_submissions', 'gateway_inbound'] LOOP
    EXECUTE format('ALTER TABLE einvoice.%I ENABLE ROW LEVEL SECURITY', t);
    EXECUTE format('CREATE POLICY tenant_rows ON einvoice.%I FOR SELECT TO authenticated
      USING (tenant_id IN (SELECT tm.tenant_id FROM public.tenant_members tm WHERE tm.user_id = (SELECT auth.uid())))', t);
    EXECUTE format('GRANT SELECT ON einvoice.%I TO authenticated', t);
  END LOOP;
END $$;

-- ---------- Routing ----------
-- The provider for a buyer country: its route, else the company's provider. NULL when the
-- gateway is off (sandbox is always allowed, for tests).
CREATE OR REPLACE FUNCTION einvoice.gateway_route(p_tenant uuid, p_country text)
 RETURNS text LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  s einvoice.gateway_settings;
  v text;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  SELECT * INTO s FROM einvoice.gateway_settings WHERE tenant_id = p_tenant;
  IF NOT FOUND OR NOT s.enabled THEN RETURN NULL; END IF;
  SELECT r.provider INTO v FROM einvoice.gateway_routes r WHERE r.tenant_id = p_tenant AND r.country = upper(p_country);
  RETURN coalesce(v, s.provider);
END;
$function$;

-- ---------- Canonical invoice ----------
-- Provider-neutral invoice: seller, buyer (with tax ids and country), lines with tax category, totals.
CREATE OR REPLACE FUNCTION einvoice.gateway_canonical(p_tenant uuid, p_invoice uuid)
 RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  inv accounting.invoices;
  s einvoice.gateway_settings;
  prof einvoice.profiles;
  v_lines jsonb;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  SELECT * INTO inv FROM accounting.invoices WHERE id = p_invoice AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
  SELECT * INTO s FROM einvoice.gateway_settings WHERE tenant_id = p_tenant;
  SELECT * INTO prof FROM einvoice.profiles WHERE tenant_id = p_tenant ORDER BY (scheme = 'zatca') DESC LIMIT 1;

  SELECT coalesce(jsonb_agg(jsonb_build_object(
      'id', ord::text,
      'description', coalesce(nullif(btrim(l->>'description'), ''), 'Item'),
      'quantity', coalesce(nullif(l->>'quantity', '')::numeric, 1),
      'unit_price', coalesce(nullif(l->>'unit_price', '')::numeric, 0),
      'net_amount', round(coalesce(nullif(l->>'quantity', '')::numeric, 1) * coalesce(nullif(l->>'unit_price', '')::numeric, 0), 2),
      'tax_category', k.category, 'tax_rate', k.rate,
      'exemption_code', k.exemption_code, 'exemption_reason', k.exemption_reason) ORDER BY ord), '[]')
    INTO v_lines
  FROM jsonb_array_elements(CASE WHEN jsonb_typeof(inv.line_items) = 'array' THEN inv.line_items ELSE '[]' END) WITH ORDINALITY AS x(l, ord)
  CROSS JOIN LATERAL einvoice.category_of(p_tenant,
    CASE WHEN l->>'tax_rate_id' ~* '^[0-9a-f-]{36}$' THEN (l->>'tax_rate_id')::uuid END, 'sales') k;

  -- An invoice with no lines is sent as one line for its subtotal
  IF jsonb_array_length(v_lines) = 0 THEN
    v_lines := jsonb_build_array(jsonb_build_object('id', '1', 'description', coalesce(nullif(inv.description, ''), 'Invoice ' || inv.invoice_number),
      'quantity', 1, 'unit_price', coalesce(inv.subtotal, inv.amount - coalesce(inv.tax_amount, 0)),
      'net_amount', coalesce(inv.subtotal, inv.amount - coalesce(inv.tax_amount, 0)),
      'tax_category', CASE WHEN coalesce(inv.tax_amount, 0) > 0 THEN 'S' ELSE 'O' END,
      'tax_rate', CASE WHEN coalesce(inv.subtotal, 0) > 0 THEN round(coalesce(inv.tax_amount, 0) * 100 / inv.subtotal, 2) ELSE 0 END));
  END IF;

  RETURN jsonb_build_object(
    'id', inv.id, 'number', inv.invoice_number, 'type', 'invoice',
    'issue_date', coalesce(inv.invoice_date, inv.created_at::date), 'due_date', inv.due_date,
    'currency', coalesce(inv.currency, accounting.base_currency(p_tenant)),
    'note', inv.description,
    'seller', jsonb_build_object(
      'name', coalesce(prof.seller_name, (SELECT t.name FROM public.tenants t WHERE t.id = p_tenant)),
      'country', coalesce(s.seller_country, CASE WHEN prof.tenant_id IS NOT NULL THEN 'SA' END),
      'vat', coalesce(s.sender_ids->>'vat', s.sender_ids->>'trn', prof.vat_number),
      'peppol_id', s.sender_ids->>'peppol_id', 'trn', s.sender_ids->>'trn', 'ntn', s.sender_ids->>'ntn',
      'gstin', s.sender_ids->>'gstin',
      'street', coalesce(s.sender_ids->>'street', prof.street), 'city', coalesce(s.sender_ids->>'city', prof.city),
      'postal_code', coalesce(s.sender_ids->>'postal_code', prof.postal_code)),
    'buyer', (SELECT jsonb_build_object(
        'id', c.id, 'name', coalesce(c.name, inv.customer_name), 'email', coalesce(c.email, inv.customer_email),
        'address', c.address, 'vat', b.vat_number, 'other_id', b.other_id, 'other_id_scheme', b.other_id_scheme,
        'peppol_id', NULL, 'street', b.street, 'city', b.city, 'postal_code', b.postal_code,
        'country', coalesce(b.country, s.seller_country))
      FROM (SELECT 1) one LEFT JOIN accounting.customers c ON c.id = inv.customer_id
      LEFT JOIN einvoice.buyers b ON b.customer_id = c.id),
    'lines', v_lines,
    'totals', jsonb_build_object(
      'net', coalesce(inv.subtotal, inv.amount - coalesce(inv.tax_amount, 0)),
      'tax', coalesce(inv.tax_amount, 0), 'gross', inv.amount,
      'paid', coalesce(inv.amount_paid, 0)));
END;
$function$;

-- ---------- What the page reads and saves ----------
CREATE OR REPLACE FUNCTION einvoice.gateway_overview(p_tenant uuid)
 RETURNS json LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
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

CREATE OR REPLACE FUNCTION einvoice.gateway_save_settings(p_tenant uuid, p_provider text, p_enabled boolean,
  p_environment text DEFAULT 'sandbox', p_seller_country text DEFAULT NULL, p_sender_ids jsonb DEFAULT '{}')
 RETURNS json LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  v_ids jsonb := '{}';
  k text;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF p_sender_ids IS NOT NULL AND jsonb_typeof(p_sender_ids) = 'object' THEN
    FOREACH k IN ARRAY ARRAY['peppol_id', 'vat', 'trn', 'ntn', 'gstin', 'street', 'city', 'postal_code'] LOOP
      IF nullif(btrim(p_sender_ids->>k), '') IS NOT NULL THEN
        v_ids := v_ids || jsonb_build_object(k, left(btrim(p_sender_ids->>k), 100));
      END IF;
    END LOOP;
  END IF;
  IF v_ids ? 'peppol_id' AND v_ids->>'peppol_id' !~ '^[0-9]{4}:[A-Za-z0-9._-]{1,50}$' THEN
    RAISE EXCEPTION 'A Peppol participant id looks like 0088:5790000435968 (scheme:identifier)';
  END IF;
  INSERT INTO einvoice.gateway_settings (tenant_id, provider, enabled, environment, seller_country, sender_ids)
  VALUES (p_tenant, coalesce(p_provider, 'sandbox'), coalesce(p_enabled, false), coalesce(p_environment, 'sandbox'),
    upper(nullif(btrim(p_seller_country), '')), v_ids)
  ON CONFLICT (tenant_id) DO UPDATE SET provider = EXCLUDED.provider, enabled = EXCLUDED.enabled,
    environment = EXCLUDED.environment, seller_country = EXCLUDED.seller_country, sender_ids = EXCLUDED.sender_ids, updated_at = now();
  RETURN (SELECT row_to_json(s) FROM einvoice.gateway_settings s WHERE s.tenant_id = p_tenant);
END;
$function$;

-- p_provider NULL removes the country's route
CREATE OR REPLACE FUNCTION einvoice.gateway_set_route(p_tenant uuid, p_country text, p_provider text)
 RETURNS json LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF p_country IS NULL OR upper(btrim(p_country)) !~ '^[A-Z]{2}$' THEN RAISE EXCEPTION 'Use a two-letter country code, like DE'; END IF;
  IF p_provider IS NULL THEN
    DELETE FROM einvoice.gateway_routes WHERE tenant_id = p_tenant AND country = upper(btrim(p_country));
  ELSE
    INSERT INTO einvoice.gateway_routes (tenant_id, country, provider) VALUES (p_tenant, upper(btrim(p_country)), p_provider)
    ON CONFLICT (tenant_id, country) DO UPDATE SET provider = EXCLUDED.provider, updated_at = now();
  END IF;
  RETURN json_build_object('country', upper(btrim(p_country)), 'provider', p_provider);
END;
$function$;

-- Queues an invoice. p_provider NULL routes by buyer country; 'sandbox' is always allowed (tests).
-- Returns the submission with its canonical invoice, for the service to build and send.
CREATE OR REPLACE FUNCTION einvoice.gateway_queue(p_tenant uuid, p_invoice uuid, p_provider text DEFAULT NULL)
 RETURNS json LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  inv accounting.invoices;
  v_doc jsonb;
  v_provider text;
  v_env text;
  v_id uuid;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  SELECT * INTO inv FROM accounting.invoices WHERE id = p_invoice AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
  IF inv.status NOT IN ('sent', 'partial', 'paid') THEN RAISE EXCEPTION 'Send the invoice first. Drafts and void invoices aren’t e-invoiced.'; END IF;
  v_doc := einvoice.gateway_canonical(p_tenant, p_invoice);
  IF p_provider = 'sandbox' THEN
    v_provider := 'sandbox'; v_env := 'sandbox';
  ELSE
    v_provider := einvoice.gateway_route(p_tenant, v_doc#>>'{buyer,country}');
    IF v_provider IS NULL THEN RAISE EXCEPTION 'The e-invoicing gateway is off. Choose a provider and turn it on first.'; END IF;
    IF p_provider IS NOT NULL AND p_provider <> v_provider AND NOT EXISTS (
      SELECT 1 FROM einvoice.gateway_routes WHERE tenant_id = p_tenant AND provider = p_provider) THEN
      RAISE EXCEPTION 'That provider isn’t set up for this company';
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

-- Records an attempt and the provider's answer. Used by the accounting service.
CREATE OR REPLACE FUNCTION einvoice.gateway_update_status(p_tenant uuid, p_submission uuid, p_status text,
  p_provider_ref text DEFAULT NULL, p_response jsonb DEFAULT NULL, p_error text DEFAULT NULL,
  p_xml text DEFAULT NULL, p_attempt boolean DEFAULT false)
 RETURNS json LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  g einvoice.gateway_submissions;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF p_status NOT IN ('queued', 'submitted', 'accepted', 'rejected', 'cancelled') THEN RAISE EXCEPTION 'Unknown status'; END IF;
  SELECT * INTO g FROM einvoice.gateway_submissions WHERE id = p_submission AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
  -- A final answer is not overwritten by a late one, except cancelling an accepted invoice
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

-- Status callbacks from a provider: no signed-in user, service role only, after the signature check
CREATE OR REPLACE FUNCTION einvoice.gateway_webhook_status(p_provider text, p_provider_ref text, p_status text, p_response jsonb DEFAULT NULL)
 RETURNS json LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  g einvoice.gateway_submissions;
BEGIN
  IF p_status NOT IN ('submitted', 'accepted', 'rejected', 'cancelled') THEN RAISE EXCEPTION 'Unknown status'; END IF;
  SELECT * INTO g FROM einvoice.gateway_submissions WHERE provider = p_provider AND provider_ref = p_provider_ref FOR UPDATE;
  IF NOT FOUND THEN RETURN json_build_object('found', false); END IF;
  IF g.status IN ('rejected', 'cancelled') THEN RETURN json_build_object('found', true, 'status', g.status, 'changed', false); END IF;
  UPDATE einvoice.gateway_submissions SET status = p_status, response = coalesce(p_response, response),
    errors = CASE WHEN p_status = 'rejected' THEN errors || jsonb_build_array(jsonb_build_object('at', now(), 'message', 'Rejected (callback)'))
      ELSE errors END, updated_at = now()
  WHERE id = g.id;
  RETURN json_build_object('found', true, 'status', p_status, 'changed', true);
END;
$function$;

CREATE OR REPLACE FUNCTION einvoice.gateway_get(p_tenant uuid, p_submission uuid)
 RETURNS json LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
BEGIN
  PERFORM accounting.require_member(p_tenant);
  RETURN (SELECT row_to_json(g) FROM einvoice.gateway_submissions g WHERE g.id = p_submission AND g.tenant_id = p_tenant);
END;
$function$;

CREATE OR REPLACE FUNCTION einvoice.gateway_submissions_list(p_tenant uuid, p_status text DEFAULT NULL)
 RETURNS json LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
BEGIN
  PERFORM accounting.require_member(p_tenant);
  RETURN (SELECT coalesce(json_agg(json_build_object('id', g.id, 'invoice_id', g.invoice_id, 'invoice_number', g.invoice_number,
      'provider', g.provider, 'environment', g.environment, 'buyer_country', g.buyer_country, 'status', g.status,
      'provider_ref', g.provider_ref, 'attempts', g.attempts, 'last_error', g.errors->-1->>'message',
      'last_attempt_at', g.last_attempt_at, 'created_at', g.created_at, 'updated_at', g.updated_at) ORDER BY g.created_at DESC), '[]')
    FROM (SELECT * FROM einvoice.gateway_submissions WHERE tenant_id = p_tenant AND (p_status IS NULL OR status = p_status)
          ORDER BY created_at DESC LIMIT 300) g);
END;
$function$;

-- Sets a rejected or stuck submission back to queued so it can be sent again
CREATE OR REPLACE FUNCTION einvoice.gateway_retry(p_tenant uuid, p_submission uuid)
 RETURNS json LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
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

-- ---------- Inbound (supplier e-invoices) ----------
-- Makes a bill inbox row from a received e-invoice, already read, then matches it (107)
CREATE OR REPLACE FUNCTION einvoice.gateway_inbound_to_capture(p_tenant uuid, p_inbound uuid)
 RETURNS json LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  d einvoice.gateway_inbound;
  v_fields jsonb;
  v_capture uuid;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  SELECT * INTO d FROM einvoice.gateway_inbound WHERE id = p_inbound AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
  IF d.capture_id IS NOT NULL THEN RETURN json_build_object('id', d.id, 'capture_id', d.capture_id, 'status', d.status); END IF;
  v_fields := jsonb_build_object(
    'vendor_name', d.supplier_name, 'vendor_tax_id', d.supplier_tax_id, 'bill_number', d.document_number,
    'bill_date', d.issue_date, 'due_date', d.due_date, 'currency', d.currency, 'total', d.total,
    'po_number', d.document->>'order_reference',
    'lines', coalesce((SELECT jsonb_agg(jsonb_build_object('description', l->>'description', 'quantity', l->'quantity',
        'unit_price', l->'unit_price', 'amount', l->'net_amount', 'tax', l->'tax_amount'))
      FROM jsonb_array_elements(CASE WHEN jsonb_typeof(d.document->'lines') = 'array' THEN d.document->'lines' ELSE '[]' END) l), '[]'));
  INSERT INTO accounting.bill_captures (tenant_id, storage_path, file_name, mime_type, size_bytes, source, status,
    extraction, fields, confidence)
  VALUES (p_tenant, p_tenant::text || '/einvoice-' || d.id::text || '.xml',
    left('E-invoice ' || coalesce(d.document_number, d.provider_ref), 200), 'application/xml',
    greatest(coalesce(length(d.xml), 0), 1), 'einvoice', 'extracted', v_fields, v_fields, '{}')
  RETURNING id INTO v_capture;
  PERFORM accounting.bill_capture_match(p_tenant, v_capture);
  UPDATE einvoice.gateway_inbound SET capture_id = v_capture, status = 'captured' WHERE id = d.id;
  RETURN json_build_object('id', d.id, 'capture_id', v_capture, 'status', 'captured');
END;
$function$;

-- p_doc: {provider_ref, sender_id, supplier_name, supplier_tax_id, number, issue_date, due_date, currency, total, lines, order_reference}
CREATE OR REPLACE FUNCTION einvoice.gateway_inbound_add(p_tenant uuid, p_provider text, p_doc jsonb, p_xml text DEFAULT NULL,
  p_to_capture boolean DEFAULT true)
 RETURNS json LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  v_id uuid;
  v_new boolean := false;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF p_doc IS NULL OR jsonb_typeof(p_doc) <> 'object' OR nullif(btrim(p_doc->>'provider_ref'), '') IS NULL THEN
    RAISE EXCEPTION 'The received document has no reference';
  END IF;
  SELECT id INTO v_id FROM einvoice.gateway_inbound WHERE tenant_id = p_tenant AND provider = p_provider AND provider_ref = p_doc->>'provider_ref';
  IF v_id IS NULL THEN
    INSERT INTO einvoice.gateway_inbound (tenant_id, provider, provider_ref, sender_id, supplier_name, supplier_tax_id,
      document_number, issue_date, due_date, currency, total, document, xml)
    VALUES (p_tenant, p_provider, left(p_doc->>'provider_ref', 200), left(p_doc->>'sender_id', 100), left(p_doc->>'supplier_name', 200),
      left(p_doc->>'supplier_tax_id', 50), left(p_doc->>'number', 100), accounting.bill_capture_date(p_doc->>'issue_date'),
      accounting.bill_capture_date(p_doc->>'due_date'), upper(left(p_doc->>'currency', 3)), accounting.bill_capture_num(p_doc->'total'),
      p_doc, p_xml)
    RETURNING id INTO v_id;
    v_new := true;
    IF coalesce(p_to_capture, true) THEN PERFORM einvoice.gateway_inbound_to_capture(p_tenant, v_id); END IF;
  END IF;
  RETURN json_build_object('id', v_id, 'new', v_new,
    'capture_id', (SELECT capture_id FROM einvoice.gateway_inbound WHERE id = v_id));
END;
$function$;

CREATE OR REPLACE FUNCTION einvoice.gateway_inbound_mark(p_tenant uuid, p_since timestamptz)
 RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  UPDATE einvoice.gateway_settings SET inbound_since = p_since, updated_at = now() WHERE tenant_id = p_tenant;
END;
$function$;

CREATE OR REPLACE FUNCTION einvoice.gateway_inbound_list(p_tenant uuid)
 RETURNS json LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
BEGIN
  PERFORM accounting.require_member(p_tenant);
  RETURN (SELECT coalesce(json_agg(json_build_object('id', d.id, 'provider', d.provider, 'provider_ref', d.provider_ref,
      'supplier_name', d.supplier_name, 'supplier_tax_id', d.supplier_tax_id, 'number', d.document_number,
      'issue_date', d.issue_date, 'currency', d.currency, 'total', d.total, 'status', d.status,
      'capture_id', d.capture_id, 'capture_status', bc.status, 'received_at', d.received_at) ORDER BY d.received_at DESC), '[]')
    FROM (SELECT * FROM einvoice.gateway_inbound WHERE tenant_id = p_tenant ORDER BY received_at DESC LIMIT 300) d
    LEFT JOIN accounting.bill_captures bc ON bc.id = d.capture_id);
END;
$function$;

-- ---------- Access ----------
REVOKE ALL ON FUNCTION einvoice.gateway_route(uuid, text) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION einvoice.gateway_canonical(uuid, uuid) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION einvoice.gateway_overview(uuid) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION einvoice.gateway_save_settings(uuid, text, boolean, text, text, jsonb) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION einvoice.gateway_set_route(uuid, text, text) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION einvoice.gateway_queue(uuid, uuid, text) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION einvoice.gateway_update_status(uuid, uuid, text, text, jsonb, text, text, boolean) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION einvoice.gateway_webhook_status(text, text, text, jsonb) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION einvoice.gateway_get(uuid, uuid) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION einvoice.gateway_submissions_list(uuid, text) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION einvoice.gateway_retry(uuid, uuid) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION einvoice.gateway_inbound_to_capture(uuid, uuid) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION einvoice.gateway_inbound_add(uuid, text, jsonb, text, boolean) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION einvoice.gateway_inbound_mark(uuid, timestamptz) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION einvoice.gateway_inbound_list(uuid) FROM PUBLIC, anon;

GRANT EXECUTE ON FUNCTION einvoice.gateway_route(uuid, text) TO authenticated;
GRANT EXECUTE ON FUNCTION einvoice.gateway_canonical(uuid, uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION einvoice.gateway_overview(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION einvoice.gateway_save_settings(uuid, text, boolean, text, text, jsonb) TO authenticated;
GRANT EXECUTE ON FUNCTION einvoice.gateway_set_route(uuid, text, text) TO authenticated;
GRANT EXECUTE ON FUNCTION einvoice.gateway_queue(uuid, uuid, text) TO authenticated;
GRANT EXECUTE ON FUNCTION einvoice.gateway_update_status(uuid, uuid, text, text, jsonb, text, text, boolean) TO authenticated;
GRANT EXECUTE ON FUNCTION einvoice.gateway_webhook_status(text, text, text, jsonb) TO service_role;
GRANT EXECUTE ON FUNCTION einvoice.gateway_get(uuid, uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION einvoice.gateway_submissions_list(uuid, text) TO authenticated;
GRANT EXECUTE ON FUNCTION einvoice.gateway_retry(uuid, uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION einvoice.gateway_inbound_to_capture(uuid, uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION einvoice.gateway_inbound_add(uuid, text, jsonb, text, boolean) TO authenticated;
GRANT EXECUTE ON FUNCTION einvoice.gateway_inbound_mark(uuid, timestamptz) TO authenticated;
GRANT EXECUTE ON FUNCTION einvoice.gateway_inbound_list(uuid) TO authenticated;

NOTIFY pgrst, 'reload schema';
