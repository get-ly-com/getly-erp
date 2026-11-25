-- 1025: India GST e-invoicing (IRN from the Invoice Registration Portal) and e-way bills, built into the ERP.
--   Businesses whose aggregate annual turnover is above INR 5 crore must register every B2B, SEZ and
--   export invoice, credit note and debit note with an IRP. The IRP answers with an IRN, an
--   acknowledgement number, the invoice signed by the IRP and a signed QR code, which must be printed
--   on the invoice. An e-way bill can then be made from the IRN for goods that move.
--   The Get-ly server calls the NIC IRP API itself (frontend/pages/api/gst/*), no provider in between.
-- Tables (own, not the shared direct_* tables, because India registers credit notes as well as invoices):
--   einvoice.gst_settings   one row per company: seller GSTIN and address, environment, IRP, defaults,
--                           the IRP public keys (public, not secret)
--   einvoice.gst_parties    GST details of a customer: GSTIN, legal name, address, PIN, state
--   einvoice.gst_items      HSN/SAC code, unit and cess for a stock item
--   einvoice.gst_documents  one row per invoice or credit note per environment: IRN, ack, signed QR, e-way bill
-- Secrets (API user name, API password, client id, client secret, and the current IRP session: auth token
-- plus decrypted session key) live in Vault as gst_<tenant>_<env>_<kind> and are returned only by the
-- einvoice.gst_srv_* functions, which need the server key (einvoice.require_server). Never sent to the browser.

INSERT INTO einvoice.schemes (code, country, country_name, name, authority, status, adapter, note, sort)
VALUES ('gst_irp', 'IN', 'India', 'GST e-invoice (IRN) and e-way bill', 'GST Network / NIC Invoice Registration Portal', 'live', 'gst_irp',
  'Businesses over INR 5 crore turnover register each B2B, SEZ and export invoice and credit note with the IRP and print the IRN and signed QR code. E-way bills are made from the IRN.', 22)
ON CONFLICT (code) DO UPDATE SET name = EXCLUDED.name, authority = EXCLUDED.authority, status = EXCLUDED.status,
  adapter = EXCLUDED.adapter, note = EXCLUDED.note;

-- ---------------------------------------------------------------- tables
CREATE TABLE IF NOT EXISTS einvoice.gst_settings (
  tenant_id uuid PRIMARY KEY REFERENCES public.tenants(id) ON DELETE CASCADE,
  environment text NOT NULL DEFAULT 'sandbox' CHECK (environment IN ('sandbox', 'production')),
  irp text NOT NULL DEFAULT 'nic1' CHECK (irp IN ('nic1', 'nic2')),
  enabled boolean NOT NULL DEFAULT false,
  auto boolean NOT NULL DEFAULT false,                 -- register each invoice as soon as it is issued
  report_within_30 boolean NOT NULL DEFAULT false,     -- turnover INR 10 crore or more: 30-day limit applies
  gstin text CHECK (gstin IS NULL OR gstin ~ '^[0-9]{2}[0-9A-Z]{13}$'),
  legal_name text CHECK (length(legal_name) <= 100),
  trade_name text CHECK (length(trade_name) <= 100),
  address1 text CHECK (length(address1) <= 100),
  address2 text CHECK (length(address2) <= 100),
  location text CHECK (length(location) <= 50),
  pincode text CHECK (pincode IS NULL OR pincode ~ '^[1-9][0-9]{5}$'),
  state_code text CHECK (state_code IS NULL OR state_code ~ '^[0-9]{2}$'),
  phone text CHECK (length(phone) <= 12),
  email text CHECK (length(email) <= 100),
  default_hsn text CHECK (default_hsn IS NULL OR default_hsn ~ '^[0-9]{4}([0-9]{2})?([0-9]{2})?$'),
  default_unit text CHECK (default_unit IS NULL OR default_unit ~ '^[A-Z]{3}$'),
  default_is_service boolean NOT NULL DEFAULT false,
  public_key_sandbox text CHECK (length(public_key_sandbox) <= 4000),
  public_key_production text CHECK (length(public_key_production) <= 4000),
  last_check jsonb,
  updated_by uuid REFERENCES auth.users(id) ON DELETE SET NULL,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS einvoice.gst_parties (
  customer_id uuid PRIMARY KEY REFERENCES accounting.customers(id) ON DELETE CASCADE,
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  supply_type text NOT NULL DEFAULT 'B2B' CHECK (supply_type IN ('B2B', 'SEZWP', 'SEZWOP', 'EXPWP', 'EXPWOP', 'DEXP')),
  gstin text CHECK (gstin IS NULL OR gstin ~ '^([0-9]{2}[0-9A-Z]{13}|URP)$'),
  legal_name text CHECK (length(legal_name) <= 100),
  trade_name text CHECK (length(trade_name) <= 100),
  address1 text CHECK (length(address1) <= 100),
  address2 text CHECK (length(address2) <= 100),
  location text CHECK (length(location) <= 50),
  pincode text CHECK (pincode IS NULL OR pincode ~ '^[1-9][0-9]{5}$'),
  state_code text CHECK (state_code IS NULL OR state_code ~ '^[0-9]{2}$'),
  country text CHECK (country IS NULL OR country ~ '^[A-Z]{2}$'),
  updated_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS gst_parties_tenant ON einvoice.gst_parties (tenant_id);

CREATE TABLE IF NOT EXISTS einvoice.gst_items (
  item_id uuid PRIMARY KEY REFERENCES inventory.items(id) ON DELETE CASCADE,
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  hsn text CHECK (hsn IS NULL OR hsn ~ '^[0-9]{4}([0-9]{2})?([0-9]{2})?$'),
  unit text CHECK (unit IS NULL OR unit ~ '^[A-Z]{3}$'),
  is_service boolean NOT NULL DEFAULT false,
  cess_rate numeric(6,3) NOT NULL DEFAULT 0 CHECK (cess_rate >= 0 AND cess_rate <= 400),
  updated_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS gst_items_tenant ON einvoice.gst_items (tenant_id);

CREATE TABLE IF NOT EXISTS einvoice.gst_documents (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  environment text NOT NULL CHECK (environment IN ('sandbox', 'production')),
  source_type text NOT NULL CHECK (source_type IN ('invoice', 'credit_note')),
  source_id uuid NOT NULL,
  doc_type text NOT NULL CHECK (doc_type IN ('INV', 'CRN', 'DBN')),
  number text,
  doc_date date,
  customer_name text,
  total numeric(14,2),
  options jsonb NOT NULL DEFAULT '{}' CHECK (jsonb_typeof(options) = 'object'),   -- supply type, place of supply, export details
  status text NOT NULL DEFAULT 'queued'
    CHECK (status IN ('queued', 'sending', 'registered', 'rejected', 'failed', 'cancelled', 'demo')),
  irn text CHECK (irn IS NULL OR irn ~ '^[0-9a-f]{64}$'),
  ack_no text CHECK (length(ack_no) <= 30),
  ack_date timestamptz,
  signed_invoice text CHECK (length(signed_invoice) <= 200000),
  signed_qr text CHECK (length(signed_qr) <= 4000),
  payload jsonb,
  response jsonb,
  errors jsonb NOT NULL DEFAULT '[]',
  http_status integer,
  attempts integer NOT NULL DEFAULT 0,
  next_attempt_at timestamptz NOT NULL DEFAULT now(),
  claimed_at timestamptz,
  registered_at timestamptz,
  cancelled_at timestamptz,
  cancel_reason text CHECK (cancel_reason IS NULL OR cancel_reason IN ('1', '2', '3', '4')),
  cancel_remark text CHECK (length(cancel_remark) <= 100),
  ewb_no text CHECK (length(ewb_no) <= 20),
  ewb_date timestamptz,
  ewb_valid_till timestamptz,
  ewb_details jsonb,
  ewb_errors jsonb NOT NULL DEFAULT '[]',
  created_by uuid REFERENCES auth.users(id) ON DELETE SET NULL,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (tenant_id, environment, source_type, source_id)
);
CREATE INDEX IF NOT EXISTS gst_documents_due ON einvoice.gst_documents (next_attempt_at) WHERE status IN ('queued', 'failed', 'sending');
CREATE INDEX IF NOT EXISTS gst_documents_tenant ON einvoice.gst_documents (tenant_id, created_at DESC);
CREATE INDEX IF NOT EXISTS gst_documents_source ON einvoice.gst_documents (source_id);

ALTER TABLE einvoice.gst_settings ENABLE ROW LEVEL SECURITY;
ALTER TABLE einvoice.gst_parties ENABLE ROW LEVEL SECURITY;
ALTER TABLE einvoice.gst_items ENABLE ROW LEVEL SECURITY;
ALTER TABLE einvoice.gst_documents ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON einvoice.gst_settings, einvoice.gst_parties, einvoice.gst_items, einvoice.gst_documents FROM PUBLIC, anon, authenticated;

-- ---------------------------------------------------------------- helpers
CREATE OR REPLACE FUNCTION einvoice.gst_secret_name(p_tenant uuid, p_env text, p_kind text)
RETURNS text LANGUAGE sql IMMUTABLE SET search_path TO ''
AS $$ SELECT 'gst_' || p_tenant::text || '_' || p_env || '_' || p_kind $$;

CREATE OR REPLACE FUNCTION einvoice.gst_doc_json(d einvoice.gst_documents)
RETURNS jsonb LANGUAGE sql STABLE SET search_path TO ''
AS $$ SELECT jsonb_build_object('id', d.id, 'environment', d.environment, 'source_type', d.source_type, 'source_id', d.source_id,
  'doc_type', d.doc_type, 'number', d.number, 'doc_date', d.doc_date, 'customer_name', d.customer_name, 'total', d.total,
  'options', d.options, 'status', d.status, 'irn', d.irn, 'ack_no', d.ack_no, 'ack_date', d.ack_date, 'signed_qr', d.signed_qr,
  'errors', d.errors, 'http_status', d.http_status, 'attempts', d.attempts, 'next_attempt_at', d.next_attempt_at,
  'registered_at', d.registered_at, 'cancelled_at', d.cancelled_at, 'cancel_reason', d.cancel_reason,
  'can_cancel', d.status = 'registered' AND d.ack_date > now() - interval '24 hours' AND d.ewb_no IS NULL,
  'ewb_no', d.ewb_no, 'ewb_date', d.ewb_date, 'ewb_valid_till', d.ewb_valid_till, 'ewb_details', d.ewb_details, 'ewb_errors', d.ewb_errors,
  'created_at', d.created_at, 'updated_at', d.updated_at) $$;

-- ---------------------------------------------------------------- browser functions
CREATE OR REPLACE FUNCTION einvoice.gst_overview(p_tenant uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $$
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
$$;

CREATE OR REPLACE FUNCTION einvoice.gst_save_settings(p_tenant uuid, p_data jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE
  v_gstin text := nullif(upper(regexp_replace(coalesce(p_data->>'gstin', ''), '\s', '', 'g')), '');
  v_state text := nullif(btrim(p_data->>'state_code'), '');
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF p_data IS NULL OR jsonb_typeof(p_data) <> 'object' THEN RAISE EXCEPTION 'Nothing to save'; END IF;
  IF v_gstin IS NOT NULL AND v_gstin !~ '^[0-9]{2}[0-9A-Z]{13}$' THEN
    RAISE EXCEPTION 'A GSTIN is 15 characters: the 2-digit state code, your 10-character PAN, then 3 more (for example 27AAPFU0939F1ZV)';
  END IF;
  IF v_gstin IS NOT NULL AND v_state IS NOT NULL AND left(v_gstin, 2) <> v_state THEN
    RAISE EXCEPTION 'Your GSTIN starts with %, so your state code must be % too', left(v_gstin, 2), left(v_gstin, 2);
  END IF;
  IF nullif(btrim(p_data->>'pincode'), '') IS NOT NULL AND btrim(p_data->>'pincode') !~ '^[1-9][0-9]{5}$' THEN
    RAISE EXCEPTION 'A PIN code is 6 digits and doesn''t start with 0';
  END IF;
  IF nullif(btrim(p_data->>'default_hsn'), '') IS NOT NULL AND btrim(p_data->>'default_hsn') !~ '^[0-9]{4}([0-9]{2})?([0-9]{2})?$' THEN
    RAISE EXCEPTION 'An HSN or SAC code is 4, 6 or 8 digits';
  END IF;
  INSERT INTO einvoice.gst_settings AS t (tenant_id, environment, irp, enabled, auto, report_within_30, gstin, legal_name, trade_name,
    address1, address2, location, pincode, state_code, phone, email, default_hsn, default_unit, default_is_service, updated_by)
  VALUES (p_tenant,
    CASE WHEN p_data->>'environment' = 'production' THEN 'production' ELSE 'sandbox' END,
    CASE WHEN p_data->>'irp' = 'nic2' THEN 'nic2' ELSE 'nic1' END,
    coalesce((p_data->>'enabled')::boolean, false), coalesce((p_data->>'auto')::boolean, false),
    coalesce((p_data->>'report_within_30')::boolean, false),
    v_gstin, nullif(left(btrim(p_data->>'legal_name'), 100), ''), nullif(left(btrim(p_data->>'trade_name'), 100), ''),
    nullif(left(btrim(p_data->>'address1'), 100), ''), nullif(left(btrim(p_data->>'address2'), 100), ''),
    nullif(left(btrim(p_data->>'location'), 50), ''), nullif(btrim(p_data->>'pincode'), ''), coalesce(v_state, left(v_gstin, 2)),
    nullif(left(regexp_replace(coalesce(p_data->>'phone', ''), '[^0-9]', '', 'g'), 12), ''), nullif(left(btrim(p_data->>'email'), 100), ''),
    nullif(btrim(p_data->>'default_hsn'), ''), nullif(upper(btrim(p_data->>'default_unit')), ''),
    coalesce((p_data->>'default_is_service')::boolean, false), auth.uid())
  ON CONFLICT (tenant_id) DO UPDATE SET environment = EXCLUDED.environment, irp = EXCLUDED.irp, enabled = EXCLUDED.enabled,
    auto = EXCLUDED.auto, report_within_30 = EXCLUDED.report_within_30, gstin = EXCLUDED.gstin, legal_name = EXCLUDED.legal_name,
    trade_name = EXCLUDED.trade_name, address1 = EXCLUDED.address1, address2 = EXCLUDED.address2, location = EXCLUDED.location,
    pincode = EXCLUDED.pincode, state_code = EXCLUDED.state_code, phone = EXCLUDED.phone, email = EXCLUDED.email,
    default_hsn = EXCLUDED.default_hsn, default_unit = EXCLUDED.default_unit, default_is_service = EXCLUDED.default_is_service,
    updated_by = auth.uid(), updated_at = now();
  RETURN einvoice.gst_overview(p_tenant);
END;
$$;

-- The IRP public key is public (downloaded from the IRP's API portal), so the browser may save it
CREATE OR REPLACE FUNCTION einvoice.gst_save_public_key(p_tenant uuid, p_env text, p_key text)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE
  v text := nullif(btrim(p_key), '');
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF p_env NOT IN ('sandbox', 'production') THEN RAISE EXCEPTION 'Unknown environment'; END IF;
  IF v IS NOT NULL AND (length(v) > 4000 OR regexp_replace(regexp_replace(v, '-----[A-Z ]+-----', '', 'g'), '\s', '', 'g') !~ '^[A-Za-z0-9+/=]{200,}$') THEN
    RAISE EXCEPTION 'That doesn''t look like the IRP public key. Paste the whole key as downloaded from the IRP API portal.';
  END IF;
  INSERT INTO einvoice.gst_settings (tenant_id, updated_by) VALUES (p_tenant, auth.uid()) ON CONFLICT (tenant_id) DO NOTHING;
  IF p_env = 'sandbox' THEN
    UPDATE einvoice.gst_settings SET public_key_sandbox = v, updated_at = now(), updated_by = auth.uid() WHERE tenant_id = p_tenant;
  ELSE
    UPDATE einvoice.gst_settings SET public_key_production = v, updated_at = now(), updated_by = auth.uid() WHERE tenant_id = p_tenant;
  END IF;
  RETURN einvoice.gst_overview(p_tenant);
END;
$$;

CREATE OR REPLACE FUNCTION einvoice.gst_save_party(p_tenant uuid, p_customer uuid, p_data jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE
  v_type text := coalesce(nullif(p_data->>'supply_type', ''), 'B2B');
  v_gstin text := nullif(upper(regexp_replace(coalesce(p_data->>'gstin', ''), '\s', '', 'g')), '');
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF NOT EXISTS (SELECT 1 FROM accounting.customers WHERE id = p_customer AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Not found'; END IF;
  IF v_type NOT IN ('B2B', 'SEZWP', 'SEZWOP', 'EXPWP', 'EXPWOP', 'DEXP') THEN RAISE EXCEPTION 'Unknown type of supply'; END IF;
  IF v_type IN ('EXPWP', 'EXPWOP') THEN v_gstin := 'URP'; END IF;
  IF v_gstin IS NOT NULL AND v_gstin !~ '^([0-9]{2}[0-9A-Z]{13}|URP)$' THEN RAISE EXCEPTION 'A GSTIN is 15 characters, starting with the 2-digit state code'; END IF;
  IF nullif(btrim(p_data->>'pincode'), '') IS NOT NULL AND btrim(p_data->>'pincode') !~ '^[1-9][0-9]{5}$' THEN
    RAISE EXCEPTION 'A PIN code is 6 digits and doesn''t start with 0';
  END IF;
  INSERT INTO einvoice.gst_parties (customer_id, tenant_id, supply_type, gstin, legal_name, trade_name, address1, address2, location, pincode, state_code, country)
  VALUES (p_customer, p_tenant, v_type, v_gstin, nullif(left(btrim(p_data->>'legal_name'), 100), ''), nullif(left(btrim(p_data->>'trade_name'), 100), ''),
    nullif(left(btrim(p_data->>'address1'), 100), ''), nullif(left(btrim(p_data->>'address2'), 100), ''), nullif(left(btrim(p_data->>'location'), 50), ''),
    CASE WHEN v_type IN ('EXPWP', 'EXPWOP') THEN NULL ELSE nullif(btrim(p_data->>'pincode'), '') END,
    CASE WHEN v_type IN ('EXPWP', 'EXPWOP') THEN '96' ELSE coalesce(nullif(btrim(p_data->>'state_code'), ''), CASE WHEN v_gstin ~ '^[0-9]{2}' THEN left(v_gstin, 2) END) END,
    nullif(upper(btrim(p_data->>'country')), ''))
  ON CONFLICT (customer_id) DO UPDATE SET supply_type = EXCLUDED.supply_type, gstin = EXCLUDED.gstin, legal_name = EXCLUDED.legal_name,
    trade_name = EXCLUDED.trade_name, address1 = EXCLUDED.address1, address2 = EXCLUDED.address2, location = EXCLUDED.location,
    pincode = EXCLUDED.pincode, state_code = EXCLUDED.state_code, country = EXCLUDED.country, updated_at = now();
  RETURN (SELECT to_jsonb(p) FROM einvoice.gst_parties p WHERE p.customer_id = p_customer);
END;
$$;

CREATE OR REPLACE FUNCTION einvoice.gst_save_item(p_tenant uuid, p_item uuid, p_data jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF NOT EXISTS (SELECT 1 FROM inventory.items WHERE id = p_item AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Not found'; END IF;
  IF nullif(btrim(p_data->>'hsn'), '') IS NOT NULL AND btrim(p_data->>'hsn') !~ '^[0-9]{4}([0-9]{2})?([0-9]{2})?$' THEN
    RAISE EXCEPTION 'An HSN or SAC code is 4, 6 or 8 digits';
  END IF;
  INSERT INTO einvoice.gst_items (item_id, tenant_id, hsn, unit, is_service, cess_rate)
  VALUES (p_item, p_tenant, nullif(btrim(p_data->>'hsn'), ''), nullif(upper(btrim(p_data->>'unit')), ''),
    coalesce((p_data->>'is_service')::boolean, false), coalesce(nullif(p_data->>'cess_rate', '')::numeric, 0))
  ON CONFLICT (item_id) DO UPDATE SET hsn = EXCLUDED.hsn, unit = EXCLUDED.unit, is_service = EXCLUDED.is_service,
    cess_rate = EXCLUDED.cess_rate, updated_at = now();
  RETURN (SELECT to_jsonb(x) FROM einvoice.gst_items x WHERE x.item_id = p_item);
END;
$$;

CREATE OR REPLACE FUNCTION einvoice.gst_masters(p_tenant uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $$
BEGIN
  PERFORM accounting.require_member(p_tenant);
  RETURN jsonb_build_object(
    'customers', (SELECT coalesce(jsonb_agg(jsonb_build_object('id', c.id, 'name', c.name, 'tax_number', c.tax_number, 'address', c.address,
        'email', c.email, 'phone', c.phone, 'gst', to_jsonb(p) - 'tenant_id' - 'customer_id') ORDER BY c.name), '[]')
      FROM accounting.customers c LEFT JOIN einvoice.gst_parties p ON p.customer_id = c.id
      WHERE c.tenant_id = p_tenant AND coalesce(c.is_active, true)),
    'items', (SELECT coalesce(jsonb_agg(jsonb_build_object('id', i.id, 'name', i.name, 'sku', i.sku, 'unit', i.unit, 'inventory_hs', h.code,
        'gst', to_jsonb(x) - 'tenant_id' - 'item_id') ORDER BY i.name), '[]')
      FROM inventory.items i LEFT JOIN einvoice.gst_items x ON x.item_id = i.id LEFT JOIN inventory.hs_codes h ON h.id = i.hs_code_id
      WHERE i.tenant_id = p_tenant));
END;
$$;

-- Queue an invoice or credit note for the IRP (also used to send it again after fixing a problem)
CREATE OR REPLACE FUNCTION einvoice.gst_queue(p_tenant uuid, p_source_type text, p_source uuid, p_options jsonb DEFAULT '{}')
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE
  s einvoice.gst_settings;
  d einvoice.gst_documents;
  v_number text; v_customer text; v_total numeric; v_date date; v_type text;
  v_opts jsonb := CASE WHEN jsonb_typeof(p_options) = 'object' THEN p_options ELSE '{}' END;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  SELECT * INTO s FROM einvoice.gst_settings WHERE tenant_id = p_tenant;
  IF s.tenant_id IS NULL OR s.gstin IS NULL THEN RAISE EXCEPTION 'Set up GST e-invoicing first: add your GSTIN and address on the GST e-invoice page'; END IF;
  IF p_source_type = 'invoice' THEN
    SELECT invoice_number, customer_name, amount, coalesce(invoice_date, created_at::date), 'INV'
      INTO v_number, v_customer, v_total, v_date, v_type
    FROM accounting.invoices WHERE id = p_source AND tenant_id = p_tenant AND coalesce(status, '') NOT IN ('draft', 'void', 'cancelled');
  ELSIF p_source_type = 'credit_note' THEN
    SELECT c.credit_number, i.customer_name, c.amount, coalesce(c.credit_date, c.created_at::date), 'CRN'
      INTO v_number, v_customer, v_total, v_date, v_type
    FROM accounting.credit_notes c JOIN accounting.invoices i ON i.id = c.invoice_id
    WHERE c.id = p_source AND c.tenant_id = p_tenant AND c.voided_at IS NULL;
  ELSE
    RAISE EXCEPTION 'Choose an invoice or credit note';
  END IF;
  IF v_number IS NULL THEN RAISE EXCEPTION 'Not found (drafts and void documents can''t be registered)'; END IF;
  SELECT * INTO d FROM einvoice.gst_documents
  WHERE tenant_id = p_tenant AND environment = s.environment AND source_type = p_source_type AND source_id = p_source;
  IF d.id IS NOT NULL AND d.status = 'registered' THEN RAISE EXCEPTION 'This already has an IRN (acknowledgement %)', d.ack_no; END IF;
  IF d.id IS NOT NULL AND d.status = 'cancelled' THEN RAISE EXCEPTION 'Its IRN was cancelled. The IRP never allows the same document number again: issue a new invoice.'; END IF;
  IF d.id IS NOT NULL AND d.status = 'sending' AND d.claimed_at > now() - interval '2 minutes' THEN
    RAISE EXCEPTION 'This one is being sent to the IRP right now';
  END IF;
  INSERT INTO einvoice.gst_documents (tenant_id, environment, source_type, source_id, doc_type, number, doc_date, customer_name, total, options, status, created_by)
  VALUES (p_tenant, s.environment, p_source_type, p_source, v_type, v_number, v_date, v_customer, v_total, v_opts,
    CASE WHEN coalesce(demo.is_demo_tenant(p_tenant), false) THEN 'demo' ELSE 'queued' END, auth.uid())
  ON CONFLICT (tenant_id, environment, source_type, source_id) DO UPDATE SET status = EXCLUDED.status, number = EXCLUDED.number,
    doc_date = EXCLUDED.doc_date, customer_name = EXCLUDED.customer_name, total = EXCLUDED.total,
    options = CASE WHEN EXCLUDED.options = '{}'::jsonb THEN einvoice.gst_documents.options ELSE EXCLUDED.options END,
    next_attempt_at = now(), errors = '[]', updated_at = now()
  RETURNING * INTO d;
  RETURN einvoice.gst_doc_json(d);
END;
$$;

-- IRN, acknowledgement and signed QR for printing an invoice
CREATE OR REPLACE FUNCTION einvoice.gst_for_invoice(p_tenant uuid, p_source uuid)
RETURNS jsonb LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO ''
AS $$
  SELECT jsonb_build_object('status', d.status, 'irn', d.irn, 'ack_no', d.ack_no, 'ack_date', d.ack_date, 'qr', d.signed_qr,
    'environment', d.environment, 'ewb_no', d.ewb_no, 'ewb_valid_till', d.ewb_valid_till)
  FROM einvoice.gst_documents d
  WHERE d.tenant_id = p_tenant AND d.source_id = p_source AND d.status IN ('registered', 'cancelled') AND d.irn IS NOT NULL
    AND EXISTS (SELECT 1 FROM public.tenant_members m WHERE m.tenant_id = p_tenant AND m.user_id = auth.uid())
  ORDER BY d.environment = 'production' DESC, d.updated_at DESC LIMIT 1
$$;

-- ---------------------------------------------------------------- server functions (need the server key)
CREATE OR REPLACE FUNCTION einvoice.gst_srv_context(p_key text, p_tenant uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE
  s einvoice.gst_settings;
  n text;
BEGIN
  PERFORM einvoice.require_server(p_key, p_tenant);
  SELECT * INTO s FROM einvoice.gst_settings WHERE tenant_id = p_tenant;
  IF s.tenant_id IS NULL THEN RAISE EXCEPTION 'GST e-invoicing isn''t set up for this company'; END IF;
  RETURN jsonb_build_object('settings', to_jsonb(s) - 'public_key_sandbox' - 'public_key_production',
    'is_demo', coalesce(demo.is_demo_tenant(p_tenant), false),
    'public_key', CASE WHEN s.environment = 'production' THEN s.public_key_production ELSE s.public_key_sandbox END,
    'api_user', einvoice.get_secret(einvoice.gst_secret_name(p_tenant, s.environment, 'api_user')),
    'api_password', einvoice.get_secret(einvoice.gst_secret_name(p_tenant, s.environment, 'api_password')),
    'client_id', einvoice.get_secret(einvoice.gst_secret_name(p_tenant, s.environment, 'client_id')),
    'client_secret', einvoice.get_secret(einvoice.gst_secret_name(p_tenant, s.environment, 'client_secret')),
    'session', (einvoice.get_secret(einvoice.gst_secret_name(p_tenant, s.environment, 'session')))::jsonb);
END;
$$;

CREATE OR REPLACE FUNCTION einvoice.gst_put_vault(p_name text, p_value text, p_note text)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE sid uuid := (SELECT id FROM vault.secrets WHERE name = p_name LIMIT 1);
BEGIN
  IF p_value IS NULL THEN DELETE FROM vault.secrets WHERE name = p_name;
  ELSIF sid IS NULL THEN PERFORM vault.create_secret(p_value, p_name, p_note);
  ELSE PERFORM vault.update_secret(sid, p_value);
  END IF;
END;
$$;

-- Saves (or clears, with null) an API credential. Called by /api/gst/credentials as a manager.
CREATE OR REPLACE FUNCTION einvoice.gst_srv_put_secret(p_key text, p_tenant uuid, p_env text, p_kind text, p_value text)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
BEGIN
  PERFORM einvoice.require_server(p_key, p_tenant);
  PERFORM accounting.require_manager(p_tenant);
  IF p_env NOT IN ('sandbox', 'production') OR p_kind NOT IN ('api_user', 'api_password', 'client_id', 'client_secret') THEN
    RAISE EXCEPTION 'Unknown credential';
  END IF;
  IF p_value IS NOT NULL AND (length(p_value) < 3 OR length(p_value) > 500) THEN RAISE EXCEPTION 'That value is too short or too long'; END IF;
  PERFORM einvoice.gst_put_vault(einvoice.gst_secret_name(p_tenant, p_env, p_kind), p_value, 'India IRP API credential, written by einvoice.gst_srv_put_secret');
  -- a changed credential ends the current IRP session
  PERFORM einvoice.gst_put_vault(einvoice.gst_secret_name(p_tenant, p_env, 'session'), NULL, NULL);
END;
$$;

-- The IRP session (auth token + decrypted SEK + expiry), kept so each call doesn't sign in again
CREATE OR REPLACE FUNCTION einvoice.gst_srv_put_session(p_key text, p_tenant uuid, p_env text, p_session jsonb)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
BEGIN
  PERFORM einvoice.require_server(p_key, p_tenant);
  IF p_env NOT IN ('sandbox', 'production') THEN RAISE EXCEPTION 'Unknown environment'; END IF;
  IF p_session IS NOT NULL AND (p_session->>'token' IS NULL OR p_session->>'sek' IS NULL OR length(p_session::text) > 4000) THEN
    RAISE EXCEPTION 'Bad session';
  END IF;
  PERFORM einvoice.gst_put_vault(einvoice.gst_secret_name(p_tenant, p_env, 'session'), p_session::text, 'India IRP session, written by einvoice.gst_srv_put_session');
END;
$$;

CREATE OR REPLACE FUNCTION einvoice.gst_srv_check(p_key text, p_tenant uuid, p_result jsonb)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
BEGIN
  PERFORM einvoice.require_server(p_key, p_tenant);
  UPDATE einvoice.gst_settings SET last_check = p_result || jsonb_build_object('at', now()), updated_at = now() WHERE tenant_id = p_tenant;
END;
$$;

-- Everything needed to build the INV-01 JSON for a document
CREATE OR REPLACE FUNCTION einvoice.gst_srv_source(p_key text, p_tenant uuid, p_doc uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE
  d einvoice.gst_documents;
  inv accounting.invoices;
  cn accounting.credit_notes;
  v_lines jsonb;
BEGIN
  PERFORM einvoice.require_server(p_key, p_tenant);
  SELECT * INTO d FROM einvoice.gst_documents WHERE id = p_doc AND tenant_id = p_tenant;
  IF d.id IS NULL THEN RAISE EXCEPTION 'Not found'; END IF;
  IF d.source_type = 'credit_note' THEN
    SELECT * INTO cn FROM accounting.credit_notes WHERE id = d.source_id AND tenant_id = p_tenant;
    SELECT * INTO inv FROM accounting.invoices WHERE id = cn.invoice_id AND tenant_id = p_tenant;
  ELSE
    SELECT * INTO inv FROM accounting.invoices WHERE id = d.source_id AND tenant_id = p_tenant;
  END IF;
  IF inv.id IS NULL THEN RAISE EXCEPTION 'Not found'; END IF;
  SELECT coalesce(jsonb_agg(jsonb_build_object(
      'description', coalesce(nullif(btrim(l->>'description'), ''), it.name, 'Item'),
      'quantity', coalesce(nullif(l->>'quantity', '')::numeric, 1),
      'unit_price', coalesce(nullif(l->>'unit_price', '')::numeric, 0),
      'discount', coalesce(nullif(l->>'discount', '')::numeric, 0),
      'gst_rate', tr.rate, 'tax_name', tr.name,
      'hsn', coalesce(x.hsn, regexp_replace(coalesce(h.code, ''), '[^0-9]', '', 'g')), 'unit', coalesce(x.unit, upper(it.unit)),
      'is_service', x.is_service, 'cess_rate', x.cess_rate) ORDER BY ord), '[]')
    INTO v_lines
  FROM jsonb_array_elements(CASE WHEN jsonb_typeof(inv.line_items) = 'array' THEN inv.line_items ELSE '[]' END) WITH ORDINALITY AS q(l, ord)
  LEFT JOIN accounting.tax_rates tr ON tr.tenant_id = p_tenant AND l->>'tax_rate_id' ~* '^[0-9a-f-]{36}$' AND tr.id = (l->>'tax_rate_id')::uuid
  LEFT JOIN inventory.items it ON it.tenant_id = p_tenant AND l->>'item_id' ~* '^[0-9a-f-]{36}$' AND it.id = (l->>'item_id')::uuid
  LEFT JOIN einvoice.gst_items x ON x.item_id = it.id
  LEFT JOIN inventory.hs_codes h ON h.id = it.hs_code_id;
  RETURN jsonb_build_object('doc', einvoice.gst_doc_json(d),
    'invoice', jsonb_build_object('id', inv.id, 'number', inv.invoice_number, 'date', coalesce(inv.invoice_date, inv.created_at::date),
      'currency', inv.currency, 'subtotal', coalesce(inv.subtotal, inv.amount - coalesce(inv.tax_amount, 0)),
      'tax', coalesce(inv.tax_amount, 0), 'total', inv.amount, 'lines', v_lines),
    'credit_note', CASE WHEN cn.id IS NOT NULL THEN jsonb_build_object('id', cn.id, 'number', cn.credit_number,
      'date', coalesce(cn.credit_date, cn.created_at::date), 'amount', cn.amount, 'tax', coalesce(cn.tax_amount, 0), 'reason', cn.reason) END,
    'original', CASE WHEN cn.id IS NOT NULL THEN (SELECT jsonb_build_object('irn', o.irn, 'status', o.status) FROM einvoice.gst_documents o
      WHERE o.tenant_id = p_tenant AND o.environment = d.environment AND o.source_type = 'invoice' AND o.source_id = inv.id) END,
    'buyer', (SELECT jsonb_build_object('name', coalesce(c.name, inv.customer_name), 'address', c.address, 'tax_number', c.tax_number,
        'email', coalesce(c.email, inv.customer_email), 'phone', c.phone, 'gst', to_jsonb(p) - 'tenant_id' - 'customer_id')
      FROM (SELECT 1) one LEFT JOIN accounting.customers c ON c.id = inv.customer_id AND c.tenant_id = p_tenant
      LEFT JOIN einvoice.gst_parties p ON p.customer_id = c.id));
END;
$$;

CREATE OR REPLACE FUNCTION einvoice.gst_srv_claim(p_key text, p_tenant uuid, p_doc uuid)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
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
$$;

-- Records the IRP's answer to "generate IRN". Failed sends wait 1, 2, 4 ... minutes, up to 6 hours.
CREATE OR REPLACE FUNCTION einvoice.gst_srv_result(p_key text, p_tenant uuid, p_doc uuid, p_data jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE
  d einvoice.gst_documents;
  v_status text := p_data->>'status';
BEGIN
  PERFORM einvoice.require_server(p_key, p_tenant);
  IF v_status NOT IN ('queued', 'registered', 'rejected', 'failed') THEN RAISE EXCEPTION 'Unknown status'; END IF;
  UPDATE einvoice.gst_documents SET
    status = v_status,
    irn = coalesce(nullif(lower(p_data->>'irn'), ''), irn),
    ack_no = coalesce(nullif(left(p_data->>'ack_no', 30), ''), ack_no),
    ack_date = coalesce((p_data->>'ack_date')::timestamptz, ack_date),
    signed_invoice = coalesce(p_data->>'signed_invoice', signed_invoice),
    signed_qr = coalesce(p_data->>'signed_qr', signed_qr),
    ewb_no = coalesce(nullif(p_data->>'ewb_no', ''), ewb_no),
    ewb_date = coalesce((p_data->>'ewb_date')::timestamptz, ewb_date),
    ewb_valid_till = coalesce((p_data->>'ewb_valid_till')::timestamptz, ewb_valid_till),
    payload = coalesce(p_data->'payload', payload),
    response = coalesce(p_data->'response', response),
    errors = coalesce(p_data->'errors', '[]'),
    http_status = (p_data->>'http_status')::integer,
    registered_at = CASE WHEN v_status = 'registered' THEN coalesce(registered_at, now()) ELSE registered_at END,
    next_attempt_at = CASE WHEN v_status = 'failed'
      THEN now() + least(interval '6 hours', interval '1 minute' * power(2, least(attempts, 9))) ELSE now() END,
    claimed_at = NULL, updated_at = now()
  WHERE id = p_doc AND tenant_id = p_tenant
  RETURNING * INTO d;
  IF d.id IS NULL THEN RAISE EXCEPTION 'Not found'; END IF;
  RETURN einvoice.gst_doc_json(d);
END;
$$;

-- Finds (or makes) the document for a source and claims it; used when a person presses "Get IRN"
CREATE OR REPLACE FUNCTION einvoice.gst_srv_open(p_key text, p_tenant uuid, p_source_type text, p_source uuid, p_options jsonb DEFAULT '{}')
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE
  v jsonb;
BEGIN
  PERFORM einvoice.require_server(p_key, p_tenant);
  IF auth.uid() IS NULL THEN RAISE EXCEPTION 'Please sign in again' USING ERRCODE = '42501'; END IF;
  v := einvoice.gst_queue(p_tenant, p_source_type, p_source, p_options);
  IF v->>'status' = 'demo' THEN RETURN v; END IF;
  RETURN einvoice.gst_srv_claim(p_key, p_tenant, (v->>'id')::uuid);
END;
$$;

-- A registered document, for cancelling or making an e-way bill (as the signed-in person)
CREATE OR REPLACE FUNCTION einvoice.gst_srv_doc(p_key text, p_tenant uuid, p_doc uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE d einvoice.gst_documents;
BEGIN
  PERFORM einvoice.require_server(p_key, p_tenant);
  SELECT * INTO d FROM einvoice.gst_documents WHERE id = p_doc AND tenant_id = p_tenant;
  IF d.id IS NULL THEN RAISE EXCEPTION 'Not found'; END IF;
  RETURN einvoice.gst_doc_json(d);
END;
$$;

CREATE OR REPLACE FUNCTION einvoice.gst_srv_cancelled(p_key text, p_tenant uuid, p_doc uuid, p_data jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE d einvoice.gst_documents;
BEGIN
  PERFORM einvoice.require_server(p_key, p_tenant);
  PERFORM accounting.require_manager(p_tenant);
  IF coalesce((p_data->>'ok')::boolean, false) THEN
    UPDATE einvoice.gst_documents SET status = 'cancelled', cancelled_at = coalesce((p_data->>'cancelled_at')::timestamptz, now()),
      cancel_reason = p_data->>'reason', cancel_remark = left(p_data->>'remark', 100), errors = '[]', updated_at = now()
    WHERE id = p_doc AND tenant_id = p_tenant AND status = 'registered' RETURNING * INTO d;
  ELSE
    UPDATE einvoice.gst_documents SET errors = coalesce(p_data->'errors', '[]'), updated_at = now()
    WHERE id = p_doc AND tenant_id = p_tenant RETURNING * INTO d;
  END IF;
  IF d.id IS NULL THEN RAISE EXCEPTION 'Not found'; END IF;
  RETURN einvoice.gst_doc_json(d);
END;
$$;

CREATE OR REPLACE FUNCTION einvoice.gst_srv_ewb(p_key text, p_tenant uuid, p_doc uuid, p_data jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE d einvoice.gst_documents;
BEGIN
  PERFORM einvoice.require_server(p_key, p_tenant);
  IF coalesce((p_data->>'ok')::boolean, false) THEN
    UPDATE einvoice.gst_documents SET ewb_no = left(p_data->>'ewb_no', 20), ewb_date = (p_data->>'ewb_date')::timestamptz,
      ewb_valid_till = (p_data->>'ewb_valid_till')::timestamptz, ewb_details = p_data->'details', ewb_errors = '[]', updated_at = now()
    WHERE id = p_doc AND tenant_id = p_tenant AND status = 'registered' RETURNING * INTO d;
  ELSE
    UPDATE einvoice.gst_documents SET ewb_details = coalesce(p_data->'details', ewb_details), ewb_errors = coalesce(p_data->'errors', '[]'), updated_at = now()
    WHERE id = p_doc AND tenant_id = p_tenant RETURNING * INTO d;
  END IF;
  IF d.id IS NULL THEN RAISE EXCEPTION 'Not found'; END IF;
  RETURN einvoice.gst_doc_json(d);
END;
$$;

CREATE OR REPLACE FUNCTION einvoice.gst_srv_due(p_key text, p_limit integer DEFAULT 25)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $$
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
$$;

-- ---------------------------------------------------------------- automatic queueing
CREATE OR REPLACE FUNCTION einvoice.gst_invoice_queued()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE
  s einvoice.gst_settings;
BEGIN
  IF coalesce(NEW.status, '') IN ('draft', 'void', 'cancelled') THEN RETURN NEW; END IF;
  IF TG_OP = 'UPDATE' AND coalesce(OLD.status, '') NOT IN ('draft') THEN RETURN NEW; END IF;
  SELECT * INTO s FROM einvoice.gst_settings WHERE tenant_id = NEW.tenant_id AND enabled AND auto AND gstin IS NOT NULL;
  IF s.tenant_id IS NULL THEN RETURN NEW; END IF;
  -- only customers set up as GST-registered (B2B, SEZ, export, deemed export) need an IRN
  IF NOT EXISTS (SELECT 1 FROM einvoice.gst_parties p WHERE p.customer_id = NEW.customer_id AND p.gstin IS NOT NULL) THEN RETURN NEW; END IF;
  INSERT INTO einvoice.gst_documents (tenant_id, environment, source_type, source_id, doc_type, number, doc_date, customer_name, total, status)
  VALUES (NEW.tenant_id, s.environment, 'invoice', NEW.id, 'INV', NEW.invoice_number, coalesce(NEW.invoice_date, NEW.created_at::date),
    NEW.customer_name, NEW.amount, CASE WHEN coalesce(demo.is_demo_tenant(NEW.tenant_id), false) THEN 'demo' ELSE 'queued' END)
  ON CONFLICT (tenant_id, environment, source_type, source_id) DO NOTHING;
  RETURN NEW;
END;
$$;
DROP TRIGGER IF EXISTS gst_invoice_queued ON accounting.invoices;
CREATE TRIGGER gst_invoice_queued AFTER INSERT OR UPDATE OF status ON accounting.invoices
  FOR EACH ROW EXECUTE FUNCTION einvoice.gst_invoice_queued();

CREATE OR REPLACE FUNCTION einvoice.gst_kick()
RETURNS boolean LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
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
$$;

DO $$ BEGIN
  PERFORM cron.unschedule('gst-irp-queue') WHERE EXISTS (SELECT 1 FROM cron.job WHERE jobname = 'gst-irp-queue');
  PERFORM cron.schedule('gst-irp-queue', '* * * * *', 'SELECT einvoice.gst_kick()');
END $$;

-- ---------------------------------------------------------------- grants
REVOKE ALL ON FUNCTION einvoice.gst_secret_name(uuid, text, text), einvoice.gst_doc_json(einvoice.gst_documents),
  einvoice.gst_overview(uuid), einvoice.gst_save_settings(uuid, jsonb), einvoice.gst_save_public_key(uuid, text, text),
  einvoice.gst_save_party(uuid, uuid, jsonb), einvoice.gst_save_item(uuid, uuid, jsonb), einvoice.gst_masters(uuid),
  einvoice.gst_queue(uuid, text, uuid, jsonb), einvoice.gst_for_invoice(uuid, uuid),
  einvoice.gst_srv_context(text, uuid), einvoice.gst_put_vault(text, text, text), einvoice.gst_srv_put_secret(text, uuid, text, text, text),
  einvoice.gst_srv_put_session(text, uuid, text, jsonb), einvoice.gst_srv_check(text, uuid, jsonb), einvoice.gst_srv_source(text, uuid, uuid),
  einvoice.gst_srv_claim(text, uuid, uuid), einvoice.gst_srv_result(text, uuid, uuid, jsonb),
  einvoice.gst_srv_open(text, uuid, text, uuid, jsonb), einvoice.gst_srv_doc(text, uuid, uuid),
  einvoice.gst_srv_cancelled(text, uuid, uuid, jsonb), einvoice.gst_srv_ewb(text, uuid, uuid, jsonb),
  einvoice.gst_srv_due(text, integer), einvoice.gst_invoice_queued(), einvoice.gst_kick()
  FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION einvoice.gst_overview(uuid), einvoice.gst_save_settings(uuid, jsonb), einvoice.gst_save_public_key(uuid, text, text),
  einvoice.gst_save_party(uuid, uuid, jsonb), einvoice.gst_save_item(uuid, uuid, jsonb), einvoice.gst_masters(uuid),
  einvoice.gst_queue(uuid, text, uuid, jsonb), einvoice.gst_for_invoice(uuid, uuid),
  einvoice.gst_srv_put_secret(text, uuid, text, text, text), einvoice.gst_srv_open(text, uuid, text, uuid, jsonb),
  einvoice.gst_srv_doc(text, uuid, uuid), einvoice.gst_srv_cancelled(text, uuid, uuid, jsonb), einvoice.gst_srv_ewb(text, uuid, uuid, jsonb)
  TO authenticated;
-- The retry queue runs with no one signed in (anon key + server key), like the ZATCA and FBR queues
GRANT EXECUTE ON FUNCTION einvoice.gst_srv_context(text, uuid), einvoice.gst_srv_put_session(text, uuid, text, jsonb),
  einvoice.gst_srv_check(text, uuid, jsonb), einvoice.gst_srv_source(text, uuid, uuid), einvoice.gst_srv_claim(text, uuid, uuid),
  einvoice.gst_srv_result(text, uuid, uuid, jsonb), einvoice.gst_srv_due(text, integer)
  TO anon, authenticated;
