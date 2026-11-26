-- RPC: spawn_new_company - Create child company from parent
-- Migration: 3109

CREATE OR REPLACE FUNCTION equity.spawn_new_company(
  p_parent_company_id uuid,
  p_market_opportunity text,
  p_initial_capital numeric
)
RETURNS uuid AS $$
DECLARE
  v_child_company_id uuid;
  v_child_name text;
  v_child_slug text;
  v_parent_company genesis.companies%ROWTYPE;
BEGIN
  -- Get parent company info
  SELECT * INTO v_parent_company FROM genesis.companies WHERE id = p_parent_company_id;

  -- Generate child company name and slug
  v_child_name := v_parent_company.name || ' - ' || p_market_opportunity;
  v_child_slug := lower(regexp_replace(v_child_name, '[^a-z0-9]+', '-', 'g'));
  v_child_slug := substring(v_child_slug, 1, 50);

  -- Create child company
  INSERT INTO genesis.companies (tenant_id, name, slug, country_id, industry_id, status)
  VALUES (v_parent_company.tenant_id, v_child_name, v_child_slug, v_parent_company.country_id, v_parent_company.industry_id, 'active')
  RETURNING id INTO v_child_company_id;

  -- Grant 25% equity to parent in child
  INSERT INTO equity.ownership_stakes (company_id, owner_name, percentage_owned, stake_type, equity_class)
  VALUES (v_child_company_id, v_parent_company.name, 25.0, 'investor', 'common');

  -- Log spawn in history
  INSERT INTO equity.spawn_history (parent_company_id, child_company_id, parent_equity_granted, rationale)
  VALUES (p_parent_company_id, v_child_company_id, 25.0, 'Spawned for market opportunity: ' || p_market_opportunity);

  -- Create equity distribution for child
  INSERT INTO equity.equity_distribution (company_id, total_shares, shares_outstanding, shares_reserved)
  VALUES (v_child_company_id, 1000000, 750000, 250000);

  RETURN v_child_company_id;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

GRANT EXECUTE ON FUNCTION equity.spawn_new_company(uuid, text, numeric) TO authenticated, service_role;
