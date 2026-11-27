-- RLS policies for equity schema
-- Migration: 3108

ALTER TABLE equity.ownership_stakes ENABLE ROW LEVEL SECURITY;

CREATE POLICY ownership_stakes_via_company ON equity.ownership_stakes
  FOR ALL USING (
    EXISTS (
      SELECT 1 FROM genesis.companies c
      WHERE c.id = company_id AND c.tenant_id = auth.uid()
    )
  );

CREATE POLICY ownership_stakes_service_role ON equity.ownership_stakes
  FOR ALL USING (auth.role() = 'service_role');
