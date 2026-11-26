-- 403: Jewellery and gold pack, the rest of it
--   Hallmarking: send pieces to a hallmarking centre in batches, record each piece's HUID, print tags.
--   Tax on making charges: separate tax codes for metal value, making charges and stones, applied on every sale.
--   Gold savings schemes: monthly instalments held as customer deposits, credited by weight (grams at that
--     day's rate) or by value with a bonus, and redeemed against a sale.
--   Repair and custom orders: take the job in, collect an advance, track it through the karigar, deliver and bill.
--   Live rates: a bullion provider pushes rates to a feed token (migration 400), or upload a CSV; spot prices are
--     turned into selling and buying rates with the shop's own markup.
--   Purity testing: tester results arrive by feed token, CSV or by hand and can be attached to a buy-back.
-- Money posts through accounting.issue_invoice_from_lines, accounting.record_payment and accounting.insert_entry.
-- Additive only.

ALTER TABLE commerce.jw_items ADD COLUMN IF NOT EXISTS huid text;
ALTER TABLE commerce.jw_items ADD COLUMN IF NOT EXISTS hallmark_status text NOT NULL DEFAULT 'none';
ALTER TABLE commerce.jw_items ADD COLUMN IF NOT EXISTS hallmark_centre text;
ALTER TABLE commerce.jw_items ADD COLUMN IF NOT EXISTS hallmarked_on date;
ALTER TABLE commerce.jw_items ADD COLUMN IF NOT EXISTS hallmark_batch_id uuid;
DO $$ BEGIN
  ALTER TABLE commerce.jw_items ADD CONSTRAINT jw_items_hallmark_status_chk CHECK (hallmark_status IN ('none','sent','hallmarked','rejected'));
EXCEPTION WHEN duplicate_object THEN NULL; END $$;
CREATE UNIQUE INDEX IF NOT EXISTS jw_items_huid_idx ON commerce.jw_items (tenant_id, huid) WHERE huid IS NOT NULL;

ALTER TABLE commerce.jw_settings ADD COLUMN IF NOT EXISTS metal_tax_rate_id uuid REFERENCES accounting.tax_rates(id);
ALTER TABLE commerce.jw_settings ADD COLUMN IF NOT EXISTS making_tax_rate_id uuid REFERENCES accounting.tax_rates(id);
ALTER TABLE commerce.jw_settings ADD COLUMN IF NOT EXISTS stone_tax_rate_id uuid REFERENCES accounting.tax_rates(id);
ALTER TABLE commerce.jw_settings ADD COLUMN IF NOT EXISTS repair_tax_rate_id uuid REFERENCES accounting.tax_rates(id);
ALTER TABLE commerce.jw_settings ADD COLUMN IF NOT EXISTS feed_sell_markup_pct numeric(6,3) NOT NULL DEFAULT 0;
ALTER TABLE commerce.jw_settings ADD COLUMN IF NOT EXISTS feed_buy_discount_pct numeric(6,3) NOT NULL DEFAULT 0;
ALTER TABLE commerce.jw_rates ADD COLUMN IF NOT EXISTS source text NOT NULL DEFAULT 'manual';
ALTER TABLE commerce.jw_buybacks ADD COLUMN IF NOT EXISTS purity_test_id uuid;

CREATE TABLE IF NOT EXISTS commerce.jw_hallmark_batches (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id),
  number int NOT NULL,
  centre text NOT NULL,
  sent_on date NOT NULL DEFAULT current_date,
  received_on date,
  status text NOT NULL DEFAULT 'sent' CHECK (status IN ('sent','received')),
  charges numeric(14,2),
  created_by uuid,
  created_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (tenant_id, number)
);
CREATE TABLE IF NOT EXISTS commerce.jw_schemes (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id),
  name text NOT NULL,
  mode text NOT NULL DEFAULT 'weight' CHECK (mode IN ('weight','value')),
  metal text NOT NULL DEFAULT 'gold',
  karat text NOT NULL DEFAULT '22K',
  months int NOT NULL CHECK (months BETWEEN 1 AND 60),
  bonus_instalments numeric(5,2) NOT NULL DEFAULT 0 CHECK (bonus_instalments >= 0),
  active boolean NOT NULL DEFAULT true,
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE TABLE IF NOT EXISTS commerce.jw_scheme_accounts (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id),
  number int NOT NULL,
  scheme_id uuid NOT NULL REFERENCES commerce.jw_schemes(id),
  customer_id uuid NOT NULL REFERENCES accounting.customers(id),
  started_on date NOT NULL DEFAULT current_date,
  monthly_amount numeric(14,2) NOT NULL CHECK (monthly_amount > 0),
  status text NOT NULL DEFAULT 'open' CHECK (status IN ('open','redeemed','closed')),
  redeemed_value numeric(14,2),
  redeemed_invoice_id uuid,
  redeemed_at timestamptz,
  created_by uuid,
  created_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (tenant_id, number)
);
CREATE TABLE IF NOT EXISTS commerce.jw_scheme_payments (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id),
  account_id uuid NOT NULL REFERENCES commerce.jw_scheme_accounts(id),
  paid_on date NOT NULL DEFAULT current_date,
  amount numeric(14,2) NOT NULL CHECK (amount > 0),
  method text NOT NULL,
  rate numeric(14,4),
  grams numeric(12,4),
  entry_id uuid,
  created_by uuid,
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE TABLE IF NOT EXISTS commerce.jw_orders (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id),
  number int NOT NULL,
  kind text NOT NULL CHECK (kind IN ('repair','custom')),
  customer_id uuid NOT NULL REFERENCES accounting.customers(id),
  description text NOT NULL,
  metal text,
  karat text,
  received_grams numeric(12,3),
  estimate numeric(14,2),
  advance_paid numeric(14,2) NOT NULL DEFAULT 0,
  advance_method text,
  due_date date,
  status text NOT NULL DEFAULT 'received' CHECK (status IN ('received','in_work','ready','delivered','cancelled')),
  karigar_job_id uuid REFERENCES commerce.jw_karigar_jobs(id),
  charge numeric(14,2),
  invoice_id uuid,
  delivered_at timestamptz,
  notes text,
  created_by uuid,
  created_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (tenant_id, number)
);
CREATE TABLE IF NOT EXISTS commerce.jw_purity_tests (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id),
  tested_at timestamptz NOT NULL DEFAULT now(),
  sample_ref text,
  device text,
  gold_pct numeric(6,3) CHECK (gold_pct BETWEEN 0 AND 100),
  silver_pct numeric(6,3) CHECK (silver_pct BETWEEN 0 AND 100),
  copper_pct numeric(6,3) CHECK (copper_pct BETWEEN 0 AND 100),
  other jsonb NOT NULL DEFAULT '{}',
  source text NOT NULL DEFAULT 'manual' CHECK (source IN ('manual','csv','feed')),
  buyback_id uuid REFERENCES commerce.jw_buybacks(id),
  created_by uuid,
  created_at timestamptz NOT NULL DEFAULT now()
);

DO $$ DECLARE t text; BEGIN
  FOREACH t IN ARRAY ARRAY['commerce.jw_hallmark_batches','commerce.jw_schemes','commerce.jw_scheme_accounts','commerce.jw_scheme_payments',
    'commerce.jw_orders','commerce.jw_purity_tests'] LOOP
    EXECUTE format('ALTER TABLE %s ENABLE ROW LEVEL SECURITY', t);
    EXECUTE format('REVOKE ALL ON %s FROM PUBLIC, anon, authenticated', t);
  END LOOP;
END $$;

-- Customer deposits (scheme instalments and order advances) and the cost of scheme bonuses / rate moves
CREATE OR REPLACE FUNCTION commerce.jw_accounts(p_tenant uuid) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM accounting.migration_ensure_account(p_tenant, '2360', 'Customer Deposits and Gold Schemes', 'liability');
  PERFORM accounting.migration_ensure_account(p_tenant, '6960', 'Gold Scheme Bonus and Rate Difference', 'expense');
END $$;

-- Applies a deposit (scheme or advance) of p_amount to an invoice: the deposit is released through the
-- payment method's account and recorded as a payment on the invoice, so the invoice shows as paid by it.
-- p_cost is the part the shop adds on top of what the customer paid in (bonus or gold price rise).
CREATE OR REPLACE FUNCTION commerce.jw_apply_deposit(p_tenant uuid, p_invoice uuid, p_paid_in numeric, p_amount numeric, p_method text, p_label text) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE acct uuid := commerce.account_for(p_tenant, coalesce(p_method, 'cash')); diff numeric := round(p_amount - p_paid_in, 2); lines jsonb;
BEGIN
  IF p_amount <= 0 THEN RETURN; END IF;
  PERFORM commerce.jw_accounts(p_tenant);
  lines := jsonb_build_array(jsonb_build_object('account_id', accounting.account_by_code(p_tenant, '2360'), 'debit', p_paid_in),
                             jsonb_build_object('account_id', acct, 'credit', p_amount));
  IF diff > 0 THEN lines := lines || jsonb_build_object('account_id', accounting.account_by_code(p_tenant, '6960'), 'debit', diff);
  ELSIF diff < 0 THEN lines := lines || jsonb_build_object('account_id', accounting.account_by_code(p_tenant, '6960'), 'credit', -diff); END IF;
  PERFORM accounting.insert_entry(p_tenant, current_date, p_label || ' applied to sale', 'manual', p_invoice, NULL, lines);
  PERFORM accounting.record_payment(p_tenant, p_invoice, NULL, acct, current_date, p_amount, p_label, NULL);
END $$;

-- ---------------------------------------------------------------- sale (tax, scheme, order advance)
-- Everything jw_sell did, plus: lines carry the shop's tax codes for metal, making and stones; an open
-- scheme account and/or an order's advance can pay part of it; whatever is left is paid by p_method.
CREATE OR REPLACE FUNCTION commerce.jw_sell_full(p_tenant uuid, p_items uuid[], p_customer_name text, p_phone text, p_method text, p_old_gold jsonb,
  p_confirm boolean, p_scheme_account uuid DEFAULT NULL, p_order uuid DEFAULT NULL, p_extra_lines jsonb DEFAULT NULL) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  i commerce.jw_items; rt commerce.jw_rates; pr jsonb; lines jsonb := coalesce(p_extra_lines, '[]'); cost numeric := 0; s commerce.jw_settings;
  cust uuid; bill jsonb; b commerce.jw_buybacks; n int := 0; inv accounting.invoices; scheme_value numeric := 0; sch jsonb; o commerce.jw_orders;
  adv numeric := 0; rest numeric; cnt int := coalesce(array_length(p_items, 1), 0);
BEGIN
  PERFORM commerce.ind3_staff(p_tenant);
  IF NOT coalesce(p_confirm, false) THEN RAISE EXCEPTION 'Confirm the sale first'; END IF;
  IF p_method NOT IN ('cash','card','bank') THEN RAISE EXCEPTION 'Choose cash, card or bank'; END IF;
  IF cnt = 0 AND jsonb_array_length(lines) = 0 THEN RAISE EXCEPTION 'Add at least one piece'; END IF;
  SELECT * INTO s FROM commerce.jw_settings WHERE tenant_id = p_tenant;
  IF p_order IS NOT NULL THEN
    SELECT * INTO o FROM commerce.jw_orders WHERE id = p_order AND tenant_id = p_tenant FOR UPDATE;
    IF o.id IS NULL THEN RAISE EXCEPTION 'Order not found'; END IF;
    IF o.status IN ('delivered','cancelled') THEN RAISE EXCEPTION 'This order is already %', o.status; END IF;
  END IF;
  FOR i IN SELECT * FROM commerce.jw_items WHERE tenant_id = p_tenant AND id = ANY(p_items) ORDER BY tag FOR UPDATE LOOP
    IF i.status <> 'in_stock' THEN RAISE EXCEPTION 'Piece % is already sold', i.tag; END IF;
    rt := commerce.jw_rate(p_tenant, i.metal, i.karat);
    pr := commerce.jw_price(i, rt.sell_rate);
    lines := lines || jsonb_build_array(jsonb_strip_nulls(jsonb_build_object('description',
      i.name || ' (' || i.tag || coalesce(', HUID ' || i.huid, '') || '), ' || i.karat || ' ' || i.metal || ' ' || i.net_weight || ' g at ' || rt.sell_rate || '/g',
      'quantity', 1, 'unit_price', (pr->>'metal_value')::numeric, 'tax_rate_id', s.metal_tax_rate_id)));
    IF (pr->>'making')::numeric > 0 THEN
      lines := lines || jsonb_build_array(jsonb_strip_nulls(jsonb_build_object('description', 'Making charges, ' || i.tag, 'quantity', 1,
        'unit_price', (pr->>'making')::numeric, 'tax_rate_id', s.making_tax_rate_id)));
    END IF;
    IF i.stone_value > 0 THEN
      lines := lines || jsonb_build_array(jsonb_strip_nulls(jsonb_build_object('description', 'Stones, ' || i.tag, 'quantity', 1,
        'unit_price', i.stone_value, 'tax_rate_id', s.stone_tax_rate_id)));
    END IF;
    UPDATE commerce.jw_items SET status = 'sold', sold_price = (pr->>'total')::numeric, sold_at = now() WHERE id = i.id;
    cost := cost + i.cost_value;
    n := n + 1;
  END LOOP;
  IF n <> cnt THEN RAISE EXCEPTION 'One of the pieces was not found'; END IF;
  cust := CASE WHEN o.id IS NOT NULL THEN o.customer_id ELSE commerce.ind3_customer(p_tenant, p_customer_name, p_phone) END;
  bill := commerce.ind3_bill(p_tenant, cust, lines, CASE WHEN o.id IS NOT NULL THEN initcap(o.kind) || ' order J-' || o.number ELSE 'Jewellery sale' END, NULL, NULL);
  SELECT * INTO inv FROM accounting.invoices WHERE id = (bill->>'invoice_id')::uuid;
  IF cnt > 0 THEN UPDATE commerce.jw_items SET invoice_id = inv.id WHERE tenant_id = p_tenant AND id = ANY(p_items); END IF;
  IF cost > 0 THEN
    PERFORM accounting.insert_entry(p_tenant, current_date, 'Cost of jewellery sold, ' || inv.invoice_number, 'manual', inv.id, NULL,
      accounting.transfer_lines(p_tenant, '5000', '1400', cost));
  END IF;
  IF p_scheme_account IS NOT NULL THEN
    sch := commerce.jw_scheme_redeem_to(p_tenant, p_scheme_account, inv.id, cust, p_method);
    scheme_value := (sch->>'applied')::numeric;
  END IF;
  IF o.id IS NOT NULL AND o.advance_paid > 0 THEN
    SELECT amount - amount_paid - amount_credited INTO rest FROM accounting.invoices WHERE id = inv.id;
    adv := least(o.advance_paid, rest);
    PERFORM commerce.jw_apply_deposit(p_tenant, inv.id, adv, adv, coalesce(o.advance_method, p_method), 'Advance on order J-' || o.number);
  END IF;
  IF o.id IS NOT NULL THEN
    UPDATE commerce.jw_orders SET status = 'delivered', invoice_id = inv.id, delivered_at = now(),
      charge = inv.amount, advance_paid = advance_paid - adv WHERE id = o.id;
  END IF;
  SELECT amount - amount_paid - amount_credited INTO rest FROM accounting.invoices WHERE id = inv.id;
  IF rest > 0 THEN
    PERFORM accounting.record_payment(p_tenant, inv.id, NULL, commerce.account_for(p_tenant, p_method), current_date, rest,
      initcap(p_method) || ' for ' || inv.invoice_number, NULL);
  END IF;
  IF p_old_gold IS NOT NULL AND coalesce((p_old_gold->>'gross_weight')::numeric, 0) > 0 THEN
    b := commerce.jw_buyback_write(p_tenant, cust, p_old_gold->>'metal', p_old_gold->>'karat', (p_old_gold->>'gross_weight')::numeric,
      (p_old_gold->>'purity_pct')::numeric, 'exchange', p_method, inv.id);
    IF nullif(p_old_gold->>'purity_test_id', '') IS NOT NULL THEN
      UPDATE commerce.jw_purity_tests SET buyback_id = b.id WHERE id = (p_old_gold->>'purity_test_id')::uuid AND tenant_id = p_tenant;
      UPDATE commerce.jw_buybacks SET purity_test_id = (p_old_gold->>'purity_test_id')::uuid WHERE id = b.id;
    END IF;
  END IF;
  RETURN jsonb_build_object('invoice_id', inv.id, 'invoice_number', inv.invoice_number, 'amount', inv.amount, 'tax', inv.tax_amount, 'paid', true,
    'pieces', n, 'old_gold_value', coalesce(b.value, 0), 'scheme_value', scheme_value, 'advance_used', adv,
    'to_collect', coalesce(rest, 0) - coalesce(b.value, 0));
END $$;

-- The original register sale keeps its signature and now carries the tax codes
CREATE OR REPLACE FUNCTION commerce.jw_sell(p_tenant uuid, p_items uuid[], p_customer_name text, p_phone text, p_method text, p_old_gold jsonb, p_confirm boolean)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  RETURN commerce.jw_sell_full(p_tenant, p_items, p_customer_name, p_phone, p_method, p_old_gold, p_confirm, NULL, NULL, NULL);
END $$;

-- p_data: {metal_tax_rate_id, making_tax_rate_id, stone_tax_rate_id, repair_tax_rate_id, feed_sell_markup_pct, feed_buy_discount_pct}
CREATE OR REPLACE FUNCTION commerce.jw_tax_save(p_tenant uuid, p_data jsonb) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE k text;
BEGIN
  PERFORM commerce.ind3_manager(p_tenant);
  FOREACH k IN ARRAY ARRAY['metal_tax_rate_id','making_tax_rate_id','stone_tax_rate_id','repair_tax_rate_id'] LOOP
    IF nullif(p_data->>k, '') IS NOT NULL AND NOT EXISTS (SELECT 1 FROM accounting.tax_rates WHERE id = (p_data->>k)::uuid AND tenant_id = p_tenant) THEN
      RAISE EXCEPTION 'Tax rate not found';
    END IF;
  END LOOP;
  INSERT INTO commerce.jw_settings (tenant_id) VALUES (p_tenant) ON CONFLICT (tenant_id) DO NOTHING;
  UPDATE commerce.jw_settings SET metal_tax_rate_id = nullif(p_data->>'metal_tax_rate_id', '')::uuid,
    making_tax_rate_id = nullif(p_data->>'making_tax_rate_id', '')::uuid, stone_tax_rate_id = nullif(p_data->>'stone_tax_rate_id', '')::uuid,
    repair_tax_rate_id = nullif(p_data->>'repair_tax_rate_id', '')::uuid,
    feed_sell_markup_pct = coalesce(nullif(p_data->>'feed_sell_markup_pct', '')::numeric, feed_sell_markup_pct),
    feed_buy_discount_pct = coalesce(nullif(p_data->>'feed_buy_discount_pct', '')::numeric, feed_buy_discount_pct), updated_at = now()
  WHERE tenant_id = p_tenant;
END $$;

-- ---------------------------------------------------------------- hallmarking
CREATE OR REPLACE FUNCTION commerce.jw_hallmark_send(p_tenant uuid, p_items uuid[], p_centre text) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE num int; v uuid; n int;
BEGIN
  PERFORM commerce.ind3_staff(p_tenant);
  IF coalesce(btrim(p_centre), '') = '' THEN RAISE EXCEPTION 'Enter the hallmarking centre'; END IF;
  IF coalesce(array_length(p_items, 1), 0) = 0 THEN RAISE EXCEPTION 'Choose the pieces to send'; END IF;
  IF EXISTS (SELECT 1 FROM commerce.jw_items WHERE tenant_id = p_tenant AND id = ANY(p_items) AND (status <> 'in_stock' OR hallmark_status IN ('sent','hallmarked'))) THEN
    RAISE EXCEPTION 'Only pieces in stock that are not hallmarked or already at a centre can be sent';
  END IF;
  PERFORM pg_advisory_xact_lock(hashtext('jw_hallmark' || p_tenant::text));
  SELECT coalesce(max(number), 0) + 1 INTO num FROM commerce.jw_hallmark_batches WHERE tenant_id = p_tenant;
  INSERT INTO commerce.jw_hallmark_batches (tenant_id, number, centre, created_by) VALUES (p_tenant, num, left(btrim(p_centre), 160), auth.uid()) RETURNING id INTO v;
  UPDATE commerce.jw_items SET hallmark_status = 'sent', hallmark_centre = left(btrim(p_centre), 160), hallmark_batch_id = v
  WHERE tenant_id = p_tenant AND id = ANY(p_items);
  GET DIAGNOSTICS n = ROW_COUNT;
  IF n <> array_length(p_items, 1) THEN RAISE EXCEPTION 'One of the pieces was not found'; END IF;
  RETURN jsonb_build_object('batch_id', v, 'number', num, 'pieces', n);
END $$;

-- p_results: [{item_id, huid, passed (default true)}]. Pieces left out stay with the centre.
CREATE OR REPLACE FUNCTION commerce.jw_hallmark_receive(p_tenant uuid, p_batch uuid, p_results jsonb, p_charges numeric DEFAULT NULL) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE bt commerce.jw_hallmark_batches; x jsonb; h text; ok int := 0; bad int := 0;
BEGIN
  PERFORM commerce.ind3_staff(p_tenant);
  SELECT * INTO bt FROM commerce.jw_hallmark_batches WHERE id = p_batch AND tenant_id = p_tenant FOR UPDATE;
  IF bt.id IS NULL THEN RAISE EXCEPTION 'Hallmarking batch not found'; END IF;
  FOR x IN SELECT * FROM jsonb_array_elements(coalesce(p_results, '[]')) LOOP
    IF NOT EXISTS (SELECT 1 FROM commerce.jw_items WHERE id = (x->>'item_id')::uuid AND tenant_id = p_tenant AND hallmark_batch_id = bt.id AND hallmark_status = 'sent') THEN
      RAISE EXCEPTION 'A piece in the results was not sent in this batch';
    END IF;
    IF coalesce((x->>'passed')::boolean, true) THEN
      h := upper(btrim(x->>'huid'));
      IF h IS NULL OR h !~ '^[A-Z0-9]{6}$' THEN RAISE EXCEPTION 'HUID must be 6 letters or numbers (got "%")', coalesce(x->>'huid', ''); END IF;
      IF EXISTS (SELECT 1 FROM commerce.jw_items WHERE tenant_id = p_tenant AND huid = h AND id <> (x->>'item_id')::uuid) THEN RAISE EXCEPTION 'HUID % is already on another piece', h; END IF;
      UPDATE commerce.jw_items SET huid = h, hallmark_status = 'hallmarked', hallmarked_on = current_date WHERE id = (x->>'item_id')::uuid;
      ok := ok + 1;
    ELSE
      UPDATE commerce.jw_items SET hallmark_status = 'rejected' WHERE id = (x->>'item_id')::uuid;
      bad := bad + 1;
    END IF;
  END LOOP;
  UPDATE commerce.jw_hallmark_batches SET charges = coalesce(p_charges, charges),
    status = CASE WHEN EXISTS (SELECT 1 FROM commerce.jw_items WHERE hallmark_batch_id = bt.id AND hallmark_status = 'sent') THEN 'sent' ELSE 'received' END,
    received_on = current_date WHERE id = bt.id;
  RETURN jsonb_build_object('hallmarked', ok, 'rejected', bad);
END $$;

-- Record a HUID on a piece that came in already hallmarked
CREATE OR REPLACE FUNCTION commerce.jw_huid_set(p_tenant uuid, p_item uuid, p_huid text) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE h text := upper(btrim(p_huid));
BEGIN
  PERFORM commerce.ind3_staff(p_tenant);
  IF h IS NULL OR h !~ '^[A-Z0-9]{6}$' THEN RAISE EXCEPTION 'HUID must be 6 letters or numbers'; END IF;
  IF EXISTS (SELECT 1 FROM commerce.jw_items WHERE tenant_id = p_tenant AND huid = h AND id <> p_item) THEN RAISE EXCEPTION 'HUID % is already on another piece', h; END IF;
  UPDATE commerce.jw_items SET huid = h, hallmark_status = 'hallmarked', hallmarked_on = coalesce(hallmarked_on, current_date)
  WHERE id = p_item AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Piece not found'; END IF;
END $$;

-- Tags for printing: piece, karat, weights, HUID and today's price
CREATE OR REPLACE FUNCTION commerce.jw_tags(p_tenant uuid, p_items uuid[]) RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM commerce.ind3_reader(p_tenant);
  RETURN coalesce((SELECT jsonb_agg(jsonb_build_object('id', i.id, 'tag', i.tag, 'name', i.name, 'metal', i.metal, 'karat', i.karat,
      'gross_weight', i.gross_weight, 'net_weight', i.net_weight, 'huid', i.huid, 'stone_value', i.stone_value,
      'price', (SELECT commerce.jw_price(i, x.sell_rate) FROM commerce.jw_rates x WHERE x.tenant_id = p_tenant AND x.rate_date = current_date AND x.metal = i.metal AND x.karat = i.karat))
      ORDER BY i.tag)
    FROM commerce.jw_items i WHERE i.tenant_id = p_tenant AND i.id = ANY(p_items)), '[]');
END $$;

-- ---------------------------------------------------------------- gold savings schemes
CREATE OR REPLACE FUNCTION commerce.jw_scheme_save(p_tenant uuid, p_data jsonb, p_id uuid DEFAULT NULL) RETURNS uuid
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v uuid := p_id;
BEGIN
  PERFORM commerce.ind3_manager(p_tenant);
  IF coalesce(btrim(p_data->>'name'), '') = '' THEN RAISE EXCEPTION 'Name the scheme'; END IF;
  IF coalesce(nullif(p_data->>'months', '')::int, 0) <= 0 THEN RAISE EXCEPTION 'Enter how many monthly instalments'; END IF;
  IF v IS NULL THEN
    INSERT INTO commerce.jw_schemes (tenant_id, name, months) VALUES (p_tenant, btrim(p_data->>'name'), (p_data->>'months')::int) RETURNING id INTO v;
  ELSIF NOT EXISTS (SELECT 1 FROM commerce.jw_schemes WHERE id = v AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Scheme not found'; END IF;
  UPDATE commerce.jw_schemes SET name = left(btrim(p_data->>'name'), 120), mode = coalesce(nullif(p_data->>'mode', ''), 'weight'),
    metal = coalesce(nullif(p_data->>'metal', ''), 'gold'), karat = upper(coalesce(nullif(btrim(p_data->>'karat'), ''), '22K')),
    months = (p_data->>'months')::int, bonus_instalments = coalesce(nullif(p_data->>'bonus_instalments', '')::numeric, 0),
    active = coalesce((p_data->>'active')::boolean, true)
  WHERE id = v;
  RETURN v;
END $$;

CREATE OR REPLACE FUNCTION commerce.jw_scheme_join(p_tenant uuid, p_scheme uuid, p_customer_name text, p_phone text, p_monthly numeric) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE num int; v uuid;
BEGIN
  PERFORM commerce.ind3_staff(p_tenant);
  IF NOT EXISTS (SELECT 1 FROM commerce.jw_schemes WHERE id = p_scheme AND tenant_id = p_tenant AND active) THEN RAISE EXCEPTION 'Scheme not found'; END IF;
  IF coalesce(btrim(p_customer_name), '') = '' THEN RAISE EXCEPTION 'Enter the customer''s name'; END IF;
  IF coalesce(p_monthly, 0) <= 0 THEN RAISE EXCEPTION 'Enter the monthly instalment'; END IF;
  PERFORM pg_advisory_xact_lock(hashtext('jw_scheme' || p_tenant::text));
  SELECT coalesce(max(number), 0) + 1 INTO num FROM commerce.jw_scheme_accounts WHERE tenant_id = p_tenant;
  INSERT INTO commerce.jw_scheme_accounts (tenant_id, number, scheme_id, customer_id, monthly_amount, created_by)
    VALUES (p_tenant, num, p_scheme, commerce.ind3_customer(p_tenant, p_customer_name, p_phone), round(p_monthly, 2), auth.uid()) RETURNING id INTO v;
  RETURN jsonb_build_object('id', v, 'number', num);
END $$;

-- Takes an instalment. Weight schemes credit grams at today's selling rate for the scheme's karat.
CREATE OR REPLACE FUNCTION commerce.jw_scheme_pay(p_tenant uuid, p_account uuid, p_amount numeric, p_method text) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE a commerce.jw_scheme_accounts; sc commerce.jw_schemes; rt commerce.jw_rates; g numeric; je uuid; v uuid;
BEGIN
  PERFORM commerce.ind3_staff(p_tenant);
  IF p_method NOT IN ('cash','card','bank') THEN RAISE EXCEPTION 'Choose cash, card or bank'; END IF;
  IF coalesce(p_amount, 0) <= 0 THEN RAISE EXCEPTION 'Enter the amount paid'; END IF;
  SELECT * INTO a FROM commerce.jw_scheme_accounts WHERE id = p_account AND tenant_id = p_tenant FOR UPDATE;
  IF a.id IS NULL THEN RAISE EXCEPTION 'Scheme account not found'; END IF;
  IF a.status <> 'open' THEN RAISE EXCEPTION 'This scheme account is %', a.status; END IF;
  SELECT * INTO sc FROM commerce.jw_schemes WHERE id = a.scheme_id;
  IF sc.mode = 'weight' THEN
    rt := commerce.jw_rate(p_tenant, sc.metal, sc.karat);
    g := round(p_amount / rt.sell_rate, 4);
  END IF;
  PERFORM commerce.jw_accounts(p_tenant);
  je := accounting.insert_entry(p_tenant, current_date, format('Gold scheme instalment, account S-%s', a.number), 'manual', a.id, NULL,
    jsonb_build_array(jsonb_build_object('account_id', commerce.account_for(p_tenant, p_method), 'debit', round(p_amount, 2)),
                      jsonb_build_object('account_id', accounting.account_by_code(p_tenant, '2360'), 'credit', round(p_amount, 2))));
  INSERT INTO commerce.jw_scheme_payments (tenant_id, account_id, amount, method, rate, grams, entry_id, created_by)
    VALUES (p_tenant, a.id, round(p_amount, 2), p_method, rt.sell_rate, g, je, auth.uid()) RETURNING id INTO v;
  RETURN commerce.jw_scheme_value(p_tenant, a.id) || jsonb_build_object('payment_id', v, 'grams', g);
END $$;

-- What a scheme account is worth today
CREATE OR REPLACE FUNCTION commerce.jw_scheme_value(p_tenant uuid, p_account uuid) RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE a commerce.jw_scheme_accounts; sc commerce.jw_schemes; paid numeric; g numeric; cnt int; today_rate numeric; val numeric; bonus numeric := 0; complete boolean;
BEGIN
  SELECT * INTO a FROM commerce.jw_scheme_accounts WHERE id = p_account AND tenant_id = p_tenant;
  IF a.id IS NULL THEN RAISE EXCEPTION 'Scheme account not found'; END IF;
  SELECT * INTO sc FROM commerce.jw_schemes WHERE id = a.scheme_id;
  SELECT coalesce(sum(amount), 0), coalesce(sum(grams), 0), count(*) INTO paid, g, cnt FROM commerce.jw_scheme_payments WHERE account_id = a.id;
  complete := cnt >= sc.months;
  IF complete THEN bonus := round(a.monthly_amount * sc.bonus_instalments, 2); END IF;
  IF sc.mode = 'weight' THEN
    SELECT sell_rate INTO today_rate FROM commerce.jw_rates WHERE tenant_id = p_tenant AND rate_date = current_date AND metal = sc.metal AND karat = sc.karat;
    val := CASE WHEN today_rate IS NULL THEN NULL ELSE round((g + CASE WHEN complete AND bonus > 0 THEN bonus / nullif((SELECT avg(p.rate) FROM commerce.jw_scheme_payments p WHERE p.account_id = a.id), 0) ELSE 0 END) * today_rate, 2) END;
  ELSE
    val := paid + bonus;
  END IF;
  RETURN jsonb_build_object('paid', paid, 'grams', g, 'instalments', cnt, 'months', sc.months, 'complete', complete, 'bonus', bonus,
    'value_today', val, 'mode', sc.mode, 'rate_today', today_rate);
END $$;

-- Redeems an open scheme against an invoice (used by jw_sell_full)
CREATE OR REPLACE FUNCTION commerce.jw_scheme_redeem_to(p_tenant uuid, p_account uuid, p_invoice uuid, p_customer uuid, p_method text) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE a commerce.jw_scheme_accounts; v jsonb; worth numeric; paid numeric; bal numeric; amt numeric;
BEGIN
  SELECT * INTO a FROM commerce.jw_scheme_accounts WHERE id = p_account AND tenant_id = p_tenant FOR UPDATE;
  IF a.id IS NULL THEN RAISE EXCEPTION 'Scheme account not found'; END IF;
  IF a.status <> 'open' THEN RAISE EXCEPTION 'This scheme account is %', a.status; END IF;
  IF a.customer_id <> p_customer THEN RAISE EXCEPTION 'The scheme belongs to a different customer'; END IF;
  v := commerce.jw_scheme_value(p_tenant, a.id);
  IF (v->>'value_today') IS NULL THEN RAISE EXCEPTION 'Enter today''s rates first'; END IF;
  worth := (v->>'value_today')::numeric;
  paid := (v->>'paid')::numeric;
  IF worth <= 0 THEN RAISE EXCEPTION 'Nothing has been paid into this scheme'; END IF;
  SELECT amount - amount_paid - amount_credited INTO bal FROM accounting.invoices WHERE id = p_invoice;
  IF worth > bal THEN RAISE EXCEPTION 'The scheme is worth %, more than this sale (%). Add more pieces.', worth, bal; END IF;
  amt := worth;
  PERFORM commerce.jw_apply_deposit(p_tenant, p_invoice, paid, amt, p_method, 'Gold scheme S-' || a.number);
  UPDATE commerce.jw_scheme_accounts SET status = 'redeemed', redeemed_value = amt, redeemed_invoice_id = p_invoice, redeemed_at = now() WHERE id = a.id;
  RETURN v || jsonb_build_object('applied', amt);
END $$;

-- Closes a scheme early and pays the customer back what they paid in (no bonus). Managers only.
CREATE OR REPLACE FUNCTION commerce.jw_scheme_close(p_tenant uuid, p_account uuid, p_method text) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE a commerce.jw_scheme_accounts; paid numeric;
BEGIN
  PERFORM commerce.ind3_manager(p_tenant);
  IF p_method NOT IN ('cash','card','bank') THEN RAISE EXCEPTION 'Choose how the money goes back'; END IF;
  SELECT * INTO a FROM commerce.jw_scheme_accounts WHERE id = p_account AND tenant_id = p_tenant FOR UPDATE;
  IF a.id IS NULL OR a.status <> 'open' THEN RAISE EXCEPTION 'Only open scheme accounts can be closed'; END IF;
  SELECT coalesce(sum(amount), 0) INTO paid FROM commerce.jw_scheme_payments WHERE account_id = a.id;
  IF paid > 0 THEN
    PERFORM commerce.jw_accounts(p_tenant);
    PERFORM accounting.insert_entry(p_tenant, current_date, format('Gold scheme S-%s closed and refunded', a.number), 'manual', a.id, NULL,
      accounting.transfer_lines(p_tenant, '2360', (SELECT code FROM accounting.accounts WHERE id = commerce.account_for(p_tenant, p_method)), paid));
  END IF;
  UPDATE commerce.jw_scheme_accounts SET status = 'closed', redeemed_value = paid, redeemed_at = now() WHERE id = a.id;
  RETURN jsonb_build_object('refunded', paid);
END $$;

-- ---------------------------------------------------------------- repair and custom orders
CREATE OR REPLACE FUNCTION commerce.jw_order_save(p_tenant uuid, p_data jsonb) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE num int; v uuid;
BEGIN
  PERFORM commerce.ind3_staff(p_tenant);
  IF coalesce(p_data->>'kind', '') NOT IN ('repair','custom') THEN RAISE EXCEPTION 'Choose repair or custom order'; END IF;
  IF coalesce(btrim(p_data->>'customer_name'), '') = '' THEN RAISE EXCEPTION 'Enter the customer''s name'; END IF;
  IF coalesce(btrim(p_data->>'description'), '') = '' THEN RAISE EXCEPTION 'Describe the work'; END IF;
  PERFORM pg_advisory_xact_lock(hashtext('jw_order' || p_tenant::text));
  SELECT coalesce(max(number), 0) + 1 INTO num FROM commerce.jw_orders WHERE tenant_id = p_tenant;
  INSERT INTO commerce.jw_orders (tenant_id, number, kind, customer_id, description, metal, karat, received_grams, estimate, due_date, notes, created_by)
    VALUES (p_tenant, num, p_data->>'kind', commerce.ind3_customer(p_tenant, p_data->>'customer_name', p_data->>'phone'), left(btrim(p_data->>'description'), 500),
      nullif(p_data->>'metal', ''), nullif(upper(btrim(p_data->>'karat')), ''), nullif(p_data->>'received_grams', '')::numeric,
      nullif(p_data->>'estimate', '')::numeric, nullif(p_data->>'due_date', '')::date, nullif(btrim(p_data->>'notes'), ''), auth.uid())
    RETURNING id INTO v;
  RETURN jsonb_build_object('id', v, 'number', num);
END $$;

CREATE OR REPLACE FUNCTION commerce.jw_order_advance(p_tenant uuid, p_order uuid, p_amount numeric, p_method text) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE o commerce.jw_orders;
BEGIN
  PERFORM commerce.ind3_staff(p_tenant);
  IF p_method NOT IN ('cash','card','bank') THEN RAISE EXCEPTION 'Choose cash, card or bank'; END IF;
  IF coalesce(p_amount, 0) <= 0 THEN RAISE EXCEPTION 'Enter the advance'; END IF;
  SELECT * INTO o FROM commerce.jw_orders WHERE id = p_order AND tenant_id = p_tenant FOR UPDATE;
  IF o.id IS NULL THEN RAISE EXCEPTION 'Order not found'; END IF;
  IF o.status IN ('delivered','cancelled') THEN RAISE EXCEPTION 'This order is already %', o.status; END IF;
  IF o.advance_method IS NOT NULL AND o.advance_method <> p_method THEN RAISE EXCEPTION 'Take further advances by % like the first one', o.advance_method; END IF;
  PERFORM commerce.jw_accounts(p_tenant);
  PERFORM accounting.insert_entry(p_tenant, current_date, format('Advance on order J-%s', o.number), 'manual', o.id, NULL,
    jsonb_build_array(jsonb_build_object('account_id', commerce.account_for(p_tenant, p_method), 'debit', round(p_amount, 2)),
                      jsonb_build_object('account_id', accounting.account_by_code(p_tenant, '2360'), 'credit', round(p_amount, 2))));
  UPDATE commerce.jw_orders SET advance_paid = advance_paid + round(p_amount, 2), advance_method = p_method WHERE id = o.id;
END $$;

-- Moves an order along: in_work (optionally with a karigar job), ready, or cancelled (advance refunded)
CREATE OR REPLACE FUNCTION commerce.jw_order_status(p_tenant uuid, p_order uuid, p_status text, p_karigar_job uuid DEFAULT NULL) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE o commerce.jw_orders;
BEGIN
  PERFORM commerce.ind3_staff(p_tenant);
  IF p_status NOT IN ('received','in_work','ready','cancelled') THEN RAISE EXCEPTION 'Choose the new status'; END IF;
  SELECT * INTO o FROM commerce.jw_orders WHERE id = p_order AND tenant_id = p_tenant FOR UPDATE;
  IF o.id IS NULL THEN RAISE EXCEPTION 'Order not found'; END IF;
  IF o.status IN ('delivered','cancelled') THEN RAISE EXCEPTION 'This order is already %', o.status; END IF;
  IF p_karigar_job IS NOT NULL AND NOT EXISTS (SELECT 1 FROM commerce.jw_karigar_jobs WHERE id = p_karigar_job AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Karigar job not found'; END IF;
  IF p_status = 'cancelled' AND o.advance_paid > 0 THEN
    PERFORM commerce.ind3_manager(p_tenant);
    PERFORM accounting.insert_entry(p_tenant, current_date, format('Advance refunded, order J-%s cancelled', o.number), 'manual', o.id, NULL,
      accounting.transfer_lines(p_tenant, '2360', (SELECT code FROM accounting.accounts WHERE id = commerce.account_for(p_tenant, o.advance_method)), o.advance_paid));
  END IF;
  UPDATE commerce.jw_orders SET status = p_status, karigar_job_id = coalesce(p_karigar_job, karigar_job_id),
    advance_paid = CASE WHEN p_status = 'cancelled' THEN 0 ELSE advance_paid END WHERE id = o.id;
END $$;

-- Deliver: a repair is billed at p_charge (repair tax code); a custom order sells the finished piece(s).
-- The advance comes off; the rest is paid by p_method.
CREATE OR REPLACE FUNCTION commerce.jw_order_deliver(p_tenant uuid, p_order uuid, p_charge numeric, p_items uuid[], p_method text, p_confirm boolean) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE o commerce.jw_orders; s commerce.jw_settings; extra jsonb := '[]';
BEGIN
  PERFORM commerce.ind3_staff(p_tenant);
  SELECT * INTO o FROM commerce.jw_orders WHERE id = p_order AND tenant_id = p_tenant;
  IF o.id IS NULL THEN RAISE EXCEPTION 'Order not found'; END IF;
  SELECT * INTO s FROM commerce.jw_settings WHERE tenant_id = p_tenant;
  IF coalesce(p_charge, 0) > 0 THEN
    extra := jsonb_build_array(jsonb_strip_nulls(jsonb_build_object('description', initcap(o.kind) || ': ' || o.description, 'quantity', 1,
      'unit_price', round(p_charge, 2), 'tax_rate_id', CASE WHEN o.kind = 'repair' THEN s.repair_tax_rate_id ELSE s.making_tax_rate_id END)));
  END IF;
  IF coalesce(array_length(p_items, 1), 0) = 0 AND jsonb_array_length(extra) = 0 THEN RAISE EXCEPTION 'Enter the charge or choose the finished piece'; END IF;
  RETURN commerce.jw_sell_full(p_tenant, coalesce(p_items, '{}'), NULL, NULL, p_method, NULL, p_confirm, NULL, o.id, extra);
END $$;

-- ---------------------------------------------------------------- live rates and purity tester
-- rows: [{metal, karat, purity, sell_rate, buy_rate}] or [{metal, karat, purity, rate}] where rate is the
-- spot price per gram of pure metal; the shop's markup/discount turns it into selling and buying rates.
CREATE OR REPLACE FUNCTION commerce.jw_rates_take(p_tenant uuid, p_rows jsonb, p_source text) RETURNS int
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE x jsonb; n int := 0; pur numeric; sr numeric; br numeric; s commerce.jw_settings; met text;
BEGIN
  SELECT * INTO s FROM commerce.jw_settings WHERE tenant_id = p_tenant;
  FOR x IN SELECT * FROM jsonb_array_elements(p_rows) LOOP
    met := lower(btrim(coalesce(x->>'metal', 'gold')));
    IF met NOT IN ('gold','silver','platinum') THEN RAISE EXCEPTION 'Unknown metal "%"', met; END IF;
    IF coalesce(btrim(x->>'karat'), '') = '' THEN RAISE EXCEPTION 'Each rate needs a karat or fineness, like 22K or 925'; END IF;
    pur := nullif(x->>'purity', '')::numeric;
    IF pur IS NULL THEN RAISE EXCEPTION 'Each rate needs its purity, like 91.6'; END IF;
    IF pur > 1 THEN pur := pur / 100; END IF;
    IF nullif(x->>'rate', '') IS NOT NULL THEN
      sr := round((x->>'rate')::numeric * pur * (1 + coalesce(s.feed_sell_markup_pct, 0) / 100), 4);
      br := round((x->>'rate')::numeric * pur * (1 - coalesce(s.feed_buy_discount_pct, 0) / 100), 4);
    ELSE
      sr := nullif(x->>'sell_rate', '')::numeric; br := nullif(x->>'buy_rate', '')::numeric;
    END IF;
    IF coalesce(sr, 0) <= 0 OR coalesce(br, 0) <= 0 THEN RAISE EXCEPTION 'Each rate needs a selling and buying price, or a spot rate'; END IF;
    IF sr < br THEN RAISE EXCEPTION 'The buying rate for % is above the selling rate', x->>'karat'; END IF;
    INSERT INTO commerce.jw_rates (tenant_id, rate_date, metal, karat, purity, sell_rate, buy_rate, created_by, source)
      VALUES (p_tenant, current_date, met, upper(btrim(x->>'karat')), pur, sr, br, auth.uid(), p_source)
    ON CONFLICT (tenant_id, rate_date, metal, karat) DO UPDATE SET purity = EXCLUDED.purity, sell_rate = EXCLUDED.sell_rate, buy_rate = EXCLUDED.buy_rate,
      created_by = EXCLUDED.created_by, created_at = now(), source = EXCLUDED.source;
    n := n + 1;
  END LOOP;
  RETURN n;
END $$;

CREATE OR REPLACE FUNCTION commerce.jw_rates_import(p_tenant uuid, p_rows jsonb) RETURNS int
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM commerce.ind3_manager(p_tenant);
  IF jsonb_typeof(p_rows) <> 'array' OR jsonb_array_length(p_rows) = 0 THEN RAISE EXCEPTION 'There are no rates to add'; END IF;
  RETURN commerce.jw_rates_take(p_tenant, p_rows, 'csv');
END $$;

-- rows: [{sample_ref, device, gold_pct, silver_pct, copper_pct, tested_at, ...other elements}]
CREATE OR REPLACE FUNCTION commerce.jw_purity_take(p_tenant uuid, p_rows jsonb, p_source text) RETURNS int
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE x jsonb; n int := 0;
BEGIN
  FOR x IN SELECT * FROM jsonb_array_elements(p_rows) LOOP
    IF nullif(x->>'gold_pct', '') IS NULL AND nullif(x->>'silver_pct', '') IS NULL THEN RAISE EXCEPTION 'Each test needs the gold or silver percent'; END IF;
    INSERT INTO commerce.jw_purity_tests (tenant_id, tested_at, sample_ref, device, gold_pct, silver_pct, copper_pct, other, source, created_by)
      VALUES (p_tenant, coalesce(nullif(x->>'tested_at', '')::timestamptz, now()), nullif(btrim(x->>'sample_ref'), ''), nullif(btrim(x->>'device'), ''),
        nullif(x->>'gold_pct', '')::numeric, nullif(x->>'silver_pct', '')::numeric, nullif(x->>'copper_pct', '')::numeric,
        x - 'sample_ref' - 'device' - 'gold_pct' - 'silver_pct' - 'copper_pct' - 'tested_at', p_source, auth.uid());
    n := n + 1;
  END LOOP;
  RETURN n;
END $$;

CREATE OR REPLACE FUNCTION commerce.jw_purity_import(p_tenant uuid, p_rows jsonb) RETURNS int
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM commerce.ind3_staff(p_tenant);
  IF jsonb_typeof(p_rows) <> 'array' OR jsonb_array_length(p_rows) = 0 THEN RAISE EXCEPTION 'There are no test results to add'; END IF;
  RETURN commerce.jw_purity_take(p_tenant, p_rows, CASE WHEN jsonb_array_length(p_rows) = 1 THEN 'manual' ELSE 'csv' END);
END $$;

-- Buy old gold using a purity test's gold percent
CREATE OR REPLACE FUNCTION commerce.jw_buyback_tested(p_tenant uuid, p_test uuid, p_customer_name text, p_phone text, p_karat text, p_gross numeric, p_method text, p_confirm boolean)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE t commerce.jw_purity_tests; r jsonb;
BEGIN
  PERFORM commerce.ind3_staff(p_tenant);
  SELECT * INTO t FROM commerce.jw_purity_tests WHERE id = p_test AND tenant_id = p_tenant FOR UPDATE;
  IF t.id IS NULL THEN RAISE EXCEPTION 'Test result not found'; END IF;
  IF t.buyback_id IS NOT NULL THEN RAISE EXCEPTION 'This test is already used on a buy-back'; END IF;
  IF coalesce(t.gold_pct, 0) <= 0 THEN RAISE EXCEPTION 'This test has no gold percent'; END IF;
  r := commerce.jw_buyback(p_tenant, p_customer_name, p_phone, 'gold', p_karat, p_gross, t.gold_pct, p_method, p_confirm);
  UPDATE commerce.jw_purity_tests SET buyback_id = (r->>'id')::uuid WHERE id = t.id;
  UPDATE commerce.jw_buybacks SET purity_test_id = t.id WHERE id = (r->>'id')::uuid;
  RETURN r;
END $$;

-- ---------------------------------------------------------------- one call for the page
CREATE OR REPLACE FUNCTION commerce.jw_more(p_tenant uuid) RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE r text := commerce.ind3_reader(p_tenant); s commerce.jw_settings;
BEGIN
  SELECT * INTO s FROM commerce.jw_settings WHERE tenant_id = p_tenant;
  RETURN jsonb_build_object('can_manage', r IN ('owner','admin'), 'currency', commerce.ind3_currency(p_tenant),
    'settings', jsonb_build_object('metal_tax_rate_id', s.metal_tax_rate_id, 'making_tax_rate_id', s.making_tax_rate_id, 'stone_tax_rate_id', s.stone_tax_rate_id,
      'repair_tax_rate_id', s.repair_tax_rate_id, 'feed_sell_markup_pct', coalesce(s.feed_sell_markup_pct, 0), 'feed_buy_discount_pct', coalesce(s.feed_buy_discount_pct, 0)),
    'tax_rates', coalesce((SELECT jsonb_agg(jsonb_build_object('id', id, 'name', name, 'rate', rate) ORDER BY name) FROM accounting.tax_rates WHERE tenant_id = p_tenant AND is_active), '[]'),
    'rates', coalesce((SELECT jsonb_agg(to_jsonb(x) ORDER BY x.metal, x.purity DESC) FROM commerce.jw_rates x WHERE x.tenant_id = p_tenant AND x.rate_date = current_date), '[]'),
    'items', coalesce((SELECT jsonb_agg(jsonb_build_object('id', i.id, 'tag', i.tag, 'name', i.name, 'metal', i.metal, 'karat', i.karat, 'net_weight', i.net_weight,
        'huid', i.huid, 'hallmark_status', i.hallmark_status, 'hallmark_centre', i.hallmark_centre, 'hallmark_batch_id', i.hallmark_batch_id) ORDER BY i.tag)
      FROM commerce.jw_items i WHERE i.tenant_id = p_tenant AND i.status = 'in_stock'), '[]'),
    'batches', coalesce((SELECT jsonb_agg(to_jsonb(b) || jsonb_build_object('pieces', (SELECT count(*) FROM commerce.jw_items WHERE hallmark_batch_id = b.id)) ORDER BY b.number DESC)
      FROM commerce.jw_hallmark_batches b WHERE b.tenant_id = p_tenant), '[]'),
    'schemes', coalesce((SELECT jsonb_agg(to_jsonb(x) ORDER BY x.name) FROM commerce.jw_schemes x WHERE x.tenant_id = p_tenant), '[]'),
    'scheme_accounts', coalesce((SELECT jsonb_agg(to_jsonb(a) || jsonb_build_object('customer', c.name, 'phone', c.phone, 'scheme', sc.name)
        || commerce.jw_scheme_value(p_tenant, a.id) ORDER BY a.status, a.number DESC)
      FROM commerce.jw_scheme_accounts a JOIN accounting.customers c ON c.id = a.customer_id JOIN commerce.jw_schemes sc ON sc.id = a.scheme_id WHERE a.tenant_id = p_tenant), '[]'),
    'orders', coalesce((SELECT jsonb_agg(to_jsonb(o) || jsonb_build_object('customer', c.name, 'phone', c.phone,
        'karigar_job_number', (SELECT number FROM commerce.jw_karigar_jobs WHERE id = o.karigar_job_id)) ORDER BY (o.status IN ('delivered','cancelled')), o.due_date NULLS LAST, o.number DESC)
      FROM commerce.jw_orders o JOIN accounting.customers c ON c.id = o.customer_id WHERE o.tenant_id = p_tenant), '[]'),
    'jobs', coalesce((SELECT jsonb_agg(jsonb_build_object('id', j.id, 'number', j.number, 'work', j.work, 'status', j.status) ORDER BY j.number DESC)
      FROM commerce.jw_karigar_jobs j WHERE j.tenant_id = p_tenant), '[]'),
    'tests', coalesce((SELECT jsonb_agg(to_jsonb(t) ORDER BY t.tested_at DESC) FROM (SELECT * FROM commerce.jw_purity_tests WHERE tenant_id = p_tenant ORDER BY tested_at DESC LIMIT 200) t), '[]'));
END $$;

-- ---------------------------------------------------------------- grants
DO $$ DECLARE f record; BEGIN
  FOR f IN SELECT p.oid::regprocedure::text AS sig, p.proname FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
    WHERE n.nspname = 'commerce' AND p.proname IN ('jw_accounts','jw_apply_deposit','jw_sell_full','jw_sell','jw_tax_save','jw_hallmark_send','jw_hallmark_receive',
      'jw_huid_set','jw_tags','jw_scheme_save','jw_scheme_join','jw_scheme_pay','jw_scheme_value','jw_scheme_redeem_to','jw_scheme_close','jw_order_save',
      'jw_order_advance','jw_order_status','jw_order_deliver','jw_rates_take','jw_rates_import','jw_purity_take','jw_purity_import','jw_buyback_tested','jw_more')
  LOOP
    EXECUTE format('REVOKE ALL ON FUNCTION %s FROM PUBLIC, anon', f.sig);
    IF f.proname IN ('jw_accounts','jw_apply_deposit','jw_scheme_redeem_to','jw_rates_take','jw_purity_take','jw_scheme_value') THEN
      EXECUTE format('REVOKE ALL ON FUNCTION %s FROM authenticated', f.sig);
    ELSE
      EXECUTE format('GRANT EXECUTE ON FUNCTION %s TO authenticated', f.sig);
    END IF;
  END LOOP;
END $$;

NOTIFY pgrst, 'reload schema';
