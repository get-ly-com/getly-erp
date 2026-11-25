-- 1141: Bring in year-to-date opening balances for everyone at once (a CSV from the old payroll).
-- hr.import_payroll_openings(tenant, rows, dry_run): each row names the person by employee_number or email and
-- gives as_of, periods, gross, tax, social, note. Every row is checked first; nothing is saved unless all rows are
-- fine (so a half-imported file never skews cumulative tax). dry_run only checks. Re-importing the same date replaces.

CREATE OR REPLACE FUNCTION hr.import_payroll_openings_core(p_tenant uuid, p_rows jsonb, p_dry_run boolean DEFAULT true)
RETURNS json LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE x jsonb; i int := 0; errs jsonb := '[]'::jsonb; good jsonb := '[]'::jsonb; v_emp uuid; v_as_of date; e text;
  seen text[] := '{}'; k text; num text; f text; matches int;
BEGIN
  IF jsonb_typeof(p_rows) <> 'array' THEN RAISE EXCEPTION 'No rows'; END IF;
  IF jsonb_array_length(p_rows) = 0 THEN RAISE EXCEPTION 'The file has no rows'; END IF;
  IF jsonb_array_length(p_rows) > 5000 THEN RAISE EXCEPTION 'Up to 5,000 rows at a time'; END IF;
  FOR x IN SELECT * FROM jsonb_array_elements(p_rows) LOOP
    i := i + 1; e := NULL; v_emp := NULL; v_as_of := NULL;
    num := nullif(btrim(x->>'employee_number'), '');
    IF num IS NOT NULL THEN
      IF num !~ '^\d{1,10}$' OR num::bigint > 2147483647 THEN e := 'Employee number must be a whole number';
      ELSE SELECT id INTO v_emp FROM hr.employees WHERE tenant_id = p_tenant AND employee_number = num::int; END IF;
    ELSIF nullif(btrim(x->>'email'), '') IS NOT NULL THEN
      SELECT count(*), min(id::text)::uuid INTO matches, v_emp FROM hr.employees WHERE tenant_id = p_tenant AND lower(email) = lower(btrim(x->>'email'));
      IF matches > 1 THEN e := 'More than one person has this email; use the employee number'; v_emp := NULL; END IF;
    ELSE e := 'Give an employee number or email';
    END IF;
    IF e IS NULL AND v_emp IS NULL THEN e := 'No one with this employee number or email'; END IF;
    IF e IS NULL THEN
      BEGIN v_as_of := (x->>'as_of')::date; EXCEPTION WHEN others THEN e := 'Date must be YYYY-MM-DD'; END;
      IF e IS NULL AND v_as_of IS NULL THEN e := 'Enter the last day your previous payroll covered (as_of)'; END IF;
      IF e IS NULL AND v_as_of > current_date THEN e := 'The date can''t be in the future'; END IF;
    END IF;
    IF e IS NULL THEN
      FOREACH f IN ARRAY ARRAY['gross', 'tax', 'social'] LOOP
        IF nullif(btrim(x->>f), '') IS NOT NULL AND (btrim(x->>f) !~ '^-?\d+(\.\d{1,2})?$' OR abs(btrim(x->>f)::numeric) >= 1e12) THEN
          e := initcap(f) || ' must be a number with up to 2 decimals'; EXIT; END IF;
      END LOOP;
    END IF;
    IF e IS NULL AND (coalesce(nullif(btrim(x->>'gross'), '')::numeric, 0) < 0 OR coalesce(nullif(btrim(x->>'social'), '')::numeric, 0) < 0) THEN
      e := 'Gross and contributions can''t be negative'; END IF;
    IF e IS NULL AND nullif(btrim(x->>'periods'), '') IS NOT NULL AND (btrim(x->>'periods') !~ '^\d{1,2}$' OR btrim(x->>'periods')::int > 53) THEN
      e := 'Pay periods must be a whole number from 0 to 53'; END IF;
    IF e IS NULL AND length(x->>'note') > 200 THEN e := 'Note is longer than 200 characters'; END IF;
    IF e IS NULL THEN
      k := v_emp::text || v_as_of::text;
      IF k = ANY(seen) THEN e := 'This person and date appear twice in the file'; ELSE seen := seen || k; END IF;
    END IF;
    IF e IS NOT NULL THEN errs := errs || jsonb_build_object('row', i, 'error', e);
    ELSE good := good || jsonb_build_object('employee_id', v_emp, 'as_of', v_as_of,
      'periods', coalesce(nullif(btrim(x->>'periods'), '')::int, 0), 'gross', coalesce(nullif(btrim(x->>'gross'), '')::numeric, 0),
      'tax', coalesce(nullif(btrim(x->>'tax'), '')::numeric, 0), 'social', coalesce(nullif(btrim(x->>'social'), '')::numeric, 0),
      'note', nullif(btrim(x->>'note'), ''));
    END IF;
  END LOOP;
  IF jsonb_array_length(errs) > 0 OR p_dry_run THEN
    RETURN json_build_object('saved', 0, 'ok_rows', jsonb_array_length(good), 'errors', errs,
      'gross', (SELECT coalesce(sum((g->>'gross')::numeric), 0) FROM jsonb_array_elements(good) g),
      'tax', (SELECT coalesce(sum((g->>'tax')::numeric), 0) FROM jsonb_array_elements(good) g));
  END IF;
  INSERT INTO hr.payroll_openings (tenant_id, employee_id, as_of, periods, gross, tax, social, note)
    SELECT p_tenant, (g->>'employee_id')::uuid, (g->>'as_of')::date, (g->>'periods')::int, (g->>'gross')::numeric,
           (g->>'tax')::numeric, (g->>'social')::numeric, g->>'note'
    FROM jsonb_array_elements(good) g
    ON CONFLICT (employee_id, as_of) DO UPDATE SET periods = EXCLUDED.periods, gross = EXCLUDED.gross, tax = EXCLUDED.tax,
      social = EXCLUDED.social, note = EXCLUDED.note, updated_at = now();
  RETURN json_build_object('saved', jsonb_array_length(good), 'ok_rows', jsonb_array_length(good), 'errors', '[]'::json);
END $$;
REVOKE ALL ON FUNCTION hr.import_payroll_openings_core(uuid, jsonb, boolean) FROM public, anon, authenticated;

CREATE OR REPLACE FUNCTION hr.import_payroll_openings(p_tenant uuid, p_rows jsonb, p_dry_run boolean DEFAULT true)
RETURNS json LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM hr.require_payroll(p_tenant);
  RETURN hr.import_payroll_openings_core(p_tenant, p_rows, p_dry_run);
END $$;
REVOKE ALL ON FUNCTION hr.import_payroll_openings(uuid, jsonb, boolean) FROM public, anon;
GRANT EXECUTE ON FUNCTION hr.import_payroll_openings(uuid, jsonb, boolean) TO authenticated;

-- Rolled back: one bad row blocks the whole file; a dry run saves nothing; a clean file saves and year-to-date sees it
DO $check$
DECLARE t uuid := (SELECT id FROM public.tenants ORDER BY created_at LIMIT 1); a uuid; r json; ok boolean := false;
BEGIN
  BEGIN
    INSERT INTO hr.employees (tenant_id, employee_number, first_name, last_name, email, start_date) VALUES (t, 1999999931, 'Imp', 'One', 'zz-imp1@example.test', '2026-04-06') RETURNING id INTO a;
    INSERT INTO hr.employees (tenant_id, employee_number, first_name, last_name, email, start_date) VALUES (t, 1999999932, 'Imp', 'Two', 'zz-imp2@example.test', '2026-04-06');
    r := hr.import_payroll_openings_core(t, '[{"employee_number":"1999999931","as_of":"2026-04-30","periods":"1","gross":"3000","tax":"390.20"},
      {"email":"ZZ-IMP2@example.test","as_of":"2026-04-30","gross":"abc"},{"employee_number":"424242424","as_of":"2026-04-30"},
      {"employee_number":"1999999931","as_of":"2026-04-30","gross":"1"},{"email":"zz-imp2@example.test","as_of":"2099-01-01"}]', false);
    IF (r->>'saved')::int <> 0 OR json_array_length(r->'errors') <> 4 OR (r->'errors'->0->>'row')::int <> 2 THEN RAISE EXCEPTION '1141: bad-file result %', r; END IF;
    IF EXISTS (SELECT 1 FROM hr.payroll_openings WHERE employee_id = a) THEN RAISE EXCEPTION '1141: bad file saved rows'; END IF;
    r := hr.import_payroll_openings_core(t, '[{"employee_number":"1999999931","as_of":"2026-04-30","periods":"1","gross":"3000","tax":"390.20"},{"email":"zz-imp2@example.test","as_of":"2026-04-30","gross":"2500.50"}]', true);
    IF (r->>'ok_rows')::int <> 2 OR (r->>'saved')::int <> 0 OR (r->>'gross')::numeric <> 5500.50 THEN RAISE EXCEPTION '1141: dry run %', r; END IF;
    IF EXISTS (SELECT 1 FROM hr.payroll_openings WHERE employee_id = a) THEN RAISE EXCEPTION '1141: dry run saved rows'; END IF;
    r := hr.import_payroll_openings_core(t, '[{"employee_number":"1999999931","as_of":"2026-04-30","periods":"1","gross":"3000","tax":"390.20"},{"email":"zz-imp2@example.test","as_of":"2026-04-30","gross":"2500.50"}]', false);
    IF (r->>'saved')::int <> 2 THEN RAISE EXCEPTION '1141: save %', r; END IF;
    IF (SELECT tax FROM hr.payroll_openings WHERE employee_id = a) <> 390.20 THEN RAISE EXCEPTION '1141: saved tax wrong'; END IF;
    IF (SELECT gross FROM hr.payroll_ytd(a, '2026-04-06', '2026-05-01')) <> 3000 THEN RAISE EXCEPTION '1141: ytd does not see import'; END IF;
    ok := true;
    RAISE EXCEPTION 'import_rollback';
  EXCEPTION WHEN raise_exception THEN
    IF sqlerrm <> 'import_rollback' THEN RAISE; END IF;
  END;
  IF NOT ok THEN RAISE EXCEPTION '1141: checks did not finish'; END IF;
END
$check$;
