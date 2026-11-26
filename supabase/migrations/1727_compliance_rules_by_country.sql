-- Phase 6: Global Compliance Rules Engine - Country Rules (1727)
-- VAT/GST rates, labor standards, environmental regulations per country

CREATE TABLE supply_chain.compliance_rules_by_country (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES auth.tenants(id) ON DELETE CASCADE,
  country_code text NOT NULL,
  country_name text NOT NULL,
  vat_rate numeric NOT NULL DEFAULT 0,
  gst_rate numeric NOT NULL DEFAULT 0,
  min_wage_usd numeric,
  max_working_hours_per_week integer DEFAULT 48,
  mandatory_benefits text[] DEFAULT '{}',
  environmental_standards text[] DEFAULT '{}',
  labor_law_references text[] DEFAULT '{}',
  certificate_requirements text[] DEFAULT '{}',
  custom_duty_rate numeric DEFAULT 0,
  anti_dumping_restrictions boolean DEFAULT false,
  quotas jsonb DEFAULT '{}'::jsonb,
  status text NOT NULL DEFAULT 'active' CHECK (status IN ('active', 'draft', 'archived')),
  last_updated_at timestamptz DEFAULT now(),
  created_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE(tenant_id, country_code)
);

CREATE INDEX idx_compliance_rules_country ON supply_chain.compliance_rules_by_country(country_code);
CREATE INDEX idx_compliance_rules_tenant ON supply_chain.compliance_rules_by_country(tenant_id);
CREATE INDEX idx_compliance_rules_status ON supply_chain.compliance_rules_by_country(status);

-- Trigger to update timestamp
CREATE OR REPLACE FUNCTION supply_chain.update_compliance_rules_timestamp()
RETURNS TRIGGER AS $$
BEGIN
  NEW.last_updated_at = now();
  RETURN NEW;
END;
$$ LANGUAGE plpgsql;

CREATE TRIGGER compliance_rules_update_timestamp
BEFORE UPDATE ON supply_chain.compliance_rules_by_country
FOR EACH ROW
EXECUTE FUNCTION supply_chain.update_compliance_rules_timestamp();

-- Grant access
GRANT SELECT, INSERT, UPDATE ON supply_chain.compliance_rules_by_country TO authenticated;
