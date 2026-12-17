-- E-invoicing: UAE adapter (Peppol-style ASP model, Phase 1/2 agnostic).
-- Migration 6388. Sibling of 6381 -- see that file's header for the full repo-parity explanation.
-- ALREADY LIVE, NOT APPLIED BY THIS CHANGE. Idempotent / safe no-op.
--
-- Like Italy/France in 6387, the UAE adapter has no `*_kick` self-queue function in the live
-- schema -- submissions go out through einvoice.uae_submission_save / einvoice.uae_submission_get
-- (not reproduced below), not a polling queue, so there is no retry-worker caveat to restate here
-- beyond the one in 6381's header: no code anywhere in this repo calls a real UAE ASP or FTA API.
--
-- Function reproduced in full: einvoice.uae_overview.
--
-- Functions intentionally NOT reproduced (exist live, documented gap): einvoice.uae_batch,
-- einvoice.uae_data, einvoice.uae_doc, einvoice.uae_inbound_add, einvoice.uae_save_buyer,
-- einvoice.uae_save_credit_reason, einvoice.uae_save_profile, einvoice.uae_submission_get,
-- einvoice.uae_submission_save.

CREATE TABLE IF NOT EXISTS einvoice.uae_buyers (
  customer_id UUID NOT NULL,
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  emirate TEXT,
  region TEXT,
  legal_id TEXT,
  legal_type TEXT,
  legal_authority TEXT,
  passport_country TEXT,
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  PRIMARY KEY (customer_id)
);

ALTER TABLE einvoice.uae_buyers ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS tenant_rows ON einvoice.uae_buyers;
CREATE POLICY tenant_rows ON einvoice.uae_buyers FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT tm.tenant_id FROM tenant_members tm WHERE tm.user_id = (SELECT auth.uid())));
DROP POLICY IF EXISTS access_view ON einvoice.uae_buyers;
CREATE POLICY access_view ON einvoice.uae_buyers FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT access.readable_tenants('einvoice.view'::text)));

CREATE TABLE IF NOT EXISTS einvoice.uae_credit_reasons (
  credit_note_id UUID NOT NULL,
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  reason_code TEXT NOT NULL,
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  PRIMARY KEY (credit_note_id)
);

ALTER TABLE einvoice.uae_credit_reasons ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS tenant_rows ON einvoice.uae_credit_reasons;
CREATE POLICY tenant_rows ON einvoice.uae_credit_reasons FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT tm.tenant_id FROM tenant_members tm WHERE tm.user_id = (SELECT auth.uid())));
DROP POLICY IF EXISTS access_view ON einvoice.uae_credit_reasons;
CREATE POLICY access_view ON einvoice.uae_credit_reasons FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT access.readable_tenants('einvoice.view'::text)));

CREATE TABLE IF NOT EXISTS einvoice.uae_inbound (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  asp TEXT NOT NULL,
  provider_ref TEXT NOT NULL,
  supplier_name TEXT,
  supplier_trn TEXT,
  number TEXT,
  issue_date DATE,
  currency TEXT,
  total NUMERIC,
  xml TEXT,
  received_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

ALTER TABLE einvoice.uae_inbound ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS tenant_rows ON einvoice.uae_inbound;
CREATE POLICY tenant_rows ON einvoice.uae_inbound FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT tm.tenant_id FROM tenant_members tm WHERE tm.user_id = (SELECT auth.uid())));
DROP POLICY IF EXISTS access_view ON einvoice.uae_inbound;
CREATE POLICY access_view ON einvoice.uae_inbound FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT access.readable_tenants('einvoice.view'::text)));

CREATE TABLE IF NOT EXISTS einvoice.uae_profiles (
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  legal_name TEXT,
  trading_name TEXT,
  trn TEXT,
  tin TEXT,
  vat_registered BOOLEAN NOT NULL DEFAULT true,
  peppol_id TEXT,
  legal_id TEXT,
  legal_type TEXT,
  legal_authority TEXT,
  passport_country TEXT,
  emirate TEXT,
  street TEXT,
  city TEXT,
  postal_code TEXT,
  contact_name TEXT,
  phone TEXT,
  email TEXT,
  iban TEXT,
  account_name TEXT,
  payment_terms TEXT,
  phase TEXT NOT NULL DEFAULT 'unknown',
  default_item_type TEXT NOT NULL DEFAULT 'S',
  default_hs_code TEXT,
  default_sac_code TEXT,
  asp TEXT,
  asp_environment TEXT NOT NULL DEFAULT 'sandbox',
  asp_participant TEXT,
  inbound_since TIMESTAMPTZ,
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  PRIMARY KEY (tenant_id)
);

ALTER TABLE einvoice.uae_profiles ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS tenant_rows ON einvoice.uae_profiles;
CREATE POLICY tenant_rows ON einvoice.uae_profiles FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT tm.tenant_id FROM tenant_members tm WHERE tm.user_id = (SELECT auth.uid())));
DROP POLICY IF EXISTS access_view ON einvoice.uae_profiles;
CREATE POLICY access_view ON einvoice.uae_profiles FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT access.readable_tenants('einvoice.view'::text)));

CREATE TABLE IF NOT EXISTS einvoice.uae_submissions (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  kind TEXT NOT NULL,
  ref_id UUID NOT NULL,
  number TEXT,
  asp TEXT NOT NULL,
  environment TEXT NOT NULL DEFAULT 'sandbox',
  status TEXT NOT NULL DEFAULT 'queued',
  provider_ref TEXT,
  xml TEXT,
  response JSONB,
  error TEXT,
  attempts INTEGER NOT NULL DEFAULT 0,
  created_by UUID DEFAULT auth.uid(),
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE INDEX IF NOT EXISTS uae_submissions_tenant_idx ON einvoice.uae_submissions (tenant_id, status);

ALTER TABLE einvoice.uae_submissions ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS tenant_rows ON einvoice.uae_submissions;
CREATE POLICY tenant_rows ON einvoice.uae_submissions FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT tm.tenant_id FROM tenant_members tm WHERE tm.user_id = (SELECT auth.uid())));
DROP POLICY IF EXISTS access_view ON einvoice.uae_submissions;
CREATE POLICY access_view ON einvoice.uae_submissions FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT access.readable_tenants('einvoice.view'::text)));

CREATE OR REPLACE FUNCTION einvoice.uae_overview(p_tenant uuid)
 RETURNS jsonb
 LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE s einvoice.uae_profiles; v_role text;
BEGIN
  IF NOT accounting.is_member_of(p_tenant) THEN RAISE EXCEPTION 'Not found'; END IF;
  SELECT * INTO s FROM einvoice.uae_profiles WHERE tenant_id = p_tenant;
  SELECT tm.role INTO v_role FROM public.tenant_members tm WHERE tm.tenant_id = p_tenant AND tm.user_id = auth.uid() LIMIT 1;
  RETURN jsonb_build_object(
    'role', v_role,
    'base_currency', accounting.base_currency(p_tenant),
    'profile', CASE WHEN s.tenant_id IS NULL THEN NULL ELSE to_jsonb(s) - 'tenant_id' END,
    'branding', jsonb_build_object('legal_name', accounting.document_branding_core(p_tenant)->>'legal_name',
      'registration_number', accounting.document_branding_core(p_tenant)->>'registration_number'),
    'pack', (SELECT pack->'einvoicing' FROM accounting.country_packs WHERE country = 'AE'),
    'customers', (SELECT coalesce(jsonb_agg(jsonb_build_object(
        'id', cu.id, 'name', cu.name, 'address', cu.address, 'tax_number', cu.tax_number,
        'trn', b.vat_number, 'endpoint', b.endpoint_id, 'street', b.street, 'city', b.city, 'country', b.country, 'treatment', b.vat_treatment,
        'emirate', ub.emirate, 'region', ub.region, 'legal_id', ub.legal_id, 'legal_type', ub.legal_type,
        'legal_authority', ub.legal_authority, 'passport_country', ub.passport_country, 'invoices', n.cnt) ORDER BY n.cnt DESC, cu.name), '[]'::jsonb)
      FROM accounting.customers cu
      JOIN LATERAL (SELECT count(*) cnt FROM accounting.invoices i WHERE i.tenant_id = p_tenant AND i.customer_id = cu.id
        AND i.status NOT IN ('draft', 'void') AND coalesce(i.invoice_date, i.created_at::date) >= current_date - 365) n ON true
      LEFT JOIN einvoice.buyers b ON b.customer_id = cu.id
      LEFT JOIN einvoice.uae_buyers ub ON ub.customer_id = cu.id
      WHERE cu.tenant_id = p_tenant AND coalesce(cu.is_active, true) AND n.cnt > 0),
    'submissions', (SELECT coalesce(jsonb_agg(jsonb_build_object('id', x.id, 'kind', x.kind, 'ref_id', x.ref_id, 'number', x.number, 'asp', x.asp,
        'environment', x.environment, 'status', x.status, 'provider_ref', x.provider_ref, 'error', x.error, 'attempts', x.attempts,
        'created_at', x.created_at, 'updated_at', x.updated_at) ORDER BY x.created_at DESC), '[]'::jsonb)
      FROM (SELECT * FROM einvoice.uae_submissions WHERE tenant_id = p_tenant ORDER BY created_at DESC LIMIT 100) x),
    'inbound', (SELECT coalesce(jsonb_agg(jsonb_build_object('id', x.id, 'asp', x.asp, 'provider_ref', x.provider_ref, 'supplier_name', x.supplier_name,
        'supplier_trn', x.supplier_trn, 'number', x.number, 'issue_date', x.issue_date, 'currency', x.currency, 'total', x.total,
        'received_at', x.received_at) ORDER BY x.received_at DESC), '[]'::jsonb)
      FROM (SELECT * FROM einvoice.uae_inbound WHERE tenant_id = p_tenant ORDER BY received_at DESC LIMIT 100) x));
END;
$function$;
