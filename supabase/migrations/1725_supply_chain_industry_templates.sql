-- Phase 5: Supply Chain Industry DNA - Industry Templates table
-- Links all 1,350 industries to their supply chain blueprints and configurations

CREATE TABLE supply_chain.industry_templates (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),

  -- Industry pack reference (from saas.industry_packs)
  industry_pack_id integer NOT NULL UNIQUE,

  -- Industry/trade code (e.g., "fashion_women_retail", "pharma_manufacturer")
  industry_code text NOT NULL UNIQUE,

  -- Industry/trade name
  industry_name text NOT NULL,

  -- Blueprint this industry uses
  blueprint_id uuid NOT NULL REFERENCES supply_chain.blueprints(id) ON DELETE RESTRICT,

  -- Customizations for this specific industry (overrides blueprint defaults)
  customizations jsonb DEFAULT '{}'::jsonb,
  -- Example: {"additional_tiers": [{"tier": 1.5, "name": "Quality Certifiers"}], "regulatory_additions": ["ISO20022"]}

  -- Industry-specific roles
  specific_roles text[] DEFAULT ARRAY[]::text[],

  -- Industry-specific certifications
  specific_certifications text[] DEFAULT ARRAY[]::text[],

  -- Industry-specific regulations by country
  country_regulations jsonb DEFAULT '{}'::jsonb,
  -- Example: {"IN": ["FSSAI"], "SA": ["MOE"], "AE": ["ESMA"]}

  -- Typical supplier count for this industry
  typical_supplier_count integer,

  -- Average contract duration (in months)
  typical_contract_duration_months integer DEFAULT 12,

  -- Payment terms commonly used in this industry (e.g., "Net 30", "Net 60")
  typical_payment_terms text DEFAULT 'Net 30',

  -- Incoterms commonly used (e.g., "FOB", "CIF", "DDP")
  typical_incoterms text[] DEFAULT ARRAY['FOB']::text[],

  -- Industry-specific documents required
  required_documents text[] DEFAULT ARRAY[]::text[],

  -- Forecast accuracy typically achieved in this industry (percentage)
  typical_forecast_accuracy_pct integer DEFAULT 75 CHECK (typical_forecast_accuracy_pct >= 0 AND typical_forecast_accuracy_pct <= 100),

  -- Average stock turn ratio for this industry
  typical_stock_turn_ratio numeric DEFAULT 4.0,

  -- Climate/environment factors for this supply chain
  climate_considerations text[] DEFAULT ARRAY[]::text[],

  -- Seasonality factors
  seasonality_patterns jsonb DEFAULT '{}'::jsonb,
  -- Example: {"peak_months": [11, 12], "low_months": [1, 2], "pattern": "retail holiday season"}

  -- Technology integrations commonly used
  common_tech_integrations text[] DEFAULT ARRAY[]::text[],

  -- Data quality baseline for this industry (1-10, where 10 is best)
  data_quality_baseline integer DEFAULT 5 CHECK (data_quality_baseline >= 1 AND data_quality_baseline <= 10),

  -- Status
  status text NOT NULL DEFAULT 'active' CHECK (status IN ('active', 'inactive', 'archived')),

  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  metadata jsonb DEFAULT '{}'::jsonb,

  UNIQUE(industry_code, blueprint_id)
);

CREATE INDEX idx_industry_templates_blueprint ON supply_chain.industry_templates(blueprint_id);
CREATE INDEX idx_industry_templates_status ON supply_chain.industry_templates(status);
CREATE INDEX idx_industry_templates_industry_pack ON supply_chain.industry_templates(industry_pack_id);

-- Trigger to update updated_at
CREATE OR REPLACE FUNCTION supply_chain.update_industry_templates_timestamp()
RETURNS TRIGGER AS $$
BEGIN
  NEW.updated_at = now();
  RETURN NEW;
END;
$$ LANGUAGE plpgsql;

CREATE TRIGGER industry_templates_update_timestamp
BEFORE UPDATE ON supply_chain.industry_templates
FOR EACH ROW
EXECUTE FUNCTION supply_chain.update_industry_templates_timestamp();

COMMENT ON TABLE supply_chain.industry_templates IS 'Maps all 1,350 industries to their supply chain blueprints with customizations';
COMMENT ON COLUMN supply_chain.industry_templates.customizations IS 'JSON: additional configuration per industry';
COMMENT ON COLUMN supply_chain.industry_templates.country_regulations IS 'JSON: regulatory requirements by country';
COMMENT ON COLUMN supply_chain.industry_templates.seasonality_patterns IS 'JSON: {peak_months, low_months, pattern}';
