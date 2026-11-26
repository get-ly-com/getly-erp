-- 1070: Italy e-invoicing. FatturaPA XML (FPR12, B2B) sent to the Sistema di Interscambio (SDI) through an
-- accredited intermediary, with the SDI receipts (RC, MC, NS, NE, DT, AT) turned into a status.
-- The XML is built by frontend/lib/fatturapa.ts (browser and pages/api/einvoice/italy.ts) from einvoice.it_data.
--   einvoice.it_profiles   the company's Italian details: partita IVA, codice fiscale, regime fiscale, REA, address,
--                          payment, split payment / cash VAT, stamp duty, which intermediary and the file counter
--   einvoice.it_buyers     SDI details for a customer: codice destinatario, PEC, codice fiscale, province, split payment,
--                          reverse charge natura (address, VAT number and treatment stay on einvoice.buyers)
--   einvoice.it_natura     the natura code (and legal reference) for a tax rate without VAT
--   einvoice.sdi_documents what was sent through the intermediary, SDI's identifier and every receipt
-- Intermediary credentials are in Vault (migration 1072, einvoice.itfr_srv_* with the server key), never here.
-- Why new tables rather than einvoice.documents / gateway_submissions: documents is ZATCA's signed hash chain, and
-- gateway_submissions only holds invoices (no credit notes or self-invoices) and has no place for SDI receipts.

CREATE TABLE IF NOT EXISTS einvoice.it_profiles (
  tenant_id uuid PRIMARY KEY REFERENCES public.tenants(id) ON DELETE CASCADE,
  legal_name text, first_name text, last_name text,
  vat_id text CHECK (vat_id IS NULL OR vat_id ~ '^[0-9]{11}$'),
  codice_fiscale text CHECK (codice_fiscale IS NULL OR codice_fiscale ~ '^([0-9]{11}|[A-Z0-9]{16})$'),
  regime text NOT NULL DEFAULT 'RF01' CHECK (regime ~ '^RF(0[1-9]|1[0-9]|20)$' AND regime <> 'RF03'),
  street text, civic text, cap text CHECK (cap IS NULL OR cap ~ '^[0-9]{5}$'), city text,
  province text CHECK (province IS NULL OR province ~ '^[A-Z]{2}$'),
  rea_office text CHECK (rea_office IS NULL OR rea_office ~ '^[A-Z]{2}$'), rea_number text,
  share_capital numeric(16, 2) CHECK (share_capital IS NULL OR share_capital >= 0),
  sole_shareholder text CHECK (sole_shareholder IS NULL OR sole_shareholder IN ('SU', 'SM')),
  liquidation text NOT NULL DEFAULT 'LN' CHECK (liquidation IN ('LN', 'LS')),
  phone text, email text, iban text, bic text, bank_name text,
  payment_method text NOT NULL DEFAULT 'MP05' CHECK (payment_method ~ '^MP(0[1-9]|1[0-9]|2[0-3])$'),
  esigibilita text NOT NULL DEFAULT 'I' CHECK (esigibilita IN ('I', 'D')),
  default_natura text CHECK (default_natura IS NULL OR default_natura IN ('N1', 'N2.1', 'N2.2', 'N3.1', 'N3.2', 'N3.3', 'N3.4', 'N3.5', 'N3.6', 'N4', 'N5',
    'N6.1', 'N6.2', 'N6.3', 'N6.4', 'N6.5', 'N6.6', 'N6.7', 'N6.8', 'N6.9', 'N7')),
  bollo_mode text NOT NULL DEFAULT 'auto' CHECK (bollo_mode IN ('auto', 'never')),
  provider text CHECK (provider IS NULL OR provider IN ('acube', 'openapi')),
  environment text NOT NULL DEFAULT 'sandbox' CHECK (environment IN ('sandbox', 'production')),
  -- The code where the company receives its own supplier invoices (usually the intermediary's codice destinatario)
  receive_code text CHECK (receive_code IS NULL OR receive_code ~ '^[A-Z0-9]{7}$'),
  next_progressive int NOT NULL DEFAULT 1 CHECK (next_progressive > 0),
  updated_at timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS einvoice.it_buyers (
  customer_id uuid PRIMARY KEY REFERENCES accounting.customers(id) ON DELETE CASCADE,
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  recipient_code text CHECK (recipient_code IS NULL OR recipient_code ~ '^[A-Z0-9]{7}$'),
  pec text CHECK (pec IS NULL OR pec ~ '^[^@\s]+@[^@\s]+\.[^@\s]{2,}$'),
  codice_fiscale text CHECK (codice_fiscale IS NULL OR codice_fiscale ~ '^([0-9]{11}|[A-Z0-9]{16})$'),
  first_name text, last_name text,
  civic text, province text CHECK (province IS NULL OR province ~ '^[A-Z]{2}$'),
  split_payment boolean NOT NULL DEFAULT false,
  reverse_natura text CHECK (reverse_natura IS NULL OR reverse_natura ~ '^N6\.[1-9]$'),
  updated_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS idx_it_buyers_tenant ON einvoice.it_buyers (tenant_id);

CREATE TABLE IF NOT EXISTS einvoice.it_natura (
  tax_rate_id uuid PRIMARY KEY REFERENCES accounting.tax_rates(id) ON DELETE CASCADE,
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  natura text NOT NULL CHECK (natura IN ('N1', 'N2.1', 'N2.2', 'N3.1', 'N3.2', 'N3.3', 'N3.4', 'N3.5', 'N3.6', 'N4', 'N5',
    'N6.1', 'N6.2', 'N6.3', 'N6.4', 'N6.5', 'N6.6', 'N6.7', 'N6.8', 'N6.9', 'N7')),
  rif_norm text CHECK (length(rif_norm) <= 100),
  updated_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS idx_it_natura_tenant ON einvoice.it_natura (tenant_id);

CREATE TABLE IF NOT EXISTS einvoice.sdi_documents (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  kind text NOT NULL CHECK (kind IN ('invoice', 'credit_note', 'self_invoice')),
  ref_id uuid NOT NULL,
  number text,
  doc_type text NOT NULL CHECK (doc_type ~ '^TD(0[1-6]|1[6-9]|2[0-9])$'),
  provider text NOT NULL CHECK (provider IN ('acube', 'openapi')),
  environment text NOT NULL DEFAULT 'sandbox' CHECK (environment IN ('sandbox', 'production')),
  progressive text NOT NULL CHECK (progressive ~ '^[A-Za-z0-9]{1,10}$'),
  filename text,
  -- queued: ready, not sent; sent: SDI has it; delivered: RC (or NE/DT for public bodies); not_delivered: MC/AT, valid
  -- and waiting in the customer's tax portal area; rejected: NS; failed: never reached SDI
  status text NOT NULL DEFAULT 'queued' CHECK (status IN ('queued', 'sent', 'delivered', 'not_delivered', 'rejected', 'accepted', 'refused', 'failed')),
  sdi_id text CHECK (length(sdi_id) <= 50),
  provider_ref text CHECK (length(provider_ref) <= 200),
  receipts jsonb NOT NULL DEFAULT '[]' CHECK (jsonb_typeof(receipts) = 'array'),
  xml text CHECK (length(xml) <= 5000000),
  response jsonb,
  error text,
  attempts int NOT NULL DEFAULT 0,
  created_by uuid DEFAULT auth.uid() REFERENCES auth.users(id) ON DELETE SET NULL,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS idx_sdi_documents_tenant ON einvoice.sdi_documents (tenant_id, created_at DESC);
CREATE INDEX IF NOT EXISTS idx_sdi_documents_ref ON einvoice.sdi_documents (ref_id);
CREATE INDEX IF NOT EXISTS idx_sdi_documents_provider_ref ON einvoice.sdi_documents (provider, provider_ref);
CREATE INDEX IF NOT EXISTS idx_sdi_documents_created_by ON einvoice.sdi_documents (created_by);

DO $$
DECLARE t text;
BEGIN
  FOREACH t IN ARRAY ARRAY['it_profiles', 'it_buyers', 'it_natura', 'sdi_documents'] LOOP
    EXECUTE format('ALTER TABLE einvoice.%I ENABLE ROW LEVEL SECURITY', t);
    EXECUTE format('REVOKE ALL ON einvoice.%I FROM PUBLIC, anon, authenticated', t);
  END LOOP;
END $$;

-- ---------- One document (no access check; callers check) ----------
-- einvoice.eu_data plus the Italian profile, the customer's SDI details and the natura code per line
-- (carried in exemption_code / exemption_reason so lib/en16931 keeps it through the credit-note split).
CREATE OR REPLACE FUNCTION einvoice.it_doc(p_tenant uuid, p_kind text, p_ref uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO '' AS $$
DECLARE
  d jsonb; i accounting.invoices; v_lines jsonb; v_inv uuid; v_cust uuid;
BEGIN
  d := einvoice.eu_data(p_tenant, p_kind, p_ref);
  IF p_kind = 'credit_note' THEN SELECT invoice_id INTO v_inv FROM accounting.credit_notes WHERE id = p_ref AND tenant_id = p_tenant;
  ELSE v_inv := p_ref; END IF;
  SELECT * INTO i FROM accounting.invoices WHERE id = v_inv AND tenant_id = p_tenant;
  v_cust := i.customer_id;
  SELECT coalesce(jsonb_agg(jsonb_build_object(
      'description', coalesce(nullif(l->>'description', ''), 'Articolo'),
      'quantity', coalesce(nullif(l->>'quantity', '')::numeric, 1),
      'unit_price', coalesce(nullif(l->>'unit_price', '')::numeric, 0),
      'rate', CASE WHEN nullif(l->>'tax_rate_id', '') IS NULL THEN 0 ELSE t.rate END,
      'category', tc.category,
      'exemption_code', coalesce(n.natura, tc.exemption_code),
      'exemption_reason', coalesce(n.rif_norm, tc.exemption_reason)) ORDER BY o), '[]'::jsonb)
    INTO v_lines
    FROM jsonb_array_elements(CASE WHEN jsonb_typeof(i.line_items) = 'array' THEN i.line_items ELSE '[]'::jsonb END) WITH ORDINALITY AS x(l, o)
    LEFT JOIN accounting.tax_rates t ON t.tenant_id = p_tenant AND t.id::text = l->>'tax_rate_id'
    LEFT JOIN einvoice.tax_categories tc ON tc.tenant_id = p_tenant AND tc.tax_rate_id::text = l->>'tax_rate_id'
    LEFT JOIN einvoice.it_natura n ON n.tenant_id = p_tenant AND n.tax_rate_id::text = l->>'tax_rate_id';
  IF jsonb_array_length(v_lines) = 0 THEN
    v_lines := jsonb_build_array(jsonb_build_object('description', coalesce(nullif(i.description, ''), 'Fattura ' || i.invoice_number),
      'quantity', 1, 'unit_price', coalesce(i.subtotal, i.amount - coalesce(i.tax_amount, 0)),
      'rate', CASE WHEN coalesce(i.subtotal, 0) > 0 AND coalesce(i.tax_amount, 0) > 0 THEN round(i.tax_amount * 100 / i.subtotal) ELSE 0 END,
      'category', NULL, 'exemption_code', NULL, 'exemption_reason', NULL));
  END IF;
  RETURN d || jsonb_build_object(
    'id', p_ref,
    'issue_date', coalesce(d->>'issue_date', i.created_at::date::text),
    'lines', v_lines,
    'it', (SELECT to_jsonb(p) - 'tenant_id' - 'next_progressive' FROM einvoice.it_profiles p WHERE p.tenant_id = p_tenant),
    'it_buyer', (SELECT to_jsonb(b) - 'tenant_id' - 'customer_id' FROM einvoice.it_buyers b WHERE b.customer_id = v_cust AND b.tenant_id = p_tenant),
    'sdi', (SELECT jsonb_build_object('id', s.id, 'status', s.status, 'sdi_id', s.sdi_id, 'progressive', s.progressive)
      FROM einvoice.sdi_documents s WHERE s.tenant_id = p_tenant AND s.ref_id = p_ref ORDER BY s.created_at DESC LIMIT 1));
END;
$$;

CREATE OR REPLACE FUNCTION einvoice.it_data(p_tenant uuid, p_kind text, p_ref uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO '' AS $$
BEGIN
  IF NOT accounting.is_member_of(p_tenant) THEN RAISE EXCEPTION 'Not found'; END IF;
  RETURN einvoice.it_doc(p_tenant, p_kind, p_ref);
END;
$$;

-- The last 90 days of sent invoices and credit notes (at most 100), for the readiness check
CREATE OR REPLACE FUNCTION einvoice.it_batch(p_tenant uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO '' AS $$
DECLARE r record; out jsonb := '[]'::jsonb;
BEGIN
  IF NOT accounting.is_member_of(p_tenant) THEN RAISE EXCEPTION 'Not found'; END IF;
  FOR r IN SELECT * FROM (
      SELECT 'invoice' kind, i.id, coalesce(i.invoice_date, i.created_at::date) at FROM accounting.invoices i
       WHERE i.tenant_id = p_tenant AND i.status NOT IN ('draft', 'void') AND coalesce(i.invoice_date, i.created_at::date) >= current_date - 90
      UNION ALL
      SELECT 'credit_note', c.id, c.credit_date FROM accounting.credit_notes c
       WHERE c.tenant_id = p_tenant AND c.voided_at IS NULL AND c.credit_date >= current_date - 90) u
    ORDER BY at DESC LIMIT 100 LOOP
    BEGIN
      out := out || jsonb_build_array(einvoice.it_doc(p_tenant, r.kind, r.id));
    EXCEPTION WHEN others THEN
      out := out || jsonb_build_array(jsonb_build_object('kind', r.kind, 'id', r.id, 'error', SQLERRM));
    END;
  END LOOP;
  RETURN out;
END;
$$;

CREATE OR REPLACE FUNCTION einvoice.it_overview(p_tenant uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO '' AS $$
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
$$;

CREATE OR REPLACE FUNCTION einvoice.it_save_profile(p_tenant uuid, p_data jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE v text; f jsonb := '{}'::jsonb; k text;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF p_data IS NULL OR jsonb_typeof(p_data) <> 'object' THEN RAISE EXCEPTION 'Nothing to save'; END IF;
  FOREACH k IN ARRAY ARRAY['legal_name', 'first_name', 'last_name', 'vat_id', 'codice_fiscale', 'regime', 'street', 'civic', 'cap', 'city', 'province',
      'rea_office', 'rea_number', 'share_capital', 'sole_shareholder', 'liquidation', 'phone', 'email', 'iban', 'bic', 'bank_name', 'payment_method',
      'esigibilita', 'default_natura', 'bollo_mode', 'provider', 'environment', 'receive_code'] LOOP
    v := nullif(left(btrim(coalesce(p_data->>k, '')), 200), '');
    IF k IN ('vat_id', 'codice_fiscale', 'cap', 'iban', 'receive_code', 'bic') THEN v := nullif(upper(regexp_replace(coalesce(v, ''), '\s', '', 'g')), ''); END IF;
    IF k = 'vat_id' THEN v := regexp_replace(v, '^IT', ''); END IF;
    IF k IN ('province', 'rea_office', 'regime', 'sole_shareholder', 'liquidation', 'payment_method', 'esigibilita') THEN v := upper(v); END IF;
    f := f || jsonb_build_object(k, v);
  END LOOP;
  IF f->>'vat_id' IS NOT NULL AND f->>'vat_id' !~ '^[0-9]{11}$' THEN RAISE EXCEPTION 'A partita IVA has 11 digits'; END IF;
  IF f->>'codice_fiscale' IS NOT NULL AND f->>'codice_fiscale' !~ '^([0-9]{11}|[A-Z0-9]{16})$' THEN RAISE EXCEPTION 'A codice fiscale has 16 characters (or 11 digits for a company)'; END IF;
  IF f->>'cap' IS NOT NULL AND f->>'cap' !~ '^[0-9]{5}$' THEN RAISE EXCEPTION 'A CAP has 5 digits'; END IF;
  IF f->>'province' IS NOT NULL AND f->>'province' !~ '^[A-Z]{2}$' THEN RAISE EXCEPTION 'Use the two-letter province, like MI'; END IF;
  IF f->>'rea_office' IS NOT NULL AND f->>'rea_office' !~ '^[A-Z]{2}$' THEN RAISE EXCEPTION 'The REA office is the two-letter province of the chamber of commerce, like MI'; END IF;
  IF f->>'regime' IS NOT NULL AND (f->>'regime' !~ '^RF(0[1-9]|1[0-9]|20)$' OR f->>'regime' = 'RF03') THEN RAISE EXCEPTION 'Choose the regime fiscale'; END IF;
  IF f->>'share_capital' IS NOT NULL AND f->>'share_capital' !~ '^[0-9]+(\.[0-9]{1,2})?$' THEN RAISE EXCEPTION 'Share capital is an amount, like 10000.00'; END IF;
  IF f->>'receive_code' IS NOT NULL AND f->>'receive_code' !~ '^[A-Z0-9]{7}$' THEN RAISE EXCEPTION 'A recipient code has 7 letters or digits'; END IF;
  IF f->>'provider' IS NOT NULL AND f->>'provider' NOT IN ('acube', 'openapi') THEN RAISE EXCEPTION 'Unknown intermediary'; END IF;
  IF f->>'environment' IS NOT NULL AND f->>'environment' NOT IN ('sandbox', 'production') THEN RAISE EXCEPTION 'Choose sandbox or production'; END IF;

  INSERT INTO einvoice.it_profiles AS u (tenant_id, legal_name, first_name, last_name, vat_id, codice_fiscale, regime, street, civic, cap, city, province,
    rea_office, rea_number, share_capital, sole_shareholder, liquidation, phone, email, iban, bic, bank_name, payment_method, esigibilita, default_natura,
    bollo_mode, provider, environment, receive_code)
  VALUES (p_tenant, f->>'legal_name', f->>'first_name', f->>'last_name', f->>'vat_id', f->>'codice_fiscale', coalesce(f->>'regime', 'RF01'), f->>'street',
    f->>'civic', f->>'cap', f->>'city', f->>'province', f->>'rea_office', f->>'rea_number', (f->>'share_capital')::numeric, f->>'sole_shareholder',
    coalesce(f->>'liquidation', 'LN'), f->>'phone', f->>'email', f->>'iban', f->>'bic', f->>'bank_name', coalesce(f->>'payment_method', 'MP05'),
    coalesce(f->>'esigibilita', 'I'), f->>'default_natura', coalesce(f->>'bollo_mode', 'auto'), f->>'provider', coalesce(f->>'environment', 'sandbox'), f->>'receive_code')
  ON CONFLICT (tenant_id) DO UPDATE SET legal_name = EXCLUDED.legal_name, first_name = EXCLUDED.first_name, last_name = EXCLUDED.last_name,
    vat_id = EXCLUDED.vat_id, codice_fiscale = EXCLUDED.codice_fiscale, regime = EXCLUDED.regime, street = EXCLUDED.street, civic = EXCLUDED.civic,
    cap = EXCLUDED.cap, city = EXCLUDED.city, province = EXCLUDED.province, rea_office = EXCLUDED.rea_office, rea_number = EXCLUDED.rea_number,
    share_capital = EXCLUDED.share_capital, sole_shareholder = EXCLUDED.sole_shareholder, liquidation = EXCLUDED.liquidation, phone = EXCLUDED.phone,
    email = EXCLUDED.email, iban = EXCLUDED.iban, bic = EXCLUDED.bic, bank_name = EXCLUDED.bank_name, payment_method = EXCLUDED.payment_method,
    esigibilita = EXCLUDED.esigibilita, default_natura = EXCLUDED.default_natura, bollo_mode = EXCLUDED.bollo_mode, provider = EXCLUDED.provider,
    environment = EXCLUDED.environment, receive_code = EXCLUDED.receive_code, updated_at = now();
  RETURN (SELECT to_jsonb(u) - 'tenant_id' FROM einvoice.it_profiles u WHERE u.tenant_id = p_tenant);
END;
$$;

-- SDI details for a customer. Address, country, VAT number and treatment go to einvoice.buyers (shared with EN 16931).
CREATE OR REPLACE FUNCTION einvoice.it_save_buyer(p_tenant uuid, p_customer uuid, p_data jsonb)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE
  v_country text := upper(coalesce(nullif(btrim(p_data->>'country'), ''), 'IT'));
  v_vat text := nullif(upper(regexp_replace(coalesce(p_data->>'vat_number', ''), '[\s.-]', '', 'g')), '');
  v_rc text := nullif(upper(btrim(coalesce(p_data->>'recipient_code', ''))), '');
  v_pec text := nullif(btrim(coalesce(p_data->>'pec', '')), '');
  v_cf text := nullif(upper(regexp_replace(coalesce(p_data->>'codice_fiscale', ''), '\s', '', 'g')), '');
  v_pr text := nullif(upper(btrim(coalesce(p_data->>'province', ''))), '');
  v_rn text := nullif(btrim(coalesce(p_data->>'reverse_natura', '')), '');
  v_tr text := nullif(p_data->>'treatment', '');
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF NOT EXISTS (SELECT 1 FROM accounting.customers WHERE id = p_customer AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Not found'; END IF;
  IF v_country !~ '^[A-Z]{2}$' THEN RAISE EXCEPTION 'Use the two-letter country code, like IT'; END IF;
  IF v_country = 'IT' AND v_vat IS NOT NULL THEN v_vat := 'IT' || regexp_replace(v_vat, '^IT', ''); END IF;
  IF v_country = 'IT' AND v_vat IS NOT NULL AND v_vat !~ '^IT[0-9]{11}$' THEN RAISE EXCEPTION 'An Italian partita IVA has 11 digits'; END IF;
  IF v_rc IS NOT NULL AND v_rc !~ '^[A-Z0-9]{7}$' THEN RAISE EXCEPTION 'A recipient code (codice destinatario) has 7 letters or digits'; END IF;
  IF v_country <> 'IT' THEN v_rc := 'XXXXXXX'; END IF;
  IF v_pec IS NOT NULL AND v_pec !~ '^[^@\s]+@[^@\s]+\.[^@\s]{2,}$' THEN RAISE EXCEPTION 'That PEC address does not look right'; END IF;
  IF v_cf IS NOT NULL AND v_cf !~ '^([0-9]{11}|[A-Z0-9]{16})$' THEN RAISE EXCEPTION 'A codice fiscale has 16 characters (or 11 digits for a company)'; END IF;
  IF v_pr IS NOT NULL AND v_pr !~ '^[A-Z]{2}$' THEN RAISE EXCEPTION 'Use the two-letter province, like RM'; END IF;
  IF v_rn IS NOT NULL AND v_rn !~ '^N6\.[1-9]$' THEN RAISE EXCEPTION 'Choose the kind of reverse charge'; END IF;
  IF v_tr IS NOT NULL AND v_tr NOT IN ('domestic', 'reverse_charge', 'intra_eu', 'export') THEN RAISE EXCEPTION 'Choose how VAT applies to this customer'; END IF;

  INSERT INTO einvoice.buyers (customer_id, tenant_id, vat_number, street, city, postal_code, country, vat_treatment)
  VALUES (p_customer, p_tenant, v_vat, nullif(btrim(p_data->>'street'), ''), nullif(btrim(p_data->>'city'), ''), nullif(btrim(p_data->>'postal_code'), ''), v_country, v_tr)
  ON CONFLICT (customer_id) DO UPDATE SET vat_number = EXCLUDED.vat_number, street = EXCLUDED.street, city = EXCLUDED.city,
    postal_code = EXCLUDED.postal_code, country = EXCLUDED.country, vat_treatment = coalesce(EXCLUDED.vat_treatment, einvoice.buyers.vat_treatment), updated_at = now();
  INSERT INTO einvoice.it_buyers (customer_id, tenant_id, recipient_code, pec, codice_fiscale, first_name, last_name, civic, province, split_payment, reverse_natura)
  VALUES (p_customer, p_tenant, v_rc, v_pec, v_cf, nullif(btrim(p_data->>'first_name'), ''), nullif(btrim(p_data->>'last_name'), ''),
    nullif(btrim(p_data->>'civic'), ''), v_pr, coalesce((p_data->>'split_payment')::boolean, false), v_rn)
  ON CONFLICT (customer_id) DO UPDATE SET recipient_code = EXCLUDED.recipient_code, pec = EXCLUDED.pec, codice_fiscale = EXCLUDED.codice_fiscale,
    first_name = EXCLUDED.first_name, last_name = EXCLUDED.last_name, civic = EXCLUDED.civic, province = EXCLUDED.province,
    split_payment = EXCLUDED.split_payment, reverse_natura = EXCLUDED.reverse_natura, updated_at = now();
END;
$$;

CREATE OR REPLACE FUNCTION einvoice.it_save_natura(p_tenant uuid, p_tax_rate uuid, p_natura text, p_rif_norm text)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF NOT EXISTS (SELECT 1 FROM accounting.tax_rates WHERE id = p_tax_rate AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Not found'; END IF;
  IF nullif(p_natura, '') IS NULL THEN DELETE FROM einvoice.it_natura WHERE tax_rate_id = p_tax_rate AND tenant_id = p_tenant; RETURN; END IF;
  INSERT INTO einvoice.it_natura (tax_rate_id, tenant_id, natura, rif_norm) VALUES (p_tax_rate, p_tenant, p_natura, nullif(left(btrim(coalesce(p_rif_norm, '')), 100), ''))
  ON CONFLICT (tax_rate_id) DO UPDATE SET natura = EXCLUDED.natura, rif_norm = EXCLUDED.rif_norm, updated_at = now();
END;
$$;

-- The next file progressive (ProgressivoInvio, 5 characters 0-9 A-Z), unique per company
CREATE OR REPLACE FUNCTION einvoice.it_next_progressive(p_tenant uuid)
RETURNS text LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE n int; s text := ''; d text := '0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZ';
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  UPDATE einvoice.it_profiles SET next_progressive = next_progressive + 1 WHERE tenant_id = p_tenant RETURNING next_progressive - 1 INTO n;
  IF n IS NULL THEN RAISE EXCEPTION 'Add the company''s Italian details first'; END IF;
  WHILE n > 0 LOOP s := substr(d, (n % 36) + 1, 1) || s; n := n / 36; END LOOP;
  RETURN lpad(s, 5, '0');
END;
$$;

-- Records a send attempt or the intermediary's answer (pages/api/einvoice/italy.ts, as the signed-in manager)
CREATE OR REPLACE FUNCTION einvoice.it_document_save(p_tenant uuid, p_data jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE v_id uuid := nullif(p_data->>'id', '')::uuid; r einvoice.sdi_documents;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF p_data->>'status' NOT IN ('queued', 'sent', 'delivered', 'not_delivered', 'rejected', 'accepted', 'refused', 'failed') THEN RAISE EXCEPTION 'Unknown status'; END IF;
  IF v_id IS NULL THEN
    INSERT INTO einvoice.sdi_documents (tenant_id, kind, ref_id, number, doc_type, provider, environment, progressive, filename, status, sdi_id, provider_ref, xml, response, error, attempts)
    VALUES (p_tenant, p_data->>'kind', (p_data->>'ref_id')::uuid, left(p_data->>'number', 50), p_data->>'doc_type', p_data->>'provider',
      coalesce(p_data->>'environment', 'sandbox'), p_data->>'progressive', left(p_data->>'filename', 100), p_data->>'status', left(p_data->>'sdi_id', 50),
      left(p_data->>'provider_ref', 200), p_data->>'xml', p_data->'response', left(p_data->>'error', 2000), 1)
    RETURNING * INTO r;
  ELSE
    UPDATE einvoice.sdi_documents SET status = p_data->>'status',
      sdi_id = coalesce(left(p_data->>'sdi_id', 50), sdi_id), provider_ref = coalesce(left(p_data->>'provider_ref', 200), provider_ref),
      response = coalesce(p_data->'response', response), error = left(p_data->>'error', 2000),
      receipts = CASE WHEN jsonb_typeof(p_data->'receipts') = 'array' THEN p_data->'receipts' ELSE receipts END,
      attempts = attempts + CASE WHEN coalesce((p_data->>'attempt')::boolean, false) THEN 1 ELSE 0 END, updated_at = now()
    WHERE id = v_id AND tenant_id = p_tenant RETURNING * INTO r;
    IF r.id IS NULL THEN RAISE EXCEPTION 'Not found'; END IF;
  END IF;
  RETURN to_jsonb(r) - 'xml' - 'tenant_id';
END;
$$;

CREATE OR REPLACE FUNCTION einvoice.it_document_get(p_tenant uuid, p_id uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO '' AS $$
BEGIN
  IF NOT accounting.is_member_of(p_tenant) THEN RAISE EXCEPTION 'Not found'; END IF;
  RETURN (SELECT to_jsonb(s) - 'tenant_id' FROM einvoice.sdi_documents s WHERE s.id = p_id AND s.tenant_id = p_tenant);
END;
$$;
