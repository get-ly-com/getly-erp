// Revenue forecast routes: blends contracted/deferred revenue, the recent revenue run-rate, and
// aging-weighted open AR into one monthly forecast. The maths lives in ./revenue-forecast-calc.js;
// this file only loads the AR-specific data (schedules, invoices, credit scores) and talks to the
// database. See the gap note at the top of supabase/migrations/6343_revenue_forecast.sql for how
// this differs from inventory demand forecasting and from accounting.rolling_forecasts (GL budget).
const { MAX_HORIZON, buildRevenueForecast } = require('./revenue-forecast-calc');

const MAX_NAME = 120;
const DATE = /^\d{4}-\d{2}-\d{2}$/;
const LOOKBACK_MONTHS = 36;
const SCHEDULE_LOOKAHEAD_MONTHS = 60;

const toMonth = (date) => (date ? String(date).slice(0, 7) : null);
const toDate = (month) => (month ? `${month}-01` : null);
const addMonths = (month, count) => {
  const [y, m] = month.split('-').map(Number);
  const index = y * 12 + (m - 1) + count;
  return `${Math.floor(index / 12)}-${String((index % 12) + 1).padStart(2, '0')}`;
};
const lastDay = (month) => {
  const [y, m] = month.split('-').map(Number);
  return `${month}-${String(new Date(Date.UTC(y, m, 0)).getUTCDate()).padStart(2, '0')}`;
};
const round2 = (value) => Math.round(Number(value || 0) * 100) / 100;

module.exports = function registerRevenueForecast(app, { sendError, UUID }) {
  const accounting = (req) => req.db.schema('accounting');
  const badRequest = (message) => Object.assign(new Error(message), { status: 400 });
  const notFound = (message) => Object.assign(new Error(message), { status: 404 });

  // ---- Input parsing ---------------------------------------------------------------------------

  const parseId = (value, label) => {
    if (!UUID.test(String(value || ''))) throw badRequest(`Invalid ${label}`);
    return value;
  };
  const parseText = (value, label, max = MAX_NAME) => {
    if (typeof value !== 'string' || !value.trim() || value.trim().length > max) throw badRequest(`${label} is required (up to ${max} characters)`);
    return value.trim();
  };
  const parseDate = (value, label) => {
    if (typeof value !== 'string' || !DATE.test(value)) throw badRequest(`${label} must be YYYY-MM-DD`);
    return value;
  };
  const parseNumber = (value, label, min, max, { optional = false, integer = false } = {}) => {
    if (optional && (value === undefined || value === null || value === '')) return null;
    const number = Number(value);
    if (!Number.isFinite(number) || number < min || number > max || (integer && !Number.isInteger(number))) {
      throw badRequest(`${label} must be ${integer ? 'a whole number' : 'a number'} from ${min} to ${max}`);
    }
    return number;
  };
  const parseBool = (value) => value === true || value === 'true';

  const parseSettings = (body, partial) => {
    const out = {};
    const given = (key) => body[key] !== undefined;
    if (!partial || given('name')) out.name = parseText(body.name, 'Name');
    if (!partial || given('as_of')) out.as_of = parseDate(body.as_of, 'as_of');
    if (given('horizon_months')) out.horizon_months = parseNumber(body.horizon_months, 'horizon_months', 1, MAX_HORIZON, { integer: true });
    if (given('run_rate_months')) out.run_rate_months = parseNumber(body.run_rate_months, 'run_rate_months', 1, 24, { integer: true });
    if (given('growth_pct')) out.growth_pct = parseNumber(body.growth_pct, 'growth_pct', -100, 1000);
    return out;
  };

  // ---- Lookups -----------------------------------------------------------------------------------

  const loadForecast = async (req, id) => {
    const { data, error } = await accounting(req).from('revenue_forecasts').select('*')
      .eq('tenant_id', req.tenantId).eq('id', id).maybeSingle();
    if (error) throw error;
    if (!data) throw notFound('Revenue forecast not found');
    return data;
  };

  const loadLines = async (req, forecastId) => {
    const { data, error } = await accounting(req).from('revenue_forecast_lines')
      .select('month, scheduled_amount, run_rate_amount, forecast_amount, open_balance_due, projected_collections, collection_rate')
      .eq('tenant_id', req.tenantId).eq('forecast_id', forecastId).order('month');
    if (error) throw error;
    return data || [];
  };

  // Historical monthly revenue for the run-rate baseline, up to and including asOfMonth.
  const loadHistoricalRevenue = async (req, asOfMonth, runRateMonths) => {
    const from = addMonths(asOfMonth, -(Math.max(runRateMonths, LOOKBACK_MONTHS) - 1));
    const { data, error } = await accounting(req).rpc('revenue_forecast_actuals', {
      p_tenant: req.tenantId, p_from: toDate(from), p_to: lastDay(asOfMonth),
    });
    if (error) throw error;
    const map = {};
    (data || []).forEach((row) => { map[toMonth(row.month)] = Number(row.amount || 0); });
    return map;
  };

  // Scheduled/contracted revenue for future months: deferred revenue already on the books
  // (accounting.revenue_schedules + revenue_lines), status not cancelled.
  const loadScheduledRevenue = async (req, firstMonth, warnings) => {
    const to = addMonths(firstMonth, SCHEDULE_LOOKAHEAD_MONTHS - 1);
    const schedules = await accounting(req).from('revenue_schedules').select('id')
      .eq('tenant_id', req.tenantId).neq('status', 'cancelled');
    if (schedules.error) throw schedules.error;
    const scheduleIds = (schedules.data || []).map((row) => row.id);
    const map = {};
    if (!scheduleIds.length) return map;
    const { data, error } = await accounting(req).from('revenue_lines').select('period, amount')
      .eq('tenant_id', req.tenantId).in('schedule_id', scheduleIds)
      .gte('period', toDate(firstMonth)).lte('period', toDate(to));
    if (error) throw error;
    (data || []).forEach((row) => {
      const month = toMonth(row.period);
      map[month] = round2((map[month] || 0) + Number(row.amount || 0));
    });
    return map;
  };

  // Latest credit score snapshot per customer, for shading not-yet-due invoices.
  const loadScoresByCustomer = async (req, customerIds) => {
    const unique = [...new Set(customerIds.filter(Boolean))];
    if (!unique.length) return new Map();
    const { data, error } = await accounting(req).from('credit_score_snapshots').select('customer_id, score, as_of')
      .eq('tenant_id', req.tenantId).in('customer_id', unique).order('as_of', { ascending: false });
    if (error) throw error;
    const byCustomer = new Map();
    (data || []).forEach((row) => { if (!byCustomer.has(row.customer_id)) byCustomer.set(row.customer_id, row.score); });
    return byCustomer;
  };

  // Open AR: not void, not paid, with a positive remaining balance and a due date.
  const loadOpenInvoices = async (req, warnings) => {
    const { data, error } = await accounting(req).from('invoices')
      .select('id, customer_id, amount, amount_paid, amount_credited, due_date')
      .eq('tenant_id', req.tenantId).not('status', 'in', '(void,paid)').not('due_date', 'is', null)
      .limit(5000);
    if (error) throw error;
    const rows = (data || [])
      .map((row) => ({
        id: row.id, customerId: row.customer_id, dueDate: String(row.due_date).slice(0, 10),
        balance: round2(Number(row.amount || 0) - Number(row.amount_paid || 0) - Number(row.amount_credited || 0)),
      }))
      .filter((row) => row.balance > 0.004);
    if (data && data.length > 5000) warnings.push('Only the first 5000 open invoices were used');
    const scores = await loadScoresByCustomer(req, rows.map((row) => row.customerId));
    return rows.map((row) => ({ ...row, score: scores.has(row.customerId) ? scores.get(row.customerId) : null }));
  };

  // ---- Compute + save ------------------------------------------------------------------------------

  const runForecast = async (req, forecast) => {
    const asOfMonth = toMonth(forecast.as_of);
    const warnings = [];
    const [historicalRevenue, openInvoices] = await Promise.all([
      loadHistoricalRevenue(req, asOfMonth, forecast.run_rate_months),
      loadOpenInvoices(req, warnings),
    ]);
    const scheduledRevenue = await loadScheduledRevenue(req, addMonths(asOfMonth, 1), warnings);
    const result = buildRevenueForecast({
      asOfMonth, asOf: forecast.as_of, horizonMonths: forecast.horizon_months,
      runRateMonths: forecast.run_rate_months, growthPct: Number(forecast.growth_pct),
      historicalRevenue, scheduledRevenue, openInvoices,
    });
    result.warnings = [...warnings, ...result.warnings];
    return result;
  };

  const saveRun = async (req, forecast, result) => {
    const rows = result.months.map((m) => ({
      tenant_id: req.tenantId, forecast_id: forecast.id, month: toDate(m.month),
      scheduled_amount: m.scheduledAmount, run_rate_amount: m.runRateAmount, forecast_amount: m.forecastAmount,
      open_balance_due: m.openBalanceDue, projected_collections: m.projectedCollections, collection_rate: m.collectionRate,
    }));
    const upserted = await accounting(req).from('revenue_forecast_lines').upsert(rows, { onConflict: 'forecast_id,month' });
    if (upserted.error) throw upserted.error;
    const trimmed = await accounting(req).from('revenue_forecast_lines').delete()
      .eq('tenant_id', req.tenantId).eq('forecast_id', forecast.id)
      .or(`month.lt.${toDate(result.firstMonth)},month.gt.${toDate(result.lastMonth)}`);
    if (trimmed.error) throw trimmed.error;
    const { data, error } = await accounting(req).from('revenue_forecasts')
      .update({ run_rate_baseline: result.runRateBaseline, last_run_at: new Date().toISOString(), updated_at: new Date().toISOString() })
      .eq('id', forecast.id).eq('tenant_id', req.tenantId).select();
    if (error) throw error;
    return data[0];
  };

  // ---- Routes ----------------------------------------------------------------------------------

  app.get('/revenue-forecasts', async (req, res) => {
    try {
      const { data, error } = await accounting(req).from('revenue_forecasts').select('*')
        .eq('tenant_id', req.tenantId).order('created_at', { ascending: false }).limit(200);
      if (error) throw error;
      res.json(data || []);
    } catch (error) {
      sendError(res, error);
    }
  });

  // Creates the forecast and immediately runs and saves it.
  app.post('/revenue-forecasts', async (req, res) => {
    let created = null;
    try {
      const settings = parseSettings(req.body || {}, false);
      const { data, error } = await accounting(req).from('revenue_forecasts')
        .insert([{
          tenant_id: req.tenantId, ...settings,
          horizon_months: settings.horizon_months ?? 12,
          run_rate_months: settings.run_rate_months ?? 3,
          growth_pct: settings.growth_pct ?? 0,
        }]).select();
      if (error) throw error;
      created = data[0];
      const result = await runForecast(req, created);
      const saved = await saveRun(req, created, result);
      res.status(201).json({ ...saved, ...result });
    } catch (error) {
      // No half-saved forecasts: take the header away again before reporting the failure
      if (created) await accounting(req).from('revenue_forecasts').delete().eq('id', created.id).eq('tenant_id', req.tenantId);
      sendError(res, error);
    }
  });

  app.get('/revenue-forecasts/:id', async (req, res) => {
    try {
      const id = parseId(req.params.id, 'forecast id');
      const forecast = await loadForecast(req, id);
      res.json({ ...forecast, lines: await loadLines(req, id) });
    } catch (error) {
      sendError(res, error);
    }
  });

  app.delete('/revenue-forecasts/:id', async (req, res) => {
    try {
      const id = parseId(req.params.id, 'forecast id');
      const { data, error } = await accounting(req).from('revenue_forecasts')
        .delete().eq('id', id).eq('tenant_id', req.tenantId).select('id');
      if (error) throw error;
      if (!data.length) throw notFound('Revenue forecast not found');
      res.status(204).end();
    } catch (error) {
      sendError(res, error);
    }
  });

  // Re-runs a forecast against the latest data. Body: save (default false = preview only).
  app.post('/revenue-forecasts/:id/recompute', async (req, res) => {
    try {
      const id = parseId(req.params.id, 'forecast id');
      const forecast = await loadForecast(req, id);
      const result = await runForecast(req, forecast);
      if (!parseBool((req.body || {}).save)) return res.json({ preview: true, forecastId: id, ...result });
      const saved = await saveRun(req, forecast, result);
      res.json({ preview: false, ...saved, ...result });
    } catch (error) {
      sendError(res, error);
    }
  });
};
