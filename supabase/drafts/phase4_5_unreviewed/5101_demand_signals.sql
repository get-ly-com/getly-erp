-- 5101: Market Intelligence Engine - Demand Signal Detection & Trends
-- Real-time demand indicators from multiple sources

-- Demand signals table
CREATE TABLE market_intelligence.demand_signals (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  product_code text,
  signal_type text CHECK (signal_type IN ('search', 'social', 'inventory', 'reviews', 'orders')),
  signal_strength numeric CHECK (signal_strength >= 0 AND signal_strength <= 100),
  change_percent numeric,
  source text, -- 'google_trends', 'twitter', 'tiktok', 'instagram', 'inventory_data', 'review_sentiment'
  source_volume integer,
  signal_date date NOT NULL,
  created_at timestamp DEFAULT now(),
  UNIQUE(tenant_id, product_code, signal_type, source, signal_date)
);

-- Search trends data
CREATE TABLE market_intelligence.search_trends (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  search_term text,
  search_volume integer,
  search_growth_percent numeric,
  related_queries jsonb, -- ["query_1", "query_2", ...]
  geographic_data jsonb, -- {"country": "US", "city": "NYC", "volume": 1000}
  interest_over_time jsonb, -- {"date": "2024-12", "value": 85}
  trend_date date NOT NULL,
  created_at timestamp DEFAULT now(),
  UNIQUE(tenant_id, search_term, trend_date)
);

-- Social media mentions
CREATE TABLE market_intelligence.social_mentions (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  product_code text,
  mention_text text,
  platform text CHECK (platform IN ('twitter', 'instagram', 'tiktok', 'linkedin', 'reddit', 'facebook')),
  mention_count integer,
  sentiment_score numeric CHECK (sentiment_score >= -1 AND sentiment_score <= 1), -- -1: negative, 0: neutral, 1: positive
  engagement_rate numeric,
  influencer_mentions integer,
  mention_date date NOT NULL,
  source_url text,
  created_at timestamp DEFAULT now(),
  UNIQUE(tenant_id, product_code, platform, mention_date)
);

-- Inventory velocity tracking
CREATE TABLE market_intelligence.inventory_velocity (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  competitor_id uuid REFERENCES market_intelligence.competitors(id),
  product_code text,
  inventory_units integer,
  velocity_rank integer, -- 1-100 scale
  days_to_zero_estimate integer,
  restocking_frequency text,
  out_of_stock_incidents integer,
  velocity_date date NOT NULL,
  created_at timestamp DEFAULT now(),
  UNIQUE(tenant_id, competitor_id, product_code, velocity_date)
);

-- Review sentiment analysis
CREATE TABLE market_intelligence.review_sentiment (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  competitor_id uuid REFERENCES market_intelligence.competitors(id),
  product_code text,
  avg_rating numeric CHECK (avg_rating >= 0 AND avg_rating <= 5),
  review_count integer,
  positive_percent numeric,
  negative_percent numeric,
  neutral_percent numeric,
  sentiment_topics jsonb, -- ["quality", "price", "shipping"]
  review_date date NOT NULL,
  created_at timestamp DEFAULT now(),
  UNIQUE(tenant_id, competitor_id, product_code, review_date)
);

-- Trending products
CREATE TABLE market_intelligence.trending_products (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  product_code text,
  product_name text,
  trend_score numeric CHECK (trend_score >= 0 AND trend_score <= 100),
  trend_direction text CHECK (trend_direction IN ('rising', 'stable', 'declining')),
  growth_rate_30d numeric,
  growth_rate_90d numeric,
  peak_date date,
  predicted_peak date,
  seasonality_index numeric,
  trend_date date NOT NULL,
  created_at timestamp DEFAULT now(),
  UNIQUE(tenant_id, product_code, trend_date)
);

-- Demand forecast
CREATE TABLE market_intelligence.demand_forecast (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  product_code text,
  forecast_period text CHECK (forecast_period IN ('1_week', '2_weeks', '1_month', '3_months', '6_months')),
  forecasted_volume integer,
  confidence_interval_low integer,
  confidence_interval_high integer,
  confidence_level numeric CHECK (confidence_level >= 0 AND confidence_level <= 100),
  forecast_basis jsonb, -- {"signals": ["search", "inventory", "social"], "model": "ml_v2"}
  forecast_date date NOT NULL,
  created_at timestamp DEFAULT now(),
  UNIQUE(tenant_id, product_code, forecast_period, forecast_date)
);

-- Seasonality data
CREATE TABLE market_intelligence.seasonality_patterns (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  product_code text,
  month integer CHECK (month >= 1 AND month <= 12),
  avg_demand_index numeric,
  peak_week integer,
  historical_data jsonb, -- {"2023": 1500, "2024": 1800}
  created_at timestamp DEFAULT now(),
  UNIQUE(tenant_id, product_code, month)
);

-- Indexes
CREATE INDEX idx_demand_signals_product ON market_intelligence.demand_signals(product_code);
CREATE INDEX idx_demand_signals_date ON market_intelligence.demand_signals(signal_date DESC);
CREATE INDEX idx_search_trends_volume ON market_intelligence.search_trends(search_volume DESC);
CREATE INDEX idx_social_mentions_platform ON market_intelligence.social_mentions(platform);
CREATE INDEX idx_trending_products_score ON market_intelligence.trending_products(trend_score DESC);
CREATE INDEX idx_demand_forecast_date ON market_intelligence.demand_forecast(forecast_date DESC);

-- RLS policies
ALTER TABLE market_intelligence.demand_signals ENABLE ROW LEVEL SECURITY;
ALTER TABLE market_intelligence.search_trends ENABLE ROW LEVEL SECURITY;
ALTER TABLE market_intelligence.social_mentions ENABLE ROW LEVEL SECURITY;
ALTER TABLE market_intelligence.inventory_velocity ENABLE ROW LEVEL SECURITY;
ALTER TABLE market_intelligence.review_sentiment ENABLE ROW LEVEL SECURITY;
ALTER TABLE market_intelligence.trending_products ENABLE ROW LEVEL SECURITY;
ALTER TABLE market_intelligence.demand_forecast ENABLE ROW LEVEL SECURITY;
ALTER TABLE market_intelligence.seasonality_patterns ENABLE ROW LEVEL SECURITY;

CREATE POLICY "tenant_isolation_signals" ON market_intelligence.demand_signals FOR ALL USING (tenant_id = auth.uid());
CREATE POLICY "tenant_isolation_trends" ON market_intelligence.search_trends FOR ALL USING (tenant_id = auth.uid());
CREATE POLICY "tenant_isolation_social" ON market_intelligence.social_mentions FOR ALL USING (tenant_id = auth.uid());
CREATE POLICY "tenant_isolation_velocity" ON market_intelligence.inventory_velocity FOR ALL USING (tenant_id = auth.uid());
CREATE POLICY "tenant_isolation_sentiment" ON market_intelligence.review_sentiment FOR ALL USING (tenant_id = auth.uid());
CREATE POLICY "tenant_isolation_trending" ON market_intelligence.trending_products FOR ALL USING (tenant_id = auth.uid());
CREATE POLICY "tenant_isolation_forecast" ON market_intelligence.demand_forecast FOR ALL USING (tenant_id = auth.uid());
CREATE POLICY "tenant_isolation_seasonality" ON market_intelligence.seasonality_patterns FOR ALL USING (tenant_id = auth.uid());

-- Grants
GRANT SELECT, INSERT, UPDATE ON market_intelligence.demand_signals TO authenticated;
GRANT SELECT, INSERT, UPDATE ON market_intelligence.search_trends TO authenticated;
GRANT SELECT, INSERT, UPDATE ON market_intelligence.social_mentions TO authenticated;
GRANT SELECT, INSERT, UPDATE ON market_intelligence.inventory_velocity TO authenticated;
GRANT SELECT, INSERT, UPDATE ON market_intelligence.review_sentiment TO authenticated;
GRANT SELECT, INSERT, UPDATE ON market_intelligence.trending_products TO authenticated;
GRANT SELECT, INSERT, UPDATE ON market_intelligence.demand_forecast TO authenticated;
GRANT SELECT, INSERT, UPDATE ON market_intelligence.seasonality_patterns TO authenticated;
