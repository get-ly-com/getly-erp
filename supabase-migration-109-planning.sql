-- Driver-based planning (FP&A): plans, versions/scenarios, drivers, plan lines (fixed, % growth or formula),
-- rolling forecast (actuals for closed months + plan for the rest), budget vs actual vs forecast, scenario
-- comparison, copy version and publish into the existing accounting.budgets / budget_lines tables.
-- Formulas are parsed token by token in PL/pgSQL (numbers, driver/line codes, + - * / and brackets) into
-- reverse Polish notation and evaluated with a stack. No user text ever reaches dynamic SQL.
-- No ledger postings.

CREATE TABLE accounting.fpa_plans (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  name TEXT NOT NULL CHECK (length(trim(name)) BETWEEN 1 AND 120),
  start_month DATE NOT NULL CHECK (start_month = date_trunc('month', start_month)::date),
  months INTEGER NOT NULL CHECK (months BETWEEN 1 AND 36),
  note TEXT CHECK (length(note) <= 1000),
  created_by UUID,
  created_at TIMESTAMP DEFAULT now(),
  UNIQUE (tenant_id, name)
);
CREATE INDEX idx_fpa_plans_tenant ON accounting.fpa_plans (tenant_id);

CREATE TABLE accounting.fpa_versions (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  plan_id UUID NOT NULL REFERENCES accounting.fpa_plans(id) ON DELETE CASCADE,
  name TEXT NOT NULL CHECK (length(trim(name)) BETWEEN 1 AND 80),
  scenario TEXT NOT NULL DEFAULT 'base' CHECK (scenario IN ('base', 'upside', 'downside', 'custom')),
  status TEXT NOT NULL DEFAULT 'draft' CHECK (status IN ('draft', 'approved', 'locked')),
  copied_from UUID REFERENCES accounting.fpa_versions(id) ON DELETE SET NULL,
  published_at TIMESTAMP,
  created_by UUID,
  created_at TIMESTAMP DEFAULT now(),
  UNIQUE (plan_id, name)
);
CREATE INDEX idx_fpa_versions_tenant ON accounting.fpa_versions (tenant_id);
CREATE INDEX idx_fpa_versions_plan ON accounting.fpa_versions (plan_id);
CREATE INDEX idx_fpa_versions_copied ON accounting.fpa_versions (copied_from);

CREATE TABLE accounting.fpa_drivers (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  version_id UUID NOT NULL REFERENCES accounting.fpa_versions(id) ON DELETE CASCADE,
  code TEXT NOT NULL CHECK (code ~ '^[a-z][a-z0-9_]{0,39}$'),
  name TEXT NOT NULL CHECK (length(trim(name)) BETWEEN 1 AND 120),
  unit TEXT CHECK (length(unit) <= 20),
  source TEXT NOT NULL DEFAULT 'none' CHECK (source IN ('none', 'hr_headcount', 'ledger_revenue', 'ledger_expense')),
  vals NUMERIC[] NOT NULL DEFAULT '{}',
  UNIQUE (version_id, code)
);
CREATE INDEX idx_fpa_drivers_tenant ON accounting.fpa_drivers (tenant_id);
CREATE INDEX idx_fpa_drivers_version ON accounting.fpa_drivers (version_id);

CREATE TABLE accounting.fpa_lines (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  version_id UUID NOT NULL REFERENCES accounting.fpa_versions(id) ON DELETE CASCADE,
  code TEXT NOT NULL CHECK (code ~ '^[a-z][a-z0-9_]{0,39}$'),
  account_id UUID NOT NULL REFERENCES accounting.accounts(id),
  cost_center_id UUID REFERENCES accounting.cost_centers(id),
  method TEXT NOT NULL CHECK (method IN ('fixed', 'growth', 'formula')),
  vals NUMERIC[] NOT NULL DEFAULT '{}',
  base_amount NUMERIC(16, 2),
  growth_pct NUMERIC(9, 4),
  formula TEXT CHECK (length(formula) <= 1000),
  rpn TEXT[],
  deps TEXT[] NOT NULL DEFAULT '{}',
  eval_order INTEGER NOT NULL DEFAULT 0,
  UNIQUE (version_id, code)
);
CREATE INDEX idx_fpa_lines_tenant ON accounting.fpa_lines (tenant_id);
CREATE INDEX idx_fpa_lines_version ON accounting.fpa_lines (version_id);
CREATE INDEX idx_fpa_lines_account ON accounting.fpa_lines (account_id);
CREATE INDEX idx_fpa_lines_cost_center ON accounting.fpa_lines (cost_center_id);

ALTER TABLE accounting.fpa_plans ENABLE ROW LEVEL SECURITY;
ALTER TABLE accounting.fpa_versions ENABLE ROW LEVEL SECURITY;
ALTER TABLE accounting.fpa_drivers ENABLE ROW LEVEL SECURITY;
ALTER TABLE accounting.fpa_lines ENABLE ROW LEVEL SECURITY;
CREATE POLICY tenant_rows ON accounting.fpa_plans FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = (select auth.uid())));
CREATE POLICY tenant_rows ON accounting.fpa_versions FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = (select auth.uid())));
CREATE POLICY tenant_rows ON accounting.fpa_drivers FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = (select auth.uid())));
CREATE POLICY tenant_rows ON accounting.fpa_lines FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = (select auth.uid())));
GRANT SELECT ON accounting.fpa_plans, accounting.fpa_versions, accounting.fpa_drivers, accounting.fpa_lines
  TO authenticated;

-- ---------------------------------------------------------------- formula engine (internal helpers)

-- Turns a formula into reverse Polish notation: 'n:<number>', 'v:<code>', '+', '-', '*', '/', 'neg'.
CREATE OR REPLACE FUNCTION accounting.fpa_compile(p_formula text)
 RETURNS text[] LANGUAGE plpgsql IMMUTABLE SET search_path TO ''
AS $function$
DECLARE
  s TEXT := lower(coalesce(p_formula, ''));
  n INTEGER := length(coalesce(p_formula, ''));
  i INTEGER := 1;
  c TEXT;
  tok TEXT;
  top TEXT;
  outq TEXT[] := '{}';
  ops TEXT[] := '{}';
  prev TEXT := 'start';
BEGIN
  IF length(trim(s)) = 0 THEN RAISE EXCEPTION 'Enter a formula'; END IF;
  IF n > 1000 THEN RAISE EXCEPTION 'Keep the formula under 1000 characters'; END IF;
  WHILE i <= n LOOP
    c := substr(s, i, 1);
    IF c IN (' ', E'\t', E'\n', E'\r') THEN
      i := i + 1;
    ELSIF c ~ '[0-9.]' THEN
      tok := substring(substr(s, i) FROM '^([0-9]+(\.[0-9]+)?|\.[0-9]+)');
      IF tok IS NULL THEN RAISE EXCEPTION 'The number at position % is not valid', i; END IF;
      IF prev IN ('num', 'ident', 'rparen') THEN RAISE EXCEPTION 'An operator is missing before "%"', tok; END IF;
      outq := outq || ('n:' || tok);
      prev := 'num';
      i := i + length(tok);
    ELSIF c ~ '[a-z_]' THEN
      tok := substring(substr(s, i) FROM '^[a-z_][a-z0-9_]*');
      IF length(tok) > 40 THEN RAISE EXCEPTION 'The name "%" is too long', left(tok, 40); END IF;
      IF prev IN ('num', 'ident', 'rparen') THEN RAISE EXCEPTION 'An operator is missing before "%"', tok; END IF;
      outq := outq || ('v:' || tok);
      prev := 'ident';
      i := i + length(tok);
    ELSIF c = '(' THEN
      IF prev IN ('num', 'ident', 'rparen') THEN RAISE EXCEPTION 'An operator is missing before "("'; END IF;
      ops := ops || '('::text;
      prev := 'lparen';
      i := i + 1;
    ELSIF c = ')' THEN
      IF prev NOT IN ('num', 'ident', 'rparen') THEN RAISE EXCEPTION 'A value is missing before ")"'; END IF;
      LOOP
        IF cardinality(ops) = 0 THEN RAISE EXCEPTION 'There is a ")" without a matching "("'; END IF;
        top := ops[cardinality(ops)];
        ops := ops[1:cardinality(ops) - 1];
        EXIT WHEN top = '(';
        outq := outq || top;
      END LOOP;
      prev := 'rparen';
      i := i + 1;
    ELSIF c IN ('+', '-', '*', '/') THEN
      i := i + 1;
      IF prev IN ('start', 'op', 'lparen') THEN
        IF c = '+' THEN CONTINUE; END IF;            -- unary plus does nothing
        IF c <> '-' THEN RAISE EXCEPTION 'A value is missing before "%"', c; END IF;
        tok := 'neg';
      ELSE
        tok := c;
      END IF;
      WHILE cardinality(ops) > 0 LOOP
        top := ops[cardinality(ops)];
        EXIT WHEN top = '(';
        EXIT WHEN NOT (
          (CASE top WHEN 'neg' THEN 3 WHEN '*' THEN 2 WHEN '/' THEN 2 ELSE 1 END)
            > (CASE tok WHEN 'neg' THEN 3 WHEN '*' THEN 2 WHEN '/' THEN 2 ELSE 1 END)
          OR ((CASE top WHEN 'neg' THEN 3 WHEN '*' THEN 2 WHEN '/' THEN 2 ELSE 1 END)
            = (CASE tok WHEN 'neg' THEN 3 WHEN '*' THEN 2 WHEN '/' THEN 2 ELSE 1 END) AND tok <> 'neg'));
        outq := outq || top;
        ops := ops[1:cardinality(ops) - 1];
      END LOOP;
      ops := ops || tok;
      prev := 'op';
    ELSE
      RAISE EXCEPTION 'Formulas can only use numbers, driver or line codes, + - * / and brackets (found "%")', c;
    END IF;
  END LOOP;
  IF prev NOT IN ('num', 'ident', 'rparen') THEN RAISE EXCEPTION 'The formula ends without a value'; END IF;
  WHILE cardinality(ops) > 0 LOOP
    top := ops[cardinality(ops)];
    ops := ops[1:cardinality(ops) - 1];
    IF top = '(' THEN RAISE EXCEPTION 'A "(" is not closed'; END IF;
    outq := outq || top;
  END LOOP;
  RETURN outq;
END;
$function$;

-- Evaluates compiled formula for month p_m (1-based) against {code: [values...]}. Division by zero gives 0.
CREATE OR REPLACE FUNCTION accounting.fpa_eval(p_rpn text[], p_vals jsonb, p_m integer)
 RETURNS numeric LANGUAGE plpgsql IMMUTABLE SET search_path TO ''
AS $function$
DECLARE
  st NUMERIC[] := '{}';
  t TEXT;
  a NUMERIC;
  b NUMERIC;
  k INTEGER;
BEGIN
  FOREACH t IN ARRAY coalesce(p_rpn, '{}') LOOP
    k := cardinality(st);
    IF left(t, 2) = 'n:' THEN
      st := st || substr(t, 3)::numeric;
    ELSIF left(t, 2) = 'v:' THEN
      st := st || coalesce((p_vals -> substr(t, 3) ->> (p_m - 1))::numeric, 0);
    ELSIF t = 'neg' THEN
      IF k < 1 THEN RAISE EXCEPTION 'The formula is incomplete'; END IF;
      st[k] := -st[k];
    ELSE
      IF k < 2 THEN RAISE EXCEPTION 'The formula is incomplete'; END IF;
      a := st[k - 1];
      b := st[k];
      st := st[1:k - 2];
      st := st || CASE t WHEN '+' THEN a + b WHEN '-' THEN a - b WHEN '*' THEN a * b
                         WHEN '/' THEN CASE WHEN b = 0 THEN 0 ELSE round(a / b, 10) END END;
    END IF;
  END LOOP;
  IF cardinality(st) <> 1 THEN RAISE EXCEPTION 'The formula is incomplete'; END IF;
  RETURN st[1];
END;
$function$;

-- Orders a version's lines so each comes after the lines it uses; rejects loops.
CREATE OR REPLACE FUNCTION accounting.fpa_reorder(p_version uuid)
 RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  done TEXT[] := '{}';
  codes TEXT[];
  ord INTEGER := 0;
  progressed BOOLEAN;
  r RECORD;
  v_loop TEXT;
BEGIN
  SELECT coalesce(array_agg(code), '{}') INTO codes FROM accounting.fpa_lines WHERE version_id = p_version;
  LOOP
    progressed := false;
    FOR r IN SELECT id, code, deps FROM accounting.fpa_lines
             WHERE version_id = p_version AND NOT (code = ANY (done)) ORDER BY code LOOP
      IF NOT EXISTS (SELECT 1 FROM unnest(r.deps) d WHERE d = ANY (codes) AND NOT (d = ANY (done))) THEN
        ord := ord + 1;
        UPDATE accounting.fpa_lines SET eval_order = ord WHERE id = r.id;
        done := done || r.code;
        progressed := true;
      END IF;
    END LOOP;
    EXIT WHEN NOT progressed;
  END LOOP;
  IF cardinality(done) < cardinality(codes) THEN
    SELECT string_agg(c, ', ' ORDER BY c) INTO v_loop FROM unnest(codes) c WHERE NOT (c = ANY (done));
    RAISE EXCEPTION 'These lines refer to each other in a loop: %', v_loop;
  END IF;
END;
$function$;

-- Plan values for every driver and line in a version: {code: [m1, m2, ...]}.
CREATE OR REPLACE FUNCTION accounting.fpa_values(p_version uuid)
 RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  v JSONB := '{}';
  n INTEGER;
  r RECORD;
  arr NUMERIC[];
  m INTEGER;
BEGIN
  SELECT p.months INTO n FROM accounting.fpa_versions ver JOIN accounting.fpa_plans p ON p.id = ver.plan_id
  WHERE ver.id = p_version;
  FOR r IN SELECT code, vals FROM accounting.fpa_drivers WHERE version_id = p_version LOOP
    arr := '{}';
    FOR m IN 1..n LOOP arr := arr || coalesce(r.vals[m], 0); END LOOP;
    v := v || jsonb_build_object(r.code, to_jsonb(arr));
  END LOOP;
  FOR r IN SELECT * FROM accounting.fpa_lines WHERE version_id = p_version ORDER BY eval_order, code LOOP
    arr := '{}';
    FOR m IN 1..n LOOP
      arr := arr || round(CASE r.method
        WHEN 'fixed' THEN coalesce(r.vals[m], 0)
        WHEN 'growth' THEN coalesce(r.base_amount, 0) * power(1 + coalesce(r.growth_pct, 0) / 100, m - 1)
        ELSE accounting.fpa_eval(r.rpn, v, m) END, 2);
    END LOOP;
    v := v || jsonb_build_object(r.code, to_jsonb(arr));
  END LOOP;
  RETURN v;
END;
$function$;

-- Ledger activity for an account (optionally one cost center) between two dates, in the account's natural sign.
CREATE OR REPLACE FUNCTION accounting.fpa_actual(p_tenant uuid, p_account uuid, p_cc uuid, p_from date, p_to date)
 RETURNS numeric LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
  SELECT coalesce(sum(CASE WHEN a.type IN ('revenue', 'liability', 'equity') THEN l.credit - l.debit
                           ELSE l.debit - l.credit END), 0)
  FROM accounting.journal_lines l
  JOIN accounting.journal_entries e ON e.id = l.entry_id
  JOIN accounting.accounts a ON a.id = l.account_id
  WHERE l.tenant_id = p_tenant AND l.account_id = p_account
    AND (p_cc IS NULL OR l.cost_center_id = p_cc)
    AND e.entry_date BETWEEN p_from AND p_to;
$function$;

CREATE OR REPLACE FUNCTION accounting.fpa_through(p_through date)
 RETURNS date LANGUAGE sql STABLE SET search_path TO ''
AS $function$
  SELECT coalesce(p_through, (date_trunc('month', current_date) - interval '1 day')::date);
$function$;

-- Month-by-month plan, actual (closed months only) and forecast for each line of a version.
CREATE OR REPLACE FUNCTION accounting.fpa_grid(p_tenant uuid, p_version uuid, p_through date)
 RETURNS TABLE (line_id uuid, code text, account_id uuid, cost_center_id uuid, account_type text, m integer,
                month date, closed boolean, plan numeric, actual numeric, forecast numeric)
 LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  v JSONB := accounting.fpa_values(p_version);
  v_start DATE;
  n INTEGER;
  v_through DATE := accounting.fpa_through(p_through);
  r RECORD;
  i INTEGER;
  d DATE;
  pv NUMERIC;
  av NUMERIC;
BEGIN
  SELECT p.start_month, p.months INTO v_start, n FROM accounting.fpa_versions ver
  JOIN accounting.fpa_plans p ON p.id = ver.plan_id WHERE ver.id = p_version AND ver.tenant_id = p_tenant;
  FOR r IN SELECT l.id, l.code, l.account_id, l.cost_center_id, a.type FROM accounting.fpa_lines l
           JOIN accounting.accounts a ON a.id = l.account_id
           WHERE l.version_id = p_version ORDER BY l.eval_order, l.code LOOP
    FOR i IN 1..n LOOP
      d := (v_start + make_interval(months => i - 1))::date;
      pv := coalesce((v -> r.code ->> (i - 1))::numeric, 0);
      IF (d + interval '1 month' - interval '1 day')::date <= v_through THEN
        av := accounting.fpa_actual(p_tenant, r.account_id, r.cost_center_id, d, (d + interval '1 month' - interval '1 day')::date);
        line_id := r.id; code := r.code; account_id := r.account_id; cost_center_id := r.cost_center_id;
        account_type := r.type; m := i; month := d; closed := true; plan := pv; actual := av; forecast := av;
      ELSE
        line_id := r.id; code := r.code; account_id := r.account_id; cost_center_id := r.cost_center_id;
        account_type := r.type; m := i; month := d; closed := false; plan := pv; actual := NULL; forecast := pv;
      END IF;
      RETURN NEXT;
    END LOOP;
  END LOOP;
END;
$function$;

CREATE OR REPLACE FUNCTION accounting.fpa_editable(p_tenant uuid, p_version uuid)
 RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE v_status TEXT;
BEGIN
  SELECT status INTO v_status FROM accounting.fpa_versions WHERE id = p_version AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Plan version not found'; END IF;
  IF v_status <> 'draft' THEN
    RAISE EXCEPTION 'This version is %. Only draft versions can be changed', v_status;
  END IF;
END;
$function$;

-- ---------------------------------------------------------------- plans and versions

CREATE OR REPLACE FUNCTION accounting.fpa_save_plan(p_tenant uuid, p_id uuid, p_name text, p_start date, p_months integer, p_note text DEFAULT NULL)
 RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE v_id UUID;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF length(trim(coalesce(p_name, ''))) = 0 THEN RAISE EXCEPTION 'Give the plan a name'; END IF;
  IF p_start IS NULL THEN RAISE EXCEPTION 'Choose the first month of the plan'; END IF;
  IF p_months IS NULL OR p_months NOT BETWEEN 1 AND 36 THEN RAISE EXCEPTION 'A plan can cover 1 to 36 months'; END IF;
  IF p_id IS NULL THEN
    INSERT INTO accounting.fpa_plans (tenant_id, name, start_month, months, note, created_by)
    VALUES (p_tenant, trim(p_name), date_trunc('month', p_start)::date, p_months, p_note, (select auth.uid()))
    RETURNING id INTO v_id;
    INSERT INTO accounting.fpa_versions (tenant_id, plan_id, name, scenario, created_by)
    VALUES (p_tenant, v_id, 'Base', 'base', (select auth.uid()));
  ELSE
    UPDATE accounting.fpa_plans SET name = trim(p_name), start_month = date_trunc('month', p_start)::date,
      months = p_months, note = p_note
    WHERE id = p_id AND tenant_id = p_tenant RETURNING id INTO v_id;
    IF v_id IS NULL THEN RAISE EXCEPTION 'Plan not found'; END IF;
  END IF;
  RETURN jsonb_build_object('id', v_id);
END;
$function$;

CREATE OR REPLACE FUNCTION accounting.fpa_delete_plan(p_tenant uuid, p_id uuid)
 RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF EXISTS (SELECT 1 FROM accounting.fpa_versions WHERE plan_id = p_id AND tenant_id = p_tenant AND status = 'locked') THEN
    RAISE EXCEPTION 'This plan has a locked version, so it can''t be deleted';
  END IF;
  DELETE FROM accounting.fpa_plans WHERE id = p_id AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Plan not found'; END IF;
  RETURN jsonb_build_object('success', true);
END;
$function$;

CREATE OR REPLACE FUNCTION accounting.fpa_create_version(p_tenant uuid, p_plan uuid, p_name text, p_scenario text DEFAULT 'custom')
 RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE v_id UUID;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF NOT EXISTS (SELECT 1 FROM accounting.fpa_plans WHERE id = p_plan AND tenant_id = p_tenant) THEN
    RAISE EXCEPTION 'Plan not found';
  END IF;
  IF length(trim(coalesce(p_name, ''))) = 0 THEN RAISE EXCEPTION 'Give the version a name'; END IF;
  IF coalesce(p_scenario, '') NOT IN ('base', 'upside', 'downside', 'custom') THEN RAISE EXCEPTION 'Choose a scenario'; END IF;
  INSERT INTO accounting.fpa_versions (tenant_id, plan_id, name, scenario, created_by)
  VALUES (p_tenant, p_plan, trim(p_name), p_scenario, (select auth.uid())) RETURNING id INTO v_id;
  RETURN jsonb_build_object('id', v_id);
END;
$function$;

CREATE OR REPLACE FUNCTION accounting.fpa_copy_version(p_tenant uuid, p_version uuid, p_name text, p_scenario text DEFAULT 'custom')
 RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  v_plan UUID;
  v_id UUID;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  SELECT plan_id INTO v_plan FROM accounting.fpa_versions WHERE id = p_version AND tenant_id = p_tenant;
  IF v_plan IS NULL THEN RAISE EXCEPTION 'Plan version not found'; END IF;
  IF length(trim(coalesce(p_name, ''))) = 0 THEN RAISE EXCEPTION 'Give the new version a name'; END IF;
  IF coalesce(p_scenario, '') NOT IN ('base', 'upside', 'downside', 'custom') THEN RAISE EXCEPTION 'Choose a scenario'; END IF;
  INSERT INTO accounting.fpa_versions (tenant_id, plan_id, name, scenario, copied_from, created_by)
  VALUES (p_tenant, v_plan, trim(p_name), p_scenario, p_version, (select auth.uid())) RETURNING id INTO v_id;
  INSERT INTO accounting.fpa_drivers (tenant_id, version_id, code, name, unit, source, vals)
  SELECT p_tenant, v_id, code, name, unit, source, vals FROM accounting.fpa_drivers WHERE version_id = p_version;
  INSERT INTO accounting.fpa_lines (tenant_id, version_id, code, account_id, cost_center_id, method, vals, base_amount,
    growth_pct, formula, rpn, deps, eval_order)
  SELECT p_tenant, v_id, code, account_id, cost_center_id, method, vals, base_amount, growth_pct, formula, rpn, deps, eval_order
  FROM accounting.fpa_lines WHERE version_id = p_version;
  RETURN jsonb_build_object('id', v_id);
END;
$function$;

CREATE OR REPLACE FUNCTION accounting.fpa_set_status(p_tenant uuid, p_version uuid, p_status text)
 RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE v_status TEXT;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  SELECT status INTO v_status FROM accounting.fpa_versions WHERE id = p_version AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Plan version not found'; END IF;
  IF coalesce(p_status, '') NOT IN ('draft', 'approved', 'locked') THEN RAISE EXCEPTION 'Choose draft, approved or locked'; END IF;
  IF v_status = 'locked' AND p_status <> 'locked' THEN
    RAISE EXCEPTION 'A locked version can''t be reopened. Copy it to make changes';
  END IF;
  UPDATE accounting.fpa_versions SET status = p_status WHERE id = p_version;
  RETURN jsonb_build_object('status', p_status);
END;
$function$;

CREATE OR REPLACE FUNCTION accounting.fpa_delete_version(p_tenant uuid, p_version uuid)
 RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  PERFORM accounting.fpa_editable(p_tenant, p_version);
  DELETE FROM accounting.fpa_versions WHERE id = p_version AND tenant_id = p_tenant;
  RETURN jsonb_build_object('success', true);
END;
$function$;

-- ---------------------------------------------------------------- drivers and lines

CREATE OR REPLACE FUNCTION accounting.fpa_save_driver(p_tenant uuid, p_version uuid, p_id uuid, p_code text, p_name text,
  p_unit text DEFAULT NULL, p_source text DEFAULT 'none', p_values numeric[] DEFAULT '{}')
 RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  v_code TEXT := lower(trim(coalesce(p_code, '')));
  v_old TEXT;
  v_id UUID;
  v_used TEXT;
  n INTEGER;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  PERFORM accounting.fpa_editable(p_tenant, p_version);
  IF v_code !~ '^[a-z][a-z0-9_]{0,39}$' THEN
    RAISE EXCEPTION 'Driver codes start with a letter and use only letters, numbers and _ (up to 40)';
  END IF;
  IF length(trim(coalesce(p_name, ''))) = 0 THEN RAISE EXCEPTION 'Give the driver a name'; END IF;
  IF coalesce(p_source, 'none') NOT IN ('none', 'hr_headcount', 'ledger_revenue', 'ledger_expense') THEN
    RAISE EXCEPTION 'Choose where actuals come from';
  END IF;
  SELECT p.months INTO n FROM accounting.fpa_versions ver JOIN accounting.fpa_plans p ON p.id = ver.plan_id WHERE ver.id = p_version;
  IF cardinality(coalesce(p_values, '{}')) > n THEN RAISE EXCEPTION 'The plan only has % months', n; END IF;
  IF EXISTS (SELECT 1 FROM unnest(p_values) x WHERE abs(x) >= 1e12) THEN RAISE EXCEPTION 'A value is too large'; END IF;
  IF EXISTS (SELECT 1 FROM accounting.fpa_lines WHERE version_id = p_version AND code = v_code) THEN
    RAISE EXCEPTION 'A plan line already uses the code %', v_code;
  END IF;
  IF p_id IS NOT NULL THEN
    SELECT code INTO v_old FROM accounting.fpa_drivers WHERE id = p_id AND version_id = p_version AND tenant_id = p_tenant;
    IF v_old IS NULL THEN RAISE EXCEPTION 'Driver not found'; END IF;
    IF v_old <> v_code THEN
      SELECT string_agg(code, ', ') INTO v_used FROM accounting.fpa_lines WHERE version_id = p_version AND v_old = ANY (deps);
      IF v_used IS NOT NULL THEN RAISE EXCEPTION 'Lines % use %, so its code can''t change', v_used, v_old; END IF;
    END IF;
    UPDATE accounting.fpa_drivers SET code = v_code, name = trim(p_name), unit = p_unit, source = coalesce(p_source, 'none'),
      vals = coalesce(p_values, '{}') WHERE id = p_id RETURNING id INTO v_id;
  ELSE
    INSERT INTO accounting.fpa_drivers (tenant_id, version_id, code, name, unit, source, vals)
    VALUES (p_tenant, p_version, v_code, trim(p_name), p_unit, coalesce(p_source, 'none'), coalesce(p_values, '{}'))
    RETURNING id INTO v_id;
  END IF;
  RETURN jsonb_build_object('id', v_id);
END;
$function$;

CREATE OR REPLACE FUNCTION accounting.fpa_delete_driver(p_tenant uuid, p_id uuid)
 RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  r RECORD;
  v_used TEXT;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  SELECT * INTO r FROM accounting.fpa_drivers WHERE id = p_id AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Driver not found'; END IF;
  PERFORM accounting.fpa_editable(p_tenant, r.version_id);
  SELECT string_agg(code, ', ') INTO v_used FROM accounting.fpa_lines WHERE version_id = r.version_id AND r.code = ANY (deps);
  IF v_used IS NOT NULL THEN RAISE EXCEPTION 'Lines % use this driver, so it can''t be deleted', v_used; END IF;
  DELETE FROM accounting.fpa_drivers WHERE id = p_id;
  RETURN jsonb_build_object('success', true);
END;
$function$;

-- Refills driver values for closed months from their linked source (HR headcount or ledger totals).
CREATE OR REPLACE FUNCTION accounting.fpa_refresh_drivers(p_tenant uuid, p_version uuid, p_through date DEFAULT NULL)
 RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  v_through DATE := accounting.fpa_through(p_through);
  v_start DATE;
  n INTEGER;
  r RECORD;
  arr NUMERIC[];
  i INTEGER;
  d DATE;
  e DATE;
  x NUMERIC;
  v_count INTEGER := 0;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  PERFORM accounting.fpa_editable(p_tenant, p_version);
  SELECT p.start_month, p.months INTO v_start, n FROM accounting.fpa_versions ver
  JOIN accounting.fpa_plans p ON p.id = ver.plan_id WHERE ver.id = p_version;
  FOR r IN SELECT * FROM accounting.fpa_drivers WHERE version_id = p_version AND source <> 'none' LOOP
    arr := r.vals;
    FOR i IN 1..n LOOP
      d := (v_start + make_interval(months => i - 1))::date;
      e := (d + interval '1 month' - interval '1 day')::date;
      EXIT WHEN e > v_through;
      IF r.source = 'hr_headcount' THEN
        SELECT count(*) INTO x FROM hr.employees
        WHERE tenant_id = p_tenant AND (start_date IS NULL OR start_date <= e) AND (end_date IS NULL OR end_date >= e);
      ELSE
        SELECT coalesce(sum(CASE WHEN r.source = 'ledger_revenue' THEN l.credit - l.debit ELSE l.debit - l.credit END), 0) INTO x
        FROM accounting.journal_lines l JOIN accounting.journal_entries je ON je.id = l.entry_id
        JOIN accounting.accounts a ON a.id = l.account_id
        WHERE l.tenant_id = p_tenant AND je.entry_date BETWEEN d AND e
          AND a.type = CASE WHEN r.source = 'ledger_revenue' THEN 'revenue' ELSE 'expense' END;
      END IF;
      WHILE cardinality(arr) < i - 1 LOOP arr := arr || 0::numeric; END LOOP;
      arr[i] := x;
      v_count := v_count + 1;
    END LOOP;
    UPDATE accounting.fpa_drivers SET vals = arr WHERE id = r.id;
  END LOOP;
  RETURN jsonb_build_object('updated', v_count);
END;
$function$;

CREATE OR REPLACE FUNCTION accounting.fpa_save_line(p_tenant uuid, p_version uuid, p_id uuid, p_code text, p_account uuid,
  p_cost_center uuid DEFAULT NULL, p_method text DEFAULT 'fixed', p_values numeric[] DEFAULT '{}', p_base numeric DEFAULT NULL,
  p_growth numeric DEFAULT NULL, p_formula text DEFAULT NULL)
 RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  v_code TEXT := lower(trim(coalesce(p_code, '')));
  v_old TEXT;
  v_id UUID;
  v_rpn TEXT[];
  v_deps TEXT[] := '{}';
  v_bad TEXT;
  v_used TEXT;
  n INTEGER;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  PERFORM accounting.fpa_editable(p_tenant, p_version);
  IF v_code !~ '^[a-z][a-z0-9_]{0,39}$' THEN
    RAISE EXCEPTION 'Line codes start with a letter and use only letters, numbers and _ (up to 40)';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM accounting.accounts WHERE id = p_account AND tenant_id = p_tenant) THEN
    RAISE EXCEPTION 'Choose an account';
  END IF;
  IF p_cost_center IS NOT NULL AND NOT EXISTS (SELECT 1 FROM accounting.cost_centers WHERE id = p_cost_center AND tenant_id = p_tenant) THEN
    RAISE EXCEPTION 'Cost center not found';
  END IF;
  IF coalesce(p_method, '') NOT IN ('fixed', 'growth', 'formula') THEN RAISE EXCEPTION 'Choose fixed, growth or formula'; END IF;
  IF EXISTS (SELECT 1 FROM accounting.fpa_drivers WHERE version_id = p_version AND code = v_code) THEN
    RAISE EXCEPTION 'A driver already uses the code %', v_code;
  END IF;
  SELECT p.months INTO n FROM accounting.fpa_versions ver JOIN accounting.fpa_plans p ON p.id = ver.plan_id WHERE ver.id = p_version;
  IF p_method = 'fixed' THEN
    IF cardinality(coalesce(p_values, '{}')) > n THEN RAISE EXCEPTION 'The plan only has % months', n; END IF;
    IF EXISTS (SELECT 1 FROM unnest(p_values) x WHERE abs(x) >= 1e12) THEN RAISE EXCEPTION 'A value is too large'; END IF;
  ELSIF p_method = 'growth' THEN
    IF p_base IS NULL THEN RAISE EXCEPTION 'Enter the starting monthly amount'; END IF;
    IF abs(p_base) >= 1e12 THEN RAISE EXCEPTION 'The starting amount is too large'; END IF;
    IF p_growth IS NULL OR p_growth NOT BETWEEN -100 AND 1000 THEN RAISE EXCEPTION 'Monthly growth must be between -100%% and 1000%%'; END IF;
  ELSE
    v_rpn := accounting.fpa_compile(p_formula);
    SELECT coalesce(array_agg(DISTINCT substr(t, 3)), '{}') INTO v_deps FROM unnest(v_rpn) t WHERE left(t, 2) = 'v:';
    SELECT string_agg(d, ', ') INTO v_bad FROM unnest(v_deps) d
    WHERE d <> v_code
      AND NOT EXISTS (SELECT 1 FROM accounting.fpa_drivers WHERE version_id = p_version AND code = d)
      AND NOT EXISTS (SELECT 1 FROM accounting.fpa_lines WHERE version_id = p_version AND code = d AND id IS DISTINCT FROM p_id);
    IF v_bad IS NOT NULL THEN RAISE EXCEPTION 'The formula uses % but there is no driver or line with that code', v_bad; END IF;
  END IF;
  IF p_id IS NOT NULL THEN
    SELECT code INTO v_old FROM accounting.fpa_lines WHERE id = p_id AND version_id = p_version AND tenant_id = p_tenant;
    IF v_old IS NULL THEN RAISE EXCEPTION 'Plan line not found'; END IF;
    IF v_old <> v_code THEN
      SELECT string_agg(code, ', ') INTO v_used FROM accounting.fpa_lines WHERE version_id = p_version AND id <> p_id AND v_old = ANY (deps);
      IF v_used IS NOT NULL THEN RAISE EXCEPTION 'Lines % use %, so its code can''t change', v_used, v_old; END IF;
    END IF;
    UPDATE accounting.fpa_lines SET code = v_code, account_id = p_account, cost_center_id = p_cost_center, method = p_method,
      vals = CASE WHEN p_method = 'fixed' THEN coalesce(p_values, '{}') ELSE '{}' END,
      base_amount = CASE WHEN p_method = 'growth' THEN p_base END,
      growth_pct = CASE WHEN p_method = 'growth' THEN p_growth END,
      formula = CASE WHEN p_method = 'formula' THEN trim(p_formula) END,
      rpn = v_rpn, deps = v_deps
    WHERE id = p_id RETURNING id INTO v_id;
  ELSE
    INSERT INTO accounting.fpa_lines (tenant_id, version_id, code, account_id, cost_center_id, method, vals, base_amount,
      growth_pct, formula, rpn, deps)
    VALUES (p_tenant, p_version, v_code, p_account, p_cost_center, p_method,
      CASE WHEN p_method = 'fixed' THEN coalesce(p_values, '{}') ELSE '{}' END,
      CASE WHEN p_method = 'growth' THEN p_base END, CASE WHEN p_method = 'growth' THEN p_growth END,
      CASE WHEN p_method = 'formula' THEN trim(p_formula) END, v_rpn, v_deps)
    RETURNING id INTO v_id;
  END IF;
  PERFORM accounting.fpa_reorder(p_version);
  RETURN jsonb_build_object('id', v_id);
END;
$function$;

CREATE OR REPLACE FUNCTION accounting.fpa_delete_line(p_tenant uuid, p_id uuid)
 RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  r RECORD;
  v_used TEXT;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  SELECT * INTO r FROM accounting.fpa_lines WHERE id = p_id AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Plan line not found'; END IF;
  PERFORM accounting.fpa_editable(p_tenant, r.version_id);
  SELECT string_agg(code, ', ') INTO v_used FROM accounting.fpa_lines WHERE version_id = r.version_id AND id <> p_id AND r.code = ANY (deps);
  IF v_used IS NOT NULL THEN RAISE EXCEPTION 'Lines % use this line, so it can''t be deleted', v_used; END IF;
  DELETE FROM accounting.fpa_lines WHERE id = p_id;
  RETURN jsonb_build_object('success', true);
END;
$function$;

-- ---------------------------------------------------------------- reads

CREATE OR REPLACE FUNCTION accounting.fpa_overview(p_tenant uuid)
 RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
BEGIN
  PERFORM accounting.require_member(p_tenant);
  RETURN jsonb_build_object(
    'plans', coalesce((SELECT jsonb_agg(jsonb_build_object('id', p.id, 'name', p.name, 'start_month', p.start_month,
        'months', p.months, 'note', p.note,
        'versions', coalesce((SELECT jsonb_agg(jsonb_build_object('id', v.id, 'name', v.name, 'scenario', v.scenario,
            'status', v.status, 'published_at', v.published_at, 'copied_from', v.copied_from) ORDER BY v.created_at)
          FROM accounting.fpa_versions v WHERE v.plan_id = p.id), '[]'::jsonb)) ORDER BY p.start_month DESC, p.name)
      FROM accounting.fpa_plans p WHERE p.tenant_id = p_tenant), '[]'::jsonb),
    'accounts', coalesce((SELECT jsonb_agg(jsonb_build_object('id', a.id, 'code', a.code, 'name', a.name, 'type', a.type) ORDER BY a.code)
      FROM accounting.accounts a WHERE a.tenant_id = p_tenant AND a.is_active), '[]'::jsonb),
    'cost_centers', coalesce((SELECT jsonb_agg(jsonb_build_object('id', c.id, 'code', c.code, 'name', c.name) ORDER BY c.code)
      FROM accounting.cost_centers c WHERE c.tenant_id = p_tenant AND c.is_active), '[]'::jsonb));
END;
$function$;

-- Full grid for the editor: drivers, lines with inputs, plan / actual / forecast per month, and totals.
CREATE OR REPLACE FUNCTION accounting.fpa_version(p_tenant uuid, p_version uuid, p_through date DEFAULT NULL)
 RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  ver RECORD;
  v_through DATE := accounting.fpa_through(p_through);
BEGIN
  PERFORM accounting.require_member(p_tenant);
  SELECT v.*, p.name AS plan_name, p.start_month, p.months INTO ver FROM accounting.fpa_versions v
  JOIN accounting.fpa_plans p ON p.id = v.plan_id WHERE v.id = p_version AND v.tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Plan version not found'; END IF;
  RETURN (
    WITH g AS (SELECT * FROM accounting.fpa_grid(p_tenant, p_version, v_through))
    SELECT jsonb_build_object(
      'version', jsonb_build_object('id', ver.id, 'name', ver.name, 'scenario', ver.scenario, 'status', ver.status,
        'plan_id', ver.plan_id, 'plan_name', ver.plan_name, 'start_month', ver.start_month, 'months', ver.months,
        'published_at', ver.published_at),
      'through', v_through,
      'months', (SELECT jsonb_agg((ver.start_month + make_interval(months => i - 1))::date ORDER BY i) FROM generate_series(1, ver.months) i),
      'closed', (SELECT count(*) FROM generate_series(1, ver.months) i
                 WHERE (ver.start_month + make_interval(months => i) - interval '1 day')::date <= v_through),
      'drivers', coalesce((SELECT jsonb_agg(jsonb_build_object('id', d.id, 'code', d.code, 'name', d.name, 'unit', d.unit,
          'source', d.source, 'values', d.vals) ORDER BY d.code)
        FROM accounting.fpa_drivers d WHERE d.version_id = p_version), '[]'::jsonb),
      'lines', coalesce((SELECT jsonb_agg(jsonb_build_object('id', l.id, 'code', l.code, 'account_id', l.account_id,
          'account_code', a.code, 'account_name', a.name, 'account_type', a.type, 'cost_center_id', l.cost_center_id,
          'cost_center', c.name, 'method', l.method, 'values', l.vals, 'base_amount', l.base_amount,
          'growth_pct', l.growth_pct, 'formula', l.formula, 'eval_order', l.eval_order,
          'plan', (SELECT jsonb_agg(g.plan ORDER BY g.m) FROM g WHERE g.line_id = l.id),
          'actual', (SELECT jsonb_agg(g.actual ORDER BY g.m) FROM g WHERE g.line_id = l.id),
          'forecast', (SELECT jsonb_agg(g.forecast ORDER BY g.m) FROM g WHERE g.line_id = l.id)) ORDER BY a.type DESC, a.code, l.code)
        FROM accounting.fpa_lines l JOIN accounting.accounts a ON a.id = l.account_id
        LEFT JOIN accounting.cost_centers c ON c.id = l.cost_center_id WHERE l.version_id = p_version), '[]'::jsonb)));
END;
$function$;

-- Budget vs actual vs forecast by month, quarter or year. Actuals cover closed months only; variance on
-- actuals is against the budget for those same months, variance on forecast is against the full budget.
CREATE OR REPLACE FUNCTION accounting.fpa_variance(p_tenant uuid, p_version uuid, p_through date DEFAULT NULL, p_grain text DEFAULT 'month')
 RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE v_through DATE := accounting.fpa_through(p_through);
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF NOT EXISTS (SELECT 1 FROM accounting.fpa_versions WHERE id = p_version AND tenant_id = p_tenant) THEN
    RAISE EXCEPTION 'Plan version not found';
  END IF;
  IF coalesce(p_grain, '') NOT IN ('month', 'quarter', 'year') THEN RAISE EXCEPTION 'Choose month, quarter or year'; END IF;
  RETURN (
    WITH g AS (
      SELECT x.*, CASE p_grain WHEN 'month' THEN to_char(x.month, 'YYYY-MM')
                               WHEN 'quarter' THEN to_char(x.month, 'YYYY') || '-Q' || extract(quarter FROM x.month)
                               ELSE to_char(x.month, 'YYYY') END AS period,
        CASE WHEN x.account_type = 'revenue' THEN 1 WHEN x.account_type = 'expense' THEN -1 ELSE 0 END AS sign
      FROM accounting.fpa_grid(p_tenant, p_version, v_through) x),
    agg AS (
      SELECT line_id, code, account_id, cost_center_id, account_type, period, min(month) AS first_month, max(month) AS last_month,
        sum(plan) AS budget, sum(plan) FILTER (WHERE closed) AS budget_to_date, sum(actual) AS actual, sum(forecast) AS forecast,
        bool_or(closed) AS any_closed
      FROM g GROUP BY 1, 2, 3, 4, 5, 6),
    tot AS (
      SELECT period, sum(plan * sign) AS budget, sum(plan * sign) FILTER (WHERE closed) AS budget_to_date,
        sum(actual * sign) AS actual, sum(forecast * sign) AS forecast
      FROM g GROUP BY period)
    SELECT jsonb_build_object(
      'through', v_through, 'grain', p_grain,
      'periods', coalesce((SELECT jsonb_agg(DISTINCT period) FROM g), '[]'::jsonb),
      'rows', coalesce((SELECT jsonb_agg(jsonb_build_object('line_id', a.line_id, 'code', a.code, 'account_id', a.account_id,
          'account_code', ac.code, 'account_name', ac.name, 'account_type', a.account_type, 'cost_center_id', a.cost_center_id,
          'period', a.period, 'from', a.first_month, 'to', (a.last_month + interval '1 month' - interval '1 day')::date,
          'budget', a.budget, 'budget_to_date', a.budget_to_date, 'actual', a.actual, 'forecast', a.forecast,
          'var_actual', a.actual - a.budget_to_date,
          'var_actual_pct', round((a.actual - a.budget_to_date) / nullif(abs(a.budget_to_date), 0) * 100, 1),
          'var_forecast', a.forecast - a.budget,
          'var_forecast_pct', round((a.forecast - a.budget) / nullif(abs(a.budget), 0) * 100, 1),
          'favorable', CASE WHEN a.account_type = 'revenue' THEN a.forecast >= a.budget ELSE a.forecast <= a.budget END)
          ORDER BY ac.type DESC, ac.code, a.code, a.period)
        FROM agg a JOIN accounting.accounts ac ON ac.id = a.account_id), '[]'::jsonb),
      'net', coalesce((SELECT jsonb_agg(jsonb_build_object('period', t.period, 'budget', t.budget, 'budget_to_date', t.budget_to_date,
          'actual', t.actual, 'forecast', t.forecast, 'var_forecast', t.forecast - t.budget,
          'var_forecast_pct', round((t.forecast - t.budget) / nullif(abs(t.budget), 0) * 100, 1)) ORDER BY t.period)
        FROM tot t), '[]'::jsonb)));
END;
$function$;

-- Journal lines behind an actual figure (one line, one period).
CREATE OR REPLACE FUNCTION accounting.fpa_drilldown(p_tenant uuid, p_line uuid, p_from date, p_to date)
 RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE r RECORD;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  SELECT * INTO r FROM accounting.fpa_lines WHERE id = p_line AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Plan line not found'; END IF;
  IF p_from IS NULL OR p_to IS NULL OR p_to < p_from THEN RAISE EXCEPTION 'Choose a date range'; END IF;
  RETURN coalesce((SELECT jsonb_agg(jsonb_build_object('entry_id', e.id, 'entry_number', e.entry_number, 'date', e.entry_date,
      'memo', e.memo, 'source_type', e.source_type, 'debit', l.debit, 'credit', l.credit) ORDER BY e.entry_date, e.entry_number)
    FROM accounting.journal_lines l JOIN accounting.journal_entries e ON e.id = l.entry_id
    WHERE l.tenant_id = p_tenant AND l.account_id = r.account_id
      AND (r.cost_center_id IS NULL OR l.cost_center_id = r.cost_center_id)
      AND e.entry_date BETWEEN p_from AND p_to), '[]'::jsonb);
END;
$function$;

-- Compare versions: revenue, expense and net per year plus per-line totals keyed by line code.
CREATE OR REPLACE FUNCTION accounting.fpa_compare(p_tenant uuid, p_versions uuid[])
 RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  v_id UUID;
  res JSONB := '[]';
  ver RECORD;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF cardinality(coalesce(p_versions, '{}')) NOT BETWEEN 1 AND 6 THEN RAISE EXCEPTION 'Pick 1 to 6 versions to compare'; END IF;
  FOREACH v_id IN ARRAY p_versions LOOP
    SELECT v.id, v.name, v.scenario, v.status, p.name AS plan_name INTO ver FROM accounting.fpa_versions v
    JOIN accounting.fpa_plans p ON p.id = v.plan_id WHERE v.id = v_id AND v.tenant_id = p_tenant;
    IF NOT FOUND THEN RAISE EXCEPTION 'Plan version not found'; END IF;
    res := res || jsonb_build_array((
      WITH g AS (SELECT * FROM accounting.fpa_grid(p_tenant, v_id, '1900-01-01'::date))
      SELECT jsonb_build_object('id', ver.id, 'name', ver.name, 'scenario', ver.scenario, 'status', ver.status,
        'plan_name', ver.plan_name,
        'revenue', coalesce(sum(plan) FILTER (WHERE account_type = 'revenue'), 0),
        'expense', coalesce(sum(plan) FILTER (WHERE account_type = 'expense'), 0),
        'net', coalesce(sum(plan) FILTER (WHERE account_type = 'revenue'), 0) - coalesce(sum(plan) FILTER (WHERE account_type = 'expense'), 0),
        'years', coalesce((SELECT jsonb_object_agg(y, jsonb_build_object('revenue', rv, 'expense', ex, 'net', rv - ex)) FROM (
            SELECT to_char(month, 'YYYY') y, coalesce(sum(plan) FILTER (WHERE account_type = 'revenue'), 0) rv,
              coalesce(sum(plan) FILTER (WHERE account_type = 'expense'), 0) ex FROM g GROUP BY 1) yy), '{}'::jsonb),
        'lines', coalesce((SELECT jsonb_object_agg(code, total) FROM (SELECT code, sum(plan) total FROM g GROUP BY code) ll), '{}'::jsonb))
      FROM g));
  END LOOP;
  RETURN jsonb_build_object('versions', res);
END;
$function$;

-- ---------------------------------------------------------------- publish to budgets

-- Writes the version's plan into accounting.budgets / budget_lines (one budget per fiscal year covered),
-- summed by account across cost centers, income and expense accounts only. Re-publishing replaces it.
CREATE OR REPLACE FUNCTION accounting.fpa_publish(p_tenant uuid, p_version uuid, p_name text DEFAULT NULL)
 RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  ver RECORD;
  v_name TEXT;
  v_rows JSONB;
  v_y INTEGER;
  v_budget UUID;
  v_out JSONB := '[]';
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  SELECT v.*, p.name AS plan_name INTO ver FROM accounting.fpa_versions v JOIN accounting.fpa_plans p ON p.id = v.plan_id
  WHERE v.id = p_version AND v.tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Plan version not found'; END IF;
  IF ver.status = 'draft' THEN RAISE EXCEPTION 'Approve or lock this version before publishing it to budgets'; END IF;
  v_name := left(coalesce(nullif(trim(p_name), ''), ver.plan_name || ' - ' || ver.name), 200);
  SELECT coalesce(jsonb_agg(jsonb_build_object('a', s.account_id, 'y', s.yr, 'm', s.mo, 'amt', s.amt)), '[]'::jsonb) INTO v_rows
  FROM (SELECT g.account_id, extract(year FROM g.month)::int AS yr, extract(month FROM g.month)::int AS mo, sum(g.plan) AS amt
        FROM accounting.fpa_grid(p_tenant, p_version, '1900-01-01'::date) g
        WHERE g.account_type IN ('revenue', 'expense') GROUP BY 1, 2, 3) s;
  FOR v_y IN SELECT DISTINCT (e ->> 'y')::int FROM jsonb_array_elements(v_rows) e ORDER BY 1 LOOP
    INSERT INTO accounting.budgets (tenant_id, name, fiscal_year) VALUES (p_tenant, v_name, v_y)
    ON CONFLICT (tenant_id, name, fiscal_year) DO UPDATE SET name = EXCLUDED.name RETURNING id INTO v_budget;
    DELETE FROM accounting.budget_lines WHERE budget_id = v_budget;
    INSERT INTO accounting.budget_lines (tenant_id, budget_id, account_id, month, amount)
    SELECT p_tenant, v_budget, (e ->> 'a')::uuid, (e ->> 'm')::int, greatest(0, round((e ->> 'amt')::numeric, 2))
    FROM jsonb_array_elements(v_rows) e WHERE (e ->> 'y')::int = v_y;
    v_out := v_out || jsonb_build_array(jsonb_build_object('id', v_budget, 'name', v_name, 'fiscal_year', v_y));
  END LOOP;
  UPDATE accounting.fpa_versions SET published_at = now() WHERE id = p_version;
  RETURN jsonb_build_object('budgets', v_out);
END;
$function$;

-- ---------------------------------------------------------------- grants

REVOKE ALL ON FUNCTION
  accounting.fpa_compile(text), accounting.fpa_eval(text[], jsonb, integer), accounting.fpa_reorder(uuid),
  accounting.fpa_values(uuid), accounting.fpa_actual(uuid, uuid, uuid, date, date), accounting.fpa_through(date),
  accounting.fpa_grid(uuid, uuid, date), accounting.fpa_editable(uuid, uuid)
  FROM PUBLIC, anon, authenticated;

REVOKE ALL ON FUNCTION
  accounting.fpa_save_plan(uuid, uuid, text, date, integer, text), accounting.fpa_delete_plan(uuid, uuid),
  accounting.fpa_create_version(uuid, uuid, text, text), accounting.fpa_copy_version(uuid, uuid, text, text),
  accounting.fpa_set_status(uuid, uuid, text), accounting.fpa_delete_version(uuid, uuid),
  accounting.fpa_save_driver(uuid, uuid, uuid, text, text, text, text, numeric[]), accounting.fpa_delete_driver(uuid, uuid),
  accounting.fpa_refresh_drivers(uuid, uuid, date),
  accounting.fpa_save_line(uuid, uuid, uuid, text, uuid, uuid, text, numeric[], numeric, numeric, text),
  accounting.fpa_delete_line(uuid, uuid), accounting.fpa_overview(uuid), accounting.fpa_version(uuid, uuid, date),
  accounting.fpa_variance(uuid, uuid, date, text), accounting.fpa_drilldown(uuid, uuid, date, date),
  accounting.fpa_compare(uuid, uuid[]), accounting.fpa_publish(uuid, uuid, text)
  FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION
  accounting.fpa_save_plan(uuid, uuid, text, date, integer, text), accounting.fpa_delete_plan(uuid, uuid),
  accounting.fpa_create_version(uuid, uuid, text, text), accounting.fpa_copy_version(uuid, uuid, text, text),
  accounting.fpa_set_status(uuid, uuid, text), accounting.fpa_delete_version(uuid, uuid),
  accounting.fpa_save_driver(uuid, uuid, uuid, text, text, text, text, numeric[]), accounting.fpa_delete_driver(uuid, uuid),
  accounting.fpa_refresh_drivers(uuid, uuid, date),
  accounting.fpa_save_line(uuid, uuid, uuid, text, uuid, uuid, text, numeric[], numeric, numeric, text),
  accounting.fpa_delete_line(uuid, uuid), accounting.fpa_overview(uuid), accounting.fpa_version(uuid, uuid, date),
  accounting.fpa_variance(uuid, uuid, date, text), accounting.fpa_drilldown(uuid, uuid, date, date),
  accounting.fpa_compare(uuid, uuid[]), accounting.fpa_publish(uuid, uuid, text)
  TO authenticated;

NOTIFY pgrst, 'reload schema';
