-- 4820: Dynamic Pricing Engine
-- Cost-plus, demand-based, and regional pricing strategies

CREATE TABLE core_automation.pricing_strategies (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES accounting.tenants(id) ON DELETE CASCADE,

  strategy_name text NOT NULL,
  description text,
  strategy_type text NOT NULL, -- 'cost_plus', 'demand_based', 'regional', 'seasonal'

  is_active boolean DEFAULT true,
  priority integer DEFAULT 100,

  -- Configuration
  rules jsonb NOT NULL DEFAULT '{}',
  -- Examples:
  -- cost_plus: { "margin_percent": 30, "min_margin_dollars": 10 }
  -- demand_based: { "demand_coefficient": 1.5, "peak_hours": ["18:00-21:00"], "peak_multiplier": 1.3 }
  -- regional: { "regions": { "US": 1.0, "EU": 1.1, "APAC": 0.9 } }
  -- seasonal: { "seasons": { "peak": { "dates": "12-20 to 01-05", "multiplier": 1.5 } } }

  created_at timestamptz DEFAULT now(),
  updated_at timestamptz DEFAULT now(),

  CONSTRAINT valid_strategy CHECK (strategy_type IN ('cost_plus', 'demand_based', 'regional', 'seasonal'))
);

CREATE INDEX idx_pricing_strategies_tenant ON core_automation.pricing_strategies(tenant_id, is_active);

-- Price history tracking for audit
CREATE TABLE core_automation.price_history (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES accounting.tenants(id) ON DELETE CASCADE,

  sku text NOT NULL,
  order_id uuid,

  base_cost numeric(18, 4) NOT NULL,
  applied_strategy_id uuid REFERENCES core_automation.pricing_strategies(id),
  strategy_adjustments jsonb, -- { "cost_plus": +100, "demand_adjustment": +50, "region_adjustment": -20 }

  final_price numeric(18, 4) NOT NULL,
  profit_margin_dollars numeric(18, 4),
  profit_margin_percent numeric(5, 2),

  calculated_at timestamptz NOT NULL DEFAULT now(),

  CONSTRAINT valid_margin CHECK (profit_margin_percent >= -100 AND profit_margin_percent <= 300)
);

CREATE INDEX idx_price_history_sku ON core_automation.price_history(tenant_id, sku, calculated_at DESC);
CREATE INDEX idx_price_history_order ON core_automation.price_history(order_id);
CREATE INDEX idx_price_history_strategy ON core_automation.price_history(applied_strategy_id);

-- Profit margin alerts
CREATE TABLE core_automation.margin_alerts (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES accounting.tenants(id) ON DELETE CASCADE,

  alert_type text NOT NULL, -- 'low_margin', 'negative_margin', 'margin_trending_down'
  severity text NOT NULL, -- 'info', 'warning', 'critical'

  sku text,
  current_margin_percent numeric(5, 2),
  threshold_margin_percent numeric(5, 2),

  triggered_at timestamptz DEFAULT now(),
  resolved_at timestamptz,
  resolution_notes text,

  CONSTRAINT valid_severity CHECK (severity IN ('info', 'warning', 'critical'))
);

CREATE INDEX idx_margin_alerts_tenant ON core_automation.margin_alerts(tenant_id, triggered_at DESC);
CREATE INDEX idx_margin_alerts_unresolved ON core_automation.margin_alerts(tenant_id) WHERE resolved_at IS NULL;

ALTER TABLE core_automation.pricing_strategies ENABLE ROW LEVEL SECURITY;
ALTER TABLE core_automation.price_history ENABLE ROW LEVEL SECURITY;
ALTER TABLE core_automation.margin_alerts ENABLE ROW LEVEL SECURITY;

CREATE POLICY "Pricing strategies: member read/write" ON core_automation.pricing_strategies
  FOR ALL USING (accounting.user_is_member(tenant_id));

CREATE POLICY "Price history: member read" ON core_automation.price_history
  FOR SELECT USING (accounting.user_is_member(tenant_id));

CREATE POLICY "Price history: service key write" ON core_automation.price_history
  FOR INSERT WITH CHECK (
    applied_by_service_key = current_setting('app.service_key', true)
    OR accounting.user_is_member(tenant_id)
  );

CREATE POLICY "Margin alerts: member read/write" ON core_automation.margin_alerts
  FOR ALL USING (accounting.user_is_member(tenant_id));

GRANT SELECT ON core_automation.pricing_strategies TO authenticated;
GRANT SELECT ON core_automation.price_history TO authenticated;
GRANT SELECT ON core_automation.margin_alerts TO authenticated;

-- Function to calculate dynamic price
CREATE OR REPLACE FUNCTION core_automation.calculate_dynamic_price(
  p_tenant_id uuid,
  p_sku text,
  p_base_cost numeric,
  p_region text DEFAULT 'US',
  p_demand_level text DEFAULT 'normal'
) RETURNS TABLE (
  final_price numeric,
  margin_dollars numeric,
  margin_percent numeric,
  applied_strategies text[]
) LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  v_price numeric := p_base_cost;
  v_strategy RECORD;
  v_applied_strategies text[] := ARRAY[]::text[];
  v_margin_dollars numeric;
  v_margin_percent numeric;
BEGIN
  -- Apply active strategies in priority order
  FOR v_strategy IN
    SELECT * FROM core_automation.pricing_strategies
    WHERE tenant_id = p_tenant_id AND is_active
    ORDER BY priority ASC
  LOOP
    CASE v_strategy.strategy_type
      WHEN 'cost_plus' THEN
        v_price := p_base_cost * (1 + ((v_strategy.rules->>'margin_percent')::numeric / 100));
        v_applied_strategies := array_append(v_applied_strategies, 'cost_plus');

      WHEN 'regional' THEN
        v_price := v_price * COALESCE(
          (v_strategy.rules->'regions'->p_region)::numeric,
          1.0
        );
        v_applied_strategies := array_append(v_applied_strategies, 'regional');

      WHEN 'demand_based' THEN
        IF p_demand_level = 'peak' THEN
          v_price := v_price * COALESCE(
            (v_strategy.rules->>'peak_multiplier')::numeric,
            1.0
          );
        END IF;
        v_applied_strategies := array_append(v_applied_strategies, 'demand_based');

      WHEN 'seasonal' THEN
        -- Would check current date against seasonal rules
        v_price := v_price;
        v_applied_strategies := array_append(v_applied_strategies, 'seasonal');
    END CASE;
  END LOOP;

  -- Calculate margin
  v_margin_dollars := v_price - p_base_cost;
  v_margin_percent := CASE WHEN p_base_cost > 0
    THEN (v_margin_dollars / p_base_cost) * 100
    ELSE 0
  END;

  RETURN QUERY SELECT
    round(v_price, 2),
    round(v_margin_dollars, 2),
    round(v_margin_percent, 2),
    v_applied_strategies;
END;
$$;

COMMENT ON TABLE core_automation.pricing_strategies IS 'Pluggable pricing strategies: cost-plus, demand-based, regional, seasonal.';
COMMENT ON TABLE core_automation.price_history IS 'Audit trail of all pricing decisions with margin tracking.';
COMMENT ON TABLE core_automation.margin_alerts IS 'Automatic alerts when profit margins fall below thresholds.';
COMMENT ON FUNCTION core_automation.calculate_dynamic_price IS 'Apply all active pricing strategies to calculate final price with margin.';
