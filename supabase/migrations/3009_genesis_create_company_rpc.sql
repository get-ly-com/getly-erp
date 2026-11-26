-- RPC: genesis_create_company - Create new autonomous company
-- Migration: 3009

CREATE OR REPLACE FUNCTION genesis.genesis_create_company(
  p_tenant_id uuid,
  p_name text,
  p_country text,
  p_industry_id uuid
)
RETURNS uuid AS $$
DECLARE
  v_company_id uuid;
  v_slug text;
BEGIN
  -- Generate slug from name
  v_slug := lower(regexp_replace(p_name, '[^a-z0-9]+', '-', 'g'));
  v_slug := substring(v_slug, 1, 50);

  -- Create company
  INSERT INTO genesis.companies (tenant_id, name, slug, country_id, industry_id)
  VALUES (p_tenant_id, p_name, v_slug, p_country::uuid, p_industry_id)
  RETURNING id INTO v_company_id;

  -- Create brand assets placeholder
  INSERT INTO genesis.brand_assets (company_id)
  VALUES (v_company_id);

  -- Create market positioning placeholder
  INSERT INTO genesis.market_positioning (company_id)
  VALUES (v_company_id);

  -- Spawn async jobs for all setup stages
  INSERT INTO genesis.genesis_jobs (company_id, stage, status)
  VALUES
    (v_company_id, 'legal_entity_setup', 'pending'),
    (v_company_id, 'tax_registration', 'pending'),
    (v_company_id, 'bank_account_setup', 'pending'),
    (v_company_id, 'brand_assets_generation', 'pending'),
    (v_company_id, 'initial_market_positioning', 'pending'),
    (v_company_id, 'revenue_tracking_setup', 'pending');

  RETURN v_company_id;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

-- Grant execute to authenticated users
GRANT EXECUTE ON FUNCTION genesis.genesis_create_company(uuid, text, text, uuid) TO authenticated;
