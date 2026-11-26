-- 1071: France e-invoicing reform (facturation électronique). Invoices go as EN 16931 Factur-X / CII or UBL with the
-- French mandatory mentions, through a registered platform (plateforme agréée, formerly PDP), which also handles the
-- lifecycle statuses and e-reporting. The XML is built by frontend/lib/frenchEinvoice.ts on top of lib/en16931.ts.
--   einvoice.fr_profiles  the company's French details: SIREN/SIRET, legal form, capital, RCS, VAT on debits option,
--                         operation category, company size (decides the dates), which platform
--   einvoice.fr_buyers    French extras for a customer: SIREN, SIRET, electronic address, delivery address, B2C flag
--                         (address, VAT number and treatment stay on einvoice.buyers, shared with EN 16931)
--   einvoice.fr_flows     what was sent to the platform and every lifecycle status it reported
--   einvoice.fr_inbound   supplier invoices received through the platform (receiving is mandatory for every
--                         VAT-registered company in France from 1 September 2026)
-- Seller name, address, VAT number, IBAN and contact come from einvoice.eu_seller (migration 990).
-- Platform credentials are in Vault (migration 1072).

CREATE TABLE IF NOT EXISTS einvoice.fr_profiles (
  tenant_id uuid PRIMARY KEY REFERENCES public.tenants(id) ON DELETE CASCADE,
  siren text CHECK (siren IS NULL OR siren ~ '^[0-9]{9}$'),
  siret text CHECK (siret IS NULL OR siret ~ '^[0-9]{14}$'),
  legal_form text CHECK (length(legal_form) <= 60),
  share_capital numeric(16, 2) CHECK (share_capital IS NULL OR share_capital >= 0),
  rcs_city text CHECK (length(rcs_city) <= 80),
  -- Option pour le paiement de la TVA d'après les débits (services): VAT due on invoicing instead of on payment
  vat_on_debits boolean NOT NULL DEFAULT false,
  -- Catégorie de l'opération when the lines don't say: goods, services or both
  default_category text NOT NULL DEFAULT 'services' CHECK (default_category IN ('goods', 'services', 'mixed')),
  size text NOT NULL DEFAULT 'unknown' CHECK (size IN ('large', 'mid', 'small', 'micro', 'unknown')),
  electronic_address text CHECK (length(electronic_address) <= 120),
  late_penalty text CHECK (length(late_penalty) <= 300),
  early_discount text CHECK (length(early_discount) <= 300),
  pdp text CHECK (pdp IS NULL OR pdp IN ('superpdp', 'iopole', 'b2brouter')),
  environment text NOT NULL DEFAULT 'sandbox' CHECK (environment IN ('sandbox', 'production')),
  format text NOT NULL DEFAULT 'cii' CHECK (format IN ('cii', 'ubl')),
  inbound_since timestamptz,
  updated_at timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS einvoice.fr_buyers (
  customer_id uuid PRIMARY KEY REFERENCES accounting.customers(id) ON DELETE CASCADE,
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  siren text CHECK (siren IS NULL OR siren ~ '^[0-9]{9}$'),
  siret text CHECK (siret IS NULL OR siret ~ '^[0-9]{14}$'),
  electronic_address text CHECK (length(electronic_address) <= 120),
  delivery_street text, delivery_city text, delivery_postal_code text,
  delivery_country text CHECK (delivery_country IS NULL OR delivery_country ~ '^[A-Z]{2}$'),
  -- A private customer: no e-invoice, the sale goes into e-reporting instead
  is_consumer boolean NOT NULL DEFAULT false,
  updated_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS idx_fr_buyers_tenant ON einvoice.fr_buyers (tenant_id);

CREATE TABLE IF NOT EXISTS einvoice.fr_flows (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  kind text NOT NULL CHECK (kind IN ('invoice', 'credit_note')),
  ref_id uuid NOT NULL,
  number text,
  pdp text NOT NULL CHECK (pdp IN ('superpdp', 'iopole', 'b2brouter')),
  environment text NOT NULL DEFAULT 'sandbox' CHECK (environment IN ('sandbox', 'production')),
  format text NOT NULL DEFAULT 'cii' CHECK (format IN ('cii', 'ubl')),
  -- queued: ready, not sent; then the lifecycle: submitted (200 déposée), issued (201), received (202),
  -- made_available (203), in_hand (204), approved (205), partly_approved (206), disputed (207), suspended (208),
  -- completed (209), refused (210), payment_sent (211), paid (212), rejected (213); failed: never reached the platform
  status text NOT NULL DEFAULT 'queued' CHECK (status IN ('queued', 'submitted', 'issued', 'received', 'made_available', 'in_hand', 'approved',
    'partly_approved', 'disputed', 'suspended', 'completed', 'refused', 'payment_sent', 'paid', 'rejected', 'failed')),
  status_code text CHECK (length(status_code) <= 10),
  provider_ref text CHECK (length(provider_ref) <= 200),
  lifecycle jsonb NOT NULL DEFAULT '[]' CHECK (jsonb_typeof(lifecycle) = 'array'),
  xml text CHECK (length(xml) <= 5000000),
  response jsonb,
  error text,
  attempts int NOT NULL DEFAULT 0,
  created_by uuid DEFAULT auth.uid() REFERENCES auth.users(id) ON DELETE SET NULL,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS idx_fr_flows_tenant ON einvoice.fr_flows (tenant_id, created_at DESC);
CREATE INDEX IF NOT EXISTS idx_fr_flows_ref ON einvoice.fr_flows (ref_id);
CREATE INDEX IF NOT EXISTS idx_fr_flows_provider_ref ON einvoice.fr_flows (pdp, provider_ref);
CREATE INDEX IF NOT EXISTS idx_fr_flows_created_by ON einvoice.fr_flows (created_by);

CREATE TABLE IF NOT EXISTS einvoice.fr_inbound (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  pdp text NOT NULL CHECK (pdp IN ('superpdp', 'iopole', 'b2brouter')),
  provider_ref text NOT NULL CHECK (length(provider_ref) BETWEEN 1 AND 200),
  supplier_name text, supplier_siren text, number text, issue_date date, currency text, total numeric(14, 2),
  xml text CHECK (length(xml) <= 5000000),
  received_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (tenant_id, pdp, provider_ref)
);

DO $$
DECLARE t text;
BEGIN
  FOREACH t IN ARRAY ARRAY['fr_profiles', 'fr_buyers', 'fr_flows', 'fr_inbound'] LOOP
    EXECUTE format('ALTER TABLE einvoice.%I ENABLE ROW LEVEL SECURITY', t);
    EXECUTE format('REVOKE ALL ON einvoice.%I FROM PUBLIC, anon, authenticated', t);
  END LOOP;
END $$;

-- ---------- One document: einvoice.eu_data plus the French extras (no access check; callers check) ----------
CREATE OR REPLACE FUNCTION einvoice.fr_doc(p_tenant uuid, p_kind text, p_ref uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO '' AS $$
DECLARE d jsonb; v_cust uuid; v_inv uuid;
BEGIN
  d := einvoice.eu_data(p_tenant, p_kind, p_ref);
  IF p_kind = 'credit_note' THEN SELECT invoice_id INTO v_inv FROM accounting.credit_notes WHERE id = p_ref AND tenant_id = p_tenant; ELSE v_inv := p_ref; END IF;
  SELECT customer_id INTO v_cust FROM accounting.invoices WHERE id = v_inv AND tenant_id = p_tenant;
  RETURN d || jsonb_build_object(
    'id', p_ref,
    'fr', (SELECT to_jsonb(p) - 'tenant_id' FROM einvoice.fr_profiles p WHERE p.tenant_id = p_tenant),
    'fr_buyer', (SELECT to_jsonb(b) - 'tenant_id' - 'customer_id' FROM einvoice.fr_buyers b WHERE b.customer_id = v_cust AND b.tenant_id = p_tenant),
    'flow', (SELECT jsonb_build_object('id', f.id, 'status', f.status, 'status_code', f.status_code)
      FROM einvoice.fr_flows f WHERE f.tenant_id = p_tenant AND f.ref_id = p_ref ORDER BY f.created_at DESC LIMIT 1));
END;
$$;

CREATE OR REPLACE FUNCTION einvoice.fr_data(p_tenant uuid, p_kind text, p_ref uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO '' AS $$
BEGIN
  IF NOT accounting.is_member_of(p_tenant) THEN RAISE EXCEPTION 'Not found'; END IF;
  RETURN einvoice.fr_doc(p_tenant, p_kind, p_ref);
END;
$$;

CREATE OR REPLACE FUNCTION einvoice.fr_batch(p_tenant uuid)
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
      out := out || jsonb_build_array(einvoice.fr_doc(p_tenant, r.kind, r.id));
    EXCEPTION WHEN others THEN
      out := out || jsonb_build_array(jsonb_build_object('kind', r.kind, 'id', r.id, 'error', SQLERRM));
    END;
  END LOOP;
  RETURN out;
END;
$$;

CREATE OR REPLACE FUNCTION einvoice.fr_overview(p_tenant uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO '' AS $$
DECLARE s einvoice.fr_profiles; br jsonb;
BEGIN
  IF NOT accounting.is_member_of(p_tenant) THEN RAISE EXCEPTION 'Not found'; END IF;
  SELECT * INTO s FROM einvoice.fr_profiles WHERE tenant_id = p_tenant;
  br := accounting.document_branding_core(p_tenant);
  RETURN jsonb_build_object(
    'profile', CASE WHEN s.tenant_id IS NULL THEN NULL ELSE to_jsonb(s) - 'tenant_id' END,
    'eu_seller', (SELECT to_jsonb(e) - 'tenant_id' FROM einvoice.eu_seller e WHERE e.tenant_id = p_tenant),
    'branding', jsonb_build_object('legal_name', br->>'legal_name', 'registration_number', br->>'registration_number', 'tax_number', br->>'tax_number'),
    'pack', (SELECT pack->'einvoicing' FROM accounting.country_packs WHERE country = 'FR'),
    'secrets', einvoice.itfr_secrets_status(p_tenant, 'FR'),
    'customers', (SELECT coalesce(jsonb_agg(jsonb_build_object(
        'id', cu.id, 'name', cu.name, 'address', cu.address, 'tax_number', cu.tax_number, 'email', cu.email,
        'vat_number', b.vat_number, 'street', b.street, 'city', b.city, 'postal_code', b.postal_code, 'country', b.country, 'treatment', b.vat_treatment,
        'siren', fb.siren, 'siret', fb.siret, 'electronic_address', fb.electronic_address, 'delivery_street', fb.delivery_street,
        'delivery_city', fb.delivery_city, 'delivery_postal_code', fb.delivery_postal_code, 'delivery_country', fb.delivery_country,
        'is_consumer', coalesce(fb.is_consumer, false), 'invoices', n.cnt) ORDER BY n.cnt DESC, cu.name), '[]'::jsonb)
      FROM accounting.customers cu
      JOIN LATERAL (SELECT count(*) cnt FROM accounting.invoices i WHERE i.tenant_id = p_tenant AND i.customer_id = cu.id
        AND i.status NOT IN ('draft', 'void') AND coalesce(i.invoice_date, i.created_at::date) >= current_date - 365) n ON true
      LEFT JOIN einvoice.buyers b ON b.customer_id = cu.id
      LEFT JOIN einvoice.fr_buyers fb ON fb.customer_id = cu.id
      WHERE cu.tenant_id = p_tenant AND coalesce(cu.is_active, true) AND n.cnt > 0),
    'flows', (SELECT coalesce(jsonb_agg(to_jsonb(x) - 'xml' - 'tenant_id' - 'response' ORDER BY x.created_at DESC), '[]'::jsonb)
      FROM (SELECT * FROM einvoice.fr_flows WHERE tenant_id = p_tenant ORDER BY created_at DESC LIMIT 100) x),
    'inbound', (SELECT coalesce(jsonb_agg(to_jsonb(x) - 'xml' - 'tenant_id' ORDER BY x.received_at DESC), '[]'::jsonb)
      FROM (SELECT * FROM einvoice.fr_inbound WHERE tenant_id = p_tenant ORDER BY received_at DESC LIMIT 100) x));
END;
$$;

CREATE OR REPLACE FUNCTION einvoice.fr_save_profile(p_tenant uuid, p_data jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE v text; f jsonb := '{}'::jsonb; k text;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF p_data IS NULL OR jsonb_typeof(p_data) <> 'object' THEN RAISE EXCEPTION 'Nothing to save'; END IF;
  FOREACH k IN ARRAY ARRAY['siren', 'siret', 'legal_form', 'share_capital', 'rcs_city', 'default_category', 'size', 'electronic_address',
      'late_penalty', 'early_discount', 'pdp', 'environment', 'format'] LOOP
    v := nullif(left(btrim(coalesce(p_data->>k, '')), 300), '');
    IF k IN ('siren', 'siret') THEN v := nullif(regexp_replace(coalesce(v, ''), '[\s.]', '', 'g'), ''); END IF;
    f := f || jsonb_build_object(k, v);
  END LOOP;
  IF f->>'siren' IS NOT NULL AND f->>'siren' !~ '^[0-9]{9}$' THEN RAISE EXCEPTION 'A SIREN has 9 digits'; END IF;
  IF f->>'siret' IS NOT NULL AND f->>'siret' !~ '^[0-9]{14}$' THEN RAISE EXCEPTION 'A SIRET has 14 digits'; END IF;
  IF f->>'siret' IS NOT NULL AND f->>'siren' IS NOT NULL AND left(f->>'siret', 9) <> f->>'siren' THEN RAISE EXCEPTION 'The SIRET must start with the SIREN'; END IF;
  IF f->>'siren' IS NULL AND f->>'siret' IS NOT NULL THEN f := f || jsonb_build_object('siren', left(f->>'siret', 9)); END IF;
  IF f->>'share_capital' IS NOT NULL AND f->>'share_capital' !~ '^[0-9]+(\.[0-9]{1,2})?$' THEN RAISE EXCEPTION 'Share capital is an amount, like 10000.00'; END IF;
  IF f->>'default_category' IS NOT NULL AND f->>'default_category' NOT IN ('goods', 'services', 'mixed') THEN RAISE EXCEPTION 'Choose goods, services or both'; END IF;
  IF f->>'size' IS NOT NULL AND f->>'size' NOT IN ('large', 'mid', 'small', 'micro', 'unknown') THEN RAISE EXCEPTION 'Choose the company size'; END IF;
  IF f->>'pdp' IS NOT NULL AND f->>'pdp' NOT IN ('superpdp', 'iopole', 'b2brouter') THEN RAISE EXCEPTION 'Unknown platform'; END IF;
  IF f->>'environment' IS NOT NULL AND f->>'environment' NOT IN ('sandbox', 'production') THEN RAISE EXCEPTION 'Choose sandbox or production'; END IF;
  IF f->>'format' IS NOT NULL AND f->>'format' NOT IN ('cii', 'ubl') THEN RAISE EXCEPTION 'Choose CII or UBL'; END IF;
  INSERT INTO einvoice.fr_profiles AS u (tenant_id, siren, siret, legal_form, share_capital, rcs_city, vat_on_debits, default_category, size,
    electronic_address, late_penalty, early_discount, pdp, environment, format)
  VALUES (p_tenant, f->>'siren', f->>'siret', f->>'legal_form', (f->>'share_capital')::numeric, f->>'rcs_city', coalesce((p_data->>'vat_on_debits')::boolean, false),
    coalesce(f->>'default_category', 'services'), coalesce(f->>'size', 'unknown'), f->>'electronic_address', f->>'late_penalty', f->>'early_discount',
    f->>'pdp', coalesce(f->>'environment', 'sandbox'), coalesce(f->>'format', 'cii'))
  ON CONFLICT (tenant_id) DO UPDATE SET siren = EXCLUDED.siren, siret = EXCLUDED.siret, legal_form = EXCLUDED.legal_form, share_capital = EXCLUDED.share_capital,
    rcs_city = EXCLUDED.rcs_city, vat_on_debits = EXCLUDED.vat_on_debits, default_category = EXCLUDED.default_category, size = EXCLUDED.size,
    electronic_address = EXCLUDED.electronic_address, late_penalty = EXCLUDED.late_penalty, early_discount = EXCLUDED.early_discount, pdp = EXCLUDED.pdp,
    environment = EXCLUDED.environment, format = EXCLUDED.format, updated_at = now();
  RETURN (SELECT to_jsonb(u) - 'tenant_id' FROM einvoice.fr_profiles u WHERE u.tenant_id = p_tenant);
END;
$$;

CREATE OR REPLACE FUNCTION einvoice.fr_save_buyer(p_tenant uuid, p_customer uuid, p_data jsonb)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE
  v_country text := upper(coalesce(nullif(btrim(p_data->>'country'), ''), 'FR'));
  v_vat text := nullif(upper(regexp_replace(coalesce(p_data->>'vat_number', ''), '[\s.-]', '', 'g')), '');
  v_siren text := nullif(regexp_replace(coalesce(p_data->>'siren', ''), '[\s.]', '', 'g'), '');
  v_siret text := nullif(regexp_replace(coalesce(p_data->>'siret', ''), '[\s.]', '', 'g'), '');
  v_dc text := nullif(upper(btrim(coalesce(p_data->>'delivery_country', ''))), '');
  v_tr text := nullif(p_data->>'treatment', '');
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF NOT EXISTS (SELECT 1 FROM accounting.customers WHERE id = p_customer AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Not found'; END IF;
  IF v_country !~ '^[A-Z]{2}$' THEN RAISE EXCEPTION 'Use the two-letter country code, like FR'; END IF;
  IF v_siren IS NOT NULL AND v_siren !~ '^[0-9]{9}$' THEN RAISE EXCEPTION 'A SIREN has 9 digits'; END IF;
  IF v_siret IS NOT NULL AND v_siret !~ '^[0-9]{14}$' THEN RAISE EXCEPTION 'A SIRET has 14 digits'; END IF;
  IF v_siren IS NULL AND v_siret IS NOT NULL THEN v_siren := left(v_siret, 9); END IF;
  IF v_siret IS NOT NULL AND left(v_siret, 9) <> v_siren THEN RAISE EXCEPTION 'The SIRET must start with the SIREN'; END IF;
  IF v_vat IS NOT NULL AND v_vat !~ '^[A-Z]{2}[A-Z0-9]{2,13}$' THEN RAISE EXCEPTION 'A VAT number starts with the country letters, like FR12345678901'; END IF;
  IF v_dc IS NOT NULL AND v_dc !~ '^[A-Z]{2}$' THEN RAISE EXCEPTION 'Use the two-letter country code for the delivery address'; END IF;
  IF v_tr IS NOT NULL AND v_tr NOT IN ('domestic', 'reverse_charge', 'intra_eu', 'export') THEN RAISE EXCEPTION 'Choose how VAT applies to this customer'; END IF;
  INSERT INTO einvoice.buyers (customer_id, tenant_id, vat_number, street, city, postal_code, country, vat_treatment)
  VALUES (p_customer, p_tenant, v_vat, nullif(btrim(p_data->>'street'), ''), nullif(btrim(p_data->>'city'), ''), nullif(btrim(p_data->>'postal_code'), ''), v_country, v_tr)
  ON CONFLICT (customer_id) DO UPDATE SET vat_number = EXCLUDED.vat_number, street = EXCLUDED.street, city = EXCLUDED.city,
    postal_code = EXCLUDED.postal_code, country = EXCLUDED.country, vat_treatment = coalesce(EXCLUDED.vat_treatment, einvoice.buyers.vat_treatment), updated_at = now();
  INSERT INTO einvoice.fr_buyers (customer_id, tenant_id, siren, siret, electronic_address, delivery_street, delivery_city, delivery_postal_code, delivery_country, is_consumer)
  VALUES (p_customer, p_tenant, v_siren, v_siret, nullif(left(btrim(coalesce(p_data->>'electronic_address', '')), 120), ''),
    nullif(btrim(p_data->>'delivery_street'), ''), nullif(btrim(p_data->>'delivery_city'), ''), nullif(btrim(p_data->>'delivery_postal_code'), ''), v_dc,
    coalesce((p_data->>'is_consumer')::boolean, false))
  ON CONFLICT (customer_id) DO UPDATE SET siren = EXCLUDED.siren, siret = EXCLUDED.siret, electronic_address = EXCLUDED.electronic_address,
    delivery_street = EXCLUDED.delivery_street, delivery_city = EXCLUDED.delivery_city, delivery_postal_code = EXCLUDED.delivery_postal_code,
    delivery_country = EXCLUDED.delivery_country, is_consumer = EXCLUDED.is_consumer, updated_at = now();
END;
$$;

CREATE OR REPLACE FUNCTION einvoice.fr_flow_save(p_tenant uuid, p_data jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE v_id uuid := nullif(p_data->>'id', '')::uuid; r einvoice.fr_flows;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF v_id IS NULL THEN
    INSERT INTO einvoice.fr_flows (tenant_id, kind, ref_id, number, pdp, environment, format, status, status_code, provider_ref, xml, response, error, attempts, lifecycle)
    VALUES (p_tenant, p_data->>'kind', (p_data->>'ref_id')::uuid, left(p_data->>'number', 50), p_data->>'pdp', coalesce(p_data->>'environment', 'sandbox'),
      coalesce(p_data->>'format', 'cii'), p_data->>'status', left(p_data->>'status_code', 10), left(p_data->>'provider_ref', 200), p_data->>'xml', p_data->'response',
      left(p_data->>'error', 2000), 1, CASE WHEN jsonb_typeof(p_data->'lifecycle') = 'array' THEN p_data->'lifecycle' ELSE '[]'::jsonb END)
    RETURNING * INTO r;
  ELSE
    UPDATE einvoice.fr_flows SET status = p_data->>'status', status_code = coalesce(left(p_data->>'status_code', 10), status_code),
      provider_ref = coalesce(left(p_data->>'provider_ref', 200), provider_ref), response = coalesce(p_data->'response', response),
      error = left(p_data->>'error', 2000),
      lifecycle = CASE WHEN jsonb_typeof(p_data->'lifecycle') = 'array' THEN p_data->'lifecycle' ELSE lifecycle END,
      attempts = attempts + CASE WHEN coalesce((p_data->>'attempt')::boolean, false) THEN 1 ELSE 0 END, updated_at = now()
    WHERE id = v_id AND tenant_id = p_tenant RETURNING * INTO r;
    IF r.id IS NULL THEN RAISE EXCEPTION 'Not found'; END IF;
  END IF;
  RETURN to_jsonb(r) - 'xml' - 'tenant_id';
END;
$$;

CREATE OR REPLACE FUNCTION einvoice.fr_flow_get(p_tenant uuid, p_id uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO '' AS $$
BEGIN
  IF NOT accounting.is_member_of(p_tenant) THEN RAISE EXCEPTION 'Not found'; END IF;
  RETURN (SELECT to_jsonb(f) - 'tenant_id' FROM einvoice.fr_flows f WHERE f.id = p_id AND f.tenant_id = p_tenant);
END;
$$;

CREATE OR REPLACE FUNCTION einvoice.fr_inbound_add(p_tenant uuid, p_docs jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE d jsonb; n int := 0; k int;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  FOR d IN SELECT * FROM jsonb_array_elements(CASE WHEN jsonb_typeof(p_docs) = 'array' THEN p_docs ELSE '[]'::jsonb END) LIMIT 200 LOOP
    INSERT INTO einvoice.fr_inbound (tenant_id, pdp, provider_ref, supplier_name, supplier_siren, number, issue_date, currency, total, xml)
    VALUES (p_tenant, d->>'pdp', left(d->>'provider_ref', 200), left(d->>'supplier_name', 300), left(d->>'supplier_siren', 20), left(d->>'number', 100),
      CASE WHEN d->>'issue_date' ~ '^\d{4}-\d{2}-\d{2}$' THEN (d->>'issue_date')::date END, left(d->>'currency', 3),
      CASE WHEN d->>'total' ~ '^-?\d+(\.\d+)?$' THEN (d->>'total')::numeric END, d->>'xml')
    ON CONFLICT (tenant_id, pdp, provider_ref) DO NOTHING;
    GET DIAGNOSTICS k = ROW_COUNT; n := n + k;
  END LOOP;
  UPDATE einvoice.fr_profiles SET inbound_since = now() WHERE tenant_id = p_tenant;
  RETURN jsonb_build_object('added', n);
END;
$$;

-- A lifecycle status pushed by the platform's webhook (server key, no user)
CREATE OR REPLACE FUNCTION einvoice.fr_srv_status(p_key text, p_tenant uuid, p_provider_ref text, p_event jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE r einvoice.fr_flows;
BEGIN
  PERFORM einvoice.require_server(p_key, NULL);
  SELECT * INTO r FROM einvoice.fr_flows WHERE tenant_id = p_tenant AND provider_ref = p_provider_ref ORDER BY created_at DESC LIMIT 1;
  IF r.id IS NULL THEN RETURN NULL; END IF;
  IF p_event->>'status' NOT IN ('submitted', 'issued', 'received', 'made_available', 'in_hand', 'approved', 'partly_approved', 'disputed', 'suspended',
      'completed', 'refused', 'payment_sent', 'paid', 'rejected') THEN RAISE EXCEPTION 'Unknown status'; END IF;
  UPDATE einvoice.fr_flows SET status = p_event->>'status', status_code = left(p_event->>'code', 10),
    lifecycle = lifecycle || jsonb_build_array(p_event), error = CASE WHEN p_event->>'status' IN ('rejected', 'refused') THEN left(p_event->>'message', 2000) END,
    updated_at = now()
  WHERE id = r.id RETURNING * INTO r;
  RETURN jsonb_build_object('id', r.id, 'status', r.status);
END;
$$;
