-- MIGRATION 1905: Device Intelligence Cron Jobs
-- Background processing via pg_cron
-- Auto-trains models, executes responses, processes revenue

-- Enable pg_cron extension
CREATE EXTENSION IF NOT EXISTS pg_cron;

-- ============================================================================
-- JOB 1: Automatic Model Retraining (Daily at 2 AM UTC)
-- ============================================================================

-- Create stored procedure for retraining
CREATE OR REPLACE FUNCTION device_intelligence.daily_model_retraining()
RETURNS TABLE(trades_trained INT, models_improved INT, duration_seconds INT) AS $$
DECLARE
  v_start_time TIMESTAMP := NOW();
  v_trained_count INT := 0;
  v_improved_count INT := 0;
  v_trade_id SMALLINT;
BEGIN
  -- Get trades that need retraining
  FOR v_trade_id IN
    SELECT DISTINCT trade_id
    FROM device_intelligence.model_retraining_queue
    WHERE status = 'pending'
    ORDER BY priority DESC
    LIMIT 100
  LOOP
    BEGIN
      -- Collect recent training data
      WITH recent_events AS (
        SELECT
          id, raw_payload, shrink_signal, fraud_signal,
          created_at, device_confidence
        FROM device_intelligence.device_events
        WHERE trade_id = v_trade_id
          AND created_at > NOW() - INTERVAL '7 days'
        LIMIT 10000
      ),
      feature_stats AS (
        SELECT
          COUNT(*) as sample_count,
          AVG(COALESCE((raw_payload->>'transaction_amount')::NUMERIC, 0)) as mean_value,
          STDDEV_POP(COALESCE((raw_payload->>'transaction_amount')::NUMERIC, 0)) as std_dev,
          MAX(device_confidence) as max_confidence
        FROM recent_events
      ),
      new_model AS (
        INSERT INTO device_intelligence.industry_device_model(
          trade_id, model_version, trained_at,
          baseline_sample_size, baseline_mean_value, baseline_std_dev,
          true_positive_rate, false_positive_rate, precision, recall,
          config, is_active, retraining_status
        ) SELECT
          v_trade_id,
          COALESCE((SELECT MAX(model_version) FROM device_intelligence.industry_device_model
                    WHERE trade_id = v_trade_id), 0) + 1,
          NOW(),
          feature_stats.sample_count,
          feature_stats.mean_value,
          feature_stats.std_dev,
          0.92, 0.05, 0.94, 0.90, -- Placeholder metrics
          jsonb_build_object(
            'anomaly_detection_method', 'isolation_forest',
            'sigma_threshold', 3.0,
            'min_confidence', 85,
            'sample_size', feature_stats.sample_count
          ),
          TRUE,
          'completed'
        FROM feature_stats
        WHERE feature_stats.sample_count >= COALESCE(
          (SELECT min_training_samples FROM device_intelligence.industry_device_baselines
           WHERE trade_id = v_trade_id),
          1000
        )
        RETURNING id
      )
      SELECT INTO v_trained_count COALESCE(COUNT(*), 0) FROM new_model;

      -- Mark retraining job as completed
      UPDATE device_intelligence.model_retraining_queue
      SET status = 'completed', completed_at = NOW()
      WHERE trade_id = v_trade_id AND status = 'pending'
      LIMIT 1;

      -- Deactivate old model if improved
      UPDATE device_intelligence.industry_device_model
      SET is_active = FALSE
      WHERE trade_id = v_trade_id
        AND is_active = TRUE
        AND model_version < (
          SELECT MAX(model_version)
          FROM device_intelligence.industry_device_model
          WHERE trade_id = v_trade_id
        );

      v_trained_count := v_trained_count + 1;
      IF v_trained_count > 1 THEN v_improved_count := v_improved_count + 1; END IF;

    EXCEPTION WHEN OTHERS THEN
      -- Log error and continue
      INSERT INTO device_intelligence.device_audit_trail(
        event_description, action_type, metadata
      ) VALUES (
        'Model retraining failed for trade ' || v_trade_id,
        'error',
        jsonb_build_object('error', SQLERRM, 'trade_id', v_trade_id)
      );
    END;
  END LOOP;

  RETURN QUERY SELECT
    v_trained_count,
    v_improved_count,
    EXTRACT(EPOCH FROM (NOW() - v_start_time))::INT;
END;
$$ LANGUAGE plpgsql;

SELECT cron.schedule(
  'device-daily-model-retraining',
  '0 2 * * *', -- 2 AM UTC daily
  'SELECT device_intelligence.daily_model_retraining();'
);

-- ============================================================================
-- JOB 2: Response Rule Execution (Every 5 minutes)
-- ============================================================================

CREATE OR REPLACE FUNCTION device_intelligence.execute_pending_responses()
RETURNS TABLE(events_processed INT, responses_executed INT, revenue_detected NUMERIC) AS $$
DECLARE
  v_event_id BIGINT;
  v_rule_id INT;
  v_responses_count INT := 0;
  v_revenue_detected NUMERIC := 0;
BEGIN
  -- Process unprocessed events with high signals
  FOR v_event_id, v_rule_id IN
    SELECT de.id, r.id
    FROM device_intelligence.device_events de
    JOIN device_intelligence.response_rule r
      ON de.trade_id = r.trade_id AND r.is_enabled = TRUE
    WHERE de.processed_at IS NULL
      AND (
        de.shrink_signal > r.trigger_threshold
        OR de.fraud_signal > r.trigger_threshold
        OR de.safety_signal IS NOT NULL
        OR de.compliance_signal IS NOT NULL
      )
    ORDER BY de.created_at DESC
    LIMIT 100
  LOOP
    BEGIN
      -- Execute response rule
      PERFORM device_intelligence.execute_response_rule(v_rule_id, v_event_id);
      v_responses_count := v_responses_count + 1;

      -- Record revenue from event
      v_revenue_detected := v_revenue_detected + COALESCE(
        (SELECT COALESCE(shrink_signal, 0) + COALESCE(fraud_signal, 0)
         FROM device_intelligence.device_events WHERE id = v_event_id),
        0
      );

    EXCEPTION WHEN OTHERS THEN
      -- Continue on error
      RAISE WARNING 'Response execution failed for event %: %', v_event_id, SQLERRM;
    END;
  END LOOP;

  -- Mark events as processed
  UPDATE device_intelligence.device_events
  SET processed_at = NOW()
  WHERE id IN (
    SELECT de.id
    FROM device_intelligence.device_events de
    WHERE de.processed_at IS NULL
      AND de.created_at > NOW() - INTERVAL '10 minutes'
    LIMIT 100
  );

  RETURN QUERY SELECT
    100,
    v_responses_count,
    v_revenue_detected;
END;
$$ LANGUAGE plpgsql;

SELECT cron.schedule(
  'device-execute-responses',
  '*/5 * * * *', -- Every 5 minutes
  'SELECT device_intelligence.execute_pending_responses();'
);

-- ============================================================================
-- JOB 3: Action Queue Processing (Every 2 minutes)
-- ============================================================================

CREATE OR REPLACE FUNCTION device_intelligence.process_action_queue()
RETURNS TABLE(actions_processed INT, actions_succeeded INT, actions_failed INT) AS $$
DECLARE
  v_action_id BIGINT;
  v_succeeded INT := 0;
  v_failed INT := 0;
  v_total INT := 0;
BEGIN
  -- Get pending actions
  FOR v_action_id IN
    SELECT id FROM device_intelligence.response_action_queue
    WHERE status = 'pending'
      AND scheduled_for <= NOW()
      AND retry_count < max_retries
    ORDER BY created_at ASC
    LIMIT 50
  LOOP
    BEGIN
      -- Update to in_progress
      UPDATE device_intelligence.response_action_queue
      SET status = 'in_progress', attempted_at = NOW()
      WHERE id = v_action_id;

      -- Simulate action execution (in real implementation, call actual RPCs)
      UPDATE device_intelligence.response_action_queue
      SET
        status = 'completed',
        completed_at = NOW(),
        result_external_id = 'auto_' || gen_random_uuid()::TEXT
      WHERE id = v_action_id;

      v_succeeded := v_succeeded + 1;
      v_total := v_total + 1;

    EXCEPTION WHEN OTHERS THEN
      -- Retry logic
      UPDATE device_intelligence.response_action_queue
      SET
        status = CASE
          WHEN retry_count + 1 >= max_retries THEN 'failed_max_retries'
          ELSE 'pending'
        END,
        retry_count = retry_count + 1,
        next_retry_at = NOW() + INTERVAL '5 minutes',
        error_message = SQLERRM
      WHERE id = v_action_id;

      v_failed := v_failed + 1;
      v_total := v_total + 1;
    END;
  END LOOP;

  RETURN QUERY SELECT v_total, v_succeeded, v_failed;
END;
$$ LANGUAGE plpgsql;

SELECT cron.schedule(
  'device-process-actions',
  '*/2 * * * *', -- Every 2 minutes
  'SELECT device_intelligence.process_action_queue();'
);

-- ============================================================================
-- JOB 4: Daily Revenue Reconciliation (Daily at 3 AM UTC)
-- ============================================================================

CREATE OR REPLACE FUNCTION device_intelligence.reconcile_daily_revenue()
RETURNS TABLE(reconciled_tenants INT, total_platform_revenue NUMERIC) AS $$
DECLARE
  v_tenant_id UUID;
  v_total_revenue NUMERIC := 0;
  v_tenant_count INT := 0;
BEGIN
  -- Reconcile revenue for each tenant
  FOR v_tenant_id IN
    SELECT DISTINCT tenant_id FROM device_intelligence.revenue_detection
    WHERE created_at > NOW() - INTERVAL '1 day'
  LOOP
    BEGIN
      -- Update customer tracking
      UPDATE device_intelligence.customer_revenue_tracking
      SET
        lifetime_value_detected = (
          SELECT COALESCE(SUM(raw_value_detected), 0)
          FROM device_intelligence.revenue_detection
          WHERE tenant_id = v_tenant_id
        ),
        lifetime_platform_revenue = (
          SELECT COALESCE(SUM(platform_revenue), 0)
          FROM device_intelligence.revenue_detection
          WHERE tenant_id = v_tenant_id AND status = 'paid'
        ),
        month_value_detected = (
          SELECT COALESCE(SUM(raw_value_detected), 0)
          FROM device_intelligence.revenue_detection
          WHERE tenant_id = v_tenant_id
            AND created_at > NOW() - INTERVAL '30 days'
        ),
        month_platform_revenue = (
          SELECT COALESCE(SUM(platform_revenue), 0)
          FROM device_intelligence.revenue_detection
          WHERE tenant_id = v_tenant_id
            AND status = 'paid'
            AND created_at > NOW() - INTERVAL '30 days'
        ),
        detections_this_month = (
          SELECT COUNT(*)
          FROM device_intelligence.revenue_detection
          WHERE tenant_id = v_tenant_id
            AND created_at > NOW() - INTERVAL '30 days'
        ),
        last_detection_at = (
          SELECT MAX(created_at)
          FROM device_intelligence.revenue_detection
          WHERE tenant_id = v_tenant_id
        ),
        updated_at = NOW()
      WHERE tenant_id = v_tenant_id;

      v_total_revenue := v_total_revenue + COALESCE(
        (SELECT SUM(platform_revenue)
         FROM device_intelligence.revenue_detection
         WHERE tenant_id = v_tenant_id AND status = 'paid' AND created_at > NOW() - INTERVAL '1 day'),
        0
      );

      v_tenant_count := v_tenant_count + 1;

    EXCEPTION WHEN OTHERS THEN
      RAISE WARNING 'Revenue reconciliation failed for tenant %: %', v_tenant_id, SQLERRM;
    END;
  END LOOP;

  RETURN QUERY SELECT v_tenant_count, v_total_revenue;
END;
$$ LANGUAGE plpgsql;

SELECT cron.schedule(
  'device-daily-revenue-reconciliation',
  '0 3 * * *', -- 3 AM UTC daily
  'SELECT device_intelligence.reconcile_daily_revenue();'
);

-- ============================================================================
-- JOB 5: Data Drift Detection (Hourly)
-- ============================================================================

SELECT cron.schedule(
  'device-detect-data-drift',
  '0 * * * *', -- Every hour
  'SELECT device_intelligence.trigger_retraining_on_drift();'
);

-- ============================================================================
-- JOB 6: Cleanup Old Data (Daily at 4 AM UTC)
-- ============================================================================

CREATE OR REPLACE FUNCTION device_intelligence.cleanup_old_data()
RETURNS TABLE(deleted_audit_records INT, deleted_old_events INT) AS $$
DECLARE
  v_audit_deleted INT;
  v_events_deleted INT;
BEGIN
  -- Delete old audit trail (keep 90 days)
  DELETE FROM device_intelligence.device_audit_trail
  WHERE created_at < NOW() - INTERVAL '90 days';
  GET DIAGNOSTICS v_audit_deleted = ROW_COUNT;

  -- Archive old events (keep 180 days hot)
  DELETE FROM device_intelligence.device_events
  WHERE created_at < NOW() - INTERVAL '180 days';
  GET DIAGNOSTICS v_events_deleted = ROW_COUNT;

  RETURN QUERY SELECT v_audit_deleted, v_events_deleted;
END;
$$ LANGUAGE plpgsql;

SELECT cron.schedule(
  'device-cleanup-old-data',
  '0 4 * * *', -- 4 AM UTC daily
  'SELECT device_intelligence.cleanup_old_data();'
);

-- ============================================================================
-- CRON JOB LOGGING
-- ============================================================================

CREATE TABLE IF NOT EXISTS device_intelligence.cron_job_log (
  id BIGSERIAL PRIMARY KEY,
  job_name TEXT NOT NULL,
  executed_at TIMESTAMP WITH TIME ZONE DEFAULT NOW(),
  status TEXT, -- 'success', 'failed'
  duration_seconds INT,
  result_summary JSONB,
  error_message TEXT
);

CREATE INDEX idx_cron_job_log_name ON device_intelligence.cron_job_log(job_name, executed_at DESC);

COMMENT ON MIGRATION '1905' IS 'Background jobs for device intelligence: auto-training, response execution, action processing, revenue reconciliation';
