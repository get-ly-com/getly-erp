-- 1138: Indonesia withholds monthly with the official TER rates (PP 58/2023), December recomputes the year (PMK 168/2023).
-- Tables transcribed row by row from the official Lampiran PP 58/2023 page images (pajak.go.id, 15 pages), 22 Nov 2026:
--   Category A (TK/0, TK/1, K/0): 44 rows, 0% up to 5,400,000 ... 34% above 1,400,000,000
--   Category B (TK/2, TK/3, K/1, K/2): 40 rows, 0% up to 6,200,000 ... 34% above 1,405,000,000
--   Category C (K/3): 41 rows, 0% up to 6,600,000 ... 34% above 1,419,000,000
-- Row counts and top rates match DJP's own description (pajak.go.id node 104331).
-- PMK 168/2023 worked examples (category A): 30,080,000 x 13% = 3,910,400; 35,080,000 x 14% = 4,911,200;
--   50,080,000 x 18% = 9,014,400; 15,500,000 x 7% = 1,085,000; December for Tuan A (K/0, gross for the year
--   450,960,000, job expense 6,000,000, own pension 1,200,000, zakat 2,400,000): tax 64,715,000 less 50,120,000
--   withheld = 14,595,000.
-- Payslips: January-November tax = gross pay x TER rate for the category (rounded down to the rupiah). December
--   = the year's tax on actual pay (approved and paid runs this year plus December) less tax already withheld; it can
--   be negative (refund to the employee), as the regulation provides.
-- Status question (PTKP): TK/0 54,000,000; each dependant (max 3) and being married adds 4,500,000; it also sets the
--   TER category.

CREATE OR REPLACE FUNCTION hr.ter_rate(p_rows jsonb, p_gross numeric)
RETURNS numeric LANGUAGE sql IMMUTABLE SET search_path = '' AS $$
  SELECT (x->>1)::numeric FROM jsonb_array_elements(p_rows) x
  WHERE x->>0 IS NULL OR p_gross <= (x->>0)::numeric
  ORDER BY coalesce((x->>0)::numeric, 1e18) LIMIT 1 $$;

DO $do$
DECLARE ter jsonb := jsonb_build_object(
  'A', '[[5400000,0],[5650000,0.25],[5950000,0.5],[6300000,0.75],[6750000,1],[7500000,1.25],[8550000,1.5],[9650000,1.75],[10050000,2],[10350000,2.25],[10700000,2.5],[11050000,3],[11600000,3.5],[12500000,4],[13750000,5],[15100000,6],[16950000,7],[19750000,8],[24150000,9],[26450000,10],[28000000,11],[30050000,12],[32400000,13],[35400000,14],[39100000,15],[43850000,16],[47800000,17],[51400000,18],[56300000,19],[62200000,20],[68600000,21],[77500000,22],[89000000,23],[103000000,24],[125000000,25],[157000000,26],[206000000,27],[337000000,28],[454000000,29],[550000000,30],[695000000,31],[910000000,32],[1400000000,33],[null,34]]'::jsonb,
  'B', '[[6200000,0],[6500000,0.25],[6850000,0.5],[7300000,0.75],[9200000,1],[10750000,1.5],[11250000,2],[11600000,2.5],[12600000,3],[13600000,4],[14950000,5],[16400000,6],[18450000,7],[21850000,8],[26000000,9],[27700000,10],[29350000,11],[31450000,12],[33950000,13],[37100000,14],[41100000,15],[45800000,16],[49500000,17],[53800000,18],[58500000,19],[64000000,20],[71000000,21],[80000000,22],[93000000,23],[109000000,24],[129000000,25],[163000000,26],[211000000,27],[374000000,28],[459000000,29],[555000000,30],[704000000,31],[957000000,32],[1405000000,33],[null,34]]'::jsonb,
  'C', '[[6600000,0],[6950000,0.25],[7350000,0.5],[7800000,0.75],[8850000,1],[9800000,1.25],[10950000,1.5],[11200000,1.75],[12050000,2],[12950000,3],[14150000,4],[15550000,5],[17050000,6],[19500000,7],[22700000,8],[26600000,9],[28100000,10],[30100000,11],[32600000,12],[35400000,13],[38900000,14],[43000000,15],[47400000,16],[51200000,17],[55800000,18],[60400000,19],[66700000,20],[74500000,21],[83200000,22],[95600000,23],[110000000,24],[134000000,25],[169000000,26],[221000000,27],[390000000,28],[463000000,29],[561000000,30],[709000000,31],[965000000,32],[1419000000,33],[null,34]]'::jsonb);
  opts jsonb := '[{"key":"status","type":"choice","label":"PTKP status (tax status)","default":"TK/0",
     "choices":[["TK/0","TK/0: single, no dependants"],["TK/1","TK/1: single, 1 dependant"],["TK/2","TK/2: single, 2 dependants"],["TK/3","TK/3: single, 3 dependants"],
                ["K/0","K/0: married, no dependants"],["K/1","K/1: married, 1 dependant"],["K/2","K/2: married, 2 dependants"],["K/3","K/3: married, 3 dependants"]],
     "patches":{"TK/0":{"allowance":54000000,"ter_category":"A"},"TK/1":{"allowance":58500000,"ter_category":"A"},"TK/2":{"allowance":63000000,"ter_category":"B"},
                "TK/3":{"allowance":67500000,"ter_category":"B"},"K/0":{"allowance":58500000,"ter_category":"A"},"K/1":{"allowance":63000000,"ter_category":"B"},
                "K/2":{"allowance":67500000,"ter_category":"B"},"K/3":{"allowance":72000000,"ter_category":"C"}}}]'::jsonb;
BEGIN
  IF jsonb_array_length(ter->'A') <> 44 OR jsonb_array_length(ter->'B') <> 40 OR jsonb_array_length(ter->'C') <> 41 THEN
    RAISE EXCEPTION '1138: TER row counts wrong'; END IF;
  UPDATE hr.income_tax_tables SET params = params || jsonb_build_object('ter', ter, 'ter_category', 'A', 'options', opts),
    sources = array_append(sources, 'https://pajak.go.id/sites/default/files/lampiran/Lampiran%20PP58TAHUN2023.pdf'), updated_at = now()
    WHERE country = 'ID';
  UPDATE hr.income_tax_tables SET params = jsonb_set(params, '{basis}', to_jsonb(regexp_replace(params->>'basis',
      ' Note: employers must withhold each month at the PP 58/2023 TER rate.*$',
      ' Withheld each month at the PP 58/2023 TER rate for the PTKP category (gross pay x rate); December recomputes the year on actual pay and refunds or collects the difference (PMK 168/2023).'))),
    updated_at = now() WHERE country = 'ID';
  UPDATE hr.income_tax_next SET params = params || jsonb_build_object('ter', ter, 'ter_category', 'A', 'options', opts,
      'basis', (SELECT params->'basis' FROM hr.income_tax_tables WHERE country = 'ID'))
    WHERE country = 'ID';
END
$do$;

-- Payslips use TER when the pack carries the tables
DO $do$
DECLARE d text := pg_get_functiondef('hr.rule_calc'::regproc); n2 text;
BEGIN
  IF position('ter_rate' IN d) = 0 THEN
    n2 := replace(d, $q$      IF jsonb_typeof(hr.apply_tax_options(pack.country, k->'income_tax', prof.tax_options)->'ato_scale') = 'array' THEN$q$,
      $q$      IF jsonb_typeof(hr.apply_tax_options(pack.country, k->'income_tax', prof.tax_options)->'ter') = 'object' THEN
        DECLARE
          tp jsonb := hr.apply_tax_options(pack.country, k->'income_tax', prof.tax_options);
          t_cat text := coalesce(hr.apply_tax_options(pack.country, k->'income_tax', prof.tax_options)->>'ter_category', 'A');
          t_gross numeric; t_tax numeric; t_month numeric;
        BEGIN
          IF extract(month FROM p_start) < 12 THEN
            t_month := floor(gross * coalesce(hr.ter_rate(tp->'ter'->t_cat, gross), 0) / 100);
          ELSE
            SELECT coalesce(sum(l.gross), 0), coalesce(sum(l.income_tax), 0) INTO t_gross, t_tax
              FROM hr.pay_lines l JOIN hr.pay_runs r ON r.id = l.run_id
              WHERE l.employee_id = p_employee AND r.status IN ('approved', 'paid') AND r.period_start < p_start
                AND date_trunc('year', r.period_start) = date_trunc('year', p_start);
            t_month := round((hr.generic_income_tax(tp || jsonb_build_object('_social', si_emp), t_gross + gross)->>'tax')::numeric - t_tax);
          END IF;
          gt := jsonb_build_object('tax', t_month * 12, 'surcharge', 0, 'cess', 0, 'taxable', gross * 12);
        END;
      END IF;
      IF jsonb_typeof(hr.apply_tax_options(pack.country, k->'income_tax', prof.tax_options)->'ato_scale') = 'array' THEN$q$);
    IF n2 = d THEN RAISE EXCEPTION '1138: rule_calc patch did not apply'; END IF;
    EXECUTE n2;
  END IF;
END
$do$;

-- Payroll tests: an Indonesian payslip at 30,080,000 (K/0) withholds 3,910,400 in November
DO $do$
DECLARE d text := pg_get_functiondef('sysadmin.payroll_tests()'::regprocedure); n2 text;
BEGIN
  IF position('3910400' IN d) = 0 THEN
    n2 := replace(d, $a${"c":"PL","sal":30000,"code":"si_1","want":2928.00},$a$,
      $b${"c":"PL","sal":30000,"code":"si_1","want":2928.00},
    {"c":"ID","sal":30080000,"code":"income_tax","want":3910400,"opts":{"status":"K/0"}},
    {"c":"ID","sal":15500000,"code":"income_tax","want":1085000},$b$);
    IF n2 = d THEN RAISE EXCEPTION '1138: payroll_tests patch did not apply'; END IF;
    EXECUTE n2;
  END IF;
END
$do$;

DO $check$
DECLARE t jsonb := (SELECT params FROM hr.income_tax_tables WHERE country = 'ID'); r jsonb;
BEGIN
  -- PMK 168/2023 monthly examples (category A)
  IF floor(30080000 * hr.ter_rate(t->'ter'->'A', 30080000) / 100) <> 3910400 OR floor(35080000 * hr.ter_rate(t->'ter'->'A', 35080000) / 100) <> 4911200
     OR floor(50080000 * hr.ter_rate(t->'ter'->'A', 50080000) / 100) <> 9014400 OR floor(15500000 * hr.ter_rate(t->'ter'->'A', 15500000) / 100) <> 1085000 THEN
    RAISE EXCEPTION '1138: TER examples differ'; END IF;
  -- Edges: exactly on a limit takes that row; above the top takes 34%
  IF hr.ter_rate(t->'ter'->'A', 5400000) <> 0 OR hr.ter_rate(t->'ter'->'A', 5400001) <> 0.25 OR hr.ter_rate(t->'ter'->'C', 2000000000) <> 34 THEN
    RAISE EXCEPTION '1138: TER edges wrong'; END IF;
  -- December, Tuan A (K/0): year's tax 64,715,000 (job expense 6,000,000, pension 1,200,000, zakat 2,400,000)
  r := hr.generic_income_tax(hr.apply_tax_options('ID', t - 'social_caps', '{"status":"K/0","extra_deduction":2400000}')
         || '{"_social":{"BPJS Ketenagakerjaan - JHT":1200000}}'::jsonb, 450960000);
  IF (r->>'tax')::numeric <> 64715000 THEN RAISE EXCEPTION '1138: December year tax gives %', r->>'tax'; END IF;
  IF (r->>'tax')::numeric - 50120000 <> 14595000 THEN RAISE EXCEPTION '1138: December amount wrong'; END IF;
END
$check$;
