-- Run after supabase-migration-086.
-- IAS 12 income taxes.
--   Current tax for a period: profit before tax from the ledger (revenue less expenses, excluding
--   8000 Income Tax Expense and closing entries), plus non-deductible expenses, less exempt income,
--   times the company's corporate rate. Posts Dr 8000 / Cr 2160 (2150 is taken by Goods Received Not Billed). Re-running a period reverses the
--   earlier entry and reposts (accounting.sync_entry). Paying tax: Dr 2160 / Cr bank.
--   Deferred tax: a register of temporary differences (carrying amount vs tax base). For an asset,
--   carrying above tax base is a taxable difference (deferred tax liability, 2750) and below it a
--   deductible one (deferred tax asset, 1700); for a liability the other way round. A run at a date
--   moves 1700 and 2750 to the required balances through 8000. A deferred tax asset is recognised
--   only when the user confirms future taxable profit is probable.
-- Owners and admins write; members read. Everything posts through insert_entry / sync_entry.

INSERT INTO accounting.accounts (tenant_id, code, name, type, is_system, is_cash)
SELECT t.id, a.code, a.name, a.type, true, false FROM public.tenants t
CROSS JOIN (VALUES ('2160', 'Income Tax Payable', 'liability'), ('1700', 'Deferred Tax Asset', 'asset'),
  ('2750', 'Deferred Tax Liability', 'liability'), ('8000', 'Income Tax Expense', 'expense')) a(code, name, type)
ON CONFLICT (tenant_id, code) DO NOTHING;

CREATE OR REPLACE FUNCTION accounting.tax_accounts(p_tenant uuid)
 RETURNS void LANGUAGE sql SECURITY DEFINER SET search_path TO ''
AS $function$
  INSERT INTO accounting.accounts (tenant_id, code, name, type, is_system, is_cash)
  SELECT p_tenant, a.code, a.name, a.type, true, false FROM (VALUES
    ('2160', 'Income Tax Payable', 'liability'), ('1700', 'Deferred Tax Asset', 'asset'),
    ('2750', 'Deferred Tax Liability', 'liability'), ('8000', 'Income Tax Expense', 'expense')
  ) a(code, name, type)
  ON CONFLICT (tenant_id, code) DO NOTHING;
$function$;

CREATE TABLE accounting.tax_settings (
  tenant_id UUID PRIMARY KEY REFERENCES public.tenants(id) ON DELETE CASCADE,
  corporate_rate NUMERIC(6, 3) NOT NULL CHECK (corporate_rate >= 0 AND corporate_rate <= 100),
  updated_by UUID,
  updated_at TIMESTAMP DEFAULT now()
);

CREATE TABLE accounting.tax_periods (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  period_start DATE NOT NULL,
  period_end DATE NOT NULL CHECK (period_end >= period_start),
  profit_before_tax NUMERIC(14, 2) NOT NULL,
  non_deductible NUMERIC(14, 2) NOT NULL DEFAULT 0 CHECK (non_deductible >= 0),
  exempt_income NUMERIC(14, 2) NOT NULL DEFAULT 0 CHECK (exempt_income >= 0),
  taxable_profit NUMERIC(14, 2) NOT NULL,
  rate NUMERIC(6, 3) NOT NULL,
  current_tax NUMERIC(14, 2) NOT NULL CHECK (current_tax >= 0),
  note TEXT CHECK (length(note) <= 500),
  runs INTEGER NOT NULL DEFAULT 1,
  created_by UUID,
  created_at TIMESTAMP DEFAULT now(),
  updated_at TIMESTAMP DEFAULT now(),
  UNIQUE (tenant_id, period_start, period_end)
);
CREATE INDEX idx_tax_periods_tenant ON accounting.tax_periods (tenant_id);

CREATE TABLE accounting.tax_payments (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  amount NUMERIC(14, 2) NOT NULL CHECK (amount > 0),
  paid_on DATE NOT NULL,
  cash_account_id UUID NOT NULL REFERENCES accounting.accounts(id),
  note TEXT CHECK (length(note) <= 500),
  entry_id UUID REFERENCES accounting.journal_entries(id),
  created_by UUID,
  created_at TIMESTAMP DEFAULT now()
);
CREATE INDEX idx_tax_payments_tenant ON accounting.tax_payments (tenant_id);

CREATE TABLE accounting.temporary_differences (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  name TEXT NOT NULL CHECK (length(trim(name)) BETWEEN 1 AND 120),
  item_kind TEXT NOT NULL DEFAULT 'asset' CHECK (item_kind IN ('asset', 'liability')),
  carrying_amount NUMERIC(14, 2) NOT NULL,
  tax_base NUMERIC(14, 2) NOT NULL,
  as_at DATE NOT NULL,
  asset_id UUID REFERENCES accounting.fixed_assets(id) ON DELETE SET NULL,
  status TEXT NOT NULL DEFAULT 'active' CHECK (status IN ('active', 'removed')),
  created_by UUID,
  created_at TIMESTAMP DEFAULT now()
);
CREATE INDEX idx_temporary_differences_tenant ON accounting.temporary_differences (tenant_id);

CREATE TABLE accounting.deferred_tax_runs (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  run_date DATE NOT NULL,
  rate NUMERIC(6, 3) NOT NULL,
  taxable_total NUMERIC(14, 2) NOT NULL,
  deductible_total NUMERIC(14, 2) NOT NULL,
  dtl_required NUMERIC(14, 2) NOT NULL,
  dta_required NUMERIC(14, 2) NOT NULL,
  dta_unrecognised NUMERIC(14, 2) NOT NULL DEFAULT 0,
  dta_probable BOOLEAN NOT NULL,
  dta_before NUMERIC(14, 2) NOT NULL,
  dtl_before NUMERIC(14, 2) NOT NULL,
  expense NUMERIC(14, 2) NOT NULL,             -- charge (+) or credit (-) to 8000
  entry_id UUID REFERENCES accounting.journal_entries(id),
  created_by UUID,
  created_at TIMESTAMP DEFAULT now()
);
CREATE INDEX idx_deferred_tax_runs_tenant ON accounting.deferred_tax_runs (tenant_id);

ALTER TABLE accounting.tax_settings ENABLE ROW LEVEL SECURITY;
ALTER TABLE accounting.tax_periods ENABLE ROW LEVEL SECURITY;
ALTER TABLE accounting.tax_payments ENABLE ROW LEVEL SECURITY;
ALTER TABLE accounting.temporary_differences ENABLE ROW LEVEL SECURITY;
ALTER TABLE accounting.deferred_tax_runs ENABLE ROW LEVEL SECURITY;
CREATE POLICY tenant_rows ON accounting.tax_settings FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = (select auth.uid())));
CREATE POLICY tenant_rows ON accounting.tax_periods FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = (select auth.uid())));
CREATE POLICY tenant_rows ON accounting.tax_payments FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = (select auth.uid())));
CREATE POLICY tenant_rows ON accounting.temporary_differences FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = (select auth.uid())));
CREATE POLICY tenant_rows ON accounting.deferred_tax_runs FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = (select auth.uid())));
GRANT SELECT ON accounting.tax_settings, accounting.tax_periods, accounting.tax_payments,
  accounting.temporary_differences, accounting.deferred_tax_runs TO authenticated;
CREATE TRIGGER audit_row AFTER INSERT OR UPDATE OR DELETE ON accounting.tax_settings
  FOR EACH ROW EXECUTE FUNCTION accounting.audit_row();
CREATE TRIGGER audit_row AFTER INSERT OR UPDATE OR DELETE ON accounting.temporary_differences
  FOR EACH ROW EXECUTE FUNCTION accounting.audit_row();

-- Internal: the rate as a fraction, or a friendly refusal when none is set.
CREATE FUNCTION accounting.tax_rate(p_tenant uuid)
 RETURNS numeric LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  v NUMERIC;
BEGIN
  SELECT corporate_rate INTO v FROM accounting.tax_settings WHERE tenant_id = p_tenant;
  IF v IS NULL THEN
    RAISE EXCEPTION 'Set your corporate tax rate first';
  END IF;
  RETURN v;
END;
$function$;

-- Internal: profit before tax for a period (revenue less expenses), excluding tax expense and closing entries.
CREATE FUNCTION accounting.profit_before_tax(p_tenant uuid, p_start date, p_end date)
 RETURNS numeric LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
  SELECT coalesce(sum(l.credit - l.debit), 0)
  FROM accounting.journal_lines l
  JOIN accounting.journal_entries e ON e.id = l.entry_id
  JOIN accounting.accounts a ON a.id = l.account_id
  WHERE l.tenant_id = p_tenant AND a.type IN ('revenue', 'expense') AND a.code <> '8000'
    AND e.source_type <> 'closing' AND e.entry_date BETWEEN p_start AND p_end;
$function$;

-- Internal: the signed temporary difference (positive = taxable, negative = deductible).
CREATE FUNCTION accounting.temporary_difference(p_kind text, p_carrying numeric, p_base numeric)
 RETURNS numeric LANGUAGE sql IMMUTABLE SECURITY DEFINER SET search_path TO ''
AS $function$
  SELECT CASE WHEN p_kind = 'liability' THEN p_base - p_carrying ELSE p_carrying - p_base END;
$function$;

CREATE FUNCTION accounting.set_tax_rate(p_tenant uuid, p_rate numeric)
 RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF p_rate IS NULL OR p_rate < 0 OR p_rate > 100 THEN
    RAISE EXCEPTION 'Enter a tax rate between 0 and 100 percent';
  END IF;
  PERFORM accounting.tax_accounts(p_tenant);
  INSERT INTO accounting.tax_settings (tenant_id, corporate_rate, updated_by, updated_at)
    VALUES (p_tenant, round(p_rate, 3), auth.uid(), now())
    ON CONFLICT (tenant_id) DO UPDATE SET corporate_rate = excluded.corporate_rate, updated_by = excluded.updated_by, updated_at = now();
END;
$function$;

CREATE FUNCTION accounting.run_current_tax(p_tenant uuid, p_start date, p_end date, p_non_deductible numeric,
  p_exempt_income numeric, p_note text)
 RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  v_rate NUMERIC;
  v_pbt NUMERIC;
  v_nd NUMERIC := round(coalesce(p_non_deductible, 0), 2);
  v_ex NUMERIC := round(coalesce(p_exempt_income, 0), 2);
  v_taxable NUMERIC;
  v_tax NUMERIC;
  v_id UUID;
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
  PERFORM accounting.tax_accounts(p_tenant);
  v_pbt := accounting.profit_before_tax(p_tenant, p_start, p_end);
  v_taxable := v_pbt + v_nd - v_ex;
  v_tax := round(greatest(v_taxable, 0) * v_rate / 100, 2);

  INSERT INTO accounting.tax_periods (tenant_id, period_start, period_end, profit_before_tax, non_deductible, exempt_income,
      taxable_profit, rate, current_tax, note, created_by)
    VALUES (p_tenant, p_start, p_end, v_pbt, v_nd, v_ex, v_taxable, v_rate, v_tax, nullif(trim(p_note), ''), auth.uid())
    ON CONFLICT (tenant_id, period_start, period_end) DO UPDATE SET profit_before_tax = excluded.profit_before_tax,
      non_deductible = excluded.non_deductible, exempt_income = excluded.exempt_income, taxable_profit = excluded.taxable_profit,
      rate = excluded.rate, current_tax = excluded.current_tax, note = excluded.note,
      runs = accounting.tax_periods.runs + 1, updated_at = now()
    RETURNING id INTO v_id;

  -- Reverses any earlier entry for this period and reposts the new amount (nothing posted for zero tax).
  PERFORM accounting.sync_entry(p_tenant, 'income_tax', v_id, p_end,
    'Current income tax ' || to_char(p_start, 'YYYY-MM-DD') || ' to ' || to_char(p_end, 'YYYY-MM-DD'),
    CASE WHEN v_tax > 0 THEN accounting.transfer_lines(p_tenant, '8000', '2160', v_tax) END);
  RETURN v_id;
END;
$function$;

CREATE FUNCTION accounting.pay_income_tax(p_tenant uuid, p_amount numeric, p_date date, p_cash_account uuid, p_note text)
 RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  v_amt NUMERIC := round(p_amount, 2);
  v_owed NUMERIC;
  v_id UUID := gen_random_uuid();
  v_entry UUID;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  PERFORM accounting.tax_accounts(p_tenant);
  IF v_amt IS NULL OR v_amt <= 0 THEN
    RAISE EXCEPTION 'Enter an amount above zero';
  END IF;
  IF p_date IS NULL OR p_date > current_date THEN
    RAISE EXCEPTION 'Choose a date that is not in the future';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM accounting.accounts WHERE id = p_cash_account AND tenant_id = p_tenant AND is_cash AND is_active) THEN
    RAISE EXCEPTION 'Choose the bank account it was paid from';
  END IF;
  v_owed := -accounting.account_balance_at(p_tenant, '2160', p_date);
  IF v_amt > v_owed THEN
    RAISE EXCEPTION 'Only % of income tax is payable at that date', greatest(v_owed, 0);
  END IF;
  v_entry := accounting.insert_entry(p_tenant, p_date, 'Income tax paid' || coalesce(' - ' || nullif(trim(p_note), ''), ''),
    'income_tax', v_id, NULL, jsonb_build_array(
      jsonb_build_object('account_id', accounting.account_by_code(p_tenant, '2160'), 'debit', v_amt),
      jsonb_build_object('account_id', p_cash_account, 'credit', v_amt)));
  INSERT INTO accounting.tax_payments (id, tenant_id, amount, paid_on, cash_account_id, note, entry_id, created_by)
    VALUES (v_id, p_tenant, v_amt, p_date, p_cash_account, nullif(trim(p_note), ''), v_entry, auth.uid());
  RETURN v_id;
END;
$function$;

CREATE FUNCTION accounting.save_temporary_difference(p_tenant uuid, p_id uuid, p_name text, p_kind text,
  p_carrying numeric, p_tax_base numeric, p_as_at date, p_asset uuid)
 RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  v_id UUID;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF nullif(trim(p_name), '') IS NULL THEN
    RAISE EXCEPTION 'Name the item';
  END IF;
  IF coalesce(p_kind, 'asset') NOT IN ('asset', 'liability') THEN
    RAISE EXCEPTION 'Choose whether the item is an asset or a liability';
  END IF;
  IF p_carrying IS NULL OR p_tax_base IS NULL THEN
    RAISE EXCEPTION 'Enter both the carrying amount and the tax base';
  END IF;
  IF p_as_at IS NULL THEN
    RAISE EXCEPTION 'Choose the as-at date';
  END IF;
  IF p_asset IS NOT NULL AND NOT EXISTS (SELECT 1 FROM accounting.fixed_assets WHERE id = p_asset AND tenant_id = p_tenant) THEN
    RAISE EXCEPTION 'Fixed asset not found';
  END IF;
  IF p_id IS NULL THEN
    INSERT INTO accounting.temporary_differences (tenant_id, name, item_kind, carrying_amount, tax_base, as_at, asset_id, created_by)
      VALUES (p_tenant, trim(p_name), coalesce(p_kind, 'asset'), round(p_carrying, 2), round(p_tax_base, 2), p_as_at, p_asset, auth.uid())
      RETURNING id INTO v_id;
  ELSE
    UPDATE accounting.temporary_differences SET name = trim(p_name), item_kind = coalesce(p_kind, 'asset'),
        carrying_amount = round(p_carrying, 2), tax_base = round(p_tax_base, 2), as_at = p_as_at, asset_id = p_asset
      WHERE id = p_id AND tenant_id = p_tenant AND status = 'active'
      RETURNING id INTO v_id;
    IF v_id IS NULL THEN
      RAISE EXCEPTION 'Temporary difference not found';
    END IF;
  END IF;
  RETURN v_id;
END;
$function$;

CREATE FUNCTION accounting.remove_temporary_difference(p_tenant uuid, p_id uuid)
 RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  UPDATE accounting.temporary_differences SET status = 'removed' WHERE id = p_id AND tenant_id = p_tenant AND status = 'active';
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Temporary difference not found';
  END IF;
END;
$function$;

CREATE FUNCTION accounting.run_deferred_tax(p_tenant uuid, p_date date, p_dta_probable boolean)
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

  v_dta_bal := accounting.account_balance_at(p_tenant, '1700', p_date);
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

CREATE FUNCTION accounting.income_tax_overview(p_tenant uuid)
 RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  v_rate NUMERIC;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  SELECT corporate_rate INTO v_rate FROM accounting.tax_settings WHERE tenant_id = p_tenant;
  RETURN jsonb_build_object(
    'rate', v_rate,
    'balances', jsonb_build_object(
      'payable', -accounting.account_balance_at(p_tenant, '2160', 'infinity'::date),
      'dta', accounting.account_balance_at(p_tenant, '1700', 'infinity'::date),
      'dtl', -accounting.account_balance_at(p_tenant, '2750', 'infinity'::date)),
    'periods', coalesce((SELECT jsonb_agg(jsonb_build_object(
        'id', p.id, 'start', p.period_start, 'end', p.period_end, 'runs', p.runs, 'note', p.note, 'rate', p.rate,
        'profit_before_tax', p.profit_before_tax, 'non_deductible', p.non_deductible, 'exempt_income', p.exempt_income,
        'taxable_profit', p.taxable_profit, 'current_tax', p.current_tax,
        'ledger_profit_now', accounting.profit_before_tax(p_tenant, p.period_start, p.period_end),
        -- effective tax rate reconciliation
        'tax_at_rate', round(p.profit_before_tax * p.rate / 100, 2),
        'non_deductible_effect', round(p.non_deductible * p.rate / 100, 2),
        'exempt_effect', -round(p.exempt_income * p.rate / 100, 2),
        'loss_effect', p.current_tax - round(p.profit_before_tax * p.rate / 100, 2)
          - round(p.non_deductible * p.rate / 100, 2) + round(p.exempt_income * p.rate / 100, 2),
        'deferred_tax', coalesce((SELECT sum(r.expense) FROM accounting.deferred_tax_runs r
          WHERE r.tenant_id = p_tenant AND r.run_date BETWEEN p.period_start AND p.period_end), 0),
        'effective_rate', CASE WHEN p.profit_before_tax <> 0 THEN round(p.current_tax / p.profit_before_tax * 100, 2) END,
        'total_effective_rate', CASE WHEN p.profit_before_tax <> 0 THEN round((p.current_tax + coalesce((SELECT sum(r.expense)
          FROM accounting.deferred_tax_runs r WHERE r.tenant_id = p_tenant AND r.run_date BETWEEN p.period_start AND p.period_end), 0))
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
    'cash_accounts', coalesce((SELECT jsonb_agg(jsonb_build_object('id', a.id, 'name', a.code || ' ' || a.name) ORDER BY a.code)
      FROM accounting.accounts a WHERE a.tenant_id = p_tenant AND a.is_cash AND a.is_active), '[]')
  );
END;
$function$;

REVOKE EXECUTE ON FUNCTION accounting.tax_accounts(uuid), accounting.tax_rate(uuid),
  accounting.profit_before_tax(uuid, date, date), accounting.temporary_difference(text, numeric, numeric) FROM PUBLIC, anon, authenticated;
REVOKE EXECUTE ON FUNCTION accounting.set_tax_rate(uuid, numeric),
  accounting.run_current_tax(uuid, date, date, numeric, numeric, text),
  accounting.pay_income_tax(uuid, numeric, date, uuid, text),
  accounting.save_temporary_difference(uuid, uuid, text, text, numeric, numeric, date, uuid),
  accounting.remove_temporary_difference(uuid, uuid),
  accounting.run_deferred_tax(uuid, date, boolean),
  accounting.income_tax_overview(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION accounting.set_tax_rate(uuid, numeric),
  accounting.run_current_tax(uuid, date, date, numeric, numeric, text),
  accounting.pay_income_tax(uuid, numeric, date, uuid, text),
  accounting.save_temporary_difference(uuid, uuid, text, text, numeric, numeric, date, uuid),
  accounting.remove_temporary_difference(uuid, uuid),
  accounting.run_deferred_tax(uuid, date, boolean),
  accounting.income_tax_overview(uuid) TO authenticated;

NOTIFY pgrst, 'reload schema';
