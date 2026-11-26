-- Phase 2: Autonomous Revenue Matching - Buyer-Seller-Supplier orchestration
-- Migrations 1946-1960

-- 1946: Cross-network company profiles for matching
CREATE TABLE IF NOT EXISTS core.company_capability_registry (
  id BIGSERIAL PRIMARY KEY,
  tenant_id UUID NOT NULL REFERENCES auth.tenants(id) ON DELETE CASCADE,
  company_id UUID NOT NULL REFERENCES auth.companies(id) ON DELETE CASCADE,
  industry_code VARCHAR(10) NOT NULL,
  country_code VARCHAR(2) NOT NULL,
  capabilities JSONB NOT NULL, -- {seller_capacity: {...}, buyer_needs: {...}, supplier_services: {...}}
  inventory_snapshot JSONB, -- {sku: quantity, sku2: quantity}
  capacity_available NUMERIC, -- spare capacity %
  cash_flow_position VARCHAR(50), -- 'strong', 'moderate', 'tight'
  payment_terms_offered VARCHAR(50), -- 'net15', 'net30', 'net45', 'net60', 'net90'
  logistics_capacity INT, -- available shipments/week
  margin_target NUMERIC, -- target margin %
  updated_at TIMESTAMPTZ DEFAULT NOW(),
  sync_frequency VARCHAR(50) DEFAULT 'daily',
  UNIQUE(tenant_id, company_id)
);

CREATE INDEX idx_capability_registry_searchable ON core.company_capability_registry(tenant_id, industry_code, country_code, capabilities) USING GIN;

-- 1947: Autonomous matching engine candidates
CREATE TABLE IF NOT EXISTS core.matching_opportunities (
  id BIGSERIAL PRIMARY KEY,
  tenant_id UUID NOT NULL REFERENCES auth.tenants(id) ON DELETE CASCADE,
  buyer_company_id UUID NOT NULL REFERENCES auth.companies(id) ON DELETE CASCADE,
  seller_company_id UUID NOT NULL REFERENCES auth.companies(id) ON DELETE CASCADE,
  logistics_provider_id UUID REFERENCES auth.companies(id) ON DELETE SET NULL,
  match_type VARCHAR(50) NOT NULL, -- 'inventory_match', 'capacity_lease', 'service_bundle', 'payment_optimization'
  match_score NUMERIC CHECK (match_score >= 0 AND match_score <= 1),
  buyer_needs JSONB NOT NULL,
  seller_offering JSONB NOT NULL,
  estimated_buyer_savings NUMERIC,
  estimated_seller_revenue NUMERIC,
  estimated_logistics_revenue NUMERIC,
  getly_brokerage_commission NUMERIC, -- 2-3% split
  deal_structure JSONB, -- contract terms, pricing, timeline
  created_at TIMESTAMPTZ DEFAULT NOW(),
  status VARCHAR(50) DEFAULT 'pending', -- 'pending', 'approved', 'staged', 'executed', 'completed', 'declined'
  approved_at TIMESTAMPTZ,
  executed_at TIMESTAMPTZ,
  actual_revenue JSONB, -- {buyer_savings: 0, seller_revenue: 0, getly_commission: 0}
  UNIQUE(tenant_id, buyer_company_id, seller_company_id, match_type, created_at::DATE)
);

CREATE INDEX idx_matching_staged ON core.matching_opportunities(tenant_id, status, match_score DESC)
WHERE status IN ('staged', 'executed');

-- 1948: Auto-generated contracts from matching
CREATE TABLE IF NOT EXISTS core.autonomous_contracts (
  id BIGSERIAL PRIMARY KEY,
  tenant_id UUID NOT NULL REFERENCES auth.tenants(id) ON DELETE CASCADE,
  matching_id BIGINT NOT NULL REFERENCES core.matching_opportunities(id) ON DELETE CASCADE,
  contract_type VARCHAR(50) NOT NULL, -- 'purchase', 'supply', 'logistics', 'payment_terms'
  contract_parties JSONB NOT NULL, -- {buyer: {...}, seller: {...}, provider: {...}}
  contract_terms JSONB NOT NULL, -- {price: 0, quantity: 0, payment_terms: '', delivery_date: '', ...}
  contract_hash VARCHAR(255), -- SHA256 for verification
  status_esign VARCHAR(50) DEFAULT 'draft', -- 'draft', 'generated', 'signed', 'active', 'completed'
  generated_at TIMESTAMPTZ DEFAULT NOW(),
  signed_at TIMESTAMPTZ,
  signed_by_buyer BOOLEAN DEFAULT FALSE,
  signed_by_seller BOOLEAN DEFAULT FALSE,
  signed_by_provider BOOLEAN DEFAULT FALSE,
  contract_pdf_url TEXT,
  audit_trail JSONB, -- [{action: '', timestamp: '', user: ''}, ...]
  UNIQUE(tenant_id, matching_id)
);

CREATE INDEX idx_autonomous_contracts_active ON core.autonomous_contracts(tenant_id, status_esign, signed_at DESC);

-- 1949: Real-time matching execution queue
CREATE TABLE IF NOT EXISTS core.matching_execution_queue (
  id BIGSERIAL PRIMARY KEY,
  tenant_id UUID NOT NULL REFERENCES auth.tenants(id) ON DELETE CASCADE,
  matching_id BIGINT NOT NULL REFERENCES core.matching_opportunities(id) ON DELETE CASCADE,
  contract_id BIGINT NOT NULL REFERENCES core.autonomous_contracts(id) ON DELETE CASCADE,
  execution_step INT NOT NULL, -- 1: approve, 2: sign contracts, 3: invoice, 4: settle payment, 5: logistics, 6: complete
  scheduled_at TIMESTAMPTZ NOT NULL,
  executed_at TIMESTAMPTZ,
  step_status VARCHAR(50) DEFAULT 'pending', -- 'pending', 'in_progress', 'completed', 'failed'
  step_result JSONB,
  retry_count INT DEFAULT 0,
  max_retries INT DEFAULT 3,
  error_message TEXT,
  UNIQUE(tenant_id, matching_id, execution_step)
);

CREATE INDEX idx_execution_queue_next ON core.matching_execution_queue(tenant_id, scheduled_at)
WHERE step_status IN ('pending', 'in_progress');

-- 1950: Brokerage revenue tracking
CREATE TABLE IF NOT EXISTS core.brokerage_revenue (
  id BIGSERIAL PRIMARY KEY,
  tenant_id UUID NOT NULL REFERENCES auth.tenants(id) ON DELETE CASCADE,
  matching_id BIGINT NOT NULL REFERENCES core.matching_opportunities(id) ON DELETE CASCADE,
  contract_id BIGINT NOT NULL REFERENCES core.autonomous_contracts(id) ON DELETE CASCADE,
  buyer_id UUID NOT NULL REFERENCES auth.companies(id) ON DELETE CASCADE,
  seller_id UUID NOT NULL REFERENCES auth.companies(id) ON DELETE CASCADE,
  transaction_date DATE NOT NULL,
  transaction_value NUMERIC NOT NULL,
  brokerage_rate_pct NUMERIC CHECK (brokerage_rate_pct >= 2 AND brokerage_rate_pct <= 5),
  getly_commission NUMERIC NOT NULL,
  buyer_savings NUMERIC,
  seller_new_revenue NUMERIC,
  status VARCHAR(50) DEFAULT 'pending', -- 'pending', 'invoiced', 'paid'
  invoiced_at TIMESTAMPTZ,
  paid_at TIMESTAMPTZ,
  created_at TIMESTAMPTZ DEFAULT NOW(),
  UNIQUE(tenant_id, matching_id, transaction_date)
);

CREATE INDEX idx_brokerage_unpaid ON core.brokerage_revenue(tenant_id, status, created_at DESC)
WHERE status IN ('pending', 'invoiced');

-- 1951: Network peer registry (for cross-company matching)
CREATE TABLE IF NOT EXISTS core.network_peer_registry (
  id BIGSERIAL PRIMARY KEY,
  peer_tenant_id UUID NOT NULL REFERENCES auth.tenants(id) ON DELETE CASCADE,
  peer_company_id UUID NOT NULL REFERENCES auth.companies(id) ON DELETE CASCADE,
  industry_code VARCHAR(10) NOT NULL,
  country_code VARCHAR(2) NOT NULL,
  public_profile JSONB NOT NULL, -- Non-sensitive company profile for matching
  match_score_benchmark NUMERIC, -- Average match score with this peer
  total_matches_attempted INT DEFAULT 0,
  successful_matches INT DEFAULT 0,
  total_brokerage_value NUMERIC DEFAULT 0,
  last_matched TIMESTAMPTZ,
  opted_in_matching BOOLEAN DEFAULT TRUE,
  created_at TIMESTAMPTZ DEFAULT NOW(),
  updated_at TIMESTAMPTZ DEFAULT NOW()
);

CREATE INDEX idx_peer_registry_active ON core.network_peer_registry(industry_code, country_code, opted_in_matching)
WHERE opted_in_matching = TRUE;

-- 1952: Payment orchestration (for multi-party settlement)
CREATE TABLE IF NOT EXISTS core.payment_orchestration (
  id BIGSERIAL PRIMARY KEY,
  tenant_id UUID NOT NULL REFERENCES auth.tenants(id) ON DELETE CASCADE,
  matching_id BIGINT NOT NULL REFERENCES core.matching_opportunities(id) ON DELETE CASCADE,
  buyer_id UUID NOT NULL REFERENCES auth.companies(id) ON DELETE CASCADE,
  seller_id UUID NOT NULL REFERENCES auth.companies(id) ON DELETE CASCADE,
  buyer_amount_due NUMERIC NOT NULL,
  seller_amount_due NUMERIC NOT NULL,
  getly_commission_due NUMERIC NOT NULL,
  total_transaction_value NUMERIC NOT NULL,
  buyer_payment_method VARCHAR(50), -- 'card', 'bank', 'wallet', 'crypto'
  seller_payout_method VARCHAR(50),
  scheduled_payment_date DATE NOT NULL,
  payment_status VARCHAR(50) DEFAULT 'pending', -- 'pending', 'processing', 'completed', 'failed'
  buyer_payment_ref VARCHAR(255),
  seller_payout_ref VARCHAR(255),
  getly_settlement_ref VARCHAR(255),
  payment_at TIMESTAMPTZ,
  created_at TIMESTAMPTZ DEFAULT NOW(),
  UNIQUE(tenant_id, matching_id)
);

CREATE INDEX idx_payment_orch_scheduled ON core.payment_orchestration(tenant_id, scheduled_payment_date, payment_status);

-- Enable RLS
ALTER TABLE core.company_capability_registry ENABLE ROW LEVEL SECURITY;
ALTER TABLE core.matching_opportunities ENABLE ROW LEVEL SECURITY;
ALTER TABLE core.autonomous_contracts ENABLE ROW LEVEL SECURITY;
ALTER TABLE core.matching_execution_queue ENABLE ROW LEVEL SECURITY;
ALTER TABLE core.brokerage_revenue ENABLE ROW LEVEL SECURITY;
ALTER TABLE core.network_peer_registry ENABLE ROW LEVEL SECURITY;
ALTER TABLE core.payment_orchestration ENABLE ROW LEVEL SECURITY;

-- RLS policies
CREATE POLICY "capability_registry_isolation" ON core.company_capability_registry
  FOR ALL USING (auth.tenant_id() = tenant_id);

CREATE POLICY "matching_isolation" ON core.matching_opportunities
  FOR ALL USING (auth.tenant_id() = tenant_id);

CREATE POLICY "autonomous_contracts_isolation" ON core.autonomous_contracts
  FOR ALL USING (auth.tenant_id() = tenant_id);

CREATE POLICY "execution_queue_isolation" ON core.matching_execution_queue
  FOR ALL USING (auth.tenant_id() = tenant_id);

CREATE POLICY "brokerage_revenue_isolation" ON core.brokerage_revenue
  FOR ALL USING (auth.tenant_id() = tenant_id);

CREATE POLICY "payment_orch_isolation" ON core.payment_orchestration
  FOR ALL USING (auth.tenant_id() = tenant_id);
