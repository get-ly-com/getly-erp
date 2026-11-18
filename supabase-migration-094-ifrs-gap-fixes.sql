-- Run after supabase-migration-086 (and 083, 084, 085, 078).
-- IFRS gap fixes for recently built features. Everything posts through accounting.insert_entry.
--
-- 1. IFRS 16 lease modification and early termination (source 'lease_modification').
--    Modification: from a date (all months ending on or before it must be posted), take a new payment,
--    a new number of remaining months and/or a new rate. The liability is remeasured at the PV of the
--    revised remaining payments at the revised rate. The difference adjusts the ROU asset
--    (increase: Dr 1550 / Cr 2600; decrease: Dr 2600 / Cr 1550, with any part that would take the ROU
--    asset below zero credited to 7000). Unposted months are replaced by a new schedule that unwinds
--    the new liability and depreciates the new ROU carrying amount straight-line over the remaining months.
--    Termination: Dr 2600 remaining liability, Dr 1595 depreciation to date, Cr 1550 gross ROU,
--    Cr bank any termination payment, difference to 7000 Gain or Loss. Unposted months are removed.
-- 2. IAS 2 NRV reversal (source 'nrv_reversal'): when NRV recovers, stock value goes back up to the
--    lower of NRV and original cost (cost_before / quantity of the earliest write-down not yet reversed,
--    times quantity on hand), and never by more than the write-downs not yet reversed.
--    Dr 1400 / Cr 5110; stock_value and avg_cost go up, so stock still equals GL 1400.
-- 3. IAS 21 bank revaluation (source 'fx_revaluation'): a cash account can be given a currency
--    (accounting.cash_account_currency). The GL keeps base currency only, so at each period end the
--    user enters the account's balance in its own currency (accounting.cash_foreign_balances, e.g. from
--    the bank statement). run_fx_bank_revaluation restates it at the closing rate (latest saved
--    exchange rate on or before the date), posts restated - GL balance to the bank account against 7110,
--    and reverses it the next day like migration 078. Runs are kept in accounting.fx_bank_revaluations,
--    separately from invoice/bill runs, so run_fx_revaluation is untouched.
-- 4. IAS 37 discounting: provisions get an optional discount_rate (% a year). run_provision_unwinding
--    posts, for every open recognised provision with a rate, balance x rate x days/365 from the last
--    unwind (or the recognition date) to the chosen date, as a time-weighted sum over the balance in
--    each stretch between movements. It posts through move_provision as an 'unwind' (Dr 7200 / Cr 2700).

-- 1. IFRS 16 --------------------------------------------------------------------------------------
INSERT INTO accounting.accounts (tenant_id, code, name, type, is_system, is_cash)
SELECT t.id, '7000', 'Gain or Loss on Disposal', 'expense', true, false FROM public.tenants t
ON CONFLICT (tenant_id, code) DO NOTHING;

CREATE TABLE accounting.lease_modifications (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  lease_id UUID NOT NULL REFERENCES accounting.leases(id) ON DELETE CASCADE,
  kind TEXT NOT NULL CHECK (kind IN ('modify', 'terminate')),
  mod_date DATE NOT NULL,
  old_payment NUMERIC(14, 2) NOT NULL,
  new_payment NUMERIC(14, 2),
  old_rate NUMERIC(7, 4) NOT NULL,
  new_rate NUMERIC(7, 4),
  old_remaining INTEGER NOT NULL,
  new_remaining INTEGER,
  liability_before NUMERIC(14, 2) NOT NULL,
  liability_after NUMERIC(14, 2) NOT NULL,
  rou_before NUMERIC(14, 2) NOT NULL,
  rou_adjustment NUMERIC(14, 2) NOT NULL,     -- change in the ROU carrying amount (gross 1550 for a modification)
  gain_loss NUMERIC(14, 2) NOT NULL DEFAULT 0, -- positive = gain to 7000
  settlement NUMERIC(14, 2) NOT NULL DEFAULT 0,
  settlement_account_id UUID REFERENCES accounting.accounts(id),
  note TEXT CHECK (length(note) <= 500),
  entry_id UUID REFERENCES accounting.journal_entries(id),
  created_by UUID,
  created_at TIMESTAMP DEFAULT now()
);
CREATE INDEX idx_lease_modifications_lease ON accounting.lease_modifications (lease_id);
ALTER TABLE accounting.lease_modifications ENABLE ROW LEVEL SECURITY;
CREATE POLICY tenant_rows ON accounting.lease_modifications FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = (select auth.uid())));
GRANT SELECT ON accounting.lease_modifications TO authenticated;

-- Where a lease stands after its posted months: next period number, liability and ROU figures
CREATE FUNCTION accounting.lease_position(p_lease uuid)
 RETURNS TABLE (posted integer, remaining integer, liability numeric, rou_gross numeric, rou_dep numeric)
 LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
  SELECT
    (SELECT count(*)::int FROM accounting.lease_periods p WHERE p.lease_id = l.id AND p.entry_id IS NOT NULL),
    (SELECT count(*)::int FROM accounting.lease_periods p WHERE p.lease_id = l.id AND p.entry_id IS NULL),
    coalesce((SELECT p.opening FROM accounting.lease_periods p WHERE p.lease_id = l.id AND p.entry_id IS NULL
      ORDER BY p.period_no LIMIT 1), 0),
    l.rou_asset + coalesce((SELECT sum(m.rou_adjustment) FROM accounting.lease_modifications m
      WHERE m.lease_id = l.id AND m.kind = 'modify'), 0),
    coalesce((SELECT sum(p.depreciation) FROM accounting.lease_periods p WHERE p.lease_id = l.id AND p.entry_id IS NOT NULL), 0)
  FROM accounting.leases l WHERE l.id = p_lease;
$function$;

CREATE FUNCTION accounting.modify_lease(p_tenant uuid, p_lease uuid, p_date date, p_payment numeric,
  p_remaining_months integer, p_annual_rate numeric, p_note text)
 RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  l accounting.leases;
  pos RECORD;
  v_pay NUMERIC;
  v_rate NUMERIC;
  v_n INTEGER;
  v_r NUMERIC;
  v_new_liab NUMERIC;
  v_diff NUMERIC;
  v_carry NUMERIC;
  v_rou_adj NUMERIC;
  v_gain NUMERIC := 0;
  v_new_carry NUMERIC;
  v_lines JSONB;
  v_entry UUID;
  v_id UUID;
  v_open NUMERIC; v_int NUMERIC; v_close NUMERIC; v_dep NUMERIC; v_dep_total NUMERIC := 0;
  k INTEGER;
  i INTEGER;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  SELECT * INTO l FROM accounting.leases WHERE id = p_lease AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND OR l.status <> 'active' THEN
    RAISE EXCEPTION 'Active lease not found';
  END IF;
  IF p_date IS NULL OR p_date > current_date OR p_date < l.start_date THEN
    RAISE EXCEPTION 'Choose a modification date between the commencement date and today';
  END IF;
  SELECT * INTO pos FROM accounting.lease_position(p_lease);
  IF pos.posted = 0 THEN
    RAISE EXCEPTION 'Post at least one lease month before modifying it. A lease with nothing posted can be deleted and re-entered.';
  END IF;
  IF pos.remaining = 0 THEN
    RAISE EXCEPTION 'This lease has no remaining months to modify';
  END IF;
  IF EXISTS (SELECT 1 FROM accounting.lease_periods WHERE lease_id = p_lease AND entry_id IS NULL AND period_end <= p_date) THEN
    RAISE EXCEPTION 'Post the lease months ending on or before % first', p_date;
  END IF;
  v_pay := round(coalesce(p_payment, l.payment), 2);
  v_rate := coalesce(p_annual_rate, l.annual_rate);
  v_n := coalesce(p_remaining_months, pos.remaining);
  IF v_pay <= 0 OR v_pay >= 1e10 THEN
    RAISE EXCEPTION 'Enter a monthly payment above zero';
  END IF;
  IF v_rate < 0 OR v_rate > 50 THEN
    RAISE EXCEPTION 'Enter a discount rate between 0 and 50%%';
  END IF;
  IF v_n < 1 OR v_n > 600 THEN
    RAISE EXCEPTION 'Remaining term must be between 1 and 600 months';
  END IF;
  IF v_pay = l.payment AND v_rate = l.annual_rate AND v_n = pos.remaining THEN
    RAISE EXCEPTION 'Nothing changes: enter a new payment, remaining term or rate';
  END IF;
  PERFORM accounting.lease_accounts(p_tenant);
  PERFORM accounting.account_by_code(p_tenant, '7000');

  v_new_liab := accounting.lease_pv(v_pay, v_n, v_rate, l.timing);
  v_diff := v_new_liab - pos.liability;
  v_carry := pos.rou_gross - pos.rou_dep;
  IF v_diff >= 0 THEN
    v_rou_adj := v_diff;
  ELSE
    v_rou_adj := -least(-v_diff, greatest(v_carry, 0));
    v_gain := -v_diff + v_rou_adj;    -- the part that would take the ROU asset below zero
  END IF;
  v_new_carry := v_carry + v_rou_adj;

  INSERT INTO accounting.lease_modifications (tenant_id, lease_id, kind, mod_date, old_payment, new_payment, old_rate, new_rate,
      old_remaining, new_remaining, liability_before, liability_after, rou_before, rou_adjustment, gain_loss, note, created_by)
    VALUES (p_tenant, p_lease, 'modify', p_date, l.payment, v_pay, l.annual_rate, v_rate, pos.remaining, v_n,
      pos.liability, v_new_liab, v_carry, v_rou_adj, v_gain, nullif(trim(p_note), ''), auth.uid())
    RETURNING id INTO v_id;

  IF v_diff <> 0 THEN
    v_lines := (SELECT jsonb_agg(x) FROM jsonb_array_elements(jsonb_build_array(
      jsonb_build_object('account_id', accounting.account_by_code(p_tenant, '1550'), 'debit', greatest(v_rou_adj, 0), 'credit', greatest(-v_rou_adj, 0)),
      jsonb_build_object('account_id', accounting.account_by_code(p_tenant, '2600'), 'debit', greatest(-v_diff, 0), 'credit', greatest(v_diff, 0)),
      jsonb_build_object('account_id', accounting.account_by_code(p_tenant, '7000'), 'credit', v_gain)
    )) x WHERE (x->>'debit')::numeric > 0 OR (x->>'credit')::numeric > 0);
    v_entry := accounting.insert_entry(p_tenant, p_date, 'Lease modification: ' || l.name, 'lease_modification', v_id, NULL, v_lines);
    UPDATE accounting.lease_modifications SET entry_id = v_entry WHERE id = v_id;
  END IF;

  -- New schedule for the remaining months, numbered on from the last posted month
  DELETE FROM accounting.lease_periods WHERE lease_id = p_lease AND entry_id IS NULL;
  v_r := v_rate / 1200;
  v_open := v_new_liab;
  FOR i IN 1..v_n LOOP
    k := pos.posted + i;
    IF l.timing = 'arrears' THEN
      v_int := round(v_open * v_r, 2);
      v_close := v_open + v_int - v_pay;
    ELSE
      v_int := round((v_open - v_pay) * v_r, 2);
      v_close := v_open - v_pay + v_int;
    END IF;
    IF i = v_n THEN
      v_int := v_int - v_close;
      v_close := 0;
    END IF;
    v_dep := CASE WHEN i = v_n THEN v_new_carry - v_dep_total ELSE round(v_new_carry / v_n, 2) END;
    v_dep_total := v_dep_total + v_dep;
    INSERT INTO accounting.lease_periods (tenant_id, lease_id, period_no, period_end, payment_date, opening, interest,
        payment, closing, depreciation)
      VALUES (p_tenant, p_lease, k, ((l.start_date + make_interval(months => k))::date - 1),
        CASE WHEN l.timing = 'arrears' THEN ((l.start_date + make_interval(months => k))::date - 1)
          ELSE (l.start_date + make_interval(months => k - 1))::date END,
        v_open, v_int, v_pay, v_close, v_dep);
    v_open := v_close;
  END LOOP;
  UPDATE accounting.leases SET payment = v_pay, annual_rate = v_rate WHERE id = p_lease;

  RETURN jsonb_build_object('id', v_id, 'liability_before', pos.liability, 'liability_after', v_new_liab,
    'rou_before', v_carry, 'rou_adjustment', v_rou_adj, 'rou_after', v_new_carry, 'gain', v_gain, 'entry_id', v_entry);
END;
$function$;

CREATE FUNCTION accounting.terminate_lease(p_tenant uuid, p_lease uuid, p_date date, p_settlement numeric,
  p_pay_account uuid, p_note text)
 RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  l accounting.leases;
  pos RECORD;
  v_settle NUMERIC := round(coalesce(p_settlement, 0), 2);
  v_acct UUID := coalesce(p_pay_account, (SELECT pay_account_id FROM accounting.leases WHERE id = p_lease));
  v_carry NUMERIC;
  v_gain NUMERIC;
  v_lines JSONB;
  v_entry UUID;
  v_id UUID;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  SELECT * INTO l FROM accounting.leases WHERE id = p_lease AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND OR l.status <> 'active' THEN
    RAISE EXCEPTION 'Active lease not found';
  END IF;
  IF p_date IS NULL OR p_date > current_date OR p_date < l.start_date THEN
    RAISE EXCEPTION 'Choose a termination date between the commencement date and today';
  END IF;
  SELECT * INTO pos FROM accounting.lease_position(p_lease);
  IF pos.posted = 0 THEN
    RAISE EXCEPTION 'Nothing is posted for this lease yet, so delete it instead';
  END IF;
  IF pos.remaining = 0 THEN
    RAISE EXCEPTION 'This lease has already run its full term';
  END IF;
  IF EXISTS (SELECT 1 FROM accounting.lease_periods WHERE lease_id = p_lease AND entry_id IS NULL AND period_end <= p_date) THEN
    RAISE EXCEPTION 'Post the lease months ending on or before % first', p_date;
  END IF;
  IF v_settle < 0 THEN
    RAISE EXCEPTION 'Enter a termination payment of zero or more';
  END IF;
  IF v_settle > 0 AND NOT EXISTS (SELECT 1 FROM accounting.accounts WHERE id = v_acct AND tenant_id = p_tenant AND is_cash AND is_active) THEN
    RAISE EXCEPTION 'Choose the bank account the termination payment is made from';
  END IF;
  PERFORM accounting.lease_accounts(p_tenant);
  PERFORM accounting.account_by_code(p_tenant, '7000');

  v_carry := pos.rou_gross - pos.rou_dep;
  v_gain := pos.liability - v_carry - v_settle;
  INSERT INTO accounting.lease_modifications (tenant_id, lease_id, kind, mod_date, old_payment, old_rate, old_remaining,
      liability_before, liability_after, rou_before, rou_adjustment, gain_loss, settlement, settlement_account_id, note, created_by)
    VALUES (p_tenant, p_lease, 'terminate', p_date, l.payment, l.annual_rate, pos.remaining, pos.liability, 0, v_carry, -v_carry,
      v_gain, v_settle, CASE WHEN v_settle > 0 THEN v_acct END, nullif(trim(p_note), ''), auth.uid())
    RETURNING id INTO v_id;

  v_lines := (SELECT jsonb_agg(x) FROM jsonb_array_elements(jsonb_build_array(
    jsonb_build_object('account_id', accounting.account_by_code(p_tenant, '2600'), 'debit', pos.liability),
    jsonb_build_object('account_id', accounting.account_by_code(p_tenant, '1595'), 'debit', pos.rou_dep),
    jsonb_build_object('account_id', accounting.account_by_code(p_tenant, '1550'), 'credit', pos.rou_gross),
    jsonb_build_object('account_id', v_acct, 'credit', v_settle),
    jsonb_build_object('account_id', accounting.account_by_code(p_tenant, '7000'), 'debit', greatest(-v_gain, 0), 'credit', greatest(v_gain, 0))
  )) x WHERE (x->>'debit')::numeric > 0 OR coalesce((x->>'credit')::numeric, 0) > 0);
  v_entry := accounting.insert_entry(p_tenant, p_date, 'Early termination of lease: ' || l.name, 'lease_modification', v_id, NULL, v_lines);
  UPDATE accounting.lease_modifications SET entry_id = v_entry WHERE id = v_id;
  DELETE FROM accounting.lease_periods WHERE lease_id = p_lease AND entry_id IS NULL;
  UPDATE accounting.leases SET status = 'ended' WHERE id = p_lease;
  RETURN jsonb_build_object('id', v_id, 'liability', pos.liability, 'rou_carrying', v_carry, 'settlement', v_settle,
    'gain', v_gain, 'entry_id', v_entry);
END;
$function$;

-- Same signature as 083. Figures now follow modifications and terminations.
CREATE OR REPLACE FUNCTION accounting.lease_overview(p_tenant uuid, p_lease uuid)
 RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
BEGIN
  PERFORM accounting.require_member(p_tenant);
  RETURN jsonb_build_object(
    'leases', coalesce((SELECT jsonb_agg(jsonb_build_object(
        'id', l.id, 'name', l.name, 'lessor', l.lessor, 'start_date', l.start_date, 'term_months', l.term_months,
        'payment', l.payment, 'timing', l.timing, 'annual_rate', l.annual_rate, 'liability', l.liability,
        'rou_asset', l.rou_asset, 'status', l.status,
        'end_date', coalesce((SELECT max(p.period_end) FROM accounting.lease_periods p WHERE p.lease_id = l.id),
          (l.start_date + make_interval(months => l.term_months) - interval '1 day')::date),
        'periods', (SELECT count(*) FROM accounting.lease_periods p WHERE p.lease_id = l.id),
        'posted', pos.posted,
        'remaining', pos.remaining,
        'due', (SELECT count(*) FROM accounting.lease_periods p WHERE p.lease_id = l.id AND p.entry_id IS NULL AND p.period_end <= current_date),
        'liability_now', pos.liability,
        'carrying_rou', CASE WHEN EXISTS (SELECT 1 FROM accounting.lease_modifications m WHERE m.lease_id = l.id AND m.kind = 'terminate')
          THEN 0 ELSE pos.rou_gross - pos.rou_dep END,
        'terminated', EXISTS (SELECT 1 FROM accounting.lease_modifications m WHERE m.lease_id = l.id AND m.kind = 'terminate'),
        'current_liability', (SELECT coalesce(sum(p.payment - p.interest), 0) FROM accounting.lease_periods p WHERE p.lease_id = l.id
          AND p.entry_id IS NULL AND p.period_no <= pos.posted + 12)
      ) ORDER BY l.status, l.start_date DESC)
      FROM accounting.leases l CROSS JOIN LATERAL accounting.lease_position(l.id) pos WHERE l.tenant_id = p_tenant), '[]'),
    'schedule', CASE WHEN p_lease IS NULL THEN '[]'::jsonb ELSE coalesce((SELECT jsonb_agg(jsonb_build_object(
        'period_no', p.period_no, 'period_end', p.period_end, 'payment_date', p.payment_date, 'opening', p.opening,
        'interest', p.interest, 'payment', p.payment, 'closing', p.closing, 'depreciation', p.depreciation,
        'posted', p.entry_id IS NOT NULL) ORDER BY p.period_no)
      FROM accounting.lease_periods p WHERE p.lease_id = p_lease AND p.tenant_id = p_tenant), '[]') END,
    'modifications', CASE WHEN p_lease IS NULL THEN '[]'::jsonb ELSE coalesce((SELECT jsonb_agg(jsonb_build_object(
        'id', m.id, 'kind', m.kind, 'date', m.mod_date, 'old_payment', m.old_payment, 'new_payment', m.new_payment,
        'old_rate', m.old_rate, 'new_rate', m.new_rate, 'old_remaining', m.old_remaining, 'new_remaining', m.new_remaining,
        'liability_before', m.liability_before, 'liability_after', m.liability_after, 'rou_adjustment', m.rou_adjustment,
        'gain_loss', m.gain_loss, 'settlement', m.settlement, 'note', m.note) ORDER BY m.mod_date, m.created_at)
      FROM accounting.lease_modifications m WHERE m.lease_id = p_lease AND m.tenant_id = p_tenant), '[]') END,
    'cash_accounts', coalesce((SELECT jsonb_agg(jsonb_build_object('id', a.id, 'name', a.code || ' ' || a.name) ORDER BY a.code)
      FROM accounting.accounts a WHERE a.tenant_id = p_tenant AND a.is_cash AND a.is_active), '[]')
  );
END;
$function$;

-- 2. IAS 2 reversal ---------------------------------------------------------------------------------
CREATE TABLE inventory.nrv_reversals (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  item_id UUID NOT NULL REFERENCES inventory.items(id) ON DELETE CASCADE,
  review_date DATE NOT NULL,
  quantity INTEGER NOT NULL,
  value_before NUMERIC(14, 2) NOT NULL,
  nrv_per_unit NUMERIC(14, 4) NOT NULL CHECK (nrv_per_unit >= 0),
  cost_per_unit NUMERIC(14, 4) NOT NULL,
  amount NUMERIC(14, 2) NOT NULL CHECK (amount > 0),
  reason TEXT NOT NULL CHECK (length(trim(reason)) BETWEEN 1 AND 500),
  entry_id UUID REFERENCES accounting.journal_entries(id),
  created_by UUID,
  created_at TIMESTAMP DEFAULT now()
);
CREATE INDEX idx_nrv_reversals_item ON inventory.nrv_reversals (item_id);
ALTER TABLE inventory.nrv_reversals ENABLE ROW LEVEL SECURITY;
CREATE POLICY tenant_rows ON inventory.nrv_reversals FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = (select auth.uid())));
GRANT SELECT ON inventory.nrv_reversals TO authenticated;

-- What can still be reversed: write-downs not yet reversed, and the original cost per unit
-- (from the earliest write-down that is not fully reversed)
CREATE FUNCTION inventory.nrv_reversible(p_item uuid)
 RETURNS TABLE (outstanding numeric, cost_per_unit numeric)
 LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
  WITH rev AS (SELECT coalesce(sum(amount), 0) AS total FROM inventory.nrv_reversals WHERE item_id = p_item),
  wd AS (SELECT w.*, sum(w.amount) OVER (ORDER BY w.review_date, w.created_at, w.id) AS cum
    FROM inventory.nrv_writedowns w WHERE w.item_id = p_item)
  SELECT greatest(coalesce((SELECT sum(amount) FROM wd), 0) - rev.total, 0),
    (SELECT round(wd.cost_before / nullif(wd.quantity, 0), 4) FROM wd WHERE wd.cum > rev.total
      ORDER BY wd.review_date, wd.created_at, wd.id LIMIT 1)
  FROM rev;
$function$;

CREATE FUNCTION inventory.reverse_nrv_writedown(p_tenant uuid, p_item uuid, p_nrv_per_unit numeric, p_date date, p_reason text)
 RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  it inventory.items;
  rv RECORD;
  v_target NUMERIC;
  v_amount NUMERIC;
  v_entry UUID;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF p_nrv_per_unit IS NULL OR p_nrv_per_unit < 0 THEN
    RAISE EXCEPTION 'Enter the net realisable value per unit';
  END IF;
  IF p_date IS NULL OR p_date > current_date THEN
    RAISE EXCEPTION 'Choose a review date that is not in the future';
  END IF;
  IF nullif(trim(p_reason), '') IS NULL THEN
    RAISE EXCEPTION 'Say why the net realisable value has recovered';
  END IF;
  SELECT * INTO it FROM inventory.items WHERE id = p_item AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND OR it.quantity <= 0 THEN
    RAISE EXCEPTION 'Only items with stock on hand can have a write-down reversed';
  END IF;
  SELECT * INTO rv FROM inventory.nrv_reversible(p_item);
  IF rv.outstanding <= 0 OR rv.cost_per_unit IS NULL THEN
    RAISE EXCEPTION 'This item has no write-down left to reverse';
  END IF;
  -- Up to the lower of NRV and original cost, never more than the write-downs still standing
  v_target := round(it.quantity * least(p_nrv_per_unit, rv.cost_per_unit), 2);
  v_amount := least(round(v_target - it.stock_value, 2), rv.outstanding);
  IF v_amount <= 0 THEN
    RETURN jsonb_build_object('amount', 0, 'message', 'Stock is already carried at or above this value, so nothing is reversed');
  END IF;

  v_entry := accounting.insert_entry(p_tenant, p_date, 'Reversal of write-down to net realisable value: ' || it.name, 'nrv_reversal', p_item, NULL,
    jsonb_build_array(
      jsonb_build_object('account_id', accounting.account_by_code(p_tenant, '1400'), 'debit', v_amount),
      jsonb_build_object('account_id', accounting.account_by_code(p_tenant, '5110'), 'credit', v_amount)));
  UPDATE inventory.items SET stock_value = stock_value + v_amount, avg_cost = round((it.stock_value + v_amount) / it.quantity, 4),
    updated_at = now() WHERE id = p_item;
  INSERT INTO inventory.nrv_reversals (tenant_id, item_id, review_date, quantity, value_before, nrv_per_unit, cost_per_unit,
      amount, reason, entry_id, created_by)
    VALUES (p_tenant, p_item, p_date, it.quantity, it.stock_value, p_nrv_per_unit, rv.cost_per_unit, v_amount, trim(p_reason),
      v_entry, auth.uid());
  RETURN jsonb_build_object('amount', v_amount, 'entry_id', v_entry, 'cost_per_unit', rv.cost_per_unit);
END;
$function$;

-- Same signature as 084. Adds what each item can still reverse, and the reversal history.
CREATE OR REPLACE FUNCTION inventory.nrv_review(p_tenant uuid, p_cost_to_sell_pct numeric)
 RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
BEGIN
  PERFORM accounting.require_member(p_tenant);
  RETURN jsonb_build_object(
    'items', coalesce((SELECT jsonb_agg(jsonb_build_object(
        'id', i.id, 'sku', i.sku, 'name', i.name, 'quantity', i.quantity, 'unit', i.unit, 'avg_cost', i.avg_cost,
        'stock_value', i.stock_value, 'price', i.price,
        'nrv_estimate', round(coalesce(i.price, 0) * (1 - coalesce(p_cost_to_sell_pct, 0) / 100), 4),
        'shortfall', greatest(round(i.stock_value - i.quantity * coalesce(i.price, 0) * (1 - coalesce(p_cost_to_sell_pct, 0) / 100), 2), 0),
        'reversible', rv.outstanding,
        'original_cost', rv.cost_per_unit
      ) ORDER BY greatest(i.stock_value - i.quantity * coalesce(i.price, 0) * (1 - coalesce(p_cost_to_sell_pct, 0) / 100), 0) DESC, i.name)
      FROM inventory.items i CROSS JOIN LATERAL inventory.nrv_reversible(i.id) rv
      WHERE i.tenant_id = p_tenant AND i.quantity > 0 AND i.stock_value > 0), '[]'),
    'history', coalesce((SELECT jsonb_agg(jsonb_build_object('id', w.id, 'item', i.name, 'review_date', w.review_date,
        'quantity', w.quantity, 'cost_before', w.cost_before, 'nrv_per_unit', w.nrv_per_unit, 'amount', w.amount, 'reason', w.reason)
        ORDER BY w.review_date DESC, w.created_at DESC)
      FROM inventory.nrv_writedowns w JOIN inventory.items i ON i.id = w.item_id WHERE w.tenant_id = p_tenant), '[]'),
    'reversals', coalesce((SELECT jsonb_agg(jsonb_build_object('id', r.id, 'item', i.name, 'review_date', r.review_date,
        'quantity', r.quantity, 'value_before', r.value_before, 'nrv_per_unit', r.nrv_per_unit, 'cost_per_unit', r.cost_per_unit,
        'amount', r.amount, 'reason', r.reason) ORDER BY r.review_date DESC, r.created_at DESC)
      FROM inventory.nrv_reversals r JOIN inventory.items i ON i.id = r.item_id WHERE r.tenant_id = p_tenant), '[]')
  );
END;
$function$;

-- 3. IAS 21 bank accounts ---------------------------------------------------------------------------
CREATE TABLE accounting.cash_account_currency (
  account_id UUID PRIMARY KEY REFERENCES accounting.accounts(id) ON DELETE CASCADE,
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  currency TEXT NOT NULL CHECK (currency ~ '^[A-Z]{3}$'),
  updated_at TIMESTAMP DEFAULT now()
);
CREATE INDEX idx_cash_account_currency_tenant ON accounting.cash_account_currency (tenant_id);

CREATE TABLE accounting.cash_foreign_balances (
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  account_id UUID NOT NULL REFERENCES accounting.accounts(id) ON DELETE CASCADE,
  as_of DATE NOT NULL,
  currency TEXT NOT NULL,
  foreign_balance NUMERIC(16, 2) NOT NULL,
  entered_by UUID,
  updated_at TIMESTAMP DEFAULT now(),
  PRIMARY KEY (account_id, as_of)
);
CREATE INDEX idx_cash_foreign_balances_tenant ON accounting.cash_foreign_balances (tenant_id, as_of);

CREATE TABLE accounting.fx_bank_revaluations (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  as_of DATE NOT NULL,
  total_change NUMERIC(14, 2) NOT NULL,
  entry_id UUID REFERENCES accounting.journal_entries(id),
  reversal_id UUID REFERENCES accounting.journal_entries(id),
  details JSONB NOT NULL DEFAULT '[]',
  run_by UUID,
  created_at TIMESTAMP DEFAULT now(),
  UNIQUE (tenant_id, as_of)
);

ALTER TABLE accounting.cash_account_currency ENABLE ROW LEVEL SECURITY;
ALTER TABLE accounting.cash_foreign_balances ENABLE ROW LEVEL SECURITY;
ALTER TABLE accounting.fx_bank_revaluations ENABLE ROW LEVEL SECURITY;
CREATE POLICY tenant_rows ON accounting.cash_account_currency FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = (select auth.uid())));
CREATE POLICY tenant_rows ON accounting.cash_foreign_balances FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = (select auth.uid())));
CREATE POLICY tenant_rows ON accounting.fx_bank_revaluations FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = (select auth.uid())));
GRANT SELECT ON accounting.cash_account_currency, accounting.cash_foreign_balances, accounting.fx_bank_revaluations TO authenticated;
CREATE TRIGGER audit_row AFTER INSERT OR UPDATE OR DELETE ON accounting.cash_account_currency
  FOR EACH ROW EXECUTE FUNCTION accounting.audit_row();

-- A null or base currency clears the setting (the account is then in base currency)
CREATE FUNCTION accounting.set_cash_account_currency(p_tenant uuid, p_account uuid, p_currency text)
 RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  v_cur TEXT := upper(nullif(trim(p_currency), ''));
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF NOT EXISTS (SELECT 1 FROM accounting.accounts WHERE id = p_account AND tenant_id = p_tenant AND is_cash) THEN
    RAISE EXCEPTION 'Choose a cash or bank account';
  END IF;
  IF v_cur IS NULL OR v_cur = accounting.base_currency(p_tenant) THEN
    DELETE FROM accounting.cash_account_currency WHERE account_id = p_account;
    RETURN;
  END IF;
  IF v_cur !~ '^[A-Z]{3}$' THEN
    RAISE EXCEPTION 'Use a three-letter currency code such as EUR';
  END IF;
  INSERT INTO accounting.cash_account_currency (account_id, tenant_id, currency) VALUES (p_account, p_tenant, v_cur)
    ON CONFLICT (account_id) DO UPDATE SET currency = excluded.currency, updated_at = now();
END;
$function$;

CREATE FUNCTION accounting.set_cash_foreign_balance(p_tenant uuid, p_account uuid, p_as_of date, p_balance numeric)
 RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  v_cur TEXT;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  SELECT currency INTO v_cur FROM accounting.cash_account_currency WHERE account_id = p_account AND tenant_id = p_tenant;
  IF v_cur IS NULL THEN
    RAISE EXCEPTION 'Set the account''s currency first';
  END IF;
  IF p_as_of IS NULL OR p_as_of > current_date THEN
    RAISE EXCEPTION 'Choose a date that has passed';
  END IF;
  IF EXISTS (SELECT 1 FROM accounting.fx_bank_revaluations WHERE tenant_id = p_tenant AND as_of = p_as_of) THEN
    RAISE EXCEPTION 'Bank accounts are already revalued at this date';
  END IF;
  IF p_balance IS NULL THEN
    DELETE FROM accounting.cash_foreign_balances WHERE account_id = p_account AND as_of = p_as_of;
    RETURN;
  END IF;
  INSERT INTO accounting.cash_foreign_balances (tenant_id, account_id, as_of, currency, foreign_balance, entered_by)
    VALUES (p_tenant, p_account, p_as_of, v_cur, round(p_balance, 2), auth.uid())
    ON CONFLICT (account_id, as_of) DO UPDATE SET foreign_balance = excluded.foreign_balance, currency = excluded.currency,
      entered_by = excluded.entered_by, updated_at = now();
END;
$function$;

-- Every cash account with a currency, its foreign balance at the date (if entered), closing rate,
-- GL balance and the restatement. Positive change = a gain.
CREATE FUNCTION accounting.fx_bank_revaluation_preview(p_tenant uuid, p_as_of date)
 RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
BEGIN
  PERFORM accounting.require_member(p_tenant);
  RETURN jsonb_build_object(
    'accounts', coalesce((SELECT jsonb_agg(jsonb_build_object(
        'account_id', a.id, 'name', a.code || ' ' || a.name, 'currency', c.currency,
        'foreign_balance', b.foreign_balance, 'closing_rate', r.rate,
        'gl_balance', gl.bal,
        'restated', round(b.foreign_balance * r.rate, 2),
        'change', round(b.foreign_balance * r.rate, 2) - gl.bal) ORDER BY a.code)
      FROM accounting.accounts a
      LEFT JOIN accounting.cash_account_currency c ON c.account_id = a.id
      LEFT JOIN accounting.cash_foreign_balances b ON b.account_id = a.id AND b.as_of = p_as_of
      LEFT JOIN LATERAL (SELECT x.rate FROM accounting.exchange_rates x WHERE x.tenant_id = p_tenant AND x.currency = c.currency
        AND x.rate_date <= p_as_of ORDER BY x.rate_date DESC LIMIT 1) r ON true
      CROSS JOIN LATERAL (SELECT coalesce(sum(l.debit - l.credit), 0) AS bal FROM accounting.journal_lines l
        JOIN accounting.journal_entries e ON e.id = l.entry_id
        WHERE l.tenant_id = p_tenant AND l.account_id = a.id AND e.entry_date <= p_as_of) gl
      WHERE a.tenant_id = p_tenant AND a.is_cash AND (a.is_active OR c.currency IS NOT NULL)), '[]'),
    'runs', coalesce((SELECT jsonb_agg(jsonb_build_object('as_of', v.as_of, 'total_change', v.total_change) ORDER BY v.as_of DESC)
      FROM accounting.fx_bank_revaluations v WHERE v.tenant_id = p_tenant), '[]'),
    'base_currency', accounting.base_currency(p_tenant)
  );
END;
$function$;

CREATE FUNCTION accounting.run_fx_bank_revaluation(p_tenant uuid, p_as_of date)
 RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  v_rows JSONB;
  v_missing TEXT;
  v_total NUMERIC;
  v_lines JSONB;
  v_new UUID;
  v_rev UUID;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF p_as_of IS NULL OR p_as_of > current_date THEN
    RAISE EXCEPTION 'Choose a period-end date that has passed';
  END IF;
  PERFORM pg_advisory_xact_lock(hashtextextended(p_tenant::text, 21));
  IF EXISTS (SELECT 1 FROM accounting.fx_bank_revaluations WHERE tenant_id = p_tenant AND as_of = p_as_of) THEN
    RAISE EXCEPTION 'Bank accounts are already revalued at this date';
  END IF;
  SELECT coalesce(jsonb_agg(x), '[]') INTO v_rows
    FROM jsonb_array_elements(accounting.fx_bank_revaluation_preview(p_tenant, p_as_of)->'accounts') x
    WHERE x->>'currency' IS NOT NULL;
  IF jsonb_array_length(v_rows) = 0 THEN
    RAISE EXCEPTION 'No bank account has a foreign currency set';
  END IF;
  SELECT string_agg(x->>'name', ', ') INTO v_missing FROM jsonb_array_elements(v_rows) x WHERE x->>'foreign_balance' IS NULL;
  IF v_missing IS NOT NULL THEN
    RAISE EXCEPTION 'Enter the balance in its own currency at % for %', p_as_of, v_missing;
  END IF;
  SELECT string_agg(DISTINCT x->>'currency', ', ') INTO v_missing FROM jsonb_array_elements(v_rows) x WHERE x->>'closing_rate' IS NULL;
  IF v_missing IS NOT NULL THEN
    RAISE EXCEPTION 'Save a closing exchange rate for % first', v_missing;
  END IF;

  SELECT coalesce(sum((x->>'change')::numeric), 0),
    coalesce(jsonb_agg(jsonb_build_object('account_id', (x->>'account_id')::uuid,
      'debit', greatest((x->>'change')::numeric, 0), 'credit', greatest(-(x->>'change')::numeric, 0)))
      FILTER (WHERE (x->>'change')::numeric <> 0), '[]')
    INTO v_total, v_lines FROM jsonb_array_elements(v_rows) x;

  IF jsonb_array_length(v_lines) > 0 THEN
    IF v_total <> 0 THEN
      v_lines := v_lines || jsonb_build_object('account_id', accounting.account_by_code(p_tenant, '7110'),
        'debit', greatest(-v_total, 0), 'credit', greatest(v_total, 0));
    END IF;
    v_new := accounting.insert_entry(p_tenant, p_as_of, 'Bank account currency revaluation at ' || p_as_of, 'fx_revaluation', NULL, NULL, v_lines);
    SELECT jsonb_agg(jsonb_build_object('account_id', l.account_id, 'debit', l.credit, 'credit', l.debit))
      INTO v_lines FROM accounting.journal_lines l WHERE l.entry_id = v_new;
    v_rev := accounting.insert_entry(p_tenant, p_as_of + 1, 'Reversal of bank account currency revaluation at ' || p_as_of,
      'fx_revaluation', NULL, v_new, v_lines);
  END IF;
  INSERT INTO accounting.fx_bank_revaluations (tenant_id, as_of, total_change, entry_id, reversal_id, details, run_by)
    VALUES (p_tenant, p_as_of, v_total, v_new, v_rev, v_rows, auth.uid());
  RETURN v_new;
END;
$function$;

-- 4. IAS 37 discounting -----------------------------------------------------------------------------
ALTER TABLE accounting.provisions ADD COLUMN discount_rate NUMERIC(7, 4) CHECK (discount_rate >= 0 AND discount_rate <= 50);

CREATE FUNCTION accounting.set_provision_discount_rate(p_tenant uuid, p_provision uuid, p_rate numeric)
 RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF p_rate IS NOT NULL AND (p_rate < 0 OR p_rate > 50) THEN
    RAISE EXCEPTION 'Enter a discount rate between 0 and 50%%';
  END IF;
  UPDATE accounting.provisions SET discount_rate = nullif(p_rate, 0) WHERE id = p_provision AND tenant_id = p_tenant;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Provision not found';
  END IF;
END;
$function$;

-- Unwinding due from the last unwind (or recognition) to p_date: the balance in each stretch between
-- movements x rate x days / 365
CREATE FUNCTION accounting.provision_unwind_due(p_provision uuid, p_date date)
 RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  pr accounting.provisions;
  v_from DATE;
  v_prev DATE;
  v_bal NUMERIC;
  v_amt NUMERIC := 0;
  m RECORD;
BEGIN
  SELECT * INTO pr FROM accounting.provisions WHERE id = p_provision;
  IF NOT FOUND OR NOT pr.recognised OR pr.status <> 'open' OR coalesce(pr.discount_rate, 0) = 0 THEN
    RETURN NULL;
  END IF;
  SELECT coalesce(max(movement_date) FILTER (WHERE kind = 'unwind'), min(movement_date) FILTER (WHERE kind = 'recognise'))
    INTO v_from FROM accounting.provision_movements WHERE provision_id = p_provision;
  IF v_from IS NULL OR p_date <= v_from THEN
    RETURN jsonb_build_object('from', v_from, 'to', p_date, 'amount', 0);
  END IF;
  SELECT coalesce(sum(CASE WHEN kind IN ('recognise', 'increase', 'unwind') THEN amount ELSE -amount END), 0)
    INTO v_bal FROM accounting.provision_movements WHERE provision_id = p_provision AND movement_date <= v_from;
  v_prev := v_from;
  FOR m IN SELECT movement_date, CASE WHEN kind IN ('recognise', 'increase', 'unwind') THEN amount ELSE -amount END AS signed
    FROM accounting.provision_movements WHERE provision_id = p_provision AND movement_date > v_from AND movement_date <= p_date
    ORDER BY movement_date, created_at
  LOOP
    v_amt := v_amt + v_bal * pr.discount_rate / 100 * (m.movement_date - v_prev) / 365;
    v_bal := v_bal + m.signed;
    v_prev := m.movement_date;
  END LOOP;
  v_amt := v_amt + v_bal * pr.discount_rate / 100 * (p_date - v_prev) / 365;
  RETURN jsonb_build_object('from', v_from, 'to', p_date, 'amount', greatest(round(v_amt, 2), 0));
END;
$function$;

-- Posts the unwinding for every open provision with a discount rate, or just one if p_provision is given
CREATE FUNCTION accounting.run_provision_unwinding(p_tenant uuid, p_date date, p_provision uuid)
 RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  pr RECORD;
  v_due JSONB;
  v_posted JSONB := '[]';
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF p_date IS NULL OR p_date > current_date THEN
    RAISE EXCEPTION 'Choose a date that is not in the future';
  END IF;
  FOR pr IN SELECT id, name, discount_rate FROM accounting.provisions
    WHERE tenant_id = p_tenant AND status = 'open' AND recognised AND coalesce(discount_rate, 0) > 0
      AND (p_provision IS NULL OR id = p_provision)
    ORDER BY created_at FOR UPDATE
  LOOP
    v_due := accounting.provision_unwind_due(pr.id, p_date);
    IF (v_due->>'amount')::numeric > 0 THEN
      PERFORM accounting.move_provision(p_tenant, pr.id, 'unwind', (v_due->>'amount')::numeric, p_date, NULL,
        'Unwinding at ' || pr.discount_rate || '% from ' || (v_due->>'from'));
      v_posted := v_posted || (v_due || jsonb_build_object('provision_id', pr.id, 'name', pr.name));
    END IF;
  END LOOP;
  IF p_provision IS NOT NULL AND NOT EXISTS (SELECT 1 FROM accounting.provisions WHERE id = p_provision AND tenant_id = p_tenant
      AND status = 'open' AND recognised AND coalesce(discount_rate, 0) > 0) THEN
    RAISE EXCEPTION 'Set a discount rate on an open, recognised provision first';
  END IF;
  RETURN jsonb_build_object('posted', v_posted, 'total', coalesce((SELECT sum((x->>'amount')::numeric) FROM jsonb_array_elements(v_posted) x), 0));
END;
$function$;

-- Same signature as 085. Adds the discount rate and the unwinding due to today.
CREATE OR REPLACE FUNCTION accounting.provisions_overview(p_tenant uuid)
 RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
BEGIN
  PERFORM accounting.require_member(p_tenant);
  RETURN jsonb_build_object(
    'provisions', coalesce((SELECT jsonb_agg(jsonb_build_object(
        'id', p.id, 'name', p.name, 'category', p.category, 'recognised', p.recognised, 'estimate', p.estimate,
        'expected_settlement', p.expected_settlement, 'basis', p.basis, 'status', p.status,
        'balance', accounting.provision_balance(p.id),
        'discount_rate', p.discount_rate,
        'unwind_due', (accounting.provision_unwind_due(p.id, current_date)->>'amount')::numeric,
        'current', p.expected_settlement IS NULL OR p.expected_settlement <= current_date + 365,
        'movements', coalesce((SELECT jsonb_agg(jsonb_build_object('kind', m.kind, 'amount', m.amount, 'date', m.movement_date, 'note', m.note)
          ORDER BY m.movement_date, m.created_at) FROM accounting.provision_movements m WHERE m.provision_id = p.id), '[]')
      ) ORDER BY p.status DESC, p.recognised DESC, p.created_at DESC) FROM accounting.provisions p WHERE p.tenant_id = p_tenant), '[]'),
    'expense_accounts', coalesce((SELECT jsonb_agg(jsonb_build_object('id', a.id, 'name', a.code || ' ' || a.name) ORDER BY a.code)
      FROM accounting.accounts a WHERE a.tenant_id = p_tenant AND a.type = 'expense' AND a.is_active), '[]'),
    'cash_accounts', coalesce((SELECT jsonb_agg(jsonb_build_object('id', a.id, 'name', a.code || ' ' || a.name) ORDER BY a.code)
      FROM accounting.accounts a WHERE a.tenant_id = p_tenant AND a.is_cash AND a.is_active), '[]'),
    'default_expense', accounting.account_by_code(p_tenant, '6170')
  );
END;
$function$;

-- Access ------------------------------------------------------------------------------------------
REVOKE EXECUTE ON FUNCTION accounting.lease_position(uuid), inventory.nrv_reversible(uuid),
  accounting.provision_unwind_due(uuid, date) FROM PUBLIC, anon, authenticated;
REVOKE EXECUTE ON FUNCTION accounting.modify_lease(uuid, uuid, date, numeric, integer, numeric, text),
  accounting.terminate_lease(uuid, uuid, date, numeric, uuid, text),
  inventory.reverse_nrv_writedown(uuid, uuid, numeric, date, text),
  accounting.set_cash_account_currency(uuid, uuid, text), accounting.set_cash_foreign_balance(uuid, uuid, date, numeric),
  accounting.fx_bank_revaluation_preview(uuid, date), accounting.run_fx_bank_revaluation(uuid, date),
  accounting.set_provision_discount_rate(uuid, uuid, numeric), accounting.run_provision_unwinding(uuid, date, uuid)
  FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION accounting.modify_lease(uuid, uuid, date, numeric, integer, numeric, text),
  accounting.terminate_lease(uuid, uuid, date, numeric, uuid, text),
  inventory.reverse_nrv_writedown(uuid, uuid, numeric, date, text),
  accounting.set_cash_account_currency(uuid, uuid, text), accounting.set_cash_foreign_balance(uuid, uuid, date, numeric),
  accounting.fx_bank_revaluation_preview(uuid, date), accounting.run_fx_bank_revaluation(uuid, date),
  accounting.set_provision_discount_rate(uuid, uuid, numeric), accounting.run_provision_unwinding(uuid, date, uuid)
  TO authenticated;

NOTIFY pgrst, 'reload schema';
