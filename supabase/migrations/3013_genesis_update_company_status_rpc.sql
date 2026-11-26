-- RPC: genesis_update_company_status - Update company status
-- Migration: 3013

CREATE OR REPLACE FUNCTION genesis.genesis_update_company_status(
  p_company_id uuid,
  p_status text
)
RETURNS void AS $$
BEGIN
  IF p_status NOT IN ('pending', 'initializing', 'active', 'suspended', 'dissolved') THEN
    RAISE EXCEPTION 'Invalid status: %', p_status;
  END IF;

  UPDATE genesis.companies
  SET status = p_status
  WHERE id = p_company_id;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

GRANT EXECUTE ON FUNCTION genesis.genesis_update_company_status(uuid, text) TO authenticated, service_role;
