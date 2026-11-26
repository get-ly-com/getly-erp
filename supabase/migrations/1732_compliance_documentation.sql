-- Phase 6: Global Compliance Rules Engine - Compliance Documentation (1732)
-- Templates and audit logs for compliance generation and validation

CREATE TABLE supply_chain.compliance_documentation_templates (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES auth.tenants(id) ON DELETE CASCADE,
  origin_country_code text NOT NULL,
  destination_country_code text NOT NULL,
  document_type text NOT NULL CHECK (document_type IN ('RFQ', 'Invoice', 'Customs', 'Certificate', 'Health Permit', 'Environmental Permit', 'ESG Report')),
  industry_code text,
  template_name text NOT NULL,
  template_content jsonb NOT NULL,
  required_fields text[] DEFAULT '{}',
  optional_fields text[] DEFAULT '{}',
  status text NOT NULL DEFAULT 'active' CHECK (status IN ('active', 'draft', 'archived')),
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE(tenant_id, origin_country_code, destination_country_code, document_type, industry_code)
);

CREATE INDEX idx_docs_country_pair ON supply_chain.compliance_documentation_templates(origin_country_code, destination_country_code);
CREATE INDEX idx_docs_type ON supply_chain.compliance_documentation_templates(document_type);
CREATE INDEX idx_docs_tenant ON supply_chain.compliance_documentation_templates(tenant_id);

-- Compliance validation logs
CREATE TABLE supply_chain.compliance_validation_logs (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES auth.tenants(id) ON DELETE CASCADE,
  order_id uuid,
  network_id uuid REFERENCES supply_chain.networks(id) ON DELETE SET NULL,

  origin_country_code text NOT NULL,
  destination_country_code text NOT NULL,
  industry_code text NOT NULL,

  validation_status text NOT NULL CHECK (validation_status IN ('passed', 'failed', 'warning', 'pending')),
  validation_results jsonb NOT NULL,

  failed_rules text[] DEFAULT '{}',
  warnings text[] DEFAULT '{}',

  generated_documents jsonb DEFAULT '{}'::jsonb,

  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  INDEX idx_validation_order ON supply_chain.compliance_validation_logs(order_id),
  INDEX idx_validation_network ON supply_chain.compliance_validation_logs(network_id),
  INDEX idx_validation_country_pair ON supply_chain.compliance_validation_logs(origin_country_code, destination_country_code),
  INDEX idx_validation_status ON supply_chain.compliance_validation_logs(validation_status),
  INDEX idx_validation_created ON supply_chain.compliance_validation_logs(created_at)
);

-- Grant access
GRANT SELECT, INSERT, UPDATE ON supply_chain.compliance_documentation_templates TO authenticated;
GRANT SELECT, INSERT, UPDATE ON supply_chain.compliance_validation_logs TO authenticated;
