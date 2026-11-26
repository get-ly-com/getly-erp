import { query } from './db';
import { createLogger } from './logger';
import Joi from 'joi';

const logger = createLogger('metrics-collection');

export interface MetricsPayload {
  saas_id: string;
  industry_code: string;
  country_code: string;
  metric_date?: string;

  // Revenue metrics
  revenue_daily?: number;
  revenue_monthly?: number;
  revenue_annual?: number;

  // Customer metrics
  active_users?: number;
  new_users_daily?: number;
  churn_rate?: number;

  // Performance metrics
  avg_response_time_ms?: number;
  error_rate?: number;
  uptime_percent?: number;

  // Product metrics
  feature_adoption_rate?: number;
  nps_score?: number;
  conversion_rate?: number;

  // Operational metrics
  support_ticket_volume?: number;
  avg_resolution_time_hours?: number;
}

const metricsSchema = Joi.object({
  saas_id: Joi.string().required().max(255),
  industry_code: Joi.string().required().max(10),
  country_code: Joi.string().required().length(2).uppercase(),
  metric_date: Joi.string().isoDate().optional(),

  revenue_daily: Joi.number().min(0).optional(),
  revenue_monthly: Joi.number().min(0).optional(),
  revenue_annual: Joi.number().min(0).optional(),

  active_users: Joi.number().integer().min(0).optional(),
  new_users_daily: Joi.number().integer().min(0).optional(),
  churn_rate: Joi.number().min(0).max(100).optional(),

  avg_response_time_ms: Joi.number().min(0).optional(),
  error_rate: Joi.number().min(0).max(100).optional(),
  uptime_percent: Joi.number().min(0).max(100).optional(),

  feature_adoption_rate: Joi.number().min(0).max(100).optional(),
  nps_score: Joi.number().min(-100).max(100).optional(),
  conversion_rate: Joi.number().min(0).max(100).optional(),

  support_ticket_volume: Joi.number().integer().min(0).optional(),
  avg_resolution_time_hours: Joi.number().min(0).optional()
});

export async function validateMetrics(payload: any): Promise<{ valid: boolean; error?: string; data?: MetricsPayload }> {
  try {
    const { error, value } = metricsSchema.validate(payload, { stripUnknown: true });

    if (error) {
      return { valid: false, error: error.message };
    }

    return { valid: true, data: value };
  } catch (err: any) {
    return { valid: false, error: err.message };
  }
}

export async function storeMetrics(tenantId: string, payload: MetricsPayload): Promise<{ id: string; inserted: boolean }> {
  try {
    const metricDate = payload.metric_date || new Date().toISOString().split('T')[0];

    // Check if record exists
    const existing = await query(
      `SELECT id FROM benchmarks_daily
       WHERE tenant_id = $1 AND saas_id = $2 AND industry_code = $3 AND country_code = $4 AND metric_date = $5`,
      [tenantId, payload.saas_id, payload.industry_code, payload.country_code, metricDate]
    );

    let id: string;
    let inserted = false;

    if (existing.length > 0) {
      // Update existing record
      id = existing[0].id;
      await query(
        `UPDATE benchmarks_daily SET
         revenue_daily = COALESCE($6, revenue_daily),
         revenue_monthly = COALESCE($7, revenue_monthly),
         revenue_annual = COALESCE($8, revenue_annual),
         active_users = COALESCE($9, active_users),
         new_users_daily = COALESCE($10, new_users_daily),
         churn_rate = COALESCE($11, churn_rate),
         avg_response_time_ms = COALESCE($12, avg_response_time_ms),
         error_rate = COALESCE($13, error_rate),
         uptime_percent = COALESCE($14, uptime_percent),
         feature_adoption_rate = COALESCE($15, feature_adoption_rate),
         nps_score = COALESCE($16, nps_score),
         conversion_rate = COALESCE($17, conversion_rate),
         support_ticket_volume = COALESCE($18, support_ticket_volume),
         avg_resolution_time_hours = COALESCE($19, avg_resolution_time_hours),
         updated_at = NOW()
         WHERE id = $1`,
        [
          id,
          tenantId,
          payload.saas_id,
          payload.industry_code,
          payload.country_code,
          payload.revenue_daily,
          payload.revenue_monthly,
          payload.revenue_annual,
          payload.active_users,
          payload.new_users_daily,
          payload.churn_rate,
          payload.avg_response_time_ms,
          payload.error_rate,
          payload.uptime_percent,
          payload.feature_adoption_rate,
          payload.nps_score,
          payload.conversion_rate,
          payload.support_ticket_volume,
          payload.avg_resolution_time_hours
        ]
      );
    } else {
      // Insert new record
      const result = await query(
        `INSERT INTO benchmarks_daily
         (tenant_id, saas_id, industry_code, country_code, metric_date, revenue_daily, revenue_monthly, revenue_annual,
          active_users, new_users_daily, churn_rate, avg_response_time_ms, error_rate, uptime_percent,
          feature_adoption_rate, nps_score, conversion_rate, support_ticket_volume, avg_resolution_time_hours)
         VALUES ($1, $2, $3, $4, $5, $6, $7, $8, $9, $10, $11, $12, $13, $14, $15, $16, $17, $18, $19)
         RETURNING id`,
        [
          tenantId,
          payload.saas_id,
          payload.industry_code,
          payload.country_code,
          metricDate,
          payload.revenue_daily,
          payload.revenue_monthly,
          payload.revenue_annual,
          payload.active_users,
          payload.new_users_daily,
          payload.churn_rate,
          payload.avg_response_time_ms,
          payload.error_rate,
          payload.uptime_percent,
          payload.feature_adoption_rate,
          payload.nps_score,
          payload.conversion_rate,
          payload.support_ticket_volume,
          payload.avg_resolution_time_hours
        ]
      );

      id = result[0].id;
      inserted = true;
    }

    logger.info(`Metrics stored for ${payload.saas_id} in ${payload.industry_code}/${payload.country_code}`, { id, inserted });

    return { id, inserted };
  } catch (error) {
    logger.error('Failed to store metrics', error);
    throw error;
  }
}

export async function anonymizeMetrics(metrics: any): Promise<any> {
  // Anonymize sensitive information
  const anonymized = { ...metrics };

  // Keep only aggregated stats, not individual saas data
  delete anonymized.tenant_id;
  delete anonymized.saas_id;

  return anonymized;
}

export async function getMetricsForIndustry(industryCode: string, countryCode: string, days: number = 30): Promise<any[]> {
  const startDate = new Date();
  startDate.setDate(startDate.getDate() - days);

  const metrics = await query(
    `SELECT
       metric_date,
       COUNT(DISTINCT saas_id) as saas_count,
       AVG(revenue_monthly) as avg_revenue,
       AVG(active_users) as avg_users,
       AVG(churn_rate) as avg_churn,
       AVG(nps_score) as avg_nps,
       AVG(conversion_rate) as avg_conversion,
       MAX(revenue_monthly) as max_revenue,
       MIN(revenue_monthly) as min_revenue,
       MAX(active_users) as max_users,
       MIN(active_users) as min_users
     FROM benchmarks_daily
     WHERE industry_code = $1 AND country_code = $2 AND metric_date >= $3
     GROUP BY metric_date
     ORDER BY metric_date DESC`,
    [industryCode, countryCode, startDate.toISOString().split('T')[0]]
  );

  return metrics;
}
