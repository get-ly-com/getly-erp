-- Phase 2: Supply Chain Orchestration - Supply Routes
-- Optimized paths through the multi-tier network

CREATE TABLE supply_chain.routes (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  network_id uuid NOT NULL REFERENCES supply_chain.networks(id) ON DELETE CASCADE,
  rfq_request_id uuid REFERENCES supply_chain.rfq_requests(id) ON DELETE CASCADE,
  route_name text,
  total_cost numeric NOT NULL,
  total_lead_time_days integer NOT NULL,
  quality_score numeric DEFAULT 0,
  reliability_score numeric DEFAULT 0,
  route_path jsonb NOT NULL,
  assignments jsonb NOT NULL DEFAULT '{}'::jsonb,
  status text NOT NULL DEFAULT 'draft' CHECK (status IN ('draft', 'optimized', 'finalized', 'active', 'completed')),
  optimization_strategy text DEFAULT 'cost' CHECK (optimization_strategy IN ('cost', 'speed', 'quality', 'balanced')),
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT route_path_not_empty CHECK (jsonb_array_length(route_path) > 0)
);

CREATE INDEX idx_routes_network ON supply_chain.routes(network_id);
CREATE INDEX idx_routes_rfq ON supply_chain.routes(rfq_request_id);
CREATE INDEX idx_routes_status ON supply_chain.routes(status);
CREATE INDEX idx_routes_cost ON supply_chain.routes(total_cost);

CREATE OR REPLACE FUNCTION supply_chain.update_routes_timestamp()
RETURNS TRIGGER AS $$
BEGIN
  NEW.updated_at = now();
  RETURN NEW;
END;
$$ LANGUAGE plpgsql;

CREATE TRIGGER routes_update_timestamp
BEFORE UPDATE ON supply_chain.routes
FOR EACH ROW
EXECUTE FUNCTION supply_chain.update_routes_timestamp();
