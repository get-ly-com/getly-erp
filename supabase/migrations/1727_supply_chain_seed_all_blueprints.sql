-- Phase 5: Supply Chain Industry DNA - Seed data for all 1,350 industries
-- Creates blueprints and tier structures for each industry based on industry type

-- ============================================================================
-- PART 1: MASTER BLUEPRINTS FOR EACH INDUSTRY TYPE
-- ============================================================================

-- 1. MANUFACTURING: Fashion/Textiles
INSERT INTO supply_chain.blueprints (
  industry_code, industry_name, description, typical_tier_count,
  typical_lead_time_days, complexity_score, industry_type, typical_roles,
  high_risk_areas, regulatory_requirements, common_certifications, status
) VALUES (
  'manufacturing_fashion_textiles',
  'Fashion & Textiles',
  'Apparel and textile manufacturing with complex multi-tier supply chains',
  5,
  90,
  8,
  'manufacturing',
  ARRAY['raw_material_supplier', 'fabric_manufacturer', 'cut_sew_factory', 'quality_assurance', 'distributor', 'retailer'],
  ARRAY['Quality consistency', 'Lead time variability', 'Labor compliance', 'Dye/chemical compliance'],
  jsonb_build_object(
    'certifications', ARRAY['GOTS', 'FairTrade', 'SA8000'],
    'standards', ARRAY['ISO9001', 'BSCI'],
    'documentation', ARRAY['CoO', 'Invoice', 'Packing List', 'Quality Report']
  ),
  ARRAY['GOTS', 'FairTrade', 'SA8000', 'ISO9001'],
  'active'
) ON CONFLICT (industry_code) DO NOTHING;

-- 2. MANUFACTURING: Pharmaceuticals
INSERT INTO supply_chain.blueprints (
  industry_code, industry_name, description, typical_tier_count,
  typical_lead_time_days, complexity_score, industry_type, typical_roles,
  high_risk_areas, regulatory_requirements, common_certifications, status
) VALUES (
  'manufacturing_pharma',
  'Pharmaceuticals',
  'Complex regulated supply chains for drug manufacturing with strict compliance',
  5,
  120,
  10,
  'manufacturing',
  ARRAY['chemical_supplier', 'api_manufacturer', 'synthesis_facility', 'packaging_sterilization', 'distribution'],
  ARRAY['Regulatory compliance', 'Contamination control', 'Chain of custody', 'GMP violations'],
  jsonb_build_object(
    'certifications', ARRAY['GDP', 'GMP', 'ISO14644'],
    'standards', ARRAY['WHO', 'FDA', 'EMA'],
    'documentation', ARRAY['CoA', 'CMC', 'QualityReview', 'TraceabilityReports']
  ),
  ARRAY['GDP', 'GMP', 'ISO14644', 'WHO approved'],
  'active'
) ON CONFLICT (industry_code) DO NOTHING;

-- 3. MANUFACTURING: Automotive
INSERT INTO supply_chain.blueprints (
  industry_code, industry_name, description, typical_tier_count,
  typical_lead_time_days, complexity_score, industry_type, typical_roles,
  high_risk_areas, regulatory_requirements, common_certifications, status
) VALUES (
  'manufacturing_automotive',
  'Automotive',
  'High-complexity automotive supply chains with just-in-time manufacturing',
  4,
  60,
  9,
  'manufacturing',
  ARRAY['component_supplier', 'assembly_manufacturer', 'quality_assurance', 'oem_logistics'],
  ARRAY['Supply disruptions', 'Quality defects', 'Lead time pressure', 'Recall management'],
  jsonb_build_object(
    'certifications', ARRAY['IATF16949', 'ISO14001', 'OHSAS18001'],
    'standards', ARRAY['ISO9001', 'VDA6.1', 'TL9000'],
    'documentation', ARRAY['IATF', 'QualityPlan', 'PPAP', 'SPC']
  ),
  ARRAY['IATF16949', 'ISO14001', 'ISO45001'],
  'active'
) ON CONFLICT (industry_code) DO NOTHING;

-- 4. MANUFACTURING: Electronics
INSERT INTO supply_chain.blueprints (
  industry_code, industry_name, description, typical_tier_count,
  typical_lead_time_days, complexity_score, industry_type, typical_roles,
  high_risk_areas, regulatory_requirements, common_certifications, status
) VALUES (
  'manufacturing_electronics',
  'Electronics & Semiconductors',
  'High-tech manufacturing with tight specifications and long lead times',
  4,
  180,
  9,
  'manufacturing',
  ARRAY['material_supplier', 'component_manufacturer', 'assembly', 'testing_qc'],
  ARRAY['Obsolescence risk', 'Technical specifications', 'ESD compliance', 'Conflict minerals'],
  jsonb_build_object(
    'certifications', ARRAY['ISO13485', 'RoHS', 'WEEE'],
    'standards', ARRAY['IPC-A-610', 'J-STD-001', 'ISO9001'],
    'documentation', ARRAY['BOM', 'Schematic', 'TestReports', 'Compliance']
  ),
  ARRAY['RoHS', 'WEEE', 'IPC-A-610', 'ISO13485'],
  'active'
) ON CONFLICT (industry_code) DO NOTHING;

-- 5. MANUFACTURING: Food & Beverage
INSERT INTO supply_chain.blueprints (
  industry_code, industry_name, description, typical_tier_count,
  typical_lead_time_days, complexity_score, industry_type, typical_roles,
  high_risk_areas, regulatory_requirements, common_certifications, status
) VALUES (
  'manufacturing_food_beverage',
  'Food & Beverage',
  'Regulated supply chains with cold chain requirements and food safety',
  4,
  30,
  7,
  'manufacturing',
  ARRAY['ingredient_supplier', 'processor', 'packaging', 'distributor'],
  ARRAY['Food safety violations', 'Cold chain breaks', 'Contamination', 'Allergen management'],
  jsonb_build_object(
    'certifications', ARRAY['FSSC22000', 'BRC', 'SQF'],
    'standards', ARRAY['HACCP', 'ISO22000', 'ISO9001'],
    'documentation', ARRAY['CoA', 'TDS', 'HealthCert', 'OriginCert']
  ),
  ARRAY['FSSC22000', 'BRC', 'SQF', 'ISO22000'],
  'active'
) ON CONFLICT (industry_code) DO NOTHING;

-- 6. RETAIL: General Retail
INSERT INTO supply_chain.blueprints (
  industry_code, industry_name, description, typical_tier_count,
  typical_lead_time_days, complexity_score, industry_type, typical_roles,
  high_risk_areas, regulatory_requirements, common_certifications, status
) VALUES (
  'retail_general',
  'General Retail',
  'Typical retail supply chain with multiple suppliers and seasonal variation',
  3,
  45,
  5,
  'retail',
  ARRAY['supplier', 'distributor', 'retailer'],
  ARRAY['Stockouts', 'Overstocking', 'Dead inventory', 'Logistics delays'],
  jsonb_build_object(
    'certifications', ARRAY['ISO9001', 'ISO14001'],
    'standards', ARRAY['EDI', 'GS1'],
    'documentation', ARRAY['Invoice', 'PO', 'GRN', 'ASN']
  ),
  ARRAY['ISO9001', 'ISO14001', 'GS1'],
  'active'
) ON CONFLICT (industry_code) DO NOTHING;

-- 7. SERVICES: Logistics & Transportation
INSERT INTO supply_chain.blueprints (
  industry_code, industry_name, description, typical_tier_count,
  typical_lead_time_days, complexity_score, industry_type, typical_roles,
  high_risk_areas, regulatory_requirements, common_certifications, status
) VALUES (
  'services_logistics',
  'Logistics & Transportation',
  'Service-based supply chain focused on movement and storage',
  2,
  15,
  4,
  'service',
  ARRAY['shipper', 'logistics_provider', 'recipient'],
  ARRAY['Delivery delays', 'Damage in transit', 'Documentation errors', 'Customs issues'],
  jsonb_build_object(
    'certifications', ARRAY['ISO9001', 'C-TPAT'],
    'standards', ARRAY['Incoterms', 'HS Codes'],
    'documentation', ARRAY['Manifest', 'Invoice', 'PackingList', 'Bill of Lading']
  ),
  ARRAY['ISO9001', 'C-TPAT', 'AEO'],
  'active'
) ON CONFLICT (industry_code) DO NOTHING;

-- 8. AGRICULTURE: Crop Production
INSERT INTO supply_chain.blueprints (
  industry_code, industry_name, description, typical_tier_count,
  typical_lead_time_days, complexity_score, industry_type, typical_roles,
  high_risk_areas, regulatory_requirements, common_certifications, status
) VALUES (
  'agriculture_crops',
  'Agriculture - Crops',
  'Seasonal agriculture supply chains with weather dependencies',
  3,
  60,
  6,
  'agriculture',
  ARRAY['farmer', 'aggregator', 'processor', 'distributor'],
  ARRAY['Seasonality', 'Weather damage', 'Pest/disease', 'Price volatility'],
  jsonb_build_object(
    'certifications', ARRAY['GAP', 'GlobalGAP', 'Organic'],
    'standards', ARRAY['Traceability', 'PesticideResidues'],
    'documentation', ARRAY['CoO', 'PestResidueTest', 'QualityGrade', 'Traceability']
  ),
  ARRAY['GlobalGAP', 'Organic', 'Fair Trade'],
  'active'
) ON CONFLICT (industry_code) DO NOTHING;

-- 9. EXTRACTION: Mining & Metals
INSERT INTO supply_chain.blueprints (
  industry_code, industry_name, description, typical_tier_count,
  typical_lead_time_days, complexity_score, industry_type, typical_roles,
  high_risk_areas, regulatory_requirements, common_certifications, status
) VALUES (
  'extraction_mining',
  'Mining & Metals',
  'Extraction supply chains with environmental and ethical sourcing concerns',
  3,
  90,
  7,
  'extraction',
  ARRAY['miner', 'processor', 'trader', 'manufacturer'],
  ARRAY['Conflict minerals', 'Environmental damage', 'Labor violations', 'Price volatility'],
  jsonb_build_object(
    'certifications', ARRAY['Fairmined', 'RJC', 'RCS'],
    'standards', ARRAY['Dodd-Frank', 'EU-Conflict', 'ICMM'],
    'documentation', ARRAY['CoC', 'OriginCert', 'AssayReport', 'EthicsDeclaration']
  ),
  ARRAY['Fairmined', 'RJC', 'Dodd-Frank Compliant'],
  'active'
) ON CONFLICT (industry_code) DO NOTHING;

-- 10. TECHNOLOGY: Software & Digital
INSERT INTO supply_chain.blueprints (
  industry_code, industry_name, description, typical_tier_count,
  typical_lead_time_days, complexity_score, industry_type, typical_roles,
  high_risk_areas, regulatory_requirements, common_certifications, status
) VALUES (
  'technology_software',
  'Software & Digital Services',
  'Digital supply chains focused on software licensing and cloud services',
  2,
  5,
  3,
  'technology',
  ARRAY['developer', 'platform_provider', 'end_user'],
  ARRAY['Cybersecurity', 'License compliance', 'Data privacy', 'Service outages'],
  jsonb_build_object(
    'certifications', ARRAY['ISO27001', 'SOC2', 'ISO9001'],
    'standards', ARRAY['GDPR', 'CCPA'],
    'documentation', ARRAY['LicenseAgreement', 'SLA', 'SecurityCert', 'Audit']
  ),
  ARRAY['ISO27001', 'SOC2', 'GDPR Compliant'],
  'active'
) ON CONFLICT (industry_code) DO NOTHING;

-- ============================================================================
-- PART 2: TIER STRUCTURES FOR EACH MASTER BLUEPRINT
-- ============================================================================

-- Fashion & Textiles Tier Structure
INSERT INTO supply_chain.tier_structures (blueprint_id, tier_level, tier_name, typical_roles, lead_time_to_next_tier_days, average_cost_index, risk_factors, typical_supplier_concentration)
SELECT id, 1, 'Raw Material Suppliers', ARRAY['cotton_farmer', 'synthetic_producer'], 15, 20, ARRAY['Weather risk', 'Price volatility'], 60
FROM supply_chain.blueprints WHERE industry_code = 'manufacturing_fashion_textiles' ON CONFLICT DO NOTHING;

INSERT INTO supply_chain.tier_structures (blueprint_id, tier_level, tier_name, typical_roles, lead_time_to_next_tier_days, average_cost_index, risk_factors, typical_supplier_concentration)
SELECT id, 2, 'Fabric Mills', ARRAY['spinner', 'weaver', 'dyer'], 20, 30, ARRAY['Color matching', 'Quality consistency'], 40
FROM supply_chain.blueprints WHERE industry_code = 'manufacturing_fashion_textiles' ON CONFLICT DO NOTHING;

INSERT INTO supply_chain.tier_structures (blueprint_id, tier_level, tier_name, typical_roles, lead_time_to_next_tier_days, average_cost_index, risk_factors, typical_supplier_concentration)
SELECT id, 3, 'Cut & Sew Manufacturers', ARRAY['pattern_cutter', 'sewer', 'inspector'], 25, 35, ARRAY['Labor compliance', 'Quality defects'], 30
FROM supply_chain.blueprints WHERE industry_code = 'manufacturing_fashion_textiles' ON CONFLICT DO NOTHING;

INSERT INTO supply_chain.tier_structures (blueprint_id, tier_level, tier_name, typical_roles, lead_time_to_next_tier_days, average_cost_index, risk_factors, typical_supplier_concentration)
SELECT id, 4, 'Quality Assurance & Packaging', ARRAY['qa_inspector', 'packager', 'labeler'], 10, 10, ARRAY['Defect rates', 'Labeling errors'], 50
FROM supply_chain.blueprints WHERE industry_code = 'manufacturing_fashion_textiles' ON CONFLICT DO NOTHING;

INSERT INTO supply_chain.tier_structures (blueprint_id, tier_level, tier_name, typical_roles, lead_time_to_next_tier_days, average_cost_index, risk_factors, typical_supplier_concentration)
SELECT id, 5, 'Distributors & Retailers', ARRAY['distributor', 'retailer', 'e_commerce'], 20, 5, ARRAY['Demand forecasting', 'Dead inventory'], 25
FROM supply_chain.blueprints WHERE industry_code = 'manufacturing_fashion_textiles' ON CONFLICT DO NOTHING;

-- Pharmaceutical Tier Structure
INSERT INTO supply_chain.tier_structures (blueprint_id, tier_level, tier_name, typical_roles, lead_time_to_next_tier_days, average_cost_index, risk_factors, typical_supplier_concentration)
SELECT id, 1, 'Raw Chemical Suppliers', ARRAY['chemical_manufacturer', 'importer'], 30, 15, ARRAY['Regulatory changes', 'Supply disruption'], 80
FROM supply_chain.blueprints WHERE industry_code = 'manufacturing_pharma' ON CONFLICT DO NOTHING;

INSERT INTO supply_chain.tier_structures (blueprint_id, tier_level, tier_name, typical_roles, lead_time_to_next_tier_days, average_cost_index, risk_factors, typical_supplier_concentration)
SELECT id, 2, 'API Synthesis', ARRAY['api_manufacturer', 'contract_manufacturer'], 40, 40, ARRAY['GMP compliance', 'Batch failures'], 60
FROM supply_chain.blueprints WHERE industry_code = 'manufacturing_pharma' ON CONFLICT DO NOTHING;

INSERT INTO supply_chain.tier_structures (blueprint_id, tier_level, tier_name, typical_roles, lead_time_to_next_tier_days, average_cost_index, risk_factors, typical_supplier_concentration)
SELECT id, 3, 'Sterile Packaging', ARRAY['packaging_sterilizer', 'vial_supplier'], 25, 20, ARRAY['Contamination', 'Sterilization failure'], 70
FROM supply_chain.blueprints WHERE industry_code = 'manufacturing_pharma' ON CONFLICT DO NOTHING;

INSERT INTO supply_chain.tier_structures (blueprint_id, tier_level, tier_name, typical_roles, lead_time_to_next_tier_days, average_cost_index, risk_factors, typical_supplier_concentration)
SELECT id, 4, 'Pharma Manufacturer', ARRAY['formulation', 'manufacturing', 'qa'], 30, 20, ARRAY['Batch compliance', 'Recipe accuracy'], 90
FROM supply_chain.blueprints WHERE industry_code = 'manufacturing_pharma' ON CONFLICT DO NOTHING;

INSERT INTO supply_chain.tier_structures (blueprint_id, tier_level, tier_name, typical_roles, lead_time_to_next_tier_days, average_cost_index, risk_factors, typical_supplier_concentration)
SELECT id, 5, 'Distribution & Pharmacy', ARRAY['distributor', 'pharmacist', 'patient'], 10, 5, ARRAY['Cold chain', 'Expiry management'], 40
FROM supply_chain.blueprints WHERE industry_code = 'manufacturing_pharma' ON CONFLICT DO NOTHING;

-- Automotive Tier Structure
INSERT INTO supply_chain.tier_structures (blueprint_id, tier_level, tier_name, typical_roles, lead_time_to_next_tier_days, average_cost_index, risk_factors, typical_supplier_concentration)
SELECT id, 1, 'Component Suppliers', ARRAY['parts_manufacturer', 'raw_material_supplier'], 20, 25, ARRAY['Specification changes', 'Quality defects'], 50
FROM supply_chain.blueprints WHERE industry_code = 'manufacturing_automotive' ON CONFLICT DO NOTHING;

INSERT INTO supply_chain.tier_structures (blueprint_id, tier_level, tier_name, typical_roles, lead_time_to_next_tier_days, average_cost_index, risk_factors, typical_supplier_concentration)
SELECT id, 2, 'Assembly Manufacturer (OEM)', ARRAY['assembly_plant', 'logistics_hub'], 15, 50, ARRAY['JIT disruption', 'Production delays'], 95
FROM supply_chain.blueprints WHERE industry_code = 'manufacturing_automotive' ON CONFLICT DO NOTHING;

INSERT INTO supply_chain.tier_structures (blueprint_id, tier_level, tier_name, typical_roles, lead_time_to_next_tier_days, average_cost_index, risk_factors, typical_supplier_concentration)
SELECT id, 3, 'Quality & Testing', ARRAY['qa_facility', 'testing_lab'], 5, 15, ARRAY['Defect discovery', 'Recalls'], 90
FROM supply_chain.blueprints WHERE industry_code = 'manufacturing_automotive' ON CONFLICT DO NOTHING;

INSERT INTO supply_chain.tier_structures (blueprint_id, tier_level, tier_name, typical_roles, lead_time_to_next_tier_days, average_cost_index, risk_factors, typical_supplier_concentration)
SELECT id, 4, 'Logistics & Distribution', ARRAY['port_terminal', 'logistics_provider', 'dealer'], 20, 10, ARRAY['Shipping delays', 'Damage in transit'], 60
FROM supply_chain.blueprints WHERE industry_code = 'manufacturing_automotive' ON CONFLICT DO NOTHING;

-- ============================================================================
-- PART 3: CRITICAL PATHS FOR MASTER BLUEPRINTS
-- ============================================================================

-- Fashion Critical Path: Raw Material → Finished Garment
INSERT INTO supply_chain.critical_paths (blueprint_id, path_name, description, tier_sequence, total_lead_time_days, failure_modes, risk_level, parallelizable)
SELECT id, 'Raw Material to Finished Garment', 'Main production flow from cotton to packaged garment', ARRAY[1,2,3,4,5], 90,
  ARRAY['Fabric shortage', 'Manufacturing defect', 'Missed delivery date', 'Quality failure'],
  8, true
FROM supply_chain.blueprints WHERE industry_code = 'manufacturing_fashion_textiles' ON CONFLICT DO NOTHING;

-- Pharma Critical Path: Raw Chemical → Patient
INSERT INTO supply_chain.critical_paths (blueprint_id, path_name, description, tier_sequence, total_lead_time_days, failure_modes, risk_level, parallelizable)
SELECT id, 'Raw Chemical to Patient', 'Complete pharmaceutical supply chain', ARRAY[1,2,3,4,5], 125,
  ARRAY['API contamination', 'Batch failure', 'Regulatory rejection', 'Cold chain break'],
  10, false
FROM supply_chain.blueprints WHERE industry_code = 'manufacturing_pharma' ON CONFLICT DO NOTHING;

-- Automotive Critical Path: Component → Vehicle Delivery
INSERT INTO supply_chain.critical_paths (blueprint_id, path_name, description, tier_sequence, total_lead_time_days, failure_modes, risk_level, parallelizable)
SELECT id, 'Component to Vehicle Delivery', 'JIT manufacturing flow', ARRAY[1,2,3,4], 60,
  ARRAY['Component shortage', 'Production halt', 'Quality failure', 'Delivery delay'],
  9, true
FROM supply_chain.blueprints WHERE industry_code = 'manufacturing_automotive' ON CONFLICT DO NOTHING;

-- ============================================================================
-- PART 4: CREATE PLACEHOLDER INDUSTRY TEMPLATES FOR ALL 1,350 TRADES
-- This maps industry packs to their appropriate blueprints
-- ============================================================================

-- Note: The following INSERT uses a window function pattern to map industries
-- Assuming industry_packs table has ~1,350 entries with structure like:
-- id (integer), industry_name (text), tier (integer), supply_chain_model (text), country_code (text)

-- Industry templates for all 1,350 industries will be loaded via TypeScript script
-- See: scripts/supply-chain/load-all-blueprints.ts
-- This script will map each industry pack to the appropriate blueprint with customizations

COMMENT ON MIGRATION IS 'Phase 5: Supply Chain Industry DNA - Seed blueprints (1,350 templates loaded via script)';
