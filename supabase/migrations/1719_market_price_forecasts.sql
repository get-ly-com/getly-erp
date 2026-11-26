-- Phase 4: Market Price Forecasts
-- Price predictions and trend analysis for supply chain items

CREATE TABLE supply_chain.market_price_forecasts (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  network_id uuid NOT NULL REFERENCES supply_chain.networks(id) ON DELETE CASCADE,

  -- Product/material identifier
  product_category text NOT NULL,
  material_code text,
  currency_code text NOT NULL DEFAULT 'USD',

  -- Forecast period
  forecast_date date NOT NULL,
  forecast_start_date date NOT NULL,
  forecast_end_date date NOT NULL,

  -- Price data
  current_price numeric NOT NULL,
  forecast_30d_price numeric,
  forecast_60d_price numeric,
  forecast_90d_price numeric,

  -- Change predictions (percentage)
  predicted_change_30d numeric,
  predicted_change_60d numeric,
  predicted_change_90d numeric,

  -- Volatility and risk metrics
  volatility_30d numeric, -- standard deviation
  volatility_90d numeric,
  price_range_min numeric,
  price_range_max numeric,

  -- Forecast confidence
  confidence_score numeric DEFAULT 0.5 CHECK (confidence_score >= 0 AND confidence_score <= 1),
  confidence_level text DEFAULT 'medium' CHECK (confidence_level IN ('low', 'medium', 'high')),

  -- Contributing factors
  demand_indicator text DEFAULT 'stable' CHECK (demand_indicator IN ('rising', 'stable', 'falling', 'unknown')),
  supply_indicator text DEFAULT 'stable' CHECK (supply_indicator IN ('rising', 'stable', 'falling', 'unknown')),
  external_factors jsonb DEFAULT '{}'::jsonb, -- tariffs, weather, geopolitical, etc.

  -- Model metadata
  forecast_method text DEFAULT 'hybrid', -- hybrid, arima, regression, ml
  data_points_used integer,
  last_training_date date,

  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  tenant_id uuid NOT NULL REFERENCES auth.tenants(id) ON DELETE CASCADE,

  UNIQUE(network_id, product_category, material_code, forecast_date)
);

CREATE INDEX idx_forecasts_network ON supply_chain.market_price_forecasts(network_id);
CREATE INDEX idx_forecasts_category ON supply_chain.market_price_forecasts(product_category);
CREATE INDEX idx_forecasts_date ON supply_chain.market_price_forecasts(forecast_date DESC);
CREATE INDEX idx_forecasts_period ON supply_chain.market_price_forecasts(forecast_start_date, forecast_end_date);
CREATE INDEX idx_forecasts_confidence ON supply_chain.market_price_forecasts(confidence_score DESC);
CREATE INDEX idx_forecasts_tenant ON supply_chain.market_price_forecasts(tenant_id);

CREATE OR REPLACE FUNCTION supply_chain.update_forecasts_timestamp()
RETURNS TRIGGER AS $$
BEGIN
  NEW.updated_at = now();
  RETURN NEW;
END;
$$ LANGUAGE plpgsql;

CREATE TRIGGER forecasts_update_timestamp
BEFORE UPDATE ON supply_chain.market_price_forecasts
FOR EACH ROW
EXECUTE FUNCTION supply_chain.update_forecasts_timestamp();

-- Grant access
GRANT SELECT, INSERT, UPDATE ON supply_chain.market_price_forecasts TO authenticated;
