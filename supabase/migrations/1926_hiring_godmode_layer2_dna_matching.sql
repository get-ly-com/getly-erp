-- Migration: Layer 2 - DNA Matching & Autonomous Hiring
-- Creates founder matching engine, success prediction, and autonomous hiring orchestration
-- Connections: 1925 industry_dna_profiles

CREATE TABLE IF NOT EXISTS public.founder_profiles (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,

  -- Profile
  full_name VARCHAR(255) NOT NULL,
  email VARCHAR(255),
  linkedin_url VARCHAR(255),

  -- Business Info
  industry_code VARCHAR(50),
  country_code VARCHAR(3),
  business_stage VARCHAR(50), -- 'idea', 'mvp', 'revenue', 'scaling'
  initial_capital NUMERIC(15,2),

  -- Matching Metrics
  leadership_score NUMERIC(3,2),
  financial_literacy NUMERIC(3,2),
  network_strength INT,
  previous_exits INT,

  created_at TIMESTAMP DEFAULT NOW(),
  updated_at TIMESTAMP DEFAULT NOW()
);

CREATE TABLE IF NOT EXISTS public.dna_matches (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  founder_profile_id UUID NOT NULL REFERENCES public.founder_profiles(id) ON DELETE CASCADE,
  dna_profile_id UUID NOT NULL REFERENCES public.industry_dna_profiles(id) ON DELETE CASCADE,

  -- Match Quality
  match_score NUMERIC(3,2), -- 0-1
  match_reasoning JSONB, -- { "strengths": [], "gaps": [], "recommendations": [] }

  -- Success Prediction
  success_probability_12m NUMERIC(3,2),
  revenue_forecast_12m NUMERIC(15,2),
  runway_months INT,

  -- Recommended Team
  recommended_team JSONB NOT NULL, -- Array of recommended hires with details

  -- Status
  status VARCHAR(50) DEFAULT 'recommended', -- 'recommended', 'accepted', 'hiring', 'hired_complete', 'rejected'

  created_at TIMESTAMP DEFAULT NOW(),
  updated_at TIMESTAMP DEFAULT NOW()
);

CREATE TABLE IF NOT EXISTS public.dna_match_team_requirements (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  dna_match_id UUID NOT NULL REFERENCES public.dna_matches(id) ON DELETE CASCADE,

  -- Role Details (from DNA profile)
  role_name VARCHAR(100),
  role_tier INT,

  -- Hiring Requirements
  base_salary NUMERIC(10,2),
  total_comp NUMERIC(10,2),
  hire_week INT,

  -- Candidate Specifications
  required_skills JSONB,
  min_years_experience INT,

  -- Hiring Status
  candidate_id UUID, -- References identified candidate
  offer_stage VARCHAR(50), -- 'sourcing', 'screening', 'interviewing', 'offered', 'hired', 'rejected'
  offer_extended_at TIMESTAMP,
  hire_date TIMESTAMP,

  created_at TIMESTAMP DEFAULT NOW(),
  updated_at TIMESTAMP DEFAULT NOW()
);

CREATE TABLE IF NOT EXISTS public.autonomous_hiring_campaigns (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  dna_match_id UUID NOT NULL REFERENCES public.dna_matches(id) ON DELETE CASCADE,

  -- Campaign Info
  campaign_name VARCHAR(100),
  role_name VARCHAR(100),

  -- Targeting
  source_channels JSONB, -- ['linkedin', 'email', 'network', 'whatsapp']
  target_candidate_pool JSONB, -- { "skills": [], "experience": INT, "regions": [] }

  -- Campaign Status
  status VARCHAR(50) DEFAULT 'active', -- 'active', 'paused', 'completed'
  sourced_count INT DEFAULT 0,
  screened_count INT DEFAULT 0,
  interviewed_count INT DEFAULT 0,
  hired_count INT DEFAULT 0,

  -- Outreach
  total_outreach INT DEFAULT 0,
  response_rate NUMERIC(5,2),

  -- Performance
  time_to_hire_days INT,
  cost_per_hire NUMERIC(10,2),

  created_at TIMESTAMP DEFAULT NOW(),
  updated_at TIMESTAMP DEFAULT NOW()
);

CREATE TABLE IF NOT EXISTS public.autonomous_hiring_activities (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  campaign_id UUID NOT NULL REFERENCES public.autonomous_hiring_campaigns(id) ON DELETE CASCADE,

  -- Activity Log
  activity_type VARCHAR(50), -- 'outreach', 'screen', 'interview_scheduled', 'offer_sent', 'hired'
  candidate_name VARCHAR(255),
  candidate_email VARCHAR(255),
  candidate_linkedin VARCHAR(255),

  -- Outcome
  outcome VARCHAR(50), -- 'success', 'no_response', 'rejected', 'pending'
  interaction_log JSONB, -- { "timestamp": "", "action": "", "result": "" }

  -- Warm Introduction
  referred_by_employee_id UUID, -- If via referral
  referral_strength VARCHAR(50), -- 'cold', 'warm', 'hot'

  created_at TIMESTAMP DEFAULT NOW()
);

CREATE TABLE IF NOT EXISTS public.candidate_pool (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,

  -- Candidate Info
  full_name VARCHAR(255),
  email VARCHAR(255),
  linkedin_url VARCHAR(255),
  phone VARCHAR(20),

  -- Skills & Experience
  current_role VARCHAR(100),
  current_company VARCHAR(255),
  years_experience INT,
  key_skills JSONB, -- ["skill1", "skill2"]
  industries_worked_in JSONB,
  countries_experience JSONB,

  -- Availability
  actively_looking BOOLEAN DEFAULT FALSE,
  notice_period_days INT,
  salary_expectation NUMERIC(10,2),

  -- Interest Profile
  interested_industries JSONB,
  interested_countries JSONB,
  job_level_preference VARCHAR(50), -- 'founder', 'c-suite', 'manager', 'ic'

  -- Scoring
  skill_match_score NUMERIC(3,2),
  culture_fit_score NUMERIC(3,2),
  network_reach_score NUMERIC(3,2),

  -- Contact History
  last_contacted_at TIMESTAMP,
  contact_count INT DEFAULT 0,

  created_at TIMESTAMP DEFAULT NOW(),
  updated_at TIMESTAMP DEFAULT NOW()
);

CREATE TABLE IF NOT EXISTS public.success_predictions (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  dna_match_id UUID NOT NULL REFERENCES public.dna_matches(id) ON DELETE CASCADE,

  -- Prediction Details
  prediction_type VARCHAR(50), -- '12m_revenue', 'survival', 'scale', 'exit'
  prediction_value NUMERIC(15,2),
  confidence_score NUMERIC(3,2),

  -- Reasoning
  key_factors JSONB, -- { "positive": [], "risk": [] }
  similar_cases JSONB, -- { "case_id": "", "outcome": "", "similarity_pct": 0.95 }

  -- Assumptions
  assumptions JSONB, -- { "market_growth": 0.15, "retention": 0.80, "pricing_pct_growth": 0.10 }

  created_at TIMESTAMP DEFAULT NOW()
);

-- Indexes
CREATE INDEX idx_founder_profiles_lookup ON public.founder_profiles(tenant_id, industry_code, country_code);
CREATE INDEX idx_dna_matches_lookup ON public.dna_matches(founder_profile_id, status);
CREATE INDEX idx_dna_match_team_lookup ON public.dna_match_team_requirements(dna_match_id, offer_stage);
CREATE INDEX idx_campaigns_lookup ON public.autonomous_hiring_campaigns(dna_match_id, status);
CREATE INDEX idx_campaigns_performance ON public.autonomous_hiring_campaigns(cost_per_hire, hired_count);
CREATE INDEX idx_activities_lookup ON public.autonomous_hiring_activities(campaign_id, activity_type);
CREATE INDEX idx_candidate_pool_skills ON public.candidate_pool(tenant_id) USING GIN (key_skills);
CREATE INDEX idx_candidate_pool_active ON public.candidate_pool(actively_looking) WHERE actively_looking = true;
CREATE INDEX idx_success_predictions_lookup ON public.success_predictions(dna_match_id, prediction_type);

-- Enable RLS
ALTER TABLE public.founder_profiles ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.dna_matches ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.dna_match_team_requirements ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.autonomous_hiring_campaigns ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.autonomous_hiring_activities ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.candidate_pool ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.success_predictions ENABLE ROW LEVEL SECURITY;

-- RLS Policies
CREATE POLICY "Users see own founder profiles" ON public.founder_profiles
  FOR SELECT USING (auth.uid() = tenant_id);

CREATE POLICY "Users see own DNA matches" ON public.dna_matches
  FOR SELECT USING (auth.uid() = tenant_id);

CREATE POLICY "Users see own match requirements" ON public.dna_match_team_requirements
  FOR SELECT USING (
    dna_match_id IN (SELECT id FROM public.dna_matches WHERE tenant_id = auth.uid())
  );

CREATE POLICY "Users see own campaigns" ON public.autonomous_hiring_campaigns
  FOR SELECT USING (auth.uid() = tenant_id);

CREATE POLICY "Users see own campaign activities" ON public.autonomous_hiring_activities
  FOR SELECT USING (
    campaign_id IN (
      SELECT id FROM public.autonomous_hiring_campaigns WHERE tenant_id = auth.uid()
    )
  );

CREATE POLICY "Users see own candidate pool" ON public.candidate_pool
  FOR SELECT USING (auth.uid() = tenant_id);

CREATE POLICY "Users see own predictions" ON public.success_predictions
  FOR SELECT USING (
    dna_match_id IN (SELECT id FROM public.dna_matches WHERE tenant_id = auth.uid())
  );
