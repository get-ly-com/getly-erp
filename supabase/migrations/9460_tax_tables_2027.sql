-- 9460: 2027 payroll tax tables for Morocco, Malaysia, the Netherlands and Turkey. They wait in hr.income_tax_next and
-- switch over by themselves on 1 January 2027 (hr.promote_tax_tables). Figures checked 23 December 2026.
--
--   MA  final. Finance Law 60-26, Bulletin officiel 7568 bis of 11 Dec 2026: art. 247-XXXXVII (2027 scale), 59-I (work
--       expenses 45%, at most 35,000), 74-I (700 per dependant, at most 4,200). The scale changes again every year to 2031.
--   NL  final. Annex to the Nieuwsbrief Loonheffingen 2027, Staatsblad 2026 484, Staatscourant 2026 43889. The second
--       labour credit step is 5,400 (the 5,500 on one Belastingdienst page does not add up to its own maximum of 5,791).
--   MY  LHDN MTD specification 2027 tells employers to use these figures. Pending: Dewan Negara, royal assent, gazette.
--   TR  minimum wage 36,521.10 net (labour ministry), 42,966.00 gross; SGK ceiling 9 x = 386,694 (EY). Pending: the brackets,
--       worked out from the 27.83% revaluation rate and the rounding rule in Income Tax Law art. mukerrer 123.
--
-- Also: Morocco 2026 gives 600 per dependant, not 500 (Finance Law 50-25, BO 7465 bis, art. 74-I, from 1 January 2026);
-- employee options (dependants, spouse) now come from the same year as the brackets, so a December payslip run after New
-- Year keeps December's rules; and the release checks know 2026 and 2027 amounts, so they still pass on 1 January.
BEGIN;

CREATE TEMP TABLE ma_was ON COMMIT DROP AS SELECT hr.rule_params_for('MA') p;
UPDATE hr.income_tax_tables SET params = replace(replace(params::text, '[500, 500, 500, 500, 500, 500, 0]', '[600, 600, 600, 600, 600, 600, 0]'), '(MAD 500 a year each', '(MAD 600 a year each')::jsonb, updated_at = now()
  WHERE country = 'MA' AND valid_to = '2026-12-31';
-- companies already using the unchanged rules hold their own copy, and must stay equal to the table to move on 1 January
UPDATE hr.rule_packs SET params = hr.rule_params_for('MA'), refreshed_at = now(), updated_at = now()
  WHERE country = 'MA' AND hr.rule_params_core(params) = (SELECT hr.rule_params_core(p) FROM ma_was);
DROP TABLE ma_was;

WITH next_year (country, tax_year, pending, sources, patch) AS (VALUES
  ('MA', 'Calendar year 2027', NULL::text, ARRAY[
     'https://www.sgg.gov.ma/BO/FR/2873/2026/BO_7568-bis_Fr.pdf',
     'https://www.upsilon-consulting.com/loi-de-finances-2027-mesures-fiscales-cles/'],
   $p${"tax_year": "Calendar year 2027 (2027 step of the Finance Law 60-26 reform)",
     "basis": "Gross pay less work expenses (45%, up to MAD 35,000 a year) and the employee's CNSS and AMO. Family charges take MAD 700 a year per dependant off the tax, up to 6.",
     "brackets": [{"from": 0, "rate": 0}, {"from": 60000, "rate": 10}, {"from": 80000, "rate": 20}, {"from": 100000, "rate": 34}, {"from": 180000, "rate": 37}],
     "expense_deduction": {"max": 35000, "pct": 45},
     "options": [{"key": "dependants", "type": "count", "label": "Dependants for the family charge reduction (MAD 700 a year each, at most 6)", "credit_steps": [700, 700, 700, 700, 700, 700, 0]}]}$p$::jsonb),
  ('NL', 'Calendar year 2027', NULL, ARRAY[
     'https://download.belastingdienst.nl/belastingdienst/docs/bijlage-nieuwsbrief-loonheffingen-2027-lh2091b71fd.pdf',
     'https://zoek.officielebekendmakingen.nl/stb-2026-484.pdf',
     'https://zoek.officielebekendmakingen.nl/stcrt-2026-43889.html',
     'https://download.belastingdienst.nl/belastingdienst/dl/rekenhulpen/loonheffing/2027/v01/pdf/wit_mnd_nl_std_20270101.pdf'],
   $p${"tax_year": "Calendar year 2027 (below state pension age, applying the payroll tax credit)",
     "basis": "Wage tax and national insurance together: 35.84% to EUR 39,337, 38.02% to 80,819 and 49.50% above, less the general tax credit (3,164, less 6.340% of income above 30,910) and the labour tax credit (up to 5,791, less 6.510% of income above 47,784). For employees below state pension age who apply the tax credit at this employer (loonheffingskorting). The official monthly table works in wage steps and whole euros a year, so it can differ by up to about EUR 0.25 a month. The expat ruling, pension contributions and the special-rate table for holiday pay and bonuses are not built in: edit them per employee.",
     "brackets": [{"from": 0, "rate": 35.84}, {"from": 39337, "rate": 38.02}, {"from": 80819, "rate": 49.5}],
     "tax_credits": [{"label": "Algemene heffingskorting", "base": 3164, "bands": [{"from": 0, "rate": 0}, {"from": 30910, "rate": -6.34}]},
       {"label": "Arbeidskorting", "base": 0, "max": 5791, "bands": [{"from": 0, "rate": 8.273}, {"from": 12438, "rate": 30.297}, {"from": 26865, "rate": 1.869}, {"from": 47784, "rate": -6.51}]}]}$p$::jsonb),
  ('MY', 'Year of assessment 2027', 'Finance Bill 2026: passed by the Dewan Rakyat on 30 November 2026; the Dewan Negara vote, royal assent and gazette are still to be confirmed. LHDN already tells employers to use these figures from January 2027.', ARRAY[
     'https://www.hasil.gov.my/wp-content/uploads/Spesifikasi-Kaedah-Pengiraan-Berkomputer-PCB-2027.pdf',
     'https://www.roedl.com/en/insights/malaysias-finance-bill-2026/'],
   $p${"tax_year": "Year of assessment 2027 (1 January to 31 December 2027)",
     "basis": "Chargeable income after individual relief (RM 12,000), EPF (relief up to RM 4,000) and SOCSO and EIS (up to RM 350). RM 400 rebate when chargeable income is RM 35,000 or less. Other reliefs the employee claims through PCB (TP1) are not built in.",
     "allowance": 12000,
     "brackets": [{"from": 0, "rate": 0}, {"from": 5000, "rate": 1}, {"from": 20000, "rate": 3}, {"from": 35000, "rate": 6}, {"from": 50000, "rate": 11}, {"from": 70000, "rate": 18}, {"from": 100000, "rate": 24}, {"from": 150000, "rate": 25}, {"from": 400000, "rate": 26}, {"from": 600000, "rate": 28}, {"from": 1000000, "rate": 30}],
     "options": [{"key": "spouse_not_working", "type": "bool", "label": "Married and the spouse has no income (spouse relief RM4,000)", "patch": {"allowance": 16000, "rebate": {"max_amount": 800, "max_income": 35000, "marginal_relief": false}}},
       {"key": "children", "type": "count", "label": "Qualifying children (count a child 18+ in higher education or a disabled child as 4, a disabled child 18+ studying as 8)", "deduction_each": 2000}]}$p$::jsonb),
  ('TR', 'Calendar year 2027', 'Wage tax brackets for 2027: the official communique usually comes out on 29 to 31 December. The limits loaded (240,000, 500,000, 1,900,000 and 6,700,000) are worked out from the 27.83% revaluation rate, not published. The minimum wage and SGK ceiling also still have to appear in the Resmi Gazete.', ARRAY[
     'https://www.resmigazete.gov.tr/eskiler/2026/11/20261124-3.htm',
     'https://www.mevzuat.gov.tr/MevzuatMetin/1.4.193.htm',
     'https://www.csgb.gov.tr/cgm/haberler/22122026/',
     'https://www.ey.com/tr_tr/insights/tax/2027-asgari-ucret'],
   $p${"tax_year": "Calendar year 2027 (wage tariff, brackets still to be published)",
     "basis": "Wage tariff on pay after the employee's SGK 14% and unemployment 1%. Withheld cumulatively over the calendar year; each month the tax on that month's slice of the minimum wage (base TRY 36,521.10) is exempt: 5,478.17 January to June, 6,260.55 July, 7,304.22 August to December, 75,650.64 for the year. Stamp tax (0.759%, minimum wage exempt) is not included.",
     "brackets": [{"from": 0, "rate": 15}, {"from": 240000, "rate": 20}, {"from": 500000, "rate": 27}, {"from": 1900000, "rate": 35}, {"from": 6700000, "rate": 40}],
     "credit": 75650.64, "mw_exemption_base": 36521.10,
     "social_caps": {"SGK 2026": {"label": "SGK 2027", "max_wage": 386694, "note": "Earnings base for 2027: TRY 42,966 to 386,694 a month. Employer incentives are not applied."}}}$p$::jsonb))
INSERT INTO hr.income_tax_next (country, valid_from, valid_to, tax_year, params, sources, checked_on, pending)
SELECT n.country, '2027-01-01', '2027-12-31', n.tax_year, t.params || n.patch, n.sources, '2026-12-23', n.pending
  FROM next_year n JOIN hr.income_tax_tables t ON t.country = n.country AND t.valid_to = '2026-12-31'
ON CONFLICT (country) DO UPDATE SET valid_from = EXCLUDED.valid_from, valid_to = EXCLUDED.valid_to, tax_year = EXCLUDED.tax_year,
  params = EXCLUDED.params, sources = EXCLUDED.sources, checked_on = EXCLUDED.checked_on, pending = EXCLUDED.pending;

-- What is still to confirm stays visible after the switch, until someone clears it (hr.income_tax_tables.pending).
ALTER TABLE hr.income_tax_tables ADD COLUMN IF NOT EXISTS pending text;
DO $do$
DECLARE d text := pg_get_functiondef('hr.promote_tax_tables'::regproc); r text[];
BEGIN
  FOREACH r SLICE 1 IN ARRAY ARRAY[
    [$o$tax_year, params, sources, checked_on, valid_to)
        VALUES (n.country, n.tax_year, n.params, n.sources, n.checked_on, n.valid_to)$o$, $n$tax_year, params, sources, checked_on, valid_to, pending)
        VALUES (n.country, n.tax_year, n.params, n.sources, n.checked_on, n.valid_to, n.pending)$n$],
    [$o$checked_on = EXCLUDED.checked_on, valid_to = EXCLUDED.valid_to, updated_at = now();$o$, $n$checked_on = EXCLUDED.checked_on, valid_to = EXCLUDED.valid_to, pending = EXCLUDED.pending, updated_at = now();$n$]] LOOP
    CONTINUE WHEN position(r[2] IN d) > 0;
    IF position(r[1] IN d) = 0 THEN RAISE EXCEPTION '9460: hr.promote_tax_tables is not as expected, near: %', left(r[1], 80); END IF;
    d := replace(d, r[1], r[2]);
  END LOOP;
  EXECUTE d;
END
$do$;
DO $do$
DECLARE d text := pg_get_functiondef('sysadmin.tax_table_status'::regproc); r text[];
BEGIN
  FOREACH r SLICE 1 IN ARRAY ARRAY[
    [$o$CASE WHEN nx.country IS NOT NULL THEN 'pending'$o$, $n$CASE WHEN nx.country IS NOT NULL OR now_pending IS NOT NULL THEN 'pending'$n$],
    [$o$'pending', nx.pending,$o$, $n$'pending', coalesce(nx.pending, now_pending),$n$],
    [$o$valid_to e FROM hr.income_tax_tables
$o$, $n$valid_to e, pending now_pending FROM hr.income_tax_tables
$n$],
    [$o$hr.tax_year_end('GB')
$o$, $n$hr.tax_year_end('GB'), NULL
$n$],
    [$o$hr.tax_year_end('US')) x$o$, $n$hr.tax_year_end('US'), NULL) x$n$],
    [$o$WHERE (e IS NULL OR e < current_date + p_days)
    AND NOT EXISTS (SELECT 1 FROM hr.income_tax_next n WHERE n.country = x.c AND n.pending IS NULL)$o$, $n$WHERE now_pending IS NOT NULL OR (e IS NULL OR e < current_date + p_days)
    AND NOT EXISTS (SELECT 1 FROM hr.income_tax_next n WHERE n.country = x.c AND n.pending IS NULL)$n$]] LOOP
    CONTINUE WHEN position(r[2] IN d) > 0;
    IF position(r[1] IN d) = 0 THEN RAISE EXCEPTION '9460: sysadmin.tax_table_status is not as expected, near: %', left(r[1], 80); END IF;
    d := replace(d, r[1], r[2]);
  END LOOP;
  EXECUTE d;
END
$do$;

-- Options belong to the same rules as the brackets.
DO $do$
DECLARE d text := pg_get_functiondef('hr.apply_tax_options'::regproc); r text[];
BEGIN
  FOREACH r SLICE 1 IN ARRAY ARRAY[
    [$o$defs jsonb := (SELECT params->'options' FROM hr.income_tax_tables WHERE country = p_country);$o$, $n$defs jsonb := CASE WHEN jsonb_typeof(p->'options') = 'array' THEN p->'options' ELSE (SELECT params->'options' FROM hr.income_tax_tables WHERE country = p_country) END;$n$]] LOOP
    CONTINUE WHEN position(r[2] IN d) > 0;
    IF position(r[1] IN d) = 0 THEN RAISE EXCEPTION '9460: hr.apply_tax_options is not as expected, near: %', left(r[1], 80); END IF;
    d := replace(d, r[1], r[2]);
  END LOOP;
  EXECUTE d;
END
$do$;

-- Release checks: amounts per year. Spain and Ireland already had 2027 tables waiting and would have failed on 1 January.
DO $do$
DECLARE d text := pg_get_functiondef('sysadmin.payroll_tests'::regproc); r text[];
BEGIN
  FOREACH r SLICE 1 IN ARRAY ARRAY[
    [$o$"want":410.50}$o$, $n$"want":410.50,"y":2026}$n$],
    [$o$"want":904.97}$o$, $n$"want":904.97,"y":2026}$n$],
    [$o$"want":329.75,"opts":{"situation":"3","dependants":2}}$o$, $n$"want":329.75,"opts":{"situation":"3","dependants":2},"y":2026}$n$],
    [$o$"want":1506.35,"opts":{"no_tax_credit":true}}$o$, $n$"want":1506.35,"opts":{"no_tax_credit":true},"y":2026}$n$],
    [$o$"want":616.67,"opts":{"status":"married_one"}}$o$, $n$"want":616.67,"opts":{"status":"married_one"},"y":2026}$n$],
    [$o${"c":"ZA","sal":25000,"code":"income_tax","want":2567.25,"opts":{"age":"65"}}$o$, $n${"c":"ZA","sal":25000,"code":"income_tax","want":2567.25,"opts":{"age":"65"}},
    {"c":"ES","sal":2500,"code":"income_tax","want":410.35,"y":2027},
    {"c":"ES","sal":2500.01,"code":"income_tax","want":329.60,"opts":{"situation":"3","dependants":2},"y":2027},
    {"c":"IE","sal":5000,"code":"income_tax","want":585.42,"opts":{"status":"married_one"},"y":2027},
    {"c":"NL","sal":1665,"code":"income_tax","want":56.90,"y":2027},
    {"c":"NL","sal":4167,"code":"income_tax","want":879.51,"y":2027},
    {"c":"NL","sal":4167.01,"code":"income_tax","want":1512.83,"opts":{"no_tax_credit":true},"y":2027},
    {"c":"NL","sal":8334,"code":"income_tax","want":3081.44,"y":2027},
    {"c":"MA","sal":10000.01,"code":"income_tax","want":451.56,"opts":{"dependants":3},"y":2026},
    {"c":"MA","sal":10000,"code":"income_tax","want":158.85,"y":2027},
    {"c":"MA","sal":15000.01,"code":"income_tax","want":1393.35,"opts":{"dependants":3},"y":2027},
    {"c":"MA","sal":60000,"code":"income_tax","want":17736.32,"y":2027},
    {"c":"MY","sal":5500,"code":"income_tax","want":93.25,"opts":{"children":3},"y":2027},
    {"c":"MY","sal":30000,"code":"income_tax","want":5792.71,"y":2027},
    {"c":"TR","sal":42966,"code":"income_tax","want":0,"y":2027},
    {"c":"TR","sal":100000,"code":"income_tax","want":15645.78,"y":2027},
    {"c":"TR","sal":500000,"code":"si_1","want":58004.10,"y":2027}$n$],
    [$o$  FOR c IN SELECT x FROM (SELECT unnest(ARRAY['SA','AE','GB','US']) x$o$, $n$  -- 9460: a case with a year only counts while that year's table is the one in use
  cases := (SELECT jsonb_agg(e) FROM jsonb_array_elements(cases) e WHERE NOT e ? 'y'
    OR EXISTS (SELECT 1 FROM hr.income_tax_tables x WHERE x.country = e->>'c' AND extract(year FROM x.valid_to) = (e->>'y')::int));
  FOR c IN SELECT x FROM (SELECT unnest(ARRAY['SA','AE','GB','US']) x$n$]] LOOP
    CONTINUE WHEN position(r[2] IN d) > 0;
    IF position(r[1] IN d) = 0 THEN RAISE EXCEPTION '9460: sysadmin.payroll_tests is not as expected, near: %', left(r[1], 80); END IF;
    d := replace(d, r[1], r[2]);
  END LOOP;
  EXECUTE d;
END
$do$;

DO $chk$
BEGIN
  IF (SELECT count(*) FROM hr.income_tax_next WHERE country IN ('MA', 'MY', 'NL', 'TR') AND valid_from = '2027-01-01') <> 4 THEN
    RAISE EXCEPTION '9460: the four tables were not all loaded'; END IF;
  IF (SELECT params #>> '{options,0,credit_steps,0}' FROM hr.income_tax_tables WHERE country = 'MA') <> '600' THEN RAISE EXCEPTION '9460: Morocco 2026'; END IF;
END
$chk$;
COMMIT;
