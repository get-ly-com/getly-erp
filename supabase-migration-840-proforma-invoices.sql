-- 840: Proforma invoices in Accounting (/saas/accounting/proforma). Formerly planned as 825.
-- A proforma is a priced offer the customer can pay against (an advance, or a letter of credit) before the real
-- invoice exists. It is numbered PF-0001 and carries the customer, lines with tax (the same line shape and rounding as
-- CRM quotes and sales orders), currency, validity date, payment terms, bank details, Incoterms, country of origin and
-- HS codes for export.
-- A proforma never posts to the ledger. Advances received against it are kept here as a record of the money (date,
-- bank account it landed in, rate, reference) and nothing is posted until "Convert to invoice". Converting creates one
-- real invoice through accounting.issue_invoice_from_lines (the same function sales orders use), links the two, links
-- the source quote or order the same way revenue.invoice_order does, and applies each advance as a normal invoice
-- payment through accounting.record_payment, dated the day the money arrived (or the first open day after a books
-- lock). That is the moment the ledger sees anything.
-- Status: draft, sent, accepted, paid (an advance was received), converted, expired (past its valid until date and
-- not yet paid), cancelled.
-- Who: every member who can work in Accounting creates, sends, records advances and converts (accounting.require_member,
-- which also asks Access). Owners and admins change the defaults and delete cancelled proformas.

CREATE TABLE IF NOT EXISTS accounting.proforma_settings (
  tenant_id uuid PRIMARY KEY REFERENCES public.tenants(id) ON DELETE CASCADE,
  bank_details text,
  payment_terms text NOT NULL DEFAULT 'advance_100',
  incoterm text,
  country_of_origin text,
  validity_days int NOT NULL DEFAULT 30 CHECK (validity_days BETWEEN 1 AND 365),
  notes text,
  updated_at timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS accounting.proformas (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  number text NOT NULL,
  status text NOT NULL DEFAULT 'draft'
    CHECK (status IN ('draft', 'sent', 'accepted', 'paid', 'converted', 'expired', 'cancelled')),
  customer_id uuid NOT NULL REFERENCES accounting.customers(id),
  customer_name text,
  customer_email text,
  customer_address text,
  customer_tax_number text,
  issue_date date NOT NULL DEFAULT current_date,
  valid_until date NOT NULL,
  currency text NOT NULL CHECK (currency ~ '^[A-Z]{3}$'),
  line_items jsonb NOT NULL DEFAULT '[]'::jsonb,
  subtotal numeric(16,2) NOT NULL DEFAULT 0,
  tax_amount numeric(16,2) NOT NULL DEFAULT 0,
  total numeric(16,2) NOT NULL DEFAULT 0,
  payment_terms text NOT NULL DEFAULT 'advance_100'
    CHECK (payment_terms IN ('advance_100', 'advance_part', 'lc_sight', 'lc_usance', 'cad', 'net', 'other')),
  advance_percent numeric(5,2) CHECK (advance_percent IS NULL OR (advance_percent > 0 AND advance_percent <= 100)),
  terms_note text,
  due_days int NOT NULL DEFAULT 0 CHECK (due_days BETWEEN 0 AND 365),
  bank_details text,
  incoterm text CHECK (incoterm IS NULL OR incoterm IN ('EXW', 'FCA', 'CPT', 'CIP', 'DAP', 'DPU', 'DDP', 'FAS', 'FOB', 'CFR', 'CIF')),
  incoterm_place text,
  country_of_origin text,
  port_of_loading text,
  port_of_discharge text,
  shipping_method text CHECK (shipping_method IS NULL OR shipping_method IN ('sea', 'air', 'road', 'rail', 'courier', 'multimodal')),
  notes text,
  quote_id uuid REFERENCES crm.quotes(id) ON DELETE SET NULL,
  order_id uuid REFERENCES revenue.orders(id) ON DELETE SET NULL,
  invoice_id uuid REFERENCES accounting.invoices(id) ON DELETE SET NULL,
  sent_at timestamptz,
  accepted_at timestamptz,
  converted_at timestamptz,
  cancelled_at timestamptz,
  cancel_reason text,
  created_by uuid DEFAULT auth.uid(),
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (tenant_id, number),
  CHECK (valid_until >= issue_date)
);
CREATE UNIQUE INDEX IF NOT EXISTS proformas_invoice_idx ON accounting.proformas (invoice_id) WHERE invoice_id IS NOT NULL;
CREATE INDEX IF NOT EXISTS proformas_tenant_idx ON accounting.proformas (tenant_id, status, issue_date DESC);
CREATE INDEX IF NOT EXISTS proformas_customer_idx ON accounting.proformas (customer_id);
CREATE INDEX IF NOT EXISTS proformas_quote_idx ON accounting.proformas (quote_id) WHERE quote_id IS NOT NULL;
CREATE INDEX IF NOT EXISTS proformas_order_idx ON accounting.proformas (order_id) WHERE order_id IS NOT NULL;

-- Money received before the invoice exists. Not posted: payment_id is filled when the advance is applied on conversion.
CREATE TABLE IF NOT EXISTS accounting.proforma_advances (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  proforma_id uuid NOT NULL REFERENCES accounting.proformas(id) ON DELETE CASCADE,
  received_on date NOT NULL,
  amount numeric(16,2) NOT NULL CHECK (amount > 0),
  account_id uuid NOT NULL REFERENCES accounting.accounts(id),
  exchange_rate numeric CHECK (exchange_rate IS NULL OR exchange_rate > 0),
  reference text,
  payment_id uuid REFERENCES accounting.payments(id) ON DELETE SET NULL,
  voided_at timestamptz,
  void_reason text,
  created_by uuid DEFAULT auth.uid(),
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS proforma_advances_pf_idx ON accounting.proforma_advances (proforma_id);
CREATE INDEX IF NOT EXISTS proforma_advances_tenant_idx ON accounting.proforma_advances (tenant_id);

ALTER TABLE accounting.proforma_settings ENABLE ROW LEVEL SECURITY;
ALTER TABLE accounting.proformas ENABLE ROW LEVEL SECURITY;
ALTER TABLE accounting.proforma_advances ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON accounting.proforma_settings, accounting.proformas, accounting.proforma_advances FROM anon, authenticated;

-- ---------- helpers ----------

-- Reading: any member of the company, unless Access denies Accounting
CREATE OR REPLACE FUNCTION accounting.proforma_can_read(p_tenant uuid)
RETURNS void LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = auth.uid()) THEN
    RAISE EXCEPTION 'Not found';
  END IF;
  PERFORM access.check(p_tenant, false, true, 'You cannot see proforma invoices');
END $$;

-- Same checks and rounding as crm.save_quote: net = qty x price less discount, tax per line on the net
CREATE OR REPLACE FUNCTION accounting.proforma_clean_lines(p_tenant uuid, p_lines jsonb)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE item jsonb; clean jsonb := '[]'::jsonb; v_qty numeric; v_price numeric; v_disc numeric; v_net numeric; v_tax numeric;
  v_stock uuid; v_rate uuid; v_pct numeric; v_sub numeric := 0; v_taxsum numeric := 0; v_hs text;
BEGIN
  IF jsonb_typeof(p_lines) IS DISTINCT FROM 'array' OR jsonb_array_length(p_lines) = 0 THEN
    RAISE EXCEPTION 'Add at least one line';
  END IF;
  IF jsonb_array_length(p_lines) > 500 THEN RAISE EXCEPTION 'A proforma can have up to 500 lines'; END IF;
  FOR item IN SELECT value FROM jsonb_array_elements(p_lines) LOOP
    v_qty := nullif(item->>'quantity', '')::numeric;
    v_price := nullif(item->>'unit_price', '')::numeric;
    v_disc := coalesce(nullif(item->>'discount', '')::numeric, 0);
    v_stock := nullif(item->>'item_id', '')::uuid;
    v_rate := nullif(item->>'tax_rate_id', '')::uuid;
    v_hs := nullif(btrim(left(item->>'hs_code', 20)), '');
    IF length(btrim(coalesce(item->>'description', ''))) = 0 OR coalesce(v_qty, 0) <= 0 OR coalesce(v_price, -1) < 0 THEN
      RAISE EXCEPTION 'Each line needs a description, quantity and price';
    END IF;
    IF v_disc < 0 OR v_disc > 100 THEN RAISE EXCEPTION 'A discount must be between 0 and 100'; END IF;
    IF v_stock IS NOT NULL THEN
      IF NOT EXISTS (SELECT 1 FROM inventory.items i WHERE i.id = v_stock AND i.tenant_id = p_tenant) THEN
        RAISE EXCEPTION 'Item not found';
      END IF;
      IF v_qty <> trunc(v_qty) THEN RAISE EXCEPTION 'Stock items need whole quantities'; END IF;
      IF v_hs IS NULL THEN
        SELECT h.code INTO v_hs FROM inventory.items i JOIN inventory.hs_codes h ON h.id = i.hs_code_id WHERE i.id = v_stock;
      END IF;
    END IF;
    v_pct := 0;
    IF v_rate IS NOT NULL THEN
      SELECT t.rate INTO v_pct FROM accounting.tax_rates t WHERE t.id = v_rate AND t.tenant_id = p_tenant;
      IF NOT FOUND THEN RAISE EXCEPTION 'Tax rate not found'; END IF;
    END IF;
    v_net := round(v_qty * v_price * (100 - v_disc) / 100, 2);
    v_tax := round(v_net * v_pct / 100, 2);
    v_sub := v_sub + v_net;
    v_taxsum := v_taxsum + v_tax;
    clean := clean || jsonb_build_object(
      'description', btrim(left(item->>'description', 500)), 'quantity', v_qty, 'unit_price', v_price, 'discount', v_disc,
      'tax_rate_id', v_rate, 'item_id', v_stock, 'net', v_net, 'tax', v_tax,
      'hs_code', v_hs, 'origin', nullif(btrim(left(item->>'origin', 60)), ''), 'unit', nullif(btrim(left(item->>'unit', 20)), ''));
  END LOOP;
  RETURN jsonb_build_object('lines', clean, 'subtotal', v_sub, 'tax', v_taxsum, 'total', v_sub + v_taxsum);
END $$;

CREATE OR REPLACE FUNCTION accounting.proforma_next_number(p_tenant uuid)
RETURNS text LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE n bigint;
BEGIN
  PERFORM pg_advisory_xact_lock(hashtextextended(p_tenant::text, 840));
  SELECT coalesce(max(substring(p.number FROM '^PF-(\d+)$')::bigint), 0) + 1 INTO n FROM accounting.proformas p WHERE p.tenant_id = p_tenant;
  RETURN 'PF-' || lpad(n::text, 4, '0');
END $$;

-- Draft, sent and accepted proformas past their valid until date become expired. Paid ones keep their advance.
CREATE OR REPLACE FUNCTION accounting.proforma_expire(p_tenant uuid)
RETURNS void LANGUAGE sql SECURITY DEFINER SET search_path = '' AS $$
  UPDATE accounting.proformas SET status = 'expired', updated_at = now()
  WHERE tenant_id = p_tenant AND status IN ('draft', 'sent', 'accepted') AND valid_until < current_date;
$$;

-- The status a proforma goes back to when it is no longer paid or expired
CREATE OR REPLACE FUNCTION accounting.proforma_open_status(p accounting.proformas)
RETURNS text LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT CASE
    WHEN EXISTS (SELECT 1 FROM accounting.proforma_advances a WHERE a.proforma_id = p.id AND a.voided_at IS NULL) THEN 'paid'
    WHEN p.valid_until < current_date THEN 'expired'
    WHEN p.accepted_at IS NOT NULL THEN 'accepted'
    WHEN p.sent_at IS NOT NULL THEN 'sent'
    ELSE 'draft' END;
$$;

CREATE OR REPLACE FUNCTION accounting.proforma_json(p accounting.proformas)
RETURNS jsonb LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT to_jsonb(p) - 'tenant_id' || jsonb_build_object(
    'advance_received', coalesce((SELECT sum(a.amount) FROM accounting.proforma_advances a WHERE a.proforma_id = p.id AND a.voided_at IS NULL), 0),
    'advance_due', CASE
      WHEN p.payment_terms = 'advance_100' THEN p.total
      WHEN p.payment_terms = 'advance_part' AND p.advance_percent IS NOT NULL THEN round(p.total * p.advance_percent / 100, 2)
      ELSE 0 END,
    'invoice_number', (SELECT i.invoice_number FROM accounting.invoices i WHERE i.id = p.invoice_id),
    'invoice_status', (SELECT i.status FROM accounting.invoices i WHERE i.id = p.invoice_id),
    'quote_number', (SELECT q.quote_number FROM crm.quotes q WHERE q.id = p.quote_id),
    'order_number', (SELECT 'SO-' || lpad(o.number::text, 4, '0') FROM revenue.orders o WHERE o.id = p.order_id),
    'created_by_name', CASE WHEN p.created_by IS NULL THEN NULL ELSE hr.member_name(p.created_by) END,
    'expiring_soon', p.status IN ('draft', 'sent', 'accepted') AND p.valid_until <= current_date + 7);
$$;

-- ---------- reads ----------

-- The page: stats, every proforma, and what the forms need (customers, tax rates, bank accounts, items, quotes and
-- orders that can become a proforma, members)
CREATE OR REPLACE FUNCTION accounting.proforma_overview(p_tenant uuid)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_role text; st accounting.proforma_settings; v_month date := date_trunc('month', current_date)::date;
BEGIN
  PERFORM accounting.proforma_can_read(p_tenant);
  PERFORM accounting.proforma_expire(p_tenant);
  SELECT role INTO v_role FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = auth.uid();
  SELECT * INTO st FROM accounting.proforma_settings WHERE tenant_id = p_tenant;
  RETURN jsonb_build_object(
    'me', auth.uid(),
    'can_edit', v_role <> 'viewer' OR access.gate(p_tenant, 'accounting.edit') = 'allow',
    'can_manage', v_role IN ('owner', 'admin') OR access.gate(p_tenant, 'accounting.manage') = 'allow',
    'company', (SELECT name FROM public.tenants WHERE id = p_tenant),
    'base_currency', accounting.base_currency(p_tenant),
    'settings', jsonb_build_object(
      'bank_details', coalesce(st.bank_details, (SELECT c.bank_details FROM commerce.settings c WHERE c.tenant_id = p_tenant)),
      'payment_terms', coalesce(st.payment_terms, 'advance_100'), 'incoterm', st.incoterm,
      'country_of_origin', st.country_of_origin, 'validity_days', coalesce(st.validity_days, 30), 'notes', st.notes),
    'stats', jsonb_build_object(
      'total', (SELECT count(*) FROM accounting.proformas p WHERE p.tenant_id = p_tenant),
      'by_status', coalesce((SELECT jsonb_object_agg(s.status, s.n) FROM (SELECT p.status, count(*) n FROM accounting.proformas p
        WHERE p.tenant_id = p_tenant GROUP BY p.status) s), '{}'::jsonb),
      'open_value', coalesce((SELECT jsonb_agg(jsonb_build_object('currency', x.currency, 'total', x.total, 'count', x.n) ORDER BY x.total DESC)
        FROM (SELECT p.currency, sum(p.total) total, count(*) n FROM accounting.proformas p
          WHERE p.tenant_id = p_tenant AND p.status IN ('draft', 'sent', 'accepted', 'paid') GROUP BY p.currency) x), '[]'::jsonb),
      'advances_held', coalesce((SELECT jsonb_agg(jsonb_build_object('currency', x.currency, 'total', x.total) ORDER BY x.total DESC)
        FROM (SELECT p.currency, sum(a.amount) total FROM accounting.proforma_advances a JOIN accounting.proformas p ON p.id = a.proforma_id
          WHERE a.tenant_id = p_tenant AND a.voided_at IS NULL AND a.payment_id IS NULL GROUP BY p.currency) x), '[]'::jsonb),
      'expiring_7_days', (SELECT count(*) FROM accounting.proformas p WHERE p.tenant_id = p_tenant
        AND p.status IN ('draft', 'sent', 'accepted') AND p.valid_until BETWEEN current_date AND current_date + 7),
      'converted_this_month', (SELECT count(*) FROM accounting.proformas p WHERE p.tenant_id = p_tenant
        AND p.status = 'converted' AND p.converted_at >= v_month),
      'conversion_rate', (SELECT CASE WHEN count(*) FILTER (WHERE p.status IN ('converted', 'expired', 'cancelled')) = 0 THEN NULL
        ELSE round(100.0 * count(*) FILTER (WHERE p.status = 'converted') / count(*) FILTER (WHERE p.status IN ('converted', 'expired', 'cancelled')), 0) END
        FROM accounting.proformas p WHERE p.tenant_id = p_tenant)),
    'proformas', coalesce((SELECT jsonb_agg(accounting.proforma_json(p) - 'line_items' - 'bank_details'
        ORDER BY p.issue_date DESC, p.number DESC)
      FROM (SELECT * FROM accounting.proformas WHERE tenant_id = p_tenant ORDER BY issue_date DESC, number DESC LIMIT 2000) p), '[]'::jsonb),
    'customers', coalesce((SELECT jsonb_agg(jsonb_build_object('id', c.id, 'name', c.name, 'email', c.email) ORDER BY lower(c.name))
      FROM accounting.customers c WHERE c.tenant_id = p_tenant AND c.is_active), '[]'::jsonb),
    'tax_rates', coalesce((SELECT jsonb_agg(jsonb_build_object('id', t.id, 'name', t.name, 'rate', t.rate, 'is_active', t.is_active) ORDER BY t.name)
      FROM accounting.tax_rates t WHERE t.tenant_id = p_tenant), '[]'::jsonb),
    'cash_accounts', coalesce((SELECT jsonb_agg(jsonb_build_object('id', a.id, 'name', a.code || ' ' || a.name) ORDER BY a.code)
      FROM accounting.accounts a WHERE a.tenant_id = p_tenant AND a.is_cash AND a.is_active), '[]'::jsonb),
    'items', coalesce((SELECT jsonb_agg(x.j) FROM (SELECT jsonb_build_object('id', i.id, 'sku', i.sku, 'name', i.name, 'price', i.price,
        'unit', i.unit, 'hs_code', h.code) j
      FROM inventory.items i LEFT JOIN inventory.hs_codes h ON h.id = i.hs_code_id
      WHERE i.tenant_id = p_tenant ORDER BY i.name LIMIT 2000) x), '[]'::jsonb),
    'quotes', coalesce((SELECT jsonb_agg(jsonb_build_object('id', q.id, 'number', q.quote_number, 'status', q.status, 'total', q.total,
        'name', coalesce((SELECT co.name FROM crm.companies co WHERE co.id = q.company_id), (SELECT ct.name FROM crm.contacts ct WHERE ct.id = q.contact_id)))
        ORDER BY q.issue_date DESC)
      FROM crm.quotes q WHERE q.tenant_id = p_tenant AND q.status IN ('draft', 'sent', 'accepted')
        AND (q.contact_id IS NOT NULL OR q.company_id IS NOT NULL)
        AND jsonb_typeof(q.line_items) = 'array' AND jsonb_array_length(q.line_items) > 0
        AND (q.invoice_id IS NULL OR EXISTS (SELECT 1 FROM accounting.invoices i WHERE i.id = q.invoice_id AND i.status = 'void'))), '[]'::jsonb),
    'orders', coalesce((SELECT jsonb_agg(jsonb_build_object('id', o.id, 'number', 'SO-' || lpad(o.number::text, 4, '0'), 'total', o.total,
        'currency', o.currency, 'name', c.name) ORDER BY o.order_date DESC)
      FROM revenue.orders o JOIN accounting.customers c ON c.id = o.customer_id
      WHERE o.tenant_id = p_tenant AND o.status = 'open'
        AND jsonb_typeof(o.line_items) = 'array' AND jsonb_array_length(o.line_items) > 0
        AND (o.invoice_id IS NULL OR EXISTS (SELECT 1 FROM accounting.invoices i WHERE i.id = o.invoice_id AND i.status = 'void'))), '[]'::jsonb),
    'people', coalesce((SELECT jsonb_agg(jsonb_build_object('id', m.user_id, 'name', hr.member_name(m.user_id), 'role', m.role,
        'is_me', m.user_id = auth.uid()) ORDER BY hr.member_name(m.user_id))
      FROM public.tenant_members m WHERE m.tenant_id = p_tenant), '[]'::jsonb)
  );
END $$;

-- One proforma with its lines and advances, for the drawer and the printable view
CREATE OR REPLACE FUNCTION accounting.get_proforma(p_tenant uuid, p_id uuid)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE p accounting.proformas;
BEGIN
  PERFORM accounting.proforma_can_read(p_tenant);
  PERFORM accounting.proforma_expire(p_tenant);
  SELECT * INTO p FROM accounting.proformas WHERE id = p_id AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'That proforma was not found'; END IF;
  RETURN accounting.proforma_json(p) || jsonb_build_object(
    'company', (SELECT name FROM public.tenants WHERE id = p_tenant),
    'base_currency', accounting.base_currency(p_tenant),
    'line_items', (SELECT coalesce(jsonb_agg(l || jsonb_build_object('tax_rate', t.name, 'tax_percent', t.rate) ORDER BY n), '[]'::jsonb)
      FROM jsonb_array_elements(p.line_items) WITH ORDINALITY AS x(l, n)
      LEFT JOIN accounting.tax_rates t ON t.id::text = l->>'tax_rate_id'),
    'advances', coalesce((SELECT jsonb_agg(jsonb_build_object('id', a.id, 'received_on', a.received_on, 'amount', a.amount,
        'account', ac.code || ' ' || ac.name, 'exchange_rate', a.exchange_rate, 'reference', a.reference,
        'payment_id', a.payment_id, 'voided_at', a.voided_at, 'void_reason', a.void_reason,
        'by', CASE WHEN a.created_by IS NULL THEN NULL ELSE hr.member_name(a.created_by) END) ORDER BY a.received_on, a.created_at)
      FROM accounting.proforma_advances a JOIN accounting.accounts ac ON ac.id = a.account_id WHERE a.proforma_id = p.id), '[]'::jsonb));
END $$;

-- ---------- writes ----------

-- Create or change a proforma. Not posted. Customer details are copied from the customer record on every save.
CREATE OR REPLACE FUNCTION accounting.save_proforma(p_tenant uuid, p_data jsonb)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_id uuid := nullif(p_data->>'id', '')::uuid; old accounting.proformas; c accounting.customers; st accounting.proforma_settings;
  v_lines jsonb; v_issue date := coalesce(nullif(p_data->>'issue_date', '')::date, current_date); v_valid date;
  v_cur text; v_terms text; v_pct numeric; v_inco text; v_ship text; v_adv numeric; v_new accounting.proformas;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  SELECT * INTO st FROM accounting.proforma_settings WHERE tenant_id = p_tenant;
  IF v_id IS NOT NULL THEN
    SELECT * INTO old FROM accounting.proformas WHERE id = v_id AND tenant_id = p_tenant FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'That proforma was not found'; END IF;
    IF old.status IN ('converted', 'cancelled') THEN RAISE EXCEPTION 'A % proforma cannot be changed', old.status; END IF;
  END IF;

  SELECT * INTO c FROM accounting.customers WHERE id = nullif(p_data->>'customer_id', '')::uuid AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Choose a customer'; END IF;

  v_valid := coalesce(nullif(p_data->>'valid_until', '')::date, v_issue + coalesce(st.validity_days, 30));
  IF v_valid < v_issue THEN RAISE EXCEPTION 'Valid until cannot be before the proforma date'; END IF;
  v_cur := upper(coalesce(nullif(btrim(p_data->>'currency'), ''), accounting.base_currency(p_tenant)));
  IF v_cur !~ '^[A-Z]{3}$' THEN RAISE EXCEPTION 'Enter a three-letter currency code'; END IF;
  v_terms := coalesce(nullif(p_data->>'payment_terms', ''), st.payment_terms, 'advance_100');
  IF v_terms NOT IN ('advance_100', 'advance_part', 'lc_sight', 'lc_usance', 'cad', 'net', 'other') THEN RAISE EXCEPTION 'Choose the payment terms'; END IF;
  v_pct := nullif(p_data->>'advance_percent', '')::numeric;
  IF v_terms = 'advance_part' AND (v_pct IS NULL OR v_pct <= 0 OR v_pct > 100) THEN
    RAISE EXCEPTION 'Enter the advance as a percentage between 1 and 100';
  END IF;
  IF v_terms <> 'advance_part' THEN v_pct := NULL; END IF;
  IF v_terms = 'other' AND nullif(btrim(p_data->>'terms_note'), '') IS NULL THEN RAISE EXCEPTION 'Describe the payment terms'; END IF;
  v_inco := nullif(upper(btrim(p_data->>'incoterm')), '');
  IF v_inco IS NOT NULL AND v_inco NOT IN ('EXW', 'FCA', 'CPT', 'CIP', 'DAP', 'DPU', 'DDP', 'FAS', 'FOB', 'CFR', 'CIF') THEN
    RAISE EXCEPTION 'Choose an Incoterm from the list';
  END IF;
  IF v_inco IS NOT NULL AND nullif(btrim(p_data->>'incoterm_place'), '') IS NULL THEN
    RAISE EXCEPTION 'Add the named place for %, for example the port or town', v_inco;
  END IF;
  v_ship := nullif(p_data->>'shipping_method', '');
  IF v_ship IS NOT NULL AND v_ship NOT IN ('sea', 'air', 'road', 'rail', 'courier', 'multimodal') THEN RAISE EXCEPTION 'Choose how it ships'; END IF;

  v_lines := accounting.proforma_clean_lines(p_tenant, p_data->'line_items');

  IF nullif(p_data->>'quote_id', '') IS NOT NULL
     AND NOT EXISTS (SELECT 1 FROM crm.quotes WHERE id = (p_data->>'quote_id')::uuid AND tenant_id = p_tenant) THEN
    RAISE EXCEPTION 'That quote was not found';
  END IF;
  IF nullif(p_data->>'order_id', '') IS NOT NULL
     AND NOT EXISTS (SELECT 1 FROM revenue.orders WHERE id = (p_data->>'order_id')::uuid AND tenant_id = p_tenant) THEN
    RAISE EXCEPTION 'That order was not found';
  END IF;

  IF v_id IS NULL THEN
    INSERT INTO accounting.proformas (tenant_id, number, customer_id, customer_name, customer_email, customer_address, customer_tax_number,
        issue_date, valid_until, currency, line_items, subtotal, tax_amount, total, payment_terms, advance_percent, terms_note, due_days,
        bank_details, incoterm, incoterm_place, country_of_origin, port_of_loading, port_of_discharge, shipping_method, notes, quote_id, order_id)
      VALUES (p_tenant, accounting.proforma_next_number(p_tenant), c.id, c.name, c.email, c.address, c.tax_number,
        v_issue, v_valid, v_cur, v_lines->'lines', (v_lines->>'subtotal')::numeric, (v_lines->>'tax')::numeric, (v_lines->>'total')::numeric,
        v_terms, v_pct, nullif(btrim(left(p_data->>'terms_note', 1000)), ''), coalesce(nullif(p_data->>'due_days', '')::int, 0),
        coalesce(nullif(btrim(left(p_data->>'bank_details', 2000)), ''), st.bank_details,
          (SELECT cs.bank_details FROM commerce.settings cs WHERE cs.tenant_id = p_tenant)),
        v_inco, CASE WHEN v_inco IS NULL THEN NULL ELSE nullif(btrim(left(p_data->>'incoterm_place', 120)), '') END,
        coalesce(nullif(btrim(left(p_data->>'country_of_origin', 60)), ''), st.country_of_origin),
        nullif(btrim(left(p_data->>'port_of_loading', 120)), ''), nullif(btrim(left(p_data->>'port_of_discharge', 120)), ''),
        v_ship, coalesce(nullif(btrim(left(p_data->>'notes', 2000)), ''), st.notes),
        nullif(p_data->>'quote_id', '')::uuid, nullif(p_data->>'order_id', '')::uuid)
      RETURNING id INTO v_id;
  ELSE
    SELECT coalesce(sum(amount), 0) INTO v_adv FROM accounting.proforma_advances WHERE proforma_id = v_id AND voided_at IS NULL;
    IF (v_lines->>'total')::numeric < v_adv THEN
      RAISE EXCEPTION 'The total cannot be less than the % already received as an advance', v_adv;
    END IF;
    IF v_adv > 0 AND v_cur <> old.currency THEN RAISE EXCEPTION 'The currency cannot change once an advance has been received'; END IF;
    UPDATE accounting.proformas SET customer_id = c.id, customer_name = c.name, customer_email = c.email, customer_address = c.address,
        customer_tax_number = c.tax_number, issue_date = v_issue, valid_until = v_valid, currency = v_cur, line_items = v_lines->'lines',
        subtotal = (v_lines->>'subtotal')::numeric, tax_amount = (v_lines->>'tax')::numeric, total = (v_lines->>'total')::numeric,
        payment_terms = v_terms, advance_percent = v_pct, terms_note = nullif(btrim(left(p_data->>'terms_note', 1000)), ''),
        due_days = coalesce(nullif(p_data->>'due_days', '')::int, 0), bank_details = nullif(btrim(left(p_data->>'bank_details', 2000)), ''),
        incoterm = v_inco, incoterm_place = CASE WHEN v_inco IS NULL THEN NULL ELSE nullif(btrim(left(p_data->>'incoterm_place', 120)), '') END,
        country_of_origin = nullif(btrim(left(p_data->>'country_of_origin', 60)), ''),
        port_of_loading = nullif(btrim(left(p_data->>'port_of_loading', 120)), ''),
        port_of_discharge = nullif(btrim(left(p_data->>'port_of_discharge', 120)), ''),
        shipping_method = v_ship, notes = nullif(btrim(left(p_data->>'notes', 2000)), ''), updated_at = now()
      WHERE id = v_id RETURNING * INTO v_new;
    -- A new valid until date brings an expired proforma back
    IF v_new.status = 'expired' THEN
      UPDATE accounting.proformas SET status = accounting.proforma_open_status(v_new) WHERE id = v_id;
    END IF;
  END IF;
  RETURN v_id;
END $$;

-- A draft from a CRM quote (customer found or made the same way invoicing a quote does)
CREATE OR REPLACE FUNCTION accounting.create_proforma_from_quote(p_tenant uuid, p_quote uuid)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE q crm.quotes; v_customer uuid; st accounting.proforma_settings;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  SELECT * INTO q FROM crm.quotes WHERE id = p_quote AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'That quote was not found'; END IF;
  IF q.status = 'declined' THEN RAISE EXCEPTION 'That quote was declined'; END IF;
  IF q.invoice_id IS NOT NULL AND EXISTS (SELECT 1 FROM accounting.invoices WHERE id = q.invoice_id AND status <> 'void') THEN
    RAISE EXCEPTION 'That quote already has an invoice';
  END IF;
  SELECT * INTO st FROM accounting.proforma_settings WHERE tenant_id = p_tenant;
  v_customer := crm.customer_for_quote(q);
  RETURN accounting.save_proforma(p_tenant, jsonb_build_object(
    'customer_id', v_customer, 'issue_date', current_date,
    'valid_until', greatest(coalesce(q.valid_until, current_date + coalesce(st.validity_days, 30)), current_date),
    'due_days', q.due_days, 'line_items', q.line_items, 'notes', q.notes, 'quote_id', q.id,
    'payment_terms', coalesce(st.payment_terms, 'advance_100'), 'advance_percent', CASE WHEN st.payment_terms = 'advance_part' THEN 50 END));
END $$;

-- A draft from a sales order (Revenue)
CREATE OR REPLACE FUNCTION accounting.create_proforma_from_order(p_tenant uuid, p_order uuid)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE o revenue.orders; st accounting.proforma_settings;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  SELECT * INTO o FROM revenue.orders WHERE id = p_order AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'That order was not found'; END IF;
  IF o.status = 'cancelled' THEN RAISE EXCEPTION 'That order was cancelled'; END IF;
  IF o.invoice_id IS NOT NULL AND EXISTS (SELECT 1 FROM accounting.invoices WHERE id = o.invoice_id AND status <> 'void') THEN
    RAISE EXCEPTION 'That order already has an invoice';
  END IF;
  SELECT * INTO st FROM accounting.proforma_settings WHERE tenant_id = p_tenant;
  RETURN accounting.save_proforma(p_tenant, jsonb_build_object(
    'customer_id', o.customer_id, 'issue_date', current_date, 'valid_until', current_date + coalesce(st.validity_days, 30),
    'currency', o.currency, 'due_days', o.due_days, 'line_items', o.line_items, 'order_id', o.id, 'quote_id', o.quote_id,
    'payment_terms', coalesce(st.payment_terms, 'advance_100'), 'advance_percent', CASE WHEN st.payment_terms = 'advance_part' THEN 50 END));
END $$;

-- Mark sent, mark accepted, or reopen a cancelled one as a draft
CREATE OR REPLACE FUNCTION accounting.set_proforma_status(p_tenant uuid, p_id uuid, p_status text)
RETURNS text LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE p accounting.proformas; v_next text;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  SELECT * INTO p FROM accounting.proformas WHERE id = p_id AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'That proforma was not found'; END IF;
  IF p_status = 'sent' THEN
    IF p.status NOT IN ('draft', 'sent') THEN RAISE EXCEPTION 'Only a draft can be marked as sent'; END IF;
    IF p.valid_until < current_date THEN RAISE EXCEPTION 'This proforma has expired. Change its valid until date first.'; END IF;
    UPDATE accounting.proformas SET status = 'sent', sent_at = coalesce(sent_at, now()), updated_at = now() WHERE id = p.id;
  ELSIF p_status = 'accepted' THEN
    IF p.status NOT IN ('draft', 'sent', 'paid') THEN RAISE EXCEPTION 'Only a draft or sent proforma can be accepted'; END IF;
    IF p.valid_until < current_date AND p.status <> 'paid' THEN RAISE EXCEPTION 'This proforma has expired. Change its valid until date first.'; END IF;
    UPDATE accounting.proformas SET status = CASE WHEN status = 'paid' THEN 'paid' ELSE 'accepted' END,
      sent_at = coalesce(sent_at, now()), accepted_at = coalesce(accepted_at, now()), updated_at = now() WHERE id = p.id;
  ELSIF p_status = 'draft' THEN
    IF p.status <> 'cancelled' THEN RAISE EXCEPTION 'Only a cancelled proforma can be reopened'; END IF;
    UPDATE accounting.proformas SET status = 'draft', cancelled_at = NULL, cancel_reason = NULL, sent_at = NULL, accepted_at = NULL,
      valid_until = greatest(valid_until, current_date), updated_at = now()
      WHERE id = p.id;
  ELSE
    RAISE EXCEPTION 'Choose sent, accepted or draft';
  END IF;
  SELECT status INTO v_next FROM accounting.proformas WHERE id = p.id;
  RETURN v_next;
END $$;

CREATE OR REPLACE FUNCTION accounting.cancel_proforma(p_tenant uuid, p_id uuid, p_reason text)
RETURNS boolean LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE p accounting.proformas;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  SELECT * INTO p FROM accounting.proformas WHERE id = p_id AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'That proforma was not found'; END IF;
  IF p.status IN ('converted', 'cancelled') THEN RAISE EXCEPTION 'A % proforma cannot be cancelled', p.status; END IF;
  IF EXISTS (SELECT 1 FROM accounting.proforma_advances WHERE proforma_id = p.id AND voided_at IS NULL) THEN
    RAISE EXCEPTION 'Void or return the advances first. Money received cannot sit on a cancelled proforma.';
  END IF;
  UPDATE accounting.proformas SET status = 'cancelled', cancelled_at = now(),
    cancel_reason = nullif(btrim(left(p_reason, 500)), ''), updated_at = now() WHERE id = p.id;
  RETURN true;
END $$;

-- Drafts can be deleted by members; cancelled ones by owners and admins. Converted ones stay as the audit trail.
CREATE OR REPLACE FUNCTION accounting.delete_proforma(p_tenant uuid, p_id uuid)
RETURNS boolean LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE p accounting.proformas;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  SELECT * INTO p FROM accounting.proformas WHERE id = p_id AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'That proforma was not found'; END IF;
  IF p.status NOT IN ('draft', 'cancelled', 'expired') OR p.invoice_id IS NOT NULL THEN
    RAISE EXCEPTION 'Only draft, expired or cancelled proformas can be deleted. Cancel it first.';
  END IF;
  IF p.status = 'cancelled' OR p.sent_at IS NOT NULL THEN PERFORM accounting.require_manager(p_tenant); END IF;
  IF EXISTS (SELECT 1 FROM accounting.proforma_advances WHERE proforma_id = p.id AND voided_at IS NULL) THEN
    RAISE EXCEPTION 'Void the advances first';
  END IF;
  DELETE FROM accounting.proformas WHERE id = p.id;
  RETURN true;
END $$;

-- Record money received in advance. Kept off the ledger until the proforma becomes an invoice.
CREATE OR REPLACE FUNCTION accounting.record_proforma_advance(p_tenant uuid, p_id uuid, p_data jsonb)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE p accounting.proformas; v_amt numeric := round(nullif(p_data->>'amount', '')::numeric, 2);
  v_acct uuid := nullif(p_data->>'account_id', '')::uuid; v_date date := coalesce(nullif(p_data->>'received_on', '')::date, current_date);
  v_rate numeric := nullif(p_data->>'exchange_rate', '')::numeric; v_held numeric; v_id uuid;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  SELECT * INTO p FROM accounting.proformas WHERE id = p_id AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'That proforma was not found'; END IF;
  IF p.status IN ('converted', 'cancelled') THEN RAISE EXCEPTION 'A % proforma cannot take an advance', p.status; END IF;
  IF coalesce(v_amt, 0) <= 0 THEN RAISE EXCEPTION 'Enter an amount'; END IF;
  IF v_date > current_date THEN RAISE EXCEPTION 'The date received cannot be in the future'; END IF;
  SELECT coalesce(sum(amount), 0) INTO v_held FROM accounting.proforma_advances WHERE proforma_id = p.id AND voided_at IS NULL;
  IF v_held + v_amt > p.total THEN RAISE EXCEPTION 'That is more than the % still open on this proforma', p.total - v_held; END IF;
  IF NOT EXISTS (SELECT 1 FROM accounting.accounts WHERE id = v_acct AND tenant_id = p_tenant AND is_cash AND is_active) THEN
    RAISE EXCEPTION 'Choose the bank or cash account the money went into';
  END IF;
  IF p.currency = accounting.base_currency(p_tenant) THEN
    v_rate := 1;
  ELSIF coalesce(v_rate, 0) <= 0 THEN
    RAISE EXCEPTION 'Enter the exchange rate on the day the money arrived';
  END IF;
  INSERT INTO accounting.proforma_advances (tenant_id, proforma_id, received_on, amount, account_id, exchange_rate, reference)
    VALUES (p_tenant, p.id, v_date, v_amt, v_acct, v_rate, nullif(btrim(left(p_data->>'reference', 200)), ''))
    RETURNING id INTO v_id;
  UPDATE accounting.proformas SET status = 'paid', sent_at = coalesce(sent_at, now()), updated_at = now() WHERE id = p.id;
  RETURN v_id;
END $$;

-- Undo an advance entered by mistake or returned to the customer. Only before it was applied to the invoice.
CREATE OR REPLACE FUNCTION accounting.void_proforma_advance(p_tenant uuid, p_advance uuid, p_reason text)
RETURNS boolean LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE a accounting.proforma_advances; p accounting.proformas;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  SELECT * INTO a FROM accounting.proforma_advances WHERE id = p_advance AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'That advance was not found'; END IF;
  IF a.voided_at IS NOT NULL THEN RAISE EXCEPTION 'That advance is already void'; END IF;
  IF a.payment_id IS NOT NULL THEN RAISE EXCEPTION 'This advance is now a payment on the invoice. Void it from the invoice.'; END IF;
  IF nullif(btrim(p_reason), '') IS NULL THEN RAISE EXCEPTION 'Give a reason'; END IF;
  UPDATE accounting.proforma_advances SET voided_at = now(), void_reason = btrim(left(p_reason, 500)) WHERE id = a.id;
  SELECT * INTO p FROM accounting.proformas WHERE id = a.proforma_id FOR UPDATE;
  IF p.status = 'paid' THEN
    UPDATE accounting.proformas SET status = accounting.proforma_open_status(p), updated_at = now() WHERE id = p.id;
  END IF;
  RETURN true;
END $$;

-- Turn the proforma into one real invoice. The invoice goes through accounting.issue_invoice_from_lines (the same path
-- as sales orders), so tax, currency, stock and posting all follow the normal invoice rules. Advances are then applied
-- with accounting.record_payment. Returns the invoice id and number.
CREATE OR REPLACE FUNCTION accounting.convert_proforma(p_tenant uuid, p_id uuid, p_data jsonb DEFAULT '{}'::jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE p accounting.proformas; q crm.quotes; o revenue.orders; a accounting.proforma_advances;
  v_date date := coalesce(nullif(p_data->>'invoice_date', '')::date, current_date); v_due date;
  v_send boolean := coalesce((p_data->>'send')::boolean, true); v_rate numeric := nullif(p_data->>'exchange_rate', '')::numeric;
  v_adv numeric; v_lines jsonb; v_inv uuid; v_amount numeric; v_number text; v_lock date; v_pay uuid; v_applied numeric := 0; v_desc text;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  SELECT * INTO p FROM accounting.proformas WHERE id = p_id AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'That proforma was not found'; END IF;
  IF p.status = 'converted' OR p.invoice_id IS NOT NULL THEN RAISE EXCEPTION 'This proforma is already an invoice'; END IF;
  IF p.status = 'cancelled' THEN RAISE EXCEPTION 'A cancelled proforma cannot become an invoice. Reopen it first.'; END IF;

  IF p.order_id IS NOT NULL THEN
    SELECT * INTO o FROM revenue.orders WHERE id = p.order_id FOR UPDATE;
    IF o.status = 'cancelled' THEN RAISE EXCEPTION 'The sales order was cancelled'; END IF;
    IF o.invoice_id IS NOT NULL AND EXISTS (SELECT 1 FROM accounting.invoices WHERE id = o.invoice_id AND status <> 'void') THEN
      RAISE EXCEPTION 'The sales order already has an invoice';
    END IF;
    IF EXISTS (SELECT 1 FROM revenue.deliveries WHERE order_id = o.id AND status <> 'cancelled') THEN
      RAISE EXCEPTION 'The sales order is being delivered in parts. Invoice each delivery note from Fulfilment.';
    END IF;
  END IF;
  IF p.quote_id IS NOT NULL THEN
    SELECT * INTO q FROM crm.quotes WHERE id = p.quote_id FOR UPDATE;
    IF q.invoice_id IS NOT NULL AND EXISTS (SELECT 1 FROM accounting.invoices WHERE id = q.invoice_id AND status <> 'void') THEN
      RAISE EXCEPTION 'The quote already has an invoice';
    END IF;
  END IF;

  SELECT coalesce(sum(amount), 0) INTO v_adv FROM accounting.proforma_advances WHERE proforma_id = p.id AND voided_at IS NULL;
  IF v_adv > 0 THEN v_send := true; END IF;   -- money can only be applied to a posted invoice
  v_due := coalesce(nullif(p_data->>'due_date', '')::date, v_date + p.due_days);
  IF v_due < v_date THEN RAISE EXCEPTION 'The due date cannot be before the invoice date'; END IF;

  -- Same line conversion as revenue.invoice_order: a discount is folded into the unit price
  SELECT jsonb_agg(jsonb_strip_nulls(jsonb_build_object(
      'description', l->>'description',
      'quantity', (l->>'quantity')::numeric,
      'unit_price', CASE WHEN coalesce((l->>'discount')::numeric, 0) = 0 THEN (l->>'unit_price')::numeric
        ELSE round((l->>'net')::numeric / (l->>'quantity')::numeric, 10) END,
      'tax_rate_id', nullif(l->>'tax_rate_id', ''),
      'item_id', nullif(l->>'item_id', ''))) ORDER BY n)
    INTO v_lines FROM jsonb_array_elements(p.line_items) WITH ORDINALITY AS x(l, n);

  v_desc := 'From proforma ' || p.number
    || CASE WHEN p.incoterm IS NOT NULL THEN '. ' || p.incoterm || ' ' || coalesce(p.incoterm_place, '') ELSE '' END
    || CASE WHEN p.country_of_origin IS NOT NULL THEN '. Origin ' || p.country_of_origin ELSE '' END;

  v_inv := accounting.issue_invoice_from_lines(p_tenant, p.customer_id, v_date, v_due, p.currency, v_rate, NULL, v_lines, v_desc, v_send);
  SELECT amount, invoice_number INTO v_amount, v_number FROM accounting.invoices WHERE id = v_inv;
  IF v_amount <> p.total THEN
    RAISE EXCEPTION 'The invoice total % does not match the proforma total %', v_amount, p.total;
  END IF;

  UPDATE accounting.proformas SET invoice_id = v_inv, status = 'converted', converted_at = now(), updated_at = now() WHERE id = p.id;
  IF o.id IS NOT NULL THEN UPDATE revenue.orders SET invoice_id = v_inv, status = 'invoiced' WHERE id = o.id; END IF;
  IF q.id IS NOT NULL THEN
    UPDATE crm.quotes SET invoice_id = v_inv, updated_at = now() WHERE id = q.id;
    INSERT INTO crm.activities (tenant_id, kind, subject, deal_id, contact_id, company_id)
      VALUES (p_tenant, 'note', 'Invoice ' || v_number || ' from proforma ' || p.number, q.deal_id, q.contact_id, q.company_id);
  END IF;

  -- Each advance becomes a normal payment on the invoice, dated when the money arrived (or the first open day after a lock)
  SELECT lock_date INTO v_lock FROM accounting.settings WHERE tenant_id = p_tenant;
  FOR a IN SELECT * FROM accounting.proforma_advances WHERE proforma_id = p.id AND voided_at IS NULL ORDER BY received_on, created_at LOOP
    v_pay := accounting.record_payment(p_tenant, v_inv, NULL, a.account_id,
      CASE WHEN v_lock IS NOT NULL AND a.received_on <= v_lock THEN v_lock + 1 ELSE a.received_on END,
      a.amount, left('Advance on ' || p.number || coalesce(' ' || a.reference, ''), 200),
      CASE WHEN a.exchange_rate = 1 THEN NULL ELSE a.exchange_rate END);
    UPDATE accounting.proforma_advances SET payment_id = v_pay WHERE id = a.id;
    v_applied := v_applied + a.amount;
  END LOOP;

  RETURN jsonb_build_object('invoice_id', v_inv, 'invoice_number', v_number, 'advance_applied', v_applied, 'sent', v_send);
END $$;

CREATE OR REPLACE FUNCTION accounting.save_proforma_settings(p_tenant uuid, p_data jsonb)
RETURNS boolean LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_terms text := coalesce(nullif(p_data->>'payment_terms', ''), 'advance_100'); v_inco text := nullif(upper(btrim(p_data->>'incoterm')), '');
  v_days int := coalesce(nullif(p_data->>'validity_days', '')::int, 30);
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF v_terms NOT IN ('advance_100', 'advance_part', 'lc_sight', 'lc_usance', 'cad', 'net', 'other') THEN RAISE EXCEPTION 'Choose the payment terms'; END IF;
  IF v_inco IS NOT NULL AND v_inco NOT IN ('EXW', 'FCA', 'CPT', 'CIP', 'DAP', 'DPU', 'DDP', 'FAS', 'FOB', 'CFR', 'CIF') THEN
    RAISE EXCEPTION 'Choose an Incoterm from the list';
  END IF;
  IF v_days NOT BETWEEN 1 AND 365 THEN RAISE EXCEPTION 'Validity must be between 1 and 365 days'; END IF;
  INSERT INTO accounting.proforma_settings (tenant_id, bank_details, payment_terms, incoterm, country_of_origin, validity_days, notes, updated_at)
    VALUES (p_tenant, nullif(btrim(left(p_data->>'bank_details', 2000)), ''), v_terms, v_inco,
      nullif(btrim(left(p_data->>'country_of_origin', 60)), ''), v_days, nullif(btrim(left(p_data->>'notes', 2000)), ''), now())
    ON CONFLICT (tenant_id) DO UPDATE SET bank_details = EXCLUDED.bank_details, payment_terms = EXCLUDED.payment_terms,
      incoterm = EXCLUDED.incoterm, country_of_origin = EXCLUDED.country_of_origin, validity_days = EXCLUDED.validity_days,
      notes = EXCLUDED.notes, updated_at = now();
  RETURN true;
END $$;

REVOKE ALL ON FUNCTION accounting.proforma_can_read(uuid), accounting.proforma_clean_lines(uuid, jsonb),
  accounting.proforma_next_number(uuid), accounting.proforma_expire(uuid), accounting.proforma_open_status(accounting.proformas),
  accounting.proforma_json(accounting.proformas)
  FROM public, anon, authenticated;
REVOKE ALL ON FUNCTION accounting.proforma_overview(uuid), accounting.get_proforma(uuid, uuid), accounting.save_proforma(uuid, jsonb),
  accounting.create_proforma_from_quote(uuid, uuid), accounting.create_proforma_from_order(uuid, uuid),
  accounting.set_proforma_status(uuid, uuid, text), accounting.cancel_proforma(uuid, uuid, text), accounting.delete_proforma(uuid, uuid),
  accounting.record_proforma_advance(uuid, uuid, jsonb), accounting.void_proforma_advance(uuid, uuid, text),
  accounting.convert_proforma(uuid, uuid, jsonb), accounting.save_proforma_settings(uuid, jsonb)
  FROM public, anon;
GRANT EXECUTE ON FUNCTION accounting.proforma_overview(uuid), accounting.get_proforma(uuid, uuid), accounting.save_proforma(uuid, jsonb),
  accounting.create_proforma_from_quote(uuid, uuid), accounting.create_proforma_from_order(uuid, uuid),
  accounting.set_proforma_status(uuid, uuid, text), accounting.cancel_proforma(uuid, uuid, text), accounting.delete_proforma(uuid, uuid),
  accounting.record_proforma_advance(uuid, uuid, jsonb), accounting.void_proforma_advance(uuid, uuid, text),
  accounting.convert_proforma(uuid, uuid, jsonb), accounting.save_proforma_settings(uuid, jsonb)
  TO authenticated;
