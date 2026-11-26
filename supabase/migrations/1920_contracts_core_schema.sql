-- GODMODE CONTRACTS - CORE SCHEMA
-- Autonomous contract orchestration engine
-- Migrations 1920-1930 build living contract infrastructure

-- ============================================================================
-- SCHEMA & EXTENSIONS
-- ============================================================================
CREATE SCHEMA IF NOT EXISTS contracts;
CREATE EXTENSION IF NOT EXISTS "uuid-ossp";
CREATE EXTENSION IF NOT EXISTS "pgvector";

-- ============================================================================
-- CORE TABLES: Contract Lifecycle
-- ============================================================================

-- Main contracts table
CREATE TABLE contracts.contracts (
  id uuid PRIMARY KEY DEFAULT uuid_generate_v4(),
  tenant_id uuid NOT NULL,
  company_id uuid NOT NULL,
  contract_number TEXT NOT NULL,
  title TEXT NOT NULL,
  description TEXT,

  -- Parties
  party_a_id uuid, -- Our company
  party_b_id uuid, -- Vendor/Customer
  counterparty_name TEXT NOT NULL,
  counterparty_type TEXT CHECK (counterparty_type IN ('vendor', 'customer', 'partner')),

  -- Dates
  executed_date DATE,
  effective_date DATE NOT NULL,
  end_date DATE,
  renewal_date DATE,
  auto_renew BOOLEAN DEFAULT false,
  termination_notice_days INTEGER DEFAULT 30,

  -- Financial
  contract_value DECIMAL(18,2),
  currency TEXT DEFAULT 'USD',
  payment_terms TEXT,

  -- Status
  status TEXT CHECK (status IN ('draft', 'pending_review', 'approved', 'active', 'suspended', 'terminated', 'expired')) DEFAULT 'draft',

  -- Extraction & ML
  original_document_url TEXT,
  extraction_confidence DECIMAL(3,2), -- 0-1
  extracted_terms JSONB, -- Structured extraction

  -- Portfolio
  portfolio_category TEXT, -- 'revenue', 'cost', 'strategic'
  margin_impact DECIMAL(5,2), -- Positive or negative %
  risk_score DECIMAL(3,2), -- 0-100

  -- Audit
  created_at TIMESTAMP DEFAULT NOW(),
  updated_at TIMESTAMP DEFAULT NOW(),
  created_by uuid,
  updated_by uuid,
  deleted_at TIMESTAMP
);

CREATE INDEX idx_contracts_tenant ON contracts.contracts(tenant_id);
CREATE INDEX idx_contracts_company ON contracts.contracts(company_id);
CREATE INDEX idx_contracts_counterparty ON contracts.contracts(party_b_id);
CREATE INDEX idx_contracts_status ON contracts.contracts(status);
CREATE INDEX idx_contracts_end_date ON contracts.contracts(end_date);

-- Amendments & versioning
CREATE TABLE contracts.contract_amendments (
  id uuid PRIMARY KEY DEFAULT uuid_generate_v4(),
  contract_id uuid NOT NULL REFERENCES contracts.contracts(id),
  amendment_number INTEGER NOT NULL,
  title TEXT NOT NULL,
  description TEXT,

  effective_date DATE NOT NULL,
  status TEXT CHECK (status IN ('draft', 'pending', 'approved', 'active')) DEFAULT 'draft',

  -- Changes
  term_changes JSONB, -- What changed
  impact_summary JSONB, -- Revenue, risk, timeline impact

  created_at TIMESTAMP DEFAULT NOW(),
  created_by uuid
);

CREATE INDEX idx_amendments_contract ON contracts.contract_amendments(contract_id);

-- ============================================================================
-- OBLIGATION ENGINE: Break contracts into executable tasks
-- ============================================================================

CREATE TABLE contracts.contract_obligations (
  id uuid PRIMARY KEY DEFAULT uuid_generate_v4(),
  tenant_id uuid NOT NULL,
  company_id uuid NOT NULL,
  contract_id uuid NOT NULL REFERENCES contracts.contracts(id),

  -- Obligation definition
  obligation_type TEXT CHECK (obligation_type IN ('delivery', 'payment', 'performance', 'compliance', 'renewal', 'termination', 'review')) NOT NULL,
  description TEXT NOT NULL,

  -- Timing
  due_date DATE NOT NULL,
  reminder_days BEFORE_DUE INTEGER DEFAULT 7,
  recurring BOOLEAN DEFAULT false,
  recurrence_pattern TEXT, -- 'monthly', 'quarterly', 'annually'

  -- Cascading
  cascades_to JSONB, -- e.g., ['purchase_order', 'invoice', 'payroll']
  dependency_on uuid, -- Another obligation that must complete first

  -- Tracking
  status TEXT CHECK (status IN ('pending', 'in_progress', 'completed', 'overdue', 'at_risk')) DEFAULT 'pending',
  assigned_to uuid,

  -- Orchestration
  auto_create_tasks BOOLEAN DEFAULT true,
  escalation_rule JSONB, -- When to escalate

  created_at TIMESTAMP DEFAULT NOW(),
  updated_at TIMESTAMP DEFAULT NOW()
);

CREATE INDEX idx_obligations_contract ON contracts.contract_obligations(contract_id);
CREATE INDEX idx_obligations_due_date ON contracts.contract_obligations(due_date);
CREATE INDEX idx_obligations_status ON contracts.contract_obligations(status);

-- Obligation execution tracking
CREATE TABLE contracts.obligation_executions (
  id uuid PRIMARY KEY DEFAULT uuid_generate_v4(),
  obligation_id uuid NOT NULL REFERENCES contracts.contract_obligations(id),

  execution_date TIMESTAMP NOT NULL,
  status TEXT CHECK (status IN ('pending', 'in_progress', 'completed', 'failed')) DEFAULT 'pending',

  -- Result
  evidence JSONB, -- Proof of completion
  notes TEXT,
  executed_by uuid,

  created_at TIMESTAMP DEFAULT NOW(),
  updated_at TIMESTAMP DEFAULT NOW()
);

-- ============================================================================
-- TERMS & CONDITIONS: Structured term storage
-- ============================================================================

CREATE TABLE contracts.contract_terms (
  id uuid PRIMARY KEY DEFAULT uuid_generate_v4(),
  contract_id uuid NOT NULL REFERENCES contracts.contracts(id),

  term_type TEXT NOT NULL, -- 'payment', 'delivery', 'liability', 'warranty', etc.
  term_name TEXT NOT NULL,
  term_value JSONB NOT NULL, -- Flexible: could be {days: 30}, {percentage: 15}, {amount: 50000}, etc.

  -- Parsing metadata
  extracted_from_line TEXT, -- Original text location
  extraction_confidence DECIMAL(3,2),

  -- Impact analysis
  financial_impact JSONB, -- {type: 'revenue', amount: 10000, frequency: 'annually'}
  risk_level TEXT CHECK (risk_level IN ('low', 'medium', 'high', 'critical')),

  created_at TIMESTAMP DEFAULT NOW()
);

CREATE INDEX idx_terms_contract ON contracts.contract_terms(contract_id);
CREATE INDEX idx_terms_type ON contracts.contract_terms(term_type);

-- ============================================================================
-- REVENUE TRACKING: Rebates, bonuses, penalties
-- ============================================================================

CREATE TABLE contracts.revenue_opportunities (
  id uuid PRIMARY KEY DEFAULT uuid_generate_v4(),
  tenant_id uuid NOT NULL,
  company_id uuid NOT NULL,
  contract_id uuid NOT NULL REFERENCES contracts.contracts(id),

  opportunity_type TEXT CHECK (opportunity_type IN ('rebate', 'bonus', 'discount', 'credit', 'penalty')) NOT NULL,
  description TEXT NOT NULL,

  -- Calculation
  calculation_method TEXT, -- 'percentage', 'fixed', 'tiered', 'formula'
  calculation_formula JSONB, -- How to calculate

  -- Tracking
  estimated_amount DECIMAL(18,2),
  actual_amount DECIMAL(18,2),
  currency TEXT DEFAULT 'USD',

  -- Timing
  accrual_date DATE,
  claim_deadline DATE,
  expiration_date DATE,

  status TEXT CHECK (status IN ('potential', 'tracked', 'claimed', 'approved', 'paid', 'expired')) DEFAULT 'potential',
  claimed_on DATE,

  created_at TIMESTAMP DEFAULT NOW(),
  updated_at TIMESTAMP DEFAULT NOW()
);

CREATE INDEX idx_revenue_contract ON contracts.revenue_opportunities(contract_id);
CREATE INDEX idx_revenue_status ON contracts.revenue_opportunities(status);

-- ============================================================================
-- COUNTERPARTY INTELLIGENCE: Real-time performance tracking
-- ============================================================================

CREATE TABLE contracts.counterparty_profiles (
  id uuid PRIMARY KEY DEFAULT uuid_generate_v4(),
  tenant_id uuid NOT NULL,
  party_id uuid NOT NULL,

  party_name TEXT NOT NULL,
  party_type TEXT,

  -- Performance scores
  delivery_score DECIMAL(3,2), -- 0-100
  payment_score DECIMAL(3,2),
  quality_score DECIMAL(3,2),
  communication_score DECIMAL(3,2),

  -- Risk indicators
  financial_health TEXT CHECK (financial_health IN ('strong', 'healthy', 'at_risk', 'critical')),
  breach_history INTEGER DEFAULT 0,
  dispute_history INTEGER DEFAULT 0,

  -- Market signals
  market_stress_signal BOOLEAN DEFAULT false,
  credit_rating TEXT,
  late_payment_avg_days DECIMAL(5,2),

  last_assessment_date DATE,
  created_at TIMESTAMP DEFAULT NOW(),
  updated_at TIMESTAMP DEFAULT NOW()
);

CREATE INDEX idx_counterparty_party ON contracts.counterparty_profiles(party_id);
CREATE INDEX idx_counterparty_risk ON contracts.counterparty_profiles(financial_health);

-- ============================================================================
-- NEGOTIATION & OPTIMIZATION
-- ============================================================================

CREATE TABLE contracts.negotiation_playbooks (
  id uuid PRIMARY KEY DEFAULT uuid_generate_v4(),
  contract_id uuid NOT NULL REFERENCES contracts.contracts(id),

  playbook_version INTEGER DEFAULT 1,
  current_terms JSONB, -- Current contract terms
  proposed_terms JSONB, -- What we propose

  -- Strategy
  priority_concessions TEXT[], -- What we can give up
  must_haves TEXT[], -- Non-negotiable

  -- ROI
  estimated_roi DECIMAL(5,2), -- % improvement
  estimated_savings DECIMAL(18,2),

  status TEXT CHECK (status IN ('draft', 'active', 'accepted', 'rejected')) DEFAULT 'draft',
  created_at TIMESTAMP DEFAULT NOW()
);

-- ============================================================================
-- BREACH & DISPUTE TRACKING
-- ============================================================================

CREATE TABLE contracts.breach_events (
  id uuid PRIMARY KEY DEFAULT uuid_generate_v4(),
  contract_id uuid NOT NULL REFERENCES contracts.contracts(id),

  breach_date DATE,
  breach_type TEXT NOT NULL, -- 'payment', 'delivery', 'quality', 'compliance'
  description TEXT NOT NULL,

  -- Detection
  detected_on TIMESTAMP DEFAULT NOW(),
  detection_method TEXT, -- 'automated', 'manual', 'counterparty_reported'

  -- Response
  status TEXT CHECK (status IN ('reported', 'acknowledged', 'resolving', 'resolved', 'escalated')) DEFAULT 'reported',
  remediation_plan TEXT,
  resolved_on DATE,

  -- Evidence
  evidence_docs JSONB, -- File references

  created_at TIMESTAMP DEFAULT NOW()
);

CREATE INDEX idx_breaches_contract ON contracts.breach_events(contract_id);
CREATE INDEX idx_breaches_date ON contracts.breach_events(breach_date);

-- ============================================================================
-- AUDIT TRAIL: Complete compliance & accountability
-- ============================================================================

CREATE TABLE contracts.audit_trail (
  id uuid PRIMARY KEY DEFAULT uuid_generate_v4(),
  tenant_id uuid NOT NULL,

  entity_type TEXT NOT NULL, -- 'contract', 'obligation', 'revenue', 'amendment'
  entity_id uuid NOT NULL,

  action TEXT NOT NULL, -- 'created', 'updated', 'approved', 'claimed', 'escalated'
  old_values JSONB,
  new_values JSONB,

  performed_by uuid,
  performed_at TIMESTAMP DEFAULT NOW(),
  reason TEXT
);

CREATE INDEX idx_audit_entity ON contracts.audit_trail(entity_type, entity_id);
CREATE INDEX idx_audit_date ON contracts.audit_trail(performed_at);

-- ============================================================================
-- SEED DATA (100 realistic contracts for testing)
-- ============================================================================

INSERT INTO contracts.contracts
(tenant_id, company_id, contract_number, title, counterparty_name, counterparty_type, effective_date, end_date, renewal_date, contract_value, status, risk_score)
SELECT
  '00000000-0000-0000-0000-000000000001'::uuid,
  '00000000-0000-0000-0000-000000000002'::uuid,
  'CNT-' || LPAD(seq::TEXT, 5, '0'),
  CASE
    WHEN seq % 5 = 0 THEN 'Software License'
    WHEN seq % 5 = 1 THEN 'Supply Agreement'
    WHEN seq % 5 = 2 THEN 'Service Agreement'
    WHEN seq % 5 = 3 THEN 'Maintenance Contract'
    ELSE 'Partnership Agreement'
  END,
  'Vendor ' || seq,
  CASE WHEN seq % 2 = 0 THEN 'vendor' ELSE 'customer' END,
  CURRENT_DATE - INTERVAL '180 days' + (seq % 300 || ' days')::INTERVAL,
  CURRENT_DATE + INTERVAL '180 days' + (seq % 300 || ' days')::INTERVAL,
  CURRENT_DATE + INTERVAL '170 days' + (seq % 300 || ' days')::INTERVAL,
  ROUND(50000 + RANDOM() * 950000, 2),
  CASE WHEN seq % 10 < 3 THEN 'active' WHEN seq % 10 < 5 THEN 'pending_review' ELSE 'approved' END,
  ROUND((RANDOM() * 80)::NUMERIC, 2)
FROM generate_series(1, 100) AS seq;

GRANT SELECT, INSERT, UPDATE, DELETE ON contracts.contracts TO authenticated;
GRANT SELECT ON contracts.contracts TO anon;
