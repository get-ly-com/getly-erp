-- 5003: Fulfillment Pipeline & Shipment Tracking
-- Order fulfillment stages, warehouse management, and logistics tracking

CREATE TABLE core_automation.fulfillment_shipments (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  po_id uuid NOT NULL REFERENCES core_automation.purchase_orders(id) ON DELETE CASCADE,

  shipment_number text NOT NULL,

  -- Shipment details
  supplier_id uuid NOT NULL REFERENCES core_automation.suppliers(id),

  status text DEFAULT 'pending', -- pending, picked, packed, shipped, in_transit, delivered, exception

  -- Warehouse info
  warehouse_id text, -- Supplier's warehouse location
  warehouse_address jsonb, -- Address of origin

  -- Logistics
  carrier text, -- FedEx, UPS, DHL, etc.
  carrier_service text, -- Ground, Express, Air, etc.
  tracking_number text,
  tracking_url text,

  -- Destination
  destination_warehouse_id text, -- Our warehouse
  destination_address jsonb,

  -- Dates
  ship_date date,
  estimated_delivery_date date,
  actual_delivery_date date,

  -- Contents
  total_items integer,
  total_weight numeric(12, 2), -- kg
  total_volume numeric(12, 2), -- cubic meters

  -- Costs
  shipping_cost numeric(18, 2),
  carrier_reference text,

  -- Exception tracking
  has_exception boolean DEFAULT false,
  exception_type text, -- 'delay', 'damage', 'missing_items', 'wrong_items'
  exception_details text,

  notes text,

  created_at timestamptz DEFAULT now(),
  updated_at timestamptz DEFAULT now(),

  UNIQUE (po_id, shipment_number)
);

CREATE INDEX idx_shipments_po ON core_automation.fulfillment_shipments(po_id);
CREATE INDEX idx_shipments_tracking ON core_automation.fulfillment_shipments(tracking_number);
CREATE INDEX idx_shipments_status ON core_automation.fulfillment_shipments(status, estimated_delivery_date);
CREATE INDEX idx_shipments_exceptions ON core_automation.fulfillment_shipments(po_id)
  WHERE has_exception = true;

-- Shipment items (what's in each shipment)
CREATE TABLE core_automation.shipment_items (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  shipment_id uuid NOT NULL REFERENCES core_automation.fulfillment_shipments(id) ON DELETE CASCADE,

  po_line_item_id uuid REFERENCES core_automation.purchase_order_items(id) ON DELETE SET NULL,

  sku text NOT NULL,
  quantity_shipped integer NOT NULL,

  serial_numbers text[] DEFAULT ARRAY[]::text[], -- For high-value items

  created_at timestamptz DEFAULT now()
);

CREATE INDEX idx_shipment_items_shipment ON core_automation.shipment_items(shipment_id);

-- Real-time tracking events
CREATE TABLE core_automation.shipment_tracking_events (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  shipment_id uuid NOT NULL REFERENCES core_automation.fulfillment_shipments(id) ON DELETE CASCADE,

  event_type text NOT NULL, -- 'picked', 'packed', 'shipped', 'in_transit', 'out_for_delivery', 'delivered'
  event_status text, -- 'confirmed', 'predicted', 'estimated'

  event_timestamp timestamptz,
  event_location text,

  temperature_reading numeric(5, 2), -- For cold chain
  humidity_reading numeric(5, 2),

  event_description text,
  source text, -- 'carrier_api', 'iot_sensor', 'manual', 'webhook'

  received_at timestamptz DEFAULT now()
);

CREATE INDEX idx_tracking_events_shipment ON core_automation.shipment_tracking_events(shipment_id, event_timestamp DESC);
CREATE INDEX idx_tracking_events_recent ON core_automation.shipment_tracking_events(shipment_id)
  WHERE event_timestamp > now() - interval '30 days';

-- Receiving and inspection records
CREATE TABLE core_automation.shipment_receiving (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  shipment_id uuid NOT NULL REFERENCES core_automation.fulfillment_shipments(id) ON DELETE CASCADE,

  received_by text,
  received_at timestamptz DEFAULT now(),

  -- Receiving details
  received_condition text, -- 'good', 'damaged', 'partial', 'missing_items'

  -- Item inspection
  total_items_received integer,
  items_accepted integer DEFAULT 0,
  items_rejected integer DEFAULT 0,

  -- Quality checks
  quality_issues text[], -- Array of issue descriptions

  -- Documentation
  receiving_notes text,
  photos text[], -- URLs to photos of damage, etc.

  created_at timestamptz DEFAULT now()
);

CREATE INDEX idx_receiving_shipment ON core_automation.shipment_receiving(shipment_id);

-- Inventory receiving log (integration with inventory system)
CREATE TABLE core_automation.inventory_receiving_log (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  shipment_id uuid NOT NULL REFERENCES core_automation.fulfillment_shipments(id) ON DELETE CASCADE,

  po_id uuid NOT NULL REFERENCES core_automation.purchase_orders(id),

  sku text NOT NULL,

  quantity_expected integer,
  quantity_received integer,
  quantity_accepted integer,
  quantity_returned integer,

  acceptance_status text, -- 'pending_inspection', 'accepted', 'conditional_accept', 'rejected'

  storage_location text, -- Where it went in our warehouse

  processed_at timestamptz DEFAULT now()
);

CREATE INDEX idx_inventory_receiving_po ON core_automation.inventory_receiving_log(po_id);

-- Carrier integration configurations
CREATE TABLE core_automation.carrier_integrations (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES accounting.tenants(id) ON DELETE CASCADE,

  carrier_name text NOT NULL, -- FedEx, UPS, DHL, etc.

  api_key_encrypted text,
  api_account_number text,

  api_endpoint text,
  api_version text,

  -- Features supported
  supports_tracking boolean DEFAULT true,
  supports_rate_shopping boolean DEFAULT false,
  supports_label_generation boolean DEFAULT false,
  supports_pickup_scheduling boolean DEFAULT false,

  -- Rate negotiation
  negotiated_rates jsonb, -- Discount agreements

  is_active boolean DEFAULT true,
  created_at timestamptz DEFAULT now(),
  updated_at timestamptz DEFAULT now()
);

CREATE INDEX idx_carrier_integrations_tenant ON core_automation.carrier_integrations(tenant_id);

-- Last-mile delivery orchestration
CREATE TABLE core_automation.delivery_orchestration (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  shipment_id uuid NOT NULL REFERENCES core_automation.fulfillment_shipments(id) ON DELETE CASCADE,

  final_delivery_address jsonb NOT NULL,

  -- Recipient info
  recipient_name text,
  recipient_phone text,
  recipient_email text,

  -- Delivery preferences
  delivery_window_start time,
  delivery_window_end time,
  preferred_days text[], -- e.g., ['Mon', 'Tue', 'Wed']

  -- Signature requirements
  requires_signature boolean DEFAULT false,
  requires_recipient_present boolean DEFAULT false,

  -- Alternative delivery options
  allow_porch_drop boolean DEFAULT false,
  special_instructions text,

  -- Exception handling
  max_delivery_attempts integer DEFAULT 3,
  current_attempt integer DEFAULT 0,

  status text DEFAULT 'pending', -- pending, scheduled, out_for_delivery, delivered, failed

  created_at timestamptz DEFAULT now(),
  updated_at timestamptz DEFAULT now()
);

CREATE INDEX idx_delivery_orchestration_shipment ON core_automation.delivery_orchestration(shipment_id);
CREATE INDEX idx_delivery_orchestration_status ON core_automation.delivery_orchestration(status);

-- Temperature/humidity monitoring for cold chain
CREATE TABLE core_automation.cold_chain_monitoring (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  shipment_id uuid NOT NULL REFERENCES core_automation.fulfillment_shipments(id) ON DELETE CASCADE,

  monitoring_device_id text, -- IoT device ID

  temperature_min numeric(5, 2) NOT NULL, -- Minimum acceptable
  temperature_max numeric(5, 2) NOT NULL, -- Maximum acceptable
  humidity_min numeric(5, 2),
  humidity_max numeric(5, 2),

  current_temperature numeric(5, 2),
  current_humidity numeric(5, 2),

  violation_count integer DEFAULT 0,
  last_violation_at timestamptz,

  status text DEFAULT 'monitoring', -- monitoring, alert, failed

  created_at timestamptz DEFAULT now(),
  updated_at timestamptz DEFAULT now()
);

CREATE INDEX idx_cold_chain_shipment ON core_automation.cold_chain_monitoring(shipment_id);
CREATE INDEX idx_cold_chain_violations ON core_automation.cold_chain_monitoring(shipment_id)
  WHERE violation_count > 0;
