-- 114: Statutory digital reporting in Inline XBRL (ESEF / UK HMRC & Companies House style).
-- Tagging map: each ledger account -> IFRS Accounting Taxonomy concept (defaults from code ranges, per-tenant overrides),
-- entity information (LEI, legal name, period, currency, decimals) and accounting.ixbrl_facts which builds
-- tagged facts for the current and comparative period with validation. The XHTML document is generated in the browser.
-- Read-only on the ledger: no postings.

CREATE TABLE accounting.ixbrl_entity (
  tenant_id UUID PRIMARY KEY REFERENCES public.tenants(id) ON DELETE CASCADE,
  lei TEXT CHECK (lei IS NULL OR lei ~ '^[A-Z0-9]{18}[0-9]{2}$'),
  legal_name TEXT CHECK (length(legal_name) <= 300),
  country TEXT CHECK (country IS NULL OR country ~ '^[A-Z]{2}$'),
  presentation_currency TEXT CHECK (presentation_currency IS NULL OR presentation_currency ~ '^[A-Z]{3}$'),
  decimals INT NOT NULL DEFAULT 0 CHECK (decimals BETWEEN -6 AND 2),
  framework TEXT NOT NULL DEFAULT 'esef' CHECK (framework IN ('esef', 'uk')),
  period_start DATE,
  period_end DATE,
  updated_by UUID,
  updated_at TIMESTAMP DEFAULT now(),
  CHECK (period_start IS NULL OR period_end IS NULL OR period_start <= period_end)
);
ALTER TABLE accounting.ixbrl_entity ENABLE ROW LEVEL SECURITY;
CREATE POLICY tenant_rows ON accounting.ixbrl_entity FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = (select auth.uid())));
GRANT SELECT ON accounting.ixbrl_entity TO authenticated;

CREATE TABLE accounting.ixbrl_tag_map (
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  account_id UUID NOT NULL REFERENCES accounting.accounts(id) ON DELETE CASCADE,
  concept TEXT NOT NULL CHECK (concept ~ '^ifrs-full:[A-Za-z0-9]+$'),
  updated_by UUID,
  updated_at TIMESTAMP DEFAULT now(),
  PRIMARY KEY (tenant_id, account_id)
);
CREATE INDEX ixbrl_tag_map_account_idx ON accounting.ixbrl_tag_map (account_id);
ALTER TABLE accounting.ixbrl_tag_map ENABLE ROW LEVEL SECURITY;
CREATE POLICY tenant_rows ON accounting.ixbrl_tag_map FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = (select auth.uid())));
GRANT SELECT ON accounting.ixbrl_tag_map TO authenticated;

-- Supported concepts: statement, balance type (debit/credit) and whether the concept is normally positive.
CREATE FUNCTION accounting.ixbrl_concepts()
 RETURNS TABLE(concept text, label text, statement text, balance text, sort_order int)
 LANGUAGE sql IMMUTABLE SET search_path TO ''
AS $function$
  SELECT * FROM (VALUES
    ('ifrs-full:PropertyPlantAndEquipment', 'Property, plant and equipment', 'fp_assets', 'debit', 10),
    ('ifrs-full:RightofuseAssets', 'Right-of-use assets', 'fp_assets', 'debit', 11),
    ('ifrs-full:Goodwill', 'Goodwill', 'fp_assets', 'debit', 12),
    ('ifrs-full:IntangibleAssetsOtherThanGoodwill', 'Intangible assets other than goodwill', 'fp_assets', 'debit', 13),
    ('ifrs-full:DeferredTaxAssets', 'Deferred tax assets', 'fp_assets', 'debit', 14),
    ('ifrs-full:OtherNoncurrentFinancialAssets', 'Other non-current financial assets', 'fp_assets', 'debit', 15),
    ('ifrs-full:Inventories', 'Inventories', 'fp_assets', 'debit', 20),
    ('ifrs-full:TradeAndOtherCurrentReceivables', 'Trade and other current receivables', 'fp_assets', 'debit', 21),
    ('ifrs-full:OtherCurrentFinancialAssets', 'Other current financial assets', 'fp_assets', 'debit', 22),
    ('ifrs-full:CashAndCashEquivalents', 'Cash and cash equivalents', 'fp_assets', 'debit', 23),
    ('ifrs-full:IssuedCapital', 'Issued capital', 'fp_equity', 'credit', 30),
    ('ifrs-full:RetainedEarnings', 'Retained earnings', 'fp_equity', 'credit', 31),
    ('ifrs-full:OtherReserves', 'Other reserves', 'fp_equity', 'credit', 32),
    ('ifrs-full:NoncontrollingInterests', 'Non-controlling interests', 'fp_equity', 'credit', 33),
    ('ifrs-full:LongtermBorrowings', 'Long-term borrowings', 'fp_liabilities', 'credit', 40),
    ('ifrs-full:LeaseLiabilities', 'Lease liabilities', 'fp_liabilities', 'credit', 41),
    ('ifrs-full:DeferredTaxLiabilities', 'Deferred tax liabilities', 'fp_liabilities', 'credit', 42),
    ('ifrs-full:Provisions', 'Provisions', 'fp_liabilities', 'credit', 43),
    ('ifrs-full:TradeAndOtherCurrentPayables', 'Trade and other current payables', 'fp_liabilities', 'credit', 44),
    ('ifrs-full:CurrentTaxLiabilities', 'Current tax liabilities', 'fp_liabilities', 'credit', 45),
    ('ifrs-full:ShorttermBorrowings', 'Short-term borrowings', 'fp_liabilities', 'credit', 46),
    ('ifrs-full:OtherCurrentNonfinancialLiabilities', 'Other current non-financial liabilities', 'fp_liabilities', 'credit', 47),
    ('ifrs-full:Revenue', 'Revenue', 'pl', 'credit', 50),
    ('ifrs-full:CostOfSales', 'Cost of sales', 'pl', 'debit', 51),
    ('ifrs-full:OtherIncome', 'Other income', 'pl', 'credit', 52),
    ('ifrs-full:DistributionCosts', 'Distribution costs', 'pl', 'debit', 53),
    ('ifrs-full:AdministrativeExpense', 'Administrative expenses', 'pl', 'debit', 54),
    ('ifrs-full:OtherGainsLosses', 'Other gains (losses)', 'pl', 'credit', 55),
    ('ifrs-full:FinanceIncome', 'Finance income', 'pl', 'credit', 56),
    ('ifrs-full:FinanceCosts', 'Finance costs', 'pl', 'debit', 57),
    ('ifrs-full:IncomeTaxExpenseContinuingOperations', 'Income tax expense', 'pl', 'debit', 58)
  ) v(concept, label, statement, balance, sort_order);
$function$;

-- Default suggestion for an account from its code and type (the seeded chart of accounts uses 4-digit ranges).
CREATE FUNCTION accounting.ixbrl_default_concept(p_code text, p_name text, p_type text)
 RETURNS text LANGUAGE sql IMMUTABLE SET search_path TO ''
AS $function$
  SELECT CASE
    WHEN p_name ~* 'right[- ]of[- ]use' THEN 'ifrs-full:RightofuseAssets'
    WHEN p_name ~* 'goodwill' THEN 'ifrs-full:Goodwill'
    WHEN p_name ~* 'intangible|software|patent|trademark' AND p_type = 'asset' THEN 'ifrs-full:IntangibleAssetsOtherThanGoodwill'
    WHEN p_name ~* 'lease liabilit' THEN 'ifrs-full:LeaseLiabilities'
    WHEN p_name ~* 'deferred tax' AND p_type = 'liability' THEN 'ifrs-full:DeferredTaxLiabilities'
    WHEN p_name ~* 'deferred tax' AND p_type = 'asset' THEN 'ifrs-full:DeferredTaxAssets'
    WHEN p_name ~* 'provision|end of service' AND p_type = 'liability' THEN 'ifrs-full:Provisions'
    WHEN p_name ~* 'income tax|tax expense' AND p_type = 'expense' THEN 'ifrs-full:IncomeTaxExpenseContinuingOperations'
    WHEN p_name ~* 'interest expense|finance cost' THEN 'ifrs-full:FinanceCosts'
    WHEN p_name ~* 'interest income|finance income' THEN 'ifrs-full:FinanceIncome'
    WHEN p_name ~* 'reserve' AND p_type = 'equity' THEN 'ifrs-full:OtherReserves'
    WHEN p_name ~* 'retained' THEN 'ifrs-full:RetainedEarnings'
    WHEN p_name ~* 'borrowing|loan' AND p_type = 'liability' THEN 'ifrs-full:LongtermBorrowings'
    WHEN p_type = 'asset' AND p_code ~ '^1[01]' THEN 'ifrs-full:CashAndCashEquivalents'
    WHEN p_type = 'asset' AND p_code ~ '^1[23]' THEN 'ifrs-full:TradeAndOtherCurrentReceivables'
    WHEN p_type = 'asset' AND p_code ~ '^14' THEN 'ifrs-full:Inventories'
    WHEN p_type = 'asset' AND p_code ~ '^1[5-7]' THEN 'ifrs-full:PropertyPlantAndEquipment'
    WHEN p_type = 'asset' AND p_code ~ '^18' THEN 'ifrs-full:IntangibleAssetsOtherThanGoodwill'
    WHEN p_type = 'asset' THEN 'ifrs-full:OtherCurrentFinancialAssets'
    WHEN p_type = 'liability' AND p_code ~ '^21' THEN 'ifrs-full:CurrentTaxLiabilities'
    WHEN p_type = 'liability' AND p_code ~ '^22' THEN 'ifrs-full:OtherCurrentNonfinancialLiabilities'
    WHEN p_type = 'liability' AND p_code ~ '^26' THEN 'ifrs-full:LeaseLiabilities'
    WHEN p_type = 'liability' AND p_code ~ '^27' THEN 'ifrs-full:DeferredTaxLiabilities'
    WHEN p_type = 'liability' THEN 'ifrs-full:TradeAndOtherCurrentPayables'
    WHEN p_type = 'equity' AND p_code ~ '^30' THEN 'ifrs-full:IssuedCapital'
    WHEN p_type = 'equity' AND p_code ~ '^31' THEN 'ifrs-full:RetainedEarnings'
    WHEN p_type = 'equity' THEN 'ifrs-full:OtherReserves'
    WHEN p_type = 'revenue' AND p_code ~ '^4[0-4]' THEN 'ifrs-full:Revenue'
    WHEN p_type = 'revenue' THEN 'ifrs-full:OtherIncome'
    WHEN p_type = 'expense' AND p_code ~ '^5' THEN 'ifrs-full:CostOfSales'
    WHEN p_type = 'expense' AND p_code ~ '^7' THEN 'ifrs-full:OtherGainsLosses'
    WHEN p_type = 'expense' AND p_code ~ '^8' THEN 'ifrs-full:FinanceCosts'
    WHEN p_type = 'expense' AND p_code ~ '^9' THEN 'ifrs-full:IncomeTaxExpenseContinuingOperations'
    WHEN p_type = 'expense' THEN 'ifrs-full:AdministrativeExpense'
    ELSE NULL END;
$function$;

CREATE FUNCTION accounting.save_ixbrl_entity(p_tenant uuid, p_lei text, p_legal_name text, p_country text,
  p_currency text, p_decimals int, p_framework text, p_period_start date, p_period_end date)
 RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  INSERT INTO accounting.ixbrl_entity (tenant_id, lei, legal_name, country, presentation_currency, decimals, framework,
    period_start, period_end, updated_by)
  VALUES (p_tenant, nullif(upper(trim(p_lei)), ''), nullif(trim(p_legal_name), ''), nullif(upper(trim(p_country)), ''),
    nullif(upper(trim(p_currency)), ''), coalesce(p_decimals, 0), coalesce(p_framework, 'esef'),
    p_period_start, p_period_end, auth.uid())
  ON CONFLICT (tenant_id) DO UPDATE SET lei = excluded.lei, legal_name = excluded.legal_name, country = excluded.country,
    presentation_currency = excluded.presentation_currency, decimals = excluded.decimals, framework = excluded.framework,
    period_start = excluded.period_start, period_end = excluded.period_end,
    updated_by = excluded.updated_by, updated_at = now();
END;
$function$;

-- p_concept NULL or '' resets the account to its default suggestion.
CREATE FUNCTION accounting.save_ixbrl_tag(p_tenant uuid, p_account uuid, p_concept text)
 RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF NOT EXISTS (SELECT 1 FROM accounting.accounts WHERE id = p_account AND tenant_id = p_tenant) THEN
    RAISE EXCEPTION 'Account not found';
  END IF;
  IF coalesce(trim(p_concept), '') = '' THEN
    DELETE FROM accounting.ixbrl_tag_map WHERE tenant_id = p_tenant AND account_id = p_account;
    RETURN;
  END IF;
  IF p_concept <> 'ifrs-full:None' AND NOT EXISTS (SELECT 1 FROM accounting.ixbrl_concepts() c WHERE c.concept = p_concept) THEN
    RAISE EXCEPTION 'Unknown taxonomy concept %', p_concept;
  END IF;
  INSERT INTO accounting.ixbrl_tag_map (tenant_id, account_id, concept, updated_by)
  VALUES (p_tenant, p_account, p_concept, auth.uid())
  ON CONFLICT (tenant_id, account_id) DO UPDATE SET concept = excluded.concept, updated_by = excluded.updated_by, updated_at = now();
END;
$function$;

-- Facts for current (D0/I0) and comparative (D1/I1) periods; I2 is the comparative opening instant.
-- 'ifrs-full:None' in the map deliberately leaves an account untagged.
CREATE FUNCTION accounting.ixbrl_facts(p_tenant uuid, p_from date, p_to date)
 RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  v_ent accounting.ixbrl_entity;
  v_pfrom DATE := (p_from - interval '1 year')::date;
  v_pto DATE := p_from - 1;
  v_facts jsonb; v_accounts jsonb; v_issues jsonb := '[]'::jsonb;
  v_ctx jsonb; v_tot jsonb := '{}'::jsonb;
  r record;
  k text;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF p_from IS NULL OR p_to IS NULL OR p_from > p_to THEN RAISE EXCEPTION 'Choose a valid reporting period'; END IF;
  SELECT * INTO v_ent FROM accounting.ixbrl_entity WHERE tenant_id = p_tenant;

  CREATE TEMP TABLE IF NOT EXISTS pg_temp.ix_acc (account_id uuid, code text, name text, type text, concept text,
    is_override boolean, i0 numeric, i1 numeric, i2 numeric, d0 numeric, d1 numeric) ON COMMIT DROP;
  TRUNCATE pg_temp.ix_acc;

  -- Natural balances (debit minus credit) at each instant via accounting.trial_balance.
  INSERT INTO pg_temp.ix_acc
  SELECT a.id, a.code, a.name, a.type,
    CASE WHEN m.concept = 'ifrs-full:None' THEN NULL ELSE coalesce(m.concept, accounting.ixbrl_default_concept(a.code, a.name, a.type)) END,
    m.concept IS NOT NULL,
    coalesce(t0.debit - t0.credit, 0), coalesce(t1.debit - t1.credit, 0), coalesce(t2.debit - t2.credit, 0), 0, 0
  FROM accounting.accounts a
  LEFT JOIN accounting.ixbrl_tag_map m ON m.tenant_id = p_tenant AND m.account_id = a.id
  LEFT JOIN accounting.trial_balance(p_tenant, p_to) t0 ON t0.account_id = a.id
  LEFT JOIN accounting.trial_balance(p_tenant, v_pto) t1 ON t1.account_id = a.id
  LEFT JOIN accounting.trial_balance(p_tenant, v_pfrom - 1) t2 ON t2.account_id = a.id
  WHERE a.tenant_id = p_tenant;
  UPDATE pg_temp.ix_acc SET d0 = i0 - i1, d1 = i1 - i2;

  -- Per-concept values in presentation sign (credit concepts flipped). Revenue/expense balances
  -- that have not been closed are rolled into retained earnings at each instant.
  WITH c AS (SELECT * FROM accounting.ixbrl_concepts()),
  bs AS (
    SELECT c.concept, c.balance, c.statement, c.sort_order,
      sum(CASE WHEN c.balance = 'debit' THEN x.i0 ELSE -x.i0 END) i0,
      sum(CASE WHEN c.balance = 'debit' THEN x.i1 ELSE -x.i1 END) i1,
      sum(CASE WHEN c.balance = 'debit' THEN x.i2 ELSE -x.i2 END) i2,
      sum(CASE WHEN c.balance = 'debit' THEN x.d0 ELSE -x.d0 END) d0,
      sum(CASE WHEN c.balance = 'debit' THEN x.d1 ELSE -x.d1 END) d1
    FROM c JOIN pg_temp.ix_acc x ON x.concept = c.concept
    GROUP BY c.concept, c.balance, c.statement, c.sort_order)
  SELECT coalesce(jsonb_agg(jsonb_build_object('concept', bs.concept, 'label', c2.label, 'statement', bs.statement,
      'balance', bs.balance, 'sort_order', bs.sort_order,
      'values', CASE WHEN bs.statement = 'pl'
        THEN jsonb_build_object('D0', round(bs.d0, 2), 'D1', round(bs.d1, 2))
        ELSE jsonb_build_object('I0', round(bs.i0, 2), 'I1', round(bs.i1, 2), 'I2', round(bs.i2, 2)) END)
      ORDER BY bs.sort_order), '[]'::jsonb)
  INTO v_facts
  FROM bs JOIN c c2 ON c2.concept = bs.concept;

  -- Unclosed P&L (credit-positive) at each instant, and profit for each period.
  SELECT jsonb_build_object(
    'pl_i0', -coalesce(sum(i0) FILTER (WHERE type IN ('revenue', 'expense')), 0),
    'pl_i1', -coalesce(sum(i1) FILTER (WHERE type IN ('revenue', 'expense')), 0),
    'pl_i2', -coalesce(sum(i2) FILTER (WHERE type IN ('revenue', 'expense')), 0),
    'profit_d0', -coalesce(sum(d0) FILTER (WHERE type IN ('revenue', 'expense')), 0),
    'profit_d1', -coalesce(sum(d1) FILTER (WHERE type IN ('revenue', 'expense')), 0),
    'assets_i0', coalesce(sum(i0) FILTER (WHERE type = 'asset'), 0),
    'assets_i1', coalesce(sum(i1) FILTER (WHERE type = 'asset'), 0),
    'assets_i2', coalesce(sum(i2) FILTER (WHERE type = 'asset'), 0),
    'liab_i0', -coalesce(sum(i0) FILTER (WHERE type = 'liability'), 0),
    'liab_i1', -coalesce(sum(i1) FILTER (WHERE type = 'liability'), 0),
    'liab_i2', -coalesce(sum(i2) FILTER (WHERE type = 'liability'), 0),
    'eq_i0', -coalesce(sum(i0) FILTER (WHERE type = 'equity'), 0),
    'eq_i1', -coalesce(sum(i1) FILTER (WHERE type = 'equity'), 0),
    'eq_i2', -coalesce(sum(i2) FILTER (WHERE type = 'equity'), 0))
  INTO v_tot FROM pg_temp.ix_acc;

  -- Roll unclosed P&L into the retained earnings fact.
  IF NOT EXISTS (SELECT 1 FROM jsonb_array_elements(v_facts) f WHERE f->>'concept' = 'ifrs-full:RetainedEarnings') THEN
    v_facts := v_facts || jsonb_build_array(jsonb_build_object('concept', 'ifrs-full:RetainedEarnings', 'label', 'Retained earnings',
      'statement', 'fp_equity', 'balance', 'credit', 'sort_order', 31, 'values', jsonb_build_object('I0', 0, 'I1', 0, 'I2', 0)));
  END IF;
  SELECT jsonb_agg(CASE WHEN f->>'concept' = 'ifrs-full:RetainedEarnings' THEN
      jsonb_set(f, '{values}', jsonb_build_object(
        'I0', round((f->'values'->>'I0')::numeric + (v_tot->>'pl_i0')::numeric, 2),
        'I1', round((f->'values'->>'I1')::numeric + (v_tot->>'pl_i1')::numeric, 2),
        'I2', round((f->'values'->>'I2')::numeric + (v_tot->>'pl_i2')::numeric, 2)))
    ELSE f END ORDER BY (f->>'sort_order')::int)
  INTO v_facts FROM jsonb_array_elements(v_facts) f;

  -- Totals and subtotals (computed from tagged facts so the document is internally consistent).
  WITH f AS (SELECT f->>'statement' st, f->'values' v FROM jsonb_array_elements(v_facts) f),
  s AS (SELECT st,
      sum((v->>'I0')::numeric) i0, sum((v->>'I1')::numeric) i1, sum((v->>'I2')::numeric) i2,
      sum((v->>'D0')::numeric) d0, sum((v->>'D1')::numeric) d1
    FROM f GROUP BY st)
  SELECT v_tot || jsonb_build_object(
    'tag_assets', jsonb_build_object('I0', coalesce((SELECT i0 FROM s WHERE st = 'fp_assets'), 0), 'I1', coalesce((SELECT i1 FROM s WHERE st = 'fp_assets'), 0)),
    'tag_liabilities', jsonb_build_object('I0', coalesce((SELECT i0 FROM s WHERE st = 'fp_liabilities'), 0), 'I1', coalesce((SELECT i1 FROM s WHERE st = 'fp_liabilities'), 0)),
    'tag_equity', jsonb_build_object('I0', coalesce((SELECT i0 FROM s WHERE st = 'fp_equity'), 0), 'I1', coalesce((SELECT i1 FROM s WHERE st = 'fp_equity'), 0), 'I2', coalesce((SELECT i2 FROM s WHERE st = 'fp_equity'), 0)))
  INTO v_tot;

  -- Validation.
  IF v_ent.lei IS NULL THEN
    v_issues := v_issues || jsonb_build_object('severity', 'error', 'code', 'missing_lei', 'message', 'Add the entity''s Legal Entity Identifier (LEI). It identifies the reporting entity in every context.');
  END IF;
  IF v_ent.legal_name IS NULL THEN
    v_issues := v_issues || jsonb_build_object('severity', 'warning', 'code', 'missing_name', 'message', 'Add the legal name of the reporting entity.');
  END IF;
  FOR r IN SELECT * FROM pg_temp.ix_acc WHERE concept IS NULL AND (i0 <> 0 OR i1 <> 0 OR d0 <> 0) ORDER BY code LOOP
    v_issues := v_issues || jsonb_build_object('severity', 'error', 'code', 'untagged', 'account_id', r.account_id,
      'message', format('Account %s %s has a balance but no taxonomy tag.', r.code, r.name));
  END LOOP;
  FOREACH k IN ARRAY ARRAY['I0', 'I1'] LOOP
    IF abs((v_tot->'tag_assets'->>k)::numeric - (v_tot->'tag_liabilities'->>k)::numeric - (v_tot->'tag_equity'->>k)::numeric) > 0.005 THEN
      v_issues := v_issues || jsonb_build_object('severity', 'error', 'code', 'bs_unbalanced',
        'message', format('Statement of financial position does not balance at %s: assets %s, liabilities plus equity %s.',
          CASE k WHEN 'I0' THEN p_to ELSE v_pto END, v_tot->'tag_assets'->>k,
          (v_tot->'tag_liabilities'->>k)::numeric + (v_tot->'tag_equity'->>k)::numeric));
    END IF;
  END LOOP;
  -- Balance-type check: each account's natural balance should match its concept's balance type.
  FOR r IN SELECT x.code, x.name, x.concept, c.balance, x.i0, x.d0 FROM pg_temp.ix_acc x JOIN accounting.ixbrl_concepts() c ON c.concept = x.concept
    WHERE (c.balance = 'debit' AND x.type IN ('liability', 'equity', 'revenue')) OR (c.balance = 'credit' AND x.type IN ('asset', 'expense'))
    ORDER BY x.code LOOP
    v_issues := v_issues || jsonb_build_object('severity', 'warning', 'code', 'balance_type',
      'message', format('Account %s %s is mapped to %s, a %s concept. Check the mapping.', r.code, r.name, r.concept, r.balance));
  END LOOP;
  -- Sign errors: a reported fact that is negative where the concept is normally positive.
  FOR r IN SELECT f->>'concept' concept, f->>'label' label, e.key ctx, e.value::numeric val
    FROM jsonb_array_elements(v_facts) f, jsonb_each_text(f->'values') e
    WHERE e.value::numeric < 0 AND e.key IN ('I0', 'I1', 'D0', 'D1')
      AND f->>'concept' NOT IN ('ifrs-full:RetainedEarnings', 'ifrs-full:OtherReserves', 'ifrs-full:OtherGainsLosses') LOOP
    v_issues := v_issues || jsonb_build_object('severity', 'warning', 'code', 'sign',
      'message', format('%s is negative (%s) for the %s period. Negative values are tagged with sign="-"; check the sign is correct.',
        r.label, r.val, CASE WHEN r.ctx IN ('I0', 'D0') THEN 'current' ELSE 'comparative' END));
  END LOOP;

  SELECT coalesce(jsonb_agg(jsonb_build_object('account_id', account_id, 'code', code, 'name', name, 'type', type,
      'concept', concept, 'suggested', accounting.ixbrl_default_concept(code, name, type), 'is_override', is_override,
      'balance', round(i0, 2), 'movement', round(d0, 2)) ORDER BY code), '[]'::jsonb)
  INTO v_accounts FROM pg_temp.ix_acc;

  v_ctx := jsonb_build_object(
    'D0', jsonb_build_object('type', 'duration', 'start', p_from, 'end', p_to),
    'D1', jsonb_build_object('type', 'duration', 'start', v_pfrom, 'end', v_pto),
    'I0', jsonb_build_object('type', 'instant', 'date', p_to),
    'I1', jsonb_build_object('type', 'instant', 'date', v_pto),
    'I2', jsonb_build_object('type', 'instant', 'date', v_pfrom - 1));

  RETURN jsonb_build_object(
    'entity', jsonb_build_object('lei', v_ent.lei, 'legal_name', v_ent.legal_name, 'country', v_ent.country,
      'currency', coalesce(v_ent.presentation_currency, accounting.base_currency(p_tenant)),
      'decimals', coalesce(v_ent.decimals, 0), 'framework', coalesce(v_ent.framework, 'esef'),
      'period_start', v_ent.period_start, 'period_end', v_ent.period_end),
    'contexts', v_ctx,
    'facts', v_facts,
    'totals', v_tot,
    'accounts', v_accounts,
    'concepts', (SELECT jsonb_agg(jsonb_build_object('concept', concept, 'label', label, 'statement', statement, 'balance', balance) ORDER BY sort_order) FROM accounting.ixbrl_concepts()),
    'issues', v_issues);
END;
$function$;

REVOKE ALL ON FUNCTION accounting.ixbrl_concepts() FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION accounting.ixbrl_default_concept(text, text, text) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION accounting.save_ixbrl_entity(uuid, text, text, text, text, int, text, date, date) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION accounting.save_ixbrl_tag(uuid, uuid, text) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION accounting.ixbrl_facts(uuid, date, date) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION accounting.ixbrl_concepts() TO authenticated;
GRANT EXECUTE ON FUNCTION accounting.ixbrl_default_concept(text, text, text) TO authenticated;
GRANT EXECUTE ON FUNCTION accounting.save_ixbrl_entity(uuid, text, text, text, text, int, text, date, date) TO authenticated;
GRANT EXECUTE ON FUNCTION accounting.save_ixbrl_tag(uuid, uuid, text) TO authenticated;
GRANT EXECUTE ON FUNCTION accounting.ixbrl_facts(uuid, date, date) TO authenticated;

NOTIFY pgrst, 'reload schema';
