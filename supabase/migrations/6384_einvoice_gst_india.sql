-- E-invoicing: GST-IRP adapter (India, incl. e-way bill fields).
-- Migration 6384. Sibling of 6381 -- see that file's header for the full repo-parity explanation.
-- ALREADY LIVE, NOT APPLIED BY THIS CHANGE. Idempotent / safe no-op.
-- NOT A SUBMISSION WORKER: einvoice.gst_kick below calls this app's own /api/gst/queue over
-- net.http_post; no GST-IRP API is called from this schema, and no confirmed worker consumes it.
--
-- Functions reproduced in full: einvoice.gst_overview, einvoice.gst_kick, einvoice.gst_srv_due,
-- einvoice.gst_srv_claim, einvoice.gst_doc_json (JSON-shaping helper the other three call).
--
-- Functions intentionally NOT reproduced (exist live, documented gap): einvoice.gst_for_invoice,
-- einvoice.gst_invoice_queued (trigger), einvoice.gst_masters, einvoice.gst_put_vault,
-- einvoice.gst_queue, einvoice.gst_save_item, einvoice.gst_save_party,
-- einvoice.gst_save_production_url, einvoice.gst_save_public_key, einvoice.gst_save_settings,
-- einvoice.gst_secret_name, einvoice.gst_srv_cancelled, einvoice.gst_srv_check,
-- einvoice.gst_srv_context, einvoice.gst_srv_doc, einvoice.gst_srv_ewb, einvoice.gst_srv_open,
-- einvoice.gst_srv_put_secret, einvoice.gst_srv_put_session, einvoice.gst_srv_result,
-- einvoice.gst_srv_source.

CREATE TABLE IF NOT EXISTS einvoice.gst_documents (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  environment TEXT NOT NULL,
  source_type TEXT NOT NULL,
  source_id UUID NOT NULL,
  doc_type TEXT NOT NULL,
  number TEXT,
  doc_date DATE,
  customer_name TEXT,
  total NUMERIC,
  options JSONB NOT NULL DEFAULT '{}'::jsonb,
  status TEXT NOT NULL DEFAULT 'queued',
  irn TEXT,
  ack_no TEXT,
  ack_date TIMESTAMPTZ,
  signed_invoice TEXT,
  signed_qr TEXT,
  payload JSONB,
  response JSONB,
  errors JSONB NOT NULL DEFAULT '[]'::jsonb,
  http_status INTEGER,
  attempts INTEGER NOT NULL DEFAULT 0,
  next_attempt_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  claimed_at TIMESTAMPTZ,
  registered_at TIMESTAMPTZ,
  cancelled_at TIMESTAMPTZ,
  cancel_reason TEXT,
  cancel_remark TEXT,
  ewb_no TEXT,
  ewb_date TIMESTAMPTZ,
  ewb_valid_till TIMESTAMPTZ,
  ewb_details JSONB,
  ewb_errors JSONB NOT NULL DEFAULT '[]'::jsonb,
  created_by UUID,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE INDEX IF NOT EXISTS gst_documents_tenant_idx ON einvoice.gst_documents (tenant_id, status);

ALTER TABLE einvoice.gst_documents ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS tenant_rows ON einvoice.gst_documents;
CREATE POLICY tenant_rows ON einvoice.gst_documents FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT tm.tenant_id FROM tenant_members tm WHERE tm.user_id = (SELECT auth.uid())));
DROP POLICY IF EXISTS access_view ON einvoice.gst_documents;
CREATE POLICY access_view ON einvoice.gst_documents FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT access.readable_tenants('einvoice.view'::text)));

CREATE TABLE IF NOT EXISTS einvoice.gst_items (
  item_id UUID NOT NULL,
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  hsn TEXT,
  unit TEXT,
  is_service BOOLEAN NOT NULL DEFAULT false,
  cess_rate NUMERIC NOT NULL DEFAULT 0,
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  PRIMARY KEY (item_id)
);

ALTER TABLE einvoice.gst_items ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS tenant_rows ON einvoice.gst_items;
CREATE POLICY tenant_rows ON einvoice.gst_items FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT tm.tenant_id FROM tenant_members tm WHERE tm.user_id = (SELECT auth.uid())));
DROP POLICY IF EXISTS access_view ON einvoice.gst_items;
CREATE POLICY access_view ON einvoice.gst_items FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT access.readable_tenants('einvoice.view'::text)));

CREATE TABLE IF NOT EXISTS einvoice.gst_parties (
  customer_id UUID NOT NULL,
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  supply_type TEXT NOT NULL DEFAULT 'B2B',
  gstin TEXT,
  legal_name TEXT,
  trade_name TEXT,
  address1 TEXT,
  address2 TEXT,
  location TEXT,
  pincode TEXT,
  state_code TEXT,
  country TEXT,
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  PRIMARY KEY (customer_id)
);

ALTER TABLE einvoice.gst_parties ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS tenant_rows ON einvoice.gst_parties;
CREATE POLICY tenant_rows ON einvoice.gst_parties FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT tm.tenant_id FROM tenant_members tm WHERE tm.user_id = (SELECT auth.uid())));
DROP POLICY IF EXISTS access_view ON einvoice.gst_parties;
CREATE POLICY access_view ON einvoice.gst_parties FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT access.readable_tenants('einvoice.view'::text)));

CREATE TABLE IF NOT EXISTS einvoice.gst_settings (
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  environment TEXT NOT NULL DEFAULT 'sandbox',
  irp TEXT NOT NULL DEFAULT 'nic1',
  enabled BOOLEAN NOT NULL DEFAULT false,
  auto BOOLEAN NOT NULL DEFAULT false,
  report_within_30 BOOLEAN NOT NULL DEFAULT false,
  gstin TEXT,
  legal_name TEXT,
  trade_name TEXT,
  address1 TEXT,
  address2 TEXT,
  location TEXT,
  pincode TEXT,
  state_code TEXT,
  phone TEXT,
  email TEXT,
  default_hsn TEXT,
  default_unit TEXT,
  default_is_service BOOLEAN NOT NULL DEFAULT false,
  public_key_sandbox TEXT,
  public_key_production TEXT,
  last_check JSONB,
  updated_by UUID,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  production_url TEXT,
  PRIMARY KEY (tenant_id)
);

ALTER TABLE einvoice.gst_settings ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS tenant_rows ON einvoice.gst_settings;
CREATE POLICY tenant_rows ON einvoice.gst_settings FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT tm.tenant_id FROM tenant_members tm WHERE tm.user_id = (SELECT auth.uid())));
DROP POLICY IF EXISTS access_view ON einvoice.gst_settings;
CREATE POLICY access_view ON einvoice.gst_settings FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT access.readable_tenants('einvoice.view'::text)));

CREATE OR REPLACE FUNCTION einvoice.gst_doc_json(d einvoice.gst_documents)
 RETURNS jsonb
 LANGUAGE sql STABLE SET search_path TO ''
AS $function$ SELECT jsonb_build_object('id', d.id, 'environment', d.environment, 'source_type', d.source_type, 'source_id', d.source_id,
  'doc_type', d.doc_type, 'number', d.number, 'doc_date', d.doc_date, 'customer_name', d.customer_name, 'total', d.total,
  'options', d.options, 'status', d.status, 'irn', d.irn, 'ack_no', d.ack_no, 'ack_date', d.ack_date, 'signed_qr', d.signed_qr,
  'errors', d.errors, 'http_status', d.http_status, 'attempts', d.attempts, 'next_attempt_at', d.next_attempt_at,
  'registered_at', d.registered_at, 'cancelled_at', d.cancelled_at, 'cancel_reason', d.cancel_reason,
  'can_cancel', d.status = 'registered' AND d.ack_date > now() - interval '24 hours' AND d.ewb_no IS NULL,
  'ewb_no', d.ewb_no, 'ewb_date', d.ewb_date, 'ewb_valid_till', d.ewb_valid_till, 'ewb_details', d.ewb_details, 'ewb_errors', d.ewb_errors,
  'created_at', d.created_at, 'updated_at', d.updated_at) $function$;

CREATE OR REPLACE FUNCTION einvoice.gst_overview(p_tenant uuid)
 RETURNS jsonb
 LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  s einvoice.gst_settings;
  v_env text;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  SELECT * INTO s FROM einvoice.gst_settings WHERE tenant_id = p_tenant;
  v_env := coalesce(s.environment, 'sandbox');
  RETURN jsonb_build_object(
    'role', (SELECT role FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = auth.uid() LIMIT 1),
    'is_demo', coalesce(demo.is_demo_tenant(p_tenant), false),
    'settings', CASE WHEN s.tenant_id IS NOT NULL THEN to_jsonb(s) - 'updated_by' - 'public_key_sandbox' - 'public_key_production' END,
    'public_keys', jsonb_build_object('sandbox', s.public_key_sandbox IS NOT NULL, 'production', s.public_key_production IS NOT NULL),
    'secrets', (SELECT jsonb_object_agg(e || '_' || k, einvoice.has_secret(einvoice.gst_secret_name(p_tenant, e, k)))
      FROM unnest(ARRAY['sandbox', 'production']) e, unnest(ARRAY['api_user', 'api_password', 'client_id', 'client_secret']) k),
    'counts', (SELECT coalesce(jsonb_object_agg(st, n), '{}') FROM (
      SELECT status st, count(*) n FROM einvoice.gst_documents WHERE tenant_id = p_tenant AND environment = v_env GROUP BY 1) c),
    'documents', (SELECT coalesce(jsonb_agg(einvoice.gst_doc_json(d) ORDER BY d.created_at DESC), '[]') FROM (
      SELECT * FROM einvoice.gst_documents d WHERE d.tenant_id = p_tenant AND d.environment = v_env ORDER BY d.created_at DESC LIMIT 100) d),
    'invoices', (SELECT coalesce(jsonb_agg(x ORDER BY x->>'date' DESC, x->>'number' DESC), '[]') FROM (
      SELECT jsonb_build_object('source_type', 'invoice', 'id', i.id, 'number', i.invoice_number, 'customer', i.customer_name,
        'customer_id', i.customer_id, 'amount', i.amount, 'tax', i.tax_amount, 'currency', i.currency,
        'date', coalesce(i.invoice_date, i.created_at::date), 'gst_status', d.status, 'irn', d.irn, 'ewb_no', d.ewb_no) x
      FROM accounting.invoices i
      LEFT JOIN einvoice.gst_documents d ON d.source_type = 'invoice' AND d.source_id = i.id AND d.environment = v_env
      WHERE i.tenant_id = p_tenant AND coalesce(i.status, '') NOT IN ('draft', 'void', 'cancelled')
      ORDER BY coalesce(i.invoice_date, i.created_at::date) DESC LIMIT 60) q),
    'credit_notes', (SELECT coalesce(jsonb_agg(x ORDER BY x->>'date' DESC), '[]') FROM (
      SELECT jsonb_build_object('source_type', 'credit_note', 'id', c.id, 'number', c.credit_number, 'invoice_number', i.invoice_number,
        'customer', i.customer_name, 'amount', c.amount, 'tax', c.tax_amount, 'date', coalesce(c.credit_date, c.created_at::date),
        'gst_status', d.status, 'irn', d.irn) x
      FROM accounting.credit_notes c JOIN accounting.invoices i ON i.id = c.invoice_id
      LEFT JOIN einvoice.gst_documents d ON d.source_type = 'credit_note' AND d.source_id = c.id AND d.environment = v_env
      WHERE c.tenant_id = p_tenant AND c.voided_at IS NULL
      ORDER BY coalesce(c.credit_date, c.created_at::date) DESC LIMIT 30) q));
END;
$function$;

CREATE OR REPLACE FUNCTION einvoice.gst_kick()
 RETURNS boolean
 LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  k text := einvoice.get_secret('einvoice_server_key');
BEGIN
  IF k IS NULL OR NOT EXISTS (
    SELECT 1 FROM einvoice.gst_documents d JOIN einvoice.gst_settings s ON s.tenant_id = d.tenant_id AND s.environment = d.environment AND s.enabled
    WHERE ((d.status IN ('queued', 'failed') AND d.next_attempt_at <= now()) OR (d.status = 'sending' AND d.claimed_at < now() - interval '2 minutes'))
      AND d.attempts < 40 AND NOT coalesce(demo.is_demo_tenant(d.tenant_id), false)) THEN
    RETURN false;
  END IF;
  PERFORM net.http_post(
    url := accounting.app_url() || '/api/gst/queue',
    headers := jsonb_build_object('Content-Type', 'application/json', 'X-Einvoice-Key', k),
    body := '{}'::jsonb, timeout_milliseconds := 55000);
  RETURN true;
END;
$function$;

CREATE OR REPLACE FUNCTION einvoice.gst_srv_due(p_key text, p_limit integer DEFAULT 25)
 RETURNS jsonb
 LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
BEGIN
  PERFORM einvoice.require_server(p_key, NULL);
  RETURN (SELECT coalesce(jsonb_agg(jsonb_build_object('id', d.id, 'tenant_id', d.tenant_id)), '[]') FROM (
    SELECT d.id, d.tenant_id FROM einvoice.gst_documents d
    JOIN einvoice.gst_settings s ON s.tenant_id = d.tenant_id AND s.environment = d.environment AND s.enabled
    WHERE ((d.status IN ('queued', 'failed') AND d.next_attempt_at <= now()) OR (d.status = 'sending' AND d.claimed_at < now() - interval '2 minutes'))
      AND d.attempts < 40 AND NOT coalesce(demo.is_demo_tenant(d.tenant_id), false)
    ORDER BY d.next_attempt_at
    LIMIT greatest(1, least(coalesce(p_limit, 25), 100))) d);
END;
$function$;

CREATE OR REPLACE FUNCTION einvoice.gst_srv_claim(p_key text, p_tenant uuid, p_doc uuid)
 RETURNS jsonb
 LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  d einvoice.gst_documents;
BEGIN
  PERFORM einvoice.require_server(p_key, p_tenant);
  UPDATE einvoice.gst_documents SET status = 'sending', claimed_at = now(), attempts = attempts + 1, updated_at = now()
  WHERE id = p_doc AND tenant_id = p_tenant
    AND (status IN ('queued', 'failed', 'rejected') OR (status = 'sending' AND claimed_at < now() - interval '2 minutes'))
  RETURNING * INTO d;
  IF d.id IS NULL THEN RETURN NULL; END IF;
  RETURN einvoice.gst_doc_json(d);
END;
$function$;
