-- Market context cache for AI decisions
-- Migration: 3057

CREATE TABLE ai_board.market_context_cache (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  company_id uuid NOT NULL UNIQUE REFERENCES genesis.companies(id) ON DELETE CASCADE,
  market_data jsonb DEFAULT '{}'::jsonb,
  competitor_moves jsonb DEFAULT '{}'::jsonb,
  regulations jsonb DEFAULT '{}'::jsonb,
  cached_at timestamptz NOT NULL DEFAULT now(),
  expires_at timestamptz NOT NULL DEFAULT (now() + INTERVAL '24 hours'),
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now()
);

CREATE INDEX idx_market_context_cache_company ON ai_board.market_context_cache(company_id);
CREATE INDEX idx_market_context_cache_expires ON ai_board.market_context_cache(expires_at);

-- Auto-update timestamp
CREATE OR REPLACE FUNCTION ai_board.update_market_context_cache_timestamp()
RETURNS TRIGGER AS $$
BEGIN
  NEW.updated_at = now();
  RETURN NEW;
END;
$$ LANGUAGE plpgsql;

CREATE TRIGGER market_context_cache_update_timestamp
BEFORE UPDATE ON ai_board.market_context_cache
FOR EACH ROW
EXECUTE FUNCTION ai_board.update_market_context_cache_timestamp();

-- Enable RLS
ALTER TABLE ai_board.market_context_cache ENABLE ROW LEVEL SECURITY;

CREATE POLICY market_context_cache_via_company ON ai_board.market_context_cache
  FOR ALL USING (
    EXISTS (
      SELECT 1 FROM genesis.companies c
      WHERE c.id = company_id AND c.tenant_id = auth.uid()
    )
  );

CREATE POLICY market_context_cache_service_role ON ai_board.market_context_cache
  FOR ALL USING (auth.role() = 'service_role');
