-- 5005: Supplier Orchestration RPC Functions
-- Core functions for autonomous supplier operations

CREATE OR REPLACE FUNCTION core_automation.find_best_supplier_for_sku(
  p_tenant_id uuid,
  p_sku text,
  p_quantity integer,
  p_required_date date DEFAULT NULL,
  p_max_budget numeric DEFAULT NULL
) RETURNS TABLE (
  supplier_id uuid,
  supplier_name text,
  quantity_available integer,
  unit_cost numeric,
  total_cost numeric,
  fulfillment_days integer,
  match_score numeric,
  can_expedite boolean,
  reliability_score numeric
) LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  v_supplier RECORD;
  v_inventory RECORD;
  v_pricing RECORD;
  v_match_score numeric := 0;
  v_days_needed integer;
BEGIN
  -- Calculate days available if required_date specified
  IF p_required_date IS NOT NULL THEN
    v_days_needed := (p_required_date - CURRENT_DATE)::integer;
  END IF;

  -- Find suppliers with this SKU in stock
  FOR v_supplier IN
    SELECT s.id, s.supplier_name, s.reliability_score, s.avg_fulfillment_hours,
           s.avg_quality_score, s.can_expedite, s.min_order_value, s.max_order_value
    FROM core_automation.suppliers s
    WHERE s.tenant_id = p_tenant_id AND s.is_active
    ORDER BY s.reliability_score DESC, s.avg_quality_score DESC
  LOOP
    -- Check inventory
    SELECT * INTO v_inventory
    FROM core_automation.supplier_inventory_snapshot
    WHERE supplier_id = v_supplier.id AND sku = p_sku
    LIMIT 1;

    IF v_inventory IS NOT NULL AND v_inventory.quantity_net >= p_quantity THEN
      -- Get pricing
      SELECT * INTO v_pricing
      FROM core_automation.supplier_pricing
      WHERE supplier_id = v_supplier.id AND sku = p_sku
        AND (effective_to IS NULL OR effective_to > now())
      LIMIT 1;

      IF v_pricing IS NOT NULL THEN
        -- Calculate match score
        v_match_score := (v_supplier.reliability_score * 0.4) +
                        (v_supplier.avg_quality_score * 10) +
                        LEAST((p_max_budget / (v_pricing.base_cost * p_quantity)) * 10, 50);

        -- Check if delivery is feasible
        IF v_days_needed IS NULL OR
           (v_supplier.avg_fulfillment_hours::numeric / 24) <= v_days_needed THEN
          RETURN QUERY SELECT
            v_supplier.id,
            v_supplier.supplier_name,
            v_inventory.quantity_net,
            v_pricing.base_cost,
            v_pricing.base_cost * p_quantity,
            (v_supplier.avg_fulfillment_hours::numeric / 24)::integer,
            v_match_score,
            v_supplier.can_expedite,
            v_supplier.reliability_score;
        END IF;
      END IF;
    END IF;
  END LOOP;
END;
$$;

-- Create purchase order autonomously
CREATE OR REPLACE FUNCTION core_automation.create_autonomous_po(
  p_tenant_id uuid,
  p_supplier_id uuid,
  p_items jsonb, -- [{"sku": "SKU123", "quantity": 100, "unit_cost": 10.50}]
  p_created_reason text DEFAULT 'reorder',
  p_required_date date DEFAULT NULL,
  p_payment_terms text DEFAULT 'net_30'
) RETURNS TABLE (
  po_id uuid,
  po_number text,
  total_amount numeric,
  status text,
  submission_status text
) LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  v_po_id uuid;
  v_po_number text;
  v_subtotal numeric := 0;
  v_item RECORD;
  v_line_num integer := 1;
BEGIN
  -- Generate PO number
  v_po_number := 'PO-' || to_char(now(), 'YYYY') || '-' ||
                 LPAD(nextval('core_automation.po_number_seq')::text, 6, '0');

  -- Calculate subtotal
  FOR v_item IN SELECT jsonb_array_elements(p_items) AS item LOOP
    v_subtotal := v_subtotal + ((v_item.item->>'quantity')::integer *
                 (v_item.item->>'unit_cost')::numeric);
  END LOOP;

  -- Create PO
  INSERT INTO core_automation.purchase_orders (
    tenant_id, po_number, supplier_id, created_by_service, created_reason,
    required_date, payment_terms, status, subtotal, currency
  ) VALUES (
    p_tenant_id, v_po_number, p_supplier_id, 'autonomous_agent', p_created_reason,
    COALESCE(p_required_date, CURRENT_DATE + interval '7 days'), p_payment_terms,
    'draft', v_subtotal, 'USD'
  ) RETURNING purchase_orders.id INTO v_po_id;

  -- Add line items
  FOR v_item IN SELECT jsonb_array_elements(p_items) AS item LOOP
    INSERT INTO core_automation.purchase_order_items (
      po_id, line_number, sku, product_name, quantity, unit_cost
    ) VALUES (
      v_po_id, v_line_num,
      v_item.item->>'sku',
      v_item.item->>'product_name',
      (v_item.item->>'quantity')::integer,
      (v_item.item->>'unit_cost')::numeric
    );
    v_line_num := v_line_num + 1;
  END LOOP;

  RETURN QUERY SELECT
    v_po_id,
    v_po_number,
    v_subtotal,
    'draft'::text,
    'pending'::text;
END;
$$;

-- Auto-match orders to suppliers
CREATE OR REPLACE FUNCTION core_automation.match_order_items_to_suppliers(
  p_tenant_id uuid,
  p_items jsonb -- [{"sku": "SKU123", "quantity": 100}]
) RETURNS TABLE (
  supplier_id uuid,
  supplier_name text,
  items_matched integer,
  total_cost numeric,
  fulfillment_days integer,
  match_score numeric
) LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  v_supplier RECORD;
  v_items_matched integer;
  v_total_cost numeric := 0;
  v_match_score numeric := 0;
  v_item RECORD;
BEGIN
  FOR v_supplier IN
    SELECT s.id, s.supplier_name, s.reliability_score,
           CEIL(s.avg_fulfillment_hours::numeric / 24) as fulfillment_days
    FROM core_automation.suppliers s
    WHERE s.tenant_id = p_tenant_id AND s.is_active
    ORDER BY s.reliability_score DESC
  LOOP
    v_items_matched := 0;
    v_total_cost := 0;

    -- Check if this supplier has all items
    FOR v_item IN SELECT jsonb_array_elements(p_items) AS item LOOP
      IF EXISTS (
        SELECT 1 FROM core_automation.supplier_inventory_snapshot
        WHERE supplier_id = v_supplier.id
          AND sku = v_item.item->>'sku'
          AND quantity_net >= (v_item.item->>'quantity')::integer
      ) THEN
        v_items_matched := v_items_matched + 1;

        -- Get pricing for cost calculation
        SELECT base_cost INTO v_total_cost
        FROM core_automation.supplier_pricing
        WHERE supplier_id = v_supplier.id
          AND sku = v_item.item->>'sku'
          AND (effective_to IS NULL OR effective_to > now())
        LIMIT 1;
      END IF;
    END LOOP;

    -- If supplier has all items, return as match
    IF v_items_matched = jsonb_array_length(p_items) THEN
      v_match_score := v_supplier.reliability_score * 1.5;

      RETURN QUERY SELECT
        v_supplier.id,
        v_supplier.supplier_name,
        v_items_matched,
        v_total_cost,
        v_supplier.fulfillment_days,
        v_match_score;
    END IF;
  END LOOP;
END;
$$;

-- Submit PO to supplier
CREATE OR REPLACE FUNCTION core_automation.submit_po_to_supplier(
  p_po_id uuid
) RETURNS TABLE (
  success boolean,
  message text,
  submission_method text,
  confirmation_ref text
) LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  v_po RECORD;
  v_supplier RECORD;
  v_method RECORD;
  v_submission_id uuid;
BEGIN
  -- Get PO details
  SELECT * INTO v_po FROM core_automation.purchase_orders WHERE id = p_po_id;
  IF v_po IS NULL THEN
    RETURN QUERY SELECT false, 'PO not found', '', '';
    RETURN;
  END IF;

  -- Get supplier
  SELECT * INTO v_supplier FROM core_automation.suppliers WHERE id = v_po.supplier_id;
  IF v_supplier IS NULL THEN
    RETURN QUERY SELECT false, 'Supplier not found', '', '';
    RETURN;
  END IF;

  -- Find preferred submission method
  SELECT * INTO v_method FROM core_automation.po_submission_methods
  WHERE supplier_id = v_po.supplier_id
  ORDER BY priority ASC LIMIT 1;

  IF v_method IS NULL THEN
    RETURN QUERY SELECT false, 'No submission method configured', '', '';
    RETURN;
  END IF;

  -- Log submission
  INSERT INTO core_automation.po_submission_log (
    po_id, submission_method_id, status, sent_via
  ) VALUES (p_po_id, v_method.id, 'sent', v_method.method_type)
  RETURNING id INTO v_submission_id;

  -- Update PO status
  UPDATE core_automation.purchase_orders
  SET status = 'submitted', submitted_at = now()
  WHERE id = p_po_id;

  RETURN QUERY SELECT
    true,
    'PO submitted successfully',
    v_method.method_type,
    v_submission_id::text;
END;
$$;

-- Track shipment status
CREATE OR REPLACE FUNCTION core_automation.update_shipment_status(
  p_shipment_id uuid,
  p_new_status text,
  p_event_description text DEFAULT NULL
) RETURNS TABLE (
  success boolean,
  message text,
  current_status text,
  updated_at timestamptz
) LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  v_shipment RECORD;
BEGIN
  SELECT * INTO v_shipment FROM core_automation.fulfillment_shipments WHERE id = p_shipment_id;
  IF v_shipment IS NULL THEN
    RETURN QUERY SELECT false, 'Shipment not found', '', now();
    RETURN;
  END IF;

  -- Update shipment status
  UPDATE core_automation.fulfillment_shipments
  SET status = p_new_status, updated_at = now()
  WHERE id = p_shipment_id;

  -- Log tracking event
  INSERT INTO core_automation.shipment_tracking_events (
    shipment_id, event_type, event_description, source, event_timestamp
  ) VALUES (p_shipment_id, p_new_status, p_event_description, 'api_update', now());

  RETURN QUERY SELECT
    true,
    'Shipment status updated',
    p_new_status,
    now();
END;
$$;

-- Create exception when issue detected
CREATE OR REPLACE FUNCTION core_automation.create_supply_chain_exception(
  p_tenant_id uuid,
  p_exception_type text,
  p_severity text,
  p_po_id uuid DEFAULT NULL,
  p_supplier_id uuid DEFAULT NULL,
  p_exception_data jsonb DEFAULT NULL
) RETURNS TABLE (
  exception_id uuid,
  status text,
  created_at timestamptz
) LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  v_exception_id uuid;
BEGIN
  INSERT INTO core_automation.supply_chain_exceptions (
    tenant_id, exception_type, severity, po_id, supplier_id, exception_data,
    detection_method
  ) VALUES (
    p_tenant_id, p_exception_type, p_severity, p_po_id, p_supplier_id,
    COALESCE(p_exception_data, '{}'::jsonb), 'autonomous_agent'
  ) RETURNING id INTO v_exception_id;

  RETURN QUERY SELECT
    v_exception_id,
    'open',
    now();
END;
$$;

-- Receive and inspect shipment
CREATE OR REPLACE FUNCTION core_automation.receive_shipment(
  p_shipment_id uuid,
  p_received_condition text,
  p_items_received integer,
  p_quality_issues text[] DEFAULT NULL,
  p_notes text DEFAULT NULL
) RETURNS TABLE (
  success boolean,
  receiving_id uuid,
  message text
) LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  v_receiving_id uuid;
  v_shipment RECORD;
BEGIN
  SELECT * INTO v_shipment FROM core_automation.fulfillment_shipments WHERE id = p_shipment_id;
  IF v_shipment IS NULL THEN
    RETURN QUERY SELECT false, NULL::uuid, 'Shipment not found';
    RETURN;
  END IF;

  -- Create receiving record
  INSERT INTO core_automation.shipment_receiving (
    shipment_id, received_by, received_condition, total_items_received, quality_issues, receiving_notes
  ) VALUES (
    p_shipment_id, 'autonomous_agent', p_received_condition, p_items_received,
    COALESCE(p_quality_issues, ARRAY[]::text[]), p_notes
  ) RETURNING id INTO v_receiving_id;

  -- Update shipment status
  UPDATE core_automation.fulfillment_shipments
  SET status = 'delivered', actual_delivery_date = CURRENT_DATE
  WHERE id = p_shipment_id;

  RETURN QUERY SELECT
    true,
    v_receiving_id,
    'Shipment received and recorded';
END;
$$;

-- Create sequence for PO numbering
CREATE SEQUENCE IF NOT EXISTS core_automation.po_number_seq START WITH 1000;
