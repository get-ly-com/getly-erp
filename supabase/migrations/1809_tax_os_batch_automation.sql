-- TAX OS - BATCH AUTOMATION & CRON JOBS
-- Autonomous engine scheduling

-- Create pg_cron extension (if not exists)
CREATE EXTENSION IF NOT EXISTS pg_cron;

-- ============================================================================
-- HOURLY: Real-time Compliance Monitoring
-- ============================================================================

SELECT cron.schedule(
  'tax_os_hourly_compliance_check',
  '0 * * * *', -- Every hour at minute 0
  'SELECT pg_net.http_post(
    url := ''http://localhost:54321/functions/v1/tax-os-batch-processor'',
    headers := jsonb_build_object(
      ''Authorization'', ''Bearer '' || current_setting(''app.jwt_secret''),
      ''Content-Type'', ''application/json''
    ),
    body := jsonb_build_object(
      ''job_type'', ''compliance_check'',
      ''company_id'', company_id::text,
      ''tenant_id'', tenant_id::text
    )
  ) FROM (
    SELECT DISTINCT company_id, tenant_id FROM tax_os.company_tax_profiles
  ) sub'
);

-- ============================================================================
-- DAILY: Strategy Generation (Pillar 1)
-- ============================================================================

SELECT cron.schedule(
  'tax_os_daily_strategy_generation',
  '0 2 * * *', -- Daily at 2 AM
  'SELECT pg_net.http_post(
    url := ''http://localhost:54321/functions/v1/tax-os-batch-processor'',
    headers := jsonb_build_object(
      ''Authorization'', ''Bearer '' || current_setting(''app.jwt_secret''),
      ''Content-Type'', ''application/json''
    ),
    body := jsonb_build_object(
      ''job_type'', ''strategy_generation'',
      ''company_id'', company_id::text,
      ''tenant_id'', tenant_id::text
    )
  ) FROM (
    SELECT DISTINCT company_id, tenant_id FROM tax_os.company_tax_profiles
  ) sub'
);

-- ============================================================================
-- DAILY: Audit Risk Refresh (Pillar 6)
-- ============================================================================

SELECT cron.schedule(
  'tax_os_daily_audit_risk_refresh',
  '0 3 * * *', -- Daily at 3 AM
  'SELECT pg_net.http_post(
    url := ''http://localhost:54321/functions/v1/tax-os-batch-processor'',
    headers := jsonb_build_object(
      ''Authorization'', ''Bearer '' || current_setting(''app.jwt_secret''),
      ''Content-Type'', ''application/json''
    ),
    body := jsonb_build_object(
      ''job_type'', ''audit_risk_refresh'',
      ''company_id'', company_id::text
    )
  ) FROM (
    SELECT DISTINCT company_id FROM tax_os.company_tax_profiles
  ) sub'
);

-- ============================================================================
-- WEEKLY: Pattern Learning & Benchmarking (Pillar 2)
-- ============================================================================

SELECT cron.schedule(
  'tax_os_weekly_pattern_learning',
  '0 1 * * 1', -- Mondays at 1 AM
  'SELECT pg_net.http_post(
    url := ''http://localhost:54321/functions/v1/tax-os-batch-processor'',
    headers := jsonb_build_object(
      ''Authorization'', ''Bearer '' || current_setting(''app.jwt_secret''),
      ''Content-Type'', ''application/json''
    ),
    body := jsonb_build_object(
      ''job_type'', ''pattern_learning''
    )
  )'
);

SELECT cron.schedule(
  'tax_os_weekly_benchmark_update',
  '0 1 * * 2', -- Tuesdays at 1 AM
  'SELECT pg_net.http_post(
    url := ''http://localhost:54321/functions/v1/tax-os-batch-processor'',
    headers := jsonb_build_object(
      ''Authorization'', ''Bearer '' || current_setting(''app.jwt_secret''),
      ''Content-Type'', ''application/json''
    ),
    body := jsonb_build_object(
      ''job_type'', ''benchmark_update''
    )
  )'
);

-- ============================================================================
-- FORECAST REFRESH (Every 5 days)
-- ============================================================================

SELECT cron.schedule(
  'tax_os_forecast_refresh',
  '0 4 1,6,11,16,21,26,31 * *', -- Every 5 days at 4 AM
  'SELECT pg_net.http_post(
    url := ''http://localhost:54321/functions/v1/tax-os-batch-processor'',
    headers := jsonb_build_object(
      ''Authorization'', ''Bearer '' || current_setting(''app.jwt_secret''),
      ''Content-Type'', ''application/json''
    ),
    body := jsonb_build_object(
      ''job_type'', ''forecast_refresh'',
      ''company_id'', company_id::text,
      ''tenant_id'', tenant_id::text
    )
  ) FROM (
    SELECT DISTINCT company_id, tenant_id FROM tax_os.company_tax_profiles
  ) sub'
);

-- ============================================================================
-- FILING AUTOMATION TRIGGERS
-- ============================================================================

-- Auto-prepare filings 14 days before due date
CREATE OR REPLACE FUNCTION tax_os.auto_prepare_filings()
RETURNS void AS $$
DECLARE
  v_filing RECORD;
BEGIN
  FOR v_filing IN
    SELECT * FROM tax_os.tax_filing_schedule
    WHERE filing_due_date = CURRENT_DATE + INTERVAL '14 days'
      AND auto_prepare = true
      AND status NOT IN ('ready_to_file', 'filed', 'paid')
  LOOP
    -- Trigger filing preparation
    INSERT INTO tax_os.batch_job_runs (job_type, status, scope_type, scope_id)
    VALUES ('filing_preparation', 'pending', 'filing', v_filing.id);
  END LOOP;
END;
$$ LANGUAGE plpgsql;

SELECT cron.schedule(
  'tax_os_auto_prepare_filings',
  '0 5 * * *', -- Daily at 5 AM
  'SELECT tax_os.auto_prepare_filings()'
);

-- ============================================================================
-- DATA QUALITY CHECKS
-- ============================================================================

-- Verify audit documentation completeness
CREATE OR REPLACE FUNCTION tax_os.verify_documentation_completeness()
RETURNS void AS $$
BEGIN
  -- Flag transactions missing documentation
  UPDATE tax_os.transaction_tax_analysis
  SET flags = jsonb_set(
    COALESCE(flags, '{}'::jsonb),
    '{documentation_warning}',
    '"Missing audit documentation"'
  )
  WHERE audit_documentation IS NULL
    AND created_at < CURRENT_DATE - INTERVAL '7 days'
    AND transaction_type IN ('purchase_order', 'investment', 'contract');
END;
$$ LANGUAGE plpgsql;

SELECT cron.schedule(
  'tax_os_verify_documentation',
  '0 6 * * *', -- Daily at 6 AM
  'SELECT tax_os.verify_documentation_completeness()'
);

-- ============================================================================
-- LOGGING
-- ============================================================================

CREATE TABLE IF NOT EXISTS tax_os.batch_job_logs (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  job_name TEXT,
  scheduled_time TIMESTAMP,
  execution_start TIMESTAMP,
  execution_end TIMESTAMP,
  status TEXT,
  details JSONB,
  created_at TIMESTAMP DEFAULT now()
);

-- Log cron jobs
CREATE OR REPLACE FUNCTION tax_os.log_batch_execution()
RETURNS void AS $$
BEGIN
  INSERT INTO tax_os.batch_job_logs (job_name, scheduled_time, status)
  VALUES (current_setting('cron.job_name'), now(), 'started');
END;
$$ LANGUAGE plpgsql;

COMMENT ON TABLE tax_os.batch_job_logs IS 'Audit trail for autonomous batch job executions';
