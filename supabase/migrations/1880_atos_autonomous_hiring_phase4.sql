-- ATOS Phase 4: Autonomous Hiring & Supplier Management
-- Migration 1880: AI-driven recruitment, contract negotiation, vendor optimization

-- Autonomous Recruitment Engine
CREATE TABLE IF NOT EXISTS core.atos_autonomous_recruitment (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES core.companies(id) ON DELETE CASCADE,

  -- Job Definition
  job_title text NOT NULL,
  job_description text NOT NULL,
  required_skills jsonb NOT NULL,

  -- Salary & Terms
  salary_min numeric(15,2),
  salary_max numeric(15,2),
  employment_type text, -- 'full_time', 'part_time', 'contract', 'freelance'

  -- Autonomous Posting
  posted_to_linkedin bool DEFAULT false,
  posted_to_indeed bool DEFAULT false,
  posted_to_glassdoor bool DEFAULT false,
  posted_at timestamp WITH TIME ZONE,

  -- Candidate Sourcing
  sourced_candidates_count int DEFAULT 0,

  -- AI-Scored Top Candidates
  top_candidates jsonb, -- [{candidate_id, name, email, score_overall, score_skills, score_experience, score_cultural_fit, recommendation}]

  -- Hiring Process
  status text DEFAULT 'active',
  hired_candidate_id text,
  hired_at timestamp WITH TIME ZONE,

  CONSTRAINT valid_employment CHECK (employment_type IN ('full_time', 'part_time', 'contract', 'freelance')),
  CONSTRAINT valid_hire_status CHECK (status IN ('active', 'closed', 'hired', 'paused')),

  created_at timestamp WITH TIME ZONE DEFAULT now(),
  updated_at timestamp WITH TIME ZONE DEFAULT now()
);

CREATE INDEX IF NOT EXISTS idx_recruitment_tenant_status
  ON core.atos_autonomous_recruitment(tenant_id, status);

CREATE INDEX IF NOT EXISTS idx_recruitment_posted_at
  ON core.atos_autonomous_recruitment(posted_at DESC)
  WHERE posted_at IS NOT NULL;

ALTER TABLE core.atos_autonomous_recruitment ENABLE ROW LEVEL SECURITY;

CREATE POLICY recruitment_tenant_isolation
  ON core.atos_autonomous_recruitment
  FOR ALL
  USING (tenant_id = auth.jwt_claim('tenant_id')::uuid);

COMMENT ON TABLE core.atos_autonomous_recruitment IS 'ATOS Phase 4: Autonomous hiring. Posts jobs, sources candidates, scores them with AI, and recommends top matches.';


-- Supplier Management & Contract Negotiation
CREATE TABLE IF NOT EXISTS core.atos_supplier_optimization (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES core.companies(id) ON DELETE CASCADE,

  -- Supplier/Contract
  supplier_name text NOT NULL,
  supplier_id text,
  contract_category text, -- 'materials', 'services', 'labor', 'tools', 'software'

  -- Current Terms
  current_price numeric(15,2),
  current_payment_terms text, -- e.g., 'net_30'
  current_volume_per_month numeric(15,2),

  -- AI Analysis
  market_price numeric(15,2),
  market_price_confidence numeric(3,2),
  price_opportunity numeric(15,2), -- Potential savings

  -- Negotiation Strategy
  recommended_negotiation_points jsonb, -- [{point, reasoning, estimated_impact}]
  estimated_annual_saving numeric(15,2),
  success_probability numeric(3,2),

  -- Autonomous Negotiation
  negotiation_status text DEFAULT 'pending',
  negotiation_started_at timestamp WITH TIME ZONE,
  negotiation_completed_at timestamp WITH TIME ZONE,

  CONSTRAINT valid_category CHECK (contract_category IN ('materials', 'services', 'labor', 'tools', 'software')),
  CONSTRAINT valid_negotiation_status CHECK (negotiation_status IN ('pending', 'in_progress', 'completed', 'paused')),

  created_at timestamp WITH TIME ZONE DEFAULT now(),
  updated_at timestamp WITH TIME ZONE DEFAULT now()
);

CREATE INDEX IF NOT EXISTS idx_supplier_tenant_category
  ON core.atos_supplier_optimization(tenant_id, contract_category);

CREATE INDEX IF NOT EXISTS idx_supplier_opportunity
  ON core.atos_supplier_optimization(estimated_annual_saving DESC NULLS LAST)
  WHERE estimated_annual_saving > 0;

ALTER TABLE core.atos_supplier_optimization ENABLE ROW LEVEL SECURITY;

CREATE POLICY supplier_tenant_isolation
  ON core.atos_supplier_optimization
  FOR ALL
  USING (tenant_id = auth.jwt_claim('tenant_id')::uuid);

COMMENT ON TABLE core.atos_supplier_optimization IS 'ATOS Phase 4: Supplier management. Analyzes contracts, identifies savings opportunities, negotiates autonomously.';


-- RPC: Autonomous Hiring Recommendation
CREATE OR REPLACE FUNCTION core.atos_get_hiring_recommendations(
  p_tenant_id uuid
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
AS $$
DECLARE
  v_open_roles int;
  v_active_candidates int;
  v_top_candidates jsonb;
  v_response jsonb;
BEGIN
  -- Count open roles
  SELECT COUNT(*) INTO v_open_roles
  FROM core.atos_autonomous_recruitment
  WHERE tenant_id = p_tenant_id AND status = 'active';

  -- Get top candidates across all active roles
  SELECT jsonb_agg(jsonb_build_object(
    'job_title', ar.job_title,
    'candidates', ar.top_candidates
  ))
  INTO v_top_candidates
  FROM core.atos_autonomous_recruitment ar
  WHERE ar.tenant_id = p_tenant_id
    AND ar.status = 'active'
    AND ar.top_candidates IS NOT NULL
  LIMIT 10;

  v_response := jsonb_build_object(
    'open_roles', v_open_roles,
    'roles_with_candidates', v_top_candidates,
    'next_actions', jsonb_build_array(
      'Review top candidates',
      'Set up interviews',
      'Negotiate offers'
    ),
    'generated_at', NOW()
  );

  RETURN v_response;
END;
$$;

COMMENT ON FUNCTION core.atos_get_hiring_recommendations(uuid) IS 'Get autonomous hiring recommendations: open roles, top candidates, next steps.';


-- RPC: Supplier Negotiation Opportunities
CREATE OR REPLACE FUNCTION core.atos_get_supplier_opportunities(
  p_tenant_id uuid
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
AS $$
DECLARE
  v_opportunities jsonb;
  v_total_opportunity numeric;
  v_response jsonb;
BEGIN
  -- Get top supplier optimization opportunities
  SELECT
    jsonb_agg(jsonb_build_object(
      'id', id,
      'supplier_name', supplier_name,
      'category', contract_category,
      'current_price', current_price,
      'market_price', market_price,
      'annual_saving', estimated_annual_saving,
      'success_probability', success_probability,
      'recommended_points', recommended_negotiation_points
    )),
    COALESCE(SUM(estimated_annual_saving), 0)
  INTO v_opportunities, v_total_opportunity
  FROM core.atos_supplier_optimization
  WHERE tenant_id = p_tenant_id
    AND estimated_annual_saving > 0
    AND negotiation_status = 'pending'
  ORDER BY estimated_annual_saving DESC
  LIMIT 10;

  v_response := jsonb_build_object(
    'opportunities', COALESCE(v_opportunities, '[]'::jsonb),
    'total_potential_saving', v_total_opportunity,
    'generated_at', NOW()
  );

  RETURN v_response;
END;
$$;

COMMENT ON FUNCTION core.atos_get_supplier_opportunities(uuid) IS 'Get supplier negotiation opportunities: estimated savings, negotiation points, success probability.';
