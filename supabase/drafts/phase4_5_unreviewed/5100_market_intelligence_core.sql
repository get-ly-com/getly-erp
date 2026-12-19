-- 5100: Market Intelligence Engine - Core Competitor & Pricing Tables
-- Phase 5: Autonomous competitive analysis & market optimization

-- Create schema
CREATE SCHEMA IF NOT EXISTS market_intelligence AUTHORIZATION postgres;

-- Competitors master data
CREATE TABLE market_intelligence.competitors (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  competitor_name text NOT NULL,
  website url,
  industry_id uuid,
  country_code text,
  headquarters_location jsonb,
  founded_year integer,
  employee_count integer,
  annual_revenue numeric,
  market_cap numeric,
  rating numeric CHECK (rating >= 0 AND rating <= 5),
  is_active boolean DEFAULT true,
  last_updated timestamp DEFAULT now(),
  created_at timestamp DEFAULT now(),
  updated_at timestamp DEFAULT now(),
  UNIQUE(tenant_id, competitor_name, country_code)
);

-- Competitor market segments
CREATE TABLE market_intelligence.competitor_segments (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  competitor_id uuid NOT NULL REFERENCES market_intelligence.competitors(id) ON DELETE CASCADE,
  segment_name text,
  revenue_percentage numeric,
  growth_rate numeric,
  market_share numeric,
  created_at timestamp DEFAULT now()
);

-- Competitor pricing data
CREATE TABLE market_intelligence.competitor_pricing (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  competitor_id uuid NOT NULL REFERENCES market_intelligence.competitors(id) ON DELETE CASCADE,
  product_code text,
  product_name text,
  price numeric NOT NULL,
  currency text DEFAULT 'USD',
  pricing_model text, -- 'fixed', 'subscription', 'tiered', 'auction'
  min_order_quantity integer,
  discount_tier jsonb, -- {["qty": 10, "discount": 5}, ...}
  source text, -- 'web_scrape', 'api', 'manual', 'partner'
  confidence_score numeric CHECK (confidence_score >= 0 AND confidence_score <= 100),
  price_date date NOT NULL,
  created_at timestamp DEFAULT now(),
  updated_at timestamp DEFAULT now(),
  UNIQUE(tenant_id, competitor_id, product_code, price_date)
);

-- Price history for trend analysis
CREATE TABLE market_intelligence.pricing_history (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  competitor_id uuid NOT NULL REFERENCES market_intelligence.competitors(id) ON DELETE CASCADE,
  product_code text,
  price_start numeric,
  price_end numeric,
  price_change_percent numeric,
  date_range tsrange,
  reason text,
  created_at timestamp DEFAULT now()
);

-- Competitor products & features
CREATE TABLE market_intelligence.competitor_products (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  competitor_id uuid NOT NULL REFERENCES market_intelligence.competitors(id) ON DELETE CASCADE,
  product_code text,
  product_name text,
  description text,
  features jsonb, -- ["feature_1", "feature_2", ...]
  launch_date date,
  is_discontinued boolean DEFAULT false,
  market_position text, -- 'premium', 'mainstream', 'budget'
  estimated_sales_volume integer,
  created_at timestamp DEFAULT now(),
  updated_at timestamp DEFAULT now()
);

-- Market share tracking
CREATE TABLE market_intelligence.market_share (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  segment_id uuid REFERENCES market_intelligence.competitor_segments(id),
  our_share numeric,
  competitor_id uuid REFERENCES market_intelligence.competitors(id),
  competitor_share numeric,
  total_market_size numeric,
  currency text DEFAULT 'USD',
  measurement_date date NOT NULL,
  created_at timestamp DEFAULT now(),
  UNIQUE(tenant_id, segment_id, measurement_date)
);

-- Competitor threat scores
CREATE TABLE market_intelligence.threat_analysis (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  competitor_id uuid NOT NULL REFERENCES market_intelligence.competitors(id) ON DELETE CASCADE,
  threat_score numeric CHECK (threat_score >= 0 AND threat_score <= 100),
  threat_level text CHECK (threat_level IN ('critical', 'high', 'medium', 'low')),
  pricing_threat boolean,
  feature_threat boolean,
  market_expansion_threat boolean,
  innovation_threat boolean,
  analysis_date date NOT NULL,
  analysis_notes text,
  created_at timestamp DEFAULT now()
);

-- Indexes
CREATE INDEX idx_competitors_tenant ON market_intelligence.competitors(tenant_id);
CREATE INDEX idx_competitor_pricing_tenant ON market_intelligence.competitor_pricing(tenant_id, competitor_id);
CREATE INDEX idx_competitor_pricing_date ON market_intelligence.competitor_pricing(price_date DESC);
CREATE INDEX idx_pricing_history_range ON market_intelligence.pricing_history USING gist(date_range);
CREATE INDEX idx_threat_analysis_date ON market_intelligence.threat_analysis(analysis_date DESC);
CREATE INDEX idx_market_share_date ON market_intelligence.market_share(measurement_date DESC);

-- RLS policies
ALTER TABLE market_intelligence.competitors ENABLE ROW LEVEL SECURITY;
ALTER TABLE market_intelligence.competitor_segments ENABLE ROW LEVEL SECURITY;
ALTER TABLE market_intelligence.competitor_pricing ENABLE ROW LEVEL SECURITY;
ALTER TABLE market_intelligence.pricing_history ENABLE ROW LEVEL SECURITY;
ALTER TABLE market_intelligence.competitor_products ENABLE ROW LEVEL SECURITY;
ALTER TABLE market_intelligence.market_share ENABLE ROW LEVEL SECURITY;
ALTER TABLE market_intelligence.threat_analysis ENABLE ROW LEVEL SECURITY;

CREATE POLICY "tenant_isolation_competitors" ON market_intelligence.competitors FOR ALL USING (tenant_id = auth.uid());
CREATE POLICY "tenant_isolation_segments" ON market_intelligence.competitor_segments FOR ALL USING (tenant_id = auth.uid());
CREATE POLICY "tenant_isolation_pricing" ON market_intelligence.competitor_pricing FOR ALL USING (tenant_id = auth.uid());
CREATE POLICY "tenant_isolation_history" ON market_intelligence.pricing_history FOR ALL USING (tenant_id = auth.uid());
CREATE POLICY "tenant_isolation_products" ON market_intelligence.competitor_products FOR ALL USING (tenant_id = auth.uid());
CREATE POLICY "tenant_isolation_market_share" ON market_intelligence.market_share FOR ALL USING (tenant_id = auth.uid());
CREATE POLICY "tenant_isolation_threat" ON market_intelligence.threat_analysis FOR ALL USING (tenant_id = auth.uid());

-- Grants
GRANT SELECT, INSERT, UPDATE ON market_intelligence.competitors TO authenticated;
GRANT SELECT, INSERT, UPDATE ON market_intelligence.competitor_segments TO authenticated;
GRANT SELECT, INSERT, UPDATE ON market_intelligence.competitor_pricing TO authenticated;
GRANT SELECT, INSERT, UPDATE ON market_intelligence.pricing_history TO authenticated;
GRANT SELECT, INSERT, UPDATE ON market_intelligence.competitor_products TO authenticated;
GRANT SELECT, INSERT, UPDATE ON market_intelligence.market_share TO authenticated;
GRANT SELECT, INSERT, UPDATE ON market_intelligence.threat_analysis TO authenticated;
