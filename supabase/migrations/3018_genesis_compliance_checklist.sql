-- Genesis compliance checklist by country
-- Migration: 3018

CREATE TABLE genesis.compliance_checklist (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  company_id uuid NOT NULL REFERENCES genesis.companies(id) ON DELETE CASCADE,
  country_id uuid NOT NULL,
  checklist_items jsonb DEFAULT '[]'::jsonb,
  completion_status text DEFAULT 'not_started' CHECK (completion_status IN ('not_started', 'in_progress', 'completed', 'failed')),
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE(company_id, country_id)
);

CREATE INDEX idx_compliance_checklist_company ON genesis.compliance_checklist(company_id);
CREATE INDEX idx_compliance_checklist_country ON genesis.compliance_checklist(country_id);
CREATE INDEX idx_compliance_checklist_status ON genesis.compliance_checklist(completion_status);

-- Auto-update timestamp
CREATE OR REPLACE FUNCTION genesis.update_compliance_checklist_timestamp()
RETURNS TRIGGER AS $$
BEGIN
  NEW.updated_at = now();
  RETURN NEW;
END;
$$ LANGUAGE plpgsql;

CREATE TRIGGER compliance_checklist_update_timestamp
BEFORE UPDATE ON genesis.compliance_checklist
FOR EACH ROW
EXECUTE FUNCTION genesis.update_compliance_checklist_timestamp();

-- Enable RLS
ALTER TABLE genesis.compliance_checklist ENABLE ROW LEVEL SECURITY;

CREATE POLICY compliance_checklist_via_company ON genesis.compliance_checklist
  FOR ALL USING (
    EXISTS (
      SELECT 1 FROM genesis.companies c
      WHERE c.id = company_id AND c.tenant_id = auth.uid()
    )
  );

CREATE POLICY compliance_checklist_service_role ON genesis.compliance_checklist
  FOR ALL USING (auth.role() = 'service_role');
