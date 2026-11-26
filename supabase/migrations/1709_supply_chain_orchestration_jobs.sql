-- Phase 2: Supply Chain Orchestration - Orchestration Jobs
-- Async orchestration task tracking

CREATE TABLE supply_chain.orchestration_jobs (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  network_id uuid NOT NULL REFERENCES supply_chain.networks(id) ON DELETE CASCADE,
  rfq_request_id uuid NOT NULL REFERENCES supply_chain.rfq_requests(id) ON DELETE CASCADE,
  buyer_id uuid NOT NULL REFERENCES crm.companies(id) ON DELETE CASCADE,
  job_status text NOT NULL DEFAULT 'pending' CHECK (job_status IN ('pending', 'running', 'completed', 'failed', 'cancelled')),
  progress_percent integer DEFAULT 0 CHECK (progress_percent >= 0 AND progress_percent <= 100),
  current_stage text,
  rfq_generation_status text,
  proposal_collection_status text,
  scoring_status text,
  optimization_status text,
  route_id uuid REFERENCES supply_chain.routes(id) ON DELETE SET NULL,
  error_message text,
  result_json jsonb,
  started_at timestamptz,
  completed_at timestamptz,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now()
);

CREATE INDEX idx_orchestration_jobs_network ON supply_chain.orchestration_jobs(network_id);
CREATE INDEX idx_orchestration_jobs_rfq ON supply_chain.orchestration_jobs(rfq_request_id);
CREATE INDEX idx_orchestration_jobs_status ON supply_chain.orchestration_jobs(job_status);
CREATE INDEX idx_orchestration_jobs_created ON supply_chain.orchestration_jobs(created_at DESC);

CREATE OR REPLACE FUNCTION supply_chain.update_orchestration_jobs_timestamp()
RETURNS TRIGGER AS $$
BEGIN
  NEW.updated_at = now();
  RETURN NEW;
END;
$$ LANGUAGE plpgsql;

CREATE TRIGGER orchestration_jobs_update_timestamp
BEFORE UPDATE ON supply_chain.orchestration_jobs
FOR EACH ROW
EXECUTE FUNCTION supply_chain.update_orchestration_jobs_timestamp();
