-- 1020: Malaysia LHDN MyInvois, built into the ERP (no third-party provider).
--   Each sales invoice, credit note or debit note is turned into a UBL 2.1 JSON e-invoice
--   (version 1.1 signed with the company's digital certificate, or version 1.0 unsigned where
--   LHDN still accepts it), submitted to the MyInvois API, and LHDN's answer is stored here:
--   the document UUID, the long ID and the validation link that goes on the invoice as a QR code.
--   Sales to the public (no buyer TIN) can be rolled into one consolidated e-invoice per month.
--   Validated documents can be cancelled within 72 hours.
-- Credentials (client ID, client secret, the signing certificate and its private key) live in
-- Vault, named myinvois_<tenant>_<env>_<kind>, and are read only by the einvoice.my_srv_* functions,
-- which need the server key (einvoice.require_server). They never go to the browser.
-- The calls to LHDN are made by frontend/pages/api/myinvois/*.
-- Why new tables rather than einvoice.documents: that table is built around ZATCA's signed hash
-- chain (icv, previous hash, XML); MyInvois documents carry a submission UID, a long ID, a
-- validation status that arrives later and a cancel window, like the FBR tables do.

-- ---------------------------------------------------------------- scheme
INSERT INTO einvoice.schemes (code, country, country_name, name, authority, status, adapter, note, sort)
VALUES ('myinvois', 'MY', 'Malaysia', 'MyInvois', 'Inland Revenue Board of Malaysia (LHDN)', 'live', 'myinvois',
  'E-invoices are submitted to LHDN MyInvois and come back with a UUID and a validation link for the QR code. Phased in by turnover since August 2024.', 7)
ON CONFLICT (code) DO UPDATE SET name = EXCLUDED.name, authority = EXCLUDED.authority, status = EXCLUDED.status,
  adapter = EXCLUDED.adapter, note = EXCLUDED.note;

-- ---------------------------------------------------------------- tables
CREATE TABLE IF NOT EXISTS einvoice.my_settings (
  tenant_id uuid PRIMARY KEY REFERENCES public.tenants(id) ON DELETE CASCADE,
  environment text NOT NULL DEFAULT 'sandbox' CHECK (environment IN ('sandbox', 'production')),
  enabled boolean NOT NULL DEFAULT false,
  auto_submit boolean NOT NULL DEFAULT false,      -- submit each invoice as soon as it is issued
  supplier_name text CHECK (length(supplier_name) <= 300),
  tin text CHECK (tin IS NULL OR tin ~ '^[A-Z0-9]{8,14}$'),
  id_type text NOT NULL DEFAULT 'BRN' CHECK (id_type IN ('BRN', 'NRIC', 'PASSPORT', 'ARMY')),
  id_value text CHECK (length(id_value) <= 30),
  sst_number text CHECK (length(sst_number) <= 35),    -- 'NA' when not registered
  ttx_number text CHECK (length(ttx_number) <= 17),    -- tourism tax, 'NA' when not registered
  msic_code text CHECK (msic_code IS NULL OR msic_code ~ '^[0-9]{5}$'),
  business_activity text CHECK (length(business_activity) <= 300),
  address1 text CHECK (length(address1) <= 150),
  address2 text CHECK (length(address2) <= 150),
  address3 text CHECK (length(address3) <= 150),
  postcode text CHECK (length(postcode) <= 10),
  city text CHECK (length(city) <= 50),
  state_code text CHECK (state_code IS NULL OR state_code ~ '^[0-9]{2}$'),
  country_code text NOT NULL DEFAULT 'MYS' CHECK (country_code ~ '^[A-Z]{3}$'),
  phone text CHECK (length(phone) <= 20),
  email text CHECK (length(email) <= 320),
  default_classification text NOT NULL DEFAULT '022' CHECK (default_classification ~ '^[0-9]{3}$'),
  default_tax_type text NOT NULL DEFAULT '06' CHECK (default_tax_type IN ('01', '02', '03', '04', '05', '06', 'E')),
  default_unit text NOT NULL DEFAULT 'C62' CHECK (length(default_unit) <= 5),
  intermediary_tin text CHECK (intermediary_tin IS NULL OR intermediary_tin ~ '^[A-Z0-9]{8,14}$'), -- set when an intermediary submits for this company
  updated_by uuid REFERENCES auth.users(id) ON DELETE SET NULL,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now()
);

-- MyInvois details for a customer (buyer)
CREATE TABLE IF NOT EXISTS einvoice.my_buyers (
  customer_id uuid PRIMARY KEY REFERENCES accounting.customers(id) ON DELETE CASCADE,
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  tin text CHECK (tin IS NULL OR tin ~ '^[A-Z0-9]{8,14}$'),
  id_type text CHECK (id_type IS NULL OR id_type IN ('BRN', 'NRIC', 'PASSPORT', 'ARMY')),
  id_value text CHECK (length(id_value) <= 30),
  sst_number text CHECK (length(sst_number) <= 35),
  address1 text CHECK (length(address1) <= 150),
  postcode text CHECK (length(postcode) <= 10),
  city text CHECK (length(city) <= 50),
  state_code text CHECK (state_code IS NULL OR state_code ~ '^[0-9]{2}$'),
  country_code text CHECK (country_code IS NULL OR country_code ~ '^[A-Z]{3}$'),
  phone text CHECK (length(phone) <= 20),
  email text CHECK (length(email) <= 320),
  updated_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS my_buyers_tenant ON einvoice.my_buyers (tenant_id);

-- MyInvois details for a tax rate: which LHDN tax type it is
CREATE TABLE IF NOT EXISTS einvoice.my_tax_rates (
  tax_rate_id uuid PRIMARY KEY REFERENCES accounting.tax_rates(id) ON DELETE CASCADE,
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  tax_type text NOT NULL CHECK (tax_type IN ('01', '02', '03', '04', '05', '06', 'E')),
  exemption_reason text CHECK (length(exemption_reason) <= 300),
  updated_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS my_tax_rates_tenant ON einvoice.my_tax_rates (tenant_id);

-- MyInvois details for a stock item: classification code, unit, tariff code
CREATE TABLE IF NOT EXISTS einvoice.my_items (
  item_id uuid PRIMARY KEY REFERENCES inventory.items(id) ON DELETE CASCADE,
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  classification text CHECK (classification IS NULL OR classification ~ '^[0-9]{3}$'),
  unit_code text CHECK (length(unit_code) <= 5),
  tariff_code text CHECK (length(tariff_code) <= 20),
  updated_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS my_items_tenant ON einvoice.my_items (tenant_id);

-- One row per e-invoice per environment
CREATE TABLE IF NOT EXISTS einvoice.my_documents (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  environment text NOT NULL CHECK (environment IN ('sandbox', 'production')),
  doc_type text NOT NULL CHECK (doc_type IN ('01', '02', '03', '04')),   -- invoice, credit note, debit note, refund note
  source_type text NOT NULL CHECK (source_type IN ('invoice', 'credit_note', 'debit_note', 'consolidated')),
  source_id uuid NOT NULL,                         -- the invoice or credit note; for consolidated, the document's own id
  period_start date,                               -- consolidated only
  period_end date,
  number text,
  customer_name text,
  currency text,
  total numeric(16,2),
  tax numeric(16,2),
  status text NOT NULL DEFAULT 'queued'
    CHECK (status IN ('queued', 'sending', 'submitted', 'valid', 'invalid', 'rejected', 'failed', 'cancelled', 'demo')),
  version text CHECK (version IN ('1.0', '1.1')),
  submission_uid text CHECK (length(submission_uid) <= 60),
  uuid text CHECK (length(uuid) <= 60),
  long_id text CHECK (length(long_id) <= 120),
  validation_link text CHECK (length(validation_link) <= 300),
  doc_hash text CHECK (length(doc_hash) <= 128),
  payload jsonb,
  response jsonb,
  errors jsonb NOT NULL DEFAULT '[]',
  http_status integer,
  attempts integer NOT NULL DEFAULT 0,
  next_attempt_at timestamptz NOT NULL DEFAULT now(),
  claimed_at timestamptz,
  submitted_at timestamptz,
  validated_at timestamptz,
  cancelled_at timestamptz,
  cancel_reason text CHECK (length(cancel_reason) <= 300),
  created_by uuid REFERENCES auth.users(id) ON DELETE SET NULL,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (tenant_id, environment, source_type, source_id)
);
CREATE INDEX IF NOT EXISTS my_documents_due ON einvoice.my_documents (next_attempt_at) WHERE status IN ('queued', 'failed', 'sending', 'submitted');
CREATE INDEX IF NOT EXISTS my_documents_tenant ON einvoice.my_documents (tenant_id, created_at DESC);
CREATE INDEX IF NOT EXISTS my_documents_source ON einvoice.my_documents (source_id);

-- Which sales went into which consolidated e-invoice, so no sale is counted twice
CREATE TABLE IF NOT EXISTS einvoice.my_consolidated_sources (
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  environment text NOT NULL,
  source_type text NOT NULL CHECK (source_type IN ('invoice', 'order')),
  source_id uuid NOT NULL,
  document_id uuid NOT NULL REFERENCES einvoice.my_documents(id) ON DELETE CASCADE,
  PRIMARY KEY (environment, source_type, source_id)
);
CREATE INDEX IF NOT EXISTS my_consolidated_sources_doc ON einvoice.my_consolidated_sources (document_id);

ALTER TABLE einvoice.my_settings ENABLE ROW LEVEL SECURITY;
ALTER TABLE einvoice.my_buyers ENABLE ROW LEVEL SECURITY;
ALTER TABLE einvoice.my_tax_rates ENABLE ROW LEVEL SECURITY;
ALTER TABLE einvoice.my_items ENABLE ROW LEVEL SECURITY;
ALTER TABLE einvoice.my_documents ENABLE ROW LEVEL SECURITY;
ALTER TABLE einvoice.my_consolidated_sources ENABLE ROW LEVEL SECURITY;
-- No policies: everything goes through the functions below.
REVOKE ALL ON einvoice.my_settings, einvoice.my_buyers, einvoice.my_tax_rates, einvoice.my_items, einvoice.my_documents,
  einvoice.my_consolidated_sources FROM PUBLIC, anon, authenticated;

-- ---------------------------------------------------------------- helpers
CREATE OR REPLACE FUNCTION einvoice.my_secret_name(p_tenant uuid, p_env text, p_kind text)
RETURNS text LANGUAGE sql IMMUTABLE SET search_path TO ''
AS $$ SELECT 'myinvois_' || p_tenant::text || '_' || p_env || '_' || p_kind $$;

-- A sale is B2C (goes into the consolidated e-invoice) when the buyer has no TIN on file
CREATE OR REPLACE FUNCTION einvoice.my_buyer_tin(p_tenant uuid, p_customer uuid)
RETURNS text LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO ''
AS $$
  SELECT coalesce(b.tin, CASE WHEN upper(regexp_replace(coalesce(c.tax_number, ''), '[^A-Za-z0-9]', '', 'g')) ~ '^(C|IG|SG|OG|D|E|F|FA|PT|TA|TC|TN|TR|TP|J|LE)[0-9]{8,12}$'
    THEN upper(regexp_replace(c.tax_number, '[^A-Za-z0-9]', '', 'g')) END)
  FROM accounting.customers c LEFT JOIN einvoice.my_buyers b ON b.customer_id = c.id
  WHERE c.id = p_customer AND c.tenant_id = p_tenant
$$;

-- Plain row for the browser
CREATE OR REPLACE FUNCTION einvoice.my_doc_json(d einvoice.my_documents)
RETURNS jsonb LANGUAGE sql STABLE SET search_path TO ''
AS $$ SELECT jsonb_build_object('id', d.id, 'environment', d.environment, 'doc_type', d.doc_type, 'source_type', d.source_type,
  'source_id', d.source_id, 'period_start', d.period_start, 'period_end', d.period_end, 'number', d.number,
  'customer_name', d.customer_name, 'currency', d.currency, 'total', d.total, 'tax', d.tax, 'status', d.status, 'version', d.version,
  'submission_uid', d.submission_uid, 'uuid', d.uuid, 'long_id', d.long_id, 'validation_link', d.validation_link,
  'errors', d.errors, 'http_status', d.http_status, 'attempts', d.attempts, 'next_attempt_at', d.next_attempt_at,
  'submitted_at', d.submitted_at, 'validated_at', d.validated_at, 'cancelled_at', d.cancelled_at, 'cancel_reason', d.cancel_reason,
  'cancel_until', CASE WHEN d.status = 'valid' AND d.validated_at IS NOT NULL THEN d.validated_at + interval '72 hours' END,
  'created_at', d.created_at, 'updated_at', d.updated_at) $$;

-- ---------------------------------------------------------------- browser functions
CREATE OR REPLACE FUNCTION einvoice.my_overview(p_tenant uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $$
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
    -- invoices and credit notes not yet sent, with whether the buyer has a TIN (B2B) or not (B2C)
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
$$;

CREATE OR REPLACE FUNCTION einvoice.my_save_settings(p_tenant uuid, p_data jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE
  v_tin text := nullif(upper(regexp_replace(coalesce(p_data->>'tin', ''), '[^A-Za-z0-9]', '', 'g')), '');
  v_msic text := nullif(btrim(p_data->>'msic_code'), '');
  v_state text := nullif(btrim(p_data->>'state_code'), '');
  v_inter text := nullif(upper(regexp_replace(coalesce(p_data->>'intermediary_tin', ''), '[^A-Za-z0-9]', '', 'g')), '');
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF p_data IS NULL OR jsonb_typeof(p_data) <> 'object' THEN RAISE EXCEPTION 'Nothing to save'; END IF;
  IF v_tin IS NOT NULL AND v_tin !~ '^[A-Z0-9]{8,14}$' THEN
    RAISE EXCEPTION 'A Malaysian TIN looks like C25845632020 or IG21136626090: letters then digits, no spaces';
  END IF;
  IF v_msic IS NOT NULL AND v_msic !~ '^[0-9]{5}$' THEN RAISE EXCEPTION 'The MSIC code has 5 digits (for example 46510)'; END IF;
  IF v_state IS NOT NULL AND v_state !~ '^[0-9]{2}$' THEN RAISE EXCEPTION 'Choose your state from the list'; END IF;
  IF p_data->>'default_tax_type' IS NOT NULL AND p_data->>'default_tax_type' NOT IN ('01', '02', '03', '04', '05', '06', 'E') THEN
    RAISE EXCEPTION 'Choose a tax type from the list';
  END IF;
  INSERT INTO einvoice.my_settings AS t (tenant_id, environment, enabled, auto_submit, supplier_name, tin, id_type, id_value, sst_number,
    ttx_number, msic_code, business_activity, address1, address2, address3, postcode, city, state_code, country_code, phone, email,
    default_classification, default_tax_type, default_unit, intermediary_tin, updated_by)
  VALUES (p_tenant,
    CASE WHEN p_data->>'environment' = 'production' THEN 'production' ELSE 'sandbox' END,
    coalesce((p_data->>'enabled')::boolean, false), coalesce((p_data->>'auto_submit')::boolean, false),
    nullif(btrim(p_data->>'supplier_name'), ''), v_tin,
    CASE WHEN p_data->>'id_type' IN ('BRN', 'NRIC', 'PASSPORT', 'ARMY') THEN p_data->>'id_type' ELSE 'BRN' END,
    nullif(regexp_replace(coalesce(p_data->>'id_value', ''), '\s', '', 'g'), ''),
    coalesce(nullif(btrim(p_data->>'sst_number'), ''), 'NA'), coalesce(nullif(btrim(p_data->>'ttx_number'), ''), 'NA'),
    v_msic, nullif(btrim(p_data->>'business_activity'), ''),
    nullif(btrim(p_data->>'address1'), ''), nullif(btrim(p_data->>'address2'), ''), nullif(btrim(p_data->>'address3'), ''),
    nullif(btrim(p_data->>'postcode'), ''), nullif(btrim(p_data->>'city'), ''), v_state,
    coalesce(nullif(upper(btrim(p_data->>'country_code')), ''), 'MYS'),
    nullif(btrim(p_data->>'phone'), ''), nullif(btrim(p_data->>'email'), ''),
    coalesce(nullif(btrim(p_data->>'default_classification'), ''), '022'), coalesce(nullif(p_data->>'default_tax_type', ''), '06'),
    coalesce(nullif(upper(btrim(p_data->>'default_unit')), ''), 'C62'), v_inter, auth.uid())
  ON CONFLICT (tenant_id) DO UPDATE SET environment = EXCLUDED.environment, enabled = EXCLUDED.enabled, auto_submit = EXCLUDED.auto_submit,
    supplier_name = EXCLUDED.supplier_name, tin = EXCLUDED.tin, id_type = EXCLUDED.id_type, id_value = EXCLUDED.id_value,
    sst_number = EXCLUDED.sst_number, ttx_number = EXCLUDED.ttx_number, msic_code = EXCLUDED.msic_code,
    business_activity = EXCLUDED.business_activity, address1 = EXCLUDED.address1, address2 = EXCLUDED.address2,
    address3 = EXCLUDED.address3, postcode = EXCLUDED.postcode, city = EXCLUDED.city, state_code = EXCLUDED.state_code,
    country_code = EXCLUDED.country_code, phone = EXCLUDED.phone, email = EXCLUDED.email,
    default_classification = EXCLUDED.default_classification, default_tax_type = EXCLUDED.default_tax_type,
    default_unit = EXCLUDED.default_unit, intermediary_tin = EXCLUDED.intermediary_tin, updated_by = auth.uid(), updated_at = now();
  RETURN einvoice.my_overview(p_tenant);
END;
$$;

CREATE OR REPLACE FUNCTION einvoice.my_save_buyer(p_tenant uuid, p_customer uuid, p_data jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE
  v_tin text := nullif(upper(regexp_replace(coalesce(p_data->>'tin', ''), '[^A-Za-z0-9]', '', 'g')), '');
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF NOT EXISTS (SELECT 1 FROM accounting.customers WHERE id = p_customer AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Not found'; END IF;
  IF v_tin IS NOT NULL AND v_tin !~ '^[A-Z0-9]{8,14}$' THEN RAISE EXCEPTION 'A Malaysian TIN looks like C25845632020: letters then digits, no spaces'; END IF;
  IF nullif(btrim(p_data->>'state_code'), '') IS NOT NULL AND btrim(p_data->>'state_code') !~ '^[0-9]{2}$' THEN RAISE EXCEPTION 'Choose the state from the list'; END IF;
  INSERT INTO einvoice.my_buyers (customer_id, tenant_id, tin, id_type, id_value, sst_number, address1, postcode, city, state_code, country_code, phone, email)
  VALUES (p_customer, p_tenant, v_tin,
    CASE WHEN p_data->>'id_type' IN ('BRN', 'NRIC', 'PASSPORT', 'ARMY') THEN p_data->>'id_type' END,
    nullif(regexp_replace(coalesce(p_data->>'id_value', ''), '\s', '', 'g'), ''), nullif(btrim(p_data->>'sst_number'), ''),
    nullif(btrim(p_data->>'address1'), ''), nullif(btrim(p_data->>'postcode'), ''), nullif(btrim(p_data->>'city'), ''),
    nullif(btrim(p_data->>'state_code'), ''), nullif(upper(btrim(p_data->>'country_code')), ''),
    nullif(btrim(p_data->>'phone'), ''), nullif(btrim(p_data->>'email'), ''))
  ON CONFLICT (customer_id) DO UPDATE SET tin = EXCLUDED.tin, id_type = EXCLUDED.id_type, id_value = EXCLUDED.id_value,
    sst_number = EXCLUDED.sst_number, address1 = EXCLUDED.address1, postcode = EXCLUDED.postcode, city = EXCLUDED.city,
    state_code = EXCLUDED.state_code, country_code = EXCLUDED.country_code, phone = EXCLUDED.phone, email = EXCLUDED.email, updated_at = now();
  RETURN (SELECT to_jsonb(b) - 'tenant_id' FROM einvoice.my_buyers b WHERE b.customer_id = p_customer);
END;
$$;

CREATE OR REPLACE FUNCTION einvoice.my_save_tax_rate(p_tenant uuid, p_rate uuid, p_tax_type text, p_reason text DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF NOT EXISTS (SELECT 1 FROM accounting.tax_rates WHERE id = p_rate AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Not found'; END IF;
  IF p_tax_type IS NULL THEN
    DELETE FROM einvoice.my_tax_rates WHERE tax_rate_id = p_rate;
    RETURN NULL;
  END IF;
  IF p_tax_type NOT IN ('01', '02', '03', '04', '05', '06', 'E') THEN RAISE EXCEPTION 'Choose a tax type from the list'; END IF;
  IF p_tax_type = 'E' AND nullif(btrim(p_reason), '') IS NULL THEN RAISE EXCEPTION 'Say why it is exempt (LHDN asks for the reason)'; END IF;
  INSERT INTO einvoice.my_tax_rates (tax_rate_id, tenant_id, tax_type, exemption_reason)
  VALUES (p_rate, p_tenant, p_tax_type, nullif(btrim(p_reason), ''))
  ON CONFLICT (tax_rate_id) DO UPDATE SET tax_type = EXCLUDED.tax_type, exemption_reason = EXCLUDED.exemption_reason, updated_at = now();
  RETURN (SELECT to_jsonb(m) - 'tenant_id' FROM einvoice.my_tax_rates m WHERE m.tax_rate_id = p_rate);
END;
$$;

CREATE OR REPLACE FUNCTION einvoice.my_save_item(p_tenant uuid, p_item uuid, p_data jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF NOT EXISTS (SELECT 1 FROM inventory.items WHERE id = p_item AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Not found'; END IF;
  IF nullif(btrim(p_data->>'classification'), '') IS NOT NULL AND btrim(p_data->>'classification') !~ '^[0-9]{3}$' THEN
    RAISE EXCEPTION 'The classification code has 3 digits (for example 022 Others)';
  END IF;
  INSERT INTO einvoice.my_items (item_id, tenant_id, classification, unit_code, tariff_code)
  VALUES (p_item, p_tenant, nullif(btrim(p_data->>'classification'), ''), nullif(upper(btrim(p_data->>'unit_code')), ''),
    nullif(btrim(p_data->>'tariff_code'), ''))
  ON CONFLICT (item_id) DO UPDATE SET classification = EXCLUDED.classification, unit_code = EXCLUDED.unit_code,
    tariff_code = EXCLUDED.tariff_code, updated_at = now();
  RETURN (SELECT to_jsonb(x) - 'tenant_id' FROM einvoice.my_items x WHERE x.item_id = p_item);
END;
$$;

-- Queue an invoice or credit note (also used to send again after fixing a problem)
CREATE OR REPLACE FUNCTION einvoice.my_queue(p_tenant uuid, p_source_type text, p_source uuid)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE
  s einvoice.my_settings;
  d einvoice.my_documents;
  v_number text; v_customer text; v_total numeric; v_tax numeric; v_currency text; v_type text;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  SELECT * INTO s FROM einvoice.my_settings WHERE tenant_id = p_tenant;
  IF s.tenant_id IS NULL THEN RAISE EXCEPTION 'Set up MyInvois first: add your TIN, registration number and address on the Setup tab'; END IF;
  IF p_source_type = 'invoice' THEN
    SELECT invoice_number, customer_name, amount, tax_amount, currency, '01' INTO v_number, v_customer, v_total, v_tax, v_currency, v_type
    FROM accounting.invoices WHERE id = p_source AND tenant_id = p_tenant AND coalesce(status, '') NOT IN ('draft', 'void', 'cancelled');
  ELSIF p_source_type = 'credit_note' THEN
    SELECT cn.credit_number, i.customer_name, cn.amount, cn.tax_amount, i.currency, '02' INTO v_number, v_customer, v_total, v_tax, v_currency, v_type
    FROM accounting.credit_notes cn JOIN accounting.invoices i ON i.id = cn.invoice_id
    WHERE cn.id = p_source AND cn.tenant_id = p_tenant AND cn.voided_at IS NULL;
  ELSE
    RAISE EXCEPTION 'Choose an invoice or a credit note';
  END IF;
  IF NOT FOUND OR v_type IS NULL THEN RAISE EXCEPTION 'Not found'; END IF;
  IF p_source_type = 'invoice' AND EXISTS (SELECT 1 FROM einvoice.my_consolidated_sources WHERE source_id = p_source AND environment = s.environment) THEN
    RAISE EXCEPTION 'This sale is already in a consolidated e-invoice';
  END IF;
  SELECT * INTO d FROM einvoice.my_documents
  WHERE tenant_id = p_tenant AND environment = s.environment AND source_type = p_source_type AND source_id = p_source;
  IF d.id IS NOT NULL AND d.status IN ('valid', 'submitted') THEN
    RAISE EXCEPTION 'LHDN already has this one (status: %). Cancel it first if it needs to change.', d.status;
  END IF;
  IF d.id IS NOT NULL AND d.status = 'sending' AND d.claimed_at > now() - interval '2 minutes' THEN
    RAISE EXCEPTION 'This one is being sent to LHDN right now';
  END IF;
  INSERT INTO einvoice.my_documents (tenant_id, environment, doc_type, source_type, source_id, number, customer_name, currency, total, tax, status, created_by)
  VALUES (p_tenant, s.environment, v_type, p_source_type, p_source, v_number, v_customer, coalesce(v_currency, 'MYR'), v_total, v_tax,
    CASE WHEN coalesce(demo.is_demo_tenant(p_tenant), false) THEN 'demo' ELSE 'queued' END, auth.uid())
  ON CONFLICT (tenant_id, environment, source_type, source_id) DO UPDATE SET status = EXCLUDED.status, number = EXCLUDED.number,
    customer_name = EXCLUDED.customer_name, currency = EXCLUDED.currency, total = EXCLUDED.total, tax = EXCLUDED.tax,
    submission_uid = NULL, uuid = NULL, long_id = NULL, validation_link = NULL, validated_at = NULL, cancelled_at = NULL, cancel_reason = NULL,
    next_attempt_at = now(), errors = '[]', attempts = 0, updated_at = now()
  RETURNING * INTO d;
  RETURN einvoice.my_doc_json(d);
END;
$$;

-- B2C sales of a month that are not yet in an e-invoice: invoices to buyers without a TIN, and paid
-- till sales with no invoice. LHDN asks for the consolidated e-invoice within 7 days after month end.
CREATE OR REPLACE FUNCTION einvoice.my_consolidation_preview(p_tenant uuid, p_month date)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE
  v_env text := coalesce((SELECT environment FROM einvoice.my_settings WHERE tenant_id = p_tenant), 'sandbox');
  v_from date := date_trunc('month', p_month)::date;
  v_to date := (date_trunc('month', p_month) + interval '1 month - 1 day')::date;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  RETURN jsonb_build_object('period_start', v_from, 'period_end', v_to,
    'due_by', v_to + 7,
    'existing', (SELECT einvoice.my_doc_json(d) FROM einvoice.my_documents d WHERE d.tenant_id = p_tenant AND d.environment = v_env
      AND d.source_type = 'consolidated' AND d.period_start = v_from AND d.status NOT IN ('cancelled') LIMIT 1),
    'sales', (SELECT coalesce(jsonb_agg(x ORDER BY x->>'date', x->>'number'), '[]') FROM (
      SELECT jsonb_build_object('source_type', 'invoice', 'source_id', i.id, 'number', i.invoice_number, 'date', coalesce(i.invoice_date, i.created_at::date),
        'currency', coalesce(i.currency, 'MYR'), 'total', i.amount, 'tax', coalesce(i.tax_amount, 0)) x
      FROM accounting.invoices i
      WHERE i.tenant_id = p_tenant AND coalesce(i.status, '') NOT IN ('draft', 'void', 'cancelled')
        AND coalesce(i.invoice_date, i.created_at::date) BETWEEN v_from AND v_to
        AND einvoice.my_buyer_tin(p_tenant, i.customer_id) IS NULL
        AND NOT EXISTS (SELECT 1 FROM einvoice.my_documents d WHERE d.source_id = i.id AND d.environment = v_env AND d.status NOT IN ('cancelled'))
        AND NOT EXISTS (SELECT 1 FROM einvoice.my_consolidated_sources cs WHERE cs.source_id = i.id AND cs.environment = v_env)
      UNION ALL
      SELECT jsonb_build_object('source_type', 'order', 'source_id', o.id, 'number', o.number::text, 'date', o.paid_at::date,
        'currency', coalesce(o.currency, 'MYR'), 'total', o.total, 'tax', coalesce(o.tax, 0))
      FROM commerce.orders o
      WHERE o.tenant_id = p_tenant AND o.paid_at IS NOT NULL AND o.invoice_id IS NULL AND coalesce(o.status, '') NOT IN ('cancelled', 'pending')
        AND o.paid_at::date BETWEEN v_from AND v_to
        AND (o.customer_id IS NULL OR einvoice.my_buyer_tin(p_tenant, o.customer_id) IS NULL)
        AND NOT EXISTS (SELECT 1 FROM einvoice.my_consolidated_sources cs WHERE cs.source_id = o.id AND cs.environment = v_env)) q));
END;
$$;

-- Makes the consolidated e-invoice for a month: one document row, with the sales it covers reserved
CREATE OR REPLACE FUNCTION einvoice.my_consolidate(p_tenant uuid, p_month date)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE
  s einvoice.my_settings;
  v jsonb;
  d einvoice.my_documents;
  v_from date := date_trunc('month', p_month)::date;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  SELECT * INTO s FROM einvoice.my_settings WHERE tenant_id = p_tenant;
  IF s.tenant_id IS NULL THEN RAISE EXCEPTION 'Set up MyInvois first'; END IF;
  IF v_from >= date_trunc('month', now())::date THEN RAISE EXCEPTION 'Wait until the month is over, then make its consolidated e-invoice'; END IF;
  v := einvoice.my_consolidation_preview(p_tenant, p_month);
  IF v->'existing' IS NOT NULL AND v->>'existing' IS NOT NULL THEN RAISE EXCEPTION 'This month already has a consolidated e-invoice'; END IF;
  IF jsonb_array_length(v->'sales') = 0 THEN RAISE EXCEPTION 'No sales to the public are waiting for this month'; END IF;
  IF (SELECT count(DISTINCT x->>'currency') FROM jsonb_array_elements(v->'sales') x) > 1 THEN
    RAISE EXCEPTION 'This month has sales in more than one currency. LHDN takes one currency per e-invoice, so send the foreign-currency ones on their own.';
  END IF;
  INSERT INTO einvoice.my_documents (id, tenant_id, environment, doc_type, source_type, source_id, period_start, period_end, number,
    customer_name, currency, total, tax, status, created_by)
  SELECT g.id, p_tenant, s.environment, '01', 'consolidated', g.id, v_from, (v->>'period_end')::date,
    'CON-' || to_char(v_from, 'YYYYMM'), 'Consolidated Buyers',
    (SELECT max(x->>'currency') FROM jsonb_array_elements(v->'sales') x),
    (SELECT sum((x->>'total')::numeric) FROM jsonb_array_elements(v->'sales') x),
    (SELECT sum((x->>'tax')::numeric) FROM jsonb_array_elements(v->'sales') x),
    CASE WHEN coalesce(demo.is_demo_tenant(p_tenant), false) THEN 'demo' ELSE 'queued' END, auth.uid()
  FROM (SELECT gen_random_uuid() id) g
  RETURNING * INTO d;
  INSERT INTO einvoice.my_consolidated_sources (tenant_id, environment, source_type, source_id, document_id)
  SELECT p_tenant, s.environment, x->>'source_type', (x->>'source_id')::uuid, d.id FROM jsonb_array_elements(v->'sales') x;
  RETURN einvoice.my_doc_json(d);
END;
$$;

-- The MyInvois answer for an invoice, for the invoice page and print-out
CREATE OR REPLACE FUNCTION einvoice.my_for_source(p_tenant uuid, p_source uuid)
RETURNS jsonb LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO ''
AS $$
  SELECT jsonb_build_object('status', d.status, 'uuid', d.uuid, 'long_id', d.long_id, 'validation_link', d.validation_link,
    'validated_at', d.validated_at, 'environment', d.environment, 'consolidated', d.source_type = 'consolidated')
  FROM einvoice.my_documents d
  WHERE d.tenant_id = p_tenant
    AND (d.source_id = p_source OR d.id = (SELECT document_id FROM einvoice.my_consolidated_sources cs WHERE cs.source_id = p_source AND cs.tenant_id = p_tenant LIMIT 1))
    AND d.environment = coalesce((SELECT environment FROM einvoice.my_settings WHERE tenant_id = p_tenant), 'sandbox')
    AND EXISTS (SELECT 1 FROM public.tenant_members m WHERE m.tenant_id = p_tenant AND m.user_id = auth.uid())
  ORDER BY (d.status = 'valid') DESC, d.updated_at DESC LIMIT 1
$$;

-- ---------------------------------------------------------------- server functions (need the server key)
CREATE OR REPLACE FUNCTION einvoice.my_srv_context(p_key text, p_tenant uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE
  s einvoice.my_settings;
BEGIN
  PERFORM einvoice.require_server(p_key, p_tenant);
  SELECT * INTO s FROM einvoice.my_settings WHERE tenant_id = p_tenant;
  IF s.tenant_id IS NULL THEN RAISE EXCEPTION 'MyInvois isn''t set up for this company'; END IF;
  RETURN jsonb_build_object('settings', to_jsonb(s), 'is_demo', coalesce(demo.is_demo_tenant(p_tenant), false),
    'client_id', einvoice.get_secret(einvoice.my_secret_name(p_tenant, s.environment, 'client_id')),
    'client_secret', einvoice.get_secret(einvoice.my_secret_name(p_tenant, s.environment, 'client_secret')),
    'cert', einvoice.get_secret(einvoice.my_secret_name(p_tenant, s.environment, 'cert')),
    'key', einvoice.get_secret(einvoice.my_secret_name(p_tenant, s.environment, 'key')));
END;
$$;

CREATE OR REPLACE FUNCTION einvoice.my_srv_put_secret(p_key text, p_tenant uuid, p_env text, p_kind text, p_value text)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE
  v_name text;
  sid uuid;
BEGIN
  PERFORM einvoice.require_server(p_key, p_tenant);
  PERFORM accounting.require_manager(p_tenant);
  IF p_env NOT IN ('sandbox', 'production') OR p_kind NOT IN ('client_id', 'client_secret', 'cert', 'key') THEN RAISE EXCEPTION 'Unknown credential'; END IF;
  IF p_value IS NOT NULL AND (length(p_value) < 8 OR length(p_value) > 20000) THEN RAISE EXCEPTION 'That doesn''t look right. Paste it exactly as LHDN gave it.'; END IF;
  v_name := einvoice.my_secret_name(p_tenant, p_env, p_kind);
  sid := (SELECT id FROM vault.secrets WHERE name = v_name LIMIT 1);
  IF p_value IS NULL THEN
    DELETE FROM vault.secrets WHERE name = v_name;
  ELSIF sid IS NULL THEN
    PERFORM vault.create_secret(p_value, v_name, 'MyInvois credential, written by einvoice.my_srv_put_secret');
  ELSE
    PERFORM vault.update_secret(sid, p_value);
  END IF;
END;
$$;

-- Everything needed to build the UBL document
CREATE OR REPLACE FUNCTION einvoice.my_srv_source(p_key text, p_tenant uuid, p_doc uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE
  d einvoice.my_documents;
  inv accounting.invoices;
  cn accounting.credit_notes;
  v_inv_id uuid;
  v_lines jsonb;
  v_orig jsonb;
BEGIN
  PERFORM einvoice.require_server(p_key, p_tenant);
  SELECT * INTO d FROM einvoice.my_documents WHERE id = p_doc AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;

  IF d.source_type = 'consolidated' THEN
    RETURN jsonb_build_object('kind', 'consolidated', 'number', d.number, 'currency', d.currency,
      'period_start', d.period_start, 'period_end', d.period_end,
      'lines', (SELECT coalesce(jsonb_agg(x ORDER BY x->>'date', x->>'number'), '[]') FROM (
        SELECT jsonb_build_object('number', i.invoice_number, 'date', coalesce(i.invoice_date, i.created_at::date),
          'total', i.amount, 'tax', coalesce(i.tax_amount, 0)) x
        FROM einvoice.my_consolidated_sources cs JOIN accounting.invoices i ON i.id = cs.source_id
        WHERE cs.document_id = d.id AND cs.source_type = 'invoice'
        UNION ALL
        SELECT jsonb_build_object('number', o.number::text, 'date', o.paid_at::date, 'total', o.total, 'tax', coalesce(o.tax, 0))
        FROM einvoice.my_consolidated_sources cs JOIN commerce.orders o ON o.id = cs.source_id
        WHERE cs.document_id = d.id AND cs.source_type = 'order') q));
  END IF;

  IF d.source_type = 'credit_note' THEN
    SELECT * INTO cn FROM accounting.credit_notes WHERE id = d.source_id AND tenant_id = p_tenant;
    IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
    v_inv_id := cn.invoice_id;
    SELECT jsonb_build_object('number', o.number, 'uuid', o.uuid) INTO v_orig FROM einvoice.my_documents o
    WHERE o.tenant_id = p_tenant AND o.environment = d.environment AND o.status = 'valid'
      AND (o.source_id = cn.invoice_id OR o.id = (SELECT document_id FROM einvoice.my_consolidated_sources WHERE source_id = cn.invoice_id AND environment = d.environment))
    LIMIT 1;
  ELSE
    v_inv_id := d.source_id;
  END IF;
  SELECT * INTO inv FROM accounting.invoices WHERE id = v_inv_id AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;

  SELECT coalesce(jsonb_agg(jsonb_build_object(
      'description', coalesce(nullif(btrim(l->>'description'), ''), it.name, 'Item'),
      'quantity', coalesce(nullif(l->>'quantity', '')::numeric, 1),
      'unit_price', coalesce(nullif(l->>'unit_price', '')::numeric, 0),
      'discount', coalesce(nullif(l->>'discount', '')::numeric, 0),
      'tax_rate', tr.rate, 'tax_name', tr.name, 'tax_type', mt.tax_type, 'exemption_reason', mt.exemption_reason,
      'sku', it.sku, 'classification', x.classification, 'unit_code', x.unit_code, 'tariff_code', x.tariff_code) ORDER BY ord), '[]')
    INTO v_lines
  FROM jsonb_array_elements(CASE WHEN jsonb_typeof(inv.line_items) = 'array' THEN inv.line_items ELSE '[]' END) WITH ORDINALITY AS q(l, ord)
  LEFT JOIN accounting.tax_rates tr ON tr.tenant_id = p_tenant AND l->>'tax_rate_id' ~* '^[0-9a-f-]{36}$' AND tr.id = (l->>'tax_rate_id')::uuid
  LEFT JOIN einvoice.my_tax_rates mt ON mt.tax_rate_id = tr.id
  LEFT JOIN inventory.items it ON it.tenant_id = p_tenant AND l->>'item_id' ~* '^[0-9a-f-]{36}$' AND it.id = (l->>'item_id')::uuid
  LEFT JOIN einvoice.my_items x ON x.item_id = it.id;

  RETURN jsonb_build_object('kind', d.source_type, 'number', d.number,
    'date', CASE WHEN d.source_type = 'credit_note' THEN cn.credit_date ELSE coalesce(inv.invoice_date, inv.created_at::date) END,
    'currency', coalesce(inv.currency, 'MYR'), 'exchange_rate', inv.exchange_rate, 'due_date', inv.due_date,
    'subtotal', coalesce(inv.subtotal, inv.amount - coalesce(inv.tax_amount, 0)), 'tax', coalesce(inv.tax_amount, 0), 'total', inv.amount,
    'description', inv.description, 'lines', v_lines,
    'credit', CASE WHEN d.source_type = 'credit_note' THEN jsonb_build_object('amount', cn.amount, 'tax', coalesce(cn.tax_amount, 0),
      'reason', cn.reason, 'invoice_number', inv.invoice_number, 'original', v_orig) END,
    'buyer', (SELECT jsonb_build_object('name', coalesce(c.name, inv.customer_name), 'address', c.address, 'email', coalesce(b.email, c.email, inv.customer_email),
        'phone', coalesce(b.phone, c.phone), 'tin', einvoice.my_buyer_tin(p_tenant, c.id), 'id_type', b.id_type, 'id_value', b.id_value,
        'sst_number', b.sst_number, 'address1', b.address1, 'postcode', b.postcode, 'city', b.city, 'state_code', b.state_code,
        'country_code', b.country_code)
      FROM (SELECT 1) one LEFT JOIN accounting.customers c ON c.id = inv.customer_id AND c.tenant_id = p_tenant
      LEFT JOIN einvoice.my_buyers b ON b.customer_id = c.id));
END;
$$;

-- Claims a document for sending. Returns null if someone else has it.
CREATE OR REPLACE FUNCTION einvoice.my_srv_claim(p_key text, p_tenant uuid, p_doc uuid)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE
  d einvoice.my_documents;
BEGIN
  PERFORM einvoice.require_server(p_key, p_tenant);
  -- Sending again after LHDN rejected it or found it invalid makes a fresh submission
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
$$;

-- Records what happened. Failed sends wait longer each time: 1, 2, 4 ... minutes, up to 6 hours.
-- Submitted documents are checked again after 5 seconds, then less often.
CREATE OR REPLACE FUNCTION einvoice.my_srv_result(p_key text, p_tenant uuid, p_doc uuid, p_data jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE
  d einvoice.my_documents;
  v_status text := p_data->>'status';
BEGIN
  PERFORM einvoice.require_server(p_key, p_tenant);
  IF v_status NOT IN ('queued', 'submitted', 'valid', 'invalid', 'rejected', 'failed', 'cancelled') THEN RAISE EXCEPTION 'Unknown status'; END IF;
  UPDATE einvoice.my_documents SET
    status = v_status,
    version = coalesce(nullif(p_data->>'version', ''), version),
    submission_uid = coalesce(nullif(left(p_data->>'submission_uid', 60), ''), submission_uid),
    uuid = coalesce(nullif(left(p_data->>'uuid', 60), ''), uuid),
    long_id = coalesce(nullif(left(p_data->>'long_id', 120), ''), long_id),
    validation_link = coalesce(nullif(left(p_data->>'validation_link', 300), ''), validation_link),
    doc_hash = coalesce(nullif(left(p_data->>'doc_hash', 128), ''), doc_hash),
    payload = coalesce(p_data->'payload', payload),
    response = coalesce(p_data->'response', response),
    errors = coalesce(p_data->'errors', CASE WHEN v_status IN ('submitted', 'valid', 'cancelled') THEN '[]'::jsonb ELSE errors END),
    http_status = coalesce((p_data->>'http_status')::integer, http_status),
    submitted_at = CASE WHEN v_status = 'submitted' AND submitted_at IS NULL THEN now() ELSE submitted_at END,
    validated_at = CASE WHEN v_status = 'valid' THEN coalesce((p_data->>'validated_at')::timestamptz, validated_at, now()) ELSE validated_at END,
    cancelled_at = CASE WHEN v_status = 'cancelled' THEN now() ELSE cancelled_at END,
    cancel_reason = coalesce(nullif(left(p_data->>'cancel_reason', 300), ''), cancel_reason),
    next_attempt_at = CASE
      WHEN v_status = 'failed' THEN now() + least(interval '6 hours', interval '1 minute' * power(2, least(attempts, 9)))
      WHEN v_status = 'submitted' THEN now() + least(interval '30 minutes', interval '5 seconds' * power(2, least(greatest(attempts - 1, 0), 9)))
      ELSE now() END,
    attempts = CASE WHEN v_status = 'submitted' AND status = 'sending' THEN 1 ELSE attempts END,
    claimed_at = NULL, updated_at = now()
  WHERE id = p_doc AND tenant_id = p_tenant
  RETURNING * INTO d;
  IF d.id IS NULL THEN RAISE EXCEPTION 'Not found'; END IF;
  -- A cancelled consolidated e-invoice frees its sales for a new one
  IF v_status = 'cancelled' AND d.source_type = 'consolidated' THEN
    DELETE FROM einvoice.my_consolidated_sources WHERE document_id = d.id;
  END IF;
  RETURN einvoice.my_doc_json(d);
END;
$$;

-- Marks a submitted document as being checked (so two pollers don't both check it)
CREATE OR REPLACE FUNCTION einvoice.my_srv_poll_claim(p_key text, p_tenant uuid, p_doc uuid)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE
  d einvoice.my_documents;
BEGIN
  PERFORM einvoice.require_server(p_key, p_tenant);
  UPDATE einvoice.my_documents SET attempts = attempts + 1, next_attempt_at = now() + interval '1 minute', updated_at = now()
  WHERE id = p_doc AND tenant_id = p_tenant AND status IN ('submitted', 'valid', 'invalid')
  RETURNING * INTO d;
  IF d.id IS NULL THEN RETURN NULL; END IF;
  RETURN einvoice.my_doc_json(d) || jsonb_build_object('submission_uid', d.submission_uid);
END;
$$;

-- Finds (or makes) the document for a source and claims it; used when a person presses Submit
CREATE OR REPLACE FUNCTION einvoice.my_srv_open(p_key text, p_tenant uuid, p_source_type text, p_source uuid)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE
  v jsonb;
BEGIN
  PERFORM einvoice.require_server(p_key, p_tenant);
  IF auth.uid() IS NULL THEN RAISE EXCEPTION 'Please sign in again' USING ERRCODE = '42501'; END IF;
  IF p_source_type = 'document' THEN
    PERFORM accounting.require_member(p_tenant);
    v := (SELECT einvoice.my_doc_json(d) FROM einvoice.my_documents d WHERE d.id = p_source AND d.tenant_id = p_tenant);
    IF v IS NULL THEN RAISE EXCEPTION 'Not found'; END IF;
  ELSE
    v := einvoice.my_queue(p_tenant, p_source_type, p_source);
  END IF;
  IF v->>'status' = 'demo' THEN RETURN v; END IF;
  RETURN einvoice.my_srv_claim(p_key, p_tenant, (v->>'id')::uuid);
END;
$$;

-- For cancel and status checks started by a person: the document, if they belong to the company
CREATE OR REPLACE FUNCTION einvoice.my_srv_document(p_key text, p_tenant uuid, p_doc uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $$
BEGIN
  PERFORM einvoice.require_server(p_key, p_tenant);
  RETURN (SELECT einvoice.my_doc_json(d) || jsonb_build_object('submission_uid', d.submission_uid, 'payload', d.payload)
    FROM einvoice.my_documents d WHERE d.id = p_doc AND d.tenant_id = p_tenant);
END;
$$;

CREATE OR REPLACE FUNCTION einvoice.my_srv_due(p_key text, p_limit integer DEFAULT 25)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $$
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
$$;

-- ---------------------------------------------------------------- automatic queueing
-- Invoices to buyers with a TIN are queued when issued, if the company chose automatic submission.
-- Sales to the public wait for the monthly consolidated e-invoice.
CREATE OR REPLACE FUNCTION einvoice.my_invoice_queued()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE
  s einvoice.my_settings;
BEGIN
  IF coalesce(NEW.status, '') IN ('draft', 'void', 'cancelled') THEN RETURN NEW; END IF;
  IF TG_OP = 'UPDATE' AND coalesce(OLD.status, '') NOT IN ('draft') THEN RETURN NEW; END IF;
  SELECT * INTO s FROM einvoice.my_settings WHERE tenant_id = NEW.tenant_id AND enabled AND auto_submit;
  IF s.tenant_id IS NULL THEN RETURN NEW; END IF;
  IF einvoice.my_buyer_tin(NEW.tenant_id, NEW.customer_id) IS NULL THEN RETURN NEW; END IF;
  INSERT INTO einvoice.my_documents (tenant_id, environment, doc_type, source_type, source_id, number, customer_name, currency, total, tax, status)
  VALUES (NEW.tenant_id, s.environment, '01', 'invoice', NEW.id, NEW.invoice_number, NEW.customer_name, coalesce(NEW.currency, 'MYR'),
    NEW.amount, NEW.tax_amount, CASE WHEN coalesce(demo.is_demo_tenant(NEW.tenant_id), false) THEN 'demo' ELSE 'queued' END)
  ON CONFLICT (tenant_id, environment, source_type, source_id) DO NOTHING;
  RETURN NEW;
END;
$$;
DROP TRIGGER IF EXISTS my_invoice_queued ON accounting.invoices;
CREATE TRIGGER my_invoice_queued AFTER INSERT OR UPDATE OF status ON accounting.invoices
  FOR EACH ROW EXECUTE FUNCTION einvoice.my_invoice_queued();

-- Wakes /api/myinvois/queue when something is waiting (pg_cron every minute)
CREATE OR REPLACE FUNCTION einvoice.my_kick()
RETURNS boolean LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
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
$$;

DO $$ BEGIN
  PERFORM cron.unschedule('myinvois-queue') WHERE EXISTS (SELECT 1 FROM cron.job WHERE jobname = 'myinvois-queue');
  PERFORM cron.schedule('myinvois-queue', '* * * * *', 'SELECT einvoice.my_kick()');
END $$;

-- ---------------------------------------------------------------- grants
REVOKE ALL ON FUNCTION einvoice.my_secret_name(uuid, text, text), einvoice.my_buyer_tin(uuid, uuid), einvoice.my_doc_json(einvoice.my_documents),
  einvoice.my_overview(uuid), einvoice.my_save_settings(uuid, jsonb), einvoice.my_save_buyer(uuid, uuid, jsonb),
  einvoice.my_save_tax_rate(uuid, uuid, text, text), einvoice.my_save_item(uuid, uuid, jsonb), einvoice.my_queue(uuid, text, uuid),
  einvoice.my_consolidation_preview(uuid, date), einvoice.my_consolidate(uuid, date), einvoice.my_for_source(uuid, uuid),
  einvoice.my_srv_context(text, uuid), einvoice.my_srv_put_secret(text, uuid, text, text, text), einvoice.my_srv_source(text, uuid, uuid),
  einvoice.my_srv_claim(text, uuid, uuid), einvoice.my_srv_result(text, uuid, uuid, jsonb), einvoice.my_srv_poll_claim(text, uuid, uuid),
  einvoice.my_srv_open(text, uuid, text, uuid), einvoice.my_srv_document(text, uuid, uuid), einvoice.my_srv_due(text, integer),
  einvoice.my_invoice_queued(), einvoice.my_kick()
  FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION einvoice.my_overview(uuid), einvoice.my_save_settings(uuid, jsonb), einvoice.my_save_buyer(uuid, uuid, jsonb),
  einvoice.my_save_tax_rate(uuid, uuid, text, text), einvoice.my_save_item(uuid, uuid, jsonb), einvoice.my_queue(uuid, text, uuid),
  einvoice.my_consolidation_preview(uuid, date), einvoice.my_consolidate(uuid, date), einvoice.my_for_source(uuid, uuid),
  einvoice.my_srv_put_secret(text, uuid, text, text, text), einvoice.my_srv_open(text, uuid, text, uuid), einvoice.my_srv_document(text, uuid, uuid)
  TO authenticated;
-- The queue runs with no one signed in (anon key + server key), like the ZATCA and FBR queues
GRANT EXECUTE ON FUNCTION einvoice.my_srv_context(text, uuid), einvoice.my_srv_source(text, uuid, uuid),
  einvoice.my_srv_claim(text, uuid, uuid), einvoice.my_srv_result(text, uuid, uuid, jsonb), einvoice.my_srv_poll_claim(text, uuid, uuid),
  einvoice.my_srv_due(text, integer)
  TO anon, authenticated;

-- ---------------------------------------------------------------- the invoice print-out shows the MyInvois QR
-- accounting.document_einvoice is shared by every country (ZATCA, Egypt ETA / Kenya eTIMS from 1000, MyInvois here).
-- Live definition read 2026-11-22, plus the MyInvois branch at the end. Only invoices sent on their own get the QR;
-- sales in a consolidated e-invoice don't (LHDN's consolidated validation link is not printed on receipts).
CREATE OR REPLACE FUNCTION accounting.document_einvoice(p_tenant uuid, p_invoice uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE r jsonb;
BEGIN
  IF NOT accounting.is_member_of(p_tenant) THEN RAISE EXCEPTION 'Not found'; END IF;
  SELECT jsonb_build_object('number', d.number, 'status', d.status, 'qr', d.qr, 'uuid', d.uuid, 'issued_at', d.issue_at)
    INTO r FROM einvoice.documents d
   WHERE d.tenant_id = p_tenant AND d.source_type = 'invoice' AND d.source_id = p_invoice
     AND d.status IN ('cleared', 'reported', 'demo') AND d.qr IS NOT NULL
   ORDER BY d.created_at DESC LIMIT 1;
  IF r IS NULL THEN
    SELECT jsonb_build_object('number', CASE s.scheme WHEN 'etims' THEN 'KRA ' || coalesce(s.receipt->>'rcpt_no', s.official_id) ELSE 'ETA ' || s.official_id END,
             'status', s.status, 'qr', s.qr, 'uuid', s.official_id, 'issued_at', s.submitted_at, 'scheme', s.scheme)
      INTO r FROM einvoice.direct_submissions s
     WHERE s.tenant_id = p_tenant AND s.invoice_id = p_invoice AND s.status IN ('valid', 'submitted', 'demo') AND s.qr IS NOT NULL
     ORDER BY s.updated_at DESC LIMIT 1;
  END IF;
  IF r IS NULL THEN
    SELECT jsonb_build_object('number', 'MyInvois ' || m.uuid, 'status', m.status, 'qr', m.validation_link, 'uuid', m.uuid,
             'long_id', m.long_id, 'issued_at', m.validated_at, 'scheme', 'myinvois')
      INTO r FROM einvoice.my_documents m
     WHERE m.tenant_id = p_tenant AND m.source_type = 'invoice' AND m.source_id = p_invoice AND m.status = 'valid' AND m.validation_link IS NOT NULL
     ORDER BY m.validated_at DESC LIMIT 1;
  END IF;
  RETURN r;
END $function$;

-- ---------------------------------------------------------------- Malaysia country pack: e-invoicing facts
-- Checked against sdk.myinvois.hasil.gov.my and the LHDN timeline (2026-11-22): phased by turnover, first phase 1 Aug 2024.
UPDATE accounting.country_packs SET
  pack = jsonb_set(pack, '{einvoicing}', coalesce(pack->'einvoicing', '{}'::jsonb) || jsonb_build_object(
    'mandate', 'phased', 'from', '2024-08-01', 'system', 'MyInvois (LHDN)', 'format', 'UBL 2.1 JSON/XML',
    'direct_api', true, 'aggregator_supported', true,
    'phases', jsonb_build_array(
      jsonb_build_object('from', '2024-08-01', 'who', 'Annual turnover above RM100 million'),
      jsonb_build_object('from', '2025-01-01', 'who', 'RM25 million to RM100 million'),
      jsonb_build_object('from', '2025-07-01', 'who', 'RM5 million to RM25 million'),
      jsonb_build_object('from', '2026-01-01', 'who', 'Up to RM5 million (businesses under RM3 million are exempt)')),
    'consolidated_b2c', 'Monthly consolidated e-invoice within 7 days after month end',
    'cancel_window_hours', 72)),
  updated_at = now()
WHERE country = 'MY';
