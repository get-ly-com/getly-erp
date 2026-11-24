-- 1060: Lender pack. Turns the books into what a bank or lender asks for with a loan or credit-line
-- application: 12-36 months of P&L (monthly and by year), balance sheets, cash flow statements, aged
-- receivables and payables, customer and supplier concentration, bank balances and activity, existing
-- borrowing and repayments, tax filing and e-invoicing status, headcount and payroll, and the ratios
-- lenders test (current ratio, DSCR, interest cover, leverage, DSO, gross margin) with plain-English
-- explanations. Data-quality checks run first; a share link (read-only, expires, revocable, every
-- open logged) is only allowed when nothing blocks.
-- Reuses accounting.profit_and_loss, balance_sheet, cash_flow_statement, aged_balances,
-- account_balance_at and intelligence.book_checks. Rules only, no AI.

CREATE TABLE IF NOT EXISTS accounting.lender_packs (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  as_of date NOT NULL,
  months integer NOT NULL CHECK (months IN (12, 24, 36)),
  purpose text,
  data jsonb NOT NULL,
  checks jsonb NOT NULL,
  ready boolean NOT NULL DEFAULT false,
  share_token text UNIQUE,
  share_expires timestamptz,
  share_note text,
  created_by uuid DEFAULT auth.uid(),
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS lender_packs_tenant_idx ON accounting.lender_packs (tenant_id, created_at DESC);

CREATE TABLE IF NOT EXISTS accounting.lender_pack_access (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  pack_id uuid NOT NULL REFERENCES accounting.lender_packs(id) ON DELETE CASCADE,
  event text NOT NULL CHECK (event IN ('built', 'shared', 'revoked', 'viewed', 'expired_attempt')),
  detail text,
  actor uuid,
  at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS lender_pack_access_pack_idx ON accounting.lender_pack_access (pack_id, at DESC);

ALTER TABLE accounting.lender_packs ENABLE ROW LEVEL SECURITY;
ALTER TABLE accounting.lender_pack_access ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS lender_packs_read ON accounting.lender_packs;
CREATE POLICY lender_packs_read ON accounting.lender_packs FOR SELECT
  USING (tenant_id IN (SELECT access.readable_tenants('accounting.view')));
DROP POLICY IF EXISTS lender_pack_access_read ON accounting.lender_pack_access;
CREATE POLICY lender_pack_access_read ON accounting.lender_pack_access FOR SELECT
  USING (tenant_id IN (SELECT access.readable_tenants('accounting.view')));
REVOKE ALL ON accounting.lender_packs, accounting.lender_pack_access FROM anon, authenticated;
GRANT SELECT ON accounting.lender_packs, accounting.lender_pack_access TO authenticated;

-- Which liability accounts are borrowing, and which expenses are interest or depreciation (by name,
-- so it works on every country's chart of accounts)
CREATE OR REPLACE FUNCTION accounting.lender_is_debt(p_name text)
RETURNS boolean LANGUAGE sql IMMUTABLE SET search_path TO '' AS $$
  SELECT coalesce(p_name, '') ~* '(loan|borrow|overdraft|lease liab|credit line|credit facility|notes? payable|mortgage|murabaha|ijara|ijarah|musharaka|term debt|debenture|bond|financing|hire purchase)'
     AND coalesce(p_name, '') !~* '(staff|employee|receivable|due from|deferred financ)';
$$;
CREATE OR REPLACE FUNCTION accounting.lender_is_interest(p_name text)
RETURNS boolean LANGUAGE sql IMMUTABLE SET search_path TO '' AS $$
  SELECT coalesce(p_name, '') ~* '(interest|finance cost|finance charge|financing cost|markup|mark-up|profit on financ)';
$$;
CREATE OR REPLACE FUNCTION accounting.lender_is_depreciation(p_name text)
RETURNS boolean LANGUAGE sql IMMUTABLE SET search_path TO '' AS $$
  SELECT coalesce(p_name, '') ~* '(depreciat|amortis|amortiz)';
$$;

-- ---------------------------------------------------------------------------------------------
-- Data-quality checks. status: ok | warn | block. Blocks stop the share link (the PDF and Excel
-- still download, marked draft). Each check says exactly what to fix and where.
CREATE OR REPLACE FUNCTION accounting.lender_pack_checks(p_tenant uuid, p_from date, p_to date)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO '' AS $$
DECLARE
  bc jsonb := intelligence.book_checks(p_tenant);
  out jsonb := '[]'::jsonb; c jsonb; n int; amt numeric; ex jsonb; v_first date; v_bs json;
  base text := accounting.base_currency(p_tenant);
  fixes jsonb := jsonb_build_object(
    'unposted_invoices', jsonb_build_array('block', 'Open each invoice listed and post it (Accounting → Sales), or void it if it was never sent.', '/saas/accounting/customers'),
    'unposted_bills', jsonb_build_array('block', 'Open each bill listed and approve it so it posts to the ledger, or void it.', '/saas/accounting/bills'),
    'unbalanced', jsonb_build_array('block', 'Open each journal entry listed and correct the lines so debits equal credits.', '/saas/accounting/journal'),
    'negative_cash', jsonb_build_array('block', 'Record the missing money received, or move the payment to the right bank account, until no cash account is below zero.', '/saas/accounting/banking'),
    'negative_stock', jsonb_build_array('block', 'Record the missing goods receipts (or a stock count) for each item listed so no quantity is below zero.', '/saas/inventory'),
    'stale_bank', jsonb_build_array('warn', 'Match or post the bank lines older than 30 days on the Banking page.', '/saas/accounting/banking'),
    'suspense', jsonb_build_array('warn', 'Move what sits in suspense or clearing accounts to the right accounts with a journal entry.', '/saas/accounting/journal'),
    'future_dated', jsonb_build_array('warn', 'Correct the dates of entries dated more than a week ahead.', '/saas/accounting/ledger'),
    'old_drafts', jsonb_build_array('warn', 'Send or delete invoices left as drafts for over 30 days.', '/saas/accounting/customers'),
    'duplicate_invoices', jsonb_build_array('warn', 'Check the invoices with the same customer, amount and date; void any real duplicate.', '/saas/accounting/customers'),
    'duplicate_bills', jsonb_build_array('warn', 'Check the bills with the same supplier, amount and date; void any real duplicate.', '/saas/accounting/bills'),
    'missing_fx', jsonb_build_array('warn', 'Add the exchange rate to each foreign-currency invoice listed.', '/saas/accounting/currencies'));
BEGIN
  -- From the shared book checks (same rules as the CEO and CFO views)
  FOR c IN SELECT e FROM jsonb_array_elements(coalesce(bc->'checks', '[]')) e WHERE fixes ? (e->>'key') LOOP
    out := out || jsonb_build_object(
      'key', c->>'key', 'area', c->>'area', 'title', c->>'title',
      'status', CASE WHEN c->>'status' IN ('ok', 'info') THEN 'ok' ELSE fixes->(c->>'key')->>0 END,
      'finding', c->>'finding', 'fix', fixes->(c->>'key')->>1, 'link', fixes->(c->>'key')->>2,
      'count', c->'count', 'amount', c->'impact', 'examples', coalesce(c->'examples', '[]'));
  END LOOP;

  -- Unreconciled bank lines inside the pack period (more than 7 days old)
  SELECT count(*), coalesce(sum(abs(b.amount)), 0),
         coalesce((SELECT jsonb_agg(x) FROM (SELECT jsonb_build_object('date', b2.line_date, 'description', b2.description, 'amount', b2.amount) x
                    FROM accounting.bank_lines b2 WHERE b2.tenant_id = p_tenant AND b2.status = 'unmatched'
                      AND b2.line_date BETWEEN p_from AND least(p_to, current_date - 7) ORDER BY abs(b2.amount) DESC LIMIT 5) q), '[]')
    INTO n, amt, ex
    FROM accounting.bank_lines b
   WHERE b.tenant_id = p_tenant AND b.status = 'unmatched' AND b.line_date BETWEEN p_from AND least(p_to, current_date - 7);
  out := out || jsonb_build_object('key', 'unreconciled_bank', 'area', 'Cash', 'title', 'Every bank line in the period is matched',
    'status', CASE WHEN n > 0 THEN 'block' ELSE 'ok' END,
    'finding', CASE WHEN n > 0 THEN CASE WHEN n = 1 THEN '1 bank line (' ELSE n || ' bank lines (' END || intelligence.fmt(amt) || ' ' || base || ') in the period ' || CASE WHEN n = 1 THEN 'is' ELSE 'are' END || ' not matched to the books. A lender compares your bank statements with these accounts.'
                    ELSE 'Every imported bank line in the period is matched or explained.' END,
    'fix', 'On Banking, match each line to its invoice, bill or payment, post it to an account, or mark it ignored if it is not business money.',
    'link', '/saas/accounting/banking', 'count', n, 'amount', round(amt, 2), 'examples', ex);

  -- Bank accounts with statement lines but no reconciliation in the last 60 days of the period
  SELECT count(*), coalesce(jsonb_agg(jsonb_build_object('account', a.code || ' ' || a.name, 'last_reconciled', r.last)), '[]')
    INTO n, ex
    FROM accounting.accounts a
    LEFT JOIN LATERAL (SELECT max(statement_date) last FROM accounting.reconciliations WHERE tenant_id = p_tenant AND account_id = a.id) r ON true
   WHERE a.tenant_id = p_tenant AND a.is_cash
     AND EXISTS (SELECT 1 FROM accounting.bank_lines b WHERE b.tenant_id = p_tenant AND b.account_id = a.id)
     AND (r.last IS NULL OR r.last < p_to - 60);
  out := out || jsonb_build_object('key', 'bank_reconciled', 'area', 'Cash', 'title', 'Bank accounts are reconciled to the statement',
    'status', CASE WHEN n > 0 THEN 'warn' ELSE 'ok' END,
    'finding', CASE WHEN n > 0 THEN CASE WHEN n = 1 THEN '1 bank account has' ELSE n || ' bank accounts have' END || ' not been reconciled to a statement balance in the last 60 days of the period.' ELSE 'Bank accounts with statement lines are reconciled.' END,
    'fix', 'On Banking, enter the closing balance from the bank statement and finish the reconciliation for each account listed.',
    'link', '/saas/accounting/banking', 'count', n, 'amount', null, 'examples', ex);

  -- Missing periods: months in the pack with no entries at all
  SELECT min(entry_date) INTO v_first FROM accounting.journal_entries WHERE tenant_id = p_tenant;
  SELECT count(*), coalesce(jsonb_agg(to_char(m, 'Mon YYYY') ORDER BY m), '[]') INTO n, ex
    FROM generate_series(date_trunc('month', greatest(p_from, coalesce(v_first, p_from))), date_trunc('month', p_to), interval '1 month') m
   WHERE NOT EXISTS (SELECT 1 FROM accounting.journal_entries e WHERE e.tenant_id = p_tenant
                      AND e.entry_date >= m AND e.entry_date < m + interval '1 month');
  out := out || jsonb_build_object('key', 'missing_periods', 'area', 'Ledger', 'title', 'Every month in the pack has entries',
    'status', CASE WHEN n > 0 THEN 'block' ELSE 'ok' END,
    'finding', CASE WHEN n > 0 THEN CASE WHEN n = 1 THEN '1 month has' ELSE n || ' months have' END || ' no entries at all: ' || (SELECT string_agg(x, ', ') FROM jsonb_array_elements_text(ex) x) || '. A lender reads a blank month as missing books.'
                    ELSE 'Every month from the start of the books to the pack date has entries.' END,
    'fix', 'Record the sales, costs and bank movements for each month listed (import the bank statement for that month, then post the lines).',
    'link', '/saas/accounting/bank-feeds', 'count', n, 'amount', null, 'examples', ex);

  out := out || jsonb_build_object('key', 'history', 'area', 'Ledger', 'title', 'The books cover the whole pack period',
    'status', CASE WHEN v_first IS NULL OR v_first > p_from + 31 THEN 'warn' ELSE 'ok' END,
    'finding', CASE WHEN v_first IS NULL THEN 'There are no entries yet.'
                    WHEN v_first > p_from + 31 THEN 'The books start on ' || to_char(v_first, 'DD Mon YYYY') || ', after the start of the pack period (' || to_char(p_from, 'DD Mon YYYY') || '). Months before that show as zero.'
                    ELSE 'The books cover the whole period.' END,
    'fix', 'Choose a shorter period, or bring in the earlier years with Setup → Import (opening balances or past journals).',
    'link', '/saas/import', 'count', null, 'amount', null, 'examples', '[]'::jsonb);

  -- The balance sheet balances
  v_bs := accounting.balance_sheet(p_tenant, p_to);
  out := out || jsonb_build_object('key', 'balanced', 'area', 'Ledger', 'title', 'The balance sheet balances',
    'status', CASE WHEN coalesce((v_bs->>'balanced')::boolean, true) THEN 'ok' ELSE 'block' END,
    'finding', CASE WHEN coalesce((v_bs->>'balanced')::boolean, true) THEN 'Assets equal liabilities plus equity.'
                    ELSE 'Assets (' || intelligence.fmt((v_bs->>'total_assets')::numeric) || ') do not equal liabilities plus equity (' || intelligence.fmt((v_bs->>'total_liabilities')::numeric + (v_bs->>'total_equity')::numeric) || ').' END,
    'fix', 'Open the trial balance and correct the entry that does not balance.',
    'link', '/saas/accounting/trial-balance', 'count', null, 'amount', null, 'examples', '[]'::jsonb);

  -- Unposted bills left as drafts
  SELECT count(*), coalesce(sum(amount), 0) INTO n, amt FROM accounting.bills
   WHERE tenant_id = p_tenant AND status = 'draft' AND coalesce(bill_date, created_at::date) <= p_to;
  out := out || jsonb_build_object('key', 'draft_bills', 'area', 'Purchases', 'title', 'No supplier bill is left as a draft',
    'status', CASE WHEN n > 0 THEN 'warn' ELSE 'ok' END,
    'finding', CASE WHEN n > 0 THEN CASE WHEN n = 1 THEN '1 bill (' ELSE n || ' bills (' END || intelligence.fmt(amt) || ' ' || base || CASE WHEN n = 1 THEN ') is a draft, so it is not in costs or payables.' ELSE ') are drafts, so they are not in costs or payables.' END ELSE 'No draft bills.' END,
    'fix', 'Approve each draft bill so it posts, or delete it.',
    'link', '/saas/accounting/bills', 'count', n, 'amount', round(amt, 2), 'examples', '[]'::jsonb);

  -- VAT / sales tax returns for past periods not marked filed
  SELECT count(*), coalesce(jsonb_agg(jsonb_build_object('period', to_char(period_from, 'DD Mon YYYY') || ' – ' || to_char(period_to, 'DD Mon YYYY'), 'status', status)), '[]')
    INTO n, ex
    FROM einvoice.tax_returns
   WHERE tenant_id = p_tenant AND period_to BETWEEN p_from AND p_to AND period_to < current_date - 30
     AND filed_on IS NULL AND coalesce(status, '') <> 'filed';
  out := out || jsonb_build_object('key', 'tax_filed', 'area', 'Tax', 'title', 'Past tax returns are marked filed',
    'status', CASE WHEN n > 0 THEN 'warn' ELSE 'ok' END,
    'finding', CASE WHEN n > 0 THEN CASE WHEN n = 1 THEN '1 tax return for a past period is' ELSE n || ' tax returns for past periods are' END || ' not marked filed. Lenders ask for proof that tax is filed and paid.' ELSE 'No past tax return is waiting to be marked filed.' END,
    'fix', 'On Tax returns, file each return listed and record the filing date and reference.',
    'link', '/saas/accounting/tax-returns', 'count', n, 'amount', null, 'examples', ex);

  RETURN jsonb_build_object(
    'checked_at', now(), 'from', p_from, 'to', p_to,
    'blocks', (SELECT count(*) FROM jsonb_array_elements(out) x WHERE x->>'status' = 'block'),
    'warns', (SELECT count(*) FROM jsonb_array_elements(out) x WHERE x->>'status' = 'warn'),
    'book_score', bc->'score',
    'items', (SELECT jsonb_agg(x ORDER BY CASE x->>'status' WHEN 'block' THEN 0 WHEN 'warn' THEN 1 ELSE 2 END) FROM jsonb_array_elements(out) x));
END $$;

-- ---------------------------------------------------------------------------------------------
-- Bank balances per cash account, and month-by-month activity: imported statement or feed lines
-- for months that have them, the ledger's cash accounts for months that do not (transfers between
-- your own accounts left out). Closing balances are the ledger's month-end cash.
CREATE OR REPLACE FUNCTION accounting.lender_pack_bank(p_tenant uuid, p_from date, p_to date)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO '' AS $$
DECLARE v_months jsonb; v_accounts jsonb; v_src text;
BEGIN
  WITH mm AS (SELECT gs::date m FROM generate_series(date_trunc('month', p_from), date_trunc('month', p_to), interval '1 month') gs),
  bl AS (SELECT date_trunc('month', b.line_date)::date m, b.amount, b.status FROM accounting.bank_lines b
          WHERE b.tenant_id = p_tenant AND b.line_date BETWEEN p_from AND p_to AND b.status <> 'ignored'),
  led AS (SELECT date_trunc('month', e.entry_date)::date m, l.debit - l.credit amount FROM accounting.journal_lines l
            JOIN accounting.journal_entries e ON e.id = l.entry_id JOIN accounting.accounts a ON a.id = l.account_id
           WHERE l.tenant_id = p_tenant AND a.is_cash AND e.entry_date BETWEEN p_from AND p_to
             AND NOT EXISTS (SELECT 1 FROM accounting.journal_lines l2 JOIN accounting.accounts a2 ON a2.id = l2.account_id
                              WHERE l2.entry_id = l.entry_id AND a2.is_cash AND l2.id <> l.id AND (l2.debit - l2.credit) = -(l.debit - l.credit))),
  per AS (SELECT mm.m, EXISTS (SELECT 1 FROM bl WHERE bl.m = mm.m) has_bank FROM mm)
  SELECT jsonb_agg(jsonb_build_object('month', per.m, 'source', CASE WHEN per.has_bank THEN 'bank' ELSE 'ledger' END,
           'inflow', round(coalesce(CASE WHEN per.has_bank THEN (SELECT sum(amount) FROM bl WHERE bl.m = per.m AND amount > 0)
                                         ELSE (SELECT sum(amount) FROM led WHERE led.m = per.m AND amount > 0) END, 0), 2),
           'outflow', round(coalesce(-CASE WHEN per.has_bank THEN (SELECT sum(amount) FROM bl WHERE bl.m = per.m AND amount < 0)
                                          ELSE (SELECT sum(amount) FROM led WHERE led.m = per.m AND amount < 0) END, 0), 2),
           'lines', CASE WHEN per.has_bank THEN (SELECT count(*) FROM bl WHERE bl.m = per.m) ELSE (SELECT count(*) FROM led WHERE led.m = per.m) END,
           'unmatched', (SELECT count(*) FROM bl WHERE bl.m = per.m AND bl.status = 'unmatched'),
           'closing', round((SELECT coalesce(sum(accounting.account_balance_at(p_tenant, a.code, least((per.m + interval '1 month - 1 day')::date, p_to))), 0)
                               FROM accounting.accounts a WHERE a.tenant_id = p_tenant AND a.is_cash), 2)) ORDER BY per.m),
         CASE WHEN bool_and(per.has_bank) THEN 'bank' WHEN bool_or(per.has_bank) THEN 'mixed' ELSE 'ledger' END
    INTO v_months, v_src FROM per;

  SELECT coalesce(jsonb_agg(jsonb_build_object('code', a.code, 'name', a.name,
      'balance', round(accounting.account_balance_at(p_tenant, a.code, p_to), 2),
      'feed', (SELECT f.bank_name || coalesce(' · ' || f.account_hint, '') FROM accounting.bank_feeds f WHERE f.tenant_id = p_tenant AND f.account_id = a.id ORDER BY f.created_at DESC LIMIT 1),
      'last_sync', (SELECT max(f.last_sync_at) FROM accounting.bank_feeds f WHERE f.tenant_id = p_tenant AND f.account_id = a.id),
      'statement_lines', (SELECT count(*) FROM accounting.bank_lines b WHERE b.tenant_id = p_tenant AND b.account_id = a.id AND b.line_date BETWEEN p_from AND p_to),
      'last_reconciled', (SELECT max(statement_date) FROM accounting.reconciliations r WHERE r.tenant_id = p_tenant AND r.account_id = a.id)) ORDER BY a.code), '[]')
    INTO v_accounts
    FROM accounting.accounts a WHERE a.tenant_id = p_tenant AND a.is_cash AND (a.is_active OR accounting.account_balance_at(p_tenant, a.code, p_to) <> 0);

  RETURN jsonb_build_object('source', v_src, 'accounts', v_accounts, 'months', coalesce(v_months, '[]'),
    'average_balance', (SELECT round(avg((x->>'closing')::numeric), 2) FROM jsonb_array_elements(v_months) x),
    'lowest_balance', (SELECT min((x->>'closing')::numeric) FROM jsonb_array_elements(v_months) x),
    'inflow_12m', (SELECT sum((x->>'inflow')::numeric) FROM jsonb_array_elements(v_months) x),
    'outflow_12m', (SELECT sum((x->>'outflow')::numeric) FROM jsonb_array_elements(v_months) x));
END $$;

-- The pack itself
CREATE OR REPLACE FUNCTION accounting.lender_pack_build(p_tenant uuid, p_as_of date, p_months integer DEFAULT 24)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO '' AS $$
DECLARE
  v_months int := CASE WHEN p_months IN (12, 24, 36) THEN p_months ELSE 24 END;
  v_to date := coalesce(p_as_of, (date_trunc('month', current_date) - interval '1 day')::date);
  v_from date; m0 date; m1 date; y0 date; y1 date; i int;
  pl json; bs json; cf jsonb; v_cash numeric;
  monthly jsonb := '[]'; years jsonb := '[]'; sheets jsonb := '[]'; flows jsonb := '[]';
  base text := accounting.base_currency(p_tenant);
  ttm0 date; prior0 date; prior1 date;
  rev numeric; cogs numeric; gp numeric; ni numeric; interest numeric; dep numeric; ebitda numeric;
  rev_prior numeric; principal numeric; borrowed numeric; debt numeric; equity numeric;
  ca numeric; cl numeric; inv numeric; ar numeric; ap numeric; purchases numeric;
  ar_aged json; ap_aged json; bank jsonb; debt_j jsonb; tax_j jsonb; pay_j jsonb; cust jsonb; supp jsonb; ratios jsonb;
  v_name text; v_country text; bs_now json; source text;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  v_from := (date_trunc('month', v_to) - make_interval(months => v_months - 1))::date;
  ttm0 := (date_trunc('month', v_to) - interval '11 months')::date;
  prior1 := ttm0 - 1;
  prior0 := (date_trunc('month', prior1) - interval '11 months')::date;
  SELECT name INTO v_name FROM public.tenants WHERE id = p_tenant;
  BEGIN
    EXECUTE 'SELECT country FROM public.tenants WHERE id = $1' INTO v_country USING p_tenant;
  EXCEPTION WHEN undefined_column THEN v_country := NULL;
  END;

  -- Monthly P&L and balance-sheet totals
  FOR i IN 0 .. v_months - 1 LOOP
    m0 := (v_from + make_interval(months => i))::date;
    m1 := least((m0 + interval '1 month - 1 day')::date, v_to);
    pl := accounting.profit_and_loss(p_tenant, m0, m1);
    bs := accounting.balance_sheet(p_tenant, m1);
    SELECT coalesce(sum(accounting.account_balance_at(p_tenant, a.code, m1)), 0) INTO v_cash
      FROM accounting.accounts a WHERE a.tenant_id = p_tenant AND a.is_cash;
    monthly := monthly || jsonb_build_object('month', m0, 'end', m1,
      'revenue', (pl->>'total_revenue')::numeric, 'cost_of_sales', (pl->>'cost_of_sales')::numeric,
      'gross_profit', (pl->>'gross_profit')::numeric, 'expenses', (pl->>'total_expenses')::numeric,
      'operating_expenses', (pl->>'total_expenses')::numeric - (pl->>'cost_of_sales')::numeric,
      'net_income', (pl->>'net_income')::numeric,
      'total_assets', (bs->>'total_assets')::numeric, 'total_liabilities', (bs->>'total_liabilities')::numeric,
      'total_equity', (bs->>'total_equity')::numeric, 'cash', round(v_cash, 2));
  END LOOP;

  -- Yearly blocks of 12 months ending at the pack date (latest first), with full P&L, balance sheet
  -- and cash flow statement from the existing report functions
  FOR i IN 0 .. v_months / 12 - 1 LOOP
    y1 := (date_trunc('month', v_to) - make_interval(months => 12 * i) + interval '1 month - 1 day')::date;
    IF i = 0 THEN y1 := v_to; END IF;
    y0 := (date_trunc('month', y1) - interval '11 months')::date;
    years := years || jsonb_build_object('label', '12 months to ' || to_char(y1, 'Mon YYYY'), 'from', y0, 'to', y1,
      'pl', accounting.profit_and_loss(p_tenant, y0, y1));
    sheets := sheets || jsonb_build_object('label', to_char(y1, 'DD Mon YYYY'), 'as_of', y1, 'bs', accounting.balance_sheet(p_tenant, y1));
    cf := accounting.cash_flow_statement(p_tenant, y0, y1);
    flows := flows || jsonb_build_object('label', '12 months to ' || to_char(y1, 'Mon YYYY'), 'from', y0, 'to', y1, 'cf', cf - 'accounts' - 'line_options');
  END LOOP;

  -- Trailing-12-month figures for the ratios
  SELECT coalesce(sum(CASE WHEN a.type = 'expense' AND accounting.lender_is_interest(a.name) THEN l.debit - l.credit END), 0),
         coalesce(sum(CASE WHEN a.type = 'expense' AND accounting.lender_is_depreciation(a.name) THEN l.debit - l.credit END), 0)
    INTO interest, dep
    FROM accounting.journal_lines l JOIN accounting.journal_entries e ON e.id = l.entry_id JOIN accounting.accounts a ON a.id = l.account_id
   WHERE l.tenant_id = p_tenant AND e.entry_date BETWEEN ttm0 AND v_to AND e.source_type <> 'closing';
  pl := (years->0->'pl')::json;
  rev := (pl->>'total_revenue')::numeric; cogs := (pl->>'cost_of_sales')::numeric;
  gp := (pl->>'gross_profit')::numeric; ni := (pl->>'net_income')::numeric;
  ebitda := ni + interest + dep;
  rev_prior := CASE WHEN v_months >= 24 THEN ((years->1->'pl')->>'total_revenue')::numeric END;

  -- Borrowing: balances, repaid and newly borrowed in the last 12 months
  SELECT coalesce(jsonb_agg(jsonb_build_object('code', code, 'name', name, 'balance', round(bal, 2),
           'repaid_12m', round(repaid, 2), 'borrowed_12m', round(borrowed_n, 2)) ORDER BY code), '[]'),
         coalesce(sum(bal), 0), coalesce(sum(repaid), 0), coalesce(sum(borrowed_n), 0)
    INTO debt_j, debt, principal, borrowed
    FROM (SELECT a.code, a.name,
                 coalesce(sum(l.credit - l.debit) FILTER (WHERE e.entry_date <= v_to), 0) bal,
                 coalesce(sum(l.debit) FILTER (WHERE e.entry_date BETWEEN ttm0 AND v_to), 0) repaid,
                 coalesce(sum(l.credit) FILTER (WHERE e.entry_date BETWEEN ttm0 AND v_to), 0) borrowed_n
            FROM accounting.accounts a
            LEFT JOIN accounting.journal_lines l ON l.account_id = a.id AND l.tenant_id = p_tenant
            LEFT JOIN accounting.journal_entries e ON e.id = l.entry_id
           WHERE a.tenant_id = p_tenant AND a.type = 'liability' AND accounting.lender_is_debt(a.name)
           GROUP BY a.code, a.name) d
   WHERE bal <> 0 OR repaid <> 0 OR borrowed_n <> 0;

  -- Balance sheet groups at the pack date
  bs_now := (sheets->0->'bs')::json;
  SELECT coalesce(sum((x->>'amount')::numeric) FILTER (WHERE x->>'code' < '1500'), 0),
         coalesce(sum((x->>'amount')::numeric) FILTER (WHERE x->>'code' LIKE '14%'), 0),
         coalesce(sum((x->>'amount')::numeric) FILTER (WHERE x->>'code' LIKE '12%' AND x->>'code' <> '1220'), 0)
    INTO ca, inv, ar FROM json_array_elements(bs_now->'assets') x;
  SELECT coalesce(sum((x->>'amount')::numeric) FILTER (WHERE x->>'code' < '2600' AND x->>'name' !~* '(long[- ]term|non[- ]current)'), 0),
         coalesce(sum((x->>'amount')::numeric) FILTER (WHERE x->>'code' LIKE '20%' AND NOT accounting.lender_is_debt(x->>'name')), 0)
    INTO cl, ap FROM json_array_elements(bs_now->'liabilities') x;
  equity := (bs_now->>'total_equity')::numeric;
  SELECT coalesce(sum(coalesce(base_amount, amount)), 0) INTO purchases FROM accounting.bills
   WHERE tenant_id = p_tenant AND status NOT IN ('draft', 'void') AND bill_date BETWEEN ttm0 AND v_to;

  -- Aged receivables and payables (today, from the existing ageing report), largest first
  ar_aged := accounting.aged_balances(p_tenant, 'receivable');
  ap_aged := accounting.aged_balances(p_tenant, 'payable');

  -- Customer and supplier concentration over the last 12 months
  WITH s AS (SELECT coalesce(c.name, i.customer_name, 'Unnamed') who, sum(coalesce(i.base_amount, i.amount)) amt
               FROM accounting.invoices i LEFT JOIN accounting.customers c ON c.id = i.customer_id
              WHERE i.tenant_id = p_tenant AND i.status NOT IN ('draft', 'void') AND coalesce(i.invoice_date, i.created_at::date) BETWEEN ttm0 AND v_to
              GROUP BY 1), t AS (SELECT sum(amt) tot, count(*) n FROM s)
  SELECT jsonb_build_object('total', round(coalesce(t.tot, 0), 2), 'count', t.n,
           'top1_pct', (SELECT round(max(amt) / nullif(t.tot, 0) * 100, 1) FROM s),
           'top5_pct', (SELECT round(sum(amt) / nullif(t.tot, 0) * 100, 1) FROM (SELECT amt FROM s ORDER BY amt DESC LIMIT 5) z),
           'rows', coalesce((SELECT jsonb_agg(jsonb_build_object('name', who, 'amount', round(amt, 2), 'pct', round(amt / nullif(t.tot, 0) * 100, 1)) ORDER BY amt DESC)
                    FROM (SELECT * FROM s ORDER BY amt DESC LIMIT 10) z), '[]'))
    INTO cust FROM t;
  WITH s AS (SELECT coalesce(v.name, 'Unnamed') who, sum(coalesce(b.base_amount, b.amount)) amt
               FROM accounting.bills b LEFT JOIN accounting.vendors v ON v.id = b.vendor_id
              WHERE b.tenant_id = p_tenant AND b.status NOT IN ('draft', 'void') AND b.bill_date BETWEEN ttm0 AND v_to
              GROUP BY 1), t AS (SELECT sum(amt) tot, count(*) n FROM s)
  SELECT jsonb_build_object('total', round(coalesce(t.tot, 0), 2), 'count', t.n,
           'top1_pct', (SELECT round(max(amt) / nullif(t.tot, 0) * 100, 1) FROM s),
           'top5_pct', (SELECT round(sum(amt) / nullif(t.tot, 0) * 100, 1) FROM (SELECT amt FROM s ORDER BY amt DESC LIMIT 5) z),
           'rows', coalesce((SELECT jsonb_agg(jsonb_build_object('name', who, 'amount', round(amt, 2), 'pct', round(amt / nullif(t.tot, 0) * 100, 1)) ORDER BY amt DESC)
                    FROM (SELECT * FROM s ORDER BY amt DESC LIMIT 10) z), '[]'))
    INTO supp FROM t;

  -- Bank: balances per cash account, and 12 months of activity from imported statement / feed lines
  -- (or from the ledger's cash accounts when no statement lines exist)
  bank := accounting.lender_pack_bank(p_tenant, ttm0, v_to);

  -- Tax: returns in the period, e-invoicing status, tax owed now
  tax_j := jsonb_build_object(
    'returns', coalesce((SELECT jsonb_agg(jsonb_build_object('from', period_from, 'to', period_to, 'layout', layout,
        'status', CASE WHEN filed_on IS NOT NULL OR status = 'filed' THEN 'filed' ELSE coalesce(status, 'draft') END,
        'filed_on', filed_on, 'reference', filed_reference) ORDER BY period_from DESC)
      FROM einvoice.tax_returns WHERE tenant_id = p_tenant AND period_to BETWEEN v_from AND v_to), '[]'),
    'einvoicing', jsonb_build_object(
      'schemes', coalesce((SELECT jsonb_agg(jsonb_build_object('scheme', scheme, 'environment', environment, 'status', status)) FROM einvoice.profiles WHERE tenant_id = p_tenant), '[]'),
      'documents_12m', coalesce((SELECT jsonb_object_agg(status, n) FROM (SELECT status, count(*) n FROM einvoice.documents
          WHERE tenant_id = p_tenant AND coalesce(issue_at, created_at) >= ttm0 AND coalesce(issue_at, created_at) < v_to + 1 GROUP BY status) q), '{}')),
    'tax_owed', (SELECT round(coalesce(sum((x->>'amount')::numeric), 0), 2) FROM json_array_elements(bs_now->'liabilities') x
                  WHERE x->>'name' ~* '(tax|vat|gst|zakat)' AND x->>'name' !~* 'deferred'),
    'income_tax_periods', coalesce((SELECT jsonb_agg(jsonb_build_object('from', period_start, 'to', period_end, 'taxable_profit', taxable_profit, 'current_tax', current_tax) ORDER BY period_start DESC)
      FROM accounting.tax_periods WHERE tenant_id = p_tenant AND period_end BETWEEN v_from AND v_to), '[]'));

  -- People and payroll
  pay_j := jsonb_build_object(
    'headcount', (SELECT count(*) FROM hr.employees WHERE tenant_id = p_tenant AND coalesce(start_date, created_at::date) <= v_to AND (end_date IS NULL OR end_date > v_to)),
    'headcount_year_ago', (SELECT count(*) FROM hr.employees WHERE tenant_id = p_tenant AND coalesce(start_date, created_at::date) <= ttm0 - 1 AND (end_date IS NULL OR end_date > ttm0 - 1)),
    'by_type', coalesce((SELECT jsonb_object_agg(coalesce(employment_type, 'unspecified'), n) FROM (SELECT employment_type, count(*) n FROM hr.employees
        WHERE tenant_id = p_tenant AND coalesce(start_date, created_at::date) <= v_to AND (end_date IS NULL OR end_date > v_to) GROUP BY 1) q), '{}'),
    'pay_runs_12m', (SELECT count(*) FROM hr.pay_runs WHERE tenant_id = p_tenant AND status IN ('approved', 'paid', 'posted') AND coalesce(pay_date, period_end) BETWEEN ttm0 AND v_to),
    'gross_12m', (SELECT round(coalesce(sum(gross), 0), 2) FROM hr.pay_runs WHERE tenant_id = p_tenant AND status IN ('approved', 'paid', 'posted') AND coalesce(pay_date, period_end) BETWEEN ttm0 AND v_to),
    'employer_costs_12m', (SELECT round(coalesce(sum(employer_costs), 0), 2) FROM hr.pay_runs WHERE tenant_id = p_tenant AND status IN ('approved', 'paid', 'posted') AND coalesce(pay_date, period_end) BETWEEN ttm0 AND v_to));

  -- Ratios lenders use, each with the formula, the usual benchmark and a plain-English reading
  ratios := jsonb_build_array(
    jsonb_build_object('key', 'current_ratio', 'label', 'Current ratio', 'unit', 'x',
      'value', CASE WHEN cl > 0 THEN round(ca / cl, 2) END,
      'formula', 'Current assets ÷ current liabilities at ' || to_char(v_to, 'DD Mon YYYY'),
      'benchmark', 'Indian banks still use 1.33 (Tandon norms) as the benchmark; below 1.0 means what is due within a year is larger than cash, receivables and stock.',
      'status', CASE WHEN cl <= 0 THEN 'na' WHEN ca / cl >= 1.33 THEN 'good' WHEN ca / cl >= 1 THEN 'watch' ELSE 'weak' END,
      'reading', CASE WHEN cl <= 0 THEN 'No current liabilities recorded.' ELSE 'For every 1 ' || base || ' due within a year there is ' || round(ca / cl, 2) || ' ' || base || ' of cash, receivables and stock.' END),
    jsonb_build_object('key', 'dscr', 'label', 'Debt service coverage (DSCR)', 'unit', 'x',
      'value', CASE WHEN interest + principal > 0 THEN round(ebitda / (interest + principal), 2) END,
      'formula', 'EBITDA ÷ (interest + loan principal repaid), last 12 months',
      'benchmark', 'The US SBA 7(a) minimum is 1.15; most banks look for 1.25 to 1.5, so earnings cover loan payments with a cushion.',
      'status', CASE WHEN interest + principal <= 0 THEN 'na' WHEN ebitda / (interest + principal) >= 1.25 THEN 'good' WHEN ebitda / (interest + principal) >= 1.15 THEN 'watch' ELSE 'weak' END,
      'reading', CASE WHEN interest + principal <= 0 THEN 'No loan payments in the last 12 months, so there is nothing to cover yet. A lender will test the new loan''s payments against EBITDA of ' || intelligence.fmt(ebitda) || ' ' || base || '.'
                      ELSE 'Earnings before interest, tax and depreciation (' || intelligence.fmt(ebitda) || ') cover loan payments (' || intelligence.fmt(interest + principal) || ') ' || round(ebitda / (interest + principal), 2) || ' times.' END),
    jsonb_build_object('key', 'interest_cover', 'label', 'Interest cover', 'unit', 'x',
      'value', CASE WHEN interest > 0 THEN round((ni + interest) / interest, 2) END,
      'formula', 'Profit before interest ÷ interest, last 12 months',
      'benchmark', 'Loan covenants commonly ask for 2 to 3 times; under 1.5 is a warning sign. No official minimum.',
      'status', CASE WHEN interest <= 0 THEN 'na' WHEN (ni + interest) / interest >= 2 THEN 'good' WHEN (ni + interest) / interest >= 1.5 THEN 'watch' ELSE 'weak' END,
      'reading', CASE WHEN interest <= 0 THEN 'No interest expense recorded in the last 12 months.' ELSE 'Profit before interest is ' || round((ni + interest) / interest, 2) || ' times the interest paid.' END),
    jsonb_build_object('key', 'debt_to_equity', 'label', 'Debt to equity', 'unit', 'x',
      'value', CASE WHEN equity > 0 THEN round(debt / equity, 2) END,
      'formula', 'Borrowing ÷ owners'' equity at ' || to_char(v_to, 'DD Mon YYYY'),
      'benchmark', 'No official cap; banks watch for it rising (India tracks outside liabilities to net worth). Under about 2 is comfortable for a small firm.',
      'status', CASE WHEN equity <= 0 THEN 'weak' WHEN debt / equity <= 2 THEN 'good' WHEN debt / equity <= 3 THEN 'watch' ELSE 'weak' END,
      'reading', CASE WHEN equity <= 0 THEN 'Equity is zero or negative: past losses exceed what the owners put in. Lenders will ask how this will be fixed.'
                      ELSE 'Borrowing is ' || round(debt / equity, 2) || ' times the owners'' stake (' || intelligence.fmt(debt) || ' against ' || intelligence.fmt(equity) || ' ' || base || ').' END),
    jsonb_build_object('key', 'debt_to_ebitda', 'label', 'Debt to EBITDA', 'unit', 'x',
      'value', CASE WHEN ebitda > 0 THEN round(debt / ebitda, 2) END,
      'formula', 'Borrowing ÷ EBITDA of the last 12 months',
      'benchmark', 'UK lenders typically cap borrowing at 3 to 4.5 times EBITDA; under 3 is comfortable.',
      'status', CASE WHEN debt <= 0 THEN 'good' WHEN ebitda <= 0 THEN 'weak' WHEN debt / ebitda <= 3 THEN 'good' WHEN debt / ebitda <= 4.5 THEN 'watch' ELSE 'weak' END,
      'reading', CASE WHEN debt <= 0 THEN 'No borrowing on the books.' WHEN ebitda <= 0 THEN 'EBITDA is zero or negative, so the debt cannot be paid from earnings yet.'
                      ELSE 'At today''s earnings it would take about ' || round(debt / ebitda, 1) || ' years of EBITDA to repay all borrowing.' END),
    jsonb_build_object('key', 'dso', 'label', 'Days sales outstanding (DSO)', 'unit', 'days',
      'value', CASE WHEN rev > 0 THEN round(ar / rev * 365) END,
      'formula', 'Receivables ÷ revenue of the last 12 months × 365',
      'benchmark', 'No official threshold: lenders compare it with your payment terms and look at the trend. Rising DSO ties up cash.',
      'status', CASE WHEN rev <= 0 THEN 'na' WHEN ar / rev * 365 <= 45 THEN 'good' WHEN ar / rev * 365 <= 75 THEN 'watch' ELSE 'weak' END,
      'reading', CASE WHEN rev <= 0 THEN 'No revenue in the last 12 months.' ELSE 'Customers take about ' || round(ar / rev * 365) || ' days on average to pay.' END),
    jsonb_build_object('key', 'dpo', 'label', 'Days payables outstanding (DPO)', 'unit', 'days',
      'value', CASE WHEN purchases > 0 THEN round(ap / purchases * 365) END,
      'formula', 'Supplier payables ÷ supplier bills of the last 12 months × 365',
      'benchmark', 'Should match supplier terms; much longer can mean the firm is stretching suppliers to fund itself.',
      'status', CASE WHEN purchases <= 0 THEN 'na' WHEN ap / purchases * 365 <= 60 THEN 'good' WHEN ap / purchases * 365 <= 90 THEN 'watch' ELSE 'weak' END,
      'reading', CASE WHEN purchases <= 0 THEN 'No supplier bills recorded in the last 12 months.' ELSE 'Suppliers are paid in about ' || round(ap / purchases * 365) || ' days on average.' END),
    jsonb_build_object('key', 'gross_margin', 'label', 'Gross margin', 'unit', '%',
      'value', CASE WHEN rev > 0 THEN round(gp / rev * 100, 1) END,
      'formula', '(Revenue − cost of sales) ÷ revenue, last 12 months',
      'benchmark', 'No official threshold: lenders compare it with your trade and treat a falling margin as a warning sign.',
      'status', CASE WHEN rev <= 0 THEN 'na' WHEN gp / rev >= 0.3 THEN 'good' WHEN gp / rev >= 0.15 THEN 'watch' ELSE 'weak' END,
      'reading', CASE WHEN rev <= 0 THEN 'No revenue in the last 12 months.' ELSE 'Out of every 100 ' || base || ' of sales, ' || round(gp / rev * 100, 1) || ' is left after the direct cost of what was sold.' END),
    jsonb_build_object('key', 'net_margin', 'label', 'Net margin', 'unit', '%',
      'value', CASE WHEN rev > 0 THEN round(ni / rev * 100, 1) END,
      'formula', 'Net profit ÷ revenue, last 12 months',
      'benchmark', 'Positive and steady is what lenders want to see; losses need an explanation and a plan.',
      'status', CASE WHEN rev <= 0 THEN 'na' WHEN ni / rev >= 0.05 THEN 'good' WHEN ni >= 0 THEN 'watch' ELSE 'weak' END,
      'reading', CASE WHEN rev <= 0 THEN 'No revenue in the last 12 months.' ELSE 'The firm keeps ' || round(ni / rev * 100, 1) || ' of every 100 ' || base || ' of sales as profit.' END),
    jsonb_build_object('key', 'revenue_growth', 'label', 'Revenue growth', 'unit', '%',
      'value', CASE WHEN rev_prior > 0 THEN round((rev / rev_prior - 1) * 100, 1) END,
      'formula', 'Revenue of the last 12 months against the 12 months before',
      'benchmark', 'Lenders look for stable or growing sales; a sharp fall needs an explanation.',
      'status', CASE WHEN rev_prior IS NULL OR rev_prior <= 0 THEN 'na' WHEN rev >= rev_prior THEN 'good' WHEN rev >= rev_prior * 0.9 THEN 'watch' ELSE 'weak' END,
      'reading', CASE WHEN rev_prior IS NULL OR rev_prior <= 0 THEN 'Not enough history to compare two years.' ELSE 'Sales ' || CASE WHEN rev >= rev_prior THEN 'grew' ELSE 'fell' END || ' ' || abs(round((rev / rev_prior - 1) * 100, 1)) || '% year on year.' END));

  RETURN jsonb_build_object(
    'company', v_name, 'country', v_country, 'currency', base,
    'as_of', v_to, 'from', v_from, 'months', v_months, 'generated_at', now(),
    'ttm', jsonb_build_object('from', ttm0, 'to', v_to, 'revenue', rev, 'cost_of_sales', cogs, 'gross_profit', gp, 'net_income', ni,
      'interest', round(interest, 2), 'depreciation', round(dep, 2), 'ebitda', round(ebitda, 2),
      'principal_repaid', round(principal, 2), 'new_borrowing', round(borrowed, 2), 'debt_service', round(interest + principal, 2),
      'current_assets', round(ca, 2), 'current_liabilities', round(cl, 2), 'inventory', round(inv, 2), 'receivables', round(ar, 2),
      'payables', round(ap, 2), 'debt', round(debt, 2), 'equity', round(equity, 2), 'purchases', round(purchases, 2)),
    'pl_monthly', monthly, 'pl_years', years, 'balance_sheets', sheets, 'cash_flows', flows,
    'receivables', jsonb_build_object('totals', ar_aged->'totals', 'rows', coalesce((SELECT jsonb_agg(r ORDER BY (r->>'total')::numeric DESC) FROM (SELECT r FROM jsonb_array_elements((ar_aged->'rows')::jsonb) r ORDER BY (r->>'total')::numeric DESC LIMIT 25) q), '[]'), 'as_of', current_date),
    'payables', jsonb_build_object('totals', ap_aged->'totals', 'rows', coalesce((SELECT jsonb_agg(r ORDER BY (r->>'total')::numeric DESC) FROM (SELECT r FROM jsonb_array_elements((ap_aged->'rows')::jsonb) r ORDER BY (r->>'total')::numeric DESC LIMIT 25) q), '[]'), 'as_of', current_date),
    'customers', cust, 'suppliers', supp, 'bank', bank,
    'debt', jsonb_build_object('accounts', debt_j, 'total', round(debt, 2), 'repaid_12m', round(principal, 2), 'borrowed_12m', round(borrowed, 2), 'interest_12m', round(interest, 2)),
    'tax', tax_j, 'payroll', pay_j, 'ratios', ratios);
END $$;

-- Build, check and save in one call; returns the new pack id
CREATE OR REPLACE FUNCTION accounting.lender_pack_create(p_tenant uuid, p_as_of date, p_months integer DEFAULT 24, p_purpose text DEFAULT NULL)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE d jsonb; c jsonb; v_id uuid;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  d := accounting.lender_pack_build(p_tenant, p_as_of, p_months);
  c := accounting.lender_pack_checks(p_tenant, (d->>'from')::date, (d->>'as_of')::date);
  INSERT INTO accounting.lender_packs (tenant_id, as_of, months, purpose, data, checks, ready)
  VALUES (p_tenant, (d->>'as_of')::date, (d->>'months')::int, nullif(left(trim(coalesce(p_purpose, '')), 200), ''), d, c, (c->>'blocks')::int = 0)
  RETURNING id INTO v_id;
  INSERT INTO accounting.lender_pack_access (tenant_id, pack_id, event, actor, detail)
  VALUES (p_tenant, v_id, 'built', auth.uid(), (c->>'blocks') || ' blocking, ' || (c->>'warns') || ' to review');
  RETURN v_id;
END $$;

-- Turn the share link on (1-30 days) or off (p_days = 0). Only a pack with no blocking checks can be shared.
CREATE OR REPLACE FUNCTION accounting.lender_pack_share(p_tenant uuid, p_pack uuid, p_days integer DEFAULT 14, p_note text DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE v_token text; v_exp timestamptz; v_ready boolean; v_role text;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  SELECT role INTO v_role FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = auth.uid();
  IF v_role NOT IN ('owner', 'admin', 'accountant') THEN RAISE EXCEPTION 'Only an owner, admin or accountant can share the lender pack' USING ERRCODE = '42501'; END IF;
  SELECT ready INTO v_ready FROM accounting.lender_packs WHERE id = p_pack AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
  IF coalesce(p_days, 0) <= 0 THEN
    UPDATE accounting.lender_packs SET share_token = NULL, share_expires = NULL WHERE id = p_pack AND tenant_id = p_tenant;
    INSERT INTO accounting.lender_pack_access (tenant_id, pack_id, event, actor) VALUES (p_tenant, p_pack, 'revoked', auth.uid());
    RETURN jsonb_build_object('token', NULL, 'expires', NULL);
  END IF;
  IF NOT v_ready THEN RAISE EXCEPTION 'Fix the blocking checks and build the pack again before sharing it'; END IF;
  v_token := replace(replace(replace(encode(extensions.gen_random_bytes(24), 'base64'), '/', '_'), '+', '-'), '=', '');
  v_exp := now() + make_interval(days => least(greatest(p_days, 1), 30));
  UPDATE accounting.lender_packs SET share_token = v_token, share_expires = v_exp, share_note = nullif(left(trim(coalesce(p_note, '')), 200), '')
   WHERE id = p_pack AND tenant_id = p_tenant;
  INSERT INTO accounting.lender_pack_access (tenant_id, pack_id, event, actor, detail)
  VALUES (p_tenant, p_pack, 'shared', auth.uid(), 'until ' || to_char(v_exp, 'DD Mon YYYY HH24:MI') || coalesce(' · ' || nullif(left(trim(coalesce(p_note, '')), 200), ''), ''));
  RETURN jsonb_build_object('token', v_token, 'expires', v_exp);
END $$;

-- Public, no account: a lender opens the link. Read-only snapshot; every open is logged.
CREATE OR REPLACE FUNCTION public.lender_pack_open(p_token text, p_agent text DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql VOLATILE SECURITY DEFINER SET search_path TO '' AS $$
DECLARE p accounting.lender_packs;
BEGIN
  IF p_token IS NULL OR length(p_token) < 24 THEN RETURN NULL; END IF;
  SELECT * INTO p FROM accounting.lender_packs WHERE share_token = p_token;
  IF NOT FOUND THEN RETURN NULL; END IF;
  IF p.share_expires IS NULL OR p.share_expires <= now() THEN
    IF NOT EXISTS (SELECT 1 FROM accounting.lender_pack_access WHERE pack_id = p.id AND event = 'expired_attempt' AND at > now() - interval '1 hour') THEN
      INSERT INTO accounting.lender_pack_access (tenant_id, pack_id, event, detail) VALUES (p.tenant_id, p.id, 'expired_attempt', left(p_agent, 200));
    END IF;
    RETURN NULL;
  END IF;
  IF NOT EXISTS (SELECT 1 FROM accounting.lender_pack_access WHERE pack_id = p.id AND event = 'viewed' AND at > now() - interval '2 minutes' AND detail IS NOT DISTINCT FROM left(p_agent, 200)) THEN
    INSERT INTO accounting.lender_pack_access (tenant_id, pack_id, event, detail) VALUES (p.tenant_id, p.id, 'viewed', left(p_agent, 200));
  END IF;
  RETURN jsonb_build_object('data', p.data, 'checks', p.checks, 'expires', p.share_expires, 'note', p.share_note, 'purpose', p.purpose, 'created_at', p.created_at);
END $$;

REVOKE ALL ON FUNCTION accounting.lender_pack_checks(uuid, date, date), accounting.lender_pack_bank(uuid, date, date), accounting.lender_pack_build(uuid, date, integer),
  accounting.lender_pack_create(uuid, date, integer, text), accounting.lender_pack_share(uuid, uuid, integer, text),
  public.lender_pack_open(text, text) FROM PUBLIC;
REVOKE ALL ON FUNCTION accounting.lender_pack_checks(uuid, date, date), accounting.lender_pack_bank(uuid, date, date) FROM anon, authenticated;
GRANT EXECUTE ON FUNCTION accounting.lender_pack_build(uuid, date, integer), accounting.lender_pack_create(uuid, date, integer, text),
  accounting.lender_pack_share(uuid, uuid, integer, text) TO authenticated;
GRANT EXECUTE ON FUNCTION public.lender_pack_open(text, text) TO anon, authenticated;
