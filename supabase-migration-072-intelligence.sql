-- Run after supabase-migration-062a.
-- Intelligence: planning (FP&A), forecasting inputs, "Ask your business", agents that prepare
-- work for approval, and ready-made connectors with an import wizard. Everything lives in the
-- planning schema. Nothing here changes another schema's tables or functions.
--
-- * Plans are versions (budget, forecast or scenario) built from drivers: volume x price,
--   a fixed monthly amount, a percent of revenue, or headcount from HR. Typed amounts override
--   a driver for one account and month. A forecast's closed months are the actuals. A version
--   goes draft -> submitted -> approved -> locked; only drafts change.
-- * Variance is actual (the general ledger) against plan, by account or cost centre, with
--   comments, an owner and a status on each line.
-- * planning.forecast_inputs gives monthly revenue (ledger, then imported history before the
--   company started on Get-ly) and the CRM pipeline by expected close month. The statistical
--   model and its back-test run in the browser (lib/forecasting.ts) so every step can be shown.
-- * planning.ask runs one question from a fixed catalogue with checked parameters. The model only
--   picks the question and its parameters and words the answer; no model-written SQL ever runs.
-- * Agents (collections, purchasing, month-end close, spare cash) write proposals. Nothing
--   happens until an owner or admin approves, unless the company turns on auto-run for
--   collections or purchasing with a limit. Every step is in planning.agent_audit.
-- * Connectors keep their app secrets and tokens in Supabase Vault. Only owners and admins can
--   read them back, through functions the Next API routes call as that person.
-- * Imports (CSV, Excel, QuickBooks, Xero, Shopify, Stripe) all go through planning.import_rows,
--   whose dry run really creates each record inside a savepoint and rolls it back, so the
--   preview shows exactly what the import will do.

-- ============================================================================ Tables
CREATE TABLE planning.versions (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  name TEXT NOT NULL CHECK (length(btrim(name)) BETWEEN 1 AND 80),
  kind TEXT NOT NULL CHECK (kind IN ('budget', 'forecast', 'scenario')),
  scenario TEXT CHECK (scenario IN ('base', 'upside', 'downside')),
  start_month DATE NOT NULL CHECK (extract(day FROM start_month) = 1),
  months INT NOT NULL DEFAULT 12 CHECK (months BETWEEN 1 AND 36),
  status TEXT NOT NULL DEFAULT 'draft' CHECK (status IN ('draft', 'submitted', 'approved', 'locked')),
  cash_overlay BOOLEAN NOT NULL DEFAULT false,
  based_on UUID REFERENCES planning.versions(id) ON DELETE SET NULL,
  notes TEXT CHECK (length(notes) <= 2000),
  created_by UUID,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  submitted_by UUID, submitted_at TIMESTAMPTZ,
  approved_by UUID, approved_at TIMESTAMPTZ,
  locked_by UUID, locked_at TIMESTAMPTZ
);
CREATE INDEX idx_planning_versions_tenant ON planning.versions (tenant_id, created_at DESC);

CREATE TABLE planning.drivers (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  version_id UUID NOT NULL REFERENCES planning.versions(id) ON DELETE CASCADE,
  kind TEXT NOT NULL CHECK (kind IN ('volume_price', 'fixed', 'percent_of_revenue', 'headcount')),
  name TEXT NOT NULL CHECK (length(btrim(name)) BETWEEN 1 AND 80),
  account_id UUID NOT NULL REFERENCES accounting.accounts(id) ON DELETE CASCADE,
  cost_center_id UUID REFERENCES accounting.cost_centers(id) ON DELETE SET NULL,
  volume NUMERIC(14, 2), volume_growth NUMERIC(6, 2) NOT NULL DEFAULT 0,
  price NUMERIC(14, 2), price_growth NUMERIC(6, 2) NOT NULL DEFAULT 0,
  amount NUMERIC(14, 2), amount_growth NUMERIC(6, 2) NOT NULL DEFAULT 0,
  percent NUMERIC(6, 2),
  on_cost NUMERIC(6, 2) NOT NULL DEFAULT 0,
  position INT NOT NULL DEFAULT 0,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX idx_planning_drivers_version ON planning.drivers (version_id);

-- One row per account, cost centre and month for each source. 'manual' overrides the others.
CREATE TABLE planning.lines (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  version_id UUID NOT NULL REFERENCES planning.versions(id) ON DELETE CASCADE,
  account_id UUID NOT NULL REFERENCES accounting.accounts(id) ON DELETE CASCADE,
  cost_center_id UUID REFERENCES accounting.cost_centers(id) ON DELETE SET NULL,
  month DATE NOT NULL CHECK (extract(day FROM month) = 1),
  amount NUMERIC(14, 2) NOT NULL,
  source TEXT NOT NULL CHECK (source IN ('driver', 'manual', 'actual')),
  driver_id UUID REFERENCES planning.drivers(id) ON DELETE CASCADE
);
CREATE INDEX idx_planning_lines_version ON planning.lines (version_id, month);
CREATE UNIQUE INDEX uq_planning_manual_line ON planning.lines (version_id, account_id, cost_center_id, month) NULLS NOT DISTINCT
  WHERE source = 'manual';

CREATE TABLE planning.headcount (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  version_id UUID NOT NULL REFERENCES planning.versions(id) ON DELETE CASCADE,
  employee_id UUID REFERENCES hr.employees(id) ON DELETE SET NULL,
  title TEXT NOT NULL CHECK (length(btrim(title)) BETWEEN 1 AND 120),
  department TEXT CHECK (length(department) <= 80),
  cost_center_id UUID REFERENCES accounting.cost_centers(id) ON DELETE SET NULL,
  kind TEXT NOT NULL DEFAULT 'current' CHECK (kind IN ('current', 'hire', 'leaving')),
  annual_cost NUMERIC(14, 2) NOT NULL CHECK (annual_cost >= 0),
  start_month DATE NOT NULL CHECK (extract(day FROM start_month) = 1),
  end_month DATE CHECK (end_month IS NULL OR extract(day FROM end_month) = 1),
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX idx_planning_headcount_version ON planning.headcount (version_id);

CREATE TABLE planning.variance_notes (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  version_id UUID NOT NULL REFERENCES planning.versions(id) ON DELETE CASCADE,
  account_id UUID NOT NULL REFERENCES accounting.accounts(id) ON DELETE CASCADE,
  cost_center_id UUID REFERENCES accounting.cost_centers(id) ON DELETE SET NULL,
  comment TEXT NOT NULL CHECK (length(btrim(comment)) BETWEEN 1 AND 2000),
  owner_id UUID,
  status TEXT NOT NULL DEFAULT 'open' CHECK (status IN ('open', 'explained', 'action')),
  due_date DATE,
  created_by UUID, updated_by UUID,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX idx_planning_variance_notes ON planning.variance_notes (version_id, account_id);

-- Monthly totals from before the company used Get-ly, imported once, so forecasts have history
CREATE TABLE planning.history (
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  month DATE NOT NULL CHECK (extract(day FROM month) = 1),
  revenue NUMERIC(14, 2) NOT NULL DEFAULT 0,
  costs NUMERIC(14, 2) NOT NULL DEFAULT 0,
  source TEXT NOT NULL DEFAULT 'csv',
  import_id UUID,
  PRIMARY KEY (tenant_id, month)
);

CREATE TABLE planning.agent_settings (
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  agent TEXT NOT NULL CHECK (agent IN ('collections', 'purchasing', 'close', 'cash')),
  enabled BOOLEAN NOT NULL DEFAULT true,
  auto_run BOOLEAN NOT NULL DEFAULT false,
  spend_limit NUMERIC(14, 2) CHECK (spend_limit IS NULL OR spend_limit >= 0),
  updated_by UUID,
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  PRIMARY KEY (tenant_id, agent),
  CHECK (NOT auto_run OR agent IN ('collections', 'purchasing'))
);

CREATE TABLE planning.agent_proposals (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  agent TEXT NOT NULL CHECK (agent IN ('collections', 'purchasing', 'close', 'cash')),
  title TEXT NOT NULL,
  summary TEXT NOT NULL,
  items JSONB NOT NULL DEFAULT '[]'::jsonb CHECK (jsonb_typeof(items) = 'array'),
  total NUMERIC(14, 2) NOT NULL DEFAULT 0,
  currency TEXT,
  status TEXT NOT NULL DEFAULT 'pending' CHECK (status IN ('pending', 'approved', 'rejected', 'done', 'failed', 'expired')),
  dedupe_key TEXT,
  created_by UUID,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  decided_by UUID, decided_at TIMESTAMPTZ, decision_note TEXT CHECK (length(decision_note) <= 1000),
  skipped TEXT[] NOT NULL DEFAULT '{}',
  auto BOOLEAN NOT NULL DEFAULT false,
  executed_at TIMESTAMPTZ,
  result JSONB
);
CREATE INDEX idx_planning_agent_proposals ON planning.agent_proposals (tenant_id, created_at DESC);
CREATE UNIQUE INDEX uq_planning_agent_pending ON planning.agent_proposals (tenant_id, agent) WHERE status = 'pending';

CREATE TABLE planning.agent_audit (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  proposal_id UUID REFERENCES planning.agent_proposals(id) ON DELETE CASCADE,
  agent TEXT NOT NULL,
  at TIMESTAMPTZ NOT NULL DEFAULT now(),
  actor UUID,
  actor_email TEXT,
  action TEXT NOT NULL,
  detail JSONB
);
CREATE INDEX idx_planning_agent_audit ON planning.agent_audit (tenant_id, at DESC);

CREATE TABLE planning.connections (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  provider TEXT NOT NULL CHECK (provider IN ('quickbooks', 'xero', 'shopify', 'stripe')),
  status TEXT NOT NULL DEFAULT 'needs_setup' CHECK (status IN ('needs_setup', 'ready', 'connected', 'error')),
  client_id TEXT CHECK (length(client_id) <= 200),
  shop_domain TEXT CHECK (shop_domain IS NULL OR shop_domain ~ '^[a-z0-9][a-z0-9-]{0,60}\.myshopify\.com$'),
  external_id TEXT CHECK (length(external_id) <= 200),
  account_name TEXT CHECK (length(account_name) <= 200),
  client_secret_id UUID,
  token_secret_id UUID,
  token_expires_at TIMESTAMPTZ,
  oauth_state_hash TEXT,
  oauth_state_at TIMESTAMPTZ,
  last_sync_at TIMESTAMPTZ,
  last_error TEXT CHECK (length(last_error) <= 500),
  last_result JSONB,
  connected_at TIMESTAMPTZ,
  created_by UUID,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (tenant_id, provider)
);

-- What arrived from a connector's webhooks, waiting for someone to import it
CREATE TABLE planning.inbox (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  connection_id UUID NOT NULL REFERENCES planning.connections(id) ON DELETE CASCADE,
  topic TEXT NOT NULL,
  external_id TEXT,
  payload JSONB NOT NULL,
  received_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  imported_at TIMESTAMPTZ,
  UNIQUE (connection_id, topic, external_id)
);

CREATE TABLE planning.imports (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  source TEXT NOT NULL CHECK (source IN ('csv', 'excel', 'quickbooks', 'xero', 'shopify', 'stripe')),
  kind TEXT NOT NULL,
  file_name TEXT CHECK (length(file_name) <= 200),
  status TEXT NOT NULL CHECK (status IN ('imported', 'partial', 'failed')),
  rows_total INT NOT NULL DEFAULT 0,
  created INT NOT NULL DEFAULT 0,
  skipped INT NOT NULL DEFAULT 0,
  failed INT NOT NULL DEFAULT 0,
  summary JSONB,
  created_by UUID,
  created_by_email TEXT,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX idx_planning_imports ON planning.imports (tenant_id, created_at DESC);

-- Which outside record became which Get-ly record, so nothing is imported twice
CREATE TABLE planning.import_records (
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  source TEXT NOT NULL,
  kind TEXT NOT NULL,
  external_ref TEXT NOT NULL,
  record_id UUID,
  import_id UUID REFERENCES planning.imports(id) ON DELETE SET NULL,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  PRIMARY KEY (tenant_id, source, kind, external_ref)
);

-- ============================================================================ Row level security
DO $$
DECLARE t TEXT;
BEGIN
  FOREACH t IN ARRAY ARRAY['versions', 'drivers', 'lines', 'variance_notes', 'history', 'agent_settings',
    'agent_proposals', 'agent_audit', 'imports', 'import_records', 'inbox'] LOOP
    EXECUTE format('ALTER TABLE planning.%I ENABLE ROW LEVEL SECURITY', t);
    EXECUTE format('CREATE POLICY tenant_rows ON planning.%I FOR SELECT TO authenticated USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = (select auth.uid())))', t);
    EXECUTE format('GRANT SELECT ON planning.%I TO authenticated', t);
  END LOOP;
END $$;
-- Pay is private: headcount rows only for people who run payroll
ALTER TABLE planning.headcount ENABLE ROW LEVEL SECURITY;
CREATE POLICY payroll_rows ON planning.headcount FOR SELECT TO authenticated USING (hr.can_run_payroll(tenant_id));
GRANT SELECT ON planning.headcount TO authenticated;
-- Connections hold vault ids and OAuth state; read only through planning.connectors()
ALTER TABLE planning.connections ENABLE ROW LEVEL SECURITY;

-- ============================================================================ Helpers
CREATE FUNCTION planning.role_in(p_tenant UUID)
RETURNS TEXT LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE r TEXT;
BEGIN
  SELECT role INTO r FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = auth.uid();
  IF r IS NULL THEN RAISE EXCEPTION 'Not found'; END IF;
  RETURN r;
END;
$$;

CREATE FUNCTION planning.audit(p_tenant UUID, p_proposal UUID, p_agent TEXT, p_action TEXT, p_detail JSONB)
RETURNS VOID LANGUAGE sql SECURITY DEFINER SET search_path = ''
AS $$
  INSERT INTO planning.agent_audit (tenant_id, proposal_id, agent, actor, actor_email, action, detail)
  VALUES (p_tenant, p_proposal, p_agent, auth.uid(), auth.jwt()->>'email', p_action, p_detail);
$$;

-- A date parameter from jsonb, with a plain message when it isn't one
CREATE FUNCTION planning.param_date(p_params JSONB, p_key TEXT, p_default DATE)
RETURNS DATE LANGUAGE plpgsql IMMUTABLE SET search_path = ''
AS $$
DECLARE v TEXT := nullif(btrim(coalesce(p_params->>p_key, '')), '');
BEGIN
  IF v IS NULL THEN RETURN p_default; END IF;
  IF v !~ '^\d{4}-\d{2}-\d{2}$' THEN RAISE EXCEPTION 'Use a date like 2026-01-31 for %', p_key; END IF;
  RETURN v::date;
EXCEPTION WHEN datetime_field_overflow OR invalid_datetime_format THEN
  RAISE EXCEPTION 'Use a real date for %', p_key;
END;
$$;

CREATE FUNCTION planning.param_int(p_params JSONB, p_key TEXT, p_default INT, p_min INT, p_max INT)
RETURNS INT LANGUAGE plpgsql IMMUTABLE SET search_path = ''
AS $$
DECLARE v TEXT := nullif(btrim(coalesce(p_params->>p_key, '')), '');
BEGIN
  IF v IS NULL THEN RETURN p_default; END IF;
  IF v !~ '^-?\d{1,6}$' THEN RAISE EXCEPTION 'Use a whole number for %', p_key; END IF;
  RETURN greatest(p_min, least(p_max, v::int));
END;
$$;

-- Ledger actuals for revenue and expense accounts, by month, signed so both are positive
-- in the normal case (sales are credits, costs are debits)
CREATE FUNCTION planning.actuals(p_tenant UUID, p_from DATE, p_to DATE)
RETURNS TABLE (account_id UUID, cost_center_id UUID, month DATE, amount NUMERIC)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = ''
AS $$
  SELECT l.account_id, l.cost_center_id, date_trunc('month', e.entry_date)::date,
    sum(CASE WHEN a.type = 'revenue' THEN l.credit - l.debit ELSE l.debit - l.credit END)
  FROM accounting.journal_lines l
  JOIN accounting.journal_entries e ON e.id = l.entry_id
  JOIN accounting.accounts a ON a.id = l.account_id
  WHERE l.tenant_id = p_tenant AND e.tenant_id = p_tenant AND a.type IN ('revenue', 'expense')
    AND e.entry_date BETWEEN p_from AND p_to
  GROUP BY 1, 2, 3;
$$;

-- Monthly revenue and costs: the ledger from its first month, imported history before that
CREATE FUNCTION planning.monthly_series(p_tenant UUID)
RETURNS TABLE (month DATE, revenue NUMERIC, costs NUMERIC, source TEXT)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = ''
AS $$
  WITH gl AS (
    SELECT x.month, sum(x.amount) FILTER (WHERE a.type = 'revenue') AS revenue,
      sum(x.amount) FILTER (WHERE a.type = 'expense') AS costs
    FROM planning.actuals(p_tenant, '1900-01-01', current_date) x
    JOIN accounting.accounts a ON a.id = x.account_id
    GROUP BY 1
  ), first_gl AS (SELECT min(month) AS m FROM gl)
  SELECT h.month, h.revenue, h.costs, 'history'
  FROM planning.history h, first_gl f
  WHERE h.tenant_id = p_tenant AND (f.m IS NULL OR h.month < f.m)
  UNION ALL
  SELECT g.month, coalesce(g.revenue, 0), coalesce(g.costs, 0), 'ledger' FROM gl g
  ORDER BY 1;
$$;

-- What a version shows: typed amounts win, then actuals, then drivers
CREATE FUNCTION planning.grid(p_version UUID)
RETURNS TABLE (account_id UUID, cost_center_id UUID, month DATE, amount NUMERIC, source TEXT)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = ''
AS $$
  SELECT DISTINCT ON (l.account_id, l.cost_center_id, l.month)
    l.account_id, l.cost_center_id, l.month,
    sum(l.amount) OVER (PARTITION BY l.account_id, l.cost_center_id, l.month, l.source),
    l.source
  FROM planning.lines l
  WHERE l.version_id = p_version
  ORDER BY l.account_id, l.cost_center_id, l.month,
    CASE l.source WHEN 'manual' THEN 0 WHEN 'actual' THEN 1 ELSE 2 END;
$$;

CREATE FUNCTION planning.get_version(p_tenant UUID, p_version UUID)
RETURNS planning.versions LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE v planning.versions;
BEGIN
  SELECT * INTO v FROM planning.versions WHERE id = p_version AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Plan not found'; END IF;
  RETURN v;
END;
$$;

CREATE FUNCTION planning.require_draft(p_tenant UUID, p_version UUID)
RETURNS planning.versions LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE v planning.versions;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  v := planning.get_version(p_tenant, p_version);
  IF v.status <> 'draft' THEN
    RAISE EXCEPTION 'This plan is %. Send it back to draft to change it.', v.status;
  END IF;
  RETURN v;
END;
$$;

-- ============================================================================ Planning: versions
CREATE FUNCTION planning.save_version(p_tenant UUID, p_version UUID, p_data JSONB)
RETURNS UUID LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v_name TEXT := btrim(coalesce(p_data->>'name', ''));
  v_kind TEXT := coalesce(p_data->>'kind', 'budget');
  v_scenario TEXT := nullif(p_data->>'scenario', '');
  v_start DATE := date_trunc('month', planning.param_date(p_data, 'start_month', date_trunc('month', current_date)::date))::date;
  v_months INT := planning.param_int(p_data, 'months', 12, 1, 36);
  v_notes TEXT := nullif(btrim(coalesce(p_data->>'notes', '')), '');
  v_overlay BOOLEAN := coalesce((p_data->>'cash_overlay')::boolean, false);
  cur planning.versions;
  new_id UUID;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF length(v_name) NOT BETWEEN 1 AND 80 THEN RAISE EXCEPTION 'Give the plan a name of up to 80 characters'; END IF;
  IF v_kind NOT IN ('budget', 'forecast', 'scenario') THEN RAISE EXCEPTION 'Choose budget, forecast or scenario'; END IF;
  IF v_scenario IS NOT NULL AND v_scenario NOT IN ('base', 'upside', 'downside') THEN RAISE EXCEPTION 'Choose base, upside or downside'; END IF;
  IF v_kind = 'scenario' AND v_scenario IS NULL THEN v_scenario := 'base'; END IF;
  IF length(v_notes) > 2000 THEN RAISE EXCEPTION 'Keep the notes under 2000 characters'; END IF;

  IF p_version IS NULL THEN
    IF (SELECT count(*) FROM planning.versions WHERE tenant_id = p_tenant) >= 100 THEN
      RAISE EXCEPTION 'A company can keep up to 100 plans. Delete an old one first.';
    END IF;
    INSERT INTO planning.versions (tenant_id, name, kind, scenario, start_month, months, notes, cash_overlay, created_by)
      VALUES (p_tenant, v_name, v_kind, v_scenario, v_start, v_months, v_notes, v_overlay, auth.uid())
      RETURNING id INTO new_id;
    RETURN new_id;
  END IF;

  cur := planning.get_version(p_tenant, p_version);
  IF cur.status = 'draft' THEN
    UPDATE planning.versions SET name = v_name, kind = v_kind, scenario = v_scenario, start_month = v_start,
      months = v_months, notes = v_notes, cash_overlay = v_overlay, updated_at = now()
      WHERE id = p_version;
    PERFORM planning.recalculate(p_tenant, p_version);
  ELSE
    -- Approved and locked plans keep their numbers; only the notes and the cash overlay change
    UPDATE planning.versions SET notes = v_notes, cash_overlay = v_overlay, updated_at = now() WHERE id = p_version;
  END IF;
  RETURN p_version;
END;
$$;

CREATE FUNCTION planning.delete_version(p_tenant UUID, p_version UUID)
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE v planning.versions;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  v := planning.get_version(p_tenant, p_version);
  IF v.status IN ('approved', 'locked') THEN RAISE EXCEPTION 'An approved or locked plan can''t be deleted'; END IF;
  DELETE FROM planning.versions WHERE id = p_version;
END;
$$;

-- draft -> submitted -> approved -> locked. Owners and admins approve, lock and reopen.
CREATE FUNCTION planning.set_version_status(p_tenant UUID, p_version UUID, p_status TEXT)
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v planning.versions;
  r TEXT := planning.role_in(p_tenant);
  manager BOOLEAN := r IN ('owner', 'admin');
BEGIN
  PERFORM accounting.require_member(p_tenant);
  v := planning.get_version(p_tenant, p_version);
  IF p_status = 'submitted' AND v.status = 'draft' THEN
    UPDATE planning.versions SET status = 'submitted', submitted_by = auth.uid(), submitted_at = now(), updated_at = now() WHERE id = p_version;
  ELSIF p_status = 'approved' AND v.status IN ('draft', 'submitted') THEN
    IF NOT manager THEN RAISE EXCEPTION 'Only owners and admins can approve a plan'; END IF;
    UPDATE planning.versions SET status = 'approved', approved_by = auth.uid(), approved_at = now(), updated_at = now() WHERE id = p_version;
  ELSIF p_status = 'locked' AND v.status = 'approved' THEN
    IF NOT manager THEN RAISE EXCEPTION 'Only owners and admins can lock a plan'; END IF;
    UPDATE planning.versions SET status = 'locked', locked_by = auth.uid(), locked_at = now(), updated_at = now() WHERE id = p_version;
  ELSIF p_status = 'draft' AND v.status IN ('submitted', 'approved', 'locked') THEN
    IF v.status <> 'submitted' AND NOT manager THEN RAISE EXCEPTION 'Only owners and admins can reopen an approved plan'; END IF;
    IF v.status = 'locked' AND r <> 'owner' THEN RAISE EXCEPTION 'Only the owner can unlock a locked plan'; END IF;
    UPDATE planning.versions SET status = 'draft', approved_by = NULL, approved_at = NULL, locked_by = NULL, locked_at = NULL, updated_at = now() WHERE id = p_version;
  ELSE
    RAISE EXCEPTION 'A % plan can''t be moved to %', v.status, p_status;
  END IF;
END;
$$;

-- ============================================================================ Planning: drivers and lines
CREATE FUNCTION planning.recalculate(p_tenant UUID, p_version UUID)
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v planning.versions := planning.get_version(p_tenant, p_version);
  this_month DATE := date_trunc('month', current_date)::date;
  last_month DATE := (v.start_month + make_interval(months => v.months - 1))::date;
  first_driver_month DATE := CASE WHEN v.kind = 'forecast' THEN greatest(v.start_month, this_month) ELSE v.start_month END;
BEGIN
  DELETE FROM planning.lines WHERE version_id = p_version AND source IN ('driver', 'actual');

  -- A forecast's closed months are what really happened
  IF v.kind = 'forecast' AND v.start_month < this_month THEN
    INSERT INTO planning.lines (tenant_id, version_id, account_id, cost_center_id, month, amount, source)
    SELECT p_tenant, p_version, x.account_id, x.cost_center_id, x.month, round(x.amount, 2), 'actual'
    FROM planning.actuals(p_tenant, v.start_month, least(this_month - 1, (last_month + interval '1 month' - interval '1 day')::date)) x
    WHERE x.amount <> 0;
  END IF;

  -- Volume x price, fixed amounts and headcount, month by month with monthly growth
  INSERT INTO planning.lines (tenant_id, version_id, account_id, cost_center_id, month, amount, source, driver_id)
  SELECT p_tenant, p_version, d.account_id, d.cost_center_id, m.month,
    round(CASE d.kind
      WHEN 'volume_price' THEN coalesce(d.volume, 0) * power(1 + d.volume_growth / 100, m.n) * coalesce(d.price, 0) * power(1 + d.price_growth / 100, m.n)
      WHEN 'fixed' THEN coalesce(d.amount, 0) * power(1 + d.amount_growth / 100, m.n)
      WHEN 'headcount' THEN coalesce((
        SELECT sum(h.annual_cost / 12) FROM planning.headcount h
        WHERE h.version_id = p_version AND h.start_month <= m.month AND (h.end_month IS NULL OR h.end_month > m.month)
          AND (d.cost_center_id IS NULL OR h.cost_center_id IS NOT DISTINCT FROM d.cost_center_id)
      ), 0) * (1 + d.on_cost / 100)
    END, 2),
    'driver', d.id
  FROM planning.drivers d
  CROSS JOIN LATERAL (
    SELECT gs::date AS month,
      ((extract(year FROM gs) - extract(year FROM v.start_month)) * 12 + extract(month FROM gs) - extract(month FROM v.start_month))::int AS n
    FROM generate_series(first_driver_month::timestamp, last_month::timestamp, interval '1 month') gs
  ) m
  WHERE d.version_id = p_version AND d.kind <> 'percent_of_revenue';

  -- Percent of revenue, on the revenue the plan shows for that month
  INSERT INTO planning.lines (tenant_id, version_id, account_id, cost_center_id, month, amount, source, driver_id)
  SELECT p_tenant, p_version, d.account_id, d.cost_center_id, r.month, round(r.revenue * coalesce(d.percent, 0) / 100, 2), 'driver', d.id
  FROM planning.drivers d
  JOIN (
    SELECT g.month, sum(g.amount) AS revenue FROM planning.grid(p_version) g
    JOIN accounting.accounts a ON a.id = g.account_id AND a.type = 'revenue'
    GROUP BY 1
  ) r ON r.month >= first_driver_month AND r.month <= last_month
  WHERE d.version_id = p_version AND d.kind = 'percent_of_revenue';

  UPDATE planning.versions SET updated_at = now() WHERE id = p_version;
END;
$$;

-- Refreshes a draft's actuals and drivers, for a forecast as months close
CREATE FUNCTION planning.refresh(p_tenant UUID, p_version UUID)
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  PERFORM planning.require_draft(p_tenant, p_version);
  PERFORM planning.recalculate(p_tenant, p_version);
END;
$$;

CREATE FUNCTION planning.save_driver(p_tenant UUID, p_version UUID, p_driver UUID, p_data JSONB)
RETURNS UUID LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v planning.versions := planning.require_draft(p_tenant, p_version);
  v_kind TEXT := coalesce(p_data->>'kind', 'fixed');
  v_name TEXT := btrim(coalesce(p_data->>'name', ''));
  v_account UUID := nullif(p_data->>'account_id', '')::uuid;
  v_cc UUID := nullif(p_data->>'cost_center_id', '')::uuid;
  acct_type TEXT;
  num NUMERIC[];
  k TEXT;
  new_id UUID;
BEGIN
  IF v_kind NOT IN ('volume_price', 'fixed', 'percent_of_revenue', 'headcount') THEN RAISE EXCEPTION 'Choose a kind of driver'; END IF;
  IF length(v_name) NOT BETWEEN 1 AND 80 THEN RAISE EXCEPTION 'Give the driver a name of up to 80 characters'; END IF;
  SELECT type INTO acct_type FROM accounting.accounts WHERE id = v_account AND tenant_id = p_tenant AND type IN ('revenue', 'expense');
  IF acct_type IS NULL THEN RAISE EXCEPTION 'Choose a revenue or expense account'; END IF;
  IF v_cc IS NOT NULL AND NOT EXISTS (SELECT 1 FROM accounting.cost_centers WHERE id = v_cc AND tenant_id = p_tenant) THEN
    RAISE EXCEPTION 'Cost centre not found';
  END IF;
  IF v_kind IN ('percent_of_revenue', 'headcount') AND acct_type <> 'expense' THEN
    RAISE EXCEPTION 'Percent of revenue and headcount drivers go on an expense account';
  END IF;
  FOREACH k IN ARRAY ARRAY['volume', 'volume_growth', 'price', 'price_growth', 'amount', 'amount_growth', 'percent', 'on_cost'] LOOP
    IF nullif(p_data->>k, '') IS NOT NULL AND (p_data->>k) !~ '^-?\d{1,12}(\.\d{1,4})?$' THEN
      RAISE EXCEPTION 'Use a number for %', replace(k, '_', ' ');
    END IF;
  END LOOP;
  IF v_kind = 'volume_price' AND (nullif(p_data->>'volume', '') IS NULL OR nullif(p_data->>'price', '') IS NULL) THEN
    RAISE EXCEPTION 'Enter a volume and a price';
  END IF;
  IF v_kind = 'fixed' AND nullif(p_data->>'amount', '') IS NULL THEN RAISE EXCEPTION 'Enter a monthly amount'; END IF;
  IF v_kind = 'percent_of_revenue' AND coalesce(nullif(p_data->>'percent', '')::numeric, -1) NOT BETWEEN 0 AND 100 THEN
    RAISE EXCEPTION 'Enter a percent between 0 and 100';
  END IF;
  IF abs(coalesce(nullif(p_data->>'volume_growth', '')::numeric, 0)) > 50 OR abs(coalesce(nullif(p_data->>'price_growth', '')::numeric, 0)) > 50
     OR abs(coalesce(nullif(p_data->>'amount_growth', '')::numeric, 0)) > 50 THEN
    RAISE EXCEPTION 'Keep monthly growth between -50%% and 50%%';
  END IF;

  IF p_driver IS NULL THEN
    INSERT INTO planning.drivers (tenant_id, version_id, kind, name, account_id, cost_center_id, volume, volume_growth, price, price_growth,
      amount, amount_growth, percent, on_cost, position)
    VALUES (p_tenant, p_version, v_kind, v_name, v_account, v_cc,
      nullif(p_data->>'volume', '')::numeric, coalesce(nullif(p_data->>'volume_growth', '')::numeric, 0),
      nullif(p_data->>'price', '')::numeric, coalesce(nullif(p_data->>'price_growth', '')::numeric, 0),
      nullif(p_data->>'amount', '')::numeric, coalesce(nullif(p_data->>'amount_growth', '')::numeric, 0),
      nullif(p_data->>'percent', '')::numeric, coalesce(nullif(p_data->>'on_cost', '')::numeric, 0),
      (SELECT coalesce(max(position), 0) + 1 FROM planning.drivers WHERE version_id = p_version))
    RETURNING id INTO new_id;
  ELSE
    UPDATE planning.drivers SET kind = v_kind, name = v_name, account_id = v_account, cost_center_id = v_cc,
      volume = nullif(p_data->>'volume', '')::numeric, volume_growth = coalesce(nullif(p_data->>'volume_growth', '')::numeric, 0),
      price = nullif(p_data->>'price', '')::numeric, price_growth = coalesce(nullif(p_data->>'price_growth', '')::numeric, 0),
      amount = nullif(p_data->>'amount', '')::numeric, amount_growth = coalesce(nullif(p_data->>'amount_growth', '')::numeric, 0),
      percent = nullif(p_data->>'percent', '')::numeric, on_cost = coalesce(nullif(p_data->>'on_cost', '')::numeric, 0)
    WHERE id = p_driver AND version_id = p_version
    RETURNING id INTO new_id;
    IF new_id IS NULL THEN RAISE EXCEPTION 'Driver not found'; END IF;
  END IF;
  PERFORM planning.recalculate(p_tenant, p_version);
  RETURN new_id;
END;
$$;

CREATE FUNCTION planning.delete_driver(p_tenant UUID, p_version UUID, p_driver UUID)
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  PERFORM planning.require_draft(p_tenant, p_version);
  DELETE FROM planning.drivers WHERE id = p_driver AND version_id = p_version;
  IF NOT FOUND THEN RAISE EXCEPTION 'Driver not found'; END IF;
  PERFORM planning.recalculate(p_tenant, p_version);
END;
$$;

-- A typed amount for one account and month. Empty clears it, so the driver shows again.
CREATE FUNCTION planning.set_line(p_tenant UUID, p_version UUID, p_account UUID, p_cost_center UUID, p_month DATE, p_amount NUMERIC)
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE v planning.versions := planning.require_draft(p_tenant, p_version);
BEGIN
  IF NOT EXISTS (SELECT 1 FROM accounting.accounts WHERE id = p_account AND tenant_id = p_tenant AND type IN ('revenue', 'expense')) THEN
    RAISE EXCEPTION 'Choose a revenue or expense account';
  END IF;
  IF p_cost_center IS NOT NULL AND NOT EXISTS (SELECT 1 FROM accounting.cost_centers WHERE id = p_cost_center AND tenant_id = p_tenant) THEN
    RAISE EXCEPTION 'Cost centre not found';
  END IF;
  IF p_month IS NULL OR date_trunc('month', p_month)::date < v.start_month
     OR date_trunc('month', p_month)::date > (v.start_month + make_interval(months => v.months - 1))::date THEN
    RAISE EXCEPTION 'That month isn''t in this plan';
  END IF;
  IF p_amount IS NOT NULL AND abs(p_amount) >= 1e12 THEN RAISE EXCEPTION 'That amount is too large'; END IF;
  DELETE FROM planning.lines WHERE version_id = p_version AND source = 'manual' AND account_id = p_account
    AND cost_center_id IS NOT DISTINCT FROM p_cost_center AND month = date_trunc('month', p_month)::date;
  IF p_amount IS NOT NULL THEN
    INSERT INTO planning.lines (tenant_id, version_id, account_id, cost_center_id, month, amount, source)
      VALUES (p_tenant, p_version, p_account, p_cost_center, date_trunc('month', p_month)::date, round(p_amount, 2), 'manual');
  END IF;
  PERFORM planning.recalculate(p_tenant, p_version);
END;
$$;

-- People from HR, at what they cost a year today. Only for people who run payroll.
CREATE FUNCTION planning.headcount_from_hr(p_tenant UUID, p_version UUID)
RETURNS INT LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE v planning.versions := planning.require_draft(p_tenant, p_version); n INT;
BEGIN
  IF NOT hr.can_run_payroll(p_tenant) THEN RAISE EXCEPTION 'Only people who run payroll can see pay in a headcount plan'; END IF;
  DELETE FROM planning.headcount WHERE version_id = p_version AND employee_id IS NOT NULL;
  INSERT INTO planning.headcount (tenant_id, version_id, employee_id, title, department, cost_center_id, kind, annual_cost, start_month, end_month)
  SELECT p_tenant, p_version, e.id,
    btrim(coalesce(e.first_name, '') || ' ' || coalesce(e.last_name, '')) || coalesce(', ' || nullif(e.job_title, ''), ''),
    d.name, e.cost_center_id,
    CASE WHEN e.end_date IS NOT NULL THEN 'leaving' ELSE 'current' END,
    round(CASE WHEN c.pay_type = 'hourly' THEN c.amount * coalesce(c.hours_per_week, 40) * 52 ELSE c.amount END, 2),
    greatest(v.start_month, date_trunc('month', coalesce(e.start_date, v.start_month))::date),
    CASE WHEN e.end_date IS NOT NULL THEN (date_trunc('month', e.end_date) + interval '1 month')::date END
  FROM hr.employees e
  JOIN hr.compensation c ON c.employee_id = e.id AND c.tenant_id = p_tenant
  LEFT JOIN hr.departments d ON d.id = e.department_id
  WHERE e.tenant_id = p_tenant AND (e.end_date IS NULL OR e.end_date >= v.start_month);
  GET DIAGNOSTICS n = ROW_COUNT;
  PERFORM planning.recalculate(p_tenant, p_version);
  RETURN n;
END;
$$;

CREATE FUNCTION planning.save_headcount(p_tenant UUID, p_version UUID, p_row UUID, p_data JSONB)
RETURNS UUID LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v planning.versions := planning.require_draft(p_tenant, p_version);
  v_start DATE := date_trunc('month', planning.param_date(p_data, 'start_month', v.start_month))::date;
  v_end DATE := date_trunc('month', planning.param_date(p_data, 'end_month', NULL))::date;
  v_cost NUMERIC;
  v_cc UUID := nullif(p_data->>'cost_center_id', '')::uuid;
  new_id UUID;
BEGIN
  IF NOT hr.can_run_payroll(p_tenant) THEN RAISE EXCEPTION 'Only people who run payroll can change a headcount plan'; END IF;
  IF length(btrim(coalesce(p_data->>'title', ''))) NOT BETWEEN 1 AND 120 THEN RAISE EXCEPTION 'Enter a role or a name'; END IF;
  IF coalesce(p_data->>'annual_cost', '') !~ '^\d{1,10}(\.\d{1,2})?$' THEN RAISE EXCEPTION 'Enter what the role costs a year'; END IF;
  v_cost := (p_data->>'annual_cost')::numeric;
  IF v_end IS NOT NULL AND v_end <= v_start THEN RAISE EXCEPTION 'The end month must be after the start month'; END IF;
  IF v_cc IS NOT NULL AND NOT EXISTS (SELECT 1 FROM accounting.cost_centers WHERE id = v_cc AND tenant_id = p_tenant) THEN
    RAISE EXCEPTION 'Cost centre not found';
  END IF;
  IF p_row IS NULL THEN
    INSERT INTO planning.headcount (tenant_id, version_id, title, department, cost_center_id, kind, annual_cost, start_month, end_month)
      VALUES (p_tenant, p_version, btrim(p_data->>'title'), nullif(btrim(coalesce(p_data->>'department', '')), ''), v_cc,
        coalesce(nullif(p_data->>'kind', ''), 'hire'), v_cost, v_start, v_end)
      RETURNING id INTO new_id;
  ELSE
    UPDATE planning.headcount SET title = btrim(p_data->>'title'), department = nullif(btrim(coalesce(p_data->>'department', '')), ''),
      cost_center_id = v_cc, annual_cost = v_cost, start_month = v_start, end_month = v_end,
      kind = coalesce(nullif(p_data->>'kind', ''), kind)
      WHERE id = p_row AND version_id = p_version RETURNING id INTO new_id;
    IF new_id IS NULL THEN RAISE EXCEPTION 'Not found'; END IF;
  END IF;
  PERFORM planning.recalculate(p_tenant, p_version);
  RETURN new_id;
END;
$$;

CREATE FUNCTION planning.delete_headcount(p_tenant UUID, p_version UUID, p_row UUID)
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  PERFORM planning.require_draft(p_tenant, p_version);
  IF NOT hr.can_run_payroll(p_tenant) THEN RAISE EXCEPTION 'Only people who run payroll can change a headcount plan'; END IF;
  DELETE FROM planning.headcount WHERE id = p_row AND version_id = p_version;
  PERFORM planning.recalculate(p_tenant, p_version);
END;
$$;

-- Starting drivers from the last three closed months: sales at their run rate and trend,
-- cost of sales as a percent of revenue, pay from HR, everything else at its average
CREATE FUNCTION planning.seed_from_actuals(p_tenant UUID, p_version UUID)
RETURNS JSON LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v planning.versions := planning.require_draft(p_tenant, p_version);
  this_month DATE := date_trunc('month', current_date)::date;
  from_month DATE := (date_trunc('month', current_date) - interval '3 months')::date;
  revenue3 NUMERIC;
  payroll BOOLEAN := hr.can_run_payroll(p_tenant);
  people INT := 0;
  made INT := 0;
  r RECORD;
  growth NUMERIC;
  on_cost NUMERIC := coalesce((SELECT employer_rate FROM hr.settings WHERE tenant_id = p_tenant), 0);
  pay_account UUID := accounting.account_by_code(p_tenant, '6200');
BEGIN
  IF EXISTS (SELECT 1 FROM planning.drivers WHERE version_id = p_version) THEN
    RAISE EXCEPTION 'This plan already has drivers. Start from actuals on an empty plan.';
  END IF;
  CREATE TEMP TABLE seed_actuals ON COMMIT DROP AS
    SELECT x.account_id, a.type, a.code, a.name, x.month, sum(x.amount) AS amount
    FROM planning.actuals(p_tenant, from_month, this_month - 1) x
    JOIN accounting.accounts a ON a.id = x.account_id
    GROUP BY 1, 2, 3, 4, 5;
  SELECT coalesce(sum(amount), 0) INTO revenue3 FROM seed_actuals WHERE type = 'revenue';

  FOR r IN
    SELECT account_id, type, code, name, sum(amount) / 3 AS avg_amount,
      -- Average month-on-month change, kept between -5% and 5% a month
      (SELECT CASE WHEN count(*) >= 2 AND (array_agg(amount ORDER BY month))[1] > 0
         THEN greatest(-5, least(5, (power((array_agg(amount ORDER BY month DESC))[1] / (array_agg(amount ORDER BY month))[1], 1.0 / greatest(count(*) - 1, 1)) - 1) * 100))
         ELSE 0 END
       FROM seed_actuals s2 WHERE s2.account_id = s.account_id AND s2.amount > 0) AS trend
    FROM seed_actuals s GROUP BY 1, 2, 3, 4 HAVING sum(amount) > 0 ORDER BY type DESC, code
  LOOP
    IF r.type = 'revenue' THEN
      growth := round(coalesce(r.trend, 0), 2);
      INSERT INTO planning.drivers (tenant_id, version_id, kind, name, account_id, amount, amount_growth, position)
        VALUES (p_tenant, p_version, 'fixed', r.name || ' at the recent run rate', r.account_id, round(r.avg_amount, 2), growth, made + 1);
    ELSIF r.code = '5000' AND revenue3 > 0 THEN
      INSERT INTO planning.drivers (tenant_id, version_id, kind, name, account_id, percent, position)
        VALUES (p_tenant, p_version, 'percent_of_revenue', r.name || ' as a share of sales', r.account_id,
          round(least(100, r.avg_amount * 3 / revenue3 * 100), 2), made + 1);
    ELSIF r.code IN ('6200', '6210') AND payroll THEN
      CONTINUE;
    ELSE
      INSERT INTO planning.drivers (tenant_id, version_id, kind, name, account_id, amount, position)
        VALUES (p_tenant, p_version, 'fixed', r.name || ' at the 3-month average', r.account_id, round(r.avg_amount, 2), made + 1);
    END IF;
    made := made + 1;
  END LOOP;

  IF payroll AND pay_account IS NOT NULL THEN
    INSERT INTO planning.drivers (tenant_id, version_id, kind, name, account_id, on_cost, position)
      VALUES (p_tenant, p_version, 'headcount', 'Pay for the people in the headcount plan', pay_account, on_cost, made + 1);
    made := made + 1;
    people := planning.headcount_from_hr(p_tenant, p_version);
  END IF;
  PERFORM planning.recalculate(p_tenant, p_version);
  RETURN json_build_object('drivers', made, 'people', people, 'from', from_month, 'to', this_month - 1, 'payroll', payroll);
END;
$$;

-- A copy, for a scenario: revenue and costs moved by a percent
CREATE FUNCTION planning.copy_version(p_tenant UUID, p_version UUID, p_data JSONB)
RETURNS UUID LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  src planning.versions;
  new_id UUID;
  rev NUMERIC := 1 + coalesce(nullif(p_data->>'revenue_pct', '')::numeric, 0) / 100;
  cost NUMERIC := 1 + coalesce(nullif(p_data->>'cost_pct', '')::numeric, 0) / 100;
  map JSONB := '{}'::jsonb;
  d RECORD;
  nd UUID;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  src := planning.get_version(p_tenant, p_version);
  IF rev NOT BETWEEN 0 AND 3 OR cost NOT BETWEEN 0 AND 3 THEN RAISE EXCEPTION 'Keep the changes between -100%% and 200%%'; END IF;
  new_id := planning.save_version(p_tenant, NULL, jsonb_build_object(
    'name', coalesce(nullif(btrim(p_data->>'name'), ''), src.name || ' (copy)'),
    'kind', coalesce(nullif(p_data->>'kind', ''), src.kind), 'scenario', coalesce(nullif(p_data->>'scenario', ''), src.scenario),
    'start_month', src.start_month, 'months', src.months, 'notes', p_data->>'notes'));
  UPDATE planning.versions SET based_on = p_version WHERE id = new_id;

  FOR d IN SELECT dr.*, a.type FROM planning.drivers dr JOIN accounting.accounts a ON a.id = dr.account_id WHERE dr.version_id = p_version ORDER BY dr.position LOOP
    INSERT INTO planning.drivers (tenant_id, version_id, kind, name, account_id, cost_center_id, volume, volume_growth, price, price_growth,
      amount, amount_growth, percent, on_cost, position)
    VALUES (p_tenant, new_id, d.kind, d.name, d.account_id, d.cost_center_id,
      CASE WHEN d.type = 'revenue' THEN round(d.volume * rev, 2) ELSE d.volume END, d.volume_growth, d.price, d.price_growth,
      round(d.amount * CASE WHEN d.type = 'revenue' THEN rev ELSE cost END, 2), d.amount_growth,
      d.percent, d.on_cost, d.position)
    RETURNING id INTO nd;
    map := map || jsonb_build_object(d.id::text, nd);
  END LOOP;
  INSERT INTO planning.headcount (tenant_id, version_id, employee_id, title, department, cost_center_id, kind, annual_cost, start_month, end_month)
    SELECT p_tenant, new_id, employee_id, title, department, cost_center_id, kind, round(annual_cost * cost, 2), start_month, end_month
    FROM planning.headcount WHERE version_id = p_version;
  INSERT INTO planning.lines (tenant_id, version_id, account_id, cost_center_id, month, amount, source)
    SELECT p_tenant, new_id, l.account_id, l.cost_center_id, l.month, round(l.amount * CASE WHEN a.type = 'revenue' THEN rev ELSE cost END, 2), 'manual'
    FROM planning.lines l JOIN accounting.accounts a ON a.id = l.account_id
    WHERE l.version_id = p_version AND l.source = 'manual';
  PERFORM planning.recalculate(p_tenant, new_id);
  RETURN new_id;
END;
$$;

-- Everything one plan screen needs
CREATE FUNCTION planning.version_detail(p_tenant UUID, p_version UUID)
RETURNS JSON LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE v planning.versions; result JSON; payroll BOOLEAN;
BEGIN
  PERFORM planning.role_in(p_tenant);
  v := planning.get_version(p_tenant, p_version);
  payroll := hr.can_run_payroll(p_tenant);
  SELECT json_build_object(
    'version', row_to_json(v),
    'months', (SELECT json_agg(to_char(v.start_month + make_interval(months => g), 'YYYY-MM-DD') ORDER BY g) FROM generate_series(0, v.months - 1) g),
    'drivers', coalesce((SELECT json_agg(json_build_object('id', d.id, 'kind', d.kind, 'name', d.name, 'account_id', d.account_id,
        'account', a.code || ' ' || a.name, 'account_type', a.type, 'cost_center_id', d.cost_center_id, 'cost_center', c.name,
        'volume', d.volume, 'volume_growth', d.volume_growth, 'price', d.price, 'price_growth', d.price_growth,
        'amount', d.amount, 'amount_growth', d.amount_growth, 'percent', d.percent, 'on_cost', d.on_cost,
        'total', (SELECT sum(l.amount) FROM planning.lines l WHERE l.driver_id = d.id)) ORDER BY d.position)
      FROM planning.drivers d JOIN accounting.accounts a ON a.id = d.account_id LEFT JOIN accounting.cost_centers c ON c.id = d.cost_center_id
      WHERE d.version_id = p_version), '[]'::json),
    'rows', coalesce((SELECT json_agg(r ORDER BY r.type DESC, r.code, r.cost_center) FROM (
      SELECT g.account_id, a.code, a.name, a.type, g.cost_center_id, c.name AS cost_center,
        json_object_agg(to_char(g.month, 'YYYY-MM-DD'), json_build_object('amount', g.amount, 'source', g.source)) AS cells,
        sum(g.amount) AS total
      FROM planning.grid(p_version) g JOIN accounting.accounts a ON a.id = g.account_id
      LEFT JOIN accounting.cost_centers c ON c.id = g.cost_center_id
      GROUP BY 1, 2, 3, 4, 5, 6) r), '[]'::json),
    'headcount', CASE WHEN payroll THEN coalesce((SELECT json_agg(h ORDER BY h.kind, h.title) FROM (
      SELECT h.id, h.employee_id, h.title, h.department, h.cost_center_id, c.name AS cost_center, h.kind, h.annual_cost, h.start_month, h.end_month
      FROM planning.headcount h LEFT JOIN accounting.cost_centers c ON c.id = h.cost_center_id WHERE h.version_id = p_version) h), '[]'::json) END,
    'headcount_count', (SELECT count(*) FROM planning.headcount WHERE version_id = p_version),
    'sees_pay', payroll,
    'people', (SELECT json_object_agg(x.uid, x.email) FROM (SELECT u.id AS uid, u.email FROM auth.users u
      WHERE u.id IN (v.created_by, v.submitted_by, v.approved_by, v.locked_by)) x)
  ) INTO result;
  RETURN result;
END;
$$;

CREATE FUNCTION planning.overview(p_tenant UUID)
RETURNS JSON LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE result JSON;
BEGIN
  PERFORM planning.role_in(p_tenant);
  SELECT json_build_object(
    'base', accounting.base_currency(p_tenant),
    'role', planning.role_in(p_tenant),
    'sees_pay', hr.can_run_payroll(p_tenant),
    'versions', coalesce((SELECT json_agg(x ORDER BY x.created_at DESC) FROM (
      SELECT v.id, v.name, v.kind, v.scenario, v.status, v.start_month, v.months, v.cash_overlay, v.created_at, v.updated_at, v.based_on,
        (SELECT coalesce(sum(g.amount) FILTER (WHERE a.type = 'revenue'), 0) FROM planning.grid(v.id) g JOIN accounting.accounts a ON a.id = g.account_id) AS revenue,
        (SELECT coalesce(sum(g.amount) FILTER (WHERE a.type = 'expense'), 0) FROM planning.grid(v.id) g JOIN accounting.accounts a ON a.id = g.account_id) AS costs,
        (SELECT count(*) FROM planning.drivers d WHERE d.version_id = v.id) AS drivers
      FROM planning.versions v WHERE v.tenant_id = p_tenant) x), '[]'::json),
    'accounts', coalesce((SELECT json_agg(json_build_object('id', id, 'code', code, 'name', name, 'type', type) ORDER BY code)
      FROM accounting.accounts WHERE tenant_id = p_tenant AND type IN ('revenue', 'expense') AND is_active), '[]'::json),
    'cost_centers', coalesce((SELECT json_agg(json_build_object('id', id, 'code', code, 'name', name) ORDER BY code)
      FROM accounting.cost_centers WHERE tenant_id = p_tenant AND is_active), '[]'::json),
    'members', coalesce((SELECT json_agg(json_build_object('id', m.user_id, 'email', u.email) ORDER BY u.email)
      FROM public.tenant_members m JOIN auth.users u ON u.id = m.user_id WHERE m.tenant_id = p_tenant), '[]'::json)
  ) INTO result;
  RETURN result;
END;
$$;

-- ============================================================================ Variance
CREATE FUNCTION planning.variance(p_tenant UUID, p_version UUID, p_from DATE, p_to DATE, p_by TEXT)
RETURNS JSON LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v planning.versions;
  f DATE; t DATE;
  by_cc BOOLEAN := p_by = 'cost_center';
  result JSON;
BEGIN
  PERFORM planning.role_in(p_tenant);
  v := planning.get_version(p_tenant, p_version);
  f := date_trunc('month', coalesce(p_from, v.start_month))::date;
  -- By default, the closed months: a month still running always looks under plan
  t := (date_trunc('month', coalesce(p_to, greatest(f, least((date_trunc('month', current_date) - interval '1 day')::date,
    (v.start_month + make_interval(months => v.months) - interval '1 day')::date)))) + interval '1 month' - interval '1 day')::date;
  IF t < f THEN RAISE EXCEPTION 'The end comes before the start'; END IF;

  WITH plan AS (
    SELECT g.account_id, CASE WHEN by_cc THEN g.cost_center_id END AS cc, sum(g.amount) AS amount
    FROM planning.grid(p_version) g WHERE g.month BETWEEN f AND t GROUP BY 1, 2
  ), act AS (
    SELECT x.account_id, CASE WHEN by_cc THEN x.cost_center_id END AS cc, sum(x.amount) AS amount
    FROM planning.actuals(p_tenant, f, t) x GROUP BY 1, 2
  ), joined AS (
    SELECT coalesce(p.account_id, a.account_id) AS account_id, coalesce(p.cc, a.cc) AS cc,
      round(coalesce(p.amount, 0), 2) AS plan, round(coalesce(a.amount, 0), 2) AS actual
    FROM plan p FULL JOIN act a ON a.account_id = p.account_id AND a.cc IS NOT DISTINCT FROM p.cc
  ), rows AS (
    SELECT j.account_id, ac.code, ac.name, ac.type, j.cc AS cost_center_id, c.name AS cost_center, j.plan, j.actual,
      j.actual - j.plan AS variance,
      CASE WHEN j.plan <> 0 THEN round((j.actual - j.plan) / abs(j.plan) * 100, 1) END AS variance_pct,
      CASE WHEN ac.type = 'revenue' THEN j.actual >= j.plan ELSE j.actual <= j.plan END AS favourable,
      coalesce((SELECT json_agg(json_build_object('id', n.id, 'comment', n.comment, 'owner_id', n.owner_id, 'owner', u.email,
          'status', n.status, 'due_date', n.due_date, 'updated_at', n.updated_at) ORDER BY n.updated_at DESC)
        FROM planning.variance_notes n LEFT JOIN auth.users u ON u.id = n.owner_id
        WHERE n.version_id = p_version AND n.account_id = j.account_id
          AND (NOT by_cc OR n.cost_center_id IS NOT DISTINCT FROM j.cc)), '[]'::json) AS notes
    FROM joined j JOIN accounting.accounts ac ON ac.id = j.account_id
    LEFT JOIN accounting.cost_centers c ON c.id = j.cc
    WHERE j.plan <> 0 OR j.actual <> 0
  )
  SELECT json_build_object(
    'version', json_build_object('id', v.id, 'name', v.name, 'kind', v.kind, 'status', v.status),
    'from', f, 'to', t, 'by', CASE WHEN by_cc THEN 'cost_center' ELSE 'account' END,
    'base', accounting.base_currency(p_tenant),
    'rows', coalesce((SELECT json_agg(r ORDER BY abs(r.variance) DESC) FROM rows r), '[]'::json),
    'totals', (SELECT json_build_object(
      'revenue_plan', coalesce(sum(plan) FILTER (WHERE type = 'revenue'), 0), 'revenue_actual', coalesce(sum(actual) FILTER (WHERE type = 'revenue'), 0),
      'costs_plan', coalesce(sum(plan) FILTER (WHERE type = 'expense'), 0), 'costs_actual', coalesce(sum(actual) FILTER (WHERE type = 'expense'), 0)) FROM rows)
  ) INTO result;
  RETURN result;
END;
$$;

CREATE FUNCTION planning.save_variance_note(p_tenant UUID, p_note UUID, p_data JSONB)
RETURNS UUID LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v_version UUID := nullif(p_data->>'version_id', '')::uuid;
  v_account UUID := nullif(p_data->>'account_id', '')::uuid;
  v_cc UUID := nullif(p_data->>'cost_center_id', '')::uuid;
  v_owner UUID := nullif(p_data->>'owner_id', '')::uuid;
  v_status TEXT := coalesce(nullif(p_data->>'status', ''), 'open');
  v_comment TEXT := btrim(coalesce(p_data->>'comment', ''));
  v_due DATE := planning.param_date(p_data, 'due_date', NULL);
  new_id UUID;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF length(v_comment) NOT BETWEEN 1 AND 2000 THEN RAISE EXCEPTION 'Write a comment of up to 2000 characters'; END IF;
  IF v_status NOT IN ('open', 'explained', 'action') THEN RAISE EXCEPTION 'Choose open, explained or action needed'; END IF;
  IF v_owner IS NOT NULL AND NOT EXISTS (SELECT 1 FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = v_owner) THEN
    RAISE EXCEPTION 'Choose an owner from your team';
  END IF;
  IF p_note IS NULL THEN
    PERFORM planning.get_version(p_tenant, v_version);
    IF NOT EXISTS (SELECT 1 FROM accounting.accounts WHERE id = v_account AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Account not found'; END IF;
    IF v_cc IS NOT NULL AND NOT EXISTS (SELECT 1 FROM accounting.cost_centers WHERE id = v_cc AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Cost centre not found'; END IF;
    INSERT INTO planning.variance_notes (tenant_id, version_id, account_id, cost_center_id, comment, owner_id, status, due_date, created_by, updated_by)
      VALUES (p_tenant, v_version, v_account, v_cc, v_comment, v_owner, v_status, v_due, auth.uid(), auth.uid())
      RETURNING id INTO new_id;
  ELSE
    UPDATE planning.variance_notes SET comment = v_comment, owner_id = v_owner, status = v_status, due_date = v_due,
      updated_by = auth.uid(), updated_at = now()
      WHERE id = p_note AND tenant_id = p_tenant RETURNING id INTO new_id;
    IF new_id IS NULL THEN RAISE EXCEPTION 'Comment not found'; END IF;
  END IF;
  RETURN new_id;
END;
$$;

CREATE FUNCTION planning.delete_variance_note(p_tenant UUID, p_note UUID)
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  PERFORM accounting.require_member(p_tenant);
  DELETE FROM planning.variance_notes WHERE id = p_note AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Comment not found'; END IF;
END;
$$;

-- ============================================================================ Scenarios and the cash overlay
CREATE FUNCTION planning.compare(p_tenant UUID, p_versions UUID[])
RETURNS JSON LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE result JSON;
BEGIN
  PERFORM planning.role_in(p_tenant);
  IF cardinality(p_versions) > 6 THEN RAISE EXCEPTION 'Compare up to 6 plans at once'; END IF;
  SELECT json_build_object('base', accounting.base_currency(p_tenant), 'versions', coalesce(json_agg(x ORDER BY array_position(p_versions, x.id)), '[]'::json)) INTO result
  FROM (
    SELECT v.id, v.name, v.kind, v.scenario, v.status, v.start_month, v.months,
      (SELECT json_agg(json_build_object('month', m.month, 'revenue', m.revenue, 'costs', m.costs, 'profit', m.revenue - m.costs) ORDER BY m.month)
       FROM (SELECT g.month, coalesce(sum(g.amount) FILTER (WHERE a.type = 'revenue'), 0) AS revenue,
               coalesce(sum(g.amount) FILTER (WHERE a.type = 'expense'), 0) AS costs
             FROM planning.grid(v.id) g JOIN accounting.accounts a ON a.id = g.account_id GROUP BY 1) m) AS months
    FROM planning.versions v WHERE v.tenant_id = p_tenant AND v.id = ANY(p_versions)
  ) x;
  RETURN result;
END;
$$;

-- For the Finance 13-week cash view: each plan marked "show in cash", as weekly profit, and the
-- difference from the base plan (the latest approved or locked budget, or base scenario).
-- Read-only. Week w starts on the Monday p_week_start + 7w.
CREATE FUNCTION planning.cash_overlay(p_tenant UUID, p_week_start DATE DEFAULT NULL)
RETURNS JSON LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  wk DATE := coalesce(p_week_start, (date_trunc('week', current_date))::date);
  base_id UUID;
  result JSON;
BEGIN
  PERFORM planning.role_in(p_tenant);
  SELECT id INTO base_id FROM planning.versions WHERE tenant_id = p_tenant AND status IN ('approved', 'locked')
    AND (kind = 'budget' OR scenario = 'base') ORDER BY approved_at DESC NULLS LAST LIMIT 1;
  WITH months AS (
    SELECT v.id, g.month, sum(CASE WHEN a.type = 'revenue' THEN g.amount ELSE -g.amount END) AS profit
    FROM planning.versions v CROSS JOIN LATERAL planning.grid(v.id) g JOIN accounting.accounts a ON a.id = g.account_id
    WHERE v.tenant_id = p_tenant AND (v.cash_overlay OR v.id = base_id) GROUP BY 1, 2
  ), weeks AS (
    SELECT m.id, w.n, (wk + 7 * w.n) AS start,
      sum(m.profit * 1.0 / extract(day FROM (m.month + interval '1 month' - interval '1 day'))) AS profit
    FROM generate_series(0, 12) w(n)
    CROSS JOIN generate_series(0, 6) d(n)
    JOIN months m ON m.month = date_trunc('month', wk + 7 * w.n + d.n)::date
    GROUP BY 1, 2, 3
  )
  SELECT json_build_object(
    'base_version', base_id, 'week_start', wk,
    'versions', coalesce((SELECT json_agg(json_build_object('id', v.id, 'name', v.name, 'scenario', v.scenario, 'status', v.status,
      'weeks', (SELECT json_agg(json_build_object('start', w.start, 'profit', round(w.profit, 2),
          'delta_vs_base', round(w.profit - coalesce((SELECT b.profit FROM weeks b WHERE b.id = base_id AND b.n = w.n), 0), 2)) ORDER BY w.n)
        FROM weeks w WHERE w.id = v.id)))
      FROM planning.versions v WHERE v.tenant_id = p_tenant AND v.cash_overlay), '[]'::json)
  ) INTO result;
  RETURN result;
END;
$$;

-- ============================================================================ Forecasting inputs
CREATE FUNCTION planning.forecast_inputs(p_tenant UUID)
RETURNS JSON LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE result JSON;
BEGIN
  PERFORM planning.role_in(p_tenant);
  WITH open_deals AS (
    SELECT d.id, d.title, d.value, s.name AS stage, s.probability, d.expected_close
    FROM crm.deals d JOIN crm.stages s ON s.id = d.stage_id
    WHERE d.tenant_id = p_tenant AND s.kind = 'open'
  )
  SELECT json_build_object(
    'base', accounting.base_currency(p_tenant),
    'this_month', date_trunc('month', current_date)::date,
    'today', current_date,
    'series', coalesce((SELECT json_agg(json_build_object('month', s.month, 'revenue', round(s.revenue, 2), 'source', s.source) ORDER BY s.month)
      FROM planning.monthly_series(p_tenant) s), '[]'::json),
    'pipeline', coalesce((SELECT json_agg(json_build_object('month', p.month, 'deals', p.deals, 'value', p.value, 'weighted', p.weighted) ORDER BY p.month) FROM (
      SELECT date_trunc('month', greatest(expected_close, current_date))::date AS month, count(*) AS deals, sum(value) AS value,
        round(sum(value * probability / 100.0), 2) AS weighted
      FROM open_deals WHERE expected_close IS NOT NULL GROUP BY 1) p), '[]'::json),
    'undated', (SELECT json_build_object('deals', count(*), 'value', coalesce(sum(value), 0), 'weighted', coalesce(round(sum(value * probability / 100.0), 2), 0))
      FROM open_deals WHERE expected_close IS NULL),
    -- How the pipeline turned out before: the share of deal value won among deals closed in the last year
    'win_rate', (SELECT CASE WHEN sum(d.value) > 0 THEN round(sum(d.value) FILTER (WHERE s.kind = 'won') / sum(d.value) * 100, 1) END
      FROM crm.deals d JOIN crm.stages s ON s.id = d.stage_id
      WHERE d.tenant_id = p_tenant AND s.kind IN ('won', 'lost') AND coalesce(d.closed_at, d.updated_at) > now() - interval '1 year'),
    'history_months', (SELECT count(*) FROM planning.history WHERE tenant_id = p_tenant)
  ) INTO result;
  RETURN result;
END;
$$;

-- Monthly history from an old system, as {month, revenue, costs} rows
CREATE FUNCTION planning.import_history(p_tenant UUID, p_rows JSONB, p_file_name TEXT)
RETURNS JSON LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE imp UUID; n INT;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF jsonb_typeof(p_rows) <> 'array' OR jsonb_array_length(p_rows) = 0 OR jsonb_array_length(p_rows) > 240 THEN
    RAISE EXCEPTION 'Send between 1 and 240 months';
  END IF;
  IF EXISTS (SELECT 1 FROM jsonb_array_elements(p_rows) r WHERE coalesce(r->>'month', '') !~ '^\d{4}-\d{2}(-\d{2})?$'
      OR coalesce(r->>'revenue', '') !~ '^-?\d{1,12}(\.\d{1,2})?$' OR coalesce(nullif(r->>'costs', ''), '0') !~ '^-?\d{1,12}(\.\d{1,2})?$') THEN
    RAISE EXCEPTION 'Each row needs a month like 2025-01 and a revenue number';
  END IF;
  INSERT INTO planning.imports (tenant_id, source, kind, file_name, status, rows_total, created, created_by, created_by_email)
    VALUES (p_tenant, 'csv', 'history', left(p_file_name, 200), 'imported', jsonb_array_length(p_rows), jsonb_array_length(p_rows), auth.uid(), auth.jwt()->>'email')
    RETURNING id INTO imp;
  INSERT INTO planning.history (tenant_id, month, revenue, costs, source, import_id)
    SELECT p_tenant, date_trunc('month', (left(r->>'month', 7) || '-01')::date)::date, (r->>'revenue')::numeric, coalesce(nullif(r->>'costs', ''), '0')::numeric, 'csv', imp
    FROM jsonb_array_elements(p_rows) r
    ON CONFLICT (tenant_id, month) DO UPDATE SET revenue = excluded.revenue, costs = excluded.costs, import_id = excluded.import_id;
  GET DIAGNOSTICS n = ROW_COUNT;
  RETURN json_build_object('import_id', imp, 'months', n);
END;
$$;

-- ============================================================================ Ask your business
-- The catalogue. Each question reads only p_tenant's rows, after the membership check.
CREATE FUNCTION planning.ask_catalogue()
RETURNS JSON LANGUAGE sql IMMUTABLE SET search_path = ''
AS $$
  SELECT '[
    {"key":"revenue_by_period","title":"Sales by month or quarter","params":["from","to","group"]},
    {"key":"profit_by_month","title":"Sales, costs and profit by month","params":["from","to"]},
    {"key":"top_customers","title":"Top customers by sales","params":["from","to","limit"]},
    {"key":"sales_by_product","title":"Best-selling products and services","params":["from","to","limit"]},
    {"key":"expenses_by_account","title":"Where the money went","params":["from","to","limit"]},
    {"key":"overdue_invoices","title":"Overdue invoices","params":["min_days"]},
    {"key":"bills_due","title":"Bills to pay soon","params":["days"]},
    {"key":"cash_runway","title":"Cash and runway","params":[]},
    {"key":"stock_to_reorder","title":"Stock to reorder","params":[]},
    {"key":"payroll_cost","title":"Payroll cost by month","params":["from","to"]},
    {"key":"pipeline_by_stage","title":"Sales pipeline by stage","params":[]},
    {"key":"plan_vs_actual","title":"Actual against plan","params":["from","to"]}
  ]'::json;
$$;

CREATE FUNCTION planning.ask(p_tenant UUID, p_question TEXT, p_params JSONB DEFAULT '{}'::jsonb)
RETURNS JSON LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  params JSONB := coalesce(p_params, '{}'::jsonb);
  base TEXT := accounting.base_currency(p_tenant);
  this_month DATE := date_trunc('month', current_date)::date;
  f DATE; t DATE; lim INT; n INT;
  grp TEXT;
  rows_out JSON; cols JSON; summary JSON; title TEXT; source TEXT; link TEXT;
  cash NUMERIC; burn NUMERIC; ver planning.versions;
BEGIN
  PERFORM planning.role_in(p_tenant);
  IF jsonb_typeof(params) <> 'object' THEN params := '{}'::jsonb; END IF;
  f := planning.param_date(params, 'from', (this_month - interval '11 months')::date);
  t := planning.param_date(params, 'to', current_date);
  IF t < f THEN RAISE EXCEPTION 'The end date is before the start date'; END IF;
  IF t - f > 3660 THEN RAISE EXCEPTION 'Ask about ten years or less at a time'; END IF;
  lim := planning.param_int(params, 'limit', 10, 1, 25);

  IF p_question = 'revenue_by_period' THEN
    grp := CASE WHEN params->>'group' = 'quarter' THEN 'quarter' ELSE 'month' END;
    title := 'Sales by ' || grp;
    source := 'General ledger, revenue accounts, by entry date';
    link := '/saas/accounting/reports';
    cols := '[{"key":"period","label":"Period"},{"key":"revenue","label":"Sales","kind":"money"}]';
    SELECT json_agg(x ORDER BY x.p), json_build_object('total', coalesce(sum(x.revenue), 0), 'periods', count(*)) INTO rows_out, summary FROM (
      SELECT date_trunc(grp, a.month)::date AS p,
        CASE WHEN grp = 'quarter' THEN to_char(date_trunc('quarter', a.month), 'YYYY "Q"Q') ELSE to_char(a.month, 'Mon YYYY') END AS period,
        round(sum(a.amount), 2) AS revenue
      FROM planning.actuals(p_tenant, f, t) a JOIN accounting.accounts ac ON ac.id = a.account_id AND ac.type = 'revenue'
      GROUP BY 1, 2) x;

  ELSIF p_question = 'profit_by_month' THEN
    title := 'Sales, costs and profit by month';
    source := 'General ledger, revenue and expense accounts';
    link := '/saas/accounting/reports';
    cols := '[{"key":"period","label":"Month"},{"key":"revenue","label":"Sales","kind":"money"},{"key":"costs","label":"Costs","kind":"money"},{"key":"profit","label":"Profit","kind":"money"}]';
    SELECT json_agg(x ORDER BY x.m), json_build_object('revenue', coalesce(sum(x.revenue), 0), 'costs', coalesce(sum(x.costs), 0), 'profit', coalesce(sum(x.profit), 0)) INTO rows_out, summary FROM (
      SELECT a.month AS m, to_char(a.month, 'Mon YYYY') AS period,
        round(coalesce(sum(a.amount) FILTER (WHERE ac.type = 'revenue'), 0), 2) AS revenue,
        round(coalesce(sum(a.amount) FILTER (WHERE ac.type = 'expense'), 0), 2) AS costs,
        round(coalesce(sum(a.amount) FILTER (WHERE ac.type = 'revenue'), 0) - coalesce(sum(a.amount) FILTER (WHERE ac.type = 'expense'), 0), 2) AS profit
      FROM planning.actuals(p_tenant, f, t) a JOIN accounting.accounts ac ON ac.id = a.account_id GROUP BY 1, 2) x;

  ELSIF p_question = 'top_customers' THEN
    title := 'Top customers by sales';
    source := 'Invoices sent or paid, in your base currency, by invoice date';
    link := '/saas/accounting/customers';
    cols := '[{"key":"customer","label":"Customer"},{"key":"invoices","label":"Invoices","kind":"number"},{"key":"sales","label":"Sales","kind":"money"},{"key":"owed","label":"Still owed","kind":"money"}]';
    SELECT json_agg(x ORDER BY x.sales DESC), json_build_object('customers', count(*), 'total', coalesce(sum(x.sales), 0)) INTO rows_out, summary FROM (
      SELECT coalesce(c.name, i.customer_name, 'No customer') AS customer, count(*) AS invoices,
        round(sum(coalesce(i.base_amount, i.amount)), 2) AS sales,
        round(sum(greatest(coalesce(i.base_amount, i.amount) - coalesce(i.base_settled, 0), 0)) FILTER (WHERE i.status IN ('sent', 'partial')), 2) AS owed
      FROM accounting.invoices i LEFT JOIN accounting.customers c ON c.id = i.customer_id
      WHERE i.tenant_id = p_tenant AND i.status IN ('sent', 'partial', 'paid') AND coalesce(i.invoice_date, i.created_at::date) BETWEEN f AND t
      GROUP BY 1 ORDER BY 3 DESC LIMIT lim) x;

  ELSIF p_question = 'sales_by_product' THEN
    title := 'Best-selling products and services';
    source := 'Lines on invoices sent or paid, before tax, in each invoice''s currency converted at its rate';
    link := '/saas/inventory';
    cols := '[{"key":"product","label":"Product or service"},{"key":"quantity","label":"Quantity","kind":"number"},{"key":"sales","label":"Sales","kind":"money"}]';
    SELECT json_agg(x ORDER BY x.sales DESC), json_build_object('products', count(*), 'total', coalesce(sum(x.sales), 0)) INTO rows_out, summary FROM (
      SELECT coalesce(it.name, nullif(btrim(l->>'description'), ''), 'Other') AS product,
        round(sum(coalesce(nullif(l->>'quantity', '')::numeric, 0)), 2) AS quantity,
        round(sum(coalesce(nullif(l->>'quantity', '')::numeric, 0) * coalesce(nullif(l->>'unit_price', '')::numeric, 0) * coalesce(i.exchange_rate, 1)), 2) AS sales
      FROM accounting.invoices i CROSS JOIN LATERAL jsonb_array_elements(i.line_items) l
      LEFT JOIN inventory.items it ON it.id::text = l->>'item_id' AND it.tenant_id = p_tenant
      WHERE i.tenant_id = p_tenant AND i.status IN ('sent', 'partial', 'paid') AND coalesce(i.invoice_date, i.created_at::date) BETWEEN f AND t
        AND (l->>'quantity') ~ '^\s*-?[0-9.]+\s*$' AND (l->>'unit_price') ~ '^\s*-?[0-9.]+\s*$'
      GROUP BY 1 ORDER BY 3 DESC LIMIT lim) x;

  ELSIF p_question = 'expenses_by_account' THEN
    title := 'Where the money went';
    source := 'General ledger, expense accounts, by entry date';
    link := '/saas/accounting/reports';
    cols := '[{"key":"account","label":"Account"},{"key":"amount","label":"Spent","kind":"money"}]';
    SELECT json_agg(x ORDER BY x.amount DESC), json_build_object('total', coalesce(sum(x.amount), 0)) INTO rows_out, summary FROM (
      SELECT ac.code || ' ' || ac.name AS account, round(sum(a.amount), 2) AS amount
      FROM planning.actuals(p_tenant, f, t) a JOIN accounting.accounts ac ON ac.id = a.account_id AND ac.type = 'expense'
      GROUP BY 1 HAVING sum(a.amount) <> 0 ORDER BY 2 DESC LIMIT lim) x;

  ELSIF p_question = 'overdue_invoices' THEN
    n := planning.param_int(params, 'min_days', 1, 1, 3650);
    title := 'Overdue invoices';
    source := 'Open invoices past their due date';
    link := '/saas/accounting/reminders';
    cols := '[{"key":"number","label":"Invoice"},{"key":"customer","label":"Customer"},{"key":"due_date","label":"Due","kind":"date"},{"key":"days_late","label":"Days late","kind":"number"},{"key":"open","label":"Owed","kind":"money"}]';
    SELECT json_agg(x ORDER BY x.days_late DESC), json_build_object('invoices', count(*), 'total', coalesce(sum(x.open), 0)) INTO rows_out, summary FROM (
      SELECT i.invoice_number AS number, coalesce(c.name, i.customer_name) AS customer, i.due_date, current_date - i.due_date AS days_late,
        round(coalesce(i.base_amount, i.amount) - coalesce(i.base_settled, 0), 2) AS open
      FROM accounting.invoices i LEFT JOIN accounting.customers c ON c.id = i.customer_id
      WHERE i.tenant_id = p_tenant AND i.status IN ('sent', 'partial') AND i.due_date <= current_date - n
        AND i.amount - i.amount_paid - i.amount_credited > 0
      LIMIT 100) x;

  ELSIF p_question = 'bills_due' THEN
    n := planning.param_int(params, 'days', 14, 0, 365);
    title := 'Bills to pay in the next ' || n || ' days';
    source := 'Open bills due by ' || to_char(current_date + n, 'DD Mon YYYY') || ', including overdue ones';
    link := '/saas/accounting/bills';
    cols := '[{"key":"number","label":"Bill"},{"key":"vendor","label":"Vendor"},{"key":"due_date","label":"Due","kind":"date"},{"key":"open","label":"To pay","kind":"money"}]';
    SELECT json_agg(x ORDER BY x.due_date), json_build_object('bills', count(*), 'total', coalesce(sum(x.open), 0)) INTO rows_out, summary FROM (
      SELECT b.bill_number AS number, v.name AS vendor, b.due_date, round(coalesce(b.base_amount, b.amount) - coalesce(b.base_settled, 0), 2) AS open
      FROM accounting.bills b JOIN accounting.vendors v ON v.id = b.vendor_id
      WHERE b.tenant_id = p_tenant AND b.status IN ('open', 'partial') AND b.due_date <= current_date + n
      LIMIT 100) x;

  ELSIF p_question = 'cash_runway' THEN
    title := 'Cash and runway';
    source := 'Balances of cash and bank accounts in the ledger; costs are the average of the last three closed months';
    link := '/saas/finance';
    cols := '[{"key":"account","label":"Account"},{"key":"balance","label":"Balance","kind":"money"}]';
    SELECT json_agg(x ORDER BY x.balance DESC), coalesce(sum(x.balance), 0) INTO rows_out, cash FROM (
      SELECT a.code || ' ' || a.name AS account, round(sum(l.debit - l.credit), 2) AS balance
      FROM accounting.accounts a JOIN accounting.journal_lines l ON l.account_id = a.id
      WHERE a.tenant_id = p_tenant AND a.is_cash GROUP BY 1) x;
    SELECT coalesce(sum(a.amount), 0) / 3 INTO burn FROM planning.actuals(p_tenant, (this_month - interval '3 months')::date, this_month - 1) a
      JOIN accounting.accounts ac ON ac.id = a.account_id AND ac.type = 'expense';
    summary := json_build_object('cash', cash, 'monthly_costs', round(burn, 2), 'runway_months', CASE WHEN burn > 0 THEN round(cash / burn, 1) END);

  ELSIF p_question = 'stock_to_reorder' THEN
    title := 'Stock to reorder';
    source := 'Items at or below their reorder level, counting what is already on order';
    link := '/saas/inventory/reorder';
    cols := '[{"key":"name","label":"Item"},{"key":"on_hand","label":"In stock","kind":"number"},{"key":"reorder_level","label":"Reorder at","kind":"number"},{"key":"suggested","label":"Order","kind":"number"},{"key":"vendor_name","label":"Supplier"},{"key":"cost","label":"Cost","kind":"money"}]';
    SELECT json_agg(json_build_object('name', s->>'name', 'on_hand', (s->>'on_hand')::numeric, 'reorder_level', (s->>'reorder_level')::numeric,
        'suggested', (s->>'suggested')::int, 'vendor_name', coalesce(s->>'vendor_name', 'No supplier'),
        'cost', round((s->>'suggested')::numeric * coalesce((s->>'unit_cost')::numeric, 0), 2))),
      json_build_object('items', count(*), 'total', coalesce(round(sum((s->>'suggested')::numeric * coalesce((s->>'unit_cost')::numeric, 0)), 2), 0))
      INTO rows_out, summary
      FROM json_array_elements(inventory.reorder_suggestions(p_tenant)) s;

  ELSIF p_question = 'payroll_cost' THEN
    IF NOT hr.can_run_payroll(p_tenant) THEN RAISE EXCEPTION 'Only people who run payroll can ask about pay'; END IF;
    title := 'Payroll cost by month';
    source := 'General ledger, Salaries and Wages (6200) and Employer Payroll Costs (6210)';
    link := '/saas/hr/payroll';
    cols := '[{"key":"period","label":"Month"},{"key":"pay","label":"Pay","kind":"money"},{"key":"employer","label":"Employer costs","kind":"money"},{"key":"total","label":"Total","kind":"money"}]';
    SELECT json_agg(x ORDER BY x.m), json_build_object('total', coalesce(sum(x.total), 0), 'people', (SELECT count(*) FROM hr.employees WHERE tenant_id = p_tenant AND end_date IS NULL)) INTO rows_out, summary FROM (
      SELECT a.month AS m, to_char(a.month, 'Mon YYYY') AS period,
        round(coalesce(sum(a.amount) FILTER (WHERE ac.code = '6200'), 0), 2) AS pay,
        round(coalesce(sum(a.amount) FILTER (WHERE ac.code = '6210'), 0), 2) AS employer,
        round(sum(a.amount), 2) AS total
      FROM planning.actuals(p_tenant, f, t) a JOIN accounting.accounts ac ON ac.id = a.account_id AND ac.code IN ('6200', '6210')
      GROUP BY 1, 2) x;

  ELSIF p_question = 'pipeline_by_stage' THEN
    title := 'Sales pipeline by stage';
    source := 'Open CRM deals; weighted is value times the stage''s chance of winning';
    link := '/saas/crm/pipeline';
    cols := '[{"key":"stage","label":"Stage"},{"key":"deals","label":"Deals","kind":"number"},{"key":"value","label":"Value","kind":"money"},{"key":"probability","label":"Chance","kind":"percent"},{"key":"weighted","label":"Weighted","kind":"money"}]';
    SELECT json_agg(x ORDER BY x.position), json_build_object('deals', coalesce(sum(x.deals), 0), 'value', coalesce(sum(x.value), 0), 'weighted', coalesce(sum(x.weighted), 0)) INTO rows_out, summary FROM (
      SELECT s.name AS stage, min(s.position) AS position, count(*) AS deals, round(sum(d.value), 2) AS value, max(s.probability) AS probability,
        round(sum(d.value * s.probability / 100.0), 2) AS weighted
      FROM crm.deals d JOIN crm.stages s ON s.id = d.stage_id
      WHERE d.tenant_id = p_tenant AND s.kind = 'open' GROUP BY 1) x;

  ELSIF p_question = 'plan_vs_actual' THEN
    SELECT * INTO ver FROM planning.versions WHERE tenant_id = p_tenant
      ORDER BY (status IN ('approved', 'locked')) DESC, (kind = 'budget') DESC, updated_at DESC LIMIT 1;
    IF ver.id IS NULL THEN RAISE EXCEPTION 'There is no plan yet. Make one under Analytics, Plans.'; END IF;
    f := planning.param_date(params, 'from', ver.start_month);
    t := planning.param_date(params, 'to', current_date);
    title := 'Actual against plan: ' || ver.name;
    source := 'Plan "' || ver.name || '" (' || ver.status || ') against the general ledger';
    link := '/saas/analytics/variance?v=' || ver.id;
    cols := '[{"key":"account","label":"Account"},{"key":"plan","label":"Plan","kind":"money"},{"key":"actual","label":"Actual","kind":"money"},{"key":"variance","label":"Difference","kind":"money"}]';
    SELECT json_agg(json_build_object('account', r->>'code' || ' ' || (r->>'name'), 'plan', (r->>'plan')::numeric, 'actual', (r->>'actual')::numeric,
        'variance', (r->>'variance')::numeric, 'favourable', (r->>'favourable')::boolean)),
      (planning.variance(p_tenant, ver.id, f, t, 'account'))->'totals'
      INTO rows_out, summary
      FROM json_array_elements((planning.variance(p_tenant, ver.id, f, t, 'account'))->'rows') r;
  ELSE
    RAISE EXCEPTION 'That isn''t a question this can answer yet';
  END IF;

  RETURN json_build_object('question', p_question, 'title', title, 'params', json_build_object('from', f, 'to', t, 'limit', lim) , 'base', base,
    'columns', cols, 'rows', coalesce(rows_out, '[]'::json), 'summary', summary, 'source', source, 'link', link, 'as_of', now());
END;
$$;

-- What the Ask route needs before deciding whether it may call a model
CREATE FUNCTION planning.ask_context(p_tenant UUID)
RETURNS JSON LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  PERFORM planning.role_in(p_tenant);
  RETURN json_build_object('is_demo', coalesce(demo.is_demo_tenant(p_tenant), false), 'today', current_date,
    'base', accounting.base_currency(p_tenant), 'company', (SELECT name FROM public.tenants WHERE id = p_tenant),
    'sees_pay', hr.can_run_payroll(p_tenant), 'catalogue', planning.ask_catalogue());
END;
$$;

-- ============================================================================ Agents
CREATE FUNCTION planning.agent_setting(p_tenant UUID, p_agent TEXT)
RETURNS planning.agent_settings LANGUAGE sql STABLE SECURITY DEFINER SET search_path = ''
AS $$
  SELECT coalesce(
    (SELECT s FROM planning.agent_settings s WHERE s.tenant_id = p_tenant AND s.agent = p_agent),
    ROW(p_tenant, p_agent, true, false, NULL, NULL, now())::planning.agent_settings);
$$;

-- Runs one agent: looks at the books and writes a proposal. Nothing is changed outside planning.
CREATE FUNCTION planning.run_agent(p_tenant UUID, p_agent TEXT)
RETURNS JSON LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  base TEXT := accounting.base_currency(p_tenant);
  st planning.agent_settings := planning.agent_setting(p_tenant, p_agent);
  items JSONB := '[]'::jsonb;
  total NUMERIC := 0;
  title TEXT; summary TEXT;
  new_id UUID;
  old RECORD;
  missing INT;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF p_agent NOT IN ('collections', 'purchasing', 'close') THEN
    RAISE EXCEPTION 'The cash agent runs from the Finance command centre';
  END IF;
  IF NOT st.enabled THEN RAISE EXCEPTION 'This agent is switched off for your company'; END IF;

  IF p_agent = 'collections' THEN
    WITH lv AS (
      SELECT l.days_overdue, l.name, l.message FROM accounting.followup_levels l WHERE l.tenant_id = p_tenant
      UNION ALL SELECT d.days_overdue, d.name, d.message FROM accounting.default_followup_levels() d
      WHERE NOT EXISTS (SELECT 1 FROM accounting.followup_levels WHERE tenant_id = p_tenant)
    ), inv AS (
      SELECT i.id, i.invoice_number, i.customer_id, coalesce(c.name, i.customer_name) AS customer,
        nullif(btrim(coalesce(c.email, i.customer_email)), '') AS email,
        i.amount - i.amount_paid - i.amount_credited AS open, coalesce(nullif(i.currency, ''), base) AS currency,
        round(coalesce(i.base_amount, i.amount) - coalesce(i.base_settled, 0), 2) AS base_open,
        i.due_date, current_date - i.due_date AS days_late
      FROM accounting.invoices i LEFT JOIN accounting.customers c ON c.id = i.customer_id
      WHERE i.tenant_id = p_tenant AND i.status IN ('sent', 'partial') AND i.due_date < current_date
        AND i.amount - i.amount_paid - i.amount_credited > 0
        AND NOT EXISTS (SELECT 1 FROM accounting.reminder_log g WHERE g.invoice_id = i.id AND g.created_at > now() - interval '4 days')
    )
    SELECT coalesce(jsonb_agg(jsonb_build_object(
        'key', inv.id, 'invoice_id', inv.id, 'number', inv.invoice_number, 'customer_id', inv.customer_id, 'customer', inv.customer,
        'email', inv.email, 'amount', inv.open, 'currency', inv.currency, 'base_amount', inv.base_open, 'due_date', inv.due_date,
        'days_late', inv.days_late, 'level', coalesce(lvl.name, 'Payment reminder'), 'step', 'after:' || inv.days_late,
        'subject', txt.subject, 'body', txt.body,
        'warning', CASE WHEN inv.email IS NULL THEN 'No email address, so this can only be logged as a follow-up' END
      ) ORDER BY inv.days_late DESC), '[]'::jsonb), coalesce(sum(inv.base_open), 0)
      INTO items, total
    FROM inv
    LEFT JOIN LATERAL (SELECT lv.name, lv.message FROM lv WHERE lv.days_overdue <= inv.days_late ORDER BY lv.days_overdue DESC LIMIT 1) lvl ON true
    CROSS JOIN LATERAL accounting.reminder_text(p_tenant, 'after:' || inv.days_late, lvl.message, inv.customer, inv.invoice_number,
      inv.open, inv.currency, inv.due_date, NULL) txt;
    title := CASE WHEN jsonb_array_length(items) = 1 THEN '1 payment reminder to send' ELSE jsonb_array_length(items) || ' payment reminders to send' END;
    summary := 'Overdue invoices that haven''t had a reminder in the last 4 days. Approving logs a follow-up for each customer and, when email is connected, sends the reminder.';

  ELSIF p_agent = 'purchasing' THEN
    SELECT coalesce(jsonb_agg(jsonb_build_object(
        'key', s->>'item_id', 'item_id', s->>'item_id', 'sku', s->>'sku', 'name', s->>'name', 'on_hand', (s->>'on_hand')::numeric,
        'on_order', (s->>'on_order')::numeric, 'reorder_level', (s->>'reorder_level')::numeric, 'quantity', (s->>'suggested')::int,
        'vendor_id', s->>'vendor_id', 'vendor', s->>'vendor_name', 'unit_price', round(coalesce((s->>'unit_cost')::numeric, 0), 4),
        'amount', round((s->>'suggested')::numeric * coalesce((s->>'unit_cost')::numeric, 0), 2),
        'warning', CASE WHEN s->>'vendor_id' IS NULL THEN 'No supplier set on this item, so it can''t be ordered here' END
      )), '[]'::jsonb),
      coalesce(sum(round((s->>'suggested')::numeric * coalesce((s->>'unit_cost')::numeric, 0), 2)) FILTER (WHERE s->>'vendor_id' IS NOT NULL), 0)
      INTO items, total
      FROM json_array_elements(inventory.reorder_suggestions(p_tenant)) s;
    SELECT count(*) INTO missing FROM jsonb_array_elements(items) i WHERE i->>'vendor_id' IS NULL;
    title := CASE WHEN jsonb_array_length(items) = 1 THEN 'Reorder 1 item' ELSE 'Reorder ' || jsonb_array_length(items) || ' items' END;
    summary := 'Items at or below their reorder level, topped up to their reorder-to level at the last price paid. Approving creates draft purchase orders, one per supplier, for you to send.'
      || CASE WHEN missing > 0 THEN ' ' || missing || ' need a supplier first.' ELSE '' END;

  ELSE
    SELECT coalesce(jsonb_agg(x ORDER BY x->>'kind', x->>'date'), '[]'::jsonb) INTO items FROM (
      SELECT jsonb_build_object('key', 'bank:' || b.id, 'kind', 'bank_line', 'label', 'Bank line not matched', 'detail', b.description,
        'date', b.line_date, 'amount', b.amount, 'link', '/saas/accounting/banking') AS x
      FROM accounting.bank_lines b WHERE b.tenant_id = p_tenant AND b.status = 'unmatched'
      UNION ALL
      SELECT jsonb_build_object('key', 'invoice:' || i.id, 'kind', 'draft_invoice', 'label', 'Draft invoice not sent', 'detail', i.invoice_number || ' to ' || coalesce(i.customer_name, 'a customer'),
        'date', coalesce(i.invoice_date, i.created_at::date), 'amount', i.amount, 'link', '/saas/accounting/invoice/' || i.id)
      FROM accounting.invoices i WHERE i.tenant_id = p_tenant AND i.status = 'draft'
      UNION ALL
      SELECT jsonb_build_object('key', 'bill:' || b.id, 'kind', 'draft_bill', 'label', 'Draft bill not posted', 'detail', b.bill_number || coalesce(' from ' || v.name, ''),
        'date', b.bill_date, 'amount', b.amount, 'link', '/saas/accounting/bills')
      FROM accounting.bills b LEFT JOIN accounting.vendors v ON v.id = b.vendor_id WHERE b.tenant_id = p_tenant AND b.status = 'draft'
      UNION ALL
      SELECT jsonb_build_object('key', 'expense:' || e.id, 'kind', 'expense_claim', 'label', 'Expense claim waiting', 'detail', e.claim_number || ': ' || coalesce(e.description, ''),
        'date', e.expense_date, 'amount', e.amount, 'link', '/saas/hr/expenses')
      FROM hr.expense_claims e WHERE e.tenant_id = p_tenant AND e.status IN ('submitted', 'approved') AND e.paid_on IS NULL
    ) q;
    total := jsonb_array_length(items);
    title := CASE WHEN total = 0 THEN 'Nothing open for month end' ELSE total || ' things to clear before month end' END;
    summary := 'Bank lines that aren''t matched, drafts that aren''t posted and expense claims that aren''t paid. Approving accepts the checklist and assigns it to you; each item opens where it is fixed.';
  END IF;

  -- One pending proposal per agent: a fresh run replaces the last one
  FOR old IN SELECT id FROM planning.agent_proposals WHERE tenant_id = p_tenant AND agent = p_agent AND status = 'pending' LOOP
    UPDATE planning.agent_proposals SET status = 'expired' WHERE id = old.id;
    PERFORM planning.audit(p_tenant, old.id, p_agent, 'replaced', json_build_object('reason', 'A newer run replaced it')::jsonb);
  END LOOP;

  IF jsonb_array_length(items) = 0 THEN
    PERFORM planning.audit(p_tenant, NULL, p_agent, 'ran', jsonb_build_object('found', 0));
    RETURN json_build_object('proposal', NULL, 'found', 0);
  END IF;

  INSERT INTO planning.agent_proposals (tenant_id, agent, title, summary, items, total, currency, created_by, dedupe_key)
    VALUES (p_tenant, p_agent, title, summary, items, total, base, auth.uid(), p_agent || ':' || current_date)
    RETURNING id INTO new_id;
  PERFORM planning.audit(p_tenant, new_id, p_agent, 'proposed', jsonb_build_object('items', jsonb_array_length(items), 'total', total));

  -- Auto-run only within the company's limit, and only for collections and purchasing
  IF st.auto_run AND st.updated_by IS NOT NULL
     AND EXISTS (SELECT 1 FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = st.updated_by AND role IN ('owner', 'admin'))
     AND ((p_agent = 'purchasing' AND st.spend_limit IS NOT NULL AND total <= st.spend_limit)
       OR (p_agent = 'collections' AND jsonb_array_length(items) <= coalesce(st.spend_limit, 0)))
     AND auth.uid() = st.updated_by THEN
    PERFORM planning.decide_agent(p_tenant, new_id, true, 'Approved automatically within the auto-run limit', '{}');
    UPDATE planning.agent_proposals SET auto = true WHERE id = new_id;
  END IF;
  RETURN json_build_object('proposal', new_id, 'found', jsonb_array_length(items));
END;
$$;

-- The cash agent's proposal comes from the command centre's own numbers (lib/command.ts), so it
-- says exactly what that page says. It is checked against the ledger cash balance here.
CREATE FUNCTION planning.propose_cash(p_tenant UUID, p_idle NUMERIC, p_rate NUMERIC, p_detail JSONB)
RETURNS UUID LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  cash NUMERIC;
  base TEXT := accounting.base_currency(p_tenant);
  st planning.agent_settings := planning.agent_setting(p_tenant, 'cash');
  new_id UUID;
  old RECORD;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF NOT st.enabled THEN RAISE EXCEPTION 'This agent is switched off for your company'; END IF;
  SELECT coalesce(sum(l.debit - l.credit), 0) INTO cash FROM accounting.journal_lines l JOIN accounting.accounts a ON a.id = l.account_id
    WHERE a.tenant_id = p_tenant AND a.is_cash;
  IF p_idle IS NULL OR p_idle <= 0 THEN RAISE EXCEPTION 'There''s no spare cash to move'; END IF;
  IF p_idle > cash THEN RAISE EXCEPTION 'That is more than the cash in the bank'; END IF;
  IF p_rate IS NULL OR p_rate < 0 OR p_rate > 25 THEN RAISE EXCEPTION 'The rate doesn''t look right'; END IF;
  FOR old IN SELECT id FROM planning.agent_proposals WHERE tenant_id = p_tenant AND agent = 'cash' AND status = 'pending' LOOP
    UPDATE planning.agent_proposals SET status = 'expired' WHERE id = old.id;
    PERFORM planning.audit(p_tenant, old.id, 'cash', 'replaced', '{"reason":"A newer run replaced it"}'::jsonb);
  END LOOP;
  INSERT INTO planning.agent_proposals (tenant_id, agent, title, summary, items, total, currency, created_by, dedupe_key)
  VALUES (p_tenant, 'cash', 'Put ' || base || ' ' || to_char(round(p_idle), 'FM999,999,999,990') || ' of spare cash to work',
    'The 13-week forecast never needs this cash above your minimum. At ' || round(p_rate, 2) || '% it would earn about '
      || base || ' ' || to_char(round(p_idle * p_rate / 100), 'FM999,999,999,990') || ' a year. Approving records the decision; you place the order yourself in Portfolio, because moving money always needs a person.',
    jsonb_build_array(jsonb_build_object('key', 'cash', 'amount', round(p_idle, 2), 'rate', p_rate, 'per_year', round(p_idle * p_rate / 100, 2),
      'cash_in_bank', round(cash, 2), 'detail', coalesce(p_detail, '{}'::jsonb), 'link', '/saas/finance/portfolio?buy=SGOV&amount=' || floor(p_idle))),
    round(p_idle, 2), base, auth.uid(), 'cash:' || current_date)
  RETURNING id INTO new_id;
  PERFORM planning.audit(p_tenant, new_id, 'cash', 'proposed', jsonb_build_object('amount', round(p_idle, 2), 'rate', p_rate));
  RETURN new_id;
END;
$$;

-- Approve or turn down. Approving does the work, as the person approving.
CREATE FUNCTION planning.decide_agent(p_tenant UUID, p_proposal UUID, p_approve BOOLEAN, p_note TEXT, p_skip TEXT[])
RETURNS JSON LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  p planning.agent_proposals;
  it JSONB;
  lines JSONB := '[]'::jsonb;
  made JSON;
  logged INT := 0; queued INT := 0;
  email BOOLEAN := accounting.email_connected() AND NOT coalesce(demo.is_demo_tenant(p_tenant), false);
  res JSONB;
  skip TEXT[] := coalesce(p_skip, '{}');
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  SELECT * INTO p FROM planning.agent_proposals WHERE id = p_proposal AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Proposal not found'; END IF;
  IF p.status <> 'pending' THEN RAISE EXCEPTION 'This proposal was already %', p.status; END IF;
  IF length(p_note) > 1000 THEN RAISE EXCEPTION 'Keep the note under 1000 characters'; END IF;

  IF NOT p_approve THEN
    UPDATE planning.agent_proposals SET status = 'rejected', decided_by = auth.uid(), decided_at = now(), decision_note = nullif(btrim(coalesce(p_note, '')), '')
      WHERE id = p_proposal;
    PERFORM planning.audit(p_tenant, p_proposal, p.agent, 'rejected', jsonb_build_object('note', p_note));
    RETURN json_build_object('status', 'rejected');
  END IF;

  UPDATE planning.agent_proposals SET status = 'approved', decided_by = auth.uid(), decided_at = now(),
    decision_note = nullif(btrim(coalesce(p_note, '')), ''), skipped = skip WHERE id = p_proposal;
  PERFORM planning.audit(p_tenant, p_proposal, p.agent, 'approved', jsonb_build_object('note', p_note, 'skipped', skip));

  BEGIN
    IF p.agent = 'collections' THEN
      FOR it IN SELECT x FROM jsonb_array_elements(p.items) x WHERE NOT (x->>'key' = ANY(skip)) LOOP
        -- Skip anything paid since the proposal was written
        CONTINUE WHEN NOT EXISTS (SELECT 1 FROM accounting.invoices i WHERE i.id = (it->>'invoice_id')::uuid AND i.tenant_id = p_tenant
          AND i.status IN ('sent', 'partial') AND i.amount - i.amount_paid - i.amount_credited > 0);
        IF it->>'customer_id' IS NOT NULL THEN
          PERFORM accounting.log_followup(p_tenant, (it->>'customer_id')::uuid, it->>'level',
            'Reminder for ' || (it->>'number') || ' approved from the collections agent' || CASE WHEN email AND it->>'email' IS NOT NULL THEN ' and sent by email' ELSE '' END, NULL);
          logged := logged + 1;
        END IF;
        IF email AND it->>'email' IS NOT NULL THEN
          INSERT INTO accounting.reminder_log (tenant_id, invoice_id, customer_id, step, step_label, to_address, subject, body)
            VALUES (p_tenant, (it->>'invoice_id')::uuid, nullif(it->>'customer_id', '')::uuid, it->>'step', coalesce(it->>'level', 'Payment reminder'),
              it->>'email', it->>'subject', it->>'body')
            ON CONFLICT (invoice_id, step) DO NOTHING;
          IF FOUND THEN queued := queued + 1; END IF;
        END IF;
      END LOOP;
      res := jsonb_build_object('followups', logged, 'emails_queued', queued, 'email_connected', email,
        'message', CASE WHEN email THEN queued || ' reminders queued to send and ' || logged || ' follow-ups logged'
          ELSE logged || ' follow-ups logged. Email isn''t connected' || CASE WHEN coalesce(demo.is_demo_tenant(p_tenant), false) THEN ' in the demo' ELSE '' END || ', so nothing was emailed.' END);

    ELSIF p.agent = 'purchasing' THEN
      SELECT coalesce(jsonb_agg(jsonb_build_object('item_id', x->>'item_id', 'quantity', (x->>'quantity')::int, 'unit_price', x->>'unit_price', 'vendor_id', x->>'vendor_id')), '[]'::jsonb)
        INTO lines FROM jsonb_array_elements(p.items) x
        WHERE NOT (x->>'key' = ANY(skip)) AND x->>'vendor_id' IS NOT NULL AND (x->>'quantity')::int > 0;
      IF jsonb_array_length(lines) = 0 THEN RAISE EXCEPTION 'Nothing left to order once the skipped items are taken out'; END IF;
      made := inventory.create_reorder_orders(p_tenant, lines, current_date + 7);
      res := jsonb_build_object('orders', made, 'message', json_array_length(made) || ' draft purchase orders made. Open them in Purchase orders to send.');

    ELSIF p.agent = 'close' THEN
      res := jsonb_build_object('accepted', jsonb_array_length(p.items) - cardinality(skip), 'owner', auth.jwt()->>'email',
        'message', 'Checklist accepted. Work through each item from its link.');

    ELSE
      res := jsonb_build_object('message', 'Decision recorded. Place the order yourself in Portfolio; Get-ly never moves money on its own.',
        'link', p.items->0->>'link');
    END IF;

    UPDATE planning.agent_proposals SET status = 'done', executed_at = now(), result = res WHERE id = p_proposal;
    PERFORM planning.audit(p_tenant, p_proposal, p.agent, 'done', res);
  EXCEPTION WHEN OTHERS THEN
    UPDATE planning.agent_proposals SET status = 'failed', executed_at = now(), result = jsonb_build_object('error', SQLERRM) WHERE id = p_proposal;
    PERFORM planning.audit(p_tenant, p_proposal, p.agent, 'failed', jsonb_build_object('error', SQLERRM));
    res := jsonb_build_object('error', SQLERRM);
  END;
  RETURN json_build_object('status', (SELECT status FROM planning.agent_proposals WHERE id = p_proposal), 'result', res);
END;
$$;

CREATE FUNCTION planning.save_agent_settings(p_tenant UUID, p_agent TEXT, p_enabled BOOLEAN, p_auto_run BOOLEAN, p_limit NUMERIC)
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF p_agent NOT IN ('collections', 'purchasing', 'close', 'cash') THEN RAISE EXCEPTION 'Agent not found'; END IF;
  IF p_auto_run AND p_agent NOT IN ('collections', 'purchasing') THEN
    RAISE EXCEPTION 'Only the collections and purchasing agents can run on their own';
  END IF;
  IF p_auto_run AND (p_limit IS NULL OR p_limit <= 0) THEN
    RAISE EXCEPTION 'Set a limit before turning on auto-run';
  END IF;
  IF p_limit IS NOT NULL AND (p_limit < 0 OR p_limit > 1e9) THEN RAISE EXCEPTION 'Enter a limit of zero or more'; END IF;
  INSERT INTO planning.agent_settings (tenant_id, agent, enabled, auto_run, spend_limit, updated_by)
    VALUES (p_tenant, p_agent, coalesce(p_enabled, true), coalesce(p_auto_run, false), p_limit, auth.uid())
    ON CONFLICT (tenant_id, agent) DO UPDATE SET enabled = excluded.enabled, auto_run = excluded.auto_run,
      spend_limit = excluded.spend_limit, updated_by = excluded.updated_by, updated_at = now();
  PERFORM planning.audit(p_tenant, NULL, p_agent, 'settings', jsonb_build_object('enabled', p_enabled, 'auto_run', p_auto_run, 'limit', p_limit));
END;
$$;

CREATE FUNCTION planning.agents_overview(p_tenant UUID)
RETURNS JSON LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE result JSON;
BEGIN
  PERFORM planning.role_in(p_tenant);
  SELECT json_build_object(
    'role', planning.role_in(p_tenant),
    'base', accounting.base_currency(p_tenant),
    'email_connected', accounting.email_connected(),
    'is_demo', coalesce(demo.is_demo_tenant(p_tenant), false),
    'settings', (SELECT json_agg(json_build_object('agent', a, 'enabled', (planning.agent_setting(p_tenant, a)).enabled,
        'auto_run', (planning.agent_setting(p_tenant, a)).auto_run, 'spend_limit', (planning.agent_setting(p_tenant, a)).spend_limit,
        'last_run', (SELECT max(at) FROM planning.agent_audit WHERE tenant_id = p_tenant AND agent = a AND action IN ('proposed', 'ran'))))
      FROM unnest(ARRAY['collections', 'purchasing', 'close', 'cash']) a),
    'proposals', coalesce((SELECT json_agg(x ORDER BY x.created_at DESC) FROM (
      SELECT p.*, u.email AS decided_by_email, c.email AS created_by_email
      FROM planning.agent_proposals p LEFT JOIN auth.users u ON u.id = p.decided_by LEFT JOIN auth.users c ON c.id = p.created_by
      WHERE p.tenant_id = p_tenant AND (p.status = 'pending' OR p.created_at > now() - interval '90 days')
      ORDER BY p.created_at DESC LIMIT 60) x), '[]'::json),
    'audit', coalesce((SELECT json_agg(x ORDER BY x.at DESC) FROM (
      SELECT a.id, a.proposal_id, a.agent, a.at, a.actor_email, a.action, a.detail FROM planning.agent_audit a
      WHERE a.tenant_id = p_tenant ORDER BY a.at DESC LIMIT 100) x), '[]'::json)
  ) INTO result;
  RETURN result;
END;
$$;

-- pg_cron, every morning: run the agents a company has switched on and set to auto-run, as the
-- person who switched auto-run on (so the books record who it acted for). Demo companies skip.
CREATE FUNCTION planning.run_agents_scheduled()
RETURNS INT LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE s RECORD; n INT := 0;
BEGIN
  FOR s IN
    SELECT st.* FROM planning.agent_settings st
    WHERE st.enabled AND st.auto_run AND st.agent IN ('collections', 'purchasing') AND st.updated_by IS NOT NULL
      AND NOT coalesce(demo.is_demo_tenant(st.tenant_id), false)
      AND EXISTS (SELECT 1 FROM public.tenant_members m WHERE m.tenant_id = st.tenant_id AND m.user_id = st.updated_by AND m.role IN ('owner', 'admin'))
  LOOP
    BEGIN
      PERFORM set_config('request.jwt.claims', json_build_object('sub', s.updated_by, 'role', 'authenticated',
        'email', (SELECT email FROM auth.users WHERE id = s.updated_by))::text, true);
      PERFORM planning.run_agent(s.tenant_id, s.agent);
      n := n + 1;
    EXCEPTION WHEN OTHERS THEN
      RAISE WARNING 'Agent % for % failed: %', s.agent, s.tenant_id, SQLERRM;
    END;
  END LOOP;
  PERFORM set_config('request.jwt.claims', '', true);
  RETURN n;
END;
$$;

-- ============================================================================ Connectors
CREATE FUNCTION planning.connectors(p_tenant UUID)
RETURNS JSON LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE result JSON; r TEXT := planning.role_in(p_tenant);
BEGIN
  SELECT json_build_object(
    'role', r,
    'is_demo', coalesce(demo.is_demo_tenant(p_tenant), false),
    'connections', coalesce((SELECT json_agg(json_build_object('id', c.id, 'provider', c.provider, 'status', c.status,
        'client_id', CASE WHEN r IN ('owner', 'admin') THEN c.client_id END, 'has_secret', c.client_secret_id IS NOT NULL,
        'shop_domain', c.shop_domain, 'external_id', c.external_id, 'account_name', c.account_name,
        'connected_at', c.connected_at, 'last_sync_at', c.last_sync_at, 'last_error', c.last_error, 'last_result', c.last_result,
        'token_expires_at', c.token_expires_at,
        'inbox', (SELECT count(*) FROM planning.inbox i WHERE i.connection_id = c.id AND i.imported_at IS NULL)))
      FROM planning.connections c WHERE c.tenant_id = p_tenant), '[]'::json),
    -- Card payments already use Stripe through the accounting service
    'card_payments', accounting.online_payments_on(p_tenant),
    -- The scheduler reads each person's calendar from its private iCal address
    'calendar_feeds', (SELECT count(*) FROM scheduler.busy_feeds WHERE tenant_id = p_tenant),
    'calendar_errors', (SELECT count(*) FROM scheduler.busy_feeds WHERE tenant_id = p_tenant AND last_error IS NOT NULL),
    'imports', coalesce((SELECT json_agg(x ORDER BY x.created_at DESC) FROM (
      SELECT id, source, kind, file_name, status, rows_total, created, skipped, failed, summary, created_by_email, created_at
      FROM planning.imports WHERE tenant_id = p_tenant ORDER BY created_at DESC LIMIT 30) x), '[]'::json),
    'bank_accounts', coalesce((SELECT json_agg(json_build_object('id', id, 'code', code, 'name', name) ORDER BY code)
      FROM accounting.accounts WHERE tenant_id = p_tenant AND is_cash AND is_active), '[]'::json)
  ) INTO result;
  RETURN result;
END;
$$;

CREATE FUNCTION planning.connection_for(p_tenant UUID, p_provider TEXT)
RETURNS planning.connections LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE c planning.connections;
BEGIN
  IF p_provider NOT IN ('quickbooks', 'xero', 'shopify', 'stripe') THEN RAISE EXCEPTION 'Connector not found'; END IF;
  SELECT * INTO c FROM planning.connections WHERE tenant_id = p_tenant AND provider = p_provider;
  IF NOT FOUND THEN
    INSERT INTO planning.connections (tenant_id, provider, created_by) VALUES (p_tenant, p_provider, auth.uid()) RETURNING * INTO c;
  END IF;
  RETURN c;
END;
$$;

CREATE FUNCTION planning.put_secret(p_id UUID, p_value TEXT, p_name TEXT)
RETURNS UUID LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  IF p_id IS NOT NULL AND EXISTS (SELECT 1 FROM vault.secrets WHERE id = p_id) THEN
    PERFORM vault.update_secret(p_id, p_value);
    RETURN p_id;
  END IF;
  RETURN vault.create_secret(p_value, p_name || ':' || gen_random_uuid(), 'Get-ly connector');
END;
$$;

CREATE FUNCTION planning.read_secret(p_id UUID)
RETURNS TEXT LANGUAGE sql STABLE SECURITY DEFINER SET search_path = ''
AS $$ SELECT decrypted_secret FROM vault.decrypted_secrets WHERE id = p_id $$;

-- The company's own app: client id and secret from the provider's developer site.
-- Stripe uses a restricted API key in place of an app (p_client_secret, read-only payouts).
CREATE FUNCTION planning.save_connector_app(p_tenant UUID, p_provider TEXT, p_client_id TEXT, p_client_secret TEXT, p_shop TEXT)
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE c planning.connections; sid UUID; shop TEXT := lower(btrim(coalesce(p_shop, '')));
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF coalesce(demo.is_demo_tenant(p_tenant), false) THEN
    RAISE EXCEPTION 'Connecting outside apps is turned off in the demo account. Sign up for your own free account to use it.';
  END IF;
  c := planning.connection_for(p_tenant, p_provider);
  IF p_provider = 'stripe' THEN
    IF coalesce(p_client_secret, '') !~ '^rk_(live|test)_[A-Za-z0-9]{10,200}$' THEN
      RAISE EXCEPTION 'Paste a Stripe restricted key (it starts rk_live_ or rk_test_) with read access to payouts and balance';
    END IF;
  ELSE
    IF length(btrim(coalesce(p_client_id, ''))) NOT BETWEEN 8 AND 200 THEN RAISE EXCEPTION 'Paste the client ID from your app'; END IF;
    IF p_client_secret IS NOT NULL AND length(btrim(p_client_secret)) NOT BETWEEN 8 AND 300 THEN RAISE EXCEPTION 'Paste the client secret from your app'; END IF;
    IF p_client_secret IS NULL AND c.client_secret_id IS NULL THEN RAISE EXCEPTION 'Paste the client secret from your app'; END IF;
  END IF;
  IF p_provider = 'shopify' THEN
    shop := regexp_replace(regexp_replace(shop, '^https?://', ''), '/.*$', '');
    IF shop !~ '\.myshopify\.com$' THEN shop := shop || '.myshopify.com'; END IF;
    IF shop !~ '^[a-z0-9][a-z0-9-]{0,60}\.myshopify\.com$' THEN RAISE EXCEPTION 'Enter your shop address, like your-shop.myshopify.com'; END IF;
  END IF;
  IF p_client_secret IS NOT NULL THEN
    sid := planning.put_secret(c.client_secret_id, btrim(p_client_secret), 'planning:' || p_provider || ':app');
  END IF;
  UPDATE planning.connections SET client_id = nullif(btrim(coalesce(p_client_id, '')), ''), client_secret_id = coalesce(sid, client_secret_id),
    shop_domain = CASE WHEN p_provider = 'shopify' THEN shop END,
    -- Stripe's key is the whole connection
    status = CASE WHEN p_provider = 'stripe' THEN 'connected' WHEN status = 'connected' THEN status ELSE 'ready' END,
    connected_at = CASE WHEN p_provider = 'stripe' THEN now() ELSE connected_at END,
    last_error = NULL, updated_at = now()
  WHERE id = c.id;
END;
$$;

-- Step 1 of OAuth: a one-time state for the provider to send back
CREATE FUNCTION planning.oauth_begin(p_tenant UUID, p_provider TEXT)
RETURNS JSON LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE c planning.connections; state TEXT := encode(extensions.gen_random_bytes(24), 'hex');
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF coalesce(demo.is_demo_tenant(p_tenant), false) THEN
    RAISE EXCEPTION 'Connecting outside apps is turned off in the demo account. Sign up for your own free account to use it.';
  END IF;
  c := planning.connection_for(p_tenant, p_provider);
  IF p_provider = 'stripe' THEN RAISE EXCEPTION 'Stripe connects with a restricted key, not a sign-in'; END IF;
  IF c.client_id IS NULL OR c.client_secret_id IS NULL THEN RAISE EXCEPTION 'Add your app''s client ID and secret first'; END IF;
  UPDATE planning.connections SET oauth_state_hash = encode(extensions.digest(state, 'sha256'), 'hex'), oauth_state_at = now() WHERE id = c.id;
  RETURN json_build_object('state', state, 'client_id', c.client_id, 'shop', c.shop_domain);
END;
$$;

-- Step 2: the API route swaps the code for tokens with the app secret this returns
CREATE FUNCTION planning.oauth_app(p_tenant UUID, p_provider TEXT, p_state TEXT)
RETURNS JSON LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE c planning.connections;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  SELECT * INTO c FROM planning.connections WHERE tenant_id = p_tenant AND provider = p_provider;
  IF NOT FOUND OR c.oauth_state_hash IS NULL OR c.oauth_state_hash <> encode(extensions.digest(coalesce(p_state, ''), 'sha256'), 'hex')
     OR c.oauth_state_at < now() - interval '15 minutes' THEN
    RAISE EXCEPTION 'That sign-in link has expired. Start connecting again.';
  END IF;
  RETURN json_build_object('client_id', c.client_id, 'client_secret', planning.read_secret(c.client_secret_id), 'shop', c.shop_domain, 'connection_id', c.id);
END;
$$;

CREATE FUNCTION planning.oauth_complete(p_tenant UUID, p_provider TEXT, p_state TEXT, p_tokens JSONB, p_external_id TEXT, p_account_name TEXT, p_expires_at TIMESTAMPTZ)
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE c planning.connections; tid UUID;
BEGIN
  PERFORM planning.oauth_app(p_tenant, p_provider, p_state);
  SELECT * INTO c FROM planning.connections WHERE tenant_id = p_tenant AND provider = p_provider;
  IF jsonb_typeof(p_tokens) <> 'object' OR coalesce(p_tokens->>'access_token', '') = '' THEN RAISE EXCEPTION 'No access token came back'; END IF;
  tid := planning.put_secret(c.token_secret_id, p_tokens::text, 'planning:' || p_provider || ':tokens');
  UPDATE planning.connections SET token_secret_id = tid, token_expires_at = p_expires_at, external_id = left(p_external_id, 200),
    account_name = left(p_account_name, 200), status = 'connected', connected_at = now(), oauth_state_hash = NULL,
    oauth_state_at = NULL, last_error = NULL, updated_at = now()
  WHERE id = c.id;
END;
$$;

-- For the sync route: the app secret and tokens, to owners and admins only
CREATE FUNCTION planning.connector_credentials(p_tenant UUID, p_provider TEXT)
RETURNS JSON LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE c planning.connections;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  SELECT * INTO c FROM planning.connections WHERE tenant_id = p_tenant AND provider = p_provider;
  IF NOT FOUND OR c.status <> 'connected' THEN RAISE EXCEPTION 'Connect % first', p_provider; END IF;
  RETURN json_build_object('client_id', c.client_id, 'client_secret', planning.read_secret(c.client_secret_id),
    'tokens', CASE WHEN c.token_secret_id IS NOT NULL THEN planning.read_secret(c.token_secret_id)::json END,
    'expires_at', c.token_expires_at, 'external_id', c.external_id, 'shop', c.shop_domain, 'connection_id', c.id);
END;
$$;

CREATE FUNCTION planning.save_tokens(p_tenant UUID, p_provider TEXT, p_tokens JSONB, p_expires_at TIMESTAMPTZ)
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE c planning.connections;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  SELECT * INTO c FROM planning.connections WHERE tenant_id = p_tenant AND provider = p_provider;
  IF NOT FOUND THEN RAISE EXCEPTION 'Connector not found'; END IF;
  UPDATE planning.connections SET token_secret_id = planning.put_secret(c.token_secret_id, p_tokens::text, 'planning:' || p_provider || ':tokens'),
    token_expires_at = p_expires_at, updated_at = now() WHERE id = c.id;
END;
$$;

CREATE FUNCTION planning.connector_result(p_tenant UUID, p_provider TEXT, p_ok BOOLEAN, p_error TEXT, p_result JSONB)
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  UPDATE planning.connections SET last_sync_at = now(), last_error = CASE WHEN p_ok THEN NULL ELSE left(p_error, 500) END,
    last_result = p_result, status = CASE WHEN p_ok THEN 'connected' ELSE 'error' END, updated_at = now()
    WHERE tenant_id = p_tenant AND provider = p_provider;
END;
$$;

CREATE FUNCTION planning.disconnect(p_tenant UUID, p_provider TEXT)
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE c planning.connections;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  SELECT * INTO c FROM planning.connections WHERE tenant_id = p_tenant AND provider = p_provider;
  IF NOT FOUND THEN RETURN; END IF;
  DELETE FROM vault.secrets WHERE id IN (c.client_secret_id, c.token_secret_id);
  DELETE FROM planning.connections WHERE id = c.id;
END;
$$;

-- Shopify sends webhooks here (through the Next route), signed with the app secret. The raw body
-- is checked against the HMAC before anything is stored. Open to the public key on purpose.
CREATE FUNCTION planning.shopify_webhook(p_connection UUID, p_topic TEXT, p_raw TEXT, p_hmac TEXT)
RETURNS JSON LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE c planning.connections; body JSONB; secret TEXT;
BEGIN
  SELECT * INTO c FROM planning.connections WHERE id = p_connection AND provider = 'shopify' AND status IN ('connected', 'error');
  IF NOT FOUND THEN RETURN json_build_object('status', 404); END IF;
  secret := planning.read_secret(c.client_secret_id);
  IF secret IS NULL OR p_hmac IS NULL OR encode(extensions.hmac(convert_to(p_raw, 'UTF8'), convert_to(secret, 'UTF8'), 'sha256'), 'base64') <> p_hmac THEN
    RETURN json_build_object('status', 401);
  END IF;
  IF p_topic NOT IN ('orders/create', 'orders/paid', 'products/create', 'products/update', 'app/uninstalled') THEN
    RETURN json_build_object('status', 200, 'ignored', true);
  END IF;
  IF p_topic = 'app/uninstalled' THEN
    UPDATE planning.connections SET status = 'error', last_error = 'The app was removed from the Shopify store', updated_at = now() WHERE id = c.id;
    RETURN json_build_object('status', 200);
  END IF;
  IF length(p_raw) > 500000 THEN RETURN json_build_object('status', 413); END IF;
  body := p_raw::jsonb;
  IF (SELECT count(*) FROM planning.inbox WHERE connection_id = c.id AND imported_at IS NULL) >= 5000 THEN
    RETURN json_build_object('status', 429);
  END IF;
  INSERT INTO planning.inbox (tenant_id, connection_id, topic, external_id, payload)
    VALUES (c.tenant_id, c.id, split_part(p_topic, '/', 1), body->>'id', body)
    ON CONFLICT (connection_id, topic, external_id) DO UPDATE SET payload = excluded.payload, received_at = now();
  RETURN json_build_object('status', 200);
END;
$$;

CREATE FUNCTION planning.inbox_items(p_tenant UUID, p_provider TEXT)
RETURNS JSON LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  RETURN coalesce((SELECT json_agg(json_build_object('id', i.id, 'topic', i.topic, 'external_id', i.external_id, 'payload', i.payload, 'received_at', i.received_at) ORDER BY i.received_at)
    FROM planning.inbox i JOIN planning.connections c ON c.id = i.connection_id
    WHERE i.tenant_id = p_tenant AND c.provider = p_provider AND i.imported_at IS NULL LIMIT 500), '[]'::json);
END;
$$;

CREATE FUNCTION planning.inbox_done(p_tenant UUID, p_ids UUID[])
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  UPDATE planning.inbox SET imported_at = now() WHERE tenant_id = p_tenant AND id = ANY(p_ids);
END;
$$;

-- ============================================================================ Import
-- p_kind: customers, vendors, items, opening_balances, invoices, bills, bank_lines.
-- p_options: date (opening balances), account_id (bank lines), already_counted (invoices and bills
-- that were already in the old books' profit), create_customers / create_vendors.
-- Each row is created inside its own savepoint. In a dry run every savepoint is rolled back, so
-- the preview is what really happens, including the checks the accounting triggers make.
CREATE FUNCTION planning.import_rows(p_tenant UUID, p_source TEXT, p_kind TEXT, p_rows JSONB, p_options JSONB, p_dry_run BOOLEAN, p_file_name TEXT)
RETURNS JSON LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  opts JSONB := coalesce(p_options, '{}'::jsonb);
  r JSONB;
  n INT := 0;
  out_rows JSONB := '[]'::jsonb;
  action TEXT; label TEXT; detail TEXT; amount NUMERIC; ref TEXT; rec UUID;
  seen TEXT[] := '{}';
  key TEXT;
  created INT := 0; skipped INT := 0; failed INT := 0;
  imp UUID;
  cust UUID; vend UUID; acct UUID; item UUID;
  d DATE; due DATE;
  lines JSONB := '[]'::jsonb;
  dr NUMERIC := 0; cr NUMERIC := 0;
  counted NUMERIC := 0;
  counted_by_account JSONB := '{}'::jsonb;
  bank JSONB := '[]'::jsonb;
  bank_result JSON;
  equity UUID := coalesce(accounting.account_by_code(p_tenant, '3100'), accounting.account_by_code(p_tenant, '3000'));
  sales UUID := accounting.account_by_code(p_tenant, '4000');
  general UUID := accounting.account_by_code(p_tenant, '6000');
  num_re CONSTANT TEXT := '^-?\d{1,12}(\.\d{1,4})?$';
  date_re CONSTANT TEXT := '^\d{4}-\d{2}-\d{2}$';
  dry_marker CONSTANT TEXT := 'planning-dry-run';
  v_status TEXT;
  home TEXT := accounting.base_currency(p_tenant);
  cur TEXT; rate NUMERIC;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF p_kind IN ('opening_balances', 'bank_lines') THEN PERFORM accounting.require_manager(p_tenant); END IF;
  IF p_source NOT IN ('csv', 'excel', 'quickbooks', 'xero', 'shopify', 'stripe') THEN RAISE EXCEPTION 'Unknown source'; END IF;
  IF p_kind NOT IN ('customers', 'vendors', 'items', 'opening_balances', 'invoices', 'bills', 'bank_lines') THEN RAISE EXCEPTION 'Choose what to import'; END IF;
  IF jsonb_typeof(p_rows) <> 'array' OR jsonb_array_length(p_rows) = 0 THEN RAISE EXCEPTION 'The file has no rows'; END IF;
  IF jsonb_array_length(p_rows) > 2000 THEN RAISE EXCEPTION 'Import up to 2000 rows at a time'; END IF;

  -- Opening balances are one entry: check the whole set first
  IF p_kind = 'opening_balances' THEN
    d := planning.param_date(opts, 'date', NULL);
    IF d IS NULL THEN RAISE EXCEPTION 'Choose the date of the opening balances (the day before you start on Get-ly)'; END IF;
    FOR r IN SELECT x FROM jsonb_array_elements(p_rows) x LOOP
      n := n + 1;
      action := 'create'; detail := NULL;
      SELECT id INTO acct FROM accounting.accounts WHERE tenant_id = p_tenant AND code = btrim(coalesce(r->>'account_code', '')) AND is_active;
      IF acct IS NULL THEN action := 'error'; detail := 'No active account with code ' || coalesce(r->>'account_code', '(blank)');
      ELSIF coalesce(nullif(r->>'debit', ''), '0') !~ num_re OR coalesce(nullif(r->>'credit', ''), '0') !~ num_re THEN action := 'error'; detail := 'Debit and credit must be numbers';
      ELSIF btrim(r->>'account_code') IN ('1200', '2000') THEN action := 'error'; detail := 'Bring in what customers owe and what you owe as open invoices and bills, so each one can be paid';
      END IF;
      amount := CASE WHEN action = 'error' THEN 0 ELSE coalesce(nullif(r->>'debit', '')::numeric, 0) - coalesce(nullif(r->>'credit', '')::numeric, 0) END;
      IF action = 'create' AND amount = 0 THEN action := 'skip'; detail := 'Zero balance'; END IF;
      IF action = 'create' THEN
        lines := lines || jsonb_build_object('account_id', acct, 'debit', greatest(amount, 0), 'credit', greatest(-amount, 0));
        dr := dr + greatest(amount, 0); cr := cr + greatest(-amount, 0);
      END IF;
      out_rows := out_rows || jsonb_build_object('row', n, 'action', action, 'label', coalesce(r->>'account_code', '') || ' ' || coalesce((SELECT name FROM accounting.accounts WHERE id = acct), ''), 'detail', detail, 'amount', amount);
    END LOOP;
    IF EXISTS (SELECT 1 FROM jsonb_array_elements(out_rows) x WHERE x->>'action' = 'error') THEN
      RETURN json_build_object('dry_run', true, 'ok', false, 'rows', out_rows, 'debits', dr, 'credits', cr, 'message', 'Fix the rows marked in red, then check again.');
    END IF;
    IF round(dr, 2) <> round(cr, 2) THEN
      RETURN json_build_object('dry_run', true, 'ok', false, 'rows', out_rows, 'debits', dr, 'credits', cr,
        'message', 'Debits and credits differ by ' || round(abs(dr - cr), 2) || '. Opening balances must balance; add the difference to Owner''s Equity if you are sure.');
    END IF;
    BEGIN
      rec := accounting.create_journal_entry(p_tenant, d, 'Opening balances (imported)', lines);
      IF p_dry_run THEN RAISE EXCEPTION USING MESSAGE = dry_marker; END IF;
    EXCEPTION WHEN OTHERS THEN
      IF SQLERRM <> dry_marker THEN
        RETURN json_build_object('dry_run', true, 'ok', false, 'rows', out_rows, 'debits', dr, 'credits', cr, 'message', SQLERRM);
      END IF;
    END;
    IF p_dry_run THEN
      RETURN json_build_object('dry_run', true, 'ok', true, 'rows', out_rows, 'debits', dr, 'credits', cr,
        'message', 'One journal entry dated ' || to_char(d, 'DD Mon YYYY') || ' with ' || jsonb_array_length(lines) || ' lines will be made.');
    END IF;
    INSERT INTO planning.imports (tenant_id, source, kind, file_name, status, rows_total, created, skipped, failed, summary, created_by, created_by_email)
      VALUES (p_tenant, p_source, p_kind, left(p_file_name, 200), 'imported', n, jsonb_array_length(lines), n - jsonb_array_length(lines), 0,
        jsonb_build_object('entry_id', rec, 'debits', dr), auth.uid(), auth.jwt()->>'email')
      RETURNING id INTO imp;
    RETURN json_build_object('dry_run', false, 'ok', true, 'import_id', imp, 'rows', out_rows, 'created', jsonb_array_length(lines), 'entry_id', rec);
  END IF;

  IF p_kind = 'bank_lines' THEN
    PERFORM accounting.require_bank_account(p_tenant, nullif(opts->>'account_id', '')::uuid);
  END IF;

  FOR r IN SELECT x FROM jsonb_array_elements(p_rows) x LOOP
    n := n + 1;
    action := 'create'; detail := NULL; amount := NULL; rec := NULL;
    ref := nullif(btrim(coalesce(r->>'external_ref', r->>'number', r->>'sku', '')), '');
    label := coalesce(nullif(btrim(r->>'name'), ''), nullif(btrim(r->>'number'), ''), nullif(btrim(r->>'description'), ''), 'Row ' || n);

    -- Already brought in from this source before
    IF ref IS NOT NULL AND EXISTS (SELECT 1 FROM planning.import_records WHERE tenant_id = p_tenant AND source = p_source AND kind = p_kind AND external_ref = ref) THEN
      out_rows := out_rows || jsonb_build_object('row', n, 'action', 'skip', 'label', label, 'detail', 'Already imported from ' || p_source);
      skipped := skipped + 1;
      CONTINUE;
    END IF;

    BEGIN
      IF p_kind IN ('customers', 'vendors') THEN
        IF length(btrim(coalesce(r->>'name', ''))) NOT BETWEEN 1 AND 200 THEN RAISE EXCEPTION 'A name is needed'; END IF;
        IF nullif(btrim(r->>'email'), '') IS NOT NULL AND btrim(r->>'email') !~* '^[^@\s]+@[^@\s]+\.[^@\s]+$' THEN RAISE EXCEPTION 'The email address doesn''t look right'; END IF;
        key := lower(btrim(r->>'name'));
        IF key = ANY(seen) THEN action := 'skip'; detail := 'Appears earlier in the file';
        ELSIF p_kind = 'customers' AND EXISTS (SELECT 1 FROM accounting.customers WHERE tenant_id = p_tenant AND (lower(name) = key
            OR (nullif(btrim(r->>'email'), '') IS NOT NULL AND lower(email) = lower(btrim(r->>'email'))))) THEN
          action := 'skip'; detail := 'Already a customer';
        ELSIF p_kind = 'vendors' AND EXISTS (SELECT 1 FROM accounting.vendors WHERE tenant_id = p_tenant AND (lower(name) = key
            OR (nullif(btrim(r->>'email'), '') IS NOT NULL AND lower(email) = lower(btrim(r->>'email'))))) THEN
          action := 'skip'; detail := 'Already a vendor';
        ELSE
          seen := seen || key;
          IF p_kind = 'customers' THEN
            INSERT INTO accounting.customers (tenant_id, name, email, phone, address)
              VALUES (p_tenant, btrim(r->>'name'), nullif(btrim(r->>'email'), ''), nullif(btrim(r->>'phone'), ''), nullif(btrim(r->>'address'), ''))
              RETURNING id INTO rec;
          ELSE
            INSERT INTO accounting.vendors (tenant_id, name, email, phone, address)
              VALUES (p_tenant, btrim(r->>'name'), nullif(btrim(r->>'email'), ''), nullif(btrim(r->>'phone'), ''), nullif(btrim(r->>'address'), ''))
              RETURNING id INTO rec;
          END IF;
          detail := concat_ws(', ', nullif(btrim(r->>'email'), ''), nullif(btrim(r->>'phone'), ''));
        END IF;

      ELSIF p_kind = 'items' THEN
        IF length(btrim(coalesce(r->>'sku', ''))) NOT BETWEEN 1 AND 60 THEN RAISE EXCEPTION 'An SKU (item code) is needed'; END IF;
        IF length(btrim(coalesce(r->>'name', ''))) NOT BETWEEN 1 AND 200 THEN RAISE EXCEPTION 'A name is needed'; END IF;
        IF coalesce(nullif(r->>'price', ''), '0') !~ num_re OR coalesce(nullif(r->>'price', ''), '0')::numeric < 0 THEN RAISE EXCEPTION 'The price must be a number of zero or more'; END IF;
        IF coalesce(nullif(r->>'quantity', ''), '0') !~ '^\d{1,9}$' THEN RAISE EXCEPTION 'Stock must be a whole number'; END IF;
        IF coalesce(nullif(r->>'unit_cost', ''), '0') !~ num_re THEN RAISE EXCEPTION 'The unit cost must be a number'; END IF;
        IF coalesce(nullif(r->>'reorder_level', ''), '0') !~ '^\d{1,9}$' THEN RAISE EXCEPTION 'The reorder level must be a whole number'; END IF;
        key := lower(btrim(r->>'sku'));
        label := btrim(r->>'name') || ' (' || btrim(r->>'sku') || ')';
        IF key = ANY(seen) THEN action := 'skip'; detail := 'Appears earlier in the file';
        ELSIF EXISTS (SELECT 1 FROM inventory.items WHERE tenant_id = p_tenant AND lower(sku) = key) THEN action := 'skip'; detail := 'An item with this SKU exists';
        ELSE
          seen := seen || key;
          INSERT INTO inventory.items (tenant_id, sku, name, price, quantity, reorder_level)
            VALUES (p_tenant, btrim(r->>'sku'), btrim(r->>'name'), coalesce(nullif(r->>'price', '')::numeric, 0), 0, coalesce(nullif(r->>'reorder_level', '')::int, 0))
            RETURNING id INTO rec;
          IF coalesce(nullif(r->>'quantity', '')::int, 0) > 0 THEN
            PERFORM inventory.adjust_stock(p_tenant, rec, (r->>'quantity')::int, 'Opening stock (imported)', coalesce(nullif(r->>'unit_cost', '')::numeric, 0), true, NULL);
            amount := (r->>'quantity')::int * coalesce(nullif(r->>'unit_cost', '')::numeric, 0);
            detail := (r->>'quantity') || ' in stock';
          END IF;
        END IF;

      ELSIF p_kind IN ('invoices', 'bills') THEN
        IF coalesce(r->>'date', '') !~ date_re THEN RAISE EXCEPTION 'A date like 2026-01-31 is needed'; END IF;
        d := (r->>'date')::date;
        due := coalesce(nullif(r->>'due_date', '')::date, d + 30);
        IF coalesce(r->>'amount', '') !~ num_re OR (r->>'amount')::numeric <= 0 THEN RAISE EXCEPTION 'The amount still owed must be above zero'; END IF;
        amount := round((r->>'amount')::numeric, 2);
        acct := NULL;
        IF nullif(btrim(r->>'account_code'), '') IS NOT NULL THEN
          SELECT id INTO acct FROM accounting.accounts WHERE tenant_id = p_tenant AND code = btrim(r->>'account_code') AND is_active;
          IF acct IS NULL THEN RAISE EXCEPTION 'No active account with code %', r->>'account_code'; END IF;
        END IF;
        IF p_kind = 'invoices' THEN
          label := coalesce(nullif(btrim(r->>'number'), ''), 'New invoice') || ' to ' || coalesce(nullif(btrim(r->>'customer'), ''), '?');
          SELECT id INTO cust FROM accounting.customers WHERE tenant_id = p_tenant AND lower(name) = lower(btrim(coalesce(r->>'customer', ''))) LIMIT 1;
          IF cust IS NULL THEN
            IF NOT coalesce((opts->>'create_customers')::boolean, false) OR length(btrim(coalesce(r->>'customer', ''))) = 0 THEN
              RAISE EXCEPTION 'Customer "%" isn''t in Get-ly. Import customers first, or tick "add missing customers".', coalesce(r->>'customer', '');
            END IF;
            INSERT INTO accounting.customers (tenant_id, name, email) VALUES (p_tenant, btrim(r->>'customer'), nullif(btrim(r->>'email'), '')) RETURNING id INTO cust;
            detail := 'Adds the customer';
          END IF;
          IF nullif(btrim(r->>'number'), '') IS NOT NULL AND EXISTS (SELECT 1 FROM accounting.invoices WHERE tenant_id = p_tenant AND invoice_number = btrim(r->>'number')) THEN
            action := 'skip'; detail := 'An invoice with this number exists';
          ELSE
            cur := upper(coalesce(nullif(btrim(r->>'currency'), ''), home));
            IF cur = home THEN rate := 1;
            ELSE
              rate := coalesce(nullif(r->>'exchange_rate', '')::numeric, (SELECT x.rate FROM accounting.exchange_rates x
                WHERE x.tenant_id = p_tenant AND x.currency = cur AND x.rate_date <= d ORDER BY x.rate_date DESC LIMIT 1));
              IF coalesce(rate, 0) <= 0 THEN RAISE EXCEPTION 'Add an exchange rate for % under Accounting, Currencies first', cur; END IF;
            END IF;
            -- The original number is kept; without one the next INV- number is used
            INSERT INTO accounting.invoices (tenant_id, customer_id, invoice_number, invoice_date, due_date, amount, currency, exchange_rate, line_items, description)
              VALUES (p_tenant, cust, nullif(btrim(r->>'number'), ''), d, due, 0, cur, rate,
                jsonb_build_array(jsonb_build_object('description', coalesce(nullif(btrim(r->>'description'), ''), 'Balance brought forward'), 'quantity', 1, 'unit_price', amount, 'tax_rate_id', NULL)),
                coalesce(nullif(btrim(r->>'description'), ''), 'Imported from ' || p_source))
              RETURNING id INTO rec;
            UPDATE accounting.invoices SET status = 'sent' WHERE id = rec;
            SELECT coalesce(detail || '. ', '') || 'Due ' || to_char(due, 'DD Mon YYYY') || ', number ' || invoice_number INTO detail FROM accounting.invoices WHERE id = rec;
            IF coalesce((opts->>'already_counted')::boolean, false) THEN
              counted := counted + (SELECT base_amount - tax_amount * exchange_rate FROM accounting.invoices WHERE id = rec);
            END IF;
          END IF;
        ELSE
          label := coalesce(nullif(btrim(r->>'number'), ''), 'Bill') || ' from ' || coalesce(nullif(btrim(r->>'vendor'), ''), '?');
          SELECT id INTO vend FROM accounting.vendors WHERE tenant_id = p_tenant AND lower(name) = lower(btrim(coalesce(r->>'vendor', ''))) LIMIT 1;
          IF vend IS NULL THEN
            IF NOT coalesce((opts->>'create_vendors')::boolean, false) OR length(btrim(coalesce(r->>'vendor', ''))) = 0 THEN
              RAISE EXCEPTION 'Vendor "%" isn''t in Get-ly. Import vendors first, or tick "add missing vendors".', coalesce(r->>'vendor', '');
            END IF;
            INSERT INTO accounting.vendors (tenant_id, name, email) VALUES (p_tenant, btrim(r->>'vendor'), nullif(btrim(r->>'email'), '')) RETURNING id INTO vend;
            detail := 'Adds the vendor';
          END IF;
          acct := coalesce(acct, general);
          IF nullif(btrim(r->>'number'), '') IS NOT NULL AND EXISTS (SELECT 1 FROM accounting.bills WHERE tenant_id = p_tenant AND vendor_id = vend AND vendor_ref = btrim(r->>'number')) THEN
            action := 'skip'; detail := 'This vendor''s bill with this number exists';
          ELSE
            INSERT INTO accounting.bills (tenant_id, vendor_id, vendor_ref, bill_date, due_date, line_items, amount, notes)
              VALUES (p_tenant, vend, nullif(btrim(r->>'number'), ''), d, due,
                jsonb_build_array(jsonb_build_object('description', coalesce(nullif(btrim(r->>'description'), ''), 'Balance brought forward'), 'account_id', acct, 'amount', amount)),
                0, 'Imported from ' || p_source)
              RETURNING id INTO rec;
            UPDATE accounting.bills SET status = 'open' WHERE id = rec;
            detail := coalesce(detail || '. ', '') || 'Due ' || to_char(due, 'DD Mon YYYY') || ', posts to ' || (SELECT code || ' ' || name FROM accounting.accounts WHERE id = acct);
            IF coalesce((opts->>'already_counted')::boolean, false) THEN
              counted_by_account := jsonb_set(counted_by_account, ARRAY[acct::text], to_jsonb(coalesce((counted_by_account->>acct::text)::numeric, 0) + amount));
            END IF;
          END IF;
        END IF;

      ELSIF p_kind = 'bank_lines' THEN
        IF coalesce(r->>'date', '') !~ date_re THEN RAISE EXCEPTION 'A date like 2026-01-31 is needed'; END IF;
        IF coalesce(r->>'amount', '') !~ num_re OR (r->>'amount')::numeric = 0 THEN RAISE EXCEPTION 'The amount must be a number other than zero'; END IF;
        IF length(btrim(coalesce(r->>'description', ''))) = 0 THEN RAISE EXCEPTION 'A description is needed'; END IF;
        amount := round((r->>'amount')::numeric, 2);
        label := btrim(r->>'description');
        detail := r->>'date';
        bank := bank || jsonb_build_object('line_date', r->>'date', 'description', btrim(r->>'description'), 'amount', amount);
      END IF;

      IF p_dry_run AND action = 'create' THEN RAISE EXCEPTION USING MESSAGE = dry_marker; END IF;
    EXCEPTION WHEN OTHERS THEN
      IF SQLERRM <> dry_marker THEN
        action := 'error'; detail := SQLERRM; rec := NULL;
      END IF;
    END;

    IF action = 'create' THEN
      created := created + 1;
      IF NOT p_dry_run AND ref IS NOT NULL THEN
        INSERT INTO planning.import_records (tenant_id, source, kind, external_ref, record_id) VALUES (p_tenant, p_source, p_kind, ref, rec)
          ON CONFLICT DO NOTHING;
      END IF;
    ELSIF action = 'skip' THEN skipped := skipped + 1;
    ELSE failed := failed + 1;
    END IF;
    out_rows := out_rows || jsonb_build_object('row', n, 'action', action, 'label', label, 'detail', detail, 'amount', amount);
  END LOOP;

  IF p_kind = 'bank_lines' AND NOT p_dry_run AND jsonb_array_length(bank) > 0 THEN
    bank_result := accounting.import_bank_lines(p_tenant, (opts->>'account_id')::uuid, bank);
    created := (bank_result->>'imported')::int;
    skipped := skipped + (bank_result->>'skipped')::int;
  END IF;

  -- Invoices and bills the old books already counted: move them out of this year's profit
  IF NOT p_dry_run AND (counted > 0 OR counted_by_account <> '{}'::jsonb) THEN
    IF equity IS NULL THEN RAISE EXCEPTION 'Add a Retained Earnings account (3100) first'; END IF;
    IF counted > 0 THEN
      PERFORM accounting.create_journal_entry(p_tenant, coalesce(planning.param_date(opts, 'date', NULL), current_date),
        'Imported invoices already counted in the old books',
        jsonb_build_array(jsonb_build_object('account_id', sales, 'debit', round(counted, 2)), jsonb_build_object('account_id', equity, 'credit', round(counted, 2))));
    END IF;
    IF counted_by_account <> '{}'::jsonb THEN
      SELECT jsonb_agg(jsonb_build_object('account_id', k, 'credit', round(v::numeric, 2))) || jsonb_build_object('account_id', equity, 'debit', round(sum(v::numeric), 2))
        INTO lines FROM jsonb_each_text(counted_by_account) e(k, v);
      PERFORM accounting.create_journal_entry(p_tenant, coalesce(planning.param_date(opts, 'date', NULL), current_date),
        'Imported bills already counted in the old books', lines);
    END IF;
  END IF;

  IF p_dry_run THEN
    RETURN json_build_object('dry_run', true, 'ok', failed = 0, 'rows', out_rows, 'create', created, 'skip', skipped, 'error', failed,
      'counted', CASE WHEN coalesce((opts->>'already_counted')::boolean, false) THEN true ELSE false END);
  END IF;

  v_status := CASE WHEN failed = 0 THEN 'imported' WHEN created > 0 THEN 'partial' ELSE 'failed' END;
  INSERT INTO planning.imports (tenant_id, source, kind, file_name, status, rows_total, created, skipped, failed, summary, created_by, created_by_email)
    VALUES (p_tenant, p_source, p_kind, left(p_file_name, 200), v_status, n, created, skipped, failed,
      jsonb_build_object('errors', (SELECT jsonb_agg(x) FROM (SELECT x FROM jsonb_array_elements(out_rows) x WHERE x->>'action' = 'error' LIMIT 20) e)),
      auth.uid(), auth.jwt()->>'email')
    RETURNING id INTO imp;
  UPDATE planning.import_records SET import_id = imp WHERE tenant_id = p_tenant AND source = p_source AND kind = p_kind AND import_id IS NULL;
  RETURN json_build_object('dry_run', false, 'ok', failed = 0, 'import_id', imp, 'rows', out_rows, 'created', created, 'skipped', skipped, 'failed', failed);
END;
$$;

-- ============================================================================ Grants
REVOKE ALL ON ALL FUNCTIONS IN SCHEMA planning FROM public, anon, authenticated;
GRANT USAGE ON SCHEMA planning TO authenticated, anon;
GRANT EXECUTE ON FUNCTION
  planning.save_version(UUID, UUID, JSONB), planning.delete_version(UUID, UUID), planning.set_version_status(UUID, UUID, TEXT),
  planning.refresh(UUID, UUID), planning.save_driver(UUID, UUID, UUID, JSONB), planning.delete_driver(UUID, UUID, UUID),
  planning.set_line(UUID, UUID, UUID, UUID, DATE, NUMERIC), planning.headcount_from_hr(UUID, UUID),
  planning.save_headcount(UUID, UUID, UUID, JSONB), planning.delete_headcount(UUID, UUID, UUID),
  planning.seed_from_actuals(UUID, UUID), planning.copy_version(UUID, UUID, JSONB), planning.version_detail(UUID, UUID),
  planning.overview(UUID), planning.variance(UUID, UUID, DATE, DATE, TEXT), planning.save_variance_note(UUID, UUID, JSONB),
  planning.delete_variance_note(UUID, UUID), planning.compare(UUID, UUID[]), planning.cash_overlay(UUID, DATE),
  planning.forecast_inputs(UUID), planning.import_history(UUID, JSONB, TEXT),
  planning.ask(UUID, TEXT, JSONB), planning.ask_context(UUID), planning.ask_catalogue(),
  planning.run_agent(UUID, TEXT), planning.propose_cash(UUID, NUMERIC, NUMERIC, JSONB),
  planning.decide_agent(UUID, UUID, BOOLEAN, TEXT, TEXT[]), planning.save_agent_settings(UUID, TEXT, BOOLEAN, BOOLEAN, NUMERIC),
  planning.agents_overview(UUID),
  planning.connectors(UUID), planning.save_connector_app(UUID, TEXT, TEXT, TEXT, TEXT), planning.oauth_begin(UUID, TEXT),
  planning.oauth_app(UUID, TEXT, TEXT), planning.oauth_complete(UUID, TEXT, TEXT, JSONB, TEXT, TEXT, TIMESTAMPTZ),
  planning.connector_credentials(UUID, TEXT), planning.save_tokens(UUID, TEXT, JSONB, TIMESTAMPTZ),
  planning.connector_result(UUID, TEXT, BOOLEAN, TEXT, JSONB), planning.disconnect(UUID, TEXT),
  planning.inbox_items(UUID, TEXT), planning.inbox_done(UUID, UUID[]),
  planning.import_rows(UUID, TEXT, TEXT, JSONB, JSONB, BOOLEAN, TEXT)
TO authenticated;
-- Signed webhooks come in without a signed-in person
GRANT EXECUTE ON FUNCTION planning.shopify_webhook(UUID, TEXT, TEXT, TEXT) TO anon, authenticated;

SELECT cron.schedule('planning-agents-daily', '15 6 * * *', 'SELECT planning.run_agents_scheduled()');
NOTIFY pgrst, 'reload schema';

-- ============================================================================ Demo reset keeps months whole
-- demo.reset moves every date forward by the days since the snapshot, which would land plan
-- months mid-month and, over weeks, on the wrong month. Months here are kept as the first of the
-- month by these functions instead of a CHECK, and after each reset this trigger takes the day
-- shift back off and moves plan months by whole months instead. demo.reset is unchanged.
ALTER TABLE planning.versions DROP CONSTRAINT versions_start_month_check;
ALTER TABLE planning.lines DROP CONSTRAINT lines_month_check;
ALTER TABLE planning.headcount DROP CONSTRAINT headcount_start_month_check;
ALTER TABLE planning.headcount DROP CONSTRAINT headcount_end_month_check;
ALTER TABLE planning.history DROP CONSTRAINT history_month_check;

CREATE FUNCTION planning.realign_demo_months()
RETURNS TRIGGER LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  shift INT := current_date - NEW.snapshot_date;
  n_months INT := round((current_date - NEW.snapshot_date) / 30.4375);
  ts UUID[] := demo.demo_tenants();
BEGIN
  IF NEW.last_reset_at IS NOT DISTINCT FROM OLD.last_reset_at OR NEW.snapshot_date IS NULL THEN RETURN NEW; END IF;
  UPDATE planning.versions SET start_month = (date_trunc('month', start_month - shift) + make_interval(months => n_months))::date
    WHERE tenant_id = ANY(ts);
  UPDATE planning.lines SET month = (date_trunc('month', month - shift) + make_interval(months => n_months))::date
    WHERE tenant_id = ANY(ts);
  UPDATE planning.headcount SET start_month = (date_trunc('month', start_month - shift) + make_interval(months => n_months))::date,
    end_month = (date_trunc('month', end_month - shift) + make_interval(months => n_months))::date
    WHERE tenant_id = ANY(ts);
  UPDATE planning.history SET month = (date_trunc('month', month - shift) + make_interval(months => n_months))::date
    WHERE tenant_id = ANY(ts);
  RETURN NEW;
-- A problem here must never stop the demo reset itself
EXCEPTION WHEN OTHERS THEN
  RAISE WARNING 'Planning months were not realigned after the demo reset: %', SQLERRM;
  RETURN NEW;
END;
$$;
REVOKE ALL ON FUNCTION planning.realign_demo_months() FROM public, anon, authenticated;
CREATE TRIGGER planning_realign_months AFTER UPDATE OF last_reset_at ON demo.config
  FOR EACH ROW EXECUTE FUNCTION planning.realign_demo_months();
NOTIFY pgrst, 'reload schema';

-- ============================================================================ Choosing a supplier on a purchasing proposal
-- Items with no supplier can't be ordered. Before approving, a person can pick one for an item;
-- the change is written to the audit trail.
CREATE FUNCTION planning.set_proposal_vendor(p_tenant UUID, p_proposal UUID, p_key TEXT, p_vendor UUID)
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE p planning.agent_proposals; vname TEXT; pos INT;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  SELECT * INTO p FROM planning.agent_proposals WHERE id = p_proposal AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND OR p.agent <> 'purchasing' THEN RAISE EXCEPTION 'Proposal not found'; END IF;
  IF p.status <> 'pending' THEN RAISE EXCEPTION 'This proposal was already %', p.status; END IF;
  SELECT name INTO vname FROM accounting.vendors WHERE id = p_vendor AND tenant_id = p_tenant;
  IF vname IS NULL THEN RAISE EXCEPTION 'Supplier not found'; END IF;
  SELECT n - 1 INTO pos FROM jsonb_array_elements(p.items) WITH ORDINALITY x(i, n) WHERE i->>'key' = p_key;
  IF pos IS NULL THEN RAISE EXCEPTION 'Item not found on this proposal'; END IF;
  UPDATE planning.agent_proposals SET
    items = jsonb_set(items, ARRAY[pos::text], (items->pos) - 'warning' || jsonb_build_object('vendor_id', p_vendor, 'vendor', vname)),
    total = (SELECT coalesce(sum((i->>'amount')::numeric), 0) FROM jsonb_array_elements(jsonb_set(items, ARRAY[pos::text],
      (items->pos) || jsonb_build_object('vendor_id', p_vendor))) i WHERE i->>'vendor_id' IS NOT NULL)
  WHERE id = p_proposal;
  PERFORM planning.audit(p_tenant, p_proposal, 'purchasing', 'supplier chosen', jsonb_build_object('item', p.items->pos->>'name', 'supplier', vname));
END;
$$;
REVOKE ALL ON FUNCTION planning.set_proposal_vendor(UUID, UUID, TEXT, UUID) FROM public, anon;
GRANT EXECUTE ON FUNCTION planning.set_proposal_vendor(UUID, UUID, TEXT, UUID) TO authenticated;
NOTIFY pgrst, 'reload schema';
