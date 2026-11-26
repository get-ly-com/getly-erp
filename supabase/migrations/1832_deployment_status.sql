-- Migration 1832: Deployment Status & Feature Rollout Tracking
-- Creates tables to track deployment progress and feature rollout across all phases
-- Part of Phase 5: Deployment Orchestration & Market Disruption

-- Deployment Status Table (Track all 5 phases)
CREATE TABLE IF NOT EXISTS public.deployment_status (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),

  -- Phase & Component
  phase INT NOT NULL, -- 1-5
  phase_name VARCHAR(100), -- "Network Intelligence", "Autonomous Agents", etc.
  component_name VARCHAR(100) NOT NULL, -- "database_migrations", "api_routes", "frontend_pages", "monitoring", etc.

  -- Status Tracking
  status VARCHAR(50) NOT NULL DEFAULT 'pending', -- pending, in_progress, completed, failed, rolled_back
  status_description TEXT,

  -- Deployment Details
  deployed_by VARCHAR(100), -- User who deployed
  deployment_timestamp TIMESTAMP,
  deployment_duration_seconds INT, -- How long deployment took

  -- Verification
  production_verified BOOLEAN DEFAULT false,
  verification_timestamp TIMESTAMP,
  verification_result TEXT,

  -- Rollback Support
  rollback_available BOOLEAN DEFAULT true,
  rollback_timestamp TIMESTAMP,
  rollback_reason TEXT,

  -- Performance Metrics
  api_response_time_ms NUMERIC(10,2), -- Average response time
  error_rate_percent NUMERIC(5,2), -- Error rate post-deployment
  uptime_percent NUMERIC(5,2), -- Uptime %

  -- Details
  deployment_notes TEXT,
  created_at TIMESTAMP DEFAULT NOW(),
  updated_at TIMESTAMP DEFAULT NOW()
);

-- Feature Rollout Tracker (Progressive rollout to users)
CREATE TABLE IF NOT EXISTS public.feature_rollout_tracker (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),

  -- Feature Definition
  feature_name VARCHAR(100) NOT NULL, -- "tax_optimization", "audit_certificates", etc.
  feature_category VARCHAR(50), -- "compliance", "optimization", "reporting", "integration"
  feature_description TEXT,
  related_phase INT, -- Which phase this feature belongs to (1-5)

  -- Rollout Progress
  rollout_percent NUMERIC(5,2) NOT NULL DEFAULT 0, -- 0-100% of users enabled
  users_enabled INT DEFAULT 0, -- Absolute number of users enabled
  total_users INT DEFAULT 0, -- Total addressable users

  -- Rollout Stages
  stage_1_enabled_percent NUMERIC(5,2) DEFAULT 0, -- Early access
  stage_2_enabled_percent NUMERIC(5,2) DEFAULT 0, -- Beta users
  stage_3_enabled_percent NUMERIC(5,2) DEFAULT 0, -- Enterprise users
  stage_4_enabled_percent NUMERIC(5,2) DEFAULT 0, -- All users

  -- Early Feedback
  early_feedback_score NUMERIC(3,2), -- 0.0-5.0 user satisfaction
  early_bug_count INT DEFAULT 0,
  early_critical_issues INT DEFAULT 0,
  user_feedback_summary TEXT,

  -- Rollout Timeline
  rollout_start_date TIMESTAMP,
  rollout_target_date TIMESTAMP,
  rollout_completion_date TIMESTAMP,

  -- Enable/Disable Control
  feature_enabled BOOLEAN DEFAULT true,
  can_be_disabled_by_user BOOLEAN DEFAULT false, -- Can users turn this off?

  -- Dependencies
  depends_on_features JSONB, -- ["feature_name_1", "feature_name_2"]
  blocking_features JSONB, -- Features blocked by this one

  -- Metrics
  adoption_rate_percent NUMERIC(5,2), -- Percent of enabled users actively using
  daily_active_users INT, -- Users using it daily
  feature_usage_hours_per_user NUMERIC(8,2), -- Average hours used per user

  created_at TIMESTAMP DEFAULT NOW(),
  updated_at TIMESTAMP DEFAULT NOW()
);

-- Go-Live Announcement Tracker
CREATE TABLE IF NOT EXISTS public.golive_announcements (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),

  -- Announcement Details
  announcement_title VARCHAR(200) NOT NULL,
  announcement_type VARCHAR(50), -- "press_release", "blog_post", "customer_email", "social_thread"
  announcement_body TEXT NOT NULL,

  -- Distribution
  distribution_channels JSONB, -- ["blog", "press", "email", "twitter", "linkedin"]
  target_audience VARCHAR(50), -- "customers", "press", "investors", "public"

  -- Timing
  scheduled_date TIMESTAMP,
  published_date TIMESTAMP,
  is_published BOOLEAN DEFAULT false,

  -- Metrics
  expected_reach INT, -- Estimated people who will see it
  actual_reach INT, -- Actual views/impressions
  engagement_clicks INT,
  engagement_shares INT,

  -- Content
  highlights JSONB, -- Key points to emphasize
  call_to_action VARCHAR(200),

  created_at TIMESTAMP DEFAULT NOW(),
  updated_at TIMESTAMP DEFAULT NOW()
);

-- Indexes for Performance
CREATE INDEX idx_deployment_phase ON public.deployment_status(phase);
CREATE INDEX idx_deployment_status ON public.deployment_status(status);
CREATE INDEX idx_deployment_updated ON public.deployment_status(updated_at DESC);

CREATE INDEX idx_feature_rollout_phase ON public.feature_rollout_tracker(related_phase);
CREATE INDEX idx_feature_rollout_percent ON public.feature_rollout_tracker(rollout_percent);
CREATE INDEX idx_feature_rollout_updated ON public.feature_rollout_tracker(updated_at DESC);

CREATE INDEX idx_golive_published ON public.golive_announcements(is_published);
CREATE INDEX idx_golive_published_date ON public.golive_announcements(published_date DESC);

-- Enable RLS
ALTER TABLE public.deployment_status ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.feature_rollout_tracker ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.golive_announcements ENABLE ROW LEVEL SECURITY;

-- RLS Policies - deployment_status (admin only write, authenticated read)
CREATE POLICY "deployment_status_read" ON public.deployment_status
  FOR SELECT USING (TRUE);
CREATE POLICY "deployment_status_write" ON public.deployment_status
  FOR ALL USING (auth.jwt() ->> 'role' = 'admin');

-- RLS Policies - feature_rollout_tracker (admin only write, authenticated read)
CREATE POLICY "feature_rollout_read" ON public.feature_rollout_tracker
  FOR SELECT USING (TRUE);
CREATE POLICY "feature_rollout_write" ON public.feature_rollout_tracker
  FOR ALL USING (auth.jwt() ->> 'role' = 'admin');

-- RLS Policies - golive_announcements (admin only write, authenticated read)
CREATE POLICY "golive_read" ON public.golive_announcements
  FOR SELECT USING (TRUE);
CREATE POLICY "golive_write" ON public.golive_announcements
  FOR ALL USING (auth.jwt() ->> 'role' = 'admin');

-- Grant permissions
GRANT SELECT ON public.deployment_status TO authenticated;
GRANT SELECT ON public.feature_rollout_tracker TO authenticated;
GRANT SELECT ON public.golive_announcements TO authenticated;

-- Seed Initial Deployment Status (5 phases)
INSERT INTO public.deployment_status
(phase, phase_name, component_name, status, status_description)
VALUES
  (1, 'Network Intelligence', 'database_migrations', 'pending', 'Phase 1 database setup'),
  (1, 'Network Intelligence', 'rpc_functions', 'pending', 'Network intelligence RPCs'),
  (1, 'Network Intelligence', 'api_routes', 'pending', 'API endpoints for network data'),
  (1, 'Network Intelligence', 'frontend_pages', 'pending', 'Dashboard and UI components'),

  (2, 'Autonomous Agents', 'database_migrations', 'pending', 'Phase 2 database setup'),
  (2, 'Autonomous Agents', 'agent_orchestration', 'pending', 'Agent scheduling and routing'),
  (2, 'Autonomous Agents', 'api_routes', 'pending', 'Agent API endpoints'),
  (2, 'Autonomous Agents', 'monitoring', 'pending', 'Agent health monitoring'),

  (3, 'Arbitrage Engine', 'database_migrations', 'pending', 'Phase 3 database setup'),
  (3, 'Arbitrage Engine', 'routing_engine', 'pending', 'Real-time arbitrage routing'),
  (3, 'Arbitrage Engine', 'transaction_processor', 'pending', 'Transaction routing executor'),

  (4, 'Insurance Underwriting', 'database_migrations', 'pending', 'Phase 4 database setup'),
  (4, 'Insurance Underwriting', 'underwriting_engine', 'pending', 'Automated underwriting system'),
  (4, 'Insurance Underwriting', 'claim_processing', 'pending', 'Claim processing automation'),

  (5, 'Deployment Orchestration', 'market_metrics', 'in_progress', 'Market disruption tracking'),
  (5, 'Deployment Orchestration', 'competitive_tracking', 'in_progress', 'Competitor intelligence'),
  (5, 'Deployment Orchestration', 'full_verification', 'pending', 'Production verification'),
  (5, 'Deployment Orchestration', 'monitoring_ops', 'pending', 'Monitoring and alerting setup');

-- Seed Initial Feature Rollout (all 5 phases' key features)
INSERT INTO public.feature_rollout_tracker
(feature_name, feature_category, feature_description, related_phase, rollout_percent, stage_1_enabled_percent)
VALUES
  ('network_intelligence', 'compliance', 'Real-time network intelligence across 189 countries', 1, 0, 0),
  ('pattern_learning', 'compliance', 'AI learns compliance patterns from network', 1, 0, 0),

  ('autonomous_agents', 'automation', 'Autonomous agents for routine compliance tasks', 2, 0, 0),
  ('batch_processing', 'automation', 'Batch processing of compliance tasks', 2, 0, 0),

  ('tax_arbitrage', 'optimization', 'Real-time tax optimization through arbitrage routing', 3, 0, 0),
  ('fx_routing', 'optimization', 'FX-aware transaction routing', 3, 0, 0),

  ('insurance_underwriting', 'risk', 'Automated compliance insurance underwriting', 4, 0, 0),
  ('claim_automation', 'risk', 'Automated claim processing', 4, 0, 0),

  ('market_disruption_dashboard', 'analytics', 'Live competitive advantage metrics', 5, 0, 0),
  ('network_effects_tracking', 'analytics', 'Network effects and moat strength tracking', 5, 0, 0);

-- Seed Initial Go-Live Announcement
INSERT INTO public.golive_announcements
(announcement_title, announcement_type, announcement_body, distribution_channels, target_audience, highlights, call_to_action)
VALUES
  (
    'Getly Launches 5-Phase Disruption: Network Intelligence, Autonomous Agents, Arbitrage Engine, Insurance Underwriting',
    'press_release',
    'Getly is making compliance invisible across 189+ countries and 1,350+ industries. With 5-phase autonomous system, setup is 26x faster, compliance costs 10x cheaper, audits complete 12x faster.',
    '["blog", "press", "email", "twitter", "linkedin"]',
    'customers',
    '["26x faster setup", "10x cheaper compliance", "12x faster audits", "$500K+ annual tax savings", "Automatic compliance certificates"]',
    'Sign up now for early access to market-leading autonomous compliance'
  );
