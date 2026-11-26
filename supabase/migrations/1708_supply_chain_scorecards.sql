-- Phase 2: Supply Chain Orchestration - Supplier Scorecards
-- Multi-criteria scoring for supplier evaluation

CREATE TABLE supply_chain.supplier_scorecards (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  network_id uuid NOT NULL REFERENCES supply_chain.networks(id) ON DELETE CASCADE,
  supplier_node_id uuid NOT NULL REFERENCES supply_chain.nodes(id) ON DELETE CASCADE,
  evaluation_criteria jsonb NOT NULL,
  price_score numeric DEFAULT 0 CHECK (price_score >= 0 AND price_score <= 100),
  quality_score numeric DEFAULT 0 CHECK (quality_score >= 0 AND quality_score <= 100),
  delivery_score numeric DEFAULT 0 CHECK (delivery_score >= 0 AND delivery_score <= 100),
  capacity_score numeric DEFAULT 0 CHECK (capacity_score >= 0 AND capacity_score <= 100),
  sustainability_score numeric DEFAULT 0 CHECK (sustainability_score >= 0 AND sustainability_score <= 100),
  compliance_score numeric DEFAULT 0 CHECK (compliance_score >= 0 AND compliance_score <= 100),
  overall_score numeric GENERATED ALWAYS AS (
    ROUND(
      (price_score * 0.25 + quality_score * 0.25 + delivery_score * 0.2 +
       capacity_score * 0.1 + sustainability_score * 0.1 + compliance_score * 0.1),
      2
    )
  ) STORED,
  evaluation_notes text,
  last_evaluated_at timestamptz,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE(network_id, supplier_node_id)
);

CREATE INDEX idx_scorecards_network ON supply_chain.supplier_scorecards(network_id);
CREATE INDEX idx_scorecards_supplier ON supply_chain.supplier_scorecards(supplier_node_id);
CREATE INDEX idx_scorecards_overall ON supply_chain.supplier_scorecards(overall_score DESC);

CREATE OR REPLACE FUNCTION supply_chain.update_scorecards_timestamp()
RETURNS TRIGGER AS $$
BEGIN
  NEW.updated_at = now();
  RETURN NEW;
END;
$$ LANGUAGE plpgsql;

CREATE TRIGGER scorecards_update_timestamp
BEFORE UPDATE ON supply_chain.supplier_scorecards
FOR EACH ROW
EXECUTE FUNCTION supply_chain.update_scorecards_timestamp();
