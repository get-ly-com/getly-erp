-- Migration: Layer 4 - Cross-Industry Talent Arbitrage & Founding Opportunities
-- Creates network graph, opportunity matching, and co-founder matching for autonomous business launches
-- Connections: 1926 candidate_pool, 1927 business_dna_executions

CREATE TABLE IF NOT EXISTS public.talent_network_graph (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,

  -- Node Info
  person_id UUID NOT NULL UNIQUE,
  person_name VARCHAR(255),
  current_role VARCHAR(100),
  current_company VARCHAR(255),

  -- Skills & Experience
  primary_skills JSONB, -- Top 3-5 skills
  skill_depth_score NUMERIC(3,2),

  -- Career History
  industries_worked JSONB, -- ["industry1", "industry2"]
  countries_worked JSONB, -- ["country1", "country2"]
  years_in_primary_industry INT,

  -- Network Position
  connection_count INT,
  referral_count INT,

  -- Potential as Founder
  founder_potential_score NUMERIC(3,2),
  leadership_evidence TEXT,

  -- Opportunity Scores
  likelihood_to_move NUMERIC(3,2),
  timing_to_consider_opportunity INT, -- months

  created_at TIMESTAMP DEFAULT NOW(),
  updated_at TIMESTAMP DEFAULT NOW()
);

CREATE TABLE IF NOT EXISTS public.talent_network_edges (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),

  -- Connection
  from_person_id UUID NOT NULL REFERENCES public.talent_network_graph(person_id) ON DELETE CASCADE,
  to_person_id UUID NOT NULL REFERENCES public.talent_network_graph(person_id) ON DELETE CASCADE,

  -- Relationship
  relationship_type VARCHAR(50), -- 'colleague', 'direct_report', 'manager', 'mentor', 'friend'
  connection_strength INT, -- 1-10

  -- Communication
  last_interaction TIMESTAMP,
  interaction_frequency VARCHAR(50), -- 'daily', 'weekly', 'monthly'

  created_at TIMESTAMP DEFAULT NOW(),
  UNIQUE(from_person_id, to_person_id)
);

CREATE TABLE IF NOT EXISTS public.cross_industry_talent_moves (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,

  -- Move Analysis
  from_industry VARCHAR(50),
  to_industry VARCHAR(50),
  from_country VARCHAR(3),
  to_country VARCHAR(3),

  -- Success Metrics
  candidate_success_rate NUMERIC(3,2),
  avg_time_to_productivity_days INT,
  revenue_impact_first_year NUMERIC(15,2),
  retention_rate_12m NUMERIC(3,2),

  -- Similar Roles
  from_role_title VARCHAR(100),
  to_role_title VARCHAR(100),
  skill_transfer_pct NUMERIC(3,2),

  -- Candidate Pool
  candidate_pool_size INT,
  actively_looking_count INT,

  created_at TIMESTAMP DEFAULT NOW(),
  updated_at TIMESTAMP DEFAULT NOW()
);

CREATE TABLE IF NOT EXISTS public.founding_opportunities (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,

  -- Opportunity Details
  source_candidate_id UUID NOT NULL REFERENCES public.talent_network_graph(person_id) ON DELETE CASCADE,

  -- Potential Business
  target_industry VARCHAR(50),
  target_country VARCHAR(3),

  -- Why This Candidate?
  match_reasoning JSONB, -- { "strengths": [], "readiness": "", "market_fit": "" }

  -- Business Potential
  revenue_potential_12m NUMERIC(15,2),
  success_probability NUMERIC(3,2),
  required_capital NUMERIC(15,2),
  runway_months INT,

  -- Recommended Team
  co_founder_1_candidate_id UUID, -- Identified via network
  co_founder_2_candidate_id UUID,
  core_team_size INT,

  -- Launch Details
  recommended_launch_date DATE,
  time_to_profitability_months INT,

  -- Status
  status VARCHAR(50) DEFAULT 'identified', -- 'identified', 'approached', 'considering', 'launching', 'launched', 'rejected'
  conversation_started_at TIMESTAMP,

  created_at TIMESTAMP DEFAULT NOW(),
  updated_at TIMESTAMP DEFAULT NOW()
);

CREATE TABLE IF NOT EXISTS public.co_founder_matches (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  opportunity_id UUID NOT NULL REFERENCES public.founding_opportunities(id) ON DELETE CASCADE,

  -- Co-founders
  primary_founder_id UUID NOT NULL REFERENCES public.talent_network_graph(person_id) ON DELETE CASCADE,
  co_founder_id UUID NOT NULL REFERENCES public.talent_network_graph(person_id) ON DELETE CASCADE,

  -- Complementary Analysis
  skill_complementarity_score NUMERIC(3,2),
  experience_complementarity_score NUMERIC(3,2),
  network_overlap_score NUMERIC(3,2),

  -- Compatibility
  leadership_style_match NUMERIC(3,2),
  previous_collaboration BOOLEAN,
  network_connection_distance INT,

  -- Relationship Strength
  warm_intro_path JSONB, -- ["person_a", "person_b", "person_c"] (referral chain)

  -- Success Prediction
  team_success_probability NUMERIC(3,2),
  recommended_equity_split JSONB, -- { "primary": 0.60, "co": 0.40 }

  created_at TIMESTAMP DEFAULT NOW()
);

CREATE TABLE IF NOT EXISTS public.autonomous_launch_plans (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  opportunity_id UUID NOT NULL REFERENCES public.founding_opportunities(id) ON DELETE CASCADE,

  -- Launch Details
  business_name VARCHAR(255),
  launch_phase VARCHAR(50) DEFAULT 'pre_launch', -- 'pre_launch', 'incorporation', 'setup', 'go_live', 'live'

  -- Components
  legal_entity_created BOOLEAN DEFAULT FALSE,
  entity_registration_date TIMESTAMP,

  erp_configured BOOLEAN DEFAULT FALSE,
  erp_setup_date TIMESTAMP,

  website_live BOOLEAN DEFAULT FALSE,
  website_launch_date TIMESTAMP,

  first_customers_acquired INT DEFAULT 0,

  -- Team
  founders_hired INT DEFAULT 0,
  core_team_size INT,

  -- Financials
  initial_capital NUMERIC(15,2),
  burn_rate NUMERIC(15,2),
  runway_months INT,

  -- Launch Milestones
  milestones_planned JSONB, -- [{ "date": "", "milestone": "", "owner": "" }]

  created_at TIMESTAMP DEFAULT NOW(),
  updated_at TIMESTAMP DEFAULT NOW()
);

CREATE TABLE IF NOT EXISTS public.launch_milestones_tracker (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  launch_plan_id UUID NOT NULL REFERENCES public.autonomous_launch_plans(id) ON DELETE CASCADE,

  -- Milestone
  milestone_name VARCHAR(255),
  milestone_category VARCHAR(50), -- 'legal', 'technical', 'marketing', 'sales', 'team'

  -- Timeline
  planned_date DATE,
  actual_date DATE,

  -- Status
  status VARCHAR(50) DEFAULT 'pending', -- 'pending', 'in_progress', 'completed', 'blocked'

  -- Ownership
  owner_role VARCHAR(100),
  owner_candidate_id UUID,

  -- Outcomes
  success BOOLEAN,
  output_notes TEXT,

  created_at TIMESTAMP DEFAULT NOW(),
  updated_at TIMESTAMP DEFAULT NOW()
);

CREATE TABLE IF NOT EXISTS public.network_viral_referral_tracking (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,

  -- Referral Network
  referrer_candidate_id UUID NOT NULL REFERENCES public.talent_network_graph(person_id) ON DELETE CASCADE,
  referred_candidate_id UUID NOT NULL REFERENCES public.talent_network_graph(person_id) ON DELETE CASCADE,

  -- Opportunity
  opportunity_id UUID REFERENCES public.founding_opportunities(id) ON DELETE SET NULL,
  launch_plan_id UUID REFERENCES public.autonomous_launch_plans(id) ON DELETE SET NULL,

  -- Referral Details
  referral_type VARCHAR(50), -- 'co_founder', 'core_team', 'advisor'

  -- Incentives
  incentive_offered NUMERIC(10,2),
  incentive_earned NUMERIC(10,2),

  -- Outcomes
  referral_accepted BOOLEAN DEFAULT FALSE,
  acceptance_date TIMESTAMP,

  created_at TIMESTAMP DEFAULT NOW(),
  updated_at TIMESTAMP DEFAULT NOW()
);

-- Indexes
CREATE INDEX idx_talent_network_lookup ON public.talent_network_graph(person_id, founder_potential_score);
CREATE INDEX idx_talent_network_skills ON public.talent_network_graph(tenant_id) USING GIN (primary_skills);
CREATE INDEX idx_network_edges_lookup ON public.talent_network_edges(from_person_id, connection_strength);
CREATE INDEX idx_cross_industry_lookup ON public.cross_industry_talent_moves(from_industry, to_industry);
CREATE INDEX idx_opportunities_lookup ON public.founding_opportunities(source_candidate_id, status);
CREATE INDEX idx_opportunities_potential ON public.founding_opportunities(revenue_potential_12m DESC);
CREATE INDEX idx_co_founder_matches_lookup ON public.co_founder_matches(opportunity_id, team_success_probability);
CREATE INDEX idx_launch_plans_lookup ON public.autonomous_launch_plans(opportunity_id, launch_phase);
CREATE INDEX idx_milestones_lookup ON public.launch_milestones_tracker(launch_plan_id, status);
CREATE INDEX idx_referral_tracking_lookup ON public.network_viral_referral_tracking(tenant_id, referral_accepted);

-- Enable RLS
ALTER TABLE public.talent_network_graph ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.talent_network_edges ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.cross_industry_talent_moves ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.founding_opportunities ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.co_founder_matches ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.autonomous_launch_plans ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.launch_milestones_tracker ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.network_viral_referral_tracking ENABLE ROW LEVEL SECURITY;

-- RLS Policies
CREATE POLICY "Users see own network" ON public.talent_network_graph
  FOR SELECT USING (auth.uid() = tenant_id);

CREATE POLICY "Users see own network edges" ON public.talent_network_edges
  FOR SELECT USING (
    from_person_id IN (
      SELECT person_id FROM public.talent_network_graph WHERE tenant_id = auth.uid()
    )
  );

CREATE POLICY "Users see own cross-industry" ON public.cross_industry_talent_moves
  FOR SELECT USING (auth.uid() = tenant_id);

CREATE POLICY "Users see own opportunities" ON public.founding_opportunities
  FOR SELECT USING (auth.uid() = tenant_id);

CREATE POLICY "Users see own co-founder matches" ON public.co_founder_matches
  FOR SELECT USING (
    opportunity_id IN (
      SELECT id FROM public.founding_opportunities WHERE tenant_id = auth.uid()
    )
  );

CREATE POLICY "Users see own launch plans" ON public.autonomous_launch_plans
  FOR SELECT USING (auth.uid() = tenant_id);

CREATE POLICY "Users see own milestones" ON public.launch_milestones_tracker
  FOR SELECT USING (
    launch_plan_id IN (
      SELECT id FROM public.autonomous_launch_plans WHERE tenant_id = auth.uid()
    )
  );

CREATE POLICY "Users see own referrals" ON public.network_viral_referral_tracking
  FOR SELECT USING (auth.uid() = tenant_id);
