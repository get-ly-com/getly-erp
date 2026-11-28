-- Migration 1666: NL Automation Descriptions and Parsing
-- Core tables for natural language automation: descriptions, parsed workflows, metadata

CREATE SCHEMA IF NOT EXISTS automation;

-- Enum types for automation workflow states
CREATE TYPE automation.workflow_status AS ENUM (
  'draft',
  'testing',
  'approved',
  'active',
  'paused',
  'archived'
);

CREATE TYPE automation.trigger_event_type AS ENUM (
  'invoice_status_changed',
  'invoice_created',
  'invoice_overdue',
  'payment_received',
  'daily_check',
  'weekly_check',
  'monthly_check',
  'manual_trigger',
  'custom_webhook'
);

-- NL Automation Descriptions: user's plain-English automation request
CREATE TABLE automation.nl_automation_descriptions (
  id BIGSERIAL PRIMARY KEY,
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  created_by UUID NOT NULL REFERENCES auth.users(id) ON DELETE RESTRICT,

  -- Plain English description from user
  description_text TEXT NOT NULL,

  -- Parsed workflow structure (JSON)
  parsed_workflow_json JSONB NOT NULL DEFAULT '{}'::jsonb,

  -- Parsing confidence and metadata
  parsing_confidence NUMERIC(3,2) DEFAULT 0.0 CHECK (parsing_confidence >= 0 AND parsing_confidence <= 1),
  parsing_model TEXT DEFAULT 'haiku-4.5',
  parsing_errors TEXT[],

  -- Status tracking
  status automation.workflow_status DEFAULT 'draft',

  -- Approval tracking
  approved_by UUID REFERENCES auth.users(id),
  approved_at TIMESTAMP,
  approval_notes TEXT,

  -- Versioning
  version_num INT NOT NULL DEFAULT 1,
  previous_version_id BIGINT REFERENCES automation.nl_automation_descriptions(id),

  created_at TIMESTAMP DEFAULT now(),
  updated_at TIMESTAMP DEFAULT now(),

  CONSTRAINT description_not_empty CHECK (LENGTH(TRIM(description_text)) > 0)
);

CREATE INDEX idx_nl_descriptions_tenant_created ON automation.nl_automation_descriptions(tenant_id, created_at DESC);
CREATE INDEX idx_nl_descriptions_status ON automation.nl_automation_descriptions(tenant_id, status);
CREATE INDEX idx_nl_descriptions_created_by ON automation.nl_automation_descriptions(created_by);

-- Enable RLS
ALTER TABLE automation.nl_automation_descriptions ENABLE ROW LEVEL SECURITY;

-- Policies: users can only see their own tenant's descriptions
CREATE POLICY "nl_descriptions_tenant_isolation" ON automation.nl_automation_descriptions
  FOR ALL USING (tenant_id = auth.jwt() ->> 'tenant_id'::text OR auth.jwt() ->> 'role'::text = 'admin');

CREATE POLICY "nl_descriptions_insert" ON automation.nl_automation_descriptions
  FOR INSERT WITH CHECK (
    tenant_id = auth.jwt() ->> 'tenant_id'::text
    AND created_by = auth.uid()
  );

-- Grant permissions
GRANT SELECT, INSERT, UPDATE ON automation.nl_automation_descriptions TO authenticated;
GRANT USAGE ON SCHEMA automation TO authenticated;

-- Audit function for NL descriptions
CREATE OR REPLACE FUNCTION automation.audit_nl_description_change()
RETURNS TRIGGER AS $$
BEGIN
  IF TG_OP = 'UPDATE' AND (NEW.parsed_workflow_json != OLD.parsed_workflow_json OR NEW.status != OLD.status) THEN
    NEW.updated_at = now();
  END IF;
  RETURN NEW;
END;
$$ LANGUAGE plpgsql;

CREATE TRIGGER trigger_audit_nl_description_change
  BEFORE UPDATE ON automation.nl_automation_descriptions
  FOR EACH ROW
  EXECUTE FUNCTION automation.audit_nl_description_change();

-- Comment on table
COMMENT ON TABLE automation.nl_automation_descriptions IS 'User''s plain-English automation request and parsed workflow structure. Tracks parsing confidence and approval status.';
COMMENT ON COLUMN automation.nl_automation_descriptions.parsed_workflow_json IS 'JSON structure: {trigger, condition, actions, delays, approval_required}';
COMMENT ON COLUMN automation.nl_automation_descriptions.parsing_confidence IS 'AI parsing confidence 0.0-1.0; < 0.9 may require human clarification';
