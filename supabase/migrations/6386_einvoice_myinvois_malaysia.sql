-- E-invoicing: MyInvois adapter (Malaysia), incl. consolidated e-invoice sources.
-- Migration 6386. Sibling of 6381 -- see that file's header for the full repo-parity explanation.
-- ALREADY LIVE, NOT APPLIED BY THIS CHANGE. Idempotent / safe no-op.
-- NOT A SUBMISSION WORKER: einvoice.my_kick below calls this app's own /api/myinvois/queue over
-- net.http_post; no MyInvois API is called from this schema, and no confirmed worker consumes it.
--
-- Functions reproduced in full: einvoice.my_overview, einvoice.my_kick, einvoice.my_srv_due,
-- einvoice.my_srv_claim, einvoice.my_doc_json (JSON-shaping helper the other three call).
-- einvoice.my_buyer_tin is also reproduced, since my_overview calls it directly.
--
-- Functions intentionally NOT reproduced (exist live, documented gap): einvoice.my_consolidate,
-- einvoice.my_consolidation_preview, einvoice.my_for_source, einvoice.my_invoice_queued (trigger),
-- einvoice.my_queue, einvoice.my_save_buyer, einvoice.my_save_item, einvoice.my_save_settings,
-- einvoice.my_save_tax_rate, einvoice.my_secret_name, einvoice.my_srv_context,
-- einvoice.my_srv_document, einvoice.my_srv_open, einvoice.my_srv_poll_claim,
-- einvoice.my_srv_put_secret, einvoice.my_srv_result, einvoice.my_srv_source.

CREATE TABLE IF NOT EXISTS einvoice.my_buyers (
  customer_id UUID NOT NULL,
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  tin TEXT,
  id_type TEXT,
  id_value TEXT,
  sst_number TEXT,
  address1 TEXT,
  postcode TEXT,
  city TEXT,
  state_code TEXT,
  country_code TEXT,
  phone TEXT,
  email TEXT,
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  PRIMARY KEY (customer_id)
);

ALTER TABLE einvoice.my_buyers ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS tenant_rows ON einvoice.my_buyers;
CREATE POLICY tenant_rows ON einvoice.my_buyers FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT tm.tenant_id FROM tenant_members tm WHERE tm.user_id = (SELECT auth.uid())));
DROP POLICY IF EXISTS access_view ON einvoice.my_buyers;
CREATE POLICY access_view ON einvoice.my_buyers FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT access.readable_tenants('einvoice.view'::text)));

CREATE TABLE IF NOT EXISTS einvoice.my_consolidated_sources (
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  environment TEXT NOT NULL,
  source_type TEXT NOT NULL,
  source_id UUID NOT NULL,
  document_id UUID NOT NULL,
  PRIMARY KEY (tenant_id, environment, source_type, source_id)
);

ALTER TABLE einvoice.my_consolidated_sources ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS tenant_rows ON einvoice.my_consolidated_sources;
CREATE POLICY tenant_rows ON einvoice.my_consolidated_sources FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT tm.tenant_id FROM tenant_members tm WHERE tm.user_id = (SELECT auth.uid())));
DROP POLICY IF EXISTS access_view ON einvoice.my_consolidated_sources;
CREATE POLICY access_view ON einvoice.my_consolidated_sources FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT access.readable_tenants('einvoice.view'::text)));

CREATE TABLE IF NOT EXISTS einvoice.my_documents (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  environment TEXT NOT NULL,
  doc_type TEXT NOT NULL,
  source_type TEXT NOT NULL,
  source_id UUID NOT NULL,
  period_start DATE,
  period_end DATE,
  number TEXT,
  customer_name TEXT,
  currency TEXT,
  total NUMERIC,
  tax NUMERIC,
  status TEXT NOT NULL DEFAULT 'queued',
  version TEXT,
  submission_uid TEXT,
  uuid TEXT,
  long_id TEXT,
  validation_link TEXT,
  doc_hash TEXT,
  payload JSONB,
  response JSONB,
  errors JSONB NOT NULL DEFAULT '[]'::jsonb,
  http_status INTEGER,
  attempts INTEGER NOT NULL DEFAULT 0,
  next_attempt_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  claimed_at TIMESTAMPTZ,
  submitted_at TIMESTAMPTZ,
  validated_at TIMESTAMPTZ,
  cancelled_at TIMESTAMPTZ,
  cancel_reason TEXT,
  created_by UUID,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE INDEX IF NOT EXISTS my_documents_tenant_idx ON einvoice.my_documents (tenant_id, status);

ALTER TABLE einvoice.my_documents ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS tenant_rows ON einvoice.my_documents;
CREATE POLICY tenant_rows ON einvoice.my_documents FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT tm.tenant_id FROM tenant_members tm WHERE tm.user_id = (SELECT auth.uid())));
DROP POLICY IF EXISTS access_view ON einvoice.my_documents;
CREATE POLICY access_view ON einvoice.my_documents FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT access.readable_tenants('einvoice.view'::text)));

CREATE TABLE IF NOT EXISTS einvoice.my_items (
  item_id UUID NOT NULL,
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  classification TEXT,
  unit_code TEXT,
  tariff_code TEXT,
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  PRIMARY KEY (item_id)
);

ALTER TABLE einvoice.my_items ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS tenant_rows ON einvoice.my_items;
CREATE POLICY tenant_rows ON einvoice.my_items FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT tm.tenant_id FROM tenant_members tm WHERE tm.user_id = (SELECT auth.uid())));
DROP POLICY IF EXISTS access_view ON einvoice.my_items;
CREATE POLICY access_view ON einvoice.my_items FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT access.readable_tenants('einvoice.view'::text)));

CREATE TABLE IF NOT EXISTS einvoice.my_settings (
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  environment TEXT NOT NULL DEFAULT 'sandbox',
  enabled BOOLEAN NOT NULL DEFAULT false,
  auto_submit BOOLEAN NOT NULL DEFAULT false,
  supplier_name TEXT,
  tin TEXT,
  id_type TEXT NOT NULL DEFAULT 'BRN',
  id_value TEXT,
  sst_number TEXT,
  ttx_number TEXT,
  msic_code TEXT,
  business_activity TEXT,
  address1 TEXT,
  address2 TEXT,
  address3 TEXT,
  postcode TEXT,
  city TEXT,
  state_code TEXT,
  country_code TEXT NOT NULL DEFAULT 'MYS',
  phone TEXT,
  email TEXT,
  default_classification TEXT NOT NULL DEFAULT '022',
  default_tax_type TEXT NOT NULL DEFAULT '06',
  default_unit TEXT NOT NULL DEFAULT 'C62',
  intermediary_tin TEXT,
  updated_by UUID,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  PRIMARY KEY (tenant_id)
);

ALTER TABLE einvoice.my_settings ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS tenant_rows ON einvoice.my_settings;
CREATE POLICY tenant_rows ON einvoice.my_settings FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT tm.tenant_id FROM tenant_members tm WHERE tm.user_id = (SELECT auth.uid())));
DROP POLICY IF EXISTS access_view ON einvoice.my_settings;
CREATE POLICY access_view ON einvoice.my_settings FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT access.readable_tenants('einvoice.view'::text)));

CREATE TABLE IF NOT EXISTS einvoice.my_tax_rates (
  tax_rate_id UUID NOT NULL,
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  tax_type TEXT NOT NULL,
  exemption_reason TEXT,
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  PRIMARY KEY (tax_rate_id)
);

ALTER TABLE einvoice.my_tax_rates ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS tenant_rows ON einvoice.my_tax_rates;
CREATE POLICY tenant_rows ON einvoice.my_tax_rates FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT tm.tenant_id FROM tenant_members tm WHERE tm.user_id = (SELECT auth.uid())));
DROP POLICY IF EXISTS access_view ON einvoice.my_tax_rates;
CREATE POLICY access_view ON einvoice.my_tax_rates FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT access.readable_tenants('einvoice.view'::text)));

CREATE OR REPLACE FUNCTION einvoice.my_doc_json(d einvoice.my_documents)
 RETURNS jsonb
 LANGUAGE sql STABLE SET search_path TO ''
AS $function$ SELECT jsonb_build_object('id', d.id, 'environment', d.environment, 'doc_type', d.doc_type, 'source_type', d.source_type,
  'source_id', d.source_id, 'period_start', d.period_start, 'period_end', d.period_end, 'number', d.number,
  'customer_name', d.customer_name, 'currency', d.currency, 'total', d.total, 'tax', d.tax, 'status', d.status, 'version', d.version,
  'submission_uid', d.submission_uid, 'uuid', d.uuid, 'long_id', d.long_id, 'validation_link', d.validation_link,
  'errors', d.errors, 'http_status', d.http_status, 'attempts', d.attempts, 'next_attempt_at', d.next_attempt_at,
  'submitted_at', d.submitted_at, 'validated_at', d.validated_at, 'cancelled_at', d.cancelled_at, 'cancel_reason', d.cancel_reason,
  'cancel_until', CASE WHEN d.status = 'valid' AND d.validated_at IS NOT NULL THEN d.validated_at + interval '72 hours' END,
  'created_at', d.created_at, 'updated_at', d.updated_at) $function$;

CREATE OR REPLACE FUNCTION einvoice.my_buyer_tin(p_tenant uuid, p_customer uuid)
 RETURNS text
 LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$ SELECT b.tin FROM einvoice.my_buyers b WHERE b.customer_id = p_customer AND b.tenant_id = p_tenant $function$;

CREATE OR REPLACE FUNCTION einvoice.my_overview(p_tenant uuid)
 RETURNS jsonb
 LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  s einvoice.my_settings;
  v_env text;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  SELECT * INTO s FROM einvoice.my_settings WHERE tenant_id = p_tenant;
  v_env := coalesce(s.environment, 'sandbox');
  RETURN jsonb_build_object(
    'role', (SELECT role FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = auth.uid() LIMIT 1),
    'is_demo', coalesce(demo.is_demo_tenant(p_tenant), false),
    'company', (SELECT name FROM public.tenants WHERE id = p_tenant),
    'settings', CASE WHEN s.tenant_id IS NOT NULL THEN to_jsonb(s) - 'updated_by' END,
    'credentials', jsonb_build_object(
      'sandbox', jsonb_build_object(
        'client', einvoice.has_secret(einvoice.my_secret_name(p_tenant, 'sandbox', 'client_id')) AND einvoice.has_secret(einvoice.my_secret_name(p_tenant, 'sandbox', 'client_secret')),
        'certificate', einvoice.has_secret(einvoice.my_secret_name(p_tenant, 'sandbox', 'cert')) AND einvoice.has_secret(einvoice.my_secret_name(p_tenant, 'sandbox', 'key'))),
      'production', jsonb_build_object(
        'client', einvoice.has_secret(einvoice.my_secret_name(p_tenant, 'production', 'client_id')) AND einvoice.has_secret(einvoice.my_secret_name(p_tenant, 'production', 'client_secret')),
        'certificate', einvoice.has_secret(einvoice.my_secret_name(p_tenant, 'production', 'cert')) AND einvoice.has_secret(einvoice.my_secret_name(p_tenant, 'production', 'key')))),
    'counts', (SELECT coalesce(jsonb_object_agg(st, n), '{}') FROM (
      SELECT status st, count(*) n FROM einvoice.my_documents WHERE tenant_id = p_tenant AND environment = v_env GROUP BY 1) c),
    'documents', (SELECT coalesce(jsonb_agg(einvoice.my_doc_json(d) ORDER BY d.created_at DESC), '[]') FROM (
      SELECT * FROM einvoice.my_documents WHERE tenant_id = p_tenant AND environment = v_env ORDER BY created_at DESC LIMIT 200) d),
    'pending', (SELECT coalesce(jsonb_agg(x ORDER BY x->>'date' DESC, x->>'number' DESC), '[]') FROM ((
      SELECT jsonb_build_object('source_type', 'invoice', 'source_id', i.id, 'number', i.invoice_number, 'customer', i.customer_name,
        'customer_id', i.customer_id, 'amount', i.amount, 'tax', i.tax_amount, 'currency', i.currency,
        'date', coalesce(i.invoice_date, i.created_at::date), 'buyer_tin', einvoice.my_buyer_tin(p_tenant, i.customer_id)) x
      FROM accounting.invoices i
      WHERE i.tenant_id = p_tenant AND coalesce(i.status, '') NOT IN ('draft', 'void', 'cancelled')
        AND NOT EXISTS (SELECT 1 FROM einvoice.my_documents d WHERE d.source_id = i.id AND d.environment = v_env AND d.status NOT IN ('cancelled'))
        AND NOT EXISTS (SELECT 1 FROM einvoice.my_consolidated_sources cs WHERE cs.source_id = i.id AND cs.environment = v_env)
      ORDER BY coalesce(i.invoice_date, i.created_at::date) DESC LIMIT 80)
      UNION ALL (
      SELECT jsonb_build_object('source_type', 'credit_note', 'source_id', cn.id, 'number', cn.credit_number, 'customer', i.customer_name,
        'customer_id', i.customer_id, 'amount', cn.amount, 'tax', cn.tax_amount, 'currency', i.currency, 'date', cn.credit_date,
        'buyer_tin', einvoice.my_buyer_tin(p_tenant, i.customer_id),
        'original_validated', EXISTS (SELECT 1 FROM einvoice.my_documents d WHERE d.source_id = i.id AND d.environment = v_env AND d.status = 'valid'))
      FROM accounting.credit_notes cn JOIN accounting.invoices i ON i.id = cn.invoice_id
      WHERE cn.tenant_id = p_tenant AND cn.voided_at IS NULL
        AND NOT EXISTS (SELECT 1 FROM einvoice.my_documents d WHERE d.source_id = cn.id AND d.environment = v_env AND d.status NOT IN ('cancelled'))
      ORDER BY cn.credit_date DESC LIMIT 40)) q),
    'tax_rates', (SELECT coalesce(jsonb_agg(jsonb_build_object('id', r.id, 'name', r.name, 'rate', r.rate, 'is_active', r.is_active,
        'tax_type', m.tax_type, 'exemption_reason', m.exemption_reason) ORDER BY r.name), '[]')
      FROM accounting.tax_rates r LEFT JOIN einvoice.my_tax_rates m ON m.tax_rate_id = r.id WHERE r.tenant_id = p_tenant),
    'customers', (SELECT coalesce(jsonb_agg(jsonb_build_object('id', c.id, 'name', c.name, 'tax_number', c.tax_number, 'address', c.address,
        'email', c.email, 'phone', c.phone, 'buyer', CASE WHEN b.customer_id IS NOT NULL THEN to_jsonb(b) - 'tenant_id' END) ORDER BY c.name), '[]')
      FROM accounting.customers c LEFT JOIN einvoice.my_buyers b ON b.customer_id = c.id
      WHERE c.tenant_id = p_tenant AND coalesce(c.is_active, true)),
    'items', (SELECT coalesce(jsonb_agg(jsonb_build_object('id', i.id, 'name', i.name, 'sku', i.sku, 'unit', i.unit,
        'classification', x.classification, 'unit_code', x.unit_code, 'tariff_code', x.tariff_code) ORDER BY i.name), '[]')
      FROM (SELECT * FROM inventory.items WHERE tenant_id = p_tenant ORDER BY name LIMIT 500) i LEFT JOIN einvoice.my_items x ON x.item_id = i.id));
END;
$function$;

CREATE OR REPLACE FUNCTION einvoice.my_kick()
 RETURNS boolean
 LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  k text := einvoice.get_secret('einvoice_server_key');
BEGIN
  IF k IS NULL OR NOT EXISTS (
    SELECT 1 FROM einvoice.my_documents d JOIN einvoice.my_settings s ON s.tenant_id = d.tenant_id AND s.environment = d.environment AND s.enabled
    WHERE ((d.status IN ('queued', 'failed', 'submitted') AND d.next_attempt_at <= now()) OR (d.status = 'sending' AND d.claimed_at < now() - interval '2 minutes'))
      AND d.attempts < 40 AND NOT coalesce(demo.is_demo_tenant(d.tenant_id), false)) THEN
    RETURN false;
  END IF;
  PERFORM net.http_post(
    url := accounting.app_url() || '/api/myinvois/queue',
    headers := jsonb_build_object('Content-Type', 'application/json', 'X-Einvoice-Key', k),
    body := '{}'::jsonb, timeout_milliseconds := 55000);
  RETURN true;
END;
$function$;

CREATE OR REPLACE FUNCTION einvoice.my_srv_due(p_key text, p_limit integer DEFAULT 25)
 RETURNS jsonb
 LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
BEGIN
  PERFORM einvoice.require_server(p_key, NULL);
  RETURN (SELECT coalesce(jsonb_agg(jsonb_build_object('id', d.id, 'tenant_id', d.tenant_id, 'status', d.status)), '[]') FROM (
    SELECT d.id, d.tenant_id, d.status FROM einvoice.my_documents d
    JOIN einvoice.my_settings s ON s.tenant_id = d.tenant_id AND s.environment = d.environment AND s.enabled
    WHERE ((d.status IN ('queued', 'failed', 'submitted') AND d.next_attempt_at <= now()) OR (d.status = 'sending' AND d.claimed_at < now() - interval '2 minutes'))
      AND d.attempts < 40
      AND NOT coalesce(demo.is_demo_tenant(d.tenant_id), false)
    ORDER BY d.status = 'submitted' DESC, d.next_attempt_at
    LIMIT greatest(1, least(coalesce(p_limit, 25), 100))) d);
END;
$function$;

CREATE OR REPLACE FUNCTION einvoice.my_srv_claim(p_key text, p_tenant uuid, p_doc uuid)
 RETURNS jsonb
 LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  d einvoice.my_documents;
BEGIN
  PERFORM einvoice.require_server(p_key, p_tenant);
  UPDATE einvoice.my_documents SET status = 'sending', claimed_at = now(), attempts = attempts + 1, updated_at = now(),
    submission_uid = CASE WHEN status IN ('rejected', 'invalid') THEN NULL ELSE submission_uid END,
    uuid = CASE WHEN status IN ('rejected', 'invalid') THEN NULL ELSE uuid END,
    long_id = CASE WHEN status IN ('rejected', 'invalid') THEN NULL ELSE long_id END
  WHERE id = p_doc AND tenant_id = p_tenant
    AND (status IN ('queued', 'failed', 'rejected', 'invalid') OR (status = 'sending' AND claimed_at < now() - interval '2 minutes'))
  RETURNING * INTO d;
  IF d.id IS NULL THEN RETURN NULL; END IF;
  RETURN einvoice.my_doc_json(d) || jsonb_build_object('submission_uid', d.submission_uid);
END;
$function$;
