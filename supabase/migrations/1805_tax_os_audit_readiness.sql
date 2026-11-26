-- TAX OS - AUDIT READINESS & CONTINUOUS COMPLIANCE PROOF
-- Pillar 6: Every decision documented, audit-ready always

CREATE TABLE tax_os.audit_documentation (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES auth.users(id),
  company_id UUID NOT NULL,

  -- What it documents
  documentation_type TEXT NOT NULL, -- "transaction_decision", "deduction_justification", "transfer_pricing", "entity_structure", "exemption_claim"
  referenced_transaction_id UUID,
  referenced_strategy_id UUID,

  -- The decision
  decision_made TEXT,
  decision_date DATE,
  decided_by TEXT, -- "user", "autonomous", "advisor"

  -- Reasoning
  legal_basis TEXT[], -- Tax code references
  applicable_rules TEXT[],
  precedents JSONB, -- {
                     --   "case_1": "ABC vs IRS (2020)",
                     --   "case_2": "XYZ vs Revenue (2019)"
                     -- }

  -- Alternative approaches considered
  alternatives_considered TEXT[],
  why_alternative_rejected TEXT,

  -- Supporting documentation
  supporting_documents TEXT[], -- File paths/document IDs
  expert_opinion_reference UUID, -- Link to advisor guidance

  -- Audit confidence
  audit_confidence_percent NUMERIC(5,2),
  audit_risk_areas TEXT[], -- Any weak points
  mitigation_steps TEXT[], -- How to defend if challenged

  -- Approval chain
  user_approval_date DATE,
  legal_review_date DATE,
  legal_reviewer_id UUID,

  created_at TIMESTAMP DEFAULT now()
);

-- Audit defense package (pre-built for each potential issue)
CREATE TABLE tax_os.audit_defense_packages (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES auth.users(id),
  company_id UUID NOT NULL,

  -- Issue identified
  potential_audit_area TEXT, -- "transfer_pricing", "deduction_timing", "entity_classification"
  audit_probability NUMERIC(5,2),
  audit_severity TEXT,

  -- The defense
  defense_strategy TEXT,
  supporting_evidence TEXT[], -- Document list
  expert_references TEXT[],
  applicable_precedents JSONB,

  -- Risk assessment
  win_probability NUMERIC(5,2),
  potential_adjustment NUMERIC(15,2),
  penalty_risk_percent NUMERIC(5,2),

  -- Preparation status
  fully_prepared BOOLEAN,
  preparation_checklist TEXT[],

  updated_at TIMESTAMP DEFAULT now(),
  created_at TIMESTAMP DEFAULT now()
);

-- Deviation tracking (when you don't follow standard rule)
CREATE TABLE tax_os.compliance_deviations (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES auth.users(id),
  company_id UUID NOT NULL,

  deviation_type TEXT NOT NULL, -- "structure_non_standard", "timing_unusual", "deduction_aggressive", "transfer_pricing_adjustment"

  -- What you did vs standard
  standard_approach TEXT,
  actual_approach TEXT,
  deviation_reason TEXT,

  -- Justification
  legal_authority TEXT, -- Tax code section allowing deviation
  business_purpose TEXT,
  substance_over_form_support TEXT,

  -- Risk
  audit_exposure_percent NUMERIC(5,2),
  penalty_risk_percent NUMERIC(5,2),

  -- Documentation
  documentation_complete BOOLEAN,
  documentation_quality_score NUMERIC(3,2),

  created_at TIMESTAMP DEFAULT now()
);

-- Continuous compliance monitoring (real-time audit status)
CREATE TABLE tax_os.real_time_audit_status (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES auth.users(id),
  company_id UUID NOT NULL,

  -- Overall status
  audit_readiness_score NUMERIC(3,2), -- 0.00-1.00

  -- By category
  documentation_completeness NUMERIC(3,2),
  evidence_strength NUMERIC(3,2),
  legal_defensibility NUMERIC(3,2),

  -- Areas of concern
  weak_areas TEXT[],
  high_risk_transactions INTEGER,

  -- If audited today
  estimated_adjustments NUMERIC(15,2),
  estimated_penalties NUMERIC(15,2),
  audit_outcome_probability JSONB, -- {
                                    --   "win": 0.65,
                                    --   "settlement": 0.25,
                                    --   "loss": 0.10
                                    -- }

  -- Improvement recommendations
  next_steps TEXT[],
  priority_fixes TEXT[],

  updated_at TIMESTAMP DEFAULT now()
);

-- Filing & reporting verification
CREATE TABLE tax_os.filing_verification (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES auth.users(id),
  company_id UUID NOT NULL,

  filing_type TEXT NOT NULL, -- "tax_return", "vat_return", "payroll_tax", "quarterly_filing"
  jurisdiction TEXT,
  filing_period DATE,

  -- Verification status
  ready_to_file BOOLEAN,
  verification_status TEXT, -- "not_started", "in_progress", "verified", "issues_found"

  -- Data sources verification
  data_sources_checked BOOLEAN,
  data_reconciliation_complete BOOLEAN,

  -- Calculations verified
  calculations_verified BOOLEAN,
  calculation_errors_found INTEGER,

  -- Accuracy checks
  revenue_variance_percent NUMERIC(5,2),
  deduction_variance_percent NUMERIC(5,2),

  -- Issues found
  issues_found TEXT[],
  issue_severity TEXT[],

  -- Sign-off
  verified_by TEXT,
  verified_date DATE,

  created_at TIMESTAMP DEFAULT now()
);

-- ============================================================================
-- INDEXES
-- ============================================================================

CREATE INDEX idx_audit_documentation_company ON tax_os.audit_documentation(tenant_id, company_id);
CREATE INDEX idx_audit_defense_packages_company ON tax_os.audit_defense_packages(tenant_id, company_id);
CREATE INDEX idx_compliance_deviations_company ON tax_os.compliance_deviations(tenant_id, company_id);
CREATE INDEX idx_real_time_audit_status_company ON tax_os.real_time_audit_status(tenant_id, company_id);
CREATE INDEX idx_filing_verification_company ON tax_os.filing_verification(tenant_id, company_id, filing_period);

-- Enable RLS
ALTER TABLE tax_os.audit_documentation ENABLE ROW LEVEL SECURITY;
ALTER TABLE tax_os.audit_defense_packages ENABLE ROW LEVEL SECURITY;
ALTER TABLE tax_os.compliance_deviations ENABLE ROW LEVEL SECURITY;
ALTER TABLE tax_os.real_time_audit_status ENABLE ROW LEVEL SECURITY;
ALTER TABLE tax_os.filing_verification ENABLE ROW LEVEL SECURITY;

COMMENT ON TABLE tax_os.audit_documentation IS 'Pillar 6: Continuous audit-readiness, every decision documented and defensible';
