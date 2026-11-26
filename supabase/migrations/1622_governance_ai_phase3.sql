-- Governance OS Phase 3: AI Co-Pilots and Regulatory Intelligence
-- Migration 1622: AI agents, regulatory tracking, and predictive intelligence
-- Applied: 2026-11-26

-- Industry AI Co-Pilots: One per industry per country (1,350 industries × 189 countries)
CREATE TABLE IF NOT EXISTS governance.ai_copiots (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  copilot_id TEXT NOT NULL UNIQUE, -- Format: "ai_copilot_construction_us" (1,350 industries × 189 countries)
  industry_code TEXT NOT NULL,
  jurisdiction TEXT NOT NULL,
  copilot_name TEXT NOT NULL,
  model_version TEXT,
  training_data_last_updated TIMESTAMP,
  prediction_accuracy NUMERIC CHECK (prediction_accuracy >= 0 AND prediction_accuracy <= 100),
  status TEXT CHECK (status IN ('active', 'training', 'paused')) DEFAULT 'active',
  metadata JSONB,
  created_at TIMESTAMP NOT NULL DEFAULT NOW(),
  updated_at TIMESTAMP NOT NULL DEFAULT NOW(),
  UNIQUE(industry_code, jurisdiction)
);

-- Regulatory Changes: Real-time tracking of regulatory changes globally
CREATE TABLE IF NOT EXISTS governance.regulatory_changes (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  change_id TEXT NOT NULL UNIQUE,
  industry_code TEXT NOT NULL,
  jurisdiction TEXT NOT NULL,
  change_type TEXT NOT NULL CHECK (change_type IN ('new_regulation', 'amendment', 'repeal', 'guidance', 'precedent')),
  change_title TEXT NOT NULL,
  change_description TEXT,
  change_date DATE,
  effective_date DATE,
  impact_level TEXT CHECK (impact_level IN ('critical', 'high', 'medium', 'low')),
  affected_companies_estimate INT,
  estimated_compliance_cost NUMERIC,
  source_url TEXT,
  source_type TEXT, -- 'government', 'regulatory_body', 'court', 'precedent'
  related_regulation_ids UUID[],
  status TEXT CHECK (status IN ('published', 'draft', 'pending', 'enforced')) DEFAULT 'published',
  created_at TIMESTAMP NOT NULL DEFAULT NOW()
);

-- Predictive Regulatory Alerts: 90-day foresight into coming regulatory changes
CREATE TABLE IF NOT EXISTS governance.regulatory_alerts (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  alert_type TEXT NOT NULL CHECK (alert_type IN ('regulation_coming', 'amendment_proposed', 'deadline_approaching', 'precedent_set')),
  industry_code TEXT NOT NULL,
  jurisdiction TEXT NOT NULL,
  alert_title TEXT NOT NULL,
  alert_description TEXT,
  days_until_effective INT, -- e.g., 90 means change in 90 days
  confidence_score NUMERIC CHECK (confidence_score >= 0 AND confidence_score <= 100),
  preparedness_score NUMERIC CHECK (preparedness_score >= 0 AND preparedness_score <= 100),
  recommended_actions TEXT[],
  resource_links TEXT[],
  status TEXT CHECK (status IN ('active', 'acknowledged', 'resolved')) DEFAULT 'active',
  created_at TIMESTAMP NOT NULL DEFAULT NOW(),
  updated_at TIMESTAMP NOT NULL DEFAULT NOW()
);

-- Autonomous Lobbying Intelligence: Aggregated compliance issues for lobbying
CREATE TABLE IF NOT EXISTS governance.lobbying_intelligence (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  jurisdiction TEXT NOT NULL,
  industry_code TEXT NOT NULL,
  issue_title TEXT NOT NULL,
  issue_description TEXT,
  companies_affected INT,
  total_economic_impact NUMERIC,
  recommended_regulatory_changes TEXT[],
  evidence_points TEXT[],
  source_insights TEXT[],
  priority_level TEXT CHECK (priority_level IN ('critical', 'high', 'medium', 'low')),
  created_at TIMESTAMP NOT NULL DEFAULT NOW(),
  updated_at TIMESTAMP NOT NULL DEFAULT NOW(),
  UNIQUE(jurisdiction, industry_code, issue_title)
);

-- Compliance Performance Metrics: Track compliance AI predictions vs actual violations
CREATE TABLE IF NOT EXISTS governance.ai_performance_metrics (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  copilot_id TEXT NOT NULL REFERENCES governance.ai_copiots(copilot_id) ON DELETE CASCADE,
  metric_period TEXT, -- 'weekly', 'monthly', 'quarterly'
  prediction_accuracy NUMERIC,
  true_positives INT,
  false_positives INT,
  true_negatives INT,
  false_negatives INT,
  precision NUMERIC,
  recall NUMERIC,
  f1_score NUMERIC,
  created_at TIMESTAMP NOT NULL DEFAULT NOW()
);

-- Indexes
CREATE INDEX idx_ai_copiots_industry_jurisdiction ON governance.ai_copiots(industry_code, jurisdiction);
CREATE INDEX idx_regulatory_changes_industry_jurisdiction ON governance.regulatory_changes(industry_code, jurisdiction);
CREATE INDEX idx_regulatory_changes_effective_date ON governance.regulatory_changes(effective_date);
CREATE INDEX idx_regulatory_alerts_tenant_days ON governance.regulatory_alerts(tenant_id, days_until_effective);
CREATE INDEX idx_regulatory_alerts_jurisdiction ON governance.regulatory_alerts(jurisdiction);
CREATE INDEX idx_lobbying_intelligence_jurisdiction_industry ON governance.lobbying_intelligence(jurisdiction, industry_code);
CREATE INDEX idx_lobbying_intelligence_impact ON governance.lobbying_intelligence(total_economic_impact DESC);
CREATE INDEX idx_ai_performance_copilot ON governance.ai_performance_metrics(copilot_id);

-- RLS Policies
ALTER TABLE governance.ai_copiots ENABLE ROW LEVEL SECURITY;
CREATE POLICY ai_copiots_view ON governance.ai_copiots FOR SELECT USING (TRUE);

ALTER TABLE governance.regulatory_changes ENABLE ROW LEVEL SECURITY;
CREATE POLICY regulatory_changes_view ON governance.regulatory_changes FOR SELECT USING (TRUE);

ALTER TABLE governance.regulatory_alerts ENABLE ROW LEVEL SECURITY;
CREATE POLICY regulatory_alerts_view ON governance.regulatory_alerts FOR SELECT
  USING (tenant_id IN (SELECT tenant_id FROM auth.members WHERE user_id = auth.uid() AND role IN ('owner', 'manager', 'auditor', 'compliance')));

ALTER TABLE governance.lobbying_intelligence ENABLE ROW LEVEL SECURITY;
CREATE POLICY lobbying_view ON governance.lobbying_intelligence FOR SELECT USING (TRUE);

ALTER TABLE governance.ai_performance_metrics ENABLE ROW LEVEL SECURITY;
CREATE POLICY ai_performance_view ON governance.ai_performance_metrics FOR SELECT USING (TRUE);

-- Grant permissions
GRANT SELECT ON governance.ai_copiots TO authenticated;
GRANT SELECT ON governance.regulatory_changes TO authenticated;
GRANT SELECT ON governance.lobbying_intelligence TO authenticated;
GRANT SELECT ON governance.ai_performance_metrics TO authenticated;
