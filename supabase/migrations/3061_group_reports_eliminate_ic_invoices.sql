-- 3061: the Company group P&L and balance sheet remove intercompany invoices, the same way the Consolidation
-- worksheet (accounting.consolidation_build) does, so both screens agree.
--   consolidated_pl: the seller's revenue on an intercompany invoice and the buyer's cost on the matching bill are
--     eliminated like register charges already were (the rate difference stays in elimination_difference).
--   consolidated_bs: the open receivable (seller, account 1200) and payable (buyer, account 2000) on intercompany
--     invoices are eliminated at closing rates; any rate difference between the two goes to the translation line,
--     as the worksheet books it to the translation reserve (3360).
-- Same signatures, return shapes, security and grants. Groups without intercompany invoices get identical output.
-- Undo: supabase/rollback/3061_group_reports_eliminate_ic_invoices_down.sql

CREATE OR REPLACE FUNCTION accounting.consolidated_pl(p_tenant uuid, p_from date, p_to date)
 RETURNS json
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  the_group UUID := accounting.require_group(p_tenant);
  result JSON;
BEGIN
  WITH members AS (
    SELECT c.tenant_id, t.name AS company, accounting.base_currency(c.tenant_id) AS currency,
      accounting.group_rate(the_group, accounting.base_currency(c.tenant_id), p_to, true) AS rate
    FROM accounting.group_companies c JOIN public.tenants t ON t.id = c.tenant_id
    WHERE c.group_id = the_group
  ), ic_docs AS (
    -- journal entries of intercompany invoices (seller) and their matching bills (buyer) in this group
    SELECT 'invoice'::text AS source_type, x.invoice_id AS source_id FROM accounting.intercompany_invoices x WHERE x.group_id = the_group
    UNION ALL
    SELECT 'bill'::text, x.bill_id FROM accounting.intercompany_invoices x WHERE x.group_id = the_group
  ), lines AS (
    SELECT m.tenant_id, a.code, a.name, a.type,
      round(sum(CASE WHEN a.type = 'revenue' THEN l.credit - l.debit ELSE l.debit - l.credit END) * m.rate, 2) AS amount,
      round(coalesce(sum(CASE WHEN a.type = 'revenue' THEN l.credit - l.debit ELSE l.debit - l.credit END)
        FILTER (WHERE e.source_type = 'intercompany'
          OR EXISTS (SELECT 1 FROM ic_docs d WHERE d.source_type = e.source_type AND d.source_id = e.source_id)), 0) * m.rate, 2) AS eliminated
    FROM members m
    JOIN accounting.journal_lines l ON l.tenant_id = m.tenant_id
    JOIN accounting.journal_entries e ON e.id = l.entry_id
    JOIN accounting.accounts a ON a.id = l.account_id
    WHERE a.type IN ('revenue', 'expense') AND e.entry_date BETWEEN p_from AND p_to AND e.source_type <> 'closing'
    GROUP BY m.tenant_id, m.rate, a.code, a.name, a.type
  ), rows AS (
    SELECT code, min(name) AS name, type, json_object_agg(tenant_id, amount) AS amounts,
      sum(eliminated) AS elimination, sum(amount) - sum(eliminated) AS total
    FROM lines
    GROUP BY code, type
    HAVING bool_or(amount <> 0 OR eliminated <> 0)
  ), totals AS (
    SELECT
      coalesce(sum(total) FILTER (WHERE type = 'revenue'), 0) AS revenue,
      coalesce(sum(total) FILTER (WHERE type = 'expense'), 0) AS expenses,
      coalesce(sum(elimination) FILTER (WHERE type = 'revenue'), 0)
        - coalesce(sum(elimination) FILTER (WHERE type = 'expense'), 0) AS difference
    FROM rows
  )
  SELECT json_build_object(
    'companies', (SELECT json_agg(json_build_object('id', tenant_id, 'name', company, 'currency', currency, 'rate', rate) ORDER BY company) FROM members),
    'revenue', coalesce((SELECT json_agg(r ORDER BY r.code) FROM rows r WHERE r.type = 'revenue'), '[]'::json),
    'expenses', coalesce((SELECT json_agg(r ORDER BY r.code) FROM rows r WHERE r.type = 'expense'), '[]'::json),
    'total_revenue', totals.revenue,
    'total_expenses', totals.expenses,
    'elimination_difference', totals.difference,
    'net_income', totals.revenue - totals.expenses + totals.difference
  ) INTO result FROM totals;

  RETURN result;
END;
$function$;

CREATE OR REPLACE FUNCTION accounting.consolidated_bs(p_tenant uuid, p_as_of date)
 RETURNS json
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  the_group UUID := accounting.require_group(p_tenant);
  result JSON;
BEGIN
  WITH members AS (
    SELECT c.tenant_id, t.name AS company, accounting.base_currency(c.tenant_id) AS currency,
      accounting.group_rate(the_group, accounting.base_currency(c.tenant_id), p_as_of, false) AS closing_rate,
      accounting.group_rate(the_group, accounting.base_currency(c.tenant_id), p_as_of, true) AS average_rate
    FROM accounting.group_companies c JOIN public.tenants t ON t.id = c.tenant_id
    WHERE c.group_id = the_group
  ), balances AS (
    SELECT m.tenant_id, m.closing_rate, m.average_rate, a.code, a.name, a.type,
      sum(CASE WHEN a.type IN ('asset', 'expense') THEN l.debit - l.credit ELSE l.credit - l.debit END) AS balance
    FROM members m
    JOIN accounting.journal_lines l ON l.tenant_id = m.tenant_id
    JOIN accounting.journal_entries e ON e.id = l.entry_id
    JOIN accounting.accounts a ON a.id = l.account_id
    WHERE e.entry_date <= p_as_of
    GROUP BY m.tenant_id, m.closing_rate, m.average_rate, a.code, a.name, a.type
  ), lines AS (
    SELECT tenant_id, code, name, type,
      round(balance * CASE WHEN type = 'equity' THEN average_rate ELSE closing_rate END, 2) AS amount
    FROM balances
    WHERE type IN ('asset', 'liability', 'equity') AND balance <> 0
  ), earnings AS (
    SELECT tenant_id,
      round(coalesce(sum(CASE WHEN type = 'revenue' THEN balance ELSE -balance END), 0) * max(average_rate), 2) AS amount
    FROM balances
    WHERE type IN ('revenue', 'expense')
    GROUP BY tenant_id
  ), ic_open AS (
    -- open intercompany invoices: seller's receivable and buyer's payable at closing rates (as consolidation_build)
    SELECT
      coalesce(sum(round(greatest(i.amount - i.amount_paid, 0) * mf.closing_rate, 2)), 0) AS receivable,
      coalesce(sum(round(b.base_amount * greatest(b.amount - b.amount_paid, 0) / nullif(b.amount, 0) * mt.closing_rate, 2)), 0) AS payable
    FROM accounting.intercompany_invoices x
    JOIN accounting.invoices i ON i.id = x.invoice_id
    JOIN accounting.bills b ON b.id = x.bill_id
    JOIN members mf ON mf.tenant_id = x.from_tenant
    JOIN members mt ON mt.tenant_id = x.to_tenant
    WHERE x.group_id = the_group AND i.invoice_date <= p_as_of AND i.status IN ('sent', 'partial', 'paid')
  ), rows AS (
    SELECT code, min(name) AS name, type, json_object_agg(tenant_id, amount) AS amounts,
      CASE WHEN code IN ('1300', '2300') THEN sum(amount)
        WHEN code = '1200' AND type = 'asset' THEN max(o.receivable)
        WHEN code = '2000' AND type = 'liability' THEN max(o.payable)
        ELSE 0 END AS elimination,
      CASE WHEN code IN ('1300', '2300') THEN 0
        WHEN code = '1200' AND type = 'asset' THEN sum(amount) - max(o.receivable)
        WHEN code = '2000' AND type = 'liability' THEN sum(amount) - max(o.payable)
        ELSE sum(amount) END AS total
    FROM lines CROSS JOIN ic_open o
    GROUP BY code, type
  ), totals AS (
    SELECT
      coalesce((SELECT sum(total) FROM rows WHERE type = 'asset'), 0) AS assets,
      coalesce((SELECT sum(total) FROM rows WHERE type = 'liability'), 0) AS liabilities,
      coalesce((SELECT sum(total) FROM rows WHERE type = 'equity'), 0) AS equity,
      coalesce((SELECT sum(amount) FROM earnings), 0) AS earned,
      coalesce((SELECT sum(amount) FROM lines WHERE type = 'asset'), 0) AS gross_assets,
      coalesce((SELECT sum(amount) FROM lines WHERE type = 'liability'), 0) AS gross_liabilities,
      coalesce((SELECT sum(elimination) FROM rows WHERE code = '1300'), 0) AS due_from,
      coalesce((SELECT sum(elimination) FROM rows WHERE code = '2300'), 0) AS due_to,
      coalesce((SELECT sum(elimination) FROM rows WHERE code = '1200' AND type = 'asset'), 0) AS ic_receivable,
      coalesce((SELECT sum(elimination) FROM rows WHERE code = '2000' AND type = 'liability'), 0) AS ic_payable
  ), plugs AS (
    SELECT *,
      gross_assets - gross_liabilities - equity - earned - ic_receivable + ic_payable AS translation,
      due_to - due_from AS intercompany_difference
    FROM totals
  )
  SELECT json_build_object(
    'companies', (SELECT json_agg(json_build_object(
        'id', tenant_id, 'name', company, 'currency', currency, 'closing_rate', closing_rate, 'average_rate', average_rate
      ) ORDER BY company) FROM members),
    'assets', coalesce((SELECT json_agg(r ORDER BY r.code) FROM rows r WHERE r.type = 'asset'), '[]'::json),
    'liabilities', coalesce((SELECT json_agg(r ORDER BY r.code) FROM rows r WHERE r.type = 'liability'), '[]'::json),
    'equity', coalesce((SELECT json_agg(r ORDER BY r.code) FROM rows r WHERE r.type = 'equity'), '[]'::json),
    'earnings', (SELECT coalesce(json_object_agg(tenant_id, amount), '{}'::json) FROM earnings),
    'total_earnings', plugs.earned,
    'translation', plugs.translation,
    'intercompany_difference', plugs.intercompany_difference,
    'total_assets', plugs.assets,
    'total_liabilities', plugs.liabilities,
    'total_equity', plugs.equity + plugs.earned + plugs.translation + plugs.intercompany_difference,
    'balanced', plugs.assets = plugs.liabilities + plugs.equity + plugs.earned + plugs.translation + plugs.intercompany_difference
  ) INTO result FROM plugs;

  RETURN result;
END;
$function$;

REVOKE ALL ON FUNCTION accounting.consolidated_pl(uuid, date, date) FROM public, anon;
REVOKE ALL ON FUNCTION accounting.consolidated_bs(uuid, date) FROM public, anon;
GRANT EXECUTE ON FUNCTION accounting.consolidated_pl(uuid, date, date) TO authenticated;
GRANT EXECUTE ON FUNCTION accounting.consolidated_bs(uuid, date) TO authenticated;
