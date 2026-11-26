-- TAX OS - AUTOMATED FILING & PAYMENT EXECUTION
-- Pillar 10: Self-executing compliance

CREATE TABLE tax_os.tax_filing_schedule (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES auth.users(id),
  company_id UUID NOT NULL,

  -- Filing details
  filing_type TEXT NOT NULL, -- "tax_return", "vat_return", "payroll_tax", "quarterly_return", "annual_return"
  jurisdiction TEXT,

  -- Recurrence
  filing_frequency TEXT, -- "monthly", "quarterly", "semi_annual", "annual"
  due_date_rule TEXT, -- "15th_of_month", "last_day_of_quarter", "march_31"

  -- Filing window
  reporting_period_start DATE,
  reporting_period_end DATE,
  filing_due_date DATE,
  payment_due_date DATE,

  -- Auto-filing settings
  auto_prepare BOOLEAN DEFAULT true,
  auto_review BOOLEAN DEFAULT true,
  auto_file BOOLEAN DEFAULT false, -- Requires explicit authorization
  auto_pay BOOLEAN DEFAULT false, -- Requires explicit authorization

  -- Payment details
  payment_method TEXT, -- "bank_transfer", "credit_card", "ach", "check"
  payment_account_id UUID,

  -- Status
  status TEXT DEFAULT 'scheduled', -- "scheduled", "preparation_in_progress", "review_pending", "ready_to_file", "filed", "paid"

  created_at TIMESTAMP DEFAULT now(),
  updated_at TIMESTAMP DEFAULT now()
);

-- Filing preparation (auto-generated)
CREATE TABLE tax_os.filing_preparation (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  batch_job_id UUID REFERENCES tax_os.batch_job_runs(id),

  tenant_id UUID NOT NULL REFERENCES auth.users(id),
  company_id UUID NOT NULL,

  filing_schedule_id UUID REFERENCES tax_os.tax_filing_schedule(id),

  -- What was prepared
  filing_type TEXT,
  jurisdiction TEXT,
  reporting_period DATE,

  -- Data collection
  transactions_included INTEGER,
  revenue_total NUMERIC(15,2),
  expenses_total NUMERIC(15,2),
  taxable_income NUMERIC(15,2),

  -- Calculations
  tax_liability NUMERIC(15,2),
  credits_applied NUMERIC(15,2),
  withholdings_credited NUMERIC(15,2),

  net_payment_due NUMERIC(15,2),

  -- Filing documents
  filing_document_id UUID, -- PDF/XML generated
  filing_format TEXT, -- "pdf", "xml", "csv"
  filing_format_validated BOOLEAN,

  -- Verification status
  pre_submission_checks_passed BOOLEAN,
  discrepancies_found TEXT[],

  -- Timestamps
  prepared_at TIMESTAMP,
  ready_for_submission_at TIMESTAMP,

  created_at TIMESTAMP DEFAULT now()
);

-- Filing submission history
CREATE TABLE tax_os.filing_submissions (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES auth.users(id),
  company_id UUID NOT NULL,

  filing_prep_id UUID REFERENCES tax_os.filing_preparation(id),

  -- Submission
  filing_type TEXT,
  jurisdiction TEXT,
  submitted_date TIMESTAMP,
  submitted_by TEXT, -- "user", "autonomous_agent"

  -- Submission details
  submission_reference TEXT, -- Government filing reference
  confirmation_number TEXT,

  -- Submission status
  acknowledged_by_authority BOOLEAN,
  acknowledged_date DATE,
  status TEXT DEFAULT 'submitted', -- "submitted", "acknowledged", "accepted", "rejected", "under_review"

  -- Response from authority
  authority_response TEXT,
  authority_response_date DATE,
  issues_identified TEXT[],

  -- Follow-up actions
  follow_up_required BOOLEAN,
  follow_up_deadline DATE,
  follow_up_action TEXT,

  created_at TIMESTAMP DEFAULT now()
);

-- Payment execution
CREATE TABLE tax_os.tax_payments (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES auth.users(id),
  company_id UUID NOT NULL,

  filing_submission_id UUID REFERENCES tax_os.filing_submissions(id),

  -- Payment details
  payment_type TEXT, -- "tax_payment", "estimated_tax", "penalty", "interest"
  jurisdiction TEXT,

  -- Amount
  principal_amount NUMERIC(15,2),
  penalties NUMERIC(15,2),
  interest NUMERIC(15,2),
  total_amount NUMERIC(15,2),

  -- Payment terms
  due_date DATE,
  payment_date DATE,
  payment_method TEXT,

  -- Payment status
  status TEXT DEFAULT 'scheduled', -- "scheduled", "pending", "completed", "failed", "reversed"

  -- Payment confirmation
  confirmation_number TEXT,
  payment_processor_reference TEXT,

  -- Verification
  confirmation_received_date DATE,
  funds_cleared_date DATE,

  created_at TIMESTAMP DEFAULT now()
);

-- Compliance calendar
CREATE TABLE tax_os.compliance_calendar (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES auth.users(id),
  company_id UUID NOT NULL,

  -- Event
  event_type TEXT NOT NULL, -- "filing_deadline", "payment_deadline", "audit_trigger", "regulatory_change", "renewal_deadline"
  jurisdiction TEXT,

  event_name TEXT,
  event_date DATE,
  event_time TIME,

  -- Details
  description TEXT,
  actions_required TEXT[],

  -- Notifications
  notification_days_before INTEGER[],
  reminder_sent BOOLEAN,

  -- Completion
  completed BOOLEAN,
  completed_date DATE,
  completion_notes TEXT,

  created_at TIMESTAMP DEFAULT now()
);

-- ============================================================================
-- INDEXES
-- ============================================================================

CREATE INDEX idx_filing_schedule_company ON tax_os.tax_filing_schedule(tenant_id, company_id, filing_due_date);
CREATE INDEX idx_filing_preparation_schedule ON tax_os.filing_preparation(filing_schedule_id);
CREATE INDEX idx_filing_submissions_company ON tax_os.filing_submissions(tenant_id, company_id);
CREATE INDEX idx_tax_payments_company ON tax_os.tax_payments(tenant_id, company_id, due_date);
CREATE INDEX idx_compliance_calendar_company ON tax_os.compliance_calendar(tenant_id, company_id, event_date);

-- Enable RLS
ALTER TABLE tax_os.tax_filing_schedule ENABLE ROW LEVEL SECURITY;
ALTER TABLE tax_os.filing_preparation ENABLE ROW LEVEL SECURITY;
ALTER TABLE tax_os.filing_submissions ENABLE ROW LEVEL SECURITY;
ALTER TABLE tax_os.tax_payments ENABLE ROW LEVEL SECURITY;
ALTER TABLE tax_os.compliance_calendar ENABLE ROW LEVEL SECURITY;

COMMENT ON TABLE tax_os.tax_filing_schedule IS 'Pillar 10: Automated compliance filing and payment execution';
