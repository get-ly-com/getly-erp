import express from 'express';
import { AuthRequest } from '../middleware/auth';
import { createLogger } from '../lib/logger';
import { validateMetrics, storeMetrics, getMetricsForIndustry } from '../lib/metrics-collection';
import { aggregateDailyBenchmarks, detectAnomalies, calculatePerformanceSnapshot } from '../lib/aggregation';
import { query, queryOne } from '../lib/db';

const router = express.Router();
const logger = createLogger('benchmarks-router');

/**
 * POST /api/v1/benchmarks/submit
 * Submit daily metrics from SaaS instance
 */
router.post('/submit', async (req: AuthRequest, res: express.Response) => {
  try {
    if (!req.tenantId || !req.saasId) {
      res.status(401).json({ error: 'Invalid API key' });
      return;
    }

    const validation = await validateMetrics(req.body);

    if (!validation.valid) {
      res.status(400).json({ error: validation.error });
      return;
    }

    const result = await storeMetrics(req.tenantId, validation.data!);

    res.json({
      success: true,
      message: 'Metrics submitted successfully',
      data: result
    });

    // Trigger aggregation and anomaly detection asynchronously
    setImmediate(async () => {
      try {
        await aggregateDailyBenchmarks(validation.data!.industry_code, validation.data!.country_code, validation.data!.metric_date || new Date().toISOString().split('T')[0]);
        await detectAnomalies(req.tenantId!, req.saasId!, validation.data!.industry_code);
        await calculatePerformanceSnapshot(req.tenantId!, req.saasId!, validation.data!.industry_code, validation.data!.country_code);
      } catch (error) {
        logger.error('Background processing failed', error);
      }
    });
  } catch (error) {
    logger.error('Failed to submit metrics', error);
    res.status(500).json({ error: 'Failed to submit metrics' });
  }
});

/**
 * GET /api/v1/benchmarks/:industryCode/:countryCode
 * Get public aggregated benchmarks for a peer group
 */
router.get('/:industryCode/:countryCode', async (req: AuthRequest, res: express.Response) => {
  try {
    const { industryCode, countryCode } = req.params;
    const days = req.query.days ? parseInt(req.query.days as string) : 7;

    // Get latest aggregated benchmarks
    const benchmarks = await query(
      `SELECT metric_name, p10, p25, p50, p75, p90, mean, std_dev, sample_count, metric_date
       FROM aggregated_benchmarks
       WHERE industry_code = $1 AND country_code = $2 AND metric_date >= CURRENT_DATE - INTERVAL '${days} days'
       ORDER BY metric_date DESC, metric_name`,
      [industryCode, countryCode]
    );

    if (benchmarks.length === 0) {
      res.status(404).json({ error: 'No benchmarks found for this industry/country' });
      return;
    }

    // Group by date
    const grouped: any = {};
    benchmarks.forEach((b: any) => {
      if (!grouped[b.metric_date]) {
        grouped[b.metric_date] = { date: b.metric_date, metrics: {} };
      }
      grouped[b.metric_date].metrics[b.metric_name] = {
        p10: b.p10,
        p25: b.p25,
        p50: b.p50,
        p75: b.p75,
        p90: b.p90,
        mean: b.mean,
        std_dev: b.std_dev,
        sample_count: b.sample_count
      };
    });

    res.json({
      industry_code: industryCode,
      country_code: countryCode,
      period_days: days,
      data: Object.values(grouped)
    });
  } catch (error) {
    logger.error('Failed to get benchmarks', error);
    res.status(500).json({ error: 'Failed to get benchmarks' });
  }
});

/**
 * GET /api/v1/benchmarks/:industryCode/:countryCode/compare
 * Compare your SaaS metrics to peer group
 */
router.get('/:industryCode/:countryCode/compare', async (req: AuthRequest, res: express.Response) => {
  try {
    if (!req.tenantId || !req.saasId) {
      res.status(401).json({ error: 'Invalid API key' });
      return;
    }

    const { industryCode, countryCode } = req.params;

    // Get latest metrics for this SaaS
    const ownMetrics = await queryOne(
      `SELECT * FROM benchmarks_daily
       WHERE tenant_id = $1 AND saas_id = $2 AND industry_code = $3
       ORDER BY metric_date DESC LIMIT 1`,
      [req.tenantId, req.saasId, industryCode]
    );

    if (!ownMetrics) {
      res.status(404).json({ error: 'No metrics found for your SaaS' });
      return;
    }

    // Get peer benchmarks
    const benchmarks = await query(
      `SELECT metric_name, p10, p25, p50, p75, p90, mean, std_dev FROM aggregated_benchmarks
       WHERE industry_code = $1 AND country_code = $2 AND metric_date = CURRENT_DATE - INTERVAL '1 day'`,
      [industryCode, countryCode]
    );

    // Calculate comparisons
    const metricsToCompare = [
      'revenue_monthly',
      'active_users',
      'churn_rate',
      'nps_score',
      'conversion_rate',
      'feature_adoption_rate'
    ];

    const comparisons: any = {};

    metricsToCompare.forEach(metric => {
      const yourValue = (ownMetrics as any)[metric];
      const benchmark = benchmarks.find((b: any) => b.metric_name === metric);

      if (yourValue !== null && benchmark) {
        const percentileRank = calculatePercentileRank(yourValue, benchmark);
        const vsAverage = ((yourValue - benchmark.mean) / benchmark.mean) * 100;

        comparisons[metric] = {
          your_value: yourValue,
          peer_average: benchmark.mean,
          peer_p50: benchmark.p50,
          peer_p75: benchmark.p75,
          peer_p90: benchmark.p90,
          percentile_rank: percentileRank,
          vs_average_percent: vsAverage,
          position: vsAverage > 0 ? 'above' : 'below'
        };
      }
    });

    res.json({
      your_saas: req.saasId,
      industry_code: industryCode,
      country_code: countryCode,
      metric_date: (ownMetrics as any).metric_date,
      comparisons
    });
  } catch (error) {
    logger.error('Failed to compare metrics', error);
    res.status(500).json({ error: 'Failed to compare metrics' });
  }
});

/**
 * GET /api/v1/benchmarks/:industryCode/:countryCode/playbooks
 * Get peer-proven playbooks for improvement
 */
router.get('/:industryCode/:countryCode/playbooks', async (req: AuthRequest, res: express.Response) => {
  try {
    const { industryCode, countryCode } = req.params;
    const category = req.query.category as string;

    const categoryFilter = category ? ' AND playbook_category = $3' : '';
    const params = category ? [industryCode, countryCode, category] : [industryCode, countryCode];

    const playbooks = await query(
      `SELECT id, title, description, playbook_category as category, success_metric, success_threshold,
              confidence_score, success_rate, saas_count_using, view_count, upvote_count, implementation_count
       FROM playbooks
       WHERE industry_code = $1 AND country_code = $2 ${categoryFilter}
       ORDER BY success_rate DESC, upvote_count DESC
       LIMIT 20`,
      params
    );

    res.json({
      industry_code: industryCode,
      country_code: countryCode,
      count: playbooks.length,
      playbooks
    });
  } catch (error) {
    logger.error('Failed to get playbooks', error);
    res.status(500).json({ error: 'Failed to get playbooks' });
  }
});

function calculatePercentileRank(value: number, stats: any): number {
  if (stats.std_dev === 0) return 50;

  const zScore = (value - stats.mean) / stats.std_dev;

  // Approximate percentile from z-score
  // Using cumulative normal distribution approximation
  const percentile = 50 + (zScore * 15.87);

  return Math.max(0, Math.min(100, Math.round(percentile)));
}

export default router;
