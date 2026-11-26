-- Phase 2: Supply Chain Orchestration - Order Assignments
-- Final supplier assignments from orchestration

CREATE TABLE supply_chain.order_assignments (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  route_id uuid NOT NULL REFERENCES supply_chain.routes(id) ON DELETE CASCADE,
  rfq_request_id uuid NOT NULL REFERENCES supply_chain.rfq_requests(id) ON DELETE CASCADE,
  supplier_node_id uuid NOT NULL REFERENCES supply_chain.nodes(id) ON DELETE CASCADE,
  supplier_id uuid NOT NULL REFERENCES crm.companies(id) ON DELETE CASCADE,
  tier_level integer NOT NULL,
  quantity_assigned numeric NOT NULL,
  unit_price numeric NOT NULL,
  total_price numeric GENERATED ALWAYS AS (quantity_assigned * unit_price) STORED,
  lead_time_days integer,
  acceptance_date date,
  assignment_status text NOT NULL DEFAULT 'assigned' CHECK (assignment_status IN ('assigned', 'confirmed', 'in_progress', 'completed', 'cancelled')),
  order_reference text,
  confirmation_json jsonb DEFAULT '{}'::jsonb,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE(route_id, supplier_node_id, tier_level)
);

CREATE INDEX idx_order_assignments_route ON supply_chain.order_assignments(route_id);
CREATE INDEX idx_order_assignments_rfq ON supply_chain.order_assignments(rfq_request_id);
CREATE INDEX idx_order_assignments_supplier ON supply_chain.order_assignments(supplier_id);
CREATE INDEX idx_order_assignments_status ON supply_chain.order_assignments(assignment_status);
CREATE INDEX idx_order_assignments_tier ON supply_chain.order_assignments(tier_level);

CREATE OR REPLACE FUNCTION supply_chain.update_order_assignments_timestamp()
RETURNS TRIGGER AS $$
BEGIN
  NEW.updated_at = now();
  RETURN NEW;
END;
$$ LANGUAGE plpgsql;

CREATE TRIGGER order_assignments_update_timestamp
BEFORE UPDATE ON supply_chain.order_assignments
FOR EACH ROW
EXECUTE FUNCTION supply_chain.update_order_assignments_timestamp();
