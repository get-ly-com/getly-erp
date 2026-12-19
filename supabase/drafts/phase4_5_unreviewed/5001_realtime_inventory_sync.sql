-- 5001: Real-time Inventory Sync Engine
-- Webhook handlers, sync jobs, and inventory reconciliation

CREATE TABLE core_automation.supplier_sync_jobs (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  supplier_id uuid NOT NULL REFERENCES core_automation.suppliers(id) ON DELETE CASCADE,

  sync_type text NOT NULL, -- 'inventory', 'pricing', 'both', 'full_catalog'

  status text DEFAULT 'pending', -- pending, in_progress, completed, failed, partial

  -- API request details
  api_method text, -- 'rest', 'graphql', 'sftp', 'webhook'
  api_endpoint text,

  -- Results
  records_requested integer,
  records_received integer,
  records_processed integer,
  records_failed integer,

  error_message text,
  sync_data jsonb, -- Debug/detailed sync info

  -- Timing
  started_at timestamptz DEFAULT now(),
  completed_at timestamptz,
  next_scheduled timestamptz,

  sync_duration_ms integer,

  created_at timestamptz DEFAULT now()
);

CREATE INDEX idx_sync_jobs_supplier ON core_automation.supplier_sync_jobs(supplier_id, status);
CREATE INDEX idx_sync_jobs_scheduled ON core_automation.supplier_sync_jobs(supplier_id)
  WHERE status = 'pending' AND next_scheduled < now();

-- Sync schedule configuration
CREATE TABLE core_automation.supplier_sync_schedules (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  supplier_id uuid NOT NULL REFERENCES core_automation.suppliers(id) ON DELETE CASCADE,
  tenant_id uuid NOT NULL REFERENCES accounting.tenants(id) ON DELETE CASCADE,

  sync_type text NOT NULL, -- 'inventory', 'pricing', 'both'

  -- Schedule
  frequency text NOT NULL, -- 'realtime', 'hourly', 'daily', 'weekly', 'manual'
  time_of_day time, -- For daily/weekly
  day_of_week integer, -- 0-6 for weekly

  -- Retry strategy
  max_retries integer DEFAULT 3,
  retry_delay_seconds integer DEFAULT 300,

  is_active boolean DEFAULT true,
  created_at timestamptz DEFAULT now(),
  updated_at timestamptz DEFAULT now()
);

CREATE INDEX idx_sync_schedules_supplier ON core_automation.supplier_sync_schedules(supplier_id, is_active);

-- Webhook registrations for real-time updates
CREATE TABLE core_automation.supplier_webhooks (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  supplier_id uuid NOT NULL REFERENCES core_automation.suppliers(id) ON DELETE CASCADE,

  webhook_url text NOT NULL,
  webhook_secret text NOT NULL, -- For HMAC signature verification

  event_types text[] DEFAULT ARRAY['inventory.updated', 'price.changed', 'order.shipped'],

  is_active boolean DEFAULT true,
  last_tested_at timestamptz,
  last_test_status text, -- 'success', 'failed', 'timeout'

  created_at timestamptz DEFAULT now(),
  updated_at timestamptz DEFAULT now()
);

CREATE INDEX idx_webhooks_supplier ON core_automation.supplier_webhooks(supplier_id);

-- Webhook event log
CREATE TABLE core_automation.webhook_events_received (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  webhook_id uuid NOT NULL REFERENCES core_automation.supplier_webhooks(id) ON DELETE CASCADE,

  event_type text NOT NULL,
  event_payload jsonb NOT NULL,

  signature_valid boolean,
  processing_status text DEFAULT 'pending', -- pending, processing, completed, failed

  processing_error text,

  received_at timestamptz DEFAULT now(),
  processed_at timestamptz
);

CREATE INDEX idx_webhook_events_webhook ON core_automation.webhook_events_received(webhook_id, received_at);
CREATE INDEX idx_webhook_events_pending ON core_automation.webhook_events_received(webhook_id)
  WHERE processing_status = 'pending';

-- Real-time inventory snapshot for fast queries
CREATE TABLE core_automation.supplier_inventory_snapshot (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  supplier_id uuid NOT NULL REFERENCES core_automation.suppliers(id) ON DELETE CASCADE,

  sku text NOT NULL,
  quantity_available integer NOT NULL DEFAULT 0,
  quantity_reserved integer NOT NULL DEFAULT 0,
  quantity_net integer GENERATED ALWAYS AS (quantity_available - quantity_reserved) STORED,

  last_synced timestamptz DEFAULT now(),
  sync_confidence numeric(3, 2) DEFAULT 1.0, -- 0-1, based on age and sync success

  reorder_suggested boolean DEFAULT false,

  updated_at timestamptz DEFAULT now(),

  UNIQUE (supplier_id, sku),
  CONSTRAINT valid_confidence CHECK (sync_confidence >= 0 AND sync_confidence <= 1)
);

CREATE INDEX idx_inventory_snapshot_supplier ON core_automation.supplier_inventory_snapshot(supplier_id);
CREATE INDEX idx_inventory_snapshot_available ON core_automation.supplier_inventory_snapshot(supplier_id)
  WHERE quantity_net > 0;
CREATE INDEX idx_inventory_snapshot_low ON core_automation.supplier_inventory_snapshot(supplier_id)
  WHERE reorder_suggested;

-- Price sync history (for trend analysis)
CREATE TABLE core_automation.supplier_pricing_history (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  supplier_id uuid NOT NULL REFERENCES core_automation.suppliers(id) ON DELETE CASCADE,

  sku text NOT NULL,
  base_cost numeric(18, 4) NOT NULL,
  currency text DEFAULT 'USD',

  price_change_pct numeric(10, 4), -- e.g., -5.5 for 5.5% decrease

  volume_1_qty integer,
  volume_1_cost numeric(18, 4),
  volume_2_qty integer,
  volume_2_cost numeric(18, 4),
  volume_3_qty integer,
  volume_3_cost numeric(18, 4),

  effective_from timestamptz DEFAULT now(),
  effective_to timestamptz,

  sync_job_id uuid REFERENCES core_automation.supplier_sync_jobs(id) ON DELETE SET NULL,

  created_at timestamptz DEFAULT now()
);

CREATE INDEX idx_pricing_history_supplier_sku ON core_automation.supplier_pricing_history(supplier_id, sku, effective_from);

-- Inventory adjustment log (for tracking changes)
CREATE TABLE core_automation.inventory_adjustments_audit (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  supplier_id uuid NOT NULL REFERENCES core_automation.suppliers(id) ON DELETE CASCADE,

  sku text NOT NULL,

  quantity_before integer NOT NULL,
  quantity_after integer NOT NULL,
  adjustment_reason text NOT NULL, -- 'sync_update', 'order_placed', 'manual_adjustment', 'return'

  source text, -- 'webhook', 'sync_job', 'manual', 'api_call'

  modified_by text, -- service key or user ID

  created_at timestamptz DEFAULT now()
);

CREATE INDEX idx_adjustments_supplier ON core_automation.inventory_adjustments_audit(supplier_id, created_at);
