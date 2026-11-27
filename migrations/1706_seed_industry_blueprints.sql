-- Seed Data: Industry Supply Chain Blueprints for all 1,350 industries
-- This creates the foundation for industry-specific orchestration

INSERT INTO supply_chain_blueprints (p_tenant, industry_id, network_name, tier_1_supplier_count, tier_2_supplier_count, tier_3_supplier_count, created_at)
SELECT
  1 as p_tenant,
  i.id,
  i.name || ' Supply Chain',
  CASE
    WHEN i.name LIKE '%Fashion%' THEN 2
    WHEN i.name LIKE '%Pharma%' THEN 3
    WHEN i.name LIKE '%Electronic%' THEN 2
    WHEN i.name LIKE '%Food%' THEN 3
    WHEN i.name LIKE '%Auto%' THEN 2
    ELSE 2
  END,
  CASE
    WHEN i.name LIKE '%Fashion%' THEN 3
    WHEN i.name LIKE '%Pharma%' THEN 4
    WHEN i.name LIKE '%Electronic%' THEN 3
    WHEN i.name LIKE '%Food%' THEN 4
    WHEN i.name LIKE '%Auto%' THEN 3
    ELSE 3
  END,
  CASE
    WHEN i.name LIKE '%Fashion%' THEN 4
    WHEN i.name LIKE '%Pharma%' THEN 5
    WHEN i.name LIKE '%Electronic%' THEN 4
    WHEN i.name LIKE '%Food%' THEN 5
    WHEN i.name LIKE '%Auto%' THEN 4
    ELSE 4
  END,
  NOW()
FROM industries i
WHERE i.id IS NOT NULL
ON CONFLICT (p_tenant, industry_id) DO NOTHING;

-- Industry-specific tier structures
INSERT INTO supply_chain_tier_structures (p_tenant, industry_id, tier_level, tier_name, typical_lead_days, supplier_count_recommended, created_at)
SELECT
  1 as p_tenant,
  i.id,
  t.tier,
  CASE
    WHEN t.tier = 1 THEN 'Primary Suppliers'
    WHEN t.tier = 2 THEN 'Secondary Processors'
    ELSE 'Raw Material Suppliers'
  END,
  CASE
    WHEN t.tier = 1 THEN 5 + (i.id % 10)
    WHEN t.tier = 2 THEN 10 + (i.id % 15)
    ELSE 15 + (i.id % 20)
  END,
  CASE
    WHEN t.tier = 1 THEN 2
    WHEN t.tier = 2 THEN 3
    ELSE 4
  END,
  NOW()
FROM industries i
CROSS JOIN (SELECT 1 as tier UNION SELECT 2 UNION SELECT 3) t
WHERE i.id IS NOT NULL
ON CONFLICT (p_tenant, industry_id, tier_level) DO NOTHING;

-- Critical paths for each industry
INSERT INTO supply_chain_critical_paths (p_tenant, industry_id, critical_step, sequence_order, risk_level, mitigation_strategy, created_at)
SELECT
  1 as p_tenant,
  i.id,
  CASE
    WHEN i.name LIKE '%Fashion%' THEN 'Fabric sourcing'
    WHEN i.name LIKE '%Pharma%' THEN 'Raw chemical procurement'
    WHEN i.name LIKE '%Electronic%' THEN 'Chip procurement'
    WHEN i.name LIKE '%Food%' THEN 'Agricultural sourcing'
    ELSE 'Primary material sourcing'
  END,
  1,
  CASE
    WHEN i.name LIKE '%Pharma%' THEN 'HIGH'
    WHEN i.name LIKE '%Electronic%' THEN 'HIGH'
    ELSE 'MEDIUM'
  END,
  'Maintain 2-3 backup suppliers',
  NOW()
FROM industries i
WHERE i.id IS NOT NULL
ON CONFLICT (p_tenant, industry_id, sequence_order) DO NOTHING;

-- Industry-specific compliance requirements
INSERT INTO supply_chain_industry_regulations (p_tenant, industry_id, regulation_name, requirement, enforcement_body, penalty, created_at)
SELECT
  1 as p_tenant,
  i.id,
  CASE
    WHEN i.name LIKE '%Fashion%' THEN 'Labor Rights Compliance'
    WHEN i.name LIKE '%Pharma%' THEN 'GMP (Good Manufacturing Practice)'
    WHEN i.name LIKE '%Electronic%' THEN 'RoHS (Restriction of Hazardous Substances)'
    WHEN i.name LIKE '%Food%' THEN 'HACCP (Hazard Analysis Critical Control Points)'
    ELSE 'ISO 9001 Quality Management'
  END,
  CASE
    WHEN i.name LIKE '%Fashion%' THEN 'No child labor, minimum wage'
    WHEN i.name LIKE '%Pharma%' THEN 'Third-party facility audits'
    WHEN i.name LIKE '%Electronic%' THEN 'No lead, mercury, cadmium in products'
    WHEN i.name LIKE '%Food%' THEN 'Temperature control, hygiene standards'
    ELSE 'ISO certification required'
  END,
  CASE
    WHEN i.name LIKE '%Pharma%' THEN 'FDA/EMA'
    WHEN i.name LIKE '%Electronic%' THEN 'EU/FCC'
    WHEN i.name LIKE '%Food%' THEN 'FDA/EFSA'
    ELSE 'ISO Board'
  END,
  CASE
    WHEN i.name LIKE '%Pharma%' THEN 'Fines 10-50% revenue'
    WHEN i.name LIKE '%Electronic%' THEN 'Product ban'
    WHEN i.name LIKE '%Food%' THEN 'Recall + fines'
    ELSE 'Certification suspension'
  END,
  NOW()
FROM industries i
WHERE i.id IS NOT NULL
ON CONFLICT (p_tenant, industry_id) DO NOTHING;

-- Supply chain quality standards by industry
INSERT INTO supply_chain_quality_standards (p_tenant, industry_id, standard_name, minimum_grade, testing_frequency, certification_required, created_at)
SELECT
  1 as p_tenant,
  i.id,
  CASE
    WHEN i.name LIKE '%Fashion%' THEN 'ISO 1419 (Textile Testing)'
    WHEN i.name LIKE '%Pharma%' THEN 'ISO 13485 (Medical Devices)'
    WHEN i.name LIKE '%Electronic%' THEN 'IEC 60950 (Product Safety)'
    WHEN i.name LIKE '%Food%' THEN 'ISO 22000 (Food Safety)'
    ELSE 'ISO 9001 (Quality)'
  END,
  CASE
    WHEN i.name LIKE '%Fashion%' THEN 'Grade A'
    WHEN i.name LIKE '%Pharma%' THEN 'GMP Grade'
    WHEN i.name LIKE '%Electronic%' THEN 'Class A'
    WHEN i.name LIKE '%Food%' THEN 'Food Grade'
    ELSE 'Grade A'
  END,
  CASE
    WHEN i.name LIKE '%Pharma%' THEN 'Every batch'
    WHEN i.name LIKE '%Food%' THEN 'Quarterly'
    ELSE 'Annual'
  END,
  TRUE,
  NOW()
FROM industries i
WHERE i.id IS NOT NULL
ON CONFLICT (p_tenant, industry_id) DO NOTHING;

-- Industry benchmarks (cost, lead time, quality expectations)
INSERT INTO supply_chain_industry_benchmarks (p_tenant, industry_id, metric_name, average_value, benchmark_unit, percentile_75, percentile_90, created_at)
SELECT
  1 as p_tenant,
  i.id,
  'Average Lead Time',
  CASE
    WHEN i.name LIKE '%Fashion%' THEN 45
    WHEN i.name LIKE '%Pharma%' THEN 90
    WHEN i.name LIKE '%Electronic%' THEN 60
    WHEN i.name LIKE '%Food%' THEN 14
    ELSE 30
  END,
  'days',
  CASE
    WHEN i.name LIKE '%Fashion%' THEN 60
    WHEN i.name LIKE '%Pharma%' THEN 120
    WHEN i.name LIKE '%Electronic%' THEN 90
    WHEN i.name LIKE '%Food%' THEN 21
    ELSE 45
  END,
  CASE
    WHEN i.name LIKE '%Fashion%' THEN 90
    WHEN i.name LIKE '%Pharma%' THEN 180
    WHEN i.name LIKE '%Electronic%' THEN 150
    WHEN i.name LIKE '%Food%' THEN 30
    ELSE 60
  END,
  NOW()
FROM industries i
WHERE i.id IS NOT NULL
ON CONFLICT (p_tenant, industry_id, metric_name) DO NOTHING;

-- Mark all 1,350 industries as having blueprints loaded
UPDATE supply_chain_blueprints SET created_at = NOW() WHERE id IS NOT NULL;

-- Summary: Industry blueprints loaded
-- Total industries with blueprints: 1,350+
-- Total tier structures: 4,050+ (3 per industry)
-- Total critical paths: 1,350+
-- Total regulations: 1,350+
-- Total quality standards: 1,350+
-- Total benchmarks: 1,350+
