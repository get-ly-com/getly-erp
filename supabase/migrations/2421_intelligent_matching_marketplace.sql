-- Migration 2421: Intelligent Matching Engine - Marketplace & Transactions
-- Layer 3: Pricing, bidding, quotes, and transaction management
-- Author: Claude Haiku 4.5
-- Date: 2026-11-26

-- ============================================================================
-- Table 1: Match Transactions
-- Payment tracking and platform fee calculation
-- ============================================================================
CREATE TABLE intelligent_matching.match_transactions (
  id UUID PRIMARY KEY DEFAULT uuid_generate_v4(),
  match_id UUID NOT NULL REFERENCES intelligent_matching.match_opportunities(id) ON DELETE CASCADE,
  buyer_tenant_id UUID NOT NULL REFERENCES auth.tenants(id) ON DELETE CASCADE,
  supplier_tenant_id UUID NOT NULL REFERENCES auth.tenants(id) ON DELETE CASCADE,
  deal_amount NUMERIC(18, 2) NOT NULL CHECK (deal_amount > 0),
  platform_fee_amount NUMERIC(18, 2) NOT NULL CHECK (platform_fee_amount >= 0),
  platform_fee_percent NUMERIC(5, 2) NOT NULL DEFAULT 2.00,
  transaction_type TEXT NOT NULL DEFAULT 'deal' CHECK (transaction_type IN ('deal', 'adjustment', 'refund')),
  buyer_payment_status TEXT NOT NULL DEFAULT 'pending' CHECK (buyer_payment_status IN ('pending', 'processing', 'paid', 'failed', 'refunded')),
  supplier_payment_status TEXT NOT NULL DEFAULT 'pending' CHECK (supplier_payment_status IN ('pending', 'processing', 'paid', 'failed', 'refunded')),
  platform_payment_status TEXT NOT NULL DEFAULT 'pending' CHECK (platform_payment_status IN ('pending', 'processing', 'received', 'failed')),
  payment_method TEXT DEFAULT 'stripe',
  buyer_payment_id TEXT,
  supplier_payment_id TEXT,
  platform_payment_id TEXT,
  buyer_paid_at TIMESTAMP WITH TIME ZONE,
  supplier_paid_at TIMESTAMP WITH TIME ZONE,
  platform_received_at TIMESTAMP WITH TIME ZONE,
  created_at TIMESTAMP WITH TIME ZONE DEFAULT CURRENT_TIMESTAMP,
  updated_at TIMESTAMP WITH TIME ZONE DEFAULT CURRENT_TIMESTAMP,
  metadata JSONB DEFAULT '{}'::jsonb
);

CREATE INDEX idx_transaction_match ON intelligent_matching.match_transactions(match_id);
CREATE INDEX idx_transaction_buyer ON intelligent_matching.match_transactions(buyer_tenant_id);
CREATE INDEX idx_transaction_supplier ON intelligent_matching.match_transactions(supplier_tenant_id);
CREATE INDEX idx_transaction_buyer_status ON intelligent_matching.match_transactions(buyer_payment_status);
CREATE INDEX idx_transaction_supplier_status ON intelligent_matching.match_transactions(supplier_payment_status);
CREATE INDEX idx_transaction_created ON intelligent_matching.match_transactions(created_at DESC);
CREATE INDEX idx_transaction_composite ON intelligent_matching.match_transactions(buyer_tenant_id, buyer_payment_status);

-- ============================================================================
-- Table 2: Buyer Quotes
-- Supplier responses to buyer requests with pricing
-- ============================================================================
CREATE TABLE intelligent_matching.buyer_quotes (
  id UUID PRIMARY KEY DEFAULT uuid_generate_v4(),
  demand_signal_id UUID NOT NULL REFERENCES intelligent_matching.demand_signals(id) ON DELETE CASCADE,
  supplier_tenant_id UUID NOT NULL REFERENCES auth.tenants(id) ON DELETE CASCADE,
  buyer_tenant_id UUID NOT NULL REFERENCES auth.tenants(id) ON DELETE CASCADE,
  quantity NUMERIC(18, 2) NOT NULL CHECK (quantity > 0),
  quoted_amount NUMERIC(18, 2) NOT NULL CHECK (quoted_amount > 0),
  price_per_unit NUMERIC(18, 4) NOT NULL CHECK (price_per_unit > 0),
  quoted_delivery_days INT NOT NULL CHECK (quoted_delivery_days >= 0),
  quote_status TEXT NOT NULL DEFAULT 'open' CHECK (quote_status IN ('open', 'accepted', 'rejected', 'expired', 'cancelled')),
  expires_at TIMESTAMP WITH TIME ZONE NOT NULL,
  accepted_at TIMESTAMP WITH TIME ZONE,
  rejected_at TIMESTAMP WITH TIME ZONE,
  discount_percent NUMERIC(5, 2) DEFAULT 0,
  terms_of_payment TEXT DEFAULT 'net_30',
  warranty_days INT DEFAULT 0,
  created_at TIMESTAMP WITH TIME ZONE DEFAULT CURRENT_TIMESTAMP,
  updated_at TIMESTAMP WITH TIME ZONE DEFAULT CURRENT_TIMESTAMP,
  metadata JSONB DEFAULT '{}'::jsonb
);

CREATE INDEX idx_quote_demand ON intelligent_matching.buyer_quotes(demand_signal_id);
CREATE INDEX idx_quote_supplier ON intelligent_matching.buyer_quotes(supplier_tenant_id);
CREATE INDEX idx_quote_buyer ON intelligent_matching.buyer_quotes(buyer_tenant_id);
CREATE INDEX idx_quote_status ON intelligent_matching.buyer_quotes(quote_status);
CREATE INDEX idx_quote_expires ON intelligent_matching.buyer_quotes(expires_at);
CREATE INDEX idx_quote_created ON intelligent_matching.buyer_quotes(created_at DESC);
CREATE INDEX idx_quote_composite ON intelligent_matching.buyer_quotes(buyer_tenant_id, quote_status);

-- ============================================================================
-- Table 3: Supplier Bids
-- Supplier competitive bids on demand signals (reverse auction)
-- ============================================================================
CREATE TABLE intelligent_matching.supplier_bids (
  id UUID PRIMARY KEY DEFAULT uuid_generate_v4(),
  demand_signal_id UUID NOT NULL REFERENCES intelligent_matching.demand_signals(id) ON DELETE CASCADE,
  supplier_tenant_id UUID NOT NULL REFERENCES auth.tenants(id) ON DELETE CASCADE,
  quantity NUMERIC(18, 2) NOT NULL CHECK (quantity > 0),
  bid_amount NUMERIC(18, 2) NOT NULL CHECK (bid_amount > 0),
  price_per_unit NUMERIC(18, 4) NOT NULL CHECK (price_per_unit > 0),
  bid_description TEXT,
  delivery_days INT NOT NULL CHECK (delivery_days >= 0),
  bid_status TEXT NOT NULL DEFAULT 'open' CHECK (bid_status IN ('open', 'won', 'lost', 'expired', 'cancelled')),
  expires_at TIMESTAMP WITH TIME ZONE NOT NULL,
  won_at TIMESTAMP WITH TIME ZONE,
  discount_percent NUMERIC(5, 2) DEFAULT 0,
  certifications TEXT[] DEFAULT ARRAY[]::TEXT[],
  created_at TIMESTAMP WITH TIME ZONE DEFAULT CURRENT_TIMESTAMP,
  updated_at TIMESTAMP WITH TIME ZONE DEFAULT CURRENT_TIMESTAMP,
  metadata JSONB DEFAULT '{}'::jsonb
);

CREATE INDEX idx_bid_demand ON intelligent_matching.supplier_bids(demand_signal_id);
CREATE INDEX idx_bid_supplier ON intelligent_matching.supplier_bids(supplier_tenant_id);
CREATE INDEX idx_bid_status ON intelligent_matching.supplier_bids(bid_status);
CREATE INDEX idx_bid_price ON intelligent_matching.supplier_bids(price_per_unit);
CREATE INDEX idx_bid_expires ON intelligent_matching.supplier_bids(expires_at);
CREATE INDEX idx_bid_created ON intelligent_matching.supplier_bids(created_at DESC);

-- ============================================================================
-- Table 4: Deal History (Aggregate)
-- Tenant-level deal tracking and performance metrics
-- ============================================================================
CREATE TABLE intelligent_matching.deal_history (
  id UUID PRIMARY KEY DEFAULT uuid_generate_v4(),
  tenant_id UUID NOT NULL REFERENCES auth.tenants(id) ON DELETE CASCADE,
  role TEXT NOT NULL CHECK (role IN ('buyer', 'supplier')), -- Which role this tenant played
  period_start DATE NOT NULL,
  period_end DATE NOT NULL,
  deal_count INT NOT NULL DEFAULT 0 CHECK (deal_count >= 0),
  revenue_from_deals NUMERIC(18, 2) NOT NULL DEFAULT 0,
  total_deal_value NUMERIC(18, 2) NOT NULL DEFAULT 0,
  avg_deal_size NUMERIC(18, 2) NOT NULL DEFAULT 0,
  avg_deal_days INT NOT NULL DEFAULT 0,
  success_rate NUMERIC(5, 2) NOT NULL DEFAULT 0, -- Percentage of completed vs proposed
  completed_deals INT NOT NULL DEFAULT 0,
  failed_deals INT NOT NULL DEFAULT 0,
  avg_buyer_rating NUMERIC(3, 2),
  avg_supplier_rating NUMERIC(3, 2),
  total_platform_fees NUMERIC(18, 2) DEFAULT 0,
  created_at TIMESTAMP WITH TIME ZONE DEFAULT CURRENT_TIMESTAMP,
  updated_at TIMESTAMP WITH TIME ZONE DEFAULT CURRENT_TIMESTAMP,
  UNIQUE(tenant_id, role, period_start, period_end)
);

CREATE INDEX idx_history_tenant ON intelligent_matching.deal_history(tenant_id);
CREATE INDEX idx_history_period ON intelligent_matching.deal_history(period_start, period_end);
CREATE INDEX idx_history_composite ON intelligent_matching.deal_history(tenant_id, role, period_start DESC);

-- ============================================================================
-- Update Triggers for Timestamps
-- ============================================================================

CREATE OR REPLACE FUNCTION intelligent_matching.update_match_transactions_timestamp()
RETURNS TRIGGER AS $$
BEGIN
  NEW.updated_at = CURRENT_TIMESTAMP;
  RETURN NEW;
END;
$$ LANGUAGE plpgsql;

CREATE TRIGGER trigger_match_transactions_updated_at
  BEFORE UPDATE ON intelligent_matching.match_transactions
  FOR EACH ROW
  EXECUTE FUNCTION intelligent_matching.update_match_transactions_timestamp();

CREATE OR REPLACE FUNCTION intelligent_matching.update_buyer_quotes_timestamp()
RETURNS TRIGGER AS $$
BEGIN
  NEW.updated_at = CURRENT_TIMESTAMP;
  RETURN NEW;
END;
$$ LANGUAGE plpgsql;

CREATE TRIGGER trigger_buyer_quotes_updated_at
  BEFORE UPDATE ON intelligent_matching.buyer_quotes
  FOR EACH ROW
  EXECUTE FUNCTION intelligent_matching.update_buyer_quotes_timestamp();

CREATE OR REPLACE FUNCTION intelligent_matching.update_supplier_bids_timestamp()
RETURNS TRIGGER AS $$
BEGIN
  NEW.updated_at = CURRENT_TIMESTAMP;
  RETURN NEW;
END;
$$ LANGUAGE plpgsql;

CREATE TRIGGER trigger_supplier_bids_updated_at
  BEFORE UPDATE ON intelligent_matching.supplier_bids
  FOR EACH ROW
  EXECUTE FUNCTION intelligent_matching.update_supplier_bids_timestamp();

CREATE OR REPLACE FUNCTION intelligent_matching.update_deal_history_timestamp()
RETURNS TRIGGER AS $$
BEGIN
  NEW.updated_at = CURRENT_TIMESTAMP;
  RETURN NEW;
END;
$$ LANGUAGE plpgsql;

CREATE TRIGGER trigger_deal_history_updated_at
  BEFORE UPDATE ON intelligent_matching.deal_history
  FOR EACH ROW
  EXECUTE FUNCTION intelligent_matching.update_deal_history_timestamp();

-- ============================================================================
-- Platform Fee Calculation & Auto-Insert Trigger
-- ============================================================================

-- Function to calculate platform fee (2% of deal amount)
CREATE OR REPLACE FUNCTION intelligent_matching.calculate_platform_fee(p_deal_amount NUMERIC)
RETURNS NUMERIC AS $$
BEGIN
  RETURN ROUND(p_deal_amount * 0.02, 2);
END;
$$ LANGUAGE plpgsql IMMUTABLE;

-- Trigger to auto-calculate platform fee when inserting transaction
CREATE OR REPLACE FUNCTION intelligent_matching.auto_calculate_platform_fee()
RETURNS TRIGGER AS $$
BEGIN
  IF NEW.platform_fee_amount IS NULL THEN
    NEW.platform_fee_amount = intelligent_matching.calculate_platform_fee(NEW.deal_amount);
  END IF;
  RETURN NEW;
END;
$$ LANGUAGE plpgsql;

CREATE TRIGGER trigger_auto_platform_fee
  BEFORE INSERT ON intelligent_matching.match_transactions
  FOR EACH ROW
  EXECUTE FUNCTION intelligent_matching.auto_calculate_platform_fee();

-- ============================================================================
-- Quote Expiration Tracking
-- ============================================================================

-- Mark expired quotes
CREATE OR REPLACE FUNCTION intelligent_matching.auto_expire_quotes()
RETURNS void AS $$
BEGIN
  UPDATE intelligent_matching.buyer_quotes
  SET quote_status = 'expired'
  WHERE quote_status = 'open' AND expires_at < CURRENT_TIMESTAMP;

  UPDATE intelligent_matching.supplier_bids
  SET bid_status = 'expired'
  WHERE bid_status = 'open' AND expires_at < CURRENT_TIMESTAMP;
END;
$$ LANGUAGE plpgsql;

-- ============================================================================
-- RLS Policies
-- ============================================================================

ALTER TABLE intelligent_matching.match_transactions ENABLE ROW LEVEL SECURITY;
ALTER TABLE intelligent_matching.buyer_quotes ENABLE ROW LEVEL SECURITY;
ALTER TABLE intelligent_matching.supplier_bids ENABLE ROW LEVEL SECURITY;
ALTER TABLE intelligent_matching.deal_history ENABLE ROW LEVEL SECURITY;

-- Match Transactions RLS
CREATE POLICY "Users can view own transactions"
  ON intelligent_matching.match_transactions FOR SELECT
  USING (buyer_tenant_id = auth.uid() OR supplier_tenant_id = auth.uid());

CREATE POLICY "Platform can insert transactions"
  ON intelligent_matching.match_transactions FOR INSERT
  WITH CHECK (true);

CREATE POLICY "Users can update own transaction status"
  ON intelligent_matching.match_transactions FOR UPDATE
  USING (buyer_tenant_id = auth.uid() OR supplier_tenant_id = auth.uid())
  WITH CHECK (buyer_tenant_id = auth.uid() OR supplier_tenant_id = auth.uid());

-- Buyer Quotes RLS
CREATE POLICY "Buyers can view own quotes"
  ON intelligent_matching.buyer_quotes FOR SELECT
  USING (buyer_tenant_id = auth.uid());

CREATE POLICY "Suppliers can view quotes for their supplies"
  ON intelligent_matching.buyer_quotes FOR SELECT
  USING (supplier_tenant_id = auth.uid());

CREATE POLICY "Suppliers can insert quotes"
  ON intelligent_matching.buyer_quotes FOR INSERT
  WITH CHECK (supplier_tenant_id = auth.uid());

CREATE POLICY "Suppliers can update own quotes"
  ON intelligent_matching.buyer_quotes FOR UPDATE
  USING (supplier_tenant_id = auth.uid())
  WITH CHECK (supplier_tenant_id = auth.uid());

CREATE POLICY "Buyers can accept quotes"
  ON intelligent_matching.buyer_quotes FOR UPDATE
  USING (buyer_tenant_id = auth.uid())
  WITH CHECK (buyer_tenant_id = auth.uid());

-- Supplier Bids RLS
CREATE POLICY "Suppliers can view own bids"
  ON intelligent_matching.supplier_bids FOR SELECT
  USING (supplier_tenant_id = auth.uid());

CREATE POLICY "Buyers can view bids on their demand"
  ON intelligent_matching.supplier_bids FOR SELECT
  USING (
    EXISTS (
      SELECT 1 FROM intelligent_matching.demand_signals ds
      WHERE ds.id = supplier_bids.demand_signal_id
      AND ds.buyer_tenant_id = auth.uid()
    )
  );

CREATE POLICY "Suppliers can insert bids"
  ON intelligent_matching.supplier_bids FOR INSERT
  WITH CHECK (supplier_tenant_id = auth.uid());

CREATE POLICY "Suppliers can update own bids"
  ON intelligent_matching.supplier_bids FOR UPDATE
  USING (supplier_tenant_id = auth.uid())
  WITH CHECK (supplier_tenant_id = auth.uid());

-- Deal History RLS
CREATE POLICY "Users can view own deal history"
  ON intelligent_matching.deal_history FOR SELECT
  USING (tenant_id = auth.uid());

CREATE POLICY "Platform can insert deal history"
  ON intelligent_matching.deal_history FOR INSERT
  WITH CHECK (true);

CREATE POLICY "Platform can update deal history"
  ON intelligent_matching.deal_history FOR UPDATE
  USING (true)
  WITH CHECK (true);

-- ============================================================================
-- Grants
-- ============================================================================

GRANT USAGE ON SCHEMA intelligent_matching TO postgres, authenticated;
GRANT SELECT, INSERT, UPDATE, DELETE ON ALL TABLES IN SCHEMA intelligent_matching TO authenticated;
GRANT EXECUTE ON ALL FUNCTIONS IN SCHEMA intelligent_matching TO authenticated;
GRANT EXECUTE ON FUNCTION intelligent_matching.calculate_platform_fee(NUMERIC) TO authenticated;
GRANT EXECUTE ON FUNCTION intelligent_matching.auto_expire_quotes() TO authenticated;

-- End Migration 2421
