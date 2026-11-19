-- Run after supabase-migration-062a.
-- Government e-invoicing and VAT returns, inside Accounting.
--
-- E-invoicing, starting with Saudi Arabia (ZATCA Phase 2, "Fatoora"):
-- * einvoice.schemes lists each country's scheme. Only ZATCA is live; the others are listed as
--   planned so the screen can say what is coming, and new ones plug in as another scheme + adapter.
-- * einvoice.profiles holds a company's seller details and onboarding state per scheme, plus the
--   invoice chain: the counter (ICV) and the hash of the last signed document (PIH).
-- * einvoice.documents is one row per e-invoice, credit note or debit note sent to the tax authority,
--   with the signed XML, QR, ZATCA's answer, and the retry state.
-- * Signing, ZATCA calls and the private key live in the server routes (frontend/pages/api/einvoice).
--   The private key and the CSID secrets are kept in Supabase Vault under names like
--   zatca_<tenant>_<environment>_key, written and read only by the srv_* functions, which need the
--   server key (Vault secret 'einvoice_server_key', also set as EINVOICE_SERVER_KEY on the server).
--   They are never returned to the browser. The one-time password from the Fatoora portal is passed
--   straight to ZATCA and never stored.
-- * Demo companies never contact ZATCA: their documents are signed with a local demo certificate.
--
-- VAT returns:
-- * accounting.vat_return works a return out from the ledger for any period: every invoice, credit
--   note and bill posted in it, split by tax category, in KSA VAT return boxes or a generic VAT/GST layout.
-- * einvoice.tax_returns keeps each return; filing freezes its figures, records the date and
--   reference, and can move the company's lock date to the end of the period.
-- * Sales tax worked out by address (US-style) is not covered here.

-- ---------- Tables ----------

CREATE TABLE einvoice.schemes (
  code TEXT PRIMARY KEY,
  country TEXT NOT NULL,
  country_name TEXT NOT NULL,
  name TEXT NOT NULL,
  authority TEXT NOT NULL,
  status TEXT NOT NULL CHECK (status IN ('live', 'planned')),
  adapter TEXT,
  note TEXT NOT NULL,
  sort INT NOT NULL
);

INSERT INTO einvoice.schemes VALUES
  ('zatca', 'SA', 'Saudi Arabia', 'ZATCA e-invoicing (Fatoora) Phase 2', 'Zakat, Tax and Customs Authority', 'live', 'zatca',
   'Standard (B2B) invoices are cleared by ZATCA before you send them; simplified (B2C) ones are reported within 24 hours.', 1),
  ('xrechnung', 'DE', 'Germany', 'XRechnung and ZUGFeRD', 'Federal and state e-invoicing rules', 'planned', NULL,
   'B2B e-invoices must be receivable from 2025 and issued from 2027 or 2028, depending on company size.', 2),
  ('ppf', 'FR', 'France', 'Facturation électronique (PPF and PDP platforms)', 'DGFiP', 'planned', NULL,
   'Receiving e-invoices is required from September 2026; issuing follows for smaller companies in 2027.', 3),
  ('ksef', 'PL', 'Poland', 'KSeF', 'Ministry of Finance', 'planned', NULL,
   'The national e-invoice system is mandatory for VAT-registered businesses from 2026.', 4),
  ('irn', 'IN', 'India', 'GST e-invoicing (IRN)', 'GSTN / Invoice Registration Portal', 'planned', NULL,
   'B2B invoices need an Invoice Reference Number and signed QR code above the turnover threshold.', 5),
  ('cfdi', 'MX', 'Mexico', 'CFDI 4.0', 'SAT', 'planned', NULL,
   'Every invoice is stamped by an authorised certification provider (PAC).', 6),
  ('myinvois', 'MY', 'Malaysia', 'MyInvois', 'Inland Revenue Board (LHDN)', 'planned', NULL,
   'E-invoices are validated by LHDN in phases by turnover, through 2026.', 7);

CREATE TABLE einvoice.profiles (
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  scheme TEXT NOT NULL DEFAULT 'zatca' REFERENCES einvoice.schemes(code),
  environment TEXT NOT NULL DEFAULT 'developer' CHECK (environment IN ('developer', 'simulation', 'production')),
  status TEXT NOT NULL DEFAULT 'not_started' CHECK (status IN ('not_started', 'compliance', 'checks_passed', 'active')),
  seller_name TEXT NOT NULL,
  seller_name_ar TEXT,
  vat_number TEXT NOT NULL CHECK (vat_number ~ '^3[0-9]{13}3$'),
  seller_id TEXT,
  seller_id_scheme TEXT NOT NULL DEFAULT 'CRN' CHECK (seller_id_scheme IN ('CRN', 'MOM', 'MLS', '700', 'SAG', 'OTH')),
  street TEXT NOT NULL,
  street_ar TEXT,
  building TEXT NOT NULL CHECK (building ~ '^[0-9]{4}$'),
  plot TEXT,
  district TEXT NOT NULL,
  district_ar TEXT,
  city TEXT NOT NULL,
  city_ar TEXT,
  postal_code TEXT NOT NULL CHECK (postal_code ~ '^[0-9]{5}$'),
  region TEXT,
  branch_name TEXT NOT NULL DEFAULT 'Main branch',
  industry TEXT NOT NULL DEFAULT 'Trading',
  location TEXT,
  invoice_types TEXT NOT NULL DEFAULT '1100' CHECK (invoice_types IN ('1100', '1000', '0100')),
  start_date DATE NOT NULL DEFAULT current_date,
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

-- How each tax rate is reported: on e-invoices (ZATCA categories S, Z, E, O with an exemption
-- reason) and on VAT returns. ZX is zero-rated exports, ZC zero-rated private healthcare or
-- education for citizens (KSA box 2), IMP imports with VAT paid at customs, RCM reverse charge.
CREATE TABLE einvoice.tax_categories (
  tax_rate_id UUID PRIMARY KEY REFERENCES accounting.tax_rates(id) ON DELETE CASCADE,
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  category TEXT NOT NULL CHECK (category IN ('S', 'Z', 'ZX', 'ZC', 'E', 'O', 'IMP', 'RCM')),
  exemption_code TEXT CHECK (exemption_code IS NULL OR exemption_code ~ '^VATEX-[A-Z]{2}-[A-Z0-9-]{1,12}$'),
  exemption_reason TEXT CHECK (exemption_reason IS NULL OR length(exemption_reason) <= 200),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX idx_einvoice_tax_categories_tenant ON einvoice.tax_categories (tenant_id);

CREATE TABLE einvoice.tax_settings (
  tenant_id UUID PRIMARY KEY REFERENCES public.tenants(id) ON DELETE CASCADE,
  untaxed_sales TEXT NOT NULL DEFAULT 'O' CHECK (untaxed_sales IN ('Z', 'ZX', 'ZC', 'E', 'O')),
  untaxed_purchases TEXT NOT NULL DEFAULT 'O' CHECK (untaxed_purchases IN ('Z', 'E', 'O')),
  sar_rate NUMERIC(18, 8) CHECK (sar_rate IS NULL OR sar_rate > 0),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

-- What a standard (B2B) e-invoice needs about the customer, beyond what Customers holds
CREATE TABLE einvoice.buyers (
  customer_id UUID PRIMARY KEY REFERENCES accounting.customers(id) ON DELETE CASCADE,
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  vat_number TEXT CHECK (vat_number IS NULL OR vat_number ~ '^[A-Z0-9]{5,20}$'),
  other_id TEXT CHECK (other_id IS NULL OR length(other_id) <= 50),
  other_id_scheme TEXT CHECK (other_id_scheme IS NULL OR other_id_scheme IN ('TIN', 'CRN', 'MOM', 'MLS', '700', 'SAG', 'NAT', 'GCC', 'IQA', 'PAS', 'OTH')),
  name_ar TEXT,
  street TEXT,
  building TEXT,
  district TEXT,
  city TEXT,
  postal_code TEXT,
  country TEXT NOT NULL DEFAULT 'SA' CHECK (country ~ '^[A-Z]{2}$'),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX idx_einvoice_buyers_tenant ON einvoice.buyers (tenant_id);

CREATE TABLE einvoice.documents (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  scheme TEXT NOT NULL DEFAULT 'zatca' REFERENCES einvoice.schemes(code),
  environment TEXT NOT NULL CHECK (environment IN ('developer', 'simulation', 'production')),
  source_type TEXT NOT NULL CHECK (source_type IN ('invoice', 'credit_note')),
  source_id UUID NOT NULL,
  doc_kind TEXT NOT NULL CHECK (doc_kind IN ('388', '381', '383')),
  flow TEXT NOT NULL CHECK (flow IN ('clearance', 'reporting')),
  number TEXT NOT NULL,
  billing_reference TEXT,
  original_id UUID REFERENCES einvoice.documents(id) ON DELETE SET NULL,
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
  total_excl NUMERIC(14, 2),
  vat_total NUMERIC(14, 2),
  total_incl NUMERIC(14, 2),
  status TEXT NOT NULL DEFAULT 'signing' CHECK (status IN ('signing', 'queued', 'submitting', 'cleared', 'reported', 'rejected', 'failed', 'demo')),
  zatca_status TEXT,
  http_status INT,
  warnings JSONB NOT NULL DEFAULT '[]',
  errors JSONB NOT NULL DEFAULT '[]',
  response JSONB,
  attempts INT NOT NULL DEFAULT 0,
  next_attempt_at TIMESTAMPTZ,
  claimed_at TIMESTAMPTZ,
  submitted_at TIMESTAMPTZ,
  created_by UUID,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (tenant_id, scheme, environment, icv)
);
CREATE INDEX idx_einvoice_documents_tenant ON einvoice.documents (tenant_id, created_at DESC);
CREATE INDEX idx_einvoice_documents_source ON einvoice.documents (source_type, source_id);
CREATE INDEX idx_einvoice_documents_due ON einvoice.documents (next_attempt_at) WHERE status IN ('queued', 'failed');
-- One live e-invoice per document and environment; a rejected one can be corrected and issued again
CREATE UNIQUE INDEX idx_einvoice_documents_one_live ON einvoice.documents (tenant_id, environment, source_type, source_id)
  WHERE status NOT IN ('rejected');

CREATE TABLE einvoice.events (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  document_id UUID REFERENCES einvoice.documents(id) ON DELETE CASCADE,
  step TEXT NOT NULL,
  ok BOOLEAN NOT NULL,
  message TEXT NOT NULL,
  detail JSONB,
  created_by UUID,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX idx_einvoice_events_tenant ON einvoice.events (tenant_id, created_at DESC);
CREATE INDEX idx_einvoice_events_document ON einvoice.events (document_id);

CREATE TABLE einvoice.tax_returns (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  layout TEXT NOT NULL CHECK (layout IN ('ksa_vat', 'generic')),
  period_from DATE NOT NULL,
  period_to DATE NOT NULL,
  status TEXT NOT NULL DEFAULT 'draft' CHECK (status IN ('draft', 'filed')),
  corrections NUMERIC(14, 2) NOT NULL DEFAULT 0,
  credit_carried NUMERIC(14, 2) NOT NULL DEFAULT 0 CHECK (credit_carried >= 0),
  notes TEXT CHECK (notes IS NULL OR length(notes) <= 2000),
  filed_on DATE,
  filed_reference TEXT CHECK (filed_reference IS NULL OR length(filed_reference) <= 100),
  filed_by UUID,
  filed_snapshot JSONB,
  created_by UUID,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  CHECK (period_to >= period_from AND period_to - period_from <= 366),
  CHECK (status = 'draft' OR (filed_on IS NOT NULL AND filed_snapshot IS NOT NULL)),
  EXCLUDE USING gist (tenant_id WITH =, layout WITH =, daterange(period_from, period_to, '[]') WITH &&)
);
CREATE INDEX idx_einvoice_tax_returns_tenant ON einvoice.tax_returns (tenant_id, period_from DESC);

DO $$
DECLARE t TEXT;
BEGIN
  FOREACH t IN ARRAY ARRAY['profiles', 'tax_categories', 'tax_settings', 'buyers', 'documents', 'events', 'tax_returns'] LOOP
    EXECUTE format('ALTER TABLE einvoice.%I ENABLE ROW LEVEL SECURITY', t);
    EXECUTE format('CREATE POLICY tenant_rows ON einvoice.%I FOR SELECT TO authenticated
      USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = (select auth.uid())))', t);
    EXECUTE format('GRANT SELECT ON einvoice.%I TO authenticated', t);
  END LOOP;
END $$;
ALTER TABLE einvoice.schemes ENABLE ROW LEVEL SECURITY;
CREATE POLICY everyone ON einvoice.schemes FOR SELECT TO authenticated USING (true);
GRANT SELECT ON einvoice.schemes TO authenticated;

-- ---------- Helpers ----------

CREATE FUNCTION einvoice.first_pih()
RETURNS TEXT LANGUAGE sql IMMUTABLE SET search_path = ''
AS $$ SELECT 'NWZlY2ViNjZmZmM4NmYzOGQ5NTI3ODZjNmQ2OTZjNzljMmRiYzIzOWRkNGU5MWI0NjcyOWQ3M2EyN2ZiNTdlOQ==' $$;

CREATE FUNCTION einvoice.require_viewer(p_tenant UUID)
RETURNS VOID LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = auth.uid()) THEN
    RAISE EXCEPTION 'Not found';
  END IF;
END;
$$;

-- The server routes prove who they are with the server key; a signed-in user's call through them
-- is also held to that user's role in the company.
CREATE FUNCTION einvoice.require_server(p_key TEXT, p_tenant UUID)
RETURNS VOID LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  expected TEXT := (SELECT decrypted_secret FROM vault.decrypted_secrets WHERE name = 'einvoice_server_key' LIMIT 1);
BEGIN
  IF expected IS NULL OR length(expected) < 32 OR p_key IS NULL
     OR extensions.digest(p_key, 'sha256') <> extensions.digest(expected, 'sha256') THEN
    RAISE EXCEPTION 'E-invoicing isn''t set up on this server yet' USING ERRCODE = '42501';
  END IF;
  IF auth.uid() IS NOT NULL AND p_tenant IS NOT NULL THEN
    PERFORM accounting.require_member(p_tenant);
  END IF;
END;
$$;

CREATE FUNCTION einvoice.secret_name(p_tenant UUID, p_env TEXT, p_kind TEXT)
RETURNS TEXT LANGUAGE sql IMMUTABLE SET search_path = ''
AS $$ SELECT 'zatca_' || p_tenant::text || '_' || p_env || '_' || p_kind $$;

CREATE FUNCTION einvoice.put_secret(p_name TEXT, p_value TEXT)
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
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
$$;

CREATE FUNCTION einvoice.get_secret(p_name TEXT)
RETURNS TEXT LANGUAGE sql STABLE SECURITY DEFINER SET search_path = ''
AS $$ SELECT decrypted_secret FROM vault.decrypted_secrets WHERE name = p_name LIMIT 1 $$;

CREATE FUNCTION einvoice.has_secret(p_name TEXT)
RETURNS BOOLEAN LANGUAGE sql STABLE SECURITY DEFINER SET search_path = ''
AS $$ SELECT EXISTS (SELECT 1 FROM vault.secrets WHERE name = p_name) $$;

-- How a line with this tax rate (or none) is reported
CREATE FUNCTION einvoice.category_of(p_tenant UUID, p_rate UUID, p_side TEXT)
RETURNS TABLE (category TEXT, rate NUMERIC, exemption_code TEXT, exemption_reason TEXT)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = ''
AS $$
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
$$;

-- ---------- E-invoicing: what the screen reads and saves ----------

CREATE FUNCTION einvoice.overview(p_tenant UUID)
RETURNS JSON
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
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
$$;

CREATE FUNCTION einvoice.document_detail(p_tenant UUID, p_id UUID)
RETURNS JSON
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  result JSON;
BEGIN
  PERFORM einvoice.require_viewer(p_tenant);
  SELECT to_jsonb(d) || jsonb_build_object(
      'events', coalesce((SELECT jsonb_agg(jsonb_build_object('step', e.step, 'ok', e.ok, 'message', e.message, 'detail', e.detail, 'created_at', e.created_at) ORDER BY e.created_at)
        FROM einvoice.events e WHERE e.document_id = d.id), '[]'::jsonb),
      'original_number', (SELECT o.number FROM einvoice.documents o WHERE o.id = d.original_id))
  INTO result
  FROM einvoice.documents d WHERE d.id = p_id AND d.tenant_id = p_tenant;
  IF result IS NULL THEN RAISE EXCEPTION 'Not found'; END IF;
  RETURN result;
END;
$$;

CREATE FUNCTION einvoice.save_profile(p_tenant UUID, p_data JSONB)
RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  old einvoice.profiles;
  v_env TEXT := coalesce(nullif(p_data->>'environment', ''), 'developer');
  v_vat TEXT := regexp_replace(coalesce(p_data->>'vat_number', ''), '\s', '', 'g');
  v_types TEXT := coalesce(nullif(p_data->>'invoice_types', ''), '1100');
  v_sid TEXT := nullif(btrim(coalesce(p_data->>'seller_id', '')), '');
  v_scheme TEXT := coalesce(nullif(p_data->>'seller_id_scheme', ''), 'CRN');
  v_building TEXT := btrim(coalesce(p_data->>'building', ''));
  v_postal TEXT := btrim(coalesce(p_data->>'postal_code', ''));
  v_start DATE := coalesce(nullif(p_data->>'start_date', '')::date, current_date);
  t TEXT := nullif(btrim(coalesce(p_data->>'seller_name', '')), '');
  reset BOOLEAN;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF t IS NULL THEN RAISE EXCEPTION 'Enter the company’s legal name as registered for VAT'; END IF;
  IF v_vat !~ '^3[0-9]{13}3$' THEN RAISE EXCEPTION 'A Saudi VAT number has 15 digits and starts and ends with 3'; END IF;
  IF v_env NOT IN ('developer', 'simulation', 'production') THEN RAISE EXCEPTION 'Choose developer sandbox, simulation or production'; END IF;
  IF v_types NOT IN ('1100', '1000', '0100') THEN RAISE EXCEPTION 'Choose which kinds of invoices you issue'; END IF;
  IF v_scheme NOT IN ('CRN', 'MOM', 'MLS', '700', 'SAG', 'OTH') THEN RAISE EXCEPTION 'Choose the kind of registration number'; END IF;
  IF v_scheme = 'CRN' AND v_sid IS NOT NULL AND v_sid !~ '^[0-9]{10}$' THEN RAISE EXCEPTION 'A commercial registration (CR) number has 10 digits'; END IF;
  IF v_building !~ '^[0-9]{4}$' THEN RAISE EXCEPTION 'The building number in a Saudi national address has 4 digits'; END IF;
  IF v_postal !~ '^[0-9]{5}$' THEN RAISE EXCEPTION 'The postal code has 5 digits'; END IF;
  IF coalesce(btrim(p_data->>'street'), '') = '' OR coalesce(btrim(p_data->>'district'), '') = '' OR coalesce(btrim(p_data->>'city'), '') = '' THEN
    RAISE EXCEPTION 'Enter the street, district and city';
  END IF;
  IF v_start > current_date + 366 THEN RAISE EXCEPTION 'Choose a start date within the next year'; END IF;

  SELECT * INTO old FROM einvoice.profiles WHERE tenant_id = p_tenant AND scheme = 'zatca' FOR UPDATE;
  reset := old.tenant_id IS NOT NULL AND old.status <> 'not_started'
    AND (old.environment <> v_env OR old.vat_number <> v_vat OR old.invoice_types <> v_types);
  IF reset AND old.environment = 'production' AND old.status = 'active' THEN
    RAISE EXCEPTION 'This company is live with ZATCA production. Changing the environment, VAT number or invoice types needs a new onboarding; ask support to switch it over safely.';
  END IF;

  INSERT INTO einvoice.profiles AS pr (tenant_id, scheme, environment, seller_name, seller_name_ar, vat_number, seller_id, seller_id_scheme,
    street, street_ar, building, plot, district, district_ar, city, city_ar, postal_code, region, branch_name, industry, location,
    invoice_types, start_date)
  VALUES (p_tenant, 'zatca', v_env, t, nullif(btrim(p_data->>'seller_name_ar'), ''), v_vat, v_sid, v_scheme,
    btrim(p_data->>'street'), nullif(btrim(p_data->>'street_ar'), ''), v_building, nullif(btrim(p_data->>'plot'), ''),
    btrim(p_data->>'district'), nullif(btrim(p_data->>'district_ar'), ''), btrim(p_data->>'city'), nullif(btrim(p_data->>'city_ar'), ''),
    v_postal, nullif(btrim(p_data->>'region'), ''), coalesce(nullif(btrim(p_data->>'branch_name'), ''), 'Main branch'),
    coalesce(nullif(btrim(p_data->>'industry'), ''), 'Trading'), nullif(btrim(p_data->>'location'), ''), v_types, v_start)
  ON CONFLICT (tenant_id, scheme) DO UPDATE SET environment = excluded.environment, seller_name = excluded.seller_name,
    seller_name_ar = excluded.seller_name_ar, vat_number = excluded.vat_number, seller_id = excluded.seller_id,
    seller_id_scheme = excluded.seller_id_scheme, street = excluded.street, street_ar = excluded.street_ar, building = excluded.building,
    plot = excluded.plot, district = excluded.district, district_ar = excluded.district_ar, city = excluded.city, city_ar = excluded.city_ar,
    postal_code = excluded.postal_code, region = excluded.region, branch_name = excluded.branch_name, industry = excluded.industry,
    location = excluded.location, invoice_types = excluded.invoice_types, start_date = excluded.start_date, updated_at = now();

  IF reset THEN
    UPDATE einvoice.profiles SET status = 'not_started', egs_serial = NULL, compliance_request_id = NULL, compliance_cert = NULL,
      compliance_checks = NULL, production_request_id = NULL, production_cert = NULL, cert_expires_at = NULL, activated_at = NULL,
      icv = 0, last_hash = einvoice.first_pih(), lease_until = NULL, lease_doc = NULL
    WHERE tenant_id = p_tenant AND scheme = 'zatca';
    INSERT INTO einvoice.events (tenant_id, step, ok, message, created_by)
      VALUES (p_tenant, 'setup', true, 'Seller details changed, so onboarding starts again for ' || v_env || '.', auth.uid());
  END IF;
END;
$$;

CREATE FUNCTION einvoice.save_tax_category(p_tenant UUID, p_rate UUID, p_data JSONB)
RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v_cat TEXT := nullif(p_data->>'category', '');
  v_code TEXT := nullif(upper(btrim(coalesce(p_data->>'exemption_code', ''))), '');
  v_reason TEXT := nullif(btrim(coalesce(p_data->>'exemption_reason', '')), '');
  r NUMERIC;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  SELECT rate INTO r FROM accounting.tax_rates WHERE id = p_rate AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
  IF v_cat IS NULL THEN
    DELETE FROM einvoice.tax_categories WHERE tax_rate_id = p_rate;
    RETURN;
  END IF;
  IF v_cat NOT IN ('S', 'Z', 'ZX', 'ZC', 'E', 'O', 'IMP', 'RCM') THEN RAISE EXCEPTION 'Choose how this rate is reported'; END IF;
  IF v_cat IN ('S', 'IMP', 'RCM') AND r = 0 THEN RAISE EXCEPTION 'A 0%% rate can''t be standard-rated. Choose zero-rated, exempt or out of scope.'; END IF;
  IF v_cat IN ('Z', 'ZX', 'ZC', 'E', 'O') AND r <> 0 THEN RAISE EXCEPTION 'Zero-rated, exempt and out-of-scope rates must be 0%%'; END IF;
  IF v_code IS NOT NULL AND v_code !~ '^VATEX-[A-Z]{2}-[A-Z0-9-]{1,12}$' THEN RAISE EXCEPTION 'Exemption codes look like VATEX-SA-32'; END IF;
  INSERT INTO einvoice.tax_categories (tax_rate_id, tenant_id, category, exemption_code, exemption_reason)
    VALUES (p_rate, p_tenant, v_cat, CASE WHEN v_cat IN ('S', 'IMP', 'RCM') THEN NULL ELSE v_code END,
      CASE WHEN v_cat IN ('S', 'IMP', 'RCM') THEN NULL ELSE left(v_reason, 200) END)
  ON CONFLICT (tax_rate_id) DO UPDATE SET category = excluded.category, exemption_code = excluded.exemption_code,
    exemption_reason = excluded.exemption_reason, updated_at = now();
END;
$$;

CREATE FUNCTION einvoice.save_tax_settings(p_tenant UUID, p_data JSONB)
RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v_rate NUMERIC := nullif(p_data->>'sar_rate', '')::numeric;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF coalesce(p_data->>'untaxed_sales', 'O') NOT IN ('Z', 'ZX', 'ZC', 'E', 'O') OR coalesce(p_data->>'untaxed_purchases', 'O') NOT IN ('Z', 'E', 'O') THEN
    RAISE EXCEPTION 'Choose how lines without a tax rate are reported';
  END IF;
  IF v_rate IS NOT NULL AND (v_rate <= 0 OR v_rate > 100000) THEN RAISE EXCEPTION 'Enter how many riyals one unit of your currency is worth'; END IF;
  INSERT INTO einvoice.tax_settings (tenant_id, untaxed_sales, untaxed_purchases, sar_rate)
    VALUES (p_tenant, coalesce(p_data->>'untaxed_sales', 'O'), coalesce(p_data->>'untaxed_purchases', 'O'), v_rate)
  ON CONFLICT (tenant_id) DO UPDATE SET untaxed_sales = excluded.untaxed_sales, untaxed_purchases = excluded.untaxed_purchases,
    sar_rate = excluded.sar_rate, updated_at = now();
END;
$$;

CREATE FUNCTION einvoice.save_buyer(p_tenant UUID, p_customer UUID, p_data JSONB)
RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v_country TEXT := upper(coalesce(nullif(btrim(p_data->>'country'), ''), 'SA'));
  v_vat TEXT := nullif(regexp_replace(upper(coalesce(p_data->>'vat_number', '')), '\s', '', 'g'), '');
  v_other TEXT := nullif(btrim(coalesce(p_data->>'other_id', '')), '');
  v_scheme TEXT := nullif(p_data->>'other_id_scheme', '');
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF NOT EXISTS (SELECT 1 FROM accounting.customers WHERE id = p_customer AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Not found'; END IF;
  IF v_country !~ '^[A-Z]{2}$' THEN RAISE EXCEPTION 'Use the two-letter country code, like SA or AE'; END IF;
  IF v_vat IS NOT NULL AND v_country = 'SA' AND v_vat !~ '^3[0-9]{13}3$' THEN
    RAISE EXCEPTION 'A Saudi VAT number has 15 digits and starts and ends with 3';
  END IF;
  IF v_vat IS NOT NULL AND v_vat !~ '^[A-Z0-9]{5,20}$' THEN RAISE EXCEPTION 'Enter the VAT number without spaces or symbols'; END IF;
  IF v_other IS NOT NULL AND v_scheme IS NULL THEN RAISE EXCEPTION 'Choose what kind of ID that is'; END IF;
  IF v_country = 'SA' AND nullif(btrim(p_data->>'building'), '') IS NOT NULL AND btrim(p_data->>'building') !~ '^[0-9]{4}$' THEN
    RAISE EXCEPTION 'The building number in a Saudi national address has 4 digits';
  END IF;
  IF v_country = 'SA' AND nullif(btrim(p_data->>'postal_code'), '') IS NOT NULL AND btrim(p_data->>'postal_code') !~ '^[0-9]{5}$' THEN
    RAISE EXCEPTION 'The postal code has 5 digits';
  END IF;
  INSERT INTO einvoice.buyers (customer_id, tenant_id, vat_number, other_id, other_id_scheme, name_ar, street, building, district, city, postal_code, country)
  VALUES (p_customer, p_tenant, v_vat, v_other, CASE WHEN v_other IS NULL THEN NULL ELSE v_scheme END, nullif(btrim(p_data->>'name_ar'), ''),
    nullif(btrim(p_data->>'street'), ''), nullif(btrim(p_data->>'building'), ''), nullif(btrim(p_data->>'district'), ''),
    nullif(btrim(p_data->>'city'), ''), nullif(btrim(p_data->>'postal_code'), ''), v_country)
  ON CONFLICT (customer_id) DO UPDATE SET vat_number = excluded.vat_number, other_id = excluded.other_id, other_id_scheme = excluded.other_id_scheme,
    name_ar = excluded.name_ar, street = excluded.street, building = excluded.building, district = excluded.district, city = excluded.city,
    postal_code = excluded.postal_code, country = excluded.country, updated_at = now();
END;
$$;

-- ---------- E-invoicing: server routes only (need the server key) ----------

-- Everything the server needs to sign and send for one company, including its Vault secrets
CREATE FUNCTION einvoice.srv_context(p_key TEXT, p_tenant UUID)
RETURNS JSON
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  p einvoice.profiles;
BEGIN
  PERFORM einvoice.require_server(p_key, p_tenant);
  SELECT * INTO p FROM einvoice.profiles WHERE tenant_id = p_tenant AND scheme = 'zatca';
  IF NOT FOUND THEN RAISE EXCEPTION 'Add your company’s ZATCA details first'; END IF;
  RETURN json_build_object(
    'profile', to_jsonb(p),
    'is_demo', coalesce(demo.is_demo_tenant(p_tenant), false),
    'company', (SELECT name FROM public.tenants WHERE id = p_tenant),
    'private_key', einvoice.get_secret(einvoice.secret_name(p_tenant, p.environment, 'key')),
    'compliance_secret', einvoice.get_secret(einvoice.secret_name(p_tenant, p.environment, 'compliance_secret')),
    'production_secret', einvoice.get_secret(einvoice.secret_name(p_tenant, p.environment, 'production_secret'))
  );
END;
$$;

-- Records an onboarding step. Secrets go to Vault; everything else to the profile.
CREATE FUNCTION einvoice.srv_onboarding(p_key TEXT, p_tenant UUID, p_data JSONB)
RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  p einvoice.profiles;
BEGIN
  PERFORM einvoice.require_server(p_key, p_tenant);
  -- Connecting the company to the tax authority is for owners and admins
  IF auth.uid() IS NOT NULL THEN PERFORM accounting.require_manager(p_tenant); END IF;
  SELECT * INTO p FROM einvoice.profiles WHERE tenant_id = p_tenant AND scheme = 'zatca' FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Add your company’s ZATCA details first'; END IF;
  IF p_data ? 'private_key' THEN PERFORM einvoice.put_secret(einvoice.secret_name(p_tenant, p.environment, 'key'), p_data->>'private_key'); END IF;
  IF p_data ? 'compliance_secret' THEN PERFORM einvoice.put_secret(einvoice.secret_name(p_tenant, p.environment, 'compliance_secret'), p_data->>'compliance_secret'); END IF;
  IF p_data ? 'production_secret' THEN PERFORM einvoice.put_secret(einvoice.secret_name(p_tenant, p.environment, 'production_secret'), p_data->>'production_secret'); END IF;
  UPDATE einvoice.profiles SET
    status = coalesce(p_data->>'status', status),
    egs_serial = CASE WHEN p_data ? 'egs_serial' THEN p_data->>'egs_serial' ELSE egs_serial END,
    compliance_request_id = CASE WHEN p_data ? 'compliance_request_id' THEN p_data->>'compliance_request_id' ELSE compliance_request_id END,
    compliance_cert = CASE WHEN p_data ? 'compliance_cert' THEN p_data->>'compliance_cert' ELSE compliance_cert END,
    compliance_checks = CASE WHEN p_data ? 'compliance_checks' THEN p_data->'compliance_checks' ELSE compliance_checks END,
    production_request_id = CASE WHEN p_data ? 'production_request_id' THEN p_data->>'production_request_id' ELSE production_request_id END,
    production_cert = CASE WHEN p_data ? 'production_cert' THEN p_data->>'production_cert' ELSE production_cert END,
    cert_expires_at = CASE WHEN p_data ? 'cert_expires_at' THEN nullif(p_data->>'cert_expires_at', '')::timestamptz ELSE cert_expires_at END,
    activated_at = CASE WHEN p_data->>'status' = 'active' THEN now() ELSE activated_at END,
    -- A new key is a new solution unit, so its invoice chain starts again
    icv = CASE WHEN p_data ? 'private_key' THEN 0 ELSE icv END,
    last_hash = CASE WHEN p_data ? 'private_key' THEN einvoice.first_pih() ELSE last_hash END,
    updated_at = now()
  WHERE tenant_id = p_tenant AND scheme = 'zatca';
  IF p_data ? 'event' THEN
    INSERT INTO einvoice.events (tenant_id, step, ok, message, detail, created_by)
      VALUES (p_tenant, coalesce(p_data->'event'->>'step', 'onboarding'), coalesce((p_data->'event'->>'ok')::boolean, true),
        coalesce(p_data->'event'->>'message', ''), p_data->'event'->'detail', auth.uid());
  END IF;
END;
$$;

-- The facts needed to build the XML for one invoice or credit note
CREATE FUNCTION einvoice.srv_source(p_key TEXT, p_tenant UUID, p_type TEXT, p_id UUID)
RETURNS JSON
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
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
    IF note.voided_at IS NOT NULL THEN RAISE EXCEPTION 'This credit note was voided, so it can’t be e-invoiced'; END IF;
    SELECT * INTO inv FROM accounting.invoices WHERE id = note.invoice_id;
  ELSIF p_type = 'invoice' THEN
    SELECT * INTO inv FROM accounting.invoices WHERE id = p_id AND tenant_id = p_tenant;
    IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
    IF inv.status NOT IN ('sent', 'partial', 'paid') THEN RAISE EXCEPTION 'Send the invoice first. Drafts and void invoices aren’t e-invoiced.'; END IF;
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
$$;

-- Takes the next number in the company's invoice chain. Only one document is signed at a time per
-- company, so the counter and previous hash always follow on; the hold lapses after 45 seconds.
CREATE FUNCTION einvoice.srv_reserve(p_key TEXT, p_tenant UUID, p_data JSONB)
RETURNS JSON
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  p einvoice.profiles;
  v_id UUID := gen_random_uuid();
  v_flow TEXT := p_data->>'flow';
  v_issue TIMESTAMPTZ := coalesce(nullif(p_data->>'issue_at', '')::timestamptz, now());
  doc einvoice.documents;
BEGIN
  PERFORM einvoice.require_server(p_key, p_tenant);
  SELECT * INTO p FROM einvoice.profiles WHERE tenant_id = p_tenant AND scheme = 'zatca' FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Add your company’s ZATCA details first'; END IF;
  IF p.lease_until > now() THEN
    RAISE EXCEPTION 'Another e-invoice for this company is being signed right now. Try again in a moment.';
  END IF;
  IF p.lease_doc IS NOT NULL THEN
    -- A signing that never finished: it was never sent, so its number is simply skipped
    DELETE FROM einvoice.documents WHERE id = p.lease_doc AND status = 'signing';
  END IF;
  IF v_flow NOT IN ('clearance', 'reporting') THEN RAISE EXCEPTION 'Choose standard (B2B) or simplified (B2C)'; END IF;
  IF EXISTS (SELECT 1 FROM einvoice.documents d WHERE d.tenant_id = p_tenant AND d.environment = p.environment
      AND d.source_type = p_data->>'source_type' AND d.source_id = (p_data->>'source_id')::uuid AND d.status <> 'rejected') THEN
    RAISE EXCEPTION 'This has already been e-invoiced';
  END IF;

  INSERT INTO einvoice.documents (id, tenant_id, scheme, environment, source_type, source_id, doc_kind, flow, number, billing_reference,
    original_id, customer_name, icv, issue_at, report_by, previous_hash, status, created_by)
  VALUES (v_id, p_tenant, 'zatca', p.environment, p_data->>'source_type', (p_data->>'source_id')::uuid, p_data->>'doc_kind', v_flow,
    p_data->>'number', nullif(p_data->>'billing_reference', ''), nullif(p_data->>'original_id', '')::uuid, nullif(p_data->>'customer_name', ''),
    p.icv + 1, v_issue, CASE WHEN v_flow = 'reporting' THEN v_issue + interval '24 hours' END, p.last_hash, 'signing', auth.uid())
  RETURNING * INTO doc;

  UPDATE einvoice.profiles SET lease_until = now() + interval '45 seconds', lease_doc = v_id
  WHERE tenant_id = p_tenant AND scheme = 'zatca';
  RETURN json_build_object('id', doc.id, 'icv', doc.icv, 'pih', doc.previous_hash, 'uuid', doc.uuid, 'environment', doc.environment);
END;
$$;

-- Stores the signed document and moves the chain on. p_data: hash, xml, qr, currency, totals, demo
CREATE FUNCTION einvoice.srv_signed(p_key TEXT, p_tenant UUID, p_doc UUID, p_data JSONB)
RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  doc einvoice.documents;
  demo_doc BOOLEAN := coalesce((p_data->>'demo')::boolean, false);
BEGIN
  PERFORM einvoice.require_server(p_key, p_tenant);
  PERFORM 1 FROM einvoice.profiles WHERE tenant_id = p_tenant AND scheme = 'zatca' FOR UPDATE;
  SELECT * INTO doc FROM einvoice.documents WHERE id = p_doc AND tenant_id = p_tenant AND status = 'signing';
  IF NOT FOUND OR NOT EXISTS (SELECT 1 FROM einvoice.profiles WHERE tenant_id = p_tenant AND scheme = 'zatca' AND lease_doc = p_doc) THEN
    RAISE EXCEPTION 'Signing took too long, so nothing was saved. Please try again.';
  END IF;
  IF coalesce(p_data->>'hash', '') !~ '^[A-Za-z0-9+/]{43}=$' THEN RAISE EXCEPTION 'The invoice hash is not valid'; END IF;
  UPDATE einvoice.documents SET invoice_hash = p_data->>'hash', signed_xml = p_data->>'xml', qr = p_data->>'qr',
    currency = p_data->>'currency', total_excl = (p_data->>'total_excl')::numeric, vat_total = (p_data->>'vat_total')::numeric,
    total_incl = (p_data->>'total_incl')::numeric,
    status = CASE WHEN demo_doc THEN 'demo' ELSE 'queued' END,
    next_attempt_at = CASE WHEN demo_doc THEN NULL ELSE now() END, updated_at = now()
  WHERE id = p_doc;
  UPDATE einvoice.profiles SET icv = doc.icv, last_hash = p_data->>'hash', lease_until = NULL, lease_doc = NULL, updated_at = now()
  WHERE tenant_id = p_tenant AND scheme = 'zatca';
  INSERT INTO einvoice.events (tenant_id, document_id, step, ok, message, created_by)
    VALUES (p_tenant, p_doc, 'signed', true, CASE WHEN demo_doc
      THEN 'Signed with the demo certificate. Demo companies never send anything to ZATCA.'
      ELSE 'Signed as number ' || doc.icv || ' in the invoice chain.' END, auth.uid());
END;
$$;

-- Signing failed before anything was stored: give the number back
CREATE FUNCTION einvoice.srv_release(p_key TEXT, p_tenant UUID, p_doc UUID, p_message TEXT)
RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  PERFORM einvoice.require_server(p_key, p_tenant);
  DELETE FROM einvoice.documents WHERE id = p_doc AND tenant_id = p_tenant AND status = 'signing';
  UPDATE einvoice.profiles SET lease_until = NULL, lease_doc = NULL WHERE tenant_id = p_tenant AND scheme = 'zatca' AND lease_doc = p_doc;
  INSERT INTO einvoice.events (tenant_id, step, ok, message, created_by) VALUES (p_tenant, 'sign', false, left(coalesce(p_message, 'Signing failed'), 500), auth.uid());
END;
$$;

-- Takes a signed document to send it. Only one sender at a time; a stuck one is freed after 2 minutes.
CREATE FUNCTION einvoice.srv_claim(p_key TEXT, p_tenant UUID, p_doc UUID)
RETURNS JSON
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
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
$$;

-- ZATCA's answer. p_data: status (cleared, reported, rejected, failed), http_status, zatca_status,
-- warnings, errors, response, cleared_xml
CREATE FUNCTION einvoice.srv_result(p_key TEXT, p_tenant UUID, p_doc UUID, p_data JSONB)
RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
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
    -- Retries back off from 2 minutes to 6 hours, and stop after 12 tries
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
$$;

-- Documents waiting for their next try, for the queue runner
CREATE FUNCTION einvoice.srv_due(p_key TEXT, p_limit INT)
RETURNS JSON
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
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
$$;

-- Lets someone send a stopped document again now
CREATE FUNCTION einvoice.retry_document(p_tenant UUID, p_doc UUID)
RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  PERFORM accounting.require_member(p_tenant);
  UPDATE einvoice.documents SET next_attempt_at = now(), attempts = least(attempts, 6), updated_at = now()
  WHERE id = p_doc AND tenant_id = p_tenant AND status IN ('failed', 'queued');
  IF NOT FOUND THEN RAISE EXCEPTION 'Only documents that haven’t gone through yet can be sent again'; END IF;
END;
$$;

-- pg_cron, every 5 minutes: if anything is due, wake the queue runner on the app server
CREATE FUNCTION einvoice.kick_queue()
RETURNS BOOLEAN
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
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
$$;

-- ---------- VAT returns, worked out from the ledger ----------

-- One row per document and tax category for every invoice, credit note and bill whose ledger entry
-- falls in the period, in the base currency. Credit notes and reversals (voids) are adjustments.
CREATE FUNCTION accounting.vat_return_lines(p_tenant UUID, p_from DATE, p_to DATE)
RETURNS TABLE (source_type TEXT, source_id UUID, number TEXT, doc_date DATE, entry_date DATE, party TEXT, side TEXT,
  category TEXT, net NUMERIC, vat NUMERIC, adjustment BOOLEAN)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = ''
AS $$
  WITH ent AS (
    SELECT e.id, e.entry_date, e.source_type, e.source_id, CASE WHEN e.reversal_of IS NULL THEN 1 ELSE -1 END AS sgn
    FROM accounting.journal_entries e
    WHERE e.tenant_id = p_tenant AND e.entry_date BETWEEN p_from AND p_to AND e.source_type IN ('invoice', 'credit_note', 'bill')
  ),
  raw AS (
    SELECT 'invoice' AS source_type, i.id AS source_id, i.invoice_number AS number, i.invoice_date AS doc_date, ent.entry_date,
      coalesce(c.name, i.customer_name) AS party, 'sales' AS side, k.category,
      ent.sgn * round(round(coalesce((l->>'quantity')::numeric, 1) * coalesce((l->>'unit_price')::numeric, 0), 2) * i.exchange_rate, 2) AS net,
      ent.sgn * round(round(round(coalesce((l->>'quantity')::numeric, 1) * coalesce((l->>'unit_price')::numeric, 0), 2) * k.rate / 100, 2) * i.exchange_rate, 2) AS vat,
      ent.sgn < 0 AS adjustment
    FROM ent
    JOIN accounting.invoices i ON i.id = ent.source_id AND ent.source_type = 'invoice'
    LEFT JOIN accounting.customers c ON c.id = i.customer_id
    CROSS JOIN LATERAL jsonb_array_elements(i.line_items) l
    CROSS JOIN LATERAL einvoice.category_of(p_tenant, nullif(l->>'tax_rate_id', '')::uuid, 'sales') k
    UNION ALL
    -- A credit note takes back its share of each line of the invoice it credits
    SELECT 'credit_note', n.id, n.credit_number, n.credit_date, ent.entry_date, coalesce(c.name, i.customer_name), 'sales', k.category,
      -ent.sgn * round(round(coalesce((l->>'quantity')::numeric, 1) * coalesce((l->>'unit_price')::numeric, 0), 2) * n.amount / nullif(i.amount, 0) * i.exchange_rate, 2),
      -ent.sgn * round(round(round(coalesce((l->>'quantity')::numeric, 1) * coalesce((l->>'unit_price')::numeric, 0), 2) * k.rate / 100, 2) * n.amount / nullif(i.amount, 0) * i.exchange_rate, 2),
      true
    FROM ent
    JOIN accounting.credit_notes n ON n.id = ent.source_id AND ent.source_type = 'credit_note'
    JOIN accounting.invoices i ON i.id = n.invoice_id
    LEFT JOIN accounting.customers c ON c.id = i.customer_id
    CROSS JOIN LATERAL jsonb_array_elements(i.line_items) l
    CROSS JOIN LATERAL einvoice.category_of(p_tenant, nullif(l->>'tax_rate_id', '')::uuid, 'sales') k
    UNION ALL
    SELECT 'bill', b.id, coalesce(nullif(b.vendor_ref, ''), b.bill_number), b.bill_date, ent.entry_date, v.name, 'purchases', k.category,
      ent.sgn * round(round(coalesce((l->>'amount')::numeric, 0), 2) * b.exchange_rate, 2),
      ent.sgn * round(round(round(coalesce((l->>'amount')::numeric, 0), 2) * k.rate / 100, 2) * b.exchange_rate, 2),
      ent.sgn < 0
    FROM ent
    JOIN accounting.bills b ON b.id = ent.source_id AND ent.source_type = 'bill'
    LEFT JOIN accounting.vendors v ON v.id = b.vendor_id
    CROSS JOIN LATERAL jsonb_array_elements(b.line_items) l
    CROSS JOIN LATERAL einvoice.category_of(p_tenant, nullif(l->>'tax_rate_id', '')::uuid, 'purchases') k
  )
  SELECT r.source_type, r.source_id, r.number, r.doc_date, min(r.entry_date), r.party, r.side, r.category,
    sum(r.net), sum(r.vat), r.adjustment
  FROM raw r
  GROUP BY r.source_type, r.source_id, r.number, r.doc_date, r.party, r.side, r.category, r.adjustment;
$$;

-- Which box a line goes in. KSA boxes follow ZATCA's VAT return form; the generic layout suits most VAT/GST returns.
CREATE FUNCTION accounting.vat_box(p_layout TEXT, p_side TEXT, p_category TEXT)
RETURNS TEXT LANGUAGE sql IMMUTABLE SET search_path = ''
AS $$
  SELECT CASE
    WHEN p_category = 'O' THEN NULL
    WHEN p_layout = 'ksa_vat' AND p_side = 'sales' THEN
      CASE p_category WHEN 'ZC' THEN '2' WHEN 'Z' THEN '3' WHEN 'ZX' THEN '4' WHEN 'E' THEN '5' ELSE '1' END
    WHEN p_layout = 'ksa_vat' THEN
      CASE p_category WHEN 'IMP' THEN '8' WHEN 'RCM' THEN '9' WHEN 'E' THEN '11' WHEN 'S' THEN '7' ELSE '10' END
    WHEN p_side = 'sales' THEN
      CASE p_category WHEN 'Z' THEN '2' WHEN 'ZC' THEN '2' WHEN 'ZX' THEN '3' WHEN 'E' THEN '4' ELSE '1' END
    ELSE
      CASE p_category WHEN 'S' THEN '6' WHEN 'IMP' THEN '6' WHEN 'RCM' THEN '6' ELSE '7' END
  END;
$$;

CREATE FUNCTION accounting.vat_return(p_tenant UUID, p_from DATE, p_to DATE, p_layout TEXT, p_corrections NUMERIC, p_carried NUMERIC)
RETURNS JSONB
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  base TEXT := accounting.base_currency(p_tenant);
  rate NUMERIC := (SELECT sar_rate FROM einvoice.tax_settings WHERE tenant_id = p_tenant);
  factor NUMERIC := 1;
  currency TEXT := base;
  lines JSONB;
  boxes JSONB := '[]'::jsonb;
  b RECORD;
  labels TEXT[][];
  sales_vat NUMERIC; purchase_vat NUMERIC; rcm_vat NUMERIC; due NUMERIC;
  ledger JSONB;
  corr NUMERIC := round(coalesce(p_corrections, 0), 2);
  carried NUMERIC := round(coalesce(p_carried, 0), 2);
BEGIN
  IF p_layout NOT IN ('ksa_vat', 'generic') THEN RAISE EXCEPTION 'Choose a return layout'; END IF;
  IF p_layout = 'ksa_vat' AND base <> 'SAR' AND rate IS NOT NULL THEN
    factor := rate;
    currency := 'SAR';
  END IF;

  SELECT coalesce(jsonb_agg(jsonb_build_object('source_type', l.source_type, 'source_id', l.source_id, 'number', l.number,
      'doc_date', l.doc_date, 'entry_date', l.entry_date, 'party', l.party, 'side', l.side, 'category', l.category,
      'net', round(l.net * factor, 2), 'vat', round(l.vat * factor, 2), 'adjustment', l.adjustment,
      'box', accounting.vat_box(p_layout, l.side, l.category)) ORDER BY l.side DESC, l.entry_date, l.number), '[]'::jsonb)
  INTO lines
  FROM accounting.vat_return_lines(p_tenant, p_from, p_to) l;

  IF p_layout = 'ksa_vat' THEN
    labels := ARRAY[
      ['1', 'Standard rated sales'],
      ['2', 'Private healthcare, private education and first house sales to citizens'],
      ['3', 'Zero rated domestic sales'],
      ['4', 'Exports'],
      ['5', 'Exempt sales'],
      ['7', 'Standard rated domestic purchases'],
      ['8', 'Imports subject to VAT paid at customs'],
      ['9', 'Imports subject to VAT accounted for through reverse charge'],
      ['10', 'Zero rated purchases'],
      ['11', 'Exempt purchases']];
  ELSE
    labels := ARRAY[
      ['1', 'Sales at standard and reduced rates'],
      ['2', 'Zero-rated sales'],
      ['3', 'Exports'],
      ['4', 'Exempt sales'],
      ['6', 'Purchases with VAT you can reclaim'],
      ['7', 'Zero-rated and exempt purchases']];
  END IF;

  FOR i IN 1 .. array_length(labels, 1) LOOP
    SELECT
      coalesce(sum((x->>'net')::numeric) FILTER (WHERE NOT (x->>'adjustment')::boolean), 0) AS amount,
      coalesce(sum((x->>'net')::numeric) FILTER (WHERE (x->>'adjustment')::boolean), 0) AS adjustment,
      coalesce(sum((x->>'vat')::numeric), 0) AS vat
    INTO b FROM jsonb_array_elements(lines) x WHERE x->>'box' = labels[i][1];
    boxes := boxes || jsonb_build_object('box', labels[i][1], 'label', labels[i][2], 'amount', b.amount, 'adjustment', b.adjustment, 'vat', b.vat,
      'side', CASE WHEN (p_layout = 'ksa_vat' AND labels[i][1]::int <= 5) OR (p_layout = 'generic' AND labels[i][1]::int <= 4) THEN 'sales' ELSE 'purchases' END,
      'kind', 'line');
  END LOOP;

  SELECT coalesce(sum((x->>'vat')::numeric) FILTER (WHERE x->>'side' = 'sales' AND x->>'box' IS NOT NULL), 0),
         coalesce(sum((x->>'vat')::numeric) FILTER (WHERE x->>'side' = 'purchases' AND x->>'box' IS NOT NULL), 0),
         coalesce(sum((x->>'vat')::numeric) FILTER (WHERE x->>'side' = 'purchases' AND x->>'category' = 'RCM'), 0)
    INTO sales_vat, purchase_vat, rcm_vat
  FROM jsonb_array_elements(lines) x;
  -- Reverse-charge VAT is due and reclaimable at once, so it counts on both sides and nets to zero
  due := sales_vat + rcm_vat - purchase_vat;

  IF p_layout = 'ksa_vat' THEN
    boxes := boxes
      || (SELECT jsonb_build_object('box', '6', 'label', 'Total sales', 'side', 'sales', 'kind', 'total',
            'amount', sum((x->>'amount')::numeric), 'adjustment', sum((x->>'adjustment')::numeric), 'vat', sum((x->>'vat')::numeric))
          FROM jsonb_array_elements(boxes) x WHERE x->>'side' = 'sales')
      || (SELECT jsonb_build_object('box', '12', 'label', 'Total purchases', 'side', 'purchases', 'kind', 'total',
            'amount', sum((x->>'amount')::numeric), 'adjustment', sum((x->>'adjustment')::numeric), 'vat', sum((x->>'vat')::numeric))
          FROM jsonb_array_elements(boxes) x WHERE x->>'side' = 'purchases')
      || jsonb_build_object('box', '13', 'label', 'Total VAT due for current period', 'kind', 'result', 'vat', due)
      || jsonb_build_object('box', '14', 'label', 'Corrections from previous period (between SAR ±5,000)', 'kind', 'input', 'vat', corr)
      || jsonb_build_object('box', '15', 'label', 'VAT credit carried forward from previous period(s)', 'kind', 'input', 'vat', carried)
      || jsonb_build_object('box', '16', 'label', 'Net VAT due (or reclaimed)', 'kind', 'result', 'vat', due + corr - carried);
  ELSE
    boxes := boxes
      || (SELECT jsonb_build_object('box', '5', 'label', 'Total sales and output VAT', 'side', 'sales', 'kind', 'total',
            'amount', sum((x->>'amount')::numeric), 'adjustment', sum((x->>'adjustment')::numeric), 'vat', sum((x->>'vat')::numeric))
          FROM jsonb_array_elements(boxes) x WHERE x->>'side' = 'sales')
      || (SELECT jsonb_build_object('box', '8', 'label', 'Total purchases and input VAT', 'side', 'purchases', 'kind', 'total',
            'amount', sum((x->>'amount')::numeric), 'adjustment', sum((x->>'adjustment')::numeric), 'vat', sum((x->>'vat')::numeric))
          FROM jsonb_array_elements(boxes) x WHERE x->>'side' = 'purchases')
      || jsonb_build_object('box', '9', 'label', 'VAT for the period (output less input)', 'kind', 'result', 'vat', due)
      || jsonb_build_object('box', '10', 'label', 'Corrections from earlier periods', 'kind', 'input', 'vat', corr)
      || jsonb_build_object('box', '11', 'label', 'Credit carried forward', 'kind', 'input', 'vat', carried)
      || jsonb_build_object('box', '12', 'label', 'Net VAT payable (or reclaimable)', 'kind', 'result', 'vat', due + corr - carried);
  END IF;

  -- The same period straight from the tax account, so differences show up
  SELECT jsonb_build_object(
      'sales_vat', round(coalesce(sum(jl.credit - jl.debit) FILTER (WHERE e.source_type IN ('invoice', 'credit_note')), 0) * factor, 2),
      'purchase_vat', round(coalesce(sum(jl.debit - jl.credit) FILTER (WHERE e.source_type = 'bill'), 0) * factor, 2),
      'other', round(coalesce(sum(jl.credit - jl.debit) FILTER (WHERE e.source_type NOT IN ('invoice', 'credit_note', 'bill')), 0) * factor, 2))
  INTO ledger
  FROM accounting.journal_lines jl
  JOIN accounting.journal_entries e ON e.id = jl.entry_id
  JOIN accounting.accounts a ON a.id = jl.account_id
  WHERE jl.tenant_id = p_tenant AND a.code = '2100' AND e.entry_date BETWEEN p_from AND p_to;

  RETURN jsonb_build_object(
    'layout', p_layout, 'from', p_from, 'to', p_to, 'currency', currency, 'base_currency', base, 'factor', factor,
    'needs_rate', p_layout = 'ksa_vat' AND base <> 'SAR' AND rate IS NULL,
    'boxes', boxes, 'lines', lines,
    'out_of_scope', (SELECT jsonb_build_object(
        'sales', coalesce(sum((x->>'net')::numeric) FILTER (WHERE x->>'side' = 'sales'), 0),
        'purchases', coalesce(sum((x->>'net')::numeric) FILTER (WHERE x->>'side' = 'purchases'), 0))
      FROM jsonb_array_elements(lines) x WHERE x->>'box' IS NULL),
    'ledger', ledger || jsonb_build_object(
      'boxes_sales_vat', sales_vat, 'boxes_purchase_vat', purchase_vat,
      'difference', round((ledger->>'sales_vat')::numeric - sales_vat - ((ledger->>'purchase_vat')::numeric - purchase_vat), 2)));
END;
$$;

-- ---------- VAT returns: what the screen reads and saves ----------

CREATE FUNCTION einvoice.tax_overview(p_tenant UUID)
RETURNS JSON
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  result JSON;
BEGIN
  PERFORM einvoice.require_viewer(p_tenant);
  SELECT json_build_object(
    'base_currency', accounting.base_currency(p_tenant),
    'lock_date', (SELECT lock_date FROM accounting.settings WHERE tenant_id = p_tenant),
    'settings', (SELECT row_to_json(s) FROM einvoice.tax_settings s WHERE s.tenant_id = p_tenant),
    'ksa', EXISTS (SELECT 1 FROM einvoice.profiles WHERE tenant_id = p_tenant AND scheme = 'zatca'),
    'returns', coalesce((SELECT json_agg(json_build_object('id', r.id, 'layout', r.layout, 'period_from', r.period_from, 'period_to', r.period_to,
        'status', r.status, 'filed_on', r.filed_on, 'filed_reference', r.filed_reference, 'created_at', r.created_at,
        'net', CASE WHEN r.status = 'filed' THEN (SELECT (x->>'vat')::numeric FROM jsonb_array_elements(r.filed_snapshot->'boxes') x
          WHERE x->>'box' = CASE r.layout WHEN 'ksa_vat' THEN '16' ELSE '12' END) END,
        'currency', r.filed_snapshot->>'currency') ORDER BY r.period_from DESC)
      FROM einvoice.tax_returns r WHERE r.tenant_id = p_tenant), '[]'::json),
    'rates', coalesce((SELECT json_agg(json_build_object('id', t.id, 'name', t.name, 'rate', t.rate, 'is_active', t.is_active,
        'category', c.category, 'exemption_code', c.exemption_code, 'exemption_reason', c.exemption_reason) ORDER BY t.rate DESC, t.name)
      FROM accounting.tax_rates t LEFT JOIN einvoice.tax_categories c ON c.tax_rate_id = t.id WHERE t.tenant_id = p_tenant), '[]'::json)
  ) INTO result;
  RETURN result;
END;
$$;

-- A return for any period, before saving it
CREATE FUNCTION einvoice.preview_tax_return(p_tenant UUID, p_layout TEXT, p_from DATE, p_to DATE)
RETURNS JSONB
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  PERFORM einvoice.require_viewer(p_tenant);
  IF p_from IS NULL OR p_to IS NULL OR p_to < p_from THEN RAISE EXCEPTION 'Choose a period that ends after it starts'; END IF;
  IF p_to - p_from > 366 THEN RAISE EXCEPTION 'A return covers at most a year'; END IF;
  RETURN accounting.vat_return(p_tenant, p_from, p_to, p_layout, 0, 0);
END;
$$;

CREATE FUNCTION einvoice.create_tax_return(p_tenant UUID, p_layout TEXT, p_from DATE, p_to DATE)
RETURNS UUID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v_id UUID;
  clash einvoice.tax_returns;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF p_layout NOT IN ('ksa_vat', 'generic') THEN RAISE EXCEPTION 'Choose a return layout'; END IF;
  IF p_from IS NULL OR p_to IS NULL OR p_to < p_from THEN RAISE EXCEPTION 'Choose a period that ends after it starts'; END IF;
  IF p_to - p_from > 366 THEN RAISE EXCEPTION 'A return covers at most a year'; END IF;
  SELECT * INTO clash FROM einvoice.tax_returns WHERE tenant_id = p_tenant AND layout = p_layout
    AND daterange(period_from, period_to, '[]') && daterange(p_from, p_to, '[]') LIMIT 1;
  IF FOUND THEN
    RAISE EXCEPTION 'There is already a return for % to %, which overlaps this period', to_char(clash.period_from, 'FMDD Mon YYYY'), to_char(clash.period_to, 'FMDD Mon YYYY');
  END IF;
  INSERT INTO einvoice.tax_returns (tenant_id, layout, period_from, period_to, created_by)
    VALUES (p_tenant, p_layout, p_from, p_to, auth.uid()) RETURNING id INTO v_id;
  RETURN v_id;
END;
$$;

CREATE FUNCTION einvoice.tax_return(p_tenant UUID, p_id UUID)
RETURNS JSONB
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  r einvoice.tax_returns;
  live JSONB;
BEGIN
  PERFORM einvoice.require_viewer(p_tenant);
  SELECT * INTO r FROM einvoice.tax_returns WHERE id = p_id AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
  live := accounting.vat_return(p_tenant, r.period_from, r.period_to, r.layout, r.corrections, r.credit_carried);
  RETURN (to_jsonb(r) - 'filed_snapshot') || jsonb_build_object(
    'figures', CASE WHEN r.status = 'filed' THEN r.filed_snapshot ELSE live END,
    -- After filing, anything posted into the period since shows here as a difference to correct next time
    'changed_since_filing', CASE WHEN r.status = 'filed' THEN
      round((SELECT (x->>'vat')::numeric FROM jsonb_array_elements(live->'boxes') x WHERE x->>'box' = CASE r.layout WHEN 'ksa_vat' THEN '13' ELSE '9' END)
        - (SELECT (x->>'vat')::numeric FROM jsonb_array_elements(r.filed_snapshot->'boxes') x WHERE x->>'box' = CASE r.layout WHEN 'ksa_vat' THEN '13' ELSE '9' END), 2) END,
    'lock_date', (SELECT lock_date FROM accounting.settings WHERE tenant_id = p_tenant));
END;
$$;

CREATE FUNCTION einvoice.save_tax_return(p_tenant UUID, p_id UUID, p_data JSONB)
RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v_corr NUMERIC := coalesce(nullif(p_data->>'corrections', '')::numeric, 0);
  v_carried NUMERIC := coalesce(nullif(p_data->>'credit_carried', '')::numeric, 0);
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF v_carried < 0 THEN RAISE EXCEPTION 'Credit carried forward can''t be negative'; END IF;
  UPDATE einvoice.tax_returns SET corrections = round(v_corr, 2), credit_carried = round(v_carried, 2),
    notes = left(nullif(btrim(coalesce(p_data->>'notes', '')), ''), 2000), updated_at = now()
  WHERE id = p_id AND tenant_id = p_tenant AND status = 'draft';
  IF NOT FOUND THEN RAISE EXCEPTION 'A filed return can’t be changed. Put corrections in the next one.'; END IF;
END;
$$;

CREATE FUNCTION einvoice.delete_tax_return(p_tenant UUID, p_id UUID)
RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  PERFORM accounting.require_member(p_tenant);
  DELETE FROM einvoice.tax_returns WHERE id = p_id AND tenant_id = p_tenant AND status = 'draft';
  IF NOT FOUND THEN RAISE EXCEPTION 'Only draft returns can be deleted'; END IF;
END;
$$;

-- Freezes the figures, records the filing, and (by default) locks the books to the period end
CREATE FUNCTION einvoice.file_tax_return(p_tenant UUID, p_id UUID, p_reference TEXT, p_filed_on DATE, p_lock BOOLEAN)
RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  r einvoice.tax_returns;
  figures JSONB;
  current_lock DATE;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  SELECT * INTO r FROM einvoice.tax_returns WHERE id = p_id AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
  IF r.status = 'filed' THEN RAISE EXCEPTION 'This return is already filed'; END IF;
  IF r.period_to >= current_date THEN RAISE EXCEPTION 'You can file once the period has ended, after %', to_char(r.period_to, 'FMDD Mon YYYY'); END IF;
  IF p_filed_on IS NULL OR p_filed_on > current_date THEN RAISE EXCEPTION 'Enter the date you filed it, today or earlier'; END IF;
  IF p_filed_on < r.period_to THEN RAISE EXCEPTION 'The filing date can''t be before the end of the period'; END IF;
  IF nullif(btrim(coalesce(p_reference, '')), '') IS NULL THEN RAISE EXCEPTION 'Enter the reference the tax authority gave you'; END IF;
  figures := accounting.vat_return(p_tenant, r.period_from, r.period_to, r.layout, r.corrections, r.credit_carried);
  IF r.layout = 'ksa_vat' AND (figures->>'needs_rate')::boolean THEN
    RAISE EXCEPTION 'Your books are in %, and ZATCA needs riyals. Set the riyal exchange rate first.', figures->>'base_currency';
  END IF;
  UPDATE einvoice.tax_returns SET status = 'filed', filed_on = p_filed_on, filed_reference = left(btrim(p_reference), 100),
    filed_by = auth.uid(), filed_snapshot = figures || jsonb_build_object('filed_at', now()), updated_at = now()
  WHERE id = p_id;
  IF coalesce(p_lock, true) THEN
    SELECT lock_date INTO current_lock FROM accounting.settings WHERE tenant_id = p_tenant;
    IF current_lock IS NULL OR current_lock < r.period_to THEN
      INSERT INTO accounting.settings (tenant_id, lock_date) VALUES (p_tenant, r.period_to)
        ON CONFLICT (tenant_id) DO UPDATE SET lock_date = r.period_to, updated_at = now();
    END IF;
  END IF;
END;
$$;

-- ---------- Access ----------

REVOKE ALL ON FUNCTION einvoice.first_pih(), einvoice.require_viewer(UUID), einvoice.require_server(TEXT, UUID),
  einvoice.secret_name(UUID, TEXT, TEXT), einvoice.put_secret(TEXT, TEXT), einvoice.get_secret(TEXT), einvoice.has_secret(TEXT),
  einvoice.category_of(UUID, UUID, TEXT), einvoice.overview(UUID), einvoice.document_detail(UUID, UUID),
  einvoice.save_profile(UUID, JSONB), einvoice.save_tax_category(UUID, UUID, JSONB), einvoice.save_tax_settings(UUID, JSONB),
  einvoice.save_buyer(UUID, UUID, JSONB), einvoice.srv_context(TEXT, UUID), einvoice.srv_onboarding(TEXT, UUID, JSONB),
  einvoice.srv_source(TEXT, UUID, TEXT, UUID), einvoice.srv_reserve(TEXT, UUID, JSONB), einvoice.srv_signed(TEXT, UUID, UUID, JSONB),
  einvoice.srv_release(TEXT, UUID, UUID, TEXT), einvoice.srv_claim(TEXT, UUID, UUID), einvoice.srv_result(TEXT, UUID, UUID, JSONB),
  einvoice.srv_due(TEXT, INT), einvoice.retry_document(UUID, UUID), einvoice.kick_queue(),
  accounting.vat_return_lines(UUID, DATE, DATE), accounting.vat_box(TEXT, TEXT, TEXT),
  accounting.vat_return(UUID, DATE, DATE, TEXT, NUMERIC, NUMERIC), einvoice.tax_overview(UUID),
  einvoice.preview_tax_return(UUID, TEXT, DATE, DATE), einvoice.create_tax_return(UUID, TEXT, DATE, DATE),
  einvoice.tax_return(UUID, UUID), einvoice.save_tax_return(UUID, UUID, JSONB), einvoice.delete_tax_return(UUID, UUID),
  einvoice.file_tax_return(UUID, UUID, TEXT, DATE, BOOLEAN)
  FROM public, anon, authenticated;

GRANT EXECUTE ON FUNCTION einvoice.overview(UUID), einvoice.document_detail(UUID, UUID), einvoice.save_profile(UUID, JSONB),
  einvoice.save_tax_category(UUID, UUID, JSONB), einvoice.save_tax_settings(UUID, JSONB), einvoice.save_buyer(UUID, UUID, JSONB),
  einvoice.retry_document(UUID, UUID), einvoice.tax_overview(UUID), einvoice.preview_tax_return(UUID, TEXT, DATE, DATE),
  einvoice.create_tax_return(UUID, TEXT, DATE, DATE), einvoice.tax_return(UUID, UUID), einvoice.save_tax_return(UUID, UUID, JSONB),
  einvoice.delete_tax_return(UUID, UUID), einvoice.file_tax_return(UUID, UUID, TEXT, DATE, BOOLEAN)
  TO authenticated;

-- The server routes call these as the signed-in user (or, for the queue, with no user); each one
-- refuses without the server key
GRANT EXECUTE ON FUNCTION einvoice.srv_context(TEXT, UUID), einvoice.srv_onboarding(TEXT, UUID, JSONB),
  einvoice.srv_source(TEXT, UUID, TEXT, UUID), einvoice.srv_reserve(TEXT, UUID, JSONB), einvoice.srv_signed(TEXT, UUID, UUID, JSONB),
  einvoice.srv_release(TEXT, UUID, UUID, TEXT), einvoice.srv_claim(TEXT, UUID, UUID), einvoice.srv_result(TEXT, UUID, UUID, JSONB),
  einvoice.srv_due(TEXT, INT)
  TO anon, authenticated;
GRANT USAGE ON SCHEMA einvoice TO anon;

SELECT cron.schedule('einvoice-queue', '*/5 * * * *', 'SELECT einvoice.kick_queue()');
NOTIFY pgrst, 'reload schema';
