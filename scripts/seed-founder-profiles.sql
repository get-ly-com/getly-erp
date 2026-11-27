-- Founder Profiles Seeding Script
-- Seeds 15 test founder profiles across different backgrounds and experience levels
-- For testing the matching flow end-to-end
-- 2026-11-27

-- ========== HIGH-PERFORMING FOUNDERS (Track record of success) ==========

INSERT INTO public.founder_profiles (
  tenant_id, full_name, email, industry_code, country_code,
  leadership_score, financial_literacy, network_strength, previous_exits
) VALUES

-- Founder 1: Serial Entrepreneur - Multiple Exits
(auth.uid(), 'James Mitchell', 'james@test.getly.com', 'consulting', 'US',
 0.92, 0.88, 250, 3),

-- Founder 2: Corporate Executive to Entrepreneur
(auth.uid(), 'Sarah Chen', 'sarah@test.getly.com', 'consulting', 'US',
 0.88, 0.85, 180, 2),

-- Founder 3: Industry Expert Consultant
(auth.uid(), 'Robert Williams', 'robert@test.getly.com', 'it_services', 'US',
 0.85, 0.82, 200, 1),

-- Founder 4: International Executive
(auth.uid(), 'Maria Garcia', 'maria@test.getly.com', 'consulting', 'GB',
 0.86, 0.80, 220, 2);

-- ========== MID-LEVEL FOUNDERS (Some experience, proven ability) ==========

INSERT INTO public.founder_profiles (
  tenant_id, full_name, email, industry_code, country_code,
  leadership_score, financial_literacy, network_strength, previous_exits
) VALUES

-- Founder 5: Established Senior Manager
(auth.uid(), 'David Park', 'david@test.getly.com', 'it_services', 'SG',
 0.78, 0.75, 120, 0),

-- Founder 6: Department Head with Vision
(auth.uid(), 'Lisa Thompson', 'lisa@test.getly.com', 'accounting', 'AU',
 0.75, 0.80, 100, 0),

-- Founder 7: Team Lead Turned Entrepreneur
(auth.uid(), 'Marcus Johnson', 'marcus@test.getly.com', 'hr_services', 'CA',
 0.76, 0.72, 95, 0),

-- Founder 8: Regional Manager
(auth.uid(), 'Angela Santos', 'angela@test.getly.com', 'marketing', 'BR',
 0.74, 0.68, 110, 1);

-- ========== EMERGING FOUNDERS (First-time, strong potential) ==========

INSERT INTO public.founder_profiles (
  tenant_id, full_name, email, industry_code, country_code,
  leadership_score, financial_literacy, network_strength, previous_exits
) VALUES

-- Founder 9: High-Potential First-Timer
(auth.uid(), 'Alex Patel', 'alex@test.getly.com', 'it_services', 'IN',
 0.72, 0.68, 80, 0),

-- Founder 10: Ambitious Young Professional
(auth.uid(), 'Emma Wilson', 'emma@test.getly.com', 'consulting', 'DE',
 0.68, 0.65, 70, 0),

-- Founder 11: Technical Founder
(auth.uid(), 'Kevin Zhang', 'kevin@test.getly.com', 'it_services', 'SG',
 0.70, 0.60, 85, 0),

-- Founder 12: Industry Specialist
(auth.uid(), 'Sophia Novak', 'sophia@test.getly.com', 'financial_advisory', 'GB',
 0.73, 0.78, 75, 0);

-- ========== DIVERSE PROFILE FOUNDERS ==========

INSERT INTO public.founder_profiles (
  tenant_id, full_name, email, industry_code, country_code,
  leadership_score, financial_literacy, network_strength, previous_exits
) VALUES

-- Founder 13: Female Founder - Tech
(auth.uid(), 'Nicole Brown', 'nicole@test.getly.com', 'it_services', 'CA',
 0.80, 0.76, 140, 1),

-- Founder 14: Minority Founder - Finance
(auth.uid(), 'Rajesh Kumar', 'rajesh@test.getly.com', 'financial_advisory', 'SG',
 0.82, 0.86, 160, 0),

-- Founder 15: Career Changer - Legal Tech
(auth.uid(), 'Patricia Moore', 'patricia@test.getly.com', 'legal_services', 'US',
 0.71, 0.74, 90, 0);

-- ========== VERIFICATION ==========

SELECT
  'Founder Profiles Seeded' as status,
  COUNT(*) as total_founders,
  ROUND(AVG(leadership_score), 2) as avg_leadership,
  ROUND(AVG(financial_literacy), 2) as avg_financial_literacy,
  ROUND(AVG(network_strength), 1) as avg_network_size,
  SUM(previous_exits) as total_exits
FROM public.founder_profiles
WHERE email LIKE '%test.getly.com%';

-- ========== ANALYZE DISTRIBUTION ==========

SELECT
  CASE
    WHEN leadership_score >= 0.85 THEN 'High-Performing'
    WHEN leadership_score >= 0.75 THEN 'Mid-Level'
    WHEN leadership_score >= 0.65 THEN 'Emerging'
    ELSE 'Early-Stage'
  END as founder_category,
  COUNT(*) as count,
  ROUND(AVG(leadership_score), 2) as avg_leadership,
  ROUND(AVG(previous_exits), 1) as avg_exits
FROM public.founder_profiles
WHERE email LIKE '%test.getly.com%'
GROUP BY founder_category
ORDER BY avg_leadership DESC;

-- ========== SHOW ALL SEEDED FOUNDERS ==========

SELECT
  full_name,
  industry_code,
  country_code,
  leadership_score,
  financial_literacy,
  network_strength,
  previous_exits,
  created_at
FROM public.founder_profiles
WHERE email LIKE '%test.getly.com%'
ORDER BY leadership_score DESC, network_strength DESC;
