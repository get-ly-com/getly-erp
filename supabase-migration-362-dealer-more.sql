-- 362: Car dealers, the rest of the pack
--   VIN decode results stored on the car (the screen asks the free NHTSA vPIC service), finance company applications
--   and payouts, paying off finance still owed on a trade-in, VAT on deals (standard or margin scheme), reconditioning
--   bills posted straight to vehicle stock, salesperson commission, registration and title paperwork, and classified
--   listings with a stock feed file.

-- ============ Columns ============
ALTER TABLE field.dealer_vehicles ADD COLUMN IF NOT EXISTS vin_decoded jsonb;
ALTER TABLE field.dealer_vehicles ADD COLUMN IF NOT EXISTS vat_qualifying boolean NOT NULL DEFAULT false;
ALTER TABLE field.dealer_settings ADD COLUMN IF NOT EXISTS vat_rate_id uuid REFERENCES accounting.tax_rates(id);
ALTER TABLE field.dealer_settings ADD COLUMN IF NOT EXISTS use_margin_scheme boolean NOT NULL DEFAULT false;
ALTER TABLE field.dealer_deals ADD COLUMN IF NOT EXISTS trade_in_payoff numeric(14,2) NOT NULL DEFAULT 0 CHECK (trade_in_payoff >= 0);
ALTER TABLE field.dealer_deals ADD COLUMN IF NOT EXISTS payoff_vendor_id uuid REFERENCES accounting.vendors(id);
ALTER TABLE field.dealer_deals ADD COLUMN IF NOT EXISTS payoff_bill_id uuid;
ALTER TABLE field.dealer_deals ADD COLUMN IF NOT EXISTS vat_scheme text NOT NULL DEFAULT 'none' CHECK (vat_scheme IN ('none','standard','margin'));
ALTER TABLE field.dealer_deals ADD COLUMN IF NOT EXISTS margin_vat numeric(14,2) NOT NULL DEFAULT 0;
ALTER TABLE field.dealer_deals ADD COLUMN IF NOT EXISTS extras_entry_id uuid;
ALTER TABLE field.dealer_recon_costs ADD COLUMN IF NOT EXISTS bill_id uuid;
ALTER TABLE field.dealer_recon_costs ADD COLUMN IF NOT EXISTS vendor_id uuid REFERENCES accounting.vendors(id);

-- ============ Tables ============
CREATE TABLE IF NOT EXISTS field.dealer_finance_apps (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  deal_id uuid NOT NULL REFERENCES field.dealer_deals(id) ON DELETE CASCADE,
  lender text NOT NULL,
  lender_customer_id uuid REFERENCES accounting.customers(id),
  amount numeric(14,2) NOT NULL CHECK (amount > 0),
  term_months int, apr numeric(6,3),
  status text NOT NULL DEFAULT 'submitted' CHECK (status IN ('submitted','approved','declined','withdrawn','paid_out')),
  reference text,
  dealer_commission numeric(14,2) NOT NULL DEFAULT 0 CHECK (dealer_commission >= 0),
  decided_at timestamptz,
  paid_on date, paid_amount numeric(14,2), commission_invoice_id uuid,
  notes text,
  created_by uuid, created_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS dealer_finance_apps_deal ON field.dealer_finance_apps (deal_id);

CREATE TABLE IF NOT EXISTS field.dealer_commission_plans (
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  user_id uuid NOT NULL,
  pct_of_profit numeric(6,3) NOT NULL DEFAULT 0 CHECK (pct_of_profit BETWEEN 0 AND 100),
  flat_per_car numeric(14,2) NOT NULL DEFAULT 0 CHECK (flat_per_car >= 0),
  updated_at timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (tenant_id, user_id)
);

CREATE TABLE IF NOT EXISTS field.dealer_commissions (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  deal_id uuid NOT NULL REFERENCES field.dealer_deals(id) ON DELETE CASCADE UNIQUE,
  user_id uuid NOT NULL,
  profit numeric(14,2) NOT NULL,
  amount numeric(14,2) NOT NULL CHECK (amount >= 0),
  status text NOT NULL DEFAULT 'owed' CHECK (status IN ('owed','paid')),
  entry_id uuid, paid_entry_id uuid, paid_on date,
  created_at timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS field.dealer_paperwork (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  vehicle_id uuid NOT NULL REFERENCES field.dealer_vehicles(id) ON DELETE CASCADE,
  deal_id uuid REFERENCES field.dealer_deals(id) ON DELETE SET NULL,
  kind text NOT NULL CHECK (kind IN ('registration','title_transfer','title_received','number_plates','emissions','other')),
  status text NOT NULL DEFAULT 'to_do' CHECK (status IN ('to_do','sent','done','not_needed')),
  reference text,
  due_on date, done_on date,
  fee numeric(14,2) NOT NULL DEFAULT 0 CHECK (fee >= 0),
  notes text,
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS dealer_paperwork_open ON field.dealer_paperwork (tenant_id, status);

CREATE TABLE IF NOT EXISTS field.dealer_listings (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  vehicle_id uuid NOT NULL REFERENCES field.dealer_vehicles(id) ON DELETE CASCADE,
  site text NOT NULL,
  status text NOT NULL DEFAULT 'live' CHECK (status IN ('draft','live','removed')),
  price numeric(14,2),
  url text,
  external_ref text,
  listed_on date NOT NULL DEFAULT current_date,
  removed_on date,
  leads int NOT NULL DEFAULT 0,
  created_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (vehicle_id, site)
);

DO $$
DECLARE t text;
BEGIN
  FOREACH t IN ARRAY ARRAY['dealer_finance_apps','dealer_commission_plans','dealer_commissions','dealer_paperwork','dealer_listings'] LOOP
    EXECUTE format('ALTER TABLE field.%I ENABLE ROW LEVEL SECURITY', t);
    EXECUTE format('REVOKE ALL ON field.%I FROM PUBLIC, anon, authenticated', t);
    EXECUTE format('DROP POLICY IF EXISTS tenant_read ON field.%I', t);
    EXECUTE format('CREATE POLICY tenant_read ON field.%I FOR SELECT TO authenticated USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = auth.uid()))', t);
    EXECUTE format('GRANT SELECT ON field.%I TO authenticated', t);
  END LOOP;
END $$;

-- ============ Helper accounts ============
-- Bills can't post to the Inventory account without a stock item, so dealer bills use two asset accounts made on first use:
-- 1410 Vehicle reconditioning (part of the car's cost until it sells) and 1420 Trade-in finance to settle (a clearing account).
CREATE OR REPLACE FUNCTION field.dealer_account(p_tenant uuid, p_code text, p_name text)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE a uuid;
BEGIN
  SELECT id INTO a FROM accounting.accounts WHERE tenant_id = p_tenant AND code = p_code;
  IF a IS NULL THEN
    INSERT INTO accounting.accounts (tenant_id, code, name, type, is_system, is_active, is_cash)
      VALUES (p_tenant, p_code, p_name, 'asset', false, true, false) RETURNING id INTO a;
  END IF;
  RETURN a;
END $$;
REVOKE ALL ON FUNCTION field.dealer_account(uuid,text,text) FROM PUBLIC, anon, authenticated;

-- ============ VIN decode ============
-- p_decoded is the vPIC "DecodeVinValues" result row. Blank make, model, year and variant are filled from it.
CREATE OR REPLACE FUNCTION field.dealer_store_vin_decode(p_tenant uuid, p_vehicle uuid, p_decoded jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v field.dealer_vehicles;
BEGIN
  PERFORM field.require_editor(p_tenant);
  SELECT * INTO v FROM field.dealer_vehicles WHERE id = p_vehicle AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Vehicle not found'; END IF;
  IF jsonb_typeof(p_decoded) <> 'object' THEN RAISE EXCEPTION 'Nothing to save'; END IF;
  IF nullif(p_decoded->>'VIN', '') IS NOT NULL AND upper(p_decoded->>'VIN') <> v.vin THEN RAISE EXCEPTION 'That decode is for a different VIN'; END IF;
  UPDATE field.dealer_vehicles SET vin_decoded = p_decoded,
    make = CASE WHEN coalesce(btrim(make), '') IN ('', '?') THEN coalesce(nullif(initcap(p_decoded->>'Make'), ''), make) ELSE make END,
    model = CASE WHEN coalesce(btrim(model), '') IN ('', '?') THEN coalesce(nullif(p_decoded->>'Model', ''), model) ELSE model END,
    year = coalesce(year, nullif(p_decoded->>'ModelYear', '')::int),
    variant = coalesce(variant, nullif(concat_ws(' ', nullif(p_decoded->>'Trim', ''), nullif(p_decoded->>'Series', '')), '')),
    updated_at = now()
  WHERE id = v.id RETURNING * INTO v;
  RETURN field.dealer_vehicle_json(v);
END $$;

-- ============ Deal terms: VAT and trade-in payoff ============
CREATE OR REPLACE FUNCTION field.dealer_save_vat(p_tenant uuid, p_rate uuid, p_margin boolean)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM field.require_manager(p_tenant);
  IF p_rate IS NOT NULL AND NOT EXISTS (SELECT 1 FROM accounting.tax_rates WHERE id = p_rate AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Tax rate not found'; END IF;
  INSERT INTO field.dealer_settings (tenant_id, vat_rate_id, use_margin_scheme) VALUES (p_tenant, p_rate, coalesce(p_margin, false))
  ON CONFLICT (tenant_id) DO UPDATE SET vat_rate_id = excluded.vat_rate_id, use_margin_scheme = excluded.use_margin_scheme, updated_at = now();
END $$;

CREATE OR REPLACE FUNCTION field.dealer_set_vat_qualifying(p_tenant uuid, p_vehicle uuid, p_qualifying boolean)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM field.require_editor(p_tenant);
  UPDATE field.dealer_vehicles SET vat_qualifying = coalesce(p_qualifying, false), updated_at = now() WHERE id = p_vehicle AND tenant_id = p_tenant AND status <> 'sold';
  IF NOT FOUND THEN RAISE EXCEPTION 'Vehicle not found or already sold'; END IF;
END $$;

-- p_data: trade_in_payoff, payoff_vendor_id (the lender owed on the trade-in), vat_scheme (none / standard / margin)
CREATE OR REPLACE FUNCTION field.dealer_set_deal_terms(p_tenant uuid, p_deal uuid, p_data jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE d field.dealer_deals; payoff numeric := round(coalesce(nullif(p_data->>'trade_in_payoff', '')::numeric, 0), 2);
  lender uuid := nullif(p_data->>'payoff_vendor_id', '')::uuid; sch text := coalesce(nullif(p_data->>'vat_scheme', ''), 'none'); s field.dealer_settings;
BEGIN
  PERFORM field.require_editor(p_tenant);
  SELECT * INTO d FROM field.dealer_deals WHERE id = p_deal AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Deal not found'; END IF;
  IF d.status <> 'draft' THEN RAISE EXCEPTION 'This deal is closed and can''t be changed'; END IF;
  IF payoff < 0 THEN RAISE EXCEPTION 'The payoff can''t be negative'; END IF;
  IF payoff > 0 AND d.trade_in_vehicle_id IS NULL THEN RAISE EXCEPTION 'Add the trade-in to the deal first'; END IF;
  IF payoff > 0 AND lender IS NULL THEN RAISE EXCEPTION 'Choose the finance company owed on the trade-in (add it as a supplier)'; END IF;
  IF lender IS NOT NULL AND NOT EXISTS (SELECT 1 FROM accounting.vendors WHERE id = lender AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Supplier not found'; END IF;
  IF sch NOT IN ('none','standard','margin') THEN RAISE EXCEPTION 'Choose no VAT, standard VAT or the margin scheme'; END IF;
  SELECT * INTO s FROM field.dealer_settings WHERE tenant_id = p_tenant;
  IF sch <> 'none' AND s.vat_rate_id IS NULL THEN RAISE EXCEPTION 'Choose your VAT rate in dealer settings first'; END IF;
  IF sch = 'margin' AND (SELECT vat_qualifying FROM field.dealer_vehicles WHERE id = d.vehicle_id) THEN
    RAISE EXCEPTION 'This car is VAT-qualifying, so it is sold with standard VAT, not the margin scheme';
  END IF;
  UPDATE field.dealer_deals SET trade_in_payoff = payoff, payoff_vendor_id = CASE WHEN payoff > 0 THEN lender END, vat_scheme = sch, updated_at = now()
    WHERE id = d.id RETURNING * INTO d;
  RETURN field.dealer_deal_json(d) || jsonb_build_object('trade_in_payoff', d.trade_in_payoff, 'vat_scheme', d.vat_scheme);
END $$;

-- ============ Finance company applications ============
CREATE OR REPLACE FUNCTION field.dealer_finance_apply(p_tenant uuid, p_deal uuid, p_data jsonb)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE d field.dealer_deals; saved uuid; amt numeric := round(nullif(p_data->>'amount', '')::numeric, 2);
BEGIN
  PERFORM field.require_editor(p_tenant);
  SELECT * INTO d FROM field.dealer_deals WHERE id = p_deal AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Deal not found'; END IF;
  IF d.status = 'cancelled' THEN RAISE EXCEPTION 'This deal is cancelled'; END IF;
  IF coalesce(btrim(p_data->>'lender'), '') = '' THEN RAISE EXCEPTION 'Enter the finance company'; END IF;
  amt := coalesce(amt, nullif(d.finance_amount, 0));
  IF coalesce(amt, 0) <= 0 THEN RAISE EXCEPTION 'Enter the amount to borrow'; END IF;
  INSERT INTO field.dealer_finance_apps (tenant_id, deal_id, lender, amount, term_months, apr, reference, dealer_commission, notes, created_by)
    VALUES (p_tenant, d.id, btrim(p_data->>'lender'), amt, nullif(p_data->>'term_months', '')::int, nullif(p_data->>'apr', '')::numeric,
      nullif(btrim(p_data->>'reference'), ''), coalesce(nullif(p_data->>'dealer_commission', '')::numeric, 0), nullif(btrim(p_data->>'notes'), ''), auth.uid())
    RETURNING id INTO saved;
  RETURN saved;
END $$;

-- Record the lender's answer. An approval sets the deal's finance amount and lender (while the deal is open).
CREATE OR REPLACE FUNCTION field.dealer_finance_decide(p_tenant uuid, p_app uuid, p_status text, p_reference text DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE f field.dealer_finance_apps; d field.dealer_deals;
BEGIN
  PERFORM field.require_editor(p_tenant);
  IF p_status NOT IN ('approved','declined','withdrawn') THEN RAISE EXCEPTION 'Choose approved, declined or withdrawn'; END IF;
  SELECT * INTO f FROM field.dealer_finance_apps WHERE id = p_app AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Application not found'; END IF;
  IF f.status NOT IN ('submitted','approved') THEN RAISE EXCEPTION 'This application is already %', f.status; END IF;
  UPDATE field.dealer_finance_apps SET status = p_status, decided_at = now(), reference = coalesce(nullif(btrim(p_reference), ''), reference) WHERE id = f.id RETURNING * INTO f;
  SELECT * INTO d FROM field.dealer_deals WHERE id = f.deal_id FOR UPDATE;
  IF p_status = 'approved' AND d.status = 'draft' THEN
    IF f.amount + d.deposit > d.sale_price + coalesce((SELECT sum(price) FROM field.dealer_deal_addons WHERE deal_id = d.id), 0) - d.trade_in_value + d.trade_in_payoff THEN
      RAISE EXCEPTION 'The loan and deposit come to more than the buyer owes';
    END IF;
    UPDATE field.dealer_deals SET finance_amount = f.amount, finance_company = f.lender, updated_at = now() WHERE id = d.id;
  END IF;
  RETURN to_jsonb(f);
END $$;

-- The lender pays out: the money is recorded against the car's invoice. Their commission to the dealer (if any) is invoiced to them.
CREATE OR REPLACE FUNCTION field.dealer_finance_payout(p_tenant uuid, p_app uuid, p_account uuid, p_date date, p_amount numeric, p_confirm boolean)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE f field.dealer_finance_apps; d field.dealer_deals; inv accounting.invoices; amt numeric; lender_cust uuid; cinv uuid;
BEGIN
  PERFORM field.require_editor(p_tenant);
  PERFORM accounting.require_member(p_tenant);
  IF NOT coalesce(p_confirm, false) THEN RAISE EXCEPTION 'Confirm the payout first'; END IF;
  SELECT * INTO f FROM field.dealer_finance_apps WHERE id = p_app AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Application not found'; END IF;
  IF f.status <> 'approved' THEN RAISE EXCEPTION 'Only an approved application can be paid out'; END IF;
  SELECT * INTO d FROM field.dealer_deals WHERE id = f.deal_id;
  IF d.status <> 'invoiced' OR d.invoice_id IS NULL THEN RAISE EXCEPTION 'Invoice the deal before recording the payout'; END IF;
  IF NOT EXISTS (SELECT 1 FROM accounting.accounts WHERE id = p_account AND tenant_id = p_tenant AND is_cash AND is_active) THEN RAISE EXCEPTION 'Choose the bank account the money went into'; END IF;
  SELECT * INTO inv FROM accounting.invoices WHERE id = d.invoice_id;
  amt := round(coalesce(p_amount, f.amount), 2);
  IF amt <= 0 THEN RAISE EXCEPTION 'Enter the amount paid'; END IF;
  IF amt > inv.amount - coalesce(inv.amount_paid, 0) THEN RAISE EXCEPTION 'That is more than is left to pay on invoice % (%)', inv.invoice_number, inv.amount - coalesce(inv.amount_paid, 0); END IF;
  PERFORM accounting.record_payment(p_tenant, inv.id, NULL, p_account, coalesce(p_date, current_date), amt, left('Finance payout from ' || f.lender || coalesce(' ref ' || f.reference, ''), 200), NULL);
  IF f.dealer_commission > 0 THEN
    SELECT id INTO lender_cust FROM accounting.customers WHERE tenant_id = p_tenant AND is_active AND lower(name) = lower(f.lender) LIMIT 1;
    IF lender_cust IS NULL THEN INSERT INTO accounting.customers (tenant_id, name) VALUES (p_tenant, f.lender) RETURNING id INTO lender_cust; END IF;
    cinv := accounting.issue_invoice_from_lines(p_tenant, lender_cust, coalesce(p_date, current_date), coalesce(p_date, current_date) + 30, NULL, NULL, NULL,
      jsonb_build_array(jsonb_build_object('description', 'Dealer commission, car deal #' || d.number, 'quantity', 1, 'unit_price', f.dealer_commission)),
      'Finance commission, car deal #' || d.number, true);
  END IF;
  UPDATE field.dealer_finance_apps SET status = 'paid_out', paid_on = coalesce(p_date, current_date), paid_amount = amt, lender_customer_id = lender_cust, commission_invoice_id = cinv
    WHERE id = f.id RETURNING * INTO f;
  RETURN to_jsonb(f);
END $$;

-- ============ Reconditioning bills to stock ============
-- A supplier bill for work on a stock car. The cost goes to vehicle stock (not expenses) and moves to cost of sales when the car sells.
CREATE OR REPLACE FUNCTION field.dealer_recon_bill(p_tenant uuid, p_vehicle uuid, p_vendor uuid, p_description text, p_amount numeric, p_date date, p_vendor_ref text)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v field.dealer_vehicles; s field.dealer_settings; acct uuid; v_bill uuid;
BEGIN
  PERFORM field.require_editor(p_tenant);
  PERFORM accounting.require_member(p_tenant);
  SELECT * INTO v FROM field.dealer_vehicles WHERE id = p_vehicle AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Vehicle not found'; END IF;
  IF v.status = 'sold' THEN RAISE EXCEPTION 'This car is sold. Its costs are closed.'; END IF;
  IF NOT EXISTS (SELECT 1 FROM accounting.vendors WHERE id = p_vendor AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Choose the supplier'; END IF;
  IF coalesce(btrim(p_description), '') = '' THEN RAISE EXCEPTION 'Say what the work was'; END IF;
  IF coalesce(p_amount, 0) <= 0 THEN RAISE EXCEPTION 'Enter what it cost'; END IF;
  SELECT * INTO s FROM field.dealer_settings WHERE tenant_id = p_tenant;
  acct := CASE WHEN s.stock_account_id IS NOT NULL AND s.stock_account_id <> accounting.account_by_code(p_tenant, '1400') THEN s.stock_account_id
    ELSE field.dealer_account(p_tenant, '1410', 'Vehicle reconditioning') END;
  INSERT INTO accounting.bills (tenant_id, vendor_id, vendor_ref, bill_date, line_items, amount, notes)
    VALUES (p_tenant, p_vendor, nullif(btrim(p_vendor_ref), ''), coalesce(p_date, current_date),
      jsonb_build_array(jsonb_build_object('description', left(btrim(p_description) || ', stock #' || v.stock_number || ' ' || v.make || ' ' || v.model, 300),
        'account_id', acct, 'amount', round(p_amount, 2))), round(p_amount, 2), 'Reconditioning, stock #' || v.stock_number)
    RETURNING id INTO v_bill;
  INSERT INTO field.dealer_recon_costs (tenant_id, vehicle_id, description, amount, spent_on, bill_id, vendor_id, created_by)
    VALUES (p_tenant, v.id, left(btrim(p_description), 300), round(p_amount, 2), coalesce(p_date, current_date), v_bill, p_vendor, auth.uid());
  RETURN field.dealer_vehicle(p_tenant, v.id) || jsonb_build_object('bill_id', v_bill);
END $$;

-- A billed recon cost is in the books, so it can't be removed here (void the bill instead)
CREATE OR REPLACE FUNCTION field.dealer_remove_cost(p_tenant uuid, p_cost uuid)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE c field.dealer_recon_costs;
BEGIN
  PERFORM field.require_editor(p_tenant);
  SELECT * INTO c FROM field.dealer_recon_costs WHERE id = p_cost AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Cost not found'; END IF;
  IF c.bill_id IS NOT NULL THEN RAISE EXCEPTION 'This cost came from a supplier bill. Void the bill in Accounting instead.'; END IF;
  IF (SELECT status FROM field.dealer_vehicles WHERE id = c.vehicle_id) = 'sold' THEN RAISE EXCEPTION 'This car is sold. Its costs are closed.'; END IF;
  DELETE FROM field.dealer_recon_costs WHERE id = c.id;
  RETURN field.dealer_vehicle(p_tenant, c.vehicle_id);
END $$;

-- ============ Commission ============
CREATE OR REPLACE FUNCTION field.dealer_save_commission_plan(p_tenant uuid, p_user uuid, p_pct numeric, p_flat numeric)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM field.require_manager(p_tenant);
  IF NOT EXISTS (SELECT 1 FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = p_user) THEN RAISE EXCEPTION 'Choose a team member'; END IF;
  IF coalesce(p_pct, 0) < 0 OR coalesce(p_pct, 0) > 100 OR coalesce(p_flat, 0) < 0 THEN RAISE EXCEPTION 'Check the percentage and amount'; END IF;
  INSERT INTO field.dealer_commission_plans (tenant_id, user_id, pct_of_profit, flat_per_car) VALUES (p_tenant, p_user, coalesce(p_pct, 0), coalesce(p_flat, 0))
  ON CONFLICT (tenant_id, user_id) DO UPDATE SET pct_of_profit = excluded.pct_of_profit, flat_per_car = excluded.flat_per_car, updated_at = now();
END $$;

CREATE OR REPLACE FUNCTION field.dealer_set_salesperson(p_tenant uuid, p_deal uuid, p_user uuid)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM field.require_editor(p_tenant);
  IF NOT EXISTS (SELECT 1 FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = p_user) THEN RAISE EXCEPTION 'Choose a team member'; END IF;
  UPDATE field.dealer_deals SET salesperson = p_user, updated_at = now() WHERE id = p_deal AND tenant_id = p_tenant AND status = 'draft';
  IF NOT FOUND THEN RAISE EXCEPTION 'Deal not found or already closed'; END IF;
END $$;

-- Pay commission that is owed: moves it from wages owed to the bank
CREATE OR REPLACE FUNCTION field.dealer_pay_commission(p_tenant uuid, p_commission uuid, p_account uuid, p_date date, p_confirm boolean)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE c field.dealer_commissions; e uuid;
BEGIN
  PERFORM field.require_manager(p_tenant);
  IF NOT coalesce(p_confirm, false) THEN RAISE EXCEPTION 'Confirm the payment first'; END IF;
  SELECT * INTO c FROM field.dealer_commissions WHERE id = p_commission AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Commission not found'; END IF;
  IF c.status = 'paid' THEN RAISE EXCEPTION 'Already paid'; END IF;
  IF NOT EXISTS (SELECT 1 FROM accounting.accounts WHERE id = p_account AND tenant_id = p_tenant AND is_cash AND is_active) THEN RAISE EXCEPTION 'Choose the bank account it is paid from'; END IF;
  IF c.amount > 0 THEN
    e := accounting.insert_entry(p_tenant, coalesce(p_date, current_date), 'Commission paid, car deal', 'manual', c.id, NULL,
      jsonb_build_array(jsonb_build_object('account_id', accounting.account_by_code(p_tenant, '2500'), 'debit', c.amount),
        jsonb_build_object('account_id', p_account, 'credit', c.amount)));
  END IF;
  UPDATE field.dealer_commissions SET status = 'paid', paid_entry_id = e, paid_on = coalesce(p_date, current_date) WHERE id = c.id RETURNING * INTO c;
  RETURN to_jsonb(c);
END $$;

-- ============ Paperwork ============
CREATE OR REPLACE FUNCTION field.dealer_save_paperwork(p_tenant uuid, p_id uuid, p_data jsonb)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE saved uuid; st text := coalesce(nullif(p_data->>'status', ''), 'to_do');
BEGIN
  PERFORM field.require_editor(p_tenant);
  IF st NOT IN ('to_do','sent','done','not_needed') THEN RAISE EXCEPTION 'Choose to do, sent, done or not needed'; END IF;
  IF p_id IS NULL THEN
    IF NOT EXISTS (SELECT 1 FROM field.dealer_vehicles WHERE id = nullif(p_data->>'vehicle_id', '')::uuid AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Choose the car'; END IF;
    INSERT INTO field.dealer_paperwork (tenant_id, vehicle_id, deal_id, kind, status, reference, due_on, done_on, fee, notes)
      VALUES (p_tenant, (p_data->>'vehicle_id')::uuid, nullif(p_data->>'deal_id', '')::uuid, coalesce(nullif(p_data->>'kind', ''), 'other'), st,
        nullif(btrim(p_data->>'reference'), ''), nullif(p_data->>'due_on', '')::date, CASE WHEN st = 'done' THEN coalesce(nullif(p_data->>'done_on', '')::date, current_date) END,
        coalesce(nullif(p_data->>'fee', '')::numeric, 0), nullif(btrim(p_data->>'notes'), ''))
      RETURNING id INTO saved;
  ELSE
    UPDATE field.dealer_paperwork SET status = st, reference = coalesce(nullif(btrim(p_data->>'reference'), ''), reference),
      due_on = coalesce(nullif(p_data->>'due_on', '')::date, due_on), done_on = CASE WHEN st = 'done' THEN coalesce(nullif(p_data->>'done_on', '')::date, done_on, current_date) END,
      fee = coalesce(nullif(p_data->>'fee', '')::numeric, fee), notes = coalesce(nullif(btrim(p_data->>'notes'), ''), notes)
    WHERE id = p_id AND tenant_id = p_tenant RETURNING id INTO saved;
    IF saved IS NULL THEN RAISE EXCEPTION 'Paperwork not found'; END IF;
  END IF;
  RETURN saved;
END $$;

-- ============ Classified listings ============
CREATE OR REPLACE FUNCTION field.dealer_save_listing(p_tenant uuid, p_vehicle uuid, p_data jsonb)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE saved uuid; v field.dealer_vehicles; st text := coalesce(nullif(p_data->>'status', ''), 'live');
BEGIN
  PERFORM field.require_editor(p_tenant);
  SELECT * INTO v FROM field.dealer_vehicles WHERE id = p_vehicle AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Vehicle not found'; END IF;
  IF coalesce(btrim(p_data->>'site'), '') = '' THEN RAISE EXCEPTION 'Enter the website name'; END IF;
  IF st NOT IN ('draft','live','removed') THEN RAISE EXCEPTION 'Choose draft, live or removed'; END IF;
  INSERT INTO field.dealer_listings (tenant_id, vehicle_id, site, status, price, url, external_ref, leads, removed_on)
    VALUES (p_tenant, v.id, btrim(p_data->>'site'), st, coalesce(nullif(p_data->>'price', '')::numeric, v.asking_price), nullif(btrim(p_data->>'url'), ''),
      nullif(btrim(p_data->>'external_ref'), ''), coalesce(nullif(p_data->>'leads', '')::int, 0), CASE WHEN st = 'removed' THEN current_date END)
  ON CONFLICT (vehicle_id, site) DO UPDATE SET status = excluded.status, price = excluded.price, url = coalesce(excluded.url, field.dealer_listings.url),
    external_ref = coalesce(excluded.external_ref, field.dealer_listings.external_ref), leads = greatest(field.dealer_listings.leads, excluded.leads),
    removed_on = excluded.removed_on
  RETURNING id INTO saved;
  RETURN saved;
END $$;

-- Rows for a stock feed file (CSV) that classified sites import. Sold cars drop out, and their live listings are marked removed.
CREATE OR REPLACE FUNCTION field.dealer_stock_feed(p_tenant uuid)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM field.require_member(p_tenant);
  UPDATE field.dealer_listings l SET status = 'removed', removed_on = current_date
    FROM field.dealer_vehicles v WHERE v.id = l.vehicle_id AND l.tenant_id = p_tenant AND l.status = 'live' AND v.status = 'sold';
  RETURN coalesce((SELECT jsonb_agg(jsonb_build_object('stock_number', v.stock_number, 'vin', v.vin, 'registration', v.registration, 'make', v.make,
      'model', v.model, 'variant', v.variant, 'year', v.year, 'colour', v.colour, 'mileage', v.mileage, 'price', v.asking_price,
      'status', CASE v.status WHEN 'reserved' THEN 'Reserved' ELSE 'Available' END,
      'fuel', v.vin_decoded->>'FuelTypePrimary', 'body', v.vin_decoded->>'BodyClass', 'engine_litres', v.vin_decoded->>'DisplacementL',
      'transmission', v.vin_decoded->>'TransmissionStyle', 'notes', v.notes) ORDER BY v.stock_number)
    FROM field.dealer_vehicles v WHERE v.tenant_id = p_tenant AND v.status IN ('in_stock','reserved') AND v.asking_price IS NOT NULL), '[]');
END $$;

-- ============ Closing the deal (replaces 195b) ============
-- Adds: VAT on lines (standard) or VAT inside the margin (margin scheme), the trade-in payoff (on the invoice and as a bill
-- to the lender), billed recon costs moved out of stock with the car, commission accrued, and paperwork to do.
CREATE OR REPLACE FUNCTION field.dealer_invoice_deal(p_tenant uuid, p_id uuid, p_confirm boolean, p_deposit_account uuid DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  d field.dealer_deals; v field.dealer_vehicles; ti field.dealer_vehicles; s field.dealer_settings;
  cust uuid; inv uuid; lines jsonb; stock_acct uuid; cost_acct uuid; revenue_acct uuid; entry_lines jsonb := '[]'; entry uuid; w uuid; label text;
  rate_id uuid; rate numeric; billed_recon numeric; all_recon numeric; addon_profit numeric; profit numeric; vat numeric := 0;
  plan field.dealer_commission_plans; comm numeric; comm_entry uuid; x_entry uuid; payoff_bill uuid;
BEGIN
  PERFORM field.require_editor(p_tenant);
  PERFORM accounting.require_member(p_tenant);
  IF NOT coalesce(p_confirm, false) THEN RAISE EXCEPTION 'Confirm the sale first'; END IF;
  SELECT * INTO d FROM field.dealer_deals WHERE id = p_id AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Deal not found'; END IF;
  IF d.status <> 'draft' THEN RAISE EXCEPTION 'This deal is already %', d.status; END IF;
  SELECT * INTO v FROM field.dealer_vehicles WHERE id = d.vehicle_id FOR UPDATE;
  IF v.status <> 'reserved' THEN RAISE EXCEPTION 'Stock #% isn''t reserved for this deal', v.stock_number; END IF;
  IF d.deposit > 0 AND NOT EXISTS (SELECT 1 FROM accounting.accounts WHERE id = p_deposit_account AND tenant_id = p_tenant AND is_cash AND is_active) THEN
    RAISE EXCEPTION 'Choose the cash or bank account the deposit went into';
  END IF;
  SELECT * INTO s FROM field.dealer_settings WHERE tenant_id = p_tenant;
  IF d.vat_scheme <> 'none' THEN
    rate_id := s.vat_rate_id;
    SELECT tr.rate INTO rate FROM accounting.tax_rates tr WHERE tr.id = rate_id;
    IF rate IS NULL THEN RAISE EXCEPTION 'Choose your VAT rate in dealer settings first'; END IF;
  END IF;

  cust := d.customer_id;
  IF cust IS NULL AND d.customer_email IS NOT NULL THEN
    SELECT id INTO cust FROM accounting.customers WHERE tenant_id = p_tenant AND is_active AND lower(email) = lower(d.customer_email) LIMIT 1;
  END IF;
  IF cust IS NULL THEN
    SELECT id INTO cust FROM accounting.customers WHERE tenant_id = p_tenant AND is_active AND lower(name) = lower(d.customer_name) AND email IS NOT DISTINCT FROM d.customer_email LIMIT 1;
  END IF;
  IF cust IS NULL THEN
    INSERT INTO accounting.customers (tenant_id, name, email, phone) VALUES (p_tenant, d.customer_name, d.customer_email, d.customer_phone) RETURNING id INTO cust;
  END IF;

  label := concat_ws(' ', v.year::text, v.make, v.model, v.variant);
  lines := jsonb_build_array(jsonb_build_object('description', left(label || ', VIN ' || v.vin || coalesce(', ' || v.mileage || ' km', '')
      || CASE WHEN d.vat_scheme = 'margin' THEN '. Second-hand goods, margin scheme' ELSE '' END, 300),
    'quantity', 1, 'unit_price', d.sale_price) || CASE WHEN d.vat_scheme = 'standard' THEN jsonb_build_object('tax_rate_id', rate_id) ELSE '{}'::jsonb END);
  lines := lines || coalesce((SELECT jsonb_agg(jsonb_build_object('description', a.description, 'quantity', 1, 'unit_price', a.price)
      || CASE WHEN d.vat_scheme <> 'none' THEN jsonb_build_object('tax_rate_id', rate_id) ELSE '{}'::jsonb END ORDER BY a.position)
    FROM field.dealer_deal_addons a WHERE a.deal_id = d.id AND a.price > 0), '[]');
  IF d.trade_in_vehicle_id IS NOT NULL THEN
    SELECT * INTO ti FROM field.dealer_vehicles WHERE id = d.trade_in_vehicle_id FOR UPDATE;
    lines := lines || jsonb_build_array(jsonb_build_object('description',
      left('Less trade-in: ' || concat_ws(' ', ti.year::text, ti.make, ti.model) || ', VIN ' || ti.vin, 300), 'quantity', 1, 'unit_price', -d.trade_in_value));
    IF d.trade_in_payoff > 0 THEN
      lines := lines || jsonb_build_array(jsonb_build_object('description', 'Finance still owed on the trade-in, paid off by us', 'quantity', 1, 'unit_price', d.trade_in_payoff));
    END IF;
  END IF;

  inv := accounting.issue_invoice_from_lines(p_tenant, cust, current_date, current_date, NULL, NULL, NULL, lines,
    left('Car sale, deal #' || d.number || ': ' || label || ' to ' || d.customer_name
      || CASE WHEN d.finance_amount > 0 THEN '. Finance ' || d.finance_amount || coalesce(' from ' || d.finance_company, '') ELSE '' END, 500),
    true);

  IF d.deposit > 0 THEN
    PERFORM accounting.record_payment(p_tenant, inv, NULL, p_deposit_account, current_date, d.deposit, 'Deposit, car deal #' || d.number, NULL);
  END IF;

  SELECT coalesce(sum(amount) FILTER (WHERE bill_id IS NOT NULL), 0), coalesce(sum(amount), 0) INTO billed_recon, all_recon
    FROM field.dealer_recon_costs WHERE vehicle_id = v.id;
  stock_acct := coalesce(s.stock_account_id, accounting.account_by_code(p_tenant, '1400'));
  cost_acct := coalesce(s.cost_account_id, accounting.account_by_code(p_tenant, '5000'));
  revenue_acct := accounting.account_by_code(p_tenant, '4000');

  IF coalesce(s.post_stock, true) THEN
    IF ti.id IS NOT NULL THEN
      entry_lines := entry_lines || jsonb_build_array(jsonb_build_object('account_id', stock_acct, 'debit', d.trade_in_value),
        jsonb_build_object('account_id', revenue_acct, 'credit', d.trade_in_value));
    END IF;
    IF v.purchase_cost + billed_recon > 0 THEN
      entry_lines := entry_lines || jsonb_build_array(jsonb_build_object('account_id', cost_acct, 'debit', v.purchase_cost + billed_recon),
        jsonb_build_object('account_id', stock_acct, 'credit', v.purchase_cost));
      IF billed_recon > 0 THEN
        entry_lines := entry_lines || jsonb_build_array(jsonb_build_object('account_id',
          CASE WHEN s.stock_account_id IS NOT NULL AND s.stock_account_id <> accounting.account_by_code(p_tenant, '1400') THEN s.stock_account_id
            ELSE field.dealer_account(p_tenant, '1410', 'Vehicle reconditioning') END, 'credit', billed_recon));
      END IF;
    END IF;
    entry_lines := (SELECT coalesce(jsonb_agg(x), '[]') FROM jsonb_array_elements(entry_lines) x
      WHERE coalesce((x->>'debit')::numeric, 0) + coalesce((x->>'credit')::numeric, 0) > 0);
    IF jsonb_array_length(entry_lines) >= 2 THEN
      entry := accounting.insert_entry(p_tenant, current_date, left('Car deal #' || d.number || ': stock in and cost of sale', 300),
        'stock_adjustment', d.id, NULL, entry_lines);
    END IF;
  END IF;

  -- Margin scheme: VAT is due on the margin (sale price less what the car cost to buy), and it sits inside the price
  IF d.vat_scheme = 'margin' AND d.sale_price > v.purchase_cost THEN
    vat := round((d.sale_price - v.purchase_cost) * rate / (100 + rate), 2);
    IF vat > 0 THEN
      x_entry := accounting.insert_entry(p_tenant, current_date, left('Car deal #' || d.number || ': VAT on the margin', 300), 'manual', d.id, NULL,
        jsonb_build_array(jsonb_build_object('account_id', revenue_acct, 'debit', vat),
          jsonb_build_object('account_id', accounting.account_by_code(p_tenant, '2100'), 'credit', vat)));
    END IF;
  END IF;

  -- Trade-in payoff: a bill to the lender through a clearing account, then moved off sales, so sales are unchanged.
  IF d.trade_in_payoff > 0 THEN
    INSERT INTO accounting.bills (tenant_id, vendor_id, vendor_ref, bill_date, line_items, amount, notes)
      VALUES (p_tenant, d.payoff_vendor_id, 'Deal ' || d.number, current_date,
        jsonb_build_array(jsonb_build_object('description', left('Settle finance on trade-in ' || concat_ws(' ', ti.make, ti.model) || ', VIN ' || ti.vin, 300),
          'account_id', field.dealer_account(p_tenant, '1420', 'Trade-in finance to settle'), 'amount', d.trade_in_payoff)), d.trade_in_payoff,
        'Trade-in payoff, car deal #' || d.number)
      RETURNING id INTO payoff_bill;
    PERFORM accounting.insert_entry(p_tenant, current_date, left('Car deal #' || d.number || ': trade-in payoff passed to the lender', 300), 'manual', d.id, NULL,
      jsonb_build_array(jsonb_build_object('account_id', revenue_acct, 'debit', d.trade_in_payoff),
        jsonb_build_object('account_id', field.dealer_account(p_tenant, '1420', 'Trade-in finance to settle'), 'credit', d.trade_in_payoff)));
  END IF;

  -- Commission on the profit after all prep costs and add-on costs
  SELECT coalesce(sum(price - cost), 0) INTO addon_profit FROM field.dealer_deal_addons WHERE deal_id = d.id;
  profit := d.sale_price - v.purchase_cost - all_recon + addon_profit - vat;
  SELECT * INTO plan FROM field.dealer_commission_plans WHERE tenant_id = p_tenant AND user_id = d.salesperson;
  IF FOUND THEN
    comm := round(plan.flat_per_car + greatest(profit, 0) * plan.pct_of_profit / 100, 2);
    IF comm > 0 THEN
      comm_entry := accounting.insert_entry(p_tenant, current_date, left('Commission, car deal #' || d.number, 300), 'manual', d.id, NULL,
        jsonb_build_array(jsonb_build_object('account_id', accounting.account_by_code(p_tenant, '6200'), 'debit', comm),
          jsonb_build_object('account_id', accounting.account_by_code(p_tenant, '2500'), 'credit', comm)));
    END IF;
    INSERT INTO field.dealer_commissions (tenant_id, deal_id, user_id, profit, amount, status, entry_id)
      VALUES (p_tenant, d.id, d.salesperson, profit, coalesce(comm, 0), CASE WHEN coalesce(comm, 0) = 0 THEN 'paid' ELSE 'owed' END, comm_entry);
  END IF;

  IF ti.id IS NOT NULL THEN
    UPDATE field.dealer_vehicles SET status = 'in_stock', purchase_cost = d.trade_in_value, purchased_on = current_date, updated_at = now() WHERE id = ti.id;
    INSERT INTO field.dealer_paperwork (tenant_id, vehicle_id, deal_id, kind, due_on, notes)
      VALUES (p_tenant, ti.id, d.id, 'title_received', current_date + 14, 'Get the title / logbook for the trade-in');
  END IF;
  INSERT INTO field.dealer_paperwork (tenant_id, vehicle_id, deal_id, kind, due_on, notes)
    VALUES (p_tenant, v.id, d.id, 'registration', current_date + 7, 'Register the car to ' || d.customer_name),
           (p_tenant, v.id, d.id, 'title_transfer', current_date + 14, 'Transfer the title / logbook to ' || d.customer_name);

  w := v.workshop_vehicle_id;
  IF w IS NULL THEN
    SELECT id INTO w FROM field.workshop_vehicles WHERE tenant_id = p_tenant
      AND (vin = v.vin OR (v.registration IS NOT NULL AND plate = field.workshop_plate_key(v.registration))) LIMIT 1;
  END IF;
  IF w IS NULL AND v.registration IS NOT NULL THEN
    INSERT INTO field.workshop_vehicles (tenant_id, plate, vin, make, model, year, colour, customer_id, owner_name, owner_phone, odometer_km, notes)
      VALUES (p_tenant, field.workshop_plate_key(v.registration), v.vin, v.make, v.model, v.year, v.colour, cust, d.customer_name, d.customer_phone, v.mileage,
        'Sold on car deal #' || d.number)
      ON CONFLICT DO NOTHING RETURNING id INTO w;
  ELSIF w IS NOT NULL THEN
    UPDATE field.workshop_vehicles SET customer_id = cust, owner_name = d.customer_name, owner_phone = d.customer_phone, updated_at = now() WHERE id = w;
  END IF;

  UPDATE field.dealer_vehicles SET status = 'sold', sold_deal_id = d.id, sold_on = current_date, workshop_vehicle_id = coalesce(w, workshop_vehicle_id), updated_at = now()
    WHERE id = v.id;
  UPDATE field.dealer_listings SET status = 'removed', removed_on = current_date WHERE vehicle_id = v.id AND status = 'live';
  UPDATE field.dealer_deals SET status = 'invoiced', customer_id = cust, invoice_id = inv, stock_entry_id = entry, invoiced_at = now(), updated_at = now(),
      margin_vat = vat, payoff_bill_id = payoff_bill, extras_entry_id = x_entry
    WHERE id = d.id RETURNING * INTO d;
  RETURN field.dealer_deal(p_tenant, d.id);
END $$;

-- ============ Screen data ============
CREATE OR REPLACE FUNCTION field.dealer_tools(p_tenant uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_set field.dealer_settings;
BEGIN
  PERFORM field.require_member(p_tenant);
  SELECT * INTO v_set FROM field.dealer_settings WHERE tenant_id = p_tenant;
  RETURN jsonb_build_object(
    'is_manager', field.is_manager(p_tenant),
    'currency', accounting.base_currency(p_tenant),
    'vat_rate_id', v_set.vat_rate_id, 'use_margin_scheme', coalesce(v_set.use_margin_scheme, false),
    'tax_rates', coalesce((SELECT jsonb_agg(jsonb_build_object('value', id, 'label', name || ' (' || rate || '%)') ORDER BY name) FROM accounting.tax_rates WHERE tenant_id = p_tenant AND is_active), '[]'),
    'vehicles', coalesce((SELECT jsonb_agg(jsonb_build_object('value', v.id, 'label', '#' || v.stock_number || ' ' || concat_ws(' ', v.year::text, v.make, v.model), 'vin', v.vin,
        'status', v.status, 'vat_qualifying', v.vat_qualifying, 'decoded', v.vin_decoded IS NOT NULL, 'asking_price', v.asking_price,
        'billed_recon', (SELECT coalesce(sum(amount), 0) FROM field.dealer_recon_costs c WHERE c.vehicle_id = v.id AND c.bill_id IS NOT NULL)) ORDER BY v.stock_number DESC)
      FROM field.dealer_vehicles v WHERE v.tenant_id = p_tenant AND v.status <> 'sold'), '[]'),
    'deals', coalesce((SELECT jsonb_agg(jsonb_build_object('value', d.id, 'label', 'Deal #' || d.number || ' ' || d.customer_name, 'number', d.number, 'status', d.status,
        'customer', d.customer_name, 'finance_amount', d.finance_amount, 'trade_in_payoff', d.trade_in_payoff, 'vat_scheme', d.vat_scheme, 'margin_vat', d.margin_vat,
        'salesperson', d.salesperson, 'has_trade_in', d.trade_in_vehicle_id IS NOT NULL) ORDER BY d.number DESC)
      FROM (SELECT * FROM field.dealer_deals WHERE tenant_id = p_tenant AND status <> 'cancelled' ORDER BY number DESC LIMIT 100) d), '[]'),
    'finance', coalesce((SELECT jsonb_agg(to_jsonb(f) || jsonb_build_object('deal_number', d.number, 'customer', d.customer_name, 'deal_status', d.status) ORDER BY f.created_at DESC)
      FROM field.dealer_finance_apps f JOIN field.dealer_deals d ON d.id = f.deal_id WHERE f.tenant_id = p_tenant), '[]'),
    'team', coalesce((SELECT jsonb_agg(jsonb_build_object('value', m.user_id, 'label', coalesce(u.raw_user_meta_data->>'full_name', u.email),
        'pct', p.pct_of_profit, 'flat', p.flat_per_car) ORDER BY u.email)
      FROM public.tenant_members m JOIN auth.users u ON u.id = m.user_id
      LEFT JOIN field.dealer_commission_plans p ON p.tenant_id = m.tenant_id AND p.user_id = m.user_id WHERE m.tenant_id = p_tenant), '[]'),
    'commissions', coalesce((SELECT jsonb_agg(to_jsonb(c) || jsonb_build_object('deal_number', d.number, 'person', u.email) ORDER BY c.created_at DESC)
      FROM field.dealer_commissions c JOIN field.dealer_deals d ON d.id = c.deal_id LEFT JOIN auth.users u ON u.id = c.user_id WHERE c.tenant_id = p_tenant), '[]'),
    'paperwork', coalesce((SELECT jsonb_agg(to_jsonb(p) || jsonb_build_object('car', '#' || v.stock_number || ' ' || v.make || ' ' || v.model, 'deal_number', d.number,
        'late', p.status IN ('to_do','sent') AND p.due_on < current_date) ORDER BY p.status = 'done', p.due_on NULLS LAST)
      FROM field.dealer_paperwork p JOIN field.dealer_vehicles v ON v.id = p.vehicle_id LEFT JOIN field.dealer_deals d ON d.id = p.deal_id
      WHERE p.tenant_id = p_tenant AND (p.status <> 'done' OR p.done_on >= current_date - 60)), '[]'),
    'listings', coalesce((SELECT jsonb_agg(to_jsonb(l) || jsonb_build_object('car', '#' || v.stock_number || ' ' || v.make || ' ' || v.model) ORDER BY l.listed_on DESC)
      FROM field.dealer_listings l JOIN field.dealer_vehicles v ON v.id = l.vehicle_id WHERE l.tenant_id = p_tenant AND l.status <> 'removed'), '[]'),
    'vendors', coalesce((SELECT jsonb_agg(jsonb_build_object('value', id, 'label', name) ORDER BY name) FROM accounting.vendors WHERE tenant_id = p_tenant AND is_active), '[]'),
    'cash_accounts', coalesce((SELECT jsonb_agg(jsonb_build_object('value', id, 'label', code || ' ' || name) ORDER BY code)
      FROM accounting.accounts WHERE tenant_id = p_tenant AND is_cash AND is_active), '[]'));
END $$;

DO $$
DECLARE f text;
BEGIN
  FOREACH f IN ARRAY ARRAY['field.dealer_store_vin_decode(uuid,uuid,jsonb)','field.dealer_save_vat(uuid,uuid,boolean)','field.dealer_set_vat_qualifying(uuid,uuid,boolean)',
    'field.dealer_set_deal_terms(uuid,uuid,jsonb)','field.dealer_finance_apply(uuid,uuid,jsonb)','field.dealer_finance_decide(uuid,uuid,text,text)',
    'field.dealer_finance_payout(uuid,uuid,uuid,date,numeric,boolean)','field.dealer_recon_bill(uuid,uuid,uuid,text,numeric,date,text)',
    'field.dealer_remove_cost(uuid,uuid)','field.dealer_save_commission_plan(uuid,uuid,numeric,numeric)','field.dealer_set_salesperson(uuid,uuid,uuid)',
    'field.dealer_pay_commission(uuid,uuid,uuid,date,boolean)','field.dealer_save_paperwork(uuid,uuid,jsonb)','field.dealer_save_listing(uuid,uuid,jsonb)',
    'field.dealer_stock_feed(uuid)','field.dealer_invoice_deal(uuid,uuid,boolean,uuid)','field.dealer_tools(uuid)'] LOOP
    EXECUTE format('REVOKE ALL ON FUNCTION %s FROM PUBLIC, anon', f);
    EXECUTE format('GRANT EXECUTE ON FUNCTION %s TO authenticated', f);
  END LOOP;
END $$;

NOTIFY pgrst, 'reload schema';
