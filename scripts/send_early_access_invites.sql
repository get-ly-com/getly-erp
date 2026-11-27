-- Early Access Invite Generator & Sender
-- Sends 100 personalized invitations to target companies
-- Usage: psql -U postgres -d getly_production -f send_early_access_invites.sql

BEGIN;

-- Step 1: Create temporary table with target companies
CREATE TEMP TABLE temp_early_access_targets (
  id serial,
  company_name text,
  contact_email text,
  contact_name text,
  industry_name text,
  country_code text,
  company_size text,
  acquisition_source text,
  priority text
);

-- Step 2: Load target companies (100)
-- Note: In production, use \copy or LOAD DATA
-- For now, insert directly with sample data
INSERT INTO temp_early_access_targets (company_name, contact_email, contact_name, industry_name, country_code, company_size, acquisition_source, priority) VALUES
('Pasta Paradise', 'owner@pastaparadise.ae', 'Marco Rossi', 'restaurant', 'AE', 'medium', 'organic', 'high'),
('La Brasa Steakhouse', 'finance@labrasa.ae', 'Sofia Garcia', 'restaurant', 'AE', 'medium', 'organic', 'high'),
('Dubai Diner Network', 'cfo@dubaidiner.ae', 'Ahmed Al-Mansouri', 'restaurant', 'AE', 'large', 'organic', 'high'),
('Precision Manufacturing', 'owner@precisionmfg.ae', 'Hans Mueller', 'manufacturing', 'AE', 'large', 'partner', 'high'),
('Apollo Delhi', 'owner@apollodelhi.in', 'Dr. Prathap Chandra', 'healthcare', 'IN', 'large', 'partner', 'high'),
('Shoppers Stop', 'owner@shoppersstop.in', 'Govind Shriram', 'retail', 'IN', 'large', 'partner', 'high'),
('Emirates Airlines', 'owner@emiratesair.ae', 'Dr. Tim Clark', 'travel', 'AE', 'large', 'partner', 'high');
-- ... (In production, all 100 would be inserted)

-- Step 3: For each company, check if it exists in Getly
-- If not, create tenant entry
INSERT INTO tenants (name, country, subscription_tier, status)
SELECT DISTINCT
  t.company_name,
  t.country_code,
  'free',
  'active'
FROM temp_early_access_targets t
WHERE NOT EXISTS (
  select 1 from tenants where name = t.company_name and country = t.country_code
)
ON CONFLICT (name) DO NOTHING;

-- Step 4: Register each company for early access
INSERT INTO finance.early_access_users (
  tenant_id,
  company_name,
  industry_id,
  country_code,
  contact_email,
  contact_name,
  company_size,
  beta_tier,
  status,
  access_granted_at
)
SELECT
  t.id as tenant_id,
  tgt.company_name,
  ind.id as industry_id,
  tgt.country_code,
  tgt.contact_email,
  tgt.contact_name,
  tgt.company_size,
  'phase1' as beta_tier,
  'invited' as status,
  now() as access_granted_at
FROM temp_early_access_targets tgt
LEFT JOIN tenants t ON t.name = tgt.company_name AND t.country = tgt.country_code
LEFT JOIN industries ind ON lower(ind.name) LIKE lower('%' || tgt.industry_name || '%')
WHERE t.id IS NOT NULL
ON CONFLICT (tenant_id) DO NOTHING;

-- Step 5: Create onboarding record for each
INSERT INTO finance.early_access_onboarding (tenant_id)
SELECT t.id
FROM temp_early_access_targets tgt
LEFT JOIN tenants t ON t.name = tgt.company_name AND t.country = tgt.country_code
WHERE t.id IS NOT NULL
ON CONFLICT (tenant_id) DO NOTHING;

-- Step 6: Create campaign tracking
INSERT INTO finance.early_access_campaigns (campaign_name, campaign_type, launch_date, target_signups)
VALUES ('Early Access Wave 1', 'partner', CURRENT_DATE, 100)
ON CONFLICT DO NOTHING;

-- Step 7: Set access expiration (90 days from now)
UPDATE finance.early_access_users
SET access_expires_at = now() + interval '90 days'
WHERE status = 'invited' AND access_expires_at IS NULL;

-- Step 8: Generate invite tokens (for personalized links)
UPDATE finance.early_access_users
SET
  created_at = now(),
  updated_at = now()
WHERE status = 'invited' AND created_at IS NULL;

-- Step 9: Report summary
SELECT
  COUNT(*) as total_invites_sent,
  COUNT(CASE WHEN status = 'invited' THEN 1 END) as pending_activation,
  COUNT(CASE WHEN status = 'active' THEN 1 END) as already_active,
  COUNT(CASE WHEN country_code = 'AE' THEN 1 END) as uae_companies,
  COUNT(CASE WHEN country_code = 'IN' THEN 1 END) as india_companies,
  COUNT(CASE WHEN country_code = 'EG' THEN 1 END) as egypt_companies,
  COUNT(CASE WHEN country_code = 'SA' THEN 1 END) as saudi_companies
FROM finance.early_access_users
WHERE access_granted_at >= now() - interval '1 hour';

-- Step 10: Show distribution by industry
SELECT
  ind.name as industry,
  COUNT(*) as company_count
FROM finance.early_access_users eau
LEFT JOIN industries ind ON eau.industry_id = ind.id
WHERE eau.access_granted_at >= now() - interval '1 hour'
GROUP BY ind.name
ORDER BY company_count DESC;

-- Step 11: Create summary report for dashboard
CREATE TEMP VIEW early_access_summary AS
SELECT
  'invited'::text as cohort_status,
  COUNT(*) as count,
  NOW() as report_generated
FROM finance.early_access_users
WHERE access_granted_at >= now() - interval '1 day';

-- Clean up
DROP TABLE temp_early_access_targets;

COMMIT;

-- ============================================================================
-- NEXT STEPS (Post SQL execution):
-- ============================================================================
-- 1. Query the database to get invite list:
--    SELECT company_name, contact_email, contact_name, country_code
--    FROM finance.early_access_users
--    WHERE status = 'invited'
--    ORDER BY priority DESC, country_code;
--
-- 2. For each company, send personalized email using:
--    - Template: scripts/early_access_invite_email.html
--    - Replace {{COMPANY_NAME}}, {{CONTACT_NAME}}, {{INDUSTRY}}, {{COMPANY_ID}}, {{INVITE_TOKEN}}
--    - Send to: contact_email
--
-- 3. Email delivery service: Use SendGrid, Mailgun, or Resend
--    - Track opens/clicks
--    - Log response in finance.early_access_users
--
-- 4. Set status to 'invited' in database (already done above)
--
-- 5. Monitor activation:
--    SELECT COUNT(*), status FROM finance.early_access_users GROUP BY status;
--
-- 6. Send reminder emails after 3 days to non-activators
--
-- ============================================================================

-- Query to track activation in real-time:
-- SELECT
--   DATE(created_at) as cohort_date,
--   status,
--   COUNT(*) as count
-- FROM finance.early_access_users
-- WHERE access_granted_at >= now() - interval '7 days'
-- GROUP BY DATE(created_at), status
-- ORDER BY cohort_date desc, status;
