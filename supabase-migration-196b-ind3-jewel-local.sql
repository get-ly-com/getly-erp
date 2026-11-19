-- 196b: New sectors, round 3
--   Jewellery and gold trading: daily metal rates, priced pieces, register sale at today's rate,
--     old gold buy-back and exchange, metal stock in grams, karigar job work with wastage
--   Parking: lots, tariffs, QR tickets, monthly passes, occupancy
--   Car wash: packages, queue board, punch cards and memberships
--   Funeral services: packages, cases, arrangements checklist, invoicing
--   Security guards: sites, guard shifts, patrol checkpoints by QR, incidents, billing per guard-hour
-- Money posts through accounting.issue_invoice_from_lines, accounting.record_payment and accounting.insert_entry.
-- Additive only.

-- =============================================================================================
-- Shared helpers
-- =============================================================================================
-- Any member who can read
CREATE OR REPLACE FUNCTION commerce.ind3_reader(p_tenant uuid) RETURNS text
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE r text;
BEGIN
  SELECT role INTO r FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = auth.uid();
  IF r IS NULL THEN RAISE EXCEPTION 'Not found'; END IF;
  RETURN r;
END $$;

-- A member who can change things (viewers cannot; the Access gate applies)
CREATE OR REPLACE FUNCTION commerce.ind3_staff(p_tenant uuid) RETURNS text
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM accounting.require_member(p_tenant);
  RETURN commerce.ind3_reader(p_tenant);
END $$;

CREATE OR REPLACE FUNCTION commerce.ind3_manager(p_tenant uuid) RETURNS text
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE r text := commerce.ind3_staff(p_tenant);
BEGIN
  IF r NOT IN ('owner','admin') THEN RAISE EXCEPTION 'Only an owner or admin can change this'; END IF;
  RETURN r;
END $$;

-- Find a customer by phone, else by name, else add them
CREATE OR REPLACE FUNCTION commerce.ind3_customer(p_tenant uuid, p_name text, p_phone text DEFAULT NULL, p_email text DEFAULT NULL)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v uuid; n text := coalesce(nullif(btrim(p_name), ''), 'Walk-in customer'); ph text := nullif(btrim(p_phone), '');
BEGIN
  IF ph IS NOT NULL THEN
    SELECT id INTO v FROM accounting.customers WHERE tenant_id = p_tenant AND is_active AND phone = ph ORDER BY created_at LIMIT 1;
  END IF;
  IF v IS NULL THEN
    SELECT id INTO v FROM accounting.customers WHERE tenant_id = p_tenant AND is_active AND lower(name) = lower(n)
      AND (ph IS NULL OR phone IS NULL) ORDER BY created_at LIMIT 1;
  END IF;
  IF v IS NULL THEN
    INSERT INTO accounting.customers (tenant_id, name, phone, email) VALUES (p_tenant, n, ph, nullif(btrim(p_email), '')) RETURNING id INTO v;
  END IF;
  RETURN v;
END $$;

-- One invoice for the lines; when a payment method is given it is paid in full into that method's account
-- (the same cash, card and bank accounts the shop register uses). Without a method it stays on account.
CREATE OR REPLACE FUNCTION commerce.ind3_bill(p_tenant uuid, p_customer uuid, p_lines jsonb, p_description text, p_method text, p_reference text DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE inv uuid; i accounting.invoices;
BEGIN
  IF p_lines IS NULL OR jsonb_array_length(p_lines) = 0 THEN RAISE EXCEPTION 'There is nothing to charge'; END IF;
  IF p_method IS NOT NULL AND p_method NOT IN ('cash','card','bank') THEN RAISE EXCEPTION 'Choose cash, card or bank'; END IF;
  inv := accounting.issue_invoice_from_lines(p_tenant, p_customer, current_date, current_date, NULL, NULL, NULL, p_lines, left(p_description, 500), true);
  SELECT * INTO i FROM accounting.invoices WHERE id = inv;
  IF p_method IS NOT NULL AND i.amount > 0 THEN
    PERFORM accounting.record_payment(p_tenant, inv, NULL, commerce.account_for(p_tenant, p_method), current_date, i.amount,
      coalesce(nullif(btrim(p_reference), ''), initcap(p_method) || ' for ' || i.invoice_number), NULL);
  END IF;
  RETURN jsonb_build_object('invoice_id', i.id, 'invoice_number', i.invoice_number, 'amount', i.amount, 'paid', p_method IS NOT NULL);
END $$;

CREATE OR REPLACE FUNCTION commerce.ind3_code(p_len int DEFAULT 8) RETURNS text
LANGUAGE sql VOLATILE SET search_path = '' AS $$
  SELECT string_agg(substr('ABCDEFGHJKLMNPQRSTUVWXYZ23456789', 1 + floor(random() * 32)::int, 1), '') FROM generate_series(1, p_len);
$$;

CREATE OR REPLACE FUNCTION commerce.ind3_currency(p_tenant uuid) RETURNS text
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$ SELECT accounting.base_currency(p_tenant) $$;

-- =============================================================================================
-- Jewellery and gold
-- =============================================================================================
CREATE TABLE IF NOT EXISTS commerce.jw_settings (
  tenant_id uuid PRIMARY KEY REFERENCES public.tenants(id),
  buyback_deduction_pct numeric(6,3) NOT NULL DEFAULT 0 CHECK (buyback_deduction_pct BETWEEN 0 AND 100),
  karigar_wastage_pct numeric(6,3) NOT NULL DEFAULT 0 CHECK (karigar_wastage_pct BETWEEN 0 AND 100),
  updated_at timestamptz NOT NULL DEFAULT now()
);
CREATE TABLE IF NOT EXISTS commerce.jw_rates (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id),
  rate_date date NOT NULL DEFAULT current_date,
  metal text NOT NULL CHECK (metal IN ('gold','silver','platinum')),
  karat text NOT NULL CHECK (length(karat) BETWEEN 1 AND 20),
  purity numeric(6,4) NOT NULL CHECK (purity > 0 AND purity <= 1),
  sell_rate numeric(14,4) NOT NULL CHECK (sell_rate > 0),
  buy_rate numeric(14,4) NOT NULL CHECK (buy_rate > 0),
  created_by uuid,
  created_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (tenant_id, rate_date, metal, karat)
);
CREATE TABLE IF NOT EXISTS commerce.jw_items (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id),
  tag text NOT NULL,
  name text NOT NULL,
  metal text NOT NULL CHECK (metal IN ('gold','silver','platinum')),
  karat text NOT NULL,
  gross_weight numeric(12,3) NOT NULL CHECK (gross_weight > 0),
  net_weight numeric(12,3) NOT NULL CHECK (net_weight > 0),
  making_kind text NOT NULL DEFAULT 'per_gram' CHECK (making_kind IN ('per_gram','fixed','percent')),
  making_value numeric(14,4) NOT NULL DEFAULT 0 CHECK (making_value >= 0),
  stone_value numeric(14,2) NOT NULL DEFAULT 0 CHECK (stone_value >= 0),
  cost_value numeric(14,2) NOT NULL DEFAULT 0 CHECK (cost_value >= 0),
  status text NOT NULL DEFAULT 'in_stock' CHECK (status IN ('in_stock','sold')),
  karigar_job_id uuid,
  invoice_id uuid,
  sold_price numeric(14,2),
  sold_at timestamptz,
  created_by uuid,
  created_at timestamptz NOT NULL DEFAULT now(),
  CHECK (net_weight <= gross_weight),
  UNIQUE (tenant_id, tag)
);
CREATE TABLE IF NOT EXISTS commerce.jw_metal_moves (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id),
  metal text NOT NULL,
  karat text NOT NULL,
  grams numeric(12,3) NOT NULL CHECK (grams <> 0),
  kind text NOT NULL CHECK (kind IN ('opening','purchase','buyback','karigar_issue','karigar_return','adjust')),
  ref_id uuid,
  note text,
  created_by uuid,
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS jw_metal_moves_idx ON commerce.jw_metal_moves (tenant_id, metal, karat);
CREATE TABLE IF NOT EXISTS commerce.jw_buybacks (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id),
  number int NOT NULL,
  customer_id uuid REFERENCES accounting.customers(id),
  metal text NOT NULL,
  karat text NOT NULL,
  gross_weight numeric(12,3) NOT NULL CHECK (gross_weight > 0),
  purity_pct numeric(6,3) NOT NULL CHECK (purity_pct > 0 AND purity_pct <= 100),
  fine_weight numeric(12,3) NOT NULL,
  pure_rate numeric(14,4) NOT NULL,
  deduction_pct numeric(6,3) NOT NULL,
  value numeric(14,2) NOT NULL,
  mode text NOT NULL CHECK (mode IN ('cash','exchange')),
  method text NOT NULL,
  sale_invoice_id uuid,
  entry_id uuid,
  created_by uuid,
  created_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (tenant_id, number)
);
CREATE TABLE IF NOT EXISTS commerce.jw_karigar_jobs (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id),
  number int NOT NULL,
  vendor_id uuid NOT NULL REFERENCES accounting.vendors(id),
  metal text NOT NULL,
  karat text NOT NULL,
  issued_grams numeric(12,3) NOT NULL CHECK (issued_grams > 0),
  issue_rate numeric(14,4) NOT NULL DEFAULT 0,
  allowed_wastage_pct numeric(6,3) NOT NULL DEFAULT 0,
  work text,
  due_date date,
  status text NOT NULL DEFAULT 'issued' CHECK (status IN ('issued','received')),
  pieces_grams numeric(12,3),
  returned_grams numeric(12,3),
  wastage_grams numeric(12,3),
  labour_amount numeric(14,2),
  bill_id uuid,
  issued_by uuid,
  issued_at timestamptz NOT NULL DEFAULT now(),
  received_by uuid,
  received_at timestamptz,
  UNIQUE (tenant_id, number)
);

ALTER TABLE commerce.jw_settings ENABLE ROW LEVEL SECURITY;
ALTER TABLE commerce.jw_rates ENABLE ROW LEVEL SECURITY;
ALTER TABLE commerce.jw_items ENABLE ROW LEVEL SECURITY;
ALTER TABLE commerce.jw_metal_moves ENABLE ROW LEVEL SECURITY;
ALTER TABLE commerce.jw_buybacks ENABLE ROW LEVEL SECURITY;
ALTER TABLE commerce.jw_karigar_jobs ENABLE ROW LEVEL SECURITY;

-- Today's rate row for a metal and karat
CREATE OR REPLACE FUNCTION commerce.jw_rate(p_tenant uuid, p_metal text, p_karat text) RETURNS commerce.jw_rates
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE r commerce.jw_rates;
BEGIN
  SELECT * INTO r FROM commerce.jw_rates WHERE tenant_id = p_tenant AND rate_date = current_date AND metal = p_metal AND karat = p_karat;
  IF NOT FOUND THEN RAISE EXCEPTION 'Enter today''s rate for % % first', p_karat, p_metal; END IF;
  RETURN r;
END $$;

-- Price of a piece at a rate: net weight x rate + making + stones
CREATE OR REPLACE FUNCTION commerce.jw_price(i commerce.jw_items, p_rate numeric) RETURNS jsonb
LANGUAGE sql IMMUTABLE SET search_path = '' AS $$
  SELECT jsonb_build_object('metal_value', round(i.net_weight * p_rate, 2),
    'making', round(CASE i.making_kind WHEN 'per_gram' THEN i.net_weight * i.making_value WHEN 'fixed' THEN i.making_value
                    ELSE i.net_weight * p_rate * i.making_value / 100 END, 2),
    'stones', i.stone_value,
    'total', round(i.net_weight * p_rate, 2) + round(CASE i.making_kind WHEN 'per_gram' THEN i.net_weight * i.making_value WHEN 'fixed' THEN i.making_value
                    ELSE i.net_weight * p_rate * i.making_value / 100 END, 2) + i.stone_value)
$$;

CREATE OR REPLACE FUNCTION commerce.jw_overview(p_tenant uuid) RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE r text := commerce.ind3_reader(p_tenant); s commerce.jw_settings;
BEGIN
  SELECT * INTO s FROM commerce.jw_settings WHERE tenant_id = p_tenant;
  RETURN jsonb_build_object(
    'today', current_date, 'currency', commerce.ind3_currency(p_tenant), 'role', r,
    'can_manage', r IN ('owner','admin'),
    'settings', jsonb_build_object('buyback_deduction_pct', coalesce(s.buyback_deduction_pct, 0), 'karigar_wastage_pct', coalesce(s.karigar_wastage_pct, 0)),
    'rates', coalesce((SELECT jsonb_agg(to_jsonb(x) ORDER BY x.metal, x.purity DESC) FROM commerce.jw_rates x WHERE x.tenant_id = p_tenant AND x.rate_date = current_date), '[]'),
    'last_rates', coalesce((SELECT jsonb_agg(to_jsonb(x) ORDER BY x.metal, x.purity DESC) FROM commerce.jw_rates x WHERE x.tenant_id = p_tenant
        AND x.rate_date = (SELECT max(rate_date) FROM commerce.jw_rates WHERE tenant_id = p_tenant AND rate_date < current_date)), '[]'),
    'items', coalesce((SELECT jsonb_agg(to_jsonb(i) || jsonb_build_object('price',
        (SELECT commerce.jw_price(i, x.sell_rate) FROM commerce.jw_rates x WHERE x.tenant_id = p_tenant AND x.rate_date = current_date AND x.metal = i.metal AND x.karat = i.karat))
        ORDER BY i.status, i.created_at DESC)
      FROM (SELECT * FROM commerce.jw_items WHERE tenant_id = p_tenant ORDER BY status, created_at DESC LIMIT 1000) i), '[]'),
    'metal', coalesce((SELECT jsonb_agg(jsonb_build_object('metal', m.metal, 'karat', m.karat, 'loose', m.g,
        'in_pieces', (SELECT coalesce(sum(net_weight), 0) FROM commerce.jw_items WHERE tenant_id = p_tenant AND status = 'in_stock' AND metal = m.metal AND karat = m.karat),
        'with_karigar', (SELECT coalesce(sum(issued_grams), 0) FROM commerce.jw_karigar_jobs WHERE tenant_id = p_tenant AND status = 'issued' AND metal = m.metal AND karat = m.karat))
        ORDER BY m.metal, m.karat)
      FROM (SELECT metal, karat, sum(grams) g FROM commerce.jw_metal_moves WHERE tenant_id = p_tenant GROUP BY 1,2
            UNION SELECT metal, karat, 0 FROM commerce.jw_items WHERE tenant_id = p_tenant AND status = 'in_stock'
              AND (metal, karat) NOT IN (SELECT metal, karat FROM commerce.jw_metal_moves WHERE tenant_id = p_tenant)
            GROUP BY 1,2) m), '[]'),
    'buybacks', coalesce((SELECT jsonb_agg(to_jsonb(b) || jsonb_build_object('customer', c.name) ORDER BY b.created_at DESC)
      FROM (SELECT * FROM commerce.jw_buybacks WHERE tenant_id = p_tenant ORDER BY created_at DESC LIMIT 100) b
      LEFT JOIN accounting.customers c ON c.id = b.customer_id), '[]'),
    'jobs', coalesce((SELECT jsonb_agg(to_jsonb(j) || jsonb_build_object('karigar', v.name) ORDER BY j.status, j.issued_at DESC)
      FROM (SELECT * FROM commerce.jw_karigar_jobs WHERE tenant_id = p_tenant ORDER BY status, issued_at DESC LIMIT 200) j
      JOIN accounting.vendors v ON v.id = j.vendor_id), '[]'),
    'karigars', coalesce((SELECT jsonb_agg(jsonb_build_object('id', id, 'name', name) ORDER BY name) FROM accounting.vendors WHERE tenant_id = p_tenant AND is_active), '[]'));
END $$;

CREATE OR REPLACE FUNCTION commerce.jw_settings_save(p_tenant uuid, p_buyback_deduction_pct numeric, p_karigar_wastage_pct numeric)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM commerce.ind3_manager(p_tenant);
  INSERT INTO commerce.jw_settings (tenant_id, buyback_deduction_pct, karigar_wastage_pct)
    VALUES (p_tenant, coalesce(p_buyback_deduction_pct, 0), coalesce(p_karigar_wastage_pct, 0))
  ON CONFLICT (tenant_id) DO UPDATE SET buyback_deduction_pct = EXCLUDED.buyback_deduction_pct, karigar_wastage_pct = EXCLUDED.karigar_wastage_pct, updated_at = now();
END $$;

-- p_rates: [{metal, karat, purity (0-1 or percent), sell_rate, buy_rate}] for today
CREATE OR REPLACE FUNCTION commerce.jw_rates_save(p_tenant uuid, p_rates jsonb)
RETURNS int LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE x jsonb; n int := 0; pur numeric;
BEGIN
  PERFORM commerce.ind3_manager(p_tenant);
  FOR x IN SELECT * FROM jsonb_array_elements(coalesce(p_rates, '[]')) LOOP
    pur := (x->>'purity')::numeric;
    IF pur > 1 THEN pur := pur / 100; END IF;
    IF coalesce(nullif(btrim(x->>'karat'), ''), '') = '' THEN RAISE EXCEPTION 'Each rate needs a karat or fineness, like 22K or 925'; END IF;
    IF (x->>'sell_rate')::numeric < (x->>'buy_rate')::numeric THEN RAISE EXCEPTION 'The buying rate for % is above the selling rate', x->>'karat'; END IF;
    INSERT INTO commerce.jw_rates (tenant_id, rate_date, metal, karat, purity, sell_rate, buy_rate, created_by)
      VALUES (p_tenant, current_date, x->>'metal', upper(btrim(x->>'karat')), pur, (x->>'sell_rate')::numeric, (x->>'buy_rate')::numeric, auth.uid())
    ON CONFLICT (tenant_id, rate_date, metal, karat) DO UPDATE SET purity = EXCLUDED.purity, sell_rate = EXCLUDED.sell_rate, buy_rate = EXCLUDED.buy_rate, created_by = auth.uid(), created_at = now();
    n := n + 1;
  END LOOP;
  IF n = 0 THEN RAISE EXCEPTION 'Enter at least one rate'; END IF;
  RETURN n;
END $$;

-- Add a piece to stock (bought finished pieces; the purchase itself is a bill in Accounting)
CREATE OR REPLACE FUNCTION commerce.jw_item_save(p_tenant uuid, p_id uuid, p_data jsonb)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v uuid; t text := upper(nullif(btrim(p_data->>'tag'), ''));
BEGIN
  PERFORM commerce.ind3_staff(p_tenant);
  IF coalesce(btrim(p_data->>'name'), '') = '' THEN RAISE EXCEPTION 'Give the piece a name'; END IF;
  IF t IS NULL THEN t := 'J' || commerce.ind3_code(6); END IF;
  IF p_id IS NULL THEN
    INSERT INTO commerce.jw_items (tenant_id, tag, name, metal, karat, gross_weight, net_weight, making_kind, making_value, stone_value, cost_value, created_by)
    VALUES (p_tenant, t, btrim(p_data->>'name'), p_data->>'metal', upper(btrim(p_data->>'karat')), (p_data->>'gross_weight')::numeric,
      coalesce(nullif(p_data->>'net_weight', '')::numeric, (p_data->>'gross_weight')::numeric), coalesce(p_data->>'making_kind', 'per_gram'),
      coalesce(nullif(p_data->>'making_value', '')::numeric, 0), coalesce(nullif(p_data->>'stone_value', '')::numeric, 0),
      coalesce(nullif(p_data->>'cost_value', '')::numeric, 0), auth.uid())
    RETURNING id INTO v;
  ELSE
    UPDATE commerce.jw_items SET name = btrim(p_data->>'name'), gross_weight = (p_data->>'gross_weight')::numeric,
      net_weight = coalesce(nullif(p_data->>'net_weight', '')::numeric, (p_data->>'gross_weight')::numeric),
      making_kind = coalesce(p_data->>'making_kind', making_kind), making_value = coalesce(nullif(p_data->>'making_value', '')::numeric, 0),
      stone_value = coalesce(nullif(p_data->>'stone_value', '')::numeric, 0)
    WHERE id = p_id AND tenant_id = p_tenant AND status = 'in_stock' RETURNING id INTO v;
    IF v IS NULL THEN RAISE EXCEPTION 'Only pieces still in stock can be changed'; END IF;
  END IF;
  RETURN v;
END $$;

-- Loose metal in or out by hand (opening stock, bars bought, corrections). Managers only.
CREATE OR REPLACE FUNCTION commerce.jw_metal_adjust(p_tenant uuid, p_metal text, p_karat text, p_grams numeric, p_kind text, p_note text)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM commerce.ind3_manager(p_tenant);
  IF p_kind NOT IN ('opening','purchase','adjust') THEN RAISE EXCEPTION 'Choose opening stock, purchase or correction'; END IF;
  IF coalesce(p_grams, 0) = 0 THEN RAISE EXCEPTION 'Enter the grams'; END IF;
  IF p_kind <> 'adjust' AND p_grams < 0 THEN RAISE EXCEPTION 'Use a correction to take metal out'; END IF;
  IF (SELECT coalesce(sum(grams), 0) FROM commerce.jw_metal_moves WHERE tenant_id = p_tenant AND metal = p_metal AND karat = upper(btrim(p_karat))) + p_grams < 0 THEN
    RAISE EXCEPTION 'That would take out more % than you hold', p_metal;
  END IF;
  INSERT INTO commerce.jw_metal_moves (tenant_id, metal, karat, grams, kind, note, created_by)
    VALUES (p_tenant, p_metal, upper(btrim(p_karat)), round(p_grams, 3), p_kind, nullif(btrim(p_note), ''), auth.uid());
END $$;

-- Old gold value: weight x tested purity x today's buying rate per pure gram, less the shop's deduction
CREATE OR REPLACE FUNCTION commerce.jw_buyback_quote(p_tenant uuid, p_metal text, p_gross numeric, p_purity_pct numeric)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE best commerce.jw_rates; ded numeric; fine numeric; pr numeric;
BEGIN
  PERFORM commerce.ind3_reader(p_tenant);
  IF coalesce(p_gross, 0) <= 0 THEN RAISE EXCEPTION 'Enter the weight in grams'; END IF;
  IF coalesce(p_purity_pct, 0) <= 0 OR p_purity_pct > 100 THEN RAISE EXCEPTION 'Enter the tested purity as a percent, like 91.6'; END IF;
  SELECT * INTO best FROM commerce.jw_rates WHERE tenant_id = p_tenant AND rate_date = current_date AND metal = p_metal ORDER BY purity DESC LIMIT 1;
  IF NOT FOUND THEN RAISE EXCEPTION 'Enter today''s % rates first', p_metal; END IF;
  SELECT coalesce(buyback_deduction_pct, 0) INTO ded FROM commerce.jw_settings WHERE tenant_id = p_tenant;
  ded := coalesce(ded, 0);
  fine := round(p_gross * p_purity_pct / 100, 3);
  pr := round(best.buy_rate / best.purity, 4);
  RETURN jsonb_build_object('fine_weight', fine, 'pure_rate', pr, 'deduction_pct', ded,
    'value', round(fine * pr * (1 - ded / 100), 2), 'based_on', best.karat);
END $$;

CREATE OR REPLACE FUNCTION commerce.jw_buyback_write(p_tenant uuid, p_customer uuid, p_metal text, p_karat text, p_gross numeric, p_purity_pct numeric, p_mode text, p_method text, p_invoice uuid)
RETURNS commerce.jw_buybacks LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE q jsonb := commerce.jw_buyback_quote(p_tenant, p_metal, p_gross, p_purity_pct); b commerce.jw_buybacks; acct uuid; num int; je uuid;
BEGIN
  IF p_method NOT IN ('cash','card','bank') THEN RAISE EXCEPTION 'Choose how the money went out: cash or bank'; END IF;
  acct := commerce.account_for(p_tenant, p_method);
  PERFORM pg_advisory_xact_lock(hashtext('jw_buyback' || p_tenant::text));
  SELECT coalesce(max(number), 0) + 1 INTO num FROM commerce.jw_buybacks WHERE tenant_id = p_tenant;
  INSERT INTO commerce.jw_buybacks (tenant_id, number, customer_id, metal, karat, gross_weight, purity_pct, fine_weight, pure_rate, deduction_pct, value, mode, method, sale_invoice_id, created_by)
    VALUES (p_tenant, num, p_customer, p_metal, upper(btrim(p_karat)), round(p_gross, 3), p_purity_pct, (q->>'fine_weight')::numeric, (q->>'pure_rate')::numeric,
      (q->>'deduction_pct')::numeric, (q->>'value')::numeric, p_mode, p_method, p_invoice, auth.uid())
    RETURNING * INTO b;
  -- Old gold is stock: inventory up, money out of the drawer or bank
  je := accounting.insert_entry(p_tenant, current_date, 'Old ' || p_metal || ' bought back #' || num || ', ' || b.gross_weight || ' g at ' || b.purity_pct || '%',
    'manual', b.id, NULL, jsonb_build_array(
      jsonb_build_object('account_id', accounting.account_by_code(p_tenant, '1400'), 'debit', b.value),
      jsonb_build_object('account_id', acct, 'credit', b.value)));
  UPDATE commerce.jw_buybacks SET entry_id = je WHERE id = b.id RETURNING * INTO b;
  INSERT INTO commerce.jw_metal_moves (tenant_id, metal, karat, grams, kind, ref_id, note, created_by)
    VALUES (p_tenant, p_metal, b.karat, b.gross_weight, 'buyback', b.id, 'Buy-back #' || num || ' (tested ' || b.purity_pct || '%)', auth.uid());
  RETURN b;
END $$;

-- Buy old gold for money. Confirmed on screen first.
CREATE OR REPLACE FUNCTION commerce.jw_buyback(p_tenant uuid, p_customer_name text, p_phone text, p_metal text, p_karat text, p_gross numeric, p_purity_pct numeric, p_method text, p_confirm boolean)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE b commerce.jw_buybacks;
BEGIN
  PERFORM commerce.ind3_staff(p_tenant);
  IF NOT coalesce(p_confirm, false) THEN RAISE EXCEPTION 'Confirm the buy-back first'; END IF;
  IF coalesce(btrim(p_customer_name), '') = '' THEN RAISE EXCEPTION 'Enter the seller''s name'; END IF;
  b := commerce.jw_buyback_write(p_tenant, commerce.ind3_customer(p_tenant, p_customer_name, p_phone), p_metal, p_karat, p_gross, p_purity_pct, 'cash', p_method, NULL);
  RETURN to_jsonb(b);
END $$;

-- Sell pieces at today's rate. p_old_gold (optional) = {metal, karat, gross_weight, purity_pct}: exchange,
-- valued like a buy-back and taken off what the customer pays. Confirmed on screen first.
CREATE OR REPLACE FUNCTION commerce.jw_sell(p_tenant uuid, p_items uuid[], p_customer_name text, p_phone text, p_method text, p_old_gold jsonb, p_confirm boolean)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  i commerce.jw_items; rt commerce.jw_rates; pr jsonb; lines jsonb := '[]'; cost numeric := 0;
  cust uuid; bill jsonb; b commerce.jw_buybacks; n int := 0;
BEGIN
  PERFORM commerce.ind3_staff(p_tenant);
  IF NOT coalesce(p_confirm, false) THEN RAISE EXCEPTION 'Confirm the sale first'; END IF;
  IF p_method NOT IN ('cash','card','bank') THEN RAISE EXCEPTION 'Choose cash, card or bank'; END IF;
  IF coalesce(array_length(p_items, 1), 0) = 0 THEN RAISE EXCEPTION 'Add at least one piece'; END IF;
  FOR i IN SELECT * FROM commerce.jw_items WHERE tenant_id = p_tenant AND id = ANY(p_items) ORDER BY tag FOR UPDATE LOOP
    IF i.status <> 'in_stock' THEN RAISE EXCEPTION 'Piece % is already sold', i.tag; END IF;
    rt := commerce.jw_rate(p_tenant, i.metal, i.karat);
    pr := commerce.jw_price(i, rt.sell_rate);
    lines := lines || jsonb_build_array(jsonb_build_object('description',
      i.name || ' (' || i.tag || '), ' || i.karat || ' ' || i.metal || ' ' || i.net_weight || ' g at ' || rt.sell_rate || '/g', 'quantity', 1, 'unit_price', (pr->>'metal_value')::numeric));
    IF (pr->>'making')::numeric > 0 THEN
      lines := lines || jsonb_build_array(jsonb_build_object('description', 'Making charges, ' || i.tag, 'quantity', 1, 'unit_price', (pr->>'making')::numeric));
    END IF;
    IF i.stone_value > 0 THEN
      lines := lines || jsonb_build_array(jsonb_build_object('description', 'Stones, ' || i.tag, 'quantity', 1, 'unit_price', i.stone_value));
    END IF;
    UPDATE commerce.jw_items SET status = 'sold', sold_price = (pr->>'total')::numeric, sold_at = now() WHERE id = i.id;
    cost := cost + i.cost_value;
    n := n + 1;
  END LOOP;
  IF n <> array_length(p_items, 1) THEN RAISE EXCEPTION 'One of the pieces was not found'; END IF;
  cust := commerce.ind3_customer(p_tenant, p_customer_name, p_phone);
  bill := commerce.ind3_bill(p_tenant, cust, lines, 'Jewellery sale', p_method, NULL);
  UPDATE commerce.jw_items SET invoice_id = (bill->>'invoice_id')::uuid WHERE tenant_id = p_tenant AND id = ANY(p_items);
  IF cost > 0 THEN
    PERFORM accounting.insert_entry(p_tenant, current_date, 'Cost of jewellery sold, ' || (bill->>'invoice_number'), 'manual', (bill->>'invoice_id')::uuid, NULL,
      accounting.transfer_lines(p_tenant, '5000', '1400', cost));
  END IF;
  IF p_old_gold IS NOT NULL AND coalesce((p_old_gold->>'gross_weight')::numeric, 0) > 0 THEN
    b := commerce.jw_buyback_write(p_tenant, cust, p_old_gold->>'metal', p_old_gold->>'karat', (p_old_gold->>'gross_weight')::numeric,
      (p_old_gold->>'purity_pct')::numeric, 'exchange', p_method, (bill->>'invoice_id')::uuid);
  END IF;
  RETURN bill || jsonb_build_object('pieces', n, 'old_gold_value', coalesce(b.value, 0),
    'to_collect', (bill->>'amount')::numeric - coalesce(b.value, 0));
END $$;

-- Karigar: issue loose metal for a job
CREATE OR REPLACE FUNCTION commerce.jw_karigar_issue(p_tenant uuid, p_vendor uuid, p_metal text, p_karat text, p_grams numeric, p_work text, p_due date)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE held numeric; j commerce.jw_karigar_jobs; num int; k text := upper(btrim(p_karat)); rate numeric; allow numeric;
BEGIN
  PERFORM commerce.ind3_staff(p_tenant);
  IF NOT EXISTS (SELECT 1 FROM accounting.vendors WHERE id = p_vendor AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Choose the karigar (add them as a supplier first)'; END IF;
  IF coalesce(p_grams, 0) <= 0 THEN RAISE EXCEPTION 'Enter the grams to issue'; END IF;
  PERFORM pg_advisory_xact_lock(hashtext('jw_metal' || p_tenant::text));
  SELECT coalesce(sum(grams), 0) INTO held FROM commerce.jw_metal_moves WHERE tenant_id = p_tenant AND metal = p_metal AND karat = k;
  IF held < p_grams THEN RAISE EXCEPTION 'You hold only % g of % %', held, k, p_metal; END IF;
  -- Cost per gram of what goes out: today's buying rate if entered, else the latest
  SELECT buy_rate INTO rate FROM commerce.jw_rates WHERE tenant_id = p_tenant AND metal = p_metal AND karat = k ORDER BY rate_date DESC LIMIT 1;
  SELECT karigar_wastage_pct INTO allow FROM commerce.jw_settings WHERE tenant_id = p_tenant;
  SELECT coalesce(max(number), 0) + 1 INTO num FROM commerce.jw_karigar_jobs WHERE tenant_id = p_tenant;
  INSERT INTO commerce.jw_karigar_jobs (tenant_id, number, vendor_id, metal, karat, issued_grams, issue_rate, allowed_wastage_pct, work, due_date, issued_by)
    VALUES (p_tenant, num, p_vendor, p_metal, k, round(p_grams, 3), coalesce(rate, 0), coalesce(allow, 0), nullif(btrim(p_work), ''), p_due, auth.uid())
    RETURNING * INTO j;
  INSERT INTO commerce.jw_metal_moves (tenant_id, metal, karat, grams, kind, ref_id, note, created_by)
    VALUES (p_tenant, p_metal, k, -j.issued_grams, 'karigar_issue', j.id, 'Issued to karigar, job K-' || num, auth.uid());
  RETURN to_jsonb(j);
END $$;

-- Karigar: receive finished pieces and any loose metal back. Wastage = issued - pieces - returned.
-- Above the allowed wastage needs p_accept_excess. Labour becomes a supplier bill (added to stock value).
CREATE OR REPLACE FUNCTION commerce.jw_karigar_receive(p_tenant uuid, p_job uuid, p_pieces jsonb, p_returned_grams numeric, p_labour numeric, p_accept_excess boolean, p_confirm boolean)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE j commerce.jw_karigar_jobs; x jsonb; pg numeric := 0; ret numeric := round(coalesce(p_returned_grams, 0), 3); waste numeric;
  metal_cost numeric; total_cost numeric; made uuid; ids uuid[] := '{}'; v uuid; billid uuid;
BEGIN
  PERFORM commerce.ind3_staff(p_tenant);
  IF NOT coalesce(p_confirm, false) THEN RAISE EXCEPTION 'Confirm what came back first'; END IF;
  SELECT * INTO j FROM commerce.jw_karigar_jobs WHERE id = p_job AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Job not found'; END IF;
  IF j.status <> 'issued' THEN RAISE EXCEPTION 'This job is already received'; END IF;
  IF ret < 0 OR coalesce(p_labour, 0) < 0 THEN RAISE EXCEPTION 'Grams and labour cannot be negative'; END IF;
  FOR x IN SELECT * FROM jsonb_array_elements(coalesce(p_pieces, '[]')) LOOP
    pg := pg + coalesce(nullif(x->>'net_weight', '')::numeric, (x->>'gross_weight')::numeric);
  END LOOP;
  waste := round(j.issued_grams - pg - ret, 3);
  IF waste < 0 THEN RAISE EXCEPTION 'More metal came back (% g) than was issued (% g). Check the weights.', pg + ret, j.issued_grams; END IF;
  IF waste > round(j.issued_grams * j.allowed_wastage_pct / 100, 3) AND NOT coalesce(p_accept_excess, false) THEN
    RAISE EXCEPTION 'Wastage is % g, above the allowed % g (% percent). Accept it to continue.', waste, round(j.issued_grams * j.allowed_wastage_pct / 100, 3), j.allowed_wastage_pct;
  END IF;
  metal_cost := round((pg + waste) * j.issue_rate, 2);   -- metal in the pieces plus wastage
  total_cost := metal_cost + round(coalesce(p_labour, 0), 2);
  FOR x IN SELECT * FROM jsonb_array_elements(coalesce(p_pieces, '[]')) LOOP
    v := commerce.jw_item_save(p_tenant, NULL, x || jsonb_build_object('metal', j.metal, 'karat', j.karat,
      'cost_value', CASE WHEN pg > 0 THEN round(total_cost * coalesce(nullif(x->>'net_weight', '')::numeric, (x->>'gross_weight')::numeric) / pg, 2) ELSE 0 END));
    UPDATE commerce.jw_items SET karigar_job_id = j.id WHERE id = v;
    ids := ids || v;
  END LOOP;
  IF ret > 0 THEN
    INSERT INTO commerce.jw_metal_moves (tenant_id, metal, karat, grams, kind, ref_id, note, created_by)
      VALUES (p_tenant, j.metal, j.karat, ret, 'karigar_return', j.id, 'Returned by karigar, job K-' || j.number, auth.uid());
  END IF;
  IF coalesce(p_labour, 0) > 0 THEN
    INSERT INTO accounting.bills (tenant_id, vendor_id, vendor_ref, bill_date, line_items, amount, notes)
      VALUES (p_tenant, j.vendor_id, 'K-' || j.number, current_date,
        jsonb_build_array(jsonb_build_object('description', 'Karigar labour, job K-' || j.number || coalesce(', ' || j.work, ''),
          'account_id', accounting.account_by_code(p_tenant, '5000'), 'amount', round(p_labour, 2))),
        round(p_labour, 2), 'From karigar job K-' || j.number)
      RETURNING id INTO billid;
    -- The labour is part of the pieces' cost: move it from cost of sales into stock until they sell
    PERFORM accounting.insert_entry(p_tenant, current_date, 'Karigar labour added to stock, job K-' || j.number, 'manual', j.id, NULL,
      accounting.transfer_lines(p_tenant, '1400', '5000', round(p_labour, 2)));
  END IF;
  -- Wastage is a cost: stock value of the lost metal moves to stock adjustments
  IF waste > 0 AND j.issue_rate > 0 THEN
    PERFORM accounting.insert_entry(p_tenant, current_date, 'Karigar wastage, job K-' || j.number || ', ' || waste || ' g', 'stock_adjustment', j.id, NULL,
      accounting.transfer_lines(p_tenant, '5100', '1400', round(waste * j.issue_rate, 2)));
  END IF;
  UPDATE commerce.jw_karigar_jobs SET status = 'received', pieces_grams = pg, returned_grams = ret, wastage_grams = waste,
    labour_amount = round(coalesce(p_labour, 0), 2), bill_id = billid, received_by = auth.uid(), received_at = now()
    WHERE id = j.id RETURNING * INTO j;
  RETURN to_jsonb(j) || jsonb_build_object('items', to_jsonb(ids));
END $$;

-- =============================================================================================
-- Parking
-- =============================================================================================
CREATE TABLE IF NOT EXISTS commerce.pk_lots (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id),
  name text NOT NULL,
  capacity int NOT NULL CHECK (capacity > 0),
  hourly_rate numeric(12,2) NOT NULL DEFAULT 0 CHECK (hourly_rate >= 0),
  daily_max numeric(12,2) CHECK (daily_max IS NULL OR daily_max >= 0),
  grace_minutes int NOT NULL DEFAULT 0 CHECK (grace_minutes >= 0),
  active boolean NOT NULL DEFAULT true,
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE TABLE IF NOT EXISTS commerce.pk_passes (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id),
  lot_id uuid NOT NULL REFERENCES commerce.pk_lots(id),
  plate text NOT NULL,
  holder text NOT NULL,
  phone text,
  valid_from date NOT NULL,
  valid_to date NOT NULL,
  price numeric(12,2) NOT NULL,
  customer_id uuid,
  invoice_id uuid,
  created_by uuid,
  created_at timestamptz NOT NULL DEFAULT now(),
  CHECK (valid_to >= valid_from)
);
CREATE TABLE IF NOT EXISTS commerce.pk_tickets (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id),
  lot_id uuid NOT NULL REFERENCES commerce.pk_lots(id),
  code text NOT NULL,
  plate text,
  status text NOT NULL DEFAULT 'in' CHECK (status IN ('in','out')),
  entered_at timestamptz NOT NULL DEFAULT now(),
  exited_at timestamptz,
  minutes int,
  fee numeric(12,2),
  pass_id uuid,
  invoice_id uuid,
  created_by uuid,
  UNIQUE (tenant_id, code)
);
CREATE INDEX IF NOT EXISTS pk_tickets_open_idx ON commerce.pk_tickets (tenant_id, lot_id) WHERE status = 'in';
ALTER TABLE commerce.pk_lots ENABLE ROW LEVEL SECURITY;
ALTER TABLE commerce.pk_passes ENABLE ROW LEVEL SECURITY;
ALTER TABLE commerce.pk_tickets ENABLE ROW LEVEL SECURITY;

CREATE OR REPLACE FUNCTION commerce.pk_plate(p text) RETURNS text LANGUAGE sql IMMUTABLE SET search_path = '' AS $$
  SELECT nullif(upper(regexp_replace(coalesce(p, ''), '[^A-Za-z0-9]', '', 'g')), '') $$;

-- Fee for a stay: free within grace or with a valid pass; else full days at the daily cap plus started hours (capped)
CREATE OR REPLACE FUNCTION commerce.pk_fee(l commerce.pk_lots, p_minutes int, p_has_pass boolean) RETURNS numeric
LANGUAGE sql IMMUTABLE SET search_path = '' AS $$
  SELECT CASE WHEN p_has_pass OR p_minutes <= l.grace_minutes THEN 0
    WHEN l.daily_max IS NULL THEN ceil(p_minutes / 60.0) * l.hourly_rate
    ELSE (p_minutes / 1440) * l.daily_max + least(ceil((p_minutes % 1440) / 60.0) * l.hourly_rate, l.daily_max) END
$$;

CREATE OR REPLACE FUNCTION commerce.pk_quote(p_tenant uuid, p_code text) RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE t commerce.pk_tickets; l commerce.pk_lots; mins int; pass uuid;
BEGIN
  PERFORM commerce.ind3_reader(p_tenant);
  SELECT * INTO t FROM commerce.pk_tickets WHERE tenant_id = p_tenant AND code = upper(btrim(p_code));
  IF NOT FOUND THEN RAISE EXCEPTION 'No ticket with that code'; END IF;
  SELECT * INTO l FROM commerce.pk_lots WHERE id = t.lot_id;
  IF t.status = 'out' THEN
    RETURN to_jsonb(t) || jsonb_build_object('lot', l.name);
  END IF;
  mins := greatest(0, ceil(extract(epoch FROM now() - t.entered_at) / 60))::int;
  SELECT id INTO pass FROM commerce.pk_passes WHERE tenant_id = p_tenant AND lot_id = t.lot_id AND plate = t.plate AND current_date BETWEEN valid_from AND valid_to LIMIT 1;
  RETURN to_jsonb(t) || jsonb_build_object('lot', l.name, 'minutes', mins, 'pass_id', pass, 'fee', commerce.pk_fee(l, mins, pass IS NOT NULL));
END $$;

CREATE OR REPLACE FUNCTION commerce.pk_overview(p_tenant uuid) RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE r text := commerce.ind3_reader(p_tenant);
BEGIN
  RETURN jsonb_build_object('currency', commerce.ind3_currency(p_tenant), 'can_manage', r IN ('owner','admin'), 'today', current_date,
    'lots', coalesce((SELECT jsonb_agg(to_jsonb(l) || jsonb_build_object(
        'inside', (SELECT count(*) FROM commerce.pk_tickets t WHERE t.lot_id = l.id AND t.status = 'in'),
        'today_takings', (SELECT coalesce(sum(fee), 0) FROM commerce.pk_tickets t WHERE t.lot_id = l.id AND t.status = 'out' AND t.exited_at::date = current_date),
        'today_exits', (SELECT count(*) FROM commerce.pk_tickets t WHERE t.lot_id = l.id AND t.status = 'out' AND t.exited_at::date = current_date)) ORDER BY l.name)
      FROM commerce.pk_lots l WHERE l.tenant_id = p_tenant AND l.active), '[]'),
    'inside', coalesce((SELECT jsonb_agg(to_jsonb(t) || jsonb_build_object('lot', l.name) ORDER BY t.entered_at)
      FROM commerce.pk_tickets t JOIN commerce.pk_lots l ON l.id = t.lot_id WHERE t.tenant_id = p_tenant AND t.status = 'in'), '[]'),
    'passes', coalesce((SELECT jsonb_agg(to_jsonb(p) || jsonb_build_object('lot', l.name, 'active', current_date BETWEEN p.valid_from AND p.valid_to) ORDER BY p.valid_to DESC)
      FROM commerce.pk_passes p JOIN commerce.pk_lots l ON l.id = p.lot_id WHERE p.tenant_id = p_tenant AND p.valid_to >= current_date - 60), '[]'));
END $$;

CREATE OR REPLACE FUNCTION commerce.pk_lot_save(p_tenant uuid, p_id uuid, p_data jsonb) RETURNS uuid
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v uuid;
BEGIN
  PERFORM commerce.ind3_manager(p_tenant);
  IF coalesce(btrim(p_data->>'name'), '') = '' THEN RAISE EXCEPTION 'Give the car park a name'; END IF;
  IF p_id IS NULL THEN
    INSERT INTO commerce.pk_lots (tenant_id, name, capacity, hourly_rate, daily_max, grace_minutes)
      VALUES (p_tenant, btrim(p_data->>'name'), (p_data->>'capacity')::int, coalesce(nullif(p_data->>'hourly_rate', '')::numeric, 0),
        nullif(p_data->>'daily_max', '')::numeric, coalesce(nullif(p_data->>'grace_minutes', '')::int, 0)) RETURNING id INTO v;
  ELSE
    UPDATE commerce.pk_lots SET name = btrim(p_data->>'name'), capacity = (p_data->>'capacity')::int, hourly_rate = coalesce(nullif(p_data->>'hourly_rate', '')::numeric, 0),
      daily_max = nullif(p_data->>'daily_max', '')::numeric, grace_minutes = coalesce(nullif(p_data->>'grace_minutes', '')::int, 0),
      active = coalesce((p_data->>'active')::boolean, true)
    WHERE id = p_id AND tenant_id = p_tenant RETURNING id INTO v;
    IF v IS NULL THEN RAISE EXCEPTION 'Car park not found'; END IF;
  END IF;
  RETURN v;
END $$;

CREATE OR REPLACE FUNCTION commerce.pk_enter(p_tenant uuid, p_lot uuid, p_plate text) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE l commerce.pk_lots; t commerce.pk_tickets; pl text := commerce.pk_plate(p_plate); c text;
BEGIN
  PERFORM commerce.ind3_staff(p_tenant);
  SELECT * INTO l FROM commerce.pk_lots WHERE id = p_lot AND tenant_id = p_tenant AND active FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Car park not found'; END IF;
  IF (SELECT count(*) FROM commerce.pk_tickets WHERE lot_id = l.id AND status = 'in') >= l.capacity THEN RAISE EXCEPTION '% is full', l.name; END IF;
  IF pl IS NOT NULL AND EXISTS (SELECT 1 FROM commerce.pk_tickets WHERE tenant_id = p_tenant AND plate = pl AND status = 'in') THEN
    RAISE EXCEPTION 'Vehicle % is already inside', pl;
  END IF;
  LOOP
    c := 'P' || commerce.ind3_code(7);
    EXIT WHEN NOT EXISTS (SELECT 1 FROM commerce.pk_tickets WHERE tenant_id = p_tenant AND code = c);
  END LOOP;
  INSERT INTO commerce.pk_tickets (tenant_id, lot_id, code, plate, created_by) VALUES (p_tenant, l.id, c, pl, auth.uid()) RETURNING * INTO t;
  RETURN to_jsonb(t) || jsonb_build_object('lot', l.name, 'hourly_rate', l.hourly_rate, 'daily_max', l.daily_max);
END $$;

-- Exit: charge the fee (if any) and close the ticket. Confirmed on screen first.
CREATE OR REPLACE FUNCTION commerce.pk_exit(p_tenant uuid, p_code text, p_method text, p_confirm boolean) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE q jsonb; t commerce.pk_tickets; bill jsonb; v_fee numeric;
BEGIN
  PERFORM commerce.ind3_staff(p_tenant);
  IF NOT coalesce(p_confirm, false) THEN RAISE EXCEPTION 'Confirm the exit first'; END IF;
  SELECT * INTO t FROM commerce.pk_tickets WHERE tenant_id = p_tenant AND code = upper(btrim(p_code)) FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'No ticket with that code'; END IF;
  IF t.status = 'out' THEN RAISE EXCEPTION 'This ticket has already left'; END IF;
  q := commerce.pk_quote(p_tenant, t.code);
  v_fee := (q->>'fee')::numeric;
  IF v_fee > 0 THEN
    bill := commerce.ind3_bill(p_tenant, commerce.ind3_customer(p_tenant, 'Parking customers'),
      jsonb_build_array(jsonb_build_object('description', 'Parking ' || t.code || coalesce(' (' || t.plate || ')', '') || ', ' || (q->>'minutes') || ' minutes at ' || (q->>'lot'),
        'quantity', 1, 'unit_price', v_fee)), 'Parking ticket ' || t.code, coalesce(p_method, 'cash'), NULL);
  END IF;
  UPDATE commerce.pk_tickets SET status = 'out', exited_at = now(), minutes = (q->>'minutes')::int, fee = v_fee,
    pass_id = (q->>'pass_id')::uuid, invoice_id = (bill->>'invoice_id')::uuid WHERE id = t.id RETURNING * INTO t;
  RETURN to_jsonb(t) || jsonb_build_object('invoice_number', bill->>'invoice_number');
END $$;

CREATE OR REPLACE FUNCTION commerce.pk_sell_pass(p_tenant uuid, p_lot uuid, p_plate text, p_holder text, p_phone text, p_from date, p_to date, p_price numeric, p_method text, p_confirm boolean)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE l commerce.pk_lots; cust uuid; bill jsonb; p commerce.pk_passes; pl text := commerce.pk_plate(p_plate);
BEGIN
  PERFORM commerce.ind3_staff(p_tenant);
  IF NOT coalesce(p_confirm, false) THEN RAISE EXCEPTION 'Confirm the pass first'; END IF;
  SELECT * INTO l FROM commerce.pk_lots WHERE id = p_lot AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Car park not found'; END IF;
  IF pl IS NULL THEN RAISE EXCEPTION 'Enter the vehicle number'; END IF;
  IF coalesce(btrim(p_holder), '') = '' THEN RAISE EXCEPTION 'Enter the holder''s name'; END IF;
  IF p_from IS NULL OR p_to IS NULL OR p_to < p_from THEN RAISE EXCEPTION 'Check the dates'; END IF;
  IF coalesce(p_price, 0) < 0 THEN RAISE EXCEPTION 'Enter the price'; END IF;
  cust := commerce.ind3_customer(p_tenant, p_holder, p_phone);
  IF p_price > 0 THEN
    bill := commerce.ind3_bill(p_tenant, cust, jsonb_build_array(jsonb_build_object('description',
      'Parking pass ' || pl || ', ' || l.name || ', ' || p_from || ' to ' || p_to, 'quantity', 1, 'unit_price', round(p_price, 2))), 'Parking pass', p_method, NULL);
  END IF;
  INSERT INTO commerce.pk_passes (tenant_id, lot_id, plate, holder, phone, valid_from, valid_to, price, customer_id, invoice_id, created_by)
    VALUES (p_tenant, l.id, pl, btrim(p_holder), nullif(btrim(p_phone), ''), p_from, p_to, round(p_price, 2), cust, (bill->>'invoice_id')::uuid, auth.uid())
    RETURNING * INTO p;
  RETURN to_jsonb(p) || jsonb_build_object('invoice_number', bill->>'invoice_number');
END $$;

-- =============================================================================================
-- Car wash
-- =============================================================================================
CREATE TABLE IF NOT EXISTS commerce.cw_packages (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id),
  name text NOT NULL,
  price numeric(12,2) NOT NULL CHECK (price >= 0),
  minutes int NOT NULL DEFAULT 20 CHECK (minutes > 0),
  active boolean NOT NULL DEFAULT true,
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE TABLE IF NOT EXISTS commerce.cw_plans (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id),
  name text NOT NULL,
  kind text NOT NULL CHECK (kind IN ('punch','unlimited')),
  washes int CHECK (washes IS NULL OR washes > 0),
  days int NOT NULL CHECK (days > 0),
  price numeric(12,2) NOT NULL CHECK (price >= 0),
  package_id uuid REFERENCES commerce.cw_packages(id),
  active boolean NOT NULL DEFAULT true,
  created_at timestamptz NOT NULL DEFAULT now(),
  CHECK (kind = 'unlimited' OR washes IS NOT NULL)
);
CREATE TABLE IF NOT EXISTS commerce.cw_cards (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id),
  plan_id uuid NOT NULL REFERENCES commerce.cw_plans(id),
  code text NOT NULL,
  customer_id uuid NOT NULL REFERENCES accounting.customers(id),
  plate text,
  washes_left int,
  valid_to date NOT NULL,
  invoice_id uuid,
  created_by uuid,
  created_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (tenant_id, code)
);
CREATE TABLE IF NOT EXISTS commerce.cw_queue (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id),
  number int NOT NULL,
  plate text NOT NULL,
  package_id uuid NOT NULL REFERENCES commerce.cw_packages(id),
  customer_name text,
  phone text,
  bay text,
  status text NOT NULL DEFAULT 'waiting' CHECK (status IN ('waiting','washing','ready','paid','cancelled')),
  price numeric(12,2) NOT NULL,
  card_id uuid,
  invoice_id uuid,
  created_by uuid,
  created_at timestamptz NOT NULL DEFAULT now(),
  started_at timestamptz,
  ready_at timestamptz,
  paid_at timestamptz
);
CREATE INDEX IF NOT EXISTS cw_queue_open_idx ON commerce.cw_queue (tenant_id, status);
ALTER TABLE commerce.cw_packages ENABLE ROW LEVEL SECURITY;
ALTER TABLE commerce.cw_plans ENABLE ROW LEVEL SECURITY;
ALTER TABLE commerce.cw_cards ENABLE ROW LEVEL SECURITY;
ALTER TABLE commerce.cw_queue ENABLE ROW LEVEL SECURITY;

CREATE OR REPLACE FUNCTION commerce.cw_overview(p_tenant uuid) RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE r text := commerce.ind3_reader(p_tenant);
BEGIN
  RETURN jsonb_build_object('currency', commerce.ind3_currency(p_tenant), 'can_manage', r IN ('owner','admin'), 'today', current_date,
    'packages', coalesce((SELECT jsonb_agg(to_jsonb(p) ORDER BY p.price) FROM commerce.cw_packages p WHERE p.tenant_id = p_tenant AND p.active), '[]'),
    'plans', coalesce((SELECT jsonb_agg(to_jsonb(p) || jsonb_build_object('package', k.name) ORDER BY p.price) FROM commerce.cw_plans p
      LEFT JOIN commerce.cw_packages k ON k.id = p.package_id WHERE p.tenant_id = p_tenant AND p.active), '[]'),
    'queue', coalesce((SELECT jsonb_agg(to_jsonb(q) || jsonb_build_object('package', k.name, 'minutes', k.minutes) ORDER BY q.number)
      FROM commerce.cw_queue q JOIN commerce.cw_packages k ON k.id = q.package_id
      WHERE q.tenant_id = p_tenant AND (q.status IN ('waiting','washing','ready') OR (q.status = 'paid' AND q.paid_at::date = current_date))), '[]'),
    'cards', coalesce((SELECT jsonb_agg(to_jsonb(c) || jsonb_build_object('plan', p.name, 'kind', p.kind, 'customer', cu.name, 'phone', cu.phone,
        'usable', c.valid_to >= current_date AND (p.kind = 'unlimited' OR c.washes_left > 0)) ORDER BY c.created_at DESC)
      FROM commerce.cw_cards c JOIN commerce.cw_plans p ON p.id = c.plan_id JOIN accounting.customers cu ON cu.id = c.customer_id
      WHERE c.tenant_id = p_tenant AND c.valid_to >= current_date - 30), '[]'),
    'today_takings', (SELECT coalesce(sum(price), 0) FROM commerce.cw_queue WHERE tenant_id = p_tenant AND status = 'paid' AND card_id IS NULL AND paid_at::date = current_date),
    'today_cars', (SELECT count(*) FROM commerce.cw_queue WHERE tenant_id = p_tenant AND status = 'paid' AND paid_at::date = current_date));
END $$;

CREATE OR REPLACE FUNCTION commerce.cw_package_save(p_tenant uuid, p_id uuid, p_name text, p_price numeric, p_minutes int, p_active boolean DEFAULT true)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v uuid;
BEGIN
  PERFORM commerce.ind3_manager(p_tenant);
  IF coalesce(btrim(p_name), '') = '' THEN RAISE EXCEPTION 'Give the package a name'; END IF;
  IF p_id IS NULL THEN
    INSERT INTO commerce.cw_packages (tenant_id, name, price, minutes) VALUES (p_tenant, btrim(p_name), round(p_price, 2), coalesce(p_minutes, 20)) RETURNING id INTO v;
  ELSE
    UPDATE commerce.cw_packages SET name = btrim(p_name), price = round(p_price, 2), minutes = coalesce(p_minutes, 20), active = coalesce(p_active, true)
      WHERE id = p_id AND tenant_id = p_tenant RETURNING id INTO v;
    IF v IS NULL THEN RAISE EXCEPTION 'Package not found'; END IF;
  END IF;
  RETURN v;
END $$;

CREATE OR REPLACE FUNCTION commerce.cw_plan_save(p_tenant uuid, p_name text, p_kind text, p_washes int, p_days int, p_price numeric, p_package uuid)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v uuid;
BEGIN
  PERFORM commerce.ind3_manager(p_tenant);
  IF coalesce(btrim(p_name), '') = '' THEN RAISE EXCEPTION 'Give the plan a name'; END IF;
  IF p_package IS NOT NULL AND NOT EXISTS (SELECT 1 FROM commerce.cw_packages WHERE id = p_package AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Package not found'; END IF;
  INSERT INTO commerce.cw_plans (tenant_id, name, kind, washes, days, price, package_id)
    VALUES (p_tenant, btrim(p_name), p_kind, CASE WHEN p_kind = 'punch' THEN p_washes END, p_days, round(p_price, 2), p_package) RETURNING id INTO v;
  RETURN v;
END $$;

CREATE OR REPLACE FUNCTION commerce.cw_sell_card(p_tenant uuid, p_plan uuid, p_name text, p_phone text, p_plate text, p_method text, p_confirm boolean)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE p commerce.cw_plans; cust uuid; bill jsonb; c commerce.cw_cards; v_code text;
BEGIN
  PERFORM commerce.ind3_staff(p_tenant);
  IF NOT coalesce(p_confirm, false) THEN RAISE EXCEPTION 'Confirm the sale first'; END IF;
  SELECT * INTO p FROM commerce.cw_plans WHERE id = p_plan AND tenant_id = p_tenant AND active;
  IF NOT FOUND THEN RAISE EXCEPTION 'Plan not found'; END IF;
  IF coalesce(btrim(p_name), '') = '' THEN RAISE EXCEPTION 'Enter the customer''s name'; END IF;
  cust := commerce.ind3_customer(p_tenant, p_name, p_phone);
  IF p.price > 0 THEN
    bill := commerce.ind3_bill(p_tenant, cust, jsonb_build_array(jsonb_build_object('description',
      'Car wash ' || CASE p.kind WHEN 'punch' THEN p.washes || '-wash card' ELSE 'membership' END || ': ' || p.name, 'quantity', 1, 'unit_price', p.price)), 'Car wash ' || p.name, p_method, NULL);
  END IF;
  LOOP
    v_code := 'W' || commerce.ind3_code(6);
    EXIT WHEN NOT EXISTS (SELECT 1 FROM commerce.cw_cards x WHERE x.tenant_id = p_tenant AND x.code = v_code);
  END LOOP;
  INSERT INTO commerce.cw_cards (tenant_id, plan_id, code, customer_id, plate, washes_left, valid_to, invoice_id, created_by)
    VALUES (p_tenant, p.id, v_code, cust, commerce.pk_plate(p_plate), p.washes, current_date + p.days, (bill->>'invoice_id')::uuid, auth.uid())
    RETURNING * INTO c;
  RETURN to_jsonb(c) || jsonb_build_object('invoice_number', bill->>'invoice_number');
END $$;

CREATE OR REPLACE FUNCTION commerce.cw_add(p_tenant uuid, p_plate text, p_package uuid, p_name text, p_phone text)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE k commerce.cw_packages; q commerce.cw_queue; num int; pl text := commerce.pk_plate(p_plate);
BEGIN
  PERFORM commerce.ind3_staff(p_tenant);
  IF pl IS NULL THEN RAISE EXCEPTION 'Enter the vehicle number'; END IF;
  SELECT * INTO k FROM commerce.cw_packages WHERE id = p_package AND tenant_id = p_tenant AND active;
  IF NOT FOUND THEN RAISE EXCEPTION 'Choose a wash package'; END IF;
  PERFORM pg_advisory_xact_lock(hashtext('cw_queue' || p_tenant::text));
  SELECT coalesce(max(number), 0) + 1 INTO num FROM commerce.cw_queue WHERE tenant_id = p_tenant AND created_at::date = current_date;
  INSERT INTO commerce.cw_queue (tenant_id, number, plate, package_id, customer_name, phone, price, created_by)
    VALUES (p_tenant, num, pl, k.id, nullif(btrim(p_name), ''), nullif(btrim(p_phone), ''), k.price, auth.uid()) RETURNING * INTO q;
  RETURN to_jsonb(q);
END $$;

CREATE OR REPLACE FUNCTION commerce.cw_move(p_tenant uuid, p_id uuid, p_status text, p_bay text DEFAULT NULL)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM commerce.ind3_staff(p_tenant);
  IF p_status NOT IN ('waiting','washing','ready','cancelled') THEN RAISE EXCEPTION 'Choose waiting, washing, ready or cancelled'; END IF;
  UPDATE commerce.cw_queue SET status = p_status, bay = coalesce(nullif(btrim(p_bay), ''), bay),
    started_at = CASE WHEN p_status = 'washing' THEN coalesce(started_at, now()) ELSE started_at END,
    ready_at = CASE WHEN p_status = 'ready' THEN now() ELSE ready_at END
  WHERE id = p_id AND tenant_id = p_tenant AND status IN ('waiting','washing','ready');
  IF NOT FOUND THEN RAISE EXCEPTION 'This car is already paid or cancelled'; END IF;
END $$;

-- Settle a wash: with a punch card / membership code (no charge) or paid by cash, card or bank
CREATE OR REPLACE FUNCTION commerce.cw_settle(p_tenant uuid, p_id uuid, p_method text, p_card_code text, p_confirm boolean)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE q commerce.cw_queue; c commerce.cw_cards; p commerce.cw_plans; bill jsonb;
BEGIN
  PERFORM commerce.ind3_staff(p_tenant);
  IF NOT coalesce(p_confirm, false) THEN RAISE EXCEPTION 'Confirm first'; END IF;
  SELECT * INTO q FROM commerce.cw_queue WHERE id = p_id AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Car not found'; END IF;
  IF q.status IN ('paid','cancelled') THEN RAISE EXCEPTION 'This car is already settled'; END IF;
  IF nullif(btrim(p_card_code), '') IS NOT NULL THEN
    SELECT * INTO c FROM commerce.cw_cards WHERE tenant_id = p_tenant AND code = upper(btrim(p_card_code)) FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'No card with that code'; END IF;
    SELECT * INTO p FROM commerce.cw_plans WHERE id = c.plan_id;
    IF c.valid_to < current_date THEN RAISE EXCEPTION 'This card ran out on %', c.valid_to; END IF;
    IF p.package_id IS NOT NULL AND p.package_id <> q.package_id THEN RAISE EXCEPTION 'This card covers a different wash package'; END IF;
    IF c.plate IS NOT NULL AND c.plate <> q.plate THEN RAISE EXCEPTION 'This card belongs to vehicle %', c.plate; END IF;
    IF p.kind = 'punch' THEN
      IF c.washes_left <= 0 THEN RAISE EXCEPTION 'No washes left on this card'; END IF;
      UPDATE commerce.cw_cards SET washes_left = washes_left - 1 WHERE id = c.id RETURNING * INTO c;
    END IF;
    UPDATE commerce.cw_queue SET status = 'paid', paid_at = now(), card_id = c.id WHERE id = q.id RETURNING * INTO q;
    RETURN to_jsonb(q) || jsonb_build_object('washes_left', c.washes_left);
  END IF;
  IF q.price > 0 THEN
    bill := commerce.ind3_bill(p_tenant, commerce.ind3_customer(p_tenant, coalesce(q.customer_name, 'Car wash customers'), q.phone),
      jsonb_build_array(jsonb_build_object('description', (SELECT name FROM commerce.cw_packages WHERE id = q.package_id) || ', ' || q.plate, 'quantity', 1, 'unit_price', q.price)),
      'Car wash #' || q.number, coalesce(p_method, 'cash'), NULL);
  END IF;
  UPDATE commerce.cw_queue SET status = 'paid', paid_at = now(), invoice_id = (bill->>'invoice_id')::uuid WHERE id = q.id RETURNING * INTO q;
  RETURN to_jsonb(q) || jsonb_build_object('invoice_number', bill->>'invoice_number');
END $$;

-- =============================================================================================
-- Funeral services (scheduler)
-- =============================================================================================
CREATE TABLE IF NOT EXISTS scheduler.fn_packages (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id),
  name text NOT NULL,
  lines jsonb NOT NULL DEFAULT '[]',       -- [{description, quantity, unit_price}]
  checklist jsonb NOT NULL DEFAULT '[]',   -- ["Collect from hospital", ...]
  active boolean NOT NULL DEFAULT true,
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE TABLE IF NOT EXISTS scheduler.fn_cases (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id),
  number int NOT NULL,
  deceased_name text NOT NULL,
  date_of_death date,
  family_contact text NOT NULL,
  phone text,
  email text,
  service_at timestamptz,
  venue text,
  package_id uuid REFERENCES scheduler.fn_packages(id),
  status text NOT NULL DEFAULT 'open' CHECK (status IN ('open','invoiced','closed')),
  notes text,
  customer_id uuid,
  invoice_id uuid,
  created_by uuid,
  created_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (tenant_id, number)
);
CREATE TABLE IF NOT EXISTS scheduler.fn_case_lines (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id),
  case_id uuid NOT NULL REFERENCES scheduler.fn_cases(id),
  description text NOT NULL,
  quantity numeric(10,2) NOT NULL DEFAULT 1 CHECK (quantity > 0),
  unit_price numeric(12,2) NOT NULL CHECK (unit_price >= 0),
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE TABLE IF NOT EXISTS scheduler.fn_tasks (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id),
  case_id uuid NOT NULL REFERENCES scheduler.fn_cases(id),
  position int NOT NULL,
  title text NOT NULL,
  done_at timestamptz,
  done_by uuid
);
ALTER TABLE scheduler.fn_packages ENABLE ROW LEVEL SECURITY;
ALTER TABLE scheduler.fn_cases ENABLE ROW LEVEL SECURITY;
ALTER TABLE scheduler.fn_case_lines ENABLE ROW LEVEL SECURITY;
ALTER TABLE scheduler.fn_tasks ENABLE ROW LEVEL SECURITY;

CREATE OR REPLACE FUNCTION scheduler.fn_case_json(p_tenant uuid, p_case uuid) RETURNS jsonb
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT to_jsonb(c) || jsonb_build_object('package', p.name, 'invoice_number', i.invoice_number, 'invoice_status', i.status,
    'owed', CASE WHEN i.id IS NOT NULL THEN i.amount - i.amount_paid - i.amount_credited END,
    'total', (SELECT coalesce(sum(round(quantity * unit_price, 2)), 0) FROM scheduler.fn_case_lines WHERE case_id = c.id),
    'lines', coalesce((SELECT jsonb_agg(to_jsonb(l) ORDER BY l.created_at) FROM scheduler.fn_case_lines l WHERE l.case_id = c.id), '[]'),
    'tasks', coalesce((SELECT jsonb_agg(to_jsonb(t) ORDER BY t.position) FROM scheduler.fn_tasks t WHERE t.case_id = c.id), '[]'))
  FROM scheduler.fn_cases c LEFT JOIN scheduler.fn_packages p ON p.id = c.package_id LEFT JOIN accounting.invoices i ON i.id = c.invoice_id
  WHERE c.id = p_case AND c.tenant_id = p_tenant
$$;
REVOKE ALL ON FUNCTION scheduler.fn_case_json(uuid, uuid) FROM PUBLIC, anon, authenticated;

-- Family details are private: viewers do not see cases
CREATE OR REPLACE FUNCTION scheduler.fn_overview(p_tenant uuid) RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE r text := commerce.ind3_reader(p_tenant);
BEGIN
  IF r = 'viewer' THEN RAISE EXCEPTION 'Your role cannot see funeral cases'; END IF;
  RETURN jsonb_build_object('currency', commerce.ind3_currency(p_tenant), 'can_manage', r IN ('owner','admin'),
    'packages', coalesce((SELECT jsonb_agg(to_jsonb(p) ORDER BY p.name) FROM scheduler.fn_packages p WHERE p.tenant_id = p_tenant AND p.active), '[]'),
    'cases', coalesce((SELECT jsonb_agg(scheduler.fn_case_json(p_tenant, c.id) ORDER BY c.status, c.service_at NULLS LAST, c.number DESC)
      FROM (SELECT id, status, service_at, number FROM scheduler.fn_cases WHERE tenant_id = p_tenant AND (status <> 'closed' OR created_at > now() - interval '90 days')) c), '[]'));
END $$;

CREATE OR REPLACE FUNCTION scheduler.fn_package_save(p_tenant uuid, p_id uuid, p_name text, p_lines jsonb, p_checklist jsonb)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v uuid;
BEGIN
  PERFORM commerce.ind3_manager(p_tenant);
  IF coalesce(btrim(p_name), '') = '' THEN RAISE EXCEPTION 'Give the package a name'; END IF;
  IF jsonb_typeof(coalesce(p_lines, '[]')) <> 'array' OR jsonb_typeof(coalesce(p_checklist, '[]')) <> 'array' THEN RAISE EXCEPTION 'Lines and checklist must be lists'; END IF;
  IF p_id IS NULL THEN
    INSERT INTO scheduler.fn_packages (tenant_id, name, lines, checklist) VALUES (p_tenant, btrim(p_name), coalesce(p_lines, '[]'), coalesce(p_checklist, '[]')) RETURNING id INTO v;
  ELSE
    UPDATE scheduler.fn_packages SET name = btrim(p_name), lines = coalesce(p_lines, '[]'), checklist = coalesce(p_checklist, '[]') WHERE id = p_id AND tenant_id = p_tenant RETURNING id INTO v;
    IF v IS NULL THEN RAISE EXCEPTION 'Package not found'; END IF;
  END IF;
  RETURN v;
END $$;

CREATE OR REPLACE FUNCTION scheduler.fn_case_open(p_tenant uuid, p_data jsonb) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE c scheduler.fn_cases; p scheduler.fn_packages; num int; x jsonb; pos int := 0; t text;
BEGIN
  PERFORM commerce.ind3_staff(p_tenant);
  IF coalesce(btrim(p_data->>'deceased_name'), '') = '' THEN RAISE EXCEPTION 'Enter the name of the person who died'; END IF;
  IF coalesce(btrim(p_data->>'family_contact'), '') = '' THEN RAISE EXCEPTION 'Enter the family contact'; END IF;
  IF nullif(p_data->>'package_id', '') IS NOT NULL THEN
    SELECT * INTO p FROM scheduler.fn_packages WHERE id = (p_data->>'package_id')::uuid AND tenant_id = p_tenant;
    IF NOT FOUND THEN RAISE EXCEPTION 'Package not found'; END IF;
  END IF;
  PERFORM pg_advisory_xact_lock(hashtext('fn_case' || p_tenant::text));
  SELECT coalesce(max(number), 0) + 1 INTO num FROM scheduler.fn_cases WHERE tenant_id = p_tenant;
  INSERT INTO scheduler.fn_cases (tenant_id, number, deceased_name, date_of_death, family_contact, phone, email, service_at, venue, package_id, notes, created_by)
    VALUES (p_tenant, num, btrim(p_data->>'deceased_name'), nullif(p_data->>'date_of_death', '')::date, btrim(p_data->>'family_contact'),
      nullif(btrim(p_data->>'phone'), ''), nullif(btrim(p_data->>'email'), ''), nullif(p_data->>'service_at', '')::timestamptz,
      nullif(btrim(p_data->>'venue'), ''), p.id, nullif(btrim(p_data->>'notes'), ''), auth.uid())
    RETURNING * INTO c;
  IF p.id IS NOT NULL THEN
    FOR x IN SELECT * FROM jsonb_array_elements(p.lines) LOOP
      INSERT INTO scheduler.fn_case_lines (tenant_id, case_id, description, quantity, unit_price)
        VALUES (p_tenant, c.id, x->>'description', coalesce(nullif(x->>'quantity', '')::numeric, 1), coalesce(nullif(x->>'unit_price', '')::numeric, 0));
    END LOOP;
    FOR t IN SELECT jsonb_array_elements_text(p.checklist) LOOP
      pos := pos + 1;
      INSERT INTO scheduler.fn_tasks (tenant_id, case_id, position, title) VALUES (p_tenant, c.id, pos, t);
    END LOOP;
  END IF;
  RETURN scheduler.fn_case_json(p_tenant, c.id);
END $$;

CREATE OR REPLACE FUNCTION scheduler.fn_case_update(p_tenant uuid, p_case uuid, p_data jsonb) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM commerce.ind3_staff(p_tenant);
  UPDATE scheduler.fn_cases SET service_at = nullif(p_data->>'service_at', '')::timestamptz, venue = nullif(btrim(p_data->>'venue'), ''),
    notes = nullif(btrim(p_data->>'notes'), ''), phone = nullif(btrim(p_data->>'phone'), ''), email = nullif(btrim(p_data->>'email'), '')
  WHERE id = p_case AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Case not found'; END IF;
  RETURN scheduler.fn_case_json(p_tenant, p_case);
END $$;

CREATE OR REPLACE FUNCTION scheduler.fn_task(p_tenant uuid, p_case uuid, p_task uuid, p_title text, p_done boolean) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM commerce.ind3_staff(p_tenant);
  IF NOT EXISTS (SELECT 1 FROM scheduler.fn_cases WHERE id = p_case AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Case not found'; END IF;
  IF p_task IS NULL THEN
    IF coalesce(btrim(p_title), '') = '' THEN RAISE EXCEPTION 'Write the task'; END IF;
    INSERT INTO scheduler.fn_tasks (tenant_id, case_id, position, title)
      VALUES (p_tenant, p_case, (SELECT coalesce(max(position), 0) + 1 FROM scheduler.fn_tasks WHERE case_id = p_case), btrim(p_title));
  ELSE
    UPDATE scheduler.fn_tasks SET done_at = CASE WHEN p_done THEN now() END, done_by = CASE WHEN p_done THEN auth.uid() END
      WHERE id = p_task AND case_id = p_case AND tenant_id = p_tenant;
    IF NOT FOUND THEN RAISE EXCEPTION 'Task not found'; END IF;
  END IF;
  RETURN scheduler.fn_case_json(p_tenant, p_case);
END $$;

CREATE OR REPLACE FUNCTION scheduler.fn_line(p_tenant uuid, p_case uuid, p_line uuid, p_description text, p_quantity numeric, p_unit_price numeric) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE st text;
BEGIN
  PERFORM commerce.ind3_staff(p_tenant);
  SELECT status INTO st FROM scheduler.fn_cases WHERE id = p_case AND tenant_id = p_tenant FOR UPDATE;
  IF st IS NULL THEN RAISE EXCEPTION 'Case not found'; END IF;
  IF st <> 'open' THEN RAISE EXCEPTION 'This case is already invoiced. Add further charges as a new invoice in Accounting.'; END IF;
  IF p_line IS NOT NULL THEN
    DELETE FROM scheduler.fn_case_lines WHERE id = p_line AND case_id = p_case;
  ELSE
    IF coalesce(btrim(p_description), '') = '' THEN RAISE EXCEPTION 'Describe the charge'; END IF;
    INSERT INTO scheduler.fn_case_lines (tenant_id, case_id, description, quantity, unit_price)
      VALUES (p_tenant, p_case, btrim(p_description), coalesce(p_quantity, 1), round(coalesce(p_unit_price, 0), 2));
  END IF;
  RETURN scheduler.fn_case_json(p_tenant, p_case);
END $$;

-- Invoice the family. Optional deposit taken now. Confirmed on screen first.
CREATE OR REPLACE FUNCTION scheduler.fn_case_invoice(p_tenant uuid, p_case uuid, p_deposit numeric, p_method text, p_confirm boolean) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE c scheduler.fn_cases; cust uuid; bill jsonb;
BEGIN
  PERFORM commerce.ind3_staff(p_tenant);
  IF NOT coalesce(p_confirm, false) THEN RAISE EXCEPTION 'Confirm the invoice first'; END IF;
  SELECT * INTO c FROM scheduler.fn_cases WHERE id = p_case AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Case not found'; END IF;
  IF c.status <> 'open' THEN RAISE EXCEPTION 'This case is already invoiced'; END IF;
  IF NOT EXISTS (SELECT 1 FROM scheduler.fn_case_lines WHERE case_id = c.id AND unit_price > 0) THEN RAISE EXCEPTION 'Add the charges first'; END IF;
  cust := commerce.ind3_customer(p_tenant, c.family_contact, c.phone, c.email);
  bill := commerce.ind3_bill(p_tenant, cust,
    (SELECT jsonb_agg(jsonb_build_object('description', description, 'quantity', quantity, 'unit_price', unit_price) ORDER BY created_at) FROM scheduler.fn_case_lines WHERE case_id = c.id),
    'Funeral arrangements for ' || c.deceased_name || ' (case ' || c.number || ')', NULL, NULL);
  IF coalesce(p_deposit, 0) > 0 THEN
    PERFORM accounting.record_payment(p_tenant, (bill->>'invoice_id')::uuid, NULL, commerce.account_for(p_tenant, coalesce(p_method, 'cash')), current_date,
      round(p_deposit, 2), 'Deposit, funeral case ' || c.number, NULL);
  END IF;
  UPDATE scheduler.fn_cases SET status = 'invoiced', customer_id = cust, invoice_id = (bill->>'invoice_id')::uuid WHERE id = c.id;
  RETURN scheduler.fn_case_json(p_tenant, c.id);
END $$;

CREATE OR REPLACE FUNCTION scheduler.fn_case_close(p_tenant uuid, p_case uuid) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM commerce.ind3_staff(p_tenant);
  UPDATE scheduler.fn_cases SET status = 'closed' WHERE id = p_case AND tenant_id = p_tenant AND status = 'invoiced';
  IF NOT FOUND THEN RAISE EXCEPTION 'Only an invoiced case can be closed'; END IF;
  RETURN scheduler.fn_case_json(p_tenant, p_case);
END $$;

-- =============================================================================================
-- Security guards (hr): sites, shifts (guards are hr.employees; check-out writes hr.attendance),
-- patrol checkpoints by QR, incidents, billing clients per guard-hour
-- =============================================================================================
CREATE TABLE IF NOT EXISTS hr.sg_sites (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id),
  name text NOT NULL,
  address text,
  customer_id uuid NOT NULL REFERENCES accounting.customers(id),
  hourly_rate numeric(12,2) NOT NULL CHECK (hourly_rate >= 0),
  active boolean NOT NULL DEFAULT true,
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE TABLE IF NOT EXISTS hr.sg_checkpoints (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id),
  site_id uuid NOT NULL REFERENCES hr.sg_sites(id),
  name text NOT NULL,
  code text NOT NULL,
  created_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (tenant_id, code)
);
CREATE TABLE IF NOT EXISTS hr.sg_shifts (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id),
  site_id uuid NOT NULL REFERENCES hr.sg_sites(id),
  employee_id uuid NOT NULL REFERENCES hr.employees(id),
  starts_at timestamptz NOT NULL,
  ends_at timestamptz NOT NULL,
  checked_in_at timestamptz,
  checked_out_at timestamptz,
  attendance_id uuid,
  invoice_id uuid,
  note text,
  created_by uuid,
  created_at timestamptz NOT NULL DEFAULT now(),
  CHECK (ends_at > starts_at AND ends_at - starts_at <= interval '24 hours')
);
CREATE INDEX IF NOT EXISTS sg_shifts_idx ON hr.sg_shifts (tenant_id, starts_at);
CREATE TABLE IF NOT EXISTS hr.sg_scans (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id),
  checkpoint_id uuid NOT NULL REFERENCES hr.sg_checkpoints(id),
  site_id uuid NOT NULL,
  user_id uuid,
  employee_id uuid,
  note text,
  scanned_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS sg_scans_idx ON hr.sg_scans (tenant_id, scanned_at DESC);
CREATE TABLE IF NOT EXISTS hr.sg_incidents (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id),
  site_id uuid NOT NULL REFERENCES hr.sg_sites(id),
  occurred_at timestamptz NOT NULL DEFAULT now(),
  severity text NOT NULL DEFAULT 'low' CHECK (severity IN ('low','medium','high')),
  title text NOT NULL,
  details text,
  status text NOT NULL DEFAULT 'open' CHECK (status IN ('open','closed')),
  reported_by uuid,
  employee_id uuid,
  closed_note text,
  closed_by uuid,
  closed_at timestamptz,
  created_at timestamptz NOT NULL DEFAULT now()
);
ALTER TABLE hr.sg_sites ENABLE ROW LEVEL SECURITY;
ALTER TABLE hr.sg_checkpoints ENABLE ROW LEVEL SECURITY;
ALTER TABLE hr.sg_shifts ENABLE ROW LEVEL SECURITY;
ALTER TABLE hr.sg_scans ENABLE ROW LEVEL SECURITY;
ALTER TABLE hr.sg_incidents ENABLE ROW LEVEL SECURITY;

CREATE OR REPLACE FUNCTION hr.sg_me(p_tenant uuid) RETURNS uuid LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT id FROM hr.employees WHERE tenant_id = p_tenant AND user_id = auth.uid() LIMIT 1 $$;

CREATE OR REPLACE FUNCTION hr.sg_overview(p_tenant uuid, p_from date, p_to date) RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE r text := commerce.ind3_reader(p_tenant); f date := coalesce(p_from, current_date - 7); t date := coalesce(p_to, current_date + 7);
BEGIN
  RETURN jsonb_build_object('currency', commerce.ind3_currency(p_tenant), 'can_manage', r IN ('owner','admin'), 'me', hr.sg_me(p_tenant), 'from', f, 'to', t,
    'sites', coalesce((SELECT jsonb_agg(to_jsonb(s) || jsonb_build_object('client', c.name,
        'checkpoints', coalesce((SELECT jsonb_agg(to_jsonb(k) || jsonb_build_object('last_scan', (SELECT max(scanned_at) FROM hr.sg_scans x WHERE x.checkpoint_id = k.id)) ORDER BY k.name)
          FROM hr.sg_checkpoints k WHERE k.site_id = s.id), '[]'),
        'unbilled_hours', (SELECT coalesce(round(sum(extract(epoch FROM h.checked_out_at - h.checked_in_at) / 3600)::numeric, 2), 0)
          FROM hr.sg_shifts h WHERE h.site_id = s.id AND h.checked_out_at IS NOT NULL AND h.invoice_id IS NULL)) ORDER BY s.name)
      FROM hr.sg_sites s JOIN accounting.customers c ON c.id = s.customer_id WHERE s.tenant_id = p_tenant AND s.active), '[]'),
    'guards', coalesce((SELECT jsonb_agg(jsonb_build_object('id', e.id, 'name', e.first_name || ' ' || e.last_name) ORDER BY e.first_name)
      FROM hr.employees e WHERE e.tenant_id = p_tenant AND (e.end_date IS NULL OR e.end_date >= current_date)), '[]'),
    'shifts', coalesce((SELECT jsonb_agg(to_jsonb(h) || jsonb_build_object('site', s.name, 'guard', e.first_name || ' ' || e.last_name) ORDER BY h.starts_at)
      FROM hr.sg_shifts h JOIN hr.sg_sites s ON s.id = h.site_id JOIN hr.employees e ON e.id = h.employee_id
      WHERE h.tenant_id = p_tenant AND h.starts_at::date BETWEEN f AND t), '[]'),
    'scans', coalesce((SELECT jsonb_agg(to_jsonb(x) || jsonb_build_object('checkpoint', k.name, 'site', s.name,
        'guard', (SELECT e.first_name || ' ' || e.last_name FROM hr.employees e WHERE e.id = x.employee_id)) ORDER BY x.scanned_at DESC)
      FROM (SELECT * FROM hr.sg_scans WHERE tenant_id = p_tenant ORDER BY scanned_at DESC LIMIT 100) x
      JOIN hr.sg_checkpoints k ON k.id = x.checkpoint_id JOIN hr.sg_sites s ON s.id = x.site_id), '[]'),
    'incidents', coalesce((SELECT jsonb_agg(to_jsonb(i) || jsonb_build_object('site', s.name) ORDER BY i.status DESC, i.occurred_at DESC)
      FROM (SELECT * FROM hr.sg_incidents WHERE tenant_id = p_tenant AND (status = 'open' OR occurred_at > now() - interval '60 days')) i
      JOIN hr.sg_sites s ON s.id = i.site_id), '[]'),
    'clients', CASE WHEN r IN ('owner','admin') THEN coalesce((SELECT jsonb_agg(jsonb_build_object('id', id, 'name', name) ORDER BY name)
      FROM accounting.customers WHERE tenant_id = p_tenant AND is_active), '[]') ELSE '[]' END);
END $$;

CREATE OR REPLACE FUNCTION hr.sg_site_save(p_tenant uuid, p_id uuid, p_name text, p_address text, p_customer uuid, p_rate numeric)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v uuid;
BEGIN
  PERFORM commerce.ind3_manager(p_tenant);
  IF coalesce(btrim(p_name), '') = '' THEN RAISE EXCEPTION 'Give the site a name'; END IF;
  IF NOT EXISTS (SELECT 1 FROM accounting.customers WHERE id = p_customer AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Choose the client'; END IF;
  IF p_id IS NULL THEN
    INSERT INTO hr.sg_sites (tenant_id, name, address, customer_id, hourly_rate) VALUES (p_tenant, btrim(p_name), nullif(btrim(p_address), ''), p_customer, round(coalesce(p_rate, 0), 2)) RETURNING id INTO v;
  ELSE
    UPDATE hr.sg_sites SET name = btrim(p_name), address = nullif(btrim(p_address), ''), customer_id = p_customer, hourly_rate = round(coalesce(p_rate, 0), 2)
      WHERE id = p_id AND tenant_id = p_tenant RETURNING id INTO v;
    IF v IS NULL THEN RAISE EXCEPTION 'Site not found'; END IF;
  END IF;
  RETURN v;
END $$;

CREATE OR REPLACE FUNCTION hr.sg_checkpoint_add(p_tenant uuid, p_site uuid, p_name text) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE k hr.sg_checkpoints; c text;
BEGIN
  PERFORM commerce.ind3_manager(p_tenant);
  IF NOT EXISTS (SELECT 1 FROM hr.sg_sites WHERE id = p_site AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Site not found'; END IF;
  IF coalesce(btrim(p_name), '') = '' THEN RAISE EXCEPTION 'Name the checkpoint, like Main gate'; END IF;
  LOOP
    c := 'CP' || commerce.ind3_code(8);
    EXIT WHEN NOT EXISTS (SELECT 1 FROM hr.sg_checkpoints WHERE tenant_id = p_tenant AND code = c);
  END LOOP;
  INSERT INTO hr.sg_checkpoints (tenant_id, site_id, name, code) VALUES (p_tenant, p_site, btrim(p_name), c) RETURNING * INTO k;
  RETURN to_jsonb(k);
END $$;

CREATE OR REPLACE FUNCTION hr.sg_shift_save(p_tenant uuid, p_site uuid, p_employee uuid, p_starts timestamptz, p_ends timestamptz, p_note text)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v uuid;
BEGIN
  PERFORM commerce.ind3_manager(p_tenant);
  IF NOT EXISTS (SELECT 1 FROM hr.sg_sites WHERE id = p_site AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Site not found'; END IF;
  IF NOT EXISTS (SELECT 1 FROM hr.employees WHERE id = p_employee AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Choose the guard'; END IF;
  IF p_starts IS NULL OR p_ends IS NULL OR p_ends <= p_starts THEN RAISE EXCEPTION 'The shift must end after it starts'; END IF;
  IF p_ends - p_starts > interval '24 hours' THEN RAISE EXCEPTION 'A shift can be at most 24 hours'; END IF;
  IF EXISTS (SELECT 1 FROM hr.sg_shifts WHERE tenant_id = p_tenant AND employee_id = p_employee AND tstzrange(starts_at, ends_at) && tstzrange(p_starts, p_ends)) THEN
    RAISE EXCEPTION 'This guard already has a shift at that time';
  END IF;
  INSERT INTO hr.sg_shifts (tenant_id, site_id, employee_id, starts_at, ends_at, note, created_by)
    VALUES (p_tenant, p_site, p_employee, p_starts, p_ends, nullif(btrim(p_note), ''), auth.uid()) RETURNING id INTO v;
  RETURN v;
END $$;

CREATE OR REPLACE FUNCTION hr.sg_shift_remove(p_tenant uuid, p_shift uuid) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM commerce.ind3_manager(p_tenant);
  DELETE FROM hr.sg_shifts WHERE id = p_shift AND tenant_id = p_tenant AND checked_in_at IS NULL;
  IF NOT FOUND THEN RAISE EXCEPTION 'Only a shift that has not started can be removed'; END IF;
END $$;

-- Check in or out. The guard themself, or a manager on their behalf. Check-out writes the hours to Attendance.
CREATE OR REPLACE FUNCTION hr.sg_clock(p_tenant uuid, p_shift uuid, p_action text) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE h hr.sg_shifts; r text := commerce.ind3_staff(p_tenant); att uuid;
BEGIN
  SELECT * INTO h FROM hr.sg_shifts WHERE id = p_shift AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Shift not found'; END IF;
  IF r NOT IN ('owner','admin') AND h.employee_id IS DISTINCT FROM hr.sg_me(p_tenant) THEN RAISE EXCEPTION 'This is not your shift'; END IF;
  IF p_action = 'in' THEN
    IF h.checked_in_at IS NOT NULL THEN RAISE EXCEPTION 'Already checked in'; END IF;
    UPDATE hr.sg_shifts SET checked_in_at = now() WHERE id = h.id RETURNING * INTO h;
  ELSIF p_action = 'out' THEN
    IF h.checked_in_at IS NULL THEN RAISE EXCEPTION 'Check in first'; END IF;
    IF h.checked_out_at IS NOT NULL THEN RAISE EXCEPTION 'Already checked out'; END IF;
    IF now() - h.checked_in_at > interval '24 hours' THEN RAISE EXCEPTION 'This shift ran over 24 hours. Ask a manager to fix the times in Attendance.'; END IF;
    INSERT INTO hr.attendance (tenant_id, employee_id, work_date, check_in, check_out, break_minutes, source, note, created_by)
      VALUES (p_tenant, h.employee_id, h.checked_in_at::date, h.checked_in_at, greatest(now(), h.checked_in_at + interval '1 minute'), 0, 'manual',
        left('Guard shift at ' || (SELECT name FROM hr.sg_sites WHERE id = h.site_id), 300), auth.uid())
      RETURNING id INTO att;
    UPDATE hr.sg_shifts SET checked_out_at = greatest(now(), h.checked_in_at + interval '1 minute'), attendance_id = att WHERE id = h.id RETURNING * INTO h;
  ELSE RAISE EXCEPTION 'Choose in or out';
  END IF;
  RETURN to_jsonb(h);
END $$;

-- A patrol scan: the guard scans the QR at a checkpoint (it opens this app); any signed-in member can log it
CREATE OR REPLACE FUNCTION hr.sg_scan(p_tenant uuid, p_code text, p_note text DEFAULT NULL) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE k hr.sg_checkpoints; x hr.sg_scans;
BEGIN
  PERFORM commerce.ind3_reader(p_tenant);
  SELECT * INTO k FROM hr.sg_checkpoints WHERE tenant_id = p_tenant AND code = upper(btrim(p_code));
  IF NOT FOUND THEN RAISE EXCEPTION 'This checkpoint code is not known here'; END IF;
  INSERT INTO hr.sg_scans (tenant_id, checkpoint_id, site_id, user_id, employee_id, note)
    VALUES (p_tenant, k.id, k.site_id, auth.uid(), hr.sg_me(p_tenant), nullif(btrim(p_note), '')) RETURNING * INTO x;
  RETURN to_jsonb(x) || jsonb_build_object('checkpoint', k.name, 'site', (SELECT name FROM hr.sg_sites WHERE id = k.site_id));
END $$;

CREATE OR REPLACE FUNCTION hr.sg_incident(p_tenant uuid, p_site uuid, p_severity text, p_title text, p_details text, p_occurred timestamptz) RETURNS uuid
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v uuid;
BEGIN
  PERFORM commerce.ind3_staff(p_tenant);
  IF NOT EXISTS (SELECT 1 FROM hr.sg_sites WHERE id = p_site AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Site not found'; END IF;
  IF coalesce(btrim(p_title), '') = '' THEN RAISE EXCEPTION 'Say what happened in a few words'; END IF;
  INSERT INTO hr.sg_incidents (tenant_id, site_id, occurred_at, severity, title, details, reported_by, employee_id)
    VALUES (p_tenant, p_site, coalesce(p_occurred, now()), coalesce(p_severity, 'low'), btrim(p_title), nullif(btrim(p_details), ''), auth.uid(), hr.sg_me(p_tenant))
    RETURNING id INTO v;
  RETURN v;
END $$;

CREATE OR REPLACE FUNCTION hr.sg_incident_close(p_tenant uuid, p_id uuid, p_note text) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM commerce.ind3_manager(p_tenant);
  UPDATE hr.sg_incidents SET status = 'closed', closed_note = nullif(btrim(p_note), ''), closed_by = auth.uid(), closed_at = now()
    WHERE id = p_id AND tenant_id = p_tenant AND status = 'open';
  IF NOT FOUND THEN RAISE EXCEPTION 'Incident not found or already closed'; END IF;
END $$;

-- Bill the client for worked guard-hours (checked in and out, not yet billed) up to a date. Confirmed first.
CREATE OR REPLACE FUNCTION hr.sg_bill_site(p_tenant uuid, p_site uuid, p_to date, p_confirm boolean) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE s hr.sg_sites; hrs numeric; n int; bill jsonb; f date; t date := coalesce(p_to, current_date);
BEGIN
  PERFORM commerce.ind3_manager(p_tenant);
  IF NOT coalesce(p_confirm, false) THEN RAISE EXCEPTION 'Confirm the invoice first'; END IF;
  SELECT * INTO s FROM hr.sg_sites WHERE id = p_site AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Site not found'; END IF;
  SELECT round(sum(extract(epoch FROM checked_out_at - checked_in_at) / 3600)::numeric, 2), count(*), min(checked_in_at::date)
    INTO hrs, n, f FROM hr.sg_shifts WHERE site_id = s.id AND checked_out_at IS NOT NULL AND invoice_id IS NULL AND checked_in_at::date <= t;
  IF coalesce(n, 0) = 0 THEN RAISE EXCEPTION 'No worked hours to bill at this site'; END IF;
  IF s.hourly_rate <= 0 THEN RAISE EXCEPTION 'Set the hourly rate for this site first'; END IF;
  bill := commerce.ind3_bill(p_tenant, s.customer_id, jsonb_build_array(jsonb_build_object('description',
    'Security guard hours at ' || s.name || ', ' || f || ' to ' || t || ' (' || n || ' shifts)', 'quantity', hrs, 'unit_price', s.hourly_rate)),
    'Guarding services, ' || s.name, NULL, NULL);
  UPDATE hr.sg_shifts SET invoice_id = (bill->>'invoice_id')::uuid WHERE site_id = s.id AND checked_out_at IS NOT NULL AND invoice_id IS NULL AND checked_in_at::date <= t;
  RETURN bill || jsonb_build_object('hours', hrs, 'shifts', n);
END $$;

-- =============================================================================================
-- Grants
-- =============================================================================================
DO $$
DECLARE f record;
BEGIN
  FOR f IN SELECT p.oid::regprocedure AS sig, p.proname FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
    WHERE (n.nspname = 'commerce' AND p.proname ~ '^(ind3_|jw_|pk_|cw_)') OR (n.nspname = 'scheduler' AND p.proname ~ '^fn_') OR (n.nspname = 'hr' AND p.proname ~ '^sg_') LOOP
    EXECUTE format('REVOKE ALL ON FUNCTION %s FROM PUBLIC, anon', f.sig);
    -- internal helpers stay private
    IF f.proname IN ('ind3_customer','ind3_bill','ind3_code','jw_rate','jw_price','jw_buyback_write','pk_fee','pk_plate','fn_case_json','sg_me','ind3_currency') THEN
      EXECUTE format('REVOKE ALL ON FUNCTION %s FROM authenticated', f.sig);
    ELSE
      EXECUTE format('GRANT EXECUTE ON FUNCTION %s TO authenticated', f.sig);
    END IF;
  END LOOP;
END $$;

NOTIFY pgrst, 'reload schema';
