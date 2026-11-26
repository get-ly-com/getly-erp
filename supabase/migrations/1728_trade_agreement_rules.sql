-- Phase 6: Global Compliance Rules Engine - Trade Agreement Rules (1728)
-- CPTPP, EU, USMCA, RCEP, AfCFTA rules

CREATE TABLE supply_chain.trade_agreement_rules (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES auth.tenants(id) ON DELETE CASCADE,
  agreement_code text NOT NULL,
  agreement_name text NOT NULL,
  member_countries text[] NOT NULL,
  origin_rule text NOT NULL,
  local_content_minimum numeric DEFAULT 0,
  tariff_preference_rate numeric DEFAULT 0,
  excluded_products text[] DEFAULT '{}',
  documentation_requirements text[] DEFAULT '{}',
  certificate_of_origin_required boolean DEFAULT true,
  certification_body text,
  advance_notice_days integer DEFAULT 0,
  rules_of_origin_detail jsonb DEFAULT '{}'::jsonb,
  effective_date date,
  status text NOT NULL DEFAULT 'active' CHECK (status IN ('active', 'draft', 'suspended')),
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE(tenant_id, agreement_code)
);

CREATE INDEX idx_trade_rules_agreement ON supply_chain.trade_agreement_rules(agreement_code);
CREATE INDEX idx_trade_rules_tenant ON supply_chain.trade_agreement_rules(tenant_id);
CREATE INDEX idx_trade_rules_status ON supply_chain.trade_agreement_rules(status);

-- Trigger to update timestamp
CREATE OR REPLACE FUNCTION supply_chain.update_trade_rules_timestamp()
RETURNS TRIGGER AS $$
BEGIN
  NEW.updated_at = now();
  RETURN NEW;
END;
$$ LANGUAGE plpgsql;

CREATE TRIGGER trade_rules_update_timestamp
BEFORE UPDATE ON supply_chain.trade_agreement_rules
FOR EACH ROW
EXECUTE FUNCTION supply_chain.update_trade_rules_timestamp();

-- Grant access
GRANT SELECT, INSERT, UPDATE ON supply_chain.trade_agreement_rules TO authenticated;
