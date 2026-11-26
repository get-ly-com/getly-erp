-- TAX OS - TRANSACTION INTEGRATION LAYER
-- Pillar 7: Embed tax into every workflow (PO, invoice, hiring, contracts)

CREATE TABLE tax_os.transaction_tax_analysis (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES auth.users(id),
  company_id UUID NOT NULL,

  -- Transaction reference
  transaction_type TEXT NOT NULL, -- "purchase_order", "invoice", "employee_hire", "contract", "shipment", "investment"
  transaction_id UUID,
  transaction_date DATE,
  transaction_amount NUMERIC(15,2),

  -- Classification
  counterparty_id UUID,
  jurisdiction_self TEXT,
  jurisdiction_counterparty TEXT,

  -- Tax analysis (run at transaction entry)
  tax_applicable BOOLEAN,
  tax_type TEXT[], -- ["vat", "withholding", "income_tax", "transfer_pricing"]

  -- Standard tax impact
  standard_tax_amount NUMERIC(15,2),
  standard_effective_rate NUMERIC(5,2),

  -- Optimized alternatives
  alternatives JSONB, -- [{
                       --   "name": "Route via IP company",
                       --   "tax_amount": 2500,
                       --   "effective_rate": 2.5,
                       --   "compliance_risk": 0.03
                       -- }, ...]

  -- Selected approach
  selected_approach TEXT,
  final_tax_amount NUMERIC(15,2),
  savings_vs_standard NUMERIC(15,2),

  -- Compliance & rules
  applicable_rules TEXT[], -- Rule references
  precedents TEXT[], -- Case law, precedent links

  -- Decision log
  decision_reasoning TEXT,
  decided_by TEXT, -- "user", "autonomous", "advisor"
  decided_at TIMESTAMP,

  -- Audit trail
  audit_documentation JSONB,
  audit_confidence NUMERIC(3,2),

  created_at TIMESTAMP DEFAULT now()
);

-- Workflow integration points
CREATE TABLE tax_os.workflow_tax_guidance (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES auth.users(id),

  workflow_stage TEXT NOT NULL, -- "po_approval", "invoice_entry", "payment_processing", "expense_claim", "hiring"

  -- Context where guidance appears
  workflow_context JSONB, -- {
                          --   "industry": "consulting",
                          --   "jurisdiction": "AE",
                          --   "transaction_type": "service_import"
                          -- }

  -- Guidance to show user
  guidance_title TEXT,
  guidance_text TEXT,
  guidance_type TEXT, -- "info", "warning", "opportunity"

  -- Action triggers
  recommended_action TEXT,
  estimated_impact NUMERIC(15,2),

  created_at TIMESTAMP DEFAULT now()
);

-- Employee hiring tax impact
CREATE TABLE tax_os.employee_tax_impact (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES auth.users(id),
  company_id UUID NOT NULL,

  -- Employee
  employee_id UUID,
  employment_date DATE,

  -- Compensation
  base_salary NUMERIC(15,2),
  benefits_total NUMERIC(15,2),
  total_compensation NUMERIC(15,2),

  -- Location impact
  work_jurisdiction TEXT,
  employment_contract_jurisdiction TEXT,

  -- Tax implications
  employer_tax_liability NUMERIC(15,2),
  withholding_tax NUMERIC(15,2),
  social_security_tax NUMERIC(15,2),

  -- Benefits tax impact
  taxable_benefits NUMERIC(15,2),
  non_taxable_benefits NUMERIC(15,2),

  -- Optimization opportunities
  stock_option_efficiency NUMERIC(5,2),
  deferred_comp_efficiency NUMERIC(5,2),

  created_at TIMESTAMP DEFAULT now()
);

-- Contract tax clause recommendations
CREATE TABLE tax_os.contract_tax_clauses (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES auth.users(id),
  company_id UUID NOT NULL,

  contract_type TEXT NOT NULL, -- "service_agreement", "supply_agreement", "licensing", "employment"
  counterparty_jurisdiction TEXT,

  -- Recommended clauses
  recommended_clauses TEXT[], -- ["withholding_responsibility", "transfer_pricing_compliance", "indemnification"]

  -- Clause templates
  clause_templates JSONB, -- {
                          --   "withholding_responsibility": "Buyer shall be responsible for all withholding taxes...",
                          --   "transfer_pricing": "Pricing complies with OECD TP guidelines..."
                          -- }

  -- Tax impact of clauses
  estimated_protection NUMERIC(15,2),
  audit_risk_reduction NUMERIC(5,2),

  created_at TIMESTAMP DEFAULT now()
);

-- ============================================================================
-- INDEXES
-- ============================================================================

CREATE INDEX idx_transaction_tax_analysis_company ON tax_os.transaction_tax_analysis(tenant_id, company_id);
CREATE INDEX idx_transaction_tax_analysis_type ON tax_os.transaction_tax_analysis(transaction_type);
CREATE INDEX idx_workflow_tax_guidance_stage ON tax_os.workflow_tax_guidance(tenant_id, workflow_stage);
CREATE INDEX idx_employee_tax_impact_company ON tax_os.employee_tax_impact(tenant_id, company_id);

-- Enable RLS
ALTER TABLE tax_os.transaction_tax_analysis ENABLE ROW LEVEL SECURITY;
ALTER TABLE tax_os.workflow_tax_guidance ENABLE ROW LEVEL SECURITY;
ALTER TABLE tax_os.employee_tax_impact ENABLE ROW LEVEL SECURITY;
ALTER TABLE tax_os.contract_tax_clauses ENABLE ROW LEVEL SECURITY;

COMMENT ON TABLE tax_os.transaction_tax_analysis IS 'Pillar 7: Real-time tax analysis at transaction entry point';
