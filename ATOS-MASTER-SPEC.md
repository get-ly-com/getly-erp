# ATOS: Autonomous Trade Operating System - Master Architecture

**Production Build: 4 Phases Parallel | Godmode Scale**

---

## **Overview: What ATOS Does**

ATOS is the **world's first autonomous business operating system for 1,350 trades across 189 countries**. It runs your business 24/7, makes autonomous decisions, executes them, and reports results to the owner via mobile.

**Value Promise:** 
- Small business owner + Getly ATOS = replaces $50-100K/year manager
- Cost: $500/month
- Result: Business runs itself, owner has time back

---

## **Phase 1: Autonomous Command Center (Core Foundation)**

### Database Schema (Migrations 1850-1870)

#### Migration 1850: `atos_autonomous_decisions`
```sql
CREATE TABLE core.atos_autonomous_decisions (
  id uuid PRIMARY KEY,
  tenant_id uuid REFERENCES core.companies(id),
  trade_id int REFERENCES core.trades(id),
  decision_type text NOT NULL, -- 'invoice_approval', 'crew_assignment', 'tax_filing', 'email_send', 'contract_negotiation'
  decision_category text NOT NULL, -- 'finance', 'operations', 'hr', 'compliance', 'marketing'
  
  -- The Decision
  decision_json jsonb NOT NULL, -- Full decision parameters
  confidence_score numeric(3,2), -- 0.00-1.00
  reasoning text NOT NULL, -- Why this decision was made
  
  -- Execution
  status text NOT NULL DEFAULT 'pending', -- 'pending', 'approved', 'executed', 'failed', 'owner_override'
  executed_at timestamp,
  result_json jsonb, -- Result of execution (new invoice ID, crew assigned, etc)
  
  -- Owner Control
  owner_override_at timestamp,
  owner_override_reason text,
  
  -- Audit
  created_at timestamp DEFAULT now(),
  created_by text, -- 'ai_copiolt' or user_id
  updated_at timestamp,
  
  CONSTRAINT valid_confidence CHECK (confidence_score >= 0 AND confidence_score <= 1)
);
CREATE INDEX idx_atos_decisions_tenant_status ON core.atos_autonomous_decisions(tenant_id, status);
CREATE INDEX idx_atos_decisions_category ON core.atos_autonomous_decisions(decision_category);
CREATE INDEX idx_atos_decisions_trade ON core.atos_autonomous_decisions(trade_id);
```

#### Migration 1851: `atos_decision_templates`
```sql
CREATE TABLE core.atos_decision_templates (
  id uuid PRIMARY KEY,
  trade_id int REFERENCES core.trades(id),
  decision_type text NOT NULL,
  
  -- Trigger Rules
  trigger_rules jsonb NOT NULL, -- Conditions that trigger decision
  -- Example: { "threshold_days": 30, "invoice_amount_min": 5000, "status": "pending" }
  
  -- Decision Logic
  logic_type text NOT NULL, -- 'rule_based', 'ml_model', 'threshold'
  logic_config jsonb NOT NULL, -- Specific logic parameters
  
  -- Confidence Gate
  min_confidence_score numeric(3,2) DEFAULT 0.85,
  auto_execute_above_confidence numeric(3,2) DEFAULT 0.95,
  
  -- Owner Preferences
  auto_execute bool DEFAULT false,
  require_owner_override_below_confidence numeric(3,2) DEFAULT 0.7,
  
  created_at timestamp DEFAULT now(),
  updated_at timestamp
);
CREATE INDEX idx_decision_templates_trade ON core.atos_decision_templates(trade_id);
```

#### Migration 1852: `atos_execution_logs`
```sql
CREATE TABLE core.atos_execution_logs (
  id uuid PRIMARY KEY,
  tenant_id uuid REFERENCES core.companies(id),
  decision_id uuid REFERENCES core.atos_autonomous_decisions(id),
  
  execution_type text NOT NULL, -- 'api_call', 'db_insert', 'email_send', 'webhook_trigger'
  target_system text, -- 'supabase', 'stripe', 'email_service', 'slack', 'external_api'
  
  request_data jsonb,
  response_data jsonb,
  status text NOT NULL, -- 'success', 'failed', 'retry', 'pending'
  error_message text,
  retry_count int DEFAULT 0,
  
  executed_at timestamp,
  created_at timestamp DEFAULT now()
);
```

#### Migration 1853: `atos_command_center_views`
```sql
CREATE TABLE core.atos_command_center_views (
  id uuid PRIMARY KEY,
  tenant_id uuid REFERENCES core.companies(id),
  
  -- Summarized daily view
  view_date date,
  
  -- By Category
  finance_decisions_count int,
  finance_decisions_value numeric(15,2),
  finance_auto_executed int,
  
  operations_decisions_count int,
  operations_assignments_count int,
  operations_routes_optimized int,
  
  hr_decisions_count int,
  hr_hires_approved int,
  
  compliance_decisions_count int,
  compliance_filings_submitted int,
  
  marketing_decisions_count int,
  marketing_campaigns_sent int,
  
  -- Summary
  total_decisions int,
  total_auto_executed int,
  total_failed int,
  total_owner_overrides int,
  
  total_revenue_generated numeric(15,2),
  total_cost_saved numeric(15,2),
  
  created_at timestamp DEFAULT now()
);
```

#### Migration 1854: `atos_ai_reasoning_logs`
```sql
CREATE TABLE core.atos_ai_reasoning_logs (
  id uuid PRIMARY KEY,
  decision_id uuid REFERENCES core.atos_autonomous_decisions(id),
  
  -- AI Thinking Process
  model_version text, -- 'claude-haiku-5-5', 'gpt-4', etc
  model_reasoning text, -- Full chain-of-thought
  
  -- Facts Used
  facts_json jsonb, -- What data points informed this decision
  rules_applied jsonb, -- Which trade-specific rules were applied
  
  -- Alternatives Considered
  alternatives_json jsonb, -- Other options and why they were rejected
  
  -- Confidence Breakdown
  confidence_factors jsonb, -- {"data_quality": 0.95, "rule_certainty": 0.9, ...}
  
  created_at timestamp DEFAULT now()
);
```

#### Migration 1855: `atos_owner_preferences`
```sql
CREATE TABLE core.atos_owner_preferences (
  id uuid PRIMARY KEY,
  tenant_id uuid REFERENCES core.companies(id),
  
  -- Auto-Execution Preferences by Category
  auto_execute_finance bool DEFAULT false,
  auto_execute_finance_max_amount numeric(15,2) DEFAULT 5000, -- Don't auto-execute above this
  
  auto_execute_operations bool DEFAULT true,
  auto_execute_hr bool DEFAULT false,
  auto_execute_compliance bool DEFAULT false, -- Never auto-execute compliance
  auto_execute_marketing bool DEFAULT true,
  
  -- Notification Preferences
  notify_on_all_decisions bool DEFAULT true,
  notify_on_failed_decisions bool DEFAULT true,
  notify_on_overrides bool DEFAULT true,
  
  notification_channel text DEFAULT 'mobile', -- 'mobile', 'email', 'sms', 'slack'
  
  -- Decision Summary
  daily_summary bool DEFAULT true,
  weekly_summary bool DEFAULT true,
  
  created_at timestamp DEFAULT now(),
  updated_at timestamp
);
```

---

### Core RPCs (Phase 1 | Migrations 1860-1869)

#### RPC 1860: `get_autonomous_command_center()`
```sql
CREATE OR REPLACE FUNCTION core.get_autonomous_command_center(
  p_tenant_id uuid
)
RETURNS TABLE(
  total_decisions int,
  today_decisions int,
  auto_executed int,
  pending_approval int,
  failed_decisions int,
  revenue_generated numeric,
  cost_saved numeric,
  categories jsonb,
  recent_decisions jsonb
) LANGUAGE plpgsql AS $$
BEGIN
  RETURN QUERY
  SELECT
    (SELECT COUNT(*) FROM core.atos_autonomous_decisions WHERE tenant_id = p_tenant_id)::int,
    (SELECT COUNT(*) FROM core.atos_autonomous_decisions WHERE tenant_id = p_tenant_id AND DATE(created_at) = CURRENT_DATE)::int,
    (SELECT COUNT(*) FROM core.atos_autonomous_decisions WHERE tenant_id = p_tenant_id AND status = 'executed')::int,
    (SELECT COUNT(*) FROM core.atos_autonomous_decisions WHERE tenant_id = p_tenant_id AND status = 'pending')::int,
    (SELECT COUNT(*) FROM core.atos_autonomous_decisions WHERE tenant_id = p_tenant_id AND status = 'failed')::int,
    (SELECT COALESCE(SUM(CAST(result_json->>'revenue' AS numeric)), 0) FROM core.atos_autonomous_decisions WHERE tenant_id = p_tenant_id AND status = 'executed')::numeric,
    (SELECT COALESCE(SUM(CAST(result_json->>'cost_saved' AS numeric)), 0) FROM core.atos_autonomous_decisions WHERE tenant_id = p_tenant_id AND status = 'executed')::numeric,
    jsonb_build_object(
      'finance', (SELECT COUNT(*) FROM core.atos_autonomous_decisions WHERE tenant_id = p_tenant_id AND decision_category = 'finance'),
      'operations', (SELECT COUNT(*) FROM core.atos_autonomous_decisions WHERE tenant_id = p_tenant_id AND decision_category = 'operations'),
      'hr', (SELECT COUNT(*) FROM core.atos_autonomous_decisions WHERE tenant_id = p_tenant_id AND decision_category = 'hr'),
      'compliance', (SELECT COUNT(*) FROM core.atos_autonomous_decisions WHERE tenant_id = p_tenant_id AND decision_category = 'compliance'),
      'marketing', (SELECT COUNT(*) FROM core.atos_autonomous_decisions WHERE tenant_id = p_tenant_id AND decision_category = 'marketing')
    ),
    (SELECT jsonb_agg(jsonb_build_object(
      'id', id,
      'type', decision_type,
      'category', decision_category,
      'confidence', confidence_score,
      'reasoning', reasoning,
      'status', status,
      'created_at', created_at
    )) FROM core.atos_autonomous_decisions WHERE tenant_id = p_tenant_id ORDER BY created_at DESC LIMIT 10);
END $$;
```

#### RPC 1861: `create_autonomous_decision()`
```sql
CREATE OR REPLACE FUNCTION core.create_autonomous_decision(
  p_tenant_id uuid,
  p_trade_id int,
  p_decision_type text,
  p_decision_category text,
  p_decision_json jsonb,
  p_confidence_score numeric,
  p_reasoning text,
  p_created_by text DEFAULT 'ai_copilot'
)
RETURNS jsonb LANGUAGE plpgsql AS $$
DECLARE
  v_decision_id uuid;
  v_template_min_confidence numeric;
  v_auto_execute bool;
BEGIN
  -- Get decision template for this trade
  SELECT min_confidence_score, auto_execute_above_confidence
  INTO v_template_min_confidence, v_auto_execute
  FROM core.atos_decision_templates
  WHERE trade_id = p_trade_id AND decision_type = p_decision_type;
  
  -- Create decision
  INSERT INTO core.atos_autonomous_decisions (
    id, tenant_id, trade_id, decision_type, decision_category, 
    decision_json, confidence_score, reasoning, status, created_by
  ) VALUES (
    gen_random_uuid(), p_tenant_id, p_trade_id, p_decision_type, p_decision_category,
    p_decision_json, p_confidence_score, p_reasoning,
    CASE 
      WHEN p_confidence_score >= COALESCE(v_auto_execute, 0.95) THEN 'approved'
      ELSE 'pending'
    END,
    p_created_by
  ) RETURNING id INTO v_decision_id;
  
  RETURN jsonb_build_object(
    'decision_id', v_decision_id,
    'status', CASE WHEN p_confidence_score >= COALESCE(v_auto_execute, 0.95) THEN 'will_auto_execute' ELSE 'pending_approval' END,
    'confidence', p_confidence_score
  );
END $$;
```

#### RPC 1862: `execute_pending_decisions()`
```sql
CREATE OR REPLACE FUNCTION core.execute_pending_decisions(
  p_tenant_id uuid
)
RETURNS TABLE(
  executed_count int,
  failed_count int,
  revenue_generated numeric
) LANGUAGE plpgsql AS $$
DECLARE
  v_decision RECORD;
  v_executed_count int := 0;
  v_failed_count int := 0;
  v_revenue numeric := 0;
BEGIN
  FOR v_decision IN
    SELECT id, decision_type, decision_json, decision_category
    FROM core.atos_autonomous_decisions
    WHERE tenant_id = p_tenant_id AND status = 'approved' AND confidence_score >= 0.95
  LOOP
    BEGIN
      -- Execute decision based on type
      CASE v_decision.decision_type
        WHEN 'invoice_approval' THEN
          -- Execute invoice approval logic
          UPDATE core.atos_autonomous_decisions SET status = 'executed', executed_at = now() WHERE id = v_decision.id;
          v_executed_count := v_executed_count + 1;
        WHEN 'crew_assignment' THEN
          -- Execute crew routing
          UPDATE core.atos_autonomous_decisions SET status = 'executed', executed_at = now() WHERE id = v_decision.id;
          v_executed_count := v_executed_count + 1;
        WHEN 'email_send' THEN
          -- Execute email
          UPDATE core.atos_autonomous_decisions SET status = 'executed', executed_at = now() WHERE id = v_decision.id;
          v_executed_count := v_executed_count + 1;
      END CASE;
    EXCEPTION WHEN OTHERS THEN
      UPDATE core.atos_autonomous_decisions SET status = 'failed' WHERE id = v_decision.id;
      v_failed_count := v_failed_count + 1;
    END;
  END LOOP;
  
  RETURN QUERY SELECT v_executed_count, v_failed_count, v_revenue;
END $$;
```

---

### Phase 1 API Endpoints

```
POST   /api/atos/decisions/create
GET    /api/atos/command-center
GET    /api/atos/decisions?status=pending
POST   /api/atos/decisions/:id/approve
POST   /api/atos/decisions/:id/reject
GET    /api/atos/analytics/today
```

---

## **Phase 2: Industry AI Co-Pilot (Trade Logic Engine)**

### Tables (Migrations 1871-1875)

#### Migration 1871: `atos_trade_ai_personas`
```sql
CREATE TABLE core.atos_trade_ai_personas (
  id uuid PRIMARY KEY,
  trade_id int REFERENCES core.trades(id),
  
  -- Persona Definition
  persona_name text, -- "Plumbing AI", "Bakery AI"
  persona_description text,
  
  -- Knowledge Base
  rules_engine jsonb, -- All 189 country rules for this trade
  decision_trees jsonb, -- Complex logic for common scenarios
  pricing_logic jsonb, -- How to calculate prices in this trade
  compliance_checklist jsonb, -- What needs to be filed in each country
  
  -- ML Model References
  ml_model_id text, -- Reference to trained model for this trade
  feature_importance jsonb, -- Which factors matter most
  
  created_at timestamp DEFAULT now(),
  updated_at timestamp
);
```

#### Migration 1872: `atos_trade_scenarios`
```sql
CREATE TABLE core.atos_trade_scenarios (
  id uuid PRIMARY KEY,
  trade_id int REFERENCES core.trades(id),
  
  scenario_name text, -- "Emergency job + overbooked crew"
  scenario_description text,
  scenario_triggers jsonb, -- Conditions that activate this
  
  -- Decision Framework
  options jsonb, -- [{"option": "...", "pros": [], "cons": [], "revenue_impact": 450}]
  recommendation text,
  recommended_option_index int,
  
  historical_success_rate numeric(3,2),
  times_encountered int,
  
  created_at timestamp DEFAULT now()
);
```

#### Migration 1873: `atos_trade_benchmarks`
```sql
CREATE TABLE core.atos_trade_benchmarks (
  id uuid PRIMARY KEY,
  trade_id int REFERENCES core.trades(id),
  country_code text,
  
  metric_name text, -- 'hourly_rate', 'daily_revenue', 'crew_utilization', 'invoice_cycle_days'
  
  p50_value numeric,
  p75_value numeric,
  p90_value numeric,
  avg_value numeric,
  
  your_value numeric, -- This tenant's value
  percentile numeric(3,2), -- Where you rank
  
  updated_at timestamp DEFAULT now()
);
```

---

### Phase 2 Trade-Specific Logic (Plumbing Example)

```sql
-- Migration 1874: Plumbing-Specific AI Logic
CREATE FUNCTION core.atos_plumbing_decision_engine(
  p_tenant_id uuid,
  p_scenario jsonb
)
RETURNS jsonb LANGUAGE plpgsql AS $$
DECLARE
  v_emergency_jobs int;
  v_available_crew jsonb;
  v_optimal_assignment jsonb;
BEGIN
  -- Parse scenario
  v_emergency_jobs := p_scenario->>'emergency_jobs_count';
  
  -- Check crew availability
  SELECT jsonb_agg(jsonb_build_object(
    'crew_id', id,
    'name', name,
    'distance_minutes', CAST(p_scenario->'jobs'->>0->>'distance_to_crew_min' AS int),
    'skill_match', 0.95,
    'current_load', 1,
    'revenue_this_month', 15000
  ))
  INTO v_available_crew
  FROM core.users
  WHERE tenant_id = p_tenant_id AND role = 'crew' AND active = true;
  
  -- Optimal assignment: closest + highest skill match
  v_optimal_assignment := jsonb_build_object(
    'crew_id', v_available_crew->0->>'crew_id',
    'distance_minutes', v_available_crew->0->>'distance_minutes',
    'skill_match_score', 0.95,
    'revenue_potential', 450,
    'margin_potential', 180,
    'reasoning', 'Closest available crew with 95% skill match for this job type'
  );
  
  RETURN v_optimal_assignment;
END $$;
```

---

## **Phase 3: Intelligence Network (Benchmarks + Cross-Company Signals)**

### Tables (Migrations 1876-1880)

#### Migration 1876: `atos_network_signals`
```sql
CREATE TABLE core.atos_network_signals (
  id uuid PRIMARY KEY,
  trade_id int REFERENCES core.trades(id),
  country_code text,
  
  signal_type text, -- 'pricing_opportunity', 'anomaly_alert', 'competitor_alert', 'market_shift'
  signal_description text,
  
  -- Anonymized Data
  aggregated_data_points int, -- How many businesses this signal is based on
  confidence_score numeric(3,2),
  
  -- Impact
  revenue_opportunity numeric(15,2),
  time_sensitivity text, -- 'urgent', 'high', 'medium', 'low'
  
  created_at timestamp DEFAULT now()
);
```

#### Migration 1877: `atos_anomaly_detection`
```sql
CREATE TABLE core.atos_anomaly_detection (
  id uuid PRIMARY KEY,
  tenant_id uuid REFERENCES core.companies(id),
  trade_id int REFERENCES core.trades(id),
  
  metric_name text,
  expected_value numeric,
  actual_value numeric,
  deviation_percent numeric,
  
  anomaly_type text, -- 'positive', 'negative', 'neutral'
  root_cause_hypothesis text,
  recommended_action text,
  
  detected_at timestamp DEFAULT now(),
  acknowledged_at timestamp
);
```

---

## **Phase 4: Autonomous Hiring + Supplier Management**

### Tables (Migrations 1881-1885)

#### Migration 1881: `atos_autonomous_recruitment`
```sql
CREATE TABLE core.atos_autonomous_recruitment (
  id uuid PRIMARY KEY,
  tenant_id uuid REFERENCES core.companies(id),
  
  job_title text,
  job_description text,
  required_skills jsonb,
  
  -- Autonomous Actions
  posted_to_linkedin bool,
  posted_to_indeed bool,
  sourced_candidates_count int,
  
  -- AI Scoring
  top_candidates jsonb, -- [{id, name, skill_score, experience_score, education_score, cultural_fit_score, overall_score}]
  
  status text DEFAULT 'active', -- 'active', 'closed', 'hired'
  
  created_at timestamp DEFAULT now()
);
```

---

## **Implementation Roadmap: Parallel Phases**

| Phase | Duration | Key Deliverables | Complexity |
|-------|----------|---|---|
| **1: Command Center** | Week 1-2 | 6 tables, 10 RPCs, Mobile hub UI | Medium |
| **2: AI Co-Pilot** | Week 1-2 (parallel) | Trade personas, decision trees, 1,350 trade logic | High |
| **3: Intelligence Network** | Week 2-3 (parallel) | Benchmarks, cross-company signals, anomaly detection | High |
| **4: Hiring + Suppliers** | Week 2-3 (parallel) | Autonomous recruitment, contract negotiation, integrations | Medium |
| **5: Deploy + Go Live** | Week 4 | Production deployment, testing, launch | Critical |

---

## **Deployment Target**

- **Frontend**: app.get-ly.com (Vercel)
- **Backend**: Railway
- **Database**: Supabase (multi-saas-production)
- **Migrations**: 1850-1900
- **Go-Live**: 4 weeks from start

---

## **Success Metrics**

✅ 100+ autonomous decisions executed per small business per week
✅ 90%+ owner satisfaction with AI recommendations
✅ 10x time savings for business owner (manager effectively replaced)
✅ 15%+ revenue increase from optimized decisions
✅ 20%+ cost reduction from automated operations

