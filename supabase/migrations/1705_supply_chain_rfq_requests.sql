-- Phase 2: Supply Chain Orchestration - RFQ Requests
-- Buyer requirements that trigger RFQ generation

CREATE TABLE supply_chain.rfq_requests (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  network_id uuid NOT NULL REFERENCES supply_chain.networks(id) ON DELETE CASCADE,
  buyer_id uuid NOT NULL REFERENCES crm.companies(id) ON DELETE CASCADE,
  requirement_code text NOT NULL,
  requirement_json jsonb NOT NULL,
  status text NOT NULL DEFAULT 'draft' CHECK (status IN ('draft', 'active', 'closed', 'cancelled')),
  priority text DEFAULT 'medium' CHECK (priority IN ('low', 'medium', 'high', 'urgent')),
  quantity_needed numeric NOT NULL,
  unit_of_measure text,
  delivery_target_date date,
  budget_limit numeric,
  quality_requirements text,
  special_conditions jsonb DEFAULT '{}'::jsonb,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  created_by uuid REFERENCES auth.users(id) ON DELETE SET NULL,
  UNIQUE(network_id, requirement_code)
);

CREATE INDEX idx_rfq_requests_network ON supply_chain.rfq_requests(network_id);
CREATE INDEX idx_rfq_requests_buyer ON supply_chain.rfq_requests(buyer_id);
CREATE INDEX idx_rfq_requests_status ON supply_chain.rfq_requests(status);
CREATE INDEX idx_rfq_requests_created ON supply_chain.rfq_requests(created_at DESC);

CREATE OR REPLACE FUNCTION supply_chain.update_rfq_requests_timestamp()
RETURNS TRIGGER AS $$
BEGIN
  NEW.updated_at = now();
  RETURN NEW;
END;
$$ LANGUAGE plpgsql;

CREATE TRIGGER rfq_requests_update_timestamp
BEFORE UPDATE ON supply_chain.rfq_requests
FOR EACH ROW
EXECUTE FUNCTION supply_chain.update_rfq_requests_timestamp();
