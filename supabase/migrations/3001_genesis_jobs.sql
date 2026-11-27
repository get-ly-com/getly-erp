-- Genesis job tracking for async company creation
-- Migration: 3001

CREATE TABLE genesis.genesis_jobs (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  company_id uuid NOT NULL REFERENCES genesis.companies(id) ON DELETE CASCADE,
  stage text NOT NULL,
  status text NOT NULL DEFAULT 'pending' CHECK (status IN ('pending', 'in_progress', 'completed', 'failed')),
  completed_at timestamptz,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now()
);

CREATE INDEX idx_genesis_jobs_company ON genesis.genesis_jobs(company_id);
CREATE INDEX idx_genesis_jobs_status ON genesis.genesis_jobs(status);
CREATE INDEX idx_genesis_jobs_stage ON genesis.genesis_jobs(stage);

-- Auto-update timestamp
CREATE OR REPLACE FUNCTION genesis.update_genesis_jobs_timestamp()
RETURNS TRIGGER AS $$
BEGIN
  NEW.updated_at = now();
  RETURN NEW;
END;
$$ LANGUAGE plpgsql;

CREATE TRIGGER genesis_jobs_update_timestamp
BEFORE UPDATE ON genesis.genesis_jobs
FOR EACH ROW
EXECUTE FUNCTION genesis.update_genesis_jobs_timestamp();
