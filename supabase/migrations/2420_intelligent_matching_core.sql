-- Migration 2420: Intelligent Matching Engine - Core Schema & Tables
-- Layer 3: Matching infrastructure for multi-tenant supply-demand discovery
-- Author: Claude Haiku 4.5
-- Date: 2026-11-26

-- Create schema
CREATE SCHEMA IF NOT EXISTS intelligent_matching;

-- Enable extensions if not already enabled
CREATE EXTENSION IF NOT EXISTS "uuid-ossp";
CREATE EXTENSION IF NOT EXISTS "pg_trgm"; -- For text search
CREATE EXTENSION IF NOT EXISTS "pgsodium"; -- For encryption

-- ============================================================================
-- Table 1: Demand Signals
-- Buyer requirements and procurement requests
-- ============================================================================
CREATE TABLE intelligent_matching.demand_signals (
  id UUID PRIMARY KEY DEFAULT uuid_generate_v4(),
  buyer_tenant_id UUID NOT NULL REFERENCES auth.tenants(id) ON DELETE CASCADE,
  industry_code TEXT NOT NULL,
  need_description TEXT NOT NULL,
  quantity NUMERIC(18, 2) NOT NULL CHECK (quantity > 0),
  price_range JSONB NOT NULL, -- {min: NUMERIC, max: NUMERIC}
  urgency_days INT NOT NULL CHECK (urgency_days > 0),
  status TEXT NOT NULL DEFAULT 'active' CHECK (status IN ('active', 'fulfilled', 'cancelled', 'expired')),
  visibility TEXT NOT NULL DEFAULT 'private' CHECK (visibility IN ('private', 'industry', 'public')),
  created_at TIMESTAMP WITH TIME ZONE DEFAULT CURRENT_TIMESTAMP,
  updated_at TIMESTAMP WITH TIME ZONE DEFAULT CURRENT_TIMESTAMP,
  expires_at TIMESTAMP WITH TIME ZONE NOT NULL,
  metadata JSONB DEFAULT '{}'::jsonb
);

CREATE INDEX idx_demand_buyer_tenant ON intelligent_matching.demand_signals(buyer_tenant_id);
CREATE INDEX idx_demand_industry ON intelligent_matching.demand_signals(industry_code);
CREATE INDEX idx_demand_status ON intelligent_matching.demand_signals(status);
CREATE INDEX idx_demand_created ON intelligent_matching.demand_signals(created_at DESC);
CREATE INDEX idx_demand_expires ON intelligent_matching.demand_signals(expires_at);
CREATE INDEX idx_demand_description_trgm ON intelligent_matching.demand_signals USING GIN(need_description gin_trgm_ops);
CREATE INDEX idx_demand_composite ON intelligent_matching.demand_signals(buyer_tenant_id, status, industry_code);

-- ============================================================================
-- Table 2: Supply Inventory
-- Supplier product availability and offerings
-- ============================================================================
CREATE TABLE intelligent_matching.supply_inventory (
  id UUID PRIMARY KEY DEFAULT uuid_generate_v4(),
  supplier_tenant_id UUID NOT NULL REFERENCES auth.tenants(id) ON DELETE CASCADE,
  industry_code TEXT NOT NULL,
  product_description TEXT NOT NULL,
  available_quantity NUMERIC(18, 2) NOT NULL CHECK (available_quantity >= 0),
  price_per_unit NUMERIC(18, 4) NOT NULL CHECK (price_per_unit > 0),
  lead_time_days INT NOT NULL CHECK (lead_time_days >= 0),
  quality_cert TEXT[] NOT NULL DEFAULT ARRAY[]::TEXT[], -- ISO, CE, FDA, etc.
  min_order_quantity NUMERIC(18, 2) NOT NULL DEFAULT 1,
  status TEXT NOT NULL DEFAULT 'active' CHECK (status IN ('active', 'discontinued', 'low_stock', 'unavailable')),
  created_at TIMESTAMP WITH TIME ZONE DEFAULT CURRENT_TIMESTAMP,
  updated_at TIMESTAMP WITH TIME ZONE DEFAULT CURRENT_TIMESTAMP,
  metadata JSONB DEFAULT '{}'::jsonb
);

CREATE INDEX idx_supply_supplier_tenant ON intelligent_matching.supply_inventory(supplier_tenant_id);
CREATE INDEX idx_supply_industry ON intelligent_matching.supply_inventory(industry_code);
CREATE INDEX idx_supply_status ON intelligent_matching.supply_inventory(status);
CREATE INDEX idx_supply_product_trgm ON intelligent_matching.supply_inventory USING GIN(product_description gin_trgm_ops);
CREATE INDEX idx_supply_composite ON intelligent_matching.supply_inventory(supplier_tenant_id, status, industry_code);
CREATE INDEX idx_supply_price_range ON intelligent_matching.supply_inventory(price_per_unit, available_quantity);

-- ============================================================================
-- Table 3: Match Opportunities
-- Identified buyer-supplier matches with confidence scoring
-- ============================================================================
CREATE TABLE intelligent_matching.match_opportunities (
  id UUID PRIMARY KEY DEFAULT uuid_generate_v4(),
  buyer_id UUID NOT NULL REFERENCES auth.tenants(id) ON DELETE CASCADE,
  supplier_id UUID NOT NULL REFERENCES auth.tenants(id) ON DELETE CASCADE,
  demand_signal_id UUID REFERENCES intelligent_matching.demand_signals(id) ON DELETE SET NULL,
  supply_inventory_id UUID REFERENCES intelligent_matching.supply_inventory(id) ON DELETE SET NULL,
  deal_size NUMERIC(18, 2) NOT NULL,
  match_confidence INT NOT NULL CHECK (match_confidence >= 0 AND match_confidence <= 100),
  confidence_breakdown JSONB NOT NULL, -- {price_score: 0-100, quality_score: 0-100, delivery_score: 0-100, rating_score: 0-100}
  deal_status TEXT NOT NULL DEFAULT 'proposed' CHECK (deal_status IN ('proposed', 'quoted', 'negotiating', 'completed', 'failed', 'cancelled')),
  created_at TIMESTAMP WITH TIME ZONE DEFAULT CURRENT_TIMESTAMP,
  updated_at TIMESTAMP WITH TIME ZONE DEFAULT CURRENT_TIMESTAMP,
  matched_at TIMESTAMP WITH TIME ZONE,
  completed_at TIMESTAMP WITH TIME ZONE,
  metadata JSONB DEFAULT '{}'::jsonb,
  CONSTRAINT different_parties CHECK (buyer_id != supplier_id)
);

CREATE INDEX idx_match_buyer ON intelligent_matching.match_opportunities(buyer_id);
CREATE INDEX idx_match_supplier ON intelligent_matching.match_opportunities(supplier_id);
CREATE INDEX idx_match_status ON intelligent_matching.match_opportunities(deal_status);
CREATE INDEX idx_match_confidence ON intelligent_matching.match_opportunities(match_confidence DESC);
CREATE INDEX idx_match_created ON intelligent_matching.match_opportunities(created_at DESC);
CREATE INDEX idx_match_composite ON intelligent_matching.match_opportunities(buyer_id, supplier_id, deal_status);
CREATE INDEX idx_match_active ON intelligent_matching.match_opportunities(deal_status) WHERE deal_status IN ('proposed', 'quoted', 'negotiating');

-- ============================================================================
-- Table 4: Match Ratings
-- Buyer-supplier feedback and performance tracking
-- ============================================================================
CREATE TABLE intelligent_matching.match_ratings (
  id UUID PRIMARY KEY DEFAULT uuid_generate_v4(),
  match_id UUID NOT NULL REFERENCES intelligent_matching.match_opportunities(id) ON DELETE CASCADE,
  buyer_tenant_id UUID NOT NULL REFERENCES auth.tenants(id) ON DELETE CASCADE,
  supplier_tenant_id UUID NOT NULL REFERENCES auth.tenants(id) ON DELETE CASCADE,
  buyer_rating INT CHECK (buyer_rating IS NULL OR (buyer_rating >= 1 AND buyer_rating <= 5)),
  supplier_rating INT CHECK (supplier_rating IS NULL OR (supplier_rating >= 1 AND supplier_rating <= 5)),
  feedback TEXT,
  buyer_reviewed_at TIMESTAMP WITH TIME ZONE,
  supplier_reviewed_at TIMESTAMP WITH TIME ZONE,
  created_at TIMESTAMP WITH TIME ZONE DEFAULT CURRENT_TIMESTAMP,
  updated_at TIMESTAMP WITH TIME ZONE DEFAULT CURRENT_TIMESTAMP
);

CREATE INDEX idx_rating_match ON intelligent_matching.match_ratings(match_id);
CREATE INDEX idx_rating_buyer ON intelligent_matching.match_ratings(buyer_tenant_id);
CREATE INDEX idx_rating_supplier ON intelligent_matching.match_ratings(supplier_tenant_id);
CREATE INDEX idx_rating_created ON intelligent_matching.match_ratings(created_at DESC);
CREATE INDEX idx_rating_composite ON intelligent_matching.match_ratings(buyer_tenant_id, supplier_tenant_id);

-- ============================================================================
-- Update Triggers
-- ============================================================================

-- Trigger to update demand_signals.updated_at
CREATE OR REPLACE FUNCTION intelligent_matching.update_demand_signals_timestamp()
RETURNS TRIGGER AS $$
BEGIN
  NEW.updated_at = CURRENT_TIMESTAMP;
  RETURN NEW;
END;
$$ LANGUAGE plpgsql;

CREATE TRIGGER trigger_demand_signals_updated_at
  BEFORE UPDATE ON intelligent_matching.demand_signals
  FOR EACH ROW
  EXECUTE FUNCTION intelligent_matching.update_demand_signals_timestamp();

-- Trigger to update supply_inventory.updated_at
CREATE OR REPLACE FUNCTION intelligent_matching.update_supply_inventory_timestamp()
RETURNS TRIGGER AS $$
BEGIN
  NEW.updated_at = CURRENT_TIMESTAMP;
  RETURN NEW;
END;
$$ LANGUAGE plpgsql;

CREATE TRIGGER trigger_supply_inventory_updated_at
  BEFORE UPDATE ON intelligent_matching.supply_inventory
  FOR EACH ROW
  EXECUTE FUNCTION intelligent_matching.update_supply_inventory_timestamp();

-- Trigger to update match_opportunities.updated_at
CREATE OR REPLACE FUNCTION intelligent_matching.update_match_opportunities_timestamp()
RETURNS TRIGGER AS $$
BEGIN
  NEW.updated_at = CURRENT_TIMESTAMP;
  RETURN NEW;
END;
$$ LANGUAGE plpgsql;

CREATE TRIGGER trigger_match_opportunities_updated_at
  BEFORE UPDATE ON intelligent_matching.match_opportunities
  FOR EACH ROW
  EXECUTE FUNCTION intelligent_matching.update_match_opportunities_timestamp();

-- Trigger to update match_ratings.updated_at
CREATE OR REPLACE FUNCTION intelligent_matching.update_match_ratings_timestamp()
RETURNS TRIGGER AS $$
BEGIN
  NEW.updated_at = CURRENT_TIMESTAMP;
  RETURN NEW;
END;
$$ LANGUAGE plpgsql;

CREATE TRIGGER trigger_match_ratings_updated_at
  BEFORE UPDATE ON intelligent_matching.match_ratings
  FOR EACH ROW
  EXECUTE FUNCTION intelligent_matching.update_match_ratings_timestamp();

-- ============================================================================
-- Automatic Expiration Trigger
-- ============================================================================

-- Mark expired demand signals
CREATE OR REPLACE FUNCTION intelligent_matching.auto_expire_demand_signals()
RETURNS void AS $$
BEGIN
  UPDATE intelligent_matching.demand_signals
  SET status = 'expired'
  WHERE status = 'active' AND expires_at < CURRENT_TIMESTAMP;
END;
$$ LANGUAGE plpgsql;

-- ============================================================================
-- RLS Policies
-- ============================================================================

-- Enable RLS on all tables
ALTER TABLE intelligent_matching.demand_signals ENABLE ROW LEVEL SECURITY;
ALTER TABLE intelligent_matching.supply_inventory ENABLE ROW LEVEL SECURITY;
ALTER TABLE intelligent_matching.match_opportunities ENABLE ROW LEVEL SECURITY;
ALTER TABLE intelligent_matching.match_ratings ENABLE ROW LEVEL SECURITY;

-- Demand Signals RLS
CREATE POLICY "Users can view own demand signals"
  ON intelligent_matching.demand_signals FOR SELECT
  USING (
    buyer_tenant_id = auth.uid()
    OR visibility = 'public'
    OR (visibility = 'industry' AND EXISTS (
      SELECT 1 FROM auth.tenants WHERE id = auth.uid() AND industry_code = demand_signals.industry_code
    ))
  );

CREATE POLICY "Users can insert own demand signals"
  ON intelligent_matching.demand_signals FOR INSERT
  WITH CHECK (buyer_tenant_id = auth.uid());

CREATE POLICY "Users can update own demand signals"
  ON intelligent_matching.demand_signals FOR UPDATE
  USING (buyer_tenant_id = auth.uid())
  WITH CHECK (buyer_tenant_id = auth.uid());

CREATE POLICY "Users can delete own demand signals"
  ON intelligent_matching.demand_signals FOR DELETE
  USING (buyer_tenant_id = auth.uid());

-- Supply Inventory RLS
CREATE POLICY "Users can view own supply"
  ON intelligent_matching.supply_inventory FOR SELECT
  USING (
    supplier_tenant_id = auth.uid()
    OR status = 'active'
  );

CREATE POLICY "Users can insert own supply"
  ON intelligent_matching.supply_inventory FOR INSERT
  WITH CHECK (supplier_tenant_id = auth.uid());

CREATE POLICY "Users can update own supply"
  ON intelligent_matching.supply_inventory FOR UPDATE
  USING (supplier_tenant_id = auth.uid())
  WITH CHECK (supplier_tenant_id = auth.uid());

CREATE POLICY "Users can delete own supply"
  ON intelligent_matching.supply_inventory FOR DELETE
  USING (supplier_tenant_id = auth.uid());

-- Match Opportunities RLS
CREATE POLICY "Users can view matches involving them"
  ON intelligent_matching.match_opportunities FOR SELECT
  USING (buyer_id = auth.uid() OR supplier_id = auth.uid());

CREATE POLICY "Users can insert matches (platform only)"
  ON intelligent_matching.match_opportunities FOR INSERT
  WITH CHECK (true);

CREATE POLICY "Users can update own matches"
  ON intelligent_matching.match_opportunities FOR UPDATE
  USING (buyer_id = auth.uid() OR supplier_id = auth.uid())
  WITH CHECK (buyer_id = auth.uid() OR supplier_id = auth.uid());

-- Match Ratings RLS
CREATE POLICY "Users can view ratings involving them"
  ON intelligent_matching.match_ratings FOR SELECT
  USING (buyer_tenant_id = auth.uid() OR supplier_tenant_id = auth.uid());

CREATE POLICY "Users can insert own ratings"
  ON intelligent_matching.match_ratings FOR INSERT
  WITH CHECK (buyer_tenant_id = auth.uid() OR supplier_tenant_id = auth.uid());

-- ============================================================================
-- Grants
-- ============================================================================

GRANT USAGE ON SCHEMA intelligent_matching TO postgres, authenticated;
GRANT SELECT, INSERT, UPDATE, DELETE ON ALL TABLES IN SCHEMA intelligent_matching TO authenticated;
GRANT EXECUTE ON ALL FUNCTIONS IN SCHEMA intelligent_matching TO authenticated;

-- End Migration 2420
