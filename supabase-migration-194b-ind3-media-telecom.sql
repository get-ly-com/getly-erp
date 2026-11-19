-- Migration 194b: industry round 3, media/publishing/film and telecom/internet providers.
-- Media (projects schema): production budgets by department vs actual, rights and licences,
--   royalty contracts with sales, statements posted to the books, ad slots and insertion orders.
-- Telecom (billing schema): service plans on top of billing plans, subscriber connections,
--   usage import with overage invoices, suspend and reconnect, network assets and outages
--   (outages open a helpdesk ticket and a field job through the existing functions).
-- Additive only.

-- =============================================================================================
-- MEDIA
-- =============================================================================================
CREATE TABLE IF NOT EXISTS projects.media_settings (
  tenant_id uuid PRIMARY KEY REFERENCES public.tenants(id),
  royalty_expense_account uuid REFERENCES accounting.accounts(id),
  royalty_payable_account uuid REFERENCES accounting.accounts(id),
  updated_at timestamptz NOT NULL DEFAULT now()
);

-- Production budget by department; actuals are the cost lines below
CREATE TABLE IF NOT EXISTS projects.media_budget_lines (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id),
  project_id uuid NOT NULL REFERENCES projects.projects(id) ON DELETE CASCADE,
  department text NOT NULL,
  budget numeric(14,2) NOT NULL DEFAULT 0 CHECK (budget >= 0),
  created_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (project_id, department)
);
CREATE TABLE IF NOT EXISTS projects.media_costs (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id),
  project_id uuid NOT NULL REFERENCES projects.projects(id) ON DELETE CASCADE,
  department text NOT NULL,
  cost_date date NOT NULL DEFAULT current_date,
  amount numeric(14,2) NOT NULL CHECK (amount >= 0),
  supplier text,
  memo text,
  created_by uuid,
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS media_costs_project ON projects.media_costs (project_id);

-- Rights we bought in, or licences we sold out
CREATE TABLE IF NOT EXISTS projects.media_rights (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id),
  direction text NOT NULL CHECK (direction IN ('in','out')),
  title text NOT NULL,
  party text NOT NULL,
  customer_id uuid REFERENCES accounting.customers(id),
  project_id uuid REFERENCES projects.projects(id),
  media text,
  territory text NOT NULL DEFAULT 'Worldwide',
  starts_on date NOT NULL,
  ends_on date,
  exclusive boolean NOT NULL DEFAULT false,
  fee numeric(14,2) NOT NULL DEFAULT 0 CHECK (fee >= 0),
  invoice_id uuid,
  notes text,
  created_by uuid,
  created_at timestamptz NOT NULL DEFAULT now(),
  CHECK (ends_on IS NULL OR ends_on >= starts_on)
);

-- Royalty contracts with authors and artists
CREATE TABLE IF NOT EXISTS projects.media_royalty_contracts (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id),
  payee text NOT NULL,
  payee_email text,
  title text NOT NULL,
  rate_pct numeric(7,3) NOT NULL DEFAULT 0 CHECK (rate_pct >= 0 AND rate_pct <= 100),
  per_unit numeric(14,4) NOT NULL DEFAULT 0 CHECK (per_unit >= 0),
  advance numeric(14,2) NOT NULL DEFAULT 0 CHECK (advance >= 0),
  active boolean NOT NULL DEFAULT true,
  notes text,
  created_by uuid,
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE TABLE IF NOT EXISTS projects.media_royalty_sales (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id),
  contract_id uuid NOT NULL REFERENCES projects.media_royalty_contracts(id) ON DELETE CASCADE,
  sale_date date NOT NULL,
  channel text,
  units numeric(14,2) NOT NULL DEFAULT 0,
  net_revenue numeric(14,2) NOT NULL DEFAULT 0,
  statement_id uuid,
  created_by uuid,
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE TABLE IF NOT EXISTS projects.media_royalty_statements (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id),
  contract_id uuid NOT NULL REFERENCES projects.media_royalty_contracts(id),
  period_start date NOT NULL,
  period_end date NOT NULL,
  units numeric(14,2) NOT NULL,
  net_revenue numeric(14,2) NOT NULL,
  earned numeric(14,2) NOT NULL,
  recouped numeric(14,2) NOT NULL,
  payable numeric(14,2) NOT NULL,
  payable_account uuid,
  entry_id uuid,
  paid_entry_id uuid,
  paid_at date,
  created_by uuid,
  created_at timestamptz NOT NULL DEFAULT now()
);

-- Advertising inventory
CREATE TABLE IF NOT EXISTS projects.media_ad_slots (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id),
  name text NOT NULL,
  channel text,
  unit text NOT NULL DEFAULT 'spot',
  rate numeric(14,2) NOT NULL DEFAULT 0 CHECK (rate >= 0),
  capacity_per_day integer NOT NULL DEFAULT 1 CHECK (capacity_per_day > 0),
  active boolean NOT NULL DEFAULT true,
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE TABLE IF NOT EXISTS projects.media_insertion_orders (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id),
  number integer NOT NULL,
  customer_id uuid NOT NULL REFERENCES accounting.customers(id),
  campaign text,
  status text NOT NULL DEFAULT 'booked' CHECK (status IN ('booked','invoiced','cancelled')),
  invoice_id uuid,
  notes text,
  created_by uuid,
  created_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (tenant_id, number)
);
CREATE TABLE IF NOT EXISTS projects.media_io_lines (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id),
  io_id uuid NOT NULL REFERENCES projects.media_insertion_orders(id) ON DELETE CASCADE,
  slot_id uuid NOT NULL REFERENCES projects.media_ad_slots(id),
  run_date date NOT NULL,
  quantity integer NOT NULL DEFAULT 1 CHECK (quantity > 0),
  rate numeric(14,2) NOT NULL CHECK (rate >= 0)
);
CREATE INDEX IF NOT EXISTS media_io_lines_slot ON projects.media_io_lines (slot_id, run_date);

-- ---------- productions ----------
CREATE OR REPLACE FUNCTION projects.media_productions(p_tenant uuid) RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM accounting.require_member(p_tenant);
  RETURN COALESCE((SELECT jsonb_agg(x ORDER BY x->>'name') FROM (
    SELECT jsonb_build_object('id', p.id, 'name', p.name, 'number', p.number, 'status', p.status,
      'budget', COALESCE((SELECT sum(budget) FROM projects.media_budget_lines b WHERE b.project_id = p.id), 0),
      'actual', COALESCE((SELECT sum(amount) FROM projects.media_costs c WHERE c.project_id = p.id), 0),
      'departments', COALESCE((SELECT jsonb_agg(jsonb_build_object('department', d.department, 'budget', d.budget, 'actual', d.actual) ORDER BY d.department) FROM (
          SELECT dep AS department, COALESCE(sum(bud), 0) AS budget, COALESCE(sum(act), 0) AS actual FROM (
            SELECT department AS dep, budget AS bud, 0::numeric AS act FROM projects.media_budget_lines WHERE project_id = p.id
            UNION ALL SELECT department, 0, amount FROM projects.media_costs WHERE project_id = p.id) u GROUP BY dep) d), '[]'::jsonb),
      'costs', COALESCE((SELECT jsonb_agg(jsonb_build_object('id', c.id, 'department', c.department, 'cost_date', c.cost_date, 'amount', c.amount, 'supplier', c.supplier, 'memo', c.memo) ORDER BY c.cost_date DESC) FROM projects.media_costs c WHERE c.project_id = p.id), '[]'::jsonb)
    ) AS x
    FROM projects.projects p
    WHERE p.tenant_id = p_tenant AND (EXISTS (SELECT 1 FROM projects.media_budget_lines b WHERE b.project_id = p.id)
      OR EXISTS (SELECT 1 FROM projects.media_costs c WHERE c.project_id = p.id))) q), '[]'::jsonb);
END $$;

CREATE OR REPLACE FUNCTION projects.media_budget_set(p_tenant uuid, p_project uuid, p_department text, p_budget numeric) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM projects.require_editor(p_tenant);
  IF NOT EXISTS (SELECT 1 FROM projects.projects WHERE id = p_project AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Project not found'; END IF;
  IF COALESCE(trim(p_department), '') = '' THEN RAISE EXCEPTION 'Enter the department'; END IF;
  IF p_budget IS NULL OR p_budget < 0 THEN RAISE EXCEPTION 'Enter a budget of zero or more'; END IF;
  INSERT INTO projects.media_budget_lines (tenant_id, project_id, department, budget)
  VALUES (p_tenant, p_project, trim(p_department), p_budget)
  ON CONFLICT (project_id, department) DO UPDATE SET budget = EXCLUDED.budget;
END $$;

CREATE OR REPLACE FUNCTION projects.media_cost_add(p_tenant uuid, p_project uuid, p_department text, p_amount numeric,
  p_date date DEFAULT current_date, p_supplier text DEFAULT NULL, p_memo text DEFAULT NULL) RETURNS uuid
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v uuid;
BEGIN
  PERFORM projects.require_editor(p_tenant);
  IF NOT EXISTS (SELECT 1 FROM projects.projects WHERE id = p_project AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Project not found'; END IF;
  IF COALESCE(trim(p_department), '') = '' THEN RAISE EXCEPTION 'Enter the department'; END IF;
  IF p_amount IS NULL OR p_amount <= 0 THEN RAISE EXCEPTION 'Enter the cost amount'; END IF;
  INSERT INTO projects.media_costs (tenant_id, project_id, department, cost_date, amount, supplier, memo, created_by)
  VALUES (p_tenant, p_project, trim(p_department), COALESCE(p_date, current_date), p_amount, NULLIF(trim(p_supplier), ''), NULLIF(trim(p_memo), ''), auth.uid())
  RETURNING id INTO v;
  RETURN v;
END $$;

CREATE OR REPLACE FUNCTION projects.media_cost_remove(p_tenant uuid, p_cost uuid) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM projects.require_editor(p_tenant);
  DELETE FROM projects.media_costs WHERE id = p_cost AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Cost not found'; END IF;
END $$;

-- ---------- rights and licences ----------
CREATE OR REPLACE FUNCTION projects.media_rights_list(p_tenant uuid) RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM accounting.require_member(p_tenant);
  RETURN COALESCE((SELECT jsonb_agg(to_jsonb(r) || jsonb_build_object(
      'project_name', (SELECT name FROM projects.projects WHERE id = r.project_id),
      'invoice_number', (SELECT invoice_number FROM accounting.invoices WHERE id = r.invoice_id),
      'state', CASE WHEN r.starts_on > current_date THEN 'upcoming' WHEN r.ends_on < current_date THEN 'expired'
        WHEN r.ends_on <= current_date + 60 THEN 'expiring' ELSE 'active' END,
      'clashes', (SELECT count(*) FROM projects.media_rights o WHERE o.tenant_id = r.tenant_id AND o.id <> r.id AND o.direction = 'out' AND r.direction = 'out'
        AND lower(o.title) = lower(r.title) AND lower(o.territory) = lower(r.territory) AND COALESCE(lower(o.media), '') = COALESCE(lower(r.media), '')
        AND (o.exclusive OR r.exclusive) AND o.starts_on <= COALESCE(r.ends_on, 'infinity'::date) AND r.starts_on <= COALESCE(o.ends_on, 'infinity'::date)))
    ORDER BY r.starts_on DESC)
    FROM projects.media_rights r WHERE r.tenant_id = p_tenant), '[]'::jsonb);
END $$;

CREATE OR REPLACE FUNCTION projects.media_right_save(p_tenant uuid, p_id uuid, p_data jsonb) RETURNS uuid
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v uuid := p_id; cust uuid := NULLIF(p_data->>'customer_id', '')::uuid; proj uuid := NULLIF(p_data->>'project_id', '')::uuid;
  dir text := COALESCE(NULLIF(p_data->>'direction', ''), 'out'); s date := NULLIF(p_data->>'starts_on', '')::date; e date := NULLIF(p_data->>'ends_on', '')::date;
  excl boolean := COALESCE((p_data->>'exclusive')::boolean, false); terr text := COALESCE(NULLIF(trim(p_data->>'territory'), ''), 'Worldwide');
  med text := NULLIF(trim(p_data->>'media'), ''); ttl text := trim(p_data->>'title');
BEGIN
  PERFORM projects.require_editor(p_tenant);
  IF COALESCE(ttl, '') = '' OR COALESCE(trim(p_data->>'party'), '') = '' THEN RAISE EXCEPTION 'Enter the title and the other party'; END IF;
  IF dir NOT IN ('in', 'out') THEN RAISE EXCEPTION 'Choose bought in or licensed out'; END IF;
  IF s IS NULL THEN RAISE EXCEPTION 'Enter the start date'; END IF;
  IF e IS NOT NULL AND e < s THEN RAISE EXCEPTION 'The end date is before the start date'; END IF;
  IF cust IS NOT NULL AND NOT EXISTS (SELECT 1 FROM accounting.customers WHERE id = cust AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Customer not found'; END IF;
  IF proj IS NOT NULL AND NOT EXISTS (SELECT 1 FROM projects.projects WHERE id = proj AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Project not found'; END IF;
  -- An exclusive licence out cannot overlap another licence of the same title, territory and media
  IF dir = 'out' AND EXISTS (SELECT 1 FROM projects.media_rights o WHERE o.tenant_id = p_tenant AND o.direction = 'out' AND o.id IS DISTINCT FROM v
      AND lower(o.title) = lower(ttl) AND lower(o.territory) = lower(terr) AND COALESCE(lower(o.media), '') = COALESCE(lower(med), '')
      AND (o.exclusive OR excl) AND o.starts_on <= COALESCE(e, 'infinity'::date) AND s <= COALESCE(o.ends_on, 'infinity'::date)) THEN
    RAISE EXCEPTION 'This clashes with an exclusive licence of % in % for the same dates', ttl, terr;
  END IF;
  IF v IS NULL THEN
    INSERT INTO projects.media_rights (tenant_id, direction, title, party, starts_on, created_by) VALUES (p_tenant, dir, ttl, trim(p_data->>'party'), s, auth.uid()) RETURNING id INTO v;
  ELSIF NOT EXISTS (SELECT 1 FROM projects.media_rights WHERE id = v AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Licence not found';
  END IF;
  UPDATE projects.media_rights SET direction = dir, title = ttl, party = trim(p_data->>'party'), customer_id = cust, project_id = proj,
    media = med, territory = terr, starts_on = s, ends_on = e, exclusive = excl,
    fee = COALESCE(NULLIF(p_data->>'fee', '')::numeric, 0), notes = NULLIF(trim(p_data->>'notes'), '')
  WHERE id = v AND tenant_id = p_tenant;
  RETURN v;
END $$;

CREATE OR REPLACE FUNCTION projects.media_right_invoice(p_tenant uuid, p_id uuid) RETURNS uuid
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE r projects.media_rights; inv uuid; due int;
BEGIN
  PERFORM projects.require_editor(p_tenant);
  SELECT * INTO r FROM projects.media_rights WHERE id = p_id AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Licence not found'; END IF;
  IF r.direction <> 'out' THEN RAISE EXCEPTION 'Only licences you sell are invoiced. Record what you pay for rights as a bill.'; END IF;
  IF r.customer_id IS NULL THEN RAISE EXCEPTION 'Choose the customer on this licence first'; END IF;
  IF r.fee <= 0 THEN RAISE EXCEPTION 'This licence has no fee to invoice'; END IF;
  IF r.invoice_id IS NOT NULL AND EXISTS (SELECT 1 FROM accounting.invoices WHERE id = r.invoice_id AND status <> 'void') THEN RAISE EXCEPTION 'This licence is already invoiced'; END IF;
  due := COALESCE((billing.settings_for(p_tenant)).due_days, 14);
  inv := accounting.issue_invoice_from_lines(p_tenant, r.customer_id, current_date, current_date + due, NULL, NULL, NULL,
    jsonb_build_array(jsonb_build_object('description', format('Licence: %s, %s%s, %s to %s%s', r.title, r.territory,
      COALESCE(', ' || r.media, ''), to_char(r.starts_on, 'DD Mon YYYY'), COALESCE(to_char(r.ends_on, 'DD Mon YYYY'), 'open-ended'),
      CASE WHEN r.exclusive THEN ', exclusive' ELSE '' END), 'quantity', 1, 'unit_price', r.fee)),
    'Licence fee ' || r.title, true);
  UPDATE projects.media_rights SET invoice_id = inv WHERE id = p_id;
  RETURN inv;
END $$;

-- ---------- royalties ----------
CREATE OR REPLACE FUNCTION projects.media_royalties(p_tenant uuid) RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE conf projects.media_settings;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  SELECT * INTO conf FROM projects.media_settings WHERE tenant_id = p_tenant;
  RETURN jsonb_build_object(
    'settings', jsonb_build_object(
      'royalty_expense_account', COALESCE(conf.royalty_expense_account, accounting.account_by_code(p_tenant, '5000')),
      'royalty_payable_account', COALESCE(conf.royalty_payable_account, accounting.account_by_code(p_tenant, '2550'))),
    'contracts', COALESCE((SELECT jsonb_agg(to_jsonb(c) || jsonb_build_object(
        'unbilled_units', COALESCE((SELECT sum(units) FROM projects.media_royalty_sales s WHERE s.contract_id = c.id AND s.statement_id IS NULL), 0),
        'unbilled_revenue', COALESCE((SELECT sum(net_revenue) FROM projects.media_royalty_sales s WHERE s.contract_id = c.id AND s.statement_id IS NULL), 0),
        'recouped_to_date', COALESCE((SELECT sum(recouped) FROM projects.media_royalty_statements t WHERE t.contract_id = c.id), 0),
        'paid_to_date', COALESCE((SELECT sum(payable) FROM projects.media_royalty_statements t WHERE t.contract_id = c.id AND t.paid_at IS NOT NULL), 0),
        'owed', COALESCE((SELECT sum(payable) FROM projects.media_royalty_statements t WHERE t.contract_id = c.id AND t.paid_at IS NULL), 0)) ORDER BY c.payee)
      FROM projects.media_royalty_contracts c WHERE c.tenant_id = p_tenant), '[]'::jsonb),
    'sales', COALESCE((SELECT jsonb_agg(to_jsonb(s) ORDER BY s.sale_date DESC) FROM (SELECT * FROM projects.media_royalty_sales WHERE tenant_id = p_tenant ORDER BY sale_date DESC LIMIT 500) s), '[]'::jsonb),
    'statements', COALESCE((SELECT jsonb_agg(to_jsonb(t) || jsonb_build_object('payee', c.payee, 'title', c.title) ORDER BY t.created_at DESC)
      FROM projects.media_royalty_statements t JOIN projects.media_royalty_contracts c ON c.id = t.contract_id WHERE t.tenant_id = p_tenant), '[]'::jsonb),
    'cash_accounts', COALESCE((SELECT jsonb_agg(jsonb_build_object('id', id, 'name', code || ' ' || name) ORDER BY code) FROM accounting.accounts WHERE tenant_id = p_tenant AND is_cash AND is_active), '[]'::jsonb),
    'accounts', COALESCE((SELECT jsonb_agg(jsonb_build_object('id', id, 'name', code || ' ' || name, 'type', type) ORDER BY code) FROM accounting.accounts WHERE tenant_id = p_tenant AND is_active AND type IN ('expense', 'liability')), '[]'::jsonb));
END $$;

CREATE OR REPLACE FUNCTION projects.media_royalty_settings_save(p_tenant uuid, p_expense uuid, p_payable uuid) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF NOT EXISTS (SELECT 1 FROM accounting.accounts WHERE id = p_expense AND tenant_id = p_tenant AND type = 'expense') THEN RAISE EXCEPTION 'Choose an expense account for royalties'; END IF;
  IF NOT EXISTS (SELECT 1 FROM accounting.accounts WHERE id = p_payable AND tenant_id = p_tenant AND type = 'liability') THEN RAISE EXCEPTION 'Choose a liability account for royalties owed'; END IF;
  INSERT INTO projects.media_settings (tenant_id, royalty_expense_account, royalty_payable_account) VALUES (p_tenant, p_expense, p_payable)
  ON CONFLICT (tenant_id) DO UPDATE SET royalty_expense_account = p_expense, royalty_payable_account = p_payable, updated_at = now();
END $$;

CREATE OR REPLACE FUNCTION projects.media_royalty_contract_save(p_tenant uuid, p_id uuid, p_data jsonb) RETURNS uuid
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v uuid := p_id;
BEGIN
  PERFORM projects.require_editor(p_tenant);
  IF COALESCE(trim(p_data->>'payee'), '') = '' OR COALESCE(trim(p_data->>'title'), '') = '' THEN RAISE EXCEPTION 'Enter the author or artist and the title'; END IF;
  IF v IS NULL THEN
    INSERT INTO projects.media_royalty_contracts (tenant_id, payee, title, created_by) VALUES (p_tenant, trim(p_data->>'payee'), trim(p_data->>'title'), auth.uid()) RETURNING id INTO v;
  ELSIF NOT EXISTS (SELECT 1 FROM projects.media_royalty_contracts WHERE id = v AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Contract not found';
  ELSIF EXISTS (SELECT 1 FROM projects.media_royalty_statements WHERE contract_id = v)
    AND EXISTS (SELECT 1 FROM projects.media_royalty_contracts WHERE id = v AND (advance <> COALESCE(NULLIF(p_data->>'advance', '')::numeric, 0))) THEN
    RAISE EXCEPTION 'The advance cannot change once statements have been posted';
  END IF;
  UPDATE projects.media_royalty_contracts SET payee = trim(p_data->>'payee'), title = trim(p_data->>'title'),
    payee_email = NULLIF(trim(p_data->>'payee_email'), ''),
    rate_pct = COALESCE(NULLIF(p_data->>'rate_pct', '')::numeric, 0), per_unit = COALESCE(NULLIF(p_data->>'per_unit', '')::numeric, 0),
    advance = COALESCE(NULLIF(p_data->>'advance', '')::numeric, 0), active = COALESCE((p_data->>'active')::boolean, true),
    notes = NULLIF(trim(p_data->>'notes'), '')
  WHERE id = v;
  RETURN v;
END $$;

-- Sales rows: one or many (CSV). Each row {contract_id or title, sale_date, channel, units, net_revenue}
CREATE OR REPLACE FUNCTION projects.media_royalty_sales_add(p_tenant uuid, p_rows jsonb) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE r jsonb; c uuid; added int := 0; skipped jsonb := '[]'::jsonb; n int := 0;
BEGIN
  PERFORM projects.require_editor(p_tenant);
  IF jsonb_typeof(p_rows) <> 'array' OR jsonb_array_length(p_rows) = 0 THEN RAISE EXCEPTION 'Add at least one sales row'; END IF;
  IF jsonb_array_length(p_rows) > 5000 THEN RAISE EXCEPTION 'Import up to 5000 rows at a time'; END IF;
  FOR r IN SELECT * FROM jsonb_array_elements(p_rows) LOOP
    n := n + 1;
    c := NULL;
    IF NULLIF(r->>'contract_id', '') IS NOT NULL THEN
      SELECT id INTO c FROM projects.media_royalty_contracts WHERE id = (r->>'contract_id')::uuid AND tenant_id = p_tenant;
    ELSE
      SELECT id INTO c FROM projects.media_royalty_contracts WHERE tenant_id = p_tenant AND active AND lower(title) = lower(trim(r->>'title')) LIMIT 1;
    END IF;
    IF c IS NULL OR NULLIF(r->>'sale_date', '') IS NULL THEN
      skipped := skipped || jsonb_build_object('row', n, 'reason', CASE WHEN c IS NULL THEN 'No contract for that title' ELSE 'Missing date' END);
      CONTINUE;
    END IF;
    INSERT INTO projects.media_royalty_sales (tenant_id, contract_id, sale_date, channel, units, net_revenue, created_by)
    VALUES (p_tenant, c, (r->>'sale_date')::date, NULLIF(trim(r->>'channel'), ''), COALESCE(NULLIF(r->>'units', '')::numeric, 0), COALESCE(NULLIF(r->>'net_revenue', '')::numeric, 0), auth.uid());
    added := added + 1;
  END LOOP;
  RETURN jsonb_build_object('added', added, 'skipped', skipped);
END $$;

-- Preview what a statement would be, without saving
CREATE OR REPLACE FUNCTION projects.media_royalty_preview(p_tenant uuid, p_contract uuid, p_through date) RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE c projects.media_royalty_contracts; u numeric; rev numeric; earned numeric; unrec numeric; rec numeric; first date;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  SELECT * INTO c FROM projects.media_royalty_contracts WHERE id = p_contract AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Contract not found'; END IF;
  SELECT COALESCE(sum(units), 0), COALESCE(sum(net_revenue), 0), min(sale_date) INTO u, rev, first
    FROM projects.media_royalty_sales WHERE contract_id = c.id AND statement_id IS NULL AND sale_date <= p_through;
  earned := round(rev * c.rate_pct / 100 + u * c.per_unit, 2);
  unrec := greatest(c.advance - COALESCE((SELECT sum(recouped) FROM projects.media_royalty_statements WHERE contract_id = c.id), 0), 0);
  rec := least(earned, unrec);
  RETURN jsonb_build_object('contract_id', c.id, 'payee', c.payee, 'title', c.title, 'period_start', first, 'period_end', p_through,
    'units', u, 'net_revenue', rev, 'rate_pct', c.rate_pct, 'per_unit', c.per_unit, 'earned', earned,
    'advance_left', unrec, 'recouped', rec, 'payable', earned - rec);
END $$;

-- Post the statement: Dr royalty expense / Cr royalties owed, for the amount earned net of advance recouped.
-- The recouped part was already paid as the advance, so it is not owed again.
CREATE OR REPLACE FUNCTION projects.media_royalty_post(p_tenant uuid, p_contract uuid, p_through date) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE pv jsonb; st uuid; entry uuid; exp_acc uuid; pay_acc uuid; conf projects.media_settings;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  PERFORM 1 FROM projects.media_royalty_contracts WHERE id = p_contract AND tenant_id = p_tenant FOR UPDATE;
  pv := projects.media_royalty_preview(p_tenant, p_contract, p_through);
  IF (pv->>'units')::numeric = 0 AND (pv->>'net_revenue')::numeric = 0 THEN RAISE EXCEPTION 'There are no new sales up to that date'; END IF;
  SELECT * INTO conf FROM projects.media_settings WHERE tenant_id = p_tenant;
  exp_acc := COALESCE(conf.royalty_expense_account, accounting.account_by_code(p_tenant, '5000'));
  pay_acc := COALESCE(conf.royalty_payable_account, accounting.account_by_code(p_tenant, '2550'));
  IF exp_acc IS NULL OR pay_acc IS NULL THEN RAISE EXCEPTION 'Choose the royalty accounts in royalty settings first'; END IF;
  INSERT INTO projects.media_royalty_statements (tenant_id, contract_id, period_start, period_end, units, net_revenue, earned, recouped, payable, created_by)
  VALUES (p_tenant, p_contract, (pv->>'period_start')::date, p_through, (pv->>'units')::numeric, (pv->>'net_revenue')::numeric,
    (pv->>'earned')::numeric, (pv->>'recouped')::numeric, (pv->>'payable')::numeric, auth.uid())
  RETURNING id INTO st;
  UPDATE projects.media_royalty_sales SET statement_id = st WHERE contract_id = p_contract AND statement_id IS NULL AND sale_date <= p_through;
  IF (pv->>'payable')::numeric > 0 THEN
    entry := accounting.insert_entry(p_tenant, p_through, format('Royalties %s, %s, to %s', pv->>'payee', pv->>'title', to_char(p_through, 'DD Mon YYYY')),
      'accrual', st, NULL, jsonb_build_array(
        jsonb_build_object('account_id', exp_acc, 'debit', (pv->>'payable')::numeric, 'credit', 0),
        jsonb_build_object('account_id', pay_acc, 'debit', 0, 'credit', (pv->>'payable')::numeric)));
    UPDATE projects.media_royalty_statements SET entry_id = entry, payable_account = pay_acc WHERE id = st;
  END IF;
  RETURN pv || jsonb_build_object('statement_id', st, 'entry_id', entry);
END $$;

CREATE OR REPLACE FUNCTION projects.media_royalty_pay(p_tenant uuid, p_statement uuid, p_account uuid, p_date date DEFAULT current_date) RETURNS uuid
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE st projects.media_royalty_statements; entry uuid; pay_acc uuid; who text;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  PERFORM accounting.require_bank_account(p_tenant, p_account);
  SELECT * INTO st FROM projects.media_royalty_statements WHERE id = p_statement AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Statement not found'; END IF;
  IF st.paid_at IS NOT NULL THEN RAISE EXCEPTION 'This statement is already paid'; END IF;
  IF st.payable <= 0 THEN RAISE EXCEPTION 'Nothing is owed on this statement'; END IF;
  pay_acc := COALESCE(st.payable_account, (SELECT royalty_payable_account FROM projects.media_settings WHERE tenant_id = p_tenant), accounting.account_by_code(p_tenant, '2550'));
  SELECT payee INTO who FROM projects.media_royalty_contracts WHERE id = st.contract_id;
  entry := accounting.insert_entry(p_tenant, COALESCE(p_date, current_date), 'Royalty payment to ' || who, 'payment', st.id, NULL, jsonb_build_array(
    jsonb_build_object('account_id', pay_acc, 'debit', st.payable, 'credit', 0),
    jsonb_build_object('account_id', p_account, 'debit', 0, 'credit', st.payable)));
  UPDATE projects.media_royalty_statements SET paid_entry_id = entry, paid_at = COALESCE(p_date, current_date) WHERE id = st.id;
  RETURN entry;
END $$;

-- ---------- ad bookings ----------
CREATE OR REPLACE FUNCTION projects.media_ads(p_tenant uuid) RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM accounting.require_member(p_tenant);
  RETURN jsonb_build_object(
    'slots', COALESCE((SELECT jsonb_agg(to_jsonb(s) || jsonb_build_object(
        'booked_next_30', COALESCE((SELECT sum(l.quantity) FROM projects.media_io_lines l JOIN projects.media_insertion_orders o ON o.id = l.io_id
          WHERE l.slot_id = s.id AND o.status <> 'cancelled' AND l.run_date BETWEEN current_date AND current_date + 29), 0)) ORDER BY s.name)
      FROM projects.media_ad_slots s WHERE s.tenant_id = p_tenant), '[]'::jsonb),
    'orders', COALESCE((SELECT jsonb_agg(to_jsonb(o) || jsonb_build_object(
        'customer_name', (SELECT name FROM accounting.customers WHERE id = o.customer_id),
        'invoice_number', (SELECT invoice_number FROM accounting.invoices WHERE id = o.invoice_id),
        'total', COALESCE((SELECT sum(quantity * rate) FROM projects.media_io_lines WHERE io_id = o.id), 0),
        'lines', COALESCE((SELECT jsonb_agg(jsonb_build_object('id', l.id, 'slot_id', l.slot_id, 'slot', s.name, 'run_date', l.run_date, 'quantity', l.quantity, 'rate', l.rate) ORDER BY l.run_date)
          FROM projects.media_io_lines l JOIN projects.media_ad_slots s ON s.id = l.slot_id WHERE l.io_id = o.id), '[]'::jsonb)) ORDER BY o.number DESC)
      FROM projects.media_insertion_orders o WHERE o.tenant_id = p_tenant), '[]'::jsonb));
END $$;

CREATE OR REPLACE FUNCTION projects.media_slot_save(p_tenant uuid, p_id uuid, p_data jsonb) RETURNS uuid
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v uuid := p_id;
BEGIN
  PERFORM projects.require_editor(p_tenant);
  IF COALESCE(trim(p_data->>'name'), '') = '' THEN RAISE EXCEPTION 'Enter the slot name'; END IF;
  IF v IS NULL THEN
    INSERT INTO projects.media_ad_slots (tenant_id, name) VALUES (p_tenant, trim(p_data->>'name')) RETURNING id INTO v;
  ELSIF NOT EXISTS (SELECT 1 FROM projects.media_ad_slots WHERE id = v AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Slot not found';
  END IF;
  UPDATE projects.media_ad_slots SET name = trim(p_data->>'name'), channel = NULLIF(trim(p_data->>'channel'), ''),
    unit = COALESCE(NULLIF(trim(p_data->>'unit'), ''), 'spot'), rate = COALESCE(NULLIF(p_data->>'rate', '')::numeric, 0),
    capacity_per_day = COALESCE(NULLIF(p_data->>'capacity_per_day', '')::int, 1), active = COALESCE((p_data->>'active')::boolean, true)
  WHERE id = v;
  RETURN v;
END $$;

-- Book an insertion order. Lines: [{slot_id, run_date, quantity, rate?}]. Refuses overbooking a slot on a day.
CREATE OR REPLACE FUNCTION projects.media_io_book(p_tenant uuid, p_customer uuid, p_campaign text, p_lines jsonb, p_notes text DEFAULT NULL) RETURNS uuid
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE io uuid; num int; l jsonb; s projects.media_ad_slots; used int; q int;
BEGIN
  PERFORM projects.require_editor(p_tenant);
  IF NOT EXISTS (SELECT 1 FROM accounting.customers WHERE id = p_customer AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Choose the advertiser'; END IF;
  IF jsonb_typeof(p_lines) <> 'array' OR jsonb_array_length(p_lines) = 0 THEN RAISE EXCEPTION 'Add at least one slot and date'; END IF;
  PERFORM pg_advisory_xact_lock(hashtextextended('media_io:' || p_tenant::text, 0));
  SELECT COALESCE(max(number), 0) + 1 INTO num FROM projects.media_insertion_orders WHERE tenant_id = p_tenant;
  INSERT INTO projects.media_insertion_orders (tenant_id, number, customer_id, campaign, notes, created_by)
  VALUES (p_tenant, num, p_customer, NULLIF(trim(p_campaign), ''), NULLIF(trim(p_notes), ''), auth.uid()) RETURNING id INTO io;
  FOR l IN SELECT * FROM jsonb_array_elements(p_lines) LOOP
    SELECT * INTO s FROM projects.media_ad_slots WHERE id = (l->>'slot_id')::uuid AND tenant_id = p_tenant AND active;
    IF NOT FOUND THEN RAISE EXCEPTION 'Slot not found'; END IF;
    IF NULLIF(l->>'run_date', '') IS NULL THEN RAISE EXCEPTION 'Enter the run date for %', s.name; END IF;
    q := COALESCE(NULLIF(l->>'quantity', '')::int, 1);
    INSERT INTO projects.media_io_lines (tenant_id, io_id, slot_id, run_date, quantity, rate)
    VALUES (p_tenant, io, s.id, (l->>'run_date')::date, q, COALESCE(NULLIF(l->>'rate', '')::numeric, s.rate));
    SELECT COALESCE(sum(x.quantity), 0) INTO used FROM projects.media_io_lines x JOIN projects.media_insertion_orders o ON o.id = x.io_id
      WHERE x.slot_id = s.id AND x.run_date = (l->>'run_date')::date AND o.status <> 'cancelled';
    IF used > s.capacity_per_day THEN
      RAISE EXCEPTION '% is full on % (% of % booked)', s.name, to_char((l->>'run_date')::date, 'DD Mon YYYY'), used - q, s.capacity_per_day;
    END IF;
  END LOOP;
  RETURN io;
END $$;

CREATE OR REPLACE FUNCTION projects.media_io_invoice(p_tenant uuid, p_io uuid) RETURNS uuid
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE o projects.media_insertion_orders; inv uuid; lines jsonb;
BEGIN
  PERFORM projects.require_editor(p_tenant);
  SELECT * INTO o FROM projects.media_insertion_orders WHERE id = p_io AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Insertion order not found'; END IF;
  IF o.status = 'cancelled' THEN RAISE EXCEPTION 'This order is cancelled'; END IF;
  IF o.invoice_id IS NOT NULL AND EXISTS (SELECT 1 FROM accounting.invoices WHERE id = o.invoice_id AND status <> 'void') THEN RAISE EXCEPTION 'This order is already invoiced'; END IF;
  SELECT jsonb_agg(jsonb_build_object('description', format('%s%s, %s', s.name, COALESCE(' (' || s.channel || ')', ''), to_char(l.run_date, 'DD Mon YYYY')),
      'quantity', l.quantity, 'unit_price', l.rate) ORDER BY l.run_date, s.name)
    INTO lines FROM projects.media_io_lines l JOIN projects.media_ad_slots s ON s.id = l.slot_id WHERE l.io_id = o.id;
  inv := accounting.issue_invoice_from_lines(p_tenant, o.customer_id, current_date, current_date + COALESCE((billing.settings_for(p_tenant)).due_days, 14),
    NULL, NULL, NULL, lines, 'Insertion order IO-' || lpad(o.number::text, 4, '0') || COALESCE(', ' || o.campaign, ''), true);
  UPDATE projects.media_insertion_orders SET invoice_id = inv, status = 'invoiced' WHERE id = o.id;
  RETURN inv;
END $$;

CREATE OR REPLACE FUNCTION projects.media_io_cancel(p_tenant uuid, p_io uuid) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM projects.require_editor(p_tenant);
  UPDATE projects.media_insertion_orders SET status = 'cancelled' WHERE id = p_io AND tenant_id = p_tenant AND status = 'booked';
  IF NOT FOUND THEN RAISE EXCEPTION 'Only booked orders that are not invoiced can be cancelled. Void the invoice first.'; END IF;
END $$;

-- =============================================================================================
-- TELECOM AND INTERNET PROVIDERS
-- =============================================================================================
CREATE TABLE IF NOT EXISTS billing.isp_settings (
  tenant_id uuid PRIMARY KEY REFERENCES public.tenants(id),
  grace_days integer NOT NULL DEFAULT 15 CHECK (grace_days >= 0),
  reconnect_fee numeric(14,2) NOT NULL DEFAULT 0 CHECK (reconnect_fee >= 0),
  updated_at timestamptz NOT NULL DEFAULT now()
);

-- A service plan adds network terms to a billing plan (the billing plan holds the monthly price)
CREATE TABLE IF NOT EXISTS billing.isp_plans (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id),
  name text NOT NULL,
  plan_id uuid REFERENCES billing.plans(id),
  technology text,
  down_mbps numeric(10,2),
  up_mbps numeric(10,2),
  data_cap_gb numeric(12,2),
  overage_per_gb numeric(14,4) NOT NULL DEFAULT 0 CHECK (overage_per_gb >= 0),
  active boolean NOT NULL DEFAULT true,
  created_at timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS billing.isp_assets (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id),
  name text NOT NULL,
  kind text NOT NULL DEFAULT 'other',
  area text,
  location text,
  serial text,
  ip_address text,
  status text NOT NULL DEFAULT 'up' CHECK (status IN ('up','down','maintenance','retired')),
  notes text,
  created_at timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS billing.isp_connections (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id),
  customer_id uuid NOT NULL REFERENCES accounting.customers(id),
  subscription_id uuid REFERENCES billing.subscriptions(id),
  isp_plan_id uuid REFERENCES billing.isp_plans(id),
  asset_id uuid REFERENCES billing.isp_assets(id),
  account_no text,
  address text NOT NULL,
  area text,
  device_serial text,
  mac_address text,
  ip_address text,
  username text,
  status text NOT NULL DEFAULT 'active' CHECK (status IN ('pending','active','suspended','disconnected')),
  installed_on date,
  suspended_at timestamptz,
  suspend_reason text,
  notes text,
  created_by uuid,
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE UNIQUE INDEX IF NOT EXISTS isp_connections_username ON billing.isp_connections (tenant_id, lower(username)) WHERE username IS NOT NULL;
CREATE UNIQUE INDEX IF NOT EXISTS isp_connections_serial ON billing.isp_connections (tenant_id, lower(device_serial)) WHERE device_serial IS NOT NULL;

-- Usage per connection per month; re-importing the same month replaces the figure
CREATE TABLE IF NOT EXISTS billing.isp_usage (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id),
  connection_id uuid NOT NULL REFERENCES billing.isp_connections(id) ON DELETE CASCADE,
  period date NOT NULL,
  gb_used numeric(14,3) NOT NULL CHECK (gb_used >= 0),
  overage_gb numeric(14,3),
  overage_amount numeric(14,2),
  invoice_id uuid,
  imported_at timestamptz NOT NULL DEFAULT now(),
  created_by uuid,
  UNIQUE (connection_id, period)
);

CREATE TABLE IF NOT EXISTS billing.isp_events (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id),
  connection_id uuid NOT NULL REFERENCES billing.isp_connections(id) ON DELETE CASCADE,
  kind text NOT NULL,
  note text,
  invoice_id uuid,
  by_user uuid,
  at timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS billing.isp_outages (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id),
  asset_id uuid REFERENCES billing.isp_assets(id),
  area text,
  summary text NOT NULL,
  started_at timestamptz NOT NULL DEFAULT now(),
  resolved_at timestamptz,
  ticket_id uuid,
  job_id uuid,
  affected integer NOT NULL DEFAULT 0,
  created_by uuid,
  created_at timestamptz NOT NULL DEFAULT now()
);

CREATE OR REPLACE FUNCTION billing.isp_overview(p_tenant uuid) RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE conf billing.isp_settings;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  SELECT * INTO conf FROM billing.isp_settings WHERE tenant_id = p_tenant;
  RETURN jsonb_build_object(
    'settings', jsonb_build_object('grace_days', COALESCE(conf.grace_days, 15), 'reconnect_fee', COALESCE(conf.reconnect_fee, 0)),
    'plans', COALESCE((SELECT jsonb_agg(to_jsonb(p) || jsonb_build_object('plan_name', (SELECT name FROM billing.plans WHERE id = p.plan_id),
        'subscribers', (SELECT count(*) FROM billing.isp_connections c WHERE c.isp_plan_id = p.id AND c.status IN ('active', 'suspended'))) ORDER BY p.name)
      FROM billing.isp_plans p WHERE p.tenant_id = p_tenant), '[]'::jsonb),
    'assets', COALESCE((SELECT jsonb_agg(to_jsonb(a) || jsonb_build_object('connections', (SELECT count(*) FROM billing.isp_connections c WHERE c.asset_id = a.id AND c.status <> 'disconnected')) ORDER BY a.name)
      FROM billing.isp_assets a WHERE a.tenant_id = p_tenant), '[]'::jsonb),
    'connections', COALESCE((SELECT jsonb_agg(to_jsonb(c) || jsonb_build_object(
        'customer_name', cu.name, 'plan_name', p.name, 'asset_name', a.name, 'data_cap_gb', p.data_cap_gb,
        'subscription_number', s.number, 'subscription_status', s.status,
        'overdue', COALESCE((SELECT sum(i.amount - COALESCE(i.amount_paid, 0) - COALESCE(i.amount_credited, 0)) FROM accounting.invoices i
          WHERE i.tenant_id = p_tenant AND i.customer_id = c.customer_id AND i.status IN ('sent', 'partial') AND i.due_date < current_date - COALESCE(conf.grace_days, 15)), 0),
        'balance', COALESCE((SELECT sum(i.amount - COALESCE(i.amount_paid, 0) - COALESCE(i.amount_credited, 0)) FROM accounting.invoices i
          WHERE i.tenant_id = p_tenant AND i.customer_id = c.customer_id AND i.status IN ('sent', 'partial')), 0),
        'last_usage', (SELECT jsonb_build_object('period', u.period, 'gb_used', u.gb_used, 'invoice_id', u.invoice_id) FROM billing.isp_usage u WHERE u.connection_id = c.id ORDER BY u.period DESC LIMIT 1))
      ORDER BY cu.name)
      FROM billing.isp_connections c JOIN accounting.customers cu ON cu.id = c.customer_id
      LEFT JOIN billing.isp_plans p ON p.id = c.isp_plan_id LEFT JOIN billing.isp_assets a ON a.id = c.asset_id
      LEFT JOIN billing.subscriptions s ON s.id = c.subscription_id
      WHERE c.tenant_id = p_tenant), '[]'::jsonb),
    'usage', COALESCE((SELECT jsonb_agg(to_jsonb(u) || jsonb_build_object('customer_name', cu.name, 'username', c.username, 'plan_name', p.name, 'data_cap_gb', p.data_cap_gb, 'overage_per_gb', p.overage_per_gb,
        'invoice_number', (SELECT invoice_number FROM accounting.invoices WHERE id = u.invoice_id)) ORDER BY u.period DESC, cu.name)
      FROM (SELECT * FROM billing.isp_usage WHERE tenant_id = p_tenant ORDER BY period DESC LIMIT 1000) u JOIN billing.isp_connections c ON c.id = u.connection_id
      JOIN accounting.customers cu ON cu.id = c.customer_id LEFT JOIN billing.isp_plans p ON p.id = c.isp_plan_id), '[]'::jsonb),
    'outages', COALESCE((SELECT jsonb_agg(to_jsonb(o) || jsonb_build_object('asset_name', (SELECT name FROM billing.isp_assets WHERE id = o.asset_id),
        'ticket_number', (SELECT number FROM chat.tickets WHERE id = o.ticket_id), 'job_number', (SELECT number FROM field.jobs WHERE id = o.job_id)) ORDER BY o.started_at DESC)
      FROM billing.isp_outages o WHERE o.tenant_id = p_tenant), '[]'::jsonb));
END $$;

CREATE OR REPLACE FUNCTION billing.isp_settings_save(p_tenant uuid, p_grace_days int, p_reconnect_fee numeric) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF p_grace_days IS NULL OR p_grace_days < 0 OR p_reconnect_fee IS NULL OR p_reconnect_fee < 0 THEN RAISE EXCEPTION 'Enter zero or more for both'; END IF;
  INSERT INTO billing.isp_settings (tenant_id, grace_days, reconnect_fee) VALUES (p_tenant, p_grace_days, p_reconnect_fee)
  ON CONFLICT (tenant_id) DO UPDATE SET grace_days = p_grace_days, reconnect_fee = p_reconnect_fee, updated_at = now();
END $$;

CREATE OR REPLACE FUNCTION billing.isp_plan_save(p_tenant uuid, p_id uuid, p_data jsonb) RETURNS uuid
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v uuid := p_id; bp uuid := NULLIF(p_data->>'plan_id', '')::uuid;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF COALESCE(trim(p_data->>'name'), '') = '' THEN RAISE EXCEPTION 'Enter the plan name'; END IF;
  IF bp IS NOT NULL AND NOT EXISTS (SELECT 1 FROM billing.plans WHERE id = bp AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Billing plan not found'; END IF;
  IF v IS NULL THEN
    INSERT INTO billing.isp_plans (tenant_id, name) VALUES (p_tenant, trim(p_data->>'name')) RETURNING id INTO v;
  ELSIF NOT EXISTS (SELECT 1 FROM billing.isp_plans WHERE id = v AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Plan not found';
  END IF;
  UPDATE billing.isp_plans SET name = trim(p_data->>'name'), plan_id = bp, technology = NULLIF(trim(p_data->>'technology'), ''),
    down_mbps = NULLIF(p_data->>'down_mbps', '')::numeric, up_mbps = NULLIF(p_data->>'up_mbps', '')::numeric,
    data_cap_gb = NULLIF(p_data->>'data_cap_gb', '')::numeric, overage_per_gb = COALESCE(NULLIF(p_data->>'overage_per_gb', '')::numeric, 0),
    active = COALESCE((p_data->>'active')::boolean, true)
  WHERE id = v;
  RETURN v;
END $$;

CREATE OR REPLACE FUNCTION billing.isp_asset_save(p_tenant uuid, p_id uuid, p_data jsonb) RETURNS uuid
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v uuid := p_id;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF COALESCE(trim(p_data->>'name'), '') = '' THEN RAISE EXCEPTION 'Enter the asset name'; END IF;
  IF v IS NULL THEN
    INSERT INTO billing.isp_assets (tenant_id, name) VALUES (p_tenant, trim(p_data->>'name')) RETURNING id INTO v;
  ELSIF NOT EXISTS (SELECT 1 FROM billing.isp_assets WHERE id = v AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Asset not found';
  END IF;
  UPDATE billing.isp_assets SET name = trim(p_data->>'name'), kind = COALESCE(NULLIF(trim(p_data->>'kind'), ''), 'other'),
    area = NULLIF(trim(p_data->>'area'), ''), location = NULLIF(trim(p_data->>'location'), ''), serial = NULLIF(trim(p_data->>'serial'), ''),
    ip_address = NULLIF(trim(p_data->>'ip_address'), ''), status = COALESCE(NULLIF(p_data->>'status', ''), 'up'), notes = NULLIF(trim(p_data->>'notes'), '')
  WHERE id = v;
  RETURN v;
END $$;

CREATE OR REPLACE FUNCTION billing.isp_connection_save(p_tenant uuid, p_id uuid, p_data jsonb) RETURNS uuid
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v uuid := p_id; cust uuid := NULLIF(p_data->>'customer_id', '')::uuid; sub uuid := NULLIF(p_data->>'subscription_id', '')::uuid;
  pl uuid := NULLIF(p_data->>'isp_plan_id', '')::uuid; ast uuid := NULLIF(p_data->>'asset_id', '')::uuid;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF cust IS NULL OR NOT EXISTS (SELECT 1 FROM accounting.customers WHERE id = cust AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Choose the subscriber'; END IF;
  IF COALESCE(trim(p_data->>'address'), '') = '' THEN RAISE EXCEPTION 'Enter the installation address'; END IF;
  IF sub IS NOT NULL AND NOT EXISTS (SELECT 1 FROM billing.subscriptions WHERE id = sub AND tenant_id = p_tenant AND customer_id = cust) THEN RAISE EXCEPTION 'That subscription belongs to another customer'; END IF;
  IF pl IS NOT NULL AND NOT EXISTS (SELECT 1 FROM billing.isp_plans WHERE id = pl AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Plan not found'; END IF;
  IF ast IS NOT NULL AND NOT EXISTS (SELECT 1 FROM billing.isp_assets WHERE id = ast AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Network asset not found'; END IF;
  IF NULLIF(trim(p_data->>'username'), '') IS NOT NULL AND EXISTS (SELECT 1 FROM billing.isp_connections WHERE tenant_id = p_tenant AND id IS DISTINCT FROM v AND lower(username) = lower(trim(p_data->>'username'))) THEN
    RAISE EXCEPTION 'Another connection already uses the username %', trim(p_data->>'username');
  END IF;
  IF NULLIF(trim(p_data->>'device_serial'), '') IS NOT NULL AND EXISTS (SELECT 1 FROM billing.isp_connections WHERE tenant_id = p_tenant AND id IS DISTINCT FROM v AND lower(device_serial) = lower(trim(p_data->>'device_serial'))) THEN
    RAISE EXCEPTION 'Another connection already has the router serial %', trim(p_data->>'device_serial');
  END IF;
  IF v IS NULL THEN
    INSERT INTO billing.isp_connections (tenant_id, customer_id, address, status, created_by) VALUES (p_tenant, cust, trim(p_data->>'address'), 'active', auth.uid()) RETURNING id INTO v;
    INSERT INTO billing.isp_events (tenant_id, connection_id, kind, note, by_user) VALUES (p_tenant, v, 'created', NULL, auth.uid());
  ELSIF NOT EXISTS (SELECT 1 FROM billing.isp_connections WHERE id = v AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Connection not found';
  END IF;
  UPDATE billing.isp_connections SET customer_id = cust, subscription_id = sub, isp_plan_id = pl, asset_id = ast,
    account_no = NULLIF(trim(p_data->>'account_no'), ''), address = trim(p_data->>'address'), area = NULLIF(trim(p_data->>'area'), ''),
    device_serial = NULLIF(trim(p_data->>'device_serial'), ''), mac_address = NULLIF(trim(p_data->>'mac_address'), ''),
    ip_address = NULLIF(trim(p_data->>'ip_address'), ''), username = NULLIF(trim(p_data->>'username'), ''),
    installed_on = NULLIF(p_data->>'installed_on', '')::date, notes = NULLIF(trim(p_data->>'notes'), '')
  WHERE id = v;
  RETURN v;
END $$;

-- Usage import. Rows: [{username | device_serial | account_no, period (any date in the month), gb_used}]
CREATE OR REPLACE FUNCTION billing.isp_usage_import(p_tenant uuid, p_rows jsonb) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE r jsonb; c uuid; n int := 0; added int := 0; updated int := 0; locked int := 0; skipped jsonb := '[]'::jsonb; per date; gb numeric; ins boolean;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF jsonb_typeof(p_rows) <> 'array' OR jsonb_array_length(p_rows) = 0 THEN RAISE EXCEPTION 'The file has no usage rows'; END IF;
  IF jsonb_array_length(p_rows) > 20000 THEN RAISE EXCEPTION 'Import up to 20000 rows at a time'; END IF;
  FOR r IN SELECT * FROM jsonb_array_elements(p_rows) LOOP
    n := n + 1;
    SELECT id INTO c FROM billing.isp_connections WHERE tenant_id = p_tenant AND (
      (NULLIF(trim(r->>'username'), '') IS NOT NULL AND lower(username) = lower(trim(r->>'username')))
      OR (NULLIF(trim(r->>'device_serial'), '') IS NOT NULL AND lower(device_serial) = lower(trim(r->>'device_serial')))
      OR (NULLIF(trim(r->>'account_no'), '') IS NOT NULL AND lower(account_no) = lower(trim(r->>'account_no')))) LIMIT 1;
    BEGIN
      per := date_trunc('month', (r->>'period')::date)::date;
      gb := (r->>'gb_used')::numeric;
    EXCEPTION WHEN others THEN per := NULL; gb := NULL;
    END;
    IF c IS NULL OR per IS NULL OR gb IS NULL OR gb < 0 THEN
      skipped := skipped || jsonb_build_object('row', n, 'reason', CASE WHEN c IS NULL THEN 'No connection with that username, serial or account' ELSE 'Check the month and the GB figure' END);
      CONTINUE;
    END IF;
    IF EXISTS (SELECT 1 FROM billing.isp_usage WHERE connection_id = c AND period = per AND invoice_id IS NOT NULL) THEN
      locked := locked + 1;
      CONTINUE;
    END IF;
    INSERT INTO billing.isp_usage (tenant_id, connection_id, period, gb_used, created_by) VALUES (p_tenant, c, per, gb, auth.uid())
    ON CONFLICT (connection_id, period) DO UPDATE SET gb_used = EXCLUDED.gb_used, imported_at = now(), created_by = EXCLUDED.created_by
    RETURNING (xmax = 0) INTO ins;
    IF ins THEN added := added + 1; ELSE updated := updated + 1; END IF;
  END LOOP;
  RETURN jsonb_build_object('rows', n, 'added', added, 'updated', updated, 'already_billed', locked, 'skipped', skipped);
END $$;

-- Bill data over the plan's cap for one month. One invoice per connection per month, never twice.
CREATE OR REPLACE FUNCTION billing.isp_bill_overage(p_tenant uuid, p_period date) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE per date := date_trunc('month', p_period)::date; u record; inv uuid; over numeric; amt numeric; count_inv int := 0; total numeric := 0; due int;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  due := COALESCE((billing.settings_for(p_tenant)).due_days, 14);
  FOR u IN SELECT us.id, us.gb_used, c.id AS connection_id, c.customer_id, c.username, c.account_no, p.name AS plan_name, p.data_cap_gb, p.overage_per_gb
      FROM billing.isp_usage us JOIN billing.isp_connections c ON c.id = us.connection_id JOIN billing.isp_plans p ON p.id = c.isp_plan_id
      WHERE us.tenant_id = p_tenant AND us.period = per AND us.invoice_id IS NULL AND p.data_cap_gb IS NOT NULL AND p.overage_per_gb > 0
        AND us.gb_used > p.data_cap_gb
      FOR UPDATE OF us LOOP
    over := u.gb_used - u.data_cap_gb;
    amt := round(over * u.overage_per_gb, 2);
    IF amt <= 0 THEN CONTINUE; END IF;
    inv := accounting.issue_invoice_from_lines(p_tenant, u.customer_id, current_date, current_date + due, NULL, NULL, NULL,
      jsonb_build_array(jsonb_build_object('description', format('Data over your %s GB allowance on %s, %s (%s GB used)', u.data_cap_gb, u.plan_name, to_char(per, 'Mon YYYY'), u.gb_used),
        'quantity', round(over, 3), 'unit_price', u.overage_per_gb)),
      'Extra data ' || to_char(per, 'Mon YYYY') || COALESCE(' for ' || COALESCE(u.account_no, u.username), ''), true);
    UPDATE billing.isp_usage SET invoice_id = inv, overage_gb = over, overage_amount = amt WHERE id = u.id;
    INSERT INTO billing.isp_events (tenant_id, connection_id, kind, note, invoice_id, by_user) VALUES (p_tenant, u.connection_id, 'overage_billed', over || ' GB over', inv, auth.uid());
    count_inv := count_inv + 1; total := total + amt;
  END LOOP;
  RETURN jsonb_build_object('period', per, 'invoices', count_inv, 'total', total);
END $$;

-- Connections that are active but whose customer has invoices overdue beyond the grace days
CREATE OR REPLACE FUNCTION billing.isp_suspend_candidates(p_tenant uuid) RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE grace int;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  SELECT COALESCE((SELECT grace_days FROM billing.isp_settings WHERE tenant_id = p_tenant), 15) INTO grace;
  RETURN COALESCE((SELECT jsonb_agg(x ORDER BY (x->>'overdue')::numeric DESC) FROM (
    SELECT jsonb_build_object('id', c.id, 'customer_name', cu.name, 'address', c.address, 'username', c.username,
      'overdue', sum(i.amount - COALESCE(i.amount_paid, 0) - COALESCE(i.amount_credited, 0)), 'oldest_due', min(i.due_date), 'invoices', count(*)) AS x
    FROM billing.isp_connections c JOIN accounting.customers cu ON cu.id = c.customer_id
    JOIN accounting.invoices i ON i.tenant_id = p_tenant AND i.customer_id = c.customer_id AND i.status IN ('sent', 'partial') AND i.due_date < current_date - grace
    WHERE c.tenant_id = p_tenant AND c.status = 'active'
    GROUP BY c.id, cu.name HAVING sum(i.amount - COALESCE(i.amount_paid, 0) - COALESCE(i.amount_credited, 0)) > 0) q), '[]'::jsonb);
END $$;

CREATE OR REPLACE FUNCTION billing.isp_suspend(p_tenant uuid, p_connection uuid, p_reason text DEFAULT 'non_payment') RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM accounting.require_member(p_tenant);
  UPDATE billing.isp_connections SET status = 'suspended', suspended_at = now(), suspend_reason = COALESCE(NULLIF(trim(p_reason), ''), 'non_payment')
    WHERE id = p_connection AND tenant_id = p_tenant AND status = 'active';
  IF NOT FOUND THEN RAISE EXCEPTION 'Only active connections can be suspended'; END IF;
  INSERT INTO billing.isp_events (tenant_id, connection_id, kind, note, by_user) VALUES (p_tenant, p_connection, 'suspended', p_reason, auth.uid());
END $$;

-- Reconnect. Refuses while invoices are still overdue past grace unless a manager overrides.
-- Charges the reconnection fee from settings when p_charge_fee is true.
CREATE OR REPLACE FUNCTION billing.isp_reconnect(p_tenant uuid, p_connection uuid, p_charge_fee boolean DEFAULT true, p_override boolean DEFAULT false) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE c billing.isp_connections; conf billing.isp_settings; owed numeric; inv uuid;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  SELECT * INTO c FROM billing.isp_connections WHERE id = p_connection AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Connection not found'; END IF;
  IF c.status <> 'suspended' THEN RAISE EXCEPTION 'This connection is not suspended'; END IF;
  SELECT * INTO conf FROM billing.isp_settings WHERE tenant_id = p_tenant;
  SELECT COALESCE(sum(amount - COALESCE(amount_paid, 0) - COALESCE(amount_credited, 0)), 0) INTO owed FROM accounting.invoices
    WHERE tenant_id = p_tenant AND customer_id = c.customer_id AND status IN ('sent', 'partial') AND due_date < current_date - COALESCE(conf.grace_days, 15);
  IF owed > 0 AND NOT p_override THEN RAISE EXCEPTION 'This subscriber still owes % past due. Take the payment first, or a manager can reconnect anyway.', owed; END IF;
  IF owed > 0 AND p_override THEN PERFORM accounting.require_manager(p_tenant); END IF;
  IF p_charge_fee AND COALESCE(conf.reconnect_fee, 0) > 0 THEN
    inv := accounting.issue_invoice_from_lines(p_tenant, c.customer_id, current_date, current_date, NULL, NULL, NULL,
      jsonb_build_array(jsonb_build_object('description', 'Reconnection fee, ' || c.address, 'quantity', 1, 'unit_price', conf.reconnect_fee)), 'Reconnection fee', true);
  END IF;
  UPDATE billing.isp_connections SET status = 'active', suspended_at = NULL, suspend_reason = NULL WHERE id = c.id;
  INSERT INTO billing.isp_events (tenant_id, connection_id, kind, note, invoice_id, by_user)
  VALUES (p_tenant, c.id, 'reconnected', CASE WHEN owed > 0 THEN 'Reconnected with ' || owed || ' still overdue' END, inv, auth.uid());
  RETURN jsonb_build_object('invoice_id', inv, 'overdue', owed);
END $$;

CREATE OR REPLACE FUNCTION billing.isp_disconnect(p_tenant uuid, p_connection uuid, p_note text DEFAULT NULL) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM accounting.require_member(p_tenant);
  UPDATE billing.isp_connections SET status = 'disconnected' WHERE id = p_connection AND tenant_id = p_tenant AND status <> 'disconnected';
  IF NOT FOUND THEN RAISE EXCEPTION 'Connection not found'; END IF;
  INSERT INTO billing.isp_events (tenant_id, connection_id, kind, note, by_user) VALUES (p_tenant, p_connection, 'disconnected', p_note, auth.uid());
END $$;

CREATE OR REPLACE FUNCTION billing.isp_connection_events(p_tenant uuid, p_connection uuid) RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM accounting.require_member(p_tenant);
  RETURN COALESCE((SELECT jsonb_agg(to_jsonb(e) ORDER BY e.at DESC) FROM billing.isp_events e WHERE e.tenant_id = p_tenant AND e.connection_id = p_connection), '[]'::jsonb);
END $$;

-- Report an outage on an asset or area: marks the asset down, opens a helpdesk ticket and a field job
CREATE OR REPLACE FUNCTION billing.isp_outage_open(p_tenant uuid, p_asset uuid, p_area text, p_summary text, p_field_job boolean DEFAULT true) RETURNS uuid
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE o uuid; a billing.isp_assets; v_area text := NULLIF(trim(p_area), ''); n int; t chat.tickets; j jsonb;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF COALESCE(trim(p_summary), '') = '' THEN RAISE EXCEPTION 'Describe the outage'; END IF;
  IF p_asset IS NOT NULL THEN
    SELECT * INTO a FROM billing.isp_assets WHERE id = p_asset AND tenant_id = p_tenant;
    IF NOT FOUND THEN RAISE EXCEPTION 'Network asset not found'; END IF;
    v_area := COALESCE(v_area, a.area);
    UPDATE billing.isp_assets SET status = 'down' WHERE id = p_asset;
  END IF;
  SELECT count(*) INTO n FROM billing.isp_connections WHERE tenant_id = p_tenant AND status IN ('active', 'suspended')
    AND ((p_asset IS NOT NULL AND asset_id = p_asset) OR (v_area IS NOT NULL AND lower(COALESCE(area, '')) = lower(v_area)));
  t := chat.create_ticket(p_tenant, jsonb_build_object('subject', 'Outage: ' || trim(p_summary),
    'description', format('%s%s. About %s subscribers affected.', COALESCE('Asset ' || a.name || '. ', ''), COALESCE('Area ' || v_area, 'Area not set'), n),
    'priority', 'urgent', 'type', 'incident'), NULL);
  INSERT INTO billing.isp_outages (tenant_id, asset_id, area, summary, ticket_id, affected, created_by)
  VALUES (p_tenant, p_asset, v_area, trim(p_summary), t.id, n, auth.uid()) RETURNING id INTO o;
  IF p_field_job THEN
    j := field.save_job(p_tenant, NULL, jsonb_build_object('title', 'Outage: ' || trim(p_summary),
      'description', format('%s%s', COALESCE('Asset ' || a.name || COALESCE(' (' || a.serial || ')', '') || '. ', ''), COALESCE('Area ' || v_area, '')),
      'customer_name', 'Network outage', 'site_address', COALESCE(a.location, v_area), 'priority', 'urgent'));
    UPDATE billing.isp_outages SET job_id = (j->>'id')::uuid WHERE id = o;
  END IF;
  RETURN o;
END $$;

CREATE OR REPLACE FUNCTION billing.isp_outage_resolve(p_tenant uuid, p_outage uuid) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE o billing.isp_outages;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  UPDATE billing.isp_outages SET resolved_at = now() WHERE id = p_outage AND tenant_id = p_tenant AND resolved_at IS NULL RETURNING * INTO o;
  IF NOT FOUND THEN RAISE EXCEPTION 'Open outage not found'; END IF;
  IF o.asset_id IS NOT NULL AND NOT EXISTS (SELECT 1 FROM billing.isp_outages WHERE asset_id = o.asset_id AND resolved_at IS NULL) THEN
    UPDATE billing.isp_assets SET status = 'up' WHERE id = o.asset_id AND status = 'down';
  END IF;
END $$;

-- =============================================================================================
-- RLS and grants: tables only through the functions
-- =============================================================================================
DO $$ DECLARE t text; BEGIN
  FOREACH t IN ARRAY ARRAY['projects.media_settings','projects.media_budget_lines','projects.media_costs','projects.media_rights',
    'projects.media_royalty_contracts','projects.media_royalty_sales','projects.media_royalty_statements','projects.media_ad_slots',
    'projects.media_insertion_orders','projects.media_io_lines','billing.isp_settings','billing.isp_plans','billing.isp_assets',
    'billing.isp_connections','billing.isp_usage','billing.isp_events','billing.isp_outages'] LOOP
    EXECUTE format('ALTER TABLE %s ENABLE ROW LEVEL SECURITY', t);
    EXECUTE format('REVOKE ALL ON %s FROM PUBLIC, anon, authenticated', t);
  END LOOP;
END $$;

DO $$ DECLARE f text; BEGIN
  FOR f IN SELECT p.oid::regprocedure::text FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
    WHERE (n.nspname = 'projects' AND p.proname LIKE 'media\_%') OR (n.nspname = 'billing' AND p.proname LIKE 'isp\_%')
  LOOP
    EXECUTE format('REVOKE ALL ON FUNCTION %s FROM PUBLIC, anon', f);
    EXECUTE format('GRANT EXECUTE ON FUNCTION %s TO authenticated', f);
  END LOOP;
END $$;

NOTIFY pgrst, 'reload schema';

-- Journal source types are a fixed list: royalties post as 'accrual', royalty payments as 'payment'
-- (the statement id is the source_id). Applied as 194c_media_royalty_source_types.
