-- HELP GODMODE TRACK 8: Compliance + Audit Automation (Migrations 2806-2820)
-- Real-time compliance scanning, audit readiness, pre-audit preparation

CREATE SCHEMA IF NOT EXISTS help_compliance;

-- Compliance rules repository
CREATE TABLE help_compliance.compliance_rules (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  rule_code TEXT UNIQUE NOT NULL,
  rule_name TEXT NOT NULL,

  -- Classification
  rule_type TEXT CHECK (rule_type IN ('tax', 'labor', 'audit', 'financial', 'data_privacy', 'industry_specific')),
  country_code CHAR(2) NOT NULL,
  industry_code TEXT,

  -- Jurisdiction
  jurisdiction TEXT,
  applicable_date DATE,
  expiry_date DATE,

  -- Details
  rule_description TEXT NOT NULL,
  regulatory_reference TEXT,

  -- Enforcement
  audit_frequency TEXT,
  penalty_range JSONB DEFAULT '{}',

  -- Automation
  can_be_automated BOOLEAN DEFAULT FALSE,
  automated_check_query TEXT,

  -- Update tracking
  last_updated DATE,
  status TEXT DEFAULT 'active' CHECK (status IN ('active', 'upcoming', 'deprecated', 'archived')),

  created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW(),
  updated_at TIMESTAMP WITH TIME ZONE DEFAULT NOW()
);

CREATE INDEX idx_compliance_rules_country ON help_compliance.compliance_rules(country_code);
CREATE INDEX idx_compliance_rules_industry ON help_compliance.compliance_rules(industry_code);

-- Compliance scans (daily)
CREATE TABLE help_compliance.compliance_scans (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES auth.users(id),
  company_id UUID NOT NULL,

  -- Scan details
  scan_date DATE DEFAULT CURRENT_DATE,
  scan_type TEXT CHECK (scan_type IN ('daily', 'pre_audit', 'post_implementation', 'ad_hoc')),

  -- Scope
  country_code CHAR(2) NOT NULL,
  industry_code TEXT,

  -- Scan results
  total_rules_checked INT DEFAULT 0,
  rules_passed INT DEFAULT 0,
  rules_failed INT DEFAULT 0,
  rules_warning INT DEFAULT 0,

  -- Overall readiness
  compliance_score INT CHECK (compliance_score >= 0 AND compliance_score <= 100),
  readiness_status TEXT CHECK (readiness_status IN ('audit_ready', 'minor_issues', 'major_issues', 'critical')),

  -- Findings
  findings_critical INT DEFAULT 0,
  findings_major INT DEFAULT 0,
  findings_minor INT DEFAULT 0,

  -- Automation
  issues_auto_fixed INT DEFAULT 0,
  issues_requiring_manual_fix INT DEFAULT 0,

  created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW()
);

CREATE INDEX idx_compliance_scans_tenant ON help_compliance.compliance_scans(tenant_id, scan_date DESC);
CREATE INDEX idx_compliance_scans_status ON help_compliance.compliance_scans(readiness_status);

-- Audit readiness scores (trends over time)
CREATE TABLE help_compliance.audit_readiness_scores (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES auth.users(id),
  company_id UUID NOT NULL,

  -- Scoring period
  measurement_date DATE DEFAULT CURRENT_DATE,

  -- Dimension scores
  financial_readiness INT CHECK (financial_readiness >= 0 AND financial_readiness <= 100),
  audit_trail_readiness INT CHECK (audit_trail_readiness >= 0 AND audit_trail_readiness <= 100),
  documentation_readiness INT CHECK (documentation_readiness >= 0 AND documentation_readiness <= 100),
  record_accuracy_score INT CHECK (record_accuracy_score >= 0 AND record_accuracy_score <= 100),
  compliance_adherence_score INT CHECK (compliance_adherence_score >= 0 AND compliance_adherence_score <= 100),

  -- Overall
  overall_audit_readiness INT CHECK (overall_audit_readiness >= 0 AND overall_audit_readiness <= 100),
  audit_risk_level TEXT CHECK (audit_risk_level IN ('low', 'medium', 'high')),

  -- Trending
  previous_month_score INT,
  score_trend TEXT CHECK (score_trend IN ('improving', 'stable', 'declining')),

  created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW(),
  updated_at TIMESTAMP WITH TIME ZONE DEFAULT NOW(),

  UNIQUE(tenant_id, company_id, measurement_date)
);

CREATE INDEX idx_audit_readiness_tenant ON help_compliance.audit_readiness_scores(tenant_id, measurement_date DESC);

-- Pre-audit findings
CREATE TABLE help_compliance.pre_audit_findings (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  scan_id UUID NOT NULL REFERENCES help_compliance.compliance_scans(id),
  rule_id UUID NOT NULL REFERENCES help_compliance.compliance_rules(id),
  tenant_id UUID NOT NULL REFERENCES auth.users(id),
  company_id UUID NOT NULL,

  -- Finding classification
  finding_type TEXT NOT NULL,
  finding_description TEXT NOT NULL,

  -- Severity
  severity TEXT NOT NULL CHECK (severity IN ('critical', 'major', 'minor', 'informational')),
  likelihood_of_audit_question INT CHECK (likelihood_of_audit_question >= 0 AND likelihood_of_audit_question <= 100),

  -- Root cause
  root_cause TEXT,
  affected_records INT DEFAULT 0,

  -- Remediation
  can_auto_fix BOOLEAN DEFAULT FALSE,
  recommended_fix TEXT,
  estimated_fix_time_hours DECIMAL(5,2),

  -- Evidence
  evidence_data JSONB DEFAULT '{}',
  evidence_documents TEXT[] DEFAULT '{}',

  -- Status
  status TEXT DEFAULT 'detected' CHECK (status IN ('detected', 'acknowledged', 'fixing', 'fixed', 'verified')),
  fix_date TIMESTAMP WITH TIME ZONE,
  fix_verification_date TIMESTAMP WITH TIME ZONE,

  created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW(),
  updated_at TIMESTAMP WITH TIME ZONE DEFAULT NOW()
);

CREATE INDEX idx_pre_audit_findings_scan ON help_compliance.pre_audit_findings(scan_id);
CREATE INDEX idx_pre_audit_findings_severity ON help_compliance.pre_audit_findings(severity);

-- Audit evidence preparation
CREATE TABLE help_compliance.audit_evidence (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES auth.users(id),
  company_id UUID NOT NULL,

  -- Evidence classification
  evidence_type TEXT NOT NULL CHECK (evidence_type IN (
    'financial_records', 'audit_trail', 'policy_documentation', 'approval_evidence',
    'transaction_support', 'reconciliation', 'compliance_attestation'
  )),

  -- Evidence
  evidence_name TEXT NOT NULL,
  evidence_description TEXT,

  -- Data
  evidence_content JSONB DEFAULT '{}',
  evidence_files TEXT[] DEFAULT '{}',

  -- Metadata
  period_covered DATE,
  preparation_date TIMESTAMP WITH TIME ZONE DEFAULT NOW(),
  preparer_id UUID REFERENCES auth.users(id),

  -- Audit status
  audit_reviewed BOOLEAN DEFAULT FALSE,
  audit_findings TEXT,
  auditor_notes TEXT,

  created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW()
);

-- Formal audit reports
CREATE TABLE help_compliance.audit_reports (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES auth.users(id),
  company_id UUID NOT NULL,

  -- Audit details
  audit_date DATE NOT NULL,
  audit_type TEXT,
  auditor_name TEXT,
  auditor_firm TEXT,

  -- Pre-audit readiness
  pre_audit_readiness_score INT,
  pre_audit_issues_count INT,
  pre_audit_critical_findings INT,

  -- Audit findings
  audit_findings_count INT,
  critical_findings INT DEFAULT 0,
  major_findings INT DEFAULT 0,
  minor_findings INT DEFAULT 0,

  -- Outcomes
  audit_opinion TEXT CHECK (audit_opinion IN ('unqualified', 'qualified', 'adverse', 'disclaimer')),
  audit_exceptions TEXT[] DEFAULT '{}',
  management_letters_issues TEXT[] DEFAULT '{}',

  -- Compliance
  all_requirements_met BOOLEAN,
  exceptions_noted TEXT,

  -- Report
  report_date DATE,
  report_pdf_url TEXT,

  created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW()
);

-- Compliance tracking dashboard
CREATE TABLE help_compliance.compliance_dashboard (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES auth.users(id),
  company_id UUID NOT NULL,

  -- Current status
  last_scan_date DATE,
  last_audit_date DATE,

  -- Critical issues
  critical_open_issues INT DEFAULT 0,
  major_open_issues INT DEFAULT 0,

  -- Audit readiness
  current_audit_readiness_score INT,
  audit_readiness_trend TEXT,

  -- Next audit
  next_scheduled_audit DATE,
  days_until_audit INT,
  estimated_days_preparation_needed INT,

  -- Performance
  issues_resolved_this_month INT DEFAULT 0,
  average_fix_time_days DECIMAL(5,2),

  created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW(),
  updated_at TIMESTAMP WITH TIME ZONE DEFAULT NOW(),

  UNIQUE(tenant_id, company_id)
);

-- Grants
GRANT SELECT ON help_compliance.compliance_rules TO authenticated;
GRANT SELECT, INSERT ON help_compliance.compliance_scans TO authenticated;
GRANT SELECT ON help_compliance.audit_readiness_scores TO authenticated;
GRANT SELECT ON help_compliance.pre_audit_findings TO authenticated;
GRANT SELECT ON help_compliance.audit_evidence TO authenticated;
GRANT SELECT ON help_compliance.audit_reports TO authenticated;
GRANT SELECT ON help_compliance.compliance_dashboard TO authenticated;

-- RLS Policies
ALTER TABLE help_compliance.compliance_scans ENABLE ROW LEVEL SECURITY;
CREATE POLICY "Users see own scans" ON help_compliance.compliance_scans
  FOR SELECT USING (tenant_id = auth.uid());
