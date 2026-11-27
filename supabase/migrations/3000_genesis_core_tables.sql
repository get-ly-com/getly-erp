-- Layer 1: Company Genesis (Migrations 3000-3050)
-- Core tables for autonomous company creation
-- Migration: 3000

CREATE SCHEMA IF NOT EXISTS genesis;

-- Main companies table
CREATE TABLE genesis.companies (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES auth.tenants(id) ON DELETE CASCADE,
  name text NOT NULL,
  slug text NOT NULL,
  legal_entity_data jsonb DEFAULT '{}'::jsonb,
  market_positioning jsonb DEFAULT '{}'::jsonb,
  country_id uuid NOT NULL,
  industry_id uuid NOT NULL,
  revenue_tracking jsonb DEFAULT '{}'::jsonb,
  status text NOT NULL DEFAULT 'pending' CHECK (status IN ('pending', 'initializing', 'active', 'suspended', 'dissolved')),
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE(tenant_id, slug)
);

CREATE INDEX idx_genesis_companies_tenant ON genesis.companies(tenant_id);
CREATE INDEX idx_genesis_companies_status ON genesis.companies(status);
CREATE INDEX idx_genesis_companies_created ON genesis.companies(created_at);
CREATE INDEX idx_genesis_companies_country ON genesis.companies(country_id);

-- Auto-update timestamp
CREATE OR REPLACE FUNCTION genesis.update_companies_timestamp()
RETURNS TRIGGER AS $$
BEGIN
  NEW.updated_at = now();
  RETURN NEW;
END;
$$ LANGUAGE plpgsql;

CREATE TRIGGER genesis_companies_update_timestamp
BEFORE UPDATE ON genesis.companies
FOR EACH ROW
EXECUTE FUNCTION genesis.update_companies_timestamp();
