-- Phase 6: Global Compliance Rules Engine - Tariff Schedules (1729)
-- HS codes, tariff rates, and special duties per country pair

CREATE TABLE supply_chain.tariff_schedules (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES auth.tenants(id) ON DELETE CASCADE,
  origin_country_code text NOT NULL,
  destination_country_code text NOT NULL,
  hs_code text NOT NULL,
  product_description text NOT NULL,
  general_tariff_rate numeric NOT NULL DEFAULT 0,
  mfn_tariff_rate numeric DEFAULT 0,
  anti_dumping_duty numeric DEFAULT 0,
  countervailing_duty numeric DEFAULT 0,
  safeguard_duty numeric DEFAULT 0,
  preferential_rate numeric DEFAULT 0,
  agreement_eligible text[],
  additional_taxes jsonb DEFAULT '{}'::jsonb,
  prohibited boolean DEFAULT false,
  restricted_conditions text,
  documentation_required text[] DEFAULT '{}',
  effective_from date,
  effective_to date,
  status text NOT NULL DEFAULT 'active' CHECK (status IN ('active', 'draft', 'archived')),
  last_updated_at timestamptz DEFAULT now(),
  created_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE(tenant_id, origin_country_code, destination_country_code, hs_code)
);

CREATE INDEX idx_tariff_country_pair ON supply_chain.tariff_schedules(origin_country_code, destination_country_code);
CREATE INDEX idx_tariff_hs_code ON supply_chain.tariff_schedules(hs_code);
CREATE INDEX idx_tariff_tenant ON supply_chain.tariff_schedules(tenant_id);
CREATE INDEX idx_tariff_effective ON supply_chain.tariff_schedules(effective_from, effective_to);

-- Trigger to update timestamp
CREATE OR REPLACE FUNCTION supply_chain.update_tariff_timestamp()
RETURNS TRIGGER AS $$
BEGIN
  NEW.last_updated_at = now();
  RETURN NEW;
END;
$$ LANGUAGE plpgsql;

CREATE TRIGGER tariff_update_timestamp
BEFORE UPDATE ON supply_chain.tariff_schedules
FOR EACH ROW
EXECUTE FUNCTION supply_chain.update_tariff_timestamp();

-- Grant access
GRANT SELECT, INSERT, UPDATE ON supply_chain.tariff_schedules TO authenticated;
