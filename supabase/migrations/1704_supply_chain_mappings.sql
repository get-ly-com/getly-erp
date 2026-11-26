-- Phase 1: Supply Chain Network Graph - Mappings table
-- Industry-specific chain templates for quick network creation

CREATE TABLE supply_chain.mappings (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES auth.tenants(id) ON DELETE CASCADE,
  industry_id text NOT NULL,
  product_category text NOT NULL,
  template_name text NOT NULL,
  description text,
  typical_tier_count integer DEFAULT 3,
  typical_node_count integer DEFAULT 5,
  typical_lead_time_days integer DEFAULT 30,
  recommended_tier_structure jsonb NOT NULL DEFAULT '[]'::jsonb,
  critical_nodes jsonb DEFAULT '[]'::jsonb,
  common_bottlenecks text[],
  compliance_notes text,
  status text NOT NULL DEFAULT 'active' CHECK (status IN ('active', 'archived')),
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  metadata jsonb DEFAULT '{}'::jsonb,
  UNIQUE(tenant_id, industry_id, product_category)
);

CREATE INDEX idx_mappings_tenant ON supply_chain.mappings(tenant_id);
CREATE INDEX idx_mappings_industry ON supply_chain.mappings(industry_id);
CREATE INDEX idx_mappings_category ON supply_chain.mappings(product_category);

-- Trigger to update updated_at
CREATE OR REPLACE FUNCTION supply_chain.update_mappings_timestamp()
RETURNS TRIGGER AS $$
BEGIN
  NEW.updated_at = now();
  RETURN NEW;
END;
$$ LANGUAGE plpgsql;

CREATE TRIGGER mappings_update_timestamp
BEFORE UPDATE ON supply_chain.mappings
FOR EACH ROW
EXECUTE FUNCTION supply_chain.update_mappings_timestamp();

-- RPC FUNCTIONS - Phase 1

-- 1. map_supply_chain: Create a new supply chain network
CREATE OR REPLACE FUNCTION supply_chain.map_supply_chain(
  p_buyer_id uuid,
  p_product_category text
)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $$
DECLARE
  v_network_id uuid;
  v_tenant_id uuid;
BEGIN
  v_tenant_id := auth.uid()::uuid;

  INSERT INTO supply_chain.networks (tenant_id, buyer_id, product_category, name)
  VALUES (v_tenant_id, p_buyer_id, p_product_category, 'Network for ' || p_product_category)
  RETURNING id INTO v_network_id;

  RETURN v_network_id;
END;
$$;

-- 2. get_supply_chain_graph: Retrieve full network graph with depth
CREATE OR REPLACE FUNCTION supply_chain.get_supply_chain_graph(
  p_network_id uuid,
  p_depth integer DEFAULT 3
)
RETURNS TABLE (
  nodes jsonb,
  edges jsonb,
  metadata jsonb
)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $$
DECLARE
  v_nodes jsonb;
  v_edges jsonb;
  v_metadata jsonb;
BEGIN
  -- Collect all nodes in network
  SELECT jsonb_agg(
    jsonb_build_object(
      'id', n.id,
      'supplier_id', n.supplier_id,
      'tier_level', n.tier_level,
      'quality_score', n.quality_score,
      'reliability_score', n.reliability_score,
      'capacity_units', n.capacity_units,
      'lead_time_days', n.lead_time_days,
      'country_code', n.country_code,
      'status', n.status
    )
  ) INTO v_nodes
  FROM supply_chain.nodes n
  WHERE n.network_id = p_network_id;

  -- Collect all edges in network
  SELECT jsonb_agg(
    jsonb_build_object(
      'id', e.id,
      'buyer_node_id', e.buyer_node_id,
      'supplier_node_id', e.supplier_node_id,
      'relationship_type', e.relationship_type,
      'dependency_critical', e.dependency_critical,
      'volume_units', e.volume_units,
      'price_per_unit', e.price_per_unit,
      'status', e.status
    )
  ) INTO v_edges
  FROM supply_chain.edges e
  WHERE e.network_id = p_network_id;

  -- Gather metadata
  SELECT jsonb_build_object(
    'network_id', n.id,
    'tier_depth', n.tier_depth,
    'total_supplier_count', n.total_supplier_count,
    'status', n.status
  ) INTO v_metadata
  FROM supply_chain.networks n
  WHERE n.id = p_network_id;

  RETURN QUERY SELECT v_nodes, v_edges, v_metadata;
END;
$$;

-- 3. add_supplier_to_chain: Add a supplier as a node in the network
CREATE OR REPLACE FUNCTION supply_chain.add_supplier_to_chain(
  p_buyer_id uuid,
  p_supplier_id uuid,
  p_tier integer
)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $$
DECLARE
  v_network_id uuid;
  v_node_id uuid;
  v_tenant_id uuid;
BEGIN
  v_tenant_id := auth.uid()::uuid;

  -- Get the buyer's default network or create one
  SELECT id INTO v_network_id
  FROM supply_chain.networks
  WHERE buyer_id = p_buyer_id AND tenant_id = v_tenant_id
  LIMIT 1;

  IF v_network_id IS NULL THEN
    INSERT INTO supply_chain.networks (tenant_id, buyer_id, product_category, name)
    VALUES (v_tenant_id, p_buyer_id, 'General', 'Default Network')
    RETURNING id INTO v_network_id;
  END IF;

  INSERT INTO supply_chain.nodes (network_id, supplier_id, tier_level)
  VALUES (v_network_id, p_supplier_id, p_tier)
  ON CONFLICT (network_id, supplier_id) DO UPDATE SET tier_level = p_tier
  RETURNING id INTO v_node_id;

  RETURN v_node_id;
END;
$$;

-- 4. trace_supply_chain_upstream: Trace all suppliers up the chain
CREATE OR REPLACE FUNCTION supply_chain.trace_supply_chain_upstream(
  p_supplier_id uuid,
  p_depth integer DEFAULT 3
)
RETURNS TABLE (
  supplier_id uuid,
  tier_level integer,
  relationship_type text,
  quality_score numeric,
  lead_time_days integer
)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $$
BEGIN
  RETURN QUERY
  WITH RECURSIVE chain AS (
    SELECT n.id, n.supplier_id, n.tier_level, 0 as depth
    FROM supply_chain.nodes n
    WHERE n.supplier_id = p_supplier_id

    UNION ALL

    SELECT n.id, n.supplier_id, n.tier_level, c.depth + 1
    FROM supply_chain.nodes n
    INNER JOIN supply_chain.edges e ON n.id = e.supplier_node_id
    INNER JOIN chain c ON e.buyer_node_id = c.id
    WHERE c.depth < p_depth
  )
  SELECT DISTINCT
    c.supplier_id,
    c.tier_level,
    e.relationship_type,
    n.quality_score,
    n.lead_time_days
  FROM chain c
  LEFT JOIN supply_chain.nodes n ON c.id = n.id
  LEFT JOIN supply_chain.edges e ON n.id = e.supplier_node_id;
END;
$$;

-- 5. analyze_chain_dependencies: Identify critical dependencies in network
CREATE OR REPLACE FUNCTION supply_chain.analyze_chain_dependencies(
  p_network_id uuid
)
RETURNS TABLE (
  edge_id uuid,
  buyer_supplier_pair text,
  criticality text,
  alternative_count integer,
  backup_available boolean
)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $$
BEGIN
  RETURN QUERY
  SELECT
    e.id,
    CONCAT(nb.supplier_id::text, ' → ', ns.supplier_id::text) as buyer_supplier_pair,
    CASE
      WHEN e.dependency_critical THEN 'CRITICAL'
      WHEN COUNT(DISTINCT e2.id) > 1 THEN 'HAS_ALTERNATIVES'
      ELSE 'SINGLE_SOURCE'
    END as criticality,
    COUNT(DISTINCT e2.id) - 1 as alternative_count,
    EXISTS(
      SELECT 1 FROM supply_chain.edges e3
      WHERE e3.buyer_node_id = e.buyer_node_id
      AND e3.relationship_type IN ('backup', 'alternative')
      AND e3.status = 'active'
    ) as backup_available
  FROM supply_chain.edges e
  INNER JOIN supply_chain.nodes nb ON e.buyer_node_id = nb.id
  INNER JOIN supply_chain.nodes ns ON e.supplier_node_id = ns.id
  LEFT JOIN supply_chain.edges e2 ON e.buyer_node_id = e2.buyer_node_id AND e2.network_id = p_network_id
  WHERE e.network_id = p_network_id AND e.status = 'active'
  GROUP BY e.id, nb.supplier_id, ns.supplier_id, e.dependency_critical;
END;
$$;

-- 6. get_critical_path: Find the critical path (longest/most constrained path)
CREATE OR REPLACE FUNCTION supply_chain.get_critical_path(
  p_network_id uuid
)
RETURNS TABLE (
  node_sequence text[],
  total_lead_time_days integer,
  bottleneck_node_id uuid,
  bottleneck_constraint text
)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $$
DECLARE
  v_max_lead_time integer;
  v_bottleneck_node_id uuid;
  v_node_sequence text[];
BEGIN
  -- Find the path with maximum lead time
  SELECT
    MAX(lead_time),
    bottleneck_id,
    node_path
  INTO
    v_max_lead_time,
    v_bottleneck_node_id,
    v_node_sequence
  FROM (
    SELECT
      SUM(n.lead_time_days) as lead_time,
      MAX(n.id) as bottleneck_id,
      ARRAY_AGG(DISTINCT n.supplier_id::text ORDER BY n.supplier_id::text) as node_path
    FROM supply_chain.nodes n
    INNER JOIN supply_chain.edges e ON n.id = e.supplier_node_id
    WHERE n.network_id = p_network_id
    GROUP BY e.buyer_node_id
  ) subquery;

  RETURN QUERY SELECT v_node_sequence, v_max_lead_time, v_bottleneck_node_id, 'Maximum lead time constraint';
END;
$$;

-- 7. identify_bottlenecks: Find capacity, quality, or delivery bottlenecks
CREATE OR REPLACE FUNCTION supply_chain.identify_bottlenecks(
  p_network_id uuid
)
RETURNS TABLE (
  node_id uuid,
  supplier_id uuid,
  bottleneck_type text,
  severity text,
  current_value numeric,
  recommended_action text
)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $$
BEGIN
  RETURN QUERY
  SELECT
    n.id,
    n.supplier_id,
    CASE
      WHEN n.capacity_units < 100 THEN 'CAPACITY'
      WHEN n.quality_score < 80 THEN 'QUALITY'
      WHEN n.lead_time_days > 30 THEN 'DELIVERY_TIME'
      ELSE 'PERFORMANCE'
    END as bottleneck_type,
    CASE
      WHEN (n.capacity_units < 100 OR n.quality_score < 70 OR n.lead_time_days > 45) THEN 'CRITICAL'
      ELSE 'WARNING'
    END as severity,
    COALESCE(n.capacity_units, n.quality_score, n.lead_time_days::numeric) as current_value,
    CASE
      WHEN n.capacity_units < 100 THEN 'Consider additional tier 2/3 suppliers'
      WHEN n.quality_score < 80 THEN 'Request quality improvement plan'
      WHEN n.lead_time_days > 30 THEN 'Negotiate lead time reduction or add backup supplier'
      ELSE 'Monitor performance metrics'
    END as recommended_action
  FROM supply_chain.nodes n
  WHERE n.network_id = p_network_id
  AND (n.capacity_units < 100 OR n.quality_score < 80 OR n.lead_time_days > 30);
END;
$$;

-- 8. suggest_alternative_suppliers: Find alternative suppliers for a tier
CREATE OR REPLACE FUNCTION supply_chain.suggest_alternative_suppliers(
  p_buyer_id uuid,
  p_tier_level integer
)
RETURNS TABLE (
  supplier_id uuid,
  supplier_name text,
  quality_score numeric,
  reliability_score numeric,
  lead_time_days integer,
  match_score numeric
)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $$
BEGIN
  RETURN QUERY
  SELECT
    n.supplier_id,
    c.name as supplier_name,
    n.quality_score,
    n.reliability_score,
    n.lead_time_days,
    (n.quality_score * 0.5 + n.reliability_score * 0.3 + (100 - (n.lead_time_days::numeric / 10)) * 0.2) as match_score
  FROM supply_chain.nodes n
  INNER JOIN crm.companies c ON n.supplier_id = c.id
  WHERE n.tier_level = p_tier_level
  AND n.status = 'active'
  AND NOT EXISTS (
    SELECT 1 FROM supply_chain.edges e
    INNER JOIN supply_chain.nodes bn ON e.buyer_node_id = bn.id
    WHERE bn.supplier_id = p_buyer_id AND e.supplier_node_id = n.id
  )
  ORDER BY match_score DESC
  LIMIT 10;
END;
$$;

-- Grant permissions to anon role for queries used by UI
GRANT SELECT ON supply_chain.networks TO anon;
GRANT SELECT ON supply_chain.nodes TO anon;
GRANT SELECT ON supply_chain.edges TO anon;
GRANT SELECT ON supply_chain.transactions TO anon;
GRANT SELECT ON supply_chain.mappings TO anon;
