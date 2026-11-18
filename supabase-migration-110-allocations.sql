-- Run after supabase-migration-105 (registers source type 'allocation').
-- Automatic cost allocations (NetSuite / Intacct style).
--   A rule takes the period activity (or closing balance) of one or more source accounts, optionally only on some
--   cost centres, and spreads it over target cost centres (optionally onto a different target account) by:
--     fixed     - relative shares per target (e.g. 50/30/20 or 1/1/1)
--     statistic - a statistical account with monthly values per cost centre (square metres, usage ...)
--     headcount - employees in hr.employees on each cost centre at period end
--     account   - each target's activity on another account in the period
--   The credit side either reverses the source (credit each source account / cost centre) or goes to one offset account.
-- Step-down: rules run in step order; each step reads the ledger after earlier steps posted, so it picks up what was
--   allocated to it. A step may not send cost back to a cost centre an earlier step allocated out of (closed).
-- Rounding: largest remainder in cents (ties go to the last target), so targets always add up exactly to the source.
-- Posting: one balanced entry per rule per month via accounting.insert_entry, source 'allocation', cost centre on every
--   line, dated the month end (lock date applies). Re-running reverses the earlier entry and posts again.

CREATE TABLE accounting.statistics (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  name TEXT NOT NULL CHECK (length(trim(name)) BETWEEN 1 AND 80),
  unit TEXT CHECK (length(unit) <= 30),
  created_at TIMESTAMP DEFAULT now()
);
CREATE INDEX idx_statistics_tenant ON accounting.statistics (tenant_id);

CREATE TABLE accounting.statistic_values (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  statistic_id UUID NOT NULL REFERENCES accounting.statistics(id) ON DELETE CASCADE,
  cost_center_id UUID NOT NULL REFERENCES accounting.cost_centers(id) ON DELETE CASCADE,
  month DATE NOT NULL CHECK (month = date_trunc('month', month)::date),
  value NUMERIC(18, 4) NOT NULL CHECK (value >= 0),
  UNIQUE (statistic_id, cost_center_id, month)
);
CREATE INDEX idx_statistic_values_tenant ON accounting.statistic_values (tenant_id);
CREATE INDEX idx_statistic_values_cc ON accounting.statistic_values (cost_center_id);

CREATE TABLE accounting.allocation_rules (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  name TEXT NOT NULL CHECK (length(trim(name)) BETWEEN 1 AND 120),
  step INTEGER NOT NULL DEFAULT 1 CHECK (step BETWEEN 1 AND 999),
  basis TEXT NOT NULL CHECK (basis IN ('fixed', 'statistic', 'headcount', 'account')),
  source_mode TEXT NOT NULL DEFAULT 'activity' CHECK (source_mode IN ('activity', 'balance')),
  statistic_id UUID REFERENCES accounting.statistics(id),
  driver_account_id UUID REFERENCES accounting.accounts(id),
  credit_mode TEXT NOT NULL DEFAULT 'reverse' CHECK (credit_mode IN ('reverse', 'offset')),
  offset_account_id UUID REFERENCES accounting.accounts(id),
  active BOOLEAN NOT NULL DEFAULT true,
  note TEXT CHECK (length(note) <= 500),
  created_by UUID,
  created_at TIMESTAMP DEFAULT now()
);
CREATE INDEX idx_allocation_rules_tenant ON accounting.allocation_rules (tenant_id, step);
CREATE INDEX idx_allocation_rules_statistic ON accounting.allocation_rules (statistic_id);
CREATE INDEX idx_allocation_rules_driver ON accounting.allocation_rules (driver_account_id);
CREATE INDEX idx_allocation_rules_offset ON accounting.allocation_rules (offset_account_id);

CREATE TABLE accounting.allocation_rule_accounts (
  rule_id UUID NOT NULL REFERENCES accounting.allocation_rules(id) ON DELETE CASCADE,
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  account_id UUID NOT NULL REFERENCES accounting.accounts(id),
  PRIMARY KEY (rule_id, account_id)
);
CREATE INDEX idx_allocation_rule_accounts_tenant ON accounting.allocation_rule_accounts (tenant_id);
CREATE INDEX idx_allocation_rule_accounts_account ON accounting.allocation_rule_accounts (account_id);

CREATE TABLE accounting.allocation_rule_cost_centers (
  rule_id UUID NOT NULL REFERENCES accounting.allocation_rules(id) ON DELETE CASCADE,
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  cost_center_id UUID NOT NULL REFERENCES accounting.cost_centers(id) ON DELETE CASCADE,
  PRIMARY KEY (rule_id, cost_center_id)
);
CREATE INDEX idx_allocation_rule_cc_tenant ON accounting.allocation_rule_cost_centers (tenant_id);
CREATE INDEX idx_allocation_rule_cc_cc ON accounting.allocation_rule_cost_centers (cost_center_id);

CREATE TABLE accounting.allocation_targets (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  rule_id UUID NOT NULL REFERENCES accounting.allocation_rules(id) ON DELETE CASCADE,
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  position INTEGER NOT NULL,
  cost_center_id UUID NOT NULL REFERENCES accounting.cost_centers(id) ON DELETE CASCADE,
  account_id UUID REFERENCES accounting.accounts(id),      -- NULL: same account as the source
  share NUMERIC(18, 6) CHECK (share IS NULL OR share > 0),  -- fixed basis only
  UNIQUE (rule_id, cost_center_id)
);
CREATE INDEX idx_allocation_targets_tenant ON accounting.allocation_targets (tenant_id);
CREATE INDEX idx_allocation_targets_cc ON accounting.allocation_targets (cost_center_id);
CREATE INDEX idx_allocation_targets_account ON accounting.allocation_targets (account_id);

CREATE TABLE accounting.allocation_runs (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  rule_id UUID NOT NULL REFERENCES accounting.allocation_rules(id),
  period_start DATE NOT NULL,
  period_end DATE NOT NULL,
  amount NUMERIC(14, 2) NOT NULL DEFAULT 0,
  entry_id UUID REFERENCES accounting.journal_entries(id),
  status TEXT NOT NULL DEFAULT 'posted' CHECK (status IN ('posted', 'reversed')),
  reversal_entry_id UUID REFERENCES accounting.journal_entries(id),
  reversed_at TIMESTAMP,
  created_by UUID,
  created_at TIMESTAMP DEFAULT now()
);
CREATE UNIQUE INDEX allocation_runs_one_posted ON accounting.allocation_runs (rule_id, period_start) WHERE status = 'posted';
CREATE INDEX idx_allocation_runs_tenant ON accounting.allocation_runs (tenant_id, period_start);
CREATE INDEX idx_allocation_runs_entry ON accounting.allocation_runs (entry_id);
CREATE INDEX idx_allocation_runs_reversal ON accounting.allocation_runs (reversal_entry_id);

ALTER TABLE accounting.statistics ENABLE ROW LEVEL SECURITY;
ALTER TABLE accounting.statistic_values ENABLE ROW LEVEL SECURITY;
ALTER TABLE accounting.allocation_rules ENABLE ROW LEVEL SECURITY;
ALTER TABLE accounting.allocation_rule_accounts ENABLE ROW LEVEL SECURITY;
ALTER TABLE accounting.allocation_rule_cost_centers ENABLE ROW LEVEL SECURITY;
ALTER TABLE accounting.allocation_targets ENABLE ROW LEVEL SECURITY;
ALTER TABLE accounting.allocation_runs ENABLE ROW LEVEL SECURITY;
CREATE POLICY tenant_rows ON accounting.statistics FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = (select auth.uid())));
CREATE POLICY tenant_rows ON accounting.statistic_values FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = (select auth.uid())));
CREATE POLICY tenant_rows ON accounting.allocation_rules FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = (select auth.uid())));
CREATE POLICY tenant_rows ON accounting.allocation_rule_accounts FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = (select auth.uid())));
CREATE POLICY tenant_rows ON accounting.allocation_rule_cost_centers FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = (select auth.uid())));
CREATE POLICY tenant_rows ON accounting.allocation_targets FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = (select auth.uid())));
CREATE POLICY tenant_rows ON accounting.allocation_runs FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = (select auth.uid())));
GRANT SELECT ON accounting.statistics, accounting.statistic_values, accounting.allocation_rules,
  accounting.allocation_rule_accounts, accounting.allocation_rule_cost_centers, accounting.allocation_targets,
  accounting.allocation_runs TO authenticated;
CREATE TRIGGER audit_row AFTER INSERT OR UPDATE OR DELETE ON accounting.allocation_rules
  FOR EACH ROW EXECUTE FUNCTION accounting.audit_row();
CREATE TRIGGER audit_row AFTER INSERT OR UPDATE OR DELETE ON accounting.allocation_runs
  FOR EACH ROW EXECUTE FUNCTION accounting.audit_row();

-- ---------------------------------------------------------------- setup

CREATE FUNCTION accounting.save_statistic(p_tenant uuid, p_statistic uuid, p_name text, p_unit text)
 RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  v_id UUID := p_statistic;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF length(trim(coalesce(p_name, ''))) NOT BETWEEN 1 AND 80 THEN
    RAISE EXCEPTION 'Enter a name for the statistic (up to 80 characters)';
  END IF;
  IF v_id IS NULL THEN
    INSERT INTO accounting.statistics (tenant_id, name, unit) VALUES (p_tenant, trim(p_name), nullif(trim(p_unit), ''))
      RETURNING id INTO v_id;
  ELSE
    UPDATE accounting.statistics SET name = trim(p_name), unit = nullif(trim(p_unit), '')
      WHERE id = v_id AND tenant_id = p_tenant;
    IF NOT FOUND THEN
      RAISE EXCEPTION 'Statistic not found';
    END IF;
  END IF;
  RETURN v_id;
END;
$function$;

CREATE FUNCTION accounting.delete_statistic(p_tenant uuid, p_statistic uuid)
 RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF EXISTS (SELECT 1 FROM accounting.allocation_rules WHERE statistic_id = p_statistic AND tenant_id = p_tenant) THEN
    RAISE EXCEPTION 'An allocation rule uses this statistic. Change the rule first.';
  END IF;
  DELETE FROM accounting.statistics WHERE id = p_statistic AND tenant_id = p_tenant;
END;
$function$;

-- p_values: [{cost_center_id, value}] for one month. A blank value removes it.
CREATE FUNCTION accounting.set_statistic_values(p_tenant uuid, p_statistic uuid, p_month date, p_values jsonb)
 RETURNS integer LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  v_month DATE := date_trunc('month', p_month)::date;
  v RECORD;
  n INTEGER := 0;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF NOT EXISTS (SELECT 1 FROM accounting.statistics WHERE id = p_statistic AND tenant_id = p_tenant) THEN
    RAISE EXCEPTION 'Statistic not found';
  END IF;
  IF v_month IS NULL THEN
    RAISE EXCEPTION 'Choose a month';
  END IF;
  FOR v IN SELECT * FROM jsonb_to_recordset(coalesce(p_values, '[]')) AS x(cost_center_id uuid, value numeric) LOOP
    IF NOT EXISTS (SELECT 1 FROM accounting.cost_centers WHERE id = v.cost_center_id AND tenant_id = p_tenant) THEN
      RAISE EXCEPTION 'Cost center not found';
    END IF;
    IF v.value IS NULL THEN
      DELETE FROM accounting.statistic_values
        WHERE statistic_id = p_statistic AND cost_center_id = v.cost_center_id AND month = v_month;
    ELSIF v.value < 0 THEN
      RAISE EXCEPTION 'Statistic values cannot be negative';
    ELSE
      INSERT INTO accounting.statistic_values (tenant_id, statistic_id, cost_center_id, month, value)
        VALUES (p_tenant, p_statistic, v.cost_center_id, v_month, v.value)
        ON CONFLICT (statistic_id, cost_center_id, month) DO UPDATE SET value = EXCLUDED.value;
      n := n + 1;
    END IF;
  END LOOP;
  RETURN n;
END;
$function$;

-- p_targets: [{cost_center_id, account_id (optional), share (fixed basis)}]
CREATE FUNCTION accounting.save_allocation_rule(p_tenant uuid, p_rule uuid, p_name text, p_step integer, p_basis text,
  p_source_mode text, p_source_accounts uuid[], p_source_cost_centers uuid[], p_targets jsonb, p_statistic uuid,
  p_driver_account uuid, p_credit_mode text, p_offset_account uuid, p_active boolean, p_note text)
 RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  v_id UUID := p_rule;
  t RECORD;
  i INTEGER := 0;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF length(trim(coalesce(p_name, ''))) NOT BETWEEN 1 AND 120 THEN
    RAISE EXCEPTION 'Enter a name for the rule';
  END IF;
  IF p_step IS NULL OR p_step NOT BETWEEN 1 AND 999 THEN
    RAISE EXCEPTION 'Step must be between 1 and 999';
  END IF;
  IF p_basis NOT IN ('fixed', 'statistic', 'headcount', 'account') THEN
    RAISE EXCEPTION 'Choose how to split the cost';
  END IF;
  IF coalesce(p_source_mode, '') NOT IN ('activity', 'balance') THEN
    RAISE EXCEPTION 'Choose period activity or closing balance';
  END IF;
  IF coalesce(cardinality(p_source_accounts), 0) = 0 THEN
    RAISE EXCEPTION 'Choose at least one source account';
  END IF;
  IF EXISTS (SELECT 1 FROM unnest(p_source_accounts) a
             WHERE NOT EXISTS (SELECT 1 FROM accounting.accounts x WHERE x.id = a AND x.tenant_id = p_tenant)) THEN
    RAISE EXCEPTION 'Account not found';
  END IF;
  IF EXISTS (SELECT 1 FROM unnest(coalesce(p_source_cost_centers, '{}')) c
             WHERE NOT EXISTS (SELECT 1 FROM accounting.cost_centers x WHERE x.id = c AND x.tenant_id = p_tenant)) THEN
    RAISE EXCEPTION 'Cost center not found';
  END IF;
  IF p_basis = 'statistic' AND NOT EXISTS (SELECT 1 FROM accounting.statistics WHERE id = p_statistic AND tenant_id = p_tenant) THEN
    RAISE EXCEPTION 'Choose the statistic to split by';
  END IF;
  IF p_basis = 'account' AND NOT EXISTS (SELECT 1 FROM accounting.accounts WHERE id = p_driver_account AND tenant_id = p_tenant) THEN
    RAISE EXCEPTION 'Choose the account whose activity drives the split';
  END IF;
  IF coalesce(p_credit_mode, '') NOT IN ('reverse', 'offset') THEN
    RAISE EXCEPTION 'Choose how the source is credited';
  END IF;
  IF p_credit_mode = 'offset' AND NOT EXISTS (SELECT 1 FROM accounting.accounts WHERE id = p_offset_account AND tenant_id = p_tenant) THEN
    RAISE EXCEPTION 'Choose the offset account';
  END IF;
  IF jsonb_typeof(p_targets) <> 'array' OR jsonb_array_length(p_targets) = 0 THEN
    RAISE EXCEPTION 'Add at least one target cost centre';
  END IF;

  IF v_id IS NULL THEN
    INSERT INTO accounting.allocation_rules (tenant_id, name, step, basis, source_mode, statistic_id, driver_account_id,
        credit_mode, offset_account_id, active, note, created_by)
      VALUES (p_tenant, trim(p_name), p_step, p_basis, p_source_mode,
        CASE WHEN p_basis = 'statistic' THEN p_statistic END, CASE WHEN p_basis = 'account' THEN p_driver_account END,
        p_credit_mode, CASE WHEN p_credit_mode = 'offset' THEN p_offset_account END, coalesce(p_active, true),
        nullif(trim(p_note), ''), (select auth.uid()))
      RETURNING id INTO v_id;
  ELSE
    UPDATE accounting.allocation_rules SET name = trim(p_name), step = p_step, basis = p_basis, source_mode = p_source_mode,
        statistic_id = CASE WHEN p_basis = 'statistic' THEN p_statistic END,
        driver_account_id = CASE WHEN p_basis = 'account' THEN p_driver_account END,
        credit_mode = p_credit_mode, offset_account_id = CASE WHEN p_credit_mode = 'offset' THEN p_offset_account END,
        active = coalesce(p_active, true), note = nullif(trim(p_note), '')
      WHERE id = v_id AND tenant_id = p_tenant;
    IF NOT FOUND THEN
      RAISE EXCEPTION 'Rule not found';
    END IF;
    DELETE FROM accounting.allocation_rule_accounts WHERE rule_id = v_id;
    DELETE FROM accounting.allocation_rule_cost_centers WHERE rule_id = v_id;
    DELETE FROM accounting.allocation_targets WHERE rule_id = v_id;
  END IF;

  INSERT INTO accounting.allocation_rule_accounts (rule_id, tenant_id, account_id)
    SELECT DISTINCT v_id, p_tenant, a FROM unnest(p_source_accounts) a;
  INSERT INTO accounting.allocation_rule_cost_centers (rule_id, tenant_id, cost_center_id)
    SELECT DISTINCT v_id, p_tenant, c FROM unnest(coalesce(p_source_cost_centers, '{}')) c;

  FOR t IN SELECT * FROM jsonb_to_recordset(p_targets) AS x(cost_center_id uuid, account_id uuid, share numeric) LOOP
    i := i + 1;
    IF NOT EXISTS (SELECT 1 FROM accounting.cost_centers WHERE id = t.cost_center_id AND tenant_id = p_tenant) THEN
      RAISE EXCEPTION 'Choose a cost centre for target %', i;
    END IF;
    IF t.cost_center_id = ANY (coalesce(p_source_cost_centers, '{}')) THEN
      RAISE EXCEPTION 'A cost centre cannot be both a source and a target of the same rule';
    END IF;
    IF t.account_id IS NOT NULL AND NOT EXISTS (SELECT 1 FROM accounting.accounts WHERE id = t.account_id AND tenant_id = p_tenant) THEN
      RAISE EXCEPTION 'Account not found';
    END IF;
    IF p_basis = 'fixed' AND (t.share IS NULL OR t.share <= 0) THEN
      RAISE EXCEPTION 'Give every target a share above zero';
    END IF;
    IF EXISTS (SELECT 1 FROM accounting.allocation_targets WHERE rule_id = v_id AND cost_center_id = t.cost_center_id) THEN
      RAISE EXCEPTION 'Each target cost centre can appear only once';
    END IF;
    INSERT INTO accounting.allocation_targets (rule_id, tenant_id, position, cost_center_id, account_id, share)
      VALUES (v_id, p_tenant, i, t.cost_center_id, t.account_id, CASE WHEN p_basis = 'fixed' THEN t.share END);
  END LOOP;
  RETURN v_id;
END;
$function$;

CREATE FUNCTION accounting.delete_allocation_rule(p_tenant uuid, p_rule uuid)
 RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF EXISTS (SELECT 1 FROM accounting.allocation_runs WHERE rule_id = p_rule AND tenant_id = p_tenant) THEN
    RAISE EXCEPTION 'This rule has been run, so it is kept for the history. Switch it off instead.';
  END IF;
  DELETE FROM accounting.allocation_rules WHERE id = p_rule AND tenant_id = p_tenant;
END;
$function$;

-- ---------------------------------------------------------------- engine (internal, no direct access)

-- Works out one rule's balanced lines for a period from the ledger as it stands. Lines carry extra keys
-- (exact, weight, side) for the preview; insert_entry ignores them.
CREATE FUNCTION accounting.allocation_compute(p_tenant uuid, p_rule uuid, p_from date, p_to date)
 RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  r accounting.allocation_rules;
  v_w JSONB;
  v_total_w NUMERIC;
  v_lines JSONB := '[]';
  v_amount NUMERIC := 0;
  v_closed TEXT;
  a RECORD;
  v_sign INTEGER;
  v_cents NUMERIC;
  v_has_cc BOOLEAN;
BEGIN
  SELECT * INTO r FROM accounting.allocation_rules WHERE id = p_rule AND tenant_id = p_tenant;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Rule not found';
  END IF;

  -- Step-down: no target may be a cost centre an earlier active step allocated out of
  SELECT string_agg(DISTINCT cc.name, ', ') INTO v_closed
    FROM accounting.allocation_targets t
    JOIN accounting.allocation_rule_cost_centers s ON s.cost_center_id = t.cost_center_id
    JOIN accounting.allocation_rules o ON o.id = s.rule_id AND o.active AND o.tenant_id = p_tenant
      AND o.id <> r.id AND (o.step < r.step OR (o.step = r.step AND o.created_at < r.created_at))
    JOIN accounting.cost_centers cc ON cc.id = t.cost_center_id
    WHERE t.rule_id = r.id;
  IF v_closed IS NOT NULL THEN
    RAISE EXCEPTION '"%" would send cost back to % which an earlier step already allocated out of. Remove that target or move the rule to an earlier step.', r.name, v_closed;
  END IF;

  SELECT jsonb_agg(jsonb_build_object('i', x.position, 'cc', x.cost_center_id, 'acct', x.account_id, 'w', x.w) ORDER BY x.position),
         sum(x.w)
    INTO v_w, v_total_w
    FROM (
      SELECT t.position, t.cost_center_id, t.account_id,
        CASE r.basis
          WHEN 'fixed' THEN t.share
          WHEN 'statistic' THEN (SELECT coalesce(sum(v.value), 0) FROM accounting.statistic_values v
              WHERE v.statistic_id = r.statistic_id AND v.cost_center_id = t.cost_center_id
                AND v.month BETWEEN date_trunc('month', p_from)::date AND p_to)
          WHEN 'headcount' THEN (SELECT count(*) FROM hr.employees e
              WHERE e.tenant_id = p_tenant AND e.cost_center_id = t.cost_center_id
                AND (e.start_date IS NULL OR e.start_date <= p_to) AND (e.end_date IS NULL OR e.end_date >= p_to))
          WHEN 'account' THEN (SELECT abs(coalesce(sum(l.debit - l.credit), 0)) FROM accounting.journal_lines l
              JOIN accounting.journal_entries e ON e.id = l.entry_id
              WHERE l.tenant_id = p_tenant AND l.account_id = r.driver_account_id AND l.cost_center_id = t.cost_center_id
                AND e.entry_date BETWEEN p_from AND p_to)
        END AS w
      FROM accounting.allocation_targets t WHERE t.rule_id = r.id
    ) x;
  IF v_w IS NULL THEN
    RAISE EXCEPTION '"%" has no target cost centres', r.name;
  END IF;
  IF coalesce(v_total_w, 0) <= 0 THEN
    RAISE EXCEPTION '"%": the basis is zero for every target in this period%', r.name,
      CASE r.basis WHEN 'statistic' THEN '. Enter the statistic values for the month.'
                   WHEN 'headcount' THEN '. No employees are on the target cost centres.'
                   WHEN 'account' THEN '. The driver account has no activity on the targets.' ELSE '.' END;
  END IF;

  v_has_cc := EXISTS (SELECT 1 FROM accounting.allocation_rule_cost_centers WHERE rule_id = r.id);

  FOR a IN
    SELECT l.account_id, round(sum(l.debit - l.credit), 2) AS amt
      FROM accounting.journal_lines l
      JOIN accounting.journal_entries e ON e.id = l.entry_id
      WHERE l.tenant_id = p_tenant
        AND l.account_id IN (SELECT account_id FROM accounting.allocation_rule_accounts WHERE rule_id = r.id)
        AND (NOT v_has_cc OR l.cost_center_id IN (SELECT cost_center_id FROM accounting.allocation_rule_cost_centers WHERE rule_id = r.id))
        AND e.entry_date <= p_to AND (r.source_mode = 'balance' OR e.entry_date >= p_from)
        AND NOT (e.source_type = 'allocation' AND e.source_id IN
                 (SELECT id FROM accounting.allocation_runs WHERE rule_id = r.id AND period_start = p_from))
      GROUP BY l.account_id
      HAVING round(sum(l.debit - l.credit), 2) <> 0
      ORDER BY l.account_id
  LOOP
    v_sign := sign(a.amt);
    v_cents := abs(a.amt) * 100;
    v_amount := v_amount + abs(a.amt);

    -- Target side: largest remainder in cents
    v_lines := v_lines || coalesce((
      WITH t AS (SELECT * FROM jsonb_to_recordset(v_w) AS x(i int, cc uuid, acct uuid, w numeric)),
      c AS (SELECT t.*, v_cents * t.w / v_total_w AS ex, floor(v_cents * t.w / v_total_w) AS fl FROM t),
      k AS (SELECT c.*, row_number() OVER (ORDER BY c.ex - c.fl DESC, c.i DESC) AS rk, v_cents - sum(c.fl) OVER () AS lft FROM c),
      f AS (SELECT k.*, round((k.fl + CASE WHEN k.rk <= k.lft THEN 1 ELSE 0 END) / 100.0, 2) AS amt FROM k)
      SELECT jsonb_agg(jsonb_build_object(
          'side', 'target', 'source_account_id', a.account_id,
          'account_id', coalesce(f.acct, a.account_id), 'cost_center_id', f.cc,
          'debit', CASE WHEN v_sign > 0 THEN f.amt ELSE 0 END, 'credit', CASE WHEN v_sign < 0 THEN f.amt ELSE 0 END,
          'exact', round(f.ex / 100.0, 6), 'weight', f.w, 'share_pct', round(f.w * 100 / v_total_w, 4)) ORDER BY f.i)
        FILTER (WHERE f.amt > 0)
      FROM f), '[]');

    -- Credit side
    IF r.credit_mode = 'offset' THEN
      v_lines := v_lines || jsonb_build_array(jsonb_build_object('side', 'source', 'source_account_id', a.account_id,
        'account_id', r.offset_account_id, 'cost_center_id', NULL,
        'debit', CASE WHEN v_sign < 0 THEN abs(a.amt) ELSE 0 END, 'credit', CASE WHEN v_sign > 0 THEN abs(a.amt) ELSE 0 END));
    ELSE
      v_lines := v_lines || coalesce((
        SELECT jsonb_agg(jsonb_build_object('side', 'source', 'source_account_id', a.account_id,
            'account_id', a.account_id, 'cost_center_id', g.cc,
            'debit', CASE WHEN g.amt < 0 THEN -g.amt ELSE 0 END, 'credit', CASE WHEN g.amt > 0 THEN g.amt ELSE 0 END)
            ORDER BY g.cc NULLS FIRST)
        FROM (
          SELECT l.cost_center_id AS cc, round(sum(l.debit - l.credit), 2) AS amt
            FROM accounting.journal_lines l
            JOIN accounting.journal_entries e ON e.id = l.entry_id
            WHERE l.tenant_id = p_tenant AND l.account_id = a.account_id
              AND (NOT v_has_cc OR l.cost_center_id IN (SELECT cost_center_id FROM accounting.allocation_rule_cost_centers WHERE rule_id = r.id))
              AND e.entry_date <= p_to AND (r.source_mode = 'balance' OR e.entry_date >= p_from)
              AND NOT (e.source_type = 'allocation' AND e.source_id IN
                       (SELECT id FROM accounting.allocation_runs WHERE rule_id = r.id AND period_start = p_from))
            GROUP BY l.cost_center_id
            HAVING round(sum(l.debit - l.credit), 2) <> 0
        ) g), '[]');
    END IF;
  END LOOP;

  RETURN jsonb_build_object('rule_id', r.id, 'name', r.name, 'step', r.step, 'amount', v_amount, 'lines', v_lines);
END;
$function$;

CREATE FUNCTION accounting.allocation_reverse_run(p_tenant uuid, p_run uuid, p_date date)
 RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  run accounting.allocation_runs;
  v_entry UUID;
BEGIN
  SELECT * INTO run FROM accounting.allocation_runs WHERE id = p_run AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Allocation run not found';
  END IF;
  IF run.status <> 'posted' THEN
    RAISE EXCEPTION 'This allocation has already been reversed';
  END IF;
  IF run.entry_id IS NOT NULL THEN
    v_entry := accounting.insert_entry(p_tenant, coalesce(p_date, run.period_end),
      'Reversal: ' || (SELECT memo FROM accounting.journal_entries WHERE id = run.entry_id),
      'allocation', run.id, run.entry_id,
      (SELECT jsonb_agg(jsonb_build_object('account_id', l.account_id, 'debit', l.credit, 'credit', l.debit,
                                           'cost_center_id', l.cost_center_id))
         FROM accounting.journal_lines l WHERE l.entry_id = run.entry_id));
  END IF;
  UPDATE accounting.allocation_runs SET status = 'reversed', reversal_entry_id = v_entry, reversed_at = now() WHERE id = run.id;
  RETURN v_entry;
END;
$function$;

-- Runs one rule (p_rule) or every active rule in step order for the month containing p_month.
-- p_rerun: reverse what was posted for these rules this month first, then post again; otherwise refuse.
CREATE FUNCTION accounting.allocation_post(p_tenant uuid, p_month date, p_rule uuid, p_rerun boolean)
 RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  v_from DATE := date_trunc('month', p_month)::date;
  v_to DATE := (date_trunc('month', p_month) + interval '1 month - 1 day')::date;
  v_rules UUID[];
  v_done TEXT;
  x RECORD;
  v_res JSONB;
  v_out JSONB := '[]';
  v_run UUID;
  v_entry UUID;
BEGIN
  IF p_month IS NULL THEN
    RAISE EXCEPTION 'Choose a month';
  END IF;
  IF p_rule IS NOT NULL THEN
    IF NOT EXISTS (SELECT 1 FROM accounting.allocation_rules WHERE id = p_rule AND tenant_id = p_tenant) THEN
      RAISE EXCEPTION 'Rule not found';
    END IF;
    v_rules := ARRAY[p_rule];
  ELSE
    SELECT array_agg(id ORDER BY step, created_at) INTO v_rules
      FROM accounting.allocation_rules WHERE tenant_id = p_tenant AND active;
    IF v_rules IS NULL THEN
      RAISE EXCEPTION 'There are no active allocation rules';
    END IF;
  END IF;

  SELECT string_agg(r.name, ', ') INTO v_done FROM accounting.allocation_runs run
    JOIN accounting.allocation_rules r ON r.id = run.rule_id
    WHERE run.rule_id = ANY (v_rules) AND run.period_start = v_from AND run.status = 'posted';
  IF v_done IS NOT NULL AND NOT coalesce(p_rerun, false) THEN
    RAISE EXCEPTION 'Already run for %: %. Choose re-run to reverse and post again.', to_char(v_from, 'FMMonth YYYY'), v_done;
  END IF;

  -- Undo later steps first
  FOR x IN SELECT run.id FROM accounting.allocation_runs run JOIN accounting.allocation_rules r ON r.id = run.rule_id
           WHERE run.rule_id = ANY (v_rules) AND run.period_start = v_from AND run.status = 'posted'
           ORDER BY r.step DESC, r.created_at DESC LOOP
    PERFORM accounting.allocation_reverse_run(p_tenant, x.id, v_to);
  END LOOP;

  FOR x IN SELECT r.id, r.name FROM accounting.allocation_rules r WHERE r.id = ANY (v_rules) ORDER BY r.step, r.created_at LOOP
    v_res := accounting.allocation_compute(p_tenant, x.id, v_from, v_to);
    IF (v_res->>'amount')::numeric = 0 THEN
      v_out := v_out || jsonb_build_array(v_res || jsonb_build_object('skipped', true));
      CONTINUE;
    END IF;
    INSERT INTO accounting.allocation_runs (tenant_id, rule_id, period_start, period_end, amount, created_by)
      VALUES (p_tenant, x.id, v_from, v_to, (v_res->>'amount')::numeric, (select auth.uid()))
      RETURNING id INTO v_run;
    v_entry := accounting.insert_entry(p_tenant, v_to, 'Allocation: ' || x.name || ' - ' || to_char(v_from, 'FMMonth YYYY'),
      'allocation', v_run, NULL, v_res->'lines');
    UPDATE accounting.allocation_runs SET entry_id = v_entry WHERE id = v_run;
    v_out := v_out || jsonb_build_array(v_res || jsonb_build_object('run_id', v_run, 'entry_id', v_entry,
      'entry_number', (SELECT entry_number FROM accounting.journal_entries WHERE id = v_entry)));
  END LOOP;
  RETURN jsonb_build_object('period_start', v_from, 'period_end', v_to, 'results', v_out);
END;
$function$;

-- ---------------------------------------------------------------- public

-- Shows exactly what a run would post (as a re-run, so earlier steps feed later ones), then rolls it all back.
CREATE FUNCTION accounting.preview_allocations(p_tenant uuid, p_month date, p_rule uuid)
 RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  v_res JSONB;
  v_from DATE := date_trunc('month', p_month)::date;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  BEGIN
    v_res := accounting.allocation_post(p_tenant, p_month, p_rule, true);
    RAISE EXCEPTION 'allocation preview' USING ERRCODE = 'AL000';
  EXCEPTION WHEN SQLSTATE 'AL000' THEN
    NULL;  -- everything posted above is rolled back; v_res keeps the result
  END;
  RETURN v_res || jsonb_build_object('already_run', coalesce((
    SELECT jsonb_agg(run.rule_id) FROM accounting.allocation_runs run
    WHERE run.tenant_id = p_tenant AND run.period_start = v_from AND run.status = 'posted'
      AND (p_rule IS NULL OR run.rule_id = p_rule)), '[]'));
END;
$function$;

CREATE FUNCTION accounting.run_allocations(p_tenant uuid, p_month date, p_rule uuid, p_rerun boolean)
 RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  RETURN accounting.allocation_post(p_tenant, p_month, p_rule, p_rerun);
END;
$function$;

CREATE FUNCTION accounting.reverse_allocation_run(p_tenant uuid, p_run uuid, p_date date)
 RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  RETURN accounting.allocation_reverse_run(p_tenant, p_run, p_date);
END;
$function$;

CREATE FUNCTION accounting.allocations_overview(p_tenant uuid)
 RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
BEGIN
  PERFORM accounting.require_member(p_tenant);
  RETURN jsonb_build_object(
    'rules', coalesce((SELECT jsonb_agg(jsonb_build_object(
        'id', r.id, 'name', r.name, 'step', r.step, 'basis', r.basis, 'source_mode', r.source_mode,
        'statistic_id', r.statistic_id, 'driver_account_id', r.driver_account_id, 'credit_mode', r.credit_mode,
        'offset_account_id', r.offset_account_id, 'active', r.active, 'note', r.note,
        'source_accounts', coalesce((SELECT jsonb_agg(account_id) FROM accounting.allocation_rule_accounts WHERE rule_id = r.id), '[]'),
        'source_cost_centers', coalesce((SELECT jsonb_agg(cost_center_id) FROM accounting.allocation_rule_cost_centers WHERE rule_id = r.id), '[]'),
        'targets', coalesce((SELECT jsonb_agg(jsonb_build_object('cost_center_id', t.cost_center_id, 'account_id', t.account_id,
            'share', t.share) ORDER BY t.position) FROM accounting.allocation_targets t WHERE t.rule_id = r.id), '[]')
      ) ORDER BY r.step, r.created_at) FROM accounting.allocation_rules r WHERE r.tenant_id = p_tenant), '[]'),
    'statistics', coalesce((SELECT jsonb_agg(jsonb_build_object('id', s.id, 'name', s.name, 'unit', s.unit,
        'values', coalesce((SELECT jsonb_agg(jsonb_build_object('cost_center_id', v.cost_center_id, 'month', v.month, 'value', v.value))
          FROM accounting.statistic_values v WHERE v.statistic_id = s.id AND v.month >= (current_date - interval '24 months')), '[]')
      ) ORDER BY s.name) FROM accounting.statistics s WHERE s.tenant_id = p_tenant), '[]'),
    'runs', coalesce((SELECT jsonb_agg(jsonb_build_object('id', run.id, 'rule_id', run.rule_id, 'rule', r.name,
        'period_start', run.period_start, 'period_end', run.period_end, 'amount', run.amount, 'status', run.status,
        'entry_number', e.entry_number, 'reversal_number', re.entry_number, 'created_at', run.created_at)
        ORDER BY run.created_at DESC)
      FROM (SELECT * FROM accounting.allocation_runs WHERE tenant_id = p_tenant ORDER BY created_at DESC LIMIT 200) run
      JOIN accounting.allocation_rules r ON r.id = run.rule_id
      LEFT JOIN accounting.journal_entries e ON e.id = run.entry_id
      LEFT JOIN accounting.journal_entries re ON re.id = run.reversal_entry_id), '[]'),
    'accounts', coalesce((SELECT jsonb_agg(jsonb_build_object('id', a.id, 'code', a.code, 'name', a.name, 'type', a.type) ORDER BY a.code)
      FROM accounting.accounts a WHERE a.tenant_id = p_tenant AND a.is_active), '[]'),
    'cost_centers', coalesce((SELECT jsonb_agg(jsonb_build_object('id', c.id, 'code', c.code, 'name', c.name,
        'headcount', (SELECT count(*) FROM hr.employees e WHERE e.tenant_id = p_tenant AND e.cost_center_id = c.id
                        AND (e.end_date IS NULL OR e.end_date >= current_date))) ORDER BY c.code, c.name)
      FROM accounting.cost_centers c WHERE c.tenant_id = p_tenant AND c.is_active), '[]'),
    'lock_date', (SELECT lock_date FROM accounting.settings WHERE tenant_id = p_tenant)
  );
END;
$function$;

REVOKE EXECUTE ON FUNCTION
  accounting.allocation_compute(uuid, uuid, date, date),
  accounting.allocation_reverse_run(uuid, uuid, date),
  accounting.allocation_post(uuid, date, uuid, boolean)
  FROM PUBLIC, anon, authenticated;
REVOKE EXECUTE ON FUNCTION
  accounting.save_statistic(uuid, uuid, text, text), accounting.delete_statistic(uuid, uuid),
  accounting.set_statistic_values(uuid, uuid, date, jsonb),
  accounting.save_allocation_rule(uuid, uuid, text, integer, text, text, uuid[], uuid[], jsonb, uuid, uuid, text, uuid, boolean, text),
  accounting.delete_allocation_rule(uuid, uuid), accounting.preview_allocations(uuid, date, uuid),
  accounting.run_allocations(uuid, date, uuid, boolean), accounting.reverse_allocation_run(uuid, uuid, date),
  accounting.allocations_overview(uuid)
  FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION
  accounting.save_statistic(uuid, uuid, text, text), accounting.delete_statistic(uuid, uuid),
  accounting.set_statistic_values(uuid, uuid, date, jsonb),
  accounting.save_allocation_rule(uuid, uuid, text, integer, text, text, uuid[], uuid[], jsonb, uuid, uuid, text, uuid, boolean, text),
  accounting.delete_allocation_rule(uuid, uuid), accounting.preview_allocations(uuid, date, uuid),
  accounting.run_allocations(uuid, date, uuid, boolean), accounting.reverse_allocation_run(uuid, uuid, date),
  accounting.allocations_overview(uuid)
  TO authenticated;

NOTIFY pgrst, 'reload schema';
