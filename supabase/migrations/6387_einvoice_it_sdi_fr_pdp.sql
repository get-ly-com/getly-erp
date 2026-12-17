-- E-invoicing: Italy SDI adapter and France PDP (Peppol-style "Plateforme de Dematerialisation
-- Partenaire") adapter, plus the shared EU-style seller profile table both read.
-- Migration 6387. Sibling of 6381 -- see that file's header for the full repo-parity explanation.
-- ALREADY LIVE, NOT APPLIED BY THIS CHANGE. Idempotent / safe no-op.
--
-- Unlike the other adapters, neither Italy's SDI (file-drop via PEC/SDICoop, not a polling queue)
-- nor France's PDP gateway model has its own `*_kick` / `net.http_post` self-queue function in the
-- live schema -- there is no retry-queue worker claim to make or caveat here; submission plumbing
-- for both goes through generic helpers (einvoice.itfr_* secret helpers, einvoice.it_srv_receipt,
-- einvoice.fr_srv_status) that are themselves noted below as not reproduced.
--
-- Function reproduced in full: einvoice.it_overview (the one function compliance_dashboard's
-- sibling adapters all expose, and the only one this file's tables are read through for the
-- repo-parity audit this migration exists for).
--
-- Functions intentionally NOT reproduced (exist live, documented gap):
--   Italy: einvoice.it_batch, einvoice.it_data, einvoice.it_doc, einvoice.it_document_get,
--     einvoice.it_document_save, einvoice.it_next_progressive, einvoice.it_save_buyer,
--     einvoice.it_save_natura, einvoice.it_save_profile, einvoice.it_srv_receipt.
--   France: einvoice.fr_batch, einvoice.fr_data, einvoice.fr_doc, einvoice.fr_flow_get,
--     einvoice.fr_flow_save, einvoice.fr_inbound_add, einvoice.fr_overview, einvoice.fr_save_buyer,
--     einvoice.fr_save_profile, einvoice.fr_srv_status.
--   Shared EU/IT/FR secret + seller helpers: einvoice.eu_data, einvoice.eu_email,
--     einvoice.eu_save_buyer, einvoice.eu_save_seller, einvoice.eu_seller_get, einvoice.itfr_provider,
--     einvoice.itfr_secret_kinds, einvoice.itfr_secret_name, einvoice.itfr_secrets_status,
--     einvoice.itfr_srv_context, einvoice.itfr_srv_put_secret, einvoice.itfr_srv_webhook_secret.

-- 1. Shared EU-style seller profile (legal name, VAT/tax IDs, bank details) read by both IT and FR.
CREATE TABLE IF NOT EXISTS einvoice.eu_seller (
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  legal_name TEXT,
  trading_name TEXT,
  street TEXT,
  city TEXT,
  postal_code TEXT,
  country TEXT,
  vat_id TEXT,
  tax_number TEXT,
  legal_id TEXT,
  endpoint_id TEXT,
  contact_name TEXT,
  phone TEXT,
  email TEXT,
  iban TEXT,
  bic TEXT,
  account_name TEXT,
  payment_terms TEXT,
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  PRIMARY KEY (tenant_id)
);

ALTER TABLE einvoice.eu_seller ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS tenant_rows ON einvoice.eu_seller;
CREATE POLICY tenant_rows ON einvoice.eu_seller FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT tm.tenant_id FROM tenant_members tm WHERE tm.user_id = (SELECT auth.uid())));
DROP POLICY IF EXISTS access_view ON einvoice.eu_seller;
CREATE POLICY access_view ON einvoice.eu_seller FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT access.readable_tenants('einvoice.view'::text)));

-- 2. Italy: per-customer SDI recipient details (codice destinatario, PEC, split payment, etc).
CREATE TABLE IF NOT EXISTS einvoice.it_buyers (
  customer_id UUID NOT NULL,
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  recipient_code TEXT,
  pec TEXT,
  codice_fiscale TEXT,
  first_name TEXT,
  last_name TEXT,
  civic TEXT,
  province TEXT,
  split_payment BOOLEAN NOT NULL DEFAULT false,
  reverse_natura TEXT,
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  PRIMARY KEY (customer_id)
);

ALTER TABLE einvoice.it_buyers ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS tenant_rows ON einvoice.it_buyers;
CREATE POLICY tenant_rows ON einvoice.it_buyers FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT tm.tenant_id FROM tenant_members tm WHERE tm.user_id = (SELECT auth.uid())));
DROP POLICY IF EXISTS access_view ON einvoice.it_buyers;
CREATE POLICY access_view ON einvoice.it_buyers FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT access.readable_tenants('einvoice.view'::text)));

-- 3. Italy: per-tax-rate "natura" (VAT exemption nature) code mapping.
CREATE TABLE IF NOT EXISTS einvoice.it_natura (
  tax_rate_id UUID NOT NULL,
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  natura TEXT NOT NULL,
  rif_norm TEXT,
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  PRIMARY KEY (tax_rate_id)
);

ALTER TABLE einvoice.it_natura ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS tenant_rows ON einvoice.it_natura;
CREATE POLICY tenant_rows ON einvoice.it_natura FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT tm.tenant_id FROM tenant_members tm WHERE tm.user_id = (SELECT auth.uid())));
DROP POLICY IF EXISTS access_view ON einvoice.it_natura;
CREATE POLICY access_view ON einvoice.it_natura FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT access.readable_tenants('einvoice.view'::text)));

-- 4. Italy: seller fiscal profile (regime, REA, bollo, SDI provider/environment, progressive number).
CREATE TABLE IF NOT EXISTS einvoice.it_profiles (
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  legal_name TEXT,
  first_name TEXT,
  last_name TEXT,
  vat_id TEXT,
  codice_fiscale TEXT,
  regime TEXT NOT NULL DEFAULT 'RF01',
  street TEXT,
  civic TEXT,
  cap TEXT,
  city TEXT,
  province TEXT,
  rea_office TEXT,
  rea_number TEXT,
  share_capital NUMERIC,
  sole_shareholder TEXT,
  liquidation TEXT NOT NULL DEFAULT 'LN',
  phone TEXT,
  email TEXT,
  iban TEXT,
  bic TEXT,
  bank_name TEXT,
  payment_method TEXT NOT NULL DEFAULT 'MP05',
  esigibilita TEXT NOT NULL DEFAULT 'I',
  default_natura TEXT,
  bollo_mode TEXT NOT NULL DEFAULT 'auto',
  provider TEXT,
  environment TEXT NOT NULL DEFAULT 'sandbox',
  receive_code TEXT,
  next_progressive INTEGER NOT NULL DEFAULT 1,
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  PRIMARY KEY (tenant_id)
);

ALTER TABLE einvoice.it_profiles ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS tenant_rows ON einvoice.it_profiles;
CREATE POLICY tenant_rows ON einvoice.it_profiles FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT tm.tenant_id FROM tenant_members tm WHERE tm.user_id = (SELECT auth.uid())));
DROP POLICY IF EXISTS access_view ON einvoice.it_profiles;
CREATE POLICY access_view ON einvoice.it_profiles FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT access.readable_tenants('einvoice.view'::text)));

-- 5. Italy: SDI document log (FatturaPA file submission + lifecycle receipts).
CREATE TABLE IF NOT EXISTS einvoice.sdi_documents (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  kind TEXT NOT NULL,
  ref_id UUID NOT NULL,
  number TEXT,
  doc_type TEXT NOT NULL,
  provider TEXT NOT NULL,
  environment TEXT NOT NULL DEFAULT 'sandbox',
  progressive TEXT NOT NULL,
  filename TEXT,
  status TEXT NOT NULL DEFAULT 'queued',
  sdi_id TEXT,
  provider_ref TEXT,
  receipts JSONB NOT NULL DEFAULT '[]'::jsonb,
  xml TEXT,
  response JSONB,
  error TEXT,
  attempts INTEGER NOT NULL DEFAULT 0,
  created_by UUID DEFAULT auth.uid(),
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE INDEX IF NOT EXISTS sdi_documents_tenant_idx ON einvoice.sdi_documents (tenant_id, status);

ALTER TABLE einvoice.sdi_documents ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS tenant_rows ON einvoice.sdi_documents;
CREATE POLICY tenant_rows ON einvoice.sdi_documents FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT tm.tenant_id FROM tenant_members tm WHERE tm.user_id = (SELECT auth.uid())));
DROP POLICY IF EXISTS access_view ON einvoice.sdi_documents;
CREATE POLICY access_view ON einvoice.sdi_documents FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT access.readable_tenants('einvoice.view'::text)));

-- 6. France: per-customer PDP recipient details.
CREATE TABLE IF NOT EXISTS einvoice.fr_buyers (
  customer_id UUID NOT NULL,
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  siren TEXT,
  siret TEXT,
  electronic_address TEXT,
  delivery_street TEXT,
  delivery_city TEXT,
  delivery_postal_code TEXT,
  delivery_country TEXT,
  is_consumer BOOLEAN NOT NULL DEFAULT false,
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  PRIMARY KEY (customer_id)
);

ALTER TABLE einvoice.fr_buyers ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS tenant_rows ON einvoice.fr_buyers;
CREATE POLICY tenant_rows ON einvoice.fr_buyers FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT tm.tenant_id FROM tenant_members tm WHERE tm.user_id = (SELECT auth.uid())));
DROP POLICY IF EXISTS access_view ON einvoice.fr_buyers;
CREATE POLICY access_view ON einvoice.fr_buyers FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT access.readable_tenants('einvoice.view'::text)));

-- 7. France: PDP flow log (invoice/credit-note submission through a chosen PDP, with lifecycle).
CREATE TABLE IF NOT EXISTS einvoice.fr_flows (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  kind TEXT NOT NULL,
  ref_id UUID NOT NULL,
  number TEXT,
  pdp TEXT NOT NULL,
  environment TEXT NOT NULL DEFAULT 'sandbox',
  format TEXT NOT NULL DEFAULT 'cii',
  status TEXT NOT NULL DEFAULT 'queued',
  status_code TEXT,
  provider_ref TEXT,
  lifecycle JSONB NOT NULL DEFAULT '[]'::jsonb,
  xml TEXT,
  response JSONB,
  error TEXT,
  attempts INTEGER NOT NULL DEFAULT 0,
  created_by UUID DEFAULT auth.uid(),
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE INDEX IF NOT EXISTS fr_flows_tenant_idx ON einvoice.fr_flows (tenant_id, status);

ALTER TABLE einvoice.fr_flows ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS tenant_rows ON einvoice.fr_flows;
CREATE POLICY tenant_rows ON einvoice.fr_flows FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT tm.tenant_id FROM tenant_members tm WHERE tm.user_id = (SELECT auth.uid())));
DROP POLICY IF EXISTS access_view ON einvoice.fr_flows;
CREATE POLICY access_view ON einvoice.fr_flows FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT access.readable_tenants('einvoice.view'::text)));

-- 8. France: inbound documents received through the PDP.
CREATE TABLE IF NOT EXISTS einvoice.fr_inbound (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  pdp TEXT NOT NULL,
  provider_ref TEXT NOT NULL,
  supplier_name TEXT,
  supplier_siren TEXT,
  number TEXT,
  issue_date DATE,
  currency TEXT,
  total NUMERIC,
  xml TEXT,
  received_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

ALTER TABLE einvoice.fr_inbound ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS tenant_rows ON einvoice.fr_inbound;
CREATE POLICY tenant_rows ON einvoice.fr_inbound FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT tm.tenant_id FROM tenant_members tm WHERE tm.user_id = (SELECT auth.uid())));
DROP POLICY IF EXISTS access_view ON einvoice.fr_inbound;
CREATE POLICY access_view ON einvoice.fr_inbound FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT access.readable_tenants('einvoice.view'::text)));

-- 9. France: seller fiscal profile (SIREN/SIRET, legal form, PDP choice, format, inbound cursor).
CREATE TABLE IF NOT EXISTS einvoice.fr_profiles (
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  siren TEXT,
  siret TEXT,
  legal_form TEXT,
  share_capital NUMERIC,
  rcs_city TEXT,
  vat_on_debits BOOLEAN NOT NULL DEFAULT false,
  default_category TEXT NOT NULL DEFAULT 'services',
  size TEXT NOT NULL DEFAULT 'unknown',
  electronic_address TEXT,
  late_penalty TEXT,
  early_discount TEXT,
  pdp TEXT,
  environment TEXT NOT NULL DEFAULT 'sandbox',
  format TEXT NOT NULL DEFAULT 'cii',
  inbound_since TIMESTAMPTZ,
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  PRIMARY KEY (tenant_id)
);

ALTER TABLE einvoice.fr_profiles ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS tenant_rows ON einvoice.fr_profiles;
CREATE POLICY tenant_rows ON einvoice.fr_profiles FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT tm.tenant_id FROM tenant_members tm WHERE tm.user_id = (SELECT auth.uid())));
DROP POLICY IF EXISTS access_view ON einvoice.fr_profiles;
CREATE POLICY access_view ON einvoice.fr_profiles FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT access.readable_tenants('einvoice.view'::text)));

-- 10. Function.
CREATE OR REPLACE FUNCTION einvoice.it_overview(p_tenant uuid)
 RETURNS jsonb
 LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE s einvoice.it_profiles; br jsonb;
BEGIN
  IF NOT accounting.is_member_of(p_tenant) THEN RAISE EXCEPTION 'Not found'; END IF;
  SELECT * INTO s FROM einvoice.it_profiles WHERE tenant_id = p_tenant;
  br := accounting.document_branding_core(p_tenant);
  RETURN jsonb_build_object(
    'base_currency', accounting.base_currency(p_tenant),
    'profile', CASE WHEN s.tenant_id IS NULL THEN NULL ELSE to_jsonb(s) - 'tenant_id' END,
    'eu_seller', (SELECT to_jsonb(e) - 'tenant_id' FROM einvoice.eu_seller e WHERE e.tenant_id = p_tenant),
    'branding', jsonb_build_object('legal_name', br->>'legal_name', 'registration_number', br->>'registration_number', 'tax_number', br->>'tax_number'),
    'pack', (SELECT pack->'einvoicing' FROM accounting.country_packs WHERE country = 'IT'),
    'secrets', einvoice.itfr_secrets_status(p_tenant, 'IT'),
    'tax_rates', (SELECT coalesce(jsonb_agg(jsonb_build_object('id', t.id, 'name', t.name, 'rate', t.rate, 'natura', n.natura, 'rif_norm', n.rif_norm,
        'category', tc.category) ORDER BY t.rate, t.name), '[]'::jsonb)
      FROM accounting.tax_rates t
      LEFT JOIN einvoice.it_natura n ON n.tax_rate_id = t.id
      LEFT JOIN einvoice.tax_categories tc ON tc.tax_rate_id = t.id
      WHERE t.tenant_id = p_tenant),
    'customers', (SELECT coalesce(jsonb_agg(jsonb_build_object(
        'id', cu.id, 'name', cu.name, 'address', cu.address, 'tax_number', cu.tax_number,
        'vat_number', b.vat_number, 'street', b.street, 'city', b.city, 'postal_code', b.postal_code, 'country', b.country, 'treatment', b.vat_treatment,
        'recipient_code', ib.recipient_code, 'pec', ib.pec, 'codice_fiscale', ib.codice_fiscale, 'first_name', ib.first_name, 'last_name', ib.last_name,
        'civic', ib.civic, 'province', ib.province, 'split_payment', coalesce(ib.split_payment, false), 'reverse_natura', ib.reverse_natura,
        'invoices', n.cnt) ORDER BY n.cnt DESC, cu.name), '[]'::jsonb)
      FROM accounting.customers cu
      JOIN LATERAL (SELECT count(*) cnt FROM accounting.invoices i WHERE i.tenant_id = p_tenant AND i.customer_id = cu.id
        AND i.status NOT IN ('draft', 'void') AND coalesce(i.invoice_date, i.created_at::date) >= current_date - 365) n ON true
      LEFT JOIN einvoice.buyers b ON b.customer_id = cu.id
      LEFT JOIN einvoice.it_buyers ib ON ib.customer_id = cu.id
      WHERE cu.tenant_id = p_tenant AND coalesce(cu.is_active, true) AND n.cnt > 0),
    'documents', (SELECT coalesce(jsonb_agg(to_jsonb(x) - 'xml' - 'tenant_id' - 'response' ORDER BY x.created_at DESC), '[]'::jsonb)
      FROM (SELECT * FROM einvoice.sdi_documents WHERE tenant_id = p_tenant ORDER BY created_at DESC LIMIT 100) x));
END;
$function$;
