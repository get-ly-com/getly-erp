import { query, queryOne } from './db';
import { createLogger } from './logger';
import { v4 as uuidv4 } from 'uuid';

const logger = createLogger('aggregation');

const METRICS = [
  'revenue_daily',
  'revenue_monthly',
  'active_users',
  'churn_rate',
  'avg_response_time_ms',
  'error_rate',
  'feature_adoption_rate',
  'nps_score',
  'conversion_rate',
  'support_ticket_volume'
];

interface BenchmarkData {
  metric_name: string;
  p10: number;
  p25: number;
  p50: number;
  p75: number;
  p90: number;
  mean: number;
  std_dev: number;
  sample_count: number;
}

export async function aggregateDailyBenchmarks(industryCode: string, countryCode: string, metricDate: string): Promise<void> {
  try {
    logger.info(`Aggregating benchmarks for ${industryCode}/${countryCode}/${metricDate}`);

    for (const metric of METRICS) {
      const data = await calculatePercentiles(industryCode, countryCode, metric, metricDate);

      if (data.sample_count > 0) {
        await saveAggregatedBenchmark(industryCode, countryCode, metric, metricDate, data);
      }
    }

    logger.info(`Aggregation completed for ${industryCode}/${countryCode}`);
  } catch (error) {
    logger.error(`Failed to aggregate benchmarks for ${industryCode}/${countryCode}`, error);
    throw error;
  }
}

async function calculatePercentiles(
  industryCode: string,
  countryCode: string,
  metric: string,
  metricDate: string
): Promise<BenchmarkData> {
  const values = await query<{ value: number }>(
    `SELECT ${metric} as value FROM benchmarks_daily
     WHERE industry_code = $1 AND country_code = $2 AND metric_date = $3 AND ${metric} IS NOT NULL
     ORDER BY ${metric} ASC`,
    [industryCode, countryCode, metricDate]
  );

  if (values.length === 0) {
    return {
      metric_name: metric,
      p10: 0,
      p25: 0,
      p50: 0,
      p75: 0,
      p90: 0,
      mean: 0,
      std_dev: 0,
      sample_count: 0
    };
  }

  const nums = values.map(v => v.value).filter(v => typeof v === 'number');

  const p10 = percentile(nums, 0.1);
  const p25 = percentile(nums, 0.25);
  const p50 = percentile(nums, 0.5);
  const p75 = percentile(nums, 0.75);
  const p90 = percentile(nums, 0.9);
  const mean = nums.reduce((a, b) => a + b, 0) / nums.length;
  const std_dev = calculateStdDev(nums, mean);

  return {
    metric_name: metric,
    p10,
    p25,
    p50,
    p75,
    p90,
    mean,
    std_dev,
    sample_count: nums.length
  };
}

function percentile(arr: number[], p: number): number {
  const sorted = arr.sort((a, b) => a - b);
  const index = p * (sorted.length - 1);
  const lower = Math.floor(index);
  const upper = Math.ceil(index);
  const weight = index % 1;

  if (lower === upper) {
    return sorted[lower];
  }

  return sorted[lower] * (1 - weight) + sorted[upper] * weight;
}

function calculateStdDev(arr: number[], mean: number): number {
  if (arr.length < 2) return 0;
  const variance = arr.reduce((sum, val) => sum + Math.pow(val - mean, 2), 0) / (arr.length - 1);
  return Math.sqrt(variance);
}

async function saveAggregatedBenchmark(
  industryCode: string,
  countryCode: string,
  metricName: string,
  metricDate: string,
  data: BenchmarkData
): Promise<void> {
  await query(
    `INSERT INTO aggregated_benchmarks
     (industry_code, country_code, metric_date, metric_name, p10, p25, p50, p75, p90, mean, std_dev, sample_count)
     VALUES ($1, $2, $3, $4, $5, $6, $7, $8, $9, $10, $11, $12)
     ON CONFLICT (industry_code, country_code, metric_date, metric_name)
     DO UPDATE SET p10=$5, p25=$6, p50=$7, p75=$8, p90=$9, mean=$10, std_dev=$11, sample_count=$12`,
    [industryCode, countryCode, metricDate, metricName, data.p10, data.p25, data.p50, data.p75, data.p90, data.mean, data.std_dev, data.sample_count]
  );
}

export async function detectAnomalies(tenantId: string, saasId: string, industryCode: string): Promise<void> {
  try {
    logger.info(`Detecting anomalies for ${saasId} in ${industryCode}`);

    const latestMetrics = await query(
      `SELECT * FROM benchmarks_daily
       WHERE tenant_id = $1 AND saas_id = $2 AND industry_code = $3
       ORDER BY metric_date DESC LIMIT 7`,
      [tenantId, saasId, industryCode]
    );

    if (latestMetrics.length < 2) return;

    for (const metric of METRICS) {
      const values = latestMetrics.map((m: any) => m[metric]).filter((v: any) => v !== null && v !== undefined);

      if (values.length < 2) continue;

      const latest = values[0];
      const previous = values.slice(1);
      const mean = previous.reduce((a: number, b: number) => a + b, 0) / previous.length;
      const std_dev = calculateStdDev(previous, mean);

      if (std_dev > 0) {
        const zScore = Math.abs((latest - mean) / std_dev);

        // Flag if z-score > 2.5 (99.4% confidence)
        if (zScore > 2.5) {
          const severity = Math.min(1, zScore / 5);
          const change = ((latest - mean) / mean) * 100;

          await query(
            `INSERT INTO anomalies
             (tenant_id, saas_id, industry_code, anomaly_type, metric_name, metric_value, expected_value, deviation_std_dev, severity_score, description, recommended_action)
             VALUES ($1, $2, $3, $4, $5, $6, $7, $8, $9, $10, $11)`,
            [
              tenantId,
              saasId,
              industryCode,
              change > 0 ? 'spike' : 'drop',
              metric,
              latest,
              mean,
              zScore,
              severity,
              `${metric} changed by ${Math.abs(change).toFixed(1)}% (z-score: ${zScore.toFixed(2)})`,
              `Review ${metric} trend and investigate root cause`
            ]
          );
        }
      }
    }

    logger.info(`Anomaly detection completed for ${saasId}`);
  } catch (error) {
    logger.error(`Failed to detect anomalies for ${saasId}`, error);
  }
}

export async function calculatePerformanceSnapshot(tenantId: string, saasId: string, industryCode: string, countryCode: string): Promise<any> {
  try {
    const latestMetrics = await queryOne(
      `SELECT * FROM benchmarks_daily
       WHERE tenant_id = $1 AND saas_id = $2 AND industry_code = $3
       ORDER BY metric_date DESC LIMIT 1`,
      [tenantId, saasId, industryCode]
    );

    if (!latestMetrics) return null;

    const benchmarks = await query(
      `SELECT * FROM aggregated_benchmarks
       WHERE industry_code = $1 AND country_code = $2 AND metric_date >= CURRENT_DATE - INTERVAL '1 day'`,
      [industryCode, countryCode]
    );

    const snapshot: any = {
      tenantId,
      saasId,
      snapshotTimestamp: new Date().toISOString(),
      metrics: {}
    };

    // Calculate percentile rank for revenue
    const revenueStats = benchmarks.find((b: any) => b.metric_name === 'revenue_monthly');
    if (revenueStats && latestMetrics.revenue_monthly) {
      const percentileRank = calculatePercentileRank(latestMetrics.revenue_monthly, revenueStats);
      snapshot.revenuePercentileRank = percentileRank;
      snapshot.metrics.revenue_vs_peer_percent = ((latestMetrics.revenue_monthly - revenueStats.mean) / revenueStats.mean) * 100;
    }

    // Calculate for active users
    const usersStats = benchmarks.find((b: any) => b.metric_name === 'active_users');
    if (usersStats && latestMetrics.active_users) {
      snapshot.usersPercentileRank = calculatePercentileRank(latestMetrics.active_users, usersStats);
      snapshot.metrics.users_vs_peer_percent = ((latestMetrics.active_users - usersStats.mean) / usersStats.mean) * 100;
    }

    // Calculate for churn
    const churnStats = benchmarks.find((b: any) => b.metric_name === 'churn_rate');
    if (churnStats && latestMetrics.churn_rate !== null) {
      snapshot.churnPercentileRank = calculatePercentileRank(latestMetrics.churn_rate, churnStats, true); // lower is better
      snapshot.metrics.churn_vs_peer_percent = ((latestMetrics.churn_rate - churnStats.mean) / churnStats.mean) * 100;
    }

    // Calculate for NPS
    const npsStats = benchmarks.find((b: any) => b.metric_name === 'nps_score');
    if (npsStats && latestMetrics.nps_score !== null) {
      snapshot.npsPercentileRank = calculatePercentileRank(latestMetrics.nps_score, npsStats);
      snapshot.metrics.nps_vs_peer_percent = ((latestMetrics.nps_score - npsStats.mean) / npsStats.mean) * 100;
    }

    // Save snapshot
    await query(
      `INSERT INTO saas_performance_snapshot
       (tenant_id, saas_id, industry_code, country_code, snapshot_timestamp, percentile_rank, revenue_vs_peer_percent, users_vs_peer_percent, churn_vs_peer_percent, nps_vs_peer_percent)
       VALUES ($1, $2, $3, $4, $5, $6, $7, $8, $9, $10)`,
      [
        tenantId,
        saasId,
        industryCode,
        countryCode,
        snapshot.snapshotTimestamp,
        snapshot.revenuePercentileRank || 50,
        snapshot.metrics.revenue_vs_peer_percent || 0,
        snapshot.metrics.users_vs_peer_percent || 0,
        snapshot.metrics.churn_vs_peer_percent || 0,
        snapshot.metrics.nps_vs_peer_percent || 0
      ]
    );

    return snapshot;
  } catch (error) {
    logger.error(`Failed to calculate performance snapshot for ${saasId}`, error);
    throw error;
  }
}

function calculatePercentileRank(value: number, stats: any, inverted: boolean = false): number {
  // Simple estimation: how many standard deviations from mean
  const stdDeviations = (value - stats.mean) / stats.std_dev;

  // Convert to percentile (using normal distribution approximation)
  let percentile = 50 + (stdDeviations * 15); // ~15% per std dev

  if (inverted) {
    percentile = 100 - percentile; // For metrics where lower is better
  }

  return Math.max(0, Math.min(100, percentile));
}

export async function computeTrends(tenantId: string, saasId: string, industryCode: string, days: number = 30): Promise<any> {
  const startDate = new Date();
  startDate.setDate(startDate.getDate() - days);

  const metrics = await query(
    `SELECT metric_date, revenue_monthly, active_users, churn_rate, nps_score, conversion_rate
     FROM benchmarks_daily
     WHERE tenant_id = $1 AND saas_id = $2 AND industry_code = $3 AND metric_date >= $4
     ORDER BY metric_date ASC`,
    [tenantId, saasId, industryCode, startDate.toISOString().split('T')[0]]
  );

  const trends: any = {
    period_days: days,
    data_points: metrics.length,
    metrics: {}
  };

  const metricNames = ['revenue_monthly', 'active_users', 'churn_rate', 'nps_score', 'conversion_rate'];

  for (const metricName of metricNames) {
    const values = metrics.map((m: any) => m[metricName]).filter((v: any) => v !== null && v !== undefined);

    if (values.length > 1) {
      const firstValue = values[0];
      const lastValue = values[values.length - 1];
      const changePercent = ((lastValue - firstValue) / firstValue) * 100;

      const mean = values.reduce((a: number, b: number) => a + b, 0) / values.length;
      const trend = lastValue > mean ? 'up' : 'down';

      trends.metrics[metricName] = {
        first_value: firstValue,
        last_value: lastValue,
        change_percent: changePercent,
        trend,
        mean,
        min: Math.min(...values),
        max: Math.max(...values)
      };
    }
  }

  return trends;
}
