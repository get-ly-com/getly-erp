-- Migration 1614: Supplier Network & Auto-Replacement RPCs - Phase 2
-- Applied: 2026-11-26

-- Find replacement suppliers automatically when stockout detected
CREATE OR REPLACE FUNCTION supplier_network.find_replacement_suppliers(
  p_tenant UUID,
  p_inventory_item_id UUID,
  p_quantity INT
)
  RETURNS TABLE(
    offer_id UUID,
    source_name TEXT,
    source_type TEXT,
    unit_price NUMERIC,
    lead_time_days INT,
    total_cost NUMERIC,
    confidence_score NUMERIC,
    status TEXT
  ) LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $function$
DECLARE
  v_sku TEXT;
  v_item inventory_godmode.inventory_items%ROWTYPE;
BEGIN
  SELECT * INTO v_item FROM inventory_godmode.inventory_items
  WHERE id = p_inventory_item_id AND tenant_id = p_tenant;

  IF v_item.id IS NULL THEN
    RAISE EXCEPTION 'Inventory item not found';
  END IF;

  v_sku := v_sku;

  -- Find from known suppliers
  INSERT INTO supplier_network.replacement_offers (
    tenant_id,
    inventory_item_id,
    source_type,
    source_id,
    source_name,
    sku,
    quantity,
    unit_price,
    lead_time_days,
    delivery_location,
    confidence_score,
    status
  )
  SELECT
    p_tenant,
    p_inventory_item_id,
    'supplier',
    s.id,
    s.supplier_name,
    si.sku,
    p_quantity,
    si.unit_price,
    s.avg_lead_time_days + FLOOR(RANDOM() * s.lead_time_variance)::INT,
    s.region,
    s.reliability_score * (si.quantity_available::NUMERIC / p_quantity),
    'offered'
  FROM supplier_network.suppliers s
  JOIN supplier_network.supplier_inventory si ON s.id = si.supplier_id
  WHERE s.tenant_id = p_tenant
    AND si.sku = v_sku
    AND si.quantity_available >= p_quantity
    AND s.status = 'active'
  ORDER BY s.reliability_score DESC, s.avg_lead_time_days ASC
  LIMIT 3;

  -- Find from network members (inter-business transfers)
  INSERT INTO supplier_network.replacement_offers (
    tenant_id,
    inventory_item_id,
    source_type,
    source_id,
    source_name,
    sku,
    quantity,
    unit_price,
    lead_time_days,
    delivery_location,
    confidence_score,
    status
  )
  SELECT
    p_tenant,
    p_inventory_item_id,
    'network_member',
    ii.tenant_id,
    t.name,
    ii.sku,
    p_quantity,
    ii.cost_price * 1.15,  -- 15% markup for other network members
    2,  -- 2 day lead time for network transfers
    NULL,
    0.85,
    'offered'
  FROM inventory_godmode.inventory_items ii
  JOIN public.tenants t ON ii.tenant_id = t.id
  WHERE ii.sku = v_sku
    AND ii.tenant_id != p_tenant
    AND ii.quantity_available >= p_quantity
    AND ii.status = 'active'
  ORDER BY ii.distance_km ASC
  LIMIT 2;

  RETURN QUERY
  SELECT
    ro.id,
    ro.source_name,
    ro.source_type,
    ro.unit_price,
    ro.lead_time_days,
    ro.total_cost,
    ro.confidence_score,
    ro.status
  FROM supplier_network.replacement_offers ro
  WHERE ro.inventory_item_id = p_inventory_item_id
    AND ro.tenant_id = p_tenant
    AND ro.status = 'offered'
  ORDER BY ro.lead_time_days ASC, ro.unit_price ASC;
END;
$function$;

-- Auto-accept and reroute order to replacement supplier
CREATE OR REPLACE FUNCTION supplier_network.auto_reroute_order(
  p_tenant UUID,
  p_replacement_offer_id UUID
)
  RETURNS TABLE(
    order_id TEXT,
    supplier_name TEXT,
    quantity INT,
    total_cost NUMERIC,
    lead_time_days INT,
    expected_delivery DATE,
    status TEXT
  ) LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $function$
DECLARE
  v_offer supplier_network.replacement_offers%ROWTYPE;
  v_order_id TEXT;
  v_expected_delivery DATE;
BEGIN
  SELECT * INTO v_offer FROM supplier_network.replacement_offers
  WHERE id = p_replacement_offer_id AND tenant_id = p_tenant;

  IF v_offer.id IS NULL THEN
    RAISE EXCEPTION 'Replacement offer not found';
  END IF;

  v_order_id := 'PO-' || gen_random_uuid()::TEXT;
  v_expected_delivery := CURRENT_DATE + (v_offer.lead_time_days::TEXT || ' days')::INTERVAL;

  UPDATE supplier_network.replacement_offers
  SET status = 'accepted', accepted_at = NOW(), updated_at = NOW()
  WHERE id = p_replacement_offer_id;

  RETURN QUERY
  SELECT
    v_order_id,
    v_offer.source_name,
    v_offer.quantity,
    v_offer.total_cost,
    v_offer.lead_time_days,
    v_expected_delivery,
    'confirmed'::TEXT;
END;
$function$;

-- Create network inventory mesh transfer
CREATE OR REPLACE FUNCTION supplier_network.create_network_transfer(
  p_source_tenant UUID,
  p_target_tenant UUID,
  p_sku TEXT,
  p_quantity INT,
  p_source_price NUMERIC,
  p_target_price NUMERIC
)
  RETURNS TABLE(
    transfer_id UUID,
    status TEXT,
    getly_commission NUMERIC,
    expected_arrival_date DATE
  ) LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $function$
DECLARE
  v_transfer_id UUID;
  v_commission NUMERIC;
  v_expected_arrival DATE;
BEGIN
  v_expected_arrival := CURRENT_DATE + INTERVAL '2 days';
  v_commission := (p_source_price * p_quantity * 0.01);

  INSERT INTO supplier_network.network_inventory_mesh (
    source_tenant_id,
    target_tenant_id,
    sku,
    quantity,
    status,
    source_price,
    target_selling_price,
    expected_arrival_date,
    transfer_cost
  ) VALUES (
    p_source_tenant,
    p_target_tenant,
    p_sku,
    p_quantity,
    'proposed',
    p_source_price,
    p_target_price,
    v_expected_arrival,
    p_quantity * 5  -- Flat transfer cost
  )
  RETURNING id INTO v_transfer_id;

  RETURN QUERY
  SELECT
    v_transfer_id,
    'proposed'::TEXT,
    v_commission,
    v_expected_arrival;
END;
$function$;

-- Accept network transfer
CREATE OR REPLACE FUNCTION supplier_network.accept_network_transfer(
  p_tenant UUID,
  p_transfer_id UUID
)
  RETURNS TABLE(
    transaction_id UUID,
    status TEXT,
    settled_at TIMESTAMP
  ) LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $function$
DECLARE
  v_transfer supplier_network.network_inventory_mesh%ROWTYPE;
  v_transaction_id UUID;
BEGIN
  SELECT * INTO v_transfer FROM supplier_network.network_inventory_mesh
  WHERE id = p_transfer_id AND target_tenant_id = p_tenant;

  IF v_transfer.id IS NULL THEN
    RAISE EXCEPTION 'Transfer not found or not for your business';
  END IF;

  UPDATE supplier_network.network_inventory_mesh
  SET status = 'accepted', updated_at = NOW()
  WHERE id = p_transfer_id;

  INSERT INTO supplier_network.network_transactions (
    source_tenant_id,
    target_tenant_id,
    offer_id,
    sku,
    quantity,
    unit_price,
    total_amount,
    getly_commission,
    status,
    shipped_date
  ) VALUES (
    v_transfer.source_tenant_id,
    v_transfer.target_tenant_id,
    NULL,
    v_transfer.sku,
    v_transfer.quantity,
    v_transfer.source_price,
    v_transfer.source_price * v_transfer.quantity,
    v_transfer.source_price * v_transfer.quantity * 0.01,
    'confirmed',
    NOW()
  )
  RETURNING id INTO v_transaction_id;

  RETURN QUERY
  SELECT
    v_transaction_id,
    'confirmed'::TEXT,
    NOW();
END;
$function$;

-- Get supplier performance metrics
CREATE OR REPLACE FUNCTION supplier_network.get_supplier_scorecards(p_tenant UUID)
  RETURNS TABLE(
    supplier_id UUID,
    supplier_name TEXT,
    reliability_score NUMERIC,
    avg_lead_time_days INT,
    quality_score NUMERIC,
    cost_index NUMERIC,
    recommendation TEXT
  ) LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $function$
BEGIN
  RETURN QUERY
  SELECT
    s.id,
    s.supplier_name,
    s.reliability_score,
    s.avg_lead_time_days,
    s.quality_score,
    s.cost_index,
    CASE
      WHEN s.reliability_score > 0.9 AND s.quality_score > 0.95 THEN 'Preferred Supplier'
      WHEN s.reliability_score > 0.7 THEN 'Active Supplier'
      ELSE 'Monitor/Replace'
    END
  FROM supplier_network.suppliers s
  WHERE s.tenant_id = p_tenant AND s.status = 'active'
  ORDER BY s.reliability_score DESC;
END;
$function$;

-- Grant execution rights
GRANT EXECUTE ON FUNCTION supplier_network.find_replacement_suppliers(UUID, UUID, INT) TO authenticated;
GRANT EXECUTE ON FUNCTION supplier_network.auto_reroute_order(UUID, UUID) TO authenticated;
GRANT EXECUTE ON FUNCTION supplier_network.create_network_transfer(UUID, UUID, TEXT, INT, NUMERIC, NUMERIC) TO authenticated;
GRANT EXECUTE ON FUNCTION supplier_network.accept_network_transfer(UUID, UUID) TO authenticated;
GRANT EXECUTE ON FUNCTION supplier_network.get_supplier_scorecards(UUID) TO authenticated;
