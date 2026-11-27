# 🎯 Founder Matching Flow - Step-by-Step Test Guide

**Production-Ready Test Walk-Through**  
**Last Updated**: 2026-11-27  
**Status**: READY TO EXECUTE  

---

## 🚀 Quick Start: 5-Minute Test

### Step 1: Create a Test Founder
```sql
-- PostgreSQL: Run in Supabase SQL Editor
INSERT INTO public.founder_profiles (
  tenant_id,
  full_name,
  email,
  industry_code,
  country_code,
  leadership_score,
  financial_literacy,
  network_strength,
  previous_exits
) VALUES (
  auth.uid(),
  'Jordan Smith',
  'jordan@test.getly.com',
  'consulting',
  'US',
  0.82,
  0.78,
  120,
  1
) RETURNING id as founder_id;

-- Copy the founder_id for next steps
```

### Step 2: Verify DNA Profile Exists
```sql
-- Check if consulting/US DNA profile exists
SELECT id as dna_id, revenue_p50_annual, margin_p50_pct
FROM public.industry_dna_profiles
WHERE industry_code = 'consulting' 
  AND country_code = 'US'
LIMIT 1;

-- If none exist, seed one:
INSERT INTO public.industry_dna_profiles (
  tenant_id,
  industry_code,
  industry_name,
  country_code,
  country_name,
  revenue_p1_annual,
  revenue_p50_annual,
  revenue_p99_annual,
  margin_p50_pct,
  growth_rate_annual,
  sample_size,
  data_confidence_score
) VALUES (
  auth.uid(),
  'consulting',
  'Management Consulting',
  'US',
  'United States',
  400000,
  950000,
  4800000,
  44,
  0.23,
  142,
  0.94
) RETURNING id as dna_id;
```

### Step 3: Run the Matching Function
```sql
-- Call the core matching RPC
SELECT * FROM match_founder_to_dna(
  'jordan-founder-id-here',
  'consulting',
  'US'
);

-- Expected columns:
-- - match_id: UUID of the new match
-- - match_score: 0.78-0.92 (how good the match is)
-- - success_probability_12m: 0.65-0.85 (business success chance)
-- - revenue_forecast_12m: $600K-$1.5M (expected revenue)
-- - team_composition: JSON (recommended team structure)
-- - playbook_id: UUID (industry playbook)
```

### Step 4: Check the Match Was Created
```sql
-- Verify match was created in dna_matches table
SELECT 
  id,
  founder_id,
  dna_profile_id,
  match_score,
  success_probability_12m,
  created_at
FROM public.dna_matches
WHERE founder_id = 'jordan-founder-id-here'
ORDER BY created_at DESC
LIMIT 1;
```

### Step 5: Predict Success
```sql
-- Get success prediction for the match
SELECT * FROM predict_business_success(
  'match-id-from-step-3'
);

-- Expected columns:
-- - prediction_id: UUID
-- - prediction_type: 'business_success_12m'
-- - prediction_value: 0.0-1.0 (success probability)
-- - confidence_score: 0.0-1.0 (confidence in prediction)
-- - reasoning: JSON with strengths/risks/forecast
-- - similar_cases: number of comparable businesses
```

---

## 🎪 Full Flow Test: 30 Minutes

### Phase 1: Founder Profile Creation (5 min)

```sql
-- Create multiple test founders with different profiles
INSERT INTO public.founder_profiles (
  tenant_id, full_name, email, industry_code, country_code,
  leadership_score, financial_literacy, network_strength, previous_exits
) VALUES
-- High-performing founder
(auth.uid(), 'Alex Chen', 'alex@test.getly.com', 'consulting', 'US', 0.90, 0.88, 200, 3),
-- Mid-level founder
(auth.uid(), 'Sarah Johnson', 'sarah@test.getly.com', 'consulting', 'US', 0.75, 0.70, 80, 1),
-- First-time founder
(auth.uid(), 'Mike Brown', 'mike@test.getly.com', 'consulting', 'US', 0.65, 0.60, 50, 0);

-- Check all were created
SELECT full_name, leadership_score, network_strength, created_at
FROM public.founder_profiles
WHERE email LIKE '%test.getly.com%'
ORDER BY leadership_score DESC;
```

### Phase 2: DNA Matching (10 min)

```sql
-- Get all test founders
WITH test_founders AS (
  SELECT id, full_name, leadership_score
  FROM public.founder_profiles
  WHERE email LIKE '%test.getly.com%'
)

-- Match each to consulting/US DNA
SELECT 
  tf.full_name,
  dm.match_score,
  dm.success_probability_12m,
  dm.revenue_forecast_12m,
  dm.created_at
FROM test_founders tf
JOIN public.dna_matches dm ON dm.founder_id = tf.id
WHERE dm.created_at >= NOW() - INTERVAL '10 minutes'
ORDER BY dm.match_score DESC;

-- Expected results:
-- Alex (0.90 leadership) → match_score 0.88, success 0.80
-- Sarah (0.75 leadership) → match_score 0.76, success 0.68
-- Mike (0.65 leadership) → match_score 0.68, success 0.58
```

### Phase 3: Success Predictions (5 min)

```sql
-- Get matches and predict success
WITH recent_matches AS (
  SELECT id, match_score, success_probability_12m
  FROM public.dna_matches
  WHERE created_at >= NOW() - INTERVAL '15 minutes'
  LIMIT 3
)

SELECT 
  rm.match_score,
  sp.prediction_value as success_probability,
  sp.confidence_score,
  sp.created_at
FROM recent_matches rm
JOIN public.success_predictions sp ON sp.match_id = rm.id
ORDER BY sp.prediction_value DESC;

-- Verify predictions:
-- ✓ Prediction values match success_probability_12m
-- ✓ Confidence scores are 0.80+ (high confidence)
```

### Phase 4: Campaign Launch (5 min)

```sql
-- Get a match and launch hiring campaign
WITH recent_match AS (
  SELECT id as match_id
  FROM public.dna_matches
  WHERE created_at >= NOW() - INTERVAL '20 minutes'
  ORDER BY match_score DESC
  LIMIT 1
)

SELECT * FROM start_autonomous_hiring_campaign(
  rm.match_id,
  'VP Operations'
) FROM recent_match rm;

-- Expected output:
-- - campaign_id: UUID
-- - role_name: 'VP Operations'
-- - target_pool_size: 300
-- - channels: ['linkedin', 'email', 'network_referral', 'whatsapp']
-- - status: 'active'
```

### Phase 5: Verify Campaign Created (5 min)

```sql
-- Check campaign was created and is active
SELECT 
  id as campaign_id,
  campaign_name,
  role_name,
  status,
  total_outreach,
  source_channels,
  created_at
FROM public.autonomous_hiring_campaigns
WHERE created_at >= NOW() - INTERVAL '25 minutes'
ORDER BY created_at DESC
LIMIT 1;

-- Expected state:
-- - status: 'active'
-- - total_outreach: 0 (not yet started)
-- - source_channels: array with linkedin, email, network_referral, whatsapp
```

---

## 🎓 Advanced Tests: 1+ Hour

### Test A: Churn Prediction Pipeline

```sql
-- Create execution record first
WITH recent_match AS (
  SELECT id as match_id, dna_profile_id
  FROM public.dna_matches
  WHERE created_at >= NOW() - INTERVAL '30 minutes'
  ORDER BY match_score DESC
  LIMIT 1
)

SELECT * FROM start_dna_execution(
  rm.match_id,
  'Test Business Inc'
) FROM recent_match rm;

-- Then predict churn
WITH exec AS (
  SELECT id
  FROM public.business_dna_executions
  WHERE created_at >= NOW() - INTERVAL '30 minutes'
  LIMIT 1
)

SELECT * FROM predict_employee_churn(exec.id)
FROM exec;
```

### Test B: Weekly Audit Simulation

```sql
-- Execute weekly audit manually (normally runs Monday 09:00 UTC)
WITH recent_exec AS (
  SELECT id
  FROM public.business_dna_executions
  WHERE created_at >= NOW() - INTERVAL '30 minutes'
  ORDER BY created_at DESC
  LIMIT 1
)

SELECT * FROM execute_weekly_audit(recent_exec.id)
FROM recent_exec;

-- Check audit results
SELECT 
  audit_date,
  revenue_actual,
  revenue_forecast,
  ROUND((revenue_actual::numeric / revenue_forecast - 1) * 100, 1) as variance_pct,
  key_findings
FROM public.dna_execution_weekly_audits
WHERE created_at >= NOW() - INTERVAL '30 minutes'
ORDER BY created_at DESC;
```

### Test C: Expansion Opportunity Recommendation

```sql
-- Recommend expansion (normally runs Friday 14:00 UTC)
WITH recent_exec AS (
  SELECT id
  FROM public.business_dna_executions
  WHERE created_at >= NOW() - INTERVAL '30 minutes'
  ORDER BY created_at DESC
  LIMIT 1
)

SELECT * FROM recommend_expansion_opportunity(recent_exec.id)
FROM recent_exec;

-- Verify opportunity created
SELECT 
  id,
  expansion_type,
  target_market,
  revenue_potential_12m,
  success_probability,
  status
FROM public.dna_expansion_opportunities
WHERE created_at >= NOW() - INTERVAL '30 minutes'
ORDER BY created_at DESC;
```

### Test D: Co-Founder Matching

```sql
-- Get expansion opportunity and find co-founders
WITH recent_opp AS (
  SELECT id
  FROM public.founding_opportunities
  WHERE created_at >= NOW() - INTERVAL '45 minutes'
  ORDER BY created_at DESC
  LIMIT 1
)

SELECT * FROM match_co_founders(recent_opp.id, 3)
FROM recent_opp;

-- Check matches
SELECT 
  primary_founder_id,
  co_founder_id,
  skill_complementarity_score,
  experience_complementarity_score,
  team_success_probability,
  recommended_equity_split
FROM public.co_founder_matches
WHERE created_at >= NOW() - INTERVAL '45 minutes'
ORDER BY team_success_probability DESC;
```

### Test E: Business Launch Plan Creation

```sql
-- Create launch plan (normally autonomous)
WITH recent_opp AS (
  SELECT id
  FROM public.founding_opportunities
  WHERE created_at >= NOW() - INTERVAL '45 minutes'
  ORDER BY created_at DESC
  LIMIT 1
)

SELECT * FROM create_autonomous_launch_plan(
  recent_opp.id,
  'Test Company Expansion',
  500000
) FROM recent_opp;

-- Verify launch plan with milestones
SELECT 
  alp.id as plan_id,
  alp.business_name,
  alp.launch_phase,
  COUNT(lmt.id) as milestone_count,
  array_agg(lmt.milestone_name) as milestones
FROM public.autonomous_launch_plans alp
LEFT JOIN public.launch_milestones_tracker lmt ON lmt.launch_plan_id = alp.id
WHERE alp.created_at >= NOW() - INTERVAL '45 minutes'
GROUP BY alp.id, alp.business_name, alp.launch_phase
ORDER BY alp.created_at DESC;
```

---

## 🔍 Monitoring & Verification

### Check Job Execution Logs
```sql
-- See all recent job executions
SELECT 
  job_name,
  status,
  detail,
  created_at
FROM public.sysadmin_job_log
WHERE created_at >= NOW() - INTERVAL '24 hours'
ORDER BY created_at DESC
LIMIT 50;

-- Filter by job type
SELECT 
  job_name,
  status,
  COUNT(*) as executions,
  MAX(created_at) as last_run
FROM public.sysadmin_job_log
WHERE created_at >= NOW() - INTERVAL '7 days'
GROUP BY job_name, status
ORDER BY last_run DESC;
```

### Verify Autonomous Workers Are Running
```sql
-- Check pg_cron jobs are scheduled
SELECT 
  jobid,
  jobname,
  schedule,
  command,
  last_run_success
FROM cron.job
WHERE jobname LIKE 'job_%'
ORDER BY jobname;

-- Expected: All 9 jobs listed with schedule and last_run_success = true
```

### Check Data Population
```sql
-- See summary of all tables
SELECT 
  'founder_profiles' as table_name,
  COUNT(*) as row_count
FROM public.founder_profiles
UNION ALL
SELECT 'industry_dna_profiles', COUNT(*) FROM public.industry_dna_profiles
UNION ALL
SELECT 'dna_matches', COUNT(*) FROM public.dna_matches
UNION ALL
SELECT 'success_predictions', COUNT(*) FROM public.success_predictions
UNION ALL
SELECT 'autonomous_hiring_campaigns', COUNT(*) FROM public.autonomous_hiring_campaigns
UNION ALL
SELECT 'business_dna_executions', COUNT(*) FROM public.business_dna_executions
UNION ALL
SELECT 'dna_execution_weekly_audits', COUNT(*) FROM public.dna_execution_weekly_audits
UNION ALL
SELECT 'talent_network_graph', COUNT(*) FROM public.talent_network_graph
UNION ALL
SELECT 'founding_opportunities', COUNT(*) FROM public.founding_opportunities
UNION ALL
SELECT 'autonomous_launch_plans', COUNT(*) FROM public.autonomous_launch_plans
ORDER BY row_count DESC;
```

---

## ✅ Success Criteria

| Test | Expected Result | Pass Condition |
|------|-----------------|-----------------|
| Founder Match | match_score 0.75+ | Score calculated correctly |
| Success Prediction | probability 0.60-0.85 | Within expected range |
| Campaign Launch | status = 'active' | Campaign created & active |
| Churn Detection | churn_probability 0.0-1.0 | Probabilities calculated |
| Weekly Audit | audit_date = today | Audit runs successfully |
| Expansion Rec | revenue_potential > 0 | Opportunity identified |
| Co-founder Match | compatibility 0.75+ | Match found with score |
| Launch Plan | 5 milestones created | Plan fully created |
| Job Logs | status = 'success' | All jobs ran successfully |
| RLS Protection | No cross-tenant data | Tenant isolation verified |

---

## 🎉 Once Tests Pass

1. **Load Real Data**: Import actual founder profiles and industry data
2. **Seed Test Accounts**: Create 10-15 test founder accounts
3. **Run First Matches**: Execute founder matching on real data
4. **Monitor Jobs**: Watch autonomous jobs execute on schedule
5. **Collect Metrics**: Track match accuracy, success rates, hiring efficiency
6. **Launch Beta**: Onboard first 10 customers to production system

---

**All Systems Ready to Test! 🚀**
