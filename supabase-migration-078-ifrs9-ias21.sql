-- Run after supabase-migration-077.
-- IFRS 9: expected credit loss allowance on receivables (simplified approach, provision matrix).
-- IAS 21: period-end revaluation of open foreign-currency invoices and bills at the closing rate.
--
-- Both post through accounting.insert_entry, so they respect the lock date and stay balanced.
-- The ECL run is a true-up: it moves the allowance account to the required balance, so running it
-- twice for the same date posts nothing the second time.
-- The FX revaluation is posted at the period-end date and reversed the next day. Settlement keeps
-- using the original booked rate (base_amount / base_settled), so the realised gain or loss on
-- payment stays correct and nothing is counted twice.

-- 1. New accounts and ledger sources
CREATE OR REPLACE FUNCTION accounting.seed_chart(p_tenant uuid)
 RETURNS void
 LANGUAGE sql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
  INSERT INTO accounting.accounts (tenant_id, code, name, type, is_system, is_cash)
  VALUES
    (p_tenant, '1000', 'Cash', 'asset', true, true),
    (p_tenant, '1200', 'Accounts Receivable', 'asset', true, false),
    (p_tenant, '1290', 'Allowance for Expected Credit Losses', 'asset', true, false),
    (p_tenant, '1300', 'Due from Group Companies', 'asset', true, false),
    (p_tenant, '1400', 'Inventory', 'asset', true, false),
    (p_tenant, '1500', 'Fixed Assets', 'asset', true, false),
    (p_tenant, '1590', 'Accumulated Depreciation', 'asset', true, false),
    (p_tenant, '2000', 'Accounts Payable', 'liability', true, false),
    (p_tenant, '2100', 'Tax Payable', 'liability', true, false),
    (p_tenant, '2200', 'Deferred Revenue', 'liability', true, false),
    (p_tenant, '2300', 'Due to Group Companies', 'liability', true, false),
    (p_tenant, '2400', 'Payroll Liabilities', 'liability', true, false),
    (p_tenant, '2500', 'Wages Payable', 'liability', true, false),
    (p_tenant, '3000', 'Owner''s Equity', 'equity', true, false),
    (p_tenant, '3100', 'Retained Earnings', 'equity', true, false),
    (p_tenant, '4000', 'Sales Revenue', 'revenue', true, false),
    (p_tenant, '5000', 'Cost of Goods Sold', 'expense', true, false),
    (p_tenant, '5100', 'Stock Adjustments', 'expense', true, false),
    (p_tenant, '6000', 'General Expenses', 'expense', true, false),
    (p_tenant, '6100', 'Depreciation Expense', 'expense', true, false),
    (p_tenant, '6200', 'Salaries and Wages', 'expense', true, false),
    (p_tenant, '6210', 'Employer Payroll Costs', 'expense', true, false),
    (p_tenant, '6300', 'Bad Debts', 'expense', true, false),
    (p_tenant, '6310', 'Expected Credit Loss Expense', 'expense', true, false),
    (p_tenant, '7000', 'Gain or Loss on Disposal', 'expense', true, false),
    (p_tenant, '7100', 'Exchange Gain or Loss', 'expense', true, false),
    (p_tenant, '7110', 'Unrealised Exchange Gain or Loss', 'expense', true, false)
  ON CONFLICT (tenant_id, code) DO NOTHING;
$function$;
SELECT accounting.seed_chart(id) FROM public.tenants;

ALTER TABLE accounting.journal_entries DROP CONSTRAINT journal_entries_source_type_check;
ALTER TABLE accounting.journal_entries ADD CONSTRAINT journal_entries_source_type_check CHECK (source_type IN (
  'asset', 'bank', 'bill', 'closing', 'credit_note', 'depreciation', 'ecl', 'expense', 'fx_revaluation',
  'hr_expense', 'hr_expense_payment', 'intercompany', 'invoice', 'invoice_cost', 'invoice_payment', 'manual',
  'payment', 'payroll', 'payroll_payment', 'payroll_tax', 'revenue', 'spend_advance', 'spend_advance_return',
  'spend_card_payment', 'spend_card_txn', 'stock_adjustment', 'vendor_credit'
));

-- 2. Open balances as at a date. Payments dated after p_as_of are added back, so a run done
--    after the period end still sees the balance that was open on the period-end date.
CREATE FUNCTION accounting.open_items_at(p_tenant uuid, p_kind text, p_as_of date)
 RETURNS TABLE (doc_id uuid, doc_number text, due_date date, currency text, foreign_open numeric, base_open numeric)
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
  SELECT i.id, i.invoice_number, coalesce(i.due_date, i.invoice_date), i.currency,
    i.amount - i.amount_paid - i.amount_credited + coalesce(later.amount, 0),
    i.base_amount - i.base_settled + coalesce(later.base, 0)
  FROM accounting.invoices i
  LEFT JOIN LATERAL (
    SELECT sum(p.amount) AS amount, sum(p.control_amount) AS base FROM accounting.payments p
    WHERE p.invoice_id = i.id AND p.voided_at IS NULL AND p.payment_date > p_as_of
  ) later ON true
  WHERE p_kind = 'receivable' AND i.tenant_id = p_tenant
    AND i.status IN ('sent', 'partial', 'paid') AND i.invoice_date <= p_as_of
  UNION ALL
  SELECT b.id, b.bill_number, coalesce(b.due_date, b.bill_date), b.currency,
    b.amount - b.amount_paid + coalesce(later.amount, 0),
    b.base_amount - b.base_settled + coalesce(later.base, 0)
  FROM accounting.bills b
  LEFT JOIN LATERAL (
    SELECT sum(p.amount) AS amount, sum(p.control_amount) AS base FROM accounting.payments p
    WHERE p.bill_id = b.id AND p.voided_at IS NULL AND p.payment_date > p_as_of
  ) later ON true
  WHERE p_kind = 'payable' AND b.tenant_id = p_tenant
    AND b.status IN ('open', 'partial', 'paid') AND b.bill_date <= p_as_of;
$function$;

CREATE FUNCTION accounting.account_balance_at(p_tenant uuid, p_code text, p_as_of date)
 RETURNS numeric
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
  SELECT coalesce(sum(l.debit - l.credit), 0)
  FROM accounting.journal_lines l
  JOIN accounting.journal_entries e ON e.id = l.entry_id
  WHERE l.tenant_id = p_tenant AND l.account_id = accounting.account_by_code(p_tenant, p_code)
    AND e.entry_date <= p_as_of;
$function$;

-- 3. IFRS 9 provision matrix: loss rate by days past due
CREATE TABLE accounting.ecl_rates (
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  min_days INTEGER NOT NULL CHECK (min_days >= 0),
  label TEXT NOT NULL,
  rate NUMERIC(7, 4) NOT NULL CHECK (rate >= 0 AND rate <= 1),
  updated_at TIMESTAMP DEFAULT now(),
  PRIMARY KEY (tenant_id, min_days)
);
ALTER TABLE accounting.ecl_rates ENABLE ROW LEVEL SECURITY;
CREATE POLICY tenant_rows ON accounting.ecl_rates FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = (select auth.uid())));
GRANT SELECT ON accounting.ecl_rates TO authenticated;
CREATE TRIGGER audit_row AFTER INSERT OR UPDATE OR DELETE ON accounting.ecl_rates
  FOR EACH ROW EXECUTE FUNCTION accounting.audit_row();

-- Starting rates only. Each company should replace them with rates from its own loss history,
-- adjusted for forward-looking information, as IFRS 9 requires.
CREATE FUNCTION accounting.default_ecl_rates(p_tenant uuid)
 RETURNS void
 LANGUAGE sql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
  INSERT INTO accounting.ecl_rates (tenant_id, min_days, label, rate) VALUES
    (p_tenant, 0, 'Not yet due', 0.01),
    (p_tenant, 1, '1-30 days past due', 0.03),
    (p_tenant, 31, '31-60 days past due', 0.10),
    (p_tenant, 61, '61-90 days past due', 0.25),
    (p_tenant, 91, 'Over 90 days past due', 0.50)
  ON CONFLICT DO NOTHING;
$function$;

CREATE FUNCTION accounting.save_ecl_rates(p_tenant uuid, p_rates jsonb)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF jsonb_typeof(p_rates) <> 'array' OR jsonb_array_length(p_rates) = 0 THEN
    RAISE EXCEPTION 'Add at least one row';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM jsonb_array_elements(p_rates) r WHERE (r->>'min_days')::int = 0) THEN
    RAISE EXCEPTION 'The first row must start at 0 days, so invoices that are not yet due are covered';
  END IF;
  DELETE FROM accounting.ecl_rates WHERE tenant_id = p_tenant;
  INSERT INTO accounting.ecl_rates (tenant_id, min_days, label, rate)
    SELECT p_tenant, (r->>'min_days')::int, coalesce(nullif(trim(r->>'label'), ''), (r->>'min_days') || '+ days'),
      (r->>'rate')::numeric
    FROM jsonb_array_elements(p_rates) r;
END;
$function$;

CREATE FUNCTION accounting.ecl_preview(p_tenant uuid, p_as_of date)
 RETURNS TABLE (min_days integer, label text, rate numeric, exposure numeric, allowance numeric)
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
BEGIN
  PERFORM accounting.require_member(p_tenant);
  RETURN QUERY
  WITH items AS (
    SELECT o.base_open, greatest(p_as_of - o.due_date, 0) AS days_past_due
    FROM accounting.open_items_at(p_tenant, 'receivable', p_as_of) o
    WHERE o.base_open > 0
  ), bucketed AS (
    SELECT it.base_open,
      (SELECT r.min_days FROM accounting.ecl_rates r
        WHERE r.tenant_id = p_tenant AND r.min_days <= it.days_past_due
        ORDER BY r.min_days DESC LIMIT 1) AS bucket
    FROM items it
  )
  SELECT r.min_days, r.label, r.rate,
    coalesce(sum(b.base_open), 0),
    round(coalesce(sum(b.base_open), 0) * r.rate, 2)
  FROM accounting.ecl_rates r
  LEFT JOIN bucketed b ON b.bucket = r.min_days
  WHERE r.tenant_id = p_tenant
  GROUP BY r.min_days, r.label, r.rate
  ORDER BY r.min_days;
END;
$function$;

CREATE TABLE accounting.ecl_runs (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  as_of DATE NOT NULL,
  required_allowance NUMERIC(14, 2) NOT NULL,
  previous_allowance NUMERIC(14, 2) NOT NULL,
  entry_id UUID REFERENCES accounting.journal_entries(id),
  run_by UUID,
  created_at TIMESTAMP DEFAULT now()
);
CREATE INDEX idx_ecl_runs_tenant ON accounting.ecl_runs (tenant_id, as_of);
ALTER TABLE accounting.ecl_runs ENABLE ROW LEVEL SECURITY;
CREATE POLICY tenant_rows ON accounting.ecl_runs FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = (select auth.uid())));
GRANT SELECT ON accounting.ecl_runs TO authenticated;

-- Moves the allowance (1290, a credit balance) to the required amount. Dr ECL expense / Cr allowance
-- when it grows, the other way round when it shrinks. Write-offs still go through write_off_invoice;
-- the next run releases the allowance that was held against them.
CREATE FUNCTION accounting.run_ecl(p_tenant uuid, p_as_of date)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  required NUMERIC;
  held NUMERIC;
  change NUMERIC;
  allowance_acct UUID := accounting.account_by_code(p_tenant, '1290');
  expense_acct UUID := accounting.account_by_code(p_tenant, '6310');
  new_id UUID;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF p_as_of IS NULL OR p_as_of > current_date THEN
    RAISE EXCEPTION 'Choose a date that has passed';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM accounting.ecl_rates WHERE tenant_id = p_tenant) THEN
    PERFORM accounting.default_ecl_rates(p_tenant);
  END IF;

  SELECT coalesce(sum(p.allowance), 0) INTO required FROM accounting.ecl_preview(p_tenant, p_as_of) p;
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
$function$;

-- 4. IAS 21 period-end revaluation of monetary items (open receivables and payables)
CREATE TABLE accounting.fx_revaluations (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  as_of DATE NOT NULL,
  receivable_change NUMERIC(14, 2) NOT NULL,
  payable_change NUMERIC(14, 2) NOT NULL,
  entry_id UUID REFERENCES accounting.journal_entries(id),
  reversal_id UUID REFERENCES accounting.journal_entries(id),
  details JSONB NOT NULL DEFAULT '[]',
  run_by UUID,
  created_at TIMESTAMP DEFAULT now(),
  UNIQUE (tenant_id, as_of)
);
ALTER TABLE accounting.fx_revaluations ENABLE ROW LEVEL SECURITY;
CREATE POLICY tenant_rows ON accounting.fx_revaluations FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = (select auth.uid())));
GRANT SELECT ON accounting.fx_revaluations TO authenticated;

-- Closing rate = the latest saved rate on or before the date. Positive change = the item is worth
-- more in base currency (a gain on a receivable, a loss on a payable).
CREATE FUNCTION accounting.fx_revaluation_preview(p_tenant uuid, p_as_of date)
 RETURNS TABLE (kind text, doc_id uuid, doc_number text, currency text, foreign_open numeric,
   booked_base numeric, closing_rate numeric, revalued_base numeric, change numeric)
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  home TEXT := accounting.base_currency(p_tenant);
BEGIN
  PERFORM accounting.require_member(p_tenant);
  RETURN QUERY
  SELECT k.kind, o.doc_id, o.doc_number, o.currency, o.foreign_open, o.base_open, r.rate,
    round(o.foreign_open * r.rate, 2), round(o.foreign_open * r.rate, 2) - o.base_open
  FROM (VALUES ('receivable'), ('payable')) k(kind)
  CROSS JOIN LATERAL accounting.open_items_at(p_tenant, k.kind, p_as_of) o
  JOIN LATERAL (
    SELECT x.rate FROM accounting.exchange_rates x
    WHERE x.tenant_id = p_tenant AND x.currency = o.currency AND x.rate_date <= p_as_of
    ORDER BY x.rate_date DESC LIMIT 1
  ) r ON true
  WHERE o.currency IS NOT NULL AND o.currency <> home AND o.foreign_open > 0
  ORDER BY 1, 3;
END;
$function$;

CREATE FUNCTION accounting.run_fx_revaluation(p_tenant uuid, p_as_of date)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  ar_change NUMERIC;
  ap_change NUMERIC;
  detail JSONB;
  missing TEXT;
  home TEXT := accounting.base_currency(p_tenant);
  ar UUID := accounting.account_by_code(p_tenant, '1200');
  ap UUID := accounting.account_by_code(p_tenant, '2000');
  fx UUID := accounting.account_by_code(p_tenant, '7110');
  entry_lines JSONB := '[]';
  fx_net NUMERIC;
  new_id UUID;
  reversal UUID;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF p_as_of IS NULL OR p_as_of > current_date THEN
    RAISE EXCEPTION 'Choose a period-end date that has passed';
  END IF;
  IF EXISTS (SELECT 1 FROM accounting.fx_revaluations WHERE tenant_id = p_tenant AND as_of = p_as_of) THEN
    RAISE EXCEPTION 'This date has already been revalued';
  END IF;

  -- Every open foreign currency needs a closing rate, or the revaluation would be incomplete
  SELECT string_agg(DISTINCT o.currency, ', ') INTO missing
  FROM (VALUES ('receivable'), ('payable')) k(kind)
  CROSS JOIN LATERAL accounting.open_items_at(p_tenant, k.kind, p_as_of) o
  WHERE o.currency IS NOT NULL AND o.currency <> home AND o.foreign_open > 0
    AND NOT EXISTS (SELECT 1 FROM accounting.exchange_rates x
      WHERE x.tenant_id = p_tenant AND x.currency = o.currency AND x.rate_date <= p_as_of);
  IF missing IS NOT NULL THEN
    RAISE EXCEPTION 'Save a closing exchange rate for % first', missing;
  END IF;

  SELECT
    coalesce(sum(p.change) FILTER (WHERE p.kind = 'receivable'), 0),
    coalesce(sum(p.change) FILTER (WHERE p.kind = 'payable'), 0),
    coalesce(jsonb_agg(to_jsonb(p)), '[]')
  INTO ar_change, ap_change, detail
  FROM accounting.fx_revaluation_preview(p_tenant, p_as_of) p;

  -- AR up = Dr AR. AP up (in base currency) = Cr AP. The net goes to unrealised gain or loss.
  IF ar_change <> 0 THEN
    entry_lines := entry_lines || jsonb_build_object('account_id', ar,
      'debit', greatest(ar_change, 0), 'credit', greatest(-ar_change, 0));
  END IF;
  IF ap_change <> 0 THEN
    entry_lines := entry_lines || jsonb_build_object('account_id', ap,
      'debit', greatest(-ap_change, 0), 'credit', greatest(ap_change, 0));
  END IF;
  fx_net := ar_change - ap_change;  -- positive = gain
  IF fx_net <> 0 THEN
    entry_lines := entry_lines || jsonb_build_object('account_id', fx,
      'debit', greatest(-fx_net, 0), 'credit', greatest(fx_net, 0));
  END IF;

  IF jsonb_array_length(entry_lines) >= 2 THEN
    new_id := accounting.insert_entry(
      p_tenant, p_as_of, 'Foreign currency revaluation at ' || p_as_of, 'fx_revaluation', NULL, NULL, entry_lines
    );
    SELECT jsonb_agg(jsonb_build_object('account_id', l.account_id, 'debit', l.credit, 'credit', l.debit))
      INTO entry_lines FROM accounting.journal_lines l WHERE l.entry_id = new_id;
    reversal := accounting.insert_entry(
      p_tenant, p_as_of + 1, 'Reversal of foreign currency revaluation at ' || p_as_of, 'fx_revaluation', NULL,
      new_id, entry_lines
    );
  END IF;

  INSERT INTO accounting.fx_revaluations
      (tenant_id, as_of, receivable_change, payable_change, entry_id, reversal_id, details, run_by)
    VALUES (p_tenant, p_as_of, ar_change, ap_change, new_id, reversal, detail, auth.uid());
  RETURN new_id;
END;
$function$;

-- 5. Access: reads for members, runs for owners and admins (checked inside each function)
REVOKE EXECUTE ON FUNCTION accounting.open_items_at(uuid, text, date) FROM PUBLIC, anon, authenticated, service_role;
REVOKE EXECUTE ON FUNCTION accounting.account_balance_at(uuid, text, date) FROM PUBLIC, anon, authenticated, service_role;
REVOKE EXECUTE ON FUNCTION accounting.default_ecl_rates(uuid) FROM PUBLIC, anon, authenticated, service_role;
REVOKE EXECUTE ON FUNCTION accounting.seed_chart(uuid) FROM PUBLIC, anon, authenticated, service_role;
REVOKE EXECUTE ON FUNCTION accounting.save_ecl_rates(uuid, jsonb) FROM PUBLIC, anon;
REVOKE EXECUTE ON FUNCTION accounting.ecl_preview(uuid, date) FROM PUBLIC, anon;
REVOKE EXECUTE ON FUNCTION accounting.run_ecl(uuid, date) FROM PUBLIC, anon;
REVOKE EXECUTE ON FUNCTION accounting.fx_revaluation_preview(uuid, date) FROM PUBLIC, anon;
REVOKE EXECUTE ON FUNCTION accounting.run_fx_revaluation(uuid, date) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION accounting.save_ecl_rates(uuid, jsonb) TO authenticated;
GRANT EXECUTE ON FUNCTION accounting.ecl_preview(uuid, date) TO authenticated;
GRANT EXECUTE ON FUNCTION accounting.run_ecl(uuid, date) TO authenticated;
GRANT EXECUTE ON FUNCTION accounting.fx_revaluation_preview(uuid, date) TO authenticated;
GRANT EXECUTE ON FUNCTION accounting.run_fx_revaluation(uuid, date) TO authenticated;

SELECT accounting.default_ecl_rates(id) FROM public.tenants;

NOTIFY pgrst, 'reload schema';
