// Forecast bias detection against realized outcomes (gap register: Demand Forecasting, HIGH).
// Migration 6230 already saves a backtest-only tracking signal on every demand_forecast_results row
// (see demand-forecast-calc.js: it holds back the last few known periods and compares against those --
// GET /forecast/bias in ./demand-forecast.js reads that). This file is the forward-looking half: once a
// forecast's period has actually finished, the real answer already lives in inventory.movements, so it
// is read and compared against the forecast that was made for it -- no new table, nothing recomputed
// that was not already true. The maths is in ./demand-forecast-bias-calc.js.
const { readOutflows } = require('./demand-forecast');
const { aggregateToPeriods } = require('./demand-forecast-calc');
const { forecastPeriodKeys, elapsedCount, biasReport } = require('./demand-forecast-bias-calc');
const { sendPlanError } = require('./warehouse-route-errors');

const MAX_RESULTS_PER_ITEM = 100; // past forecast rows looked at for one item
const MAX_ITEMS_SCAN = 50; // items looked at for the tenant-wide report
const LATEST_SCAN = 2000; // same window GET /forecast/bias already scans

const DAY_MS = 86400000;
const badRequest = (message) => Object.assign(new Error(message), { status: 400 });
const notFound = (message) => Object.assign(new Error(message), { status: 404 });

// The calendar range a run of elapsed forecast period keys covers, as real dates aggregateToPeriods can use.
const rangeFor = (elapsedKeys, period) => {
  const from = period === 'month' ? `${elapsedKeys[0]}-01` : elapsedKeys[0];
  const last = elapsedKeys[elapsedKeys.length - 1];
  const to = period === 'month'
    ? new Date(Date.UTC(Number(last.slice(0, 4)), Number(last.slice(5, 7)), 0)).toISOString().slice(0, 10)
    : new Date(new Date(`${last}T00:00:00Z`).getTime() + 6 * DAY_MS).toISOString().slice(0, 10);
  return { from, to };
};

module.exports = function registerDemandForecastBias(app, { sendError, UUID }) {
  const schema = (req) => req.db.schema('inventory');

  // Rows of a saved forecast with a usable history (period keys known, at least one step forecast).
  const usableRows = (rows, itemId) => rows.filter((row) =>
    row.item_id === itemId && row.run && Array.isArray(row.history?.periods) && row.history.periods.length
    && Array.isArray(row.forecast) && row.forecast.length);

  // One item's past forecasts whose periods have since finished, matched against the real outflows
  // that happened in each of those periods. `rows` is the already-fetched page of saved results.
  const accuracyForItem = async (req, itemId, rows) => {
    const pairs = [];
    for (const row of usableRows(rows, itemId)) {
      const period = row.run.period;
      const lastHistory = row.history.periods[row.history.periods.length - 1];
      const keys = forecastPeriodKeys(lastHistory, period, row.forecast.length);
      const elapsed = elapsedCount(keys, period);
      if (elapsed === 0) continue;

      const elapsedKeys = keys.slice(0, elapsed);
      const range = rangeFor(elapsedKeys, period);
      const outflows = await readOutflows(req, [itemId], range);
      const own = outflows.filter((move) => move.item_id === itemId)
        .map((move) => ({ date: String(move.created_at).slice(0, 10), quantity: -Number(move.change) }));
      const { series: actualSeries } = aggregateToPeriods(own, { period, ...range });

      elapsedKeys.forEach((key, index) => {
        pairs.push({ run_id: row.run_id, model: row.model, period: key, forecast: row.forecast[index], actual: actualSeries[index] ?? 0 });
      });
    }
    const report = biasReport(pairs.map((pair) => pair.actual), pairs.map((pair) => pair.forecast));
    return { item_id: itemId, pairs, ...report };
  };

  const fetchResults = (req, limit) => schema(req).from('demand_forecast_results')
    .select('run_id, item_id, model, history, forecast, run:demand_forecast_runs(period, created_at)')
    .eq('tenant_id', req.tenantId)
    .order('created_at', { ascending: false })
    .order('id', { ascending: false })
    .limit(limit);

  // One item's bias/accuracy report: forecasts it was given in the past, compared to what actually
  // happened once each of those periods finished.
  app.get('/forecast/accuracy/:itemId', async (req, res) => {
    try {
      if (!UUID.test(req.params.itemId || '')) throw badRequest('Choose a valid item');
      const { data, error } = await fetchResults(req, MAX_RESULTS_PER_ITEM).eq('item_id', req.params.itemId);
      if (error) throw error;
      if (!data || data.length === 0) throw notFound('No forecast for this item yet');
      res.json(await accuracyForItem(req, req.params.itemId, data));
    } catch (error) {
      sendPlanError(res, sendError, error);
    }
  });

  // Items whose realized forecast accuracy keeps missing in one direction across the tenant (sustained
  // bias, |tracking signal| > 4), not just a one-off miss. Declared as its own word so it can never be
  // read as an item id by GET /forecast/:itemId in ./demand-forecast.js.
  app.get('/forecast/accuracy', async (req, res) => {
    try {
      const { data, error } = await fetchResults(req, LATEST_SCAN);
      if (error) throw error;
      const itemIds = [...new Set((data || []).map((row) => row.item_id))].slice(0, MAX_ITEMS_SCAN);
      const reports = [];
      for (const itemId of itemIds) {
        const report = await accuracyForItem(req, itemId, data);
        if (report.periods > 0) reports.push(report);
      }
      const flagged = reports.filter((report) => report.biased)
        .sort((a, b) => Math.abs(b.tracking_signal) - Math.abs(a.tracking_signal));
      res.json(flagged);
    } catch (error) {
      sendPlanError(res, sendError, error);
    }
  });
};
