-- Phase 3: Data Platform & Analytics - Sub-task 2
-- Migration 2852: Workflow Sandbox System
-- Purpose: Auto-generated workflows tested in sandbox before production

CREATE SCHEMA IF NOT EXISTS workflows;

CREATE TYPE workflow_status AS ENUM ('draft','sandbox_testing','sandbox_ready','ready_for_approval','approved','production','archived');
CREATE TYPE workflow_source AS ENUM ('manual','ai_generated','template','migration');

CREATE TABLE workflows.workflows (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL,
  company_id UUID NOT NULL,
  name VARCHAR(255) NOT NULL,
  description TEXT,
  source workflow_source NOT NULL DEFAULT 'manual',
  status workflow_status NOT NULL DEFAULT 'draft',
  created_by UUID NOT NULL,
  version INT DEFAULT 1,
  parent_workflow_id UUID,
  nl_prompt TEXT,
  workflow_definition JSONB NOT NULL,
  triggers JSONB,
  conditions JSONB,
  actions JSONB,
  error_handling JSONB,
  rollback_on_error BOOLEAN DEFAULT TRUE,
  created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW(),
  updated_at TIMESTAMP WITH TIME ZONE DEFAULT NOW(),
  approved_at TIMESTAMP WITH TIME ZONE,
  production_launched_at TIMESTAMP WITH TIME ZONE,
  archived_at TIMESTAMP WITH TIME ZONE,
  approved_by UUID,
  approval_notes TEXT,
  active_from TIMESTAMP WITH TIME ZONE,
  active_until TIMESTAMP WITH TIME ZONE,
  UNIQUE(tenant_id, company_id, name, version),
  INDEX idx_tenant_company (tenant_id, company_id),
  INDEX idx_status (status),
  INDEX idx_source (source)
);

CREATE TABLE workflows.sandbox_test_runs (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  workflow_id UUID NOT NULL REFERENCES workflows.workflows(id) ON DELETE CASCADE,
  run_number INT NOT NULL,
  test_data_set VARCHAR(50),
  started_at TIMESTAMP WITH TIME ZONE DEFAULT NOW(),
  completed_at TIMESTAMP WITH TIME ZONE,
  duration_seconds INT GENERATED ALWAYS AS (EXTRACT(EPOCH FROM (completed_at - started_at))::INT) STORED,
  status VARCHAR(20),
  total_executions INT DEFAULT 0,
  successful_executions INT DEFAULT 0,
  failed_executions INT DEFAULT 0,
  success_rate NUMERIC(5,2) GENERATED ALWAYS AS (CASE WHEN total_executions > 0 THEN (successful_executions::NUMERIC / total_executions * 100) ELSE 0 END) STORED,
  error_message TEXT,
  error_count INT DEFAULT 0,
  edge_cases_found TEXT[],
  issues_found TEXT[],
  approved_for_production BOOLEAN DEFAULT FALSE,
  approval_notes TEXT,
  approved_by UUID,
  approved_at TIMESTAMP WITH TIME ZONE,
  INDEX idx_workflow (workflow_id),
  INDEX idx_status (status)
);

CREATE TABLE workflows.sandbox_test_executions (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  sandbox_test_run_id UUID NOT NULL REFERENCES workflows.sandbox_test_runs(id) ON DELETE CASCADE,
  workflow_id UUID NOT NULL REFERENCES workflows.workflows(id) ON DELETE CASCADE,
  execution_number INT NOT NULL,
  input_data JSONB NOT NULL,
  output_data JSONB,
  started_at TIMESTAMP WITH TIME ZONE DEFAULT NOW(),
  completed_at TIMESTAMP WITH TIME ZONE,
  duration_ms INT GENERATED ALWAYS AS (EXTRACT(EPOCH FROM (completed_at - started_at))::INT * 1000) STORED,
  status VARCHAR(20),
  error_message TEXT,
  output_valid BOOLEAN,
  validation_errors TEXT[],
  expected_output JSONB,
  output_matches_expected BOOLEAN,
  created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW(),
  INDEX idx_sandbox_test_run (sandbox_test_run_id),
  INDEX idx_status (status)
);

CREATE TABLE workflows.production_executions (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  workflow_id UUID NOT NULL REFERENCES workflows.workflows(id) ON DELETE CASCADE,
  execution_number BIGINT NOT NULL,
  trigger_type VARCHAR(50),
  entity_type VARCHAR(50),
  entity_id UUID,
  input_data JSONB,
  output_data JSONB,
  started_at TIMESTAMP WITH TIME ZONE DEFAULT NOW(),
  completed_at TIMESTAMP WITH TIME ZONE,
  duration_ms INT GENERATED ALWAYS AS (EXTRACT(EPOCH FROM (completed_at - started_at))::INT * 1000) STORED,
  status VARCHAR(20),
  error_message TEXT,
  executed_by UUID,
  rolled_back BOOLEAN DEFAULT FALSE,
  rolled_back_at TIMESTAMP WITH TIME ZONE,
  rollback_reason TEXT,
  created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW(),
  INDEX idx_workflow (workflow_id),
  INDEX idx_status (status)
);

CREATE OR REPLACE FUNCTION workflows.create_from_nl(p_tenant_id UUID, p_company_id UUID, p_name VARCHAR, p_nl_prompt TEXT, p_created_by UUID) RETURNS TABLE(success BOOLEAN, workflow_id UUID, message TEXT) AS $$ DECLARE v_workflow_id UUID; BEGIN INSERT INTO workflows.workflows (tenant_id, company_id, name, description, source, status, created_by, nl_prompt, workflow_definition) VALUES (p_tenant_id, p_company_id, p_name, p_nl_prompt, 'ai_generated'::workflow_source, 'draft'::workflow_status, p_created_by, p_nl_prompt, jsonb_build_object('type', 'ai_generated', 'prompt', p_nl_prompt, 'created_at', NOW())) RETURNING workflows.id INTO v_workflow_id; RETURN QUERY SELECT true::BOOLEAN, v_workflow_id, 'Workflow created in draft status'; EXCEPTION WHEN OTHERS THEN RETURN QUERY SELECT false::BOOLEAN, NULL::UUID, SQLERRM; END; $$ LANGUAGE plpgsql SECURITY DEFINER;

CREATE OR REPLACE FUNCTION workflows.start_sandbox_test(p_workflow_id UUID, p_test_data_set VARCHAR, p_num_executions INT DEFAULT 100) RETURNS TABLE(success BOOLEAN, sandbox_test_run_id UUID, message TEXT) AS $$ DECLARE v_sandbox_run_id UUID; v_run_number INT; BEGIN SELECT COALESCE(MAX(run_number), 0) + 1 INTO v_run_number FROM workflows.sandbox_test_runs WHERE workflow_id = p_workflow_id; INSERT INTO workflows.sandbox_test_runs (workflow_id, run_number, test_data_set, status, total_executions) VALUES (p_workflow_id, v_run_number, p_test_data_set, 'running', p_num_executions) RETURNING id INTO v_sandbox_run_id; UPDATE workflows.workflows SET status = 'sandbox_testing'::workflow_status WHERE id = p_workflow_id; RETURN QUERY SELECT true::BOOLEAN, v_sandbox_run_id, 'Sandbox test started'; EXCEPTION WHEN OTHERS THEN RETURN QUERY SELECT false::BOOLEAN, NULL::UUID, SQLERRM; END; $$ LANGUAGE plpgsql SECURITY DEFINER;

CREATE OR REPLACE FUNCTION workflows.record_sandbox_execution(p_sandbox_test_run_id UUID, p_workflow_id UUID, p_execution_number INT, p_input_data JSONB, p_output_data JSONB, p_status VARCHAR, p_error_message TEXT) RETURNS TABLE(success BOOLEAN, message TEXT) AS $$ DECLARE v_output_valid BOOLEAN; BEGIN v_output_valid := p_output_data IS NOT NULL; INSERT INTO workflows.sandbox_test_executions (sandbox_test_run_id, workflow_id, execution_number, input_data, output_data, status, error_message, output_valid) VALUES (p_sandbox_test_run_id, p_workflow_id, p_execution_number, p_input_data, p_output_data, p_status, p_error_message, v_output_valid); UPDATE workflows.sandbox_test_runs SET successful_executions = CASE WHEN p_status = 'success' THEN successful_executions + 1 ELSE successful_executions END, failed_executions = CASE WHEN p_status = 'failure' THEN failed_executions + 1 ELSE failed_executions END, error_count = CASE WHEN p_error_message IS NOT NULL THEN error_count + 1 ELSE error_count END WHERE id = p_sandbox_test_run_id; RETURN QUERY SELECT true::BOOLEAN, 'Execution recorded'; EXCEPTION WHEN OTHERS THEN RETURN QUERY SELECT false::BOOLEAN, SQLERRM; END; $$ LANGUAGE plpgsql SECURITY DEFINER;

CREATE OR REPLACE FUNCTION workflows.approve_for_production(p_sandbox_test_run_id UUID, p_workflow_id UUID, p_approved_by UUID, p_approval_notes TEXT) RETURNS TABLE(success BOOLEAN, message TEXT) AS $$ BEGIN UPDATE workflows.sandbox_test_runs SET approved_for_production = TRUE, approved_by = p_approved_by, approval_notes = p_approval_notes, approved_at = NOW() WHERE id = p_sandbox_test_run_id; UPDATE workflows.workflows SET status = 'production'::workflow_status, approved_by = p_approved_by, approval_notes = p_approval_notes, approved_at = NOW(), production_launched_at = NOW() WHERE id = p_workflow_id; RETURN QUERY SELECT true::BOOLEAN, 'Workflow approved and moved to production'; EXCEPTION WHEN OTHERS THEN RETURN QUERY SELECT false::BOOLEAN, SQLERRM; END; $$ LANGUAGE plpgsql SECURITY DEFINER;

CREATE OR REPLACE FUNCTION workflows.get_sandbox_results(p_sandbox_test_run_id UUID) RETURNS TABLE(success_rate NUMERIC, total_executions INT, successful_executions INT, failed_executions INT, error_count INT, issues_found TEXT[], duration_seconds INT, can_approve_for_production BOOLEAN) AS $$ BEGIN RETURN QUERY SELECT str.success_rate, str.total_executions, str.successful_executions, str.failed_executions, str.error_count, str.issues_found, str.duration_seconds, (str.success_rate >= 95 AND str.error_count < 5)::BOOLEAN as can_approve_for_production FROM workflows.sandbox_test_runs str WHERE str.id = p_sandbox_test_run_id; END; $$ LANGUAGE plpgsql;

CREATE OR REPLACE FUNCTION workflows.record_production_execution(p_workflow_id UUID, p_trigger_type VARCHAR, p_entity_type VARCHAR, p_entity_id UUID, p_input_data JSONB, p_output_data JSONB, p_status VARCHAR, p_error_message TEXT) RETURNS TABLE(success BOOLEAN, execution_id UUID, message TEXT) AS $$ DECLARE v_execution_id UUID; v_execution_number BIGINT; BEGIN SELECT COALESCE(MAX(execution_number), 0) + 1 INTO v_execution_number FROM workflows.production_executions WHERE workflow_id = p_workflow_id; INSERT INTO workflows.production_executions (workflow_id, execution_number, trigger_type, entity_type, entity_id, input_data, output_data, status, error_message, executed_by) VALUES (p_workflow_id, v_execution_number, p_trigger_type, p_entity_type, p_entity_id, p_input_data, p_output_data, p_status, p_error_message, auth.uid()) RETURNING id INTO v_execution_id; RETURN QUERY SELECT true::BOOLEAN, v_execution_id, 'Production execution recorded'; EXCEPTION WHEN OTHERS THEN RETURN QUERY SELECT false::BOOLEAN, NULL::UUID, SQLERRM; END; $$ LANGUAGE plpgsql SECURITY DEFINER;

GRANT USAGE ON SCHEMA workflows TO public;
GRANT SELECT ON ALL TABLES IN SCHEMA workflows TO public;
GRANT EXECUTE ON FUNCTION workflows.create_from_nl TO authenticated;
GRANT EXECUTE ON FUNCTION workflows.start_sandbox_test TO authenticated;
GRANT EXECUTE ON FUNCTION workflows.record_sandbox_execution TO authenticated;
GRANT EXECUTE ON FUNCTION workflows.approve_for_production TO authenticated;
GRANT EXECUTE ON FUNCTION workflows.get_sandbox_results TO authenticated;
GRANT EXECUTE ON FUNCTION workflows.record_production_execution TO authenticated;
