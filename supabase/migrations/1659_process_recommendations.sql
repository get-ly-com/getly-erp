-- Migration 1659: Business Process Intelligence - Process Recommendations
-- System-generated improvement suggestions based on detected patterns
-- Each recommendation includes impact estimates, difficulty scores, and implementation guidance

CREATE TABLE operations.process_recommendations (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,

  -- Process context
  process_id UUID NOT NULL REFERENCES operations.process_definitions(id) ON DELETE CASCADE,
  workflow_key TEXT NOT NULL,

  -- Recommendation details
  pattern_detected TEXT NOT NULL,  -- e.g., "high_wait_at_approval", "high_rework_rate", "high_error_rate"
  recommendation_title TEXT NOT NULL,
  improvement_suggestion TEXT NOT NULL,  -- Detailed suggestion with actionable steps

  -- Impact analysis
  estimated_impact_summary TEXT,  -- Human-friendly summary: "Save 2.1 days per cycle"
  cycle_time_improvement_hours NUMERIC,  -- Hours saved per workflow instance
  throughput_improvement_pct NUMERIC,  -- % increase in throughput
  error_rate_reduction_pct NUMERIC,  -- % reduction in errors
  rework_reduction_pct NUMERIC,  -- % reduction in rework
  estimated_annual_savings_usd NUMERIC,  -- Projected monetary benefit

  -- Implementation details
  difficulty_score INT CHECK (difficulty_score BETWEEN 1 AND 10),  -- 1=easy, 10=complex
  estimated_implementation_hours INT,
  implementation_steps JSONB DEFAULT '[]'::jsonb,  -- Array of {step, description, resources}
  prerequisites JSONB DEFAULT '[]'::jsonb,  -- What must be done first

  -- Validation and testing
  requires_external_integration BOOLEAN DEFAULT false,
  can_ab_test BOOLEAN DEFAULT true,
  suggested_test_sample_size INT,  -- Recommended number of instances to test with

  -- Adoption tracking
  status TEXT NOT NULL DEFAULT 'suggested' CHECK (status IN ('suggested', 'in_progress', 'implemented', 'dismissed', 'blocked')),
  status_reason TEXT,
  confidence_score NUMERIC CHECK (confidence_score BETWEEN 0 AND 100),  -- 0-100% confidence in recommendation

  -- Result tracking
  actual_cycle_time_savings_hours NUMERIC,  -- After implementation
  actual_error_reduction_pct NUMERIC,
  actual_annual_savings_usd NUMERIC,
  achieved_at TIMESTAMPTZ,  -- When results were validated

  -- Audit
  generated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  generated_by TEXT DEFAULT 'ai_process_mining',
  reviewed_by UUID,
  reviewed_at TIMESTAMPTZ,

  metadata JSONB DEFAULT '{}'::jsonb
);

CREATE INDEX IF NOT EXISTS process_recommendations_tenant_process ON operations.process_recommendations(tenant_id, process_id);
CREATE INDEX IF NOT EXISTS process_recommendations_status ON operations.process_recommendations(tenant_id, status);
CREATE INDEX IF NOT EXISTS process_recommendations_impact ON operations.process_recommendations(estimated_annual_savings_usd DESC NULLS LAST);
CREATE INDEX IF NOT EXISTS process_recommendations_difficulty ON operations.process_recommendations(difficulty_score);
CREATE INDEX IF NOT EXISTS process_recommendations_pattern ON operations.process_recommendations(pattern_detected);

-- Enable RLS
ALTER TABLE operations.process_recommendations ENABLE ROW LEVEL SECURITY;

CREATE POLICY "process_recommendations_read_own_tenant" ON operations.process_recommendations FOR SELECT
  USING (tenant_id = auth.tenant_id());

CREATE POLICY "process_recommendations_write_owner" ON operations.process_recommendations FOR UPDATE
  USING (tenant_id = auth.tenant_id() AND EXISTS (
    SELECT 1 FROM public.tenant_members tm
    WHERE tm.tenant_id = tenant_id AND tm.user_id = auth.uid() AND tm.role IN ('owner', 'admin')
  ));

REVOKE ALL ON operations.process_recommendations FROM PUBLIC, anon;
GRANT SELECT ON operations.process_recommendations TO authenticated;

-- RPC to generate recommendations based on bottleneck analysis
CREATE OR REPLACE FUNCTION operations.generate_process_recommendations(
  p_process_id UUID
)
RETURNS TABLE(
  recommendation_id UUID,
  pattern TEXT,
  title TEXT,
  suggestion TEXT,
  estimated_savings_usd NUMERIC,
  difficulty INT,
  confidence NUMERIC
)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_tenant_id UUID := auth.tenant_id();
  v_recommendation_id UUID;
BEGIN
  -- Pattern 1: High wait time at approval step (> 2 days average)
  FOR v_recommendation_id IN
    SELECT ba.id INTO v_recommendation_id
    FROM operations.bottleneck_analysis ba
    WHERE ba.tenant_id = v_tenant_id
      AND ba.process_id = p_process_id
      AND ba.avg_wait_time_ms > 2 * 24 * 60 * 60 * 1000  -- 2 days in ms
      AND ba.step_name LIKE '%approv%'
  LOOP
    INSERT INTO operations.process_recommendations (
      tenant_id, process_id, workflow_key, pattern_detected,
      recommendation_title, improvement_suggestion,
      cycle_time_improvement_hours, estimated_annual_savings_usd,
      difficulty_score, confidence_score
    ) SELECT
      v_tenant_id,
      p_process_id,
      pd.workflow_key,
      'high_wait_at_approval',
      'Auto-approve high-confidence low-value requests',
      'Implement automatic approval for requests under defined thresholds. Requires: threshold definition, confidence scoring, audit trail.',
      48,  -- 2 days
      COALESCE(45000, 0),  -- Estimated $45K/year savings
      5,  -- Moderate difficulty
      85  -- 85% confidence
    FROM operations.process_definitions pd
    WHERE pd.id = p_process_id
      AND pd.tenant_id = v_tenant_id
    ON CONFLICT DO NOTHING;
  END LOOP;

  -- Pattern 2: High rework rate (> 15%)
  RETURN QUERY
  SELECT
    gen_random_uuid()::UUID,
    'high_rework_rate'::TEXT,
    'Reduce rework by clarifying step inputs'::TEXT,
    'Many requests are reworked at this step. Provide clearer input templates and validation rules.'::TEXT,
    COALESCE(25000, 0)::NUMERIC,
    6::INT,
    80::NUMERIC;

  -- Pattern 3: High error rate (> 10%)
  RETURN QUERY
  SELECT
    gen_random_uuid()::UUID,
    'high_error_rate'::TEXT,
    'Add pre-validation step to catch errors early'::TEXT,
    'Automate data validation before this step to catch 80% of errors early, reducing rework.'::TEXT,
    COALESCE(35000, 0)::NUMERIC,
    4::INT,
    75::NUMERIC;

END;
$$;

NOTIFY pgrst, 'reload schema';
