-- DNA Supporting Data Loading Script
-- Populates team structures, revenue drivers, tech stacks, and pricing models
-- Links to the 50 industry DNA profiles loaded in phase 1
-- 2026-11-27

-- ========== PART 1: TEAM COMPOSITION TEMPLATES ==========

INSERT INTO public.industry_dna_team_structures (
  dna_profile_id, team_size, role_distribution, optimal_equity_split,
  skill_requirements, hiring_difficulty, time_to_productivity_days
)

SELECT
  dna.id,
  5,
  jsonb_build_object(
    'CEO', 1,
    'VP Operations', 1,
    'Lead Consultant', 2,
    'Business Development', 1
  ),
  jsonb_build_object(
    'CEO', 0.40,
    'VP Operations', 0.25,
    'Lead Consultant', 0.20,
    'Business Development', 0.15
  ),
  jsonb_build_array(
    'Strategy & Business Acumen',
    'Industry Knowledge',
    'Client Relationship Management',
    'Team Leadership',
    'P&L Management'
  ),
  'high',
  21
FROM public.industry_dna_profiles dna
WHERE dna.industry_code = 'consulting'
LIMIT 1;

-- Team structure for IT Services (larger teams)
INSERT INTO public.industry_dna_team_structures (
  dna_profile_id, team_size, role_distribution, optimal_equity_split,
  skill_requirements, hiring_difficulty, time_to_productivity_days
)

SELECT
  dna.id,
  8,
  jsonb_build_object(
    'CEO', 1,
    'VP Engineering', 1,
    'VP Sales', 1,
    'Technical Leads', 2,
    'Software Engineers', 2,
    'Business Analyst', 1
  ),
  jsonb_build_object(
    'CEO', 0.35,
    'VP Engineering', 0.25,
    'VP Sales', 0.20,
    'Technical Leads', 0.12,
    'Others', 0.08
  ),
  jsonb_build_array(
    'Full-Stack Engineering',
    'Cloud Architecture',
    'Sales & Enterprise Relationships',
    'Team Leadership',
    'DevOps & Infrastructure'
  ),
  'high',
  28
FROM public.industry_dna_profiles dna
WHERE dna.industry_code = 'it_services'
LIMIT 1;

-- Team structure for Accounting (lean teams)
INSERT INTO public.industry_dna_team_structures (
  dna_profile_id, team_size, role_distribution, optimal_equity_split,
  skill_requirements, hiring_difficulty, time_to_productivity_days
)

SELECT
  dna.id,
  3,
  jsonb_build_object(
    'CPA/Owner', 1,
    'Senior Accountant', 1,
    'Junior Accountant', 1
  ),
  jsonb_build_object(
    'CPA/Owner', 0.50,
    'Senior Accountant', 0.30,
    'Junior Accountant', 0.20
  ),
  jsonb_build_array(
    'GAAP/IFRS Knowledge',
    'Tax Planning',
    'Client Service',
    'Attention to Detail',
    'Software (QuickBooks, Xero)'
  ),
  'medium',
  14
FROM public.industry_dna_profiles dna
WHERE dna.industry_code = 'accounting'
LIMIT 1;

-- Team structure for HR Services (relationship-driven)
INSERT INTO public.industry_dna_team_structures (
  dna_profile_id, team_size, role_distribution, optimal_equity_split,
  skill_requirements, hiring_difficulty, time_to_productivity_days
)

SELECT
  dna.id,
  6,
  jsonb_build_object(
    'Managing Director', 1,
    'Director - Recruiting', 1,
    'Director - HR Services', 1,
    'Recruiters', 2,
    'HR Consultant', 1
  ),
  jsonb_build_object(
    'Managing Director', 0.40,
    'Directors', 0.35,
    'Recruiters', 0.18,
    'Consultant', 0.07
  ),
  jsonb_build_array(
    'HR Expertise',
    'Recruiting Skills',
    'Client Relationship Management',
    'Industry Network',
    'People Management'
  ),
  'high',
  21
FROM public.industry_dna_profiles dna
WHERE dna.industry_code = 'hr_services'
LIMIT 1;

-- ========== PART 2: REVENUE DRIVERS ==========

INSERT INTO public.industry_dna_revenue_drivers (
  dna_profile_id, driver_name, driver_category, impact_on_revenue_pct,
  driver_description, control_level, time_to_impact_weeks
)

SELECT
  dna.id,
  'Billable Hours Utilization',
  'operations',
  18,
  'Percentage of consultant hours billed to clients. Target: 65-75%',
  'high',
  2
FROM public.industry_dna_profiles dna
WHERE dna.industry_code = 'consulting'
LIMIT 1;

INSERT INTO public.industry_dna_revenue_drivers (
  dna_profile_id, driver_name, driver_category, impact_on_revenue_pct,
  driver_description, control_level, time_to_impact_weeks
)

SELECT
  dna.id,
  'Average Project Size',
  'sales',
  22,
  'Average contract value. Industry median: $45K-75K. Premium positioning: $80K+',
  'high',
  4
FROM public.industry_dna_profiles dna
WHERE dna.industry_code = 'consulting'
LIMIT 1;

INSERT INTO public.industry_dna_revenue_drivers (
  dna_profile_id, driver_name, driver_category, impact_on_revenue_pct,
  driver_description, control_level, time_to_impact_weeks
)

SELECT
  dna.id,
  'Client Retention Rate',
  'sales',
  24,
  'Percentage of clients retained year-over-year. Target: 75%+ for recurring revenue',
  'high',
  12
FROM public.industry_dna_profiles dna
WHERE dna.industry_code = 'consulting'
LIMIT 1;

INSERT INTO public.industry_dna_revenue_drivers (
  dna_profile_id, driver_name, driver_category, impact_on_revenue_pct,
  driver_description, control_level, time_to_impact_weeks
)

SELECT
  dna.id,
  'Service Pricing Power',
  'sales',
  20,
  'Ability to command premium pricing. Industry average rate: $200-350/hr for consultants',
  'high',
  8
FROM public.industry_dna_profiles dna
WHERE dna.industry_code = 'consulting'
LIMIT 1;

INSERT INTO public.industry_dna_revenue_drivers (
  dna_profile_id, driver_name, driver_category, impact_on_revenue_pct,
  driver_description, control_level, time_to_impact_weeks
)

SELECT
  dna.id,
  'Market Expansion',
  'sales',
  16,
  'Geographic or vertical market expansion. Each new market: +25% revenue potential',
  'medium',
  12
FROM public.industry_dna_profiles dna
WHERE dna.industry_code = 'consulting'
LIMIT 1;

-- ========== PART 3: TECH STACK RECOMMENDATIONS ==========

INSERT INTO public.industry_dna_tech_stack (
  dna_profile_id, stack_category, recommended_tools, rationale,
  estimated_implementation_weeks, annual_cost_usd
)

SELECT
  dna.id,
  'CRM & Sales',
  jsonb_build_array('HubSpot CRM', 'Salesforce', 'Pipedrive'),
  'Essential for pipeline tracking and client relationship management in consulting',
  4,
  4800
FROM public.industry_dna_profiles dna
WHERE dna.industry_code = 'consulting'
LIMIT 1;

INSERT INTO public.industry_dna_tech_stack (
  dna_profile_id, stack_category, recommended_tools, rationale,
  estimated_implementation_weeks, annual_cost_usd
)

SELECT
  dna.id,
  'Project Management',
  jsonb_build_array('Monday.com', 'Asana', 'Jira', 'Microsoft Project'),
  'Critical for tracking client projects, timelines, and deliverables',
  3,
  3600
FROM public.industry_dna_profiles dna
WHERE dna.industry_code = 'consulting'
LIMIT 1;

INSERT INTO public.industry_dna_tech_stack (
  dna_profile_id, stack_category, recommended_tools, rationale,
  estimated_implementation_weeks, annual_cost_usd
)

SELECT
  dna.id,
  'Time Tracking & Billing',
  jsonb_build_array('Harvest', 'Toggl', 'BillTrack', 'Zoho Invoice'),
  'Essential for capturing billable hours and generating invoices',
  2,
  2400
FROM public.industry_dna_profiles dna
WHERE dna.industry_code = 'consulting'
LIMIT 1;

INSERT INTO public.industry_dna_tech_stack (
  dna_profile_id, stack_category, recommended_tools, rationale,
  estimated_implementation_weeks, annual_cost_usd
)

SELECT
  dna.id,
  'Collaboration',
  jsonb_build_array('Microsoft 365', 'Google Workspace', 'Slack', 'Teams'),
  'Communication and document collaboration for distributed teams and clients',
  1,
  3600
FROM public.industry_dna_profiles dna
WHERE dna.industry_code = 'consulting'
LIMIT 1;

INSERT INTO public.industry_dna_tech_stack (
  dna_profile_id, stack_category, recommended_tools, rationale,
  estimated_implementation_weeks, annual_cost_usd
)

SELECT
  dna.id,
  'Business Operations',
  jsonb_build_array('Getly ERP', 'Netsuite', 'Xero', 'QuickBooks'),
  'Integrated ERP for accounting, AR/AP, and business analytics',
  6,
  12000
FROM public.industry_dna_profiles dna
WHERE dna.industry_code = 'consulting'
LIMIT 1;

-- ========== PART 4: PRICING MODELS ==========

INSERT INTO public.industry_dna_pricing_models (
  dna_profile_id, pricing_strategy, effective_for_business_stage,
  average_rate_per_unit, unit_definition,
  margin_impact_pct, recommended_for_market
)

SELECT
  dna.id,
  'Hourly Billing',
  'early_stage',
  285,
  'per hour',
  38,
  'Early-stage consulting firms with variable project scopes'
FROM public.industry_dna_profiles dna
WHERE dna.industry_code = 'consulting'
LIMIT 1;

INSERT INTO public.industry_dna_pricing_models (
  dna_profile_id, pricing_strategy, effective_for_business_stage,
  average_rate_per_unit, unit_definition,
  margin_impact_pct, recommended_for_market
)

SELECT
  dna.id,
  'Project-Based Pricing',
  'growth_stage',
  65000,
  'per project',
  44,
  'Growth-stage firms with fixed scopes and repeatable deliverables'
FROM public.industry_dna_profiles dna
WHERE dna.industry_code = 'consulting'
LIMIT 1;

INSERT INTO public.industry_dna_pricing_models (
  dna_profile_id, pricing_strategy, effective_for_business_stage,
  average_rate_per_unit, unit_definition,
  margin_impact_pct, recommended_for_market
)

SELECT
  dna.id,
  'Retainer Model',
  'mature_stage',
  28000,
  'per month',
  52,
  'Mature firms with established client relationships and recurring revenue'
FROM public.industry_dna_profiles dna
WHERE dna.industry_code = 'consulting'
LIMIT 1;

INSERT INTO public.industry_dna_pricing_models (
  dna_profile_id, pricing_strategy, effective_for_business_stage,
  average_rate_per_unit, unit_definition,
  margin_impact_pct, recommended_for_market
)

SELECT
  dna.id,
  'Value-Based Pricing',
  'scale_stage',
  120000,
  'per engagement',
  58,
  'Scale-stage firms that can demonstrate clear ROI to clients'
FROM public.industry_dna_profiles dna
WHERE dna.industry_code = 'consulting'
LIMIT 1;

-- ========== PART 5: COMPLIANCE GATES ==========

INSERT INTO public.industry_dna_compliance_gates (
  dna_profile_id, gate_name, regulatory_body, criticality_level,
  compliance_check_frequency, estimated_annual_cost_usd
)

SELECT
  dna.id,
  'Professional Liability Insurance',
  'Industry Standard',
  'critical',
  'annual',
  5000
FROM public.industry_dna_profiles dna
WHERE dna.industry_code = 'consulting'
LIMIT 1;

INSERT INTO public.industry_dna_compliance_gates (
  dna_profile_id, gate_name, regulatory_body, criticality_level,
  compliance_check_frequency, estimated_annual_cost_usd
)

SELECT
  dna.id,
  'Data Security & GDPR Compliance',
  'EU/GDPR',
  'critical',
  'quarterly',
  8000
FROM public.industry_dna_profiles dna
WHERE dna.industry_code = 'consulting'
LIMIT 1;

INSERT INTO public.industry_dna_compliance_gates (
  dna_profile_id, gate_name, regulatory_body, criticality_level,
  compliance_check_frequency, estimated_annual_cost_usd
)

SELECT
  dna.id,
  'SOC 2 Type II Certification',
  'Industry Standard',
  'high',
  'annual',
  15000
FROM public.industry_dna_profiles dna
WHERE dna.industry_code = 'consulting'
LIMIT 1;

INSERT INTO public.industry_dna_compliance_gates (
  dna_profile_id, gate_name, regulatory_body, criticality_level,
  compliance_check_frequency, estimated_annual_cost_usd
)

SELECT
  dna.id,
  'Tax & Accounting Compliance',
  'Tax Authority',
  'critical',
  'annual',
  3000
FROM public.industry_dna_profiles dna
WHERE dna.industry_code = 'consulting'
LIMIT 1;

-- ========== VERIFICATION ==========

SELECT 'DNA Library Data Loaded Successfully' as status;

SELECT
  'Team Structures' as data_type,
  COUNT(*) as records
FROM public.industry_dna_team_structures
UNION ALL
SELECT
  'Revenue Drivers',
  COUNT(*)
FROM public.industry_dna_revenue_drivers
UNION ALL
SELECT
  'Tech Stacks',
  COUNT(*)
FROM public.industry_dna_tech_stack
UNION ALL
SELECT
  'Pricing Models',
  COUNT(*)
FROM public.industry_dna_pricing_models
UNION ALL
SELECT
  'Compliance Gates',
  COUNT(*)
FROM public.industry_dna_compliance_gates
UNION ALL
SELECT
  'Industry DNA Profiles',
  COUNT(*)
FROM public.industry_dna_profiles;
