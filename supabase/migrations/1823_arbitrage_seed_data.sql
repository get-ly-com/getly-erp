-- Migration 1823: Real-time Regulatory Arbitrage - Seed Data
-- Initializes jurisdiction ratings and entity types for key countries

-- Seed Jurisdiction Ratings for Top Arbitrage Destinations
INSERT INTO public.jurisdiction_ratings (country_code, country_name, industry_code, tax_efficiency_score, regulatory_burden_score, ease_of_doing_business, overall_rank, regional_rank, data_confidence, last_verified)
VALUES
  ('AE', 'United Arab Emirates', 'general', 0.08, 0.15, 0.95, 1, 1, 0.98, NOW()),
  ('SG', 'Singapore', 'general', 0.17, 0.12, 0.98, 2, 1, 0.99, NOW()),
  ('HK', 'Hong Kong', 'general', 0.16, 0.14, 0.96, 3, 2, 0.98, NOW()),
  ('LU', 'Luxembourg', 'general', 0.25, 0.20, 0.92, 4, 3, 0.95, NOW()),
  ('IE', 'Ireland', 'general', 0.12, 0.25, 0.94, 5, 4, 0.96, NOW()),
  ('CH', 'Switzerland', 'general', 0.22, 0.30, 0.91, 6, 2, 0.95, NOW()),
  ('NL', 'Netherlands', 'general', 0.19, 0.28, 0.90, 7, 5, 0.94, NOW()),
  ('BV', 'British Virgin Islands', 'general', 0.00, 0.10, 0.88, 8, 1, 0.92, NOW()),
  ('KY', 'Cayman Islands', 'general', 0.00, 0.12, 0.90, 9, 1, 0.91, NOW()),
  ('MU', 'Mauritius', 'general', 0.15, 0.18, 0.84, 10, 1, 0.90, NOW()),
  ('US', 'United States', 'general', 0.21, 0.35, 0.86, 15, 1, 0.98, NOW()),
  ('GB', 'United Kingdom', 'general', 0.19, 0.32, 0.93, 16, 6, 0.97, NOW()),
  ('DE', 'Germany', 'general', 0.30, 0.40, 0.88, 25, 7, 0.95, NOW()),
  ('FR', 'France', 'general', 0.33, 0.45, 0.82, 32, 8, 0.93, NOW()),
  ('BR', 'Brazil', 'general', 0.34, 0.50, 0.71, 50, 2, 0.88, NOW()),
  ('IN', 'India', 'general', 0.30, 0.42, 0.63, 60, 3, 0.85, NOW()),
  ('CN', 'China', 'general', 0.25, 0.60, 0.65, 78, 4, 0.82, NOW()),
  ('ZA', 'South Africa', 'general', 0.28, 0.48, 0.72, 55, 2, 0.86, NOW()),
  ('MX', 'Mexico', 'general', 0.30, 0.45, 0.68, 65, 3, 0.84, NOW()),
  ('AU', 'Australia', 'general', 0.30, 0.38, 0.91, 20, 5, 0.96, NOW());

-- Seed Entity Type Registry for UAE (most flexible arbitrage destination)
INSERT INTO public.entity_type_registry (country_code, entity_type_code, entity_type_name, tax_rate, corporate_tax_rate, dividend_tax_rate, capital_gains_tax_rate, compliance_requirements, setup_cost, annual_cost, setup_time_days, min_shareholders, max_shareholders, foreign_ownership_allowed)
VALUES
  ('AE', 'FZ_LLC', 'Free Zone LLC', 0, 0, 0, 0, '{"annual_filing": true, "quarterly_reports": false, "audit_required": false}'::JSONB, 2500, 500, 5, 1, 1, true),
  ('AE', 'JAFZ_SPV', 'Jebel Ali Free Zone SPV', 0, 0, 0, 0, '{"annual_filing": true, "quarterly_reports": false, "audit_required": false}'::JSONB, 3000, 600, 7, 1, 10, true),
  ('AE', 'IFZA_CORP', 'IFZA Free Zone Company', 0, 0, 0, 0, '{"annual_filing": true, "quarterly_reports": false, "audit_required": false}'::JSONB, 2800, 550, 5, 1, 1, true),
  ('AE', 'MAINLAND_LLC', 'Mainland LLC (Taxable)', 0.055, 0.055, 0, 0, '{"annual_filing": true, "quarterly_reports": true, "audit_required": true}'::JSONB, 4000, 2000, 10, 1, 50, true),
  ('AE', 'BRANCH', 'Foreign Branch', 0.055, 0.055, 0, 0, '{"annual_filing": true, "quarterly_reports": true, "audit_required": true}'::JSONB, 1500, 1200, 3, 0, 1, false);

-- Seed Entity Types for Singapore
INSERT INTO public.entity_type_registry (country_code, entity_type_code, entity_type_name, tax_rate, corporate_tax_rate, dividend_tax_rate, capital_gains_tax_rate, compliance_requirements, setup_cost, annual_cost, setup_time_days, min_shareholders, max_shareholders, foreign_ownership_allowed)
VALUES
  ('SG', 'PVT_LTD', 'Private Limited Company', 0.17, 0.17, 0.05, 0, '{"annual_filing": true, "quarterly_reports": false, "audit_required": true}'::JSONB, 350, 1500, 2, 1, 50, true),
  ('SG', 'FOUNDATION', 'Singapore Foundation', 0, 0, 0, 0, '{"annual_filing": true, "quarterly_reports": false, "audit_required": true}'::JSONB, 2000, 2500, 10, 3, 1, true),
  ('SG', 'BRANCH', 'Foreign Branch', 0.17, 0.17, 0.05, 0, '{"annual_filing": true, "quarterly_reports": true, "audit_required": true}'::JSONB, 500, 2000, 3, 0, 1, false);

-- Seed Entity Types for Hong Kong
INSERT INTO public.entity_type_registry (country_code, entity_type_code, entity_type_name, tax_rate, corporate_tax_rate, dividend_tax_rate, capital_gains_tax_rate, compliance_requirements, setup_cost, annual_cost, setup_time_days, min_shareholders, max_shareholders, foreign_ownership_allowed)
VALUES
  ('HK', 'LIMITED', 'Company Limited by Shares', 0.16, 0.16, 0, 0, '{"annual_filing": true, "quarterly_reports": false, "audit_required": true}'::JSONB, 350, 1800, 2, 1, 50, true),
  ('HK', 'BRANCH', 'Foreign Branch', 0.16, 0.16, 0, 0, '{"annual_filing": true, "quarterly_reports": true, "audit_required": true}'::JSONB, 450, 2000, 3, 0, 1, false);

-- Seed Entity Types for Ireland (European Hub)
INSERT INTO public.entity_type_registry (country_code, entity_type_code, entity_type_name, tax_rate, corporate_tax_rate, dividend_tax_rate, capital_gains_tax_rate, compliance_requirements, setup_cost, annual_cost, setup_time_days, min_shareholders, max_shareholders, foreign_ownership_allowed)
VALUES
  ('IE', 'PLC', 'Public Limited Company', 0.12, 0.12, 0.33, 0.33, '{"annual_filing": true, "quarterly_reports": true, "audit_required": true}'::JSONB, 1500, 2500, 5, 7, 999, true),
  ('IE', 'PRIVATE', 'Private Limited Company', 0.12, 0.12, 0.33, 0.33, '{"annual_filing": true, "quarterly_reports": false, "audit_required": true}'::JSONB, 800, 1800, 3, 1, 50, true);

-- Seed Entity Types for US (For comparison)
INSERT INTO public.entity_type_registry (country_code, entity_type_code, entity_type_name, tax_rate, corporate_tax_rate, dividend_tax_rate, capital_gains_tax_rate, compliance_requirements, setup_cost, annual_cost, setup_time_days, min_shareholders, max_shareholders, foreign_ownership_allowed)
VALUES
  ('US', 'C_CORP', 'C Corporation', 0.21, 0.21, 0.20, 0.20, '{"annual_filing": true, "quarterly_reports": true, "audit_required": true}'::JSONB, 500, 2000, 1, 1, 999, true),
  ('US', 'S_CORP', 'S Corporation (US-only owners)', 0.21, 0, 0.20, 0.20, '{"annual_filing": true, "quarterly_reports": true, "audit_required": true}'::JSONB, 600, 1500, 2, 1, 100, false),
  ('US', 'LLC', 'Limited Liability Company', 0.21, 0.21, 0.20, 0.20, '{"annual_filing": true, "quarterly_reports": false, "audit_required": false}'::JSONB, 300, 1200, 1, 1, 999, true);

-- Seed Arbitrage Routes (High-value routing opportunities)
INSERT INTO public.arbitrage_routes (source_country, destination_country, entity_type, tax_rate, compliance_cost, regulatory_burden_score, foresee_risk, optimal_score, setup_cost, annual_maintenance_cost, setup_time_days, is_active)
VALUES
  ('US', 'AE', 'FZ_LLC', 0, 500, 0.15, 0.08, 0.92, 2500, 500, 5, true),
  ('US', 'SG', 'PVT_LTD', 0.17, 1500, 0.12, 0.05, 0.88, 350, 1500, 2, true),
  ('US', 'HK', 'LIMITED', 0.16, 1800, 0.14, 0.06, 0.86, 350, 1800, 2, true),
  ('GB', 'AE', 'FZ_LLC', 0, 500, 0.15, 0.08, 0.92, 2500, 500, 5, true),
  ('GB', 'IE', 'PRIVATE', 0.12, 1800, 0.25, 0.10, 0.75, 800, 1800, 3, true),
  ('GB', 'LU', 'GmbH', 0.25, 2000, 0.20, 0.08, 0.72, 1200, 2000, 5, true),
  ('SG', 'AE', 'JAFZ_SPV', 0, 600, 0.15, 0.08, 0.91, 3000, 600, 7, true),
  ('SG', 'HK', 'LIMITED', 0.16, 1800, 0.14, 0.06, 0.86, 350, 1800, 2, true),
  ('HK', 'AE', 'FZ_LLC', 0, 500, 0.15, 0.08, 0.92, 2500, 500, 5, true),
  ('IE', 'AE', 'IFZA_CORP', 0, 550, 0.15, 0.08, 0.91, 2800, 550, 5, true),
  ('DE', 'IE', 'PRIVATE', 0.12, 1800, 0.25, 0.10, 0.75, 800, 1800, 3, true),
  ('FR', 'IE', 'PRIVATE', 0.12, 1800, 0.25, 0.10, 0.75, 800, 1800, 3, true),
  ('BR', 'AE', 'FZ_LLC', 0, 500, 0.15, 0.08, 0.92, 2500, 500, 5, true),
  ('IN', 'SG', 'PVT_LTD', 0.17, 1500, 0.12, 0.05, 0.88, 350, 1500, 2, true),
  ('CN', 'HK', 'LIMITED', 0.16, 1800, 0.14, 0.06, 0.86, 350, 1800, 2, true),
  ('ZA', 'AE', 'FZ_LLC', 0, 500, 0.15, 0.08, 0.92, 2500, 500, 5, true),
  ('MX', 'US', 'LLC', 0.21, 1200, 0.35, 0.12, 0.65, 300, 1200, 1, true),
  ('AU', 'SG', 'PVT_LTD', 0.17, 1500, 0.12, 0.05, 0.88, 350, 1500, 2, true);

-- Seed FX Arbitrage Data for Key Currency Pairs
INSERT INTO public.fx_arbitrage_data (currency_pair, base_currency, quote_currency, spot_rate, bid_rate, ask_rate, rate_timestamp, optimal_route, route_advantage_pct, forecast_1day, forecast_7day, forecast_30day, volatility_pct, trend, withholding_tax_rate, tax_implications)
VALUES
  ('EURUSD', 'EUR', 'USD', 1.08500, 1.08480, 1.08520, NOW(), 'IE', 2.5, 1.08650, 1.09200, 1.10500, 1.2, 'up', 0.00, '{"ie_advantage": 2.5, "routing_impact": "positive"}'::JSONB),
  ('GBPUSD', 'GBP', 'USD', 1.27300, 1.27280, 1.27320, NOW(), 'GB', 1.8, 1.27450, 1.28100, 1.29500, 0.95, 'up', 0.00, '{"gb_advantage": 1.8, "routing_impact": "positive"}'::JSONB),
  ('USDCNY', 'USD', 'CNY', 7.28500, 7.28400, 7.28600, NOW(), 'HK', 3.2, 7.27800, 7.26500, 7.24200, 2.1, 'down', 0.10, '{"hk_advantage": 3.2, "withholding": 0.1}'::JSONB),
  ('USDINR', 'USD', 'INR', 83.45000, 83.44000, 83.46000, NOW(), 'SG', 2.8, 83.38000, 83.21000, 82.95000, 1.8, 'down', 0.05, '{"sg_advantage": 2.8, "withholding": 0.05}'::JSONB),
  ('USDAED', 'USD', 'AED', 3.67290, 3.67280, 3.67300, NOW(), 'AE', 0.0, 3.67290, 3.67290, 3.67290, 0.0, 'stable', 0.00, '{"ae_advantage": 0.0, "pegged": true}'::JSONB),
  ('USDSGD', 'USD', 'SGD', 1.34200, 1.34190, 1.34210, NOW(), 'SG', 1.5, 1.34350, 1.34600, 1.35200, 0.8, 'up', 0.00, '{"sg_advantage": 1.5, "routing_impact": "positive"}'::JSONB),
  ('USDHKD', 'USD', 'HKD', 7.78900, 7.78850, 7.78950, NOW(), 'HK', 0.0, 7.78900, 7.78900, 7.78900, 0.0, 'stable', 0.00, '{"hk_advantage": 0.0, "pegged": true}'::JSONB),
  ('AUDUSD', 'AUD', 'USD', 0.65700, 0.65690, 0.65710, NOW(), 'AU', 1.2, 0.65850, 0.66200, 0.67100, 1.6, 'up', 0.00, '{"au_advantage": 1.2, "routing_impact": "positive"}'::JSONB),
  ('USDMXN', 'USD', 'MXN', 20.15000, 20.14500, 20.15500, NOW(), 'US', 0.0, 20.12000, 19.95000, 19.65000, 2.5, 'down', 0.00, '{"mx_disadvantage": -0.5, "routing_impact": "negative"}'::JSONB),
  ('USDZAR', 'USD', 'ZAR', 18.45000, 18.44000, 18.46000, NOW(), 'ZA', 0.8, 18.42000, 18.35000, 18.20000, 2.2, 'down', 0.05, '{"za_advantage": 0.8, "withholding": 0.05}'::JSONB);

-- Create indexes for performance
CREATE INDEX IF NOT EXISTS idx_arbitrage_routes_optimal ON public.arbitrage_routes(optimal_score DESC);
CREATE INDEX IF NOT EXISTS idx_entity_registry_active ON public.entity_type_registry(is_active);
CREATE INDEX IF NOT EXISTS idx_jurisdiction_ratings_rank ON public.jurisdiction_ratings(overall_rank);
CREATE INDEX IF NOT EXISTS idx_fx_arbitrage_pair_timestamp ON public.fx_arbitrage_data(currency_pair, rate_timestamp DESC);
