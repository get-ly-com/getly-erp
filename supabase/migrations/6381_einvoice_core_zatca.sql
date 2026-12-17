-- E-invoicing core schema (ZATCA/Saudi Arabia adapter + shared cross-scheme tables).
-- Migration 6381.
--
-- ALREADY LIVE: the entire `einvoice` schema (46 tables, ~230 functions across 11 country
-- tax-authority adapters plus two generic frameworks) was applied directly to production
-- (project tgnlwebvbuppafytztym) outside version control -- no migration file anywhere in this
-- repo's git history defines any of it. A cross-adapter dashboard built on top of this schema
-- (einvoice.compliance_dashboard, migration 6350, already applied and already wired into
-- backend/services/accounting-service/einvoice-compliance.js) exists; this file and its siblings
-- (6382-6388) reconcile the underlying schema itself, following the same repo-parity pattern as
-- 6353 (segments), 6356 (payroll tax), 6360 (garnishments), 6361 (career pathing) and 6363
-- (equity): every statement is idempotent (CREATE ... IF NOT EXISTS / CREATE OR REPLACE /
-- DROP POLICY IF EXISTS + CREATE POLICY), so running this file against the live database is a
-- safe no-op. Nothing in this file is being applied by this change; it is written so that running
-- it against a FRESH database would recreate the real live shape.
--
-- NOT A SUBMISSION WORKER. Same honest framing as migration 6357 (tax-authority-connectors):
-- no code anywhere in this repo calls a real ZATCA (or any other tax authority) API. The
-- `einvoice.kick_queue` function below calls `net.http_post` against this app's own
-- `/api/einvoice/queue` endpoint -- it is retry/queue plumbing, not a government integration, and
-- there is no cron/worker on the live project that is confirmed to actually consume that queue.
-- Reproducing it here documents the shape of what's live, not a claim that e-invoices are being
-- filed with any tax authority.
--
-- This file covers the SAUDI ZATCA adapter (einvoice.documents / einvoice.profiles, the oldest
-- and most complete adapter) plus the schema objects shared across every other country adapter in
-- 6382-6388: einvoice.schemes (the registry row each other adapter's UI reads), einvoice.buyers
-- (generic Peppol-style buyer fields reused by several adapters), einvoice.tax_categories /
-- einvoice.tax_settings (tax-category-to-VAT-code mapping used by category_of()),
-- einvoice.tax_returns (period VAT/GST return drafting+filing log), einvoice.events (per-document
-- audit trail), einvoice.imports (ZATCA-cleared documents imported from a third party such as
-- InvoiceQ) and einvoice.zatca_go_live (Saudi Phase 2 go-live wave tracking).
--
-- Functions reproduced in full here because compliance_dashboard (6350) selects directly from
-- einvoice.documents, or because other adapters' SECURITY DEFINER functions call them:
--   einvoice.require_viewer, einvoice.require_server -- the auth gate every other srv_* /
--     *_overview function in 6381-6388 calls first.
--   einvoice.get_secret, einvoice.has_secret, einvoice.put_secret, einvoice.secret_name -- the
--     vault wrapper every adapter's own *_secret_name helper is built on.
--   einvoice.category_of -- VAT category/rate lookup used by einvoice.srv_source.
--   einvoice.overview, einvoice.kick_queue, einvoice.srv_due, einvoice.srv_claim,
--     einvoice.srv_result, einvoice.srv_source, einvoice.block_reissue -- the ZATCA
--     documents queue/claim/result cycle and its one BEFORE INSERT guard trigger function.
--
-- Functions intentionally NOT reproduced (exist live, left as a documented gap rather than
-- silently lost -- mostly ZATCA-specific XML/UBL/compliance-API logic or tax-return filing detail
-- that compliance_dashboard does not depend on):
--   einvoice.document_detail, einvoice.save_buyer, einvoice.save_profile,
--   einvoice.save_tax_category, einvoice.save_tax_settings, einvoice.tax_overview,
--   einvoice.tax_checks, einvoice.create_tax_return, einvoice.preview_tax_return,
--   einvoice.save_tax_return, einvoice.file_tax_return, einvoice.delete_tax_return,
--   einvoice.tax_return, einvoice.zatca_readiness, einvoice.zatca_save_go_live,
--   einvoice.import_zatca, einvoice.imports_list, einvoice.first_pih,
--   einvoice.inbound_receiver_guard, einvoice.srv_reserve, einvoice.srv_release,
--   einvoice.srv_signed, einvoice.srv_onboarding, einvoice.norm_party_id,
--   einvoice.party_id_forms, einvoice.party_forms.
--
-- RLS: every table below is SELECT-only for tenant members (via the shared `tenant_rows` +
-- `access.readable_tenants('einvoice.view')` pattern used across every einvoice table live).
-- All writes go through the SECURITY DEFINER functions above, never through a client-facing
-- INSERT/UPDATE/DELETE policy -- that matches what's live today (no write policy exists on any
-- einvoice table in production).

CREATE SCHEMA IF NOT EXISTS einvoice;

-- 1. Scheme registry: one row per tax-authority scheme, read by every adapter's overview UI.
CREATE TABLE IF NOT EXISTS einvoice.schemes (
  code TEXT PRIMARY KEY,
  country TEXT NOT NULL,
  country_name TEXT NOT NULL,
  name TEXT NOT NULL,
  authority TEXT NOT NULL,
  status TEXT NOT NULL,
  adapter TEXT,
  note TEXT NOT NULL,
  sort INTEGER NOT NULL
);

ALTER TABLE einvoice.schemes ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS everyone ON einvoice.schemes;
CREATE POLICY everyone ON einvoice.schemes FOR SELECT TO authenticated USING (true);

-- 2. ZATCA seller profile: one row per tenant per scheme/environment (CSID lifecycle, ICV chain).
CREATE TABLE IF NOT EXISTS einvoice.profiles (
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  scheme TEXT NOT NULL DEFAULT 'zatca',
  environment TEXT NOT NULL DEFAULT 'developer',
  status TEXT NOT NULL DEFAULT 'not_started',
  seller_name TEXT NOT NULL,
  seller_name_ar TEXT,
  vat_number TEXT NOT NULL,
  seller_id TEXT,
  seller_id_scheme TEXT NOT NULL DEFAULT 'CRN',
  street TEXT NOT NULL,
  street_ar TEXT,
  building TEXT NOT NULL,
  plot TEXT,
  district TEXT NOT NULL,
  district_ar TEXT,
  city TEXT NOT NULL,
  city_ar TEXT,
  postal_code TEXT NOT NULL,
  region TEXT,
  branch_name TEXT NOT NULL DEFAULT 'Main branch',
  industry TEXT NOT NULL DEFAULT 'Trading',
  location TEXT,
  invoice_types TEXT NOT NULL DEFAULT '1100',
  start_date DATE NOT NULL DEFAULT CURRENT_DATE,
  egs_serial TEXT,
  compliance_request_id TEXT,
  compliance_cert TEXT,
  compliance_checks JSONB,
  production_request_id TEXT,
  production_cert TEXT,
  cert_expires_at TIMESTAMPTZ,
  activated_at TIMESTAMPTZ,
  icv BIGINT NOT NULL DEFAULT 0,
  last_hash TEXT NOT NULL DEFAULT 'NWZlY2ViNjZmZmM4NmYzOGQ5NTI3ODZjNmQ2OTZjNzljMmRiYzIzOWRkNGU5MWI0NjcyOWQ3M2EyN2ZiNTdlOQ==',
  lease_until TIMESTAMPTZ,
  lease_doc UUID,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  PRIMARY KEY (tenant_id, scheme)
);

ALTER TABLE einvoice.profiles ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS tenant_rows ON einvoice.profiles;
CREATE POLICY tenant_rows ON einvoice.profiles FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT tenant_members.tenant_id FROM tenant_members WHERE tenant_members.user_id = (SELECT auth.uid())));
DROP POLICY IF EXISTS access_view ON einvoice.profiles;
CREATE POLICY access_view ON einvoice.profiles FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT access.readable_tenants('einvoice.view'::text)));

-- 3. Generic buyer fields (Peppol-style), one row per customer, reused by several adapters.
CREATE TABLE IF NOT EXISTS einvoice.buyers (
  customer_id UUID NOT NULL,
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  vat_number TEXT,
  other_id TEXT,
  other_id_scheme TEXT,
  name_ar TEXT,
  street TEXT,
  building TEXT,
  district TEXT,
  city TEXT,
  postal_code TEXT,
  country TEXT NOT NULL DEFAULT 'SA',
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  buyer_reference TEXT,
  endpoint_id TEXT,
  vat_treatment TEXT,
  PRIMARY KEY (customer_id)
);

ALTER TABLE einvoice.buyers ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS tenant_rows ON einvoice.buyers;
CREATE POLICY tenant_rows ON einvoice.buyers FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT tenant_members.tenant_id FROM tenant_members WHERE tenant_members.user_id = (SELECT auth.uid())));
DROP POLICY IF EXISTS access_view ON einvoice.buyers;
CREATE POLICY access_view ON einvoice.buyers FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT access.readable_tenants('einvoice.view'::text)));

-- 4. ZATCA documents: the queue + claim + result cycle for invoices/credit notes/debit notes.
CREATE TABLE IF NOT EXISTS einvoice.documents (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  scheme TEXT NOT NULL DEFAULT 'zatca',
  environment TEXT NOT NULL,
  source_type TEXT NOT NULL,
  source_id UUID NOT NULL,
  doc_kind TEXT NOT NULL,
  flow TEXT NOT NULL,
  number TEXT NOT NULL,
  billing_reference TEXT,
  original_id UUID,
  customer_name TEXT,
  icv BIGINT NOT NULL,
  uuid UUID NOT NULL DEFAULT gen_random_uuid(),
  issue_at TIMESTAMPTZ NOT NULL,
  report_by TIMESTAMPTZ,
  previous_hash TEXT NOT NULL,
  invoice_hash TEXT,
  signed_xml TEXT,
  cleared_xml TEXT,
  qr TEXT,
  currency TEXT,
  total_excl NUMERIC,
  vat_total NUMERIC,
  total_incl NUMERIC,
  status TEXT NOT NULL DEFAULT 'signing',
  zatca_status TEXT,
  http_status INTEGER,
  warnings JSONB NOT NULL DEFAULT '[]'::jsonb,
  errors JSONB NOT NULL DEFAULT '[]'::jsonb,
  response JSONB,
  attempts INTEGER NOT NULL DEFAULT 0,
  next_attempt_at TIMESTAMPTZ,
  claimed_at TIMESTAMPTZ,
  submitted_at TIMESTAMPTZ,
  created_by UUID,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE INDEX IF NOT EXISTS documents_tenant_idx ON einvoice.documents (tenant_id, status);

ALTER TABLE einvoice.documents ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS tenant_rows ON einvoice.documents;
CREATE POLICY tenant_rows ON einvoice.documents FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT tenant_members.tenant_id FROM tenant_members WHERE tenant_members.user_id = (SELECT auth.uid())));
DROP POLICY IF EXISTS access_view ON einvoice.documents;
CREATE POLICY access_view ON einvoice.documents FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT access.readable_tenants('einvoice.view'::text)));

-- 5. Per-document audit trail (one row per queue/submit/result step).
CREATE TABLE IF NOT EXISTS einvoice.events (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  document_id UUID,
  step TEXT NOT NULL,
  ok BOOLEAN NOT NULL,
  message TEXT NOT NULL,
  detail JSONB,
  created_by UUID,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE INDEX IF NOT EXISTS events_tenant_idx ON einvoice.events (tenant_id, created_at DESC);

ALTER TABLE einvoice.events ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS tenant_rows ON einvoice.events;
CREATE POLICY tenant_rows ON einvoice.events FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT tenant_members.tenant_id FROM tenant_members WHERE tenant_members.user_id = (SELECT auth.uid())));
DROP POLICY IF EXISTS access_view ON einvoice.events;
CREATE POLICY access_view ON einvoice.events FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT access.readable_tenants('einvoice.view'::text)));

-- 6. Documents cleared with ZATCA through a third party (e.g. InvoiceQ) and imported for record.
CREATE TABLE IF NOT EXISTS einvoice.imports (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  provider TEXT NOT NULL,
  zatca_uuid UUID NOT NULL,
  doc_kind TEXT NOT NULL,
  flow TEXT,
  number TEXT NOT NULL,
  issue_date DATE NOT NULL,
  buyer_name TEXT,
  buyer_vat TEXT,
  currency TEXT NOT NULL,
  total_excl NUMERIC NOT NULL,
  vat_total NUMERIC NOT NULL,
  total_incl NUMERIC NOT NULL,
  qr TEXT,
  xml TEXT,
  invoice_id UUID,
  credit_note_id UUID,
  created_by UUID,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

ALTER TABLE einvoice.imports ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS tenant_rows ON einvoice.imports;
CREATE POLICY tenant_rows ON einvoice.imports FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT tenant_members.tenant_id FROM tenant_members WHERE tenant_members.user_id = (SELECT auth.uid())));
DROP POLICY IF EXISTS access_view ON einvoice.imports;
CREATE POLICY access_view ON einvoice.imports FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT access.readable_tenants('einvoice.view'::text)));

-- 7. Tax-category -> VAT-code mapping (used by category_of() for ZATCA's category/exemption codes).
CREATE TABLE IF NOT EXISTS einvoice.tax_categories (
  tax_rate_id UUID NOT NULL,
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  category TEXT NOT NULL,
  exemption_code TEXT,
  exemption_reason TEXT,
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  PRIMARY KEY (tax_rate_id)
);

ALTER TABLE einvoice.tax_categories ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS tenant_rows ON einvoice.tax_categories;
CREATE POLICY tenant_rows ON einvoice.tax_categories FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT tenant_members.tenant_id FROM tenant_members WHERE tenant_members.user_id = (SELECT auth.uid())));
DROP POLICY IF EXISTS access_view ON einvoice.tax_categories;
CREATE POLICY access_view ON einvoice.tax_categories FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT access.readable_tenants('einvoice.view'::text)));

-- 8. Per-tenant default VAT treatment for untaxed sales/purchases, plus the exchange-rate-to-SAR used
--    by einvoice.srv_source when converting foreign-currency invoices for ZATCA.
CREATE TABLE IF NOT EXISTS einvoice.tax_settings (
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  untaxed_sales TEXT NOT NULL DEFAULT 'O',
  untaxed_purchases TEXT NOT NULL DEFAULT 'O',
  sar_rate NUMERIC,
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  PRIMARY KEY (tenant_id)
);

ALTER TABLE einvoice.tax_settings ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS tenant_rows ON einvoice.tax_settings;
CREATE POLICY tenant_rows ON einvoice.tax_settings FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT tenant_members.tenant_id FROM tenant_members WHERE tenant_members.user_id = (SELECT auth.uid())));
DROP POLICY IF EXISTS access_view ON einvoice.tax_settings;
CREATE POLICY access_view ON einvoice.tax_settings FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT access.readable_tenants('einvoice.view'::text)));

-- 9. Period VAT/GST return drafting + filing log (layout-agnostic; which layout is a settings value).
CREATE TABLE IF NOT EXISTS einvoice.tax_returns (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  layout TEXT NOT NULL,
  period_from DATE NOT NULL,
  period_to DATE NOT NULL,
  status TEXT NOT NULL DEFAULT 'draft',
  corrections NUMERIC NOT NULL DEFAULT 0,
  credit_carried NUMERIC NOT NULL DEFAULT 0,
  notes TEXT,
  filed_on DATE,
  filed_reference TEXT,
  filed_by UUID,
  filed_snapshot JSONB,
  created_by UUID,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

ALTER TABLE einvoice.tax_returns ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS tenant_rows ON einvoice.tax_returns;
CREATE POLICY tenant_rows ON einvoice.tax_returns FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT tenant_members.tenant_id FROM tenant_members WHERE tenant_members.user_id = (SELECT auth.uid())));
DROP POLICY IF EXISTS access_view ON einvoice.tax_returns;
CREATE POLICY access_view ON einvoice.tax_returns FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT access.readable_tenants('einvoice.view'::text)));

-- 10. Saudi Phase 2 ("integration phase") go-live wave + revenue-threshold notification tracking.
CREATE TABLE IF NOT EXISTS einvoice.zatca_go_live (
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  revenue JSONB NOT NULL DEFAULT '{}'::jsonb,
  notified_wave INTEGER,
  notified_deadline DATE,
  updated_by UUID,
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  PRIMARY KEY (tenant_id)
);

ALTER TABLE einvoice.zatca_go_live ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS tenant_rows ON einvoice.zatca_go_live;
CREATE POLICY tenant_rows ON einvoice.zatca_go_live FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT tenant_members.tenant_id FROM tenant_members WHERE tenant_members.user_id = (SELECT auth.uid())));
DROP POLICY IF EXISTS access_view ON einvoice.zatca_go_live;
CREATE POLICY access_view ON einvoice.zatca_go_live FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT access.readable_tenants('einvoice.view'::text)));

-- 11. Shared vault-secret wrappers every adapter's own secret helper builds on.
CREATE OR REPLACE FUNCTION einvoice.get_secret(p_name text)
 RETURNS text
 LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$ SELECT decrypted_secret FROM vault.decrypted_secrets WHERE name = p_name LIMIT 1 $function$;

CREATE OR REPLACE FUNCTION einvoice.has_secret(p_name text)
 RETURNS boolean
 LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$ SELECT EXISTS (SELECT 1 FROM vault.secrets WHERE name = p_name) $function$;

CREATE OR REPLACE FUNCTION einvoice.put_secret(p_name text, p_value text)
 RETURNS void
 LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  sid UUID := (SELECT id FROM vault.secrets WHERE name = p_name LIMIT 1);
BEGIN
  IF p_value IS NULL THEN
    DELETE FROM vault.secrets WHERE name = p_name;
  ELSIF sid IS NULL THEN
    PERFORM vault.create_secret(p_value, p_name, 'ZATCA e-invoicing, written by einvoice.srv_onboarding');
  ELSE
    PERFORM vault.update_secret(sid, p_value);
  END IF;
END;
$function$;

CREATE OR REPLACE FUNCTION einvoice.secret_name(p_tenant uuid, p_env text, p_kind text)
 RETURNS text
 LANGUAGE sql IMMUTABLE SET search_path TO ''
AS $function$ SELECT 'zatca_' || p_tenant::text || '_' || p_env || '_' || p_kind $function$;

-- 12. Auth gates every other srv_* / *_overview function in this and the sibling migrations calls.
CREATE OR REPLACE FUNCTION einvoice.require_viewer(p_tenant uuid)
 RETURNS void
 LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = auth.uid()) THEN
    RAISE EXCEPTION 'Not found';
  END IF;
END;
$function$;

CREATE OR REPLACE FUNCTION einvoice.require_server(p_key text, p_tenant uuid)
 RETURNS void
 LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
BEGIN
  IF sysadmin.server_key_check(p_key) IS NULL THEN
    RAISE EXCEPTION 'E-invoicing isn''t set up on this server yet' USING ERRCODE = '42501';
  END IF;
  IF public.is_test_company(p_tenant) THEN
    RAISE EXCEPTION 'This is a test company copy: nothing is sent to outside services from it.' USING ERRCODE = 'P0001';
  END IF;
  IF auth.uid() IS NOT NULL AND p_tenant IS NOT NULL THEN
    PERFORM accounting.require_member(p_tenant);
  END IF;
END;
$function$;

-- 13. VAT category/rate lookup used by einvoice.srv_source when building a ZATCA invoice line.
CREATE OR REPLACE FUNCTION einvoice.category_of(p_tenant uuid, p_rate uuid, p_side text)
 RETURNS TABLE(category text, rate numeric, exemption_code text, exemption_reason text)
 LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
  SELECT
    coalesce(c.category,
      CASE WHEN t.id IS NULL THEN
        CASE WHEN p_side = 'purchases' THEN coalesce(s.untaxed_purchases, 'O') ELSE coalesce(s.untaxed_sales, 'O') END
      WHEN t.rate > 0 THEN 'S' ELSE 'Z' END),
    coalesce(t.rate, 0), c.exemption_code, c.exemption_reason
  FROM (SELECT 1) one
  LEFT JOIN accounting.tax_rates t ON t.id = p_rate AND t.tenant_id = p_tenant
  LEFT JOIN einvoice.tax_categories c ON c.tax_rate_id = t.id
  LEFT JOIN einvoice.tax_settings s ON s.tenant_id = p_tenant;
$function$;

-- 14. BEFORE INSERT guard on einvoice.documents: a document already cleared via a third-party
--     import (einvoice.imports) can't be queued again.
CREATE OR REPLACE FUNCTION einvoice.block_reissue()
 RETURNS trigger
 LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
BEGIN
  IF EXISTS (SELECT 1 FROM einvoice.imports i WHERE i.tenant_id = NEW.tenant_id
             AND (i.invoice_id = NEW.source_id OR i.credit_note_id = NEW.source_id)) THEN
    RAISE EXCEPTION 'This document was already cleared with ZATCA through InvoiceQ, so it can''t be sent again';
  END IF;
  RETURN NEW;
END;
$function$;

DROP TRIGGER IF EXISTS block_reissue ON einvoice.documents;
CREATE TRIGGER block_reissue BEFORE INSERT ON einvoice.documents
  FOR EACH ROW EXECUTE FUNCTION einvoice.block_reissue();

-- 15. The overview the ZATCA settings screen reads (profile, stats, pending docs, tax rates, events).
CREATE OR REPLACE FUNCTION einvoice.overview(p_tenant uuid)
 RETURNS json
 LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  p einvoice.profiles;
  result JSON;
BEGIN
  PERFORM einvoice.require_viewer(p_tenant);
  SELECT * INTO p FROM einvoice.profiles WHERE tenant_id = p_tenant AND scheme = 'zatca';
  SELECT json_build_object(
    'company', (SELECT name FROM public.tenants WHERE id = p_tenant),
    'is_demo', coalesce(demo.is_demo_tenant(p_tenant), false),
    'server_ready', EXISTS (SELECT 1 FROM vault.secrets WHERE name = 'einvoice_server_key'),
    'base_currency', accounting.base_currency(p_tenant),
    'schemes', (SELECT json_agg(s ORDER BY s.sort) FROM einvoice.schemes s),
    'profile', CASE WHEN p.tenant_id IS NULL THEN NULL ELSE
      (to_jsonb(p) - 'lease_doc' - 'compliance_cert' - 'production_cert')
      || jsonb_build_object(
        'has_key', einvoice.has_secret(einvoice.secret_name(p_tenant, p.environment, 'key')),
        'has_compliance_cert', p.compliance_cert IS NOT NULL,
        'has_production_cert', p.production_cert IS NOT NULL) END,
    'settings', (SELECT row_to_json(s) FROM einvoice.tax_settings s WHERE s.tenant_id = p_tenant),
    'stats', (SELECT json_build_object(
        'total', count(*),
        'cleared', count(*) FILTER (WHERE d.status = 'cleared'),
        'reported', count(*) FILTER (WHERE d.status = 'reported'),
        'waiting', count(*) FILTER (WHERE d.status IN ('queued', 'submitting', 'signing')),
        'failed', count(*) FILTER (WHERE d.status = 'failed'),
        'rejected', count(*) FILTER (WHERE d.status = 'rejected'),
        'warnings', count(*) FILTER (WHERE jsonb_array_length(d.warnings) > 0),
        'late', count(*) FILTER (WHERE d.flow = 'reporting' AND d.status IN ('queued', 'failed', 'submitting') AND d.report_by < now()))
      FROM einvoice.documents d WHERE d.tenant_id = p_tenant AND d.environment = coalesce(p.environment, 'developer')),
    'documents', coalesce((SELECT json_agg(x ORDER BY x.created_at DESC) FROM (
        SELECT d.id, d.environment, d.source_type, d.source_id, d.doc_kind, d.flow, d.number, d.billing_reference, d.customer_name,
          d.icv, d.uuid, d.issue_at, d.report_by, d.currency, d.total_excl, d.vat_total, d.total_incl, d.status, d.zatca_status,
          d.http_status, d.warnings, d.errors, d.attempts, d.next_attempt_at, d.submitted_at, d.created_at,
          d.signed_xml IS NOT NULL AS has_xml, d.cleared_xml IS NOT NULL AS has_cleared
        FROM einvoice.documents d WHERE d.tenant_id = p_tenant ORDER BY d.created_at DESC LIMIT 300) x), '[]'::json),
    'pending', coalesce((SELECT json_agg(x ORDER BY x.doc_date DESC, x.number DESC) FROM (
        SELECT 'invoice' AS source_type, i.id AS source_id, i.invoice_number AS number, i.invoice_date AS doc_date,
          coalesce(c.name, i.customer_name) AS customer, i.customer_id, i.amount, i.currency,
          (b.vat_number IS NOT NULL OR b.other_id IS NOT NULL) AS b2b
        FROM accounting.invoices i
        LEFT JOIN accounting.customers c ON c.id = i.customer_id
        LEFT JOIN einvoice.buyers b ON b.customer_id = i.customer_id
        WHERE i.tenant_id = p_tenant AND p.tenant_id IS NOT NULL AND i.status IN ('sent', 'partial', 'paid')
          AND i.invoice_date >= p.start_date
          AND NOT EXISTS (SELECT 1 FROM einvoice.documents d WHERE d.source_type = 'invoice' AND d.source_id = i.id
            AND d.environment = p.environment AND d.status <> 'rejected')
        UNION ALL
        SELECT 'credit_note', n.id, n.credit_number, n.credit_date, coalesce(c.name, i.customer_name), i.customer_id, n.amount, i.currency,
          (b.vat_number IS NOT NULL OR b.other_id IS NOT NULL)
        FROM accounting.credit_notes n
        JOIN accounting.invoices i ON i.id = n.invoice_id
        LEFT JOIN accounting.customers c ON c.id = i.customer_id
        LEFT JOIN einvoice.buyers b ON b.customer_id = i.customer_id
        WHERE n.tenant_id = p_tenant AND p.tenant_id IS NOT NULL AND n.voided_at IS NULL AND n.credit_date >= p.start_date
          AND NOT EXISTS (SELECT 1 FROM einvoice.documents d WHERE d.source_type = 'credit_note' AND d.source_id = n.id
            AND d.environment = p.environment AND d.status <> 'rejected')
        LIMIT 200) x), '[]'::json),
    'rates', coalesce((SELECT json_agg(json_build_object('id', t.id, 'name', t.name, 'rate', t.rate, 'is_active', t.is_active,
        'category', c.category, 'exemption_code', c.exemption_code, 'exemption_reason', c.exemption_reason) ORDER BY t.rate DESC, t.name)
      FROM accounting.tax_rates t LEFT JOIN einvoice.tax_categories c ON c.tax_rate_id = t.id WHERE t.tenant_id = p_tenant), '[]'::json),
    'customers', coalesce((SELECT json_agg(json_build_object('id', c.id, 'name', c.name, 'address', c.address,
        'buyer', CASE WHEN b.customer_id IS NULL THEN NULL ELSE to_jsonb(b) - 'tenant_id' END) ORDER BY c.name)
      FROM accounting.customers c LEFT JOIN einvoice.buyers b ON b.customer_id = c.id
      WHERE c.tenant_id = p_tenant AND c.is_active), '[]'::json),
    'events', coalesce((SELECT json_agg(x ORDER BY x.created_at DESC) FROM (
        SELECT e.id, e.document_id, e.step, e.ok, e.message, e.created_at FROM einvoice.events e
        WHERE e.tenant_id = p_tenant AND e.document_id IS NULL ORDER BY e.created_at DESC LIMIT 30) x), '[]'::json)
  ) INTO result;
  RETURN result;
END;
$function$;

-- 16. Retry/queue plumbing (calls this app's own /api/einvoice/queue over net.http_post; no
--     government API is ever called from here, and no confirmed worker consumes this queue).
CREATE OR REPLACE FUNCTION einvoice.kick_queue()
 RETURNS boolean
 LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  k TEXT := einvoice.get_secret('einvoice_server_key');
BEGIN
  IF k IS NULL OR NOT EXISTS (
    SELECT 1 FROM einvoice.documents d
    WHERE ((d.status IN ('queued', 'failed') AND d.next_attempt_at <= now()) OR (d.status = 'submitting' AND d.claimed_at < now() - interval '2 minutes'))
      AND NOT coalesce(demo.is_demo_tenant(d.tenant_id), false)
  ) THEN
    RETURN false;
  END IF;
  PERFORM net.http_post(
    url := accounting.app_url() || '/api/einvoice/queue',
    headers := jsonb_build_object('Content-Type', 'application/json', 'X-Einvoice-Key', k),
    body := '{}'::jsonb,
    timeout_milliseconds := 55000);
  RETURN true;
END;
$function$;

CREATE OR REPLACE FUNCTION einvoice.srv_due(p_key text, p_limit integer)
 RETURNS json
 LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
BEGIN
  PERFORM einvoice.require_server(p_key, NULL);
  RETURN coalesce((SELECT json_agg(json_build_object('id', d.id, 'tenant_id', d.tenant_id)) FROM (
    SELECT d.id, d.tenant_id FROM einvoice.documents d
    WHERE ((d.status IN ('queued', 'failed') AND d.next_attempt_at <= now())
        OR (d.status = 'submitting' AND d.claimed_at < now() - interval '2 minutes'))
      AND NOT coalesce(demo.is_demo_tenant(d.tenant_id), false)
    ORDER BY d.report_by NULLS LAST, d.icv
    LIMIT least(greatest(coalesce(p_limit, 25), 1), 100)) d), '[]'::json);
END;
$function$;

CREATE OR REPLACE FUNCTION einvoice.srv_claim(p_key text, p_tenant uuid, p_doc uuid)
 RETURNS json
 LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  doc einvoice.documents;
BEGIN
  PERFORM einvoice.require_server(p_key, p_tenant);
  UPDATE einvoice.documents SET status = 'submitting', claimed_at = now(), updated_at = now()
  WHERE id = p_doc AND tenant_id = p_tenant
    AND (status IN ('queued', 'failed') OR (status = 'submitting' AND claimed_at < now() - interval '2 minutes'))
  RETURNING * INTO doc;
  IF NOT FOUND THEN RETURN NULL; END IF;
  RETURN json_build_object('id', doc.id, 'environment', doc.environment, 'flow', doc.flow, 'uuid', doc.uuid,
    'hash', doc.invoice_hash, 'xml', doc.signed_xml, 'attempts', doc.attempts);
END;
$function$;

CREATE OR REPLACE FUNCTION einvoice.srv_result(p_key text, p_tenant uuid, p_doc uuid, p_data jsonb)
 RETURNS void
 LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  v_status TEXT := p_data->>'status';
  doc einvoice.documents;
  tries INT;
BEGIN
  PERFORM einvoice.require_server(p_key, p_tenant);
  IF v_status NOT IN ('cleared', 'reported', 'rejected', 'failed') THEN RAISE EXCEPTION 'Unknown result'; END IF;
  SELECT * INTO doc FROM einvoice.documents WHERE id = p_doc AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
  tries := doc.attempts + 1;
  UPDATE einvoice.documents SET
    status = v_status,
    http_status = nullif(p_data->>'http_status', '')::int,
    zatca_status = p_data->>'zatca_status',
    warnings = coalesce(p_data->'warnings', '[]'::jsonb),
    errors = coalesce(p_data->'errors', '[]'::jsonb),
    response = p_data->'response',
    cleared_xml = coalesce(p_data->>'cleared_xml', cleared_xml),
    attempts = tries,
    submitted_at = CASE WHEN v_status IN ('cleared', 'reported', 'rejected') THEN now() ELSE submitted_at END,
    next_attempt_at = CASE WHEN v_status = 'failed' AND tries < 12
      THEN now() + least(interval '6 hours', interval '1 minute' * power(2, tries)) END,
    claimed_at = NULL,
    updated_at = now()
  WHERE id = p_doc;
  INSERT INTO einvoice.events (tenant_id, document_id, step, ok, message, detail, created_by)
  VALUES (p_tenant, p_doc, 'submit', v_status IN ('cleared', 'reported'),
    CASE v_status
      WHEN 'cleared' THEN 'Cleared by ZATCA' || CASE WHEN jsonb_array_length(coalesce(p_data->'warnings', '[]')) > 0 THEN ', with warnings.' ELSE '.' END
      WHEN 'reported' THEN 'Reported to ZATCA' || CASE WHEN jsonb_array_length(coalesce(p_data->'warnings', '[]')) > 0 THEN ', with warnings.' ELSE '.' END
      WHEN 'rejected' THEN 'Rejected by ZATCA. Fix the details and issue it again.'
      ELSE CASE WHEN tries < 12 THEN 'Not sent yet. It will be tried again automatically.' ELSE 'Not sent after 12 tries. Retry it from the list.' END
    END,
    jsonb_build_object('http_status', p_data->'http_status', 'errors', p_data->'errors'), auth.uid());
END;
$function$;

CREATE OR REPLACE FUNCTION einvoice.srv_source(p_key text, p_tenant uuid, p_type text, p_id uuid)
 RETURNS json
 LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  inv accounting.invoices;
  note accounting.credit_notes;
  result JSONB;
  original JSONB;
BEGIN
  PERFORM einvoice.require_server(p_key, p_tenant);
  IF p_type = 'credit_note' THEN
    SELECT * INTO note FROM accounting.credit_notes WHERE id = p_id AND tenant_id = p_tenant;
    IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
    IF note.voided_at IS NOT NULL THEN RAISE EXCEPTION 'This credit note was voided, so it can''t be e-invoiced'; END IF;
    SELECT * INTO inv FROM accounting.invoices WHERE id = note.invoice_id;
  ELSIF p_type = 'invoice' THEN
    SELECT * INTO inv FROM accounting.invoices WHERE id = p_id AND tenant_id = p_tenant;
    IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
    IF inv.status NOT IN ('sent', 'partial', 'paid') THEN RAISE EXCEPTION 'Send the invoice first. Drafts and void invoices aren''t e-invoiced.'; END IF;
  ELSE
    RAISE EXCEPTION 'Not found';
  END IF;

  SELECT jsonb_build_object('flow', d.flow, 'number', d.number, 'id', d.id, 'status', d.status) INTO original
  FROM einvoice.documents d
  WHERE d.source_type = 'invoice' AND d.source_id = inv.id AND d.status NOT IN ('rejected', 'signing')
  ORDER BY d.created_at DESC LIMIT 1;

  result := jsonb_build_object(
    'invoice', jsonb_build_object(
      'id', inv.id, 'number', inv.invoice_number, 'date', inv.invoice_date, 'due_date', inv.due_date,
      'currency', inv.currency, 'exchange_rate', inv.exchange_rate, 'amount', inv.amount, 'tax_amount', inv.tax_amount,
      'subtotal', inv.subtotal, 'description', inv.description),
    'base_currency', accounting.base_currency(p_tenant),
    'sar_rate', (SELECT sar_rate FROM einvoice.tax_settings WHERE tenant_id = p_tenant),
    'customer', (SELECT jsonb_build_object('id', c.id, 'name', coalesce(c.name, inv.customer_name), 'address', c.address,
        'buyer', CASE WHEN b.customer_id IS NULL THEN NULL ELSE to_jsonb(b) END)
      FROM (SELECT 1) one LEFT JOIN accounting.customers c ON c.id = inv.customer_id LEFT JOIN einvoice.buyers b ON b.customer_id = c.id),
    'lines', (SELECT jsonb_agg(jsonb_build_object(
        'name', coalesce(nullif(btrim(l->>'description'), ''), 'Item'),
        'quantity', coalesce((l->>'quantity')::numeric, 1),
        'price', coalesce((l->>'unit_price')::numeric, 0),
        'category', k.category, 'rate', k.rate, 'exemption_code', k.exemption_code, 'exemption_reason', k.exemption_reason) ORDER BY ord)
      FROM jsonb_array_elements(inv.line_items) WITH ORDINALITY AS x(l, ord)
      CROSS JOIN LATERAL einvoice.category_of(p_tenant, nullif(l->>'tax_rate_id', '')::uuid, 'sales') k),
    'original', original);
  IF p_type = 'credit_note' THEN
    result := result || jsonb_build_object('note', jsonb_build_object('id', note.id, 'number', note.credit_number, 'date', note.credit_date,
      'amount', note.amount, 'tax_amount', note.tax_amount, 'reason', note.reason));
  END IF;
  RETURN result;
END;
$function$;
