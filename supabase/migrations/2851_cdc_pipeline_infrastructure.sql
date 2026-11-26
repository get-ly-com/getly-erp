-- Phase 3: Data Platform & Analytics - Sub-task 1
-- Migration 2851: CDC Pipeline Infrastructure (PostgreSQL → BigQuery)
-- Purpose: Set up infrastructure for <5min latency data sync to BigQuery

CREATE SCHEMA IF NOT EXISTS cdc;

-- CDC Configuration table: Track which tables are streaming to BigQuery
CREATE TABLE cdc.stream_config (
  id BIGSERIAL PRIMARY KEY,
  table_schema VARCHAR(100) NOT NULL,
  table_name VARCHAR(100) NOT NULL,
  bigquery_dataset VARCHAR(100) NOT NULL,
  bigquery_table VARCHAR(100) NOT NULL,

  -- Stream status
  status VARCHAR(20) DEFAULT 'paused', -- paused, streaming, error
  error_message TEXT,

  -- Latency tracking
  last_sync_at TIMESTAMP WITH TIME ZONE,
  last_sync_lag_seconds INT,
  avg_latency_seconds INT DEFAULT 0,

  -- Backfill status
  backfill_status VARCHAR(20) DEFAULT 'pending', -- pending, in_progress, completed
  backfill_started_at TIMESTAMP WITH TIME ZONE,
  backfill_completed_at TIMESTAMP WITH TIME ZONE,
  backfill_row_count INT DEFAULT 0,

  -- Configuration
  batch_size INT DEFAULT 1000,
  max_latency_target_seconds INT DEFAULT 300, -- 5 minutes
  created_at TIMESTAMP DEFAULT NOW(),
  updated_at TIMESTAMP DEFAULT NOW(),

  UNIQUE(table_schema, table_name),
  INDEX idx_status (status),
  INDEX idx_backfill_status (backfill_status)
);

-- CDC Event log: Track each sync event and latency
CREATE TABLE cdc.sync_events (
  id BIGSERIAL PRIMARY KEY,
  stream_config_id BIGINT NOT NULL REFERENCES cdc.stream_config(id) ON DELETE CASCADE,

  -- Event details
  event_type VARCHAR(50), -- insert, update, delete, backfill, batch
  rows_synced INT DEFAULT 0,

  -- Latency measurement
  source_timestamp TIMESTAMP WITH TIME ZONE,
  sync_started_at TIMESTAMP WITH TIME ZONE DEFAULT NOW(),
  sync_completed_at TIMESTAMP WITH TIME ZONE,
  latency_seconds INT GENERATED ALWAYS AS (
    EXTRACT(EPOCH FROM (sync_completed_at - source_timestamp))::INT
  ) STORED,

  -- Status
  status VARCHAR(20) DEFAULT 'pending', -- pending, in_progress, completed, failed
  error_message TEXT,

  -- Data quality
  hash_before VARCHAR(64), -- SHA-256 of source data
  hash_after VARCHAR(64), -- SHA-256 of BigQuery data
  validation_passed BOOLEAN,

  created_at TIMESTAMP DEFAULT NOW(),
  INDEX idx_stream_config (stream_config_id),
  INDEX idx_status (status),
  INDEX idx_latency (latency_seconds),
  INDEX idx_created_at (created_at DESC)
);

-- BigQuery sync state: Track offset/cursor for resumable syncs
CREATE TABLE cdc.bigquery_sync_state (
  id BIGSERIAL PRIMARY KEY,
  stream_config_id BIGINT NOT NULL REFERENCES cdc.stream_config(id) ON DELETE CASCADE,

  -- Resumable sync state
  last_processed_lsn VARCHAR(100), -- PostgreSQL WAL LSN
  last_processed_xid INT, -- Last transaction ID processed
  last_processed_at TIMESTAMP WITH TIME ZONE,

  -- BigQuery offset
  last_bigquery_insert_id VARCHAR(100), -- Last successfully inserted row ID in BigQuery
  bigquery_rows_synced BIGINT DEFAULT 0,

  -- Resumable checkpoint
  checkpoint_at TIMESTAMP WITH TIME ZONE,

  created_at TIMESTAMP DEFAULT NOW(),
  updated_at TIMESTAMP DEFAULT NOW(),

  UNIQUE(stream_config_id),
  INDEX idx_stream_config (stream_config_id)
);

-- Fact tables: Dimension-ready tables for analytics
CREATE SCHEMA IF NOT EXISTS analytics_staging;

-- Fact: Journal Entries (GL posting)
CREATE TABLE analytics_staging.fact_journal_entries (
  id BIGSERIAL PRIMARY KEY,

  -- Keys
  tenant_id UUID NOT NULL,
  company_id UUID NOT NULL,
  journal_entry_id UUID NOT NULL,

  -- Dimensions
  account_id UUID,
  account_number VARCHAR(20),
  debit_or_credit VARCHAR(10), -- DEBIT, CREDIT

  -- Measures
  amount NUMERIC(15,2),
  quantity NUMERIC(15,4),

  -- Time
  posting_date DATE,
  transaction_date DATE,
  created_at TIMESTAMP WITH TIME ZONE,

  -- Metadata
  entry_type VARCHAR(50), -- invoice, expense, transfer, adjustment
  source_document VARCHAR(50),
  status VARCHAR(20),

  INDEX idx_tenant_company (tenant_id, company_id),
  INDEX idx_posting_date (posting_date DESC),
  INDEX idx_account (account_id)
);

-- Fact: Invoices (AR)
CREATE TABLE analytics_staging.fact_invoices (
  id BIGSERIAL PRIMARY KEY,

  -- Keys
  tenant_id UUID NOT NULL,
  company_id UUID NOT NULL,
  invoice_id UUID NOT NULL,
  customer_id UUID,

  -- Measures
  invoice_amount NUMERIC(15,2),
  tax_amount NUMERIC(15,2),
  discount_amount NUMERIC(15,2),
  net_amount NUMERIC(15,2),
  paid_amount NUMERIC(15,2),
  outstanding_amount NUMERIC(15,2),

  -- Time
  invoice_date DATE,
  due_date DATE,
  paid_date DATE,
  posted_date DATE,
  created_at TIMESTAMP WITH TIME ZONE,

  -- Status
  status VARCHAR(20), -- draft, posted, partial_paid, paid, overdue, cancelled

  INDEX idx_tenant_company (tenant_id, company_id),
  INDEX idx_invoice_date (invoice_date DESC),
  INDEX idx_status (status),
  INDEX idx_customer (customer_id)
);

-- Fact: Payroll Runs
CREATE TABLE analytics_staging.fact_payroll_runs (
  id BIGSERIAL PRIMARY KEY,

  -- Keys
  tenant_id UUID NOT NULL,
  company_id UUID NOT NULL,
  payroll_run_id UUID NOT NULL,
  employee_id UUID,

  -- Measures
  gross_salary NUMERIC(15,2),
  taxable_income NUMERIC(15,2),
  income_tax NUMERIC(15,2),
  social_security NUMERIC(15,2),
  other_deductions NUMERIC(15,2),
  net_salary NUMERIC(15,2),

  -- Time
  payroll_period_start DATE,
  payroll_period_end DATE,
  payment_date DATE,
  posted_date DATE,
  created_at TIMESTAMP WITH TIME ZONE,

  -- Status
  status VARCHAR(20), -- draft, approved, processed, paid

  INDEX idx_tenant_company (tenant_id, company_id),
  INDEX idx_payment_date (payment_date DESC),
  INDEX idx_status (status),
  INDEX idx_employee (employee_id)
);

-- Fact: Customers
CREATE TABLE analytics_staging.fact_customers (
  id BIGSERIAL PRIMARY KEY,

  -- Keys
  tenant_id UUID NOT NULL,
  company_id UUID NOT NULL,
  customer_id UUID NOT NULL,

  -- Measures
  total_sales NUMERIC(15,2),
  total_payments NUMERIC(15,2),
  outstanding_balance NUMERIC(15,2),
  invoice_count INT,
  avg_days_to_pay INT,

  -- Time
  first_transaction_date DATE,
  last_transaction_date DATE,
  created_at TIMESTAMP WITH TIME ZONE,
  updated_at TIMESTAMP WITH TIME ZONE,

  -- Status
  status VARCHAR(20), -- active, inactive, suspended

  INDEX idx_tenant_company (tenant_id, company_id),
  INDEX idx_last_transaction (last_transaction_date DESC)
);

-- Dimension tables
CREATE SCHEMA IF NOT EXISTS analytics_dimensions;

-- Dimension: Accounts (Chart of Accounts)
CREATE TABLE analytics_dimensions.dim_accounts (
  id BIGSERIAL PRIMARY KEY,

  -- Keys
  tenant_id UUID NOT NULL,
  company_id UUID NOT NULL,
  account_id UUID NOT NULL,

  -- Account details
  account_number VARCHAR(20),
  account_name VARCHAR(255),
  account_type VARCHAR(50), -- asset, liability, equity, revenue, expense
  account_subtype VARCHAR(50),

  -- Classification
  is_header BOOLEAN DEFAULT FALSE,
  parent_account_id UUID,
  is_active BOOLEAN DEFAULT TRUE,

  -- Time
  created_at TIMESTAMP WITH TIME ZONE,
  updated_at TIMESTAMP WITH TIME ZONE,

  UNIQUE(tenant_id, company_id, account_number),
  INDEX idx_tenant_company (tenant_id, company_id),
  INDEX idx_account_type (account_type)
);

-- Dimension: Employees
CREATE TABLE analytics_dimensions.dim_employees (
  id BIGSERIAL PRIMARY KEY,

  -- Keys
  tenant_id UUID NOT NULL,
  company_id UUID NOT NULL,
  employee_id UUID NOT NULL,

  -- Employee details
  employee_number VARCHAR(20),
  first_name VARCHAR(100),
  last_name VARCHAR(100),

  -- Employment
  department VARCHAR(100),
  job_title VARCHAR(100),
  employment_status VARCHAR(20), -- active, inactive, on_leave, terminated

  -- Time
  hire_date DATE,
  termination_date DATE,
  created_at TIMESTAMP WITH TIME ZONE,
  updated_at TIMESTAMP WITH TIME ZONE,

  UNIQUE(tenant_id, company_id, employee_number),
  INDEX idx_tenant_company (tenant_id, company_id),
  INDEX idx_employment_status (employment_status)
);

-- Dimension: Customers
CREATE TABLE analytics_dimensions.dim_customers (
  id BIGSERIAL PRIMARY KEY,

  -- Keys
  tenant_id UUID NOT NULL,
  company_id UUID NOT NULL,
  customer_id UUID NOT NULL,

  -- Customer details
  customer_number VARCHAR(20),
  customer_name VARCHAR(255),

  -- Classification
  customer_segment VARCHAR(50),
  country VARCHAR(2),
  industry VARCHAR(100),

  -- Status
  is_active BOOLEAN DEFAULT TRUE,

  -- Time
  created_at TIMESTAMP WITH TIME ZONE,
  updated_at TIMESTAMP WITH TIME ZONE,

  UNIQUE(tenant_id, company_id, customer_number),
  INDEX idx_tenant_company (tenant_id, company_id),
  INDEX idx_country (country)
);

-- Dimension: Time (pre-generated calendar)
CREATE TABLE analytics_dimensions.dim_time (
  id BIGSERIAL PRIMARY KEY,

  -- Date keys
  date_key INT NOT NULL UNIQUE, -- YYYYMMDD format
  full_date DATE NOT NULL UNIQUE,

  -- Hierarchies
  year INT,
  quarter INT,
  month INT,
  day INT,
  week INT,
  day_of_week INT,

  -- Flags
  is_weekend BOOLEAN,
  is_holiday BOOLEAN,

  created_at TIMESTAMP DEFAULT NOW()
);

-- CDC Trigger function: Log changes for streaming
CREATE OR REPLACE FUNCTION cdc.log_change()
RETURNS TRIGGER AS $$
BEGIN
  -- This will be called by triggers on monitored tables
  -- Change data is inserted into cdc_events table (created separately per table)
  RETURN NEW;
END;
$$ LANGUAGE plpgsql;

-- RPC: Initialize CDC for a table
CREATE OR REPLACE FUNCTION cdc.init_stream(
  p_table_schema VARCHAR,
  p_table_name VARCHAR,
  p_bigquery_dataset VARCHAR,
  p_bigquery_table VARCHAR
)
RETURNS TABLE(success BOOLEAN, message TEXT) AS $$
DECLARE
  v_stream_id BIGINT;
BEGIN
  -- Insert stream config
  INSERT INTO cdc.stream_config (
    table_schema, table_name, bigquery_dataset, bigquery_table
  )
  VALUES (p_table_schema, p_table_name, p_bigquery_dataset, p_bigquery_table)
  RETURNING id INTO v_stream_id;

  -- Initialize sync state
  INSERT INTO cdc.bigquery_sync_state (stream_config_id)
  VALUES (v_stream_id);

  RETURN QUERY SELECT true::BOOLEAN, 'CDC stream initialized for ' || p_table_schema || '.' || p_table_name;
EXCEPTION WHEN OTHERS THEN
  RETURN QUERY SELECT false::BOOLEAN, SQLERRM;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

-- RPC: Get CDC stream status
CREATE OR REPLACE FUNCTION cdc.get_stream_status(p_table_name VARCHAR)
RETURNS TABLE(
  table_name VARCHAR,
  status VARCHAR,
  last_sync_at TIMESTAMP WITH TIME ZONE,
  last_sync_lag_seconds INT,
  avg_latency_seconds INT,
  backfill_status VARCHAR,
  backfill_row_count INT
) AS $$
BEGIN
  RETURN QUERY
  SELECT
    sc.table_name::VARCHAR,
    sc.status::VARCHAR,
    sc.last_sync_at,
    sc.last_sync_lag_seconds,
    sc.avg_latency_seconds,
    sc.backfill_status::VARCHAR,
    sc.backfill_row_count
  FROM cdc.stream_config sc
  WHERE sc.table_name = p_table_name;
END;
$$ LANGUAGE plpgsql;

-- RPC: Record sync event
CREATE OR REPLACE FUNCTION cdc.record_sync_event(
  p_stream_config_id BIGINT,
  p_event_type VARCHAR,
  p_rows_synced INT,
  p_latency_seconds INT,
  p_status VARCHAR
)
RETURNS TABLE(success BOOLEAN, message TEXT) AS $$
BEGIN
  INSERT INTO cdc.sync_events (
    stream_config_id,
    event_type,
    rows_synced,
    source_timestamp,
    latency_seconds,
    status
  )
  VALUES (
    p_stream_config_id,
    p_event_type,
    p_rows_synced,
    NOW(),
    p_latency_seconds,
    p_status
  );

  -- Update stream config with latest latency
  UPDATE cdc.stream_config
  SET
    last_sync_at = NOW(),
    last_sync_lag_seconds = p_latency_seconds,
    avg_latency_seconds = COALESCE(
      (SELECT AVG(latency_seconds) FROM cdc.sync_events
       WHERE stream_config_id = p_stream_config_id
       AND latency_seconds IS NOT NULL
       AND created_at > NOW() - INTERVAL '1 hour'),
      0
    )::INT
  WHERE id = p_stream_config_id;

  RETURN QUERY SELECT true::BOOLEAN, 'Sync event recorded';
EXCEPTION WHEN OTHERS THEN
  RETURN QUERY SELECT false::BOOLEAN, SQLERRM;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

-- RPC: Get CDC latency metrics
CREATE OR REPLACE FUNCTION cdc.get_latency_metrics(p_hours INT DEFAULT 24)
RETURNS TABLE(
  stream_name VARCHAR,
  total_syncs INT,
  avg_latency_seconds NUMERIC,
  max_latency_seconds INT,
  min_latency_seconds INT,
  syncs_over_target INT,
  success_rate NUMERIC
) AS $$
BEGIN
  RETURN QUERY
  SELECT
    sc.table_name || '-' || sc.bigquery_table,
    COUNT(*)::INT as total_syncs,
    AVG(COALESCE(se.latency_seconds, 0))::NUMERIC as avg_latency_seconds,
    MAX(se.latency_seconds)::INT as max_latency_seconds,
    MIN(se.latency_seconds)::INT as min_latency_seconds,
    SUM(CASE WHEN se.latency_seconds > sc.max_latency_target_seconds THEN 1 ELSE 0 END)::INT as syncs_over_target,
    (SUM(CASE WHEN se.status = 'completed' THEN 1 ELSE 0 END)::NUMERIC / COUNT(*) * 100)::NUMERIC as success_rate
  FROM cdc.stream_config sc
  LEFT JOIN cdc.sync_events se ON sc.id = se.stream_config_id
    AND se.created_at > NOW() - INTERVAL '1' || p_hours || ' hours'
  GROUP BY sc.id, sc.table_name, sc.bigquery_table;
END;
$$ LANGUAGE plpgsql;

-- Grants for public access
GRANT USAGE ON SCHEMA cdc TO public;
GRANT SELECT ON cdc.stream_config TO public;
GRANT SELECT ON cdc.sync_events TO public;
GRANT SELECT ON cdc.bigquery_sync_state TO public;

GRANT EXECUTE ON FUNCTION cdc.init_stream TO authenticated;
GRANT EXECUTE ON FUNCTION cdc.get_stream_status TO authenticated;
GRANT EXECUTE ON FUNCTION cdc.record_sync_event TO authenticated;
GRANT EXECUTE ON FUNCTION cdc.get_latency_metrics TO authenticated;

-- Grants for analytics staging
GRANT USAGE ON SCHEMA analytics_staging TO public;
GRANT SELECT ON ALL TABLES IN SCHEMA analytics_staging TO public;

GRANT USAGE ON SCHEMA analytics_dimensions TO public;
GRANT SELECT ON ALL TABLES IN SCHEMA analytics_dimensions TO public;
