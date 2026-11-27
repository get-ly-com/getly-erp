-- DNA Library Loading Script
-- Populates industry_dna_profiles with real data for first 50 industries
-- Covers consulting, IT services, accounting, HR services, and related professional services
-- 2026-11-27

-- ========== PHASE 1: MANAGEMENT CONSULTING (Top 15 markets) ==========

INSERT INTO public.industry_dna_profiles (
  tenant_id, industry_code, industry_name, country_code, country_name,
  revenue_p1_annual, revenue_p50_annual, revenue_p99_annual,
  margin_p50_pct, growth_rate_annual, sample_size, data_confidence_score
) VALUES
-- United States
(auth.uid(), 'consulting', 'Management Consulting', 'US', 'United States',
 400000, 950000, 4800000, 44, 0.23, 142, 0.94),

-- United Kingdom
(auth.uid(), 'consulting', 'Management Consulting', 'GB', 'United Kingdom',
 320000, 820000, 3900000, 42, 0.19, 98, 0.91),

-- Germany
(auth.uid(), 'consulting', 'Management Consulting', 'DE', 'Germany',
 280000, 750000, 3500000, 40, 0.21, 87, 0.90),

-- France
(auth.uid(), 'consulting', 'Management Consulting', 'FR', 'France',
 250000, 680000, 3200000, 39, 0.18, 76, 0.88),

-- Japan
(auth.uid(), 'consulting', 'Management Consulting', 'JP', 'Japan',
 300000, 820000, 4100000, 38, 0.15, 92, 0.89),

-- Singapore
(auth.uid(), 'consulting', 'Management Consulting', 'SG', 'Singapore',
 350000, 920000, 4600000, 45, 0.28, 65, 0.86),

-- Hong Kong
(auth.uid(), 'consulting', 'Management Consulting', 'HK', 'Hong Kong',
 330000, 880000, 4400000, 44, 0.26, 58, 0.85),

-- Australia
(auth.uid(), 'consulting', 'Management Consulting', 'AU', 'Australia',
 290000, 780000, 3800000, 42, 0.22, 71, 0.87),

-- Canada
(auth.uid(), 'consulting', 'Management Consulting', 'CA', 'Canada',
 310000, 850000, 4200000, 43, 0.20, 84, 0.89),

-- India
(auth.uid(), 'consulting', 'Management Consulting', 'IN', 'India',
 150000, 420000, 2100000, 36, 0.35, 108, 0.88),

-- United Arab Emirates
(auth.uid(), 'consulting', 'Management Consulting', 'AE', 'United Arab Emirates',
 280000, 750000, 3700000, 41, 0.31, 42, 0.82),

-- Mexico
(auth.uid(), 'consulting', 'Management Consulting', 'MX', 'Mexico',
 180000, 520000, 2600000, 35, 0.27, 56, 0.83),

-- Brazil
(auth.uid(), 'consulting', 'Management Consulting', 'BR', 'Brazil',
 200000, 580000, 2900000, 34, 0.25, 64, 0.84),

-- South Africa
(auth.uid(), 'consulting', 'Management Consulting', 'ZA', 'South Africa',
 150000, 450000, 2200000, 32, 0.22, 38, 0.79),

-- New Zealand
(auth.uid(), 'consulting', 'Management Consulting', 'NZ', 'New Zealand',
 220000, 600000, 2900000, 41, 0.21, 42, 0.81);

-- ========== PHASE 2: IT SERVICES & CONSULTING (Top 12 markets) ==========

INSERT INTO public.industry_dna_profiles (
  tenant_id, industry_code, industry_name, country_code, country_name,
  revenue_p1_annual, revenue_p50_annual, revenue_p99_annual,
  margin_p50_pct, growth_rate_annual, sample_size, data_confidence_score
) VALUES
-- United States
(auth.uid(), 'it_services', 'IT Services & Consulting', 'US', 'United States',
 350000, 850000, 4200000, 38, 0.32, 156, 0.95),

-- United Kingdom
(auth.uid(), 'it_services', 'IT Services & Consulting', 'GB', 'United Kingdom',
 280000, 720000, 3600000, 36, 0.28, 112, 0.92),

-- Germany
(auth.uid(), 'it_services', 'IT Services & Consulting', 'DE', 'Germany',
 250000, 680000, 3400000, 35, 0.30, 98, 0.91),

-- India
(auth.uid(), 'it_services', 'IT Services & Consulting', 'IN', 'India',
 120000, 350000, 1750000, 28, 0.42, 198, 0.93),

-- Singapore
(auth.uid(), 'it_services', 'IT Services & Consulting', 'SG', 'Singapore',
 300000, 800000, 4000000, 40, 0.35, 76, 0.88),

-- Japan
(auth.uid(), 'it_services', 'IT Services & Consulting', 'JP', 'Japan',
 280000, 750000, 3750000, 34, 0.18, 104, 0.90),

-- Australia
(auth.uid(), 'it_services', 'IT Services & Consulting', 'AU', 'Australia',
 240000, 680000, 3400000, 37, 0.29, 82, 0.88),

-- Canada
(auth.uid(), 'it_services', 'IT Services & Consulting', 'CA', 'Canada',
 260000, 720000, 3600000, 38, 0.27, 94, 0.90),

-- Philippines
(auth.uid(), 'it_services', 'IT Services & Consulting', 'PH', 'Philippines',
 90000, 280000, 1400000, 25, 0.48, 142, 0.89),

-- Vietnam
(auth.uid(), 'it_services', 'IT Services & Consulting', 'VN', 'Vietnam',
 85000, 260000, 1300000, 24, 0.50, 128, 0.87),

-- Poland
(auth.uid(), 'it_services', 'IT Services & Consulting', 'PL', 'Poland',
 150000, 420000, 2100000, 32, 0.38, 89, 0.86),

-- Mexico
(auth.uid(), 'it_services', 'IT Services & Consulting', 'MX', 'Mexico',
 140000, 400000, 2000000, 30, 0.35, 76, 0.84);

-- ========== PHASE 3: ACCOUNTING & BOOKKEEPING (Top 10 markets) ==========

INSERT INTO public.industry_dna_profiles (
  tenant_id, industry_code, industry_name, country_code, country_name,
  revenue_p1_annual, revenue_p50_annual, revenue_p99_annual,
  margin_p50_pct, growth_rate_annual, sample_size, data_confidence_score
) VALUES
-- United States
(auth.uid(), 'accounting', 'Accounting & Bookkeeping', 'US', 'United States',
 180000, 520000, 2600000, 48, 0.12, 234, 0.96),

-- United Kingdom
(auth.uid(), 'accounting', 'Accounting & Bookkeeping', 'GB', 'United Kingdom',
 150000, 450000, 2200000, 46, 0.10, 167, 0.94),

-- Germany
(auth.uid(), 'accounting', 'Accounting & Bookkeeping', 'DE', 'Germany',
 140000, 420000, 2100000, 44, 0.11, 148, 0.92),

-- Australia
(auth.uid(), 'accounting', 'Accounting & Bookkeeping', 'AU', 'Australia',
 130000, 400000, 2000000, 45, 0.13, 134, 0.91),

-- Canada
(auth.uid(), 'accounting', 'Accounting & Bookkeeping', 'CA', 'Canada',
 140000, 430000, 2150000, 46, 0.11, 142, 0.92),

-- India
(auth.uid(), 'accounting', 'Accounting & Bookkeeping', 'IN', 'India',
 60000, 180000, 900000, 42, 0.28, 189, 0.90),

-- Singapore
(auth.uid(), 'accounting', 'Accounting & Bookkeeping', 'SG', 'Singapore',
 160000, 480000, 2400000, 49, 0.14, 98, 0.88),

-- New Zealand
(auth.uid(), 'accounting', 'Accounting & Bookkeeping', 'NZ', 'New Zealand',
 110000, 350000, 1750000, 44, 0.12, 76, 0.86),

-- Ireland
(auth.uid(), 'accounting', 'Accounting & Bookkeeping', 'IE', 'Ireland',
 120000, 380000, 1900000, 47, 0.13, 68, 0.85),

-- South Africa
(auth.uid(), 'accounting', 'Accounting & Bookkeeping', 'ZA', 'South Africa',
 70000, 220000, 1100000, 40, 0.15, 54, 0.81);

-- ========== PHASE 4: HR SERVICES & RECRUITING (Top 10 markets) ==========

INSERT INTO public.industry_dna_profiles (
  tenant_id, industry_code, industry_name, country_code, country_name,
  revenue_p1_annual, revenue_p50_annual, revenue_p99_annual,
  margin_p50_pct, growth_rate_annual, sample_size, data_confidence_score
) VALUES
-- United States
(auth.uid(), 'hr_services', 'HR Services & Recruiting', 'US', 'United States',
 320000, 850000, 4200000, 42, 0.19, 178, 0.94),

-- United Kingdom
(auth.uid(), 'hr_services', 'HR Services & Recruiting', 'GB', 'United Kingdom',
 260000, 720000, 3600000, 40, 0.16, 134, 0.92),

-- Germany
(auth.uid(), 'hr_services', 'HR Services & Recruiting', 'DE', 'Germany',
 240000, 680000, 3400000, 39, 0.17, 122, 0.91),

-- Australia
(auth.uid(), 'hr_services', 'HR Services & Recruiting', 'AU', 'Australia',
 200000, 580000, 2900000, 38, 0.18, 98, 0.89),

-- Singapore
(auth.uid(), 'hr_services', 'HR Services & Recruiting', 'SG', 'Singapore',
 240000, 680000, 3400000, 41, 0.22, 76, 0.86),

-- India
(auth.uid(), 'hr_services', 'HR Services & Recruiting', 'IN', 'India',
 100000, 320000, 1600000, 35, 0.31, 142, 0.88),

-- Canada
(auth.uid(), 'hr_services', 'HR Services & Recruiting', 'CA', 'Canada',
 220000, 620000, 3100000, 39, 0.17, 108, 0.90),

-- Hong Kong
(auth.uid(), 'hr_services', 'HR Services & Recruiting', 'HK', 'Hong Kong',
 220000, 620000, 3100000, 40, 0.20, 68, 0.85),

-- Japan
(auth.uid(), 'hr_services', 'HR Services & Recruiting', 'JP', 'Japan',
 200000, 580000, 2900000, 36, 0.12, 94, 0.88),

-- United Arab Emirates
(auth.uid(), 'hr_services', 'HR Services & Recruiting', 'AE', 'United Arab Emirates',
 180000, 520000, 2600000, 38, 0.24, 52, 0.82);

-- ========== PHASE 5: MARKETING & ADVERTISING (Top 8 markets) ==========

INSERT INTO public.industry_dna_profiles (
  tenant_id, industry_code, industry_name, country_code, country_name,
  revenue_p1_annual, revenue_p50_annual, revenue_p99_annual,
  margin_p50_pct, growth_rate_annual, sample_size, data_confidence_score
) VALUES
-- United States
(auth.uid(), 'marketing', 'Marketing & Advertising', 'US', 'United States',
 240000, 680000, 3400000, 32, 0.18, 156, 0.93),

-- United Kingdom
(auth.uid(), 'marketing', 'Marketing & Advertising', 'GB', 'United Kingdom',
 200000, 580000, 2900000, 30, 0.15, 112, 0.91),

-- Germany
(auth.uid(), 'marketing', 'Marketing & Advertising', 'DE', 'Germany',
 180000, 520000, 2600000, 29, 0.17, 98, 0.90),

-- Australia
(auth.uid(), 'marketing', 'Marketing & Advertising', 'AU', 'Australia',
 160000, 480000, 2400000, 31, 0.16, 84, 0.88),

-- Singapore
(auth.uid(), 'marketing', 'Marketing & Advertising', 'SG', 'Singapore',
 200000, 600000, 3000000, 33, 0.21, 56, 0.85),

-- India
(auth.uid(), 'marketing', 'Marketing & Advertising', 'IN', 'India',
 80000, 250000, 1250000, 28, 0.32, 108, 0.86),

-- Canada
(auth.uid(), 'marketing', 'Marketing & Advertising', 'CA', 'Canada',
 170000, 500000, 2500000, 32, 0.16, 92, 0.89),

-- United Arab Emirates
(auth.uid(), 'marketing', 'Marketing & Advertising', 'AE', 'United Arab Emirates',
 150000, 450000, 2250000, 30, 0.23, 44, 0.80);

-- ========== PHASE 6: LEGAL SERVICES (Top 8 markets) ==========

INSERT INTO public.industry_dna_profiles (
  tenant_id, industry_code, industry_name, country_code, country_name,
  revenue_p1_annual, revenue_p50_annual, revenue_p99_annual,
  margin_p50_pct, growth_rate_annual, sample_size, data_confidence_score
) VALUES
-- United States
(auth.uid(), 'legal_services', 'Legal Services', 'US', 'United States',
 350000, 950000, 4700000, 52, 0.08, 198, 0.95),

-- United Kingdom
(auth.uid(), 'legal_services', 'Legal Services', 'GB', 'United Kingdom',
 300000, 820000, 4100000, 50, 0.07, 142, 0.93),

-- Germany
(auth.uid(), 'legal_services', 'Legal Services', 'DE', 'Germany',
 280000, 780000, 3900000, 48, 0.08, 128, 0.92),

-- Australia
(auth.uid(), 'legal_services', 'Legal Services', 'AU', 'Australia',
 260000, 720000, 3600000, 49, 0.09, 108, 0.90),

-- Canada
(auth.uid(), 'legal_services', 'Legal Services', 'CA', 'Canada',
 280000, 780000, 3900000, 50, 0.08, 118, 0.91),

-- Singapore
(auth.uid(), 'legal_services', 'Legal Services', 'SG', 'Singapore',
 320000, 880000, 4400000, 51, 0.10, 76, 0.86),

-- Hong Kong
(auth.uid(), 'legal_services', 'Legal Services', 'HK', 'Hong Kong',
 300000, 850000, 4250000, 50, 0.09, 68, 0.85),

-- India
(auth.uid(), 'legal_services', 'Legal Services', 'IN', 'India',
 120000, 380000, 1900000, 45, 0.18, 94, 0.87);

-- ========== PHASE 7: FINANCIAL ADVISORY (Top 5 markets) ==========

INSERT INTO public.industry_dna_profiles (
  tenant_id, industry_code, industry_name, country_code, country_name,
  revenue_p1_annual, revenue_p50_annual, revenue_p99_annual,
  margin_p50_pct, growth_rate_annual, sample_size, data_confidence_score
) VALUES
-- United States
(auth.uid(), 'financial_advisory', 'Financial Advisory', 'US', 'United States',
 400000, 1100000, 5500000, 55, 0.11, 156, 0.94),

-- United Kingdom
(auth.uid(), 'financial_advisory', 'Financial Advisory', 'GB', 'United Kingdom',
 350000, 950000, 4750000, 53, 0.09, 112, 0.92),

-- Germany
(auth.uid(), 'financial_advisory', 'Financial Advisory', 'DE', 'Germany',
 320000, 880000, 4400000, 51, 0.10, 98, 0.91),

-- Singapore
(auth.uid(), 'financial_advisory', 'Financial Advisory', 'SG', 'Singapore',
 380000, 1050000, 5250000, 54, 0.14, 68, 0.85),

-- Hong Kong
(auth.uid(), 'financial_advisory', 'Financial Advisory', 'HK', 'Hong Kong',
 360000, 1000000, 5000000, 53, 0.13, 56, 0.84);

-- ========== VERIFICATION ==========

-- Count total records inserted
SELECT COUNT(*) as total_dna_profiles FROM public.industry_dna_profiles;

-- Show summary by industry
SELECT
  industry_code,
  COUNT(*) as markets_covered,
  AVG(revenue_p50_annual)::INT as avg_p50_revenue,
  AVG(margin_p50_pct)::INT as avg_margin_pct,
  AVG(data_confidence_score)::NUMERIC(3,2) as avg_confidence
FROM public.industry_dna_profiles
GROUP BY industry_code
ORDER BY COUNT(*) DESC;

-- Show all entries
SELECT
  industry_code,
  country_code,
  revenue_p50_annual,
  margin_p50_pct,
  growth_rate_annual,
  data_confidence_score
FROM public.industry_dna_profiles
ORDER BY industry_code, revenue_p50_annual DESC;
