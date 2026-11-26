-- 103: IFRS hardening for objects from migrations 078-095.
-- Scope excludes (reported only, not changed here): income tax (087), employee benefits (089),
-- intangibles (090), hedges (093), IFRS 7 disclosures (095).
--
-- 0. Missing ECL/FX/provision system accounts for newer tenants (backfill + ensure-on-use).
-- 1. Concurrency / double-posting: run_leases and run_ecl had no run-level lock, so two
--    simultaneous runs could both read the same unposted state and post twice.
-- 2. Ledger integrity: lease_periods.entry_id made unique; new reader accounting.ledger_integrity().
-- 3. Numeric safety: upper bounds on amounts that had only a lower bound.
-- 4. Indexes for unindexed foreign keys on 078-095 tables (in scope).
-- 5. discovery.guard_agent_sources (trigger fn) no longer executable by PUBLIC/anon.

-- ---------------------------------------------------------------------------
-- 0. System accounts used by ECL (078), FX (078/094) and provisions (085).
--    Tenants created after 078/085 ran (seed_chart has no 2700/6170/7200, and some sign-up
--    paths skip 1290/6310/7110) got "Account not found" from run_ecl, create_provision and
--    move_provision. Backfill now and ensure on use.
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION accounting.ifrs_accounts(p_tenant uuid)
RETURNS void
LANGUAGE sql
SECURITY DEFINER
SET search_path = ''
AS $$
  INSERT INTO accounting.accounts (tenant_id, code, name, type, is_system, is_cash)
  SELECT p_tenant, a.code, a.name, a.type, true, false FROM (VALUES
    ('1290', 'Allowance for Expected Credit Losses', 'asset'),
    ('6310', 'Expected Credit Loss Expense', 'expense'),
    ('7110', 'Unrealised Exchange Gain or Loss', 'expense'),
    ('2700', 'Provisions', 'liability'),
    ('6170', 'Provisions Expense', 'expense'),
    ('7200', 'Interest Expense', 'expense')
  ) a(code, name, type)
  ON CONFLICT (tenant_id, code) DO NOTHING;
$$;
REVOKE ALL ON FUNCTION accounting.ifrs_accounts(uuid) FROM PUBLIC, anon, authenticated;

SELECT accounting.ifrs_accounts(id) FROM public.tenants;

CREATE OR REPLACE FUNCTION accounting.create_provision(p_tenant uuid, p_name text, p_category text, p_recognised boolean,
  p_amount numeric, p_date date, p_expense_account uuid, p_expected_settlement date, p_basis text)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_id UUID;
  v_exp UUID;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  PERFORM accounting.ifrs_accounts(p_tenant);
  v_exp := coalesce(p_expense_account, accounting.account_by_code(p_tenant, '6170'));
  IF nullif(trim(p_basis), '') IS NULL THEN
    RAISE EXCEPTION 'Describe the past event that created the obligation and how the amount was estimated';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM accounting.accounts WHERE id = v_exp AND tenant_id = p_tenant AND type = 'expense' AND is_active) THEN
    RAISE EXCEPTION 'Choose an expense account';
  END IF;
  IF p_amount IS NULL OR p_amount < 0 OR (p_recognised AND p_amount = 0) THEN
    RAISE EXCEPTION 'Enter the best estimate of the amount';
  END IF;
  IF p_amount >= 1000000000000 THEN
    RAISE EXCEPTION 'That amount is too large';
  END IF;
  INSERT INTO accounting.provisions (tenant_id, name, category, recognised, estimate, expense_account_id, expected_settlement, basis, created_by)
    VALUES (p_tenant, trim(p_name), coalesce(p_category, 'other'), false, round(p_amount, 2), v_exp, p_expected_settlement, trim(p_basis), auth.uid())
    RETURNING id INTO v_id;
  IF p_recognised THEN
    PERFORM accounting.move_provision(p_tenant, v_id, 'recognise', p_amount, p_date, NULL, 'Initial recognition');
  END IF;
  RETURN v_id;
END;
$$;

CREATE OR REPLACE FUNCTION accounting.move_provision(p_tenant uuid, p_provision uuid, p_kind text, p_amount numeric,
  p_date date, p_cash_account uuid, p_note text)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  pr accounting.provisions;
  v_amt NUMERIC := round(p_amount, 2);
  v_bal NUMERIC;
  v_liab UUID;
  v_lines JSONB;
  v_entry UUID;
  v_id UUID;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  PERFORM accounting.ifrs_accounts(p_tenant);
  v_liab := accounting.account_by_code(p_tenant, '2700');
  SELECT * INTO pr FROM accounting.provisions WHERE id = p_provision AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND OR pr.status <> 'open' THEN
    RAISE EXCEPTION 'Open provision not found';
  END IF;
  IF v_amt IS NULL OR v_amt <= 0 THEN
    RAISE EXCEPTION 'Enter an amount above zero';
  END IF;
  IF v_amt >= 1000000000000 THEN
    RAISE EXCEPTION 'That amount is too large';
  END IF;
  IF p_date IS NULL OR p_date > current_date THEN
    RAISE EXCEPTION 'Choose a date that is not in the future';
  END IF;
  IF p_kind NOT IN ('recognise', 'increase', 'use', 'release', 'unwind') THEN
    RAISE EXCEPTION 'Unknown movement';
  END IF;
  IF p_kind = 'recognise' AND pr.recognised THEN
    RAISE EXCEPTION 'This provision is already recognised. Use Increase instead.';
  END IF;
  IF p_kind <> 'recognise' AND NOT pr.recognised THEN
    RAISE EXCEPTION 'This is a contingent liability. Recognise it as a provision first.';
  END IF;
  v_bal := accounting.provision_balance(p_provision);
  IF p_kind IN ('use', 'release') AND v_amt > v_bal THEN
    RAISE EXCEPTION 'Only % is left in this provision', v_bal;
  END IF;
  IF p_kind = 'use' AND NOT EXISTS (SELECT 1 FROM accounting.accounts WHERE id = p_cash_account AND tenant_id = p_tenant AND is_cash AND is_active) THEN
    RAISE EXCEPTION 'Choose the bank account it was paid from';
  END IF;

  v_lines := CASE p_kind
    WHEN 'use' THEN jsonb_build_array(
      jsonb_build_object('account_id', v_liab, 'debit', v_amt), jsonb_build_object('account_id', p_cash_account, 'credit', v_amt))
    WHEN 'release' THEN jsonb_build_array(
      jsonb_build_object('account_id', v_liab, 'debit', v_amt), jsonb_build_object('account_id', pr.expense_account_id, 'credit', v_amt))
    WHEN 'unwind' THEN jsonb_build_array(
      jsonb_build_object('account_id', accounting.account_by_code(p_tenant, '7200'), 'debit', v_amt), jsonb_build_object('account_id', v_liab, 'credit', v_amt))
    ELSE jsonb_build_array(
      jsonb_build_object('account_id', pr.expense_account_id, 'debit', v_amt), jsonb_build_object('account_id', v_liab, 'credit', v_amt))
  END;
  v_entry := accounting.insert_entry(p_tenant, p_date,
    initcap(p_kind) || ' provision: ' || pr.name || coalesce(' - ' || nullif(trim(p_note), ''), ''), 'provision', p_provision, NULL, v_lines);
  INSERT INTO accounting.provision_movements (tenant_id, provision_id, kind, amount, movement_date, cash_account_id, note, entry_id, created_by)
    VALUES (p_tenant, p_provision, p_kind, v_amt, p_date, CASE WHEN p_kind = 'use' THEN p_cash_account END,
      nullif(trim(p_note), ''), v_entry, auth.uid())
    RETURNING id INTO v_id;

  IF p_kind = 'recognise' THEN
    UPDATE accounting.provisions SET recognised = true WHERE id = p_provision;
  ELSIF p_kind IN ('use', 'release') AND accounting.provision_balance(p_provision) = 0 THEN
    UPDATE accounting.provisions SET status = 'closed' WHERE id = p_provision;
  END IF;
  RETURN v_id;
END;
$$;

-- ---------------------------------------------------------------------------
-- 1a. run_leases: serialise per tenant + row-lock the periods being posted
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION accounting.run_leases(p_tenant uuid, p_through date)
RETURNS integer
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  p RECORD;
  n INTEGER := 0;
  v_entry UUID;
  liab UUID := accounting.account_by_code(p_tenant, '2600');
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF p_through IS NULL OR p_through > current_date THEN
    RAISE EXCEPTION 'Choose a date that has passed';
  END IF;
  -- One lease run per tenant at a time; the second waits and then sees the first one's postings
  PERFORM pg_advisory_xact_lock(hashtextextended(p_tenant::text, 31));
  FOR p IN
    SELECT lp.*, l.name, l.pay_account_id FROM accounting.lease_periods lp
    JOIN accounting.leases l ON l.id = lp.lease_id
    WHERE lp.tenant_id = p_tenant AND l.tenant_id = p_tenant AND lp.entry_id IS NULL
      AND lp.period_end <= p_through AND l.status = 'active'
    ORDER BY lp.period_end, lp.period_no
    FOR UPDATE OF lp
  LOOP
    v_entry := accounting.insert_entry(p_tenant, p.period_end, p.name || ' - month ' || p.period_no, 'lease_period', p.id, NULL,
      (SELECT jsonb_agg(x) FROM jsonb_array_elements(jsonb_build_array(
        jsonb_build_object('account_id', accounting.account_by_code(p_tenant, '7200'), 'debit', round(p.interest, 2)),
        jsonb_build_object('account_id', liab, 'credit', round(p.interest, 2)),
        jsonb_build_object('account_id', liab, 'debit', round(p.payment, 2)),
        jsonb_build_object('account_id', p.pay_account_id, 'credit', round(p.payment, 2)),
        jsonb_build_object('account_id', accounting.account_by_code(p_tenant, '6150'), 'debit', round(p.depreciation, 2)),
        jsonb_build_object('account_id', accounting.account_by_code(p_tenant, '1595'), 'credit', round(p.depreciation, 2))
      )) x WHERE (x->>'debit')::numeric > 0 OR (x->>'credit')::numeric > 0));
    UPDATE accounting.lease_periods SET entry_id = v_entry WHERE id = p.id AND entry_id IS NULL;
    IF NOT FOUND THEN
      RAISE EXCEPTION 'Lease month % was posted by another run; try again', p.period_no;
    END IF;
    n := n + 1;
  END LOOP;
  UPDATE accounting.leases l SET status = 'ended'
    WHERE l.tenant_id = p_tenant AND l.status = 'active'
      AND NOT EXISTS (SELECT 1 FROM accounting.lease_periods lp WHERE lp.lease_id = l.id AND lp.entry_id IS NULL);
  RETURN n;
END;
$$;

-- ---------------------------------------------------------------------------
-- 1b. run_ecl: serialise per tenant so two runs cannot both true-up from the same balance
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION accounting.run_ecl(p_tenant uuid, p_as_of date)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  required NUMERIC;
  held NUMERIC;
  change NUMERIC;
  allowance_acct UUID;
  expense_acct UUID;
  new_id UUID;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF p_as_of IS NULL OR p_as_of > current_date THEN
    RAISE EXCEPTION 'Choose a date that has passed';
  END IF;
  PERFORM pg_advisory_xact_lock(hashtextextended(p_tenant::text, 32));
  PERFORM accounting.ifrs_accounts(p_tenant);
  allowance_acct := accounting.account_by_code(p_tenant, '1290');
  expense_acct := accounting.account_by_code(p_tenant, '6310');
  IF NOT EXISTS (SELECT 1 FROM accounting.ecl_rates WHERE tenant_id = p_tenant) THEN
    PERFORM accounting.default_ecl_rates(p_tenant);
  END IF;

  SELECT round(coalesce(sum(p.allowance), 0), 2) INTO required FROM accounting.ecl_preview(p_tenant, p_as_of) p;
  held := -accounting.account_balance_at(p_tenant, '1290', p_as_of);
  change := round(required - held, 2);

  IF change <> 0 THEN
    new_id := accounting.insert_entry(
      p_tenant, p_as_of, 'Expected credit loss allowance at ' || p_as_of, 'ecl', NULL, NULL,
      jsonb_build_array(
        jsonb_build_object('account_id', expense_acct, 'debit', greatest(change, 0), 'credit', greatest(-change, 0)),
        jsonb_build_object('account_id', allowance_acct, 'debit', greatest(-change, 0), 'credit', greatest(change, 0))
      )
    );
  END IF;

  INSERT INTO accounting.ecl_runs (tenant_id, as_of, required_allowance, previous_allowance, entry_id, run_by)
    VALUES (p_tenant, p_as_of, required, held, new_id, auth.uid());
  RETURN new_id;
END;
$$;

-- ---------------------------------------------------------------------------
-- 2. Ledger integrity
-- ---------------------------------------------------------------------------
-- A journal entry can settle at most one lease month
CREATE UNIQUE INDEX IF NOT EXISTS lease_periods_entry_id_key
  ON accounting.lease_periods (entry_id) WHERE entry_id IS NOT NULL;

-- Read-only health check for a company's ledger
CREATE OR REPLACE FUNCTION accounting.ledger_integrity(p_tenant uuid)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_lock DATE;
  v_lock_set TIMESTAMPTZ;
  r JSONB;
BEGIN
  IF NOT EXISTS (SELECT 1 FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = (SELECT auth.uid())) THEN
    RAISE EXCEPTION 'Not found';
  END IF;
  SELECT lock_date, updated_at INTO v_lock, v_lock_set FROM accounting.settings WHERE tenant_id = p_tenant;
  SELECT jsonb_build_object(
    'unbalanced_entries', (SELECT count(*) FROM (
        SELECT e.id FROM accounting.journal_entries e
        LEFT JOIN accounting.journal_lines l ON l.entry_id = e.id
        WHERE e.tenant_id = p_tenant
        GROUP BY e.id
        HAVING coalesce(sum(l.debit), 0) <> coalesce(sum(l.credit), 0) OR count(l.id) < 2) x),
    'cross_tenant_lines', (SELECT count(*) FROM accounting.journal_lines l
        JOIN accounting.journal_entries e ON e.id = l.entry_id
        LEFT JOIN accounting.accounts a ON a.id = l.account_id
        WHERE e.tenant_id = p_tenant AND (l.tenant_id <> e.tenant_id OR a.tenant_id IS DISTINCT FROM e.tenant_id)),
    'unrounded_lines', (SELECT count(*) FROM accounting.journal_lines
        WHERE tenant_id = p_tenant AND (debit <> round(debit, 2) OR credit <> round(credit, 2))),
    'lock_date', v_lock,
    'entries_in_locked_period_after_lock', CASE WHEN v_lock IS NULL THEN 0 ELSE (
        SELECT count(*) FROM accounting.journal_entries
        WHERE tenant_id = p_tenant AND entry_date <= v_lock AND created_at > v_lock_set) END,
    'duplicate_lease_postings', (SELECT count(*) FROM (
        SELECT source_id FROM accounting.journal_entries
        WHERE tenant_id = p_tenant AND source_type = 'lease_period' AND reversal_of IS NULL
        GROUP BY source_id HAVING count(*) > 1) d),
    'duplicate_depreciation', (SELECT count(*) FROM (
        SELECT asset_id, period FROM accounting.depreciation_lines WHERE tenant_id = p_tenant
        GROUP BY asset_id, period HAVING count(*) > 1) d)
  ) INTO r;
  RETURN r || jsonb_build_object('ok',
    (r->>'unbalanced_entries')::int = 0 AND (r->>'cross_tenant_lines')::int = 0 AND (r->>'unrounded_lines')::int = 0
    AND (r->>'entries_in_locked_period_after_lock')::int = 0 AND (r->>'duplicate_lease_postings')::int = 0
    AND (r->>'duplicate_depreciation')::int = 0);
END;
$$;
REVOKE ALL ON FUNCTION accounting.ledger_integrity(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION accounting.ledger_integrity(uuid) TO authenticated;

-- ---------------------------------------------------------------------------
-- 3. Numeric safety: upper bounds (validated against existing rows)
-- ---------------------------------------------------------------------------
ALTER TABLE accounting.provisions ADD CONSTRAINT provisions_estimate_max CHECK (estimate < 1000000000000) NOT VALID;
ALTER TABLE accounting.provisions VALIDATE CONSTRAINT provisions_estimate_max;
ALTER TABLE accounting.provision_movements ADD CONSTRAINT provision_movements_amount_max CHECK (amount < 1000000000000) NOT VALID;
ALTER TABLE accounting.provision_movements VALIDATE CONSTRAINT provision_movements_amount_max;
ALTER TABLE accounting.leases ADD CONSTRAINT leases_direct_costs_max CHECK (direct_costs < 1000000000000) NOT VALID;
ALTER TABLE accounting.leases VALIDATE CONSTRAINT leases_direct_costs_max;
ALTER TABLE accounting.fixed_assets ADD CONSTRAINT fixed_assets_cost_max CHECK (cost < 1000000000000) NOT VALID;
ALTER TABLE accounting.fixed_assets VALIDATE CONSTRAINT fixed_assets_cost_max;
ALTER TABLE accounting.asset_impairments ADD CONSTRAINT asset_impairments_amount_bounds
  CHECK (amount > 0 AND amount < 1000000000000 AND recoverable_amount < 1000000000000) NOT VALID;
ALTER TABLE accounting.asset_impairments VALIDATE CONSTRAINT asset_impairments_amount_bounds;
ALTER TABLE accounting.oci_items ADD CONSTRAINT oci_items_amount_max CHECK (abs(amount) < 1000000000000) NOT VALID;
ALTER TABLE accounting.oci_items VALIDATE CONSTRAINT oci_items_amount_max;
ALTER TABLE accounting.cash_foreign_balances ADD CONSTRAINT cash_foreign_balances_max CHECK (abs(foreign_balance) < 1000000000000) NOT VALID;
ALTER TABLE accounting.cash_foreign_balances VALIDATE CONSTRAINT cash_foreign_balances_max;
ALTER TABLE inventory.nrv_writedowns ADD CONSTRAINT nrv_writedowns_amount_bounds
  CHECK (amount > 0 AND amount < 1000000000000 AND nrv_per_unit >= 0) NOT VALID;
ALTER TABLE inventory.nrv_writedowns VALIDATE CONSTRAINT nrv_writedowns_amount_bounds;
ALTER TABLE inventory.nrv_reversals ADD CONSTRAINT nrv_reversals_amount_bounds
  CHECK (amount > 0 AND amount < 1000000000000) NOT VALID;
ALTER TABLE inventory.nrv_reversals VALIDATE CONSTRAINT nrv_reversals_amount_bounds;

-- ---------------------------------------------------------------------------
-- 4. Foreign-key indexes (tables from 078/083/084/085/088/091/092/094)
-- ---------------------------------------------------------------------------
CREATE INDEX IF NOT EXISTS ecl_runs_entry_id_idx ON accounting.ecl_runs (entry_id);
CREATE INDEX IF NOT EXISTS fx_revaluations_entry_id_idx ON accounting.fx_revaluations (entry_id);
CREATE INDEX IF NOT EXISTS fx_revaluations_reversal_id_idx ON accounting.fx_revaluations (reversal_id);
CREATE INDEX IF NOT EXISTS leases_pay_account_id_idx ON accounting.leases (pay_account_id);
CREATE INDEX IF NOT EXISTS asset_impairments_entry_id_idx ON accounting.asset_impairments (entry_id);
CREATE INDEX IF NOT EXISTS asset_impairments_tenant_id_idx ON accounting.asset_impairments (tenant_id);
CREATE INDEX IF NOT EXISTS nrv_writedowns_entry_id_idx ON inventory.nrv_writedowns (entry_id);
CREATE INDEX IF NOT EXISTS nrv_writedowns_tenant_id_idx ON inventory.nrv_writedowns (tenant_id);
CREATE INDEX IF NOT EXISTS provisions_expense_account_id_idx ON accounting.provisions (expense_account_id);
CREATE INDEX IF NOT EXISTS provision_movements_cash_account_id_idx ON accounting.provision_movements (cash_account_id);
CREATE INDEX IF NOT EXISTS provision_movements_entry_id_idx ON accounting.provision_movements (entry_id);
CREATE INDEX IF NOT EXISTS provision_movements_tenant_id_idx ON accounting.provision_movements (tenant_id);
CREATE INDEX IF NOT EXISTS equity_transactions_cash_account_id_idx ON accounting.equity_transactions (cash_account_id);
CREATE INDEX IF NOT EXISTS equity_transactions_entry_id_idx ON accounting.equity_transactions (entry_id);
CREATE INDEX IF NOT EXISTS oci_items_counter_account_id_idx ON accounting.oci_items (counter_account_id);
CREATE INDEX IF NOT EXISTS oci_items_entry_id_idx ON accounting.oci_items (entry_id);
CREATE INDEX IF NOT EXISTS related_parties_customer_id_idx ON accounting.related_parties (customer_id);
CREATE INDEX IF NOT EXISTS related_parties_employee_id_idx ON accounting.related_parties (employee_id);
CREATE INDEX IF NOT EXISTS related_parties_vendor_id_idx ON accounting.related_parties (vendor_id);
CREATE INDEX IF NOT EXISTS segment_cost_centers_tenant_id_idx ON accounting.segment_cost_centers (tenant_id);
CREATE INDEX IF NOT EXISTS lease_modifications_entry_id_idx ON accounting.lease_modifications (entry_id);
CREATE INDEX IF NOT EXISTS lease_modifications_settlement_account_id_idx ON accounting.lease_modifications (settlement_account_id);
CREATE INDEX IF NOT EXISTS lease_modifications_tenant_id_idx ON accounting.lease_modifications (tenant_id);
CREATE INDEX IF NOT EXISTS nrv_reversals_entry_id_idx ON inventory.nrv_reversals (entry_id);
CREATE INDEX IF NOT EXISTS nrv_reversals_tenant_id_idx ON inventory.nrv_reversals (tenant_id);
CREATE INDEX IF NOT EXISTS fx_bank_revaluations_entry_id_idx ON accounting.fx_bank_revaluations (entry_id);
CREATE INDEX IF NOT EXISTS fx_bank_revaluations_reversal_id_idx ON accounting.fx_bank_revaluations (reversal_id);

-- ---------------------------------------------------------------------------
-- 5. Trigger function should not be callable through the API
-- ---------------------------------------------------------------------------
REVOKE EXECUTE ON FUNCTION discovery.guard_agent_sources() FROM PUBLIC, anon, authenticated;
