-- AI Board policy framework and guardrails
-- Migration: 3054

CREATE TABLE ai_board.policy_framework (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  company_id uuid NOT NULL UNIQUE REFERENCES genesis.companies(id) ON DELETE CASCADE,
  policy_name text NOT NULL,
  policy_constraints jsonb DEFAULT '{}'::jsonb,
  guardrails jsonb DEFAULT '{}'::jsonb,
  created_by uuid NOT NULL REFERENCES auth.users(id),
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now()
);

CREATE INDEX idx_policy_framework_company ON ai_board.policy_framework(company_id);

-- Auto-update timestamp
CREATE OR REPLACE FUNCTION ai_board.update_policy_framework_timestamp()
RETURNS TRIGGER AS $$
BEGIN
  NEW.updated_at = now();
  RETURN NEW;
END;
$$ LANGUAGE plpgsql;

CREATE TRIGGER policy_framework_update_timestamp
BEFORE UPDATE ON ai_board.policy_framework
FOR EACH ROW
EXECUTE FUNCTION ai_board.update_policy_framework_timestamp();
