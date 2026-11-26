-- Inventory Godmode Phase 1: Real-Time Inventory Valuation Engine
-- Migration 1610: Core inventory valuation tables and demand tracking
-- Applied: 2026-11-26

CREATE SCHEMA IF NOT EXISTS inventory_godmode;
GRANT USAGE ON SCHEMA inventory_godmode TO authenticated;

-- Core inventory items with real-time valuation
CREATE TABLE IF NOT EXISTS inventory_godmode.inventory_items (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  sku TEXT NOT NULL,
  name TEXT NOT NULL,
  description TEXT,
  cost_price NUMERIC(12, 4) NOT NULL,
  market_price NUMERIC(12, 4),
  quantity_on_hand INT NOT NULL DEFAULT 0,
  quantity_reserved INT NOT NULL DEFAULT 0,
  quantity_available INT GENERATED ALWAYS AS (quantity_on_hand - quantity_reserved) STORED,
  reorder_point INT DEFAULT 10,
  reorder_quantity INT DEFAULT 50,
  inventory_turns_target NUMERIC(5, 2) DEFAULT 4.0,
  holding_cost_percent NUMERIC(5, 2) DEFAULT 0.25,
  stockout_cost_per_unit NUMERIC(12, 4) DEFAULT 10.0,
  category TEXT,
  trade_id INT,
  location_id UUID,
  supplier_id UUID,
  status TEXT CHECK (status IN ('active', 'discontinued', 'obsolete')) DEFAULT 'active',
  last_purchase_date DATE,
  last_sale_date DATE,
  created_at TIMESTAMP NOT NULL DEFAULT NOW(),
  updated_at TIMESTAMP NOT NULL DEFAULT NOW(),
  UNIQUE(tenant_id, sku)
);

-- Real-time inventory valuation with demand risk scoring
CREATE TABLE IF NOT EXISTS inventory_godmode.inventory_valuation (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  inventory_item_id UUID NOT NULL REFERENCES inventory_godmode.inventory_items(id) ON DELETE CASCADE,
  total_value NUMERIC(14, 2) NOT NULL,
  carrying_cost_monthly NUMERIC(12, 4) NOT NULL,
  demand_risk_score NUMERIC(3, 2) CHECK (demand_risk_score >= 0 AND demand_risk_score <= 1.0),
  turnover_efficiency NUMERIC(3, 2) CHECK (turnover_efficiency >= 0 AND turnover_efficiency <= 1.0),
  liquidity_score NUMERIC(3, 2) CHECK (liquidity_score >= 0 AND liquidity_score <= 1.0),
  age_days INT,
  dead_stock_probability NUMERIC(3, 2),
  recommended_action TEXT,
  calculated_at TIMESTAMP NOT NULL DEFAULT NOW(),
  UNIQUE(tenant_id, inventory_item_id, calculated_at)
);

-- Demand signals from sales, marketplace, IoT sensors
CREATE TABLE IF NOT EXISTS inventory_godmode.demand_signals (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  inventory_item_id UUID NOT NULL REFERENCES inventory_godmode.inventory_items(id) ON DELETE CASCADE,
  signal_type TEXT CHECK (signal_type IN ('sales', 'forecast', 'trend', 'seasonal', 'iot', 'social', 'competitor')) NOT NULL,
  signal_source TEXT,
  value NUMERIC(12, 4) NOT NULL,
  confidence_score NUMERIC(3, 2) CHECK (confidence_score >= 0 AND confidence_score <= 1.0),
  time_window TEXT DEFAULT 'daily',
  metadata JSONB,
  signal_date DATE NOT NULL DEFAULT CURRENT_DATE,
  created_at TIMESTAMP NOT NULL DEFAULT NOW()
);

-- Factoring offers and liquidity transactions
CREATE TABLE IF NOT EXISTS inventory_godmode.liquidity_offers (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  offer_type TEXT CHECK (offer_type IN ('factoring', 'invoice_financing', 'inventory_financing')) NOT NULL,
  inventory_value NUMERIC(14, 2) NOT NULL,
  percentage_discount NUMERIC(5, 2) NOT NULL,
  amount_to_receive NUMERIC(14, 2) NOT NULL,
  getly_fee_percent NUMERIC(5, 2) DEFAULT 1.0,
  getly_fee_amount NUMERIC(12, 2) GENERATED ALWAYS AS (inventory_value * percentage_discount * getly_fee_percent / 100) STORED,
  partner TEXT,
  status TEXT CHECK (status IN ('draft', 'pending', 'approved', 'funded', 'rejected', 'expired')) DEFAULT 'draft',
  expiry_date TIMESTAMP,
  settlement_date TIMESTAMP,
  created_at TIMESTAMP NOT NULL DEFAULT NOW(),
  updated_at TIMESTAMP NOT NULL DEFAULT NOW()
);

-- Track accepted liquidity transactions
CREATE TABLE IF NOT EXISTS inventory_godmode.liquidity_transactions (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  liquidity_offer_id UUID NOT NULL REFERENCES inventory_godmode.liquidity_offers(id) ON DELETE CASCADE,
  transaction_id TEXT NOT NULL UNIQUE,
  amount NUMERIC(14, 2) NOT NULL,
  getly_commission NUMERIC(12, 2) NOT NULL,
  settlement_date TIMESTAMP NOT NULL,
  status TEXT CHECK (status IN ('pending', 'settled', 'failed', 'disputed')) DEFAULT 'pending',
  created_at TIMESTAMP NOT NULL DEFAULT NOW(),
  updated_at TIMESTAMP NOT NULL DEFAULT NOW()
);

-- RLS Policies
ALTER TABLE inventory_godmode.inventory_items ENABLE ROW LEVEL SECURITY;
CREATE POLICY inventory_items_view ON inventory_godmode.inventory_items FOR SELECT
  USING (tenant_id IN (SELECT tenant_id FROM auth.members WHERE user_id = auth.uid() AND role IN ('owner', 'manager', 'inventory')));
CREATE POLICY inventory_items_insert ON inventory_godmode.inventory_items FOR INSERT
  WITH CHECK (tenant_id IN (SELECT tenant_id FROM auth.members WHERE user_id = auth.uid() AND role IN ('owner', 'manager', 'inventory')));
CREATE POLICY inventory_items_update ON inventory_godmode.inventory_items FOR UPDATE
  USING (tenant_id IN (SELECT tenant_id FROM auth.members WHERE user_id = auth.uid() AND role IN ('owner', 'manager', 'inventory')))
  WITH CHECK (tenant_id IN (SELECT tenant_id FROM auth.members WHERE user_id = auth.uid() AND role IN ('owner', 'manager', 'inventory')));

ALTER TABLE inventory_godmode.inventory_valuation ENABLE ROW LEVEL SECURITY;
CREATE POLICY inventory_valuation_view ON inventory_godmode.inventory_valuation FOR SELECT
  USING (tenant_id IN (SELECT tenant_id FROM auth.members WHERE user_id = auth.uid() AND role IN ('owner', 'manager', 'inventory')));

ALTER TABLE inventory_godmode.demand_signals ENABLE ROW LEVEL SECURITY;
CREATE POLICY demand_signals_view ON inventory_godmode.demand_signals FOR SELECT
  USING (tenant_id IN (SELECT tenant_id FROM auth.members WHERE user_id = auth.uid() AND role IN ('owner', 'manager', 'inventory')));

ALTER TABLE inventory_godmode.liquidity_offers ENABLE ROW LEVEL SECURITY;
CREATE POLICY liquidity_offers_view ON inventory_godmode.liquidity_offers FOR SELECT
  USING (tenant_id IN (SELECT tenant_id FROM auth.members WHERE user_id = auth.uid() AND role IN ('owner', 'manager', 'finance')));
CREATE POLICY liquidity_offers_insert ON inventory_godmode.liquidity_offers FOR INSERT
  WITH CHECK (tenant_id IN (SELECT tenant_id FROM auth.members WHERE user_id = auth.uid() AND role IN ('owner', 'manager', 'finance')));
CREATE POLICY liquidity_offers_update ON inventory_godmode.liquidity_offers FOR UPDATE
  USING (tenant_id IN (SELECT tenant_id FROM auth.members WHERE user_id = auth.uid() AND role IN ('owner', 'manager', 'finance')))
  WITH CHECK (tenant_id IN (SELECT tenant_id FROM auth.members WHERE user_id = auth.uid() AND role IN ('owner', 'manager', 'finance')));

ALTER TABLE inventory_godmode.liquidity_transactions ENABLE ROW LEVEL SECURITY;
CREATE POLICY liquidity_transactions_view ON inventory_godmode.liquidity_transactions FOR SELECT
  USING (tenant_id IN (SELECT tenant_id FROM auth.members WHERE user_id = auth.uid() AND role IN ('owner', 'manager', 'finance')));

-- Indexes
CREATE INDEX idx_inventory_items_tenant ON inventory_godmode.inventory_items(tenant_id);
CREATE INDEX idx_inventory_items_sku ON inventory_godmode.inventory_items(tenant_id, sku);
CREATE INDEX idx_inventory_items_status ON inventory_godmode.inventory_items(status);
CREATE INDEX idx_inventory_valuation_item ON inventory_godmode.inventory_valuation(inventory_item_id);
CREATE INDEX idx_inventory_valuation_risk ON inventory_godmode.inventory_valuation(demand_risk_score);
CREATE INDEX idx_demand_signals_item ON inventory_godmode.demand_signals(inventory_item_id);
CREATE INDEX idx_demand_signals_date ON inventory_godmode.demand_signals(signal_date);
CREATE INDEX idx_liquidity_offers_status ON inventory_godmode.liquidity_offers(status);
CREATE INDEX idx_liquidity_offers_tenant ON inventory_godmode.liquidity_offers(tenant_id);

-- Grants
GRANT SELECT, INSERT, UPDATE ON inventory_godmode.inventory_items TO authenticated;
GRANT SELECT ON inventory_godmode.inventory_valuation TO authenticated;
GRANT SELECT, INSERT ON inventory_godmode.demand_signals TO authenticated;
GRANT SELECT, INSERT, UPDATE ON inventory_godmode.liquidity_offers TO authenticated;
GRANT SELECT, INSERT, UPDATE ON inventory_godmode.liquidity_transactions TO authenticated;
