// Demand forecast routes. The maths is in ./demand-forecast-calc.js; this file reads the request,
// builds each item's demand history from inventory.movements (stock that left, not transfers or counts),
// saves the run to inventory.demand_forecast_runs / demand_forecast_results (migration 6230) and replies.
// The current, unfinished period is left out of the history so a half month does not look like a drop.
const { forecastDemand, aggregateToPeriods, MAX_HORIZON } = require('./demand-forecast-calc');
const { sendPlanError } = require('./warehouse-route-errors');

const MAX_ITEMS = 200;
const MAX_MOVEMENT_ROWS = 50000;
const PAGE_SIZE = 1000;
const LATEST_SCAN = 2000;
const DEFAULTS = {
  month: { horizon: 6, lookback: 36, seasonLength: 12, maxLookback: 120 },
  week: { horizon: 8, lookback: 104, seasonLength: 52, maxLookback: 520 }
};

const badRequest = (message) => Object.assign(new Error(message), { status: 400 });
const notFound = (message) => Object.assign(new Error(message), { status: 404 });

const wholeOr = (value, fallback, label, min, max) => {
  if (value === undefined || value === null || value === '') return fallback;
  const parsed = Number(value);
  if (!Number.isInteger(parsed) || parsed < min || parsed > max) throw badRequest(`${label} must be a whole number from ${min} to ${max}`);
  return parsed;
};

const readSettings = (body) => {
  const period = body.period === undefined ? 'month' : body.period;
  if (!DEFAULTS[period]) throw badRequest('Period must be month or week');
  const defaults = DEFAULTS[period];
  return {
    period,
    horizon: wholeOr(body.horizon, defaults.horizon, 'Horizon', 1, MAX_HORIZON),
    lookback: wholeOr(body.lookback, defaults.lookback, 'Lookback', 1, defaults.maxLookback),
    seasonLength: wholeOr(body.season_length, defaults.seasonLength, 'Season length', 2, 52)
  };
};

const DAY_MS = 86400000;
const isoDay = (date) => date.toISOString().slice(0, 10);

// Last finished period back to `lookback` periods before it, in UTC.
const historyRange = (period, lookback, now = new Date()) => {
  const today = new Date(Date.UTC(now.getUTCFullYear(), now.getUTCMonth(), now.getUTCDate()));
  if (period === 'month') {
    const thisMonth = new Date(Date.UTC(today.getUTCFullYear(), today.getUTCMonth(), 1));
    const from = new Date(Date.UTC(today.getUTCFullYear(), today.getUTCMonth() - lookback, 1));
    return { from: isoDay(from), to: isoDay(new Date(thisMonth.getTime() - DAY_MS)) };
  }
  const thisMonday = new Date(today.getTime() - ((today.getUTCDay() + 6) % 7) * DAY_MS);
  const from = new Date(thisMonday.getTime() - lookback * 7 * DAY_MS);
  return { from: isoDay(from), to: isoDay(new Date(thisMonday.getTime() - DAY_MS)) };
};

const readItemIds = (value, UUID) => {
  if (!Array.isArray(value) || value.length === 0) throw badRequest('Choose at least one item');
  if (value.length > MAX_ITEMS) throw badRequest(`Forecast at most ${MAX_ITEMS} items at a time`);
  if (value.some((id) => !UUID.test(String(id || '')))) throw badRequest('Each item must be a valid item');
  return [...new Set(value.map(String))];
};

const readHistory = (value, UUID) => {
  if (!Array.isArray(value) || value.length === 0) throw badRequest('History must be a list of items');
  if (value.length > MAX_ITEMS) throw badRequest(`Forecast at most ${MAX_ITEMS} items at a time`);
  const seen = new Set();
  return value.map((row) => {
    const itemId = String(row?.item_id || '');
    if (!UUID.test(itemId)) throw badRequest('Each history row needs a valid item');
    if (seen.has(itemId)) throw badRequest('Each item can appear only once');
    seen.add(itemId);
    if (!Array.isArray(row.series)) throw badRequest('Each history row needs a series of numbers');
    return { itemId, series: row.series, periods: null };
  });
};

// Schema helper and the raw outflow read are shared with ./demand-forecast-bias.js, which compares a
// stored forecast against the real outflows that happened once its periods have passed.
const schema = (req) => req.db.schema('inventory');

// Stock that left: negative changes that are not transfers between places or stock-count corrections.
const readOutflows = async (req, itemIds, range) => {
  const rows = [];
  for (let offset = 0; ; offset += PAGE_SIZE) {
    const { data, error } = await schema(req).from('movements')
      .select('item_id, change, created_at')
      .eq('tenant_id', req.tenantId)
      .in('item_id', itemIds)
      .lt('change', 0)
      .is('transfer_id', null)
      .is('count_id', null)
      .gte('created_at', `${range.from}T00:00:00Z`)
      .lte('created_at', `${range.to}T23:59:59.999Z`)
      .order('created_at', { ascending: true })
      .order('id', { ascending: true })
      .range(offset, offset + PAGE_SIZE - 1);
    if (error) throw error;
    rows.push(...(data || []));
    if (rows.length > MAX_MOVEMENT_ROWS) throw badRequest('Too much history at once. Choose fewer items or a shorter lookback');
    if (!data || data.length < PAGE_SIZE) return rows;
  }
};

module.exports = function registerDemandForecast(app, { sendError, UUID }) {
  const checkItemsExist = async (req, itemIds) => {
    const { data, error } = await schema(req).from('items').select('id').eq('tenant_id', req.tenantId).in('id', itemIds);
    if (error) throw error;
    const found = new Set((data || []).map((row) => row.id));
    const missing = itemIds.filter((id) => !found.has(id));
    if (missing.length) throw notFound(`Item not found: ${missing[0]}`);
  };

  const historyFromMovements = async (req, itemIds, settings) => {
    const range = historyRange(settings.period, settings.lookback);
    const rows = await readOutflows(req, itemIds, range);
    return itemIds.map((itemId) => {
      const own = rows.filter((row) => row.item_id === itemId)
        .map((row) => ({ date: String(row.created_at).slice(0, 10), quantity: -Number(row.change) }));
      const { periods, series } = aggregateToPeriods(own, { period: settings.period, from: range.from, to: range.to });
      return { itemId, series, periods };
    });
  };

  const removeOrphanRun = async (req, runId) => {
    const { error } = await schema(req).from('demand_forecast_runs').delete().eq('id', runId).eq('tenant_id', req.tenantId);
    if (error) console.error(`Demand forecast run ${runId} was left without results and could not be removed:`, error.message);
  };

  const saveRun = async (req, settings, source, results) => {
    const { data: run, error: runError } = await schema(req).from('demand_forecast_runs')
      .insert({
        tenant_id: req.tenantId,
        period: settings.period,
        horizon: settings.horizon,
        season_length: settings.seasonLength,
        lookback: source === 'movements' ? settings.lookback : null,
        source,
        item_count: results.length,
        flagged_count: results.filter((row) => row.bias?.biased).length
      })
      .select('id, created_at')
      .single();
    if (runError) throw runError;

    const rows = results.map((row) => ({
      tenant_id: req.tenantId,
      run_id: run.id,
      item_id: row.item_id,
      model: row.model,
      params: row.params,
      history: { periods: row.periods, series: row.history },
      forecast: row.forecast,
      mae: row.accuracy?.mae ?? null,
      mape: row.accuracy?.mape ?? null,
      holdout_periods: row.accuracy?.holdout_periods ?? null,
      tracking_signal: row.bias?.tracking_signal ?? null,
      biased: row.bias?.biased === true,
      bias_direction: row.bias?.direction ?? 'none'
    }));
    const { error: rowsError } = await schema(req).from('demand_forecast_results').insert(rows);
    if (rowsError) {
      await removeOrphanRun(req, run.id);
      throw rowsError;
    }
    return run;
  };

  // Forecast one or more items. Send item_ids to use the stock history, or history to forecast given numbers.
  app.post('/forecast/run', async (req, res) => {
    try {
      const body = req.body || {};
      const settings = readSettings(body);
      const fromBody = body.history !== undefined;
      const histories = fromBody ? readHistory(body.history, UUID) : null;
      const itemIds = fromBody ? histories.map((row) => row.itemId) : readItemIds(body.item_ids, UUID);
      await checkItemsExist(req, itemIds);

      const inputs = histories || await historyFromMovements(req, itemIds, settings);
      const results = inputs.map(({ itemId, series, periods }) => ({
        item_id: itemId,
        periods,
        history: series,
        ...forecastDemand(series, { horizon: settings.horizon, seasonLength: settings.seasonLength })
      }));

      const save = body.save !== false;
      const run = save ? await saveRun(req, settings, fromBody ? 'history' : 'movements', results) : null;
      res.status(save ? 201 : 200).json({
        run_id: run?.id ?? null,
        created_at: run?.created_at ?? null,
        period: settings.period,
        horizon: settings.horizon,
        season_length: settings.seasonLength,
        results
      });
    } catch (error) {
      sendPlanError(res, sendError, error);
    }
  });

  // Items whose latest forecast keeps missing in one direction (|tracking signal| > 4).
  // Declared before /forecast/:itemId so "bias" is never read as an item id.
  app.get('/forecast/bias', async (req, res) => {
    try {
      const { data, error } = await schema(req).from('demand_forecast_results')
        .select('id, run_id, item_id, model, mae, mape, tracking_signal, biased, bias_direction, created_at, item:items(name, sku)')
        .eq('tenant_id', req.tenantId)
        .order('created_at', { ascending: false })
        .order('id', { ascending: false })
        .limit(LATEST_SCAN);
      if (error) throw error;
      const latest = new Map();
      for (const row of data || []) if (!latest.has(row.item_id)) latest.set(row.item_id, row);
      const flagged = [...latest.values()]
        .filter((row) => row.biased)
        .sort((a, b) => Math.abs(b.tracking_signal) - Math.abs(a.tracking_signal));
      res.json(flagged);
    } catch (error) {
      sendError(res, error);
    }
  });

  // The latest saved forecast for one item.
  app.get('/forecast/:itemId', async (req, res) => {
    try {
      if (!UUID.test(req.params.itemId || '')) throw badRequest('Choose a valid item');
      const { data, error } = await schema(req).from('demand_forecast_results')
        .select('*, run:demand_forecast_runs(period, horizon, season_length, lookback, source, created_at)')
        .eq('tenant_id', req.tenantId)
        .eq('item_id', req.params.itemId)
        .order('created_at', { ascending: false })
        .order('id', { ascending: false })
        .limit(1);
      if (error) throw error;
      if (!data || data.length === 0) throw notFound('No forecast for this item yet');
      res.json(data[0]);
    } catch (error) {
      sendError(res, error);
    }
  });
};

module.exports.historyRange = historyRange;
module.exports.readOutflows = readOutflows;
