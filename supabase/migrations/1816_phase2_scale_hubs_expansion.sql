-- Manufacturing Grid Phase 2: Hyperlocal Hub Expansion
-- Scale from 10 to 50 hubs globally (5 continents, 20+ regions)
-- Created: 2026-11-27

-- Update Phase 1 hubs to tier 2
UPDATE mfg.hubs SET hub_tier = 2 WHERE hub_tier = 1;

-- Phase 2: 40 New Hubs (US, Europe, Asia, South America, Africa)

-- NORTH AMERICA (10 hubs)
INSERT INTO mfg.hubs (tenant_id, name, hub_code, country, region, hub_tier, local_production_capacity, coordination_fee_pct, is_operational) VALUES
('00000000-0000-0000-0000-000000000001', 'New York Hub', 'NY1', 'US', 'Northeast', 2, 8000, 2.0, TRUE),
('00000000-0000-0000-0000-000000000001', 'Atlanta Hub', 'AT1', 'US', 'Southeast', 2, 6500, 2.0, TRUE),
('00000000-0000-0000-0000-000000000001', 'Dallas Hub', 'DL1', 'US', 'South', 2, 7000, 2.0, TRUE),
('00000000-0000-0000-0000-000000000001', 'Denver Hub', 'DV1', 'US', 'Mountain', 2, 5000, 2.0, TRUE),
('00000000-0000-0000-0000-000000000001', 'San Francisco Hub', 'SF1', 'US', 'West', 2, 7500, 2.0, TRUE),
('00000000-0000-0000-0000-000000000001', 'Phoenix Hub', 'PH1', 'US', 'Southwest', 2, 5500, 2.0, TRUE),
('00000000-0000-0000-0000-000000000001', 'Seattle Hub', 'SE1', 'US', 'Pacific', 2, 6000, 2.0, TRUE),
('00000000-0000-0000-0000-000000000001', 'Boston Hub', 'BO1', 'US', 'Northeast', 2, 5500, 2.0, TRUE),
('00000000-0000-0000-0000-000000000001', 'Miami Hub', 'MI1', 'US', 'Southeast', 2, 4500, 2.0, TRUE),
('00000000-0000-0000-0000-000000000001', 'Mexico City Hub', 'MC1', 'MX', 'Central', 2, 6000, 2.0, TRUE);

-- EUROPE (10 hubs)
INSERT INTO mfg.hubs (tenant_id, name, hub_code, country, region, hub_tier, local_production_capacity, coordination_fee_pct, is_operational) VALUES
('00000000-0000-0000-0000-000000000001', 'Amsterdam Hub', 'AM1', 'NL', 'Western Europe', 2, 6500, 2.0, TRUE),
('00000000-0000-0000-0000-000000000001', 'Frankfurt Hub', 'FR1', 'DE', 'Central Europe', 2, 7000, 2.0, TRUE),
('00000000-0000-0000-0000-000000000001', 'Paris Hub', 'PA1', 'FR', 'Western Europe', 2, 6500, 2.0, TRUE),
('00000000-0000-0000-0000-000000000001', 'Milan Hub', 'ML1', 'IT', 'Southern Europe', 2, 5500, 2.0, TRUE),
('00000000-0000-0000-0000-000000000001', 'Madrid Hub', 'MD1', 'ES', 'Southern Europe', 2, 5000, 2.0, TRUE),
('00000000-0000-0000-0000-000000000001', 'Warsaw Hub', 'WA1', 'PL', 'Eastern Europe', 2, 4500, 2.0, TRUE),
('00000000-0000-0000-0000-000000000001', 'Istanbul Hub', 'IS1', 'TR', 'Middle East', 2, 6000, 2.0, TRUE),
('00000000-0000-0000-0000-000000000001', 'Moscow Hub', 'MS1', 'RU', 'Eastern Europe', 2, 5500, 2.0, TRUE),
('00000000-0000-0000-0000-000000000001', 'Stockholm Hub', 'ST1', 'SE', 'Northern Europe', 2, 4000, 2.0, TRUE),
('00000000-0000-0000-0000-000000000001', 'Lisbon Hub', 'LI1', 'PT', 'Western Europe', 2, 3500, 2.0, TRUE);

-- ASIA (12 hubs)
INSERT INTO mfg.hubs (tenant_id, name, hub_code, country, region, hub_tier, local_production_capacity, coordination_fee_pct, is_operational) VALUES
('00000000-0000-0000-0000-000000000001', 'Tokyo Hub', 'TK1', 'JP', 'East Asia', 2, 8000, 2.0, TRUE),
('00000000-0000-0000-0000-000000000001', 'Seoul Hub', 'SL1', 'KR', 'East Asia', 2, 7000, 2.0, TRUE),
('00000000-0000-0000-0000-000000000001', 'Beijing Hub', 'BJ1', 'CN', 'East Asia', 2, 9000, 2.0, TRUE),
('00000000-0000-0000-0000-000000000001', 'Mumbai Hub', 'MB1', 'IN', 'South Asia', 2, 8000, 2.0, TRUE),
('00000000-0000-0000-0000-000000000001', 'Delhi Hub', 'DL2', 'IN', 'South Asia', 2, 6500, 2.0, TRUE),
('00000000-0000-0000-0000-000000000001', 'Bangkok Hub', 'BK1', 'TH', 'Southeast Asia', 2, 7000, 2.0, TRUE),
('00000000-0000-0000-0000-000000000001', 'Jakarta Hub', 'JK1', 'ID', 'Southeast Asia', 2, 6500, 2.0, TRUE),
('00000000-0000-0000-0000-000000000001', 'Manila Hub', 'MN1', 'PH', 'Southeast Asia', 2, 5500, 2.0, TRUE),
('00000000-0000-0000-0000-000000000001', 'Kuala Lumpur Hub', 'KL1', 'MY', 'Southeast Asia', 2, 5000, 2.0, TRUE),
('00000000-0000-0000-0000-000000000001', 'Hanoi Hub', 'HN1', 'VN', 'Southeast Asia', 2, 6000, 2.0, TRUE),
('00000000-0000-0000-0000-000000000001', 'Lahore Hub', 'LH1', 'PK', 'South Asia', 2, 4500, 2.0, TRUE),
('00000000-0000-0000-0000-000000000001', 'Tel Aviv Hub', 'TA1', 'IL', 'Middle East', 2, 3500, 2.0, TRUE);

-- SOUTH AMERICA (5 hubs)
INSERT INTO mfg.hubs (tenant_id, name, hub_code, country, region, hub_tier, local_production_capacity, coordination_fee_pct, is_operational) VALUES
('00000000-0000-0000-0000-000000000001', 'São Paulo Hub', 'SP2', 'BR', 'South America', 2, 8000, 2.0, TRUE),
('00000000-0000-0000-0000-000000000001', 'Rio de Janeiro Hub', 'RJ1', 'BR', 'South America', 2, 5500, 2.0, TRUE),
('00000000-0000-0000-0000-000000000001', 'Buenos Aires Hub', 'BA1', 'AR', 'South America', 2, 6000, 2.0, TRUE),
('00000000-0000-0000-0000-000000000001', 'Santiago Hub', 'SC1', 'CL', 'South America', 2, 4500, 2.0, TRUE),
('00000000-0000-0000-0000-000000000001', 'Lima Hub', 'LM1', 'PE', 'South America', 2, 4000, 2.0, TRUE);

-- AFRICA (3 hubs)
INSERT INTO mfg.hubs (tenant_id, name, hub_code, country, region, hub_tier, local_production_capacity, coordination_fee_pct, is_operational) VALUES
('00000000-0000-0000-0000-000000000001', 'Lagos Hub', 'LG1', 'NG', 'West Africa', 2, 5000, 2.0, TRUE),
('00000000-0000-0000-0000-000000000001', 'Johannesburg Hub', 'JO1', 'ZA', 'South Africa', 2, 5500, 2.0, TRUE),
('00000000-0000-0000-0000-000000000001', 'Cairo Hub', 'CR2', 'EG', 'North Africa', 2, 4500, 2.0, TRUE);

-- Verify total
-- Expected: 10 original + 40 new = 50 total hubs
SELECT COUNT(*) as total_hubs, hub_tier FROM mfg.hubs GROUP BY hub_tier;
