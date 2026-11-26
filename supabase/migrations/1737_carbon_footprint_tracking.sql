-- Phase 7: ESG Transparency - Carbon Footprint Tracking

CREATE TABLE supply_chain.carbon_footprint (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES auth.tenants(id) ON DELETE CASCADE,
  product_id uuid NOT NULL REFERENCES commerce.shop_products(id) ON DELETE CASCADE,

  -- Footprint calculation
  total_carbon_kg numeric NOT NULL DEFAULT 0,
  total_carbon_tonnes numeric GENERATED ALWAYS AS (total_carbon_kg / 1000) STORED,

  -- Scope breakdown (following GHG Protocol)
  scope_1_emissions numeric DEFAULT 0, -- Direct emissions
  scope_2_emissions numeric DEFAULT 0, -- Indirect energy emissions
  scope_3_emissions numeric DEFAULT 0, -- Other indirect emissions (supply chain, logistics)

  -- Detailed breakdown by lifecycle stage
  production_stage_kg numeric DEFAULT 0,
  raw_materials_kg numeric DEFAULT 0,
  manufacturing_kg numeric DEFAULT 0,
  packaging_kg numeric DEFAULT 0,

  transportation_stage_kg numeric DEFAULT 0,
  supplier_to_manufacturer_kg numeric DEFAULT 0,
  manufacturer_to_warehouse_kg numeric DEFAULT 0,
  warehouse_to_customer_kg numeric DEFAULT 0,

  distribution_stage_kg numeric DEFAULT 0,
  use_stage_kg numeric DEFAULT 0,
  end_of_life_kg numeric DEFAULT 0,

  -- Data sources
  calculation_method text DEFAULT 'standard' CHECK (calculation_method IN ('standard', 'detailed', 'industry_average')),
  data_completeness_percent numeric CHECK (data_completeness_percent >= 0 AND data_completeness_percent <= 100),

  -- Supplier involvement
  supplier_count integer DEFAULT 0,
  suppliers_reporting integer DEFAULT 0,

  -- Certifications and verification
  verified boolean DEFAULT false,
  verification_standard text, -- ISO 14067, PAS 2050, etc.
  third_party_verified boolean DEFAULT false,

  -- Carbon offsetting
  carbon_offset_kg numeric DEFAULT 0,
  offset_projects jsonb DEFAULT '[]'::jsonb,

  -- Timestamps
  calculation_date timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  next_recalculation_date timestamptz,

  -- Attribution
  calculated_by uuid REFERENCES auth.users(id) ON DELETE SET NULL,
  verified_by uuid REFERENCES auth.users(id) ON DELETE SET NULL,

  metadata jsonb DEFAULT '{}'::jsonb
);

CREATE INDEX idx_carbon_tenant ON supply_chain.carbon_footprint(tenant_id);
CREATE INDEX idx_carbon_product ON supply_chain.carbon_footprint(product_id);
CREATE INDEX idx_carbon_total ON supply_chain.carbon_footprint(total_carbon_kg);
CREATE INDEX idx_carbon_verified ON supply_chain.carbon_footprint(verified);
CREATE INDEX idx_carbon_date ON supply_chain.carbon_footprint(calculation_date DESC);

-- Carbon reduction targets table
CREATE TABLE supply_chain.carbon_reduction_targets (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES auth.tenants(id) ON DELETE CASCADE,
  supplier_id uuid NOT NULL REFERENCES crm.companies(id) ON DELETE CASCADE,

  -- Target details
  baseline_year integer NOT NULL,
  baseline_carbon_tonnes numeric NOT NULL,

  target_year integer NOT NULL,
  target_carbon_tonnes numeric NOT NULL,
  reduction_percent numeric GENERATED ALWAYS AS (
    ((baseline_carbon_tonnes - target_carbon_tonnes) / baseline_carbon_tonnes * 100)
  ) STORED,

  -- Tracking
  achieved_carbon_tonnes numeric,
  current_progress_percent numeric,

  -- Science-based targets
  sbti_aligned boolean DEFAULT false,
  sbti_category text, -- Net zero, 1.5C, etc.

  status text NOT NULL DEFAULT 'active' CHECK (status IN ('active', 'paused', 'achieved', 'missed')),

  -- Notes
  strategy_description text,
  initiatives jsonb DEFAULT '[]'::jsonb,

  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),

  metadata jsonb DEFAULT '{}'::jsonb
);

CREATE INDEX idx_reduction_targets_tenant ON supply_chain.carbon_reduction_targets(tenant_id);
CREATE INDEX idx_reduction_targets_supplier ON supply_chain.carbon_reduction_targets(supplier_id);
CREATE INDEX idx_reduction_targets_status ON supply_chain.carbon_reduction_targets(status);
CREATE INDEX idx_reduction_targets_sbti ON supply_chain.carbon_reduction_targets(sbti_aligned);

-- Trigger to update updated_at
CREATE OR REPLACE FUNCTION supply_chain.update_carbon_footprint_timestamp()
RETURNS TRIGGER AS $$
BEGIN
  NEW.updated_at = now();
  RETURN NEW;
END;
$$ LANGUAGE plpgsql;

CREATE TRIGGER carbon_footprint_update_timestamp
BEFORE UPDATE ON supply_chain.carbon_footprint
FOR EACH ROW
EXECUTE FUNCTION supply_chain.update_carbon_footprint_timestamp();

CREATE OR REPLACE FUNCTION supply_chain.update_carbon_targets_timestamp()
RETURNS TRIGGER AS $$
BEGIN
  NEW.updated_at = now();
  RETURN NEW;
END;
$$ LANGUAGE plpgsql;

CREATE TRIGGER carbon_targets_update_timestamp
BEFORE UPDATE ON supply_chain.carbon_reduction_targets
FOR EACH ROW
EXECUTE FUNCTION supply_chain.update_carbon_targets_timestamp();
