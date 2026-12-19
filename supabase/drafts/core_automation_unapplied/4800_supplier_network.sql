-- 4800: Supplier Network & Dynamic Routing
-- Match orders to best suppliers based on cost, speed, inventory

CREATE TABLE core_automation.suppliers (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,

  supplier_name text NOT NULL,
  supplier_id uuid, -- Link to accounting.vendors

  base_cost_percent numeric(5, 2) DEFAULT 1.0, -- 100% = cost price
  margin_target_percent numeric(5, 2) DEFAULT 30.0,

  api_key text, -- For programmatic ordering
  api_endpoint text,

  average_fulfillment_hours integer DEFAULT 24,
  reliability_score numeric(3, 1) DEFAULT 95.0, -- 0-100%

  coverage_countries text[], -- Which countries they serve
  min_order_amount numeric(14, 2) DEFAULT 0,

  is_active boolean DEFAULT true,
  created_at timestamptz DEFAULT now(),

  UNIQUE (tenant_id, supplier_name)
);

CREATE INDEX idx_suppliers_tenant ON core_automation.suppliers(tenant_id, is_active);
CREATE INDEX idx_suppliers_coverage ON core_automation.suppliers USING GIN(coverage_countries);

-- Supplier inventory feed (real-time stock from suppliers)
CREATE TABLE core_automation.supplier_inventory (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  supplier_id uuid NOT NULL REFERENCES core_automation.suppliers(id) ON DELETE CASCADE,

  sku text NOT NULL,
  quantity_available integer NOT NULL,
  unit_cost numeric(14, 2) NOT NULL,

  last_updated_at timestamptz NOT NULL DEFAULT now(),
  next_sync_at timestamptz,

  INDEX idx_supplier_inv (supplier_id, last_updated_at DESC),
  UNIQUE (supplier_id, sku)
);

-- Get best supplier for order
CREATE OR REPLACE FUNCTION core_automation.find_best_supplier(
  p_tenant_id uuid,
  p_order_country text,
  p_order_items jsonb,
  p_total_amount numeric
) RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  v_supplier RECORD;
  v_best_supplier uuid;
  v_best_score numeric := -1;
  v_score numeric;
  v_cost numeric;
  v_margin_percent numeric;
  v_results jsonb := '[]'::jsonb;
BEGIN
  FOR v_supplier IN
    SELECT id, supplier_name, margin_target_percent, base_cost_percent,
           average_fulfillment_hours, reliability_score
      FROM core_automation.suppliers
     WHERE tenant_id = p_tenant_id
       AND is_active = true
       AND p_order_country = ANY(coverage_countries)
       AND p_total_amount >= min_order_amount
     ORDER BY reliability_score DESC
  LOOP
    -- Score = (reliability + speed_bonus) * margin_check
    v_score := (v_supplier.reliability_score + (24.0 / v_supplier.average_fulfillment_hours * 10))
             * (1.0 + v_supplier.margin_target_percent / 100.0);

    v_results := v_results || jsonb_build_object(
      'supplier_id', v_supplier.id,
      'supplier_name', v_supplier.supplier_name,
      'score', round(v_score, 2),
      'margin_percent', v_supplier.margin_target_percent,
      'fulfillment_hours', v_supplier.average_fulfillment_hours,
      'reliability', v_supplier.reliability_score
    );

    IF v_score > v_best_score THEN
      v_best_score := v_score;
      v_best_supplier := v_supplier.id;
    END IF;
  END LOOP;

  RETURN jsonb_build_object(
    'best_supplier_id', v_best_supplier,
    'best_score', round(v_best_score, 2),
    'all_options', v_results
  );
END;
$$;

COMMENT ON TABLE core_automation.suppliers IS 'Supplier network: cost, speed, reliability, inventory integration.';
COMMENT ON TABLE core_automation.supplier_inventory IS 'Real-time supplier inventory: SKU availability and unit costs.';
COMMENT ON FUNCTION core_automation.find_best_supplier IS 'Find best supplier for order: maximizes margin while maintaining service levels.';
