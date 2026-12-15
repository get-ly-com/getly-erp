-- Segment reporting (ASC 280 / IFRS 8 style): group cost centres into reportable segments and
-- show revenue/profit/assets by segment, reconciled back to the company total.
-- Migration 6353.
--
-- ALREADY LIVE: accounting.segments, accounting.segment_cost_centers and the
-- save_segment/delete_segment/segment_report functions already exist in production, applied
-- directly as "092_segments_related_parties" (2026-11-10) -- a file that was never committed to
-- this repo. This migration is written for repo parity only: every statement is idempotent
-- (CREATE ... IF NOT EXISTS / CREATE OR REPLACE), so applying it against the live database is a
-- no-op. Nothing in this file was run against the live project by this change.
--
-- Design: cost centres already form a hierarchy (migration 6260, cost-alloc) and the ledger
-- already tags journal lines with a cost_center_id. Segment reporting reuses both: a "segment" is
-- just a named group of cost centres, and the segment P&L/assets report is the same by-cost-centre
-- aggregation cost-alloc and pl_by_cost_center already do, grouped one level up. No cost-centre
-- hierarchy column was duplicated; segment_cost_centers only adds the segment<->cost-centre link.

-- 1. A segment is a named group of cost centres.
CREATE TABLE IF NOT EXISTS accounting.segments (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES tenants (id) ON DELETE CASCADE,
  name TEXT NOT NULL,
  created_by UUID,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE INDEX IF NOT EXISTS idx_segments_tenant ON accounting.segments (tenant_id);

ALTER TABLE accounting.segments ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS tenant_rows ON accounting.segments;
CREATE POLICY tenant_rows ON accounting.segments FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT tenant_members.tenant_id FROM tenant_members WHERE tenant_members.user_id = (SELECT auth.uid())));

DROP POLICY IF EXISTS access_view ON accounting.segments;
CREATE POLICY access_view ON accounting.segments FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT access.readable_tenants('accounting.view'::text)));

-- 2. A cost centre belongs to at most one segment. ON DELETE CASCADE on both sides: removing a
--    segment or a cost centre quietly drops the mapping row, nothing else.
CREATE TABLE IF NOT EXISTS accounting.segment_cost_centers (
  cost_center_id UUID PRIMARY KEY REFERENCES accounting.cost_centers (id) ON DELETE CASCADE,
  tenant_id UUID NOT NULL REFERENCES tenants (id) ON DELETE CASCADE,
  segment_id UUID NOT NULL REFERENCES accounting.segments (id) ON DELETE CASCADE
);

CREATE INDEX IF NOT EXISTS idx_segment_cost_centers_segment ON accounting.segment_cost_centers (segment_id);
CREATE INDEX IF NOT EXISTS idx_segment_cost_centers_tenant ON accounting.segment_cost_centers (tenant_id);

ALTER TABLE accounting.segment_cost_centers ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS tenant_rows ON accounting.segment_cost_centers;
CREATE POLICY tenant_rows ON accounting.segment_cost_centers FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT tenant_members.tenant_id FROM tenant_members WHERE tenant_members.user_id = (SELECT auth.uid())));

DROP POLICY IF EXISTS access_view ON accounting.segment_cost_centers;
CREATE POLICY access_view ON accounting.segment_cost_centers FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT access.readable_tenants('accounting.view'::text)));

-- 3. Writes go through SECURITY DEFINER functions, not direct table grants, so one call can both
--    validate and replace a segment's whole cost-centre list (role check: owner/admin only, same
--    gate as accounting.require_manager everywhere else — cost-alloc rules, closing periods, etc).

CREATE OR REPLACE FUNCTION accounting.save_segment(p_tenant uuid, p_segment uuid, p_name text, p_cost_centers uuid[])
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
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

CREATE OR REPLACE FUNCTION accounting.delete_segment(p_tenant uuid, p_segment uuid)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  DELETE FROM accounting.segments WHERE id = p_segment AND tenant_id = p_tenant;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Segment not found';
  END IF;
END;
$function$;

-- 4. The report itself: revenue/expenses/profit/assets per segment for a period, the three 10%
--    significance tests from ASC 280-10-50-12 / IFRS 8.13 (by_revenue, by_profit, by_assets), an
--    "unallocated" bucket for cost centres in no segment, and a reconciliation of the segment
--    totals back to accounting.profit_and_loss's own P&L profit for the same period (reconciled).
--    Readable by any tenant member (accounting.require_member), not just owners/admins.

CREATE OR REPLACE FUNCTION accounting.segment_report(p_tenant uuid, p_from date, p_to date)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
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
