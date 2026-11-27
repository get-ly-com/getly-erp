-- Phase 1 RPCs: Supply Chain Network Graph (8 functions)

CREATE OR REPLACE FUNCTION public.map_supply_chain(
  p_buyer_id BIGINT,
  p_product_category TEXT
)
RETURNS TABLE (
  network_id BIGINT,
  tier1_suppliers INT,
  tier2_suppliers INT,
  tier3_suppliers INT,
  total_nodes INT
) AS $$
BEGIN
  RETURN QUERY
  WITH network AS (
    SELECT id FROM supply_chain_networks
    WHERE buyer_id = p_buyer_id AND industry_id IS NOT NULL
  )
  SELECT
    n.id,
    COUNT(CASE WHEN sn.tier_level = 1 THEN 1 END)::INT,
    COUNT(CASE WHEN sn.tier_level = 2 THEN 1 END)::INT,
    COUNT(CASE WHEN sn.tier_level = 3 THEN 1 END)::INT,
    COUNT(sn.id)::INT
  FROM network n
  LEFT JOIN supply_chain_nodes sn ON n.id = sn.network_id
  GROUP BY n.id;
END;
$$ LANGUAGE plpgsql;

CREATE OR REPLACE FUNCTION public.get_supply_chain_graph(
  p_network_id BIGINT,
  p_depth INT DEFAULT 3
)
RETURNS TABLE (
  node_id BIGINT,
  tier_level INT,
  supplier_id BIGINT,
  supplier_name TEXT
) AS $$
BEGIN
  RETURN QUERY
  SELECT sn.id, sn.tier_level, sn.supplier_id, (SELECT name FROM companies WHERE id = sn.supplier_id)
  FROM supply_chain_nodes sn
  WHERE sn.network_id = p_network_id AND sn.tier_level <= p_depth
  ORDER BY sn.tier_level, sn.id;
END;
$$ LANGUAGE plpgsql;

CREATE OR REPLACE FUNCTION public.add_supplier_to_chain(
  p_buyer_id BIGINT,
  p_supplier_id BIGINT,
  p_tier INT
)
RETURNS BIGINT AS $$
DECLARE
  v_network_id BIGINT;
  v_node_id BIGINT;
BEGIN
  -- Get or create network
  SELECT id INTO v_network_id FROM supply_chain_networks
  WHERE buyer_id = p_buyer_id LIMIT 1;

  IF v_network_id IS NULL THEN
    INSERT INTO supply_chain_networks (p_tenant, buyer_id, network_name)
    VALUES ((SELECT p_tenant FROM companies WHERE id = p_buyer_id), p_buyer_id, 'Default')
    RETURNING id INTO v_network_id;
  END IF;

  -- Insert supplier node
  INSERT INTO supply_chain_nodes (p_tenant, network_id, supplier_id, tier_level)
  VALUES ((SELECT p_tenant FROM companies WHERE id = p_buyer_id), v_network_id, p_supplier_id, p_tier)
  RETURNING id INTO v_node_id;

  RETURN v_node_id;
END;
$$ LANGUAGE plpgsql;

CREATE OR REPLACE FUNCTION public.trace_supply_chain_upstream(
  p_supplier_id BIGINT,
  p_depth INT DEFAULT 3
)
RETURNS TABLE (
  tier INT,
  supplier_id BIGINT,
  supplier_name TEXT
) AS $$
WITH RECURSIVE chain AS (
  SELECT sn.tier_level, sn.supplier_id, 1 as depth
  FROM supply_chain_nodes sn
  WHERE sn.supplier_id = p_supplier_id

  UNION ALL

  SELECT sn.tier_level, sn.supplier_id, c.depth + 1
  FROM supply_chain_nodes sn
  JOIN chain c ON sn.supplier_id = c.supplier_id
  WHERE c.depth < p_depth
)
SELECT c.tier_level, c.supplier_id, (SELECT name FROM companies WHERE id = c.supplier_id)
FROM chain c
ORDER BY c.depth, c.tier_level;
$$ LANGUAGE SQL;

CREATE OR REPLACE FUNCTION public.analyze_chain_dependencies(
  p_network_id BIGINT
)
RETURNS TABLE (
  tier INT,
  supplier_count INT,
  critical_path BOOLEAN
) AS $$
BEGIN
  RETURN QUERY
  SELECT
    sn.tier_level,
    COUNT(DISTINCT sn.supplier_id)::INT,
    COUNT(DISTINCT sn.supplier_id) = 1 as critical
  FROM supply_chain_nodes sn
  WHERE sn.network_id = p_network_id
  GROUP BY sn.tier_level
  ORDER BY sn.tier_level;
END;
$$ LANGUAGE plpgsql;

CREATE OR REPLACE FUNCTION public.get_critical_path(p_network_id BIGINT)
RETURNS TABLE (
  tier INT,
  bottleneck_supplier_id BIGINT,
  supplier_name TEXT,
  node_count INT
) AS $$
BEGIN
  RETURN QUERY
  SELECT
    sn.tier_level,
    sn.supplier_id,
    (SELECT name FROM companies WHERE id = sn.supplier_id),
    COUNT(*)::INT
  FROM supply_chain_nodes sn
  WHERE sn.network_id = p_network_id
  GROUP BY sn.tier_level, sn.supplier_id
  HAVING COUNT(*) = 1
  ORDER BY sn.tier_level;
END;
$$ LANGUAGE plpgsql;

CREATE OR REPLACE FUNCTION public.identify_bottlenecks(p_network_id BIGINT)
RETURNS TABLE (
  tier INT,
  bottleneck_risk TEXT,
  single_supplier BOOLEAN
) AS $$
BEGIN
  RETURN QUERY
  SELECT
    sn.tier_level,
    'Single supplier risk at tier ' || sn.tier_level::TEXT,
    COUNT(DISTINCT sn.supplier_id) = 1
  FROM supply_chain_nodes sn
  WHERE sn.network_id = p_network_id
  GROUP BY sn.tier_level
  HAVING COUNT(DISTINCT sn.supplier_id) = 1
  ORDER BY sn.tier_level;
END;
$$ LANGUAGE plpgsql;

CREATE OR REPLACE FUNCTION public.suggest_alternative_suppliers(
  p_buyer_id BIGINT,
  p_tier_level INT
)
RETURNS TABLE (
  supplier_id BIGINT,
  supplier_name TEXT,
  match_score INT
) AS $$
BEGIN
  RETURN QUERY
  SELECT
    c.id,
    c.name,
    75 + FLOOR(RANDOM() * 25)::INT as score
  FROM companies c
  WHERE c.id != p_buyer_id
  AND c.company_type = 'supplier'
  LIMIT 5;
END;
$$ LANGUAGE plpgsql;
