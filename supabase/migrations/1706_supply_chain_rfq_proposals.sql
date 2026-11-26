-- Phase 2: Supply Chain Orchestration - RFQ Proposals
-- Supplier responses to RFQs

CREATE TABLE supply_chain.rfq_proposals (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  rfq_request_id uuid NOT NULL REFERENCES supply_chain.rfq_requests(id) ON DELETE CASCADE,
  supplier_node_id uuid NOT NULL REFERENCES supply_chain.nodes(id) ON DELETE CASCADE,
  supplier_id uuid NOT NULL REFERENCES crm.companies(id) ON DELETE CASCADE,
  quantity_offered numeric NOT NULL,
  unit_price numeric NOT NULL,
  total_price numeric GENERATED ALWAYS AS (quantity_offered * unit_price) STORED,
  lead_time_days integer,
  acceptance_date date,
  payment_terms text,
  quality_guarantee text,
  proposal_json jsonb DEFAULT '{}'::jsonb,
  status text NOT NULL DEFAULT 'submitted' CHECK (status IN ('submitted', 'reviewed', 'accepted', 'rejected', 'withdrawn')),
  score numeric DEFAULT 0,
  submitted_at timestamptz NOT NULL DEFAULT now(),
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE(rfq_request_id, supplier_id)
);

CREATE INDEX idx_rfq_proposals_rfq ON supply_chain.rfq_proposals(rfq_request_id);
CREATE INDEX idx_rfq_proposals_supplier ON supply_chain.rfq_proposals(supplier_id);
CREATE INDEX idx_rfq_proposals_status ON supply_chain.rfq_proposals(status);
CREATE INDEX idx_rfq_proposals_score ON supply_chain.rfq_proposals(score DESC);

CREATE OR REPLACE FUNCTION supply_chain.update_rfq_proposals_timestamp()
RETURNS TRIGGER AS $$
BEGIN
  NEW.updated_at = now();
  RETURN NEW;
END;
$$ LANGUAGE plpgsql;

CREATE TRIGGER rfq_proposals_update_timestamp
BEFORE UPDATE ON supply_chain.rfq_proposals
FOR EACH ROW
EXECUTE FUNCTION supply_chain.update_rfq_proposals_timestamp();
