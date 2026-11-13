-- Run after supabase-migration-060.
-- Finance command centre: one call with the signals that matter to a business of any size.
-- * Size: staff, revenue and costs over the last 12 months, currencies used, companies in the group.
--   The company can pin its size (small, mid-size, enterprise); otherwise it is worked out.
-- * Getting paid: days sales outstanding, how late customers pay, overdue money by customer.
-- * Paying: days payables outstanding.
-- * Group: cash in every company of the group the person is a member of (never others).
-- * Foreign-currency volume over 12 months, to show what bank FX markups cost.

ALTER TABLE treasury.settings ADD COLUMN size_tier TEXT CHECK (size_tier IN ('small', 'mid', 'enterprise'));

CREATE FUNCTION treasury.command_centre(p_tenant UUID)
RETURNS JSON
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  base TEXT;
  v_group UUID;
  result JSON;
BEGIN
  PERFORM treasury.require_reader(p_tenant);
  base := accounting.base_currency(p_tenant);
  SELECT group_id INTO v_group FROM accounting.group_companies WHERE tenant_id = p_tenant;

  WITH pl AS (
    SELECT
      coalesce(sum(l.credit - l.debit) FILTER (WHERE a.type = 'revenue'), 0) AS revenue,
      coalesce(sum(l.debit - l.credit) FILTER (WHERE a.type = 'expense'), 0) AS expenses
    FROM accounting.journal_lines l
    JOIN accounting.journal_entries e ON e.id = l.entry_id
    JOIN accounting.accounts a ON a.id = l.account_id
    WHERE l.tenant_id = p_tenant AND e.entry_date > current_date - 365
  ),
  ar AS (
    SELECT coalesce(sum(i.base_amount - i.base_settled), 0) AS open,
      coalesce(sum(i.base_amount - i.base_settled) FILTER (WHERE coalesce(i.due_date, i.invoice_date) < current_date), 0) AS overdue,
      count(*) FILTER (WHERE coalesce(i.due_date, i.invoice_date) < current_date) AS overdue_count
    FROM accounting.invoices i
    WHERE i.tenant_id = p_tenant AND i.status IN ('sent', 'partial') AND i.base_amount > i.base_settled
  ),
  ap AS (
    SELECT coalesce(sum(b.base_amount - b.base_settled), 0) AS open,
      coalesce(sum(b.base_amount) FILTER (WHERE b.bill_date > current_date - 365), 0) AS billed_12m
    FROM accounting.bills b
    WHERE b.tenant_id = p_tenant AND b.status IN ('open', 'partial', 'paid')
  ),
  paid AS (
    SELECT avg(greatest(i.paid_at::date - i.due_date, 0)) AS days_late,
      avg(i.paid_at::date - i.invoice_date) AS days_to_pay,
      count(*) FILTER (WHERE i.paid_at::date > i.due_date) AS late_count,
      count(*) AS paid_count
    FROM accounting.invoices i
    WHERE i.tenant_id = p_tenant AND i.status = 'paid' AND i.paid_at IS NOT NULL AND i.due_date IS NOT NULL
      AND i.paid_at > now() - interval '1 year'
  ),
  late AS (
    SELECT coalesce(c.name, i.customer_name) AS party, i.customer_id,
      sum(i.base_amount - i.base_settled) AS amount, count(*) AS invoices,
      max(current_date - coalesce(i.due_date, i.invoice_date)) AS oldest_days
    FROM accounting.invoices i
    LEFT JOIN accounting.customers c ON c.id = i.customer_id
    WHERE i.tenant_id = p_tenant AND i.status IN ('sent', 'partial') AND i.base_amount > i.base_settled
      AND coalesce(i.due_date, i.invoice_date) < current_date
    GROUP BY 1, 2
  ),
  fx AS (
    SELECT currency, sum(base_amount) AS volume, count(*) AS documents FROM (
      SELECT i.currency, i.base_amount FROM accounting.invoices i
        WHERE i.tenant_id = p_tenant AND i.currency IS NOT NULL AND i.currency <> base AND i.invoice_date > current_date - 365 AND i.status <> 'void'
      UNION ALL
      SELECT b.currency, b.base_amount FROM accounting.bills b
        WHERE b.tenant_id = p_tenant AND b.currency IS NOT NULL AND b.currency <> base AND b.bill_date > current_date - 365 AND b.status NOT IN ('void', 'draft')
    ) d GROUP BY currency
  ),
  grp AS (
    SELECT t.id, t.name, accounting.base_currency(t.id) AS currency,
      coalesce((SELECT sum(l.debit - l.credit) FROM accounting.journal_lines l JOIN accounting.accounts a ON a.id = l.account_id
                WHERE l.tenant_id = t.id AND a.is_cash), 0) AS cash,
      t.id = p_tenant AS is_current
    FROM accounting.group_companies gc
    JOIN public.tenants t ON t.id = gc.tenant_id
    WHERE v_group IS NOT NULL AND gc.group_id = v_group
      -- Only companies this person belongs to
      AND EXISTS (SELECT 1 FROM public.tenant_members m WHERE m.tenant_id = t.id AND m.user_id = auth.uid())
  )
  SELECT json_build_object(
    'base', base,
    'as_of', current_date,
    'company', (SELECT name FROM public.tenants WHERE id = p_tenant),
    'size_tier', (SELECT size_tier FROM treasury.settings WHERE tenant_id = p_tenant),
    'staff', (SELECT count(*) FROM hr.employees WHERE tenant_id = p_tenant AND (end_date IS NULL OR end_date >= current_date)),
    'revenue_12m', (SELECT revenue FROM pl),
    'expenses_12m', (SELECT expenses FROM pl),
    'ar_open', (SELECT open FROM ar),
    'ar_overdue', (SELECT overdue FROM ar),
    'ar_overdue_count', (SELECT overdue_count FROM ar),
    'ap_open', (SELECT open FROM ap),
    'ap_billed_12m', (SELECT billed_12m FROM ap),
    'avg_days_late', (SELECT round(days_late, 1) FROM paid),
    'avg_days_to_pay', (SELECT round(days_to_pay, 1) FROM paid),
    'late_share', (SELECT CASE WHEN paid_count > 0 THEN round(late_count::numeric / paid_count * 100, 1) END FROM paid),
    'paid_invoices_12m', (SELECT paid_count FROM paid),
    'late_customers', coalesce((SELECT json_agg(l ORDER BY l.amount DESC) FROM (SELECT * FROM late ORDER BY amount DESC LIMIT 6) l), '[]'::json),
    'fx', coalesce((SELECT json_agg(f ORDER BY f.volume DESC) FROM fx f), '[]'::json),
    'group', CASE WHEN v_group IS NULL THEN NULL ELSE json_build_object(
      'name', (SELECT name FROM accounting.company_groups WHERE id = v_group),
      'currency', (SELECT currency FROM accounting.company_groups WHERE id = v_group),
      'companies', coalesce((SELECT json_agg(g ORDER BY g.is_current DESC, g.name) FROM grp g), '[]'::json),
      'total_companies', (SELECT count(*) FROM accounting.group_companies WHERE group_id = v_group)
    ) END
  ) INTO result;
  RETURN result;
END;
$$;

CREATE FUNCTION treasury.set_size_tier(p_tenant UUID, p_tier TEXT)
RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF p_tier IS NOT NULL AND p_tier NOT IN ('small', 'mid', 'enterprise') THEN
    RAISE EXCEPTION 'Choose small, mid-size or enterprise';
  END IF;
  INSERT INTO treasury.settings (tenant_id, size_tier) VALUES (p_tenant, p_tier)
  ON CONFLICT (tenant_id) DO UPDATE SET size_tier = excluded.size_tier, updated_at = now();
END;
$$;

REVOKE ALL ON FUNCTION treasury.command_centre(UUID), treasury.set_size_tier(UUID, TEXT) FROM public, anon;
GRANT EXECUTE ON FUNCTION treasury.command_centre(UUID), treasury.set_size_tier(UUID, TEXT) TO authenticated;
NOTIFY pgrst, 'reload schema';
