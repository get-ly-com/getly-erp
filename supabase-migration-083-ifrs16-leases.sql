-- Run after supabase-migration-082.
-- IFRS 16 lessee accounting.
--   At commencement: lease liability = present value of the payments at the discount rate;
--   right-of-use asset = liability + initial direct costs. Dr 1550 ROU / Cr 2600 Lease Liabilities
--   (and Cr bank for direct costs).
--   Each period (run_leases): interest Dr 7200 / Cr 2600, payment Dr 2600 / Cr bank,
--   straight-line depreciation Dr 6150 / Cr 1595 over the lease term.
-- Short-term leases (12 months or less) are expensed under the IFRS 16 exemption, so they are not
-- recorded here. Everything posts through accounting.insert_entry (balanced, lock-date aware).

INSERT INTO accounting.accounts (tenant_id, code, name, type, is_system, is_cash)
SELECT t.id, a.code, a.name, a.type, true, false FROM public.tenants t
CROSS JOIN (VALUES
  ('1550', 'Right-of-Use Assets', 'asset'),
  ('1595', 'Accumulated Depreciation - Right-of-Use', 'asset'),
  ('2600', 'Lease Liabilities', 'liability'),
  ('6150', 'Depreciation - Right-of-Use', 'expense'),
  ('7200', 'Interest Expense', 'expense')
) a(code, name, type)
ON CONFLICT (tenant_id, code) DO NOTHING;

CREATE OR REPLACE FUNCTION accounting.lease_accounts(p_tenant uuid)
 RETURNS void LANGUAGE sql SECURITY DEFINER SET search_path TO ''
AS $function$
  INSERT INTO accounting.accounts (tenant_id, code, name, type, is_system, is_cash)
  SELECT p_tenant, a.code, a.name, a.type, true, false FROM (VALUES
    ('1550', 'Right-of-Use Assets', 'asset'),
    ('1595', 'Accumulated Depreciation - Right-of-Use', 'asset'),
    ('2600', 'Lease Liabilities', 'liability'),
    ('6150', 'Depreciation - Right-of-Use', 'expense'),
    ('7200', 'Interest Expense', 'expense')
  ) a(code, name, type)
  ON CONFLICT (tenant_id, code) DO NOTHING;
$function$;

ALTER TABLE accounting.journal_entries DROP CONSTRAINT journal_entries_source_type_check;
ALTER TABLE accounting.journal_entries ADD CONSTRAINT journal_entries_source_type_check CHECK (source_type IN (
  'asset', 'bank', 'bill', 'closing', 'credit_note', 'depreciation', 'ecl', 'expense', 'fx_revaluation',
  'hr_expense', 'hr_expense_payment', 'intercompany', 'invoice', 'invoice_cost', 'invoice_payment', 'lease',
  'lease_period', 'manual', 'payment', 'payroll', 'payroll_payment', 'payroll_tax', 'revenue', 'spend_advance',
  'spend_advance_return', 'spend_card_payment', 'spend_card_txn', 'stock_adjustment', 'vendor_credit'
));

CREATE TABLE accounting.leases (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  name TEXT NOT NULL CHECK (length(trim(name)) BETWEEN 1 AND 120),
  lessor TEXT CHECK (length(lessor) <= 120),
  start_date DATE NOT NULL,
  term_months INTEGER NOT NULL CHECK (term_months BETWEEN 13 AND 600),
  payment NUMERIC(14, 2) NOT NULL CHECK (payment > 0 AND payment < 1e10),
  timing TEXT NOT NULL DEFAULT 'advance' CHECK (timing IN ('advance', 'arrears')),
  annual_rate NUMERIC(7, 4) NOT NULL CHECK (annual_rate >= 0 AND annual_rate <= 50),
  direct_costs NUMERIC(14, 2) NOT NULL DEFAULT 0 CHECK (direct_costs >= 0),
  pay_account_id UUID NOT NULL REFERENCES accounting.accounts(id),
  liability NUMERIC(14, 2) NOT NULL,
  rou_asset NUMERIC(14, 2) NOT NULL,
  status TEXT NOT NULL DEFAULT 'active' CHECK (status IN ('active', 'ended')),
  note TEXT CHECK (length(note) <= 500),
  created_by UUID,
  created_at TIMESTAMP DEFAULT now()
);
CREATE INDEX idx_leases_tenant ON accounting.leases (tenant_id);

CREATE TABLE accounting.lease_periods (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  lease_id UUID NOT NULL REFERENCES accounting.leases(id) ON DELETE CASCADE,
  period_no INTEGER NOT NULL,
  period_end DATE NOT NULL,
  payment_date DATE NOT NULL,
  opening NUMERIC(14, 2) NOT NULL,
  interest NUMERIC(14, 2) NOT NULL,
  payment NUMERIC(14, 2) NOT NULL,
  closing NUMERIC(14, 2) NOT NULL,
  depreciation NUMERIC(14, 2) NOT NULL,
  entry_id UUID REFERENCES accounting.journal_entries(id),
  UNIQUE (lease_id, period_no)
);
CREATE INDEX idx_lease_periods_due ON accounting.lease_periods (tenant_id, period_end) WHERE entry_id IS NULL;

ALTER TABLE accounting.leases ENABLE ROW LEVEL SECURITY;
ALTER TABLE accounting.lease_periods ENABLE ROW LEVEL SECURITY;
CREATE POLICY tenant_rows ON accounting.leases FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = (select auth.uid())));
CREATE POLICY tenant_rows ON accounting.lease_periods FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = (select auth.uid())));
GRANT SELECT ON accounting.leases, accounting.lease_periods TO authenticated;
CREATE TRIGGER audit_row AFTER INSERT OR UPDATE OR DELETE ON accounting.leases
  FOR EACH ROW EXECUTE FUNCTION accounting.audit_row();

-- Present value of n equal monthly payments at a monthly rate
CREATE FUNCTION accounting.lease_pv(p_payment numeric, p_months integer, p_annual_rate numeric, p_timing text)
 RETURNS numeric LANGUAGE sql IMMUTABLE SET search_path TO ''
AS $function$
  SELECT round(CASE WHEN p_annual_rate = 0 THEN p_payment * p_months
    ELSE p_payment * (1 - power(1 + p_annual_rate / 1200, -p_months)) / (p_annual_rate / 1200)
      * CASE WHEN p_timing = 'advance' THEN 1 + p_annual_rate / 1200 ELSE 1 END END, 2);
$function$;

CREATE FUNCTION accounting.create_lease(p_tenant uuid, p_name text, p_lessor text, p_start date, p_months integer,
  p_payment numeric, p_timing text, p_annual_rate numeric, p_direct_costs numeric, p_pay_account uuid, p_note text)
 RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  v_id UUID;
  v_r NUMERIC := coalesce(p_annual_rate, 0) / 1200;
  v_liab NUMERIC;
  v_rou NUMERIC;
  v_open NUMERIC;
  v_int NUMERIC;
  v_close NUMERIC;
  v_dep NUMERIC;
  v_dep_total NUMERIC := 0;
  v_lines JSONB;
  i INTEGER;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF p_months IS NULL OR p_months <= 12 THEN
    RAISE EXCEPTION 'Leases of 12 months or less can be expensed directly under the IFRS 16 short-term exemption';
  END IF;
  IF p_start IS NULL THEN
    RAISE EXCEPTION 'Choose the commencement date';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM accounting.accounts WHERE id = p_pay_account AND tenant_id = p_tenant AND is_cash AND is_active) THEN
    RAISE EXCEPTION 'Choose the bank account the rent is paid from';
  END IF;
  PERFORM accounting.lease_accounts(p_tenant);

  v_liab := accounting.lease_pv(p_payment, p_months, coalesce(p_annual_rate, 0), coalesce(p_timing, 'advance'));
  v_rou := v_liab + round(coalesce(p_direct_costs, 0), 2);

  INSERT INTO accounting.leases (tenant_id, name, lessor, start_date, term_months, payment, timing, annual_rate,
      direct_costs, pay_account_id, liability, rou_asset, note, created_by)
    VALUES (p_tenant, trim(p_name), nullif(trim(p_lessor), ''), p_start, p_months, round(p_payment, 2),
      coalesce(p_timing, 'advance'), coalesce(p_annual_rate, 0), round(coalesce(p_direct_costs, 0), 2), p_pay_account,
      v_liab, v_rou, nullif(trim(p_note), ''), auth.uid())
    RETURNING id INTO v_id;

  -- Schedule. Advance: the payment is made at the start of each month, then interest accrues on the rest.
  v_open := v_liab;
  FOR i IN 1..p_months LOOP
    IF p_timing = 'arrears' THEN
      v_int := round(v_open * v_r, 2);
      v_close := v_open + v_int - round(p_payment, 2);
    ELSE
      v_int := round((v_open - round(p_payment, 2)) * v_r, 2);
      v_close := v_open - round(p_payment, 2) + v_int;
    END IF;
    IF i = p_months THEN
      v_int := v_int - v_close;   -- rounding lands on the last period's interest
      v_close := 0;
    END IF;
    v_dep := CASE WHEN i = p_months THEN v_rou - v_dep_total ELSE round(v_rou / p_months, 2) END;
    v_dep_total := v_dep_total + v_dep;
    INSERT INTO accounting.lease_periods (tenant_id, lease_id, period_no, period_end, payment_date, opening, interest,
        payment, closing, depreciation)
      VALUES (p_tenant, v_id, i, ((p_start + make_interval(months => i))::date - 1),
        CASE WHEN p_timing = 'arrears' THEN ((p_start + make_interval(months => i))::date - 1)
          ELSE (p_start + make_interval(months => i - 1))::date END,
        v_open, v_int, round(p_payment, 2), v_close, v_dep);
    v_open := v_close;
  END LOOP;

  v_lines := jsonb_build_array(
    jsonb_build_object('account_id', accounting.account_by_code(p_tenant, '1550'), 'debit', v_rou),
    jsonb_build_object('account_id', accounting.account_by_code(p_tenant, '2600'), 'credit', v_liab));
  IF coalesce(p_direct_costs, 0) > 0 THEN
    v_lines := v_lines || jsonb_build_object('account_id', p_pay_account, 'credit', round(p_direct_costs, 2));
  END IF;
  PERFORM accounting.insert_entry(p_tenant, p_start, 'Lease commencement: ' || trim(p_name), 'lease', v_id, NULL, v_lines);
  RETURN v_id;
END;
$function$;

-- Posts every period that has ended on or before p_through. One entry per period.
CREATE FUNCTION accounting.run_leases(p_tenant uuid, p_through date)
 RETURNS integer LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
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
  FOR p IN
    SELECT lp.*, l.name, l.pay_account_id FROM accounting.lease_periods lp
    JOIN accounting.leases l ON l.id = lp.lease_id
    WHERE lp.tenant_id = p_tenant AND lp.entry_id IS NULL AND lp.period_end <= p_through AND l.status = 'active'
    ORDER BY lp.period_end, lp.period_no
  LOOP
    v_entry := accounting.insert_entry(p_tenant, p.period_end, p.name || ' - month ' || p.period_no, 'lease_period', p.id, NULL,
      (SELECT jsonb_agg(x) FROM jsonb_array_elements(jsonb_build_array(
        jsonb_build_object('account_id', accounting.account_by_code(p_tenant, '7200'), 'debit', p.interest),
        jsonb_build_object('account_id', liab, 'credit', p.interest),
        jsonb_build_object('account_id', liab, 'debit', p.payment),
        jsonb_build_object('account_id', p.pay_account_id, 'credit', p.payment),
        jsonb_build_object('account_id', accounting.account_by_code(p_tenant, '6150'), 'debit', p.depreciation),
        jsonb_build_object('account_id', accounting.account_by_code(p_tenant, '1595'), 'credit', p.depreciation)
      )) x WHERE (x->>'debit')::numeric > 0 OR (x->>'credit')::numeric > 0));
    UPDATE accounting.lease_periods SET entry_id = v_entry WHERE id = p.id;
    n := n + 1;
  END LOOP;
  UPDATE accounting.leases l SET status = 'ended'
    WHERE l.tenant_id = p_tenant AND l.status = 'active'
      AND NOT EXISTS (SELECT 1 FROM accounting.lease_periods lp WHERE lp.lease_id = l.id AND lp.entry_id IS NULL);
  RETURN n;
END;
$function$;

-- A lease entered by mistake can be removed until its first period is posted.
CREATE FUNCTION accounting.delete_lease(p_tenant uuid, p_lease uuid)
 RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF EXISTS (SELECT 1 FROM accounting.lease_periods WHERE lease_id = p_lease AND entry_id IS NOT NULL) THEN
    RAISE EXCEPTION 'This lease already has posted months, so it can''t be deleted';
  END IF;
  PERFORM accounting.sync_entry(p_tenant, 'lease', p_lease, current_date, NULL, NULL);
  DELETE FROM accounting.leases WHERE id = p_lease AND tenant_id = p_tenant;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Lease not found';
  END IF;
END;
$function$;

CREATE FUNCTION accounting.lease_overview(p_tenant uuid, p_lease uuid)
 RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
BEGIN
  PERFORM accounting.require_member(p_tenant);
  RETURN jsonb_build_object(
    'leases', coalesce((SELECT jsonb_agg(jsonb_build_object(
        'id', l.id, 'name', l.name, 'lessor', l.lessor, 'start_date', l.start_date, 'term_months', l.term_months,
        'payment', l.payment, 'timing', l.timing, 'annual_rate', l.annual_rate, 'liability', l.liability,
        'rou_asset', l.rou_asset, 'status', l.status,
        'end_date', (l.start_date + make_interval(months => l.term_months) - interval '1 day')::date,
        'posted', (SELECT count(*) FROM accounting.lease_periods p WHERE p.lease_id = l.id AND p.entry_id IS NOT NULL),
        'due', (SELECT count(*) FROM accounting.lease_periods p WHERE p.lease_id = l.id AND p.entry_id IS NULL AND p.period_end <= current_date),
        'liability_now', coalesce((SELECT p.closing FROM accounting.lease_periods p WHERE p.lease_id = l.id AND p.entry_id IS NOT NULL
          ORDER BY p.period_no DESC LIMIT 1), l.liability),
        'carrying_rou', l.rou_asset - coalesce((SELECT sum(p.depreciation) FROM accounting.lease_periods p WHERE p.lease_id = l.id AND p.entry_id IS NOT NULL), 0),
        'current_liability', (SELECT coalesce(sum(p.payment - p.interest), 0) FROM accounting.lease_periods p WHERE p.lease_id = l.id
          AND p.entry_id IS NULL AND p.period_no <= coalesce((SELECT max(q.period_no) FROM accounting.lease_periods q
            WHERE q.lease_id = l.id AND q.entry_id IS NOT NULL), 0) + 12)
      ) ORDER BY l.status, l.start_date DESC) FROM accounting.leases l WHERE l.tenant_id = p_tenant), '[]'),
    'schedule', CASE WHEN p_lease IS NULL THEN '[]'::jsonb ELSE coalesce((SELECT jsonb_agg(jsonb_build_object(
        'period_no', p.period_no, 'period_end', p.period_end, 'payment_date', p.payment_date, 'opening', p.opening,
        'interest', p.interest, 'payment', p.payment, 'closing', p.closing, 'depreciation', p.depreciation,
        'posted', p.entry_id IS NOT NULL) ORDER BY p.period_no)
      FROM accounting.lease_periods p WHERE p.lease_id = p_lease AND p.tenant_id = p_tenant), '[]') END,
    'cash_accounts', coalesce((SELECT jsonb_agg(jsonb_build_object('id', a.id, 'name', a.code || ' ' || a.name) ORDER BY a.code)
      FROM accounting.accounts a WHERE a.tenant_id = p_tenant AND a.is_cash AND a.is_active), '[]')
  );
END;
$function$;

REVOKE EXECUTE ON FUNCTION accounting.lease_accounts(uuid), accounting.lease_pv(numeric, integer, numeric, text)
  FROM PUBLIC, anon, authenticated;
REVOKE EXECUTE ON FUNCTION accounting.create_lease(uuid, text, text, date, integer, numeric, text, numeric, numeric, uuid, text),
  accounting.run_leases(uuid, date), accounting.delete_lease(uuid, uuid), accounting.lease_overview(uuid, uuid)
  FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION accounting.create_lease(uuid, text, text, date, integer, numeric, text, numeric, numeric, uuid, text),
  accounting.run_leases(uuid, date), accounting.delete_lease(uuid, uuid), accounting.lease_overview(uuid, uuid)
  TO authenticated;

NOTIFY pgrst, 'reload schema';
