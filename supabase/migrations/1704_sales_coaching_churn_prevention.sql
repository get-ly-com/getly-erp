-- Revenue Intelligence Phase 5: Autonomous Sales Coaching + Churn Prevention
-- Migration 1704: AI coaching and customer retention
-- Applied: 2026-11-27

-- Sales coaching recommendations
CREATE TABLE IF NOT EXISTS revenue_intelligence.sales_coaching (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  sales_rep_id UUID NOT NULL,
  sales_rep_name TEXT NOT NULL,
  coaching_type TEXT CHECK (coaching_type IN ('pipeline', 'deal_strategy', 'objection_handling', 'pricing', 'competitive', 'skill_gap')) NOT NULL,
  recommendation TEXT NOT NULL,
  priority INT CHECK (priority BETWEEN 1 AND 5),
  expected_impact_percent NUMERIC(5, 2),
  resource_link TEXT,
  status TEXT CHECK (status IN ('pending', 'viewed', 'in_progress', 'completed')) DEFAULT 'pending',
  created_at TIMESTAMP NOT NULL DEFAULT NOW(),
  updated_at TIMESTAMP NOT NULL DEFAULT NOW()
);

-- Churn prediction models
CREATE TABLE IF NOT EXISTS revenue_intelligence.churn_prediction (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  account_id TEXT NOT NULL,
  account_name TEXT NOT NULL,
  churn_risk_score NUMERIC(3, 2) CHECK (churn_risk_score >= 0 AND churn_risk_score <= 1.0),
  risk_level TEXT CHECK (risk_level IN ('low', 'medium', 'high', 'critical')) GENERATED ALWAYS AS (
    CASE
      WHEN churn_risk_score >= 0.8 THEN 'critical'
      WHEN churn_risk_score >= 0.6 THEN 'high'
      WHEN churn_risk_score >= 0.3 THEN 'medium'
      ELSE 'low'
    END
  ) STORED,
  predicted_churn_date DATE,
  primary_risk_factor TEXT,
  secondary_factors TEXT[],
  recommended_action TEXT,
  created_at TIMESTAMP NOT NULL DEFAULT NOW(),
  updated_at TIMESTAMP NOT NULL DEFAULT NOW(),
  UNIQUE(tenant_id, account_id)
);

-- Customer health scores
CREATE TABLE IF NOT EXISTS revenue_intelligence.customer_health (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  account_id TEXT NOT NULL,
  account_name TEXT NOT NULL,
  nps_score INT CHECK (nps_score >= -100 AND nps_score <= 100),
  usage_score NUMERIC(3, 2),
  support_sentiment NUMERIC(3, 2),
  payment_health NUMERIC(3, 2),
  expansion_opportunity NUMERIC(3, 2),
  overall_health_score NUMERIC(3, 2) GENERATED ALWAYS AS (
    (COALESCE(usage_score, 0.5) + COALESCE(support_sentiment, 0.5) + COALESCE(payment_health, 0.5) + COALESCE(expansion_opportunity, 0.5)) / 4
  ) STORED,
  health_status TEXT CHECK (health_status IN ('thriving', 'healthy', 'at_risk', 'critical')) DEFAULT 'healthy',
  last_check_date DATE DEFAULT CURRENT_DATE,
  created_at TIMESTAMP NOT NULL DEFAULT NOW(),
  updated_at TIMESTAMP NOT NULL DEFAULT NOW(),
  UNIQUE(tenant_id, account_id)
);

-- Retention actions and playbooks
CREATE TABLE IF NOT EXISTS revenue_intelligence.retention_actions (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  account_id TEXT NOT NULL,
  action_type TEXT CHECK (action_type IN ('health_check', 'win_back_campaign', 'upgrade_offer', 'loyalty_incentive', 'executive_engagement')) NOT NULL,
  action_description TEXT NOT NULL,
  assigned_owner_id UUID,
  assigned_owner_name TEXT,
  expected_impact_percent NUMERIC(5, 2),
  status TEXT CHECK (status IN ('pending', 'in_progress', 'completed', 'failed')) DEFAULT 'pending',
  due_date DATE,
  completion_date DATE,
  created_at TIMESTAMP NOT NULL DEFAULT NOW(),
  updated_at TIMESTAMP NOT NULL DEFAULT NOW()
);

-- RLS Policies
ALTER TABLE revenue_intelligence.sales_coaching ENABLE ROW LEVEL SECURITY;
CREATE POLICY coaching_view ON revenue_intelligence.sales_coaching FOR SELECT
  USING (tenant_id IN (SELECT tenant_id FROM auth.members WHERE user_id = auth.uid() AND role IN ('owner', 'manager', 'sales')));
CREATE POLICY coaching_update ON revenue_intelligence.sales_coaching FOR UPDATE
  USING (tenant_id IN (SELECT tenant_id FROM auth.members WHERE user_id = auth.uid() AND role IN ('owner', 'manager', 'sales')))
  WITH CHECK (tenant_id IN (SELECT tenant_id FROM auth.members WHERE user_id = auth.uid() AND role IN ('owner', 'manager', 'sales')));

ALTER TABLE revenue_intelligence.churn_prediction ENABLE ROW LEVEL SECURITY;
CREATE POLICY churn_pred_view ON revenue_intelligence.churn_prediction FOR SELECT
  USING (tenant_id IN (SELECT tenant_id FROM auth.members WHERE user_id = auth.uid() AND role IN ('owner', 'manager', 'customer_success')));

ALTER TABLE revenue_intelligence.customer_health ENABLE ROW LEVEL SECURITY;
CREATE POLICY health_view ON revenue_intelligence.customer_health FOR SELECT
  USING (tenant_id IN (SELECT tenant_id FROM auth.members WHERE user_id = auth.uid() AND role IN ('owner', 'manager', 'customer_success')));

ALTER TABLE revenue_intelligence.retention_actions ENABLE ROW LEVEL SECURITY;
CREATE POLICY retention_view ON revenue_intelligence.retention_actions FOR SELECT
  USING (tenant_id IN (SELECT tenant_id FROM auth.members WHERE user_id = auth.uid() AND role IN ('owner', 'manager', 'customer_success')));
CREATE POLICY retention_update ON revenue_intelligence.retention_actions FOR UPDATE
  USING (tenant_id IN (SELECT tenant_id FROM auth.members WHERE user_id = auth.uid() AND role IN ('owner', 'manager', 'customer_success')))
  WITH CHECK (tenant_id IN (SELECT tenant_id FROM auth.members WHERE user_id = auth.uid() AND role IN ('owner', 'manager', 'customer_success')));

-- Indexes
CREATE INDEX idx_coaching_rep ON revenue_intelligence.sales_coaching(sales_rep_id);
CREATE INDEX idx_coaching_priority ON revenue_intelligence.sales_coaching(priority DESC);
CREATE INDEX idx_churn_risk ON revenue_intelligence.churn_prediction(churn_risk_score DESC);
CREATE INDEX idx_health_score ON revenue_intelligence.customer_health(overall_health_score);
CREATE INDEX idx_health_status ON revenue_intelligence.customer_health(health_status);
CREATE INDEX idx_retention_account ON revenue_intelligence.retention_actions(account_id);
CREATE INDEX idx_retention_status ON revenue_intelligence.retention_actions(status);

-- Grants
GRANT SELECT, INSERT, UPDATE ON revenue_intelligence.sales_coaching TO authenticated;
GRANT SELECT ON revenue_intelligence.churn_prediction TO authenticated;
GRANT SELECT ON revenue_intelligence.customer_health TO authenticated;
GRANT SELECT, INSERT, UPDATE ON revenue_intelligence.retention_actions TO authenticated;
