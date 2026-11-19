-- Run after supabase-migration-084.
-- IAS 37 provisions and contingent liabilities.
--   A provision is recognised when there is a present obligation from a past event, an outflow is
--   probable and the amount can be estimated reliably: Dr expense / Cr 2700 Provisions.
--   Movements: increase (Dr expense / Cr 2700), use when paid (Dr 2700 / Cr bank), release when no
--   longer needed (Dr 2700 / Cr expense) and unwinding of the discount (Dr 7200 / Cr 2700).
--   A contingent liability (possible, not probable, or not measurable) is recorded for disclosure
--   only and posts nothing until it is recognised.
-- Owners and admins only. Everything posts through accounting.insert_entry.

INSERT INTO accounting.accounts (tenant_id, code, name, type, is_system, is_cash)
SELECT t.id, a.code, a.name, a.type, true, false FROM public.tenants t
CROSS JOIN (VALUES ('2700', 'Provisions', 'liability'), ('6170', 'Provisions Expense', 'expense'),
  ('7200', 'Interest Expense', 'expense')) a(code, name, type)
ON CONFLICT (tenant_id, code) DO NOTHING;

ALTER TABLE accounting.journal_entries DROP CONSTRAINT journal_entries_source_type_check;
ALTER TABLE accounting.journal_entries ADD CONSTRAINT journal_entries_source_type_check CHECK (source_type IN (
  'asset', 'bank', 'bill', 'closing', 'credit_note', 'depreciation', 'ecl', 'expense', 'fx_revaluation',
  'hr_expense', 'hr_expense_payment', 'impairment', 'intercompany', 'invoice', 'invoice_cost', 'invoice_payment',
  'lease', 'lease_period', 'manual', 'nrv_writedown', 'payment', 'payroll', 'payroll_payment', 'payroll_tax',
  'provision', 'revenue', 'spend_advance', 'spend_advance_return', 'spend_card_payment', 'spend_card_txn',
  'stock_adjustment', 'vendor_credit'
));

CREATE TABLE accounting.provisions (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  name TEXT NOT NULL CHECK (length(trim(name)) BETWEEN 1 AND 120),
  category TEXT NOT NULL CHECK (category IN ('warranty', 'legal', 'restructuring', 'onerous_contract', 'decommissioning', 'other')),
  recognised BOOLEAN NOT NULL,
  estimate NUMERIC(14, 2) NOT NULL CHECK (estimate >= 0),          -- for contingent liabilities: the disclosed estimate
  expense_account_id UUID NOT NULL REFERENCES accounting.accounts(id),
  expected_settlement DATE,
  basis TEXT NOT NULL CHECK (length(trim(basis)) BETWEEN 1 AND 1000),  -- the obligating event and how it was measured
  status TEXT NOT NULL DEFAULT 'open' CHECK (status IN ('open', 'closed')),
  created_by UUID,
  created_at TIMESTAMP DEFAULT now()
);
CREATE INDEX idx_provisions_tenant ON accounting.provisions (tenant_id);

CREATE TABLE accounting.provision_movements (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  provision_id UUID NOT NULL REFERENCES accounting.provisions(id) ON DELETE CASCADE,
  kind TEXT NOT NULL CHECK (kind IN ('recognise', 'increase', 'use', 'release', 'unwind')),
  amount NUMERIC(14, 2) NOT NULL CHECK (amount > 0),
  movement_date DATE NOT NULL,
  cash_account_id UUID REFERENCES accounting.accounts(id),
  note TEXT CHECK (length(note) <= 500),
  entry_id UUID REFERENCES accounting.journal_entries(id),
  created_by UUID,
  created_at TIMESTAMP DEFAULT now()
);
CREATE INDEX idx_provision_movements ON accounting.provision_movements (provision_id);

ALTER TABLE accounting.provisions ENABLE ROW LEVEL SECURITY;
ALTER TABLE accounting.provision_movements ENABLE ROW LEVEL SECURITY;
CREATE POLICY tenant_rows ON accounting.provisions FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = (select auth.uid())));
CREATE POLICY tenant_rows ON accounting.provision_movements FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = (select auth.uid())));
GRANT SELECT ON accounting.provisions, accounting.provision_movements TO authenticated;
CREATE TRIGGER audit_row AFTER INSERT OR UPDATE OR DELETE ON accounting.provisions
  FOR EACH ROW EXECUTE FUNCTION accounting.audit_row();

CREATE FUNCTION accounting.provision_balance(p_provision uuid)
 RETURNS numeric LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
  SELECT coalesce(sum(CASE WHEN kind IN ('recognise', 'increase', 'unwind') THEN amount ELSE -amount END), 0)
  FROM accounting.provision_movements WHERE provision_id = p_provision;
$function$;

CREATE FUNCTION accounting.move_provision(p_tenant uuid, p_provision uuid, p_kind text, p_amount numeric, p_date date,
  p_cash_account uuid, p_note text)
 RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  pr accounting.provisions;
  v_amt NUMERIC := round(p_amount, 2);
  v_bal NUMERIC;
  v_liab UUID := accounting.account_by_code(p_tenant, '2700');
  v_lines JSONB;
  v_entry UUID;
  v_id UUID;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  SELECT * INTO pr FROM accounting.provisions WHERE id = p_provision AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND OR pr.status <> 'open' THEN
    RAISE EXCEPTION 'Open provision not found';
  END IF;
  IF v_amt IS NULL OR v_amt <= 0 THEN
    RAISE EXCEPTION 'Enter an amount above zero';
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
$function$;

CREATE FUNCTION accounting.create_provision(p_tenant uuid, p_name text, p_category text, p_recognised boolean,
  p_amount numeric, p_date date, p_expense_account uuid, p_expected_settlement date, p_basis text)
 RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  v_id UUID;
  v_exp UUID := coalesce(p_expense_account, accounting.account_by_code(p_tenant, '6170'));
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF nullif(trim(p_basis), '') IS NULL THEN
    RAISE EXCEPTION 'Describe the past event that created the obligation and how the amount was estimated';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM accounting.accounts WHERE id = v_exp AND tenant_id = p_tenant AND type = 'expense' AND is_active) THEN
    RAISE EXCEPTION 'Choose an expense account';
  END IF;
  IF p_amount IS NULL OR p_amount < 0 OR (p_recognised AND p_amount = 0) THEN
    RAISE EXCEPTION 'Enter the best estimate of the amount';
  END IF;
  INSERT INTO accounting.provisions (tenant_id, name, category, recognised, estimate, expense_account_id, expected_settlement, basis, created_by)
    VALUES (p_tenant, trim(p_name), coalesce(p_category, 'other'), false, round(p_amount, 2), v_exp, p_expected_settlement, trim(p_basis), auth.uid())
    RETURNING id INTO v_id;
  IF p_recognised THEN
    PERFORM accounting.move_provision(p_tenant, v_id, 'recognise', p_amount, p_date, NULL, 'Initial recognition');
  END IF;
  RETURN v_id;
END;
$function$;

CREATE FUNCTION accounting.provisions_overview(p_tenant uuid)
 RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
BEGIN
  PERFORM accounting.require_member(p_tenant);
  RETURN jsonb_build_object(
    'provisions', coalesce((SELECT jsonb_agg(jsonb_build_object(
        'id', p.id, 'name', p.name, 'category', p.category, 'recognised', p.recognised, 'estimate', p.estimate,
        'expected_settlement', p.expected_settlement, 'basis', p.basis, 'status', p.status,
        'balance', accounting.provision_balance(p.id),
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

REVOKE EXECUTE ON FUNCTION accounting.provision_balance(uuid) FROM PUBLIC, anon, authenticated;
REVOKE EXECUTE ON FUNCTION accounting.create_provision(uuid, text, text, boolean, numeric, date, uuid, date, text),
  accounting.move_provision(uuid, uuid, text, numeric, date, uuid, text), accounting.provisions_overview(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION accounting.create_provision(uuid, text, text, boolean, numeric, date, uuid, date, text),
  accounting.move_provision(uuid, uuid, text, numeric, date, uuid, text), accounting.provisions_overview(uuid) TO authenticated;

NOTIFY pgrst, 'reload schema';
