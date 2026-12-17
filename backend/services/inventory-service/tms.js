// Transportation management endpoints: carrier rate cards, rate shopping and delivery route optimisation.
// The rules are in ./tms-calc.js; this file reads the request, talks to inventory.tms_rate_cards and
// inventory.tms_route_plans (migration 6240) and sends the answer back.
// "Today" (the default ship date) is always the server's date.
const { normaliseRateCard, shopRates, optimiseRoute } = require('./tms-calc');
const { sendPlanError } = require('./warehouse-route-errors');

const MAX_RATE_CARDS = 500;
const MAX_ROUTE_ROWS = 200;
const RATE_CARD_COLUMNS = 'id, carrier, service, zones, distance_bands, weight_breaks, base_fee, min_charge, '
  + 'fuel_surcharge_pct, transit_days, volumetric_divisor, currency, is_active, created_at, updated_at';
const ROUTE_LIST_COLUMNS = 'id, name, vehicle, route_date, total_km, estimated_minutes, total_load_kg, capacity_kg, over_capacity, created_at';

const userError = (message) => Object.assign(new Error(message), { status: 400 });
const notFound = () => Object.assign(new Error('Not found'), { status: 404 });

const todayUtc = () => new Date().toISOString().slice(0, 10);

const optionalText = (value, label, max = 200) => {
  if (value == null || value === '') return null;
  if (typeof value !== 'string') throw userError(`${label} must be text`);
  const text = value.trim();
  if (text.length > max) throw userError(`${label} is too long`);
  return text || null;
};

// Body -> columns. The calc checks the numbers and bands; this adds the fields only the database keeps.
const rateCardRow = (body) => {
  const card = normaliseRateCard(body || {});
  const { id, ...columns } = card;
  const currency = optionalText(body.currency, 'Currency', 3);
  return {
    ...columns,
    currency: currency ? currency.toUpperCase() : null,
    is_active: body.is_active !== false
  };
};

const readDate = (value, label) => {
  if (value == null || value === '') return null;
  if (typeof value !== 'string' || !/^\d{4}-\d{2}-\d{2}$/.test(value)) throw userError(`${label} must be a date like 2026-12-31`);
  return value;
};

module.exports = function register(app, { sendError, UUID }) {
  const fail = (res, error) => sendPlanError(res, sendError, error);
  const rateCards = (req) => req.db.schema('inventory').from('tms_rate_cards');
  const routePlans = (req) => req.db.schema('inventory').from('tms_route_plans');
  const checkId = (id) => {
    if (!UUID.test(id || '')) throw notFound();
  };

  // ------------------------------------------------------------ rate cards

  app.get('/tms/rate-cards', async (req, res) => {
    try {
      let query = rateCards(req).select(RATE_CARD_COLUMNS).eq('tenant_id', req.tenantId);
      if (req.query.active === 'true') query = query.eq('is_active', true);
      const { data, error } = await query.order('carrier').order('service').limit(MAX_RATE_CARDS);
      if (error) throw error;
      res.json(data || []);
    } catch (error) {
      fail(res, error);
    }
  });

  app.get('/tms/rate-cards/:id', async (req, res) => {
    try {
      checkId(req.params.id);
      const { data, error } = await rateCards(req).select(RATE_CARD_COLUMNS)
        .eq('id', req.params.id).eq('tenant_id', req.tenantId).maybeSingle();
      if (error) throw error;
      if (!data) throw notFound();
      res.json(data);
    } catch (error) {
      fail(res, error);
    }
  });

  app.post('/tms/rate-cards', async (req, res) => {
    try {
      const row = rateCardRow(req.body);
      const { data, error } = await rateCards(req)
        .insert({ ...row, tenant_id: req.tenantId })
        .select(RATE_CARD_COLUMNS)
        .single();
      if (error) throw error;
      res.status(201).json(data);
    } catch (error) {
      fail(res, error);
    }
  });

  app.put('/tms/rate-cards/:id', async (req, res) => {
    try {
      checkId(req.params.id);
      const row = rateCardRow(req.body);
      const { data, error } = await rateCards(req)
        .update({ ...row, updated_at: new Date().toISOString() })
        .eq('id', req.params.id)
        .eq('tenant_id', req.tenantId)
        .select(RATE_CARD_COLUMNS)
        .maybeSingle();
      if (error) throw error;
      if (!data) throw notFound();
      res.json(data);
    } catch (error) {
      fail(res, error);
    }
  });

  app.delete('/tms/rate-cards/:id', async (req, res) => {
    try {
      checkId(req.params.id);
      const { data, error } = await rateCards(req).delete()
        .eq('id', req.params.id).eq('tenant_id', req.tenantId).select('id');
      if (error) throw error;
      if (!data?.length) throw notFound();
      res.status(204).end();
    } catch (error) {
      fail(res, error);
    }
  });

  // ------------------------------------------------------------ rate shopping

  // Quote a shipment against the company's active rate cards (or just the ones named in rate_card_ids).
  // Nothing is saved.
  app.post('/tms/rate-shop', async (req, res) => {
    try {
      const body = req.body || {};
      const ids = body.rate_card_ids;
      if (ids != null && (!Array.isArray(ids) || ids.length > MAX_RATE_CARDS || ids.some((id) => !UUID.test(id || '')))) {
        throw userError('rate_card_ids must be a list of rate card ids');
      }
      let query = rateCards(req).select(RATE_CARD_COLUMNS).eq('tenant_id', req.tenantId).eq('is_active', true);
      if (ids?.length) query = query.in('id', ids);
      const { data, error } = await query.limit(MAX_RATE_CARDS);
      if (error) throw error;

      const shipment = { ...body, ship_date: readDate(body.ship_date, 'Ship date') || todayUtc() };
      res.json(shopRates(data || [], shipment));
    } catch (error) {
      fail(res, error);
    }
  });

  // ------------------------------------------------------------ routes

  // Optimise one vehicle's stops. With save: true (and a name) the plan is kept in tms_route_plans.
  app.post('/tms/routes/optimize', async (req, res) => {
    try {
      const body = req.body || {};
      const plan = optimiseRoute(body);
      if (body.save !== true) return res.json(plan);

      const name = optionalText(body.name, 'Route name');
      if (!name) throw userError('Give the route a name to save it');
      const { data, error } = await routePlans(req)
        .insert({
          tenant_id: req.tenantId,
          name,
          vehicle: optionalText(body.vehicle, 'Vehicle'),
          route_date: readDate(body.route_date, 'Route date'),
          depot: { lat: body.depot.lat, lng: body.depot.lng },
          stops: plan.stops,
          total_km: plan.total_km,
          estimated_minutes: plan.estimated_minutes,
          total_load_kg: plan.total_load_kg,
          capacity_kg: plan.capacity_kg,
          over_capacity: plan.over_capacity,
          warnings: plan.warnings,
          inputs: {
            stops: body.stops,
            return_to_depot: plan.return_to_depot,
            speed_kmh: plan.speed_kmh,
            start_time: body.start_time || null
          }
        })
        .select('id')
        .single();
      if (error) throw error;
      return res.status(201).json({ ...plan, id: data.id, name });
    } catch (error) {
      return fail(res, error);
    }
  });

  app.get('/tms/routes', async (req, res) => {
    try {
      const { data, error } = await routePlans(req).select(ROUTE_LIST_COLUMNS)
        .eq('tenant_id', req.tenantId)
        .order('created_at', { ascending: false })
        .limit(MAX_ROUTE_ROWS);
      if (error) throw error;
      res.json(data || []);
    } catch (error) {
      fail(res, error);
    }
  });

  app.get('/tms/routes/:id', async (req, res) => {
    try {
      checkId(req.params.id);
      const { data, error } = await routePlans(req).select('*')
        .eq('id', req.params.id).eq('tenant_id', req.tenantId).maybeSingle();
      if (error) throw error;
      if (!data) throw notFound();
      res.json(data);
    } catch (error) {
      fail(res, error);
    }
  });

  app.delete('/tms/routes/:id', async (req, res) => {
    try {
      checkId(req.params.id);
      const { data, error } = await routePlans(req).delete()
        .eq('id', req.params.id).eq('tenant_id', req.tenantId).select('id');
      if (error) throw error;
      if (!data?.length) throw notFound();
      res.status(204).end();
    } catch (error) {
      fail(res, error);
    }
  });
};
