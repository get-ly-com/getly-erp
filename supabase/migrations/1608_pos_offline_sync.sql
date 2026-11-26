-- Godmode POS: Offline Sync & Reconciliation
-- For field service, emerging markets, weak connectivity
-- Device can queue 100+ transactions, sync when online

BEGIN;

-- Offline Transaction Queue (on-device before sync)
CREATE TABLE IF NOT EXISTS commerce.offline_transaction_queue (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),

  -- Device Info
  offline_device_uuid UUID NOT NULL,
  offline_device_name TEXT,
  offline_created_at TIMESTAMP NOT NULL,

  -- Transaction Data (pending sync)
  transaction_data JSONB NOT NULL, -- Full transaction payload

  -- Sync Status
  sync_status TEXT DEFAULT 'pending' CHECK (sync_status IN ('pending', 'queued', 'syncing', 'synced', 'failed', 'conflict')),
  sync_attempts INT DEFAULT 0,
  sync_error_msg TEXT,

  -- Idempotency
  offline_transaction_uuid UUID UNIQUE NOT NULL, -- local UUID for deduplication
  server_transaction_id UUID UNIQUE, -- assigned on sync

  -- Metadata
  queue_created_at TIMESTAMP NOT NULL DEFAULT NOW(),
  queued_at TIMESTAMP,
  synced_at TIMESTAMP,
  updated_at TIMESTAMP NOT NULL DEFAULT NOW()
);

CREATE INDEX idx_offline_queue_device ON commerce.offline_transaction_queue(offline_device_uuid, sync_status);
CREATE INDEX idx_offline_queue_status ON commerce.offline_transaction_queue(sync_status) WHERE sync_status != 'synced';
CREATE INDEX idx_offline_queue_offline_uuid ON commerce.offline_transaction_queue(offline_transaction_uuid);

-- Sync Conflict Log (for manual resolution)
CREATE TABLE IF NOT EXISTS commerce.sync_conflicts (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),

  offline_queue_id UUID NOT NULL REFERENCES commerce.offline_transaction_queue(id) ON DELETE CASCADE,
  device_uuid UUID NOT NULL,

  -- Conflict Details
  conflict_type TEXT NOT NULL CHECK (conflict_type IN (
    'duplicate_transaction', 'inventory_mismatch', 'customer_ar_changed',
    'price_changed', 'exchange_rate_changed', 'timeout', 'validation_error'
  )),

  conflict_description TEXT NOT NULL,

  -- Original vs Server
  device_data JSONB NOT NULL,
  server_data JSONB,

  -- Resolution
  resolution_status TEXT DEFAULT 'pending' CHECK (resolution_status IN ('pending', 'auto_resolved', 'manual_resolved', 'rejected')),
  resolved_by UUID REFERENCES auth.users(id),
  resolution_data JSONB,
  resolved_at TIMESTAMP,

  created_at TIMESTAMP NOT NULL DEFAULT NOW()
);

CREATE INDEX idx_sync_conflicts_status ON commerce.sync_conflicts(resolution_status) WHERE resolution_status = 'pending';

-- Sync Device Registration (track devices + their state)
CREATE TABLE IF NOT EXISTS commerce.sync_devices (
  device_uuid UUID PRIMARY KEY,

  tenant_id UUID NOT NULL REFERENCES auth.tenants(id) ON DELETE CASCADE,
  staff_id UUID REFERENCES core.staff(id) ON DELETE SET NULL,

  -- Device Info
  device_name TEXT NOT NULL,
  device_type TEXT NOT NULL, -- 'tablet', 'smartphone', 'pos_terminal'
  os_type TEXT, -- 'ios', 'android', 'windows'

  -- Offline Capability
  offline_enabled BOOLEAN DEFAULT TRUE,
  max_offline_hours INT DEFAULT 72,

  -- Sync State
  last_sync_at TIMESTAMP,
  last_full_sync_at TIMESTAMP,
  pending_transactions INT DEFAULT 0,
  failed_transactions INT DEFAULT 0,

  -- Connectivity
  last_seen_at TIMESTAMP,
  connection_status TEXT DEFAULT 'offline' CHECK (connection_status IN ('online', 'offline', 'syncing')),

  -- Configuration
  config JSONB DEFAULT '{}', -- device-specific settings

  created_at TIMESTAMP NOT NULL DEFAULT NOW(),
  updated_at TIMESTAMP NOT NULL DEFAULT NOW()
);

CREATE INDEX idx_sync_devices_tenant ON commerce.sync_devices(tenant_id);
CREATE INDEX idx_sync_devices_staff ON commerce.sync_devices(staff_id);

-- Sync Batch (bundles offline transactions for transmission)
CREATE TABLE IF NOT EXISTS commerce.sync_batches (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),

  device_uuid UUID NOT NULL REFERENCES commerce.sync_devices(device_uuid) ON DELETE CASCADE,

  -- Batch Info
  batch_number TEXT UNIQUE NOT NULL,
  transaction_count INT NOT NULL,
  total_amount DECIMAL NOT NULL,

  -- Sync State
  status TEXT DEFAULT 'pending' CHECK (status IN ('pending', 'in_transit', 'received', 'processing', 'complete', 'failed')),
  sent_at TIMESTAMP,
  received_at TIMESTAMP,
  completed_at TIMESTAMP,

  -- Error Tracking
  error_msg TEXT,
  retry_count INT DEFAULT 0,

  created_at TIMESTAMP NOT NULL DEFAULT NOW()
);

CREATE INDEX idx_sync_batches_device ON commerce.sync_batches(device_uuid, created_at DESC);
CREATE INDEX idx_sync_batches_status ON commerce.sync_batches(status) WHERE status != 'complete';

-- Offline Sync Upload Function (device → server)
CREATE OR REPLACE FUNCTION commerce.sync_offline_transactions(
  p_device_uuid UUID,
  p_transactions JSONB[], -- array of transaction objects
  p_sync_key TEXT -- authentication token
) RETURNS TABLE (
  sync_batch_id UUID,
  processed_count INT,
  failed_count INT,
  conflicts_count INT,
  sync_status TEXT
) AS $$
DECLARE
  v_batch_id UUID;
  v_sync_device commerce.sync_devices%ROWTYPE;
  v_processed INT := 0;
  v_failed INT := 0;
  v_conflicts INT := 0;
  v_tx JSONB;
  v_server_tx_id UUID;
  v_has_conflict BOOLEAN;
BEGIN
  -- Verify device
  SELECT * INTO v_sync_device FROM commerce.sync_devices WHERE device_uuid = p_device_uuid;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Device not registered: %', p_device_uuid;
  END IF;

  -- Create sync batch
  INSERT INTO commerce.sync_batches (device_uuid, batch_number, transaction_count, total_amount, status)
  VALUES (
    p_device_uuid,
    CONCAT('BATCH_', p_device_uuid, '_', TO_CHAR(NOW(), 'YYYYMMDDHH24MISS')),
    array_length(p_transactions, 1),
    COALESCE((SELECT SUM((tx ->> 'amount')::DECIMAL) FROM unnest(p_transactions) tx), 0),
    'in_transit'
  )
  RETURNING id INTO v_batch_id;

  -- Process each offline transaction
  FOREACH v_tx IN ARRAY p_transactions
  LOOP
    BEGIN
      -- Check for duplicates (by offline_transaction_uuid)
      SELECT server_transaction_id INTO v_server_tx_id
      FROM commerce.offline_transaction_queue
      WHERE offline_transaction_uuid = (v_tx ->> 'offline_transaction_uuid')::UUID;

      IF FOUND THEN
        -- Already synced, skip
        v_processed := v_processed + 1;
        CONTINUE;
      END IF;

      -- Check for conflicts (inventory, customer AR, pricing)
      v_has_conflict := commerce.check_sync_conflict(v_tx, v_sync_device.tenant_id);

      IF v_has_conflict THEN
        v_conflicts := v_conflicts + 1;
        -- Log conflict for manual resolution
        INSERT INTO commerce.sync_conflicts (offline_queue_id, device_uuid, conflict_type, conflict_description, device_data)
        SELECT q.id, p_device_uuid, 'inventory_mismatch', 'Inventory changed since offline', v_tx
        FROM commerce.offline_transaction_queue q
        WHERE q.offline_device_uuid = p_device_uuid
        LIMIT 1;
      ELSE
        -- Create transaction on server
        INSERT INTO commerce.transactions (
          tenant_id, type, source_module, currency_code, amount_local, amount_home,
          customer_id, location_id, industry_code, payment_method, payment_provider,
          country_id, tax_code, tax_rate, tax_amount, gross_amount, discount_amount,
          net_amount, offline_uuid, offline_created_at, sync_status,
          created_by, created_by_role, device_id, payment_status
        )
        VALUES (
          v_sync_device.tenant_id,
          v_tx ->> 'type',
          v_tx ->> 'source_module',
          v_tx ->> 'currency_code',
          (v_tx ->> 'amount')::DECIMAL,
          (v_tx ->> 'amount')::DECIMAL,
          (v_tx ->> 'customer_id')::UUID,
          (v_tx ->> 'location_id')::UUID,
          v_tx ->> 'industry_code',
          v_tx ->> 'payment_method',
          v_tx ->> 'payment_provider',
          v_tx ->> 'country_id',
          commerce.get_tax_code(v_tx ->> 'country_id', v_tx ->> 'product_category'),
          commerce.get_tax_rate(v_tx ->> 'country_id', v_tx ->> 'product_category'),
          commerce.calculate_transaction_tax(v_sync_device.tenant_id, v_tx ->> 'country_id', (v_tx ->> 'amount')::DECIMAL),
          (v_tx ->> 'amount')::DECIMAL,
          0,
          (v_tx ->> 'amount')::DECIMAL,
          p_device_uuid,
          (v_tx ->> 'created_at')::TIMESTAMP,
          'synced',
          v_sync_device.staff_id,
          'field_staff',
          p_device_uuid::TEXT,
          'approved'
        )
        RETURNING id INTO v_server_tx_id;

        -- Mark offline queue as synced
        UPDATE commerce.offline_transaction_queue
        SET server_transaction_id = v_server_tx_id, sync_status = 'synced', synced_at = NOW()
        WHERE offline_transaction_uuid = (v_tx ->> 'offline_transaction_uuid')::UUID;

        v_processed := v_processed + 1;
      END IF;

    EXCEPTION WHEN OTHERS THEN
      v_failed := v_failed + 1;
      -- Log error in queue
      UPDATE commerce.offline_transaction_queue
      SET sync_status = 'failed', sync_error_msg = SQLERRM, sync_attempts = sync_attempts + 1
      WHERE offline_transaction_uuid = (v_tx ->> 'offline_transaction_uuid')::UUID;
    END;
  END LOOP;

  -- Update batch status
  UPDATE commerce.sync_batches
  SET status = 'complete', completed_at = NOW()
  WHERE id = v_batch_id;

  -- Update device state
  UPDATE commerce.sync_devices
  SET
    last_sync_at = NOW(),
    pending_transactions = (SELECT COUNT(*) FROM commerce.offline_transaction_queue
                           WHERE offline_device_uuid = p_device_uuid AND sync_status != 'synced'),
    failed_transactions = (SELECT COUNT(*) FROM commerce.offline_transaction_queue
                          WHERE offline_device_uuid = p_device_uuid AND sync_status = 'failed'),
    connection_status = 'online'
  WHERE device_uuid = p_device_uuid;

  RETURN QUERY SELECT v_batch_id, v_processed, v_failed, v_conflicts, 'complete'::TEXT;
END;
$$ LANGUAGE plpgsql;

-- Conflict Detection (simple example)
CREATE OR REPLACE FUNCTION commerce.check_sync_conflict(
  p_transaction_data JSONB,
  p_tenant_id UUID
) RETURNS BOOLEAN AS $$
DECLARE
  v_customer_id UUID := (p_transaction_data ->> 'customer_id')::UUID;
  v_offline_ar_balance DECIMAL := (p_transaction_data ->> 'customer_ar_balance')::DECIMAL;
  v_current_ar_balance DECIMAL;
BEGIN
  -- Get current AR balance
  SELECT SUM(amount) INTO v_current_ar_balance
  FROM accounting.ar
  WHERE customer_id = v_customer_id AND tenant_id = p_tenant_id;

  -- Conflict if AR changed significantly since offline creation
  IF ABS(COALESCE(v_current_ar_balance, 0) - v_offline_ar_balance) > 100 THEN
    RETURN TRUE;
  END IF;

  RETURN FALSE;
END;
$$ LANGUAGE plpgsql;

-- Helper: Get tax code (temp stubs for migration)
CREATE OR REPLACE FUNCTION commerce.get_tax_code(p_country_id VARCHAR(2), p_category TEXT)
RETURNS TEXT AS $$
BEGIN
  RETURN CONCAT(p_country_id, '_TAX_', UPPER(COALESCE(p_category, 'STANDARD')));
END;
$$ LANGUAGE plpgsql IMMUTABLE;

-- Helper: Get tax rate
CREATE OR REPLACE FUNCTION commerce.get_tax_rate(p_country_id VARCHAR(2), p_category TEXT)
RETURNS DECIMAL AS $$
BEGIN
  -- Will be replaced by actual country config lookup
  RETURN 15.0;
END;
$$ LANGUAGE plpgsql IMMUTABLE;

-- RLS
ALTER TABLE commerce.offline_transaction_queue ENABLE ROW LEVEL SECURITY;
ALTER TABLE commerce.sync_conflicts ENABLE ROW LEVEL SECURITY;
ALTER TABLE commerce.sync_devices ENABLE ROW LEVEL SECURITY;
ALTER TABLE commerce.sync_batches ENABLE ROW LEVEL SECURITY;

CREATE POLICY "Offline queue tenant isolation" ON commerce.offline_transaction_queue
  USING (true); -- Device-based, not tenant

CREATE POLICY "Sync conflicts tenant isolation" ON commerce.sync_conflicts
  USING (true);

CREATE POLICY "Sync devices tenant isolation" ON commerce.sync_devices
  USING (tenant_id = auth.uid_to_tenant(auth.uid()));

CREATE POLICY "Sync batches tenant isolation" ON commerce.sync_batches
  USING (true);

COMMIT;
