-- Run after supabase-migration-086.
-- IAS 1 statement of changes in equity and other comprehensive income.
--   Equity transactions: issue shares (Dr bank / Cr 3200 Share Capital), declare a dividend
--   (Dr 3100 Retained Earnings / Cr 2800 Dividends Payable) and pay it (Dr 2800 / Cr bank).
--   OCI items: a gain posts Dr <balance-sheet account> / Cr 3300 Other Reserves, a loss the reverse,
--   labelled revaluation surplus, FX translation, FVOCI or defined benefit remeasurement.
--   accounting.statement_of_changes_in_equity and accounting.comprehensive_income read the ledger.
-- Owners and admins write; members read. Everything posts through accounting.insert_entry.

INSERT INTO accounting.accounts (tenant_id, code, name, type, is_system, is_cash)
SELECT t.id, a.code, a.name, a.type, true, false FROM public.tenants t
CROSS JOIN (VALUES ('3200', 'Share Capital', 'equity'), ('3300', 'Other Reserves (OCI)', 'equity'),
  ('3400', 'Dividends Declared', 'equity'), ('2800', 'Dividends Payable', 'liability')) a(code, name, type)
ON CONFLICT (tenant_id, code) DO NOTHING;

CREATE TABLE accounting.equity_transactions (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  kind TEXT NOT NULL CHECK (kind IN ('share_issue', 'dividend_declared', 'dividend_paid')),
  amount NUMERIC(14, 2) NOT NULL CHECK (amount > 0),
  txn_date DATE NOT NULL,
  cash_account_id UUID REFERENCES accounting.accounts(id),
  shares NUMERIC(18, 4) CHECK (shares > 0),
  note TEXT CHECK (length(note) <= 500),
  entry_id UUID REFERENCES accounting.journal_entries(id),
  created_by UUID,
  created_at TIMESTAMP DEFAULT now()
);
CREATE INDEX idx_equity_transactions_tenant ON accounting.equity_transactions (tenant_id, txn_date);

CREATE TABLE accounting.oci_items (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  category TEXT NOT NULL CHECK (category IN ('revaluation_surplus', 'fx_translation', 'fvoci', 'db_remeasurement')),
  amount NUMERIC(14, 2) NOT NULL CHECK (amount <> 0),   -- positive gain, negative loss
  item_date DATE NOT NULL,
  counter_account_id UUID NOT NULL REFERENCES accounting.accounts(id),
  note TEXT CHECK (length(note) <= 500),
  entry_id UUID REFERENCES accounting.journal_entries(id),
  created_by UUID,
  created_at TIMESTAMP DEFAULT now()
);
CREATE INDEX idx_oci_items_tenant ON accounting.oci_items (tenant_id, item_date);

ALTER TABLE accounting.equity_transactions ENABLE ROW LEVEL SECURITY;
ALTER TABLE accounting.oci_items ENABLE ROW LEVEL SECURITY;
CREATE POLICY tenant_rows ON accounting.equity_transactions FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = (select auth.uid())));
CREATE POLICY tenant_rows ON accounting.oci_items FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = (select auth.uid())));
GRANT SELECT ON accounting.equity_transactions, accounting.oci_items TO authenticated;
CREATE TRIGGER audit_row AFTER INSERT OR UPDATE OR DELETE ON accounting.equity_transactions
  FOR EACH ROW EXECUTE FUNCTION accounting.audit_row();
CREATE TRIGGER audit_row AFTER INSERT OR UPDATE OR DELETE ON accounting.oci_items
  FOR EACH ROW EXECUTE FUNCTION accounting.audit_row();

-- Seeds the four accounts for a company created after this migration
CREATE FUNCTION accounting.ensure_equity_accounts(p_tenant uuid)
 RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
BEGIN
  INSERT INTO accounting.accounts (tenant_id, code, name, type, is_system, is_cash)
  SELECT p_tenant, a.code, a.name, a.type, true, false
  FROM (VALUES ('3200', 'Share Capital', 'equity'), ('3300', 'Other Reserves (OCI)', 'equity'),
    ('3400', 'Dividends Declared', 'equity'), ('2800', 'Dividends Payable', 'liability')) a(code, name, type)
  ON CONFLICT (tenant_id, code) DO NOTHING;
END;
$function$;

CREATE FUNCTION accounting.record_equity_transaction(p_tenant uuid, p_kind text, p_amount numeric, p_date date,
  p_cash_account uuid, p_shares numeric, p_note text)
 RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  v_amt NUMERIC := round(p_amount, 2);
  v_payable NUMERIC;
  v_lines JSONB;
  v_memo TEXT;
  v_entry UUID;
  v_id UUID := gen_random_uuid();
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  PERFORM accounting.ensure_equity_accounts(p_tenant);
  IF p_kind IS NULL OR p_kind NOT IN ('share_issue', 'dividend_declared', 'dividend_paid') THEN
    RAISE EXCEPTION 'Unknown equity transaction';
  END IF;
  IF v_amt IS NULL OR v_amt <= 0 THEN
    RAISE EXCEPTION 'Enter an amount above zero';
  END IF;
  IF p_date IS NULL OR p_date > current_date THEN
    RAISE EXCEPTION 'Choose a date that is not in the future';
  END IF;
  IF p_shares IS NOT NULL AND p_shares <= 0 THEN
    RAISE EXCEPTION 'The number of shares must be above zero';
  END IF;
  IF p_kind IN ('share_issue', 'dividend_paid') AND NOT EXISTS (
    SELECT 1 FROM accounting.accounts WHERE id = p_cash_account AND tenant_id = p_tenant AND is_cash AND is_active) THEN
    RAISE EXCEPTION 'Choose the bank account';
  END IF;
  IF p_kind = 'dividend_paid' THEN
    PERFORM pg_advisory_xact_lock(hashtextextended(p_tenant::text || ':dividends', 0));
    v_payable := coalesce((SELECT sum(l.credit - l.debit) FROM accounting.journal_lines l
      WHERE l.tenant_id = p_tenant AND l.account_id = accounting.account_by_code(p_tenant, '2800')), 0);
    IF v_amt > v_payable THEN
      RAISE EXCEPTION 'Only % of declared dividends is unpaid', v_payable;
    END IF;
  END IF;

  IF p_kind = 'share_issue' THEN
    v_lines := jsonb_build_array(jsonb_build_object('account_id', p_cash_account, 'debit', v_amt),
      jsonb_build_object('account_id', accounting.account_by_code(p_tenant, '3200'), 'credit', v_amt));
    v_memo := 'Share issue' || coalesce(' (' || trim(to_char(p_shares, 'FM999999999990.####')) || ' shares)', '');
  ELSIF p_kind = 'dividend_declared' THEN
    v_lines := jsonb_build_array(jsonb_build_object('account_id', accounting.account_by_code(p_tenant, '3100'), 'debit', v_amt),
      jsonb_build_object('account_id', accounting.account_by_code(p_tenant, '2800'), 'credit', v_amt));
    v_memo := 'Dividend declared';
  ELSE
    v_lines := jsonb_build_array(jsonb_build_object('account_id', accounting.account_by_code(p_tenant, '2800'), 'debit', v_amt),
      jsonb_build_object('account_id', p_cash_account, 'credit', v_amt));
    v_memo := 'Dividend paid';
  END IF;

  v_entry := accounting.insert_entry(p_tenant, p_date, v_memo || coalesce(' - ' || nullif(trim(p_note), ''), ''),
    CASE WHEN p_kind = 'share_issue' THEN 'equity' ELSE 'dividend' END, v_id, NULL, v_lines);
  INSERT INTO accounting.equity_transactions (id, tenant_id, kind, amount, txn_date, cash_account_id, shares, note, entry_id, created_by)
    VALUES (v_id, p_tenant, p_kind, v_amt, p_date, CASE WHEN p_kind <> 'dividend_declared' THEN p_cash_account END,
      p_shares, nullif(trim(p_note), ''), v_entry, auth.uid());
  RETURN v_id;
END;
$function$;

CREATE FUNCTION accounting.record_oci_item(p_tenant uuid, p_category text, p_amount numeric, p_date date,
  p_counter_account uuid, p_note text)
 RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  v_amt NUMERIC := round(p_amount, 2);
  v_reserve UUID;
  v_lines JSONB;
  v_entry UUID;
  v_id UUID := gen_random_uuid();
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  PERFORM accounting.ensure_equity_accounts(p_tenant);
  v_reserve := accounting.account_by_code(p_tenant, '3300');
  IF p_category IS NULL OR p_category NOT IN ('revaluation_surplus', 'fx_translation', 'fvoci', 'db_remeasurement') THEN
    RAISE EXCEPTION 'Choose what kind of OCI item this is';
  END IF;
  IF v_amt IS NULL OR v_amt = 0 THEN
    RAISE EXCEPTION 'Enter a gain (positive) or a loss (negative)';
  END IF;
  IF p_date IS NULL OR p_date > current_date THEN
    RAISE EXCEPTION 'Choose a date that is not in the future';
  END IF;
  IF p_counter_account = v_reserve OR NOT EXISTS (SELECT 1 FROM accounting.accounts WHERE id = p_counter_account
    AND tenant_id = p_tenant AND type IN ('asset', 'liability') AND is_active) THEN
    RAISE EXCEPTION 'Choose the asset or liability that was remeasured';
  END IF;

  IF v_amt > 0 THEN
    v_lines := jsonb_build_array(jsonb_build_object('account_id', p_counter_account, 'debit', v_amt),
      jsonb_build_object('account_id', v_reserve, 'credit', v_amt));
  ELSE
    v_lines := jsonb_build_array(jsonb_build_object('account_id', v_reserve, 'debit', -v_amt),
      jsonb_build_object('account_id', p_counter_account, 'credit', -v_amt));
  END IF;
  v_entry := accounting.insert_entry(p_tenant, p_date,
    'OCI ' || CASE WHEN v_amt > 0 THEN 'gain' ELSE 'loss' END || ': ' || CASE p_category
      WHEN 'revaluation_surplus' THEN 'revaluation surplus' WHEN 'fx_translation' THEN 'FX translation'
      WHEN 'fvoci' THEN 'fair value through OCI' ELSE 'defined benefit remeasurement' END
      || coalesce(' - ' || nullif(trim(p_note), ''), ''), 'oci', v_id, NULL, v_lines);
  INSERT INTO accounting.oci_items (id, tenant_id, category, amount, item_date, counter_account_id, note, entry_id, created_by)
    VALUES (v_id, p_tenant, p_category, v_amt, p_date, p_counter_account, nullif(trim(p_note), ''), v_entry, auth.uid());
  RETURN v_id;
END;
$function$;

-- Equity component of an account: share_capital, retained_earnings (3100, 3400 and all unclosed P&L),
-- other_reserves (3300) and owner_equity (3000 and any other equity account)
CREATE FUNCTION accounting.equity_component(p_code text, p_type text)
 RETURNS text LANGUAGE sql IMMUTABLE SET search_path TO ''
AS $function$
  SELECT CASE WHEN p_type IN ('revenue', 'expense') OR p_code IN ('3100', '3400') THEN 'retained_earnings'
    WHEN p_code = '3200' THEN 'share_capital' WHEN p_code = '3300' THEN 'other_reserves'
    WHEN p_type = 'equity' THEN 'owner_equity' END;
$function$;

CREATE FUNCTION accounting.statement_of_changes_in_equity(p_tenant uuid, p_from date, p_to date)
 RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  v_rows JSONB;
  v_total JSONB;
  v_bs NUMERIC;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF p_from IS NULL OR p_to IS NULL OR p_from > p_to THEN
    RAISE EXCEPTION 'Choose a period whose start is on or before its end';
  END IF;

  WITH lines AS (
    SELECT accounting.equity_component(a.code, a.type) AS component, a.type, e.entry_date, e.source_type,
      l.credit - l.debit AS amount
    FROM accounting.journal_lines l
    JOIN accounting.journal_entries e ON e.id = l.entry_id
    JOIN accounting.accounts a ON a.id = l.account_id
    WHERE l.tenant_id = p_tenant AND a.type IN ('equity', 'revenue', 'expense') AND e.entry_date <= p_to
  ), agg AS (
    SELECT c.component, c.ord,
      coalesce(sum(amount) FILTER (WHERE entry_date < p_from), 0) AS opening,
      -- the year-end close only moves P&L into 3100 inside this component, so it nets to nil and is left out
      coalesce(sum(amount) FILTER (WHERE entry_date >= p_from AND type IN ('revenue', 'expense') AND source_type <> 'closing'), 0) AS profit,
      coalesce(sum(amount) FILTER (WHERE entry_date >= p_from AND type = 'equity' AND source_type = 'oci'), 0) AS oci,
      coalesce(sum(amount) FILTER (WHERE entry_date >= p_from AND type = 'equity' AND source_type = 'dividend'), 0) AS dividends,
      coalesce(sum(amount) FILTER (WHERE entry_date >= p_from AND type = 'equity' AND source_type = 'equity'), 0) AS share_issues,
      coalesce(sum(amount), 0) AS closing
    FROM (VALUES ('share_capital', 1), ('retained_earnings', 2), ('other_reserves', 3), ('owner_equity', 4)) c(component, ord)
    LEFT JOIN lines ON lines.component = c.component
    GROUP BY c.component, c.ord
  ), full_rows AS (
    SELECT *, closing - opening - profit - oci - dividends - share_issues AS other FROM agg
  )
  SELECT jsonb_agg(jsonb_build_object('component', component, 'opening', opening, 'profit', profit, 'oci', oci,
      'dividends', dividends, 'share_issues', share_issues, 'other', other, 'closing', closing) ORDER BY ord),
    jsonb_build_object('opening', sum(opening), 'profit', sum(profit), 'oci', sum(oci), 'dividends', sum(dividends),
      'share_issues', sum(share_issues), 'other', sum(other), 'closing', sum(closing))
  INTO v_rows, v_total FROM full_rows;

  v_bs := (accounting.balance_sheet(p_tenant, p_to)->>'total_equity')::numeric;
  RETURN jsonb_build_object('from', p_from, 'to', p_to, 'components', v_rows, 'total', v_total,
    'balance_sheet_equity', v_bs, 'reconciles', (v_total->>'closing')::numeric = v_bs);
END;
$function$;

CREATE FUNCTION accounting.comprehensive_income(p_tenant uuid, p_from date, p_to date)
 RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  v_profit NUMERIC;
  v_oci JSONB;
  v_oci_total NUMERIC;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF p_from IS NULL OR p_to IS NULL OR p_from > p_to THEN
    RAISE EXCEPTION 'Choose a period whose start is on or before its end';
  END IF;
  v_profit := (accounting.profit_and_loss(p_tenant, p_from, p_to)->>'net_income')::numeric;

  WITH cats AS (
    SELECT c.category, c.label, c.ord, c.reclassifiable,
      coalesce((SELECT sum(l.credit - l.debit) FROM accounting.oci_items o
        JOIN accounting.journal_lines l ON l.entry_id = o.entry_id AND l.account_id = accounting.account_by_code(p_tenant, '3300')
        WHERE o.tenant_id = p_tenant AND o.category = c.category AND o.item_date BETWEEN p_from AND p_to), 0) AS amount
    FROM (VALUES ('revaluation_surplus', 'Revaluation surplus', 1, false), ('db_remeasurement', 'Remeasurement of defined benefit plans', 2, false),
      ('fvoci', 'Fair value through OCI', 3, true), ('fx_translation', 'Foreign currency translation', 4, true)) c(category, label, ord, reclassifiable)
  )
  SELECT jsonb_agg(jsonb_build_object('category', category, 'label', label, 'amount', amount,
      'may_be_reclassified', reclassifiable) ORDER BY ord), sum(amount)
  INTO v_oci, v_oci_total FROM cats;

  RETURN jsonb_build_object('from', p_from, 'to', p_to, 'profit', v_profit, 'oci', v_oci, 'total_oci', v_oci_total,
    'total_comprehensive_income', v_profit + v_oci_total);
END;
$function$;

CREATE FUNCTION accounting.equity_overview(p_tenant uuid)
 RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
BEGIN
  PERFORM accounting.require_member(p_tenant);
  RETURN jsonb_build_object(
    'transactions', coalesce((SELECT jsonb_agg(jsonb_build_object('id', t.id, 'kind', t.kind, 'amount', t.amount, 'date', t.txn_date,
        'shares', t.shares, 'note', t.note) ORDER BY t.txn_date DESC, t.created_at DESC)
      FROM (SELECT * FROM accounting.equity_transactions WHERE tenant_id = p_tenant ORDER BY txn_date DESC, created_at DESC LIMIT 50) t), '[]'),
    'oci_items', coalesce((SELECT jsonb_agg(jsonb_build_object('id', o.id, 'category', o.category, 'amount', o.amount, 'date', o.item_date,
        'account', a.code || ' ' || a.name, 'note', o.note) ORDER BY o.item_date DESC, o.created_at DESC)
      FROM (SELECT * FROM accounting.oci_items WHERE tenant_id = p_tenant ORDER BY item_date DESC, created_at DESC LIMIT 50) o
      JOIN accounting.accounts a ON a.id = o.counter_account_id), '[]'),
    'dividends_payable', coalesce((SELECT sum(l.credit - l.debit) FROM accounting.journal_lines l
      JOIN accounting.accounts a ON a.id = l.account_id WHERE l.tenant_id = p_tenant AND a.tenant_id = p_tenant AND a.code = '2800'), 0),
    'cash_accounts', coalesce((SELECT jsonb_agg(jsonb_build_object('id', a.id, 'name', a.code || ' ' || a.name) ORDER BY a.code)
      FROM accounting.accounts a WHERE a.tenant_id = p_tenant AND a.is_cash AND a.is_active), '[]'),
    'balance_accounts', coalesce((SELECT jsonb_agg(jsonb_build_object('id', a.id, 'name', a.code || ' ' || a.name) ORDER BY a.code)
      FROM accounting.accounts a WHERE a.tenant_id = p_tenant AND a.type IN ('asset', 'liability') AND a.is_active), '[]')
  );
END;
$function$;

REVOKE EXECUTE ON FUNCTION accounting.ensure_equity_accounts(uuid), accounting.equity_component(text, text) FROM PUBLIC, anon, authenticated;
REVOKE EXECUTE ON FUNCTION accounting.record_equity_transaction(uuid, text, numeric, date, uuid, numeric, text),
  accounting.record_oci_item(uuid, text, numeric, date, uuid, text),
  accounting.statement_of_changes_in_equity(uuid, date, date), accounting.comprehensive_income(uuid, date, date),
  accounting.equity_overview(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION accounting.record_equity_transaction(uuid, text, numeric, date, uuid, numeric, text),
  accounting.record_oci_item(uuid, text, numeric, date, uuid, text),
  accounting.statement_of_changes_in_equity(uuid, date, date), accounting.comprehensive_income(uuid, date, date),
  accounting.equity_overview(uuid) TO authenticated;

NOTIFY pgrst, 'reload schema';
