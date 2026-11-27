-- RPC: genesis_update_revenue_tracking - Update revenue tracking
-- Migration: 3014

CREATE OR REPLACE FUNCTION genesis.genesis_update_revenue_tracking(
  p_company_id uuid,
  p_revenue_data jsonb
)
RETURNS void AS $$
BEGIN
  UPDATE genesis.companies
  SET revenue_tracking = p_revenue_data
  WHERE id = p_company_id;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

GRANT EXECUTE ON FUNCTION genesis.genesis_update_revenue_tracking(uuid, jsonb) TO authenticated, service_role;
