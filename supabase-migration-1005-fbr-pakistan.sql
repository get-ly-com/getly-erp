-- 1005: Pakistan FBR e-invoicing, built into the ERP.
--   (a) FBR Digital Invoicing (DI) for sales-tax-registered sellers: each sales invoice is posted to
--       the FBR DI API, which answers with an FBR invoice number that goes on the invoice with a QR code.
--   (b) FBR POS integration for Tier-1 retailers: every completed till sale is reported to the FBR
--       IMS POS API and the FBR invoice number and QR code are printed on the receipt. Sales rung up
--       offline are queued here when they reach the server and reported by the retry queue.
-- Tokens (the DI security token and the POS token) live in Vault, named fbr_<tenant>_<env>_<kind>, and are
-- read only by the einvoice.fbr_srv_* functions, which need the server key (einvoice.require_server).
-- They never go to the browser. The calls to FBR are made by frontend/pages/api/fbr/*.

-- ---------------------------------------------------------------- schemes
INSERT INTO einvoice.schemes (code, country, country_name, name, authority, status, adapter, note, sort)
VALUES
  ('fbr_di', 'PK', 'Pakistan', 'FBR Digital Invoicing', 'Federal Board of Revenue', 'live', 'fbr_di',
   'Sales-tax-registered businesses post each sales tax invoice to FBR and print the FBR invoice number and QR code on it.', 20),
  ('fbr_pos', 'PK', 'Pakistan', 'FBR POS integration (Tier-1 retail)', 'Federal Board of Revenue', 'live', 'fbr_pos',
   'Tier-1 retailers report every till sale to FBR and print the FBR invoice number and QR code on the receipt.', 21)
ON CONFLICT (code) DO UPDATE SET name = EXCLUDED.name, authority = EXCLUDED.authority, status = EXCLUDED.status,
  adapter = EXCLUDED.adapter, note = EXCLUDED.note;

-- ---------------------------------------------------------------- tables
CREATE TABLE IF NOT EXISTS einvoice.fbr_settings (
  tenant_id uuid PRIMARY KEY REFERENCES public.tenants(id) ON DELETE CASCADE,
  environment text NOT NULL DEFAULT 'sandbox' CHECK (environment IN ('sandbox', 'production')),
  di_enabled boolean NOT NULL DEFAULT false,
  di_auto boolean NOT NULL DEFAULT false,          -- post each invoice to FBR as soon as it is issued
  pos_enabled boolean NOT NULL DEFAULT false,
  seller_ntn text CHECK (seller_ntn IS NULL OR seller_ntn ~ '^([0-9]{7}|[0-9]{13})$'),
  seller_strn text CHECK (seller_strn IS NULL OR seller_strn ~ '^[0-9-]{5,20}$'),
  business_name text CHECK (length(business_name) <= 200),
  province text CHECK (length(province) <= 60),
  address text CHECK (length(address) <= 300),
  default_scenario text CHECK (default_scenario IS NULL OR default_scenario ~ '^SN[0-9]{3}$'),
  default_hs_code text CHECK (default_hs_code IS NULL OR default_hs_code ~ '^[0-9]{4}\.[0-9]{4}$'),
  default_uom text CHECK (length(default_uom) <= 60),
  default_sale_type text CHECK (length(default_sale_type) <= 120),
  pos_id text CHECK (pos_id IS NULL OR pos_id ~ '^[0-9]{1,12}$'),
  pos_fee boolean NOT NULL DEFAULT false,          -- report FBR's Re 1 POS service fee with each sale
  updated_by uuid REFERENCES auth.users(id) ON DELETE SET NULL,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now()
);

-- FBR details for a customer (buyer). Registered buyers need their NTN or CNIC and province.
CREATE TABLE IF NOT EXISTS einvoice.fbr_buyers (
  customer_id uuid PRIMARY KEY REFERENCES accounting.customers(id) ON DELETE CASCADE,
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  registration text NOT NULL DEFAULT 'Unregistered' CHECK (registration IN ('Registered', 'Unregistered')),
  ntn_cnic text CHECK (ntn_cnic IS NULL OR ntn_cnic ~ '^([0-9]{7}|[0-9]{13})$'),
  province text CHECK (length(province) <= 60),
  updated_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS fbr_buyers_tenant ON einvoice.fbr_buyers (tenant_id);

-- FBR details for a stock item: HS code, unit of measure, sale type and SRO references
CREATE TABLE IF NOT EXISTS einvoice.fbr_items (
  item_id uuid PRIMARY KEY REFERENCES inventory.items(id) ON DELETE CASCADE,
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  hs_code text CHECK (hs_code IS NULL OR hs_code ~ '^[0-9]{4}\.[0-9]{4}$'),
  uom text CHECK (length(uom) <= 60),
  sale_type text CHECK (length(sale_type) <= 120),
  sro_schedule_no text CHECK (length(sro_schedule_no) <= 60),
  sro_item_serial_no text CHECK (length(sro_item_serial_no) <= 60),
  fixed_value numeric(14,2),                       -- notified value or retail price, for third-schedule goods
  updated_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS fbr_items_tenant ON einvoice.fbr_items (tenant_id);

-- One row per invoice (kind di) or till sale (kind pos) per environment
CREATE TABLE IF NOT EXISTS einvoice.fbr_documents (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  kind text NOT NULL CHECK (kind IN ('di', 'pos')),
  environment text NOT NULL CHECK (environment IN ('sandbox', 'production')),
  source_type text NOT NULL CHECK (source_type IN ('invoice', 'order')),
  source_id uuid NOT NULL,
  number text,                                     -- our invoice or sale number
  customer_name text,
  total numeric(14,2),
  tax numeric(14,2),
  status text NOT NULL DEFAULT 'queued'
    CHECK (status IN ('queued', 'sending', 'valid', 'accepted', 'rejected', 'failed', 'demo')),
  fbr_number text CHECK (length(fbr_number) <= 100),
  fbr_date text CHECK (length(fbr_date) <= 40),
  payload jsonb,
  response jsonb,
  errors jsonb NOT NULL DEFAULT '[]',
  http_status integer,
  attempts integer NOT NULL DEFAULT 0,
  next_attempt_at timestamptz NOT NULL DEFAULT now(),
  claimed_at timestamptz,
  submitted_at timestamptz,
  created_by uuid REFERENCES auth.users(id) ON DELETE SET NULL,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (tenant_id, kind, environment, source_id)
);
CREATE INDEX IF NOT EXISTS fbr_documents_due ON einvoice.fbr_documents (next_attempt_at) WHERE status IN ('queued', 'failed', 'sending');
CREATE INDEX IF NOT EXISTS fbr_documents_tenant ON einvoice.fbr_documents (tenant_id, created_at DESC);
CREATE INDEX IF NOT EXISTS fbr_documents_source ON einvoice.fbr_documents (source_id);

ALTER TABLE einvoice.fbr_settings ENABLE ROW LEVEL SECURITY;
ALTER TABLE einvoice.fbr_buyers ENABLE ROW LEVEL SECURITY;
ALTER TABLE einvoice.fbr_items ENABLE ROW LEVEL SECURITY;
ALTER TABLE einvoice.fbr_documents ENABLE ROW LEVEL SECURITY;
-- No policies: everything goes through the functions below.
REVOKE ALL ON einvoice.fbr_settings, einvoice.fbr_buyers, einvoice.fbr_items, einvoice.fbr_documents FROM PUBLIC, anon, authenticated;

-- ---------------------------------------------------------------- helpers
CREATE OR REPLACE FUNCTION einvoice.fbr_secret_name(p_tenant uuid, p_env text, p_kind text)
RETURNS text LANGUAGE sql IMMUTABLE SET search_path TO ''
AS $$ SELECT 'fbr_' || p_tenant::text || '_' || p_env || '_' || p_kind $$;

CREATE OR REPLACE FUNCTION einvoice.fbr_role(p_tenant uuid)
RETURNS text LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO ''
AS $$ SELECT role FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = auth.uid() LIMIT 1 $$;

-- Plain row for the browser: never includes tokens, only whether they are saved
CREATE OR REPLACE FUNCTION einvoice.fbr_doc_json(d einvoice.fbr_documents)
RETURNS jsonb LANGUAGE sql STABLE SET search_path TO ''
AS $$ SELECT jsonb_build_object('id', d.id, 'kind', d.kind, 'environment', d.environment, 'source_type', d.source_type,
  'source_id', d.source_id, 'number', d.number, 'customer_name', d.customer_name, 'total', d.total, 'tax', d.tax,
  'status', d.status, 'fbr_number', d.fbr_number, 'fbr_date', d.fbr_date, 'errors', d.errors, 'http_status', d.http_status,
  'attempts', d.attempts, 'next_attempt_at', d.next_attempt_at, 'submitted_at', d.submitted_at, 'created_at', d.created_at,
  'updated_at', d.updated_at) $$;

-- ---------------------------------------------------------------- browser functions
CREATE OR REPLACE FUNCTION einvoice.fbr_overview(p_tenant uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $$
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
$$;

CREATE OR REPLACE FUNCTION einvoice.fbr_list(p_tenant uuid, p_kind text DEFAULT NULL, p_status text DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $$
BEGIN
  PERFORM accounting.require_member(p_tenant);
  RETURN (SELECT coalesce(jsonb_agg(einvoice.fbr_doc_json(d) ORDER BY d.created_at DESC), '[]') FROM einvoice.fbr_documents d
    WHERE d.id IN (SELECT x.id FROM einvoice.fbr_documents x
      WHERE x.tenant_id = p_tenant AND (p_kind IS NULL OR x.kind = p_kind) AND (p_status IS NULL OR x.status = p_status)
      ORDER BY x.created_at DESC LIMIT 200));
END;
$$;

CREATE OR REPLACE FUNCTION einvoice.fbr_save_settings(p_tenant uuid, p_data jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE
  f text;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF p_data IS NULL OR jsonb_typeof(p_data) <> 'object' THEN RAISE EXCEPTION 'Nothing to save'; END IF;
  f := nullif(btrim(p_data->>'seller_ntn'), '');
  IF f IS NOT NULL AND f !~ '^([0-9]{7}|[0-9]{13})$' THEN
    RAISE EXCEPTION 'The NTN should be 7 digits (or your 13-digit CNIC if you are an individual), with no dashes';
  END IF;
  INSERT INTO einvoice.fbr_settings AS t (tenant_id, environment, di_enabled, di_auto, pos_enabled, seller_ntn, seller_strn,
    business_name, province, address, default_scenario, default_hs_code, default_uom, default_sale_type, pos_id, pos_fee, updated_by)
  VALUES (p_tenant,
    CASE WHEN p_data->>'environment' = 'production' THEN 'production' ELSE 'sandbox' END,
    coalesce((p_data->>'di_enabled')::boolean, false), coalesce((p_data->>'di_auto')::boolean, false),
    coalesce((p_data->>'pos_enabled')::boolean, false),
    f, nullif(btrim(p_data->>'seller_strn'), ''), nullif(btrim(p_data->>'business_name'), ''),
    nullif(upper(btrim(p_data->>'province')), ''), nullif(btrim(p_data->>'address'), ''),
    nullif(upper(btrim(p_data->>'default_scenario')), ''), nullif(btrim(p_data->>'default_hs_code'), ''),
    nullif(btrim(p_data->>'default_uom'), ''), nullif(btrim(p_data->>'default_sale_type'), ''),
    nullif(btrim(p_data->>'pos_id'), ''), coalesce((p_data->>'pos_fee')::boolean, false), auth.uid())
  ON CONFLICT (tenant_id) DO UPDATE SET environment = EXCLUDED.environment, di_enabled = EXCLUDED.di_enabled,
    di_auto = EXCLUDED.di_auto, pos_enabled = EXCLUDED.pos_enabled, seller_ntn = EXCLUDED.seller_ntn,
    seller_strn = EXCLUDED.seller_strn, business_name = EXCLUDED.business_name, province = EXCLUDED.province,
    address = EXCLUDED.address, default_scenario = EXCLUDED.default_scenario, default_hs_code = EXCLUDED.default_hs_code,
    default_uom = EXCLUDED.default_uom, default_sale_type = EXCLUDED.default_sale_type, pos_id = EXCLUDED.pos_id,
    pos_fee = EXCLUDED.pos_fee, updated_by = auth.uid(), updated_at = now();
  RETURN einvoice.fbr_overview(p_tenant);
END;
$$;

CREATE OR REPLACE FUNCTION einvoice.fbr_save_buyer(p_tenant uuid, p_customer uuid, p_data jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE
  v_id text := nullif(regexp_replace(coalesce(p_data->>'ntn_cnic', ''), '[^0-9]', '', 'g'), '');
  v_reg text := CASE WHEN p_data->>'registration' = 'Registered' THEN 'Registered' ELSE 'Unregistered' END;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF NOT EXISTS (SELECT 1 FROM accounting.customers WHERE id = p_customer AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Not found'; END IF;
  IF v_id IS NOT NULL AND v_id !~ '^([0-9]{7}|[0-9]{13})$' THEN RAISE EXCEPTION 'An NTN has 7 digits and a CNIC has 13'; END IF;
  IF v_reg = 'Registered' AND v_id IS NULL THEN RAISE EXCEPTION 'A registered buyer needs their NTN or CNIC'; END IF;
  INSERT INTO einvoice.fbr_buyers (customer_id, tenant_id, registration, ntn_cnic, province)
  VALUES (p_customer, p_tenant, v_reg, v_id, nullif(upper(btrim(p_data->>'province')), ''))
  ON CONFLICT (customer_id) DO UPDATE SET registration = EXCLUDED.registration, ntn_cnic = EXCLUDED.ntn_cnic,
    province = EXCLUDED.province, updated_at = now();
  RETURN (SELECT to_jsonb(b) FROM einvoice.fbr_buyers b WHERE b.customer_id = p_customer);
END;
$$;

CREATE OR REPLACE FUNCTION einvoice.fbr_save_item(p_tenant uuid, p_item uuid, p_data jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF NOT EXISTS (SELECT 1 FROM inventory.items WHERE id = p_item AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Not found'; END IF;
  IF nullif(btrim(p_data->>'hs_code'), '') IS NOT NULL AND btrim(p_data->>'hs_code') !~ '^[0-9]{4}\.[0-9]{4}$' THEN
    RAISE EXCEPTION 'An HS code for FBR looks like 0101.2100 (four digits, a dot, four digits)';
  END IF;
  INSERT INTO einvoice.fbr_items (item_id, tenant_id, hs_code, uom, sale_type, sro_schedule_no, sro_item_serial_no, fixed_value)
  VALUES (p_item, p_tenant, nullif(btrim(p_data->>'hs_code'), ''), nullif(btrim(p_data->>'uom'), ''),
    nullif(btrim(p_data->>'sale_type'), ''), nullif(btrim(p_data->>'sro_schedule_no'), ''),
    nullif(btrim(p_data->>'sro_item_serial_no'), ''), nullif(p_data->>'fixed_value', '')::numeric)
  ON CONFLICT (item_id) DO UPDATE SET hs_code = EXCLUDED.hs_code, uom = EXCLUDED.uom, sale_type = EXCLUDED.sale_type,
    sro_schedule_no = EXCLUDED.sro_schedule_no, sro_item_serial_no = EXCLUDED.sro_item_serial_no,
    fixed_value = EXCLUDED.fixed_value, updated_at = now();
  RETURN (SELECT to_jsonb(x) FROM einvoice.fbr_items x WHERE x.item_id = p_item);
END;
$$;

-- What the FBR page needs to edit buyers and items
CREATE OR REPLACE FUNCTION einvoice.fbr_masters(p_tenant uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $$
BEGIN
  PERFORM accounting.require_member(p_tenant);
  RETURN jsonb_build_object(
    'customers', (SELECT coalesce(jsonb_agg(jsonb_build_object('id', c.id, 'name', c.name, 'tax_number', c.tax_number,
        'registration', b.registration, 'ntn_cnic', b.ntn_cnic, 'province', b.province) ORDER BY c.name), '[]')
      FROM accounting.customers c LEFT JOIN einvoice.fbr_buyers b ON b.customer_id = c.id
      WHERE c.tenant_id = p_tenant AND coalesce(c.is_active, true)),
    'items', (SELECT coalesce(jsonb_agg(jsonb_build_object('id', i.id, 'name', i.name, 'sku', i.sku, 'unit', i.unit,
        'inventory_hs', h.code, 'hs_code', x.hs_code, 'uom', x.uom, 'sale_type', x.sale_type,
        'sro_schedule_no', x.sro_schedule_no, 'sro_item_serial_no', x.sro_item_serial_no, 'fixed_value', x.fixed_value) ORDER BY i.name), '[]')
      FROM inventory.items i LEFT JOIN einvoice.fbr_items x ON x.item_id = i.id LEFT JOIN inventory.hs_codes h ON h.id = i.hs_code_id
      WHERE i.tenant_id = p_tenant));
END;
$$;

-- Queue an invoice for FBR DI (also used to send it again after fixing a problem)
CREATE OR REPLACE FUNCTION einvoice.fbr_queue(p_tenant uuid, p_kind text, p_source uuid)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE
  s einvoice.fbr_settings;
  d einvoice.fbr_documents;
  v_number text; v_customer text; v_total numeric; v_tax numeric;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  SELECT * INTO s FROM einvoice.fbr_settings WHERE tenant_id = p_tenant;
  IF s.tenant_id IS NULL THEN RAISE EXCEPTION 'Set up FBR first: add your NTN, province and token on the FBR page'; END IF;
  IF p_kind = 'di' THEN
    SELECT invoice_number, customer_name, amount, tax_amount INTO v_number, v_customer, v_total, v_tax
    FROM accounting.invoices WHERE id = p_source AND tenant_id = p_tenant;
  ELSIF p_kind = 'pos' THEN
    SELECT number::text, customer_name, total, tax INTO v_number, v_customer, v_total, v_tax
    FROM commerce.orders WHERE id = p_source AND tenant_id = p_tenant;
  ELSE
    RAISE EXCEPTION 'Unknown FBR document kind';
  END IF;
  IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
  SELECT * INTO d FROM einvoice.fbr_documents
  WHERE tenant_id = p_tenant AND kind = p_kind AND environment = s.environment AND source_id = p_source;
  IF d.id IS NOT NULL AND d.status = 'accepted' THEN RAISE EXCEPTION 'FBR already accepted this one (FBR number %)', d.fbr_number; END IF;
  IF d.id IS NOT NULL AND d.status = 'sending' AND d.claimed_at > now() - interval '2 minutes' THEN
    RAISE EXCEPTION 'This one is being sent to FBR right now';
  END IF;
  INSERT INTO einvoice.fbr_documents (tenant_id, kind, environment, source_type, source_id, number, customer_name, total, tax, status, created_by)
  VALUES (p_tenant, p_kind, s.environment, CASE WHEN p_kind = 'di' THEN 'invoice' ELSE 'order' END, p_source, v_number, v_customer,
    v_total, v_tax, CASE WHEN coalesce(demo.is_demo_tenant(p_tenant), false) THEN 'demo' ELSE 'queued' END, auth.uid())
  ON CONFLICT (tenant_id, kind, environment, source_id) DO UPDATE SET status = EXCLUDED.status, number = EXCLUDED.number,
    customer_name = EXCLUDED.customer_name, total = EXCLUDED.total, tax = EXCLUDED.tax, next_attempt_at = now(),
    errors = '[]', updated_at = now()
  RETURNING * INTO d;
  RETURN einvoice.fbr_doc_json(d);
END;
$$;

-- The FBR number and QR text for a till sale, for the receipt
CREATE OR REPLACE FUNCTION einvoice.fbr_for_source(p_tenant uuid, p_source uuid)
RETURNS jsonb LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO ''
AS $$
  SELECT jsonb_build_object('status', d.status, 'fbr_number', d.fbr_number, 'environment', d.environment, 'kind', d.kind,
    'fee', CASE WHEN d.kind = 'pos' THEN (d.payload->>'POSFee') END)
  FROM einvoice.fbr_documents d
  WHERE d.tenant_id = p_tenant AND d.source_id = p_source
    AND d.environment = coalesce((SELECT environment FROM einvoice.fbr_settings WHERE tenant_id = p_tenant), 'sandbox')
    AND EXISTS (SELECT 1 FROM public.tenant_members m WHERE m.tenant_id = p_tenant AND m.user_id = auth.uid())
  ORDER BY d.updated_at DESC LIMIT 1
$$;

-- ---------------------------------------------------------------- server functions (need the server key)
CREATE OR REPLACE FUNCTION einvoice.fbr_srv_context(p_key text, p_tenant uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE
  s einvoice.fbr_settings;
BEGIN
  PERFORM einvoice.require_server(p_key, p_tenant);
  SELECT * INTO s FROM einvoice.fbr_settings WHERE tenant_id = p_tenant;
  IF s.tenant_id IS NULL THEN RAISE EXCEPTION 'FBR isn''t set up for this company'; END IF;
  RETURN jsonb_build_object('settings', to_jsonb(s), 'is_demo', coalesce(demo.is_demo_tenant(p_tenant), false),
    'di_token', einvoice.get_secret(einvoice.fbr_secret_name(p_tenant, s.environment, 'di')),
    'pos_token', einvoice.get_secret(einvoice.fbr_secret_name(p_tenant, s.environment, 'pos')));
END;
$$;

CREATE OR REPLACE FUNCTION einvoice.fbr_srv_put_token(p_key text, p_tenant uuid, p_env text, p_kind text, p_value text)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE
  v_name text;
  sid uuid;
BEGIN
  PERFORM einvoice.require_server(p_key, p_tenant);
  PERFORM accounting.require_manager(p_tenant);
  IF p_env NOT IN ('sandbox', 'production') OR p_kind NOT IN ('di', 'pos') THEN RAISE EXCEPTION 'Unknown token'; END IF;
  IF p_value IS NOT NULL AND (length(p_value) < 8 OR length(p_value) > 4000 OR p_value ~ '\s') THEN
    RAISE EXCEPTION 'That doesn''t look like an FBR token. Paste it exactly as FBR (IRIS) gave it, with no spaces.';
  END IF;
  v_name := einvoice.fbr_secret_name(p_tenant, p_env, p_kind);
  sid := (SELECT id FROM vault.secrets WHERE name = v_name LIMIT 1);
  IF p_value IS NULL THEN
    DELETE FROM vault.secrets WHERE name = v_name;
  ELSIF sid IS NULL THEN
    PERFORM vault.create_secret(p_value, v_name, 'FBR Pakistan token, written by einvoice.fbr_srv_put_token');
  ELSE
    PERFORM vault.update_secret(sid, p_value);
  END IF;
END;
$$;

-- Everything needed to build the FBR payload for an invoice or till sale
CREATE OR REPLACE FUNCTION einvoice.fbr_srv_source(p_key text, p_tenant uuid, p_kind text, p_source uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE
  inv accounting.invoices;
  o commerce.orders;
  v_lines jsonb;
BEGIN
  PERFORM einvoice.require_server(p_key, p_tenant);
  IF p_kind = 'di' THEN
    SELECT * INTO inv FROM accounting.invoices WHERE id = p_source AND tenant_id = p_tenant;
    IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
    SELECT coalesce(jsonb_agg(jsonb_build_object(
        'description', coalesce(nullif(btrim(l->>'description'), ''), it.name, 'Item'),
        'quantity', coalesce(nullif(l->>'quantity', '')::numeric, 1),
        'unit_price', coalesce(nullif(l->>'unit_price', '')::numeric, 0),
        'tax_rate', tr.rate, 'tax_name', tr.name,
        'item_id', it.id, 'sku', it.sku, 'unit', it.unit,
        'hs_code', coalesce(x.hs_code, h.code), 'uom', x.uom, 'sale_type', x.sale_type,
        'sro_schedule_no', x.sro_schedule_no, 'sro_item_serial_no', x.sro_item_serial_no, 'fixed_value', x.fixed_value) ORDER BY ord), '[]')
      INTO v_lines
    FROM jsonb_array_elements(CASE WHEN jsonb_typeof(inv.line_items) = 'array' THEN inv.line_items ELSE '[]' END) WITH ORDINALITY AS q(l, ord)
    LEFT JOIN accounting.tax_rates tr ON tr.tenant_id = p_tenant AND l->>'tax_rate_id' ~* '^[0-9a-f-]{36}$' AND tr.id = (l->>'tax_rate_id')::uuid
    LEFT JOIN inventory.items it ON it.tenant_id = p_tenant AND l->>'item_id' ~* '^[0-9a-f-]{36}$' AND it.id = (l->>'item_id')::uuid
    LEFT JOIN einvoice.fbr_items x ON x.item_id = it.id
    LEFT JOIN inventory.hs_codes h ON h.id = it.hs_code_id;
    RETURN jsonb_build_object('kind', 'di', 'id', inv.id, 'number', inv.invoice_number, 'status', inv.status,
      'date', coalesce(inv.invoice_date, inv.created_at::date), 'currency', inv.currency,
      'subtotal', coalesce(inv.subtotal, inv.amount - coalesce(inv.tax_amount, 0)), 'tax', coalesce(inv.tax_amount, 0), 'total', inv.amount,
      'description', inv.description, 'lines', v_lines,
      'buyer', (SELECT jsonb_build_object('name', coalesce(c.name, inv.customer_name), 'address', c.address, 'tax_number', c.tax_number,
          'registration', b.registration, 'ntn_cnic', b.ntn_cnic, 'province', b.province)
        FROM (SELECT 1) one LEFT JOIN accounting.customers c ON c.id = inv.customer_id AND c.tenant_id = p_tenant
        LEFT JOIN einvoice.fbr_buyers b ON b.customer_id = c.id));
  ELSIF p_kind = 'pos' THEN
    SELECT * INTO o FROM commerce.orders WHERE id = p_source AND tenant_id = p_tenant;
    IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
    RETURN jsonb_build_object('kind', 'pos', 'id', o.id, 'number', o.number, 'channel', o.channel, 'status', o.status,
      'created_at', o.created_at, 'paid_at', o.paid_at, 'currency', o.currency, 'subtotal', o.subtotal, 'discount', o.discount,
      'tax', o.tax, 'total', o.total, 'points_value', o.points_value, 'payment_method', o.payment_method,
      'customer_name', o.customer_name, 'phone', o.phone,
      'buyer', (SELECT jsonb_build_object('tax_number', c.tax_number, 'ntn_cnic', b.ntn_cnic, 'registration', b.registration)
        FROM accounting.customers c LEFT JOIN einvoice.fbr_buyers b ON b.customer_id = c.id
        WHERE c.id = o.customer_id AND c.tenant_id = p_tenant),
      'payments', (SELECT coalesce(jsonb_agg(DISTINCT p.method), '[]') FROM commerce.order_payments p WHERE p.order_id = o.id),
      'lines', (SELECT coalesce(jsonb_agg(jsonb_build_object('name', l.name, 'sku', l.sku, 'item_id', l.item_id,
          'quantity', l.quantity, 'unit_price', l.unit_price, 'discount', l.discount, 'tax_rate', l.tax_rate,
          'net', l.net, 'tax', l.tax, 'total', l.total, 'hs_code', coalesce(x.hs_code, h.code)) ORDER BY l.position), '[]')
        FROM commerce.order_lines l LEFT JOIN einvoice.fbr_items x ON x.item_id = l.item_id
        LEFT JOIN inventory.items it ON it.id = l.item_id LEFT JOIN inventory.hs_codes h ON h.id = it.hs_code_id
        WHERE l.order_id = o.id));
  END IF;
  RAISE EXCEPTION 'Unknown FBR document kind';
END;
$$;

-- Claims a document for sending (queued, failed, or a stuck send). Returns null if someone else has it.
CREATE OR REPLACE FUNCTION einvoice.fbr_srv_claim(p_key text, p_tenant uuid, p_doc uuid)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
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
$$;

-- Records FBR's answer. Failed sends wait longer each time: 1, 2, 4 ... minutes, up to 6 hours.
CREATE OR REPLACE FUNCTION einvoice.fbr_srv_result(p_key text, p_tenant uuid, p_doc uuid, p_data jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE
  d einvoice.fbr_documents;
  v_status text := p_data->>'status';
BEGIN
  PERFORM einvoice.require_server(p_key, p_tenant);
  IF v_status NOT IN ('queued', 'valid', 'accepted', 'rejected', 'failed') THEN RAISE EXCEPTION 'Unknown status'; END IF;
  UPDATE einvoice.fbr_documents SET
    status = v_status,
    fbr_number = coalesce(nullif(left(p_data->>'fbr_number', 100), ''), CASE WHEN v_status = 'accepted' THEN fbr_number END),
    fbr_date = coalesce(nullif(left(p_data->>'fbr_date', 40), ''), fbr_date),
    payload = coalesce(p_data->'payload', payload),
    response = coalesce(p_data->'response', response),
    errors = coalesce(p_data->'errors', '[]'),
    http_status = (p_data->>'http_status')::integer,
    submitted_at = CASE WHEN v_status = 'accepted' THEN now() ELSE submitted_at END,
    next_attempt_at = CASE WHEN v_status = 'failed'
      THEN now() + least(interval '6 hours', interval '1 minute' * power(2, least(attempts, 9))) ELSE now() END,
    claimed_at = NULL, updated_at = now()
  WHERE id = p_doc AND tenant_id = p_tenant
  RETURNING * INTO d;
  IF d.id IS NULL THEN RAISE EXCEPTION 'Not found'; END IF;
  RETURN einvoice.fbr_doc_json(d);
END;
$$;

-- Finds (or makes) the document for a source and claims it; used when a person presses Send or a till sale finishes
CREATE OR REPLACE FUNCTION einvoice.fbr_srv_open(p_key text, p_tenant uuid, p_kind text, p_source uuid)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE
  v jsonb;
BEGIN
  PERFORM einvoice.require_server(p_key, p_tenant);
  IF auth.uid() IS NULL THEN RAISE EXCEPTION 'Please sign in again' USING ERRCODE = '42501'; END IF;
  v := einvoice.fbr_queue(p_tenant, p_kind, p_source);
  IF v->>'status' = 'demo' THEN RETURN v; END IF;
  RETURN einvoice.fbr_srv_claim(p_key, p_tenant, (v->>'id')::uuid);
END;
$$;

CREATE OR REPLACE FUNCTION einvoice.fbr_srv_due(p_key text, p_limit integer DEFAULT 25)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $$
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
$$;

-- ---------------------------------------------------------------- automatic queueing
-- Every completed till sale of a company with FBR POS switched on is queued, including sales rung up
-- offline (they reach the server later through register_sale_once and land here the same way).
CREATE OR REPLACE FUNCTION einvoice.fbr_order_queued()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE
  s einvoice.fbr_settings;
BEGIN
  IF NEW.channel IS DISTINCT FROM 'pos' OR NEW.paid_at IS NULL OR NEW.status IN ('cancelled', 'pending') THEN RETURN NEW; END IF;
  SELECT * INTO s FROM einvoice.fbr_settings WHERE tenant_id = NEW.tenant_id AND pos_enabled;
  IF s.tenant_id IS NULL THEN RETURN NEW; END IF;
  INSERT INTO einvoice.fbr_documents (tenant_id, kind, environment, source_type, source_id, number, customer_name, total, tax, status, created_by)
  VALUES (NEW.tenant_id, 'pos', s.environment, 'order', NEW.id, NEW.number::text, NEW.customer_name, NEW.total, NEW.tax,
    CASE WHEN coalesce(demo.is_demo_tenant(NEW.tenant_id), false) THEN 'demo' ELSE 'queued' END, NEW.created_by)
  ON CONFLICT (tenant_id, kind, environment, source_id) DO NOTHING;
  RETURN NEW;
END;
$$;
DROP TRIGGER IF EXISTS fbr_order_queued ON commerce.orders;
CREATE TRIGGER fbr_order_queued AFTER INSERT OR UPDATE OF paid_at ON commerce.orders
  FOR EACH ROW EXECUTE FUNCTION einvoice.fbr_order_queued();

-- Invoices: queued when they are issued, if the company chose to post every invoice automatically
CREATE OR REPLACE FUNCTION einvoice.fbr_invoice_queued()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE
  s einvoice.fbr_settings;
BEGIN
  IF coalesce(NEW.status, '') IN ('draft', 'void', 'cancelled') THEN RETURN NEW; END IF;
  IF TG_OP = 'UPDATE' AND coalesce(OLD.status, '') NOT IN ('draft') THEN RETURN NEW; END IF;
  SELECT * INTO s FROM einvoice.fbr_settings WHERE tenant_id = NEW.tenant_id AND di_enabled AND di_auto;
  IF s.tenant_id IS NULL THEN RETURN NEW; END IF;
  INSERT INTO einvoice.fbr_documents (tenant_id, kind, environment, source_type, source_id, number, customer_name, total, tax, status)
  VALUES (NEW.tenant_id, 'di', s.environment, 'invoice', NEW.id, NEW.invoice_number, NEW.customer_name, NEW.amount, NEW.tax_amount,
    CASE WHEN coalesce(demo.is_demo_tenant(NEW.tenant_id), false) THEN 'demo' ELSE 'queued' END)
  ON CONFLICT (tenant_id, kind, environment, source_id) DO NOTHING;
  RETURN NEW;
END;
$$;
DROP TRIGGER IF EXISTS fbr_invoice_queued ON accounting.invoices;
CREATE TRIGGER fbr_invoice_queued AFTER INSERT OR UPDATE OF status ON accounting.invoices
  FOR EACH ROW EXECUTE FUNCTION einvoice.fbr_invoice_queued();

-- Wakes /api/fbr/queue when something is waiting (pg_cron every minute)
CREATE OR REPLACE FUNCTION einvoice.fbr_kick()
RETURNS boolean LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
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
$$;

DO $$ BEGIN
  PERFORM cron.unschedule('fbr-queue') WHERE EXISTS (SELECT 1 FROM cron.job WHERE jobname = 'fbr-queue');
  PERFORM cron.schedule('fbr-queue', '* * * * *', 'SELECT einvoice.fbr_kick()');
END $$;

-- ---------------------------------------------------------------- receipts show the FBR number
-- commerce.get_order (live definition from 2026-11-22) plus the 'fbr' key
CREATE OR REPLACE FUNCTION commerce.get_order(p_tenant uuid, p_order uuid)
 RETURNS json
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  o commerce.orders;
  inv accounting.invoices;
BEGIN
  PERFORM commerce.require_reader(p_tenant);
  PERFORM commerce.sync_paid(p_tenant);
  SELECT * INTO o FROM commerce.orders WHERE id = p_order AND tenant_id = p_tenant;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Not found';
  END IF;
  SELECT * INTO inv FROM accounting.invoices WHERE id = o.invoice_id AND tenant_id = p_tenant;

  RETURN json_build_object(
    'order', to_json(o),
    'shop_name', (commerce.settings_or_default(p_tenant)).shop_name,
    'invoice', CASE WHEN inv.id IS NOT NULL THEN json_build_object('id', inv.id, 'number', inv.invoice_number, 'status', inv.status,
      'amount', inv.amount, 'amount_paid', inv.amount_paid, 'amount_credited', inv.amount_credited,
      'balance', inv.amount - inv.amount_paid - inv.amount_credited) END,
    'pay_token', (SELECT token FROM accounting.payment_links WHERE invoice_id = o.invoice_id AND o.payment_method = 'card_online' AND o.paid_at IS NULL),
    'shift_number', (SELECT number FROM commerce.shifts WHERE id = o.shift_id),
    'created_by', (SELECT coalesce(u.raw_user_meta_data->>'full_name', u.email) FROM auth.users u WHERE u.id = o.created_by),
    'lines', coalesce((SELECT json_agg(json_build_object('id', l.id, 'item_id', l.item_id, 'name', l.name, 'sku', l.sku,
        'quantity', l.quantity, 'unit_price', l.unit_price, 'discount', l.discount, 'tax_rate', l.tax_rate, 'net', l.net,
        'tax', l.tax, 'total', l.total, 'returned', l.returned, 'refunded', l.refunded) ORDER BY l.position)
      FROM commerce.order_lines l WHERE l.order_id = o.id), '[]'::json),
    'payments', coalesce((SELECT json_agg(json_build_object('id', p.id, 'method', p.method, 'amount', p.amount, 'tendered', p.tendered,
        'change', p.change, 'reference', p.reference, 'created_at', p.created_at) ORDER BY p.created_at)
      FROM commerce.order_payments p WHERE p.order_id = o.id), '[]'::json),
    'refunds', coalesce((SELECT json_agg(json_build_object('id', r.id, 'method', r.method, 'amount', r.amount, 'restocked', r.restocked,
        'reason', r.reason, 'lines', r.lines, 'shipping', r.shipping, 'created_at', r.created_at) ORDER BY r.created_at)
      FROM commerce.refunds r WHERE r.order_id = o.id), '[]'::json),
    'points_balance', (SELECT points FROM commerce.loyalty WHERE tenant_id = p_tenant AND customer_id = o.customer_id),
    'fbr', einvoice.fbr_for_source(p_tenant, o.id)
  );
END;
$function$;

-- ---------------------------------------------------------------- grants
REVOKE ALL ON FUNCTION einvoice.fbr_secret_name(uuid, text, text), einvoice.fbr_role(uuid), einvoice.fbr_doc_json(einvoice.fbr_documents),
  einvoice.fbr_overview(uuid), einvoice.fbr_list(uuid, text, text), einvoice.fbr_save_settings(uuid, jsonb),
  einvoice.fbr_save_buyer(uuid, uuid, jsonb), einvoice.fbr_save_item(uuid, uuid, jsonb), einvoice.fbr_masters(uuid),
  einvoice.fbr_queue(uuid, text, uuid), einvoice.fbr_for_source(uuid, uuid),
  einvoice.fbr_srv_context(text, uuid), einvoice.fbr_srv_put_token(text, uuid, text, text, text),
  einvoice.fbr_srv_source(text, uuid, text, uuid), einvoice.fbr_srv_claim(text, uuid, uuid),
  einvoice.fbr_srv_result(text, uuid, uuid, jsonb), einvoice.fbr_srv_open(text, uuid, text, uuid),
  einvoice.fbr_srv_due(text, integer), einvoice.fbr_order_queued(), einvoice.fbr_invoice_queued(), einvoice.fbr_kick()
  FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION einvoice.fbr_overview(uuid), einvoice.fbr_list(uuid, text, text), einvoice.fbr_save_settings(uuid, jsonb),
  einvoice.fbr_save_buyer(uuid, uuid, jsonb), einvoice.fbr_save_item(uuid, uuid, jsonb), einvoice.fbr_masters(uuid),
  einvoice.fbr_queue(uuid, text, uuid), einvoice.fbr_for_source(uuid, uuid),
  einvoice.fbr_srv_put_token(text, uuid, text, text, text), einvoice.fbr_srv_open(text, uuid, text, uuid)
  TO authenticated;
-- The retry queue runs with no one signed in (anon key + server key), like the ZATCA queue
GRANT EXECUTE ON FUNCTION einvoice.fbr_srv_context(text, uuid), einvoice.fbr_srv_source(text, uuid, text, uuid),
  einvoice.fbr_srv_claim(text, uuid, uuid), einvoice.fbr_srv_result(text, uuid, uuid, jsonb), einvoice.fbr_srv_due(text, integer)
  TO anon, authenticated;
