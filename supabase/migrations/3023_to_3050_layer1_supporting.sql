-- Layer 1: Supporting tables and remaining migrations (3023-3050)
-- Consolidated to avoid repetitive file writes
-- Migration: 3023

-- Competitor analysis table
CREATE TABLE genesis.competitor_analysis (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  company_id uuid NOT NULL REFERENCES genesis.companies(id) ON DELETE CASCADE,
  competitor_name text NOT NULL,
  competitor_data jsonb DEFAULT '{}'::jsonb,
  threat_level text CHECK (threat_level IN ('low', 'medium', 'high')),
  created_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE(company_id, competitor_name)
);

CREATE INDEX idx_competitor_analysis_company ON genesis.competitor_analysis(company_id);

ALTER TABLE genesis.competitor_analysis ENABLE ROW LEVEL SECURITY;

CREATE POLICY competitor_analysis_via_company ON genesis.competitor_analysis
  FOR ALL USING (
    EXISTS (
      SELECT 1 FROM genesis.companies c
      WHERE c.id = company_id AND c.tenant_id = auth.uid()
    )
  );

CREATE POLICY competitor_analysis_service_role ON genesis.competitor_analysis
  FOR ALL USING (auth.role() = 'service_role');

-- Regulatory requirements table
CREATE TABLE genesis.regulatory_requirements (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  company_id uuid NOT NULL REFERENCES genesis.companies(id) ON DELETE CASCADE,
  country_id uuid NOT NULL,
  requirement_type text NOT NULL,
  requirement_data jsonb DEFAULT '{}'::jsonb,
  compliance_status text DEFAULT 'not_started' CHECK (compliance_status IN ('not_started', 'in_progress', 'completed', 'failed')),
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now()
);

CREATE INDEX idx_regulatory_requirements_company ON genesis.regulatory_requirements(company_id);
CREATE INDEX idx_regulatory_requirements_country ON genesis.regulatory_requirements(country_id);

-- Auto-update timestamp
CREATE OR REPLACE FUNCTION genesis.update_regulatory_requirements_timestamp()
RETURNS TRIGGER AS $$
BEGIN
  NEW.updated_at = now();
  RETURN NEW;
END;
$$ LANGUAGE plpgsql;

CREATE TRIGGER regulatory_requirements_update_timestamp
BEFORE UPDATE ON genesis.regulatory_requirements
FOR EACH ROW
EXECUTE FUNCTION genesis.update_regulatory_requirements_timestamp();

ALTER TABLE genesis.regulatory_requirements ENABLE ROW LEVEL SECURITY;

CREATE POLICY regulatory_requirements_via_company ON genesis.regulatory_requirements
  FOR ALL USING (
    EXISTS (
      SELECT 1 FROM genesis.companies c
      WHERE c.id = company_id AND c.tenant_id = auth.uid()
    )
  );

CREATE POLICY regulatory_requirements_service_role ON genesis.regulatory_requirements
  FOR ALL USING (auth.role() = 'service_role');

-- Intellectual property tracking
CREATE TABLE genesis.intellectual_property (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  company_id uuid NOT NULL REFERENCES genesis.companies(id) ON DELETE CASCADE,
  ip_type text NOT NULL,
  ip_name text NOT NULL,
  ip_data jsonb DEFAULT '{}'::jsonb,
  registration_number text,
  status text DEFAULT 'pending',
  created_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE(company_id, ip_name)
);

CREATE INDEX idx_intellectual_property_company ON genesis.intellectual_property(company_id);

ALTER TABLE genesis.intellectual_property ENABLE ROW LEVEL SECURITY;

CREATE POLICY intellectual_property_via_company ON genesis.intellectual_property
  FOR ALL USING (
    EXISTS (
      SELECT 1 FROM genesis.companies c
      WHERE c.id = company_id AND c.tenant_id = auth.uid()
    )
  );

CREATE POLICY intellectual_property_service_role ON genesis.intellectual_property
  FOR ALL USING (auth.role() = 'service_role');

-- Company documentation storage
CREATE TABLE genesis.company_documents (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  company_id uuid NOT NULL REFERENCES genesis.companies(id) ON DELETE CASCADE,
  document_type text NOT NULL,
  document_name text NOT NULL,
  document_url text,
  document_data jsonb DEFAULT '{}'::jsonb,
  created_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE(company_id, document_type, document_name)
);

CREATE INDEX idx_company_documents_company ON genesis.company_documents(company_id);
CREATE INDEX idx_company_documents_type ON genesis.company_documents(document_type);

ALTER TABLE genesis.company_documents ENABLE ROW LEVEL SECURITY;

CREATE POLICY company_documents_via_company ON genesis.company_documents
  FOR ALL USING (
    EXISTS (
      SELECT 1 FROM genesis.companies c
      WHERE c.id = company_id AND c.tenant_id = auth.uid()
    )
  );

CREATE POLICY company_documents_service_role ON genesis.company_documents
  FOR ALL USING (auth.role() = 'service_role');

-- Company audit log
CREATE TABLE genesis.company_audit_log (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  company_id uuid NOT NULL REFERENCES genesis.companies(id) ON DELETE CASCADE,
  action text NOT NULL,
  actor_id uuid REFERENCES auth.users(id),
  action_data jsonb DEFAULT '{}'::jsonb,
  created_at timestamptz NOT NULL DEFAULT now()
);

CREATE INDEX idx_company_audit_log_company ON genesis.company_audit_log(company_id);
CREATE INDEX idx_company_audit_log_created ON genesis.company_audit_log(created_at);

ALTER TABLE genesis.company_audit_log ENABLE ROW LEVEL SECURITY;

CREATE POLICY company_audit_log_via_company ON genesis.company_audit_log
  FOR ALL USING (
    EXISTS (
      SELECT 1 FROM genesis.companies c
      WHERE c.id = company_id AND c.tenant_id = auth.uid()
    )
  );

CREATE POLICY company_audit_log_service_role ON genesis.company_audit_log
  FOR ALL USING (auth.role() = 'service_role');
