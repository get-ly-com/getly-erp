-- Layer 10: Autonomous IP Generation - Patent Filings and IP Management

CREATE SCHEMA IF NOT EXISTS ip_generation;

-- Patent Filings
CREATE TABLE ip_generation.patent_filings (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  company_id UUID NOT NULL,
  tenant_id UUID NOT NULL,
  filing_country_array TEXT[] NOT NULL DEFAULT ARRAY[]::TEXT[],
  patent_name TEXT NOT NULL,
  invention_description TEXT,
  invention_category TEXT,
  filing_status TEXT NOT NULL CHECK (filing_status IN ('drafted', 'filed', 'approved', 'rejected')) DEFAULT 'drafted',
  approval_date TIMESTAMP,
  patent_id_per_country JSONB DEFAULT '{}'::jsonb,
  filing_fee_total NUMERIC(18,8) DEFAULT 0.0,
  revenue_generated_total NUMERIC(18,8) DEFAULT 0.0,
  created_at TIMESTAMP DEFAULT now(),
  updated_at TIMESTAMP DEFAULT now()
);

-- Invention Logs
CREATE TABLE ip_generation.invention_logs (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  company_id UUID NOT NULL,
  invention_date TIMESTAMP NOT NULL DEFAULT now(),
  invention_name TEXT NOT NULL,
  invention_data JSONB NOT NULL DEFAULT '{}'::jsonb,
  ai_confidence_score NUMERIC(3,2) NOT NULL CHECK (ai_confidence_score >= 0 AND ai_confidence_score <= 1),
  potential_market_size NUMERIC(18,8),
  potential_revenue_per_licensee NUMERIC(18,8),
  created_at TIMESTAMP DEFAULT now()
);

-- Invention Analysis
CREATE TABLE ip_generation.invention_analysis (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  invention_id UUID NOT NULL REFERENCES ip_generation.invention_logs(id) ON DELETE CASCADE,
  market_analysis JSONB NOT NULL DEFAULT '{}'::jsonb,
  competitive_landscape TEXT,
  licensing_potential_score NUMERIC(5,2) CHECK (licensing_potential_score >= 0 AND licensing_potential_score <= 100),
  royalty_potential_annual NUMERIC(18,8),
  analysis_timestamp TIMESTAMP DEFAULT now(),
  created_at TIMESTAMP DEFAULT now()
);

-- Licensing Agreements
CREATE TABLE ip_generation.licensing_agreements (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  patent_id UUID NOT NULL REFERENCES ip_generation.patent_filings(id) ON DELETE CASCADE,
  licensee_company_id UUID NOT NULL,
  annual_royalty_rate_percentage NUMERIC(5,2) NOT NULL,
  minimum_royalty_annual NUMERIC(18,8),
  payment_schedule TEXT NOT NULL CHECK (payment_schedule IN ('monthly', 'quarterly', 'annual')),
  agreement_start_date TIMESTAMP NOT NULL,
  agreement_end_date TIMESTAMP NOT NULL,
  agreement_status TEXT NOT NULL CHECK (agreement_status IN ('active', 'expired', 'terminated')) DEFAULT 'active',
  total_royalties_paid NUMERIC(18,8) DEFAULT 0.0,
  created_at TIMESTAMP DEFAULT now(),
  updated_at TIMESTAMP DEFAULT now()
);

-- Royalty Tracking
CREATE TABLE ip_generation.royalty_tracking (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  patent_id UUID NOT NULL REFERENCES ip_generation.patent_filings(id) ON DELETE CASCADE,
  licensee_id UUID NOT NULL,
  billing_period TEXT NOT NULL,
  royalty_earned NUMERIC(18,8) NOT NULL,
  payment_received BOOLEAN DEFAULT false,
  payment_date TIMESTAMP,
  payment_hash TEXT UNIQUE,
  revenue_recognized_date TIMESTAMP,
  created_at TIMESTAMP DEFAULT now(),
  updated_at TIMESTAMP DEFAULT now()
);

-- Patent Portfolio Analysis
CREATE TABLE ip_generation.patent_portfolio_analysis (
  company_id UUID PRIMARY KEY,
  total_patents_filed INTEGER DEFAULT 0,
  total_patents_approved INTEGER DEFAULT 0,
  total_active_licenses INTEGER DEFAULT 0,
  annual_royalty_revenue NUMERIC(18,8) DEFAULT 0.0,
  avg_patent_lifecycle_months INTEGER,
  portfolio_value_estimated NUMERIC(18,8) DEFAULT 0.0,
  created_at TIMESTAMP DEFAULT now(),
  updated_at TIMESTAMP DEFAULT now()
);

-- Patent Cross-Licensing
CREATE TABLE ip_generation.patent_cross_licensing (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  patent_id_1 UUID NOT NULL,
  patent_id_2 UUID NOT NULL,
  company_id_1 UUID NOT NULL,
  company_id_2 UUID NOT NULL,
  cross_license_agreement JSONB NOT NULL DEFAULT '{}'::jsonb,
  agreement_value NUMERIC(18,8),
  agreement_date TIMESTAMP NOT NULL,
  agreement_status TEXT DEFAULT 'active',
  created_at TIMESTAMP DEFAULT now(),
  updated_at TIMESTAMP DEFAULT now()
);

-- Create indexes for performance
CREATE INDEX idx_patent_filings_company ON ip_generation.patent_filings(company_id);
CREATE INDEX idx_patent_filings_tenant ON ip_generation.patent_filings(tenant_id);
CREATE INDEX idx_patent_filings_status ON ip_generation.patent_filings(filing_status);
CREATE INDEX idx_patent_filings_category ON ip_generation.patent_filings(invention_category);
CREATE INDEX idx_patent_filings_created_at ON ip_generation.patent_filings(created_at DESC);

CREATE INDEX idx_invention_logs_company ON ip_generation.invention_logs(company_id);
CREATE INDEX idx_invention_logs_date ON ip_generation.invention_logs(invention_date DESC);
CREATE INDEX idx_invention_logs_confidence ON ip_generation.invention_logs(ai_confidence_score DESC);

CREATE INDEX idx_invention_analysis_invention ON ip_generation.invention_analysis(invention_id);
CREATE INDEX idx_invention_analysis_licensing_potential ON ip_generation.invention_analysis(licensing_potential_score DESC);

CREATE INDEX idx_licensing_agreements_patent ON ip_generation.licensing_agreements(patent_id);
CREATE INDEX idx_licensing_agreements_licensee ON ip_generation.licensing_agreements(licensee_company_id);
CREATE INDEX idx_licensing_agreements_status ON ip_generation.licensing_agreements(agreement_status);
CREATE INDEX idx_licensing_agreements_dates ON ip_generation.licensing_agreements(agreement_start_date, agreement_end_date);

CREATE INDEX idx_royalty_tracking_patent ON ip_generation.royalty_tracking(patent_id);
CREATE INDEX idx_royalty_tracking_licensee ON ip_generation.royalty_tracking(licensee_id);
CREATE INDEX idx_royalty_tracking_period ON ip_generation.royalty_tracking(billing_period);
CREATE INDEX idx_royalty_tracking_payment_received ON ip_generation.royalty_tracking(payment_received);

CREATE INDEX idx_patent_portfolio_analysis_created ON ip_generation.patent_portfolio_analysis(created_at DESC);

CREATE INDEX idx_patent_cross_licensing_patents ON ip_generation.patent_cross_licensing(patent_id_1, patent_id_2);
CREATE INDEX idx_patent_cross_licensing_companies ON ip_generation.patent_cross_licensing(company_id_1, company_id_2);

-- Enable RLS
ALTER TABLE ip_generation.patent_filings ENABLE ROW LEVEL SECURITY;
ALTER TABLE ip_generation.invention_logs ENABLE ROW LEVEL SECURITY;
ALTER TABLE ip_generation.invention_analysis ENABLE ROW LEVEL SECURITY;
ALTER TABLE ip_generation.licensing_agreements ENABLE ROW LEVEL SECURITY;
ALTER TABLE ip_generation.royalty_tracking ENABLE ROW LEVEL SECURITY;
ALTER TABLE ip_generation.patent_portfolio_analysis ENABLE ROW LEVEL SECURITY;
ALTER TABLE ip_generation.patent_cross_licensing ENABLE ROW LEVEL SECURITY;

-- RLS Policies
CREATE POLICY patent_filings_read_policy ON ip_generation.patent_filings
  FOR SELECT USING (
    company_id = current_setting('app.current_company_id', true)::uuid OR
    current_setting('app.user_role') = 'admin'
  );

CREATE POLICY patent_filings_write_policy ON ip_generation.patent_filings
  FOR INSERT, UPDATE USING (company_id = current_setting('app.current_company_id', true)::uuid);

CREATE POLICY invention_logs_policy ON ip_generation.invention_logs
  FOR SELECT USING (
    company_id = current_setting('app.current_company_id', true)::uuid OR
    current_setting('app.user_role') = 'admin'
  );

CREATE POLICY invention_analysis_read_policy ON ip_generation.invention_analysis
  FOR SELECT USING (true);

CREATE POLICY licensing_agreements_read_policy ON ip_generation.licensing_agreements
  FOR SELECT USING (
    patent_id IN (
      SELECT id FROM ip_generation.patent_filings
      WHERE company_id = current_setting('app.current_company_id', true)::uuid
    ) OR licensee_company_id = current_setting('app.current_company_id', true)::uuid
  );

CREATE POLICY royalty_tracking_read_policy ON ip_generation.royalty_tracking
  FOR SELECT USING (
    patent_id IN (
      SELECT id FROM ip_generation.patent_filings
      WHERE company_id = current_setting('app.current_company_id', true)::uuid
    ) OR licensee_id = current_setting('app.current_company_id', true)::uuid
  );

CREATE POLICY portfolio_analysis_read_policy ON ip_generation.patent_portfolio_analysis
  FOR SELECT USING (
    company_id = current_setting('app.current_company_id', true)::uuid OR
    current_setting('app.user_role') = 'admin'
  );

CREATE POLICY cross_licensing_read_policy ON ip_generation.patent_cross_licensing
  FOR SELECT USING (
    company_id_1 = current_setting('app.current_company_id', true)::uuid OR
    company_id_2 = current_setting('app.current_company_id', true)::uuid OR
    current_setting('app.user_role') = 'admin'
  );
