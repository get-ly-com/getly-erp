// Budget management routes: rolling forecasts, budget vs actual vs forecast variance with
// materiality and explanations, and zero-based budgeting decision packages.
// Budgets themselves are accounting.budgets / accounting.budget_lines (/budgets in server.js).
// The maths lives in ./rolling-budget-calc.js; this file only validates input and talks to the database.
const {
  METHODS, LEVELS, MAX_HORIZON, checkMonth, addMonths, monthsBetween,
  buildRollingForecast, normaliseThresholds, analyseVariance, rankPackages,
} = require('./rolling-budget-calc');

const MAX_NAME = 120;
const MAX_TEXT = 2000;
const MAX_JUSTIFICATION = 4000;
const LOOKBACK_MONTHS = 36;
const SCOPES = ['month', 'ytd', 'full_year'];
const STATUSES = ['open', 'explained', 'action'];
const MISSING_TABLE = new Set(['42P01', 'PGRST205']);

const toMonth = (date) => (date ? String(date).slice(0, 7) : null);
const toDate = (month) => (month ? `${month}-01` : null);
const lastDay = (month) => {
  const [y, m] = month.split('-').map(Number);
  return `${month}-${String(new Date(Date.UTC(y, m, 0)).getUTCDate()).padStart(2, '0')}`;
};
const minMonth = (...months) => months.filter(Boolean).sort()[0];

module.exports = function registerRollingBudget(app, { sendError, UUID }) {
  const accounting = (req) => req.db.schema('accounting');
  const badRequest = (message) => Object.assign(new Error(message), { status: 400 });
  const notFound = (message) => Object.assign(new Error(message), { status: 404 });

  // ---- Input parsing ---------------------------------------------------------------------------

  const parseId = (value, label) => {
    if (!UUID.test(String(value || ''))) throw badRequest(`Invalid ${label}`);
    return value;
  };
  const parseOptionalId = (value, label) => (value === undefined || value === null || value === '' ? null : parseId(value, label));
  const parseText = (value, label, max = MAX_NAME) => {
    if (typeof value !== 'string' || !value.trim() || value.trim().length > max) throw badRequest(`${label} is required (up to ${max} characters)`);
    return value.trim();
  };
  const parseMonth = (value, label) => {
    try { return checkMonth(String(value || ''), label); } catch (error) { throw badRequest(error.message); }
  };
  const parseNumber = (value, label, min, max, { optional = false, integer = false } = {}) => {
    if (optional && (value === undefined || value === null || value === '')) return null;
    const number = Number(value);
    if (!Number.isFinite(number) || number < min || number > max || (integer && !Number.isInteger(number))) {
      throw badRequest(`${label} must be ${integer ? 'a whole number' : 'a number'} from ${min} to ${max}`);
    }
    return number;
  };
  const parseMethod = (value, optional = false) => {
    if (optional && (value === undefined || value === null || value === '')) return null;
    if (!METHODS.includes(value)) throw badRequest(`method must be one of ${METHODS.join(', ')}`);
    return value;
  };
  const parseBool = (value) => value === true || value === 'true';

  // ---- Tenant-checked lookups --------------------------------------------------------------------

  const assertBudget = async (req, id) => {
    const { data, error } = await accounting(req).from('budgets').select('id, name, fiscal_year')
      .eq('tenant_id', req.tenantId).eq('id', id).maybeSingle();
    if (error) throw error;
    if (!data) throw notFound('Budget not found');
    return data;
  };

  const assertAccounts = async (req, ids) => {
    const unique = [...new Set(ids)];
    if (!unique.length) return new Map();
    const { data, error } = await accounting(req).from('accounts').select('id, code, name, type')
      .eq('tenant_id', req.tenantId).in('id', unique);
    if (error) throw error;
    const found = new Map((data || []).map((row) => [row.id, row]));
    if (unique.some((id) => !found.has(id))) throw notFound('Account not found');
    if ([...found.values()].some((row) => !['revenue', 'expense'].includes(row.type))) {
      throw badRequest('Budgets and forecasts can only use revenue and expense accounts');
    }
    return found;
  };

  const assertCentres = async (req, ids) => {
    const unique = [...new Set(ids.filter(Boolean))];
    if (!unique.length) return;
    const { data, error } = await accounting(req).from('cost_centers').select('id')
      .eq('tenant_id', req.tenantId).in('id', unique);
    if (error) throw error;
    if ((data || []).length !== unique.length) throw notFound('Cost centre not found');
  };

  const loadForecast = async (req, id) => {
    const { data, error } = await accounting(req).from('rolling_forecasts').select('*')
      .eq('tenant_id', req.tenantId).eq('id', id).maybeSingle();
    if (error) throw error;
    if (!data) throw notFound('Rolling forecast not found');
    return data;
  };

  const loadItems = async (req, forecastId) => {
    const { data, error } = await accounting(req).from('rolling_forecast_items')
      .select('id, account_id, cost_center_id, method, growth_pct, account:accounts(code, name, type)')
      .eq('tenant_id', req.tenantId).eq('forecast_id', forecastId);
    if (error) throw error;
    return data || [];
  };

  // ---- Budget and actual sources -----------------------------------------------------------------

  const keyOf = (accountId, centreId) => `${accountId}|${centreId || ''}`;
  const addTo = (maps, key, month, amount) => {
    const map = maps.get(key) || {};
    map[month] = Math.round(((map[month] || 0) + Number(amount || 0)) * 100) / 100;
    maps.set(key, map);
  };

  // Budget per account (and cost centre) per 'YYYY-MM'. The forecast's budget plus budgets with the
  // same name in other fiscal years. Fiscal year = calendar year, as accounting.budget_vs_actual reads it.
  const loadBudgetMaps = async (req, budgetId, items, warnings) => {
    const maps = new Map();
    if (!budgetId || !items.length) return maps;
    const budget = await assertBudget(req, budgetId);
    const { data: family, error } = await accounting(req).from('budgets').select('id, fiscal_year')
      .eq('tenant_id', req.tenantId).eq('name', budget.name);
    if (error) throw error;
    const yearOf = new Map((family || []).map((row) => [row.id, row.fiscal_year]));
    const budgetIds = [...yearOf.keys()];
    const accountIds = [...new Set(items.map((item) => item.account_id))];
    const monthOf = (row) => `${yearOf.get(row.budget_id)}-${String(row.month).padStart(2, '0')}`;

    const plain = await accounting(req).from('budget_lines').select('budget_id, account_id, month, amount')
      .eq('tenant_id', req.tenantId).in('budget_id', budgetIds).in('account_id', accountIds);
    if (plain.error) throw plain.error;
    (plain.data || []).forEach((row) => addTo(maps, keyOf(row.account_id, null), monthOf(row), row.amount));

    if (items.some((item) => item.cost_center_id)) {
      // Department budgets (accounting.budget_department_lines) exist only where the board-pack migration ran
      const dept = await accounting(req).from('budget_department_lines').select('budget_id, account_id, cost_center_id, month, amount')
        .eq('tenant_id', req.tenantId).in('budget_id', budgetIds).in('account_id', accountIds);
      if (dept.error && !MISSING_TABLE.has(dept.error.code)) throw dept.error;
      if (dept.error) warnings.push('Department budgets are not set up, so cost-centre lines have no budget');
      (dept.data || []).forEach((row) => {
        addTo(maps, keyOf(row.account_id, row.cost_center_id), monthOf(row), row.amount);
        // An account-level line also covers its department budgets
        addTo(maps, keyOf(row.account_id, null), monthOf(row), row.amount);
      });
    }
    return maps;
  };

  // Actuals per account (all cost centres) and per account + cost centre, by 'YYYY-MM'
  const loadActualMaps = async (req, firstMonth, finalMonth) => {
    const maps = new Map();
    if (!firstMonth || !finalMonth || finalMonth < firstMonth) return maps;
    const { data, error } = await accounting(req).rpc('rolling_budget_actuals', {
      p_tenant: req.tenantId, p_from: toDate(firstMonth), p_to: lastDay(finalMonth),
    });
    if (error) throw error;
    (data || []).forEach((row) => {
      const month = toMonth(row.month);
      addTo(maps, keyOf(row.account_id, null), month, row.amount);
      if (row.cost_center_id) addTo(maps, keyOf(row.account_id, row.cost_center_id), month, row.amount);
    });
    return maps;
  };

  // Closed through: the request, else the period lock (a month counts once its last day is locked),
  // else what the forecast last used.
  const resolveClosedThrough = async (req, requested, forecast) => {
    if (requested !== undefined && requested !== null && requested !== '') return parseMonth(requested, 'closed_through');
    const { data, error } = await accounting(req).from('settings').select('lock_date')
      .eq('tenant_id', req.tenantId).maybeSingle();
    if (error) throw error;
    if (data && data.lock_date) {
      const lock = String(data.lock_date).slice(0, 10);
      const month = lock.slice(0, 7);
      return lock === lastDay(month) ? month : addMonths(month, -1);
    }
    return toMonth(forecast.closed_through);
  };

  // ---- Rolling forecasts --------------------------------------------------------------------------

  const parseSettings = (body, partial) => {
    const out = {};
    const given = (key) => body[key] !== undefined;
    if (!partial || given('name')) out.name = parseText(body.name, 'Name');
    if (!partial || given('budget_id')) out.budget_id = parseOptionalId(body.budget_id, 'budget id');
    if (!partial || given('start_month')) out.start_month = toDate(parseMonth(body.start_month, 'start_month'));
    if (given('horizon_months')) out.horizon_months = parseNumber(body.horizon_months, 'horizon_months', 1, MAX_HORIZON, { integer: true });
    if (given('method')) out.method = parseMethod(body.method);
    if (given('run_rate_months')) out.run_rate_months = parseNumber(body.run_rate_months, 'run_rate_months', 1, 24, { integer: true });
    if (given('trend_months')) out.trend_months = parseNumber(body.trend_months, 'trend_months', 2, 36, { integer: true });
    if (given('growth_pct')) out.growth_pct = parseNumber(body.growth_pct, 'growth_pct', -100, 1000);
    if (given('materiality_abs')) out.materiality_abs = parseNumber(body.materiality_abs, 'materiality_abs', 0, 1e12, { optional: true });
    if (given('materiality_pct')) out.materiality_pct = parseNumber(body.materiality_pct, 'materiality_pct', 0, 100000, { optional: true });
    if (given('materiality_rule')) out.materiality_rule = normaliseThresholds({ rule: body.materiality_rule }).rule;
    return out;
  };

  const parseItems = (list) => {
    if (!Array.isArray(list)) throw badRequest('items must be a list');
    if (list.length > 500) throw badRequest('Up to 500 items at a time');
    const items = list.map((item) => ({
      account_id: parseId(item && item.account_id, 'account id'),
      cost_center_id: parseOptionalId(item && item.cost_center_id, 'cost centre id'),
      method: parseMethod(item && item.method, true),
      growth_pct: parseNumber(item && item.growth_pct, 'growth_pct', -100, 1000, { optional: true }),
    }));
    const keys = new Set(items.map((item) => keyOf(item.account_id, item.cost_center_id)));
    if (keys.size !== items.length) throw badRequest('Each account and cost centre can only be listed once');
    return items;
  };

  const checkItemRefs = async (req, items) => {
    await assertAccounts(req, items.map((item) => item.account_id));
    await assertCentres(req, items.map((item) => item.cost_center_id));
  };

  app.get('/rolling-budget/forecasts', async (req, res) => {
    try {
      const { data, error } = await accounting(req).from('rolling_forecasts').select('*')
        .eq('tenant_id', req.tenantId).order('created_at', { ascending: false }).limit(200);
      if (error) throw error;
      res.json(data || []);
    } catch (error) {
      sendError(res, error);
    }
  });

  app.post('/rolling-budget/forecasts', async (req, res) => {
    try {
      const body = req.body || {};
      const settings = parseSettings(body, false);
      const items = parseItems(body.items || []);
      if (settings.budget_id) await assertBudget(req, settings.budget_id);
      await checkItemRefs(req, items);
      const { data, error } = await accounting(req).from('rolling_forecasts')
        .insert([{ tenant_id: req.tenantId, ...settings }]).select();
      if (error) throw error;
      const forecast = data[0];
      if (items.length) {
        const inserted = await accounting(req).from('rolling_forecast_items')
          .insert(items.map((item) => ({ tenant_id: req.tenantId, forecast_id: forecast.id, ...item })));
        if (inserted.error) {
          // No half-saved forecasts: take the header away again before reporting the failure
          await accounting(req).from('rolling_forecasts').delete().eq('id', forecast.id).eq('tenant_id', req.tenantId);
          throw inserted.error;
        }
      }
      res.status(201).json({ ...forecast, items: await loadItems(req, forecast.id) });
    } catch (error) {
      sendError(res, error);
    }
  });

  app.get('/rolling-budget/forecasts/:id', async (req, res) => {
    try {
      const id = parseId(req.params.id, 'forecast id');
      const forecast = await loadForecast(req, id);
      const [items, lines] = await Promise.all([
        loadItems(req, id),
        accounting(req).from('rolling_forecast_lines').select('item_id, month, amount, source, basis, locked')
          .eq('tenant_id', req.tenantId).eq('forecast_id', id).order('month'),
      ]);
      if (lines.error) throw lines.error;
      res.json({ ...forecast, items, lines: lines.data || [] });
    } catch (error) {
      sendError(res, error);
    }
  });

  app.put('/rolling-budget/forecasts/:id', async (req, res) => {
    try {
      const id = parseId(req.params.id, 'forecast id');
      const updates = parseSettings(req.body || {}, true);
      if (!Object.keys(updates).length) throw badRequest('Nothing to change');
      if (updates.budget_id) await assertBudget(req, updates.budget_id);
      const { data, error } = await accounting(req).from('rolling_forecasts')
        .update({ ...updates, updated_at: new Date().toISOString() })
        .eq('id', id).eq('tenant_id', req.tenantId).select();
      if (error) throw error;
      if (!data.length) throw notFound('Rolling forecast not found');
      res.json(data[0]);
    } catch (error) {
      sendError(res, error);
    }
  });

  app.delete('/rolling-budget/forecasts/:id', async (req, res) => {
    try {
      const id = parseId(req.params.id, 'forecast id');
      const { data, error } = await accounting(req).from('rolling_forecasts')
        .delete().eq('id', id).eq('tenant_id', req.tenantId).select('id');
      if (error) throw error;
      if (!data.length) throw notFound('Rolling forecast not found');
      res.status(204).end();
    } catch (error) {
      sendError(res, error);
    }
  });

  app.post('/rolling-budget/forecasts/:id/items', async (req, res) => {
    try {
      const id = parseId(req.params.id, 'forecast id');
      await loadForecast(req, id);
      const items = parseItems((req.body || {}).items || [req.body || {}]);
      await checkItemRefs(req, items);
      const { data, error } = await accounting(req).from('rolling_forecast_items')
        .insert(items.map((item) => ({ tenant_id: req.tenantId, forecast_id: id, ...item })))
        .select('id, account_id, cost_center_id, method, growth_pct');
      if (error) throw error;
      res.status(201).json(data || []);
    } catch (error) {
      sendError(res, error);
    }
  });

  app.delete('/rolling-budget/forecasts/:id/items/:itemId', async (req, res) => {
    try {
      const id = parseId(req.params.id, 'forecast id');
      const itemId = parseId(req.params.itemId, 'item id');
      const { data, error } = await accounting(req).from('rolling_forecast_items')
        .delete().eq('id', itemId).eq('forecast_id', id).eq('tenant_id', req.tenantId).select('id');
      if (error) throw error;
      if (!data.length) throw notFound('Forecast item not found');
      res.status(204).end();
    } catch (error) {
      sendError(res, error);
    }
  });

  const computeRoll = async (req, forecast, closedThrough) => {
    const items = await loadItems(req, forecast.id);
    if (!items.length) throw badRequest('Add at least one account to the forecast first');
    const warnings = [];
    const startMonth = toMonth(forecast.start_month);
    const lookbackFrom = addMonths(minMonth(startMonth, closedThrough), -LOOKBACK_MONTHS);
    const actualsTo = closedThrough || addMonths(startMonth, -1);
    const [budgets, actuals] = await Promise.all([
      loadBudgetMaps(req, forecast.budget_id, items, warnings),
      loadActualMaps(req, lookbackFrom, actualsTo),
    ]);
    const results = items.map((item) => {
      const key = keyOf(item.account_id, item.cost_center_id);
      const result = buildRollingForecast({
        startMonth,
        closedThrough,
        horizonMonths: forecast.horizon_months,
        method: item.method || forecast.method,
        runRateMonths: forecast.run_rate_months,
        trendMonths: forecast.trend_months,
        growthPct: item.growth_pct === null || item.growth_pct === undefined ? Number(forecast.growth_pct) : Number(item.growth_pct),
        budget: budgets.get(key) || {},
        actuals: actuals.get(key) || {},
      });
      return { itemId: item.id, accountId: item.account_id, costCenterId: item.cost_center_id, account: item.account, ...result };
    });
    const first = results[0];
    return { forecastId: forecast.id, closedThrough, firstOpenMonth: first.firstOpenMonth, endMonth: first.endMonth, warnings, items: results };
  };

  const saveRoll = async (req, forecast, roll) => {
    const rows = roll.items.flatMap((item) => item.months.map((m) => ({
      tenant_id: req.tenantId, forecast_id: forecast.id, item_id: item.itemId, month: toDate(m.month),
      amount: m.amount, source: m.source, basis: m.basis, locked: m.locked,
    })));
    const upserted = await accounting(req).from('rolling_forecast_lines').upsert(rows, { onConflict: 'item_id,month' });
    if (upserted.error) throw upserted.error;
    // Months that slid out of the window (start month moved) are dropped
    const trimmed = await accounting(req).from('rolling_forecast_lines').delete()
      .eq('tenant_id', req.tenantId).eq('forecast_id', forecast.id)
      .or(`month.lt.${toDate(toMonth(forecast.start_month))},month.gt.${toDate(roll.endMonth)}`);
    if (trimmed.error) throw trimmed.error;
    const { data, error } = await accounting(req).from('rolling_forecasts')
      .update({ closed_through: toDate(roll.closedThrough), last_rolled_at: new Date().toISOString(), updated_at: new Date().toISOString() })
      .eq('id', forecast.id).eq('tenant_id', req.tenantId).select();
    if (error) throw error;
    return data[0];
  };

  // Body: closed_through (YYYY-MM; default = period lock), save (default false = preview)
  app.post('/rolling-budget/forecasts/:id/roll', async (req, res) => {
    try {
      const id = parseId(req.params.id, 'forecast id');
      const body = req.body || {};
      const forecast = await loadForecast(req, id);
      const closedThrough = await resolveClosedThrough(req, body.closed_through, forecast);
      const roll = await computeRoll(req, forecast, closedThrough);
      if (body.save !== true) return res.json({ preview: true, ...roll });
      const saved = await saveRoll(req, forecast, roll);
      res.json({ preview: false, forecast: saved, ...roll });
    } catch (error) {
      sendError(res, error);
    }
  });

  // ---- Variance: budget vs actual vs forecast ---------------------------------------------------------

  const loadExplanations = async (req, budgetId) => {
    if (!budgetId) return [];
    const { data, error } = await accounting(req).from('budget_variance_explanations').select('*')
      .eq('tenant_id', req.tenantId).eq('budget_id', budgetId);
    if (error) throw error;
    return data || [];
  };

  // Query: year (default year of `through`), through (YYYY-MM, default forecast close or period lock),
  // abs, pct, rule (override the forecast's materiality)
  app.get('/rolling-budget/forecasts/:id/variance', async (req, res) => {
    try {
      const id = parseId(req.params.id, 'forecast id');
      const forecast = await loadForecast(req, id);
      const through = await resolveClosedThrough(req, req.query.through, forecast);
      if (!through) throw badRequest('Nothing is closed yet: pass through=YYYY-MM');
      const year = req.query.year ? parseNumber(req.query.year, 'year', 2000, 2100, { integer: true }) : Number(through.slice(0, 4));
      const months = monthsBetween(`${year}-01`, `${year}-12`);
      const thresholds = {
        abs: req.query.abs !== undefined ? req.query.abs : forecast.materiality_abs,
        pct: req.query.pct !== undefined ? req.query.pct : forecast.materiality_pct,
        rule: req.query.rule || forecast.materiality_rule,
      };
      let checked;
      try { checked = normaliseThresholds(thresholds); } catch (error) { throw badRequest(error.message); }

      const items = await loadItems(req, id);
      const warnings = [];
      const actualTo = through < months[11] ? through : months[11];
      const [budgets, actuals, lines, explanations] = await Promise.all([
        loadBudgetMaps(req, forecast.budget_id, items, warnings),
        loadActualMaps(req, months[0], actualTo),
        accounting(req).from('rolling_forecast_lines').select('item_id, month, amount')
          .eq('tenant_id', req.tenantId).eq('forecast_id', id).eq('source', 'forecast')
          .gte('month', toDate(months[0])).lte('month', toDate(months[11])),
        loadExplanations(req, forecast.budget_id),
      ]);
      if (lines.error) throw lines.error;
      const forecastByItem = new Map();
      (lines.data || []).forEach((row) => addTo(forecastByItem, row.item_id, toMonth(row.month), row.amount));
      const inYear = (map) => Object.fromEntries(Object.entries(map || {}).filter(([m]) => m.startsWith(`${year}-`)));

      const result = analyseVariance({
        throughMonth: through,
        thresholds: checked,
        accounts: items.map((item) => {
          const key = keyOf(item.account_id, item.cost_center_id);
          return {
            accountId: item.account_id, costCenterId: item.cost_center_id, type: item.account ? item.account.type : 'expense',
            budget: inYear(budgets.get(key)), actual: inYear(actuals.get(key)), forecast: forecastByItem.get(item.id) || {},
          };
        }),
      });

      const explanationKey = (accountId, centreId, scope, month) => `${accountId}|${centreId || ''}|${scope}|${month}`;
      const byKey = new Map(explanations.map((row) => [explanationKey(row.account_id, row.cost_center_id, row.scope, toMonth(row.month)), row]));
      const labels = new Map(items.map((item) => [keyOf(item.account_id, item.cost_center_id), item.account]));
      const needsExplanation = result.needsExplanation.map((flag) => {
        const explanation = byKey.get(explanationKey(flag.accountId, flag.costCenterId, flag.scope, flag.month)) || null;
        return { ...flag, account: labels.get(keyOf(flag.accountId, flag.costCenterId)) || null, explanation, explained: Boolean(explanation && explanation.status === 'explained') };
      });
      res.json({
        forecastId: id, budgetId: forecast.budget_id, year, ...result,
        accounts: result.accounts.map((row) => ({ ...row, account: labels.get(keyOf(row.accountId, row.costCenterId)) || null })),
        needsExplanation,
        unexplained: needsExplanation.filter((flag) => !flag.explained).length,
        warnings: forecast.budget_id ? warnings : [...warnings, 'This forecast has no budget, so every budget figure is 0'],
      });
    } catch (error) {
      sendError(res, error);
    }
  });

  // ---- Variance explanations ------------------------------------------------------------------------

  app.get('/rolling-budget/explanations', async (req, res) => {
    try {
      const budgetId = parseId(req.query.budget_id, 'budget id');
      let query = accounting(req).from('budget_variance_explanations').select('*')
        .eq('tenant_id', req.tenantId).eq('budget_id', budgetId);
      if (req.query.status) {
        if (!STATUSES.includes(req.query.status)) throw badRequest(`status must be one of ${STATUSES.join(', ')}`);
        query = query.eq('status', req.query.status);
      }
      const { data, error } = await query.order('month').limit(1000);
      if (error) throw error;
      res.json(data || []);
    } catch (error) {
      sendError(res, error);
    }
  });

  // Saves (or replaces) the explanation for one account / cost centre / scope / month of a budget
  app.post('/rolling-budget/explanations', async (req, res) => {
    try {
      const body = req.body || {};
      const budgetId = parseId(body.budget_id, 'budget id');
      const forecastId = parseOptionalId(body.forecast_id, 'forecast id');
      const accountId = parseId(body.account_id, 'account id');
      const centreId = parseOptionalId(body.cost_center_id, 'cost centre id');
      if (!SCOPES.includes(body.scope)) throw badRequest(`scope must be one of ${SCOPES.join(', ')}`);
      const status = body.status === undefined ? 'explained' : body.status;
      if (!STATUSES.includes(status)) throw badRequest(`status must be one of ${STATUSES.join(', ')}`);
      const row = {
        budget_id: budgetId, forecast_id: forecastId, account_id: accountId, cost_center_id: centreId,
        scope: body.scope, month: toDate(parseMonth(body.month, 'month')),
        explanation: parseText(body.explanation, 'Explanation', MAX_TEXT), status,
        owner_id: parseOptionalId(body.owner_id, 'owner id'),
        variance_amount: parseNumber(body.variance_amount, 'variance_amount', -1e12, 1e12, { optional: true }),
        variance_pct: parseNumber(body.variance_pct, 'variance_pct', -1e7, 1e7, { optional: true }),
      };
      await assertBudget(req, budgetId);
      if (forecastId) await loadForecast(req, forecastId);
      await assertAccounts(req, [accountId]);
      await assertCentres(req, [centreId]);

      let existing = accounting(req).from('budget_variance_explanations').select('id')
        .eq('tenant_id', req.tenantId).eq('budget_id', budgetId).eq('account_id', accountId)
        .eq('scope', row.scope).eq('month', row.month);
      existing = centreId ? existing.eq('cost_center_id', centreId) : existing.is('cost_center_id', null);
      const found = await existing.maybeSingle();
      if (found.error) throw found.error;
      const write = found.data
        ? accounting(req).from('budget_variance_explanations').update({ ...row, updated_at: new Date().toISOString() })
          .eq('id', found.data.id).eq('tenant_id', req.tenantId).select()
        : accounting(req).from('budget_variance_explanations').insert([{ tenant_id: req.tenantId, ...row }]).select();
      const { data, error } = await write;
      if (error) throw error;
      res.status(found.data ? 200 : 201).json(data[0]);
    } catch (error) {
      sendError(res, error);
    }
  });

  app.patch('/rolling-budget/explanations/:id', async (req, res) => {
    try {
      const id = parseId(req.params.id, 'explanation id');
      const body = req.body || {};
      const updates = {};
      if (body.explanation !== undefined) updates.explanation = parseText(body.explanation, 'Explanation', MAX_TEXT);
      if (body.status !== undefined) {
        if (!STATUSES.includes(body.status)) throw badRequest(`status must be one of ${STATUSES.join(', ')}`);
        updates.status = body.status;
      }
      if (body.owner_id !== undefined) updates.owner_id = parseOptionalId(body.owner_id, 'owner id');
      if (!Object.keys(updates).length) throw badRequest('Nothing to change');
      const { data, error } = await accounting(req).from('budget_variance_explanations')
        .update({ ...updates, updated_at: new Date().toISOString() })
        .eq('id', id).eq('tenant_id', req.tenantId).select();
      if (error) throw error;
      if (!data.length) throw notFound('Explanation not found');
      res.json(data[0]);
    } catch (error) {
      sendError(res, error);
    }
  });

  app.delete('/rolling-budget/explanations/:id', async (req, res) => {
    try {
      const id = parseId(req.params.id, 'explanation id');
      const { data, error } = await accounting(req).from('budget_variance_explanations')
        .delete().eq('id', id).eq('tenant_id', req.tenantId).select('id');
      if (error) throw error;
      if (!data.length) throw notFound('Explanation not found');
      res.status(204).end();
    } catch (error) {
      sendError(res, error);
    }
  });

  // ---- Zero-based budgeting: decision packages ------------------------------------------------------

  const parsePackage = (body, partial) => {
    const out = {};
    const given = (key) => body[key] !== undefined;
    if (!partial || given('account_id')) out.account_id = parseId(body.account_id, 'account id');
    if (!partial || given('cost_center_id')) out.cost_center_id = parseOptionalId(body.cost_center_id, 'cost centre id');
    if (!partial || given('name')) out.name = parseText(body.name, 'Package name');
    if (!partial || given('level')) {
      if (!LEVELS.includes(body.level)) throw badRequest('level must be base or incremental');
      out.level = body.level;
    }
    if (!partial || given('priority_rank')) out.priority_rank = parseNumber(body.priority_rank, 'priority_rank', 1, 100000, { integer: true });
    if (!partial || given('amount')) out.amount = parseNumber(body.amount, 'amount', 0, 1e12);
    if (!partial || given('justification')) out.justification = parseText(body.justification, 'Justification', MAX_JUSTIFICATION);
    return out;
  };

  const loadPackages = async (req, budgetId) => {
    const { data, error } = await accounting(req).from('budget_decision_packages').select('*')
      .eq('tenant_id', req.tenantId).eq('budget_id', budgetId).order('priority_rank').order('name');
    if (error) throw error;
    return data || [];
  };

  app.get('/rolling-budget/budgets/:budgetId/packages', async (req, res) => {
    try {
      const budgetId = parseId(req.params.budgetId, 'budget id');
      await assertBudget(req, budgetId);
      res.json(await loadPackages(req, budgetId));
    } catch (error) {
      sendError(res, error);
    }
  });

  // Body: fund_up_to (amount available), allow_skip (default false = stop at the cut-off line)
  app.post('/rolling-budget/budgets/:budgetId/packages/rank', async (req, res) => {
    try {
      const budgetId = parseId(req.params.budgetId, 'budget id');
      const body = req.body || {};
      const fundUpTo = parseNumber(body.fund_up_to, 'fund_up_to', 0, 1e12);
      await assertBudget(req, budgetId);
      const packages = await loadPackages(req, budgetId);
      const result = rankPackages(packages.map((p) => ({
        id: p.id, lineKey: keyOf(p.account_id, p.cost_center_id), level: p.level, priority: p.priority_rank, amount: Number(p.amount),
      })), fundUpTo, { allowSkip: parseBool(body.allow_skip) });
      const byId = new Map(packages.map((p) => [p.id, p]));
      res.json({
        budgetId, ...result,
        ranked: result.ranked.map((row) => {
          const p = byId.get(row.id);
          return { ...row, name: p.name, accountId: p.account_id, costCenterId: p.cost_center_id, justification: p.justification };
        }),
      });
    } catch (error) {
      sendError(res, error);
    }
  });

  app.post('/rolling-budget/budgets/:budgetId/packages', async (req, res) => {
    try {
      const budgetId = parseId(req.params.budgetId, 'budget id');
      const row = parsePackage(req.body || {}, false);
      await assertBudget(req, budgetId);
      await assertAccounts(req, [row.account_id]);
      await assertCentres(req, [row.cost_center_id]);
      const { data, error } = await accounting(req).from('budget_decision_packages')
        .insert([{ tenant_id: req.tenantId, budget_id: budgetId, ...row }]).select();
      if (error) throw error;
      res.status(201).json(data[0]);
    } catch (error) {
      sendError(res, error);
    }
  });

  app.put('/rolling-budget/packages/:id', async (req, res) => {
    try {
      const id = parseId(req.params.id, 'package id');
      const updates = parsePackage(req.body || {}, true);
      if (!Object.keys(updates).length) throw badRequest('Nothing to change');
      if (updates.account_id) await assertAccounts(req, [updates.account_id]);
      if (updates.cost_center_id) await assertCentres(req, [updates.cost_center_id]);
      const { data, error } = await accounting(req).from('budget_decision_packages')
        .update({ ...updates, updated_at: new Date().toISOString() })
        .eq('id', id).eq('tenant_id', req.tenantId).select();
      if (error) throw error;
      if (!data.length) throw notFound('Decision package not found');
      res.json(data[0]);
    } catch (error) {
      sendError(res, error);
    }
  });

  app.delete('/rolling-budget/packages/:id', async (req, res) => {
    try {
      const id = parseId(req.params.id, 'package id');
      const { data, error } = await accounting(req).from('budget_decision_packages')
        .delete().eq('id', id).eq('tenant_id', req.tenantId).select('id');
      if (error) throw error;
      if (!data.length) throw notFound('Decision package not found');
      res.status(204).end();
    } catch (error) {
      sendError(res, error);
    }
  });
};
