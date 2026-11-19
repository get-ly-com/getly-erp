-- 193b: Public sector pack (local councils, public agencies, state-owned bodies)
--  1. Appropriations: a budget per fund (accounting.funds from 176) and cost account, per fiscal year, with a log of amendments
--  2. Commitments (encumbrances): a purchase order sent for approval or approved holds money against its fund and account.
--     When the company switches budget control on, an order that would go past what is left is refused.
--     Committed money is released when the order is rejected or sent back to draft, and becomes spending when its bill is posted.
--  3. Fund accounting report: appropriated, committed, spent and available per fund and account
--  4. Permits and licences: types with a fee, applications, fee invoices, approval, expiry and renewal reminders
--  5. Grants we award: a register of grants paid out, checked against the budget, posted to the books, and
--     an optional public page listing the ones marked public.
-- Rates, limits and rules are settings the organisation enters. Nothing here is a legal rule.

-- ------------------------------------------------------------------ settings
CREATE TABLE IF NOT EXISTS accounting.ps_settings (
  tenant_id UUID PRIMARY KEY REFERENCES public.tenants(id) ON DELETE CASCADE,
  control_on BOOLEAN NOT NULL DEFAULT false,          -- check purchase orders against budgets
  block_overspend BOOLEAN NOT NULL DEFAULT true,      -- refuse orders beyond what is left (otherwise just record it)
  require_appropriation BOOLEAN NOT NULL DEFAULT true,-- a fund line with no budget for that account is refused
  fy_start_month INT NOT NULL DEFAULT 1 CHECK (fy_start_month BETWEEN 1 AND 12),
  remind_days INT NOT NULL DEFAULT 30 CHECK (remind_days BETWEEN 1 AND 365),
  public_token TEXT UNIQUE,
  public_title TEXT,
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS accounting.ps_appropriations (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  fiscal_year INT NOT NULL CHECK (fiscal_year BETWEEN 2000 AND 2200),
  fund_id UUID NOT NULL,
  account_id UUID NOT NULL REFERENCES accounting.accounts(id),
  label TEXT,
  original NUMERIC NOT NULL DEFAULT 0 CHECK (original >= 0),
  amended NUMERIC NOT NULL DEFAULT 0,                 -- running total of amendments (+/-)
  created_by UUID,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (tenant_id, fiscal_year, fund_id, account_id),
  UNIQUE (tenant_id, id),
  FOREIGN KEY (tenant_id, fund_id) REFERENCES accounting.funds(tenant_id, id),
  CHECK (original + amended >= 0)
);

CREATE TABLE IF NOT EXISTS accounting.ps_amendments (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL,
  appropriation_id UUID NOT NULL,
  change NUMERIC NOT NULL CHECK (change <> 0),
  reason TEXT NOT NULL,
  made_by UUID,
  made_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  FOREIGN KEY (tenant_id, appropriation_id) REFERENCES accounting.ps_appropriations(tenant_id, id)
);

-- Every budget check on a purchase order (passed, over or blocked), for the audit trail
CREATE TABLE IF NOT EXISTS accounting.ps_budget_checks (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  source TEXT NOT NULL,           -- purchase_order / grant_payment
  source_id UUID NOT NULL,
  fund_id UUID,
  account_id UUID,
  fiscal_year INT,
  amount NUMERIC NOT NULL,
  available NUMERIC,
  result TEXT NOT NULL CHECK (result IN ('ok', 'over', 'blocked', 'no_budget')),
  checked_by UUID,
  checked_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS ps_budget_checks_src ON accounting.ps_budget_checks (tenant_id, source, source_id);

-- ------------------------------------------------------------------ permits and licences
CREATE TABLE IF NOT EXISTS accounting.ps_permit_types (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  name TEXT NOT NULL,
  fee NUMERIC NOT NULL DEFAULT 0 CHECK (fee >= 0),
  renewal_fee NUMERIC CHECK (renewal_fee >= 0),
  valid_months INT CHECK (valid_months BETWEEN 1 AND 600), -- null = does not expire
  fund_id UUID,                                            -- fee income lands on this fund
  conditions TEXT,
  is_active BOOLEAN NOT NULL DEFAULT true,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (tenant_id, id),
  UNIQUE (tenant_id, name),
  FOREIGN KEY (tenant_id, fund_id) REFERENCES accounting.funds(tenant_id, id)
);

CREATE TABLE IF NOT EXISTS accounting.ps_permits (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  number TEXT NOT NULL,
  type_id UUID NOT NULL,
  customer_id UUID NOT NULL,                  -- the applicant, billed through accounting.customers
  site TEXT,                                  -- address or place the permit covers
  details TEXT,
  status TEXT NOT NULL DEFAULT 'applied' CHECK (status IN ('applied', 'approved', 'rejected', 'expired', 'renewed', 'revoked')),
  applied_on DATE NOT NULL DEFAULT current_date,
  decided_on DATE,
  decided_by UUID,
  decision_note TEXT,
  starts_on DATE,
  expires_on DATE,
  fee NUMERIC NOT NULL DEFAULT 0,
  invoice_id UUID REFERENCES accounting.invoices(id),
  renewal_of UUID REFERENCES accounting.ps_permits(id),
  reminded_at TIMESTAMPTZ,
  created_by UUID,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (tenant_id, number),
  FOREIGN KEY (tenant_id, type_id) REFERENCES accounting.ps_permit_types(tenant_id, id),
  FOREIGN KEY (customer_id) REFERENCES accounting.customers(id)
);
CREATE INDEX IF NOT EXISTS ps_permits_expiry ON accounting.ps_permits (tenant_id, status, expires_on);

-- ------------------------------------------------------------------ grants we award
CREATE TABLE IF NOT EXISTS accounting.ps_awards (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  number TEXT NOT NULL,
  recipient TEXT NOT NULL,
  recipient_kind TEXT NOT NULL DEFAULT 'organisation' CHECK (recipient_kind IN ('organisation', 'individual')),
  programme TEXT,
  purpose TEXT NOT NULL,
  fund_id UUID NOT NULL,
  account_id UUID NOT NULL REFERENCES accounting.accounts(id),
  amount NUMERIC NOT NULL CHECK (amount > 0),
  awarded_on DATE NOT NULL DEFAULT current_date,
  status TEXT NOT NULL DEFAULT 'awarded' CHECK (status IN ('awarded', 'paid', 'cancelled')),
  is_public BOOLEAN NOT NULL DEFAULT true,
  notes TEXT,
  created_by UUID,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (tenant_id, number),
  UNIQUE (tenant_id, id),
  FOREIGN KEY (tenant_id, fund_id) REFERENCES accounting.funds(tenant_id, id)
);

CREATE TABLE IF NOT EXISTS accounting.ps_award_payments (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL,
  award_id UUID NOT NULL,
  paid_on DATE NOT NULL,
  amount NUMERIC NOT NULL CHECK (amount > 0),
  bank_account_id UUID NOT NULL REFERENCES accounting.accounts(id),
  reference TEXT,
  entry_id UUID NOT NULL REFERENCES accounting.journal_entries(id),
  paid_by UUID,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  FOREIGN KEY (tenant_id, award_id) REFERENCES accounting.ps_awards(tenant_id, id)
);

DO $$ DECLARE t TEXT; BEGIN
  FOREACH t IN ARRAY ARRAY['ps_settings','ps_appropriations','ps_amendments','ps_budget_checks','ps_permit_types','ps_permits','ps_awards','ps_award_payments'] LOOP
    EXECUTE format('ALTER TABLE accounting.%I ENABLE ROW LEVEL SECURITY', t);
    EXECUTE format('REVOKE ALL ON accounting.%I FROM PUBLIC, anon, authenticated', t);
  END LOOP;
END $$;

-- ------------------------------------------------------------------ helpers
CREATE OR REPLACE FUNCTION accounting.ps_fy(p_tenant UUID, p_date DATE)
RETURNS INT LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT CASE WHEN extract(month FROM p_date)::int >= m THEN extract(year FROM p_date)::int ELSE extract(year FROM p_date)::int - 1 END
  FROM (SELECT coalesce((SELECT fy_start_month FROM accounting.ps_settings WHERE tenant_id = p_tenant), 1) AS m) s;
$$;

CREATE OR REPLACE FUNCTION accounting.ps_fy_start(p_tenant UUID, p_fy INT)
RETURNS DATE LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT make_date(p_fy, coalesce((SELECT fy_start_month FROM accounting.ps_settings WHERE tenant_id = p_tenant), 1), 1);
$$;

CREATE OR REPLACE FUNCTION accounting.ps_can_edit(p_tenant UUID)
RETURNS BOOLEAN LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT EXISTS (SELECT 1 FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = auth.uid() AND role IN ('owner', 'admin'));
$$;

-- Net order lines (before tax) in home currency, grouped by fund and account. Lines without a fund come back with fund_id null.
CREATE OR REPLACE FUNCTION accounting.ps_po_lines(p_po accounting.purchase_orders)
RETURNS TABLE (fund_id UUID, account_id UUID, amount NUMERIC) LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT f.id, nullif(l->>'account_id', '')::uuid,
         sum(round(coalesce(nullif(l->>'quantity', '')::numeric, 0) * coalesce(nullif(l->>'unit_price', '')::numeric, 0) * coalesce(p_po.exchange_rate, 1), 2))
  FROM jsonb_array_elements(coalesce(p_po.line_items, '[]'::jsonb)) l
  LEFT JOIN accounting.funds f ON f.tenant_id = p_po.tenant_id AND f.cost_center_id::text = nullif(l->>'cost_center_id', '')
  GROUP BY 1, 2;
$$;

-- Money held by orders that are pending, approved, or billed with the bill not posted yet
CREATE OR REPLACE FUNCTION accounting.ps_committed(p_tenant UUID, p_fy INT, p_fund UUID, p_account UUID, p_skip_po UUID DEFAULT NULL)
RETURNS NUMERIC LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT coalesce(sum(x.amount), 0)
  FROM accounting.purchase_orders po
  CROSS JOIN LATERAL accounting.ps_po_lines(po) x
  WHERE po.tenant_id = p_tenant AND po.id IS DISTINCT FROM p_skip_po
    AND accounting.ps_fy(p_tenant, po.order_date) = p_fy
    AND x.fund_id = p_fund AND x.account_id = p_account
    AND (po.status IN ('pending', 'approved')
         OR (po.status = 'billed' AND EXISTS (SELECT 1 FROM accounting.bills b WHERE b.po_id = po.id AND b.status = 'draft')));
$$;

-- Posted spending: debits less credits on the fund's cost center and the account, inside the fiscal year
CREATE OR REPLACE FUNCTION accounting.ps_spent(p_tenant UUID, p_fy INT, p_fund UUID, p_account UUID)
RETURNS NUMERIC LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT coalesce(sum(l.debit - l.credit), 0)
  FROM accounting.journal_lines l
  JOIN accounting.journal_entries e ON e.id = l.entry_id
  JOIN accounting.funds f ON f.id = p_fund AND f.cost_center_id = l.cost_center_id
  WHERE l.tenant_id = p_tenant AND l.account_id = p_account
    AND e.entry_date >= accounting.ps_fy_start(p_tenant, p_fy)
    AND e.entry_date < (accounting.ps_fy_start(p_tenant, p_fy) + interval '1 year')::date;
$$;

CREATE OR REPLACE FUNCTION accounting.ps_available(p_tenant UUID, p_fy INT, p_fund UUID, p_account UUID, p_skip_po UUID DEFAULT NULL)
RETURNS NUMERIC LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT (SELECT original + amended FROM accounting.ps_appropriations WHERE tenant_id = p_tenant AND fiscal_year = p_fy AND fund_id = p_fund AND account_id = p_account)
    - accounting.ps_committed(p_tenant, p_fy, p_fund, p_account, p_skip_po)
    - accounting.ps_spent(p_tenant, p_fy, p_fund, p_account);
$$;

-- Checks one charge against the budget, logs it, and raises when budget control says so.
CREATE OR REPLACE FUNCTION accounting.ps_check(p_tenant UUID, p_source TEXT, p_source_id UUID, p_fy INT, p_fund UUID, p_account UUID, p_amount NUMERIC, p_skip_po UUID DEFAULT NULL)
RETURNS NUMERIC LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE s accounting.ps_settings; v_left NUMERIC; v_fund TEXT; v_acct TEXT;
BEGIN
  SELECT * INTO s FROM accounting.ps_settings WHERE tenant_id = p_tenant;
  IF NOT FOUND OR NOT s.control_on OR p_fund IS NULL OR p_account IS NULL OR coalesce(p_amount, 0) <= 0 THEN RETURN NULL; END IF;
  PERFORM pg_advisory_xact_lock(hashtextextended(p_tenant::text, 19302));
  SELECT name INTO v_fund FROM accounting.funds WHERE id = p_fund;
  SELECT code || ' ' || name INTO v_acct FROM accounting.accounts WHERE id = p_account;
  v_left := accounting.ps_available(p_tenant, p_fy, p_fund, p_account, p_skip_po);
  IF v_left IS NULL THEN
    INSERT INTO accounting.ps_budget_checks (tenant_id, source, source_id, fund_id, account_id, fiscal_year, amount, available, result, checked_by)
    VALUES (p_tenant, p_source, p_source_id, p_fund, p_account, p_fy, p_amount, NULL, CASE WHEN s.require_appropriation THEN 'blocked' ELSE 'no_budget' END, auth.uid());
    IF s.require_appropriation THEN
      RAISE EXCEPTION 'There is no budget for % on fund % in fiscal year %. Add one under Accounting, Appropriations first.', v_acct, v_fund, p_fy;
    END IF;
    RETURN NULL;
  END IF;
  IF p_amount > v_left THEN
    IF s.block_overspend THEN
      -- The refusal rolls this row back, so the attempt is kept only as the error message
      RAISE EXCEPTION 'Not enough budget left: % on fund % has % available in fiscal year % but this needs %.',
        v_acct, v_fund, to_char(greatest(v_left, 0), 'FM999G999G999G990D00'), p_fy, to_char(p_amount, 'FM999G999G999G990D00');
    END IF;
    INSERT INTO accounting.ps_budget_checks (tenant_id, source, source_id, fund_id, account_id, fiscal_year, amount, available, result, checked_by)
    VALUES (p_tenant, p_source, p_source_id, p_fund, p_account, p_fy, p_amount, v_left, 'over', auth.uid());
  ELSE
    INSERT INTO accounting.ps_budget_checks (tenant_id, source, source_id, fund_id, account_id, fiscal_year, amount, available, result, checked_by)
    VALUES (p_tenant, p_source, p_source_id, p_fund, p_account, p_fy, p_amount, v_left, 'ok', auth.uid());
  END IF;
  RETURN v_left - p_amount;
END; $$;

-- ------------------------------------------------------------------ commitment hook on purchase orders
-- Runs when an order is sent for approval or approved (from any screen or agent). Does nothing unless the
-- organisation switched budget control on, so other companies are not affected.
CREATE OR REPLACE FUNCTION accounting.ps_po_commit() RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE x RECORD; v_fy INT;
BEGIN
  IF NEW.status NOT IN ('pending', 'approved') THEN RETURN NEW; END IF;
  IF TG_OP = 'UPDATE' AND OLD.status IN ('pending', 'approved') AND OLD.line_items IS NOT DISTINCT FROM NEW.line_items
     AND OLD.order_date IS NOT DISTINCT FROM NEW.order_date AND OLD.exchange_rate IS NOT DISTINCT FROM NEW.exchange_rate THEN
    RETURN NEW; -- already holding its money (pending to approved)
  END IF;
  IF NOT EXISTS (SELECT 1 FROM accounting.ps_settings WHERE tenant_id = NEW.tenant_id AND control_on) THEN RETURN NEW; END IF;
  v_fy := accounting.ps_fy(NEW.tenant_id, NEW.order_date);
  FOR x IN SELECT * FROM accounting.ps_po_lines(NEW) WHERE fund_id IS NOT NULL LOOP
    PERFORM accounting.ps_check(NEW.tenant_id, 'purchase_order', NEW.id, v_fy, x.fund_id, x.account_id, x.amount, NEW.id);
  END LOOP;
  RETURN NEW;
END; $$;

DROP TRIGGER IF EXISTS zz_ps_commit ON accounting.purchase_orders;
CREATE TRIGGER zz_ps_commit BEFORE INSERT OR UPDATE OF status, line_items, order_date, exchange_rate ON accounting.purchase_orders
  FOR EACH ROW EXECUTE FUNCTION accounting.ps_po_commit();

-- ------------------------------------------------------------------ settings and appropriations API
CREATE OR REPLACE FUNCTION accounting.ps_settings_save(p_tenant UUID, p_data JSONB)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  INSERT INTO accounting.ps_settings (tenant_id) VALUES (p_tenant) ON CONFLICT DO NOTHING;
  UPDATE accounting.ps_settings SET
    control_on = coalesce((p_data->>'control_on')::boolean, control_on),
    block_overspend = coalesce((p_data->>'block_overspend')::boolean, block_overspend),
    require_appropriation = coalesce((p_data->>'require_appropriation')::boolean, require_appropriation),
    fy_start_month = coalesce(nullif(p_data->>'fy_start_month', '')::int, fy_start_month),
    remind_days = coalesce(nullif(p_data->>'remind_days', '')::int, remind_days),
    public_title = CASE WHEN p_data ? 'public_title' THEN nullif(trim(p_data->>'public_title'), '') ELSE public_title END,
    public_token = CASE WHEN (p_data->>'publish')::boolean IS TRUE AND public_token IS NULL THEN encode(extensions.gen_random_bytes(24), 'hex')
                        WHEN (p_data->>'publish')::boolean IS FALSE THEN NULL ELSE public_token END,
    updated_at = now()
  WHERE tenant_id = p_tenant;
  RETURN (SELECT to_jsonb(s) - 'tenant_id' FROM accounting.ps_settings s WHERE tenant_id = p_tenant);
END; $$;

-- Fund accounting report: appropriated vs committed vs spent vs available, per fund and account
CREATE OR REPLACE FUNCTION accounting.ps_budget_report(p_tenant UUID, p_fy INT DEFAULT NULL)
RETURNS JSONB LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_fy INT := coalesce(p_fy, accounting.ps_fy(p_tenant, current_date));
BEGIN
  PERFORM accounting.fund_require_read(p_tenant);
  RETURN jsonb_build_object(
    'fiscal_year', v_fy,
    'starts_on', accounting.ps_fy_start(p_tenant, v_fy),
    'can_edit', accounting.ps_can_edit(p_tenant),
    'settings', coalesce((SELECT to_jsonb(s) - 'tenant_id' FROM accounting.ps_settings s WHERE tenant_id = p_tenant),
                         jsonb_build_object('control_on', false, 'block_overspend', true, 'require_appropriation', true, 'fy_start_month', 1, 'remind_days', 30)),
    'funds', coalesce((SELECT jsonb_agg(jsonb_build_object('id', id, 'name', name, 'kind', kind) ORDER BY name) FROM accounting.funds WHERE tenant_id = p_tenant AND is_active), '[]'::jsonb),
    'accounts', coalesce((SELECT jsonb_agg(jsonb_build_object('id', id, 'code', code, 'name', name, 'type', type) ORDER BY code)
                 FROM accounting.accounts WHERE tenant_id = p_tenant AND is_active AND type IN ('expense', 'asset') AND NOT coalesce(is_cash, false)), '[]'::jsonb),
    'lines', coalesce((SELECT jsonb_agg(r ORDER BY r->>'fund', r->>'account') FROM (
      SELECT jsonb_build_object('id', a.id, 'fund_id', a.fund_id, 'fund', f.name, 'account_id', a.account_id, 'account', ac.code || ' ' || ac.name,
        'label', a.label, 'original', a.original, 'amended', a.amended, 'budget', a.original + a.amended,
        'committed', accounting.ps_committed(p_tenant, v_fy, a.fund_id, a.account_id),
        'spent', accounting.ps_spent(p_tenant, v_fy, a.fund_id, a.account_id),
        'available', a.original + a.amended - accounting.ps_committed(p_tenant, v_fy, a.fund_id, a.account_id) - accounting.ps_spent(p_tenant, v_fy, a.fund_id, a.account_id),
        'amendments', coalesce((SELECT jsonb_agg(jsonb_build_object('change', m.change, 'reason', m.reason, 'made_at', m.made_at) ORDER BY m.made_at) FROM accounting.ps_amendments m WHERE m.appropriation_id = a.id), '[]'::jsonb)) AS r
      FROM accounting.ps_appropriations a JOIN accounting.funds f ON f.id = a.fund_id JOIN accounting.accounts ac ON ac.id = a.account_id
      WHERE a.tenant_id = p_tenant AND a.fiscal_year = v_fy) q), '[]'::jsonb),
    -- Fund spending with no budget line this year (so nothing is hidden)
    'unbudgeted', coalesce((SELECT jsonb_agg(jsonb_build_object('fund', f.name, 'account', ac.code || ' ' || ac.name, 'spent', s.spent)) FROM (
        SELECT f2.id AS fund_id, l.account_id, sum(l.debit - l.credit) AS spent
        FROM accounting.journal_lines l JOIN accounting.journal_entries e ON e.id = l.entry_id
        JOIN accounting.funds f2 ON f2.cost_center_id = l.cost_center_id JOIN accounting.accounts a2 ON a2.id = l.account_id
        WHERE l.tenant_id = p_tenant AND a2.type = 'expense'
          AND e.entry_date >= accounting.ps_fy_start(p_tenant, v_fy) AND e.entry_date < (accounting.ps_fy_start(p_tenant, v_fy) + interval '1 year')::date
          AND NOT EXISTS (SELECT 1 FROM accounting.ps_appropriations x WHERE x.tenant_id = p_tenant AND x.fiscal_year = v_fy AND x.fund_id = f2.id AND x.account_id = l.account_id)
        GROUP BY 1, 2 HAVING sum(l.debit - l.credit) <> 0) s
      JOIN accounting.funds f ON f.id = s.fund_id JOIN accounting.accounts ac ON ac.id = s.account_id), '[]'::jsonb),
    'open_orders', coalesce((SELECT jsonb_agg(jsonb_build_object('id', po.id, 'po_number', po.po_number, 'status', po.status, 'order_date', po.order_date,
        'fund', f.name, 'account_id', x.account_id, 'amount', x.amount) ORDER BY po.order_date DESC)
      FROM accounting.purchase_orders po CROSS JOIN LATERAL accounting.ps_po_lines(po) x JOIN accounting.funds f ON f.id = x.fund_id
      WHERE po.tenant_id = p_tenant AND accounting.ps_fy(p_tenant, po.order_date) = v_fy
        AND (po.status IN ('pending', 'approved') OR (po.status = 'billed' AND EXISTS (SELECT 1 FROM accounting.bills b WHERE b.po_id = po.id AND b.status = 'draft')))), '[]'::jsonb),
    'recent_checks', coalesce((SELECT jsonb_agg(c ORDER BY c->>'checked_at' DESC) FROM (
      SELECT jsonb_build_object('source', k.source, 'ref', coalesce(po.po_number, aw.number), 'fund', f.name, 'amount', k.amount, 'available', k.available, 'result', k.result, 'checked_at', k.checked_at) c
      FROM accounting.ps_budget_checks k LEFT JOIN accounting.funds f ON f.id = k.fund_id
      LEFT JOIN accounting.purchase_orders po ON k.source = 'purchase_order' AND po.id = k.source_id
      LEFT JOIN accounting.ps_awards aw ON k.source = 'grant_payment' AND aw.id = k.source_id
      WHERE k.tenant_id = p_tenant ORDER BY k.checked_at DESC LIMIT 25) z), '[]'::jsonb));
END; $$;

-- p_data: {fiscal_year, fund_id, account_id, label, original}. One line per fund, account and year.
CREATE OR REPLACE FUNCTION accounting.ps_appropriation_save(p_tenant UUID, p_data JSONB)
RETURNS UUID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_id UUID := nullif(p_data->>'id', '')::uuid; v_amt NUMERIC := coalesce(nullif(p_data->>'original', '')::numeric, 0);
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF v_amt < 0 THEN RAISE EXCEPTION 'The budget can’t be below zero'; END IF;
  IF v_id IS NULL THEN
    IF NOT EXISTS (SELECT 1 FROM accounting.funds WHERE id = nullif(p_data->>'fund_id', '')::uuid AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Pick a fund'; END IF;
    IF NOT EXISTS (SELECT 1 FROM accounting.accounts WHERE id = nullif(p_data->>'account_id', '')::uuid AND tenant_id = p_tenant AND type IN ('expense', 'asset')) THEN
      RAISE EXCEPTION 'Pick a cost or asset account';
    END IF;
    IF EXISTS (SELECT 1 FROM accounting.ps_appropriations WHERE tenant_id = p_tenant AND fiscal_year = (p_data->>'fiscal_year')::int
               AND fund_id = (p_data->>'fund_id')::uuid AND account_id = (p_data->>'account_id')::uuid) THEN
      RAISE EXCEPTION 'This fund already has a budget for that account this year. Amend it instead.';
    END IF;
    INSERT INTO accounting.ps_appropriations (tenant_id, fiscal_year, fund_id, account_id, label, original, created_by)
    VALUES (p_tenant, (p_data->>'fiscal_year')::int, (p_data->>'fund_id')::uuid, (p_data->>'account_id')::uuid, nullif(trim(p_data->>'label'), ''), v_amt, auth.uid())
    RETURNING id INTO v_id;
  ELSE
    -- The adopted figure can only change while nothing is held or spent against it; after that, use an amendment
    UPDATE accounting.ps_appropriations a SET label = nullif(trim(p_data->>'label'), ''),
      original = CASE WHEN accounting.ps_committed(p_tenant, a.fiscal_year, a.fund_id, a.account_id) = 0
                       AND accounting.ps_spent(p_tenant, a.fiscal_year, a.fund_id, a.account_id) = 0 THEN v_amt ELSE a.original END
    WHERE id = v_id AND tenant_id = p_tenant;
    IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
  END IF;
  RETURN v_id;
END; $$;

-- Supplementary budget or cut, with a reason. A cut can't take the line below what is already held and spent.
CREATE OR REPLACE FUNCTION accounting.ps_appropriation_amend(p_tenant UUID, p_id UUID, p_change NUMERIC, p_reason TEXT)
RETURNS NUMERIC LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE a accounting.ps_appropriations; v_used NUMERIC;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF coalesce(p_change, 0) = 0 THEN RAISE EXCEPTION 'Enter the amount to add or take away'; END IF;
  IF coalesce(trim(p_reason), '') = '' THEN RAISE EXCEPTION 'Give a reason for the change'; END IF;
  PERFORM pg_advisory_xact_lock(hashtextextended(p_tenant::text, 19302));
  SELECT * INTO a FROM accounting.ps_appropriations WHERE id = p_id AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
  v_used := accounting.ps_committed(p_tenant, a.fiscal_year, a.fund_id, a.account_id) + accounting.ps_spent(p_tenant, a.fiscal_year, a.fund_id, a.account_id);
  IF a.original + a.amended + p_change < greatest(v_used, 0) THEN
    RAISE EXCEPTION 'That would take the budget below what is already committed and spent (%)', to_char(v_used, 'FM999G999G999G990D00');
  END IF;
  UPDATE accounting.ps_appropriations SET amended = amended + p_change WHERE id = p_id;
  INSERT INTO accounting.ps_amendments (tenant_id, appropriation_id, change, reason, made_by) VALUES (p_tenant, p_id, p_change, trim(p_reason), auth.uid());
  RETURN a.original + a.amended + p_change;
END; $$;

-- Lets the purchase order screen show what is left before the order is sent
CREATE OR REPLACE FUNCTION accounting.ps_available_for(p_tenant UUID, p_date DATE, p_cost_center UUID, p_account UUID)
RETURNS JSONB LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_fund UUID; v_fy INT := accounting.ps_fy(p_tenant, coalesce(p_date, current_date));
BEGIN
  PERFORM accounting.fund_require_read(p_tenant);
  SELECT id INTO v_fund FROM accounting.funds WHERE tenant_id = p_tenant AND cost_center_id = p_cost_center;
  IF v_fund IS NULL THEN RETURN NULL; END IF;
  RETURN jsonb_build_object('fiscal_year', v_fy, 'available', accounting.ps_available(p_tenant, v_fy, v_fund, p_account));
END; $$;

-- ------------------------------------------------------------------ permits and licences API
CREATE OR REPLACE FUNCTION accounting.ps_permits_list(p_tenant UUID)
RETURNS JSONB LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_days INT := coalesce((SELECT remind_days FROM accounting.ps_settings WHERE tenant_id = p_tenant), 30);
BEGIN
  PERFORM accounting.require_member(p_tenant);
  RETURN jsonb_build_object(
    'can_edit', accounting.ps_can_edit(p_tenant),
    'remind_days', v_days,
    'funds', coalesce((SELECT jsonb_agg(jsonb_build_object('id', id, 'name', name) ORDER BY name) FROM accounting.funds WHERE tenant_id = p_tenant AND is_active), '[]'::jsonb),
    'customers', coalesce((SELECT jsonb_agg(jsonb_build_object('id', id, 'name', name, 'email', email) ORDER BY name) FROM accounting.customers WHERE tenant_id = p_tenant AND is_active), '[]'::jsonb),
    'types', coalesce((SELECT jsonb_agg(to_jsonb(t) - 'tenant_id' ORDER BY t.name) FROM accounting.ps_permit_types t WHERE t.tenant_id = p_tenant), '[]'::jsonb),
    'permits', coalesce((SELECT jsonb_agg(jsonb_build_object('id', p.id, 'number', p.number, 'type_id', p.type_id, 'type', t.name, 'customer_id', p.customer_id,
        'applicant', c.name, 'email', c.email, 'site', p.site, 'details', p.details, 'status', CASE WHEN p.status = 'approved' AND p.expires_on < current_date THEN 'expired' ELSE p.status END,
        'applied_on', p.applied_on, 'decided_on', p.decided_on, 'decision_note', p.decision_note, 'starts_on', p.starts_on, 'expires_on', p.expires_on,
        'fee', p.fee, 'invoice_id', p.invoice_id, 'invoice_number', i.invoice_number, 'invoice_status', i.status, 'renewal_of', p.renewal_of, 'reminded_at', p.reminded_at,
        'due_for_renewal', p.status = 'approved' AND p.expires_on IS NOT NULL AND p.expires_on <= current_date + v_days)
      ORDER BY p.created_at DESC)
      FROM accounting.ps_permits p JOIN accounting.ps_permit_types t ON t.id = p.type_id JOIN accounting.customers c ON c.id = p.customer_id
      LEFT JOIN accounting.invoices i ON i.id = p.invoice_id WHERE p.tenant_id = p_tenant), '[]'::jsonb));
END; $$;

CREATE OR REPLACE FUNCTION accounting.ps_permit_type_save(p_tenant UUID, p_data JSONB)
RETURNS UUID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_id UUID := nullif(p_data->>'id', '')::uuid; v_fund UUID := nullif(p_data->>'fund_id', '')::uuid;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF coalesce(trim(p_data->>'name'), '') = '' THEN RAISE EXCEPTION 'Give the permit type a name'; END IF;
  IF coalesce(nullif(p_data->>'fee', '')::numeric, 0) < 0 OR coalesce(nullif(p_data->>'renewal_fee', '')::numeric, 0) < 0 THEN RAISE EXCEPTION 'Fees can’t be below zero'; END IF;
  IF v_fund IS NOT NULL AND NOT EXISTS (SELECT 1 FROM accounting.funds WHERE id = v_fund AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Pick a fund'; END IF;
  IF v_id IS NULL THEN
    INSERT INTO accounting.ps_permit_types (tenant_id, name, fee, renewal_fee, valid_months, fund_id, conditions)
    VALUES (p_tenant, trim(p_data->>'name'), coalesce(nullif(p_data->>'fee', '')::numeric, 0), nullif(p_data->>'renewal_fee', '')::numeric,
      nullif(p_data->>'valid_months', '')::int, v_fund, nullif(trim(p_data->>'conditions'), '')) RETURNING id INTO v_id;
  ELSE
    UPDATE accounting.ps_permit_types SET name = trim(p_data->>'name'), fee = coalesce(nullif(p_data->>'fee', '')::numeric, 0),
      renewal_fee = nullif(p_data->>'renewal_fee', '')::numeric, valid_months = nullif(p_data->>'valid_months', '')::int, fund_id = v_fund,
      conditions = nullif(trim(p_data->>'conditions'), ''), is_active = coalesce((p_data->>'is_active')::boolean, is_active)
    WHERE id = v_id AND tenant_id = p_tenant;
    IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
  END IF;
  RETURN v_id;
END; $$;

-- Raises the fee invoice for a permit (to the applicant, income on the type's fund). Used on apply and on renew.
CREATE OR REPLACE FUNCTION accounting.ps_permit_invoice(p_tenant UUID, p_permit UUID)
RETURNS UUID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE p accounting.ps_permits; t accounting.ps_permit_types; v_cc UUID; v_inv UUID;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  SELECT * INTO p FROM accounting.ps_permits WHERE id = p_permit AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
  IF p.invoice_id IS NOT NULL THEN RAISE EXCEPTION 'The fee for this permit is already invoiced'; END IF;
  IF p.fee <= 0 THEN RAISE EXCEPTION 'This permit has no fee to invoice'; END IF;
  SELECT * INTO t FROM accounting.ps_permit_types WHERE id = p.type_id;
  SELECT cost_center_id INTO v_cc FROM accounting.funds WHERE id = t.fund_id;
  v_inv := accounting.issue_invoice_from_lines(p_tenant, p.customer_id, current_date, current_date + 14, NULL, NULL, v_cc,
    jsonb_build_array(jsonb_build_object('description', left(format('%s fee, %s%s', t.name, p.number, coalesce(', ' || p.site, '')), 500), 'quantity', 1, 'unit_price', p.fee)),
    left(format('%s %s', t.name, p.number), 500), true);
  UPDATE accounting.ps_permits SET invoice_id = v_inv WHERE id = p.id;
  RETURN v_inv;
END; $$;

-- p_data: {type_id, customer_id, site, details, applied_on, invoice (bool, default true)}
CREATE OR REPLACE FUNCTION accounting.ps_permit_apply(p_tenant UUID, p_data JSONB)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE t accounting.ps_permit_types; v_id UUID; v_no TEXT; v_inv UUID;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  SELECT * INTO t FROM accounting.ps_permit_types WHERE id = nullif(p_data->>'type_id', '')::uuid AND tenant_id = p_tenant AND is_active;
  IF NOT FOUND THEN RAISE EXCEPTION 'Pick a permit type'; END IF;
  IF NOT EXISTS (SELECT 1 FROM accounting.customers WHERE id = nullif(p_data->>'customer_id', '')::uuid AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Pick the applicant'; END IF;
  PERFORM pg_advisory_xact_lock(hashtextextended(p_tenant::text, 19303));
  v_no := 'PMT-' || lpad(((SELECT count(*) FROM accounting.ps_permits WHERE tenant_id = p_tenant) + 1)::text, 5, '0');
  INSERT INTO accounting.ps_permits (tenant_id, number, type_id, customer_id, site, details, applied_on, fee, created_by)
  VALUES (p_tenant, v_no, t.id, (p_data->>'customer_id')::uuid, nullif(trim(p_data->>'site'), ''), nullif(trim(p_data->>'details'), ''),
    coalesce(nullif(p_data->>'applied_on', '')::date, current_date), t.fee, auth.uid()) RETURNING id INTO v_id;
  IF t.fee > 0 AND coalesce((p_data->>'invoice')::boolean, true) AND accounting.ps_can_edit(p_tenant) THEN
    v_inv := accounting.ps_permit_invoice(p_tenant, v_id);
  END IF;
  RETURN jsonb_build_object('id', v_id, 'number', v_no, 'invoice_id', v_inv);
END; $$;

-- Approve (sets start and expiry from the type) or reject, or revoke an approved one
CREATE OR REPLACE FUNCTION accounting.ps_permit_decide(p_tenant UUID, p_permit UUID, p_decision TEXT, p_note TEXT DEFAULT NULL, p_starts DATE DEFAULT NULL)
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE p accounting.ps_permits; t accounting.ps_permit_types; v_start DATE := coalesce(p_starts, current_date);
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  SELECT * INTO p FROM accounting.ps_permits WHERE id = p_permit AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
  SELECT * INTO t FROM accounting.ps_permit_types WHERE id = p.type_id;
  IF p_decision = 'approve' THEN
    IF p.status <> 'applied' THEN RAISE EXCEPTION 'Only new applications can be approved'; END IF;
    UPDATE accounting.ps_permits SET status = 'approved', decided_on = current_date, decided_by = auth.uid(), decision_note = nullif(trim(p_note), ''),
      starts_on = v_start, expires_on = CASE WHEN t.valid_months IS NULL THEN NULL ELSE (v_start + make_interval(months => t.valid_months) - interval '1 day')::date END
    WHERE id = p.id;
  ELSIF p_decision = 'reject' THEN
    IF p.status <> 'applied' THEN RAISE EXCEPTION 'Only new applications can be rejected'; END IF;
    IF coalesce(trim(p_note), '') = '' THEN RAISE EXCEPTION 'Give a reason for the refusal'; END IF;
    UPDATE accounting.ps_permits SET status = 'rejected', decided_on = current_date, decided_by = auth.uid(), decision_note = trim(p_note) WHERE id = p.id;
  ELSIF p_decision = 'revoke' THEN
    IF p.status <> 'approved' THEN RAISE EXCEPTION 'Only approved permits can be revoked'; END IF;
    IF coalesce(trim(p_note), '') = '' THEN RAISE EXCEPTION 'Give a reason for revoking it'; END IF;
    UPDATE accounting.ps_permits SET status = 'revoked', decision_note = trim(p_note), decided_by = auth.uid() WHERE id = p.id;
  ELSE
    RAISE EXCEPTION 'Pick approve, reject or revoke';
  END IF;
END; $$;

-- Renewal: a new permit for the next period, starting the day after the old one ends, with the renewal fee invoiced
CREATE OR REPLACE FUNCTION accounting.ps_permit_renew(p_tenant UUID, p_permit UUID)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE p accounting.ps_permits; t accounting.ps_permit_types; v_id UUID; v_no TEXT; v_start DATE; v_inv UUID; v_fee NUMERIC;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  SELECT * INTO p FROM accounting.ps_permits WHERE id = p_permit AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
  IF p.status NOT IN ('approved', 'expired') OR p.expires_on IS NULL THEN RAISE EXCEPTION 'Only approved permits with an expiry date can be renewed'; END IF;
  SELECT * INTO t FROM accounting.ps_permit_types WHERE id = p.type_id;
  v_start := greatest(p.expires_on + 1, current_date);
  v_fee := coalesce(t.renewal_fee, t.fee);
  PERFORM pg_advisory_xact_lock(hashtextextended(p_tenant::text, 19303));
  v_no := 'PMT-' || lpad(((SELECT count(*) FROM accounting.ps_permits WHERE tenant_id = p_tenant) + 1)::text, 5, '0');
  INSERT INTO accounting.ps_permits (tenant_id, number, type_id, customer_id, site, details, status, applied_on, decided_on, decided_by, starts_on, expires_on, fee, renewal_of, created_by)
  VALUES (p_tenant, v_no, p.type_id, p.customer_id, p.site, p.details, 'approved', current_date, current_date, auth.uid(), v_start,
    CASE WHEN t.valid_months IS NULL THEN NULL ELSE (v_start + make_interval(months => t.valid_months) - interval '1 day')::date END, v_fee, p.id, auth.uid())
  RETURNING id INTO v_id;
  UPDATE accounting.ps_permits SET status = 'renewed' WHERE id = p.id;
  IF v_fee > 0 THEN v_inv := accounting.ps_permit_invoice(p_tenant, v_id); END IF;
  RETURN jsonb_build_object('id', v_id, 'number', v_no, 'invoice_id', v_inv, 'expires_on', (SELECT expires_on FROM accounting.ps_permits WHERE id = v_id));
END; $$;

-- Marks reminders as sent (the screen opens an email to the holder); returns how many were marked
CREATE OR REPLACE FUNCTION accounting.ps_permit_mark_reminded(p_tenant UUID, p_ids UUID[])
RETURNS INT LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE n INT;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  UPDATE accounting.ps_permits SET reminded_at = now() WHERE tenant_id = p_tenant AND id = ANY(p_ids) AND status = 'approved';
  GET DIAGNOSTICS n = ROW_COUNT;
  RETURN n;
END; $$;

-- ------------------------------------------------------------------ grants we award
CREATE OR REPLACE FUNCTION accounting.ps_awards_list(p_tenant UUID)
RETURNS JSONB LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM accounting.fund_require_read(p_tenant);
  RETURN jsonb_build_object(
    'can_edit', accounting.ps_can_edit(p_tenant),
    'public_token', (SELECT public_token FROM accounting.ps_settings WHERE tenant_id = p_tenant),
    'public_title', (SELECT public_title FROM accounting.ps_settings WHERE tenant_id = p_tenant),
    'funds', coalesce((SELECT jsonb_agg(jsonb_build_object('id', id, 'name', name) ORDER BY name) FROM accounting.funds WHERE tenant_id = p_tenant AND is_active), '[]'::jsonb),
    'accounts', coalesce((SELECT jsonb_agg(jsonb_build_object('id', id, 'code', code, 'name', name) ORDER BY code) FROM accounting.accounts WHERE tenant_id = p_tenant AND is_active AND type = 'expense'), '[]'::jsonb),
    'banks', coalesce((SELECT jsonb_agg(jsonb_build_object('id', id, 'code', code, 'name', name) ORDER BY code) FROM accounting.accounts WHERE tenant_id = p_tenant AND is_active AND is_cash), '[]'::jsonb),
    'awards', coalesce((SELECT jsonb_agg(jsonb_build_object('id', a.id, 'number', a.number, 'recipient', a.recipient, 'recipient_kind', a.recipient_kind, 'programme', a.programme,
        'purpose', a.purpose, 'fund_id', a.fund_id, 'fund', f.name, 'account_id', a.account_id, 'account', ac.code || ' ' || ac.name, 'amount', a.amount,
        'awarded_on', a.awarded_on, 'status', a.status, 'is_public', a.is_public, 'notes', a.notes,
        'paid', (SELECT coalesce(sum(amount), 0) FROM accounting.ps_award_payments x WHERE x.award_id = a.id),
        'payments', coalesce((SELECT jsonb_agg(jsonb_build_object('paid_on', x.paid_on, 'amount', x.amount, 'reference', x.reference, 'entry_id', x.entry_id) ORDER BY x.paid_on) FROM accounting.ps_award_payments x WHERE x.award_id = a.id), '[]'::jsonb))
      ORDER BY a.awarded_on DESC, a.number DESC)
      FROM accounting.ps_awards a JOIN accounting.funds f ON f.id = a.fund_id JOIN accounting.accounts ac ON ac.id = a.account_id WHERE a.tenant_id = p_tenant), '[]'::jsonb));
END; $$;

CREATE OR REPLACE FUNCTION accounting.ps_award_save(p_tenant UUID, p_data JSONB)
RETURNS UUID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_id UUID := nullif(p_data->>'id', '')::uuid; v_no TEXT; v_paid NUMERIC;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF coalesce(trim(p_data->>'recipient'), '') = '' THEN RAISE EXCEPTION 'Who receives the grant?'; END IF;
  IF coalesce(trim(p_data->>'purpose'), '') = '' THEN RAISE EXCEPTION 'Say what the grant is for'; END IF;
  IF coalesce(nullif(p_data->>'amount', '')::numeric, 0) <= 0 THEN RAISE EXCEPTION 'Enter the amount awarded'; END IF;
  IF NOT EXISTS (SELECT 1 FROM accounting.funds WHERE id = nullif(p_data->>'fund_id', '')::uuid AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Pick the fund it is paid from'; END IF;
  IF NOT EXISTS (SELECT 1 FROM accounting.accounts WHERE id = nullif(p_data->>'account_id', '')::uuid AND tenant_id = p_tenant AND type = 'expense') THEN RAISE EXCEPTION 'Pick a cost account'; END IF;
  IF v_id IS NULL THEN
    PERFORM pg_advisory_xact_lock(hashtextextended(p_tenant::text, 19304));
    v_no := 'GA-' || lpad(((SELECT count(*) FROM accounting.ps_awards WHERE tenant_id = p_tenant) + 1)::text, 5, '0');
    INSERT INTO accounting.ps_awards (tenant_id, number, recipient, recipient_kind, programme, purpose, fund_id, account_id, amount, awarded_on, is_public, notes, created_by)
    VALUES (p_tenant, v_no, trim(p_data->>'recipient'), coalesce(nullif(p_data->>'recipient_kind', ''), 'organisation'), nullif(trim(p_data->>'programme'), ''),
      trim(p_data->>'purpose'), (p_data->>'fund_id')::uuid, (p_data->>'account_id')::uuid, (p_data->>'amount')::numeric,
      coalesce(nullif(p_data->>'awarded_on', '')::date, current_date), coalesce((p_data->>'is_public')::boolean, true), nullif(trim(p_data->>'notes'), ''), auth.uid())
    RETURNING id INTO v_id;
  ELSE
    SELECT coalesce(sum(amount), 0) INTO v_paid FROM accounting.ps_award_payments WHERE award_id = v_id;
    IF (p_data->>'amount')::numeric < v_paid THEN RAISE EXCEPTION 'The award can’t be less than what is already paid'; END IF;
    IF p_data->>'status' = 'cancelled' AND v_paid > 0 THEN RAISE EXCEPTION 'Part of this grant is already paid, so it can’t be cancelled'; END IF;
    UPDATE accounting.ps_awards SET recipient = trim(p_data->>'recipient'), recipient_kind = coalesce(nullif(p_data->>'recipient_kind', ''), recipient_kind),
      programme = nullif(trim(p_data->>'programme'), ''), purpose = trim(p_data->>'purpose'),
      fund_id = CASE WHEN v_paid = 0 THEN (p_data->>'fund_id')::uuid ELSE fund_id END,
      account_id = CASE WHEN v_paid = 0 THEN (p_data->>'account_id')::uuid ELSE account_id END,
      amount = (p_data->>'amount')::numeric, awarded_on = coalesce(nullif(p_data->>'awarded_on', '')::date, awarded_on),
      is_public = coalesce((p_data->>'is_public')::boolean, is_public), notes = nullif(trim(p_data->>'notes'), ''),
      status = CASE WHEN p_data->>'status' = 'cancelled' THEN 'cancelled'
                    WHEN v_paid >= (p_data->>'amount')::numeric THEN 'paid' ELSE 'awarded' END
    WHERE id = v_id AND tenant_id = p_tenant;
    IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
  END IF;
  RETURN v_id;
END; $$;

-- Pays (part of) an award: checks the budget, then posts Dr grant cost (on the fund) / Cr bank
CREATE OR REPLACE FUNCTION accounting.ps_award_pay(p_tenant UUID, p_award UUID, p_amount NUMERIC, p_bank UUID, p_date DATE, p_reference TEXT)
RETURNS UUID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE a accounting.ps_awards; v_cc UUID; v_paid NUMERIC; v_entry UUID; v_date DATE := coalesce(p_date, current_date);
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  SELECT * INTO a FROM accounting.ps_awards WHERE id = p_award AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
  IF a.status = 'cancelled' THEN RAISE EXCEPTION 'This grant was cancelled'; END IF;
  IF coalesce(p_amount, 0) <= 0 THEN RAISE EXCEPTION 'Enter the amount to pay'; END IF;
  SELECT coalesce(sum(amount), 0) INTO v_paid FROM accounting.ps_award_payments WHERE award_id = a.id;
  IF v_paid + p_amount > a.amount THEN RAISE EXCEPTION 'That pays more than was awarded (% left to pay)', to_char(a.amount - v_paid, 'FM999G999G999G990D00'); END IF;
  IF NOT EXISTS (SELECT 1 FROM accounting.accounts WHERE id = p_bank AND tenant_id = p_tenant AND is_cash AND is_active) THEN RAISE EXCEPTION 'Pick the bank account it is paid from'; END IF;
  PERFORM accounting.ps_check(p_tenant, 'grant_payment', a.id, accounting.ps_fy(p_tenant, v_date), a.fund_id, a.account_id, p_amount);
  SELECT cost_center_id INTO v_cc FROM accounting.funds WHERE id = a.fund_id;
  v_entry := accounting.insert_entry(p_tenant, v_date, left(format('Grant %s to %s', a.number, a.recipient), 500), 'manual', NULL, NULL,
    jsonb_build_array(
      jsonb_build_object('account_id', a.account_id, 'debit', p_amount, 'credit', 0, 'cost_center_id', v_cc),
      jsonb_build_object('account_id', p_bank, 'debit', 0, 'credit', p_amount)));
  INSERT INTO accounting.ps_award_payments (tenant_id, award_id, paid_on, amount, bank_account_id, reference, entry_id, paid_by)
  VALUES (p_tenant, a.id, v_date, p_amount, p_bank, nullif(trim(p_reference), ''), v_entry, auth.uid());
  UPDATE accounting.ps_awards SET status = CASE WHEN v_paid + p_amount >= amount THEN 'paid' ELSE 'awarded' END WHERE id = a.id;
  RETURN v_entry;
END; $$;

-- Public register (no sign-in). The link is the key; only awards marked public are shown.
-- Individuals are shown as "Individual recipient" to protect their privacy.
CREATE OR REPLACE FUNCTION accounting.ps_public_grants(p_token TEXT)
RETURNS JSONB LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE s accounting.ps_settings;
BEGIN
  IF p_token IS NULL OR length(p_token) < 40 THEN RAISE EXCEPTION 'This link isn’t valid'; END IF;
  SELECT * INTO s FROM accounting.ps_settings WHERE public_token = p_token;
  IF NOT FOUND THEN RAISE EXCEPTION 'This register isn’t published'; END IF;
  RETURN jsonb_build_object(
    'organisation', (SELECT name FROM public.tenants WHERE id = s.tenant_id),
    'title', coalesce(s.public_title, 'Grants register'),
    'currency', accounting.base_currency(s.tenant_id),
    'awards', coalesce((SELECT jsonb_agg(jsonb_build_object('number', a.number,
        'recipient', CASE WHEN a.recipient_kind = 'individual' THEN 'Individual recipient' ELSE a.recipient END,
        'programme', a.programme, 'purpose', a.purpose, 'fund', f.name, 'amount', a.amount, 'awarded_on', a.awarded_on,
        'paid', (SELECT coalesce(sum(amount), 0) FROM accounting.ps_award_payments x WHERE x.award_id = a.id), 'status', a.status)
      ORDER BY a.awarded_on DESC, a.number DESC)
      FROM accounting.ps_awards a JOIN accounting.funds f ON f.id = a.fund_id
      WHERE a.tenant_id = s.tenant_id AND a.is_public AND a.status <> 'cancelled'), '[]'::jsonb));
END; $$;

-- ------------------------------------------------------------------ grants
DO $$ DECLARE f TEXT; BEGIN
  FOREACH f IN ARRAY ARRAY[
    'ps_fy(uuid,date)', 'ps_fy_start(uuid,integer)', 'ps_can_edit(uuid)', 'ps_po_lines(accounting.purchase_orders)',
    'ps_committed(uuid,integer,uuid,uuid,uuid)', 'ps_spent(uuid,integer,uuid,uuid)', 'ps_available(uuid,integer,uuid,uuid,uuid)',
    'ps_check(uuid,text,uuid,integer,uuid,uuid,numeric,uuid)', 'ps_po_commit()'] LOOP
    EXECUTE format('REVOKE ALL ON FUNCTION accounting.%s FROM PUBLIC, anon, authenticated', f);
  END LOOP;
  FOREACH f IN ARRAY ARRAY[
    'ps_settings_save(uuid,jsonb)', 'ps_budget_report(uuid,integer)', 'ps_appropriation_save(uuid,jsonb)', 'ps_appropriation_amend(uuid,uuid,numeric,text)',
    'ps_available_for(uuid,date,uuid,uuid)', 'ps_permits_list(uuid)', 'ps_permit_type_save(uuid,jsonb)', 'ps_permit_apply(uuid,jsonb)',
    'ps_permit_decide(uuid,uuid,text,text,date)', 'ps_permit_renew(uuid,uuid)', 'ps_permit_mark_reminded(uuid,uuid[])',
    'ps_awards_list(uuid)', 'ps_award_save(uuid,jsonb)', 'ps_award_pay(uuid,uuid,numeric,uuid,date,text)', 'ps_permit_invoice(uuid,uuid)'] LOOP
    EXECUTE format('REVOKE ALL ON FUNCTION accounting.%s FROM PUBLIC, anon', f);
    EXECUTE format('GRANT EXECUTE ON FUNCTION accounting.%s TO authenticated', f);
  END LOOP;
END $$;
REVOKE ALL ON FUNCTION accounting.ps_public_grants(text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION accounting.ps_public_grants(text) TO anon, authenticated;

NOTIFY pgrst, 'reload schema';
