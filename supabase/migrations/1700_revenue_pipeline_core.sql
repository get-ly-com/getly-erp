-- Revenue Intelligence Phase 1: AI Pipeline Management + Deal Scoring
-- Migration 1700: Core pipeline tables with AI scoring
-- Applied: 2026-11-27

CREATE SCHEMA IF NOT EXISTS revenue_intelligence;
GRANT USAGE ON SCHEMA revenue_intelligence TO authenticated;

-- Sales pipeline stages and opportunities
CREATE TABLE IF NOT EXISTS revenue_intelligence.opportunities (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  deal_id TEXT NOT NULL,
  account_name TEXT NOT NULL,
  opportunity_name TEXT NOT NULL,
  stage TEXT CHECK (stage IN ('prospect', 'qualified', 'proposal', 'negotiation', 'closed_won', 'closed_lost')) DEFAULT 'prospect',
  value NUMERIC(14, 2) NOT NULL,
  probability_percent NUMERIC(5, 2),
  expected_close_date DATE,
  owner_id UUID,
  owner_name TEXT,
  created_date DATE DEFAULT CURRENT_DATE,
  created_at TIMESTAMP NOT NULL DEFAULT NOW(),
  updated_at TIMESTAMP NOT NULL DEFAULT NOW(),
  UNIQUE(tenant_id, deal_id)
);

-- AI Deal Scoring Engine
CREATE TABLE IF NOT EXISTS revenue_intelligence.deal_scores (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  opportunity_id UUID NOT NULL REFERENCES revenue_intelligence.opportunities(id) ON DELETE CASCADE,
  engagement_score NUMERIC(3, 2) CHECK (engagement_score >= 0 AND engagement_score <= 1.0),
  budget_confidence NUMERIC(3, 2) CHECK (budget_confidence >= 0 AND budget_confidence <= 1.0),
  decision_maker_score NUMERIC(3, 2) CHECK (decision_maker_score >= 0 AND decision_maker_score <= 1.0),
  timeline_confidence NUMERIC(3, 2) CHECK (timeline_confidence >= 0 AND timeline_confidence <= 1.0),
  competitive_position NUMERIC(3, 2) CHECK (competitive_position >= 0 AND competitive_position <= 1.0),
  overall_win_probability NUMERIC(3, 2) GENERATED ALWAYS AS (
    (engagement_score + budget_confidence + decision_maker_score + timeline_confidence + competitive_position) / 5
  ) STORED,
  next_action TEXT,
  risk_flags TEXT[],
  calculated_at TIMESTAMP NOT NULL DEFAULT NOW(),
  UNIQUE(tenant_id, opportunity_id)
);

-- Sales activity tracking
CREATE TABLE IF NOT EXISTS revenue_intelligence.sales_activities (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  opportunity_id UUID NOT NULL REFERENCES revenue_intelligence.opportunities(id) ON DELETE CASCADE,
  activity_type TEXT CHECK (activity_type IN ('call', 'email', 'meeting', 'proposal', 'demo', 'contract')) NOT NULL,
  activity_date TIMESTAMP NOT NULL,
  notes TEXT,
  sentiment TEXT CHECK (sentiment IN ('positive', 'neutral', 'negative')),
  next_step TEXT,
  created_by_id UUID,
  created_at TIMESTAMP NOT NULL DEFAULT NOW()
);

-- Pipeline velocity tracking
CREATE TABLE IF NOT EXISTS revenue_intelligence.pipeline_velocity (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  opportunity_id UUID NOT NULL REFERENCES revenue_intelligence.opportunities(id) ON DELETE CASCADE,
  previous_stage TEXT,
  new_stage TEXT,
  days_in_stage INT,
  stage_transition_date DATE DEFAULT CURRENT_DATE,
  created_at TIMESTAMP NOT NULL DEFAULT NOW()
);

-- RLS Policies
ALTER TABLE revenue_intelligence.opportunities ENABLE ROW LEVEL SECURITY;
CREATE POLICY opportunities_view ON revenue_intelligence.opportunities FOR SELECT
  USING (tenant_id IN (SELECT tenant_id FROM auth.members WHERE user_id = auth.uid() AND role IN ('owner', 'manager', 'sales')));
CREATE POLICY opportunities_insert ON revenue_intelligence.opportunities FOR INSERT
  WITH CHECK (tenant_id IN (SELECT tenant_id FROM auth.members WHERE user_id = auth.uid() AND role IN ('owner', 'manager', 'sales')));
CREATE POLICY opportunities_update ON revenue_intelligence.opportunities FOR UPDATE
  USING (tenant_id IN (SELECT tenant_id FROM auth.members WHERE user_id = auth.uid() AND role IN ('owner', 'manager', 'sales')))
  WITH CHECK (tenant_id IN (SELECT tenant_id FROM auth.members WHERE user_id = auth.uid() AND role IN ('owner', 'manager', 'sales')));

ALTER TABLE revenue_intelligence.deal_scores ENABLE ROW LEVEL SECURITY;
CREATE POLICY deal_scores_view ON revenue_intelligence.deal_scores FOR SELECT
  USING (tenant_id IN (SELECT tenant_id FROM auth.members WHERE user_id = auth.uid() AND role IN ('owner', 'manager', 'sales')));

ALTER TABLE revenue_intelligence.sales_activities ENABLE ROW LEVEL SECURITY;
CREATE POLICY sales_activities_view ON revenue_intelligence.sales_activities FOR SELECT
  USING (tenant_id IN (SELECT tenant_id FROM auth.members WHERE user_id = auth.uid() AND role IN ('owner', 'manager', 'sales')));
CREATE POLICY sales_activities_insert ON revenue_intelligence.sales_activities FOR INSERT
  WITH CHECK (tenant_id IN (SELECT tenant_id FROM auth.members WHERE user_id = auth.uid() AND role IN ('owner', 'manager', 'sales')));

ALTER TABLE revenue_intelligence.pipeline_velocity ENABLE ROW LEVEL SECURITY;
CREATE POLICY pipeline_velocity_view ON revenue_intelligence.pipeline_velocity FOR SELECT
  USING (tenant_id IN (SELECT tenant_id FROM auth.members WHERE user_id = auth.uid() AND role IN ('owner', 'manager', 'sales')));

-- Indexes
CREATE INDEX idx_opportunities_tenant ON revenue_intelligence.opportunities(tenant_id);
CREATE INDEX idx_opportunities_stage ON revenue_intelligence.opportunities(stage);
CREATE INDEX idx_opportunities_owner ON revenue_intelligence.opportunities(owner_id);
CREATE INDEX idx_deal_scores_win_prob ON revenue_intelligence.deal_scores(overall_win_probability DESC);
CREATE INDEX idx_sales_activities_opp ON revenue_intelligence.sales_activities(opportunity_id);
CREATE INDEX idx_sales_activities_date ON revenue_intelligence.sales_activities(activity_date DESC);
CREATE INDEX idx_pipeline_velocity_opp ON revenue_intelligence.pipeline_velocity(opportunity_id);

-- Grants
GRANT SELECT, INSERT, UPDATE ON revenue_intelligence.opportunities TO authenticated;
GRANT SELECT ON revenue_intelligence.deal_scores TO authenticated;
GRANT SELECT, INSERT ON revenue_intelligence.sales_activities TO authenticated;
GRANT SELECT ON revenue_intelligence.pipeline_velocity TO authenticated;
