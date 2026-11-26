-- Phase 5: Supply Chain Industry DNA - Critical Paths table
-- Defines the critical flows and dependencies in each supply chain blueprint

CREATE TABLE supply_chain.critical_paths (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  blueprint_id uuid NOT NULL REFERENCES supply_chain.blueprints(id) ON DELETE CASCADE,

  -- Human readable path name (e.g., "Fabric to Finished Garment", "Raw Chemical to Sterile Packaging")
  path_name text NOT NULL,

  -- Description of this critical flow
  description text,

  -- Sequence of tier levels that form this critical path (array of tier_level integers)
  -- Example: [1, 2, 3, 4, 5] means all tiers, [1, 2, 3] means raw→mill→factory
  tier_sequence integer[] NOT NULL,

  -- Total typical lead time for this path (in days)
  total_lead_time_days integer,

  -- Key milestones along this path with their typical timeframes
  milestones jsonb DEFAULT '[]'::jsonb,
  -- Example: [{"milestone": "Fabric received", "day": 15}, {"milestone": "Manufacturing complete", "day": 30}]

  -- Critical dependencies: what must happen at each stage
  dependencies text[] DEFAULT ARRAY[]::text[],

  -- Failure modes: what can go wrong at this path
  failure_modes text[] DEFAULT ARRAY[]::text[],

  -- Recovery strategies if this path is disrupted
  recovery_strategies text[] DEFAULT ARRAY[]::text[],

  -- Alternative paths if this critical path fails
  alternate_paths jsonb DEFAULT '[]'::jsonb,
  -- Example: [{"path_name": "Emergency supplier", "tier_sequence": [1, 2, 4]}]

  -- Quality gates along this path
  quality_gates jsonb DEFAULT '[]'::jsonb,
  -- Example: [{"gate": "Material inspection", "tier": 1}, {"gate": "Final QC", "tier": 4}]

  -- Regulatory checkpoints
  regulatory_checkpoints text[] DEFAULT ARRAY[]::text[],

  -- Typical cost as percentage of final product
  typical_cost_percentage numeric DEFAULT 50 CHECK (typical_cost_percentage >= 0 AND typical_cost_percentage <= 100),

  -- Risk level for this path (1-10, where 10 is highest risk)
  risk_level integer DEFAULT 5 CHECK (risk_level >= 1 AND risk_level <= 10),

  -- Can this path be parallelized (multiple items flowing simultaneously)?
  parallelizable boolean DEFAULT true,

  -- Is this path reversible (can we go backwards if needed)?
  reversible boolean DEFAULT false,

  status text NOT NULL DEFAULT 'active' CHECK (status IN ('active', 'inactive', 'archived')),

  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  metadata jsonb DEFAULT '{}'::jsonb,

  UNIQUE(blueprint_id, path_name)
);

CREATE INDEX idx_critical_paths_blueprint ON supply_chain.critical_paths(blueprint_id);
CREATE INDEX idx_critical_paths_risk_level ON supply_chain.critical_paths(risk_level);
CREATE INDEX idx_critical_paths_status ON supply_chain.critical_paths(status);

-- Trigger to update updated_at
CREATE OR REPLACE FUNCTION supply_chain.update_critical_paths_timestamp()
RETURNS TRIGGER AS $$
BEGIN
  NEW.updated_at = now();
  RETURN NEW;
END;
$$ LANGUAGE plpgsql;

CREATE TRIGGER critical_paths_update_timestamp
BEFORE UPDATE ON supply_chain.critical_paths
FOR EACH ROW
EXECUTE FUNCTION supply_chain.update_critical_paths_timestamp();

COMMENT ON TABLE supply_chain.critical_paths IS 'Critical flows and dependencies in supply chain blueprints';
COMMENT ON COLUMN supply_chain.critical_paths.milestones IS 'JSON array of {milestone: text, day: integer} objects';
COMMENT ON COLUMN supply_chain.critical_paths.alternate_paths IS 'JSON array of alternate path configurations';
COMMENT ON COLUMN supply_chain.critical_paths.quality_gates IS 'JSON array of {gate: text, tier: integer} objects';
