-- 1140: Year-to-date opening balances from a previous payroll.
-- A company that moves to Get-ly mid-year enters, per employee, the pay, income tax and employee contributions their
-- old payroll already handled this year, up to a date. Cumulative and recomputed withholding (1139: UK, China,
-- Malaysia, Thailand; Indonesia's December recomputation, 1138) then start from the real figures instead of assuming
-- earlier months matched the current pay.
--   hr.payroll_openings          one row per employee and "up to" date (the last day the old payroll covered)
--   hr.payroll_ytd               adds openings whose up-to date falls in the year asked for
--   hr.save_payroll_opening      owners/admins (and accountants where allowed): add, change or (all zeros) remove
--   hr.payroll_setup             returns each person's openings

CREATE TABLE IF NOT EXISTS hr.payroll_openings (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL,
  employee_id uuid NOT NULL REFERENCES hr.employees(id) ON DELETE CASCADE,
  as_of date NOT NULL,
  periods int NOT NULL DEFAULT 0 CHECK (periods BETWEEN 0 AND 53),
  gross numeric(14,2) NOT NULL DEFAULT 0 CHECK (gross >= 0),
  tax numeric(14,2) NOT NULL DEFAULT 0,
  social numeric(14,2) NOT NULL DEFAULT 0 CHECK (social >= 0),
  note text CHECK (length(note) <= 200),
  created_by uuid DEFAULT auth.uid(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (employee_id, as_of)
);
ALTER TABLE hr.payroll_openings ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON hr.payroll_openings FROM public, anon, authenticated;

CREATE OR REPLACE FUNCTION hr.payroll_ytd(p_employee uuid, p_from date, p_before date)
RETURNS TABLE(gross numeric, tax numeric, social numeric, periods int)
LANGUAGE sql STABLE SET search_path = '' AS $$
  SELECT sum(g), sum(t), sum(s), sum(n)::int FROM (
    SELECT coalesce(sum(l.gross), 0) g, coalesce(sum(l.income_tax), 0) t, coalesce(sum(l.employee_contributions), 0) s, count(*) n
    FROM hr.pay_lines l JOIN hr.pay_runs r ON r.id = l.run_id
    WHERE l.employee_id = p_employee AND r.status IN ('approved', 'paid')
      AND r.period_end >= p_from AND r.period_start < p_before
    UNION ALL
    SELECT coalesce(sum(o.gross), 0), coalesce(sum(o.tax), 0), coalesce(sum(o.social), 0), coalesce(sum(o.periods), 0)
    FROM hr.payroll_openings o
    WHERE o.employee_id = p_employee AND o.as_of >= p_from AND o.as_of < p_before) x $$;

CREATE OR REPLACE FUNCTION hr.save_payroll_opening(p_tenant uuid, p_employee uuid, p_data jsonb)
RETURNS json LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_as_of date; v_periods int; v_gross numeric; v_tax numeric; v_social numeric; n text;
BEGIN
  PERFORM hr.require_payroll(p_tenant);
  IF NOT EXISTS (SELECT 1 FROM hr.employees WHERE id = p_employee AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Employee not found'; END IF;
  BEGIN
    v_as_of := (p_data->>'as_of')::date;
  EXCEPTION WHEN others THEN RAISE EXCEPTION 'Enter the last day your previous payroll covered';
  END;
  IF v_as_of IS NULL THEN RAISE EXCEPTION 'Enter the last day your previous payroll covered'; END IF;
  IF v_as_of > current_date THEN RAISE EXCEPTION 'The date can''t be in the future'; END IF;
  FOREACH n IN ARRAY ARRAY['gross', 'tax', 'social'] LOOP
    IF nullif(p_data->>n, '') IS NOT NULL AND ((p_data->>n) !~ '^-?\d+(\.\d{1,2})?$' OR abs((p_data->>n)::numeric) >= 1e12) THEN
      RAISE EXCEPTION 'Amounts are numbers with up to 2 decimals';
    END IF;
  END LOOP;
  v_gross := coalesce(nullif(p_data->>'gross', '')::numeric, 0);
  v_tax := coalesce(nullif(p_data->>'tax', '')::numeric, 0);
  v_social := coalesce(nullif(p_data->>'social', '')::numeric, 0);
  v_periods := coalesce(nullif(p_data->>'periods', '')::int, 0);
  IF v_gross < 0 OR v_social < 0 THEN RAISE EXCEPTION 'Pay and contributions can''t be negative'; END IF;
  IF v_periods < 0 OR v_periods > 53 THEN RAISE EXCEPTION 'Pay periods must be from 0 to 53'; END IF;
  IF v_gross = 0 AND v_tax = 0 AND v_social = 0 AND v_periods = 0 THEN
    DELETE FROM hr.payroll_openings WHERE employee_id = p_employee AND tenant_id = p_tenant AND as_of = v_as_of;
    RETURN json_build_object('removed', true);
  END IF;
  INSERT INTO hr.payroll_openings (tenant_id, employee_id, as_of, periods, gross, tax, social, note)
    VALUES (p_tenant, p_employee, v_as_of, v_periods, v_gross, v_tax, v_social, nullif(btrim(p_data->>'note'), ''))
    ON CONFLICT (employee_id, as_of) DO UPDATE SET periods = EXCLUDED.periods, gross = EXCLUDED.gross, tax = EXCLUDED.tax,
      social = EXCLUDED.social, note = EXCLUDED.note, updated_at = now();
  RETURN (SELECT row_to_json(o) FROM hr.payroll_openings o WHERE employee_id = p_employee AND as_of = v_as_of);
END $$;
REVOKE ALL ON FUNCTION hr.save_payroll_opening(uuid, uuid, jsonb) FROM public, anon;
GRANT EXECUTE ON FUNCTION hr.save_payroll_opening(uuid, uuid, jsonb) TO authenticated;

-- The payroll screen sees each person's openings
DO $do$
DECLARE d text := pg_get_functiondef('hr.payroll_setup'::regproc); n2 text;
BEGIN
  IF position('payroll_openings' IN d) = 0 THEN
    n2 := replace(d, $q$'profile', CASE WHEN f.employee_id IS NOT NULL THEN row_to_json(f) END)$q$,
      $q$'profile', CASE WHEN f.employee_id IS NOT NULL THEN row_to_json(f) END,
        'openings', (SELECT coalesce(json_agg(json_build_object('as_of', o.as_of, 'periods', o.periods, 'gross', o.gross, 'tax', o.tax, 'social', o.social, 'note', o.note) ORDER BY o.as_of DESC), '[]'::json)
                     FROM hr.payroll_openings o WHERE o.employee_id = e.id))$q$);
    IF n2 = d THEN RAISE EXCEPTION '1140: payroll_setup patch did not apply'; END IF;
    EXECUTE n2;
  END IF;
END
$do$;

-- End to end, rolled back: UK employee moving to Get-ly in May after April on the old payroll (3,000 pay, 390.20 tax),
-- now 6,000 a month -> May tax 1,114.20 (cumulative), not 1,352.40 (which assumes April was 6,000 too)
DO $check$
DECLARE t uuid := (SELECT id FROM public.tenants ORDER BY created_at LIMIT 1); v_pack uuid; v_emp uuid; r jsonb; ok boolean := false;
BEGIN
  BEGIN
    INSERT INTO hr.rule_packs (tenant_id, country, name, currency, params) VALUES (t, 'GB', 'zz opening test', 'GBP', hr.rule_params_for('GB')) RETURNING id INTO v_pack;
    INSERT INTO hr.employees (tenant_id, employee_number, first_name, last_name, start_date) VALUES (t, 1999999933, 'Opening', 'Test', '2026-04-06') RETURNING id INTO v_emp;
    INSERT INTO hr.payroll_profiles (employee_id, tenant_id, rule_pack_id, basic_monthly) VALUES (v_emp, t, v_pack, 6000);
    r := hr.rule_calc(t, v_emp, '2026-05-01', '2026-05-31', 'salary', NULL, NULL, 0, 0);
    IF (r->>'income_tax')::numeric <> 1352.40 THEN RAISE EXCEPTION '1140: without an opening May gives %', r->>'income_tax'; END IF;
    INSERT INTO hr.payroll_openings (tenant_id, employee_id, as_of, periods, gross, tax, social) VALUES (t, v_emp, '2026-04-30', 1, 3000, 390.20, 0);
    r := hr.rule_calc(t, v_emp, '2026-05-01', '2026-05-31', 'salary', NULL, NULL, 0, 0);
    IF (r->>'income_tax')::numeric <> 1114.20 THEN RAISE EXCEPTION '1140: with the opening May gives %', r->>'income_tax'; END IF;
    -- An opening for an earlier tax year does not count (as of 31 March 2026 is the 2025/26 year)
    INSERT INTO hr.payroll_openings (tenant_id, employee_id, as_of, periods, gross, tax, social) VALUES (t, v_emp, '2026-03-31', 12, 99999, 99999, 0);
    r := hr.rule_calc(t, v_emp, '2026-05-01', '2026-05-31', 'salary', NULL, NULL, 0, 0);
    IF (r->>'income_tax')::numeric <> 1114.20 THEN RAISE EXCEPTION '1140: last year''s opening was counted: %', r->>'income_tax'; END IF;
    ok := true;
    RAISE EXCEPTION 'opening_rollback';
  EXCEPTION WHEN raise_exception THEN
    IF sqlerrm <> 'opening_rollback' THEN RAISE; END IF;
  END;
  IF NOT ok THEN RAISE EXCEPTION '1140: checks did not finish'; END IF;
END
$check$;
