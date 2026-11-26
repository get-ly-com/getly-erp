-- 751: WIP / job cost vs budget per project. Purchase orders can now be tied to a project (committed cost).
ALTER TABLE accounting.purchase_orders ADD COLUMN IF NOT EXISTS project_id UUID REFERENCES projects.projects(id) ON DELETE SET NULL;
CREATE INDEX IF NOT EXISTS purchase_orders_project_idx ON accounting.purchase_orders (project_id) WHERE project_id IS NOT NULL;

CREATE OR REPLACE FUNCTION projects.link_po_to_project(p_tenant UUID, p_po UUID, p_project UUID)
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM projects.require_member(p_tenant);
  IF NOT (projects.is_manager(p_tenant) OR projects.can_bill(p_tenant)) THEN RAISE EXCEPTION 'Only a manager or accountant can allocate purchase orders'; END IF;
  IF p_project IS NOT NULL THEN PERFORM projects.get_project(p_tenant, p_project); END IF;
  UPDATE accounting.purchase_orders SET project_id = p_project WHERE id = p_po AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Purchase order not found'; END IF;
END $$;

-- One row per active project. Percent complete = actual cost / estimated total cost (cost-to-cost method).
-- Earned revenue = contract x percent complete. Over-billing = billed - earned (positive = billed ahead of work).
CREATE OR REPLACE FUNCTION projects.job_cost_report(p_tenant UUID)
RETURNS JSONB LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE r RECORD; ov JSONB; out JSONB := '[]'::jsonb; committed NUMERIC; po_actual NUMERIC; actual NUMERIC; est NUMERIC;
  contract NUMERIC; billed NUMERIC; pct NUMERIC; earned NUMERIC; co NUMERIC; pending NUMERIC;
BEGIN
  PERFORM projects.require_member(p_tenant);
  IF NOT projects.is_manager(p_tenant) THEN RAISE EXCEPTION 'Only managers can see job costs'; END IF;
  FOR r IN SELECT * FROM projects.projects WHERE tenant_id = p_tenant AND status NOT IN ('cancelled', 'archived') ORDER BY number LOOP
    ov := projects.construction_overview(p_tenant, r.id);
    SELECT coalesce(sum(amount * coalesce(exchange_rate, 1)) FILTER (WHERE status IN ('approved', 'pending')), 0),
           coalesce(sum(amount * coalesce(exchange_rate, 1)) FILTER (WHERE status = 'billed'), 0)
      INTO committed, po_actual FROM accounting.purchase_orders WHERE tenant_id = p_tenant AND project_id = r.id;
    SELECT coalesce(sum(amount) FILTER (WHERE status = 'approved'), 0), coalesce(sum(amount) FILTER (WHERE status IN ('draft', 'submitted')), 0)
      INTO co, pending FROM projects.change_orders WHERE project_id = r.id;
    actual := coalesce((ov->>'actual_cost')::numeric, 0) + coalesce((ov->>'labour_cost')::numeric, 0) + po_actual;
    contract := coalesce((ov->>'contract_value')::numeric, 0);
    billed := coalesce((ov->>'billed_to_date')::numeric, 0);
    est := greatest(coalesce(r.budget_amount, 0), actual + committed);
    pct := CASE WHEN est > 0 THEN least(1, actual / est) ELSE 0 END;
    earned := round(contract * pct, 2);
    out := out || jsonb_build_object('id', r.id, 'number', r.number, 'name', r.name, 'status', r.status,
      'contract_value', contract, 'approved_changes', co, 'pending_changes', pending,
      'budget', coalesce(r.budget_amount, 0), 'committed', round(committed, 2), 'actual_cost', round(actual, 2),
      'cost_to_complete', round(greatest(est - actual, 0), 2), 'estimated_cost', round(est, 2),
      'budget_variance', round(coalesce(r.budget_amount, 0) - (actual + committed), 2),
      'pct_complete', round(pct * 100, 1), 'earned', earned, 'billed', billed,
      'over_under', round(billed - earned, 2), 'projected_margin', round(contract - est, 2));
  END LOOP;
  RETURN jsonb_build_object('rows', out,
    'unallocated_pos', coalesce((SELECT jsonb_agg(jsonb_build_object('id', id, 'po_number', po_number, 'amount', amount, 'status', status, 'order_date', order_date) ORDER BY order_date DESC)
      FROM (SELECT * FROM accounting.purchase_orders WHERE tenant_id = p_tenant AND project_id IS NULL AND status IN ('approved', 'pending', 'billed') ORDER BY order_date DESC LIMIT 50) x), '[]'::jsonb));
END $$;

REVOKE ALL ON FUNCTION projects.link_po_to_project(uuid,uuid,uuid), projects.job_cost_report(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION projects.link_po_to_project(uuid,uuid,uuid), projects.job_cost_report(uuid) TO authenticated;
