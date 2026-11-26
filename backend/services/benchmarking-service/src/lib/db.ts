import { Pool } from 'pg';
import { createLogger } from './logger';

const logger = createLogger('db');

let pool: Pool | null = null;

export async function initializeDatabase(): Promise<Pool> {
  if (pool) return pool;

  pool = new Pool({
    connectionString: process.env.DATABASE_URL,
    max: 20,
    idleTimeoutMillis: 30000,
    connectionTimeoutMillis: 2000,
  });

  pool.on('error', (err) => {
    logger.error('Unexpected pool error', err);
  });

  // Test connection
  const client = await pool.connect();
  try {
    const result = await client.query('SELECT NOW()');
    logger.info('Database connected', { timestamp: result.rows[0].now });
  } finally {
    client.release();
  }

  // Create tables if not exist
  await createTablesIfNotExist();

  return pool;
}

export function getPool(): Pool {
  if (!pool) {
    throw new Error('Database pool not initialized');
  }
  return pool;
}

export async function query<T = any>(text: string, params?: any[]): Promise<T[]> {
  const p = getPool();
  const result = await p.query(text, params);
  return result.rows;
}

export async function queryOne<T = any>(text: string, params?: any[]): Promise<T | null> {
  const rows = await query<T>(text, params);
  return rows[0] || null;
}

async function createTablesIfNotExist(): Promise<void> {
  const p = getPool();
  const client = await p.connect();

  try {
    // benchmarks_daily - metrics submitted by SaaS instances
    await client.query(`
      CREATE TABLE IF NOT EXISTS benchmarks_daily (
        id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
        tenant_id UUID NOT NULL,
        saas_id VARCHAR(255) NOT NULL,
        industry_code VARCHAR(10) NOT NULL,
        country_code VARCHAR(2) NOT NULL,
        metric_date DATE NOT NULL,

        -- Revenue metrics
        revenue_daily NUMERIC,
        revenue_monthly NUMERIC,
        revenue_annual NUMERIC,

        -- Customer metrics
        active_users INT,
        new_users_daily INT,
        churn_rate NUMERIC,

        -- Performance metrics
        avg_response_time_ms INT,
        error_rate NUMERIC,
        uptime_percent NUMERIC,

        -- Product metrics
        feature_adoption_rate NUMERIC,
        nps_score NUMERIC,
        conversion_rate NUMERIC,

        -- Operational metrics
        support_ticket_volume INT,
        avg_resolution_time_hours INT,

        created_at TIMESTAMP DEFAULT NOW(),
        updated_at TIMESTAMP DEFAULT NOW(),

        UNIQUE(tenant_id, saas_id, industry_code, country_code, metric_date)
      );

      CREATE INDEX IF NOT EXISTS idx_benchmarks_industry_country
        ON benchmarks_daily(industry_code, country_code);
      CREATE INDEX IF NOT EXISTS idx_benchmarks_metric_date
        ON benchmarks_daily(metric_date);
    `);

    // aggregated_benchmarks - daily aggregated peer data
    await client.query(`
      CREATE TABLE IF NOT EXISTS aggregated_benchmarks (
        id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
        industry_code VARCHAR(10) NOT NULL,
        country_code VARCHAR(2) NOT NULL,
        metric_date DATE NOT NULL,

        -- Percentile data
        metric_name VARCHAR(100) NOT NULL,
        p10 NUMERIC,
        p25 NUMERIC,
        p50 NUMERIC,
        p75 NUMERIC,
        p90 NUMERIC,
        mean NUMERIC,
        std_dev NUMERIC,

        -- Meta
        sample_count INT,
        created_at TIMESTAMP DEFAULT NOW(),

        UNIQUE(industry_code, country_code, metric_date, metric_name)
      );

      CREATE INDEX IF NOT EXISTS idx_agg_benchmarks_lookup
        ON aggregated_benchmarks(industry_code, country_code, metric_date);
    `);

    // playbooks - peer-proven strategies
    await client.query(`
      CREATE TABLE IF NOT EXISTS playbooks (
        id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
        industry_code VARCHAR(10) NOT NULL,
        country_code VARCHAR(2) NOT NULL,

        title VARCHAR(255) NOT NULL,
        description TEXT,
        playbook_category VARCHAR(50), -- e.g., 'growth', 'retention', 'efficiency'

        -- Success criteria
        success_metric VARCHAR(100),
        success_threshold NUMERIC,
        confidence_score NUMERIC, -- 0-1

        -- Implementation details
        steps JSONB,
        resources_needed JSONB,
        estimated_time_hours INT,

        -- Success stats
        saas_count_using INT,
        success_rate NUMERIC,
        avg_improvement_percent NUMERIC,

        -- Engagement
        view_count INT DEFAULT 0,
        upvote_count INT DEFAULT 0,
        implementation_count INT DEFAULT 0,

        created_at TIMESTAMP DEFAULT NOW(),
        updated_at TIMESTAMP DEFAULT NOW(),

        UNIQUE(industry_code, country_code, title)
      );

      CREATE INDEX IF NOT EXISTS idx_playbooks_industry
        ON playbooks(industry_code, country_code);
      CREATE INDEX IF NOT EXISTS idx_playbooks_popularity
        ON playbooks(upvote_count DESC);
    `);

    // playbook_implementations - track who is using which playbook
    await client.query(`
      CREATE TABLE IF NOT EXISTS playbook_implementations (
        id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
        playbook_id UUID NOT NULL REFERENCES playbooks(id),
        tenant_id UUID NOT NULL,
        saas_id VARCHAR(255) NOT NULL,

        status VARCHAR(50), -- 'planning', 'executing', 'completed', 'paused'
        progress_percent INT,

        start_date DATE,
        end_date DATE,

        success BOOLEAN,
        improvement_percent NUMERIC,
        notes TEXT,

        created_at TIMESTAMP DEFAULT NOW(),
        updated_at TIMESTAMP DEFAULT NOW()
      );

      CREATE INDEX IF NOT EXISTS idx_playbook_impl_lookup
        ON playbook_implementations(playbook_id, tenant_id);
    `);

    // saas_performance_snapshot - real-time performance tracking
    await client.query(`
      CREATE TABLE IF NOT EXISTS saas_performance_snapshot (
        id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
        tenant_id UUID NOT NULL,
        saas_id VARCHAR(255) NOT NULL,
        industry_code VARCHAR(10) NOT NULL,
        country_code VARCHAR(2) NOT NULL,

        snapshot_timestamp TIMESTAMP NOT NULL,

        -- Peer ranking
        percentile_rank NUMERIC,

        -- Metrics vs peer average
        revenue_vs_peer_percent NUMERIC,
        users_vs_peer_percent NUMERIC,
        churn_vs_peer_percent NUMERIC,
        nps_vs_peer_percent NUMERIC,

        created_at TIMESTAMP DEFAULT NOW(),

        UNIQUE(tenant_id, saas_id, snapshot_timestamp)
      );

      CREATE INDEX IF NOT EXISTS idx_perf_snapshot_lookup
        ON saas_performance_snapshot(tenant_id, saas_id);
    `);

    // anomalies - detected unusual patterns
    await client.query(`
      CREATE TABLE IF NOT EXISTS anomalies (
        id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
        tenant_id UUID NOT NULL,
        saas_id VARCHAR(255) NOT NULL,
        industry_code VARCHAR(10) NOT NULL,

        anomaly_type VARCHAR(100), -- e.g., 'spike', 'drop', 'trend_reversal'
        metric_name VARCHAR(100),

        metric_value NUMERIC,
        expected_value NUMERIC,
        deviation_std_dev NUMERIC,
        severity_score NUMERIC, -- 0-1

        description TEXT,
        recommended_action TEXT,

        acknowledged BOOLEAN DEFAULT FALSE,
        created_at TIMESTAMP DEFAULT NOW()
      );

      CREATE INDEX IF NOT EXISTS idx_anomalies_saas
        ON anomalies(tenant_id, saas_id);
    `);

    logger.info('Database tables initialized');
  } finally {
    client.release();
  }
}
