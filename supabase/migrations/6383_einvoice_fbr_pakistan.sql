-- E-invoicing: FBR Digital Invoicing + POS adapter (Pakistan).
-- Migration 6383. Sibling of 6381 -- see that file's header for the full repo-parity explanation.
-- ALREADY LIVE, NOT APPLIED BY THIS CHANGE. Idempotent / safe no-op.
-- NOT A SUBMISSION WORKER: einvoice.fbr_kick below calls this app's own /api/fbr/queue over
-- net.http_post; no FBR API is called from this schema, and no confirmed worker consumes the queue.
--
-- Functions reproduced in full: einvoice.fbr_overview, einvoice.fbr_kick, einvoice.fbr_srv_due,
-- einvoice.fbr_srv_claim, einvoice.fbr_doc_json (small JSON-shaping helper the other three call).
--
-- Functions intentionally NOT reproduced (exist live, documented gap): einvoice.fbr_for_source,
-- einvoice.fbr_invoice_queued (trigger), einvoice.fbr_list, einvoice.fbr_masters,
-- einvoice.fbr_order_queued (trigger), einvoice.fbr_queue, einvoice.fbr_role,
-- einvoice.fbr_save_buyer, einvoice.fbr_save_item, einvoice.fbr_save_settings,
-- einvoice.fbr_secret_name, einvoice.fbr_srv_context, einvoice.fbr_srv_open,
-- einvoice.fbr_srv_put_token, einvoice.fbr_srv_result, einvoice.fbr_srv_source.

CREATE TABLE IF NOT EXISTS einvoice.fbr_buyers (
  customer_id UUID NOT NULL,
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  registration TEXT NOT NULL DEFAULT 'Unregistered',
  ntn_cnic TEXT,
  province TEXT,
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  PRIMARY KEY (customer_id)
);

ALTER TABLE einvoice.fbr_buyers ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS tenant_rows ON einvoice.fbr_buyers;
CREATE POLICY tenant_rows ON einvoice.fbr_buyers FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT tm.tenant_id FROM tenant_members tm WHERE tm.user_id = (SELECT auth.uid())));
DROP POLICY IF EXISTS access_view ON einvoice.fbr_buyers;
CREATE POLICY access_view ON einvoice.fbr_buyers FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT access.readable_tenants('einvoice.view'::text)));

CREATE TABLE IF NOT EXISTS einvoice.fbr_documents (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  kind TEXT NOT NULL,
  environment TEXT NOT NULL,
  source_type TEXT NOT NULL,
  source_id UUID NOT NULL,
  number TEXT,
  customer_name TEXT,
  total NUMERIC,
  tax NUMERIC,
  status TEXT NOT NULL DEFAULT 'queued',
  fbr_number TEXT,
  fbr_date TEXT,
  payload JSONB,
  response JSONB,
  errors JSONB NOT NULL DEFAULT '[]'::jsonb,
  http_status INTEGER,
  attempts INTEGER NOT NULL DEFAULT 0,
  next_attempt_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  claimed_at TIMESTAMPTZ,
  submitted_at TIMESTAMPTZ,
  created_by UUID,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE INDEX IF NOT EXISTS fbr_documents_tenant_idx ON einvoice.fbr_documents (tenant_id, status);

ALTER TABLE einvoice.fbr_documents ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS tenant_rows ON einvoice.fbr_documents;
CREATE POLICY tenant_rows ON einvoice.fbr_documents FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT tm.tenant_id FROM tenant_members tm WHERE tm.user_id = (SELECT auth.uid())));
DROP POLICY IF EXISTS access_view ON einvoice.fbr_documents;
CREATE POLICY access_view ON einvoice.fbr_documents FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT access.readable_tenants('einvoice.view'::text)));

CREATE TABLE IF NOT EXISTS einvoice.fbr_items (
  item_id UUID NOT NULL,
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  hs_code TEXT,
  uom TEXT,
  sale_type TEXT,
  sro_schedule_no TEXT,
  sro_item_serial_no TEXT,
  fixed_value NUMERIC,
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  PRIMARY KEY (item_id)
);

ALTER TABLE einvoice.fbr_items ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS tenant_rows ON einvoice.fbr_items;
CREATE POLICY tenant_rows ON einvoice.fbr_items FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT tm.tenant_id FROM tenant_members tm WHERE tm.user_id = (SELECT auth.uid())));
DROP POLICY IF EXISTS access_view ON einvoice.fbr_items;
CREATE POLICY access_view ON einvoice.fbr_items FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT access.readable_tenants('einvoice.view'::text)));

CREATE TABLE IF NOT EXISTS einvoice.fbr_settings (
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  environment TEXT NOT NULL DEFAULT 'sandbox',
  di_enabled BOOLEAN NOT NULL DEFAULT false,
  di_auto BOOLEAN NOT NULL DEFAULT false,
  pos_enabled BOOLEAN NOT NULL DEFAULT false,
  seller_ntn TEXT,
  seller_strn TEXT,
  business_name TEXT,
  province TEXT,
  address TEXT,
  default_scenario TEXT,
  default_hs_code TEXT,
  default_uom TEXT,
  default_sale_type TEXT,
  pos_id TEXT,
  pos_fee BOOLEAN NOT NULL DEFAULT false,
  updated_by UUID,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  PRIMARY KEY (tenant_id)
);

ALTER TABLE einvoice.fbr_settings ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS tenant_rows ON einvoice.fbr_settings;
CREATE POLICY tenant_rows ON einvoice.fbr_settings FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT tm.tenant_id FROM tenant_members tm WHERE tm.user_id = (SELECT auth.uid())));
DROP POLICY IF EXISTS access_view ON einvoice.fbr_settings;
CREATE POLICY access_view ON einvoice.fbr_settings FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT access.readable_tenants('einvoice.view'::text)));

CREATE OR REPLACE FUNCTION einvoice.fbr_doc_json(d einvoice.fbr_documents)
 RETURNS jsonb
 LANGUAGE sql STABLE SET search_path TO ''
AS $function$ SELECT jsonb_build_object('id', d.id, 'kind', d.kind, 'environment', d.environment, 'source_type', d.source_type,
  'source_id', d.source_id, 'number', d.number, 'customer_name', d.customer_name, 'total', d.total, 'tax', d.tax,
  'status', d.status, 'fbr_number', d.fbr_number, 'fbr_date', d.fbr_date, 'errors', d.errors, 'http_status', d.http_status,
  'attempts', d.attempts, 'next_attempt_at', d.next_attempt_at, 'submitted_at', d.submitted_at, 'created_at', d.created_at,
  'updated_at', d.updated_at) $function$;

CREATE OR REPLACE FUNCTION einvoice.fbr_overview(p_tenant uuid)
 RETURNS jsonb
 LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  s einvoice.fbr_settings;
  v_env text;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  SELECT * INTO s FROM einvoice.fbr_settings WHERE tenant_id = p_tenant;
  v_env := coalesce(s.environment, 'sandbox');
  RETURN jsonb_build_object(
    'role', einvoice.fbr_role(p_tenant),
    'is_demo', coalesce(demo.is_demo_tenant(p_tenant), false),
    'settings', CASE WHEN s.tenant_id IS NOT NULL THEN to_jsonb(s) - 'updated_by' END,
    'tokens', jsonb_build_object(
      'di_sandbox', einvoice.has_secret(einvoice.fbr_secret_name(p_tenant, 'sandbox', 'di')),
      'di_production', einvoice.has_secret(einvoice.fbr_secret_name(p_tenant, 'production', 'di')),
      'pos_sandbox', einvoice.has_secret(einvoice.fbr_secret_name(p_tenant, 'sandbox', 'pos')),
      'pos_production', einvoice.has_secret(einvoice.fbr_secret_name(p_tenant, 'production', 'pos'))),
    'counts', (SELECT coalesce(jsonb_object_agg(k || ':' || st, n), '{}') FROM (
      SELECT kind k, status st, count(*) n FROM einvoice.fbr_documents
      WHERE tenant_id = p_tenant AND environment = v_env GROUP BY 1, 2) c),
    'invoices', (SELECT coalesce(jsonb_agg(x ORDER BY x->>'date' DESC, x->>'number' DESC), '[]') FROM (
      SELECT jsonb_build_object('id', i.id, 'number', i.invoice_number, 'customer', i.customer_name, 'amount', i.amount,
        'tax', i.tax_amount, 'currency', i.currency, 'date', coalesce(i.invoice_date, i.created_at::date),
        'fbr_status', d.status, 'fbr_number', d.fbr_number) x
      FROM accounting.invoices i
      LEFT JOIN einvoice.fbr_documents d ON d.source_id = i.id AND d.kind = 'di' AND d.environment = v_env
      WHERE i.tenant_id = p_tenant AND coalesce(i.status, '') NOT IN ('draft', 'void', 'cancelled')
      ORDER BY coalesce(i.invoice_date, i.created_at::date) DESC LIMIT 60) q));
END;
$function$;

CREATE OR REPLACE FUNCTION einvoice.fbr_kick()
 RETURNS boolean
 LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  k text := einvoice.get_secret('einvoice_server_key');
BEGIN
  IF k IS NULL OR NOT EXISTS (
    SELECT 1 FROM einvoice.fbr_documents d JOIN einvoice.fbr_settings s ON s.tenant_id = d.tenant_id AND s.environment = d.environment
    WHERE ((d.status IN ('queued', 'failed') AND d.next_attempt_at <= now()) OR (d.status = 'sending' AND d.claimed_at < now() - interval '2 minutes'))
      AND ((d.kind = 'pos' AND s.pos_enabled) OR (d.kind = 'di' AND s.di_enabled)) AND d.attempts < 40
      AND NOT coalesce(demo.is_demo_tenant(d.tenant_id), false)) THEN
    RETURN false;
  END IF;
  PERFORM net.http_post(
    url := accounting.app_url() || '/api/fbr/queue',
    headers := jsonb_build_object('Content-Type', 'application/json', 'X-Einvoice-Key', k),
    body := '{}'::jsonb, timeout_milliseconds := 55000);
  RETURN true;
END;
$function$;

CREATE OR REPLACE FUNCTION einvoice.fbr_srv_due(p_key text, p_limit integer DEFAULT 25)
 RETURNS jsonb
 LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
BEGIN
  PERFORM einvoice.require_server(p_key, NULL);
  RETURN (SELECT coalesce(jsonb_agg(jsonb_build_object('id', d.id, 'tenant_id', d.tenant_id, 'kind', d.kind)), '[]') FROM (
    SELECT d.id, d.tenant_id, d.kind FROM einvoice.fbr_documents d
    JOIN einvoice.fbr_settings s ON s.tenant_id = d.tenant_id AND s.environment = d.environment
    WHERE ((d.status IN ('queued', 'failed') AND d.next_attempt_at <= now()) OR (d.status = 'sending' AND d.claimed_at < now() - interval '2 minutes'))
      AND ((d.kind = 'pos' AND s.pos_enabled) OR (d.kind = 'di' AND s.di_enabled))
      AND d.attempts < 40
      AND NOT coalesce(demo.is_demo_tenant(d.tenant_id), false)
    ORDER BY d.kind = 'pos' DESC, d.next_attempt_at
    LIMIT greatest(1, least(coalesce(p_limit, 25), 100))) d);
END;
$function$;

CREATE OR REPLACE FUNCTION einvoice.fbr_srv_claim(p_key text, p_tenant uuid, p_doc uuid)
 RETURNS jsonb
 LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  d einvoice.fbr_documents;
BEGIN
  PERFORM einvoice.require_server(p_key, p_tenant);
  UPDATE einvoice.fbr_documents SET status = 'sending', claimed_at = now(), attempts = attempts + 1, updated_at = now()
  WHERE id = p_doc AND tenant_id = p_tenant
    AND (status IN ('queued', 'failed', 'valid', 'rejected') OR (status = 'sending' AND claimed_at < now() - interval '2 minutes'))
  RETURNING * INTO d;
  IF d.id IS NULL THEN RETURN NULL; END IF;
  RETURN to_jsonb(d);
END;
$function$;
