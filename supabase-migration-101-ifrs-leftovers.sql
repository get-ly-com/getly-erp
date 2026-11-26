-- Run after supabase-migration-096 (needs 087, 089, 090, 093, 095).
-- IFRS leftovers. Everything posts through accounting.insert_entry / sync_entry.
--
-- 1. IAS 12 tax losses. accounting.tax_losses is the loss register (year incurred, amount, expiry,
--    utilised). run_current_tax (same signature) now: a negative taxable profit gives current tax 0 and
--    adds the loss to the register (expiry = period end + the tenant's carry-forward years, if set);
--    a positive taxable profit first uses losses incurred before the period start that have not expired
--    by the period end, oldest first, and tax is charged on what is left. Re-running a period unwinds
--    its own utilisations first; a loss already used by another period cannot be cut below that use.
--    Brought-forward losses can be entered by hand. A deferred tax asset on unused losses
--    (run_tax_loss_dta) is recognised only when the user ticks 'probable future taxable profit';
--    it posts Dr 1700 / Cr 8000 (or back) with source 'tax_loss'. run_deferred_tax (same signature)
--    now ignores the 'tax_loss' part of 1700, so the two runs never undo each other.
--    ETR: loss_effect = tax on losses incurred (unrelieved) - tax saved by losses utilised;
--    other_effect is any rounding left over.
-- 2. IAS 19 plan assets. Account 2910 Plan Assets is a liability-type contra account to 2900 (it
--    carries a debit balance). The DBO stays gross in 2900, so the existing valuation logic keeps
--    working, and 2900 + 2910 together are the net defined benefit liability (DBO - plan assets),
--    which is what IAS 19.63 presents. record_plan_assets per plan:
--      contributions          Dr 2910 / Cr bank
--      interest income        Dr 2910 / Cr 7200 (opening fair value x discount rate; part of net interest)
--      benefits paid by plan  Dr 2900 / Cr 2910
--      return excl. interest  Dr 2910 / Cr 3300 (gain) or the reverse, so 2910 equals the closing fair value
--    record_benefit_valuation (same signature) counts benefits the plan paid since the last valuation
--    so the remeasurement plug stays right. Asset ceiling (IAS 19.64): a surplus is shown capped at
--    the ceiling the user enters; the ceiling effect is reported, not posted.
-- 3. IFRS 9 rebalancing: rebalance_hedge remeasures first (ineffectiveness recognised), then changes
--    the hedge ratio without discontinuing, logged as a 'rebalance' event.
-- 4. IAS 38 partial capitalisation: create_development_split records the date all six criteria were
--    met; costs before it are expensed (Dr 6190), costs after it capitalised (Dr 1800).
-- 5. IFRS 7: ifrs7_disclosures (same signature, existing keys kept) adds treasury bond holdings
--    (amortised cost, straight-line premium/discount) and treasury facilities (borrowings at amortised
--    cost = drawn) with maturity buckets. These come from the treasury register, not the ledger.

-- 1. IAS 12 tax losses -----------------------------------------------------------------------------

ALTER TABLE accounting.tax_settings ADD COLUMN loss_carry_years INTEGER CHECK (loss_carry_years BETWEEN 1 AND 100);
ALTER TABLE accounting.tax_periods ADD COLUMN loss_incurred NUMERIC(14, 2) NOT NULL DEFAULT 0,
  ADD COLUMN losses_utilised NUMERIC(14, 2) NOT NULL DEFAULT 0;

CREATE TABLE accounting.tax_losses (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  tax_period_id UUID UNIQUE REFERENCES accounting.tax_periods(id) ON DELETE CASCADE,
  source TEXT NOT NULL CHECK (source IN ('period', 'manual')),
  year_incurred INTEGER NOT NULL CHECK (year_incurred BETWEEN 1900 AND 2200),
  incurred_on DATE NOT NULL,
  amount NUMERIC(14, 2) NOT NULL CHECK (amount > 0),
  expiry_date DATE,
  utilised NUMERIC(14, 2) NOT NULL DEFAULT 0 CHECK (utilised >= 0),
  note TEXT CHECK (length(note) <= 500),
  created_by UUID,
  created_at TIMESTAMP DEFAULT now(),
  CHECK (utilised <= amount),
  CHECK (source = 'manual' OR tax_period_id IS NOT NULL)
);
CREATE INDEX idx_tax_losses_tenant ON accounting.tax_losses (tenant_id, incurred_on);

CREATE TABLE accounting.tax_loss_utilisations (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  loss_id UUID NOT NULL REFERENCES accounting.tax_losses(id) ON DELETE CASCADE,
  tax_period_id UUID NOT NULL REFERENCES accounting.tax_periods(id) ON DELETE CASCADE,
  amount NUMERIC(14, 2) NOT NULL CHECK (amount > 0),
  created_at TIMESTAMP DEFAULT now()
);
CREATE INDEX idx_tax_loss_utilisations_loss ON accounting.tax_loss_utilisations (loss_id);
CREATE INDEX idx_tax_loss_utilisations_period ON accounting.tax_loss_utilisations (tax_period_id);

CREATE TABLE accounting.tax_loss_dta_runs (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  run_date DATE NOT NULL,
  rate NUMERIC(6, 3) NOT NULL,
  unused_losses NUMERIC(14, 2) NOT NULL,
  dta_full NUMERIC(14, 2) NOT NULL,
  dta_required NUMERIC(14, 2) NOT NULL,
  probable BOOLEAN NOT NULL,
  dta_before NUMERIC(14, 2) NOT NULL,
  expense NUMERIC(14, 2) NOT NULL,          -- charge (+) or credit (-) to 8000
  entry_id UUID REFERENCES accounting.journal_entries(id),
  created_by UUID,
  created_at TIMESTAMP DEFAULT now()
);
CREATE INDEX idx_tax_loss_dta_runs_tenant ON accounting.tax_loss_dta_runs (tenant_id);

ALTER TABLE accounting.tax_losses ENABLE ROW LEVEL SECURITY;
ALTER TABLE accounting.tax_loss_utilisations ENABLE ROW LEVEL SECURITY;
ALTER TABLE accounting.tax_loss_dta_runs ENABLE ROW LEVEL SECURITY;
CREATE POLICY tenant_rows ON accounting.tax_losses FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = (select auth.uid())));
CREATE POLICY tenant_rows ON accounting.tax_loss_utilisations FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = (select auth.uid())));
CREATE POLICY tenant_rows ON accounting.tax_loss_dta_runs FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = (select auth.uid())));
GRANT SELECT ON accounting.tax_losses, accounting.tax_loss_utilisations, accounting.tax_loss_dta_runs TO authenticated;
CREATE TRIGGER audit_row AFTER INSERT OR UPDATE OR DELETE ON accounting.tax_losses
  FOR EACH ROW EXECUTE FUNCTION accounting.audit_row();

-- Backfill: periods already run with a negative taxable profit become losses in the register.
-- (Later periods already run are not re-computed; re-run them to use these losses.)
INSERT INTO accounting.tax_losses (tenant_id, tax_period_id, source, year_incurred, incurred_on, amount)
  SELECT tenant_id, id, 'period', extract(year FROM period_end)::int, period_end, -taxable_profit
  FROM accounting.tax_periods WHERE taxable_profit < 0;
UPDATE accounting.tax_periods SET loss_incurred = -taxable_profit WHERE taxable_profit < 0;

-- Internal: the part of 1700 that came from tax-loss DTA runs, at a date.
CREATE FUNCTION accounting.tax_loss_dta_balance(p_tenant uuid, p_date date)
 RETURNS numeric LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
  SELECT coalesce(sum(l.debit - l.credit), 0)
  FROM accounting.journal_lines l
  JOIN accounting.journal_entries e ON e.id = l.entry_id
  JOIN accounting.accounts a ON a.id = l.account_id
  WHERE l.tenant_id = p_tenant AND a.code = '1700' AND e.source_type = 'tax_loss' AND e.entry_date <= p_date;
$function$;

-- Internal: losses still unused at a date (incurred by then, not expired by then, net of use by periods ended by then).
CREATE FUNCTION accounting.tax_losses_unused(p_tenant uuid, p_date date)
 RETURNS numeric LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
  SELECT coalesce(sum(greatest(x.amount - coalesce((SELECT sum(u.amount) FROM accounting.tax_loss_utilisations u
      JOIN accounting.tax_periods p ON p.id = u.tax_period_id WHERE u.loss_id = x.id AND p.period_end <= p_date), 0), 0)), 0)
  FROM accounting.tax_losses x
  WHERE x.tenant_id = p_tenant AND x.incurred_on <= p_date AND (x.expiry_date IS NULL OR x.expiry_date >= p_date);
$function$;

CREATE FUNCTION accounting.set_tax_loss_carry_years(p_tenant uuid, p_years integer)
 RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF p_years IS NOT NULL AND (p_years < 1 OR p_years > 100) THEN
    RAISE EXCEPTION 'Enter between 1 and 100 years, or leave it blank for losses that never expire';
  END IF;
  UPDATE accounting.tax_settings SET loss_carry_years = p_years, updated_by = auth.uid(), updated_at = now() WHERE tenant_id = p_tenant;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Set your corporate tax rate first';
  END IF;
END;
$function$;

-- Add a brought-forward loss by hand (p_id NULL), or edit one. A loss from a tax period only has its
-- expiry and note edited; its amount comes from the period.
CREATE FUNCTION accounting.save_tax_loss(p_tenant uuid, p_id uuid, p_year integer, p_amount numeric, p_expiry date, p_note text)
 RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  x accounting.tax_losses;
  v_amt NUMERIC := round(p_amount, 2);
  v_id UUID;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF p_id IS NULL THEN
    IF p_year IS NULL OR p_year < 1900 OR p_year > extract(year FROM current_date) THEN
      RAISE EXCEPTION 'Enter the year the loss was incurred (not a future year)';
    END IF;
    IF v_amt IS NULL OR v_amt <= 0 THEN
      RAISE EXCEPTION 'Enter the loss as an amount above zero';
    END IF;
    IF p_expiry IS NOT NULL AND p_expiry <= make_date(p_year, 12, 31) THEN
      RAISE EXCEPTION 'The expiry date must be after the year the loss was incurred';
    END IF;
    INSERT INTO accounting.tax_losses (tenant_id, source, year_incurred, incurred_on, amount, expiry_date, note, created_by)
      VALUES (p_tenant, 'manual', p_year, make_date(p_year, 12, 31), v_amt, p_expiry, nullif(trim(p_note), ''), auth.uid())
      RETURNING id INTO v_id;
    RETURN v_id;
  END IF;
  SELECT * INTO x FROM accounting.tax_losses WHERE id = p_id AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Tax loss not found';
  END IF;
  IF p_expiry IS NOT NULL AND p_expiry <= x.incurred_on THEN
    RAISE EXCEPTION 'The expiry date must be after the loss was incurred';
  END IF;
  IF x.source = 'manual' THEN
    IF p_year IS NULL OR p_year < 1900 OR p_year > extract(year FROM current_date) THEN
      RAISE EXCEPTION 'Enter the year the loss was incurred (not a future year)';
    END IF;
    IF v_amt IS NULL OR v_amt <= 0 OR v_amt < x.utilised THEN
      RAISE EXCEPTION 'The loss must be above zero and at least the % already used', x.utilised;
    END IF;
    IF x.utilised > 0 AND p_year <> x.year_incurred THEN
      RAISE EXCEPTION 'This loss has been used, so its year can''t change';
    END IF;
    UPDATE accounting.tax_losses SET year_incurred = p_year, incurred_on = make_date(p_year, 12, 31), amount = v_amt,
      expiry_date = p_expiry, note = nullif(trim(p_note), '') WHERE id = p_id;
  ELSE
    UPDATE accounting.tax_losses SET expiry_date = p_expiry, note = nullif(trim(p_note), '') WHERE id = p_id;
  END IF;
  RETURN p_id;
END;
$function$;

CREATE FUNCTION accounting.remove_tax_loss(p_tenant uuid, p_id uuid)
 RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  DELETE FROM accounting.tax_losses WHERE id = p_id AND tenant_id = p_tenant AND source = 'manual' AND utilised = 0;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Only a hand-entered loss that has not been used can be removed';
  END IF;
END;
$function$;

-- Same signature as 087. Adds the loss register: a loss is added, earlier losses are used first.
CREATE OR REPLACE FUNCTION accounting.run_current_tax(p_tenant uuid, p_start date, p_end date, p_non_deductible numeric,
  p_exempt_income numeric, p_note text)
 RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  v_rate NUMERIC;
  v_years INTEGER;
  v_pbt NUMERIC;
  v_nd NUMERIC := round(coalesce(p_non_deductible, 0), 2);
  v_ex NUMERIC := round(coalesce(p_exempt_income, 0), 2);
  v_taxable NUMERIC;
  v_tax NUMERIC;
  v_left NUMERIC;
  v_use NUMERIC;
  v_used NUMERIC := 0;
  v_id UUID;
  u RECORD;
  x accounting.tax_losses;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF p_start IS NULL OR p_end IS NULL OR p_end < p_start THEN
    RAISE EXCEPTION 'Choose a period whose end is on or after its start';
  END IF;
  IF p_end > current_date THEN
    RAISE EXCEPTION 'The period cannot end in the future';
  END IF;
  IF v_nd < 0 OR v_ex < 0 THEN
    RAISE EXCEPTION 'Enter non-deductible expenses and exempt income as amounts of zero or more';
  END IF;
  IF EXISTS (SELECT 1 FROM accounting.tax_periods WHERE tenant_id = p_tenant AND period_start <= p_end AND period_end >= p_start
      AND NOT (period_start = p_start AND period_end = p_end)) THEN
    RAISE EXCEPTION 'This period overlaps a tax period already run. Re-run that exact period instead.';
  END IF;
  v_rate := accounting.tax_rate(p_tenant);
  SELECT loss_carry_years INTO v_years FROM accounting.tax_settings WHERE tenant_id = p_tenant;
  PERFORM accounting.tax_accounts(p_tenant);
  v_pbt := accounting.profit_before_tax(p_tenant, p_start, p_end);
  v_taxable := v_pbt + v_nd - v_ex;

  INSERT INTO accounting.tax_periods (tenant_id, period_start, period_end, profit_before_tax, non_deductible, exempt_income,
      taxable_profit, rate, current_tax, note, created_by)
    VALUES (p_tenant, p_start, p_end, v_pbt, v_nd, v_ex, v_taxable, v_rate, 0, nullif(trim(p_note), ''), auth.uid())
    ON CONFLICT (tenant_id, period_start, period_end) DO UPDATE SET profit_before_tax = excluded.profit_before_tax,
      non_deductible = excluded.non_deductible, exempt_income = excluded.exempt_income, taxable_profit = excluded.taxable_profit,
      rate = excluded.rate, note = excluded.note, runs = accounting.tax_periods.runs + 1, updated_at = now()
    RETURNING id INTO v_id;

  -- Unwind this period's earlier use of losses.
  FOR u IN SELECT * FROM accounting.tax_loss_utilisations WHERE tax_period_id = v_id LOOP
    UPDATE accounting.tax_losses SET utilised = utilised - u.amount WHERE id = u.loss_id;
  END LOOP;
  DELETE FROM accounting.tax_loss_utilisations WHERE tax_period_id = v_id;

  -- This period's own loss.
  SELECT * INTO x FROM accounting.tax_losses WHERE tax_period_id = v_id FOR UPDATE;
  IF v_taxable < 0 THEN
    IF x.id IS NULL THEN
      INSERT INTO accounting.tax_losses (tenant_id, tax_period_id, source, year_incurred, incurred_on, amount, expiry_date, created_by)
        VALUES (p_tenant, v_id, 'period', extract(year FROM p_end)::int, p_end, -v_taxable,
          CASE WHEN v_years IS NOT NULL THEN (p_end + make_interval(years => v_years))::date END, auth.uid());
    ELSE
      IF -v_taxable < x.utilised THEN
        RAISE EXCEPTION 'Later periods have already used % of this period''s loss; the new loss (%) is smaller. Re-run those periods after reducing their use.',
          x.utilised, -v_taxable;
      END IF;
      UPDATE accounting.tax_losses SET amount = -v_taxable WHERE id = x.id;
    END IF;
  ELSIF x.id IS NOT NULL THEN
    IF x.utilised > 0 THEN
      RAISE EXCEPTION 'Later periods have already used % of this period''s loss, so it can''t become a profit. Re-run those periods first.', x.utilised;
    END IF;
    DELETE FROM accounting.tax_losses WHERE id = x.id;
  END IF;

  -- Use earlier losses against a profit, oldest first, skipping any expired by the period end.
  IF v_taxable > 0 THEN
    v_left := v_taxable;
    FOR x IN SELECT * FROM accounting.tax_losses WHERE tenant_id = p_tenant AND incurred_on < p_start AND amount > utilised
        AND (expiry_date IS NULL OR expiry_date >= p_end) ORDER BY incurred_on, created_at FOR UPDATE LOOP
      EXIT WHEN v_left <= 0;
      v_use := least(x.amount - x.utilised, v_left);
      UPDATE accounting.tax_losses SET utilised = utilised + v_use WHERE id = x.id;
      INSERT INTO accounting.tax_loss_utilisations (tenant_id, loss_id, tax_period_id, amount) VALUES (p_tenant, x.id, v_id, v_use);
      v_left := v_left - v_use;
      v_used := v_used + v_use;
    END LOOP;
  END IF;

  v_tax := round(greatest(v_taxable - v_used, 0) * v_rate / 100, 2);
  UPDATE accounting.tax_periods SET current_tax = v_tax, loss_incurred = greatest(-v_taxable, 0), losses_utilised = v_used
    WHERE id = v_id;

  -- Reverses any earlier entry for this period and reposts the new amount (nothing posted for zero tax).
  PERFORM accounting.sync_entry(p_tenant, 'income_tax', v_id, p_end,
    'Current income tax ' || to_char(p_start, 'YYYY-MM-DD') || ' to ' || to_char(p_end, 'YYYY-MM-DD'),
    CASE WHEN v_tax > 0 THEN accounting.transfer_lines(p_tenant, '8000', '2160', v_tax) END);
  RETURN v_id;
END;
$function$;

-- Same signature as 087. The temporary-difference DTA now ignores the tax-loss part of 1700.
CREATE OR REPLACE FUNCTION accounting.run_deferred_tax(p_tenant uuid, p_date date, p_dta_probable boolean)
 RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  v_rate NUMERIC;
  v_taxable NUMERIC;
  v_deductible NUMERIC;
  v_dtl NUMERIC;
  v_dta_full NUMERIC;
  v_dta NUMERIC;
  v_dta_bal NUMERIC;
  v_dtl_bal NUMERIC;
  v_d_dta NUMERIC;
  v_d_dtl NUMERIC;
  v_exp NUMERIC;
  v_lines JSONB := '[]'::jsonb;
  v_id UUID := gen_random_uuid();
  v_entry UUID;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF p_date IS NULL OR p_date > current_date THEN
    RAISE EXCEPTION 'Choose a date that is not in the future';
  END IF;
  v_rate := accounting.tax_rate(p_tenant);
  PERFORM accounting.tax_accounts(p_tenant);

  SELECT coalesce(sum(greatest(d, 0)), 0), coalesce(sum(greatest(-d, 0)), 0) INTO v_taxable, v_deductible
  FROM (SELECT accounting.temporary_difference(item_kind, carrying_amount, tax_base) d
        FROM accounting.temporary_differences WHERE tenant_id = p_tenant AND status = 'active' AND as_at <= p_date) x;

  v_dtl := round(v_taxable * v_rate / 100, 2);
  v_dta_full := round(v_deductible * v_rate / 100, 2);
  v_dta := CASE WHEN coalesce(p_dta_probable, false) THEN v_dta_full ELSE 0 END;

  v_dta_bal := accounting.account_balance_at(p_tenant, '1700', p_date) - accounting.tax_loss_dta_balance(p_tenant, p_date);
  v_dtl_bal := -accounting.account_balance_at(p_tenant, '2750', p_date);
  v_d_dta := v_dta - v_dta_bal;      -- + means debit 1700
  v_d_dtl := v_dtl - v_dtl_bal;      -- + means credit 2750
  v_exp := v_d_dtl - v_d_dta;        -- + means debit 8000

  IF v_d_dta = 0 AND v_d_dtl = 0 THEN
    v_entry := NULL;
  ELSE
    IF v_d_dta <> 0 THEN
      v_lines := v_lines || jsonb_build_array(jsonb_build_object('account_id', accounting.account_by_code(p_tenant, '1700'),
        CASE WHEN v_d_dta > 0 THEN 'debit' ELSE 'credit' END, abs(v_d_dta)));
    END IF;
    IF v_d_dtl <> 0 THEN
      v_lines := v_lines || jsonb_build_array(jsonb_build_object('account_id', accounting.account_by_code(p_tenant, '2750'),
        CASE WHEN v_d_dtl > 0 THEN 'credit' ELSE 'debit' END, abs(v_d_dtl)));
    END IF;
    IF v_exp <> 0 THEN
      v_lines := v_lines || jsonb_build_array(jsonb_build_object('account_id', accounting.account_by_code(p_tenant, '8000'),
        CASE WHEN v_exp > 0 THEN 'debit' ELSE 'credit' END, abs(v_exp)));
    END IF;
    v_entry := accounting.insert_entry(p_tenant, p_date, 'Deferred tax at ' || to_char(p_date, 'YYYY-MM-DD'),
      'deferred_tax', v_id, NULL, v_lines);
  END IF;

  INSERT INTO accounting.deferred_tax_runs (id, tenant_id, run_date, rate, taxable_total, deductible_total, dtl_required,
      dta_required, dta_unrecognised, dta_probable, dta_before, dtl_before, expense, entry_id, created_by)
    VALUES (v_id, p_tenant, p_date, v_rate, v_taxable, v_deductible, v_dtl, v_dta, v_dta_full - v_dta,
      coalesce(p_dta_probable, false), v_dta_bal, v_dtl_bal, v_exp, v_entry, auth.uid());
  RETURN v_id;
END;
$function$;

-- Deferred tax asset on unused tax losses (IAS 12.34), only when future taxable profit is probable.
CREATE FUNCTION accounting.run_tax_loss_dta(p_tenant uuid, p_date date, p_probable boolean)
 RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  v_rate NUMERIC;
  v_unused NUMERIC;
  v_full NUMERIC;
  v_req NUMERIC;
  v_bal NUMERIC;
  v_d NUMERIC;
  v_id UUID := gen_random_uuid();
  v_entry UUID;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF p_date IS NULL OR p_date > current_date THEN
    RAISE EXCEPTION 'Choose a date that is not in the future';
  END IF;
  v_rate := accounting.tax_rate(p_tenant);
  PERFORM accounting.tax_accounts(p_tenant);
  v_unused := accounting.tax_losses_unused(p_tenant, p_date);
  v_full := round(v_unused * v_rate / 100, 2);
  v_req := CASE WHEN coalesce(p_probable, false) THEN v_full ELSE 0 END;
  v_bal := accounting.tax_loss_dta_balance(p_tenant, p_date);
  v_d := v_req - v_bal;                    -- + means debit 1700 / credit 8000
  IF v_d <> 0 THEN
    v_entry := accounting.insert_entry(p_tenant, p_date, 'Deferred tax asset on unused tax losses at ' || to_char(p_date, 'YYYY-MM-DD'),
      'tax_loss', v_id, NULL, CASE WHEN v_d > 0
        THEN accounting.transfer_lines(p_tenant, '1700', '8000', v_d)
        ELSE accounting.transfer_lines(p_tenant, '8000', '1700', -v_d) END);
  END IF;
  INSERT INTO accounting.tax_loss_dta_runs (id, tenant_id, run_date, rate, unused_losses, dta_full, dta_required, probable,
      dta_before, expense, entry_id, created_by)
    VALUES (v_id, p_tenant, p_date, v_rate, v_unused, v_full, v_req, coalesce(p_probable, false), v_bal, -v_d, v_entry, auth.uid());
  RETURN v_id;
END;
$function$;

-- Same signature as 087. Adds the loss register, loss DTA runs, and splits the ETR loss effect.
CREATE OR REPLACE FUNCTION accounting.income_tax_overview(p_tenant uuid)
 RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  v_rate NUMERIC;
  v_years INTEGER;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  SELECT corporate_rate, loss_carry_years INTO v_rate, v_years FROM accounting.tax_settings WHERE tenant_id = p_tenant;
  RETURN jsonb_build_object(
    'rate', v_rate,
    'loss_carry_years', v_years,
    'balances', jsonb_build_object(
      'payable', -accounting.account_balance_at(p_tenant, '2160', 'infinity'::date),
      'dta', accounting.account_balance_at(p_tenant, '1700', 'infinity'::date),
      'dta_losses', accounting.tax_loss_dta_balance(p_tenant, 'infinity'::date),
      'dtl', -accounting.account_balance_at(p_tenant, '2750', 'infinity'::date),
      'unused_losses', accounting.tax_losses_unused(p_tenant, current_date)),
    'periods', coalesce((SELECT jsonb_agg(jsonb_build_object(
        'id', p.id, 'start', p.period_start, 'end', p.period_end, 'runs', p.runs, 'note', p.note, 'rate', p.rate,
        'profit_before_tax', p.profit_before_tax, 'non_deductible', p.non_deductible, 'exempt_income', p.exempt_income,
        'taxable_profit', p.taxable_profit, 'current_tax', p.current_tax,
        'loss_incurred', p.loss_incurred, 'losses_utilised', p.losses_utilised,
        'ledger_profit_now', accounting.profit_before_tax(p_tenant, p.period_start, p.period_end),
        -- effective tax rate reconciliation
        'tax_at_rate', round(p.profit_before_tax * p.rate / 100, 2),
        'non_deductible_effect', round(p.non_deductible * p.rate / 100, 2),
        'exempt_effect', -round(p.exempt_income * p.rate / 100, 2),
        'loss_unrelieved_effect', round(p.loss_incurred * p.rate / 100, 2),
        'loss_utilised_effect', -round(p.losses_utilised * p.rate / 100, 2),
        'loss_effect', round(p.loss_incurred * p.rate / 100, 2) - round(p.losses_utilised * p.rate / 100, 2),
        'other_effect', p.current_tax - round(p.profit_before_tax * p.rate / 100, 2)
          - round(p.non_deductible * p.rate / 100, 2) + round(p.exempt_income * p.rate / 100, 2)
          - round(p.loss_incurred * p.rate / 100, 2) + round(p.losses_utilised * p.rate / 100, 2),
        'deferred_tax', coalesce((SELECT sum(r.expense) FROM accounting.deferred_tax_runs r
          WHERE r.tenant_id = p_tenant AND r.run_date BETWEEN p.period_start AND p.period_end), 0)
          + coalesce((SELECT sum(r.expense) FROM accounting.tax_loss_dta_runs r
          WHERE r.tenant_id = p_tenant AND r.run_date BETWEEN p.period_start AND p.period_end), 0),
        'effective_rate', CASE WHEN p.profit_before_tax <> 0 THEN round(p.current_tax / p.profit_before_tax * 100, 2) END,
        'total_effective_rate', CASE WHEN p.profit_before_tax <> 0 THEN round((p.current_tax
          + coalesce((SELECT sum(r.expense) FROM accounting.deferred_tax_runs r
              WHERE r.tenant_id = p_tenant AND r.run_date BETWEEN p.period_start AND p.period_end), 0)
          + coalesce((SELECT sum(r.expense) FROM accounting.tax_loss_dta_runs r
              WHERE r.tenant_id = p_tenant AND r.run_date BETWEEN p.period_start AND p.period_end), 0))
          / p.profit_before_tax * 100, 2) END
      ) ORDER BY p.period_end DESC) FROM accounting.tax_periods p WHERE p.tenant_id = p_tenant), '[]'),
    'payments', coalesce((SELECT jsonb_agg(jsonb_build_object('id', t.id, 'amount', t.amount, 'date', t.paid_on, 'note', t.note,
        'account', a.code || ' ' || a.name) ORDER BY t.paid_on DESC, t.created_at DESC)
      FROM accounting.tax_payments t JOIN accounting.accounts a ON a.id = t.cash_account_id WHERE t.tenant_id = p_tenant), '[]'),
    'differences', coalesce((SELECT jsonb_agg(jsonb_build_object('id', d.id, 'name', d.name, 'kind', d.item_kind,
        'carrying_amount', d.carrying_amount, 'tax_base', d.tax_base, 'as_at', d.as_at, 'asset_id', d.asset_id,
        'difference', accounting.temporary_difference(d.item_kind, d.carrying_amount, d.tax_base),
        'deferred_tax', CASE WHEN v_rate IS NULL THEN NULL
          ELSE round(accounting.temporary_difference(d.item_kind, d.carrying_amount, d.tax_base) * v_rate / 100, 2) END
      ) ORDER BY d.as_at DESC, d.name) FROM accounting.temporary_differences d WHERE d.tenant_id = p_tenant AND d.status = 'active'), '[]'),
    'asset_suggestions', coalesce((SELECT jsonb_agg(jsonb_build_object('asset_id', r.id, 'name', r.name, 'book_value', r.book_value) ORDER BY r.name)
      FROM accounting.asset_register(p_tenant) r WHERE r.status <> 'disposed'
        AND NOT EXISTS (SELECT 1 FROM accounting.temporary_differences d WHERE d.asset_id = r.id AND d.status = 'active')), '[]'),
    'runs', coalesce((SELECT jsonb_agg(jsonb_build_object('id', r.id, 'date', r.run_date, 'rate', r.rate,
        'taxable_total', r.taxable_total, 'deductible_total', r.deductible_total, 'dtl', r.dtl_required, 'dta', r.dta_required,
        'dta_unrecognised', r.dta_unrecognised, 'dta_probable', r.dta_probable, 'expense', r.expense, 'posted', r.entry_id IS NOT NULL)
      ORDER BY r.run_date DESC, r.created_at DESC) FROM accounting.deferred_tax_runs r WHERE r.tenant_id = p_tenant), '[]'),
    'tax_losses', coalesce((SELECT jsonb_agg(jsonb_build_object('id', x.id, 'source', x.source, 'year', x.year_incurred,
        'incurred_on', x.incurred_on, 'amount', x.amount, 'utilised', x.utilised, 'remaining', x.amount - x.utilised,
        'expiry_date', x.expiry_date, 'expired', x.expiry_date IS NOT NULL AND x.expiry_date < current_date AND x.amount > x.utilised,
        'note', x.note) ORDER BY x.incurred_on, x.created_at)
      FROM accounting.tax_losses x WHERE x.tenant_id = p_tenant), '[]'),
    'loss_runs', coalesce((SELECT jsonb_agg(jsonb_build_object('id', r.id, 'date', r.run_date, 'rate', r.rate,
        'unused_losses', r.unused_losses, 'dta_full', r.dta_full, 'dta', r.dta_required, 'probable', r.probable,
        'expense', r.expense, 'posted', r.entry_id IS NOT NULL) ORDER BY r.run_date DESC, r.created_at DESC)
      FROM accounting.tax_loss_dta_runs r WHERE r.tenant_id = p_tenant), '[]'),
    'cash_accounts', coalesce((SELECT jsonb_agg(jsonb_build_object('id', a.id, 'name', a.code || ' ' || a.name) ORDER BY a.code)
      FROM accounting.accounts a WHERE a.tenant_id = p_tenant AND a.is_cash AND a.is_active), '[]')
  );
END;
$function$;

-- 2. IAS 19 plan assets ----------------------------------------------------------------------------

INSERT INTO accounting.accounts (tenant_id, code, name, type, is_system, is_cash)
SELECT t.id, '2910', 'Plan Assets', 'liability', true, false FROM public.tenants t
ON CONFLICT (tenant_id, code) DO NOTHING;

-- Same signature as 089, now also creates 2910.
CREATE OR REPLACE FUNCTION accounting.ensure_benefit_accounts(p_tenant uuid)
 RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
BEGIN
  INSERT INTO accounting.accounts (tenant_id, code, name, type, is_system, is_cash)
  SELECT p_tenant, a.code, a.name, a.type, true, false
  FROM (VALUES ('2900', 'Employee Benefit Obligations', 'liability'), ('6220', 'Employee Benefit Expense', 'expense'),
    ('7200', 'Interest Expense', 'expense'), ('3300', 'Other Reserves', 'equity'),
    ('2910', 'Plan Assets', 'liability')) a(code, name, type)
  ON CONFLICT (tenant_id, code) DO NOTHING;
END;
$function$;

ALTER TABLE accounting.benefit_valuations ADD COLUMN plan_benefits_paid NUMERIC(14, 2) NOT NULL DEFAULT 0;
ALTER TABLE accounting.benefit_plans ADD COLUMN asset_ceiling NUMERIC(14, 2) CHECK (asset_ceiling >= 0);

CREATE TABLE accounting.plan_asset_movements (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  plan_id UUID NOT NULL REFERENCES accounting.benefit_plans(id) ON DELETE CASCADE,
  movement_date DATE NOT NULL,
  discount_rate NUMERIC(6, 3) NOT NULL,
  opening_fv NUMERIC(14, 2) NOT NULL,
  contributions NUMERIC(14, 2) NOT NULL CHECK (contributions >= 0),
  interest_income NUMERIC(14, 2) NOT NULL CHECK (interest_income >= 0),
  benefits_paid NUMERIC(14, 2) NOT NULL CHECK (benefits_paid >= 0),
  remeasurement NUMERIC(14, 2) NOT NULL,         -- return on plan assets excluding interest: + gain to OCI, - loss
  closing_fv NUMERIC(14, 2) NOT NULL CHECK (closing_fv >= 0),
  cash_account_id UUID REFERENCES accounting.accounts(id),
  note TEXT CHECK (length(note) <= 500),
  entry_id UUID REFERENCES accounting.journal_entries(id),
  reversed BOOLEAN NOT NULL DEFAULT false,
  reversal_entry_id UUID REFERENCES accounting.journal_entries(id),
  created_by UUID,
  created_at TIMESTAMP DEFAULT now()
);
CREATE INDEX idx_plan_asset_movements_plan ON accounting.plan_asset_movements (plan_id, movement_date);
ALTER TABLE accounting.plan_asset_movements ENABLE ROW LEVEL SECURITY;
CREATE POLICY tenant_rows ON accounting.plan_asset_movements FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = (select auth.uid())));
GRANT SELECT ON accounting.plan_asset_movements TO authenticated;

CREATE FUNCTION accounting.plan_assets_fv(p_plan uuid)
 RETURNS numeric LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
  SELECT coalesce((SELECT m.closing_fv FROM accounting.plan_asset_movements m WHERE m.plan_id = p_plan AND NOT m.reversed
    ORDER BY m.movement_date DESC, m.created_at DESC LIMIT 1), 0);
$function$;

-- Plan asset roll-forward to a date. Interest income = opening fair value x discount rate (a year's worth,
-- like the interest cost in record_benefit_valuation). The return excluding interest is the plug that makes
-- the closing fair value equal the figure entered.
CREATE FUNCTION accounting.record_plan_assets(p_tenant uuid, p_plan uuid, p_date date, p_contributions numeric,
  p_cash_account uuid, p_interest numeric, p_benefits_paid numeric, p_closing_fv numeric, p_note text)
 RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  pl accounting.benefit_plans;
  v_last DATE;
  v_open NUMERIC;
  v_c NUMERIC := round(coalesce(p_contributions, 0), 2);
  v_i NUMERIC;
  v_paid NUMERIC := round(coalesce(p_benefits_paid, 0), 2);
  v_close NUMERIC := round(p_closing_fv, 2);
  v_rem NUMERIC;
  v_pa UUID; v_obl UUID; v_oci UUID;
  v_lines JSONB := '[]';
  v_id UUID;
  v_entry UUID;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  PERFORM accounting.ensure_benefit_accounts(p_tenant);
  SELECT * INTO pl FROM accounting.benefit_plans WHERE id = p_plan AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND OR pl.status <> 'active' THEN
    RAISE EXCEPTION 'Active benefit plan not found';
  END IF;
  IF pl.plan_type = 'end_of_service' THEN
    RAISE EXCEPTION 'An end-of-service gratuity is unfunded; plan assets apply to funded plans';
  END IF;
  IF p_date IS NULL OR p_date > current_date OR p_date <= pl.opening_date THEN
    RAISE EXCEPTION 'Choose a date after the plan opened and not in the future';
  END IF;
  SELECT max(movement_date) INTO v_last FROM accounting.plan_asset_movements WHERE plan_id = p_plan AND NOT reversed;
  IF v_last IS NOT NULL AND p_date <= v_last THEN
    RAISE EXCEPTION 'The date must be after the last plan asset record (%)', to_char(v_last, 'DD Mon YYYY');
  END IF;
  IF v_c < 0 OR v_paid < 0 OR coalesce(p_interest, 0) < 0 THEN
    RAISE EXCEPTION 'Contributions, interest income and benefits paid cannot be negative';
  END IF;
  IF v_close IS NULL OR v_close < 0 THEN
    RAISE EXCEPTION 'Enter the closing fair value of the plan assets';
  END IF;
  IF v_c > 0 AND NOT EXISTS (SELECT 1 FROM accounting.accounts WHERE id = p_cash_account AND tenant_id = p_tenant AND is_cash AND is_active) THEN
    RAISE EXCEPTION 'Choose the bank account the contributions were paid from';
  END IF;
  IF v_paid > 0 AND EXISTS (SELECT 1 FROM accounting.benefit_valuations WHERE plan_id = p_plan AND NOT reversed AND valuation_date >= p_date) THEN
    RAISE EXCEPTION 'A valuation on or after this date already exists; benefits paid by the plan must be recorded before the valuation that covers them';
  END IF;

  v_open := accounting.plan_assets_fv(p_plan);
  v_i := round(coalesce(p_interest, v_open * pl.discount_rate / 100), 2);
  IF v_paid > v_open + v_c + v_i THEN
    RAISE EXCEPTION 'Benefits paid (%) are more than the plan assets available (%)', v_paid, v_open + v_c + v_i;
  END IF;
  IF v_paid > accounting.benefit_plan_obligation(p_plan) THEN
    RAISE EXCEPTION 'Benefits paid are more than the obligation carried for this plan';
  END IF;
  v_rem := v_close - (v_open + v_c + v_i - v_paid);
  IF v_c = 0 AND v_i = 0 AND v_paid = 0 AND v_rem = 0 THEN
    RAISE EXCEPTION 'Nothing to post: every movement is zero';
  END IF;

  v_pa := accounting.account_by_code(p_tenant, '2910');
  v_obl := accounting.account_by_code(p_tenant, '2900');
  v_oci := accounting.account_by_code(p_tenant, '3300');
  IF v_c > 0 THEN
    v_lines := v_lines || jsonb_build_array(jsonb_build_object('account_id', v_pa, 'debit', v_c),
      jsonb_build_object('account_id', p_cash_account, 'credit', v_c));
  END IF;
  IF v_i > 0 THEN
    v_lines := v_lines || jsonb_build_array(jsonb_build_object('account_id', v_pa, 'debit', v_i),
      jsonb_build_object('account_id', accounting.account_by_code(p_tenant, '7200'), 'credit', v_i));
  END IF;
  IF v_paid > 0 THEN
    v_lines := v_lines || jsonb_build_array(jsonb_build_object('account_id', v_obl, 'debit', v_paid),
      jsonb_build_object('account_id', v_pa, 'credit', v_paid));
  END IF;
  IF v_rem > 0 THEN
    v_lines := v_lines || jsonb_build_array(jsonb_build_object('account_id', v_pa, 'debit', v_rem),
      jsonb_build_object('account_id', v_oci, 'credit', v_rem));
  ELSIF v_rem < 0 THEN
    v_lines := v_lines || jsonb_build_array(jsonb_build_object('account_id', v_oci, 'debit', -v_rem),
      jsonb_build_object('account_id', v_pa, 'credit', -v_rem));
  END IF;

  INSERT INTO accounting.plan_asset_movements (tenant_id, plan_id, movement_date, discount_rate, opening_fv, contributions,
      interest_income, benefits_paid, remeasurement, closing_fv, cash_account_id, note, created_by)
    VALUES (p_tenant, p_plan, p_date, pl.discount_rate, v_open, v_c, v_i, v_paid, v_rem, v_close,
      CASE WHEN v_c > 0 THEN p_cash_account END, nullif(trim(p_note), ''), auth.uid())
    RETURNING id INTO v_id;
  v_entry := accounting.insert_entry(p_tenant, p_date, 'IAS 19 plan assets: ' || pl.name || coalesce(' - ' || nullif(trim(p_note), ''), ''),
    'plan_assets', v_id, NULL, v_lines);
  UPDATE accounting.plan_asset_movements SET entry_id = v_entry WHERE id = v_id;
  RETURN v_id;
END;
$function$;

CREATE FUNCTION accounting.reverse_plan_assets(p_tenant uuid, p_movement uuid, p_date date)
 RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  m accounting.plan_asset_movements;
  v_lines JSONB;
  v_entry UUID;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  SELECT * INTO m FROM accounting.plan_asset_movements WHERE id = p_movement AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND OR m.reversed THEN
    RAISE EXCEPTION 'Plan asset record not found or already reversed';
  END IF;
  IF EXISTS (SELECT 1 FROM accounting.plan_asset_movements WHERE plan_id = m.plan_id AND NOT reversed
      AND (movement_date > m.movement_date OR (movement_date = m.movement_date AND created_at > m.created_at))) THEN
    RAISE EXCEPTION 'Reverse the later plan asset records of this plan first';
  END IF;
  IF m.benefits_paid > 0 AND EXISTS (SELECT 1 FROM accounting.benefit_valuations WHERE plan_id = m.plan_id AND NOT reversed
      AND valuation_date >= m.movement_date) THEN
    RAISE EXCEPTION 'A valuation already counts the benefits paid in this record; reverse that valuation first';
  END IF;
  IF p_date IS NULL OR p_date > current_date OR p_date < m.movement_date THEN
    RAISE EXCEPTION 'Choose a reversal date on or after the record date and not in the future';
  END IF;
  SELECT jsonb_agg(jsonb_build_object('account_id', l.account_id,
      CASE WHEN l.debit > 0 THEN 'credit' ELSE 'debit' END, greatest(l.debit, l.credit)))
    INTO v_lines FROM accounting.journal_lines l WHERE l.entry_id = m.entry_id;
  v_entry := accounting.insert_entry(p_tenant, p_date, 'Reversal of IAS 19 plan assets dated ' || to_char(m.movement_date, 'DD Mon YYYY'),
    'plan_assets', m.id, m.entry_id, v_lines);
  UPDATE accounting.plan_asset_movements SET reversed = true, reversal_entry_id = v_entry WHERE id = m.id;
  RETURN v_entry;
END;
$function$;

-- IAS 19.64 asset ceiling (present value of refunds / reductions in future contributions). NULL clears it.
CREATE FUNCTION accounting.set_asset_ceiling(p_tenant uuid, p_plan uuid, p_ceiling numeric)
 RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF p_ceiling IS NOT NULL AND p_ceiling < 0 THEN
    RAISE EXCEPTION 'The asset ceiling cannot be negative';
  END IF;
  UPDATE accounting.benefit_plans SET asset_ceiling = round(p_ceiling, 2) WHERE id = p_plan AND tenant_id = p_tenant;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Benefit plan not found';
  END IF;
END;
$function$;

-- Same signature as 089. Benefits the plan paid (Dr 2900 / Cr 2910) since the last valuation are part of
-- the roll-forward, so the remeasurement still makes 2900 equal the closing obligation.
CREATE OR REPLACE FUNCTION accounting.record_benefit_valuation(p_tenant uuid, p_plan uuid, p_date date, p_service_cost numeric,
  p_interest numeric, p_benefits_paid numeric, p_cash_account uuid, p_closing numeric, p_source text, p_note text)
 RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  pl accounting.benefit_plans;
  v_last DATE;
  v_open NUMERIC;
  v_sc NUMERIC := round(coalesce(p_service_cost, 0), 2);
  v_ic NUMERIC;
  v_paid NUMERIC := round(coalesce(p_benefits_paid, 0), 2);
  v_plan_paid NUMERIC;
  v_close NUMERIC := round(p_closing, 2);
  v_rem NUMERIC;
  v_obl UUID;
  v_oci UUID;
  v_lines JSONB := '[]';
  v_entry UUID;
  v_id UUID;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  PERFORM accounting.ensure_benefit_accounts(p_tenant);
  SELECT * INTO pl FROM accounting.benefit_plans WHERE id = p_plan AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND OR pl.status <> 'active' THEN
    RAISE EXCEPTION 'Active benefit plan not found';
  END IF;
  IF p_date IS NULL OR p_date > current_date THEN
    RAISE EXCEPTION 'Choose a valuation date that is not in the future';
  END IF;
  SELECT max(valuation_date) INTO v_last FROM accounting.benefit_valuations WHERE plan_id = p_plan AND NOT reversed;
  IF p_date <= coalesce(v_last, pl.opening_date) THEN
    RAISE EXCEPTION 'The valuation date must be after %', to_char(coalesce(v_last, pl.opening_date), 'DD Mon YYYY');
  END IF;
  IF v_sc < 0 OR v_paid < 0 OR coalesce(p_interest, 0) < 0 THEN
    RAISE EXCEPTION 'Service cost, interest cost and benefits paid cannot be negative';
  END IF;
  IF v_close IS NULL OR v_close < 0 THEN
    RAISE EXCEPTION 'Enter the closing obligation from the valuation';
  END IF;
  IF coalesce(p_source, '') NOT IN ('actuary', 'estimate') THEN
    RAISE EXCEPTION 'Say whether the figures come from an actuary or the estimate';
  END IF;
  IF v_paid > 0 AND NOT EXISTS (SELECT 1 FROM accounting.accounts WHERE id = p_cash_account AND tenant_id = p_tenant AND is_cash AND is_active) THEN
    RAISE EXCEPTION 'Choose the bank account the benefits were paid from';
  END IF;

  v_open := accounting.benefit_plan_obligation(p_plan);
  v_ic := round(coalesce(p_interest, v_open * pl.discount_rate / 100), 2);
  SELECT coalesce(sum(benefits_paid), 0) INTO v_plan_paid FROM accounting.plan_asset_movements
    WHERE plan_id = p_plan AND NOT reversed AND movement_date > coalesce(v_last, pl.opening_date) AND movement_date <= p_date;
  IF v_paid + v_plan_paid > v_open + v_sc + v_ic THEN
    RAISE EXCEPTION 'Benefits paid (%) are more than the obligation before remeasurement (%)', v_paid + v_plan_paid, v_open + v_sc + v_ic;
  END IF;
  v_rem := v_close - (v_open + v_sc + v_ic - v_paid - v_plan_paid);
  IF v_sc = 0 AND v_ic = 0 AND v_paid = 0 AND v_rem = 0 THEN
    RAISE EXCEPTION 'Nothing to post: every movement is zero';
  END IF;

  v_obl := accounting.account_by_code(p_tenant, '2900');
  v_oci := accounting.account_by_code(p_tenant, '3300');
  IF v_sc > 0 THEN
    v_lines := v_lines || jsonb_build_array(jsonb_build_object('account_id', accounting.account_by_code(p_tenant, '6220'), 'debit', v_sc),
      jsonb_build_object('account_id', v_obl, 'credit', v_sc));
  END IF;
  IF v_ic > 0 THEN
    v_lines := v_lines || jsonb_build_array(jsonb_build_object('account_id', accounting.account_by_code(p_tenant, '7200'), 'debit', v_ic),
      jsonb_build_object('account_id', v_obl, 'credit', v_ic));
  END IF;
  IF v_paid > 0 THEN
    v_lines := v_lines || jsonb_build_array(jsonb_build_object('account_id', v_obl, 'debit', v_paid),
      jsonb_build_object('account_id', p_cash_account, 'credit', v_paid));
  END IF;
  IF v_rem > 0 THEN
    v_lines := v_lines || jsonb_build_array(jsonb_build_object('account_id', v_oci, 'debit', v_rem),
      jsonb_build_object('account_id', v_obl, 'credit', v_rem));
  ELSIF v_rem < 0 THEN
    v_lines := v_lines || jsonb_build_array(jsonb_build_object('account_id', v_obl, 'debit', -v_rem),
      jsonb_build_object('account_id', v_oci, 'credit', -v_rem));
  END IF;

  INSERT INTO accounting.benefit_valuations (tenant_id, plan_id, valuation_date, discount_rate, opening, service_cost, interest_cost,
      benefits_paid, remeasurement, closing, cash_account_id, source, note, created_by, plan_benefits_paid)
    VALUES (p_tenant, p_plan, p_date, pl.discount_rate, v_open, v_sc, v_ic, v_paid, v_rem, v_close,
      CASE WHEN v_paid > 0 THEN p_cash_account END, p_source, nullif(trim(p_note), ''), auth.uid(), v_plan_paid)
    RETURNING id INTO v_id;
  v_entry := accounting.insert_entry(p_tenant, p_date, 'IAS 19 valuation: ' || pl.name || coalesce(' - ' || nullif(trim(p_note), ''), ''),
    'employee_benefit', v_id, NULL, v_lines);
  UPDATE accounting.benefit_valuations SET entry_id = v_entry WHERE id = v_id;
  RETURN v_id;
END;
$function$;

-- Same signature as 089. Adds plan assets, the net defined benefit liability (asset) and the asset ceiling.
CREATE OR REPLACE FUNCTION accounting.employee_benefits_overview(p_tenant uuid)
 RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
BEGIN
  PERFORM accounting.require_member(p_tenant);
  RETURN jsonb_build_object(
    'plans', coalesce((SELECT jsonb_agg(jsonb_build_object(
        'id', p.id, 'name', p.name, 'plan_type', p.plan_type, 'discount_rate', p.discount_rate, 'salary_growth', p.salary_growth,
        'opening_obligation', p.opening_obligation, 'opening_date', p.opening_date, 'notes', p.notes, 'status', p.status,
        'obligation', accounting.benefit_plan_obligation(p.id),
        'plan_assets', accounting.plan_assets_fv(p.id),
        'net_liability', accounting.benefit_plan_obligation(p.id) - accounting.plan_assets_fv(p.id),
        'asset_ceiling', p.asset_ceiling,
        -- a surplus (net asset) is recognised only up to the ceiling; the excess is the ceiling effect (not posted)
        'ceiling_effect', CASE WHEN p.asset_ceiling IS NOT NULL THEN greatest(accounting.plan_assets_fv(p.id)
          - accounting.benefit_plan_obligation(p.id) - p.asset_ceiling, 0) ELSE 0 END,
        'valuations', coalesce((SELECT jsonb_agg(jsonb_build_object('id', v.id, 'date', v.valuation_date, 'discount_rate', v.discount_rate,
            'opening', v.opening, 'service_cost', v.service_cost, 'interest_cost', v.interest_cost, 'benefits_paid', v.benefits_paid,
            'plan_benefits_paid', v.plan_benefits_paid,
            'remeasurement', v.remeasurement, 'closing', v.closing, 'source', v.source, 'note', v.note, 'reversed', v.reversed)
          ORDER BY v.valuation_date DESC, v.created_at DESC) FROM accounting.benefit_valuations v WHERE v.plan_id = p.id), '[]'),
        'asset_movements', coalesce((SELECT jsonb_agg(jsonb_build_object('id', m.id, 'date', m.movement_date,
            'discount_rate', m.discount_rate, 'opening', m.opening_fv, 'contributions', m.contributions,
            'interest_income', m.interest_income, 'benefits_paid', m.benefits_paid, 'remeasurement', m.remeasurement,
            'closing', m.closing_fv, 'note', m.note, 'reversed', m.reversed)
          ORDER BY m.movement_date DESC, m.created_at DESC) FROM accounting.plan_asset_movements m WHERE m.plan_id = p.id), '[]')
      ) ORDER BY p.status, p.created_at) FROM accounting.benefit_plans p WHERE p.tenant_id = p_tenant), '[]'),
    'ledger_obligation', -coalesce(accounting.account_balance_at(p_tenant, '2900', current_date), 0),
    'ledger_plan_assets', coalesce(accounting.account_balance_at(p_tenant, '2910', current_date), 0),
    'hr_provision', -coalesce(accounting.account_balance_at(p_tenant, '2450', current_date), 0),
    'cash_accounts', coalesce((SELECT jsonb_agg(jsonb_build_object('id', a.id, 'name', a.code || ' ' || a.name) ORDER BY a.code)
      FROM accounting.accounts a WHERE a.tenant_id = p_tenant AND a.is_cash AND a.is_active), '[]'),
    'source_accounts', coalesce((SELECT jsonb_agg(jsonb_build_object('id', a.id, 'name', a.code || ' ' || a.name) ORDER BY a.code)
      FROM accounting.accounts a WHERE a.tenant_id = p_tenant AND a.type IN ('liability', 'equity') AND a.is_active
        AND a.code NOT IN ('2900', '2910')), '[]'),
    'default_source', coalesce(accounting.account_by_code(p_tenant, '2450'), accounting.account_by_code(p_tenant, '3100'))
  );
END;
$function$;

-- 3. IFRS 9 hedge rebalancing ----------------------------------------------------------------------

ALTER TABLE accounting.hedge_events DROP CONSTRAINT hedge_events_kind_check;
ALTER TABLE accounting.hedge_events ADD CONSTRAINT hedge_events_kind_check
  CHECK (kind IN ('remeasure', 'reclassify', 'discontinue', 'rebalance'));
ALTER TABLE accounting.hedge_events ADD COLUMN ratio_before NUMERIC(10, 4), ADD COLUMN ratio_after NUMERIC(10, 4);

-- IFRS 9.6.5.5 / B6.5.7-8: ineffectiveness up to the rebalancing date is recognised first (a remeasurement
-- at that date), then the hedge ratio changes and the relationship continues.
CREATE FUNCTION accounting.rebalance_hedge(p_tenant uuid, p_relationship uuid, p_date date, p_new_ratio numeric,
  p_instrument_fv numeric, p_hedged_change numeric, p_note text)
 RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  h accounting.hedge_relationships;
  s RECORD;
  v_remeasure JSONB;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  SELECT * INTO h FROM accounting.hedge_relationships WHERE id = p_relationship AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND OR h.status <> 'active' THEN RAISE EXCEPTION 'Active hedge relationship not found'; END IF;
  IF p_new_ratio IS NULL OR p_new_ratio <= 0 THEN RAISE EXCEPTION 'Enter a new hedge ratio above zero'; END IF;
  IF round(p_new_ratio, 4) = h.hedge_ratio THEN RAISE EXCEPTION 'The new hedge ratio is the same as the current one'; END IF;
  SELECT * INTO s FROM accounting.hedge_state(p_relationship);
  IF p_date IS NULL OR p_date > current_date OR p_date < h.designation_date OR p_date < s.last_date THEN
    RAISE EXCEPTION 'Choose a date on or after the designation date and the last measurement, and not in the future';
  END IF;
  IF p_instrument_fv IS NOT NULL AND p_hedged_change IS NOT NULL
     AND (round(p_instrument_fv, 2) <> s.instrument_fv OR round(p_hedged_change, 2) <> s.hedged_change) THEN
    v_remeasure := accounting.remeasure_hedge(p_tenant, p_relationship, p_date, p_instrument_fv, p_hedged_change,
      'Before rebalancing' || coalesce(' - ' || nullif(trim(p_note), ''), ''));
  ELSIF (p_instrument_fv IS NULL OR p_hedged_change IS NULL) AND s.last_date IS DISTINCT FROM p_date THEN
    RAISE EXCEPTION 'Enter the fair values at the rebalancing date so ineffectiveness is recognised before the ratio changes';
  END IF;
  UPDATE accounting.hedge_relationships SET hedge_ratio = round(p_new_ratio, 4) WHERE id = p_relationship;
  INSERT INTO accounting.hedge_events (tenant_id, relationship_id, kind, event_date, ratio_before, ratio_after, note, created_by)
    VALUES (p_tenant, p_relationship, 'rebalance', p_date, h.hedge_ratio, round(p_new_ratio, 4), nullif(trim(p_note), ''), auth.uid());
  RETURN jsonb_build_object('ratio_before', h.hedge_ratio, 'ratio_after', round(p_new_ratio, 4), 'remeasurement', v_remeasure);
END;
$function$;

-- Same signature as 093. Events now carry ratio_before / ratio_after.
CREATE OR REPLACE FUNCTION accounting.hedges_overview(p_tenant uuid)
 RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
BEGIN
  PERFORM accounting.require_member(p_tenant);
  RETURN jsonb_build_object(
    'relationships', coalesce((SELECT jsonb_agg(jsonb_build_object(
        'id', r.id, 'name', r.name, 'hedge_type', r.hedge_type, 'hedged_item', r.hedged_item, 'instrument', r.instrument,
        'treasury_hedge_id', r.treasury_hedge_id,
        'treasury_hedge', (SELECT th.side || ' ' || th.notional || ' ' || th.currency || ' @ ' || th.contract_rate || ', ' || th.value_date
          FROM treasury.hedges th WHERE th.id = r.treasury_hedge_id AND th.tenant_id = p_tenant),
        'hedge_ratio', r.hedge_ratio, 'risk_objective', r.risk_objective, 'designation_date', r.designation_date,
        'hedged_item_account', (SELECT a.code || ' ' || a.name FROM accounting.accounts a WHERE a.id = r.hedged_item_account_id),
        'status', r.status, 'discontinued_on', r.discontinued_on, 'discontinue_reason', r.discontinue_reason,
        'instrument_fv', s.instrument_fv, 'hedged_change', s.hedged_change, 'reserve', s.reserve,
        'ineffective', s.ineffective, 'last_date', s.last_date,
        'events', coalesce((SELECT jsonb_agg(jsonb_build_object('kind', e.kind, 'date', e.event_date,
            'instrument_fv', e.instrument_fv, 'hedged_change', e.hedged_change, 'instrument_delta', e.instrument_delta,
            'hedged_delta', e.hedged_delta, 'oci', e.oci_delta, 'ineffective', e.ineffective_delta,
            'offset_ratio', e.offset_ratio, 'ratio_before', e.ratio_before, 'ratio_after', e.ratio_after,
            'note', e.note) ORDER BY e.event_date, e.created_at)
          FROM accounting.hedge_events e WHERE e.relationship_id = r.id), '[]')
      ) ORDER BY r.status, r.created_at DESC)
      FROM accounting.hedge_relationships r CROSS JOIN LATERAL accounting.hedge_state(r.id) s
      WHERE r.tenant_id = p_tenant), '[]'),
    'treasury_hedges', coalesce((SELECT jsonb_agg(jsonb_build_object('id', th.id,
        'name', th.side || ' ' || th.notional || ' ' || th.currency || ' @ ' || th.contract_rate || ', ' || th.value_date
          || coalesce(' (' || th.counterparty || ')', '')) ORDER BY th.value_date)
      FROM treasury.hedges th WHERE th.tenant_id = p_tenant), '[]'),
    'balance_accounts', coalesce((SELECT jsonb_agg(jsonb_build_object('id', a.id, 'name', a.code || ' ' || a.name) ORDER BY a.code)
      FROM accounting.accounts a WHERE a.tenant_id = p_tenant AND a.type IN ('asset', 'liability') AND a.is_active
        AND a.code NOT IN ('1950', '2950')), '[]'),
    'pl_accounts', coalesce((SELECT jsonb_agg(jsonb_build_object('id', a.id, 'name', a.code || ' ' || a.name) ORDER BY a.code)
      FROM accounting.accounts a WHERE a.tenant_id = p_tenant AND a.type IN ('revenue', 'expense') AND a.is_active), '[]'),
    'totals', jsonb_build_object(
      'derivative_assets', coalesce(accounting.account_balance_at(p_tenant, '1950', current_date), 0),
      'derivative_liabilities', -coalesce(accounting.account_balance_at(p_tenant, '2950', current_date), 0),
      'reserve', -coalesce(accounting.account_balance_at(p_tenant, '3350', current_date), 0),
      'net_gain', -coalesce(accounting.account_balance_at(p_tenant, '7150', current_date), 0))
  );
END;
$function$;

-- 4. IAS 38 partial capitalisation -----------------------------------------------------------------

ALTER TABLE accounting.intangibles ADD COLUMN criteria_met_date DATE, ADD COLUMN expensed_cost NUMERIC(14, 2) NOT NULL DEFAULT 0
  CHECK (expensed_cost >= 0);

-- A development project whose six IAS 38.57 criteria were all met on p_criteria_met_date: costs incurred
-- before that date are expensed (Dr 6190, dated the day before), costs from it on are capitalised
-- (Dr 1800, dated when the asset is available for use, p_start). Amortisation runs from p_start.
CREATE FUNCTION accounting.create_development_split(p_tenant uuid, p_name text, p_criteria_met_date date,
  p_cost_before numeric, p_cost_after numeric, p_residual numeric, p_life_months integer, p_start date,
  p_credit_account uuid, p_criteria jsonb, p_note text)
 RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  v_id UUID;
  v_before NUMERIC := round(coalesce(p_cost_before, 0), 2);
  v_after NUMERIC := round(coalesce(p_cost_after, 0), 2);
  k TEXT;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF p_name IS NULL OR length(trim(p_name)) = 0 THEN
    RAISE EXCEPTION 'Give the development project a name';
  END IF;
  FOREACH k IN ARRAY ARRAY['technical_feasibility', 'intention', 'ability', 'future_benefits', 'resources', 'measurement'] LOOP
    IF coalesce((p_criteria->>k)::boolean, false) IS NOT TRUE THEN
      RAISE EXCEPTION 'All six IAS 38.57 criteria must be met from the date given; otherwise expense the whole project';
    END IF;
  END LOOP;
  IF p_criteria_met_date IS NULL OR p_criteria_met_date > current_date THEN
    RAISE EXCEPTION 'Choose the date all six criteria were first met (not in the future)';
  END IF;
  IF p_start IS NULL OR p_start < p_criteria_met_date THEN
    RAISE EXCEPTION 'The asset can only be available for use on or after the date the criteria were met';
  END IF;
  IF v_before < 0 THEN
    RAISE EXCEPTION 'Costs before the criteria date cannot be negative';
  END IF;
  IF v_after <= 0 THEN
    RAISE EXCEPTION 'Enter the costs incurred after the criteria were met (more than zero)';
  END IF;
  IF coalesce(p_residual, 0) < 0 OR coalesce(p_residual, 0) >= v_after THEN
    RAISE EXCEPTION 'The residual value must be at least zero and less than the capitalised cost';
  END IF;
  IF p_life_months IS NOT NULL AND (p_life_months < 1 OR p_life_months > 1200) THEN
    RAISE EXCEPTION 'The useful life must be between 1 and 1200 months, or indefinite';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM accounting.accounts WHERE id = p_credit_account AND tenant_id = p_tenant AND is_active
      AND code NOT IN ('1800', '1890')) THEN
    RAISE EXCEPTION 'Choose the account it was paid from';
  END IF;
  PERFORM accounting.intangible_accounts(p_tenant);

  INSERT INTO accounting.intangibles (tenant_id, name, kind, cost, residual, life_months, start_date, credit_account_id,
      criteria, status, note, created_by, criteria_met_date, expensed_cost)
    VALUES (p_tenant, trim(p_name), 'development', v_after, round(coalesce(p_residual, 0), 2), p_life_months, p_start,
      p_credit_account, p_criteria, 'active', nullif(trim(p_note), ''), auth.uid(), p_criteria_met_date, v_before)
    RETURNING id INTO v_id;

  IF v_before > 0 THEN
    PERFORM accounting.insert_entry(p_tenant, p_criteria_met_date - 1,
      'Development costs before IAS 38.57 criteria met (expensed): ' || trim(p_name), 'intangible', v_id, NULL,
      jsonb_build_array(
        jsonb_build_object('account_id', accounting.account_by_code(p_tenant, '6190'), 'debit', v_before),
        jsonb_build_object('account_id', p_credit_account, 'credit', v_before)));
  END IF;
  PERFORM accounting.insert_entry(p_tenant, p_start, 'Development costs capitalised from ' || to_char(p_criteria_met_date, 'YYYY-MM-DD')
    || ': ' || trim(p_name), 'intangible', v_id, NULL,
    jsonb_build_array(
      jsonb_build_object('account_id', accounting.account_by_code(p_tenant, '1800'), 'debit', v_after),
      jsonb_build_object('account_id', p_credit_account, 'credit', v_after)));
  RETURN v_id;
END;
$function$;

-- Same signature as 090. A split project has two 'intangible' entries, so both are reversed.
CREATE OR REPLACE FUNCTION accounting.delete_intangible(p_tenant uuid, p_id uuid)
 RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF NOT EXISTS (SELECT 1 FROM accounting.intangibles WHERE id = p_id AND tenant_id = p_tenant) THEN
    RAISE EXCEPTION 'Intangible asset not found';
  END IF;
  IF EXISTS (SELECT 1 FROM accounting.intangible_amortisation WHERE intangible_id = p_id AND entry_id IS NOT NULL)
     OR EXISTS (SELECT 1 FROM accounting.intangible_impairments WHERE intangible_id = p_id)
     OR EXISTS (SELECT 1 FROM accounting.intangibles WHERE id = p_id AND status = 'disposed') THEN
    RAISE EXCEPTION 'This intangible already has amortisation, impairment or a disposal posted, so it can''t be deleted';
  END IF;
  -- sync_entry reverses one live entry per call
  WHILE EXISTS (SELECT 1 FROM accounting.journal_entries e WHERE e.tenant_id = p_tenant AND e.source_type = 'intangible'
      AND e.source_id = p_id AND e.reversal_of IS NULL
      AND NOT EXISTS (SELECT 1 FROM accounting.journal_entries r WHERE r.reversal_of = e.id)) LOOP
    PERFORM accounting.sync_entry(p_tenant, 'intangible', p_id, current_date, NULL, NULL);
  END LOOP;
  DELETE FROM accounting.intangibles WHERE id = p_id AND tenant_id = p_tenant;
END;
$function$;

-- Same signature as 090. Adds criteria_met_date and expensed_cost.
CREATE OR REPLACE FUNCTION accounting.intangibles_overview(p_tenant uuid)
 RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
BEGIN
  PERFORM accounting.require_member(p_tenant);
  RETURN jsonb_build_object(
    'intangibles', coalesce((SELECT jsonb_agg(x ORDER BY x->>'status', x->>'start_date' DESC) FROM (
      SELECT jsonb_build_object(
        'id', i.id, 'name', i.name, 'kind', i.kind, 'cost', i.cost, 'residual', i.residual, 'life_months', i.life_months,
        'start_date', i.start_date, 'method', i.method, 'status', i.status, 'criteria', i.criteria, 'note', i.note,
        'criteria_met_date', i.criteria_met_date, 'expensed_cost', i.expensed_cost,
        'last_tested', i.last_tested, 'disposed_on', i.disposed_on, 'proceeds', i.proceeds,
        'end_date', CASE WHEN i.life_months IS NOT NULL THEN ((i.start_date + make_interval(months => i.life_months))::date - 1) END,
        'amortised', coalesce((SELECT sum(m.amount) FROM accounting.intangible_amortisation m WHERE m.intangible_id = i.id AND m.entry_id IS NOT NULL), 0),
        'impaired', coalesce((SELECT sum(g.loss) FROM accounting.intangible_impairments g WHERE g.intangible_id = i.id), 0),
        'carrying', CASE WHEN i.status = 'active' THEN i.cost - accounting.intangible_written_down(i.id) ELSE 0 END,
        'months_posted', (SELECT count(*) FROM accounting.intangible_amortisation m WHERE m.intangible_id = i.id),
        'months_due', CASE WHEN i.status = 'active' AND i.life_months IS NOT NULL THEN greatest(0, least(i.life_months,
            (SELECT count(*) FROM generate_series(1, i.life_months) s
              WHERE ((i.start_date + make_interval(months => s))::date - 1) <= current_date))
          - (SELECT count(*) FROM accounting.intangible_amortisation m WHERE m.intangible_id = i.id)) ELSE 0 END,
        'test_due', i.status = 'active' AND i.life_months IS NULL
          AND (i.last_tested IS NULL OR i.last_tested <= (current_date - interval '1 year')::date),
        'tests', coalesce((SELECT jsonb_agg(jsonb_build_object('date', g.test_date, 'carrying', g.carrying,
            'recoverable', g.recoverable, 'loss', g.loss) ORDER BY g.test_date) FROM accounting.intangible_impairments g
            WHERE g.intangible_id = i.id), '[]')
      ) x FROM accounting.intangibles i WHERE i.tenant_id = p_tenant) q), '[]'),
    'cash_accounts', coalesce((SELECT jsonb_agg(jsonb_build_object('id', a.id, 'name', a.code || ' ' || a.name) ORDER BY a.code)
      FROM accounting.accounts a WHERE a.tenant_id = p_tenant AND a.is_cash AND a.is_active), '[]'),
    'credit_accounts', coalesce((SELECT jsonb_agg(jsonb_build_object('id', a.id, 'name', a.code || ' ' || a.name) ORDER BY NOT a.is_cash, a.code)
      FROM accounting.accounts a WHERE a.tenant_id = p_tenant AND a.is_active AND a.code NOT IN ('1800', '1890')
        AND (a.is_cash OR a.type IN ('liability', 'equity'))), '[]')
  );
END;
$function$;

-- 5. IFRS 7 treasury bonds and borrowings ---------------------------------------------------------

-- Same signature and keys as 095, plus treasury bond holdings (financial assets at amortised cost) and
-- treasury facilities (borrowings, financial liabilities at amortised cost) with maturity buckets.
-- Bond carrying amount = cost (face x price / 100) with the premium or discount amortised straight-line
-- to face over purchase date to maturity (an approximation of the effective interest method).
-- Facilities: carrying = drawn; no maturity date (overdraft, revolver) counts as repayable within a year;
-- 'lease' facilities are left out (they are in the IFRS 16 lease liabilities line). Contractual cash flows
-- add simple interest (drawn x rate x years to maturity, at least to one year for no-maturity lines).
CREATE OR REPLACE FUNCTION accounting.ifrs7_disclosures(p_tenant uuid, p_as_of date)
 RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  home TEXT;
  v_cash NUMERIC;
  v_ar NUMERIC; v_allow NUMERIC; v_group_ar NUMERIC; v_deriv_a NUMERIC;
  v_ap NUMERIC; v_group_ap NUMERIC; v_payroll NUMERIC; v_wages NUMERIC; v_divs NUMERIC; v_lease NUMERIC; v_deriv_l NUMERIC;
  v_bonds NUMERIC; v_borrow NUMERIC;
  v_bond_rows JSONB; v_fac_rows JSONB;
  v_year_start DATE := date_trunc('year', p_as_of)::date;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  home := accounting.base_currency(p_tenant);

  SELECT coalesce(sum(accounting.account_balance_at(p_tenant, a.code, p_as_of)), 0) INTO v_cash
    FROM accounting.accounts a WHERE a.tenant_id = p_tenant AND a.is_cash;
  v_ar       := accounting.account_balance_at(p_tenant, '1200', p_as_of);
  v_allow    := -accounting.account_balance_at(p_tenant, '1290', p_as_of);
  v_group_ar := accounting.account_balance_at(p_tenant, '1300', p_as_of);
  v_deriv_a  := accounting.account_balance_at(p_tenant, '1950', p_as_of);
  v_ap       := -accounting.account_balance_at(p_tenant, '2000', p_as_of);
  v_group_ap := -accounting.account_balance_at(p_tenant, '2300', p_as_of);
  v_payroll  := -accounting.account_balance_at(p_tenant, '2400', p_as_of);
  v_wages    := -accounting.account_balance_at(p_tenant, '2500', p_as_of);
  v_divs     := -accounting.account_balance_at(p_tenant, '2800', p_as_of);
  v_lease    := -accounting.account_balance_at(p_tenant, '2600', p_as_of);
  v_deriv_l  := -accounting.account_balance_at(p_tenant, '2950', p_as_of);

  SELECT coalesce(jsonb_agg(jsonb_build_object('id', b.id, 'name', b.name, 'identifier', b.identifier, 'issuer_type', b.issuer_type,
      'rating', b.rating, 'face', b.face, 'coupon', b.coupon, 'maturity', b.maturity, 'cost', b.cost, 'carrying', b.carrying)
      ORDER BY b.maturity), '[]'), coalesce(sum(b.carrying), 0)
    INTO v_bond_rows, v_bonds
    FROM (SELECT h.*, round(h.face * h.purchase_price / 100, 2) AS cost,
            round(h.face * h.purchase_price / 100 + (h.face - h.face * h.purchase_price / 100)
              * least(greatest((p_as_of - h.purchase_date)::numeric / (h.maturity - h.purchase_date), 0), 1), 2) AS carrying
          FROM treasury.bond_holdings h
          WHERE h.tenant_id = p_tenant AND h.purchase_date <= p_as_of AND h.maturity > p_as_of) b;

  SELECT coalesce(jsonb_agg(jsonb_build_object('id', f.id, 'lender', f.lender, 'kind', f.kind, 'rate_type', f.rate_type,
      'rate', f.rate, 'maturity', f.maturity, 'limit', f.limit_amount, 'carrying', f.drawn, 'bucket', f.bucket,
      'interest_to_maturity', f.interest) ORDER BY f.maturity NULLS FIRST, f.lender), '[]'), coalesce(sum(f.drawn), 0)
    INTO v_fac_rows, v_borrow
    FROM (SELECT x.*,
            CASE WHEN x.maturity IS NULL OR x.maturity <= (p_as_of + interval '1 year')::date THEN 'within_1_year'
                 WHEN x.maturity <= (p_as_of + interval '5 years')::date THEN 'years_1_5' ELSE 'over_5_years' END AS bucket,
            round(x.drawn * x.rate / 100 * CASE WHEN x.maturity IS NULL THEN 1
              ELSE greatest((x.maturity - p_as_of)::numeric / 365, 0) END, 2) AS interest
          FROM treasury.facilities x
          WHERE x.tenant_id = p_tenant AND x.kind <> 'lease' AND x.drawn > 0
            AND (x.maturity IS NULL OR x.maturity > p_as_of)) f;

  RETURN jsonb_build_object(
    'as_of', p_as_of,
    'currency', home,
    'categories', jsonb_build_object(
      'assets', jsonb_build_array(
        jsonb_build_object('category', 'Amortised cost', 'line', 'Cash and cash equivalents', 'amount', v_cash),
        jsonb_build_object('category', 'Amortised cost', 'line', 'Trade receivables (net of loss allowance)', 'amount', v_ar - v_allow),
        jsonb_build_object('category', 'Amortised cost', 'line', 'Due from group companies', 'amount', v_group_ar),
        jsonb_build_object('category', 'Amortised cost', 'line', 'Bond investments (treasury register)', 'amount', v_bonds),
        jsonb_build_object('category', 'Fair value (derivatives)', 'line', 'Derivative assets', 'amount', v_deriv_a)),
      'liabilities', jsonb_build_array(
        jsonb_build_object('category', 'Amortised cost', 'line', 'Trade payables', 'amount', v_ap),
        jsonb_build_object('category', 'Amortised cost', 'line', 'Due to group companies', 'amount', v_group_ap),
        jsonb_build_object('category', 'Amortised cost', 'line', 'Payroll and wages payable', 'amount', v_payroll + v_wages),
        jsonb_build_object('category', 'Amortised cost', 'line', 'Dividends payable', 'amount', v_divs),
        jsonb_build_object('category', 'Amortised cost', 'line', 'Borrowings (treasury register)', 'amount', v_borrow),
        jsonb_build_object('category', 'Lease liabilities (IFRS 16)', 'line', 'Lease liabilities', 'amount', v_lease),
        jsonb_build_object('category', 'Fair value (derivatives)', 'line', 'Derivative liabilities', 'amount', v_deriv_l))),
    'credit_risk', jsonb_build_object(
      'gross_receivables', v_ar,
      'allowance', v_allow,
      'max_exposure', v_cash + v_ar - v_allow + v_group_ar + v_deriv_a + v_bonds,
      'matrix', coalesce((SELECT jsonb_agg(jsonb_build_object('label', e.label, 'rate', e.rate, 'exposure', e.exposure,
          'allowance', e.allowance) ORDER BY e.min_days) FROM accounting.ecl_preview(p_tenant, p_as_of) e), '[]'),
      'movement', jsonb_build_object(
        'opening', -accounting.account_balance_at(p_tenant, '1290', v_year_start - 1),
        'charged', coalesce((SELECT sum(r.required_allowance - r.previous_allowance) FROM accounting.ecl_runs r
          WHERE r.tenant_id = p_tenant AND r.as_of BETWEEN v_year_start AND p_as_of), 0),
        'closing', v_allow)),
    'liquidity_risk', jsonb_build_object(
      'payables', (SELECT jsonb_build_object(
          'overdue', coalesce(sum(o.base_open) FILTER (WHERE o.due_date < p_as_of), 0),
          'within_30', coalesce(sum(o.base_open) FILTER (WHERE o.due_date >= p_as_of AND o.due_date <= p_as_of + 30), 0),
          'days_31_90', coalesce(sum(o.base_open) FILTER (WHERE o.due_date > p_as_of + 30 AND o.due_date <= p_as_of + 90), 0),
          'days_91_365', coalesce(sum(o.base_open) FILTER (WHERE o.due_date > p_as_of + 90 AND o.due_date <= p_as_of + 365), 0),
          'over_1_year', coalesce(sum(o.base_open) FILTER (WHERE o.due_date > p_as_of + 365), 0),
          'total', coalesce(sum(o.base_open), 0))
        FROM accounting.open_items_at(p_tenant, 'payable', p_as_of) o WHERE o.base_open > 0),
      'leases', (SELECT jsonb_build_object(
          'within_1_year', coalesce(sum(lp.payment) FILTER (WHERE lp.payment_date <= (p_as_of + interval '1 year')::date), 0),
          'years_1_5', coalesce(sum(lp.payment) FILTER (WHERE lp.payment_date > (p_as_of + interval '1 year')::date
            AND lp.payment_date <= (p_as_of + interval '5 years')::date), 0),
          'over_5_years', coalesce(sum(lp.payment) FILTER (WHERE lp.payment_date > (p_as_of + interval '5 years')::date), 0),
          'undiscounted', coalesce(sum(lp.payment), 0),
          'carrying', v_lease)
        FROM accounting.lease_periods lp JOIN accounting.leases l ON l.id = lp.lease_id
        WHERE lp.tenant_id = p_tenant AND l.status = 'active' AND lp.payment_date > p_as_of),
      'borrowings', (SELECT jsonb_build_object(
          'within_1_year', coalesce(sum((r->>'carrying')::numeric + (r->>'interest_to_maturity')::numeric) FILTER (WHERE r->>'bucket' = 'within_1_year'), 0),
          'years_1_5', coalesce(sum((r->>'carrying')::numeric + (r->>'interest_to_maturity')::numeric) FILTER (WHERE r->>'bucket' = 'years_1_5'), 0),
          'over_5_years', coalesce(sum((r->>'carrying')::numeric + (r->>'interest_to_maturity')::numeric) FILTER (WHERE r->>'bucket' = 'over_5_years'), 0),
          'principal_within_1_year', coalesce(sum((r->>'carrying')::numeric) FILTER (WHERE r->>'bucket' = 'within_1_year'), 0),
          'principal_years_1_5', coalesce(sum((r->>'carrying')::numeric) FILTER (WHERE r->>'bucket' = 'years_1_5'), 0),
          'principal_over_5_years', coalesce(sum((r->>'carrying')::numeric) FILTER (WHERE r->>'bucket' = 'over_5_years'), 0),
          'undiscounted', coalesce(sum((r->>'carrying')::numeric + (r->>'interest_to_maturity')::numeric), 0),
          'carrying', v_borrow)
        FROM jsonb_array_elements(v_fac_rows) r)),
    'treasury', jsonb_build_object(
      'source', 'treasury register (not the ledger)',
      'bonds', v_bond_rows, 'bonds_carrying', v_bonds,
      'bond_maturities', (SELECT jsonb_build_object(
          'within_1_year', coalesce(sum((r->>'carrying')::numeric) FILTER (WHERE (r->>'maturity')::date <= (p_as_of + interval '1 year')::date), 0),
          'years_1_5', coalesce(sum((r->>'carrying')::numeric) FILTER (WHERE (r->>'maturity')::date > (p_as_of + interval '1 year')::date
            AND (r->>'maturity')::date <= (p_as_of + interval '5 years')::date), 0),
          'over_5_years', coalesce(sum((r->>'carrying')::numeric) FILTER (WHERE (r->>'maturity')::date > (p_as_of + interval '5 years')::date), 0))
        FROM jsonb_array_elements(v_bond_rows) r),
      'facilities', v_fac_rows, 'borrowings_carrying', v_borrow,
      'floating_borrowings', coalesce((SELECT sum((r->>'carrying')::numeric) FROM jsonb_array_elements(v_fac_rows) r
        WHERE r->>'rate_type' = 'floating'), 0),
      'rate_sensitivity_100bp', round(coalesce((SELECT sum((r->>'carrying')::numeric) FROM jsonb_array_elements(v_fac_rows) r
        WHERE r->>'rate_type' = 'floating'), 0) * 0.01, 2)),
    'currency_risk', coalesce((SELECT jsonb_agg(jsonb_build_object('currency', x.currency,
        'receivable', x.rec, 'payable', x.pay, 'receivable_base', x.rec_base, 'payable_base', x.pay_base,
        'net_base', x.rec_base - x.pay_base, 'sensitivity_10pct', round((x.rec_base - x.pay_base) * 0.10, 2)) ORDER BY x.currency)
      FROM (SELECT o.currency,
              coalesce(sum(o.foreign_open) FILTER (WHERE o.kind = 'receivable'), 0) rec,
              coalesce(sum(o.foreign_open) FILTER (WHERE o.kind = 'payable'), 0) pay,
              coalesce(sum(o.base_open) FILTER (WHERE o.kind = 'receivable'), 0) rec_base,
              coalesce(sum(o.base_open) FILTER (WHERE o.kind = 'payable'), 0) pay_base
            FROM (SELECT 'receivable' kind, r.* FROM accounting.open_items_at(p_tenant, 'receivable', p_as_of) r
                  UNION ALL SELECT 'payable', q.* FROM accounting.open_items_at(p_tenant, 'payable', p_as_of) q) o
            WHERE o.base_open > 0 AND o.currency IS DISTINCT FROM home
            GROUP BY o.currency) x), '[]'),
    'hedging', jsonb_build_object(
      'cash_flow', (SELECT count(*) FROM accounting.hedge_relationships h WHERE h.tenant_id = p_tenant AND h.status = 'active'
        AND h.hedge_type = 'cash_flow' AND h.designation_date <= p_as_of),
      'fair_value', (SELECT count(*) FROM accounting.hedge_relationships h WHERE h.tenant_id = p_tenant AND h.status = 'active'
        AND h.hedge_type = 'fair_value' AND h.designation_date <= p_as_of),
      'reserve', -accounting.account_balance_at(p_tenant, '3350', p_as_of),
      'derivative_assets', v_deriv_a,
      'derivative_liabilities', v_deriv_l),
    'texts', coalesce((SELECT jsonb_object_agg(t.note_key, t.body) FROM accounting.disclosure_texts t WHERE t.tenant_id = p_tenant), '{}'));
END;
$function$;

-- Access ------------------------------------------------------------------------------------------

REVOKE EXECUTE ON FUNCTION accounting.tax_loss_dta_balance(uuid, date), accounting.tax_losses_unused(uuid, date),
  accounting.plan_assets_fv(uuid) FROM PUBLIC, anon, authenticated;
REVOKE EXECUTE ON FUNCTION accounting.set_tax_loss_carry_years(uuid, integer),
  accounting.save_tax_loss(uuid, uuid, integer, numeric, date, text),
  accounting.remove_tax_loss(uuid, uuid),
  accounting.run_tax_loss_dta(uuid, date, boolean),
  accounting.record_plan_assets(uuid, uuid, date, numeric, uuid, numeric, numeric, numeric, text),
  accounting.reverse_plan_assets(uuid, uuid, date),
  accounting.set_asset_ceiling(uuid, uuid, numeric),
  accounting.rebalance_hedge(uuid, uuid, date, numeric, numeric, numeric, text),
  accounting.create_development_split(uuid, text, date, numeric, numeric, numeric, integer, date, uuid, jsonb, text)
  FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION accounting.set_tax_loss_carry_years(uuid, integer),
  accounting.save_tax_loss(uuid, uuid, integer, numeric, date, text),
  accounting.remove_tax_loss(uuid, uuid),
  accounting.run_tax_loss_dta(uuid, date, boolean),
  accounting.record_plan_assets(uuid, uuid, date, numeric, uuid, numeric, numeric, numeric, text),
  accounting.reverse_plan_assets(uuid, uuid, date),
  accounting.set_asset_ceiling(uuid, uuid, numeric),
  accounting.rebalance_hedge(uuid, uuid, date, numeric, numeric, numeric, text),
  accounting.create_development_split(uuid, text, date, numeric, numeric, numeric, integer, date, uuid, jsonb, text)
  TO authenticated;
-- CREATE OR REPLACE keeps existing grants; restated for clarity.
REVOKE EXECUTE ON FUNCTION accounting.ensure_benefit_accounts(uuid) FROM PUBLIC, anon, authenticated;
REVOKE EXECUTE ON FUNCTION accounting.run_current_tax(uuid, date, date, numeric, numeric, text),
  accounting.run_deferred_tax(uuid, date, boolean), accounting.income_tax_overview(uuid),
  accounting.record_benefit_valuation(uuid, uuid, date, numeric, numeric, numeric, uuid, numeric, text, text),
  accounting.employee_benefits_overview(uuid), accounting.hedges_overview(uuid),
  accounting.delete_intangible(uuid, uuid), accounting.intangibles_overview(uuid),
  accounting.ifrs7_disclosures(uuid, date) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION accounting.run_current_tax(uuid, date, date, numeric, numeric, text),
  accounting.run_deferred_tax(uuid, date, boolean), accounting.income_tax_overview(uuid),
  accounting.record_benefit_valuation(uuid, uuid, date, numeric, numeric, numeric, uuid, numeric, text, text),
  accounting.employee_benefits_overview(uuid), accounting.hedges_overview(uuid),
  accounting.delete_intangible(uuid, uuid), accounting.intangibles_overview(uuid),
  accounting.ifrs7_disclosures(uuid, date) TO authenticated;

NOTIFY pgrst, 'reload schema';
