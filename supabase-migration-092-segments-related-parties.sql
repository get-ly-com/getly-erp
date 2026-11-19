-- Run after supabase-migration-086.
-- IFRS 8 operating segments and IAS 24 related party disclosures. Reporting only: nothing posts to the ledger.
--   Segments group cost centres. segment_report gives revenue, expenses, profit and assets per segment plus an
--   "Unallocated" line (lines with no cost centre, or a cost centre not mapped to a segment), reconciled to the
--   P&L profit. Quantitative thresholds (IFRS 8.13): a segment is reportable if its revenue, absolute profit or
--   loss, or assets are 10% or more of the combined figure; warn if reportable segments carry under 75% of
--   external revenue (IFRS 8.15).
--   Related parties link to customers, vendors and an employee. related_party_report gives sales (invoices),
--   purchases (bills), open receivables and payables at the period end, and key management compensation
--   estimated from the linked employee's current pay rate.
-- Owners and admins change the set-up; members read the reports.

CREATE TABLE accounting.segments (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  name TEXT NOT NULL CHECK (length(trim(name)) BETWEEN 1 AND 80),
  created_by UUID,
  created_at TIMESTAMP DEFAULT now(),
  UNIQUE (tenant_id, name)
);

CREATE TABLE accounting.segment_cost_centers (
  cost_center_id UUID PRIMARY KEY REFERENCES accounting.cost_centers(id) ON DELETE CASCADE,  -- a cost centre sits in one segment
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  segment_id UUID NOT NULL REFERENCES accounting.segments(id) ON DELETE CASCADE
);
CREATE INDEX idx_segment_cost_centers ON accounting.segment_cost_centers (segment_id);

CREATE TABLE accounting.related_parties (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  name TEXT NOT NULL CHECK (length(trim(name)) BETWEEN 1 AND 120),
  relationship TEXT NOT NULL CHECK (relationship IN ('parent', 'subsidiary', 'associate', 'key_management',
    'close_family', 'kmp_controlled', 'other')),
  customer_id UUID REFERENCES accounting.customers(id) ON DELETE SET NULL,
  vendor_id UUID REFERENCES accounting.vendors(id) ON DELETE SET NULL,
  employee_id UUID REFERENCES hr.employees(id) ON DELETE SET NULL,
  notes TEXT CHECK (length(notes) <= 500),
  created_by UUID,
  created_at TIMESTAMP DEFAULT now()
);
CREATE INDEX idx_related_parties_tenant ON accounting.related_parties (tenant_id);

ALTER TABLE accounting.segments ENABLE ROW LEVEL SECURITY;
ALTER TABLE accounting.segment_cost_centers ENABLE ROW LEVEL SECURITY;
ALTER TABLE accounting.related_parties ENABLE ROW LEVEL SECURITY;
CREATE POLICY tenant_rows ON accounting.segments FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = (select auth.uid())));
CREATE POLICY tenant_rows ON accounting.segment_cost_centers FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = (select auth.uid())));
CREATE POLICY tenant_rows ON accounting.related_parties FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = (select auth.uid())));
GRANT SELECT ON accounting.segments, accounting.segment_cost_centers, accounting.related_parties TO authenticated;
CREATE TRIGGER audit_row AFTER INSERT OR UPDATE OR DELETE ON accounting.segments
  FOR EACH ROW EXECUTE FUNCTION accounting.audit_row();
CREATE TRIGGER audit_row AFTER INSERT OR UPDATE OR DELETE ON accounting.related_parties
  FOR EACH ROW EXECUTE FUNCTION accounting.audit_row();

-- Create or rename a segment and set its cost centres (moving them from any other segment).
CREATE FUNCTION accounting.save_segment(p_tenant uuid, p_segment uuid, p_name text, p_cost_centers uuid[])
 RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  v_id UUID := p_segment;
  v_name TEXT := trim(coalesce(p_name, ''));
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF length(v_name) NOT BETWEEN 1 AND 80 THEN
    RAISE EXCEPTION 'Enter a segment name (up to 80 characters)';
  END IF;
  IF EXISTS (SELECT 1 FROM accounting.segments WHERE tenant_id = p_tenant AND lower(name) = lower(v_name)
             AND id IS DISTINCT FROM p_segment) THEN
    RAISE EXCEPTION 'A segment called % already exists', v_name;
  END IF;
  IF EXISTS (SELECT 1 FROM unnest(coalesce(p_cost_centers, '{}')) c
             WHERE NOT EXISTS (SELECT 1 FROM accounting.cost_centers cc WHERE cc.id = c AND cc.tenant_id = p_tenant)) THEN
    RAISE EXCEPTION 'Cost centre not found';
  END IF;

  IF v_id IS NULL THEN
    INSERT INTO accounting.segments (tenant_id, name, created_by) VALUES (p_tenant, v_name, (select auth.uid()))
    RETURNING id INTO v_id;
  ELSE
    UPDATE accounting.segments SET name = v_name WHERE id = v_id AND tenant_id = p_tenant;
    IF NOT FOUND THEN
      RAISE EXCEPTION 'Segment not found';
    END IF;
  END IF;

  DELETE FROM accounting.segment_cost_centers WHERE segment_id = v_id;
  INSERT INTO accounting.segment_cost_centers (cost_center_id, tenant_id, segment_id)
  SELECT DISTINCT c, p_tenant, v_id FROM unnest(coalesce(p_cost_centers, '{}')) c
  ON CONFLICT (cost_center_id) DO UPDATE SET segment_id = EXCLUDED.segment_id;
  RETURN v_id;
END;
$function$;

CREATE FUNCTION accounting.delete_segment(p_tenant uuid, p_segment uuid)
 RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  DELETE FROM accounting.segments WHERE id = p_segment AND tenant_id = p_tenant;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Segment not found';
  END IF;
END;
$function$;

CREATE FUNCTION accounting.segment_report(p_tenant uuid, p_from date, p_to date)
 RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  v_result JSONB;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF p_from IS NULL OR p_to IS NULL OR p_from > p_to THEN
    RAISE EXCEPTION 'Choose a start date on or before the end date';
  END IF;

  WITH pl AS (
    SELECT sc.segment_id,
      coalesce(sum(l.credit - l.debit) FILTER (WHERE a.type = 'revenue'), 0) AS revenue,
      coalesce(sum(l.debit - l.credit) FILTER (WHERE a.type = 'expense'), 0) AS expenses
    FROM accounting.journal_lines l
    JOIN accounting.journal_entries e ON e.id = l.entry_id
    JOIN accounting.accounts a ON a.id = l.account_id
    LEFT JOIN accounting.segment_cost_centers sc ON sc.cost_center_id = l.cost_center_id AND sc.tenant_id = p_tenant
    WHERE l.tenant_id = p_tenant AND a.type IN ('revenue', 'expense')
      AND e.entry_date BETWEEN p_from AND p_to AND e.source_type <> 'closing'
    GROUP BY sc.segment_id
  ), assets AS (
    SELECT sc.segment_id, coalesce(sum(l.debit - l.credit), 0) AS assets
    FROM accounting.journal_lines l
    JOIN accounting.journal_entries e ON e.id = l.entry_id
    JOIN accounting.accounts a ON a.id = l.account_id
    LEFT JOIN accounting.segment_cost_centers sc ON sc.cost_center_id = l.cost_center_id AND sc.tenant_id = p_tenant
    WHERE l.tenant_id = p_tenant AND a.type = 'asset' AND e.entry_date <= p_to
    GROUP BY sc.segment_id
  ), seg AS (
    SELECT s.id, s.name, coalesce(p.revenue, 0) AS revenue, coalesce(p.expenses, 0) AS expenses,
      coalesce(p.revenue, 0) - coalesce(p.expenses, 0) AS profit, coalesce(x.assets, 0) AS assets,
      coalesce((SELECT jsonb_agg(jsonb_build_object('id', c.id, 'code', c.code, 'name', c.name) ORDER BY c.code)
        FROM accounting.segment_cost_centers m JOIN accounting.cost_centers c ON c.id = m.cost_center_id
        WHERE m.segment_id = s.id), '[]') AS cost_centers
    FROM accounting.segments s
    LEFT JOIN pl p ON p.segment_id = s.id
    LEFT JOIN assets x ON x.segment_id = s.id
    WHERE s.tenant_id = p_tenant
  ), comb AS (
    SELECT coalesce(sum(revenue), 0) AS revenue,
      greatest(coalesce(sum(profit) FILTER (WHERE profit > 0), 0), coalesce(-sum(profit) FILTER (WHERE profit < 0), 0)) AS profit,
      coalesce(sum(assets), 0) AS assets
    FROM seg
  ), tested AS (
    SELECT seg.*,
      (comb.revenue > 0 AND seg.revenue >= 0.1 * comb.revenue) AS by_revenue,
      (comb.profit > 0 AND abs(seg.profit) >= 0.1 * comb.profit) AS by_profit,
      (comb.assets > 0 AND seg.assets >= 0.1 * comb.assets) AS by_assets
    FROM seg, comb
  ), un AS (
    SELECT coalesce((SELECT revenue FROM pl WHERE segment_id IS NULL), 0) AS revenue,
      coalesce((SELECT expenses FROM pl WHERE segment_id IS NULL), 0) AS expenses,
      coalesce((SELECT assets FROM assets WHERE segment_id IS NULL), 0) AS assets
  ), tot AS (
    SELECT coalesce(sum(revenue), 0) AS revenue, coalesce(sum(expenses), 0) AS expenses FROM pl
  ), ledger AS (
    -- The P&L profit, computed the same way as accounting.profit_and_loss
    SELECT coalesce(sum(l.credit - l.debit), 0) AS profit
    FROM accounting.journal_lines l
    JOIN accounting.journal_entries e ON e.id = l.entry_id
    JOIN accounting.accounts a ON a.id = l.account_id
    WHERE l.tenant_id = p_tenant AND a.type IN ('revenue', 'expense')
      AND e.entry_date BETWEEN p_from AND p_to AND e.source_type <> 'closing'
  ), rep AS (
    SELECT coalesce(sum(revenue) FILTER (WHERE by_revenue OR by_profit OR by_assets), 0) AS revenue FROM tested
  )
  SELECT jsonb_build_object(
    'currency', accounting.base_currency(p_tenant),
    'from', p_from, 'to', p_to,
    'segments', coalesce((SELECT jsonb_agg(jsonb_build_object(
        'id', t.id, 'name', t.name, 'revenue', t.revenue, 'expenses', t.expenses, 'profit', t.profit, 'assets', t.assets,
        'cost_centers', t.cost_centers,
        'revenue_pct', CASE WHEN comb.revenue > 0 THEN round(100 * t.revenue / comb.revenue, 1) END,
        'profit_pct', CASE WHEN comb.profit > 0 THEN round(100 * abs(t.profit) / comb.profit, 1) END,
        'assets_pct', CASE WHEN comb.assets > 0 THEN round(100 * t.assets / comb.assets, 1) END,
        'by_revenue', t.by_revenue, 'by_profit', t.by_profit, 'by_assets', t.by_assets,
        'reportable', t.by_revenue OR t.by_profit OR t.by_assets
      ) ORDER BY t.revenue DESC, t.name) FROM tested t, comb), '[]'),
    'unallocated', (SELECT jsonb_build_object('revenue', revenue, 'expenses', expenses, 'profit', revenue - expenses, 'assets', assets) FROM un),
    'total', (SELECT jsonb_build_object('revenue', revenue, 'expenses', expenses, 'profit', revenue - expenses) FROM tot),
    'pl_profit', (SELECT profit FROM ledger),
    'reconciled', (SELECT tot.revenue - tot.expenses FROM tot) = (SELECT profit FROM ledger),
    'combined', (SELECT jsonb_build_object('revenue', revenue, 'profit', profit, 'assets', assets) FROM comb),
    'reportable_revenue', (SELECT revenue FROM rep),
    'reportable_coverage_pct', CASE WHEN (SELECT revenue FROM tot) > 0
      THEN round(100 * (SELECT revenue FROM rep) / (SELECT revenue FROM tot), 1) END,
    'coverage_warning', (SELECT revenue FROM tot) > 0 AND (SELECT revenue FROM rep) < 0.75 * (SELECT revenue FROM tot),
    'cost_centers', coalesce((SELECT jsonb_agg(jsonb_build_object('id', c.id, 'code', c.code, 'name', c.name,
        'segment_id', m.segment_id) ORDER BY c.code)
      FROM accounting.cost_centers c LEFT JOIN accounting.segment_cost_centers m ON m.cost_center_id = c.id
      WHERE c.tenant_id = p_tenant), '[]')
  ) INTO v_result;
  RETURN v_result;
END;
$function$;

CREATE FUNCTION accounting.save_related_party(p_tenant uuid, p_party uuid, p_name text, p_relationship text,
  p_customer uuid, p_vendor uuid, p_employee uuid, p_notes text)
 RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  v_id UUID;
  v_name TEXT := trim(coalesce(p_name, ''));
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF length(v_name) NOT BETWEEN 1 AND 120 THEN
    RAISE EXCEPTION 'Enter the related party''s name (up to 120 characters)';
  END IF;
  IF p_relationship IS NULL OR p_relationship NOT IN ('parent', 'subsidiary', 'associate', 'key_management',
      'close_family', 'kmp_controlled', 'other') THEN
    RAISE EXCEPTION 'Choose the relationship';
  END IF;
  IF p_customer IS NOT NULL AND NOT EXISTS (SELECT 1 FROM accounting.customers WHERE id = p_customer AND tenant_id = p_tenant) THEN
    RAISE EXCEPTION 'Customer not found';
  END IF;
  IF p_vendor IS NOT NULL AND NOT EXISTS (SELECT 1 FROM accounting.vendors WHERE id = p_vendor AND tenant_id = p_tenant) THEN
    RAISE EXCEPTION 'Vendor not found';
  END IF;
  IF p_employee IS NOT NULL AND NOT EXISTS (SELECT 1 FROM hr.employees WHERE id = p_employee AND tenant_id = p_tenant) THEN
    RAISE EXCEPTION 'Employee not found';
  END IF;
  IF length(p_notes) > 500 THEN
    RAISE EXCEPTION 'Keep notes to 500 characters';
  END IF;

  IF p_party IS NULL THEN
    INSERT INTO accounting.related_parties (tenant_id, name, relationship, customer_id, vendor_id, employee_id, notes, created_by)
    VALUES (p_tenant, v_name, p_relationship, p_customer, p_vendor, p_employee, nullif(trim(p_notes), ''), (select auth.uid()))
    RETURNING id INTO v_id;
  ELSE
    UPDATE accounting.related_parties SET name = v_name, relationship = p_relationship, customer_id = p_customer,
      vendor_id = p_vendor, employee_id = p_employee, notes = nullif(trim(p_notes), '')
    WHERE id = p_party AND tenant_id = p_tenant RETURNING id INTO v_id;
    IF v_id IS NULL THEN
      RAISE EXCEPTION 'Related party not found';
    END IF;
  END IF;
  RETURN v_id;
END;
$function$;

CREATE FUNCTION accounting.delete_related_party(p_tenant uuid, p_party uuid)
 RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  DELETE FROM accounting.related_parties WHERE id = p_party AND tenant_id = p_tenant;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Related party not found';
  END IF;
END;
$function$;

CREATE FUNCTION accounting.related_party_report(p_tenant uuid, p_from date, p_to date)
 RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  v_days NUMERIC;
  v_result JSONB;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF p_from IS NULL OR p_to IS NULL OR p_from > p_to THEN
    RAISE EXCEPTION 'Choose a start date on or before the end date';
  END IF;
  v_days := p_to - p_from + 1;

  WITH rows AS (
    SELECT r.*, c.name AS customer_name, v.name AS vendor_name,
      nullif(trim(coalesce(emp.first_name, '') || ' ' || coalesce(emp.last_name, '')), '') AS employee_name,
      -- Sales: invoices issued in the period, net of credit notes in the period (base currency)
      coalesce((SELECT sum(i.base_amount) FROM accounting.invoices i WHERE i.tenant_id = p_tenant AND i.customer_id = r.customer_id
        AND i.status IN ('sent', 'partial', 'paid') AND i.invoice_date BETWEEN p_from AND p_to), 0)
      - coalesce((SELECT sum(cn.base_amount) FROM accounting.credit_notes cn JOIN accounting.invoices i ON i.id = cn.invoice_id
        WHERE cn.tenant_id = p_tenant AND i.customer_id = r.customer_id AND cn.voided_at IS NULL
          AND cn.credit_date BETWEEN p_from AND p_to), 0) AS sales,
      -- Purchases: bills dated in the period, net of vendor credits in the period
      coalesce((SELECT sum(b.base_amount) FROM accounting.bills b WHERE b.tenant_id = p_tenant AND b.vendor_id = r.vendor_id
        AND b.status IN ('open', 'partial', 'paid') AND b.bill_date BETWEEN p_from AND p_to), 0)
      - coalesce((SELECT sum(vc.base_amount) FROM accounting.vendor_credits vc JOIN accounting.bills b ON b.id = vc.bill_id
        WHERE vc.tenant_id = p_tenant AND b.vendor_id = r.vendor_id AND vc.voided_at IS NULL
          AND vc.credit_date BETWEEN p_from AND p_to), 0) AS purchases,
      -- Receivable at the period end (same rule as accounting.customer_statement)
      coalesce((SELECT sum(i.base_amount
          - coalesce((SELECT sum(p.control_amount) FROM accounting.payments p
                      WHERE p.invoice_id = i.id AND p.voided_at IS NULL AND p.payment_date <= p_to), 0)
          - coalesce((SELECT sum(cn.base_amount) FROM accounting.credit_notes cn
                      WHERE cn.invoice_id = i.id AND cn.voided_at IS NULL AND cn.refund_account_id IS NULL
                        AND cn.credit_date <= p_to), 0))
        FROM accounting.invoices i WHERE i.tenant_id = p_tenant AND i.customer_id = r.customer_id
          AND i.status IN ('sent', 'partial', 'paid') AND i.invoice_date <= p_to), 0) AS receivable,
      -- Payable at the period end
      coalesce((SELECT sum(b.base_amount
          - coalesce((SELECT sum(p.control_amount) FROM accounting.payments p
                      WHERE p.bill_id = b.id AND p.voided_at IS NULL AND p.payment_date <= p_to), 0)
          - coalesce((SELECT sum(vc.base_amount) FROM accounting.vendor_credits vc
                      WHERE vc.bill_id = b.id AND vc.voided_at IS NULL AND vc.credit_date <= p_to), 0))
        FROM accounting.bills b WHERE b.tenant_id = p_tenant AND b.vendor_id = r.vendor_id
          AND b.status IN ('open', 'partial', 'paid') AND b.bill_date <= p_to), 0) AS payable,
      -- Key management compensation for the period, estimated from the current pay rate
      CASE WHEN r.relationship = 'key_management' AND comp.employee_id IS NOT NULL THEN round(
        CASE comp.pay_type WHEN 'salary' THEN comp.amount
          WHEN 'hourly' THEN comp.amount * coalesce(comp.hours_per_week, 40) * 52 ELSE 0 END * v_days / 365, 2)
      END AS compensation
    FROM accounting.related_parties r
    LEFT JOIN accounting.customers c ON c.id = r.customer_id
    LEFT JOIN accounting.vendors v ON v.id = r.vendor_id
    LEFT JOIN hr.employees emp ON emp.id = r.employee_id AND emp.tenant_id = p_tenant
    LEFT JOIN hr.compensation comp ON comp.employee_id = r.employee_id AND comp.tenant_id = p_tenant
    WHERE r.tenant_id = p_tenant
  )
  SELECT jsonb_build_object(
    'currency', accounting.base_currency(p_tenant),
    'from', p_from, 'to', p_to,
    'parties', coalesce((SELECT jsonb_agg(jsonb_build_object(
        'id', id, 'name', name, 'relationship', relationship, 'notes', notes,
        'customer_id', customer_id, 'customer_name', customer_name, 'vendor_id', vendor_id, 'vendor_name', vendor_name,
        'employee_id', employee_id, 'employee_name', employee_name,
        'sales', sales, 'purchases', purchases, 'receivable', receivable, 'payable', payable, 'compensation', compensation
      ) ORDER BY relationship, name) FROM rows), '[]'),
    'totals', (SELECT jsonb_build_object('sales', coalesce(sum(sales), 0), 'purchases', coalesce(sum(purchases), 0),
        'receivable', coalesce(sum(receivable), 0), 'payable', coalesce(sum(payable), 0),
        'key_management_compensation', coalesce(sum(compensation), 0)) FROM rows),
    'customers', coalesce((SELECT jsonb_agg(jsonb_build_object('id', id, 'name', name) ORDER BY name)
      FROM accounting.customers WHERE tenant_id = p_tenant), '[]'),
    'vendors', coalesce((SELECT jsonb_agg(jsonb_build_object('id', id, 'name', name) ORDER BY name)
      FROM accounting.vendors WHERE tenant_id = p_tenant), '[]'),
    'employees', coalesce((SELECT jsonb_agg(jsonb_build_object('id', id, 'name', trim(first_name || ' ' || last_name)) ORDER BY first_name, last_name)
      FROM hr.employees WHERE tenant_id = p_tenant AND (end_date IS NULL OR end_date >= p_from)), '[]')
  ) INTO v_result;
  RETURN v_result;
END;
$function$;

REVOKE EXECUTE ON FUNCTION accounting.save_segment(uuid, uuid, text, uuid[]), accounting.delete_segment(uuid, uuid),
  accounting.segment_report(uuid, date, date),
  accounting.save_related_party(uuid, uuid, text, text, uuid, uuid, uuid, text), accounting.delete_related_party(uuid, uuid),
  accounting.related_party_report(uuid, date, date) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION accounting.save_segment(uuid, uuid, text, uuid[]), accounting.delete_segment(uuid, uuid),
  accounting.segment_report(uuid, date, date),
  accounting.save_related_party(uuid, uuid, text, text, uuid, uuid, uuid, text), accounting.delete_related_party(uuid, uuid),
  accounting.related_party_report(uuid, date, date) TO authenticated;

NOTIFY pgrst, 'reload schema';
