-- 849: Zakat calculation in Accounting (/saas/accounting/zakat). Round 5 item 10 (was 834 in the brief).
-- An estimate from the ledger, never religious or tax advice. Managers only (owners, admins, or anyone the Access Brain
-- allows accounting.manage; a deny always wins).
-- * Methods are data, not code (accounting.zakat_methods.config): the lines of the zakat base, the rates for a Hijri and
--   a Gregorian year, the year lengths, a floor line, a nisab option, an ownership share option and the starter mapping
--   rules. Two built in:
--   - sa_zatca_company: the Saudi zakat base method for companies. Equity plus long-term liabilities and provisions,
--     plus adjusted net profit, less net fixed assets and long-term investments. The base is never lower than the
--     adjusted net profit. 2.5% for a Hijri year, 2.5775% for a 365-day Gregorian year, pro rata for other lengths.
--     Only the Saudi and GCC owned share pays zakat (the foreign share pays income tax).
--   - net_current_assets: zakatable current assets less current liabilities due, with an optional nisab. For companies
--     elsewhere and voluntary corporate zakat in Pakistan.
-- * Mapping: each ledger account goes to a base line as add, deduct or ignore. Unsaved accounts use the method's starter
--   rules (by account type and name), so the mapping is always complete and the user edits only what is wrong.
-- * Calculation: balances from accounting.trial_balance at the period end (and the day before the start, to get the
--   period's profit and profits of earlier periods not yet closed to retained earnings). Every line keeps its source
--   accounts. Manual adjustments need a reason. Each run of a period is a new version; drafts can be refreshed.
-- * Status: draft -> final -> filed (filing date and reference). One final version per period. Final can be reopened
--   while no journal is posted.
-- * Optional accrual: Dr zakat expense / Cr zakat payable on the period end through accounting.insert_entry, the posting
--   core behind the journal RPC accounting.create_journal_entry (source 'zakat', linked to the calculation), and a
--   reversal through accounting.reverse_entry.

-- ============================================================ tables
CREATE TABLE accounting.zakat_methods (
  code TEXT PRIMARY KEY CHECK (code ~ '^[a-z][a-z0-9_]{1,40}$'),
  name TEXT NOT NULL,
  country TEXT,
  summary TEXT NOT NULL DEFAULT '',
  config JSONB NOT NULL,
  sort SMALLINT NOT NULL DEFAULT 0,
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE TABLE accounting.zakat_settings (
  tenant_id UUID PRIMARY KEY REFERENCES public.tenants(id) ON DELETE CASCADE,
  method_code TEXT NOT NULL REFERENCES accounting.zakat_methods(code),
  period_basis TEXT NOT NULL DEFAULT 'gregorian' CHECK (period_basis IN ('gregorian', 'hijri')),
  expense_account_id UUID REFERENCES accounting.accounts(id) ON DELETE SET NULL,
  payable_account_id UUID REFERENCES accounting.accounts(id) ON DELETE SET NULL,
  updated_by UUID REFERENCES auth.users(id) ON DELETE SET NULL,
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE TABLE accounting.zakat_account_map (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  method_code TEXT NOT NULL REFERENCES accounting.zakat_methods(code) ON DELETE CASCADE,
  account_id UUID NOT NULL REFERENCES accounting.accounts(id) ON DELETE CASCADE,
  line_key TEXT,
  treatment TEXT NOT NULL CHECK (treatment IN ('add', 'deduct', 'ignore')),
  updated_by UUID REFERENCES auth.users(id) ON DELETE SET NULL,
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (tenant_id, method_code, account_id),
  CHECK ((treatment = 'ignore' AND line_key IS NULL) OR (treatment <> 'ignore' AND line_key IS NOT NULL))
);
CREATE INDEX zakat_account_map_account ON accounting.zakat_account_map (account_id);

CREATE TABLE accounting.zakat_calcs (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  period_start DATE NOT NULL,
  period_end DATE NOT NULL,
  period_basis TEXT NOT NULL CHECK (period_basis IN ('gregorian', 'hijri')),
  hijri_label TEXT NOT NULL DEFAULT '' CHECK (length(hijri_label) <= 40),
  version INT NOT NULL CHECK (version > 0),
  status TEXT NOT NULL DEFAULT 'draft' CHECK (status IN ('draft', 'final', 'filed')),
  method_code TEXT NOT NULL REFERENCES accounting.zakat_methods(code),
  method_name TEXT NOT NULL,
  config JSONB NOT NULL,
  lines JSONB NOT NULL DEFAULT '[]',
  ledger_base NUMERIC(18,2) NOT NULL DEFAULT 0,
  adjustments_total NUMERIC(18,2) NOT NULL DEFAULT 0,
  base_before_floor NUMERIC(18,2) NOT NULL DEFAULT 0,
  floor_amount NUMERIC(18,2),
  floor_applied BOOLEAN NOT NULL DEFAULT false,
  zakat_base NUMERIC(18,2) NOT NULL DEFAULT 0,
  days INT NOT NULL DEFAULT 0,
  rate NUMERIC(10,6) NOT NULL DEFAULT 0,
  nisab NUMERIC(18,2) CHECK (nisab IS NULL OR nisab >= 0),
  below_nisab BOOLEAN NOT NULL DEFAULT false,
  share_pct NUMERIC(7,4) NOT NULL DEFAULT 100 CHECK (share_pct BETWEEN 0 AND 100),
  zakat_on_base NUMERIC(18,2) NOT NULL DEFAULT 0,
  zakat_share NUMERIC(18,2) NOT NULL DEFAULT 0,
  credits NUMERIC(18,2) NOT NULL DEFAULT 0 CHECK (credits >= 0),
  credits_note TEXT NOT NULL DEFAULT '' CHECK (length(credits_note) <= 500),
  zakat_due NUMERIC(18,2) NOT NULL DEFAULT 0,
  currency TEXT,
  note TEXT NOT NULL DEFAULT '' CHECK (length(note) <= 2000),
  filed_on DATE,
  filing_reference TEXT CHECK (filing_reference IS NULL OR length(filing_reference) BETWEEN 1 AND 120),
  entry_id UUID REFERENCES accounting.journal_entries(id) ON DELETE SET NULL,
  posted_at TIMESTAMPTZ,
  calculated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  created_by UUID REFERENCES auth.users(id) ON DELETE SET NULL,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_by UUID REFERENCES auth.users(id) ON DELETE SET NULL,
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  finalised_by UUID REFERENCES auth.users(id) ON DELETE SET NULL,
  finalised_at TIMESTAMPTZ,
  UNIQUE (tenant_id, period_start, period_end, version),
  CHECK (period_end >= period_start),
  CHECK (status <> 'filed' OR (filed_on IS NOT NULL AND filing_reference IS NOT NULL))
);
CREATE UNIQUE INDEX zakat_calcs_one_final ON accounting.zakat_calcs (tenant_id, period_start, period_end) WHERE status = 'final';
CREATE INDEX zakat_calcs_tenant ON accounting.zakat_calcs (tenant_id, period_end DESC);

CREATE TABLE accounting.zakat_adjustments (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  calc_id UUID NOT NULL REFERENCES accounting.zakat_calcs(id) ON DELETE CASCADE,
  line_key TEXT NOT NULL,
  reason TEXT NOT NULL CHECK (length(btrim(reason)) BETWEEN 3 AND 500),
  amount NUMERIC(18,2) NOT NULL CHECK (amount <> 0),
  created_by UUID REFERENCES auth.users(id) ON DELETE SET NULL,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX zakat_adjustments_calc ON accounting.zakat_adjustments (calc_id);

-- ============================================================ methods (data)
-- Starter rules: first match wins. "types" are ledger account types, "match" a case-insensitive regex on "code name".
INSERT INTO accounting.zakat_methods (code, name, country, summary, sort, config) VALUES
('sa_zatca_company', 'Saudi Arabia: zakat base method for companies (ZATCA)', 'SA',
 'Equity, long-term liabilities, provisions and adjusted net profit, less net fixed assets and long-term investments. The base is never lower than the adjusted net profit. 2.5% for a Hijri year, 2.5775% for a Gregorian year.', 1,
 '{
  "rates": {"hijri": 2.5, "gregorian": 2.5775},
  "year_days": {"hijri": 354, "gregorian": 365},
  "floor_line": "net_profit",
  "prior_earnings_line": "equity",
  "ownership_share": true,
  "nisab": false,
  "lines": [
    {"key": "equity", "label": "Capital, reserves and retained earnings", "treatment": "add",
     "help": "Equity at the period end, plus profit of earlier periods not yet closed to retained earnings. This period''s profit has its own line."},
    {"key": "net_profit", "label": "Adjusted net profit for the period", "treatment": "add",
     "help": "Revenue less expenses in the period, before zakat and income tax. Add back provisions charged and other expenses the zakat rules do not allow."},
    {"key": "long_term_liabilities", "label": "Long-term loans and liabilities", "treatment": "add",
     "help": "Loans and other amounts due after more than twelve months. Your adviser may limit this to the part that funds deducted assets."},
    {"key": "provisions", "label": "Provisions", "treatment": "add",
     "help": "Provisions at the period end, such as end-of-service benefits."},
    {"key": "fixed_assets", "label": "Net fixed assets", "treatment": "deduct",
     "help": "Property, plant and equipment and intangible assets, net of depreciation."},
    {"key": "long_term_investments", "label": "Long-term investments", "treatment": "deduct",
     "help": "Long-term investments in companies that pay their own zakat in Saudi Arabia."}
  ],
  "starter": [
    {"types": ["asset", "liability", "expense", "revenue", "equity"], "match": "zakat|income tax|deferred tax", "line": null, "treatment": "ignore"},
    {"types": ["asset"], "match": "goodwill", "line": null, "treatment": "ignore"},
    {"types": ["asset"], "match": "fixed asset|property|plant|equipment|depreciation|vehicle|furniture|fixture|building|land|machinery|right[- ]of[- ]use|intangible|software|capital work", "line": "fixed_assets", "treatment": "deduct"},
    {"types": ["asset"], "match": "long[- ]term invest|investments? in |associate|subsidiar|joint venture", "line": "long_term_investments", "treatment": "deduct"},
    {"types": ["asset"], "match": null, "line": null, "treatment": "ignore"},
    {"types": ["liability"], "match": "provision|end[- ]of[- ]service|gratuity", "line": "provisions", "treatment": "add"},
    {"types": ["liability"], "match": "long[- ]term|non[- ]current", "line": "long_term_liabilities", "treatment": "add"},
    {"types": ["liability"], "match": "short[- ]term", "line": null, "treatment": "ignore"},
    {"types": ["liability"], "match": "term loan", "line": "long_term_liabilities", "treatment": "add"},
    {"types": ["liability"], "match": null, "line": null, "treatment": "ignore"},
    {"types": ["equity"], "match": null, "line": "equity", "treatment": "add"},
    {"types": ["revenue"], "match": null, "line": "net_profit", "treatment": "add"},
    {"types": ["expense"], "match": null, "line": "net_profit", "treatment": "deduct"}
  ],
  "notes": [
    "ZATCA rules list many more additions and deductions than this screen. Treat the result as a starting point for your zakat adviser.",
    "If the base works out lower than the adjusted net profit, zakat is charged on the adjusted net profit.",
    "Where part of the company is owned by non-Saudi and non-GCC shareholders, only the Saudi and GCC share pays zakat; the rest pays income tax."
  ]
 }'::jsonb),
('net_current_assets', 'Net current assets (simple method)', NULL,
 'Zakatable current assets less current liabilities due, at 2.5% for a Hijri year or 2.5775% for a Gregorian year. Nothing is due if the result is below the nisab. Suits companies outside Saudi Arabia and voluntary corporate zakat in Pakistan.', 2,
 '{
  "rates": {"hijri": 2.5, "gregorian": 2.5775},
  "year_days": {"hijri": 354, "gregorian": 365},
  "floor_line": null,
  "prior_earnings_line": null,
  "ownership_share": false,
  "nisab": true,
  "lines": [
    {"key": "current_assets", "label": "Zakatable current assets", "treatment": "add",
     "help": "Cash, bank, receivables you expect to collect, stock held for sale and short-term investments."},
    {"key": "current_liabilities", "label": "Current liabilities due", "treatment": "deduct",
     "help": "Amounts owed and due within the next twelve months."}
  ],
  "starter": [
    {"types": ["asset", "liability"], "match": "zakat|deferred tax", "line": null, "treatment": "ignore"},
    {"types": ["asset"], "match": "fixed asset|property|plant|equipment|depreciation|vehicle|furniture|fixture|building|land|machinery|right[- ]of[- ]use|intangible|software|goodwill|capital work|long[- ]term|non[- ]current|investments? in |associate|subsidiar|joint venture", "line": null, "treatment": "ignore"},
    {"types": ["asset"], "match": null, "line": "current_assets", "treatment": "add"},
    {"types": ["liability"], "match": "long[- ]term|non[- ]current|end[- ]of[- ]service|gratuity", "line": null, "treatment": "ignore"},
    {"types": ["liability"], "match": "short[- ]term", "line": "current_liabilities", "treatment": "deduct"},
    {"types": ["liability"], "match": "term loan", "line": null, "treatment": "ignore"},
    {"types": ["liability"], "match": null, "line": "current_liabilities", "treatment": "deduct"},
    {"types": ["equity", "revenue", "expense"], "match": null, "line": null, "treatment": "ignore"}
  ],
  "notes": [
    "The nisab is the value of 85 grams of gold (some use 595 grams of silver) on the day zakat is due. Enter it in your base currency.",
    "Pakistan: banks deduct compulsory zakat on the first day of Ramadan from certain savings and deposit accounts of Muslim individuals, unless an exemption declaration is filed. Companies usually pay zakat voluntarily. If zakat was already deducted at source, enter it as already paid so it is not counted twice.",
    "Only the part of long-term debt due in the next twelve months is usually deducted. Move it to the current liabilities line with an adjustment if needed."
  ]
 }'::jsonb);

-- ============================================================ who manages
-- Owners, admins, or anyone the Access Brain allows accounting.manage (and never someone it denies)
CREATE FUNCTION accounting.zakat_manager(p_tenant UUID)
RETURNS BOOLEAN
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = ''
AS $$
  SELECT EXISTS (SELECT 1 FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = auth.uid())
    AND access.gate(p_tenant, 'accounting.manage') <> 'deny'
    AND (accounting.fin_is_manager(p_tenant) OR access.gate(p_tenant, 'accounting.manage') = 'allow');
$$;

CREATE FUNCTION accounting.zakat_require(p_tenant UUID)
RETURNS VOID
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  IF NOT accounting.zakat_manager(p_tenant) THEN
    RAISE EXCEPTION 'Only owners and admins can see zakat' USING ERRCODE = '42501';
  END IF;
END;
$$;

-- ============================================================ row level security
-- Reads go through the RPCs below; direct selects are for managers only.
ALTER TABLE accounting.zakat_methods ENABLE ROW LEVEL SECURITY;
CREATE POLICY read_methods ON accounting.zakat_methods FOR SELECT TO authenticated USING (true);
ALTER TABLE accounting.zakat_settings ENABLE ROW LEVEL SECURITY;
CREATE POLICY managers_only ON accounting.zakat_settings FOR SELECT TO authenticated USING (accounting.zakat_manager(tenant_id));
ALTER TABLE accounting.zakat_account_map ENABLE ROW LEVEL SECURITY;
CREATE POLICY managers_only ON accounting.zakat_account_map FOR SELECT TO authenticated USING (accounting.zakat_manager(tenant_id));
ALTER TABLE accounting.zakat_calcs ENABLE ROW LEVEL SECURITY;
CREATE POLICY managers_only ON accounting.zakat_calcs FOR SELECT TO authenticated USING (accounting.zakat_manager(tenant_id));
ALTER TABLE accounting.zakat_adjustments ENABLE ROW LEVEL SECURITY;
CREATE POLICY managers_only ON accounting.zakat_adjustments FOR SELECT TO authenticated USING (accounting.zakat_manager(tenant_id));
DO $$
DECLARE
  t TEXT;
BEGIN
  FOREACH t IN ARRAY ARRAY['zakat_methods', 'zakat_settings', 'zakat_account_map', 'zakat_calcs', 'zakat_adjustments'] LOOP
    EXECUTE format('REVOKE ALL ON accounting.%I FROM PUBLIC, anon', t);
    EXECUTE format('GRANT SELECT ON accounting.%I TO authenticated', t);
  END LOOP;
  FOREACH t IN ARRAY ARRAY['zakat_settings', 'zakat_account_map', 'zakat_calcs', 'zakat_adjustments'] LOOP
    EXECUTE format('CREATE TRIGGER audit_changes AFTER INSERT OR UPDATE OR DELETE ON accounting.%I FOR EACH ROW EXECUTE FUNCTION accounting.audit_row()', t);
  END LOOP;
END;
$$;

-- ============================================================ helpers
-- The method a tenant uses: saved, else Saudi for a Saudi home country, else net current assets
CREATE FUNCTION accounting.zakat_default_method(p_tenant UUID)
RETURNS TEXT
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = ''
AS $$
  SELECT coalesce(
    (SELECT method_code FROM accounting.zakat_settings WHERE tenant_id = p_tenant),
    CASE WHEN EXISTS (SELECT 1 FROM core.tenant_countries WHERE tenant_id = p_tenant AND is_home AND country = 'SA')
      THEN 'sa_zatca_company' ELSE 'net_current_assets' END);
$$;

-- Every account with its line and treatment: the saved mapping, else the method's first matching starter rule.
-- The accounts chosen for the zakat accrual are ignored unless mapped on purpose.
CREATE FUNCTION accounting.zakat_effective_map(p_tenant UUID, p_method TEXT)
RETURNS TABLE (account_id UUID, code TEXT, name TEXT, type TEXT, is_active BOOLEAN, line_key TEXT, treatment TEXT, is_saved BOOLEAN)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = ''
AS $$
  SELECT a.id, a.code, a.name, a.type, a.is_active,
    CASE WHEN m.id IS NOT NULL THEN m.line_key
         WHEN a.id IN (st.expense_account_id, st.payable_account_id) THEN NULL ELSE s.line_key END,
    CASE WHEN m.id IS NOT NULL THEN m.treatment
         WHEN a.id IN (st.expense_account_id, st.payable_account_id) THEN 'ignore' ELSE coalesce(s.treatment, 'ignore') END,
    m.id IS NOT NULL
  FROM accounting.accounts a
  LEFT JOIN accounting.zakat_settings st ON st.tenant_id = p_tenant
  LEFT JOIN accounting.zakat_account_map m ON m.tenant_id = p_tenant AND m.method_code = p_method AND m.account_id = a.id
  LEFT JOIN LATERAL (
    SELECT r->>'line' AS line_key, r->>'treatment' AS treatment
    FROM accounting.zakat_methods zm, jsonb_array_elements(zm.config->'starter') WITH ORDINALITY x(r, n)
    WHERE zm.code = p_method
      AND r->'types' ? a.type
      AND (r->>'match' IS NULL OR (a.code || ' ' || a.name) ~* (r->>'match'))
    ORDER BY x.n LIMIT 1) s ON true
  WHERE a.tenant_id = p_tenant;
$$;

-- Works out one calculation from the ledger and its adjustments, and stores every line with its sources
CREATE FUNCTION accounting.zakat_recompute(p_calc UUID)
RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  c accounting.zakat_calcs;
  v_cfg JSONB;
  v_name TEXT;
  v_prior NUMERIC := 0;
  v_lines JSONB := '[]';
  v_line JSONB;
  v_sources JSONB;
  v_adj JSONB;
  v_ledger NUMERIC;
  v_adjsum NUMERIC;
  v_ledger_base NUMERIC := 0;
  v_adj_total NUMERIC := 0;
  v_before NUMERIC;
  v_floor NUMERIC;
  v_base NUMERIC;
  v_days INT;
  v_year INT;
  v_rate NUMERIC;
  v_on_base NUMERIC;
  v_share NUMERIC;
  v_below BOOLEAN := false;
  v_keys TEXT[] := ARRAY[]::TEXT[];
BEGIN
  SELECT * INTO c FROM accounting.zakat_calcs WHERE id = p_calc FOR UPDATE;
  SELECT config, name INTO v_cfg, v_name FROM accounting.zakat_methods WHERE code = c.method_code;

  CREATE TEMP TABLE IF NOT EXISTS zakat_src (line_key TEXT, account_id UUID, code TEXT, name TEXT, type TEXT,
    treatment TEXT, amount NUMERIC, signed NUMERIC, is_saved BOOLEAN) ON COMMIT DROP;
  DELETE FROM pg_temp.zakat_src WHERE true;  -- WHERE needed: the API blocks DELETE without WHERE (849d)

  -- Natural balances: assets and expenses debit minus credit, the rest credit minus debit.
  -- Balance sheet accounts at the period end; revenue and expenses as the movement within the period.
  INSERT INTO pg_temp.zakat_src
  SELECT m.line_key, e.account_id, e.code, e.name, e.type, m.treatment, b.amount,
    CASE m.treatment WHEN 'add' THEN b.amount ELSE -b.amount END, m.is_saved
  FROM accounting.trial_balance(c.tenant_id, c.period_end) e
  JOIN accounting.trial_balance(c.tenant_id, c.period_start - 1) o ON o.account_id = e.account_id
  JOIN accounting.zakat_effective_map(c.tenant_id, c.method_code) m ON m.account_id = e.account_id
  CROSS JOIN LATERAL (SELECT CASE WHEN e.type IN ('asset', 'expense') THEN 1 ELSE -1 END
    * ((e.debit - e.credit) - CASE WHEN e.type IN ('revenue', 'expense') THEN (o.debit - o.credit) ELSE 0 END) AS amount) b
  WHERE m.treatment <> 'ignore' AND b.amount <> 0;

  -- Profit of earlier periods still sitting in revenue and expense accounts (not closed to retained earnings)
  IF v_cfg->>'prior_earnings_line' IS NOT NULL THEN
    SELECT coalesce(sum(o.credit - o.debit), 0) INTO v_prior
    FROM accounting.trial_balance(c.tenant_id, c.period_start - 1) o WHERE o.type IN ('revenue', 'expense');
    IF v_prior <> 0 THEN
      INSERT INTO pg_temp.zakat_src VALUES (v_cfg->>'prior_earnings_line', NULL, NULL,
        'Profit of earlier periods not yet closed to retained earnings', 'equity', 'add', v_prior, v_prior, false);
    END IF;
  END IF;

  SELECT array_agg(l->>'key') INTO v_keys FROM jsonb_array_elements(v_cfg->'lines') l;

  -- Adjustments on a line this method does not have are shown and counted under other adjustments
  FOR v_line IN SELECT l FROM jsonb_array_elements(v_cfg->'lines') l
    UNION ALL SELECT jsonb_build_object('key', 'other', 'label', 'Other adjustments', 'treatment', 'add', 'help', '')
  LOOP
    SELECT coalesce(jsonb_agg(jsonb_build_object('account_id', s.account_id, 'code', s.code, 'name', s.name, 'type', s.type,
        'treatment', s.treatment, 'amount', round(s.amount, 2), 'signed', round(s.signed, 2), 'is_saved', s.is_saved)
        ORDER BY s.code NULLS FIRST), '[]'), coalesce(round(sum(s.signed), 2), 0)
      INTO v_sources, v_ledger FROM pg_temp.zakat_src s WHERE s.line_key = v_line->>'key';
    SELECT coalesce(jsonb_agg(jsonb_build_object('id', a.id, 'line_key', a.line_key, 'reason', a.reason, 'amount', a.amount,
        'created_by', a.created_by, 'created_at', a.created_at) ORDER BY a.created_at), '[]'), coalesce(sum(a.amount), 0)
      INTO v_adj, v_adjsum FROM accounting.zakat_adjustments a WHERE a.calc_id = c.id
        AND (a.line_key = v_line->>'key' OR (v_line->>'key' = 'other' AND NOT (a.line_key = ANY (v_keys))));
    CONTINUE WHEN v_line->>'key' = 'other' AND jsonb_array_length(v_adj) = 0;
    v_ledger_base := v_ledger_base + v_ledger;
    v_adj_total := v_adj_total + v_adjsum;
    v_lines := v_lines || jsonb_build_array(jsonb_build_object('key', v_line->>'key', 'label', v_line->>'label',
      'treatment', v_line->>'treatment', 'help', coalesce(v_line->>'help', ''), 'sources', v_sources, 'adjustments', v_adj,
      'ledger_total', v_ledger, 'adjustments_total', v_adjsum, 'total', v_ledger + v_adjsum));
  END LOOP;

  v_before := v_ledger_base + v_adj_total;
  v_base := v_before;
  v_floor := NULL;
  IF v_cfg->>'floor_line' IS NOT NULL THEN
    SELECT (l->>'total')::numeric INTO v_floor FROM jsonb_array_elements(v_lines) l WHERE l->>'key' = v_cfg->>'floor_line';
    v_floor := coalesce(v_floor, 0);
    IF v_floor > v_base THEN v_base := v_floor; END IF;
  END IF;
  v_base := greatest(round(v_base, 2), 0);

  v_days := c.period_end - c.period_start + 1;
  v_year := (v_cfg->'year_days'->>c.period_basis)::int;
  v_rate := (v_cfg->'rates'->>c.period_basis)::numeric;
  IF v_days NOT BETWEEN v_year AND v_year + 1 THEN
    v_rate := round(v_rate * v_days / v_year, 6);
  END IF;

  v_below := c.nisab IS NOT NULL AND v_base < c.nisab;
  v_on_base := CASE WHEN v_below THEN 0 ELSE round(v_base * v_rate / 100, 2) END;
  v_share := CASE WHEN coalesce((v_cfg->>'ownership_share')::boolean, false) THEN c.share_pct ELSE 100 END;

  UPDATE accounting.zakat_calcs SET
    method_name = v_name, config = v_cfg, lines = v_lines,
    ledger_base = round(v_ledger_base, 2), adjustments_total = round(v_adj_total, 2), base_before_floor = round(v_before, 2),
    floor_amount = v_floor, floor_applied = v_floor IS NOT NULL AND v_floor > v_before, zakat_base = v_base,
    days = v_days, rate = v_rate, below_nisab = v_below, share_pct = v_share,
    zakat_on_base = v_on_base, zakat_share = round(v_on_base * v_share / 100, 2),
    zakat_due = greatest(round(v_on_base * v_share / 100, 2) - c.credits, 0),
    currency = (SELECT base_currency FROM accounting.settings WHERE tenant_id = c.tenant_id),
    calculated_at = now(), updated_at = now(), updated_by = coalesce(auth.uid(), c.updated_by)
  WHERE id = c.id;
END;
$$;

-- The accounts the accrual posts to: chosen in settings, else accounts named zakat, else new system accounts
CREATE FUNCTION accounting.zakat_accounts(p_tenant UUID, OUT expense_id UUID, OUT payable_id UUID)
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v_code TEXT;
BEGIN
  SELECT s.expense_account_id, s.payable_account_id INTO expense_id, payable_id FROM accounting.zakat_settings s WHERE s.tenant_id = p_tenant;
  IF expense_id IS NULL THEN
    SELECT id INTO expense_id FROM accounting.accounts WHERE tenant_id = p_tenant AND type = 'expense' AND is_active AND name ~* 'zakat'
      ORDER BY (name ~* 'income tax'), code LIMIT 1;
  END IF;
  IF expense_id IS NULL THEN
    SELECT x INTO v_code FROM unnest(ARRAY['8100', '8110', '8120', '8190']) x
      WHERE NOT EXISTS (SELECT 1 FROM accounting.accounts WHERE tenant_id = p_tenant AND code = x) LIMIT 1;
    IF v_code IS NULL THEN RAISE EXCEPTION 'Choose a zakat expense account in the settings first'; END IF;
    INSERT INTO accounting.accounts (tenant_id, code, name, type, is_system, is_cash)
      VALUES (p_tenant, v_code, 'Zakat Expense', 'expense', true, false) RETURNING id INTO expense_id;
  END IF;
  IF payable_id IS NULL THEN
    SELECT id INTO payable_id FROM accounting.accounts WHERE tenant_id = p_tenant AND type = 'liability' AND is_active AND name ~* 'zakat'
      ORDER BY (name ~* 'income tax'), code LIMIT 1;
  END IF;
  IF payable_id IS NULL THEN
    SELECT x INTO v_code FROM unnest(ARRAY['2165', '2166', '2167', '2169']) x
      WHERE NOT EXISTS (SELECT 1 FROM accounting.accounts WHERE tenant_id = p_tenant AND code = x) LIMIT 1;
    IF v_code IS NULL THEN RAISE EXCEPTION 'Choose a zakat payable account in the settings first'; END IF;
    INSERT INTO accounting.accounts (tenant_id, code, name, type, is_system, is_cash)
      VALUES (p_tenant, v_code, 'Zakat Payable', 'liability', true, false) RETURNING id INTO payable_id;
  END IF;
  INSERT INTO accounting.zakat_settings (tenant_id, method_code, expense_account_id, payable_account_id, updated_by)
    VALUES (p_tenant, accounting.zakat_default_method(p_tenant), expense_id, payable_id, auth.uid())
    ON CONFLICT (tenant_id) DO UPDATE SET expense_account_id = excluded.expense_account_id,
      payable_account_id = excluded.payable_account_id, updated_at = now();
END;
$$;

CREATE FUNCTION accounting.zakat_calc_json(p_calc UUID)
RETURNS JSONB
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = ''
AS $$
  SELECT jsonb_build_object('id', c.id, 'period_start', c.period_start, 'period_end', c.period_end, 'period_basis', c.period_basis,
    'hijri_label', c.hijri_label, 'version', c.version, 'status', c.status, 'method_code', c.method_code, 'method_name', c.method_name,
    'zakat_base', c.zakat_base, 'rate', c.rate, 'zakat_due', c.zakat_due, 'currency', c.currency,
    'filed_on', c.filed_on, 'filing_reference', c.filing_reference, 'posted', c.entry_id IS NOT NULL,
    'is_latest', NOT EXISTS (SELECT 1 FROM accounting.zakat_calcs n WHERE n.tenant_id = c.tenant_id
      AND n.period_start = c.period_start AND n.period_end = c.period_end AND n.version > c.version),
    'created_by', c.created_by, 'created_at', c.created_at, 'calculated_at', c.calculated_at)
  FROM accounting.zakat_calcs c WHERE c.id = p_calc;
$$;

-- ============================================================ RPCs
CREATE FUNCTION accounting.zakat_overview(p_tenant UUID, p_method TEXT DEFAULT NULL)
RETURNS JSONB
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v_method TEXT;
  s accounting.zakat_settings;
  v_home TEXT;
BEGIN
  PERFORM accounting.zakat_require(p_tenant);
  SELECT * INTO s FROM accounting.zakat_settings WHERE tenant_id = p_tenant;
  v_method := coalesce(p_method, accounting.zakat_default_method(p_tenant));
  IF NOT EXISTS (SELECT 1 FROM accounting.zakat_methods WHERE code = v_method) THEN RAISE EXCEPTION 'Method not found'; END IF;
  SELECT country INTO v_home FROM core.tenant_countries WHERE tenant_id = p_tenant AND is_home LIMIT 1;
  RETURN jsonb_build_object(
    'settings', jsonb_build_object('saved', s.tenant_id IS NOT NULL, 'method_code', accounting.zakat_default_method(p_tenant),
      'period_basis', coalesce(s.period_basis, 'gregorian'), 'expense_account_id', s.expense_account_id,
      'payable_account_id', s.payable_account_id),
    'method', v_method,
    'home_country', v_home,
    'fiscal_year_start', coalesce((SELECT fiscal_year_start FROM core.country_packs WHERE code = v_home), '01-01'),
    'base_currency', (SELECT base_currency FROM accounting.settings WHERE tenant_id = p_tenant),
    'lock_date', (SELECT lock_date FROM accounting.settings WHERE tenant_id = p_tenant),
    'can_post', true,
    'methods', (SELECT jsonb_agg(jsonb_build_object('code', m.code, 'name', m.name, 'country', m.country, 'summary', m.summary,
        'config', m.config - 'starter') ORDER BY m.sort) FROM accounting.zakat_methods m),
    'mapping', coalesce((SELECT jsonb_agg(jsonb_build_object('account_id', x.account_id, 'code', x.code, 'name', x.name, 'type', x.type,
        'is_active', x.is_active, 'line_key', x.line_key, 'treatment', x.treatment, 'is_saved', x.is_saved) ORDER BY x.code)
      FROM accounting.zakat_effective_map(p_tenant, v_method) x), '[]'),
    'accounts', coalesce((SELECT jsonb_agg(jsonb_build_object('id', a.id, 'name', a.code || ' ' || a.name, 'type', a.type) ORDER BY a.code)
      FROM accounting.accounts a WHERE a.tenant_id = p_tenant AND a.is_active AND a.type IN ('expense', 'liability')), '[]'),
    'calcs', coalesce((SELECT jsonb_agg(accounting.zakat_calc_json(c.id) ORDER BY c.period_end DESC, c.period_start DESC, c.version DESC)
      FROM accounting.zakat_calcs c WHERE c.tenant_id = p_tenant), '[]'),
    'people', grc.people(p_tenant));
END;
$$;

CREATE FUNCTION accounting.zakat_save_settings(p_tenant UUID, p_method TEXT, p_basis TEXT, p_expense UUID, p_payable UUID)
RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  PERFORM accounting.zakat_require(p_tenant);
  IF NOT EXISTS (SELECT 1 FROM accounting.zakat_methods WHERE code = p_method) THEN RAISE EXCEPTION 'Choose a method'; END IF;
  IF coalesce(p_basis, '') NOT IN ('gregorian', 'hijri') THEN RAISE EXCEPTION 'Choose a Gregorian or a Hijri year'; END IF;
  IF p_expense IS NOT NULL AND NOT EXISTS (SELECT 1 FROM accounting.accounts WHERE id = p_expense AND tenant_id = p_tenant AND type = 'expense') THEN
    RAISE EXCEPTION 'The zakat expense account must be an expense account';
  END IF;
  IF p_payable IS NOT NULL AND NOT EXISTS (SELECT 1 FROM accounting.accounts WHERE id = p_payable AND tenant_id = p_tenant AND type = 'liability') THEN
    RAISE EXCEPTION 'The zakat payable account must be a liability account';
  END IF;
  INSERT INTO accounting.zakat_settings (tenant_id, method_code, period_basis, expense_account_id, payable_account_id, updated_by)
    VALUES (p_tenant, p_method, p_basis, p_expense, p_payable, auth.uid())
    ON CONFLICT (tenant_id) DO UPDATE SET method_code = excluded.method_code, period_basis = excluded.period_basis,
      expense_account_id = excluded.expense_account_id, payable_account_id = excluded.payable_account_id,
      updated_by = excluded.updated_by, updated_at = now();
END;
$$;

-- p_rows: [{account_id, line_key, treatment}]. Saved rows win over the starter rules.
CREATE FUNCTION accounting.zakat_save_mapping(p_tenant UUID, p_method TEXT, p_rows JSONB)
RETURNS INT
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v_cfg JSONB;
  r JSONB;
  v_line TEXT;
  v_treat TEXT;
  n INT := 0;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  PERFORM accounting.zakat_require(p_tenant);
  SELECT config INTO v_cfg FROM accounting.zakat_methods WHERE code = p_method;
  IF v_cfg IS NULL THEN RAISE EXCEPTION 'Method not found'; END IF;
  IF jsonb_typeof(p_rows) <> 'array' THEN RAISE EXCEPTION 'Nothing to save'; END IF;
  FOR r IN SELECT x FROM jsonb_array_elements(p_rows) x LOOP
    v_treat := r->>'treatment';
    v_line := CASE WHEN v_treat = 'ignore' THEN NULL ELSE nullif(r->>'line_key', '') END;
    IF coalesce(v_treat, '') NOT IN ('add', 'deduct', 'ignore') THEN RAISE EXCEPTION 'Choose add, deduct or ignore'; END IF;
    IF v_treat <> 'ignore' AND NOT EXISTS (SELECT 1 FROM jsonb_array_elements(v_cfg->'lines') l WHERE l->>'key' = v_line) THEN
      RAISE EXCEPTION 'Choose a line of the zakat base for each account you add or deduct';
    END IF;
    IF NOT EXISTS (SELECT 1 FROM accounting.accounts WHERE id = (r->>'account_id')::uuid AND tenant_id = p_tenant) THEN
      RAISE EXCEPTION 'Account not found';
    END IF;
    INSERT INTO accounting.zakat_account_map (tenant_id, method_code, account_id, line_key, treatment, updated_by)
      VALUES (p_tenant, p_method, (r->>'account_id')::uuid, v_line, v_treat, auth.uid())
      ON CONFLICT (tenant_id, method_code, account_id) DO UPDATE SET line_key = excluded.line_key, treatment = excluded.treatment,
        updated_by = excluded.updated_by, updated_at = now();
    n := n + 1;
  END LOOP;
  RETURN n;
END;
$$;

-- Back to the starter mapping: one account, or all of them when p_account is null
CREATE FUNCTION accounting.zakat_reset_mapping(p_tenant UUID, p_method TEXT, p_account UUID DEFAULT NULL)
RETURNS INT
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE n INT;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  PERFORM accounting.zakat_require(p_tenant);
  DELETE FROM accounting.zakat_account_map WHERE tenant_id = p_tenant AND method_code = p_method
    AND (p_account IS NULL OR account_id = p_account);
  GET DIAGNOSTICS n = ROW_COUNT;
  RETURN n;
END;
$$;

-- p_id null: a new version for the period. Adjustments carry over from the latest version where the method has that line.
-- p_id set: refresh that draft from the ledger; inputs left out of p keep their saved values.
-- p: {start, end, basis, hijri_label, method, nisab, share_pct, credits, credits_note, note}
CREATE FUNCTION accounting.zakat_calculate(p_tenant UUID, p_id UUID, p JSONB)
RETURNS UUID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  c accounting.zakat_calcs;
  s accounting.zakat_settings;
  v_start DATE;
  v_end DATE;
  v_basis TEXT;
  v_label TEXT;
  v_method TEXT;
  v_nisab NUMERIC;
  v_share NUMERIC;
  v_credits NUMERIC;
  v_cnote TEXT;
  v_note TEXT;
  v_prev UUID;
  v_id UUID;
  v_version INT;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  PERFORM accounting.zakat_require(p_tenant);
  p := coalesce(p, '{}'::jsonb);
  IF p_id IS NOT NULL THEN
    SELECT * INTO c FROM accounting.zakat_calcs WHERE id = p_id AND tenant_id = p_tenant FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
    IF c.status <> 'draft' THEN RAISE EXCEPTION 'Only a draft can be recalculated. Start a new version instead.'; END IF;
  ELSE
    SELECT * INTO s FROM accounting.zakat_settings WHERE tenant_id = p_tenant;
  END IF;
  v_start := CASE WHEN p ? 'start' THEN nullif(p->>'start', '')::date ELSE c.period_start END;
  v_end := CASE WHEN p ? 'end' THEN nullif(p->>'end', '')::date ELSE c.period_end END;
  v_basis := CASE WHEN p ? 'basis' THEN p->>'basis' ELSE coalesce(c.period_basis, s.period_basis, 'gregorian') END;
  v_label := CASE WHEN p ? 'hijri_label' THEN coalesce(btrim(p->>'hijri_label'), '') ELSE coalesce(c.hijri_label, '') END;
  v_method := CASE WHEN p ? 'method' THEN p->>'method' ELSE coalesce(c.method_code, accounting.zakat_default_method(p_tenant)) END;
  v_nisab := CASE WHEN p ? 'nisab' THEN round(nullif(p->>'nisab', '')::numeric, 2) ELSE c.nisab END;
  v_share := CASE WHEN p ? 'share_pct' THEN coalesce(nullif(p->>'share_pct', '')::numeric, 100) ELSE coalesce(c.share_pct, 100) END;
  v_credits := CASE WHEN p ? 'credits' THEN round(coalesce(nullif(p->>'credits', '')::numeric, 0), 2) ELSE coalesce(c.credits, 0) END;
  v_cnote := CASE WHEN p ? 'credits_note' THEN coalesce(btrim(p->>'credits_note'), '') ELSE coalesce(c.credits_note, '') END;
  v_note := CASE WHEN p ? 'note' THEN coalesce(btrim(p->>'note'), '') ELSE coalesce(c.note, '') END;

  IF v_start IS NULL OR v_end IS NULL OR v_end < v_start THEN RAISE EXCEPTION 'Choose a period whose end is on or after its start'; END IF;
  IF v_end - v_start > 400 THEN RAISE EXCEPTION 'A zakat period can be at most about a year'; END IF;
  IF v_end > current_date THEN RAISE EXCEPTION 'The period cannot end in the future'; END IF;
  IF coalesce(v_basis, '') NOT IN ('gregorian', 'hijri') THEN RAISE EXCEPTION 'Choose a Gregorian or a Hijri year'; END IF;
  IF NOT EXISTS (SELECT 1 FROM accounting.zakat_methods WHERE code = v_method) THEN RAISE EXCEPTION 'Choose a method'; END IF;
  IF v_share < 0 OR v_share > 100 THEN RAISE EXCEPTION 'The ownership share must be between 0 and 100%%'; END IF;
  IF v_nisab IS NOT NULL AND v_nisab < 0 THEN RAISE EXCEPTION 'The nisab cannot be negative'; END IF;
  IF v_credits < 0 THEN RAISE EXCEPTION 'Zakat already paid cannot be negative'; END IF;
  IF length(v_label) > 40 OR length(v_cnote) > 500 OR length(v_note) > 2000 THEN RAISE EXCEPTION 'A note is too long'; END IF;

  IF p_id IS NOT NULL THEN
    IF (v_start, v_end) <> (c.period_start, c.period_end) AND EXISTS (SELECT 1 FROM accounting.zakat_calcs
        WHERE tenant_id = p_tenant AND period_start = v_start AND period_end = v_end AND version = c.version AND id <> c.id) THEN
      RAISE EXCEPTION 'That period already has a version %. Start a new version instead.', c.version;
    END IF;
    UPDATE accounting.zakat_calcs SET period_start = v_start, period_end = v_end, period_basis = v_basis, hijri_label = v_label,
      method_code = v_method, nisab = v_nisab, share_pct = v_share, credits = v_credits, credits_note = v_cnote, note = v_note
    WHERE id = c.id;
    v_id := c.id;
  ELSE
    SELECT id, version INTO v_prev, v_version FROM accounting.zakat_calcs
      WHERE tenant_id = p_tenant AND period_start = v_start AND period_end = v_end ORDER BY version DESC LIMIT 1;
    INSERT INTO accounting.zakat_calcs (tenant_id, period_start, period_end, period_basis, hijri_label, version, method_code,
        method_name, config, nisab, share_pct, credits, credits_note, note, created_by, updated_by)
      SELECT p_tenant, v_start, v_end, v_basis, v_label, coalesce(v_version, 0) + 1, v_method,
        m.name, m.config, v_nisab, v_share, v_credits, v_cnote, v_note, auth.uid(), auth.uid()
      FROM accounting.zakat_methods m WHERE m.code = v_method
      RETURNING id INTO v_id;
    IF v_prev IS NOT NULL THEN
      INSERT INTO accounting.zakat_adjustments (tenant_id, calc_id, line_key, reason, amount, created_by)
        SELECT p_tenant, v_id, a.line_key, a.reason, a.amount, a.created_by FROM accounting.zakat_adjustments a
        WHERE a.calc_id = v_prev AND (a.line_key = 'other' OR EXISTS (SELECT 1 FROM accounting.zakat_methods m,
          jsonb_array_elements(m.config->'lines') l WHERE m.code = v_method AND l->>'key' = a.line_key));
    END IF;
  END IF;
  PERFORM accounting.zakat_recompute(v_id);
  RETURN v_id;
END;
$$;

CREATE FUNCTION accounting.zakat_calc(p_tenant UUID, p_id UUID)
RETURNS JSONB
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  c accounting.zakat_calcs;
BEGIN
  PERFORM accounting.zakat_require(p_tenant);
  SELECT * INTO c FROM accounting.zakat_calcs WHERE id = p_id AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
  RETURN to_jsonb(c) - 'config' || jsonb_build_object(
    'config', c.config - 'starter',
    'posted', c.entry_id IS NOT NULL,
    'entry_number', (SELECT entry_number FROM accounting.journal_entries WHERE id = c.entry_id),
    'entry_reversed', EXISTS (SELECT 1 FROM accounting.journal_entries WHERE reversal_of = c.entry_id),
    'lock_date', (SELECT lock_date FROM accounting.settings WHERE tenant_id = p_tenant),
    -- Entries dated on or before the period end but posted after this calculation ran
    'ledger_changed', EXISTS (SELECT 1 FROM accounting.journal_entries e WHERE e.tenant_id = p_tenant AND e.entry_date <= c.period_end
      AND e.created_at > (c.calculated_at AT TIME ZONE 'UTC') AND e.source_type IS DISTINCT FROM 'zakat'),
    'versions', coalesce((SELECT jsonb_agg(accounting.zakat_calc_json(v.id) ORDER BY v.version DESC) FROM accounting.zakat_calcs v
      WHERE v.tenant_id = p_tenant AND v.period_start = c.period_start AND v.period_end = c.period_end), '[]'),
    'people', grc.people(p_tenant));
END;
$$;

-- A manual adjustment with a reason. p_amount above zero raises the base, below zero lowers it.
CREATE FUNCTION accounting.zakat_save_adjustment(p_tenant UUID, p_calc UUID, p_id UUID, p_line TEXT, p_reason TEXT, p_amount NUMERIC)
RETURNS UUID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  c accounting.zakat_calcs;
  v_id UUID;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  PERFORM accounting.zakat_require(p_tenant);
  SELECT * INTO c FROM accounting.zakat_calcs WHERE id = p_calc AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
  IF c.status <> 'draft' THEN RAISE EXCEPTION 'Adjustments can only change on a draft'; END IF;
  IF length(btrim(coalesce(p_reason, ''))) < 3 THEN RAISE EXCEPTION 'Give a reason for the adjustment'; END IF;
  IF coalesce(round(p_amount, 2), 0) = 0 THEN RAISE EXCEPTION 'Enter an amount'; END IF;
  IF p_line <> 'other' AND NOT EXISTS (SELECT 1 FROM jsonb_array_elements(c.config->'lines') l WHERE l->>'key' = p_line) THEN
    RAISE EXCEPTION 'Choose a line of the zakat base';
  END IF;
  IF p_id IS NULL THEN
    INSERT INTO accounting.zakat_adjustments (tenant_id, calc_id, line_key, reason, amount, created_by)
      VALUES (p_tenant, p_calc, p_line, btrim(p_reason), round(p_amount, 2), auth.uid()) RETURNING id INTO v_id;
  ELSE
    UPDATE accounting.zakat_adjustments SET line_key = p_line, reason = btrim(p_reason), amount = round(p_amount, 2)
      WHERE id = p_id AND calc_id = p_calc AND tenant_id = p_tenant RETURNING id INTO v_id;
    IF v_id IS NULL THEN RAISE EXCEPTION 'Not found'; END IF;
  END IF;
  PERFORM accounting.zakat_recompute(p_calc);
  RETURN v_id;
END;
$$;

-- draft -> final (refreshed from the ledger first), final -> draft (no journal posted), final -> filed (date and reference)
CREATE FUNCTION accounting.zakat_set_status(p_tenant UUID, p_id UUID, p_status TEXT, p_filed_on DATE DEFAULT NULL, p_reference TEXT DEFAULT NULL)
RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  c accounting.zakat_calcs;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  PERFORM accounting.zakat_require(p_tenant);
  SELECT * INTO c FROM accounting.zakat_calcs WHERE id = p_id AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
  IF c.status = 'draft' AND p_status = 'final' THEN
    IF EXISTS (SELECT 1 FROM accounting.zakat_calcs WHERE tenant_id = p_tenant AND period_start = c.period_start
        AND period_end = c.period_end AND status = 'final' AND id <> c.id) THEN
      RAISE EXCEPTION 'Another version of this period is already final. Reopen or file it first.';
    END IF;
    PERFORM accounting.zakat_recompute(c.id);
    UPDATE accounting.zakat_calcs SET status = 'final', finalised_by = auth.uid(), finalised_at = now(), updated_at = now() WHERE id = c.id;
  ELSIF c.status = 'final' AND p_status = 'draft' THEN
    IF c.entry_id IS NOT NULL AND NOT EXISTS (SELECT 1 FROM accounting.journal_entries WHERE reversal_of = c.entry_id) THEN
      RAISE EXCEPTION 'Reverse the zakat journal before reopening';
    END IF;
    UPDATE accounting.zakat_calcs SET status = 'draft', entry_id = NULL, posted_at = NULL, finalised_by = NULL, finalised_at = NULL,
      updated_by = auth.uid(), updated_at = now() WHERE id = c.id;
  ELSIF c.status = 'final' AND p_status = 'filed' THEN
    IF p_filed_on IS NULL OR p_filed_on > current_date THEN RAISE EXCEPTION 'Enter the date you filed, today or earlier'; END IF;
    IF length(btrim(coalesce(p_reference, ''))) = 0 THEN RAISE EXCEPTION 'Enter the filing reference'; END IF;
    UPDATE accounting.zakat_calcs SET status = 'filed', filed_on = p_filed_on, filing_reference = left(btrim(p_reference), 120),
      updated_by = auth.uid(), updated_at = now() WHERE id = c.id;
  ELSE
    RAISE EXCEPTION 'A % calculation cannot be marked %', c.status, coalesce(p_status, 'that');
  END IF;
END;
$$;

-- Optional accrual: Dr zakat expense, Cr zakat payable on the period end
CREATE FUNCTION accounting.zakat_post_journal(p_tenant UUID, p_id UUID)
RETURNS UUID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  c accounting.zakat_calcs;
  v_exp UUID;
  v_pay UUID;
  v_entry UUID;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  PERFORM accounting.zakat_require(p_tenant);
  SELECT * INTO c FROM accounting.zakat_calcs WHERE id = p_id AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
  IF c.status = 'draft' THEN RAISE EXCEPTION 'Make the calculation final before posting the accrual'; END IF;
  IF c.entry_id IS NOT NULL AND NOT EXISTS (SELECT 1 FROM accounting.journal_entries WHERE reversal_of = c.entry_id) THEN
    RAISE EXCEPTION 'The accrual is already posted';
  END IF;
  IF c.zakat_due <= 0 THEN RAISE EXCEPTION 'No zakat is due, so there is nothing to post'; END IF;
  SELECT expense_id, payable_id INTO v_exp, v_pay FROM accounting.zakat_accounts(p_tenant);
  v_entry := accounting.insert_entry(p_tenant, c.period_end,
    format('Zakat for %s to %s (version %s)', to_char(c.period_start, 'DD Mon YYYY'), to_char(c.period_end, 'DD Mon YYYY'), c.version),
    'zakat', c.id, NULL,
    jsonb_build_array(jsonb_build_object('account_id', v_exp, 'debit', c.zakat_due, 'credit', 0),
                      jsonb_build_object('account_id', v_pay, 'debit', 0, 'credit', c.zakat_due)));
  UPDATE accounting.zakat_calcs SET entry_id = v_entry, posted_at = now(), updated_by = auth.uid(), updated_at = now() WHERE id = c.id;
  RETURN v_entry;
END;
$$;

CREATE FUNCTION accounting.zakat_reverse_journal(p_tenant UUID, p_id UUID)
RETURNS UUID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  c accounting.zakat_calcs;
  v_rev UUID;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  PERFORM accounting.zakat_require(p_tenant);
  SELECT * INTO c FROM accounting.zakat_calcs WHERE id = p_id AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
  IF c.entry_id IS NULL OR EXISTS (SELECT 1 FROM accounting.journal_entries WHERE reversal_of = c.entry_id) THEN
    RAISE EXCEPTION 'There is no posted accrual to reverse';
  END IF;
  IF c.status = 'filed' THEN RAISE EXCEPTION 'This calculation is filed. Start a new version to amend it.'; END IF;
  v_rev := accounting.reverse_entry(c.entry_id);
  UPDATE accounting.zakat_calcs SET entry_id = NULL, posted_at = NULL, updated_by = auth.uid(), updated_at = now() WHERE id = c.id;
  RETURN v_rev;
END;
$$;

-- Delete path: a draft calculation, or an adjustment on a draft
CREATE FUNCTION accounting.zakat_delete(p_tenant UUID, p_kind TEXT, p_id UUID)
RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v_calc UUID;
  v_status TEXT;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  PERFORM accounting.zakat_require(p_tenant);
  IF p_kind = 'calc' THEN
    SELECT status INTO v_status FROM accounting.zakat_calcs WHERE id = p_id AND tenant_id = p_tenant FOR UPDATE;
    IF v_status IS NULL THEN RAISE EXCEPTION 'Not found'; END IF;
    IF v_status <> 'draft' THEN RAISE EXCEPTION 'Only a draft can be deleted'; END IF;
    DELETE FROM accounting.zakat_calcs WHERE id = p_id AND tenant_id = p_tenant;
  ELSIF p_kind = 'adjustment' THEN
    SELECT a.calc_id, c.status INTO v_calc, v_status FROM accounting.zakat_adjustments a
      JOIN accounting.zakat_calcs c ON c.id = a.calc_id WHERE a.id = p_id AND a.tenant_id = p_tenant;
    IF v_calc IS NULL THEN RAISE EXCEPTION 'Not found'; END IF;
    IF v_status <> 'draft' THEN RAISE EXCEPTION 'Adjustments can only change on a draft'; END IF;
    DELETE FROM accounting.zakat_adjustments WHERE id = p_id;
    PERFORM accounting.zakat_recompute(v_calc);
  ELSE
    RAISE EXCEPTION 'Not found';
  END IF;
END;
$$;

-- ============================================================ grants
REVOKE EXECUTE ON FUNCTION accounting.zakat_default_method(UUID), accounting.zakat_effective_map(UUID, TEXT),
  accounting.zakat_recompute(UUID), accounting.zakat_accounts(UUID), accounting.zakat_calc_json(UUID)
  FROM PUBLIC, anon, authenticated;
REVOKE EXECUTE ON FUNCTION accounting.zakat_manager(UUID), accounting.zakat_require(UUID),
  accounting.zakat_overview(UUID, TEXT), accounting.zakat_save_settings(UUID, TEXT, TEXT, UUID, UUID),
  accounting.zakat_save_mapping(UUID, TEXT, JSONB), accounting.zakat_reset_mapping(UUID, TEXT, UUID),
  accounting.zakat_calculate(UUID, UUID, JSONB), accounting.zakat_calc(UUID, UUID),
  accounting.zakat_save_adjustment(UUID, UUID, UUID, TEXT, TEXT, NUMERIC),
  accounting.zakat_set_status(UUID, UUID, TEXT, DATE, TEXT), accounting.zakat_post_journal(UUID, UUID),
  accounting.zakat_reverse_journal(UUID, UUID), accounting.zakat_delete(UUID, TEXT, UUID)
  FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION accounting.zakat_manager(UUID), accounting.zakat_require(UUID),
  accounting.zakat_overview(UUID, TEXT), accounting.zakat_save_settings(UUID, TEXT, TEXT, UUID, UUID),
  accounting.zakat_save_mapping(UUID, TEXT, JSONB), accounting.zakat_reset_mapping(UUID, TEXT, UUID),
  accounting.zakat_calculate(UUID, UUID, JSONB), accounting.zakat_calc(UUID, UUID),
  accounting.zakat_save_adjustment(UUID, UUID, UUID, TEXT, TEXT, NUMERIC),
  accounting.zakat_set_status(UUID, UUID, TEXT, DATE, TEXT), accounting.zakat_post_journal(UUID, UUID),
  accounting.zakat_reverse_journal(UUID, UUID), accounting.zakat_delete(UUID, TEXT, UUID)
  TO authenticated;

SELECT access.apply_view_policies();
SELECT access.apply_own_policies();

-- ============================================================ journal source type
-- Allow journal entries with source_type 'zakat'. Rebuilt from the live list so other additions are kept.
DO $$
DECLARE
  v_def TEXT;
  v_list TEXT[];
BEGIN
  SELECT pg_get_constraintdef(oid) INTO v_def FROM pg_constraint
    WHERE conrelid = 'accounting.journal_entries'::regclass AND conname = 'journal_entries_source_type_check';
  v_list := (regexp_match(v_def, '''(\{[^}]*\})''::text\[\]'))[1]::text[];
  IF NOT ('zakat' = ANY (v_list)) THEN
    v_list := array(SELECT DISTINCT x FROM unnest(v_list || 'zakat'::text) x ORDER BY x);
    ALTER TABLE accounting.journal_entries DROP CONSTRAINT journal_entries_source_type_check;
    EXECUTE format('ALTER TABLE accounting.journal_entries ADD CONSTRAINT journal_entries_source_type_check CHECK (source_type = ANY (%L::text[]))', v_list);
  END IF;
END;
$$;

NOTIFY pgrst, 'reload schema';
