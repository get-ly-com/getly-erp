import express from 'express';
import { AuthRequest } from '../middleware/auth';
import { createLogger } from '../lib/logger';
import { query, queryOne } from '../lib/db';
import { computeTrends } from '../lib/aggregation';

const router = express.Router();
const logger = createLogger('performance-router');

/**
 * GET /api/v1/performance/snapshot/:saasId
 * Get current performance snapshot vs peers
 */
router.get('/snapshot/:saasId', async (req: AuthRequest, res: express.Response) => {
  try {
    if (!req.tenantId) {
      res.status(401).json({ error: 'Invalid API key' });
      return;
    }

    const { saasId } = req.params;

    // Get latest snapshot
    const snapshot = await queryOne(
      `SELECT * FROM saas_performance_snapshot
       WHERE tenant_id = $1 AND saas_id = $2
       ORDER BY snapshot_timestamp DESC LIMIT 1`,
      [req.tenantId, saasId]
    );

    if (!snapshot) {
      res.status(404).json({ error: 'No performance snapshot available' });
      return;
    }

    // Get peer stats for context
    const peerStats = await queryOne(
      `SELECT
        COUNT(DISTINCT saas_id) as peer_count,
        AVG(percentile_rank) as avg_percentile_rank,
        PERCENTILE_CONT(0.5) WITHIN GROUP (ORDER BY revenue_vs_peer_percent) as median_revenue_vs_peer_percent
       FROM saas_performance_snapshot
       WHERE industry_code = $1 AND country_code = $2 AND snapshot_timestamp >= NOW() - INTERVAL '1 day'`,
      [(snapshot as any).industry_code, (snapshot as any).country_code]
    );

    res.json({
      saas_id: saasId,
      snapshot: {
        timestamp: (snapshot as any).snapshot_timestamp,
        percentile_rank: (snapshot as any).percentile_rank,
        metrics: {
          revenue_vs_peer_percent: (snapshot as any).revenue_vs_peer_percent,
          users_vs_peer_percent: (snapshot as any).users_vs_peer_percent,
          churn_vs_peer_percent: (snapshot as any).churn_vs_peer_percent,
          nps_vs_peer_percent: (snapshot as any).nps_vs_peer_percent
        },
        peer_context: peerStats
      }
    });
  } catch (error) {
    logger.error('Failed to get performance snapshot', error);
    res.status(500).json({ error: 'Failed to get performance snapshot' });
  }
});

/**
 * GET /api/v1/performance/trends/:saasId
 * Get performance trends over time
 */
router.get('/trends/:saasId', async (req: AuthRequest, res: express.Response) => {
  try {
    if (!req.tenantId) {
      res.status(401).json({ error: 'Invalid API key' });
      return;
    }

    const { saasId } = req.params;
    const days = req.query.days ? parseInt(req.query.days as string) : 30;

    if (days < 7 || days > 365) {
      res.status(400).json({ error: 'Days must be between 7 and 365' });
      return;
    }

    // Get user's latest metrics to find industry
    const latestMetrics = await queryOne(
      `SELECT industry_code FROM benchmarks_daily
       WHERE tenant_id = $1 AND saas_id = $2
       ORDER BY metric_date DESC LIMIT 1`,
      [req.tenantId, saasId]
    );

    if (!latestMetrics) {
      res.status(404).json({ error: 'No metrics found for this SaaS' });
      return;
    }

    // Compute trends
    const trends = await computeTrends(req.tenantId, saasId, (latestMetrics as any).industry_code, days);

    // Get raw metric data for charting
    const startDate = new Date();
    startDate.setDate(startDate.getDate() - days);

    const timeSeriesData = await query(
      `SELECT
        metric_date,
        revenue_monthly,
        active_users,
        churn_rate,
        nps_score,
        conversion_rate,
        feature_adoption_rate
       FROM benchmarks_daily
       WHERE tenant_id = $1 AND saas_id = $2 AND metric_date >= $3
       ORDER BY metric_date ASC`,
      [req.tenantId, saasId, startDate.toISOString().split('T')[0]]
    );

    res.json({
      saas_id: saasId,
      period_days: days,
      trend_analysis: trends,
      time_series: timeSeriesData
    });
  } catch (error) {
    logger.error('Failed to get trends', error);
    res.status(500).json({ error: 'Failed to get trends' });
  }
});

/**
 * GET /api/v1/performance/anomalies/:saasId
 * Get detected anomalies
 */
router.get('/anomalies/:saasId', async (req: AuthRequest, res: express.Response) => {
  try {
    if (!req.tenantId) {
      res.status(401).json({ error: 'Invalid API key' });
      return;
    }

    const { saasId } = req.params;
    const days = req.query.days ? parseInt(req.query.days as string) : 7;
    const unacknowledgedOnly = req.query.unacknowledged === 'true';

    let whereClause = `WHERE tenant_id = $1 AND saas_id = $2 AND created_at >= NOW() - INTERVAL '${days} days'`;

    if (unacknowledgedOnly) {
      whereClause += ` AND acknowledged = FALSE`;
    }

    const anomalies = await query(
      `SELECT id, anomaly_type, metric_name, metric_value, expected_value, deviation_std_dev,
              severity_score, description, recommended_action, acknowledged, created_at
       FROM anomalies
       ${whereClause}
       ORDER BY created_at DESC`,
      [req.tenantId, saasId]
    );

    res.json({
      saas_id: saasId,
      period_days: days,
      count: anomalies.length,
      anomalies
    });
  } catch (error) {
    logger.error('Failed to get anomalies', error);
    res.status(500).json({ error: 'Failed to get anomalies' });
  }
});

/**
 * PUT /api/v1/performance/anomalies/:anomalyId/acknowledge
 * Acknowledge an anomaly
 */
router.put('/anomalies/:anomalyId/acknowledge', async (req: AuthRequest, res: express.Response) => {
  try {
    if (!req.tenantId) {
      res.status(401).json({ error: 'Invalid API key' });
      return;
    }

    const { anomalyId } = req.params;

    // Check authorization
    const anomaly = await queryOne(
      `SELECT tenant_id FROM anomalies WHERE id = $1`,
      [anomalyId]
    );

    if (!anomaly) {
      res.status(404).json({ error: 'Anomaly not found' });
      return;
    }

    if ((anomaly as any).tenant_id !== req.tenantId) {
      res.status(403).json({ error: 'Unauthorized' });
      return;
    }

    await query(
      `UPDATE anomalies SET acknowledged = TRUE WHERE id = $1`,
      [anomalyId]
    );

    res.json({
      success: true,
      message: 'Anomaly acknowledged'
    });
  } catch (error) {
    logger.error('Failed to acknowledge anomaly', error);
    res.status(500).json({ error: 'Failed to acknowledge anomaly' });
  }
});

/**
 * GET /api/v1/performance/peer-comparison/:saasId
 * Compare your SaaS metrics to peer distribution
 */
router.get('/peer-comparison/:saasId', async (req: AuthRequest, res: express.Response) => {
  try {
    if (!req.tenantId) {
      res.status(401).json({ error: 'Invalid API key' });
      return;
    }

    const { saasId } = req.params;

    // Get user's latest metrics
    const yourMetrics = await queryOne(
      `SELECT * FROM benchmarks_daily
       WHERE tenant_id = $1 AND saas_id = $2
       ORDER BY metric_date DESC LIMIT 1`,
      [req.tenantId, saasId]
    );

    if (!yourMetrics) {
      res.status(404).json({ error: 'No metrics found for this SaaS' });
      return;
    }

    // Get peer distribution
    const peerMetrics = await query(
      `SELECT
        'revenue_monthly' as metric,
        MIN(revenue_monthly) as min_value,
        PERCENTILE_CONT(0.25) WITHIN GROUP (ORDER BY revenue_monthly) as q1,
        PERCENTILE_CONT(0.5) WITHIN GROUP (ORDER BY revenue_monthly) as median,
        PERCENTILE_CONT(0.75) WITHIN GROUP (ORDER BY revenue_monthly) as q3,
        MAX(revenue_monthly) as max_value,
        AVG(revenue_monthly) as mean_value,
        STDDEV_POP(revenue_monthly) as std_dev,
        COUNT(*) as sample_size
       FROM benchmarks_daily
       WHERE industry_code = $1 AND country_code = $2 AND metric_date >= CURRENT_DATE - INTERVAL '7 days'
       UNION ALL
       SELECT
        'active_users',
        MIN(active_users),
        PERCENTILE_CONT(0.25) WITHIN GROUP (ORDER BY active_users),
        PERCENTILE_CONT(0.5) WITHIN GROUP (ORDER BY active_users),
        PERCENTILE_CONT(0.75) WITHIN GROUP (ORDER BY active_users),
        MAX(active_users),
        AVG(active_users),
        STDDEV_POP(active_users),
        COUNT(*)
       FROM benchmarks_daily
       WHERE industry_code = $1 AND country_code = $2 AND metric_date >= CURRENT_DATE - INTERVAL '7 days'
       UNION ALL
       SELECT
        'nps_score',
        MIN(nps_score),
        PERCENTILE_CONT(0.25) WITHIN GROUP (ORDER BY nps_score),
        PERCENTILE_CONT(0.5) WITHIN GROUP (ORDER BY nps_score),
        PERCENTILE_CONT(0.75) WITHIN GROUP (ORDER BY nps_score),
        MAX(nps_score),
        AVG(nps_score),
        STDDEV_POP(nps_score),
        COUNT(*)
       FROM benchmarks_daily
       WHERE industry_code = $1 AND country_code = $2 AND metric_date >= CURRENT_DATE - INTERVAL '7 days'`,
      [(yourMetrics as any).industry_code, (yourMetrics as any).country_code]
    );

    // Build comparison
    const comparison: any = {
      saas_id: saasId,
      industry_code: (yourMetrics as any).industry_code,
      country_code: (yourMetrics as any).country_code,
      metrics: {}
    };

    peerMetrics.forEach((m: any) => {
      let yourValue = (yourMetrics as any)[m.metric];

      comparison.metrics[m.metric] = {
        your_value: yourValue,
        peer_distribution: {
          min: m.min_value,
          q1: m.q1,
          median: m.median,
          q3: m.q3,
          max: m.max_value,
          mean: m.mean_value,
          std_dev: m.std_dev
        },
        rank: calculateRank(yourValue, m),
        percentile: calculatePercentile(yourValue, m)
      };
    });

    res.json(comparison);
  } catch (error) {
    logger.error('Failed to get peer comparison', error);
    res.status(500).json({ error: 'Failed to get peer comparison' });
  }
});

function calculateRank(value: number, distribution: any): string {
  if (value >= distribution.q3) return 'top 25%';
  if (value >= distribution.median) return 'top 50%';
  if (value >= distribution.q1) return 'bottom 50%';
  return 'bottom 25%';
}

function calculatePercentile(value: number, distribution: any): number {
  if (distribution.std_dev === 0) return 50;
  const zScore = (value - distribution.mean_value) / distribution.std_dev;
  return Math.round(50 + (zScore * 15.87));
}

export default router;
