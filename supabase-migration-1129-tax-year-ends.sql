-- 1129: Know when each tax table's year ends, so figures don't go stale quietly.
--   hr.income_tax_tables.valid_to    last day of the tax year the figures are for
--   hr.tax_year_end(country)         that date; built-in GB (5 April 2027) and US (31 December 2026) too
--   hr.rule_pack_latest              adds ends_on and year_ended, so the payroll screen can say a pack's year is over
--   sysadmin.tax_table_status(days)  every table that has ended or ends within the given days (or has no end date)
--   public.platform_tax_tables()     the same for platform admins (Go-live page)
--   public.report_tests_gate         now also returns warnings (tables ending within 60 days); they don't block a deploy

ALTER TABLE hr.income_tax_tables ADD COLUMN IF NOT EXISTS valid_to date;

UPDATE hr.income_tax_tables t SET valid_to = v.d FROM (VALUES
  ('AU', date '2027-06-30'), ('BD', '2027-06-30'), ('PK', '2027-06-30'),
  ('HK', '2027-03-31'), ('IN', '2027-03-31'), ('LK', '2027-03-31'), ('NZ', '2027-03-31'),
  ('ZA', '2027-02-28'),
  ('BR', '2026-12-31'), ('CN', '2026-12-31'), ('EG', '2026-12-31'), ('ES', '2026-12-31'), ('GH', '2026-12-31'),
  ('ID', '2026-12-31'), ('IE', '2026-12-31'), ('JO', '2026-12-31'), ('KE', '2026-12-31'), ('MA', '2026-12-31'),
  ('MX', '2026-12-31'), ('MY', '2026-12-31'), ('NG', '2026-12-31'), ('NL', '2026-12-31'), ('PH', '2026-12-31'),
  ('PL', '2026-12-31'), ('RW', '2026-12-31'), ('SG', '2026-12-31'), ('TH', '2026-12-31'), ('TR', '2026-12-31'),
  ('VN', '2026-12-31')) v(c, d)
WHERE t.country = v.c;

CREATE OR REPLACE FUNCTION hr.tax_year_end(p_country text)
RETURNS date LANGUAGE sql STABLE SET search_path = '' AS $$
  SELECT coalesce((SELECT valid_to FROM hr.income_tax_tables WHERE country = upper(p_country)),
    CASE upper(p_country) WHEN 'GB' THEN date '2027-04-05' WHEN 'US' THEN date '2026-12-31' END) $$;

-- A pack's status gains the year end (patching the 1128 function)
DO $do$
DECLARE d text := pg_get_functiondef('hr.rule_pack_latest(text,jsonb)'::regprocedure); n2 text;
BEGIN
  IF position('year_ended' IN d) = 0 THEN
    n2 := replace(d, $q$  RETURN jsonb_build_object('differs', true, 'available', true, 'changed', changed,
    'current_year', p_params #>> '{income_tax,tax_year}', 'latest_year', latest #>> '{income_tax,tax_year}');$q$,
      $q$  RETURN jsonb_build_object('differs', true, 'available', true, 'changed', changed,
    'current_year', p_params #>> '{income_tax,tax_year}', 'latest_year', latest #>> '{income_tax,tax_year}',
    'ends_on', hr.tax_year_end(p_country), 'year_ended', coalesce(hr.tax_year_end(p_country) < current_date, false));$q$);
    n2 := replace(n2, $q$    RETURN jsonb_build_object('differs', false, 'available', true, 'latest_year', latest #>> '{income_tax,tax_year}');$q$,
      $q$    RETURN jsonb_build_object('differs', false, 'available', true, 'latest_year', latest #>> '{income_tax,tax_year}',
      'ends_on', hr.tax_year_end(p_country), 'year_ended', coalesce(hr.tax_year_end(p_country) < current_date, false));$q$);
    IF position('year_ended' IN n2) = 0 OR (length(n2) - length(replace(n2, 'year_ended', ''))) / length('year_ended') < 2 THEN
      RAISE EXCEPTION '1129: rule_pack_latest patch did not apply'; END IF;
    EXECUTE n2;
  END IF;
END
$do$;

CREATE OR REPLACE FUNCTION sysadmin.tax_table_status(p_days int DEFAULT 60)
RETURNS jsonb LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT coalesce(jsonb_agg(jsonb_build_object('country', c, 'tax_year', y, 'ends_on', e,
      'state', CASE WHEN e IS NULL THEN 'no_end_date' WHEN e < current_date THEN 'ended' ELSE 'ending_soon' END,
      'days_left', e - current_date) ORDER BY e NULLS FIRST, c), '[]'::jsonb)
  FROM (SELECT country c, tax_year y, valid_to e FROM hr.income_tax_tables
        UNION ALL SELECT 'GB', 'Tax year 2026/27 (built in)', hr.tax_year_end('GB')
        UNION ALL SELECT 'US', 'Calendar year 2026 (built in)', hr.tax_year_end('US')) x
  WHERE e IS NULL OR e < current_date + p_days $$;
REVOKE ALL ON FUNCTION sysadmin.tax_table_status(int) FROM public, anon, authenticated;

CREATE OR REPLACE FUNCTION public.platform_tax_tables()
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  IF NOT coalesce(public.am_platform_admin(), false) THEN
    RAISE EXCEPTION 'Platform admins only' USING ERRCODE = '42501';
  END IF;
  RETURN jsonb_build_object('soon_days', 60, 'tables', sysadmin.tax_table_status(60),
    'all', (SELECT jsonb_agg(jsonb_build_object('country', country, 'tax_year', tax_year, 'ends_on', valid_to) ORDER BY valid_to, country) FROM hr.income_tax_tables));
END $$;
REVOKE ALL ON FUNCTION public.platform_tax_tables() FROM public, anon;
GRANT EXECUTE ON FUNCTION public.platform_tax_tables() TO authenticated;

-- Deploy gate: warnings ride along with the results, never blocking
CREATE OR REPLACE FUNCTION public.report_tests_gate(p_key text DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE a jsonb; b jsonb;
BEGIN
  IF coalesce(auth.role(), '') <> 'service_role' AND NOT EXISTS (
       SELECT 1 FROM sysadmin.deploy_gate_keys WHERE key_hash = encode(extensions.digest(coalesce(p_key, ''), 'sha256'), 'hex')) THEN
    RAISE EXCEPTION 'Not allowed: a deploy gate key is needed' USING ERRCODE = '42501';
  END IF;
  PERFORM pg_advisory_xact_lock(hashtext('report_tests_gate'));
  a := sysadmin.report_tests(25);
  b := sysadmin.payroll_tests();
  RETURN jsonb_build_object('ok', (a->>'ok')::boolean AND (b->>'ok')::boolean,
    'passed', (a->>'passed')::int + (b->>'passed')::int, 'failed', (a->>'failed')::int + (b->>'failed')::int,
    'companies', a->'companies', 'countries', b->'countries', 'failures', (a->'failures') || (b->'failures'),
    'warnings', sysadmin.tax_table_status(60));
END $$;
REVOKE ALL ON FUNCTION public.report_tests_gate(text) FROM public;
GRANT EXECUTE ON FUNCTION public.report_tests_gate(text) TO anon, authenticated;

DO $check$
DECLARE s jsonb;
BEGIN
  IF EXISTS (SELECT 1 FROM hr.income_tax_tables WHERE valid_to IS NULL) THEN
    RAISE EXCEPTION '1129: tables without an end date: %', (SELECT string_agg(country, ', ') FROM hr.income_tax_tables WHERE valid_to IS NULL); END IF;
  IF hr.tax_year_end('AU') <> '2027-06-30' OR hr.tax_year_end('gb') <> '2027-04-05' OR hr.tax_year_end('SA') IS NOT NULL THEN
    RAISE EXCEPTION '1129: year ends wrong'; END IF;
  -- On 22 Nov 2026, the 60-day window holds the calendar-year tables (ending 31 Dec) and US; not AU, IN, GB
  s := sysadmin.tax_table_status(60);
  IF current_date < date '2026-12-31' AND (NOT EXISTS (SELECT 1 FROM jsonb_array_elements(s) x WHERE x->>'country' = 'PL')
     OR EXISTS (SELECT 1 FROM jsonb_array_elements(s) x WHERE x->>'country' IN ('AU', 'GB'))) THEN
    RAISE EXCEPTION '1129: status window wrong: %', s; END IF;
  IF (hr.rule_pack_latest('PL', hr.rule_params_for('PL'))->>'ends_on')::date <> '2026-12-31' THEN RAISE EXCEPTION '1129: pack status lacks ends_on'; END IF;
END
$check$;
