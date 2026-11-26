-- 281: Consolidated cash for a group: opening, movement and closing cash per company and in total,
-- translated to the group currency, with the effect of exchange rates shown separately.
-- Opening at the closing rate the day before p_from, movement at the average rate, closing at the closing rate.
CREATE OR REPLACE FUNCTION accounting.consolidated_cash(p_tenant uuid, p_from date, p_to date)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE the_group uuid := accounting.require_group(p_tenant); rows jsonb;
BEGIN
  IF NOT access.group_allows(the_group, 'accounting.view') AND NOT access.group_allows(the_group, 'accounting.manage') THEN
    RAISE EXCEPTION 'You need accounting access in every company of this group' USING ERRCODE = '42501';
  END IF;
  WITH m AS (
    SELECT c.tenant_id, t.name, accounting.base_currency(c.tenant_id) AS cur
    FROM accounting.group_companies c JOIN public.tenants t ON t.id = c.tenant_id WHERE c.group_id = the_group
  ), b AS (
    SELECT m.tenant_id, m.name, m.cur,
      coalesce(sum(l.debit - l.credit) FILTER (WHERE e.entry_date < p_from), 0) AS opening,
      coalesce(sum(l.debit - l.credit) FILTER (WHERE e.entry_date BETWEEN p_from AND p_to AND l.debit > 0), 0) AS cash_in,
      coalesce(sum(l.credit - l.debit) FILTER (WHERE e.entry_date BETWEEN p_from AND p_to AND l.credit > 0), 0) AS cash_out
    FROM m
    LEFT JOIN accounting.accounts a ON a.tenant_id = m.tenant_id AND a.is_cash
    LEFT JOIN accounting.journal_lines l ON l.account_id = a.id
    LEFT JOIN accounting.journal_entries e ON e.id = l.entry_id AND e.entry_date <= p_to
    WHERE l.id IS NULL OR e.id IS NOT NULL
    GROUP BY m.tenant_id, m.name, m.cur
  ), x AS (
    SELECT b.*,
      accounting.group_rate(the_group, b.cur, p_from - 1, false) AS r_open,
      accounting.group_rate(the_group, b.cur, p_to, true) AS r_avg,
      accounting.group_rate(the_group, b.cur, p_to, false) AS r_close
    FROM b
  ), y AS (
    SELECT x.*, round(opening * r_open, 2) AS g_open, round(cash_in * r_avg, 2) AS g_in, round(cash_out * r_avg, 2) AS g_out,
      round((opening + cash_in - cash_out) * r_close, 2) AS g_close
    FROM x
  )
  SELECT jsonb_agg(jsonb_build_object('id', tenant_id, 'name', name, 'currency', cur,
      'opening', opening, 'cash_in', cash_in, 'cash_out', cash_out, 'closing', opening + cash_in - cash_out,
      'group_opening', g_open, 'group_in', g_in, 'group_out', g_out, 'group_closing', g_close,
      'fx_effect', g_close - g_open - g_in + g_out) ORDER BY name)
    INTO rows FROM y;
  RETURN jsonb_build_object(
    'currency', (SELECT currency FROM accounting.company_groups WHERE id = the_group),
    'from', p_from, 'to', p_to, 'companies', coalesce(rows, '[]'::jsonb),
    'totals', (SELECT jsonb_build_object(
      'opening', coalesce(sum((r->>'group_opening')::numeric), 0), 'cash_in', coalesce(sum((r->>'group_in')::numeric), 0),
      'cash_out', coalesce(sum((r->>'group_out')::numeric), 0), 'fx_effect', coalesce(sum((r->>'fx_effect')::numeric), 0),
      'closing', coalesce(sum((r->>'group_closing')::numeric), 0)) FROM jsonb_array_elements(coalesce(rows, '[]'::jsonb)) r));
END $$;
GRANT EXECUTE ON FUNCTION accounting.consolidated_cash(uuid, date, date) TO authenticated;
