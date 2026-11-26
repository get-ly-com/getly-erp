-- RPC: get_network_topology - Get ownership tree
-- Migration: 3111

CREATE OR REPLACE FUNCTION equity.get_network_topology(p_company_id uuid)
RETURNS jsonb AS $$
DECLARE
  v_topology jsonb;
  v_children jsonb;
  v_parents jsonb;
  v_siblings jsonb;
BEGIN
  -- Get direct children (spawned companies)
  SELECT jsonb_agg(
    jsonb_build_object('company_id', child_company_id, 'spawn_date', spawn_date)
  ) INTO v_children
  FROM equity.spawn_history
  WHERE parent_company_id = p_company_id;

  -- Get parent companies (this company is a child of)
  SELECT jsonb_agg(
    jsonb_build_object('company_id', parent_company_id, 'parent_equity', parent_equity_granted)
  ) INTO v_parents
  FROM equity.spawn_history
  WHERE child_company_id = p_company_id;

  -- Get sibling companies (same parent)
  SELECT jsonb_agg(
    jsonb_build_object('company_id', child_company_id)
  ) INTO v_siblings
  FROM equity.spawn_history
  WHERE parent_company_id = (SELECT parent_company_id FROM equity.spawn_history WHERE child_company_id = p_company_id LIMIT 1)
    AND child_company_id != p_company_id;

  v_topology := jsonb_build_object(
    'company_id', p_company_id,
    'children', COALESCE(v_children, '[]'::jsonb),
    'parents', COALESCE(v_parents, '[]'::jsonb),
    'siblings', COALESCE(v_siblings, '[]'::jsonb)
  );

  RETURN v_topology;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

GRANT EXECUTE ON FUNCTION equity.get_network_topology(uuid) TO authenticated, service_role;
