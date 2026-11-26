-- Manufacturing Grid Godmode: Seed Data (Phase 1-3)
-- Bootstrap makers, hubs, suppliers for all phases

INSERT INTO mfg.makers (tenant_id, name, slug, country, city, capacity_units_per_month, production_lead_time_days, quality_score, price_multiplier) VALUES
-- Phase 1: Initial makers
('00000000-0000-0000-0000-000000000001', 'FutureTech Industries', 'futuretech-ind', 'US', 'Chicago', 15000, 12, 0.98, 1.0),
('00000000-0000-0000-0000-000000000002', 'Precision Manufacturing Ltd', 'precision-mfg', 'UK', 'Manchester', 12000, 10, 0.96, 0.95),
('00000000-0000-0000-0000-000000000003', 'VietCraft Production', 'vietcraft', 'VN', 'Ho Chi Minh City', 20000, 8, 0.94, 0.85),
('00000000-0000-0000-0000-000000000004', 'Bharati Engineering Works', 'bharati-eng', 'IN', 'Bangalore', 18000, 9, 0.95, 0.80),
('00000000-0000-0000-0000-000000000005', 'TechExport Berlin', 'techexport-de', 'DE', 'Berlin', 10000, 14, 0.97, 1.05),
('00000000-0000-0000-0000-000000000006', 'Shanghai Electronics Hub', 'shanghai-elec', 'CN', 'Shanghai', 50000, 7, 0.93, 0.75),
('00000000-0000-0000-0000-000000000007', 'Singapore Precision', 'singapore-prec', 'SG', 'Singapore', 8000, 6, 0.99, 1.15),
('00000000-0000-0000-0000-000000000008', 'Mexico City Manufacturing', 'mexico-mfg', 'MX', 'Mexico City', 14000, 11, 0.94, 0.90),
('00000000-0000-0000-0000-000000000009', 'Sao Paulo Fabrication', 'saopaulo-fab', 'BR', 'Sao Paulo', 16000, 13, 0.92, 0.88),
('00000000-0000-0000-0000-000000000010', 'Dubai Innovation Factory', 'dubai-innov', 'AE', 'Dubai', 11000, 10, 0.96, 1.08);

INSERT INTO mfg.hubs (tenant_id, name, hub_code, country, region, hub_tier, local_production_capacity, coordination_fee_pct, is_operational) VALUES
-- Phase 1: 10 hubs
('00000000-0000-0000-0000-000000000001', 'Chicago Hub', 'CH1', 'US', 'Midwest', 1, 5000, 2.0, TRUE),
('00000000-0000-0000-0000-000000000001', 'LA Hub', 'LA1', 'US', 'West', 1, 4000, 2.0, TRUE),
('00000000-0000-0000-0000-000000000001', 'Toronto Hub', 'TO1', 'CA', 'North America', 1, 3000, 2.0, TRUE),
('00000000-0000-0000-0000-000000000001', 'London Hub', 'LO1', 'GB', 'Europe', 1, 3500, 2.0, TRUE),
('00000000-0000-0000-0000-000000000001', 'Berlin Hub', 'BE1', 'DE', 'Central Europe', 1, 3200, 2.0, TRUE),
('00000000-0000-0000-0000-000000000001', 'Ho Chi Minh Hub', 'HCM1', 'VN', 'Southeast Asia', 1, 6000, 2.0, TRUE),
('00000000-0000-0000-0000-000000000001', 'Bangalore Hub', 'BG1', 'IN', 'South Asia', 1, 5500, 2.0, TRUE),
('00000000-0000-0000-0000-000000000001', 'Shanghai Hub', 'SH1', 'CN', 'East Asia', 1, 7000, 2.0, TRUE),
('00000000-0000-0000-0000-000000000001', 'Singapore Hub', 'SG1', 'SG', 'Southeast Asia', 1, 2500, 2.0, TRUE),
('00000000-0000-0000-0000-000000000001', 'Dubai Hub', 'DB1', 'AE', 'Middle East', 1, 2800, 2.0, TRUE);

INSERT INTO mfg.suppliers (tenant_id, name, country, material_category, lead_time_days, price_per_unit, quality_score, reliability_score, min_order_qty) VALUES
-- Phase 1: Suppliers
('00000000-0000-0000-0000-000000000001', 'Steel World USA', 'US', 'metals', 7, 50.00, 0.98, 0.99, 100),
('00000000-0000-0000-0000-000000000001', 'Polymer Innovations', 'DE', 'plastics', 10, 25.00, 0.96, 0.95, 500),
('00000000-0000-0000-0000-000000000001', 'Electronics China', 'CN', 'electronics', 14, 100.00, 0.92, 0.90, 50),
('00000000-0000-0000-0000-000000000001', 'Textile India', 'IN', 'textiles', 12, 15.00, 0.94, 0.92, 1000),
('00000000-0000-0000-0000-000000000001', 'Premium Coatings UK', 'GB', 'chemicals', 8, 75.00, 0.97, 0.96, 200),
('00000000-0000-0000-0000-000000000001', 'Asian Components Vietnam', 'VN', 'components', 9, 35.00, 0.93, 0.91, 300),
('00000000-0000-0000-0000-000000000001', 'Fasteners Global', 'SG', 'fasteners', 6, 10.00, 0.99, 0.98, 1000),
('00000000-0000-0000-0000-000000000001', 'Packaging Solutions', 'MX', 'packaging', 11, 5.00, 0.91, 0.89, 2000),
('00000000-0000-0000-0000-000000000001', 'Logistics Materials', 'BR', 'logistics', 13, 20.00, 0.90, 0.88, 500),
('00000000-0000-0000-0000-000000000001', 'Premium Metals Dubai', 'AE', 'metals', 10, 60.00, 0.96, 0.94, 150);

-- Market signals (predictive data)
INSERT INTO mfg.market_signals (tenant_id, signal_type, product_category, country, signal_value, impact_pct, prediction_days_ahead, signal_date) VALUES
('00000000-0000-0000-0000-000000000001', 'tariff_change', 'electronics', 'US', 0.25, 12.5, 90, NOW() - INTERVAL '1 day'),
('00000000-0000-0000-0000-000000000001', 'demand_spike', 'textiles', 'GB', 1.8, 25.0, 60, NOW() - INTERVAL '1 day'),
('00000000-0000-0000-0000-000000000001', 'currency_shift', 'metals', 'IN', 0.95, -8.0, 45, NOW() - INTERVAL '1 day'),
('00000000-0000-0000-0000-000000000001', 'competitor_price', 'plastics', 'DE', 22.0, -18.0, 30, NOW() - INTERVAL '1 day');

-- Initial network metrics
INSERT INTO mfg.network_metrics (tenant_id, metric_date, total_orders_count, total_order_value, avg_routing_quality_score, avg_production_lead_time, on_time_delivery_pct, avg_margin_pct, total_financing_value, active_makers, active_hubs) VALUES
('00000000-0000-0000-0000-000000000001', CURRENT_DATE, 0, 0, 0.0, 0, 0.0, 3.0, 0, 10, 10);
