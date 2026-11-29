-- Undo 3061: puts back the exact definitions of accounting.consolidated_pl and accounting.consolidated_bs that were
-- live before 3061 (copied from pg_get_functiondef on 2026-11-29; md5 498f0725757b06ba6d31a76019254174 and
-- 44423e09f6a7329d6e6be51b1a499d6e). Same signatures, security and grants (authenticated only).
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
  ), lines AS (
    SELECT m.tenant_id, a.code, a.name, a.type,
      round(sum(CASE WHEN a.type = 'revenue' THEN l.credit - l.debit ELSE l.debit - l.credit END) * m.rate, 2) AS amount,
      round(coalesce(sum(CASE WHEN a.type = 'revenue' THEN l.credit - l.debit ELSE l.debit - l.credit END)
        FILTER (WHERE e.source_type = 'intercompany'), 0) * m.rate, 2) AS eliminated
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
  ), rows AS (
    SELECT code, min(name) AS name, type, json_object_agg(tenant_id, amount) AS amounts,
      CASE WHEN code IN ('1300', '2300') THEN sum(amount) ELSE 0 END AS elimination,
      CASE WHEN code IN ('1300', '2300') THEN 0 ELSE sum(amount) END AS total
    FROM lines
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
      coalesce((SELECT sum(elimination) FROM rows WHERE code = '2300'), 0) AS due_to
  ), plugs AS (
    SELECT *,
      gross_assets - gross_liabilities - equity - earned AS translation,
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
DELETE FROM supabase_migrations.schema_migrations WHERE name = '3061_group_reports_eliminate_ic_invoices';
NOTIFY pgrst, 'reload schema';
