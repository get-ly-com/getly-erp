-- E-invoicing: KSeF adapter (Poland).
-- Migration 6385. Sibling of 6381 -- see that file's header for the full repo-parity explanation.
-- ALREADY LIVE, NOT APPLIED BY THIS CHANGE. Idempotent / safe no-op.
-- NOT A SUBMISSION WORKER: einvoice.ksef_kick below calls this app's own
-- /api/einvoice/ksef-queue over net.http_post; no KSeF API is called from this schema, and no
-- confirmed worker consumes the queue.
--
-- Functions reproduced in full: einvoice.ksef_overview, einvoice.ksef_kick,
-- einvoice.srv_ksef_due, einvoice.srv_ksef_claim.
--
-- Functions intentionally NOT reproduced (exist live, documented gap): einvoice.ksef_disconnect,
-- einvoice.ksef_document, einvoice.ksef_save_settings, einvoice.ksef_secret_name,
-- einvoice.srv_ksef_checked, einvoice.srv_ksef_claim_upo, einvoice.srv_ksef_context,
-- einvoice.srv_ksef_reserve, einvoice.srv_ksef_result, einvoice.srv_ksef_set_token,
-- einvoice.srv_ksef_source.

CREATE TABLE IF NOT EXISTS einvoice.ksef_documents (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  environment TEXT NOT NULL,
  source_type TEXT NOT NULL,
  source_id UUID NOT NULL,
  kind TEXT NOT NULL,
  number TEXT NOT NULL,
  customer_name TEXT,
  issue_date DATE,
  currency TEXT,
  total_net NUMERIC,
  total_vat NUMERIC,
  total NUMERIC,
  xml TEXT NOT NULL,
  invoice_hash TEXT,
  status TEXT NOT NULL DEFAULT 'queued',
  session_ref TEXT,
  invoice_ref TEXT,
  ksef_number TEXT,
  acquired_at TIMESTAMPTZ,
  upo_xml TEXT,
  status_code INTEGER,
  message TEXT,
  errors JSONB NOT NULL DEFAULT '[]'::jsonb,
  response JSONB,
  attempts INTEGER NOT NULL DEFAULT 0,
  next_attempt_at TIMESTAMPTZ,
  claimed_at TIMESTAMPTZ,
  sent_at TIMESTAMPTZ,
  created_by UUID DEFAULT auth.uid(),
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE INDEX IF NOT EXISTS ksef_documents_tenant_idx ON einvoice.ksef_documents (tenant_id, status);

ALTER TABLE einvoice.ksef_documents ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS tenant_rows ON einvoice.ksef_documents;
CREATE POLICY tenant_rows ON einvoice.ksef_documents FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT tm.tenant_id FROM tenant_members tm WHERE tm.user_id = (SELECT auth.uid())));
DROP POLICY IF EXISTS access_view ON einvoice.ksef_documents;
CREATE POLICY access_view ON einvoice.ksef_documents FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT access.readable_tenants('einvoice.view'::text)));

CREATE TABLE IF NOT EXISTS einvoice.ksef_settings (
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  environment TEXT NOT NULL DEFAULT 'test',
  nip TEXT NOT NULL,
  seller_name TEXT NOT NULL,
  address_l1 TEXT NOT NULL,
  address_l2 TEXT,
  email TEXT,
  phone TEXT,
  bank_account TEXT,
  token_hint JSONB NOT NULL DEFAULT '{}'::jsonb,
  last_checked_at TIMESTAMPTZ,
  last_error TEXT,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  PRIMARY KEY (tenant_id)
);

ALTER TABLE einvoice.ksef_settings ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS tenant_rows ON einvoice.ksef_settings;
CREATE POLICY tenant_rows ON einvoice.ksef_settings FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT tm.tenant_id FROM tenant_members tm WHERE tm.user_id = (SELECT auth.uid())));
DROP POLICY IF EXISTS access_view ON einvoice.ksef_settings;
CREATE POLICY access_view ON einvoice.ksef_settings FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT access.readable_tenants('einvoice.view'::text)));

CREATE OR REPLACE FUNCTION einvoice.ksef_overview(p_tenant uuid)
 RETURNS json
 LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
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
$function$;

CREATE OR REPLACE FUNCTION einvoice.ksef_kick()
 RETURNS boolean
 LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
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
$function$;

CREATE OR REPLACE FUNCTION einvoice.srv_ksef_due(p_key text, p_limit integer)
 RETURNS json
 LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
BEGIN
  PERFORM einvoice.require_server(p_key, NULL);
  RETURN coalesce((SELECT json_agg(json_build_object('id', d.id, 'tenant_id', d.tenant_id)) FROM (
    SELECT d.id, d.tenant_id FROM einvoice.ksef_documents d
    WHERE ((d.status IN ('queued', 'failed', 'processing') AND d.next_attempt_at <= now())
        OR (d.status = 'sending' AND d.claimed_at < now() - interval '3 minutes')
        OR (d.status = 'accepted' AND d.upo_xml IS NULL AND d.updated_at < now() - interval '2 minutes' AND d.updated_at > now() - interval '3 days'))
      AND (d.environment = 'test' OR NOT coalesce(demo.is_demo_tenant(d.tenant_id), false))
    ORDER BY d.next_attempt_at NULLS LAST
    LIMIT least(greatest(coalesce(p_limit, 25), 1), 100)) d), '[]'::json);
END;
$function$;

CREATE OR REPLACE FUNCTION einvoice.srv_ksef_claim(p_key text, p_tenant uuid, p_doc uuid)
 RETURNS json
 LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE d einvoice.ksef_documents;
BEGIN
  PERFORM einvoice.require_server(p_key, p_tenant);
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
$function$;
