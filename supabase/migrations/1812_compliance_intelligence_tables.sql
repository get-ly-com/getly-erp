-- Migration 1812: Compliance Intelligence & Pattern Analytics
-- Applied: 2026-11-26
-- Stores ML predictions and pattern accuracy metrics

-- Table 4: Compliance Intelligence
-- Stores regulatory snapshots and 90-day predictions per country/industry
CREATE TABLE compliance_network.compliance_intelligence (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES auth.tenants(id) ON DELETE CASCADE,
  country text NOT NULL,
  industry text NOT NULL,
  regulatory_snapshot jsonb NOT NULL DEFAULT '{}'::jsonb,
  predicted_changes_90d jsonb NOT NULL DEFAULT '[]'::jsonb,
  prediction_confidence numeric NOT NULL DEFAULT 0.5 CHECK (prediction_confidence >= 0 AND prediction_confidence <= 1),
  ml_model_version text NOT NULL,
  last_trained timestamptz,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE(tenant_id, country, industry)
);

CREATE INDEX idx_compliance_intelligence_tenant ON compliance_network.compliance_intelligence(tenant_id);
CREATE INDEX idx_compliance_intelligence_country_industry ON compliance_network.compliance_intelligence(country, industry);
CREATE INDEX idx_compliance_intelligence_confidence ON compliance_network.compliance_intelligence(prediction_confidence DESC);

CREATE OR REPLACE FUNCTION compliance_network.update_compliance_intelligence_timestamp()
RETURNS TRIGGER AS $$
BEGIN
  NEW.updated_at = now();
  RETURN NEW;
END;
$$ LANGUAGE plpgsql;

CREATE TRIGGER compliance_intelligence_update_timestamp
BEFORE UPDATE ON compliance_network.compliance_intelligence
FOR EACH ROW
EXECUTE FUNCTION compliance_network.update_compliance_intelligence_timestamp();

-- Table 5: Pattern Analytics
-- Tracks accuracy and performance of learned patterns
CREATE TABLE compliance_network.pattern_analytics (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES auth.tenants(id) ON DELETE CASCADE,
  pattern_id uuid NOT NULL REFERENCES compliance_network.regulatory_patterns(id) ON DELETE CASCADE,
  accuracy_score numeric NOT NULL CHECK (accuracy_score >= 0 AND accuracy_score <= 1),
  prediction_success_rate numeric NOT NULL CHECK (prediction_success_rate >= 0 AND prediction_success_rate <= 1),
  false_positives integer NOT NULL DEFAULT 0,
  false_negatives integer NOT NULL DEFAULT 0,
  true_positives integer NOT NULL DEFAULT 0,
  true_negatives integer NOT NULL DEFAULT 0,
  edge_cases jsonb DEFAULT '[]'::jsonb,
  improvement_potential text,
  last_evaluated timestamptz,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now()
);

CREATE INDEX idx_pattern_analytics_tenant ON compliance_network.pattern_analytics(tenant_id);
CREATE INDEX idx_pattern_analytics_pattern ON compliance_network.pattern_analytics(pattern_id);
CREATE INDEX idx_pattern_analytics_accuracy ON compliance_network.pattern_analytics(accuracy_score DESC);

CREATE OR REPLACE FUNCTION compliance_network.update_pattern_analytics_timestamp()
RETURNS TRIGGER AS $$
BEGIN
  NEW.updated_at = now();
  RETURN NEW;
END;
$$ LANGUAGE plpgsql;

CREATE TRIGGER pattern_analytics_update_timestamp
BEFORE UPDATE ON compliance_network.pattern_analytics
FOR EACH ROW
EXECUTE FUNCTION compliance_network.update_pattern_analytics_timestamp();

-- RLS Policies
ALTER TABLE compliance_network.compliance_intelligence ENABLE ROW LEVEL SECURITY;
CREATE POLICY select_compliance_intelligence ON compliance_network.compliance_intelligence
  FOR SELECT USING (tenant_id = auth.uid()::text::uuid);

ALTER TABLE compliance_network.pattern_analytics ENABLE ROW LEVEL SECURITY;
CREATE POLICY select_pattern_analytics ON compliance_network.pattern_analytics
  FOR SELECT USING (tenant_id = auth.uid()::text::uuid);
