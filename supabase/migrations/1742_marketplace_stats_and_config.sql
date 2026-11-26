-- Phase 8: Supply Chain Optimization Exchange - Marketplace Stats and Config
-- Tracks marketplace performance metrics and company-level configuration

CREATE TABLE supply_chain.marketplace_stats (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  network_id uuid NOT NULL REFERENCES supply_chain.networks(id) ON DELETE CASCADE,
  node_id uuid NOT NULL REFERENCES supply_chain.nodes(id) ON DELETE CASCADE,
  tenant_id uuid NOT NULL REFERENCES auth.tenants(id) ON DELETE CASCADE,

  -- Activity metrics
  excess_listings_active integer DEFAULT 0,
  excess_listings_total integer DEFAULT 0,
  demand_listings_active integer DEFAULT 0,
  demand_listings_total integer DEFAULT 0,

  -- Match metrics
  matches_proposed integer DEFAULT 0,
  matches_accepted integer DEFAULT 0,
  matches_rejected integer DEFAULT 0,
  average_match_score numeric DEFAULT 0,

  -- Volume metrics (USD)
  total_excess_value numeric DEFAULT 0 CHECK (total_excess_value >= 0),
  total_matched_value numeric DEFAULT 0 CHECK (total_matched_value >= 0),
  total_transactions_created numeric DEFAULT 0 CHECK (total_transactions_created >= 0),

  -- Circular economy impact
  items_diverted_from_waste integer DEFAULT 0,
  estimated_co2_saved_kg numeric DEFAULT 0,

  -- Time period
  period_start_date date NOT NULL,
  period_end_date date NOT NULL,

  -- Timestamps
  calculated_at timestamptz NOT NULL DEFAULT now(),
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now()
);

CREATE INDEX idx_marketplace_stats_network ON supply_chain.marketplace_stats(network_id);
CREATE INDEX idx_marketplace_stats_node ON supply_chain.marketplace_stats(node_id);
CREATE INDEX idx_marketplace_stats_tenant ON supply_chain.marketplace_stats(tenant_id);
CREATE INDEX idx_marketplace_stats_period ON supply_chain.marketplace_stats(period_start_date, period_end_date);

-- Marketplace configuration per tenant
CREATE TABLE supply_chain.marketplace_config (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL UNIQUE REFERENCES auth.tenants(id) ON DELETE CASCADE,

  -- Platform fee configuration
  platform_fee_percent numeric NOT NULL DEFAULT 2.5 CHECK (platform_fee_percent >= 0 AND platform_fee_percent <= 5),
  min_match_score_threshold numeric NOT NULL DEFAULT 0.7 CHECK (min_match_score_threshold >= 0 AND min_match_score_threshold <= 1),

  -- Features enabled
  auto_matching_enabled boolean DEFAULT true,
  ai_scoring_enabled boolean DEFAULT true,
  instant_acceptance_enabled boolean DEFAULT false,

  -- Matching rules
  max_days_to_match integer DEFAULT 30,
  preferred_match_method text DEFAULT 'ai', -- 'ai', 'manual', 'both'

  -- Category configuration
  supported_categories jsonb DEFAULT '[]'::jsonb,

  -- Notifications
  notify_on_match boolean DEFAULT true,
  notify_on_acceptance boolean DEFAULT true,

  -- Timestamps
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now()
);

CREATE INDEX idx_marketplace_config_tenant ON supply_chain.marketplace_config(tenant_id);

CREATE OR REPLACE FUNCTION supply_chain.update_marketplace_stats_timestamp()
RETURNS TRIGGER AS $$
BEGIN
  NEW.updated_at = now();
  RETURN NEW;
END;
$$ LANGUAGE plpgsql;

CREATE TRIGGER marketplace_stats_update_timestamp
BEFORE UPDATE ON supply_chain.marketplace_stats
FOR EACH ROW
EXECUTE FUNCTION supply_chain.update_marketplace_stats_timestamp();

CREATE OR REPLACE FUNCTION supply_chain.update_marketplace_config_timestamp()
RETURNS TRIGGER AS $$
BEGIN
  NEW.updated_at = now();
  RETURN NEW;
END;
$$ LANGUAGE plpgsql;

CREATE TRIGGER marketplace_config_update_timestamp
BEFORE UPDATE ON supply_chain.marketplace_config
FOR EACH ROW
EXECUTE FUNCTION supply_chain.update_marketplace_config_timestamp();

GRANT SELECT, INSERT, UPDATE ON supply_chain.marketplace_stats TO authenticated;
GRANT SELECT, INSERT, UPDATE ON supply_chain.marketplace_config TO authenticated;
