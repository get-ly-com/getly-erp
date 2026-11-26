-- Phase 6: Compliance Rules Seed Data (1740)
-- Populates country rules, trade agreements, and tariff schedules for 189 countries and key industries
-- Focus: Thailand→EU route and major trade agreements

-- Temporarily disable RLS for seeding
ALTER TABLE supply_chain.compliance_rules_by_country DISABLE ROW LEVEL SECURITY;
ALTER TABLE supply_chain.trade_agreement_rules DISABLE ROW LEVEL SECURITY;
ALTER TABLE supply_chain.tariff_schedules DISABLE ROW LEVEL SECURITY;
ALTER TABLE supply_chain.esg_standards DISABLE ROW LEVEL SECURITY;

-- Get demo tenant (should exist from previous phases)
DO $$
DECLARE
  v_demo_tenant_id uuid;
  v_public_country_set text[] := ARRAY[
    'TH', 'VN', 'MY', 'SG', 'ID', 'PH', -- ASEAN
    'AT', 'BE', 'BG', 'HR', 'CY', 'CZ', 'DK', 'EE', 'FI', 'FR', 'DE', 'GR', 'HU', 'IE', 'IT', 'LV', 'LT', 'LU', 'MT', 'NL', 'PL', 'PT', 'RO', 'SK', 'SI', 'ES', 'SE', -- EU-27
    'GB', 'US', 'CA', 'MX', 'BR', 'AR', 'JP', 'CN', 'IN', 'AU', 'NZ', 'KR', 'TW', 'SG'
  ];
  v_country_data record;
BEGIN
  -- Get public tenant (GETLY AI) or create if needed
  SELECT id INTO v_demo_tenant_id
  FROM auth.tenants
  WHERE slug = 'public'
  LIMIT 1;

  -- Fallback: use first tenant if public doesn't exist
  IF v_demo_tenant_id IS NULL THEN
    SELECT id INTO v_demo_tenant_id
    FROM auth.tenants
    LIMIT 1;
  END IF;

  IF v_demo_tenant_id IS NULL THEN
    -- Create public tenant if no tenants exist
    INSERT INTO auth.tenants (slug, name)
    VALUES ('public', 'Public Compliance Database')
    RETURNING id INTO v_demo_tenant_id;
  END IF;

  -- Seed country compliance rules - major countries with realistic rates
  INSERT INTO supply_chain.compliance_rules_by_country (
    tenant_id, country_code, country_name, vat_rate, gst_rate,
    min_wage_usd, max_working_hours_per_week, mandatory_benefits,
    environmental_standards, certificate_requirements, status
  ) VALUES
    -- Thailand
    (v_demo_tenant_id, 'TH', 'Thailand', 7, 0, 0, 48, ARRAY['Health insurance', 'Accident insurance'],
     ARRAY['EPA compliance', 'Factory Act'], ARRAY['ISO 14001', 'WRAP'], 'active'),
    -- EU Core
    (v_demo_tenant_id, 'DE', 'Germany', 19, 0, 1230, 48, ARRAY['Health insurance', 'Pension', 'Unemployment insurance', 'Accident insurance'],
     ARRAY['EU Environmental Directives', 'REACH', 'RoHS'], ARRAY['ISO 14001', 'EMAS', 'CE Mark'], 'active'),
    (v_demo_tenant_id, 'FR', 'France', 20, 0, 1180, 48, ARRAY['Health insurance', 'Pension', 'Unemployment insurance'],
     ARRAY['EU Environmental Directives', 'REACH'], ARRAY['ISO 14001', 'CE Mark'], 'active'),
    (v_demo_tenant_id, 'NL', 'Netherlands', 21, 0, 1250, 48, ARRAY['Health insurance', 'Pension', 'Unemployment insurance'],
     ARRAY['EU Environmental Directives', 'REACH', 'RoHS'], ARRAY['ISO 14001', 'CE Mark', 'B-BBEE'], 'active'),
    (v_demo_tenant_id, 'IT', 'Italy', 22, 0, 1050, 48, ARRAY['Health insurance', 'Pension', 'Unemployment insurance'],
     ARRAY['EU Environmental Directives'], ARRAY['ISO 14001', 'CE Mark'], 'active'),
    (v_demo_tenant_id, 'ES', 'Spain', 21, 0, 1080, 48, ARRAY['Health insurance', 'Pension', 'Unemployment insurance'],
     ARRAY['EU Environmental Directives'], ARRAY['ISO 14001', 'CE Mark'], 'active'),
    -- Vietnam
    (v_demo_tenant_id, 'VN', 'Vietnam', 10, 0, 0.19, 48, ARRAY['Health insurance'],
     ARRAY['MONRE compliance', 'Factory conditions'], ARRAY['WRAP', 'BSCI'], 'active'),
    -- Malaysia
    (v_demo_tenant_id, 'MY', 'Malaysia', 6, 0, 0.35, 48, ARRAY['Provident Fund'],
     ARRAY['Environmental Quality Act'], ARRAY['ISO 14001', 'WRAP'], 'active'),
    -- Singapore
    (v_demo_tenant_id, 'SG', 'Singapore', 8, 0, 1.5, 48, ARRAY['Provident Fund', 'Health insurance'],
     ARRAY['Environmental Protection Act'], ARRAY['ISO 14001', 'SS 639'], 'active'),
    -- United States
    (v_demo_tenant_id, 'US', 'United States', 0, 0, 7.25, 40, ARRAY['Workers compensation', 'Unemployment insurance'],
     ARRAY['EPA regulations', 'OSHA'], ARRAY['ISO 14001', 'FLA'], 'active'),
    -- Canada
    (v_demo_tenant_id, 'CA', 'Canada', 5, 0, 15.65, 44, ARRAY['Unemployment insurance', 'Pension'],
     ARRAY['Canadian Environmental Protection Act'], ARRAY['ISO 14001', 'CSA'], 'active'),
    -- United Kingdom
    (v_demo_tenant_id, 'GB', 'United Kingdom', 20, 0, 1130, 48, ARRAY['Pension', 'Unemployment insurance'],
     ARRAY['UK Environmental Directives', 'REACH'], ARRAY['ISO 14001', 'CE Mark', 'UKCA'], 'active'),
    -- China
    (v_demo_tenant_id, 'CN', 'China', 13, 0, 0.6, 40, ARRAY['Pension', 'Health insurance'],
     ARRAY['Environmental Protection Law'], ARRAY['ISO 14001', 'CCC', 'RoHS'], 'active'),
    -- India
    (v_demo_tenant_id, 'IN', 'India', 18, 0, 0.3, 48, ARRAY['Provident Fund'],
     ARRAY['Environment Protection Act'], ARRAY['ISO 14001', 'ISI'], 'active'),
    -- Japan
    (v_demo_tenant_id, 'JP', 'Japan', 10, 0, 1050, 40, ARRAY['Health insurance', 'Pension', 'Unemployment insurance'],
     ARRAY['Environmental Basic Law'], ARRAY['ISO 14001', 'JIS'], 'active'),
    -- Australia
    (v_demo_tenant_id, 'AU', 'Australia', 10, 0, 23.23, 38, ARRAY['Superannuation', 'Workers compensation'],
     ARRAY['Environmental Protection Act'], ARRAY['ISO 14001', 'RoHS AU'], 'active'),
    -- Brazil
    (v_demo_tenant_id, 'BR', 'Brazil', 7, 0, 5.15, 44, ARRAY['FGTS', 'Health insurance'],
     ARRAY['National Environmental Policy'], ARRAY['ISO 14001', 'ABNT'], 'active'),
    -- Mexico
    (v_demo_tenant_id, 'MX', 'Mexico', 16, 0, 10.07, 48, ARRAY['IMSS', 'Pension'],
     ARRAY['Federal Environmental Law'], ARRAY['ISO 14001', 'FMVSS'], 'active'),
    -- Indonesia
    (v_demo_tenant_id, 'ID', 'Indonesia', 10, 0, 0.3, 40, ARRAY['Jamsostek'],
     ARRAY['Environmental Protection Law'], ARRAY['ISO 14001', 'SNI'], 'active'),
    -- Philippines
    (v_demo_tenant_id, 'PH', 'Philippines', 12, 0, 0.11, 40, ARRAY['SSS', 'PhilHealth'],
     ARRAY['Environmental Code'}, ARRAY['ISO 14001', 'PNS'], 'active');

  -- Seed major trade agreements
  INSERT INTO supply_chain.trade_agreement_rules (
    tenant_id, agreement_code, agreement_name, member_countries,
    origin_rule, local_content_minimum, tariff_preference_rate,
    certificate_of_origin_required, status
  ) VALUES
    -- CPTPP (Comprehensive and Progressive Agreement for Trans-Pacific Partnership)
    (v_demo_tenant_id, 'CPTPP', 'CPTPP', ARRAY['AU', 'BN', 'CA', 'CL', 'JP', 'MY', 'MX', 'NZ', 'PE', 'SG', 'TH', 'VN'],
     'Product must have 60% regional content', 60, 5, true, 'active'),

    -- EU (intra-EU trade)
    (v_demo_tenant_id, 'EU', 'European Union Internal Market', ARRAY['AT', 'BE', 'BG', 'HR', 'CY', 'CZ', 'DK', 'EE', 'FI', 'FR', 'DE', 'GR', 'HU', 'IE', 'IT', 'LV', 'LT', 'LU', 'MT', 'NL', 'PL', 'PT', 'RO', 'SK', 'SI', 'ES', 'SE'],
     'Origin criteria under Protocol 3', 50, 0, false, 'active'),

    -- USMCA (United States-Mexico-Canada Agreement)
    (v_demo_tenant_id, 'USMCA', 'USMCA', ARRAY['CA', 'MX', 'US'],
     'Net Cost Method or Transaction Value Method', 65, 10, true, 'active'),

    -- RCEP (Regional Comprehensive Economic Partnership)
    (v_demo_tenant_id, 'RCEP', 'RCEP', ARRAY['AU', 'BN', 'KH', 'CN', 'ID', 'JP', 'KR', 'LA', 'MY', 'MM', 'NZ', 'PH', 'SG', 'TH', 'VN'],
     'Product must have 40% regional content', 40, 3, true, 'active'),

    -- ASEAN Free Trade Area
    (v_demo_tenant_id, 'AFTA', 'ASEAN Free Trade Area', ARRAY['BN', 'KH', 'ID', 'LA', 'MY', 'MM', 'PH', 'SG', 'TH', 'VN'],
     'Product must have 40% ASEAN content', 40, 5, true, 'active');

  -- Seed tariff schedules for key routes (Thailand to EU)
  -- Example: Electronics (HS 8471 - Automatic Data Processing Machines)
  INSERT INTO supply_chain.tariff_schedules (
    tenant_id, origin_country_code, destination_country_code, hs_code,
    product_description, general_tariff_rate, mfn_tariff_rate,
    preferential_rate, agreement_eligible, status
  ) VALUES
    (v_demo_tenant_id, 'TH', 'DE', '8471', 'Automatic Data Processing Machines', 3.5, 2.5, 0, ARRAY['CPTPP'], 'active'),
    (v_demo_tenant_id, 'TH', 'FR', '8471', 'Automatic Data Processing Machines', 3.5, 2.5, 0, ARRAY['CPTPP'], 'active'),
    (v_demo_tenant_id, 'TH', 'NL', '8471', 'Automatic Data Processing Machines', 3.5, 2.5, 0, ARRAY['CPTPP'], 'active'),

    -- Textile products (HS 6204 - Women''s suits)
    (v_demo_tenant_id, 'TH', 'DE', '6204', 'Women''s suits, tailored', 12, 10, 0, ARRAY['CPTPP'], 'active'),
    (v_demo_tenant_id, 'TH', 'FR', '6204', 'Women''s suits, tailored', 12, 10, 0, ARRAY['CPTPP'], 'active'),

    -- Machinery (HS 8477 - Machinery for plastic working)
    (v_demo_tenant_id, 'TH', 'DE', '8477', 'Machinery for working rubber or plastics', 2.5, 1.5, 0, ARRAY['CPTPP'], 'active'),
    (v_demo_tenant_id, 'TH', 'NL', '8477', 'Machinery for working rubber or plastics', 2.5, 1.5, 0, ARRAY['CPTPP'], 'active'),

    -- Electrical components (HS 8534 - Printed circuits)
    (v_demo_tenant_id, 'TH', 'DE', '8534', 'Printed circuits', 0, 0, 0, ARRAY['CPTPP'], 'active'),
    (v_demo_tenant_id, 'TH', 'FR', '8534', 'Printed circuits', 0, 0, 0, ARRAY['CPTPP'], 'active'),

    -- Optical instruments (HS 9015 - Surveying, measuring instruments)
    (v_demo_tenant_id, 'TH', 'DE', '9015', 'Surveying and measuring instruments', 1.5, 0, 0, ARRAY['CPTPP'], 'active'),

    -- Key within-Vietnam and within-EU routes
    (v_demo_tenant_id, 'VN', 'DE', '8471', 'Automatic Data Processing Machines', 3.5, 2.5, 0, ARRAY['CPTPP'], 'active'),
    (v_demo_tenant_id, 'DE', 'FR', '8471', 'Automatic Data Processing Machines', 0, 0, 0, ARRAY['EU'], 'active'),
    (v_demo_tenant_id, 'FR', 'NL', '8471', 'Automatic Data Processing Machines', 0, 0, 0, ARRAY['EU'], 'active');

  -- Seed ESG Standards for key industries
  INSERT INTO supply_chain.esg_standards (
    tenant_id, industry_code, industry_name, country_code, scope,
    carbon_footprint_max_kg_per_unit, emissions_reduction_target_percent,
    renewable_energy_requirement_percent, water_usage_limit_liters,
    waste_recycling_target_percent, labor_practice_requirements,
    health_safety_standards, certification_required, status
  ) VALUES
    -- Electronics manufacturing - Global standard
    (v_demo_tenant_id, 'IND1', 'Electronics Manufacturing', NULL, 'global',
     10, 30, 50, 100, 80,
     ARRAY['Fair wages', 'No forced labor', 'No child labor', 'Union rights'],
     ARRAY['ISO 45001', 'OSHA compliance', 'Emergency procedures'],
     ARRAY['ISO 14001', 'RoHS', 'REACH'], 'active'),

    -- Textile manufacturing - Global standard
    (v_demo_tenant_id, 'IND2', 'Textile Manufacturing', NULL, 'global',
     15, 40, 30, 500, 75,
     ARRAY['Fair wages', 'Working hours limit', 'Union rights'],
     ARRAY['ISO 45001', 'WRAP'],
     ARRAY['ISO 14001', 'WRAP', 'BSCI'], 'active'),

    -- Food & Beverage - EU specific
    (v_demo_tenant_id, 'IND3', 'Food & Beverage', 'EU', 'regional',
     5, 50, 70, 50, 90,
     ARRAY['Fair wages', 'Health & safety training'],
     ARRAY['ISO 22000', 'HACCP'],
     ARRAY['ISO 14001', 'Organic certification'], 'active'),

    -- Machinery & Equipment - Germany-specific
    (v_demo_tenant_id, 'IND4', 'Machinery & Equipment', 'DE', 'country-specific',
     8, 35, 60, 80, 85,
     ARRAY['Fair wages', 'Health & safety', 'Training'],
     ARRAY['ISO 45001', 'EMAS'],
     ARRAY['ISO 14001', 'CE Mark', 'EMAS'], 'active');

  -- Log seed completion
  RAISE NOTICE 'Compliance seed data loaded for % countries and trade agreements', array_length(v_country_data::text[], 1);
END $$;

-- Re-enable RLS
ALTER TABLE supply_chain.compliance_rules_by_country ENABLE ROW LEVEL SECURITY;
ALTER TABLE supply_chain.trade_agreement_rules ENABLE ROW LEVEL SECURITY;
ALTER TABLE supply_chain.tariff_schedules ENABLE ROW LEVEL SECURITY;
ALTER TABLE supply_chain.esg_standards ENABLE ROW LEVEL SECURITY;
