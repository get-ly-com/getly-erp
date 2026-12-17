// Quality inspection routes: sampling plans, lot inspections and SPC control charts.
// The decisions live in ./quality-inspection-calc.js; this file validates requests and talks to the database.
const { validatePlan, decideLot, evaluateSpc } = require('./quality-inspection-calc');

const SPC_MAX_POINTS = 500;
const INSPECTION_PAGE = 200;

const badRequest = (message) => Object.assign(new Error(message), { status: 400 });
const notFound = (message) => Object.assign(new Error(message), { status: 404 });
const toNumber = (value) => (value === null || value === undefined ? null : Number(value));

const planView = (row) => ({
  id: row.id,
  name: row.name,
  itemId: row.item_id || null,
  stage: row.stage || null,
  characteristics: (row.plan_characteristics || [])
    .map((c) => ({ id: c.id, name: c.name, lsl: toNumber(c.lsl), usl: toNumber(c.usl) }))
    .sort((a, b) => a.name.localeCompare(b.name)),
  sampling: (row.plan_sampling_rules || [])
    .map((r) => ({ lotMin: r.lot_min, lotMax: r.lot_max, sampleSize: r.sample_size, acceptNumber: r.accept_number }))
    .sort((a, b) => a.lotMin - b.lotMin),
});

const PLAN_SELECT = 'id, name, item_id, stage, plan_characteristics(id, name, lsl, usl), plan_sampling_rules(lot_min, lot_max, sample_size, accept_number)';

module.exports = function registerQualityInspection(app, { sendError, UUID }) {
  const schema = (req) => req.db.schema('quality');

  const loadPlan = async (req, planId) => {
    const { data, error } = await schema(req).from('inspection_plans').select(PLAN_SELECT)
      .eq('tenant_id', req.tenantId)
      .eq('id', planId)
      .maybeSingle();
    if (error) throw error;
    if (!data) throw notFound('Plan not found');
    return planView(data);
  };

  app.get('/quality-inspection/plans', async (req, res) => {
    try {
      const itemId = req.query.item_id;
      if (itemId !== undefined && !UUID.test(itemId)) throw badRequest('Invalid item id');
      let query = schema(req).from('inspection_plans').select(PLAN_SELECT)
        .eq('tenant_id', req.tenantId)
        .order('name');
      if (itemId !== undefined) query = query.eq('item_id', itemId);
      const { data, error } = await query;
      if (error) throw error;
      res.json((data || []).map(planView));
    } catch (error) {
      sendError(res, error);
    }
  });

  app.post('/quality-inspection/plans', async (req, res) => {
    try {
      const plan = validatePlan(req.body || {});
      if (plan.itemId !== null && !UUID.test(plan.itemId)) throw badRequest('Invalid item id');
      const { data: planId, error } = await schema(req).rpc('save_inspection_plan', {
        p_tenant_id: req.tenantId,
        p_name: plan.name,
        p_item_id: plan.itemId,
        p_stage: plan.stage,
        p_characteristics: plan.characteristics,
        p_sampling: plan.sampling,
      });
      if (error?.code === '23505') throw badRequest('A plan with this name already exists');
      if (error) throw error;
      res.status(201).json(await loadPlan(req, planId));
    } catch (error) {
      sendError(res, error);
    }
  });

  app.post('/quality-inspection/plans/:id/inspections', async (req, res) => {
    try {
      if (!UUID.test(req.params.id)) throw badRequest('Invalid plan id');
      const body = req.body || {};
      const lotSize = Number(body.lot_size);
      if (!Number.isInteger(lotSize) || lotSize < 1) throw badRequest('Lot size must be a whole number of 1 or more');
      if (!Array.isArray(body.samples)) throw badRequest('Samples are required');

      const orderId = body.order_id;
      if (orderId !== undefined && orderId !== null && !UUID.test(orderId)) throw badRequest('Invalid order id');
      const receiptRef = typeof body.receipt_ref === 'string' && body.receipt_ref.trim() !== '' ? body.receipt_ref.trim() : null;

      const plan = await loadPlan(req, req.params.id);
      const samples = body.samples.map((sample) => ({ unitNo: Number(sample?.unit_no), measurements: sample?.measurements || {} }));
      if (samples.some((sample) => !Number.isInteger(sample.unitNo) || sample.unitNo < 1)) throw badRequest('Each sample needs a unit number of 1 or more');
      if (new Set(samples.map((sample) => sample.unitNo)).size !== samples.length) throw badRequest('Unit numbers must be unique within a lot');

      const result = decideLot({ sampling: plan.sampling, characteristics: plan.characteristics, lotSize, samples });
      const measurements = samples.flatMap((sample) => plan.characteristics.map((characteristic) => ({
        characteristicId: characteristic.id,
        unitNo: sample.unitNo,
        value: Number(sample.measurements[characteristic.id]),
      })));

      const { data: inspectionId, error } = await schema(req).rpc('save_lot_inspection', {
        p_tenant_id: req.tenantId,
        p_plan_id: plan.id,
        p_lot_ref: typeof body.lot_ref === 'string' ? body.lot_ref : null,
        p_order_id: orderId || null,
        p_receipt_ref: receiptRef,
        p_lot_size: lotSize,
        p_sample_size: result.sampleSize,
        p_accept_number: result.acceptNumber,
        p_defect_count: result.defectCount,
        p_defective_units: result.defectiveUnits,
        p_decision: result.decision,
        p_measurements: measurements,
      });
      if (error) throw error;
      res.status(201).json({
        id: inspectionId,
        plan_id: plan.id,
        order_id: orderId || null,
        receipt_ref: receiptRef,
        lot_size: lotSize,
        ...result,
      });
    } catch (error) {
      sendError(res, error);
    }
  });

  app.get('/quality-inspection/inspections', async (req, res) => {
    try {
      const planId = req.query.plan_id;
      const orderId = req.query.order_id;
      if (planId !== undefined && !UUID.test(planId)) throw badRequest('Invalid plan id');
      if (orderId !== undefined && !UUID.test(orderId)) throw badRequest('Invalid order id');
      let query = schema(req).from('inspections')
        .select('id, plan_id, lot_ref, order_id, receipt_ref, lot_size, sample_size, accept_number, defect_count, defective_units, decision, inspected_at')
        .eq('tenant_id', req.tenantId)
        .order('inspected_at', { ascending: false })
        .limit(INSPECTION_PAGE);
      if (planId !== undefined) query = query.eq('plan_id', planId);
      if (orderId !== undefined) query = query.eq('order_id', orderId);
      const { data, error } = await query;
      if (error) throw error;
      res.json(data || []);
    } catch (error) {
      sendError(res, error);
    }
  });

  app.get('/quality-inspection/spc/:characteristicId', async (req, res) => {
    try {
      const characteristicId = req.params.characteristicId;
      if (!UUID.test(characteristicId)) throw badRequest('Invalid characteristic id');

      const { data: characteristic, error: characteristicError } = await schema(req).from('plan_characteristics')
        .select('id, name, lsl, usl')
        .eq('tenant_id', req.tenantId)
        .eq('id', characteristicId)
        .maybeSingle();
      if (characteristicError) throw characteristicError;
      if (!characteristic) throw notFound('Characteristic not found');

      const { data, error } = await schema(req).from('inspection_measurements')
        .select('sequence_no, unit_no, value, inspection_id, measured_at')
        .eq('tenant_id', req.tenantId)
        .eq('characteristic_id', characteristicId)
        .order('sequence_no', { ascending: false })
        .limit(SPC_MAX_POINTS);
      if (error) throw error;

      const points = (data || []).reverse().map((row) => ({
        seq: Number(row.sequence_no),
        value: Number(row.value),
        unitNo: row.unit_no,
        inspectionId: row.inspection_id,
        measuredAt: row.measured_at,
      }));
      const chart = evaluateSpc(points.map((point) => point.value));
      res.json({
        characteristic: { id: characteristic.id, name: characteristic.name, lsl: toNumber(characteristic.lsl), usl: toNumber(characteristic.usl) },
        window: SPC_MAX_POINTS,
        points,
        ...chart,
      });
    } catch (error) {
      sendError(res, error);
    }
  });
};
