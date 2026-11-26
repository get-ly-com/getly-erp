-- 1065: Mexico CFDI 4.0 electronic invoices, stamped (timbrado) by an authorised certification provider (PAC).
--   Every invoice (Ingreso), credit note (Egreso) and payment receipt (Pagos 2.0, for invoices paid later:
--   método de pago PPD) is built and sealed by the Get-ly server with the company's CSD (Certificado de
--   Sello Digital), then sent to the company's PAC, which validates it, adds the Timbre Fiscal Digital
--   (UUID, SAT seal) and reports it to SAT. Cancellation goes through the PAC with a SAT reason code.
--   Code: frontend/lib/cfdi/* (builder, seal, PAC adapters), frontend/pages/api/cfdi/*.
-- Tables:
--   einvoice.cfdi_settings   one row per company: RFC, name, tax regime, postal code, PAC, environment,
--                            public details of the uploaded CSD (number, RFC, validity); never the key
--   einvoice.cfdi_parties    a customer's SAT details: RFC, name, tax postal code, regime, CFDI use
--   einvoice.cfdi_items      SAT product and unit codes, tax object and IEPS rate for a stock item
--   einvoice.cfdi_documents  one row per invoice, credit note or payment per environment: UUID, stamped XML,
--                            cancellation state
-- Secrets: CSD certificate, CSD key and its password, PAC user and password (and a PAC token) live in Vault
-- as cfdi_<tenant>_<env>_<kind>, returned only by einvoice.cfdi_srv_* functions that need the server key
-- (einvoice.require_server). Never sent to the browser.

UPDATE einvoice.schemes SET status = 'live', adapter = 'cfdi_pac', name = 'CFDI 4.0',
  note = 'Every invoice, credit note and payment receipt is sealed with the company CSD and stamped by an authorised certification provider (PAC). Get-ly connects to Finkok or SW Sapien.'
WHERE code = 'cfdi';

-- ---------------------------------------------------------------- tables
CREATE TABLE IF NOT EXISTS einvoice.cfdi_settings (
  tenant_id uuid PRIMARY KEY REFERENCES public.tenants(id) ON DELETE CASCADE,
  environment text NOT NULL DEFAULT 'sandbox' CHECK (environment IN ('sandbox', 'production')),
  pac text NOT NULL DEFAULT 'finkok' CHECK (pac IN ('finkok', 'sw')),
  enabled boolean NOT NULL DEFAULT false,
  auto boolean NOT NULL DEFAULT false,                 -- stamp each invoice as soon as it is issued
  auto_payments boolean NOT NULL DEFAULT true,         -- payment receipt for each payment on a PPD invoice
  rfc text CHECK (rfc IS NULL OR rfc ~ '^[A-ZÑ&]{3,4}[0-9]{6}[A-Z0-9]{3}$'),
  legal_name text CHECK (length(legal_name) <= 254),
  regime text CHECK (regime IS NULL OR regime ~ '^[0-9]{3}$'),
  postal_code text CHECK (postal_code IS NULL OR postal_code ~ '^[0-9]{5}$'),
  timezone text NOT NULL DEFAULT 'America/Mexico_City' CHECK (timezone IN ('America/Mexico_City', 'America/Cancun', 'America/Merida', 'America/Monterrey',
    'America/Matamoros', 'America/Chihuahua', 'America/Ciudad_Juarez', 'America/Ojinaga', 'America/Hermosillo', 'America/Mazatlan', 'America/Bahia_Banderas', 'America/Tijuana')),
  serie text CHECK (serie IS NULL OR serie ~ '^[A-Za-z0-9]{1,20}$'),
  default_product_code text CHECK (default_product_code IS NULL OR default_product_code ~ '^[0-9]{8}$'),
  default_unit text CHECK (default_unit IS NULL OR default_unit ~ '^[A-Z0-9]{2,3}$'),
  default_forma_pago text CHECK (default_forma_pago IS NULL OR default_forma_pago ~ '^[0-9]{2}$'),
  default_metodo_pago text NOT NULL DEFAULT 'PUE' CHECK (default_metodo_pago IN ('PUE', 'PPD')),
  cert_sandbox jsonb,       -- {number, rfc, name, valid_from, valid_to} of the uploaded CSD (public)
  cert_production jsonb,
  last_check jsonb,
  updated_by uuid REFERENCES auth.users(id) ON DELETE SET NULL,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS einvoice.cfdi_parties (
  customer_id uuid PRIMARY KEY REFERENCES accounting.customers(id) ON DELETE CASCADE,
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  rfc text CHECK (rfc IS NULL OR rfc ~ '^[A-ZÑ&]{3,4}[0-9]{6}[A-Z0-9]{3}$'),
  name text CHECK (length(name) <= 254),
  postal_code text CHECK (postal_code IS NULL OR postal_code ~ '^[0-9]{5}$'),
  regime text CHECK (regime IS NULL OR regime ~ '^[0-9]{3}$'),
  uso_cfdi text CHECK (uso_cfdi IS NULL OR uso_cfdi ~ '^[A-Z]{1,2}[0-9]{2}$'),
  metodo_pago text CHECK (metodo_pago IS NULL OR metodo_pago IN ('PUE', 'PPD')),
  forma_pago text CHECK (forma_pago IS NULL OR forma_pago ~ '^[0-9]{2}$'),
  country text CHECK (country IS NULL OR country ~ '^[A-Z]{3}$'),         -- c_Pais, foreign customers only
  tax_id text CHECK (length(tax_id) <= 40),                               -- NumRegIdTrib, foreign customers only
  updated_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS cfdi_parties_tenant ON einvoice.cfdi_parties (tenant_id);

CREATE TABLE IF NOT EXISTS einvoice.cfdi_items (
  item_id uuid PRIMARY KEY REFERENCES inventory.items(id) ON DELETE CASCADE,
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  product_code text CHECK (product_code IS NULL OR product_code ~ '^[0-9]{8}$'),
  unit_code text CHECK (unit_code IS NULL OR unit_code ~ '^[A-Z0-9]{2,3}$'),
  objeto_imp text CHECK (objeto_imp IS NULL OR objeto_imp ~ '^0[1-8]$'),
  ieps_rate numeric(7,4) CHECK (ieps_rate IS NULL OR (ieps_rate >= 0 AND ieps_rate <= 300)),
  updated_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS cfdi_items_tenant ON einvoice.cfdi_items (tenant_id);

CREATE TABLE IF NOT EXISTS einvoice.cfdi_documents (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  environment text NOT NULL CHECK (environment IN ('sandbox', 'production')),
  pac text,
  source_type text NOT NULL CHECK (source_type IN ('invoice', 'credit_note', 'payment')),
  source_id uuid NOT NULL,
  invoice_id uuid,                                      -- the invoice (for credit notes and payments too)
  tipo text NOT NULL CHECK (tipo IN ('I', 'E', 'P')),
  number text,
  doc_date date,
  customer_name text,
  receiver_rfc text,
  total numeric(14,2),
  currency text,
  metodo_pago text CHECK (metodo_pago IS NULL OR metodo_pago IN ('PUE', 'PPD')),
  options jsonb NOT NULL DEFAULT '{}' CHECK (jsonb_typeof(options) = 'object'),
  status text NOT NULL DEFAULT 'queued'
    CHECK (status IN ('queued', 'sending', 'stamped', 'rejected', 'failed', 'cancel_pending', 'cancelled', 'demo')),
  uuid text CHECK (uuid IS NULL OR uuid ~ '^[0-9A-F]{8}-[0-9A-F]{4}-[0-9A-F]{4}-[0-9A-F]{4}-[0-9A-F]{12}$'),
  fecha text,                                           -- Fecha attribute (local time of issue)
  sello_cfd_tail text,                                  -- last 8 characters of the seal, for the QR
  stamped_at timestamptz,                               -- FechaTimbrado
  sat_cert_number text,
  pac_rfc text,
  cadena_tfd text CHECK (length(cadena_tfd) <= 2000),
  xml text CHECK (length(xml) <= 2000000),              -- the stamped XML (or the sealed XML when stamping failed)
  errors jsonb NOT NULL DEFAULT '[]',
  response jsonb,
  http_status integer,
  attempts integer NOT NULL DEFAULT 0,
  next_attempt_at timestamptz NOT NULL DEFAULT now(),
  claimed_at timestamptz,
  cancel_reason text CHECK (cancel_reason IS NULL OR cancel_reason IN ('01', '02', '03', '04')),
  cancel_replacement text CHECK (cancel_replacement IS NULL OR cancel_replacement ~ '^[0-9A-F]{8}-[0-9A-F]{4}-[0-9A-F]{4}-[0-9A-F]{4}-[0-9A-F]{12}$'),
  cancel_requested_at timestamptz,
  cancelled_at timestamptz,
  cancel_response jsonb,
  sat_status jsonb,
  created_by uuid REFERENCES auth.users(id) ON DELETE SET NULL,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (tenant_id, environment, source_type, source_id)
);
CREATE INDEX IF NOT EXISTS cfdi_documents_due ON einvoice.cfdi_documents (next_attempt_at) WHERE status IN ('queued', 'failed', 'sending');
CREATE INDEX IF NOT EXISTS cfdi_documents_tenant ON einvoice.cfdi_documents (tenant_id, created_at DESC);
CREATE INDEX IF NOT EXISTS cfdi_documents_invoice ON einvoice.cfdi_documents (invoice_id);
CREATE INDEX IF NOT EXISTS cfdi_documents_source ON einvoice.cfdi_documents (source_id);

ALTER TABLE einvoice.cfdi_settings ENABLE ROW LEVEL SECURITY;
ALTER TABLE einvoice.cfdi_parties ENABLE ROW LEVEL SECURITY;
ALTER TABLE einvoice.cfdi_items ENABLE ROW LEVEL SECURITY;
ALTER TABLE einvoice.cfdi_documents ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON einvoice.cfdi_settings, einvoice.cfdi_parties, einvoice.cfdi_items, einvoice.cfdi_documents FROM PUBLIC, anon, authenticated;

-- ---------------------------------------------------------------- helpers
CREATE OR REPLACE FUNCTION einvoice.cfdi_secret_name(p_tenant uuid, p_env text, p_kind text)
RETURNS text LANGUAGE sql IMMUTABLE SET search_path TO ''
AS $$ SELECT 'cfdi_' || p_tenant::text || '_' || p_env || '_' || p_kind $$;

CREATE OR REPLACE FUNCTION einvoice.cfdi_put_vault(p_name text, p_value text, p_note text)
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

CREATE OR REPLACE FUNCTION einvoice.cfdi_doc_json(d einvoice.cfdi_documents)
RETURNS jsonb LANGUAGE sql STABLE SET search_path TO ''
AS $$ SELECT jsonb_build_object('id', d.id, 'environment', d.environment, 'pac', d.pac, 'source_type', d.source_type, 'source_id', d.source_id,
  'invoice_id', d.invoice_id, 'tipo', d.tipo, 'number', d.number, 'doc_date', d.doc_date, 'customer_name', d.customer_name,
  'receiver_rfc', d.receiver_rfc, 'total', d.total, 'currency', d.currency, 'metodo_pago', d.metodo_pago, 'options', d.options,
  'status', d.status, 'uuid', d.uuid, 'fecha', d.fecha, 'sello_cfd_tail', d.sello_cfd_tail, 'stamped_at', d.stamped_at,
  'sat_cert_number', d.sat_cert_number, 'pac_rfc', d.pac_rfc, 'errors', d.errors, 'http_status', d.http_status, 'attempts', d.attempts,
  'next_attempt_at', d.next_attempt_at, 'has_xml', d.xml IS NOT NULL, 'cancel_reason', d.cancel_reason, 'cancel_replacement', d.cancel_replacement,
  'cancel_requested_at', d.cancel_requested_at, 'cancelled_at', d.cancelled_at, 'sat_status', d.sat_status,
  'created_at', d.created_at, 'updated_at', d.updated_at) $$;

-- ---------------------------------------------------------------- browser functions
CREATE OR REPLACE FUNCTION einvoice.cfdi_overview(p_tenant uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE
  s einvoice.cfdi_settings;
  v_env text;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  SELECT * INTO s FROM einvoice.cfdi_settings WHERE tenant_id = p_tenant;
  v_env := coalesce(s.environment, 'sandbox');
  RETURN jsonb_build_object(
    'role', (SELECT role FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = auth.uid() LIMIT 1),
    'is_demo', coalesce(demo.is_demo_tenant(p_tenant), false),
    'settings', CASE WHEN s.tenant_id IS NOT NULL THEN to_jsonb(s) - 'updated_by' END,
    'secrets', (SELECT jsonb_object_agg(e || '_' || k, einvoice.has_secret(einvoice.cfdi_secret_name(p_tenant, e, k)))
      FROM unnest(ARRAY['sandbox', 'production']) e, unnest(ARRAY['csd_cer', 'csd_key', 'csd_password', 'pac_user', 'pac_password']) k),
    'counts', (SELECT coalesce(jsonb_object_agg(st, n), '{}') FROM (
      SELECT status st, count(*) n FROM einvoice.cfdi_documents WHERE tenant_id = p_tenant AND environment = v_env GROUP BY 1) c),
    'documents', (SELECT coalesce(jsonb_agg(einvoice.cfdi_doc_json(d) ORDER BY d.created_at DESC), '[]') FROM (
      SELECT * FROM einvoice.cfdi_documents d WHERE d.tenant_id = p_tenant AND d.environment = v_env ORDER BY d.created_at DESC LIMIT 100) d),
    'invoices', (SELECT coalesce(jsonb_agg(x ORDER BY x->>'date' DESC, x->>'number' DESC), '[]') FROM (
      SELECT jsonb_build_object('source_type', 'invoice', 'id', i.id, 'number', i.invoice_number, 'customer', i.customer_name,
        'customer_id', i.customer_id, 'amount', i.amount, 'tax', i.tax_amount, 'currency', i.currency, 'paid', coalesce(i.amount_paid, 0),
        'date', coalesce(i.invoice_date, i.created_at::date), 'cfdi_status', d.status, 'uuid', d.uuid, 'metodo_pago', d.metodo_pago, 'doc_id', d.id,
        'has_party', EXISTS (SELECT 1 FROM einvoice.cfdi_parties p WHERE p.customer_id = i.customer_id AND p.rfc IS NOT NULL)) x
      FROM accounting.invoices i
      LEFT JOIN einvoice.cfdi_documents d ON d.source_type = 'invoice' AND d.source_id = i.id AND d.environment = v_env
      WHERE i.tenant_id = p_tenant AND coalesce(i.status, '') NOT IN ('draft', 'void', 'cancelled')
      ORDER BY coalesce(i.invoice_date, i.created_at::date) DESC LIMIT 60) q),
    'credit_notes', (SELECT coalesce(jsonb_agg(x ORDER BY x->>'date' DESC), '[]') FROM (
      SELECT jsonb_build_object('source_type', 'credit_note', 'id', c.id, 'number', c.credit_number, 'invoice_number', i.invoice_number,
        'customer', i.customer_name, 'amount', c.amount, 'tax', c.tax_amount, 'date', coalesce(c.credit_date, c.created_at::date),
        'cfdi_status', d.status, 'uuid', d.uuid, 'doc_id', d.id,
        'invoice_uuid', (SELECT o.uuid FROM einvoice.cfdi_documents o WHERE o.source_type = 'invoice' AND o.source_id = i.id AND o.environment = v_env AND o.status = 'stamped')) x
      FROM accounting.credit_notes c JOIN accounting.invoices i ON i.id = c.invoice_id
      LEFT JOIN einvoice.cfdi_documents d ON d.source_type = 'credit_note' AND d.source_id = c.id AND d.environment = v_env
      WHERE c.tenant_id = p_tenant AND c.voided_at IS NULL
      ORDER BY coalesce(c.credit_date, c.created_at::date) DESC LIMIT 30) q),
    'payments', (SELECT coalesce(jsonb_agg(x ORDER BY x->>'date' DESC), '[]') FROM (
      SELECT jsonb_build_object('source_type', 'payment', 'id', p.id, 'invoice_number', i.invoice_number, 'customer', i.customer_name,
        'amount', p.amount, 'date', p.payment_date, 'reference', p.reference, 'cfdi_status', d.status, 'uuid', d.uuid, 'doc_id', d.id,
        'invoice_uuid', o.uuid) x
      FROM accounting.payments p JOIN accounting.invoices i ON i.id = p.invoice_id
      JOIN einvoice.cfdi_documents o ON o.source_type = 'invoice' AND o.source_id = i.id AND o.environment = v_env AND o.status = 'stamped' AND o.metodo_pago = 'PPD'
      LEFT JOIN einvoice.cfdi_documents d ON d.source_type = 'payment' AND d.source_id = p.id AND d.environment = v_env
      WHERE p.tenant_id = p_tenant AND p.voided_at IS NULL AND NOT coalesce(p.is_write_off, false)
      ORDER BY p.payment_date DESC LIMIT 30) q));
END;
$$;

CREATE OR REPLACE FUNCTION einvoice.cfdi_save_settings(p_tenant uuid, p_data jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE
  v_rfc text := nullif(upper(regexp_replace(coalesce(p_data->>'rfc', ''), '[\s-]', '', 'g')), '');
  r einvoice.cfdi_settings;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF p_data IS NULL OR jsonb_typeof(p_data) <> 'object' THEN RAISE EXCEPTION 'Nothing to save'; END IF;
  IF v_rfc IS NOT NULL AND v_rfc !~ '^[A-ZÑ&]{3,4}[0-9]{6}[A-Z0-9]{3}$' THEN
    RAISE EXCEPTION 'An RFC is 12 characters for a company or 13 for an individual: letters, the date (YYMMDD), then 3 characters (for example EKU9003173C9)';
  END IF;
  IF nullif(btrim(p_data->>'postal_code'), '') IS NOT NULL AND btrim(p_data->>'postal_code') !~ '^[0-9]{5}$' THEN
    RAISE EXCEPTION 'A Mexican postal code is 5 digits';
  END IF;
  IF nullif(btrim(p_data->>'default_product_code'), '') IS NOT NULL AND btrim(p_data->>'default_product_code') !~ '^[0-9]{8}$' THEN
    RAISE EXCEPTION 'A SAT product code (ClaveProdServ) is 8 digits';
  END IF;
  IF nullif(btrim(p_data->>'serie'), '') IS NOT NULL AND btrim(p_data->>'serie') !~ '^[A-Za-z0-9]{1,20}$' THEN
    RAISE EXCEPTION 'The series is up to 20 letters or digits, for example F';
  END IF;
  INSERT INTO einvoice.cfdi_settings AS t (tenant_id, environment, pac, enabled, auto, auto_payments, rfc, legal_name, regime, postal_code,
    timezone, serie, default_product_code, default_unit, default_forma_pago, default_metodo_pago, updated_by)
  VALUES (p_tenant,
    CASE WHEN p_data->>'environment' = 'production' THEN 'production' ELSE 'sandbox' END,
    CASE WHEN p_data->>'pac' = 'sw' THEN 'sw' ELSE 'finkok' END,
    coalesce((p_data->>'enabled')::boolean, false), coalesce((p_data->>'auto')::boolean, false), coalesce((p_data->>'auto_payments')::boolean, true),
    v_rfc, nullif(left(upper(btrim(p_data->>'legal_name')), 254), ''), nullif(btrim(p_data->>'regime'), ''), nullif(btrim(p_data->>'postal_code'), ''),
    coalesce(nullif(p_data->>'timezone', ''), 'America/Mexico_City'), nullif(btrim(p_data->>'serie'), ''),
    nullif(btrim(p_data->>'default_product_code'), ''), nullif(upper(btrim(p_data->>'default_unit')), ''),
    nullif(btrim(p_data->>'default_forma_pago'), ''), CASE WHEN p_data->>'default_metodo_pago' = 'PPD' THEN 'PPD' ELSE 'PUE' END, auth.uid())
  ON CONFLICT (tenant_id) DO UPDATE SET environment = EXCLUDED.environment, pac = EXCLUDED.pac, enabled = EXCLUDED.enabled,
    auto = EXCLUDED.auto, auto_payments = EXCLUDED.auto_payments, rfc = EXCLUDED.rfc, legal_name = EXCLUDED.legal_name,
    regime = EXCLUDED.regime, postal_code = EXCLUDED.postal_code, timezone = EXCLUDED.timezone, serie = EXCLUDED.serie,
    default_product_code = EXCLUDED.default_product_code, default_unit = EXCLUDED.default_unit,
    default_forma_pago = EXCLUDED.default_forma_pago, default_metodo_pago = EXCLUDED.default_metodo_pago,
    updated_by = auth.uid(), updated_at = now()
  RETURNING * INTO r;
  RETURN to_jsonb(r) - 'updated_by';
END;
$$;

CREATE OR REPLACE FUNCTION einvoice.cfdi_save_party(p_tenant uuid, p_customer uuid, p_data jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE
  v_rfc text := nullif(upper(regexp_replace(coalesce(p_data->>'rfc', ''), '[\s-]', '', 'g')), '');
  r einvoice.cfdi_parties;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF NOT EXISTS (SELECT 1 FROM accounting.customers WHERE id = p_customer AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Customer not found'; END IF;
  IF v_rfc IS NOT NULL AND v_rfc !~ '^[A-ZÑ&]{3,4}[0-9]{6}[A-Z0-9]{3}$' THEN RAISE EXCEPTION 'That RFC doesn''t look right (12 characters for a company, 13 for an individual)'; END IF;
  IF nullif(btrim(p_data->>'postal_code'), '') IS NOT NULL AND btrim(p_data->>'postal_code') !~ '^[0-9]{5}$' THEN RAISE EXCEPTION 'A Mexican postal code is 5 digits'; END IF;
  IF nullif(btrim(p_data->>'country'), '') IS NOT NULL AND upper(btrim(p_data->>'country')) !~ '^[A-Z]{3}$' THEN RAISE EXCEPTION 'Use the 3-letter country code, for example USA'; END IF;
  INSERT INTO einvoice.cfdi_parties AS t (customer_id, tenant_id, rfc, name, postal_code, regime, uso_cfdi, metodo_pago, forma_pago, country, tax_id)
  VALUES (p_customer, p_tenant, v_rfc, nullif(left(upper(btrim(p_data->>'name')), 254), ''), nullif(btrim(p_data->>'postal_code'), ''),
    nullif(btrim(p_data->>'regime'), ''), nullif(upper(btrim(p_data->>'uso_cfdi')), ''),
    CASE WHEN p_data->>'metodo_pago' IN ('PUE', 'PPD') THEN p_data->>'metodo_pago' END, nullif(btrim(p_data->>'forma_pago'), ''),
    nullif(upper(btrim(p_data->>'country')), ''), nullif(left(btrim(p_data->>'tax_id'), 40), ''))
  ON CONFLICT (customer_id) DO UPDATE SET rfc = EXCLUDED.rfc, name = EXCLUDED.name, postal_code = EXCLUDED.postal_code, regime = EXCLUDED.regime,
    uso_cfdi = EXCLUDED.uso_cfdi, metodo_pago = EXCLUDED.metodo_pago, forma_pago = EXCLUDED.forma_pago, country = EXCLUDED.country,
    tax_id = EXCLUDED.tax_id, updated_at = now()
  RETURNING * INTO r;
  RETURN to_jsonb(r);
END;
$$;

CREATE OR REPLACE FUNCTION einvoice.cfdi_save_item(p_tenant uuid, p_item uuid, p_data jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE r einvoice.cfdi_items;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF NOT EXISTS (SELECT 1 FROM inventory.items WHERE id = p_item AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Item not found'; END IF;
  IF nullif(btrim(p_data->>'product_code'), '') IS NOT NULL AND btrim(p_data->>'product_code') !~ '^[0-9]{8}$' THEN RAISE EXCEPTION 'A SAT product code is 8 digits'; END IF;
  INSERT INTO einvoice.cfdi_items AS t (item_id, tenant_id, product_code, unit_code, objeto_imp, ieps_rate)
  VALUES (p_item, p_tenant, nullif(btrim(p_data->>'product_code'), ''), nullif(upper(btrim(p_data->>'unit_code')), ''),
    nullif(btrim(p_data->>'objeto_imp'), ''), nullif(p_data->>'ieps_rate', '')::numeric)
  ON CONFLICT (item_id) DO UPDATE SET product_code = EXCLUDED.product_code, unit_code = EXCLUDED.unit_code,
    objeto_imp = EXCLUDED.objeto_imp, ieps_rate = EXCLUDED.ieps_rate, updated_at = now()
  RETURNING * INTO r;
  RETURN to_jsonb(r);
END;
$$;

CREATE OR REPLACE FUNCTION einvoice.cfdi_masters(p_tenant uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $$
BEGIN
  PERFORM accounting.require_member(p_tenant);
  RETURN jsonb_build_object(
    'customers', (SELECT coalesce(jsonb_agg(jsonb_build_object('id', c.id, 'name', c.name, 'tax_number', c.tax_number, 'cfdi', to_jsonb(p) - 'tenant_id' - 'customer_id') ORDER BY c.name), '[]')
      FROM accounting.customers c LEFT JOIN einvoice.cfdi_parties p ON p.customer_id = c.id WHERE c.tenant_id = p_tenant AND coalesce(c.is_active, true)),
    'items', (SELECT coalesce(jsonb_agg(jsonb_build_object('id', it.id, 'name', it.name, 'sku', it.sku, 'unit', it.unit, 'cfdi', to_jsonb(x) - 'tenant_id' - 'item_id') ORDER BY it.name), '[]')
      FROM (SELECT * FROM inventory.items WHERE tenant_id = p_tenant ORDER BY name LIMIT 500) it LEFT JOIN einvoice.cfdi_items x ON x.item_id = it.id));
END;
$$;

-- Queues an invoice, credit note or payment for stamping (or re-queues one that failed)
CREATE OR REPLACE FUNCTION einvoice.cfdi_queue(p_tenant uuid, p_source_type text, p_source uuid, p_options jsonb DEFAULT '{}')
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE
  s einvoice.cfdi_settings;
  d einvoice.cfdi_documents;
  o einvoice.cfdi_documents;
  v_number text; v_customer text; v_customer_id uuid; v_total numeric; v_date date; v_tipo text; v_invoice uuid; v_currency text; v_metodo text;
  v_party einvoice.cfdi_parties;
  v_opts jsonb := CASE WHEN jsonb_typeof(p_options) = 'object' THEN p_options ELSE '{}' END;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  SELECT * INTO s FROM einvoice.cfdi_settings WHERE tenant_id = p_tenant;
  IF s.tenant_id IS NULL OR s.rfc IS NULL THEN RAISE EXCEPTION 'Set up CFDI first: add your RFC, name, tax regime and postal code on the CFDI (Mexico) page'; END IF;
  IF p_source_type = 'invoice' THEN
    SELECT invoice_number, customer_name, customer_id, amount, coalesce(invoice_date, created_at::date), 'I', id, currency
      INTO v_number, v_customer, v_customer_id, v_total, v_date, v_tipo, v_invoice, v_currency
    FROM accounting.invoices WHERE id = p_source AND tenant_id = p_tenant AND coalesce(status, '') NOT IN ('draft', 'void', 'cancelled');
  ELSIF p_source_type = 'credit_note' THEN
    SELECT c.credit_number, i.customer_name, i.customer_id, c.amount, coalesce(c.credit_date, c.created_at::date), 'E', i.id, i.currency
      INTO v_number, v_customer, v_customer_id, v_total, v_date, v_tipo, v_invoice, v_currency
    FROM accounting.credit_notes c JOIN accounting.invoices i ON i.id = c.invoice_id
    WHERE c.id = p_source AND c.tenant_id = p_tenant AND c.voided_at IS NULL;
  ELSIF p_source_type = 'payment' THEN
    SELECT coalesce(nullif(p.reference, ''), 'Payment ' || to_char(p.payment_date, 'YYYY-MM-DD')), i.customer_name, i.customer_id, p.amount, p.payment_date, 'P', i.id, i.currency
      INTO v_number, v_customer, v_customer_id, v_total, v_date, v_tipo, v_invoice, v_currency
    FROM accounting.payments p JOIN accounting.invoices i ON i.id = p.invoice_id
    WHERE p.id = p_source AND p.tenant_id = p_tenant AND p.voided_at IS NULL;
  ELSE
    RAISE EXCEPTION 'Choose an invoice, credit note or payment';
  END IF;
  IF v_tipo IS NULL THEN RAISE EXCEPTION 'Not found (drafts and void documents can''t be stamped)'; END IF;
  IF p_source_type IN ('credit_note', 'payment') THEN
    SELECT * INTO o FROM einvoice.cfdi_documents
    WHERE tenant_id = p_tenant AND environment = s.environment AND source_type = 'invoice' AND source_id = v_invoice AND status = 'stamped';
    IF o.id IS NULL THEN RAISE EXCEPTION 'Stamp the invoice first: this document must point to the invoice''s UUID'; END IF;
    IF p_source_type = 'payment' AND o.metodo_pago <> 'PPD' THEN
      RAISE EXCEPTION 'This invoice was stamped as paid in full (PUE), so its payments don''t need a payment receipt';
    END IF;
  END IF;
  SELECT * INTO v_party FROM einvoice.cfdi_parties WHERE customer_id = v_customer_id;
  v_metodo := CASE WHEN p_source_type = 'invoice' THEN
    CASE WHEN v_opts->>'metodo_pago' IN ('PUE', 'PPD') THEN v_opts->>'metodo_pago' ELSE coalesce(v_party.metodo_pago, s.default_metodo_pago) END END;
  IF p_source_type = 'invoice' THEN v_opts := v_opts || jsonb_build_object('metodo_pago', v_metodo); END IF;
  SELECT * INTO d FROM einvoice.cfdi_documents
  WHERE tenant_id = p_tenant AND environment = s.environment AND source_type = p_source_type AND source_id = p_source;
  IF d.id IS NOT NULL AND d.status IN ('stamped', 'cancel_pending') THEN RAISE EXCEPTION 'This already has a stamped CFDI (UUID %)', d.uuid; END IF;
  IF d.id IS NOT NULL AND d.status = 'cancelled' AND NOT coalesce((v_opts->>'restamp')::boolean, false) THEN
    RAISE EXCEPTION 'Its CFDI was cancelled. Stamp it again only to issue a replacement.';
  END IF;
  IF d.id IS NOT NULL AND d.status = 'sending' AND d.claimed_at > now() - interval '2 minutes' THEN RAISE EXCEPTION 'This one is being stamped right now'; END IF;
  INSERT INTO einvoice.cfdi_documents (tenant_id, environment, pac, source_type, source_id, invoice_id, tipo, number, doc_date, customer_name,
    receiver_rfc, total, currency, metodo_pago, options, status, created_by)
  VALUES (p_tenant, s.environment, s.pac, p_source_type, p_source, v_invoice, v_tipo, v_number, v_date, v_customer,
    v_party.rfc, v_total, coalesce(v_currency, 'MXN'), v_metodo, v_opts - 'restamp',
    CASE WHEN coalesce(demo.is_demo_tenant(p_tenant), false) THEN 'demo' ELSE 'queued' END, auth.uid())
  ON CONFLICT (tenant_id, environment, source_type, source_id) DO UPDATE SET status = EXCLUDED.status, pac = EXCLUDED.pac,
    number = EXCLUDED.number, doc_date = EXCLUDED.doc_date, customer_name = EXCLUDED.customer_name, receiver_rfc = EXCLUDED.receiver_rfc,
    total = EXCLUDED.total, currency = EXCLUDED.currency, metodo_pago = EXCLUDED.metodo_pago,
    options = einvoice.cfdi_documents.options || EXCLUDED.options,
    uuid = NULL, xml = NULL, stamped_at = NULL, cancel_reason = NULL, cancel_replacement = NULL, cancel_requested_at = NULL, cancelled_at = NULL,
    next_attempt_at = now(), errors = '[]', attempts = 0, updated_at = now()
  RETURNING * INTO d;
  RETURN einvoice.cfdi_doc_json(d);
END;
$$;

-- UUID, SAT QR data and status for showing and printing an invoice (or its credit notes)
CREATE OR REPLACE FUNCTION einvoice.cfdi_for_invoice(p_tenant uuid, p_source uuid)
RETURNS jsonb LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO ''
AS $$
  SELECT jsonb_build_object('id', d.id, 'status', d.status, 'uuid', d.uuid, 'tipo', d.tipo, 'stamped_at', d.stamped_at, 'fecha', d.fecha,
    'sat_cert_number', d.sat_cert_number, 'pac_rfc', d.pac_rfc, 'cadena_tfd', d.cadena_tfd, 'metodo_pago', d.metodo_pago,
    'environment', d.environment, 'total', d.total, 'currency', d.currency, 'cancel_reason', d.cancel_reason,
    'emisor_rfc', s.rfc, 'emisor_name', s.legal_name, 'emisor_regime', s.regime, 'lugar', s.postal_code, 'receiver_rfc', d.receiver_rfc,
    'sello_cfd_tail', d.sello_cfd_tail, 'cert_number', (CASE WHEN d.environment = 'production' THEN s.cert_production ELSE s.cert_sandbox END)->>'number',
    'uso_cfdi', d.options->>'uso_cfdi', 'forma_pago', d.options->>'forma_pago')
  FROM einvoice.cfdi_documents d LEFT JOIN einvoice.cfdi_settings s ON s.tenant_id = d.tenant_id
  WHERE d.tenant_id = p_tenant AND d.source_id = p_source AND d.status IN ('stamped', 'cancel_pending', 'cancelled') AND d.uuid IS NOT NULL
    AND EXISTS (SELECT 1 FROM public.tenant_members m WHERE m.tenant_id = p_tenant AND m.user_id = auth.uid())
  ORDER BY d.environment = 'production' DESC, d.updated_at DESC LIMIT 1
$$;

-- The stamped XML, to download (members only)
CREATE OR REPLACE FUNCTION einvoice.cfdi_xml(p_tenant uuid, p_doc uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE d einvoice.cfdi_documents;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  SELECT * INTO d FROM einvoice.cfdi_documents WHERE id = p_doc AND tenant_id = p_tenant;
  IF d.id IS NULL OR d.xml IS NULL THEN RAISE EXCEPTION 'No XML for this document yet'; END IF;
  RETURN jsonb_build_object('uuid', d.uuid, 'number', d.number, 'status', d.status, 'xml', d.xml);
END;
$$;

-- ---------------------------------------------------------------- server functions (need the server key)
CREATE OR REPLACE FUNCTION einvoice.cfdi_srv_context(p_key text, p_tenant uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE s einvoice.cfdi_settings;
BEGIN
  PERFORM einvoice.require_server(p_key, p_tenant);
  SELECT * INTO s FROM einvoice.cfdi_settings WHERE tenant_id = p_tenant;
  IF s.tenant_id IS NULL THEN RAISE EXCEPTION 'CFDI isn''t set up for this company'; END IF;
  RETURN jsonb_build_object('settings', to_jsonb(s) - 'updated_by', 'is_demo', coalesce(demo.is_demo_tenant(p_tenant), false),
    'csd_cer', einvoice.get_secret(einvoice.cfdi_secret_name(p_tenant, s.environment, 'csd_cer')),
    'csd_key', einvoice.get_secret(einvoice.cfdi_secret_name(p_tenant, s.environment, 'csd_key')),
    'csd_password', einvoice.get_secret(einvoice.cfdi_secret_name(p_tenant, s.environment, 'csd_password')),
    'pac_user', einvoice.get_secret(einvoice.cfdi_secret_name(p_tenant, s.environment, 'pac_user')),
    'pac_password', einvoice.get_secret(einvoice.cfdi_secret_name(p_tenant, s.environment, 'pac_password')),
    'pac_token', (einvoice.get_secret(einvoice.cfdi_secret_name(p_tenant, s.environment, 'pac_token')))::jsonb);
END;
$$;

-- Saves (or clears, with null) a CSD file, its password or a PAC credential. Managers only.
CREATE OR REPLACE FUNCTION einvoice.cfdi_srv_put_secret(p_key text, p_tenant uuid, p_env text, p_kind text, p_value text)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
BEGIN
  PERFORM einvoice.require_server(p_key, p_tenant);
  PERFORM accounting.require_manager(p_tenant);
  IF p_env NOT IN ('sandbox', 'production') OR p_kind NOT IN ('csd_cer', 'csd_key', 'csd_password', 'pac_user', 'pac_password') THEN
    RAISE EXCEPTION 'Unknown credential';
  END IF;
  IF p_value IS NOT NULL AND (length(p_value) < 3 OR length(p_value) > CASE WHEN p_kind IN ('csd_cer', 'csd_key') THEN 20000 ELSE 500 END) THEN
    RAISE EXCEPTION 'That value is too short or too long';
  END IF;
  PERFORM einvoice.cfdi_put_vault(einvoice.cfdi_secret_name(p_tenant, p_env, p_kind), p_value, 'Mexico CFDI credential, written by einvoice.cfdi_srv_put_secret');
  IF p_kind IN ('pac_user', 'pac_password') THEN
    PERFORM einvoice.cfdi_put_vault(einvoice.cfdi_secret_name(p_tenant, p_env, 'pac_token'), NULL, NULL);
  END IF;
  IF p_kind IN ('csd_cer', 'csd_key') AND p_value IS NULL THEN
    UPDATE einvoice.cfdi_settings SET cert_sandbox = CASE WHEN p_env = 'sandbox' THEN NULL ELSE cert_sandbox END,
      cert_production = CASE WHEN p_env = 'production' THEN NULL ELSE cert_production END, updated_at = now() WHERE tenant_id = p_tenant;
  END IF;
END;
$$;

-- Public details of a checked CSD (number, RFC, name, validity), shown on the setup page
CREATE OR REPLACE FUNCTION einvoice.cfdi_srv_put_cert(p_key text, p_tenant uuid, p_env text, p_info jsonb)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
BEGIN
  PERFORM einvoice.require_server(p_key, p_tenant);
  PERFORM accounting.require_manager(p_tenant);
  IF p_env NOT IN ('sandbox', 'production') OR length(p_info::text) > 2000 THEN RAISE EXCEPTION 'Bad certificate details'; END IF;
  INSERT INTO einvoice.cfdi_settings (tenant_id, updated_by) VALUES (p_tenant, auth.uid()) ON CONFLICT (tenant_id) DO NOTHING;
  UPDATE einvoice.cfdi_settings SET cert_sandbox = CASE WHEN p_env = 'sandbox' THEN p_info ELSE cert_sandbox END,
    cert_production = CASE WHEN p_env = 'production' THEN p_info ELSE cert_production END, updated_at = now()
  WHERE tenant_id = p_tenant;
END;
$$;

CREATE OR REPLACE FUNCTION einvoice.cfdi_srv_put_token(p_key text, p_tenant uuid, p_env text, p_token jsonb)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
BEGIN
  PERFORM einvoice.require_server(p_key, p_tenant);
  IF p_env NOT IN ('sandbox', 'production') OR length(coalesce(p_token::text, '')) > 6000 THEN RAISE EXCEPTION 'Bad token'; END IF;
  PERFORM einvoice.cfdi_put_vault(einvoice.cfdi_secret_name(p_tenant, p_env, 'pac_token'), p_token::text, 'Mexico PAC session token, written by einvoice.cfdi_srv_put_token');
END;
$$;

CREATE OR REPLACE FUNCTION einvoice.cfdi_srv_check(p_key text, p_tenant uuid, p_result jsonb)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
BEGIN
  PERFORM einvoice.require_server(p_key, p_tenant);
  UPDATE einvoice.cfdi_settings SET last_check = p_result || jsonb_build_object('at', now()), updated_at = now() WHERE tenant_id = p_tenant;
END;
$$;

-- Everything needed to build the CFDI for a document
CREATE OR REPLACE FUNCTION einvoice.cfdi_srv_source(p_key text, p_tenant uuid, p_doc uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE
  d einvoice.cfdi_documents;
  s einvoice.cfdi_settings;
  inv accounting.invoices;
  cn accounting.credit_notes;
  pay accounting.payments;
  o einvoice.cfdi_documents;
  v_lines jsonb;
BEGIN
  PERFORM einvoice.require_server(p_key, p_tenant);
  SELECT * INTO d FROM einvoice.cfdi_documents WHERE id = p_doc AND tenant_id = p_tenant;
  IF d.id IS NULL THEN RAISE EXCEPTION 'Not found'; END IF;
  SELECT * INTO s FROM einvoice.cfdi_settings WHERE tenant_id = p_tenant;
  IF d.source_type = 'credit_note' THEN
    SELECT * INTO cn FROM accounting.credit_notes WHERE id = d.source_id AND tenant_id = p_tenant;
  ELSIF d.source_type = 'payment' THEN
    SELECT * INTO pay FROM accounting.payments WHERE id = d.source_id AND tenant_id = p_tenant;
  END IF;
  SELECT * INTO inv FROM accounting.invoices WHERE id = d.invoice_id AND tenant_id = p_tenant;
  IF inv.id IS NULL THEN RAISE EXCEPTION 'Not found'; END IF;
  IF d.source_type <> 'invoice' THEN
    SELECT * INTO o FROM einvoice.cfdi_documents
    WHERE tenant_id = p_tenant AND environment = d.environment AND source_type = 'invoice' AND source_id = inv.id AND status IN ('stamped', 'cancel_pending');
  END IF;
  SELECT coalesce(jsonb_agg(jsonb_build_object(
      'description', coalesce(nullif(btrim(l->>'description'), ''), it.name, 'Producto'),
      'quantity', coalesce(nullif(l->>'quantity', '')::numeric, 1),
      'unit_price', coalesce(nullif(l->>'unit_price', '')::numeric, 0),
      'discount', coalesce(nullif(l->>'discount', '')::numeric, 0),
      'tax_rate', tr.rate, 'tax_name', tr.name,
      'product_code', x.product_code, 'unit_code', x.unit_code, 'objeto_imp', x.objeto_imp, 'ieps_rate', x.ieps_rate,
      'item_code', it.sku) ORDER BY ord), '[]')
    INTO v_lines
  FROM jsonb_array_elements(CASE WHEN jsonb_typeof(inv.line_items) = 'array' THEN inv.line_items ELSE '[]' END) WITH ORDINALITY AS q(l, ord)
  LEFT JOIN accounting.tax_rates tr ON tr.tenant_id = p_tenant AND l->>'tax_rate_id' ~* '^[0-9a-f-]{36}$' AND tr.id = (l->>'tax_rate_id')::uuid
  LEFT JOIN inventory.items it ON it.tenant_id = p_tenant AND l->>'item_id' ~* '^[0-9a-f-]{36}$' AND it.id = (l->>'item_id')::uuid
  LEFT JOIN einvoice.cfdi_items x ON x.item_id = it.id;
  RETURN jsonb_build_object(
    'doc', jsonb_build_object('source_type', d.source_type, 'options', d.options),
    'settings', jsonb_build_object('rfc', s.rfc, 'legal_name', s.legal_name, 'regime', s.regime, 'postal_code', s.postal_code, 'serie', s.serie,
      'default_product_code', s.default_product_code, 'default_unit', s.default_unit, 'default_forma_pago', s.default_forma_pago, 'timezone', s.timezone),
    'invoice', jsonb_build_object('number', inv.invoice_number, 'date', coalesce(inv.invoice_date, inv.created_at::date),
      'currency', coalesce(inv.currency, 'MXN'), 'exchange_rate', inv.exchange_rate, 'subtotal', coalesce(inv.subtotal, inv.amount - coalesce(inv.tax_amount, 0)),
      'tax', coalesce(inv.tax_amount, 0), 'total', inv.amount, 'lines', v_lines),
    'credit_note', CASE WHEN cn.id IS NOT NULL THEN jsonb_build_object('number', cn.credit_number, 'date', coalesce(cn.credit_date, cn.created_at::date),
      'amount', cn.amount, 'tax', coalesce(cn.tax_amount, 0), 'reason', cn.reason) END,
    'payment', CASE WHEN pay.id IS NOT NULL THEN jsonb_build_object('date', pay.payment_date, 'amount', pay.amount, 'reference', pay.reference,
      'exchange_rate', pay.exchange_rate,
      -- what was settled before this payment: earlier payments plus credit notes issued before it
      'paid_before', coalesce((SELECT sum(p2.amount) FROM accounting.payments p2 WHERE p2.invoice_id = inv.id AND p2.voided_at IS NULL AND p2.id <> pay.id
          AND (p2.payment_date, p2.created_at) < (pay.payment_date, pay.created_at)), 0)
        + coalesce((SELECT sum(c2.amount) FROM accounting.credit_notes c2 WHERE c2.invoice_id = inv.id AND c2.voided_at IS NULL
          AND coalesce(c2.credit_date, c2.created_at::date) <= pay.payment_date), 0),
      'earlier_receipts', (SELECT count(*) FROM einvoice.cfdi_documents p3 WHERE p3.tenant_id = p_tenant AND p3.environment = d.environment
          AND p3.source_type = 'payment' AND p3.invoice_id = inv.id AND p3.status IN ('stamped', 'cancel_pending') AND p3.id <> d.id)) END,
    'original', CASE WHEN o.id IS NOT NULL THEN jsonb_build_object('uuid', o.uuid, 'serie', s.serie, 'folio', right(o.number, 40),
      'metodo_pago', o.metodo_pago, 'forma_pago', o.options->>'forma_pago', 'total', o.total, 'currency', o.currency, 'tipo_cambio', inv.exchange_rate) END,
    'buyer', (SELECT jsonb_build_object('rfc', p.rfc, 'name', coalesce(p.name, c.name, inv.customer_name), 'postal_code', p.postal_code,
        'regime', p.regime, 'uso_cfdi', p.uso_cfdi, 'country', p.country, 'tax_id', p.tax_id)
      FROM (SELECT 1) one LEFT JOIN accounting.customers c ON c.id = inv.customer_id AND c.tenant_id = p_tenant
      LEFT JOIN einvoice.cfdi_parties p ON p.customer_id = c.id));
END;
$$;

CREATE OR REPLACE FUNCTION einvoice.cfdi_srv_claim(p_key text, p_tenant uuid, p_doc uuid)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE d einvoice.cfdi_documents;
BEGIN
  PERFORM einvoice.require_server(p_key, p_tenant);
  UPDATE einvoice.cfdi_documents SET status = 'sending', claimed_at = now(), attempts = attempts + 1, updated_at = now()
  WHERE id = p_doc AND tenant_id = p_tenant
    AND (status IN ('queued', 'failed', 'rejected') OR (status = 'sending' AND claimed_at < now() - interval '2 minutes'))
  RETURNING * INTO d;
  IF d.id IS NULL THEN RETURN NULL; END IF;
  RETURN einvoice.cfdi_doc_json(d);
END;
$$;

-- Records the PAC's answer. Failed sends wait 1, 2, 4 ... minutes, up to 6 hours.
CREATE OR REPLACE FUNCTION einvoice.cfdi_srv_result(p_key text, p_tenant uuid, p_doc uuid, p_data jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE
  d einvoice.cfdi_documents;
  v_status text := p_data->>'status';
BEGIN
  PERFORM einvoice.require_server(p_key, p_tenant);
  IF v_status NOT IN ('queued', 'stamped', 'rejected', 'failed') THEN RAISE EXCEPTION 'Unknown status'; END IF;
  UPDATE einvoice.cfdi_documents SET
    status = v_status,
    uuid = coalesce(nullif(upper(p_data->>'uuid'), ''), uuid),
    fecha = coalesce(p_data->>'fecha', fecha),
    sello_cfd_tail = coalesce(p_data->>'sello_cfd_tail', sello_cfd_tail),
    stamped_at = coalesce((p_data->>'stamped_at')::timestamptz, stamped_at),
    sat_cert_number = coalesce(p_data->>'sat_cert_number', sat_cert_number),
    pac_rfc = coalesce(p_data->>'pac_rfc', pac_rfc),
    cadena_tfd = coalesce(left(p_data->>'cadena_tfd', 2000), cadena_tfd),
    xml = coalesce(p_data->>'xml', xml),
    response = coalesce(p_data->'response', response),
    errors = coalesce(p_data->'errors', '[]'),
    http_status = (p_data->>'http_status')::integer,
    next_attempt_at = CASE WHEN v_status = 'failed'
      THEN now() + least(interval '6 hours', interval '1 minute' * power(2, least(attempts, 9))) ELSE now() END,
    claimed_at = NULL, updated_at = now()
  WHERE id = p_doc AND tenant_id = p_tenant
  RETURNING * INTO d;
  IF d.id IS NULL THEN RAISE EXCEPTION 'Not found'; END IF;
  RETURN einvoice.cfdi_doc_json(d);
END;
$$;

-- Finds (or makes) the document for a source and claims it; used when a person presses "Stamp"
CREATE OR REPLACE FUNCTION einvoice.cfdi_srv_open(p_key text, p_tenant uuid, p_source_type text, p_source uuid, p_options jsonb DEFAULT '{}')
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE v jsonb;
BEGIN
  PERFORM einvoice.require_server(p_key, p_tenant);
  IF auth.uid() IS NULL THEN RAISE EXCEPTION 'Please sign in again' USING ERRCODE = '42501'; END IF;
  v := einvoice.cfdi_queue(p_tenant, p_source_type, p_source, p_options);
  IF v->>'status' = 'demo' THEN RETURN v; END IF;
  RETURN einvoice.cfdi_srv_claim(p_key, p_tenant, (v->>'id')::uuid);
END;
$$;

CREATE OR REPLACE FUNCTION einvoice.cfdi_srv_doc(p_key text, p_tenant uuid, p_doc uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE d einvoice.cfdi_documents;
BEGIN
  PERFORM einvoice.require_server(p_key, p_tenant);
  SELECT * INTO d FROM einvoice.cfdi_documents WHERE id = p_doc AND tenant_id = p_tenant;
  IF d.id IS NULL THEN RAISE EXCEPTION 'Not found'; END IF;
  RETURN einvoice.cfdi_doc_json(d) || jsonb_build_object('xml', d.xml);
END;
$$;

-- Records a cancellation answer: cancelled, waiting for the customer to accept, or refused
CREATE OR REPLACE FUNCTION einvoice.cfdi_srv_cancelled(p_key text, p_tenant uuid, p_doc uuid, p_data jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE
  d einvoice.cfdi_documents;
  v_state text := p_data->>'state';   -- cancelled | pending | refused | error
BEGIN
  PERFORM einvoice.require_server(p_key, p_tenant);
  IF auth.uid() IS NOT NULL THEN PERFORM accounting.require_manager(p_tenant); END IF;
  UPDATE einvoice.cfdi_documents SET
    status = CASE v_state WHEN 'cancelled' THEN 'cancelled' WHEN 'pending' THEN 'cancel_pending' WHEN 'refused' THEN 'stamped' ELSE status END,
    cancel_reason = coalesce(p_data->>'reason', cancel_reason),
    cancel_replacement = coalesce(upper(nullif(p_data->>'replacement', '')), cancel_replacement),
    cancel_requested_at = coalesce(cancel_requested_at, CASE WHEN v_state IN ('cancelled', 'pending') THEN now() END),
    cancelled_at = CASE WHEN v_state = 'cancelled' THEN coalesce((p_data->>'cancelled_at')::timestamptz, now()) ELSE cancelled_at END,
    cancel_response = coalesce(p_data->'response', cancel_response),
    errors = coalesce(p_data->'errors', '[]'),
    updated_at = now()
  WHERE id = p_doc AND tenant_id = p_tenant AND status IN ('stamped', 'cancel_pending')
  RETURNING * INTO d;
  IF d.id IS NULL THEN RAISE EXCEPTION 'Only a stamped CFDI can be cancelled'; END IF;
  RETURN einvoice.cfdi_doc_json(d);
END;
$$;

CREATE OR REPLACE FUNCTION einvoice.cfdi_srv_status(p_key text, p_tenant uuid, p_doc uuid, p_status jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE d einvoice.cfdi_documents;
BEGIN
  PERFORM einvoice.require_server(p_key, p_tenant);
  UPDATE einvoice.cfdi_documents SET sat_status = p_status || jsonb_build_object('checked_at', now()),
    status = CASE WHEN status = 'cancel_pending' AND p_status->>'estado' = 'Cancelado' THEN 'cancelled'
                  WHEN status = 'cancel_pending' AND p_status->>'estatus_cancelacion' ILIKE '%rechaz%' THEN 'stamped' ELSE status END,
    cancelled_at = CASE WHEN status = 'cancel_pending' AND p_status->>'estado' = 'Cancelado' THEN now() ELSE cancelled_at END,
    updated_at = now()
  WHERE id = p_doc AND tenant_id = p_tenant RETURNING * INTO d;
  IF d.id IS NULL THEN RAISE EXCEPTION 'Not found'; END IF;
  RETURN einvoice.cfdi_doc_json(d);
END;
$$;

CREATE OR REPLACE FUNCTION einvoice.cfdi_srv_due(p_key text, p_limit integer DEFAULT 25)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $$
BEGIN
  PERFORM einvoice.require_server(p_key, NULL);
  RETURN (SELECT coalesce(jsonb_agg(jsonb_build_object('id', d.id, 'tenant_id', d.tenant_id, 'kind', d.kind)), '[]') FROM (
    SELECT d.id, d.tenant_id, 'stamp' kind, d.next_attempt_at FROM einvoice.cfdi_documents d
    JOIN einvoice.cfdi_settings s ON s.tenant_id = d.tenant_id AND s.environment = d.environment AND s.enabled
    WHERE ((d.status IN ('queued', 'failed') AND d.next_attempt_at <= now()) OR (d.status = 'sending' AND d.claimed_at < now() - interval '2 minutes'))
      AND d.attempts < 40 AND NOT coalesce(demo.is_demo_tenant(d.tenant_id), false)
    UNION ALL
    -- cancellations waiting for the customer: ask the PAC again every 2 hours (the customer has 72 hours)
    SELECT d.id, d.tenant_id, 'cancel_status', d.updated_at FROM einvoice.cfdi_documents d
    JOIN einvoice.cfdi_settings s ON s.tenant_id = d.tenant_id AND s.environment = d.environment AND s.enabled
    WHERE d.status = 'cancel_pending' AND coalesce((d.sat_status->>'checked_at')::timestamptz, d.cancel_requested_at) < now() - interval '2 hours'
      AND d.cancel_requested_at > now() - interval '10 days'
    ORDER BY 4
    LIMIT greatest(1, least(coalesce(p_limit, 25), 100))) d);
END;
$$;

-- ---------------------------------------------------------------- automatic queueing
CREATE OR REPLACE FUNCTION einvoice.cfdi_invoice_queued()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE
  s einvoice.cfdi_settings;
  v_party einvoice.cfdi_parties;
BEGIN
  IF coalesce(NEW.status, '') IN ('draft', 'void', 'cancelled') THEN RETURN NEW; END IF;
  IF TG_OP = 'UPDATE' AND coalesce(OLD.status, '') NOT IN ('draft') THEN RETURN NEW; END IF;
  SELECT * INTO s FROM einvoice.cfdi_settings WHERE tenant_id = NEW.tenant_id AND enabled AND auto AND rfc IS NOT NULL;
  IF s.tenant_id IS NULL THEN RETURN NEW; END IF;
  SELECT * INTO v_party FROM einvoice.cfdi_parties WHERE customer_id = NEW.customer_id;
  INSERT INTO einvoice.cfdi_documents (tenant_id, environment, pac, source_type, source_id, invoice_id, tipo, number, doc_date, customer_name,
    receiver_rfc, total, currency, metodo_pago, options, status)
  VALUES (NEW.tenant_id, s.environment, s.pac, 'invoice', NEW.id, NEW.id, 'I', NEW.invoice_number, coalesce(NEW.invoice_date, NEW.created_at::date),
    NEW.customer_name, v_party.rfc, NEW.amount, coalesce(NEW.currency, 'MXN'), coalesce(v_party.metodo_pago, s.default_metodo_pago),
    jsonb_build_object('metodo_pago', coalesce(v_party.metodo_pago, s.default_metodo_pago)),
    CASE WHEN coalesce(demo.is_demo_tenant(NEW.tenant_id), false) THEN 'demo' ELSE 'queued' END)
  ON CONFLICT (tenant_id, environment, source_type, source_id) DO NOTHING;
  RETURN NEW;
END;
$$;
DROP TRIGGER IF EXISTS cfdi_invoice_queued ON accounting.invoices;
CREATE TRIGGER cfdi_invoice_queued AFTER INSERT OR UPDATE OF status ON accounting.invoices
  FOR EACH ROW EXECUTE FUNCTION einvoice.cfdi_invoice_queued();

-- A payment on an invoice stamped PPD needs a payment receipt (Pagos 2.0)
CREATE OR REPLACE FUNCTION einvoice.cfdi_payment_queued()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE
  s einvoice.cfdi_settings;
  o einvoice.cfdi_documents;
BEGIN
  IF NEW.invoice_id IS NULL OR NEW.voided_at IS NOT NULL OR coalesce(NEW.is_write_off, false) THEN RETURN NEW; END IF;
  SELECT * INTO s FROM einvoice.cfdi_settings WHERE tenant_id = NEW.tenant_id AND enabled AND auto_payments AND rfc IS NOT NULL;
  IF s.tenant_id IS NULL THEN RETURN NEW; END IF;
  SELECT * INTO o FROM einvoice.cfdi_documents
  WHERE tenant_id = NEW.tenant_id AND environment = s.environment AND source_type = 'invoice' AND source_id = NEW.invoice_id
    AND status = 'stamped' AND metodo_pago = 'PPD';
  IF o.id IS NULL THEN RETURN NEW; END IF;
  INSERT INTO einvoice.cfdi_documents (tenant_id, environment, pac, source_type, source_id, invoice_id, tipo, number, doc_date, customer_name,
    receiver_rfc, total, currency, status)
  VALUES (NEW.tenant_id, s.environment, s.pac, 'payment', NEW.id, NEW.invoice_id, 'P', coalesce(nullif(NEW.reference, ''), 'Payment ' || to_char(NEW.payment_date, 'YYYY-MM-DD')),
    NEW.payment_date, o.customer_name, o.receiver_rfc, NEW.amount, o.currency,
    CASE WHEN coalesce(demo.is_demo_tenant(NEW.tenant_id), false) THEN 'demo' ELSE 'queued' END)
  ON CONFLICT (tenant_id, environment, source_type, source_id) DO NOTHING;
  RETURN NEW;
END;
$$;
DROP TRIGGER IF EXISTS cfdi_payment_queued ON accounting.payments;
CREATE TRIGGER cfdi_payment_queued AFTER INSERT ON accounting.payments
  FOR EACH ROW EXECUTE FUNCTION einvoice.cfdi_payment_queued();

CREATE OR REPLACE FUNCTION einvoice.cfdi_kick()
RETURNS boolean LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE k text := einvoice.get_secret('einvoice_server_key');
BEGIN
  IF k IS NULL OR NOT EXISTS (
    SELECT 1 FROM einvoice.cfdi_documents d JOIN einvoice.cfdi_settings s ON s.tenant_id = d.tenant_id AND s.environment = d.environment AND s.enabled
    WHERE (((d.status IN ('queued', 'failed') AND d.next_attempt_at <= now()) OR (d.status = 'sending' AND d.claimed_at < now() - interval '2 minutes'))
        AND d.attempts < 40 AND NOT coalesce(demo.is_demo_tenant(d.tenant_id), false))
       OR (d.status = 'cancel_pending' AND coalesce((d.sat_status->>'checked_at')::timestamptz, d.cancel_requested_at) < now() - interval '2 hours'
        AND d.cancel_requested_at > now() - interval '10 days')) THEN
    RETURN false;
  END IF;
  PERFORM net.http_post(
    url := accounting.app_url() || '/api/cfdi/queue',
    headers := jsonb_build_object('Content-Type', 'application/json', 'X-Einvoice-Key', k),
    body := '{}'::jsonb, timeout_milliseconds := 55000);
  RETURN true;
END;
$$;

DO $$ BEGIN
  PERFORM cron.unschedule('cfdi-queue') WHERE EXISTS (SELECT 1 FROM cron.job WHERE jobname = 'cfdi-queue');
  PERFORM cron.schedule('cfdi-queue', '* * * * *', 'SELECT einvoice.cfdi_kick()');
END $$;

-- ---------------------------------------------------------------- grants
REVOKE ALL ON FUNCTION einvoice.cfdi_secret_name(uuid, text, text), einvoice.cfdi_put_vault(text, text, text), einvoice.cfdi_doc_json(einvoice.cfdi_documents),
  einvoice.cfdi_overview(uuid), einvoice.cfdi_save_settings(uuid, jsonb), einvoice.cfdi_save_party(uuid, uuid, jsonb), einvoice.cfdi_save_item(uuid, uuid, jsonb),
  einvoice.cfdi_masters(uuid), einvoice.cfdi_queue(uuid, text, uuid, jsonb), einvoice.cfdi_for_invoice(uuid, uuid), einvoice.cfdi_xml(uuid, uuid),
  einvoice.cfdi_srv_context(text, uuid), einvoice.cfdi_srv_put_secret(text, uuid, text, text, text), einvoice.cfdi_srv_put_cert(text, uuid, text, jsonb),
  einvoice.cfdi_srv_put_token(text, uuid, text, jsonb), einvoice.cfdi_srv_check(text, uuid, jsonb), einvoice.cfdi_srv_source(text, uuid, uuid),
  einvoice.cfdi_srv_claim(text, uuid, uuid), einvoice.cfdi_srv_result(text, uuid, uuid, jsonb), einvoice.cfdi_srv_open(text, uuid, text, uuid, jsonb),
  einvoice.cfdi_srv_doc(text, uuid, uuid), einvoice.cfdi_srv_cancelled(text, uuid, uuid, jsonb), einvoice.cfdi_srv_status(text, uuid, uuid, jsonb),
  einvoice.cfdi_srv_due(text, integer), einvoice.cfdi_invoice_queued(), einvoice.cfdi_payment_queued(), einvoice.cfdi_kick()
  FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION einvoice.cfdi_overview(uuid), einvoice.cfdi_save_settings(uuid, jsonb), einvoice.cfdi_save_party(uuid, uuid, jsonb),
  einvoice.cfdi_save_item(uuid, uuid, jsonb), einvoice.cfdi_masters(uuid), einvoice.cfdi_queue(uuid, text, uuid, jsonb),
  einvoice.cfdi_for_invoice(uuid, uuid), einvoice.cfdi_xml(uuid, uuid),
  einvoice.cfdi_srv_put_secret(text, uuid, text, text, text), einvoice.cfdi_srv_put_cert(text, uuid, text, jsonb),
  einvoice.cfdi_srv_open(text, uuid, text, uuid, jsonb), einvoice.cfdi_srv_doc(text, uuid, uuid), einvoice.cfdi_srv_cancelled(text, uuid, uuid, jsonb)
  TO authenticated;
-- The queue runs with no one signed in (anon key + server key), like the ZATCA, FBR and IRP queues
GRANT EXECUTE ON FUNCTION einvoice.cfdi_srv_context(text, uuid), einvoice.cfdi_srv_put_token(text, uuid, text, jsonb),
  einvoice.cfdi_srv_check(text, uuid, jsonb), einvoice.cfdi_srv_source(text, uuid, uuid), einvoice.cfdi_srv_claim(text, uuid, uuid),
  einvoice.cfdi_srv_result(text, uuid, uuid, jsonb), einvoice.cfdi_srv_status(text, uuid, uuid, jsonb), einvoice.cfdi_srv_due(text, integer),
  einvoice.cfdi_srv_doc(text, uuid, uuid), einvoice.cfdi_srv_cancelled(text, uuid, uuid, jsonb)
  TO anon, authenticated;
