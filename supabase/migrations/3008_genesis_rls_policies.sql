-- RLS policies for genesis schema
-- Migration: 3008

ALTER TABLE genesis.companies ENABLE ROW LEVEL SECURITY;
ALTER TABLE genesis.genesis_jobs ENABLE ROW LEVEL SECURITY;
ALTER TABLE genesis.market_positioning ENABLE ROW LEVEL SECURITY;
ALTER TABLE genesis.tax_entity_setup ENABLE ROW LEVEL SECURITY;
ALTER TABLE genesis.bank_accounts ENABLE ROW LEVEL SECURITY;
ALTER TABLE genesis.initial_customers ENABLE ROW LEVEL SECURITY;
ALTER TABLE genesis.legal_filing_status ENABLE ROW LEVEL SECURITY;
ALTER TABLE genesis.brand_assets ENABLE ROW LEVEL SECURITY;

-- Allow tenant_id-based access to companies
CREATE POLICY genesis_companies_tenant_access ON genesis.companies
  FOR ALL USING (tenant_id = auth.uid());

CREATE POLICY genesis_companies_service_role ON genesis.companies
  FOR ALL USING (auth.role() = 'service_role');

-- Allow access to genesis_jobs via company ownership
CREATE POLICY genesis_jobs_via_company ON genesis.genesis_jobs
  FOR ALL USING (
    EXISTS (
      SELECT 1 FROM genesis.companies c
      WHERE c.id = company_id AND c.tenant_id = auth.uid()
    )
  );

CREATE POLICY genesis_jobs_service_role ON genesis.genesis_jobs
  FOR ALL USING (auth.role() = 'service_role');

-- Market positioning access
CREATE POLICY market_positioning_via_company ON genesis.market_positioning
  FOR ALL USING (
    EXISTS (
      SELECT 1 FROM genesis.companies c
      WHERE c.id = company_id AND c.tenant_id = auth.uid()
    )
  );

CREATE POLICY market_positioning_service_role ON genesis.market_positioning
  FOR ALL USING (auth.role() = 'service_role');

-- Tax entity setup access
CREATE POLICY tax_entity_setup_via_company ON genesis.tax_entity_setup
  FOR ALL USING (
    EXISTS (
      SELECT 1 FROM genesis.companies c
      WHERE c.id = company_id AND c.tenant_id = auth.uid()
    )
  );

CREATE POLICY tax_entity_setup_service_role ON genesis.tax_entity_setup
  FOR ALL USING (auth.role() = 'service_role');

-- Bank accounts access
CREATE POLICY bank_accounts_via_company ON genesis.bank_accounts
  FOR ALL USING (
    EXISTS (
      SELECT 1 FROM genesis.companies c
      WHERE c.id = company_id AND c.tenant_id = auth.uid()
    )
  );

CREATE POLICY bank_accounts_service_role ON genesis.bank_accounts
  FOR ALL USING (auth.role() = 'service_role');

-- Initial customers access
CREATE POLICY initial_customers_via_company ON genesis.initial_customers
  FOR ALL USING (
    EXISTS (
      SELECT 1 FROM genesis.companies c
      WHERE c.id = company_id AND c.tenant_id = auth.uid()
    )
  );

CREATE POLICY initial_customers_service_role ON genesis.initial_customers
  FOR ALL USING (auth.role() = 'service_role');

-- Legal filing status access
CREATE POLICY legal_filing_status_via_company ON genesis.legal_filing_status
  FOR ALL USING (
    EXISTS (
      SELECT 1 FROM genesis.companies c
      WHERE c.id = company_id AND c.tenant_id = auth.uid()
    )
  );

CREATE POLICY legal_filing_status_service_role ON genesis.legal_filing_status
  FOR ALL USING (auth.role() = 'service_role');

-- Brand assets access
CREATE POLICY brand_assets_via_company ON genesis.brand_assets
  FOR ALL USING (
    EXISTS (
      SELECT 1 FROM genesis.companies c
      WHERE c.id = company_id AND c.tenant_id = auth.uid()
    )
  );

CREATE POLICY brand_assets_service_role ON genesis.brand_assets
  FOR ALL USING (auth.role() = 'service_role');
