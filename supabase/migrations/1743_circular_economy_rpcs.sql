-- Phase 8: Supply Chain Optimization Exchange - Circular Economy RPCs
-- Implements marketplace functionality: listings, matching, and transactions

-- RPC 1: Post excess inventory listing
CREATE OR REPLACE FUNCTION supply_chain.post_excess_inventory(
  p_tenant UUID,
  p_network_id UUID,
  p_node_id UUID,
  p_product_name TEXT,
  p_product_category TEXT,
  p_sku TEXT,
  p_quantity_available NUMERIC,
  p_quantity_unit TEXT,
  p_original_unit_cost NUMERIC,
  p_asking_price_per_unit NUMERIC,
  p_currency TEXT,
  p_condition TEXT,
  p_description TEXT DEFAULT NULL,
  p_expires_at TIMESTAMPTZ DEFAULT NULL
)
  RETURNS TABLE(
    listing_id UUID,
    network_id UUID,
    node_id UUID,
    product_name TEXT,
    quantity_available NUMERIC,
    total_value NUMERIC,
    status TEXT,
    posted_at TIMESTAMPTZ,
    expires_at TIMESTAMPTZ
  ) LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $function$
DECLARE
  v_listing_id UUID;
  v_expires_at TIMESTAMPTZ;
BEGIN
  -- Validate tenant and network access
  IF NOT EXISTS (
    SELECT 1 FROM supply_chain.networks
    WHERE id = p_network_id AND tenant_id = p_tenant
  ) THEN
    RAISE EXCEPTION 'Network not found or access denied';
  END IF;

  v_expires_at := COALESCE(p_expires_at, now() + interval '90 days');

  INSERT INTO supply_chain.excess_inventory_listings (
    network_id, node_id, tenant_id,
    product_name, product_category, sku,
    quantity_available, quantity_unit,
    original_unit_cost, asking_price_per_unit, currency,
    condition, description,
    expires_at
  ) VALUES (
    p_network_id, p_node_id, p_tenant,
    p_product_name, p_product_category, p_sku,
    p_quantity_available, p_quantity_unit,
    p_original_unit_cost, p_asking_price_per_unit, p_currency,
    p_condition, p_description,
    v_expires_at
  ) RETURNING id INTO v_listing_id;

  RETURN QUERY
  SELECT
    el.id,
    el.network_id,
    el.node_id,
    el.product_name,
    el.quantity_available,
    el.total_value,
    el.status,
    el.posted_at,
    el.expires_at
  FROM supply_chain.excess_inventory_listings el
  WHERE el.id = v_listing_id;
END;
$function$;

-- RPC 2: Post inventory demand
CREATE OR REPLACE FUNCTION supply_chain.post_inventory_demand(
  p_tenant UUID,
  p_network_id UUID,
  p_node_id UUID,
  p_product_name TEXT,
  p_product_category TEXT,
  p_sku TEXT,
  p_quantity_needed NUMERIC,
  p_quantity_unit TEXT,
  p_budget_per_unit NUMERIC,
  p_currency TEXT,
  p_specifications TEXT DEFAULT NULL,
  p_acceptable_condition TEXT DEFAULT 'any',
  p_priority INTEGER DEFAULT 5,
  p_needed_by_date DATE DEFAULT NULL,
  p_expires_at TIMESTAMPTZ DEFAULT NULL
)
  RETURNS TABLE(
    listing_id UUID,
    network_id UUID,
    node_id UUID,
    product_name TEXT,
    quantity_needed NUMERIC,
    total_budget NUMERIC,
    status TEXT,
    posted_at TIMESTAMPTZ,
    expires_at TIMESTAMPTZ
  ) LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $function$
DECLARE
  v_listing_id UUID;
  v_expires_at TIMESTAMPTZ;
BEGIN
  -- Validate tenant and network access
  IF NOT EXISTS (
    SELECT 1 FROM supply_chain.networks
    WHERE id = p_network_id AND tenant_id = p_tenant
  ) THEN
    RAISE EXCEPTION 'Network not found or access denied';
  END IF;

  v_expires_at := COALESCE(p_expires_at, now() + interval '90 days');

  INSERT INTO supply_chain.inventory_demand_listings (
    network_id, node_id, tenant_id,
    product_name, product_category, sku,
    quantity_needed, quantity_unit,
    budget_per_unit, currency,
    specifications, acceptable_condition,
    priority, needed_by_date,
    expires_at
  ) VALUES (
    p_network_id, p_node_id, p_tenant,
    p_product_name, p_product_category, p_sku,
    p_quantity_needed, p_quantity_unit,
    p_budget_per_unit, p_currency,
    p_specifications, p_acceptable_condition,
    p_priority, p_needed_by_date,
    v_expires_at
  ) RETURNING id INTO v_listing_id;

  RETURN QUERY
  SELECT
    idl.id,
    idl.network_id,
    idl.node_id,
    idl.product_name,
    idl.quantity_needed,
    idl.total_budget,
    idl.status,
    idl.posted_at,
    idl.expires_at
  FROM supply_chain.inventory_demand_listings idl
  WHERE idl.id = v_listing_id;
END;
$function$;

-- RPC 3: Find matching inventory (AI-powered)
CREATE OR REPLACE FUNCTION supply_chain.find_matching_inventory(
  p_tenant UUID,
  p_network_id UUID,
  p_demand_listing_id UUID
)
  RETURNS TABLE(
    match_id UUID,
    excess_listing_id UUID,
    supplier_node_id UUID,
    product_name TEXT,
    matched_quantity NUMERIC,
    agreed_price_per_unit NUMERIC,
    total_agreed_amount NUMERIC,
    match_score NUMERIC,
    score_components JSONB,
    status TEXT
  ) LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $function$
DECLARE
  v_demand supply_chain.inventory_demand_listings%ROWTYPE;
  v_match_id UUID;
  v_config supply_chain.marketplace_config%ROWTYPE;
BEGIN
  -- Get demand listing
  SELECT * INTO v_demand FROM supply_chain.inventory_demand_listings
  WHERE id = p_demand_listing_id AND network_id = p_network_id AND tenant_id = p_tenant;

  IF v_demand.id IS NULL THEN
    RAISE EXCEPTION 'Demand listing not found';
  END IF;

  -- Get marketplace config
  SELECT * INTO v_config FROM supply_chain.marketplace_config
  WHERE tenant_id = p_tenant;

  IF v_config.id IS NULL THEN
    INSERT INTO supply_chain.marketplace_config (tenant_id)
    VALUES (p_tenant)
    RETURNING * INTO v_config;
  END IF;

  -- Find matching excess inventory and create matches
  INSERT INTO supply_chain.circular_matches (
    network_id,
    excess_listing_id,
    demand_listing_id,
    supplier_node_id,
    buyer_node_id,
    tenant_id,
    matched_quantity,
    agreed_price_per_unit,
    match_score,
    score_components,
    status,
    auto_proposed
  )
  SELECT
    p_network_id,
    el.id,
    p_demand_listing_id,
    el.node_id,
    v_demand.node_id,
    p_tenant,
    LEAST(el.quantity_available, v_demand.quantity_needed),
    LEAST(el.asking_price_per_unit, v_demand.budget_per_unit),
    -- Match score calculation
    (
      CASE
        WHEN el.product_category = v_demand.product_category THEN 0.4
        ELSE 0.2
      END +
      CASE
        WHEN el.asking_price_per_unit <= v_demand.budget_per_unit THEN 0.3
        ELSE 0.1
      END +
      CASE
        WHEN el.asking_price_per_unit > el.original_unit_cost * 0.5 THEN 0.15
        ELSE 0.05
      END +
      CASE
        WHEN el.condition IN ('new', 'like_new') AND v_demand.acceptable_condition IN ('new_only', 'like_new_or_better') THEN 0.15
        ELSE 0.05
      END
    )::NUMERIC,
    jsonb_build_object(
      'product_match', CASE WHEN el.product_category = v_demand.product_category THEN 0.9 ELSE 0.5 END,
      'price_fit', CASE WHEN el.asking_price_per_unit <= v_demand.budget_per_unit THEN 0.9 ELSE 0.3 END,
      'quantity_match', LEAST(el.quantity_available, v_demand.quantity_needed) / v_demand.quantity_needed,
      'condition_match', CASE WHEN el.condition IN ('new', 'like_new') THEN 0.9 ELSE 0.5 END
    ),
    'proposed',
    true
  FROM supply_chain.excess_inventory_listings el
  WHERE
    el.network_id = p_network_id
    AND el.tenant_id = p_tenant
    AND el.node_id != v_demand.node_id
    AND el.status = 'active'
    AND el.quantity_available >= (v_demand.quantity_needed * 0.5)
    AND el.asking_price_per_unit <= v_demand.budget_per_unit * 1.2
    AND (el.product_category = v_demand.product_category OR v_demand.product_category IS NULL)
    AND el.expires_at > now()
  ORDER BY
    (
      CASE
        WHEN el.product_category = v_demand.product_category THEN 0.4
        ELSE 0.2
      END +
      CASE
        WHEN el.asking_price_per_unit <= v_demand.budget_per_unit THEN 0.3
        ELSE 0.1
      END +
      CASE
        WHEN el.asking_price_per_unit > el.original_unit_cost * 0.5 THEN 0.15
        ELSE 0.05
      END +
      CASE
        WHEN el.condition IN ('new', 'like_new') AND v_demand.acceptable_condition IN ('new_only', 'like_new_or_better') THEN 0.15
        ELSE 0.05
      END
    ) DESC
  LIMIT 10
  RETURNING supply_chain.circular_matches.id INTO v_match_id;

  RETURN QUERY
  SELECT
    cm.id,
    cm.excess_listing_id,
    cm.supplier_node_id,
    el.product_name,
    cm.matched_quantity,
    cm.agreed_price_per_unit,
    cm.total_agreed_amount,
    cm.match_score,
    cm.score_components,
    cm.status
  FROM supply_chain.circular_matches cm
  JOIN supply_chain.excess_inventory_listings el ON cm.excess_listing_id = el.id
  WHERE cm.demand_listing_id = p_demand_listing_id
    AND cm.status = 'proposed'
  ORDER BY cm.match_score DESC;
END;
$function$;

-- RPC 4: Get marketplace matches (display for dashboard)
CREATE OR REPLACE FUNCTION supply_chain.get_marketplace_matches(
  p_tenant UUID,
  p_network_id UUID,
  p_status TEXT DEFAULT 'proposed',
  p_limit INT DEFAULT 50
)
  RETURNS TABLE(
    match_id UUID,
    supplier_name TEXT,
    buyer_name TEXT,
    product_name TEXT,
    matched_quantity NUMERIC,
    agreed_price_per_unit NUMERIC,
    total_agreed_amount NUMERIC,
    platform_fee_amount NUMERIC,
    match_score NUMERIC,
    status TEXT,
    proposed_at TIMESTAMPTZ
  ) LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $function$
BEGIN
  RETURN QUERY
  SELECT
    cm.id,
    supplier.name,
    buyer.name,
    el.product_name,
    cm.matched_quantity,
    cm.agreed_price_per_unit,
    cm.total_agreed_amount,
    cm.platform_fee_amount,
    cm.match_score,
    cm.status,
    cm.proposed_at
  FROM supply_chain.circular_matches cm
  JOIN supply_chain.nodes supplier ON cm.supplier_node_id = supplier.id
  JOIN supply_chain.nodes buyer ON cm.buyer_node_id = buyer.id
  JOIN supply_chain.excess_inventory_listings el ON cm.excess_listing_id = el.id
  WHERE
    cm.network_id = p_network_id
    AND cm.tenant_id = p_tenant
    AND (p_status IS NULL OR cm.status = p_status)
  ORDER BY cm.match_score DESC
  LIMIT p_limit;
END;
$function$;

-- RPC 5: Accept a match and create transaction
CREATE OR REPLACE FUNCTION supply_chain.accept_match(
  p_tenant UUID,
  p_match_id UUID
)
  RETURNS TABLE(
    match_id UUID,
    status TEXT,
    accepted_at TIMESTAMPTZ,
    transaction_id UUID,
    excess_listing_id UUID,
    demand_listing_id UUID
  ) LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $function$
DECLARE
  v_match supply_chain.circular_matches%ROWTYPE;
  v_transaction_id UUID;
BEGIN
  SELECT * INTO v_match FROM supply_chain.circular_matches
  WHERE id = p_match_id AND tenant_id = p_tenant;

  IF v_match.id IS NULL THEN
    RAISE EXCEPTION 'Match not found';
  END IF;

  IF v_match.status != 'proposed' THEN
    RAISE EXCEPTION 'Match is not in proposed status';
  END IF;

  -- Update match status
  UPDATE supply_chain.circular_matches
  SET
    status = 'accepted',
    accepted_at = now(),
    updated_at = now()
  WHERE id = p_match_id;

  -- Create transaction
  INSERT INTO supply_chain.transactions (
    network_id,
    buyer_node_id,
    supplier_node_id,
    order_id,
    quantity,
    unit_price,
    currency,
    order_date,
    expected_delivery_date,
    status
  ) VALUES (
    v_match.network_id,
    v_match.buyer_node_id,
    v_match.supplier_node_id,
    'CIRCULAR-' || v_match.id::TEXT,
    v_match.matched_quantity,
    v_match.agreed_price_per_unit,
    'USD',
    CURRENT_DATE,
    CURRENT_DATE + interval '14 days',
    'confirmed'
  ) RETURNING id INTO v_transaction_id;

  -- Update match to point to transaction
  UPDATE supply_chain.circular_matches
  SET
    status = 'transaction_created',
    metadata = jsonb_set(metadata, '{transaction_id}', to_jsonb(v_transaction_id))
  WHERE id = p_match_id;

  RETURN QUERY
  SELECT
    p_match_id,
    'transaction_created'::TEXT,
    now(),
    v_transaction_id,
    v_match.excess_listing_id,
    v_match.demand_listing_id;
END;
$function$;

-- RPC 6: Get user's listings
CREATE OR REPLACE FUNCTION supply_chain.get_my_listings(
  p_tenant UUID,
  p_network_id UUID,
  p_node_id UUID,
  p_type TEXT DEFAULT 'all'
)
  RETURNS TABLE(
    listing_id UUID,
    type TEXT,
    product_name TEXT,
    quantity NUMERIC,
    quantity_unit TEXT,
    total_value NUMERIC,
    status TEXT,
    posted_at TIMESTAMPTZ,
    expires_at TIMESTAMPTZ,
    matches_count INT
  ) LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $function$
BEGIN
  IF p_type IN ('excess', 'all') THEN
    RETURN QUERY
    SELECT
      el.id,
      'excess'::TEXT,
      el.product_name,
      el.quantity_available,
      el.quantity_unit,
      el.total_value,
      el.status,
      el.posted_at,
      el.expires_at,
      COALESCE(COUNT(cm.id)::INT, 0) FILTER (WHERE cm.status IN ('proposed', 'accepted'))
    FROM supply_chain.excess_inventory_listings el
    LEFT JOIN supply_chain.circular_matches cm ON el.id = cm.excess_listing_id
    WHERE
      el.tenant_id = p_tenant
      AND el.network_id = p_network_id
      AND el.node_id = p_node_id
    GROUP BY el.id
    ORDER BY el.posted_at DESC;
  END IF;

  IF p_type IN ('demand', 'all') THEN
    RETURN QUERY
    SELECT
      idl.id,
      'demand'::TEXT,
      idl.product_name,
      idl.quantity_needed,
      idl.quantity_unit,
      idl.total_budget,
      idl.status,
      idl.posted_at,
      idl.expires_at,
      COALESCE(COUNT(cm.id)::INT, 0) FILTER (WHERE cm.status IN ('proposed', 'accepted'))
    FROM supply_chain.inventory_demand_listings idl
    LEFT JOIN supply_chain.circular_matches cm ON idl.id = cm.demand_listing_id
    WHERE
      idl.tenant_id = p_tenant
      AND idl.network_id = p_network_id
      AND idl.node_id = p_node_id
    GROUP BY idl.id
    ORDER BY idl.posted_at DESC;
  END IF;
END;
$function$;

-- RPC 7: Get marketplace statistics
CREATE OR REPLACE FUNCTION supply_chain.get_marketplace_stats(
  p_tenant UUID,
  p_network_id UUID DEFAULT NULL
)
  RETURNS TABLE(
    network_id UUID,
    total_active_listings INT,
    excess_listings INT,
    demand_listings INT,
    total_matches INT,
    accepted_matches INT,
    total_circular_value NUMERIC,
    total_matched_value NUMERIC,
    average_match_score NUMERIC,
    platform_fees_collected NUMERIC,
    items_diverted_from_waste INT,
    marketplace_enabled BOOLEAN
  ) LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $function$
BEGIN
  RETURN QUERY
  SELECT
    COALESCE(n.id, p_network_id),
    (COALESCE(excess_count.count, 0) + COALESCE(demand_count.count, 0))::INT,
    COALESCE(excess_count.count, 0)::INT,
    COALESCE(demand_count.count, 0)::INT,
    COALESCE(match_count.count, 0)::INT,
    COALESCE(accepted_count.count, 0)::INT,
    COALESCE(excess_value.total, 0),
    COALESCE(matched_value.total, 0),
    COALESCE(avg_score.avg, 0),
    COALESCE(fees.total, 0),
    COALESCE(diverted_count.count, 0)::INT,
    COALESCE(mc.id, NULL) IS NOT NULL
  FROM supply_chain.networks n
  LEFT JOIN (
    SELECT network_id, COUNT(*) FROM supply_chain.excess_inventory_listings
    WHERE tenant_id = p_tenant AND status = 'active'
    GROUP BY network_id
  ) excess_count ON n.id = excess_count.network_id
  LEFT JOIN (
    SELECT network_id, COUNT(*) FROM supply_chain.inventory_demand_listings
    WHERE tenant_id = p_tenant AND status = 'active'
    GROUP BY network_id
  ) demand_count ON n.id = demand_count.network_id
  LEFT JOIN (
    SELECT network_id, COUNT(*) FROM supply_chain.circular_matches
    WHERE tenant_id = p_tenant
    GROUP BY network_id
  ) match_count ON n.id = match_count.network_id
  LEFT JOIN (
    SELECT network_id, COUNT(*) FROM supply_chain.circular_matches
    WHERE tenant_id = p_tenant AND status = 'accepted'
    GROUP BY network_id
  ) accepted_count ON n.id = accepted_count.network_id
  LEFT JOIN (
    SELECT network_id, SUM(total_value) FROM supply_chain.excess_inventory_listings
    WHERE tenant_id = p_tenant AND status = 'active'
    GROUP BY network_id
  ) excess_value ON n.id = excess_value.network_id
  LEFT JOIN (
    SELECT network_id, SUM(total_agreed_amount) FROM supply_chain.circular_matches
    WHERE tenant_id = p_tenant AND status IN ('accepted', 'transaction_created')
    GROUP BY network_id
  ) matched_value ON n.id = matched_value.network_id
  LEFT JOIN (
    SELECT network_id, AVG(match_score) FROM supply_chain.circular_matches
    WHERE tenant_id = p_tenant
    GROUP BY network_id
  ) avg_score ON n.id = avg_score.network_id
  LEFT JOIN (
    SELECT network_id, SUM(platform_fee_amount) FROM supply_chain.circular_matches
    WHERE tenant_id = p_tenant AND status IN ('accepted', 'transaction_created')
    GROUP BY network_id
  ) fees ON n.id = fees.network_id
  LEFT JOIN (
    SELECT network_id, COUNT(*) FROM supply_chain.circular_matches
    WHERE tenant_id = p_tenant AND status = 'transaction_created'
    GROUP BY network_id
  ) diverted_count ON n.id = diverted_count.network_id
  LEFT JOIN supply_chain.marketplace_config mc ON mc.tenant_id = p_tenant
  WHERE
    n.tenant_id = p_tenant
    AND (p_network_id IS NULL OR n.id = p_network_id)
  LIMIT 1;
END;
$function$;
