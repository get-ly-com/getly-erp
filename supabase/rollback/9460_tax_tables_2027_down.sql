-- Undo 9460. Only before 1 January 2027: once the 2027 tables are in use, taking them back would change people's pay.
BEGIN;
DO $chk$
BEGIN
  IF EXISTS (SELECT 1 FROM hr.income_tax_tables WHERE country IN ('MA', 'MY', 'NL', 'TR') AND valid_to >= date '2027-01-01') THEN
    RAISE EXCEPTION '9460 undo: the 2027 tables are already in use. Correct them with a new migration instead.';
  END IF;
END
$chk$;
DELETE FROM hr.income_tax_next WHERE country IN ('MA', 'MY', 'NL', 'TR') AND valid_from = '2027-01-01';
CREATE TEMP TABLE ma_was ON COMMIT DROP AS SELECT hr.rule_params_for('MA') p;
UPDATE hr.income_tax_tables SET params = replace(replace(params::text, '[600, 600, 600, 600, 600, 600, 0]', '[500, 500, 500, 500, 500, 500, 0]'), '(MAD 600 a year each', '(MAD 500 a year each')::jsonb, updated_at = now()
  WHERE country = 'MA' AND valid_to = '2026-12-31';
-- companies already using the unchanged rules hold their own copy, and must stay equal to the table to move on 1 January
UPDATE hr.rule_packs SET params = hr.rule_params_for('MA'), refreshed_at = now(), updated_at = now()
  WHERE country = 'MA' AND hr.rule_params_core(params) = (SELECT hr.rule_params_core(p) FROM ma_was);
DROP TABLE ma_was;
DO $do$
DECLARE d text := pg_get_functiondef('sysadmin.payroll_tests'::regproc); r text[];
BEGIN
  FOREACH r SLICE 1 IN ARRAY ARRAY[
    [$o$  -- 9460: a case with a year only counts while that year's table is the one in use
  cases := (SELECT jsonb_agg(e) FROM jsonb_array_elements(cases) e WHERE NOT e ? 'y'
    OR EXISTS (SELECT 1 FROM hr.income_tax_tables x WHERE x.country = e->>'c' AND extract(year FROM x.valid_to) = (e->>'y')::int));
  FOR c IN SELECT x FROM (SELECT unnest(ARRAY['SA','AE','GB','US']) x$o$, $n$  FOR c IN SELECT x FROM (SELECT unnest(ARRAY['SA','AE','GB','US']) x$n$],
    [$o${"c":"ZA","sal":25000,"code":"income_tax","want":2567.25,"opts":{"age":"65"}},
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
    {"c":"TR","sal":500000,"code":"si_1","want":58004.10,"y":2027}$o$, $n${"c":"ZA","sal":25000,"code":"income_tax","want":2567.25,"opts":{"age":"65"}}$n$],
    [$o$"want":616.67,"opts":{"status":"married_one"},"y":2026}$o$, $n$"want":616.67,"opts":{"status":"married_one"}}$n$],
    [$o$"want":1506.35,"opts":{"no_tax_credit":true},"y":2026}$o$, $n$"want":1506.35,"opts":{"no_tax_credit":true}}$n$],
    [$o$"want":329.75,"opts":{"situation":"3","dependants":2},"y":2026}$o$, $n$"want":329.75,"opts":{"situation":"3","dependants":2}}$n$],
    [$o$"want":904.97,"y":2026}$o$, $n$"want":904.97}$n$],
    [$o$"want":410.50,"y":2026}$o$, $n$"want":410.50}$n$]] LOOP
    IF position(r[1] IN d) = 0 THEN RAISE EXCEPTION '9460 undo: sysadmin.payroll_tests was changed later, near: %', left(r[1], 80); END IF;
    d := replace(d, r[1], r[2]);
  END LOOP;
  EXECUTE d;
END
$do$;
DO $do$
DECLARE d text := pg_get_functiondef('hr.apply_tax_options'::regproc); r text[];
BEGIN
  FOREACH r SLICE 1 IN ARRAY ARRAY[
    [$o$defs jsonb := CASE WHEN jsonb_typeof(p->'options') = 'array' THEN p->'options' ELSE (SELECT params->'options' FROM hr.income_tax_tables WHERE country = p_country) END;$o$, $n$defs jsonb := (SELECT params->'options' FROM hr.income_tax_tables WHERE country = p_country);$n$]] LOOP
    IF position(r[1] IN d) = 0 THEN RAISE EXCEPTION '9460 undo: hr.apply_tax_options was changed later, near: %', left(r[1], 80); END IF;
    d := replace(d, r[1], r[2]);
  END LOOP;
  EXECUTE d;
END
$do$;
DO $do$
DECLARE d text := pg_get_functiondef('sysadmin.tax_table_status'::regproc); r text[];
BEGIN
  FOREACH r SLICE 1 IN ARRAY ARRAY[
    [$o$WHERE now_pending IS NOT NULL OR (e IS NULL OR e < current_date + p_days)
    AND NOT EXISTS (SELECT 1 FROM hr.income_tax_next n WHERE n.country = x.c AND n.pending IS NULL)$o$, $n$WHERE (e IS NULL OR e < current_date + p_days)
    AND NOT EXISTS (SELECT 1 FROM hr.income_tax_next n WHERE n.country = x.c AND n.pending IS NULL)$n$],
    [$o$hr.tax_year_end('US'), NULL) x$o$, $n$hr.tax_year_end('US')) x$n$],
    [$o$hr.tax_year_end('GB'), NULL
$o$, $n$hr.tax_year_end('GB')
$n$],
    [$o$valid_to e, pending now_pending FROM hr.income_tax_tables
$o$, $n$valid_to e FROM hr.income_tax_tables
$n$],
    [$o$'pending', coalesce(nx.pending, now_pending),$o$, $n$'pending', nx.pending,$n$],
    [$o$CASE WHEN nx.country IS NOT NULL OR now_pending IS NOT NULL THEN 'pending'$o$, $n$CASE WHEN nx.country IS NOT NULL THEN 'pending'$n$]] LOOP
    IF position(r[1] IN d) = 0 THEN RAISE EXCEPTION '9460 undo: sysadmin.tax_table_status was changed later, near: %', left(r[1], 80); END IF;
    d := replace(d, r[1], r[2]);
  END LOOP;
  EXECUTE d;
END
$do$;
DO $do$
DECLARE d text := pg_get_functiondef('hr.promote_tax_tables'::regproc); r text[];
BEGIN
  FOREACH r SLICE 1 IN ARRAY ARRAY[
    [$o$checked_on = EXCLUDED.checked_on, valid_to = EXCLUDED.valid_to, pending = EXCLUDED.pending, updated_at = now();$o$, $n$checked_on = EXCLUDED.checked_on, valid_to = EXCLUDED.valid_to, updated_at = now();$n$],
    [$o$tax_year, params, sources, checked_on, valid_to, pending)
        VALUES (n.country, n.tax_year, n.params, n.sources, n.checked_on, n.valid_to, n.pending)$o$, $n$tax_year, params, sources, checked_on, valid_to)
        VALUES (n.country, n.tax_year, n.params, n.sources, n.checked_on, n.valid_to)$n$]] LOOP
    IF position(r[1] IN d) = 0 THEN RAISE EXCEPTION '9460 undo: hr.promote_tax_tables was changed later, near: %', left(r[1], 80); END IF;
    d := replace(d, r[1], r[2]);
  END LOOP;
  EXECUTE d;
END
$do$;
ALTER TABLE hr.income_tax_tables DROP COLUMN IF EXISTS pending;
COMMIT;
