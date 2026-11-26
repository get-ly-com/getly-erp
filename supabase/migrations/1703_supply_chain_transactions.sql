-- Phase 1: Supply Chain Network Graph - Transactions table
-- Every order flowing through the network

CREATE TABLE supply_chain.transactions (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  network_id uuid NOT NULL REFERENCES supply_chain.networks(id) ON DELETE CASCADE,
  buyer_node_id uuid NOT NULL REFERENCES supply_chain.nodes(id) ON DELETE CASCADE,
  supplier_node_id uuid NOT NULL REFERENCES supply_chain.nodes(id) ON DELETE CASCADE,
  edge_id uuid REFERENCES supply_chain.edges(id) ON DELETE SET NULL,
  order_id text UNIQUE,
  quantity numeric NOT NULL CHECK (quantity > 0),
  unit_price numeric NOT NULL CHECK (unit_price >= 0),
  total_amount numeric NOT NULL GENERATED ALWAYS AS (quantity * unit_price) STORED,
  currency text DEFAULT 'USD',
  exchange_rate numeric DEFAULT 1.0,
  amount_in_home_currency numeric,
  order_date date NOT NULL DEFAULT CURRENT_DATE,
  expected_delivery_date date,
  actual_delivery_date date,
  status text NOT NULL DEFAULT 'pending' CHECK (status IN ('pending', 'confirmed', 'shipped', 'delivered', 'cancelled')),
  quality_verified boolean DEFAULT false,
  delivery_on_time boolean,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  metadata jsonb DEFAULT '{}'::jsonb
);

CREATE INDEX idx_transactions_network ON supply_chain.transactions(network_id);
CREATE INDEX idx_transactions_buyer_node ON supply_chain.transactions(buyer_node_id);
CREATE INDEX idx_transactions_supplier_node ON supply_chain.transactions(supplier_node_id);
CREATE INDEX idx_transactions_status ON supply_chain.transactions(status);
CREATE INDEX idx_transactions_order_date ON supply_chain.transactions(order_date);

-- Trigger to update updated_at
CREATE OR REPLACE FUNCTION supply_chain.update_transactions_timestamp()
RETURNS TRIGGER AS $$
BEGIN
  NEW.updated_at = now();
  RETURN NEW;
END;
$$ LANGUAGE plpgsql;

CREATE TRIGGER transactions_update_timestamp
BEFORE UPDATE ON supply_chain.transactions
FOR EACH ROW
EXECUTE FUNCTION supply_chain.update_transactions_timestamp();
