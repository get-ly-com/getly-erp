-- Brand assets and visual identity
-- Migration: 3007

CREATE TABLE genesis.brand_assets (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  company_id uuid NOT NULL UNIQUE REFERENCES genesis.companies(id) ON DELETE CASCADE,
  logo_url text,
  color_palette jsonb DEFAULT '{}'::jsonb,
  messaging_copy jsonb DEFAULT '{}'::jsonb,
  website_draft text,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now()
);

CREATE INDEX idx_brand_assets_company ON genesis.brand_assets(company_id);

-- Auto-update timestamp
CREATE OR REPLACE FUNCTION genesis.update_brand_assets_timestamp()
RETURNS TRIGGER AS $$
BEGIN
  NEW.updated_at = now();
  RETURN NEW;
END;
$$ LANGUAGE plpgsql;

CREATE TRIGGER brand_assets_update_timestamp
BEFORE UPDATE ON genesis.brand_assets
FOR EACH ROW
EXECUTE FUNCTION genesis.update_brand_assets_timestamp();
