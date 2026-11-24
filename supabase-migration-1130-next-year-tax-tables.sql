-- 1130: Next year's payroll figures, loaded ahead and switched over on their start date.
--   hr.income_tax_next (country, valid_from, valid_to, tax_year, params, sources, checked_on)
--       next year's row for a country, loaded as soon as the authority publishes it
--   hr.promote_tax_tables(day)  for every next row starting on or before that day: makes it the current row, then
--       moves each company pack that still matches Get-ly's old figures onto the new ones (old copy kept in
--       prev_params, params_from = start date). Packs the company edited are left alone; they show "newer figures".
--   hr.rule_packs.params_from    pay periods starting before this date keep using prev_params, so a December payslip
--       worked out in January still uses December's figures
--   cron job promote-tax-tables  daily at 00:15 UTC
--   sysadmin.tax_table_status    no longer warns about a country whose next year is already loaded
--   A manual refresh (1128) applies to every period (params_from cleared).

CREATE TABLE IF NOT EXISTS hr.income_tax_next (
  country text PRIMARY KEY,
  valid_from date NOT NULL,
  valid_to date NOT NULL,
  tax_year text NOT NULL,
  params jsonb NOT NULL,
  sources text[] NOT NULL DEFAULT '{}',
  checked_on date NOT NULL DEFAULT current_date,
  created_at timestamptz NOT NULL DEFAULT now(),
  CHECK (valid_to > valid_from)
);
ALTER TABLE hr.income_tax_next ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON hr.income_tax_next FROM public, anon, authenticated;

ALTER TABLE hr.rule_packs ADD COLUMN IF NOT EXISTS params_from date;

CREATE OR REPLACE FUNCTION hr.promote_tax_tables(p_day date DEFAULT current_date)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE n hr.income_tax_next; old_latest jsonb; new_latest jsonb; moved int; done jsonb := '[]'::jsonb;
BEGIN
  FOR n IN SELECT * FROM hr.income_tax_next WHERE valid_from <= p_day ORDER BY country FOR UPDATE LOOP
    old_latest := hr.rule_params_for(n.country);
    INSERT INTO hr.income_tax_tables (country, tax_year, params, sources, checked_on, valid_to)
      VALUES (n.country, n.tax_year, n.params, n.sources, n.checked_on, n.valid_to)
      ON CONFLICT (country) DO UPDATE SET tax_year = EXCLUDED.tax_year, params = EXCLUDED.params, sources = EXCLUDED.sources,
        checked_on = EXCLUDED.checked_on, valid_to = EXCLUDED.valid_to, updated_at = now();
    new_latest := hr.rule_params_for(n.country);
    UPDATE hr.rule_packs SET prev_params = params, params = new_latest, params_from = n.valid_from, refreshed_at = now(),
        updated_at = now(), checked_on = NULL, checked_by = NULL
      WHERE country = n.country AND old_latest IS NOT NULL AND hr.rule_params_core(params) IS NOT DISTINCT FROM hr.rule_params_core(old_latest);
    GET DIAGNOSTICS moved = ROW_COUNT;
    DELETE FROM hr.income_tax_next WHERE country = n.country;
    done := done || jsonb_build_object('country', n.country, 'tax_year', n.tax_year, 'from', n.valid_from, 'packs_moved', moved);
  END LOOP;
  RETURN done;
END $$;
REVOKE ALL ON FUNCTION hr.promote_tax_tables(date) FROM public, anon, authenticated;

-- Payslips for periods before the switch-over keep the old figures
DO $do$
DECLARE d text := pg_get_functiondef('hr.rule_calc'::regproc); n2 text;
BEGIN
  IF position('params_from' IN d) = 0 THEN
    n2 := replace(d, $q$  k := pack.params;$q$,
      $q$  k := CASE WHEN pack.prev_params IS NOT NULL AND pack.params_from IS NOT NULL AND p_start < pack.params_from THEN pack.prev_params ELSE pack.params END;$q$);
    IF n2 = d THEN RAISE EXCEPTION '1130: rule_calc patch did not apply'; END IF;
    EXECUTE n2;
  END IF;
END
$do$;

-- A manual refresh or undo applies to every period
DO $do$
DECLARE d text; n2 text;
BEGIN
  d := pg_get_functiondef('hr.refresh_rule_pack(uuid,uuid)'::regprocedure);
  IF position('params_from' IN d) = 0 THEN
    n2 := replace(d, $q$refreshed_at = now(), updated_at = now(),$q$, $q$refreshed_at = now(), params_from = NULL, updated_at = now(),$q$);
    IF n2 = d THEN RAISE EXCEPTION '1130: refresh_rule_pack patch did not apply'; END IF;
    EXECUTE n2;
  END IF;
  d := pg_get_functiondef('hr.undo_rule_pack_refresh(uuid,uuid)'::regprocedure);
  IF position('params_from' IN d) = 0 THEN
    n2 := replace(d, $q$refreshed_at = NULL, updated_at = now(),$q$, $q$refreshed_at = NULL, params_from = NULL, updated_at = now(),$q$);
    IF n2 = d THEN RAISE EXCEPTION '1130: undo_rule_pack_refresh patch did not apply'; END IF;
    EXECUTE n2;
  END IF;
END
$do$;

-- Warnings skip countries whose next year is already loaded
CREATE OR REPLACE FUNCTION sysadmin.tax_table_status(p_days int DEFAULT 60)
RETURNS jsonb LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT coalesce(jsonb_agg(jsonb_build_object('country', c, 'tax_year', y, 'ends_on', e,
      'state', CASE WHEN e IS NULL THEN 'no_end_date' WHEN e < current_date THEN 'ended' ELSE 'ending_soon' END,
      'days_left', e - current_date) ORDER BY e NULLS FIRST, c), '[]'::jsonb)
  FROM (SELECT country c, tax_year y, valid_to e FROM hr.income_tax_tables
        UNION ALL SELECT 'GB', 'Tax year 2026/27 (built in)', hr.tax_year_end('GB')
        UNION ALL SELECT 'US', 'Calendar year 2026 (built in)', hr.tax_year_end('US')) x
  WHERE (e IS NULL OR e < current_date + p_days)
    AND NOT EXISTS (SELECT 1 FROM hr.income_tax_next n WHERE n.country = x.c) $$;
REVOKE ALL ON FUNCTION sysadmin.tax_table_status(int) FROM public, anon, authenticated;

-- Platform admins see what is loaded for next year too
CREATE OR REPLACE FUNCTION public.platform_tax_tables()
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  IF NOT coalesce(public.am_platform_admin(), false) THEN
    RAISE EXCEPTION 'Platform admins only' USING ERRCODE = '42501';
  END IF;
  RETURN jsonb_build_object('soon_days', 60, 'tables', sysadmin.tax_table_status(60),
    'next', (SELECT coalesce(jsonb_agg(jsonb_build_object('country', country, 'tax_year', tax_year, 'from', valid_from) ORDER BY valid_from, country), '[]'::jsonb) FROM hr.income_tax_next),
    'all', (SELECT jsonb_agg(jsonb_build_object('country', country, 'tax_year', tax_year, 'ends_on', valid_to) ORDER BY valid_to, country) FROM hr.income_tax_tables));
END $$;
REVOKE ALL ON FUNCTION public.platform_tax_tables() FROM public, anon;
GRANT EXECUTE ON FUNCTION public.platform_tax_tables() TO authenticated;

SELECT cron.schedule('promote-tax-tables', '15 0 * * *', $$SELECT hr.promote_tax_tables()$$);

-- Check the switch-over end to end, rolled back
DO $check$
DECLARE t uuid := (SELECT id FROM public.tenants ORDER BY created_at LIMIT 1); v_same uuid; v_edited uuid; v_emp uuid; r jsonb; res jsonb; ok boolean := false;
BEGIN
  BEGIN
    -- Two Poland packs: one as Get-ly gave it, one the company edited
    INSERT INTO hr.rule_packs (tenant_id, country, name, currency, params) VALUES (t, 'PL', 'zz next same', 'PLN', hr.rule_params_for('PL')) RETURNING id INTO v_same;
    INSERT INTO hr.rule_packs (tenant_id, country, name, currency, params) VALUES (t, 'PL', 'zz next edited', 'PLN', jsonb_set(hr.rule_params_for('PL'), '{income_tax,credit}', '1000')) RETURNING id INTO v_edited;
    -- Next year: tax-reducing amount 4,000 instead of 3,600, from 1 January 2027
    INSERT INTO hr.income_tax_next (country, valid_from, valid_to, tax_year, params)
      SELECT 'PL', date '2027-01-01', date '2027-12-31', 'Calendar year 2027 (test)', jsonb_set(params, '{credit}', '4000') FROM hr.income_tax_tables WHERE country = 'PL';
    res := hr.promote_tax_tables(date '2027-01-01');
    IF (res->0->>'packs_moved')::int < 1 THEN RAISE EXCEPTION '1130: no pack moved: %', res; END IF;
    IF (SELECT (params #>> '{income_tax,credit}')::numeric FROM hr.rule_packs WHERE id = v_same) <> 4000
       OR (SELECT params_from FROM hr.rule_packs WHERE id = v_same) <> date '2027-01-01' THEN RAISE EXCEPTION '1130: matching pack not moved'; END IF;
    IF (SELECT (params #>> '{income_tax,credit}')::numeric FROM hr.rule_packs WHERE id = v_edited) <> 1000 THEN RAISE EXCEPTION '1130: edited pack was changed'; END IF;
    IF NOT (hr.rule_pack_latest('PL', (SELECT params FROM hr.rule_packs WHERE id = v_edited))->>'differs')::boolean THEN RAISE EXCEPTION '1130: edited pack not flagged'; END IF;
    IF EXISTS (SELECT 1 FROM hr.income_tax_next WHERE country = 'PL') OR (SELECT valid_to FROM hr.income_tax_tables WHERE country = 'PL') <> date '2027-12-31' THEN
      RAISE EXCEPTION '1130: next row not promoted'; END IF;
    -- A December 2026 payslip keeps the old amount; January 2027 uses the new one (100,000 a year: 6,394.80 vs 5,994.80)
    INSERT INTO hr.employees (tenant_id, employee_number, first_name, last_name, start_date) VALUES (t, 1999999990, 'Next', 'Year', '2026-01-01') RETURNING id INTO v_emp;
    INSERT INTO hr.payroll_profiles (employee_id, tenant_id, rule_pack_id, basic_monthly) VALUES (v_emp, t, v_same, 8333.33);
    r := hr.rule_calc(t, v_emp, '2026-12-01', '2026-12-31', 'salary', NULL, NULL, 0, 0);
    IF abs((r->>'income_tax')::numeric - 532.90) > 0.10 THEN RAISE EXCEPTION '1130: December uses % not the old figures', r->>'income_tax'; END IF;
    r := hr.rule_calc(t, v_emp, '2027-01-01', '2027-01-31', 'salary', NULL, NULL, 0, 0);
    IF abs((r->>'income_tax')::numeric - 499.57) > 0.10 THEN RAISE EXCEPTION '1130: January uses % not the new figures', r->>'income_tax'; END IF;
    ok := true;
    RAISE EXCEPTION 'next_year_rollback';
  EXCEPTION WHEN raise_exception THEN
    IF sqlerrm <> 'next_year_rollback' THEN RAISE; END IF;
  END;
  IF NOT ok THEN RAISE EXCEPTION '1130: checks did not finish'; END IF;
END
$check$;
