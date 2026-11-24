-- 1031: UAE e-invoicing (PINT AE through an accredited service provider, ASP).
-- The XML is built in the browser and in the API route by frontend/lib/pintae.ts from einvoice.uae_data.
--   einvoice.uae_profiles      the company's UAE details (TRN, legal registration, emirate, Peppol id, phase, chosen ASP)
--   einvoice.uae_buyers        UAE extras for a customer (emirate, legal registration); TRN, Peppol id, address and
--                              treatment stay on einvoice.buyers (shared with ZATCA and EN 16931)
--   einvoice.uae_credit_reasons the official credit note reason code per credit note
--   einvoice.uae_submissions   what was sent to the ASP and what it answered
--   einvoice.uae_inbound       supplier e-invoices received through the ASP
-- Functions: uae_data, uae_batch, uae_overview, uae_save_profile, uae_save_buyer, uae_save_credit_reason,
--            uae_submission_save, uae_submissions_list, uae_inbound_add, uae_inbound_list.

CREATE TABLE IF NOT EXISTS einvoice.uae_profiles (
  tenant_id uuid PRIMARY KEY REFERENCES public.tenants(id) ON DELETE CASCADE,
  legal_name text, trading_name text,
  trn text CHECK (trn IS NULL OR trn ~ '^1[0-9]{12}03$'),
  tin text CHECK (tin IS NULL OR tin ~ '^1[0-9]{9}$'),
  vat_registered boolean NOT NULL DEFAULT true,
  peppol_id text CHECK (peppol_id IS NULL OR peppol_id ~ '^[0-9]{4}:[A-Za-z0-9._-]{1,50}$'),
  legal_id text, legal_type text CHECK (legal_type IS NULL OR legal_type IN ('TL', 'EID', 'PAS', 'CD')),
  legal_authority text, passport_country text CHECK (passport_country IS NULL OR passport_country ~ '^[A-Z]{2}$'),
  emirate text CHECK (emirate IS NULL OR emirate IN ('AUH', 'DXB', 'SHJ', 'UAQ', 'FUJ', 'AJM', 'RAK')),
  street text, city text, postal_code text,
  contact_name text, phone text, email text, iban text, account_name text, payment_terms text,
  -- Which go-live phase applies (MD 244/2025 as amended by MD 66/2026)
  phase text NOT NULL DEFAULT 'unknown' CHECK (phase IN ('large', 'other', 'government', 'voluntary', 'b2c_only', 'unknown')),
  default_item_type text NOT NULL DEFAULT 'S' CHECK (default_item_type IN ('G', 'S', 'B')),
  default_hs_code text, default_sac_code text,
  asp text CHECK (asp IS NULL OR asp IN ('flick', 'avalara')),
  asp_environment text NOT NULL DEFAULT 'sandbox' CHECK (asp_environment IN ('sandbox', 'production')),
  asp_participant text CHECK (asp_participant IS NULL OR length(asp_participant) <= 100),
  inbound_since timestamptz,
  updated_at timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS einvoice.uae_buyers (
  customer_id uuid PRIMARY KEY REFERENCES accounting.customers(id) ON DELETE CASCADE,
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  emirate text CHECK (emirate IS NULL OR emirate IN ('AUH', 'DXB', 'SHJ', 'UAQ', 'FUJ', 'AJM', 'RAK')),
  region text,
  legal_id text, legal_type text CHECK (legal_type IS NULL OR legal_type IN ('TL', 'EID', 'PAS', 'CD')),
  legal_authority text, passport_country text CHECK (passport_country IS NULL OR passport_country ~ '^[A-Z]{2}$'),
  updated_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS idx_uae_buyers_tenant ON einvoice.uae_buyers (tenant_id);

CREATE TABLE IF NOT EXISTS einvoice.uae_credit_reasons (
  credit_note_id uuid PRIMARY KEY REFERENCES accounting.credit_notes(id) ON DELETE CASCADE,
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  reason_code text NOT NULL CHECK (reason_code IN ('DL8.61.1.A', 'DL8.61.1.B', 'DL8.61.1.C', 'DL8.61.1.D', 'DL8.61.1.E', 'VD')),
  updated_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS idx_uae_credit_reasons_tenant ON einvoice.uae_credit_reasons (tenant_id);

CREATE TABLE IF NOT EXISTS einvoice.uae_submissions (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  kind text NOT NULL CHECK (kind IN ('invoice', 'credit_note')),
  ref_id uuid NOT NULL,
  number text,
  asp text NOT NULL CHECK (asp IN ('flick', 'avalara', 'demo')),
  environment text NOT NULL DEFAULT 'sandbox' CHECK (environment IN ('sandbox', 'production')),
  status text NOT NULL DEFAULT 'queued' CHECK (status IN ('queued', 'submitted', 'accepted', 'rejected', 'failed')),
  provider_ref text CHECK (length(provider_ref) <= 200),
  xml text CHECK (length(xml) <= 2000000),
  response jsonb,
  error text,
  attempts int NOT NULL DEFAULT 0,
  created_by uuid DEFAULT auth.uid() REFERENCES auth.users(id) ON DELETE SET NULL,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS idx_uae_submissions_tenant ON einvoice.uae_submissions (tenant_id, created_at DESC);
CREATE INDEX IF NOT EXISTS idx_uae_submissions_ref ON einvoice.uae_submissions (ref_id);
CREATE INDEX IF NOT EXISTS idx_uae_submissions_created_by ON einvoice.uae_submissions (created_by);

CREATE TABLE IF NOT EXISTS einvoice.uae_inbound (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  asp text NOT NULL CHECK (asp IN ('flick', 'avalara', 'demo')),
  provider_ref text NOT NULL CHECK (length(provider_ref) BETWEEN 1 AND 200),
  supplier_name text, supplier_trn text, number text, issue_date date, currency text, total numeric(14, 2),
  xml text CHECK (length(xml) <= 2000000),
  received_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (tenant_id, asp, provider_ref)
);

DO $$
DECLARE t text;
BEGIN
  FOREACH t IN ARRAY ARRAY['uae_profiles', 'uae_buyers', 'uae_credit_reasons', 'uae_submissions', 'uae_inbound'] LOOP
    EXECUTE format('ALTER TABLE einvoice.%I ENABLE ROW LEVEL SECURITY', t);
    EXECUTE format('REVOKE ALL ON einvoice.%I FROM PUBLIC, anon, authenticated', t);
  END LOOP;
END $$;

-- ---------- Everything one document needs (no access check; callers check) ----------
CREATE OR REPLACE FUNCTION einvoice.uae_doc(p_tenant uuid, p_kind text, p_ref uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO '' AS $$
DECLARE
  i accounting.invoices; c accounting.credit_notes; cu accounting.customers; b einvoice.buyers; ub einvoice.uae_buyers;
  s einvoice.uae_profiles; br jsonb := accounting.document_branding_core(p_tenant);
  v_lines jsonb; v_base text := accounting.base_currency(p_tenant); v_cur text; v_reason text;
BEGIN
  IF p_kind = 'credit_note' THEN
    SELECT * INTO c FROM accounting.credit_notes WHERE id = p_ref AND tenant_id = p_tenant;
    IF c.id IS NULL THEN RAISE EXCEPTION 'Credit note not found'; END IF;
    IF c.voided_at IS NOT NULL THEN RAISE EXCEPTION 'This credit note was voided, so it has no e-invoice'; END IF;
    SELECT * INTO i FROM accounting.invoices WHERE id = c.invoice_id AND tenant_id = p_tenant;
    SELECT reason_code INTO v_reason FROM einvoice.uae_credit_reasons WHERE credit_note_id = c.id;
  ELSIF p_kind = 'invoice' THEN
    SELECT * INTO i FROM accounting.invoices WHERE id = p_ref AND tenant_id = p_tenant;
  ELSE
    RAISE EXCEPTION 'Choose an invoice or a credit note';
  END IF;
  IF i.id IS NULL THEN RAISE EXCEPTION 'Invoice not found'; END IF;

  SELECT * INTO cu FROM accounting.customers WHERE id = i.customer_id AND tenant_id = p_tenant;
  SELECT * INTO b FROM einvoice.buyers WHERE customer_id = i.customer_id AND tenant_id = p_tenant;
  SELECT * INTO ub FROM einvoice.uae_buyers WHERE customer_id = i.customer_id AND tenant_id = p_tenant;
  SELECT * INTO s FROM einvoice.uae_profiles WHERE tenant_id = p_tenant;
  v_cur := upper(coalesce(i.currency, v_base, 'AED'));

  SELECT coalesce(jsonb_agg(jsonb_build_object(
      'description', coalesce(nullif(l->>'description', ''), 'Item'),
      'quantity', coalesce(nullif(l->>'quantity', '')::numeric, 1),
      'unit_price', coalesce(nullif(l->>'unit_price', '')::numeric, 0),
      'rate', CASE WHEN nullif(l->>'tax_rate_id', '') IS NULL THEN 0 ELSE coalesce(t.rate, 0) END,
      'category', tc.category, 'exemption_code', tc.exemption_code,
      'item_type', coalesce(nullif(l->>'item_type', ''), s.default_item_type, 'S'),
      'hs_code', coalesce(nullif(l->>'hs_code', ''), s.default_hs_code),
      'sac_code', coalesce(nullif(l->>'sac_code', ''), s.default_sac_code),
      'goods_type', nullif(l->>'goods_type', ''), 'gtin', nullif(l->>'gtin', '')) ORDER BY o), '[]'::jsonb)
    INTO v_lines
    FROM jsonb_array_elements(CASE WHEN jsonb_typeof(i.line_items) = 'array' THEN i.line_items ELSE '[]'::jsonb END) WITH ORDINALITY AS x(l, o)
    LEFT JOIN accounting.tax_rates t ON t.tenant_id = p_tenant AND t.id::text = l->>'tax_rate_id'
    LEFT JOIN einvoice.tax_categories tc ON tc.tenant_id = p_tenant AND tc.tax_rate_id::text = l->>'tax_rate_id';
  -- An invoice with no lines becomes one line for its subtotal
  IF jsonb_array_length(v_lines) = 0 THEN
    v_lines := jsonb_build_array(jsonb_build_object('description', coalesce(nullif(i.description, ''), 'Invoice ' || i.invoice_number),
      'quantity', 1, 'unit_price', coalesce(i.subtotal, i.amount - coalesce(i.tax_amount, 0)),
      'rate', CASE WHEN coalesce(i.subtotal, 0) > 0 AND coalesce(i.tax_amount, 0) > 0 THEN round(i.tax_amount * 100 / i.subtotal) ELSE 0 END,
      'category', CASE WHEN coalesce(i.tax_amount, 0) > 0 THEN 'S' ELSE NULL END, 'exemption_code', NULL,
      'item_type', coalesce(s.default_item_type, 'S'), 'hs_code', s.default_hs_code, 'sac_code', s.default_sac_code));
  END IF;

  RETURN jsonb_build_object(
    'kind', p_kind,
    'id', CASE WHEN p_kind = 'credit_note' THEN c.id ELSE i.id END,
    -- The record's own id is unique and never changes, so it is the document UUID the mandate asks for
    'uuid', CASE WHEN p_kind = 'credit_note' THEN c.id ELSE i.id END,
    'number', CASE WHEN p_kind = 'credit_note' THEN c.credit_number ELSE i.invoice_number END,
    'issue_date', CASE WHEN p_kind = 'credit_note' THEN c.credit_date ELSE coalesce(i.invoice_date, i.created_at::date) END,
    'due_date', CASE WHEN p_kind = 'credit_note' THEN NULL ELSE i.due_date END,
    'status', i.status,
    'currency', v_cur,
    -- invoices.exchange_rate converts to the base currency, so it is the AED rate only when the base currency is AED
    'fx_rate', CASE WHEN v_cur = 'AED' THEN 1 WHEN v_base = 'AED' THEN i.exchange_rate END,
    'description', i.description,
    'amount', i.amount, 'tax_amount', coalesce(i.tax_amount, 0),
    'preceding', CASE WHEN p_kind = 'credit_note' THEN jsonb_build_object('number', i.invoice_number, 'date', coalesce(i.invoice_date, i.created_at::date)) END,
    'credit', CASE WHEN p_kind = 'credit_note' THEN jsonb_build_object('amount', c.amount, 'tax_amount', coalesce(c.tax_amount, 0), 'reason', c.reason, 'reason_code', v_reason) END,
    'customer_id', cu.id,
    'seller', jsonb_build_object(
      'name', coalesce(s.legal_name, br->>'legal_name', (SELECT name FROM public.tenants WHERE id = p_tenant)),
      'trading_name', s.trading_name, 'street', s.street, 'city', s.city, 'emirate', s.emirate, 'postal_code', s.postal_code, 'country', 'AE',
      'trn', s.trn, 'tin', s.tin, 'endpoint', s.peppol_id, 'vat_registered', coalesce(s.vat_registered, true),
      'legal_id', coalesce(s.legal_id, nullif(br->>'registration_number', '')), 'legal_type', s.legal_type,
      'legal_authority', s.legal_authority, 'passport_country', s.passport_country,
      'contact_name', s.contact_name, 'phone', coalesce(s.phone, nullif(br->>'phone', '')), 'email', coalesce(s.email, nullif(br->>'email', '')),
      'iban', s.iban, 'account_name', s.account_name, 'payment_terms', s.payment_terms),
    'buyer', jsonb_build_object(
      'name', coalesce(cu.name, i.customer_name), 'email', coalesce(cu.email, i.customer_email),
      'street', coalesce(b.street, cu.address), 'city', b.city, 'postal_code', b.postal_code, 'country', coalesce(b.country, 'AE'),
      'emirate', ub.emirate, 'region', ub.region,
      'trn', coalesce(b.vat_number, CASE WHEN regexp_replace(coalesce(cu.tax_number, ''), '\s', '', 'g') ~ '^1[0-9]{12}03$' THEN regexp_replace(cu.tax_number, '\s', '', 'g') END),
      'endpoint', b.endpoint_id, 'treatment', b.vat_treatment, 'buyer_reference', b.buyer_reference,
      'legal_id', ub.legal_id, 'legal_type', ub.legal_type, 'legal_authority', ub.legal_authority, 'passport_country', ub.passport_country),
    'lines', v_lines);
END;
$$;

CREATE OR REPLACE FUNCTION einvoice.uae_data(p_tenant uuid, p_kind text, p_ref uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO '' AS $$
BEGIN
  IF NOT accounting.is_member_of(p_tenant) THEN RAISE EXCEPTION 'Not found'; END IF;
  RETURN einvoice.uae_doc(p_tenant, p_kind, p_ref);
END;
$$;

-- The last 90 days of sent invoices and credit notes (at most 200), for the readiness check
CREATE OR REPLACE FUNCTION einvoice.uae_batch(p_tenant uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO '' AS $$
BEGIN
  IF NOT accounting.is_member_of(p_tenant) THEN RAISE EXCEPTION 'Not found'; END IF;
  RETURN (SELECT coalesce(jsonb_agg(einvoice.uae_doc(p_tenant, d.kind, d.id) ORDER BY d.at DESC), '[]'::jsonb) FROM (
    SELECT * FROM (
      SELECT 'invoice' kind, i.id, coalesce(i.invoice_date, i.created_at::date) at FROM accounting.invoices i
       WHERE i.tenant_id = p_tenant AND i.status NOT IN ('draft', 'void') AND coalesce(i.invoice_date, i.created_at::date) >= current_date - 90
      UNION ALL
      SELECT 'credit_note', c.id, c.credit_date FROM accounting.credit_notes c
       WHERE c.tenant_id = p_tenant AND c.voided_at IS NULL AND c.credit_date >= current_date - 90) u
    ORDER BY at DESC LIMIT 200) d);
END;
$$;

CREATE OR REPLACE FUNCTION einvoice.uae_overview(p_tenant uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO '' AS $$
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
$$;

CREATE OR REPLACE FUNCTION einvoice.uae_save_profile(p_tenant uuid, p_data jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE
  v text;
  f jsonb := '{}'::jsonb;
  k text;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF p_data IS NULL OR jsonb_typeof(p_data) <> 'object' THEN RAISE EXCEPTION 'Nothing to save'; END IF;
  FOREACH k IN ARRAY ARRAY['legal_name', 'trading_name', 'trn', 'tin', 'peppol_id', 'legal_id', 'legal_type', 'legal_authority', 'passport_country',
      'emirate', 'street', 'city', 'postal_code', 'contact_name', 'phone', 'email', 'iban', 'account_name', 'payment_terms', 'phase',
      'default_item_type', 'default_hs_code', 'default_sac_code', 'asp', 'asp_environment', 'asp_participant'] LOOP
    v := nullif(left(btrim(coalesce(p_data->>k, '')), 300), '');
    IF k IN ('trn', 'tin') THEN v := nullif(regexp_replace(coalesce(v, ''), '[\s-]', '', 'g'), ''); END IF;
    IF k IN ('legal_type', 'passport_country', 'emirate', 'default_item_type') THEN v := upper(v); END IF;
    IF k = 'iban' THEN v := nullif(upper(regexp_replace(coalesce(v, ''), '\s', '', 'g')), ''); END IF;
    f := f || jsonb_build_object(k, v);
  END LOOP;
  IF f->>'trn' IS NOT NULL AND f->>'trn' !~ '^1[0-9]{12}03$' THEN RAISE EXCEPTION 'A TRN has 15 digits, starts with 1 and ends with 03'; END IF;
  IF f->>'tin' IS NOT NULL AND f->>'tin' !~ '^1[0-9]{9}$' THEN RAISE EXCEPTION 'A TIN has 10 digits and starts with 1'; END IF;
  -- The Peppol id defaults to 0235 + the first 10 digits of the TRN (the TIN)
  IF f->>'peppol_id' IS NULL AND coalesce(f->>'tin', left(f->>'trn', 10)) IS NOT NULL THEN
    f := f || jsonb_build_object('peppol_id', '0235:' || coalesce(f->>'tin', left(f->>'trn', 10)));
  END IF;
  IF f->>'peppol_id' IS NOT NULL AND f->>'peppol_id' !~ '^[0-9]{4}:[A-Za-z0-9._-]{1,50}$' THEN
    RAISE EXCEPTION 'A Peppol ID looks like 0235:1234567890 (0235, then the first 10 digits of the TRN)';
  END IF;
  IF f->>'emirate' IS NOT NULL AND f->>'emirate' NOT IN ('AUH', 'DXB', 'SHJ', 'UAQ', 'FUJ', 'AJM', 'RAK') THEN RAISE EXCEPTION 'Choose an emirate'; END IF;
  IF f->>'legal_type' IS NOT NULL AND f->>'legal_type' NOT IN ('TL', 'EID', 'PAS', 'CD') THEN RAISE EXCEPTION 'Choose the kind of legal registration'; END IF;
  IF f->>'phase' IS NOT NULL AND f->>'phase' NOT IN ('large', 'other', 'government', 'voluntary', 'b2c_only', 'unknown') THEN RAISE EXCEPTION 'Choose which group the company is in'; END IF;
  IF f->>'asp' IS NOT NULL AND f->>'asp' NOT IN ('flick', 'avalara') THEN RAISE EXCEPTION 'Unknown service provider'; END IF;

  INSERT INTO einvoice.uae_profiles AS u (tenant_id, legal_name, trading_name, trn, tin, vat_registered, peppol_id, legal_id, legal_type, legal_authority,
    passport_country, emirate, street, city, postal_code, contact_name, phone, email, iban, account_name, payment_terms, phase,
    default_item_type, default_hs_code, default_sac_code, asp, asp_environment, asp_participant)
  VALUES (p_tenant, f->>'legal_name', f->>'trading_name', f->>'trn', f->>'tin', coalesce((p_data->>'vat_registered')::boolean, true), f->>'peppol_id',
    f->>'legal_id', f->>'legal_type', f->>'legal_authority', f->>'passport_country', f->>'emirate', f->>'street', f->>'city', f->>'postal_code',
    f->>'contact_name', f->>'phone', f->>'email', f->>'iban', f->>'account_name', f->>'payment_terms', coalesce(f->>'phase', 'unknown'),
    coalesce(f->>'default_item_type', 'S'), f->>'default_hs_code', f->>'default_sac_code', f->>'asp', coalesce(f->>'asp_environment', 'sandbox'), f->>'asp_participant')
  ON CONFLICT (tenant_id) DO UPDATE SET legal_name = EXCLUDED.legal_name, trading_name = EXCLUDED.trading_name, trn = EXCLUDED.trn, tin = EXCLUDED.tin,
    vat_registered = EXCLUDED.vat_registered, peppol_id = EXCLUDED.peppol_id, legal_id = EXCLUDED.legal_id, legal_type = EXCLUDED.legal_type,
    legal_authority = EXCLUDED.legal_authority, passport_country = EXCLUDED.passport_country, emirate = EXCLUDED.emirate, street = EXCLUDED.street,
    city = EXCLUDED.city, postal_code = EXCLUDED.postal_code, contact_name = EXCLUDED.contact_name, phone = EXCLUDED.phone, email = EXCLUDED.email,
    iban = EXCLUDED.iban, account_name = EXCLUDED.account_name, payment_terms = EXCLUDED.payment_terms, phase = EXCLUDED.phase,
    default_item_type = EXCLUDED.default_item_type, default_hs_code = EXCLUDED.default_hs_code, default_sac_code = EXCLUDED.default_sac_code,
    asp = EXCLUDED.asp, asp_environment = EXCLUDED.asp_environment, asp_participant = EXCLUDED.asp_participant, updated_at = now();
  RETURN (SELECT to_jsonb(u) - 'tenant_id' FROM einvoice.uae_profiles u WHERE u.tenant_id = p_tenant);
END;
$$;

CREATE OR REPLACE FUNCTION einvoice.uae_save_buyer(p_tenant uuid, p_customer uuid, p_data jsonb)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE
  v_country text := upper(coalesce(nullif(btrim(p_data->>'country'), ''), 'AE'));
  v_trn text := nullif(regexp_replace(coalesce(p_data->>'trn', ''), '[\s-]', '', 'g'), '');
  v_ep text := nullif(btrim(coalesce(p_data->>'endpoint', '')), '');
  v_em text := nullif(upper(btrim(coalesce(p_data->>'emirate', ''))), '');
  v_lt text := nullif(upper(btrim(coalesce(p_data->>'legal_type', ''))), '');
  v_pc text := nullif(upper(btrim(coalesce(p_data->>'passport_country', ''))), '');
  v_tr text := nullif(p_data->>'treatment', '');
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF NOT EXISTS (SELECT 1 FROM accounting.customers WHERE id = p_customer AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Not found'; END IF;
  IF v_country !~ '^[A-Z]{2}$' THEN RAISE EXCEPTION 'Use the two-letter country code, like AE'; END IF;
  IF v_trn IS NOT NULL AND v_country = 'AE' AND v_trn !~ '^1[0-9]{12}03$' THEN RAISE EXCEPTION 'A UAE TRN has 15 digits, starts with 1 and ends with 03'; END IF;
  IF v_ep IS NULL AND v_country = 'AE' AND v_trn IS NOT NULL THEN v_ep := '0235:' || left(v_trn, 10); END IF;
  IF v_ep IS NOT NULL AND v_ep !~ '^[0-9]{4}:[A-Za-z0-9._-]{1,50}$' THEN RAISE EXCEPTION 'A Peppol ID looks like 0235:1234567890'; END IF;
  IF v_em IS NOT NULL AND v_em NOT IN ('AUH', 'DXB', 'SHJ', 'UAQ', 'FUJ', 'AJM', 'RAK') THEN RAISE EXCEPTION 'Choose an emirate'; END IF;
  IF v_lt IS NOT NULL AND v_lt NOT IN ('TL', 'EID', 'PAS', 'CD') THEN RAISE EXCEPTION 'Choose the kind of legal registration'; END IF;
  IF v_pc IS NOT NULL AND v_pc !~ '^[A-Z]{2}$' THEN RAISE EXCEPTION 'Use the two-letter country code for the passport'; END IF;
  IF v_tr IS NOT NULL AND v_tr NOT IN ('domestic', 'reverse_charge', 'export') THEN RAISE EXCEPTION 'Choose how VAT applies to this customer'; END IF;

  INSERT INTO einvoice.buyers (customer_id, tenant_id, vat_number, street, city, postal_code, country, endpoint_id, vat_treatment)
  VALUES (p_customer, p_tenant, v_trn, nullif(btrim(p_data->>'street'), ''), nullif(btrim(p_data->>'city'), ''), nullif(btrim(p_data->>'postal_code'), ''),
    v_country, v_ep, v_tr)
  ON CONFLICT (customer_id) DO UPDATE SET vat_number = EXCLUDED.vat_number, street = EXCLUDED.street, city = EXCLUDED.city,
    postal_code = EXCLUDED.postal_code, country = EXCLUDED.country, endpoint_id = EXCLUDED.endpoint_id,
    vat_treatment = coalesce(EXCLUDED.vat_treatment, einvoice.buyers.vat_treatment), updated_at = now();
  INSERT INTO einvoice.uae_buyers (customer_id, tenant_id, emirate, region, legal_id, legal_type, legal_authority, passport_country)
  VALUES (p_customer, p_tenant, v_em, nullif(btrim(p_data->>'region'), ''), nullif(btrim(p_data->>'legal_id'), ''), v_lt,
    nullif(btrim(p_data->>'legal_authority'), ''), v_pc)
  ON CONFLICT (customer_id) DO UPDATE SET emirate = EXCLUDED.emirate, region = EXCLUDED.region, legal_id = EXCLUDED.legal_id,
    legal_type = EXCLUDED.legal_type, legal_authority = EXCLUDED.legal_authority, passport_country = EXCLUDED.passport_country, updated_at = now();
END;
$$;

CREATE OR REPLACE FUNCTION einvoice.uae_save_credit_reason(p_tenant uuid, p_credit uuid, p_code text)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF NOT EXISTS (SELECT 1 FROM accounting.credit_notes WHERE id = p_credit AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Not found'; END IF;
  IF p_code NOT IN ('DL8.61.1.A', 'DL8.61.1.B', 'DL8.61.1.C', 'DL8.61.1.D', 'DL8.61.1.E', 'VD') THEN RAISE EXCEPTION 'Choose why the credit note is issued'; END IF;
  INSERT INTO einvoice.uae_credit_reasons (credit_note_id, tenant_id, reason_code) VALUES (p_credit, p_tenant, p_code)
  ON CONFLICT (credit_note_id) DO UPDATE SET reason_code = EXCLUDED.reason_code, updated_at = now();
END;
$$;

-- Records a send attempt or its answer (called by pages/api/einvoice/uae.ts as the signed-in person)
CREATE OR REPLACE FUNCTION einvoice.uae_submission_save(p_tenant uuid, p_data jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE v_id uuid := nullif(p_data->>'id', '')::uuid; r einvoice.uae_submissions;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF p_data->>'status' NOT IN ('queued', 'submitted', 'accepted', 'rejected', 'failed') THEN RAISE EXCEPTION 'Unknown status'; END IF;
  IF v_id IS NULL THEN
    IF p_data->>'kind' NOT IN ('invoice', 'credit_note') THEN RAISE EXCEPTION 'Choose an invoice or a credit note'; END IF;
    INSERT INTO einvoice.uae_submissions (tenant_id, kind, ref_id, number, asp, environment, status, provider_ref, xml, response, error, attempts)
    VALUES (p_tenant, p_data->>'kind', (p_data->>'ref_id')::uuid, left(p_data->>'number', 100), p_data->>'asp', coalesce(p_data->>'environment', 'sandbox'),
      p_data->>'status', left(p_data->>'provider_ref', 200), p_data->>'xml', p_data->'response', left(p_data->>'error', 1000), 1)
    RETURNING * INTO r;
  ELSE
    UPDATE einvoice.uae_submissions SET status = p_data->>'status',
      provider_ref = coalesce(left(p_data->>'provider_ref', 200), provider_ref), response = coalesce(p_data->'response', response),
      error = left(p_data->>'error', 1000), attempts = attempts + CASE WHEN (p_data->>'attempt')::boolean THEN 1 ELSE 0 END, updated_at = now()
    WHERE id = v_id AND tenant_id = p_tenant RETURNING * INTO r;
    IF r.id IS NULL THEN RAISE EXCEPTION 'Not found'; END IF;
  END IF;
  RETURN to_jsonb(r) - 'xml' - 'tenant_id';
END;
$$;

CREATE OR REPLACE FUNCTION einvoice.uae_submission_get(p_tenant uuid, p_id uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO '' AS $$
BEGIN
  IF NOT accounting.is_member_of(p_tenant) THEN RAISE EXCEPTION 'Not found'; END IF;
  RETURN (SELECT to_jsonb(s) - 'tenant_id' FROM einvoice.uae_submissions s WHERE s.id = p_id AND s.tenant_id = p_tenant);
END;
$$;

CREATE OR REPLACE FUNCTION einvoice.uae_inbound_add(p_tenant uuid, p_docs jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE d jsonb; n int := 0; k int;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  FOR d IN SELECT * FROM jsonb_array_elements(CASE WHEN jsonb_typeof(p_docs) = 'array' THEN p_docs ELSE '[]'::jsonb END) LIMIT 200 LOOP
    INSERT INTO einvoice.uae_inbound (tenant_id, asp, provider_ref, supplier_name, supplier_trn, number, issue_date, currency, total, xml)
    VALUES (p_tenant, d->>'asp', left(d->>'provider_ref', 200), left(d->>'supplier_name', 300), left(d->>'supplier_trn', 30), left(d->>'number', 100),
      CASE WHEN d->>'issue_date' ~ '^\d{4}-\d{2}-\d{2}$' THEN (d->>'issue_date')::date END, left(d->>'currency', 3),
      CASE WHEN d->>'total' ~ '^-?\d+(\.\d+)?$' THEN (d->>'total')::numeric END, d->>'xml')
    ON CONFLICT (tenant_id, asp, provider_ref) DO NOTHING;
    GET DIAGNOSTICS k = ROW_COUNT; n := n + k;
  END LOOP;
  UPDATE einvoice.uae_profiles SET inbound_since = now() WHERE tenant_id = p_tenant;
  RETURN jsonb_build_object('added', n);
END;
$$;

DO $$
DECLARE f text;
BEGIN
  FOREACH f IN ARRAY ARRAY['einvoice.uae_doc(uuid, text, uuid)', 'einvoice.uae_data(uuid, text, uuid)', 'einvoice.uae_batch(uuid)',
      'einvoice.uae_overview(uuid)', 'einvoice.uae_save_profile(uuid, jsonb)', 'einvoice.uae_save_buyer(uuid, uuid, jsonb)',
      'einvoice.uae_save_credit_reason(uuid, uuid, text)', 'einvoice.uae_submission_save(uuid, jsonb)', 'einvoice.uae_submission_get(uuid, uuid)',
      'einvoice.uae_inbound_add(uuid, jsonb)'] LOOP
    EXECUTE format('REVOKE ALL ON FUNCTION %s FROM PUBLIC, anon', f);
    IF f <> 'einvoice.uae_doc(uuid, text, uuid)' THEN EXECUTE format('GRANT EXECUTE ON FUNCTION %s TO authenticated', f); END IF;
  END LOOP;
  REVOKE ALL ON FUNCTION einvoice.uae_doc(uuid, text, uuid) FROM authenticated;
END $$;

NOTIFY pgrst, 'reload schema';
