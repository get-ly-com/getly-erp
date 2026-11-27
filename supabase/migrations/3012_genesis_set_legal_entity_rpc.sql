-- RPC: genesis_set_legal_entity - Set legal entity data
-- Migration: 3012

CREATE OR REPLACE FUNCTION genesis.genesis_set_legal_entity(
  p_company_id uuid,
  p_legal_entity_data jsonb
)
RETURNS void AS $$
BEGIN
  UPDATE genesis.companies
  SET legal_entity_data = p_legal_entity_data
  WHERE id = p_company_id;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

GRANT EXECUTE ON FUNCTION genesis.genesis_set_legal_entity(uuid, jsonb) TO authenticated, service_role;
