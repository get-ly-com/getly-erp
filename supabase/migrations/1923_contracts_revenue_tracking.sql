-- CONTRACTS: REVENUE CAPTURE & OPTIMIZATION ENGINE
-- Find $2-5M in buried revenue, track, and claim automatically

-- ============================================================================
-- REVENUE CLAIM GENERATION & TRACKING
-- ============================================================================

CREATE TABLE contracts.revenue_claims (
  id uuid PRIMARY KEY DEFAULT uuid_generate_v4(),
  tenant_id uuid NOT NULL,
  company_id uuid NOT NULL,

  revenue_opportunity_id uuid NOT NULL REFERENCES contracts.revenue_opportunities(id),
  contract_id uuid NOT NULL REFERENCES contracts.contracts(id),

  -- Claim details
  claim_type TEXT NOT NULL, -- 'rebate', 'bonus', 'early_pay_discount', 'volume_credit'
  claim_period_start DATE,
  claim_period_end DATE,

  -- Calculation
  base_calculation JSONB, -- How it was calculated
  claim_amount DECIMAL(18,2),
  currency TEXT DEFAULT 'USD',

  -- Validation
  supporting_evidence TEXT[], -- File refs, transaction IDs
  validation_status TEXT CHECK (validation_status IN ('draft', 'validated', 'disputed', 'rejected')) DEFAULT 'draft',

  -- Status
  claim_status TEXT CHECK (claim_status IN ('draft', 'pending_submission', 'submitted', 'acknowledged', 'approved', 'paid', 'disputed', 'expired')) DEFAULT 'draft',

  -- Submission tracking
  submitted_to uuid, -- Counterparty contact
  submitted_date DATE,
  submission_method TEXT, -- 'email', 'portal', 'api'

  -- Resolution
  resolved_on DATE,
  resolved_amount DECIMAL(18,2),
  resolution_notes TEXT,

  created_at TIMESTAMP DEFAULT NOW(),
  updated_at TIMESTAMP DEFAULT NOW()
);

CREATE INDEX idx_claims_contract ON contracts.revenue_claims(contract_id);
CREATE INDEX idx_claims_status ON contracts.revenue_claims(claim_status);
CREATE INDEX idx_claims_amount ON contracts.revenue_claims(claim_amount DESC);

-- ============================================================================
-- TRANSACTION MAPPING: Link actual transactions to revenue opportunities
-- ============================================================================

CREATE TABLE contracts.revenue_transactions (
  id uuid PRIMARY KEY DEFAULT uuid_generate_v4(),
  revenue_opportunity_id uuid NOT NULL REFERENCES contracts.revenue_opportunities(id),

  -- Transaction reference
  transaction_type TEXT NOT NULL, -- 'purchase', 'invoice', 'payment'
  transaction_id uuid, -- Reference to actual transaction in ERP
  transaction_date DATE,

  -- Amount contribution to revenue opportunity
  transaction_amount DECIMAL(18,2),
  currency TEXT DEFAULT 'USD',

  -- Calculation contribution
  contribution_pct DECIMAL(5,2), -- What % of this transaction counts toward the opportunity?
  contribution_amount DECIMAL(18,2) GENERATED ALWAYS AS (transaction_amount * contribution_pct / 100) STORED,

  created_at TIMESTAMP DEFAULT NOW()
);

CREATE INDEX idx_revtx_opportunity ON contracts.revenue_transactions(revenue_opportunity_id);

-- ============================================================================
-- REVENUE PERFORMANCE TRACKING
-- ============================================================================

CREATE TABLE contracts.revenue_performance (
  id uuid PRIMARY KEY DEFAULT uuid_generate_v4(),
  contract_id uuid NOT NULL REFERENCES contracts.contracts(id),

  -- Period
  reporting_period TEXT, -- 'monthly', 'quarterly', 'annually'
  period_start DATE,
  period_end DATE,

  -- Totals
  contract_value DECIMAL(18,2),
  actual_revenue_received DECIMAL(18,2),
  revenue_capture_rate DECIMAL(5,2), -- % of potential

  -- Revenue components
  base_revenue DECIMAL(18,2),
  bonus_revenue DECIMAL(18,2),
  discount_revenue_saved DECIMAL(18,2),
  penalty_revenue DECIMAL(18,2),
  credit_revenue DECIMAL(18,2),

  -- Unclaimed opportunities
  unclaimed_revenue DECIMAL(18,2),
  unclaimed_opportunities INTEGER,

  -- Trend
  vs_previous_period DECIMAL(5,2), -- % change

  -- Notes
  notes TEXT,

  created_at TIMESTAMP DEFAULT NOW()
);

CREATE INDEX idx_revperf_contract ON contracts.revenue_performance(contract_id);
CREATE INDEX idx_revperf_period ON contracts.revenue_performance(period_start, period_end);

-- ============================================================================
-- REBATE AGREEMENT TRACKING
-- ============================================================================

CREATE TABLE contracts.rebate_agreements (
  id uuid PRIMARY KEY DEFAULT uuid_generate_v4(),
  contract_id uuid NOT NULL REFERENCES contracts.contracts(id),

  -- Agreement details
  rebate_type TEXT CHECK (rebate_type IN ('volume', 'early_payment', 'loyalty', 'performance', 'seasonal')) NOT NULL,
  rebate_name TEXT,

  -- Calculation
  threshold_metric TEXT, -- 'volume', 'spend', 'orders', 'margin'
  threshold_value DECIMAL(18,2),
  threshold_period TEXT, -- 'monthly', 'quarterly', 'annual'

  -- Rebate tiers
  rebate_tiers JSONB, -- [{threshold: 1000000, rebate_pct: 2}, {threshold: 2000000, rebate_pct: 3}]

  -- Tracking
  ytd_metric_value DECIMAL(18,2),
  ytd_rebate_earned DECIMAL(18,2),
  ytd_rebate_claimed DECIMAL(18,2),

  -- Expiration
  accrual_start_date DATE,
  accrual_end_date DATE,
  claim_deadline DATE,

  created_at TIMESTAMP DEFAULT NOW()
);

-- ============================================================================
-- PAYMENT TERM DISCOUNTS
-- ============================================================================

CREATE TABLE contracts.payment_term_discounts (
  id uuid PRIMARY KEY DEFAULT uuid_generate_v4(),
  contract_id uuid NOT NULL REFERENCES contracts.contracts(id),

  -- Discount offer
  discount_type TEXT CHECK (discount_type IN ('early_payment', 'prepay', 'volume')) NOT NULL,
  discount_name TEXT,
  discount_pct DECIMAL(5,2),
  discount_amount_min DECIMAL(18,2),

  -- Terms
  standard_payment_days INTEGER,
  early_payment_days INTEGER,
  discount_applies_if_paid_by DATE,

  -- ROI
  discount_cost_to_us DECIMAL(18,2),
  cash_flow_benefit DECIMAL(18,2),

  -- Tracking
  ytd_discount_offered DECIMAL(18,2),
  ytd_discount_taken DECIMAL(18,2),
  take_rate_pct DECIMAL(5,2),

  created_at TIMESTAMP DEFAULT NOW()
);

-- ============================================================================
-- UNCLAIMED REVENUE ANALYSIS
-- ============================================================================

CREATE TABLE contracts.unclaimed_revenue_analysis (
  id uuid PRIMARY KEY DEFAULT uuid_generate_v4(),
  tenant_id uuid NOT NULL,
  company_id uuid NOT NULL,

  -- Analysis run
  analysis_date DATE DEFAULT CURRENT_DATE,
  analysis_period_start DATE,
  analysis_period_end DATE,

  -- Results
  total_unclaimed_revenue DECIMAL(18,2),
  contracts_with_unclaimed_revenue INTEGER,
  avg_unclaimed_per_contract DECIMAL(18,2),

  -- By opportunity type
  unclaimed_by_type JSONB, -- {rebate: 500000, bonus: 300000, discount: 100000}

  -- Recoverability
  easily_recoverable DECIMAL(18,2), -- High success probability
  moderately_recoverable DECIMAL(18,2),
  difficult_to_recover DECIMAL(18,2),

  -- Top opportunities
  top_opportunities JSONB, -- [{contract_id, opportunity_type, amount, difficulty}, ...]

  -- Recommendations
  recommended_actions TEXT[],

  created_at TIMESTAMP DEFAULT NOW()
);

-- ============================================================================
-- REVENUE CLAIM HISTORY & NEGOTIATION LOG
-- ============================================================================

CREATE TABLE contracts.revenue_negotiation_log (
  id uuid PRIMARY KEY DEFAULT uuid_generate_v4(),
  revenue_claim_id uuid NOT NULL REFERENCES contracts.revenue_claims(id),

  -- Interaction
  interaction_date TIMESTAMP,
  interaction_type TEXT CHECK (interaction_type IN ('email', 'call', 'meeting', 'submission', 'response')) NOT NULL,

  -- Details
  party_initiating TEXT, -- 'us' or 'counterparty'
  message_summary TEXT,
  amount_discussed DECIMAL(18,2),

  -- Outcome
  outcome TEXT CHECK (outcome IN ('agreement', 'partial_agreement', 'rejection', 'pending', 'escalated')),

  created_by uuid,
  created_at TIMESTAMP DEFAULT NOW()
);

-- ============================================================================
-- REVENUE DASHBOARD AGGREGATES
-- ============================================================================

CREATE TABLE contracts.revenue_dashboard_summary (
  id uuid PRIMARY KEY DEFAULT uuid_generate_v4(),
  tenant_id uuid NOT NULL,
  company_id uuid NOT NULL,

  summary_date DATE DEFAULT CURRENT_DATE,

  -- KPIs
  total_active_contracts INTEGER,
  total_contract_value DECIMAL(18,2),

  -- Revenue captured
  revenue_captured_ytd DECIMAL(18,2),
  revenue_capture_rate DECIMAL(5,2), -- %

  -- Outstanding
  revenue_pending_approval DECIMAL(18,2),
  revenue_claimed_awaiting_payment DECIMAL(18,2),
  revenue_unclaimed DECIMAL(18,2),

  -- Trends
  revenue_captured_vs_prior_year DECIMAL(5,2), -- % change
  unclaimed_reduction_vs_prior_year DECIMAL(5,2),

  -- Forecast
  expected_revenue_next_quarter DECIMAL(18,2),

  created_at TIMESTAMP DEFAULT NOW()
);

GRANT SELECT, INSERT, UPDATE, DELETE ON contracts.revenue_claims TO authenticated;
GRANT SELECT, INSERT, UPDATE ON contracts.revenue_transactions TO authenticated;
