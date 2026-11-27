-- RPC: genesis_complete_job - Mark genesis job as complete
-- Migration: 3011

CREATE OR REPLACE FUNCTION genesis.genesis_complete_job(p_job_id uuid)
RETURNS void AS $$
BEGIN
  UPDATE genesis.genesis_jobs
  SET status = 'completed', completed_at = now()
  WHERE id = p_job_id;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

GRANT EXECUTE ON FUNCTION genesis.genesis_complete_job(uuid) TO authenticated, service_role;
