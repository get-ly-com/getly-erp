-- 173: Construction for general contractors, on top of Projects and Accounting invoices.
--   * Bill of quantities per project (sections, lines, CSV/paste import, totals, actual cost).
--   * Progress claims with retention. Each claim makes a draft accounting invoice for the amount
--     due now (work this period less retention). When that invoice is posted, a linked journal
--     moves the retention into Retentions receivable:  Dr Retentions receivable / Cr Revenue.
--     So revenue = full value of work done, receivables = due now + held.
--     A retention release invoice later reclassifies:  Dr Revenue / Cr Retentions receivable,
--     alongside the invoice's own Dr AR / Cr Revenue, so revenue is not counted twice.
--     Both journals use accounting.sync_entry (source type 'invoice', source id = the claim id,
--     which never collides with an invoice id), so voiding the invoice reverses them.
--   * Site diary per project per day, with photos in the private "site-diary" bucket.

-- ---------- Tables ----------

CREATE TABLE IF NOT EXISTS projects.contract_terms (
  project_id UUID PRIMARY KEY REFERENCES projects.projects(id) ON DELETE CASCADE,
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  retention_pct NUMERIC(6,3) NOT NULL DEFAULT 5 CHECK (retention_pct >= 0 AND retention_pct <= 50),
  contract_value NUMERIC(16,2) CHECK (contract_value IS NULL OR contract_value >= 0),
  updated_at TIMESTAMP NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS projects.boq_lines (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  project_id UUID NOT NULL REFERENCES projects.projects(id) ON DELETE CASCADE,
  section TEXT NOT NULL DEFAULT 'General' CHECK (length(section) BETWEEN 1 AND 120),
  description TEXT NOT NULL CHECK (length(description) BETWEEN 1 AND 500),
  unit TEXT NOT NULL DEFAULT 'item' CHECK (length(unit) BETWEEN 1 AND 20),
  quantity NUMERIC(16,3) NOT NULL DEFAULT 1 CHECK (quantity >= 0),
  rate NUMERIC(16,2) NOT NULL DEFAULT 0 CHECK (rate >= 0),
  amount NUMERIC(18,2) GENERATED ALWAYS AS (round(quantity * rate, 2)) STORED,
  actual_cost NUMERIC(16,2) NOT NULL DEFAULT 0 CHECK (actual_cost >= 0),
  sort INT NOT NULL DEFAULT 0,
  created_at TIMESTAMP NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS boq_lines_project ON projects.boq_lines (tenant_id, project_id, sort);

CREATE TABLE IF NOT EXISTS projects.progress_claims (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  project_id UUID NOT NULL REFERENCES projects.projects(id) ON DELETE CASCADE,
  kind TEXT NOT NULL CHECK (kind IN ('progress', 'release')),
  number INT NOT NULL,
  period_end DATE NOT NULL,
  gross_to_date NUMERIC(18,2) NOT NULL DEFAULT 0,
  period_gross NUMERIC(18,2) NOT NULL DEFAULT 0,
  retention_pct NUMERIC(6,3) NOT NULL DEFAULT 0,
  retention_amount NUMERIC(18,2) NOT NULL DEFAULT 0,
  net_amount NUMERIC(18,2) NOT NULL DEFAULT 0,
  invoice_id UUID UNIQUE REFERENCES accounting.invoices(id) ON DELETE SET NULL,
  created_by UUID,
  created_at TIMESTAMP NOT NULL DEFAULT now(),
  UNIQUE (project_id, kind, number)
);
CREATE INDEX IF NOT EXISTS progress_claims_project ON projects.progress_claims (tenant_id, project_id);

CREATE TABLE IF NOT EXISTS projects.claim_lines (
  claim_id UUID NOT NULL REFERENCES projects.progress_claims(id) ON DELETE CASCADE,
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  boq_line_id UUID REFERENCES projects.boq_lines(id) ON DELETE SET NULL,
  description TEXT NOT NULL,
  line_value NUMERIC(18,2) NOT NULL,
  pct_to_date NUMERIC(6,2) NOT NULL CHECK (pct_to_date BETWEEN 0 AND 100),
  value_to_date NUMERIC(18,2) NOT NULL
);
CREATE INDEX IF NOT EXISTS claim_lines_claim ON projects.claim_lines (claim_id);
-- Lines are written just before their claim row, in the same transaction
ALTER TABLE projects.claim_lines ALTER CONSTRAINT claim_lines_claim_id_fkey DEFERRABLE INITIALLY DEFERRED;

CREATE TABLE IF NOT EXISTS projects.site_diary (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  project_id UUID NOT NULL REFERENCES projects.projects(id) ON DELETE CASCADE,
  entry_date DATE NOT NULL,
  weather TEXT NOT NULL DEFAULT '' CHECK (length(weather) <= 120),
  workforce INT NOT NULL DEFAULT 0 CHECK (workforce BETWEEN 0 AND 100000),
  work_done TEXT NOT NULL DEFAULT '' CHECK (length(work_done) <= 5000),
  delays TEXT NOT NULL DEFAULT '' CHECK (length(delays) <= 5000),
  photos TEXT[] NOT NULL DEFAULT '{}',
  created_by UUID,
  created_at TIMESTAMP NOT NULL DEFAULT now(),
  updated_at TIMESTAMP NOT NULL DEFAULT now(),
  UNIQUE (project_id, entry_date)
);

ALTER TABLE projects.contract_terms ENABLE ROW LEVEL SECURITY;
ALTER TABLE projects.boq_lines ENABLE ROW LEVEL SECURITY;
ALTER TABLE projects.progress_claims ENABLE ROW LEVEL SECURITY;
ALTER TABLE projects.claim_lines ENABLE ROW LEVEL SECURITY;
ALTER TABLE projects.site_diary ENABLE ROW LEVEL SECURITY;
DO $$
DECLARE t TEXT;
BEGIN
  FOREACH t IN ARRAY ARRAY['contract_terms', 'boq_lines', 'progress_claims', 'claim_lines', 'site_diary'] LOOP
    EXECUTE format('DROP POLICY IF EXISTS tenant_rows ON projects.%I', t);
    EXECUTE format('CREATE POLICY tenant_rows ON projects.%I FOR SELECT TO authenticated USING (projects.is_member(tenant_id))', t);
    EXECUTE format('REVOKE ALL ON projects.%I FROM PUBLIC, anon', t);
    EXECUTE format('GRANT SELECT ON projects.%I TO authenticated', t);
  END LOOP;
END $$;

-- ---------- Retentions receivable account ----------

-- Finds the company's Retentions receivable asset account, creating 1260 (or 1265) when missing
CREATE OR REPLACE FUNCTION projects.retention_account(p_tenant UUID)
RETURNS UUID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE found UUID;
BEGIN
  SELECT id INTO found FROM accounting.accounts
   WHERE tenant_id = p_tenant AND type = 'asset' AND is_active AND name ~* '^retentions? receivable'
   ORDER BY (code = '1260') DESC, code LIMIT 1;
  IF found IS NOT NULL THEN RETURN found; END IF;
  INSERT INTO accounting.accounts (tenant_id, code, name, type, is_system, is_cash)
    SELECT p_tenant, c, 'Retentions receivable', 'asset', true, false
      FROM unnest(ARRAY['1260', '1265', '1266', '1267']) c
     WHERE NOT EXISTS (SELECT 1 FROM accounting.accounts a WHERE a.tenant_id = p_tenant AND a.code = c)
     LIMIT 1
    RETURNING id INTO found;
  IF found IS NULL THEN RAISE EXCEPTION 'Add a Retentions receivable asset account under Accounting first'; END IF;
  RETURN found;
END $$;

-- ---------- Journal that follows a claim invoice ----------

CREATE OR REPLACE FUNCTION projects.sync_claim_retention()
RETURNS TRIGGER LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  c projects.progress_claims;
  amt NUMERIC;
  lines JSONB;
  retention UUID;
  revenue UUID;
BEGIN
  SELECT * INTO c FROM projects.progress_claims WHERE invoice_id = NEW.id;
  IF NOT FOUND THEN RETURN NEW; END IF;
  amt := round(c.retention_amount * NEW.exchange_rate, 2);
  IF NEW.status IN ('sent', 'partial', 'paid') AND amt > 0 THEN
    retention := projects.retention_account(NEW.tenant_id);
    revenue := accounting.account_by_code(NEW.tenant_id, '4000');
    IF c.kind = 'progress' THEN
      lines := jsonb_build_array(
        jsonb_build_object('account_id', retention, 'debit', amt),
        jsonb_build_object('account_id', revenue, 'credit', amt, 'cost_center_id', NEW.cost_center_id));
    ELSE
      lines := jsonb_build_array(
        jsonb_build_object('account_id', revenue, 'debit', amt, 'cost_center_id', NEW.cost_center_id),
        jsonb_build_object('account_id', retention, 'credit', amt));
    END IF;
  END IF;
  PERFORM accounting.sync_entry(NEW.tenant_id, 'invoice', c.id, NEW.invoice_date,
    CASE c.kind WHEN 'progress' THEN 'Retention held on ' ELSE 'Retention released on ' END || 'invoice ' || NEW.invoice_number,
    lines);
  RETURN NEW;
END $$;

DROP TRIGGER IF EXISTS zz_claim_retention ON accounting.invoices;
CREATE TRIGGER zz_claim_retention AFTER INSERT OR UPDATE ON accounting.invoices
  FOR EACH ROW EXECUTE FUNCTION projects.sync_claim_retention();

-- ---------- Reading ----------

CREATE OR REPLACE FUNCTION projects.construction_projects(p_tenant UUID)
RETURNS JSONB LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM projects.require_member(p_tenant);
  RETURN coalesce((SELECT jsonb_agg(jsonb_build_object('id', p.id, 'number', p.number, 'name', p.name, 'status', p.status)
    ORDER BY p.status = 'done', p.created_at DESC) FROM projects.projects p WHERE p.tenant_id = p_tenant), '[]'::jsonb);
END $$;

CREATE OR REPLACE FUNCTION projects.construction_overview(p_tenant UUID, p_project UUID)
RETURNS JSONB LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  p projects.projects;
  manager BOOLEAN := projects.is_manager(p_tenant);
  boq_total NUMERIC;
  contract NUMERIC;
  ret_pct NUMERIC;
  billed NUMERIC;
  held NUMERIC;
  released NUMERIC;
  labour NUMERIC;
BEGIN
  PERFORM projects.require_member(p_tenant);
  p := projects.get_project(p_tenant, p_project);
  SELECT coalesce(sum(amount), 0) INTO boq_total FROM projects.boq_lines WHERE project_id = p.id;
  SELECT coalesce(t.contract_value, nullif(boq_total, 0), p.fixed_price, p.budget_amount, 0), coalesce(t.retention_pct, 5)
    INTO contract, ret_pct
    FROM (SELECT 1) x LEFT JOIN projects.contract_terms t ON t.project_id = p.id;
  -- Only claims whose invoice is posted count; drafts are shown but not totalled
  SELECT coalesce(sum(c.period_gross) FILTER (WHERE c.kind = 'progress'), 0),
         coalesce(sum(c.retention_amount) FILTER (WHERE c.kind = 'progress'), 0),
         coalesce(sum(c.retention_amount) FILTER (WHERE c.kind = 'release'), 0)
    INTO billed, held, released
    FROM projects.progress_claims c JOIN accounting.invoices i ON i.id = c.invoice_id
   WHERE c.project_id = p.id AND i.status IN ('sent', 'partial', 'paid');
  SELECT round(coalesce(sum(e.hours * coalesce(projects.hourly_cost(p_tenant, e.user_id), 0)), 0), 2) INTO labour
    FROM projects.time_entries e WHERE e.project_id = p.id;

  RETURN jsonb_build_object(
    'project', jsonb_build_object('id', p.id, 'number', p.number, 'name', p.name, 'status', p.status, 'has_customer', p.customer_id IS NOT NULL OR p.company_id IS NOT NULL),
    'can_bill', projects.can_bill(p_tenant),
    'can_see_cost', manager,
    'can_edit', projects.role_of(p_tenant) <> 'viewer',
    'retention_pct', ret_pct,
    'contract_value', contract,
    'contract_value_set', EXISTS (SELECT 1 FROM projects.contract_terms t WHERE t.project_id = p.id AND t.contract_value IS NOT NULL),
    'boq_total', boq_total,
    'billed_to_date', billed,
    'retention_held', held - released,
    'retention_released', released,
    'left_to_bill', contract - billed,
    'actual_cost', CASE WHEN manager THEN (SELECT coalesce(sum(actual_cost), 0) FROM projects.boq_lines WHERE project_id = p.id) END,
    'labour_cost', CASE WHEN manager THEN labour END,
    'boq', coalesce((SELECT jsonb_agg(jsonb_build_object('id', b.id, 'section', b.section, 'description', b.description, 'unit', b.unit,
        'quantity', b.quantity, 'rate', b.rate, 'amount', b.amount,
        'actual_cost', CASE WHEN manager THEN b.actual_cost END,
        'claimed_pct', coalesce((SELECT cl.pct_to_date FROM projects.claim_lines cl JOIN projects.progress_claims c ON c.id = cl.claim_id
            JOIN accounting.invoices i ON i.id = c.invoice_id
            WHERE cl.boq_line_id = b.id AND i.status <> 'void' ORDER BY c.number DESC LIMIT 1), 0))
        ORDER BY b.sort, b.created_at) FROM projects.boq_lines b WHERE b.project_id = p.id), '[]'::jsonb),
    'claims', coalesce((SELECT jsonb_agg(jsonb_build_object('id', c.id, 'kind', c.kind, 'number', c.number, 'period_end', c.period_end,
        'gross_to_date', c.gross_to_date, 'period_gross', c.period_gross, 'retention_pct', c.retention_pct,
        'retention_amount', c.retention_amount, 'net_amount', c.net_amount,
        'invoice_id', c.invoice_id, 'invoice_number', i.invoice_number, 'invoice_status', coalesce(i.status, 'void'), 'invoice_total', i.amount)
        ORDER BY c.created_at DESC) FROM projects.progress_claims c LEFT JOIN accounting.invoices i ON i.id = c.invoice_id
        WHERE c.project_id = p.id), '[]'::jsonb),
    'diary', coalesce((SELECT jsonb_agg(to_jsonb(d) - 'tenant_id' ORDER BY d.entry_date DESC)
        FROM (SELECT * FROM projects.site_diary WHERE project_id = p.id ORDER BY entry_date DESC LIMIT 120) d), '[]'::jsonb)
  );
END $$;

-- ---------- Bill of quantities ----------

CREATE OR REPLACE FUNCTION projects.set_contract_terms(p_tenant UUID, p_project UUID, p_retention_pct NUMERIC, p_contract_value NUMERIC)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE p projects.projects;
BEGIN
  PERFORM projects.require_editor(p_tenant);
  IF NOT projects.can_bill(p_tenant) THEN RAISE EXCEPTION 'Only owners, admins and accountants can change contract terms'; END IF;
  p := projects.get_project(p_tenant, p_project);
  IF p_retention_pct IS NULL OR p_retention_pct < 0 OR p_retention_pct > 50 THEN RAISE EXCEPTION 'Retention must be between 0 and 50 percent'; END IF;
  IF p_contract_value IS NOT NULL AND p_contract_value < 0 THEN RAISE EXCEPTION 'The contract value cannot be negative'; END IF;
  INSERT INTO projects.contract_terms (project_id, tenant_id, retention_pct, contract_value)
    VALUES (p.id, p_tenant, p_retention_pct, p_contract_value)
    ON CONFLICT (project_id) DO UPDATE SET retention_pct = excluded.retention_pct, contract_value = excluded.contract_value, updated_at = now();
  RETURN jsonb_build_object('success', true);
END $$;

CREATE OR REPLACE FUNCTION projects.save_boq_line(p_tenant UUID, p_project UUID, p_id UUID, p_section TEXT, p_description TEXT,
  p_unit TEXT, p_quantity NUMERIC, p_rate NUMERIC, p_actual_cost NUMERIC)
RETURNS UUID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE p projects.projects; out_id UUID; old projects.boq_lines;
BEGIN
  PERFORM projects.require_editor(p_tenant);
  p := projects.get_project(p_tenant, p_project);
  IF coalesce(btrim(p_description), '') = '' THEN RAISE EXCEPTION 'Describe the line'; END IF;
  IF coalesce(p_quantity, 0) < 0 OR coalesce(p_rate, 0) < 0 OR coalesce(p_actual_cost, 0) < 0 THEN RAISE EXCEPTION 'Quantities, rates and costs cannot be negative'; END IF;
  IF p_id IS NULL THEN
    INSERT INTO projects.boq_lines (tenant_id, project_id, section, description, unit, quantity, rate, actual_cost, sort)
      VALUES (p_tenant, p.id, coalesce(nullif(btrim(p_section), ''), 'General'), left(btrim(p_description), 500),
        coalesce(nullif(left(btrim(p_unit), 20), ''), 'item'), coalesce(p_quantity, 0), coalesce(p_rate, 0),
        CASE WHEN projects.is_manager(p_tenant) THEN coalesce(p_actual_cost, 0) ELSE 0 END,
        coalesce((SELECT max(sort) + 1 FROM projects.boq_lines WHERE project_id = p.id), 0))
      RETURNING id INTO out_id;
  ELSE
    SELECT * INTO old FROM projects.boq_lines WHERE id = p_id AND project_id = p.id FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'Line not found'; END IF;
    UPDATE projects.boq_lines SET section = coalesce(nullif(btrim(p_section), ''), 'General'), description = left(btrim(p_description), 500),
      unit = coalesce(nullif(left(btrim(p_unit), 20), ''), 'item'), quantity = coalesce(p_quantity, 0), rate = coalesce(p_rate, 0),
      actual_cost = CASE WHEN projects.is_manager(p_tenant) THEN coalesce(p_actual_cost, old.actual_cost) ELSE old.actual_cost END
      WHERE id = p_id RETURNING id INTO out_id;
  END IF;
  RETURN out_id;
END $$;

CREATE OR REPLACE FUNCTION projects.delete_boq_line(p_tenant UUID, p_id UUID)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM projects.require_editor(p_tenant);
  IF EXISTS (SELECT 1 FROM projects.claim_lines cl JOIN projects.progress_claims c ON c.id = cl.claim_id
     JOIN accounting.invoices i ON i.id = c.invoice_id WHERE cl.boq_line_id = p_id AND i.status <> 'void') THEN
    RAISE EXCEPTION 'This line has been claimed, so it can’t be deleted. Set its quantity instead.';
  END IF;
  DELETE FROM projects.boq_lines WHERE id = p_id AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Line not found'; END IF;
  RETURN jsonb_build_object('success', true);
END $$;

-- p_lines: [{section, description, unit, quantity, rate}], parsed from CSV or a paste in the browser
CREATE OR REPLACE FUNCTION projects.import_boq(p_tenant UUID, p_project UUID, p_lines JSONB)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE p projects.projects; base INT; added INT;
BEGIN
  PERFORM projects.require_editor(p_tenant);
  p := projects.get_project(p_tenant, p_project);
  IF jsonb_typeof(p_lines) <> 'array' OR jsonb_array_length(p_lines) = 0 THEN RAISE EXCEPTION 'There are no lines to import'; END IF;
  IF jsonb_array_length(p_lines) > 2000 THEN RAISE EXCEPTION 'Import up to 2,000 lines at a time'; END IF;
  IF EXISTS (SELECT 1 FROM jsonb_array_elements(p_lines) l WHERE coalesce(btrim(l->>'description'), '') = ''
     OR coalesce(l->>'quantity', '0') !~ '^\s*[0-9]*\.?[0-9]+\s*$' OR coalesce(l->>'rate', '0') !~ '^\s*[0-9]*\.?[0-9]+\s*$') THEN
    RAISE EXCEPTION 'Every line needs a description and numbers for quantity and rate';
  END IF;
  SELECT coalesce(max(sort) + 1, 0) INTO base FROM projects.boq_lines WHERE project_id = p.id;
  INSERT INTO projects.boq_lines (tenant_id, project_id, section, description, unit, quantity, rate, sort)
    SELECT p_tenant, p.id, left(coalesce(nullif(btrim(l->>'section'), ''), 'General'), 120), left(btrim(l->>'description'), 500),
      coalesce(nullif(left(btrim(l->>'unit'), 20), ''), 'item'), coalesce(nullif(btrim(l->>'quantity'), ''), '0')::numeric,
      coalesce(nullif(btrim(l->>'rate'), ''), '0')::numeric, base + n::int
    FROM jsonb_array_elements(p_lines) WITH ORDINALITY AS x(l, n);
  GET DIAGNOSTICS added = ROW_COUNT;
  RETURN jsonb_build_object('added', added);
END $$;

-- ---------- Progress claims ----------

-- p_lines: [{boq_line_id, pct}] cumulative percent complete to date. With no BOQ, p_overall_pct
-- is the percent of the contract value complete to date.
CREATE OR REPLACE FUNCTION projects.create_progress_claim(p_tenant UUID, p_project UUID, p_period_end DATE,
  p_lines JSONB, p_overall_pct NUMERIC, p_due_days INT, p_tax_rate UUID)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  p projects.projects;
  ov JSONB;
  v_claim UUID := gen_random_uuid();
  to_date NUMERIC;
  previous NUMERIC;
  period NUMERIC;
  ret_pct NUMERIC;
  ret NUMERIC;
  next_no INT;
  inv accounting.invoices;
  lines JSONB;
BEGIN
  PERFORM projects.require_editor(p_tenant);
  IF NOT projects.can_bill(p_tenant) THEN RAISE EXCEPTION 'Only owners, admins and accountants can raise progress claims'; END IF;
  IF p_due_days IS NOT NULL AND (p_due_days < 0 OR p_due_days > 365) THEN RAISE EXCEPTION 'Choose 0 to 365 days to pay'; END IF;
  p := projects.get_project(p_tenant, p_project, true);
  PERFORM projects.customer_of(p);
  IF EXISTS (SELECT 1 FROM projects.progress_claims c JOIN accounting.invoices i ON i.id = c.invoice_id
     WHERE c.project_id = p.id AND i.status = 'draft') THEN
    RAISE EXCEPTION 'Send or void the draft claim invoice on this project first';
  END IF;
  ov := projects.construction_overview(p_tenant, p.id);
  ret_pct := (ov->>'retention_pct')::numeric;

  IF jsonb_typeof(p_lines) = 'array' AND jsonb_array_length(p_lines) > 0 THEN
    IF EXISTS (SELECT 1 FROM jsonb_array_elements(p_lines) l WHERE (l->>'pct')::numeric NOT BETWEEN 0 AND 100) THEN
      RAISE EXCEPTION 'Percent complete must be between 0 and 100';
    END IF;
    IF EXISTS (SELECT 1 FROM jsonb_array_elements(p_lines) l LEFT JOIN projects.boq_lines b ON b.id = (l->>'boq_line_id')::uuid AND b.project_id = p.id WHERE b.id IS NULL) THEN
      RAISE EXCEPTION 'A line in this claim is not on the bill of quantities';
    END IF;
    -- Lines not mentioned keep their last claimed percent
    INSERT INTO projects.claim_lines (claim_id, tenant_id, boq_line_id, description, line_value, pct_to_date, value_to_date)
      SELECT v_claim, p_tenant, b.id, b.description, b.amount, x.pct, round(b.amount * x.pct / 100, 2)
      FROM projects.boq_lines b
      CROSS JOIN LATERAL (SELECT coalesce(
          (SELECT (l->>'pct')::numeric FROM jsonb_array_elements(p_lines) l WHERE (l->>'boq_line_id')::uuid = b.id LIMIT 1),
          (SELECT (e->>'claimed_pct')::numeric FROM jsonb_array_elements(ov->'boq') e WHERE (e->>'id')::uuid = b.id), 0) AS pct) x
      WHERE b.project_id = p.id;
  ELSE
    IF EXISTS (SELECT 1 FROM projects.boq_lines WHERE project_id = p.id) THEN RAISE EXCEPTION 'Enter percent complete for the bill of quantities lines'; END IF;
    IF p_overall_pct IS NULL OR p_overall_pct < 0 OR p_overall_pct > 100 THEN RAISE EXCEPTION 'Percent complete must be between 0 and 100'; END IF;
    IF (ov->>'contract_value')::numeric <= 0 THEN RAISE EXCEPTION 'Set a contract value or add a bill of quantities first'; END IF;
    INSERT INTO projects.claim_lines (claim_id, tenant_id, boq_line_id, description, line_value, pct_to_date, value_to_date)
      VALUES (v_claim, p_tenant, NULL, 'Contract works', (ov->>'contract_value')::numeric, p_overall_pct,
        round((ov->>'contract_value')::numeric * p_overall_pct / 100, 2));
  END IF;

  -- What was already billed on invoices that are not void
  SELECT coalesce(sum(c.period_gross), 0) INTO previous FROM projects.progress_claims c
    JOIN accounting.invoices i ON i.id = c.invoice_id WHERE c.project_id = p.id AND c.kind = 'progress' AND i.status <> 'void';
  SELECT coalesce(sum(value_to_date), 0) INTO to_date FROM projects.claim_lines WHERE claim_id = v_claim;
  period := to_date - previous;
  IF period <= 0 THEN
    RAISE EXCEPTION 'Nothing new to bill: work to date (%) is not more than already billed (%)', to_date, previous;
  END IF;
  ret := round(period * ret_pct / 100, 2);
  SELECT coalesce(max(number), 0) + 1 INTO next_no FROM projects.progress_claims WHERE project_id = p.id AND kind = 'progress';

  lines := jsonb_build_array(jsonb_build_object('description', left(p.name || ': progress claim ' || next_no || ', work to ' || to_char(p_period_end, 'DD Mon YYYY'), 500),
      'quantity', 1, 'unit_price', period, 'tax_rate_id', p_tax_rate));
  IF ret > 0 THEN
    lines := lines || jsonb_build_object('description', 'Less retention held at ' || trim_scale(ret_pct) || '%', 'quantity', 1, 'unit_price', -ret);
  END IF;

  INSERT INTO accounting.invoices (tenant_id, invoice_number, customer_id, invoice_date, due_date, amount, currency, line_items, description)
    VALUES (p_tenant, NULL, projects.customer_of(p), current_date, current_date + coalesce(p_due_days, 30), 0, accounting.base_currency(p_tenant),
      lines, left('Progress claim ' || next_no || ' on ' || p.number || ' ' || p.name, 500))
    RETURNING * INTO inv;

  INSERT INTO projects.progress_claims (id, tenant_id, project_id, kind, number, period_end, gross_to_date, period_gross,
      retention_pct, retention_amount, net_amount, invoice_id, created_by)
    VALUES (v_claim, p_tenant, p.id, 'progress', next_no, p_period_end, to_date, period, ret_pct, ret, period - ret, inv.id, auth.uid());
  RETURN jsonb_build_object('claim_id', v_claim, 'invoice_id', inv.id, 'invoice_number', inv.invoice_number,
    'period_gross', period, 'retention', ret, 'net', period - ret, 'invoice_total', inv.amount);
END $$;

CREATE OR REPLACE FUNCTION projects.release_retention(p_tenant UUID, p_project UUID, p_amount NUMERIC, p_due_days INT)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  p projects.projects;
  held NUMERIC;
  amt NUMERIC;
  next_no INT;
  inv accounting.invoices;
  v_claim UUID := gen_random_uuid();
BEGIN
  PERFORM projects.require_editor(p_tenant);
  IF NOT projects.can_bill(p_tenant) THEN RAISE EXCEPTION 'Only owners, admins and accountants can release retention'; END IF;
  IF p_due_days IS NOT NULL AND (p_due_days < 0 OR p_due_days > 365) THEN RAISE EXCEPTION 'Choose 0 to 365 days to pay'; END IF;
  p := projects.get_project(p_tenant, p_project, true);
  IF EXISTS (SELECT 1 FROM projects.progress_claims c JOIN accounting.invoices i ON i.id = c.invoice_id
     WHERE c.project_id = p.id AND i.status = 'draft') THEN
    RAISE EXCEPTION 'Send or void the draft claim invoice on this project first';
  END IF;
  -- Held = retention on posted progress invoices less retention on release invoices that are not void
  SELECT coalesce(sum(c.retention_amount) FILTER (WHERE c.kind = 'progress' AND i.status IN ('sent', 'partial', 'paid')), 0)
       - coalesce(sum(c.retention_amount) FILTER (WHERE c.kind = 'release' AND i.status <> 'void'), 0)
    INTO held FROM projects.progress_claims c JOIN accounting.invoices i ON i.id = c.invoice_id WHERE c.project_id = p.id;
  IF held <= 0 THEN RAISE EXCEPTION 'No retention is held on this project'; END IF;
  amt := round(coalesce(p_amount, held), 2);
  IF amt <= 0 OR amt > held THEN RAISE EXCEPTION 'Release between 0.01 and %', held; END IF;
  SELECT coalesce(max(number), 0) + 1 INTO next_no FROM projects.progress_claims WHERE project_id = p.id AND kind = 'release';

  INSERT INTO accounting.invoices (tenant_id, invoice_number, customer_id, invoice_date, due_date, amount, currency, line_items, description)
    VALUES (p_tenant, NULL, projects.customer_of(p), current_date, current_date + coalesce(p_due_days, 30), 0, accounting.base_currency(p_tenant),
      jsonb_build_array(jsonb_build_object('description', left(p.name || ': release of retention', 500), 'quantity', 1, 'unit_price', amt)),
      left('Retention release on ' || p.number || ' ' || p.name, 500))
    RETURNING * INTO inv;
  INSERT INTO projects.progress_claims (id, tenant_id, project_id, kind, number, period_end, retention_pct, retention_amount, net_amount, invoice_id, created_by)
    VALUES (v_claim, p_tenant, p.id, 'release', next_no, current_date, 0, amt, amt, inv.id, auth.uid());
  RETURN jsonb_build_object('claim_id', v_claim, 'invoice_id', inv.id, 'invoice_number', inv.invoice_number, 'amount', amt);
END $$;

-- ---------- Site diary ----------

CREATE OR REPLACE FUNCTION projects.save_diary_entry(p_tenant UUID, p_project UUID, p_date DATE, p_weather TEXT,
  p_workforce INT, p_work_done TEXT, p_delays TEXT, p_photos TEXT[])
RETURNS UUID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE p projects.projects; out_id UUID;
BEGIN
  PERFORM projects.require_editor(p_tenant);
  p := projects.get_project(p_tenant, p_project);
  IF p_date IS NULL OR p_date > current_date + 1 THEN RAISE EXCEPTION 'Choose a day that has happened'; END IF;
  IF coalesce(p_workforce, 0) < 0 THEN RAISE EXCEPTION 'Workforce cannot be negative'; END IF;
  IF EXISTS (SELECT 1 FROM unnest(coalesce(p_photos, '{}')) ph WHERE ph NOT LIKE p_tenant::text || '/' || p.id::text || '/%') THEN
    RAISE EXCEPTION 'A photo does not belong to this project';
  END IF;
  IF coalesce(array_length(p_photos, 1), 0) > 20 THEN RAISE EXCEPTION 'Add up to 20 photos a day'; END IF;
  INSERT INTO projects.site_diary (tenant_id, project_id, entry_date, weather, workforce, work_done, delays, photos, created_by)
    VALUES (p_tenant, p.id, p_date, left(coalesce(btrim(p_weather), ''), 120), coalesce(p_workforce, 0),
      left(coalesce(btrim(p_work_done), ''), 5000), left(coalesce(btrim(p_delays), ''), 5000), coalesce(p_photos, '{}'), auth.uid())
    ON CONFLICT (project_id, entry_date) DO UPDATE SET weather = excluded.weather, workforce = excluded.workforce,
      work_done = excluded.work_done, delays = excluded.delays, photos = excluded.photos, updated_at = now()
    RETURNING id INTO out_id;
  RETURN out_id;
END $$;

CREATE OR REPLACE FUNCTION projects.delete_diary_entry(p_tenant UUID, p_id UUID)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM projects.require_editor(p_tenant);
  DELETE FROM projects.site_diary WHERE id = p_id AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Entry not found'; END IF;
  RETURN jsonb_build_object('success', true);
END $$;

-- Photos: private bucket, path <tenant>/<project>/<file>
INSERT INTO storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
  VALUES ('site-diary', 'site-diary', false, 5242880, ARRAY['image/jpeg', 'image/png', 'image/webp'])
  ON CONFLICT (id) DO NOTHING;

CREATE OR REPLACE FUNCTION projects.diary_file_project(p_name TEXT)
RETURNS projects.projects LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE f TEXT[] := storage.foldername(p_name); p projects.projects;
BEGIN
  IF coalesce(array_length(f, 1), 0) <> 2 OR f[1] !~ '^[0-9a-f-]{36}$' OR f[2] !~ '^[0-9a-f-]{36}$' THEN RETURN NULL; END IF;
  SELECT * INTO p FROM projects.projects WHERE id = f[2]::uuid AND tenant_id = f[1]::uuid;
  RETURN p;
END $$;

CREATE OR REPLACE FUNCTION projects.can_upload_diary_file(p_name TEXT)
RETURNS BOOLEAN LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE p projects.projects := projects.diary_file_project(p_name);
BEGIN
  IF p.id IS NULL THEN RETURN false; END IF;
  RETURN coalesce(projects.role_of(p.tenant_id) IN ('owner', 'admin', 'accountant'), false)
    AND (SELECT coalesce(sum(coalesce((metadata->>'size')::bigint, 0)), 0) FROM storage.objects
         WHERE bucket_id = 'site-diary' AND name LIKE p.tenant_id::text || '/%') < 1073741824;
END $$;

CREATE OR REPLACE FUNCTION projects.can_read_diary_file(p_name TEXT)
RETURNS BOOLEAN LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE p projects.projects := projects.diary_file_project(p_name);
BEGIN
  RETURN p.id IS NOT NULL AND coalesce(projects.is_member(p.tenant_id), false);
END $$;

DROP POLICY IF EXISTS site_diary_upload ON storage.objects;
DROP POLICY IF EXISTS site_diary_read ON storage.objects;
DROP POLICY IF EXISTS site_diary_delete ON storage.objects;
CREATE POLICY site_diary_upload ON storage.objects FOR INSERT TO authenticated
  WITH CHECK (bucket_id = 'site-diary' AND projects.can_upload_diary_file(name));
CREATE POLICY site_diary_read ON storage.objects FOR SELECT TO authenticated
  USING (bucket_id = 'site-diary' AND projects.can_read_diary_file(name));
CREATE POLICY site_diary_delete ON storage.objects FOR DELETE TO authenticated
  USING (bucket_id = 'site-diary' AND projects.can_upload_diary_file(name));

-- ---------- Grants ----------

DO $$
DECLARE f TEXT;
BEGIN
  FOREACH f IN ARRAY ARRAY[
    'retention_account(uuid)', 'sync_claim_retention()', 'diary_file_project(text)',
    'construction_projects(uuid)', 'construction_overview(uuid,uuid)', 'set_contract_terms(uuid,uuid,numeric,numeric)',
    'save_boq_line(uuid,uuid,uuid,text,text,text,numeric,numeric,numeric)', 'delete_boq_line(uuid,uuid)', 'import_boq(uuid,uuid,jsonb)',
    'create_progress_claim(uuid,uuid,date,jsonb,numeric,integer,uuid)', 'release_retention(uuid,uuid,numeric,integer)',
    'save_diary_entry(uuid,uuid,date,text,integer,text,text,text[])', 'delete_diary_entry(uuid,uuid)',
    'can_upload_diary_file(text)', 'can_read_diary_file(text)'] LOOP
    EXECUTE format('REVOKE ALL ON FUNCTION projects.%s FROM PUBLIC, anon', f);
  END LOOP;
  FOREACH f IN ARRAY ARRAY[
    'construction_projects(uuid)', 'construction_overview(uuid,uuid)', 'set_contract_terms(uuid,uuid,numeric,numeric)',
    'save_boq_line(uuid,uuid,uuid,text,text,text,numeric,numeric,numeric)', 'delete_boq_line(uuid,uuid)', 'import_boq(uuid,uuid,jsonb)',
    'create_progress_claim(uuid,uuid,date,jsonb,numeric,integer,uuid)', 'release_retention(uuid,uuid,numeric,integer)',
    'save_diary_entry(uuid,uuid,date,text,integer,text,text,text[])', 'delete_diary_entry(uuid,uuid)',
    'can_upload_diary_file(text)', 'can_read_diary_file(text)'] LOOP
    EXECUTE format('GRANT EXECUTE ON FUNCTION projects.%s TO authenticated', f);
  END LOOP;
END $$;

NOTIFY pgrst, 'reload schema';
