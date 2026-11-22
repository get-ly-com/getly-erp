-- 700: Sales order fulfilment, customer returns (RMA) and returns to supplier.
-- Delivery notes sit between revenue.orders and invoices: stock leaves on delivery,
-- each delivery is invoiced on its own, and what is still owed per order line is a backorder.
-- All access goes through SECURITY DEFINER RPCs (701-703); tables have RLS on and no grants.

CREATE TABLE IF NOT EXISTS revenue.deliveries (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  number INT NOT NULL,
  order_id UUID NOT NULL REFERENCES revenue.orders(id) ON DELETE CASCADE,
  status TEXT NOT NULL DEFAULT 'picking' CHECK (status IN ('picking', 'delivered', 'cancelled')),
  location_id UUID REFERENCES inventory.locations(id),
  delivered_on DATE,
  carrier TEXT,
  tracking_number TEXT,
  received_by TEXT,
  notes TEXT,
  stock_cost NUMERIC NOT NULL DEFAULT 0,
  invoice_id UUID REFERENCES accounting.invoices(id) ON DELETE SET NULL,
  created_by UUID,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  delivered_at TIMESTAMPTZ,
  UNIQUE (tenant_id, number)
);
CREATE INDEX IF NOT EXISTS deliveries_order_idx ON revenue.deliveries (order_id);
CREATE INDEX IF NOT EXISTS deliveries_invoice_idx ON revenue.deliveries (invoice_id);
CREATE INDEX IF NOT EXISTS deliveries_location_idx ON revenue.deliveries (location_id);

CREATE TABLE IF NOT EXISTS revenue.delivery_lines (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  delivery_id UUID NOT NULL REFERENCES revenue.deliveries(id) ON DELETE CASCADE,
  line_no INT NOT NULL,
  item_id UUID REFERENCES inventory.items(id),
  description TEXT NOT NULL,
  quantity NUMERIC NOT NULL CHECK (quantity > 0),
  unit_price NUMERIC NOT NULL DEFAULT 0,
  tax_rate_id UUID,
  cost NUMERIC NOT NULL DEFAULT 0
);
CREATE INDEX IF NOT EXISTS delivery_lines_delivery_idx ON revenue.delivery_lines (delivery_id);
CREATE INDEX IF NOT EXISTS delivery_lines_item_idx ON revenue.delivery_lines (item_id);
CREATE INDEX IF NOT EXISTS delivery_lines_tenant_idx ON revenue.delivery_lines (tenant_id);

CREATE TABLE IF NOT EXISTS revenue.returns (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  number INT NOT NULL,
  delivery_id UUID NOT NULL REFERENCES revenue.deliveries(id),
  order_id UUID NOT NULL REFERENCES revenue.orders(id),
  customer_id UUID,
  invoice_id UUID REFERENCES accounting.invoices(id) ON DELETE SET NULL,
  status TEXT NOT NULL DEFAULT 'requested' CHECK (status IN ('requested', 'received', 'credited', 'cancelled')),
  reason TEXT NOT NULL,
  notes TEXT,
  requested_on DATE NOT NULL DEFAULT current_date,
  received_on DATE,
  location_id UUID REFERENCES inventory.locations(id),
  restock_value NUMERIC NOT NULL DEFAULT 0,
  credit_amount NUMERIC,
  credit_note_id UUID,
  created_by UUID,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (tenant_id, number)
);
CREATE INDEX IF NOT EXISTS returns_delivery_idx ON revenue.returns (delivery_id);
CREATE INDEX IF NOT EXISTS returns_order_idx ON revenue.returns (order_id);
CREATE INDEX IF NOT EXISTS returns_invoice_idx ON revenue.returns (invoice_id);
CREATE INDEX IF NOT EXISTS returns_location_idx ON revenue.returns (location_id);

CREATE TABLE IF NOT EXISTS revenue.return_lines (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  return_id UUID NOT NULL REFERENCES revenue.returns(id) ON DELETE CASCADE,
  delivery_line_id UUID NOT NULL REFERENCES revenue.delivery_lines(id),
  item_id UUID REFERENCES inventory.items(id),
  description TEXT NOT NULL,
  quantity NUMERIC NOT NULL CHECK (quantity > 0),
  unit_price NUMERIC NOT NULL DEFAULT 0,
  condition TEXT NOT NULL DEFAULT 'resell' CHECK (condition IN ('resell', 'damaged')),
  cost NUMERIC NOT NULL DEFAULT 0
);
CREATE INDEX IF NOT EXISTS return_lines_return_idx ON revenue.return_lines (return_id);
CREATE INDEX IF NOT EXISTS return_lines_dline_idx ON revenue.return_lines (delivery_line_id);
CREATE INDEX IF NOT EXISTS return_lines_item_idx ON revenue.return_lines (item_id);
CREATE INDEX IF NOT EXISTS return_lines_tenant_idx ON revenue.return_lines (tenant_id);

CREATE TABLE IF NOT EXISTS inventory.supplier_returns (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  number INT NOT NULL,
  bill_id UUID NOT NULL REFERENCES accounting.bills(id),
  vendor_id UUID,
  status TEXT NOT NULL DEFAULT 'draft' CHECK (status IN ('draft', 'shipped', 'cancelled')),
  reason TEXT NOT NULL,
  location_id UUID REFERENCES inventory.locations(id),
  shipped_on DATE,
  carrier TEXT,
  tracking_number TEXT,
  stock_cost NUMERIC NOT NULL DEFAULT 0,
  credit_amount NUMERIC,
  vendor_credit_id UUID,
  created_by UUID,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (tenant_id, number)
);
CREATE INDEX IF NOT EXISTS supplier_returns_bill_idx ON inventory.supplier_returns (bill_id);
CREATE INDEX IF NOT EXISTS supplier_returns_location_idx ON inventory.supplier_returns (location_id);

CREATE TABLE IF NOT EXISTS inventory.supplier_return_lines (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  return_id UUID NOT NULL REFERENCES inventory.supplier_returns(id) ON DELETE CASCADE,
  item_id UUID NOT NULL REFERENCES inventory.items(id),
  description TEXT NOT NULL,
  quantity INT NOT NULL CHECK (quantity > 0),
  unit_cost NUMERIC NOT NULL DEFAULT 0,
  stock_cost NUMERIC NOT NULL DEFAULT 0
);
CREATE INDEX IF NOT EXISTS supplier_return_lines_return_idx ON inventory.supplier_return_lines (return_id);
CREATE INDEX IF NOT EXISTS supplier_return_lines_item_idx ON inventory.supplier_return_lines (item_id);
CREATE INDEX IF NOT EXISTS supplier_return_lines_tenant_idx ON inventory.supplier_return_lines (tenant_id);

ALTER TABLE revenue.deliveries ENABLE ROW LEVEL SECURITY;
ALTER TABLE revenue.delivery_lines ENABLE ROW LEVEL SECURITY;
ALTER TABLE revenue.returns ENABLE ROW LEVEL SECURITY;
ALTER TABLE revenue.return_lines ENABLE ROW LEVEL SECURITY;
ALTER TABLE inventory.supplier_returns ENABLE ROW LEVEL SECURITY;
ALTER TABLE inventory.supplier_return_lines ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON revenue.deliveries, revenue.delivery_lines, revenue.returns, revenue.return_lines,
  inventory.supplier_returns, inventory.supplier_return_lines FROM anon, authenticated;
