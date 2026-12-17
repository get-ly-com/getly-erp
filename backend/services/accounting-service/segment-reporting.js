// Segment reporting routes (ASC 280 / IFRS 8 style): group cost centres into reportable segments
// and show revenue/profit/assets by segment, reconciled back to the company total.
// Segments and the segment<->cost-centre mapping already live in the database
// (accounting.segments, accounting.segment_cost_centers) with their own SECURITY DEFINER RPCs
// (save_segment, delete_segment, segment_report) that do the significance-test maths and the
// role check: only owners/admins may create, rename or delete a segment; any tenant member may
// read the report. This file only validates input, calls those RPCs, and folds non-reportable
// segments into one "All other segments" line (see ./segment-reporting-calc.js).
const { validateSegmentName, validateCostCenterIds, aggregateOtherSegments } = require('./segment-reporting-calc');

const DATE = /^\d{4}-\d{2}-\d{2}$/;

module.exports = function registerSegmentReporting(app, { sendError, UUID }) {
  const accounting = (req) => req.db.schema('accounting');
  const badRequest = (message) => Object.assign(new Error(message), { status: 400 });
  const notFound = (message) => Object.assign(new Error(message), { status: 404 });

  const parseId = (value, label) => {
    if (!UUID.test(String(value || ''))) throw badRequest(`Invalid ${label}`);
    return value;
  };

  const parsePeriod = (query) => {
    const { period_start: start, period_end: end } = query || {};
    if (!DATE.test(start || '') || !DATE.test(end || '')) throw badRequest('period_start and period_end must be YYYY-MM-DD');
    if (end < start) throw badRequest('period_end must be on or after period_start');
    return { start, end };
  };

  // Segments with their cost centres, plus the cost centres not yet assigned to any segment
  // (so the UI can show what is still missing from the segment map).
  app.get('/segments', async (req, res) => {
    try {
      const [segments, costCenters] = await Promise.all([
        accounting(req).from('segments').select('id, name, created_at').eq('tenant_id', req.tenantId).order('name'),
        accounting(req).from('cost_centers').select('id, code, name, is_active, segment_cost_centers(segment_id)')
          .eq('tenant_id', req.tenantId).order('code'),
      ]);
      if (segments.error) throw segments.error;
      if (costCenters.error) throw costCenters.error;

      const centres = (costCenters.data || []).map((row) => ({
        id: row.id, code: row.code, name: row.name, isActive: row.is_active,
        segmentId: row.segment_cost_centers?.[0]?.segment_id || null,
      }));
      const bySegment = new Map();
      centres.forEach((centre) => {
        if (!centre.segmentId) return;
        if (!bySegment.has(centre.segmentId)) bySegment.set(centre.segmentId, []);
        bySegment.get(centre.segmentId).push({ id: centre.id, code: centre.code, name: centre.name });
      });

      res.json({
        segments: (segments.data || []).map((row) => ({
          id: row.id, name: row.name, createdAt: row.created_at,
          costCenters: bySegment.get(row.id) || [],
        })),
        unassignedCostCenters: centres.filter((centre) => !centre.segmentId),
      });
    } catch (error) {
      sendError(res, error);
    }
  });

  // Body: name, cost_center_ids. Creates when no id is given.
  const saveSegment = async (req, res, id) => {
    try {
      const body = req.body || {};
      const name = validateSegmentName(body.name);
      const costCenterIds = validateCostCenterIds(body.cost_center_ids, UUID);
      const { data, error } = await accounting(req).rpc('save_segment', {
        p_tenant: req.tenantId, p_segment: id, p_name: name, p_cost_centers: costCenterIds,
      });
      if (error) throw error;
      res.status(id ? 200 : 201).json({ id: data });
    } catch (error) {
      sendError(res, error);
    }
  };

  app.post('/segments', (req, res) => saveSegment(req, res, null));

  app.put('/segments/:id', (req, res) => saveSegment(req, res, parseId(req.params.id, 'segment id')));

  app.delete('/segments/:id', async (req, res) => {
    try {
      const id = parseId(req.params.id, 'segment id');
      const { error } = await accounting(req).rpc('delete_segment', { p_tenant: req.tenantId, p_segment: id });
      if (error) {
        if (/not found/i.test(error.message || '')) throw notFound('Segment not found');
        throw error;
      }
      res.status(204).end();
    } catch (error) {
      sendError(res, error);
    }
  });

  // Segment P&L and assets for a period, reconciled to the company total, with every segment
  // that fails the three 10% significance tests folded into one "All other segments" line.
  app.get('/segments/report', async (req, res) => {
    try {
      const period = parsePeriod(req.query);
      const { data, error } = await accounting(req).rpc('segment_report', {
        p_tenant: req.tenantId, p_from: period.start, p_to: period.end,
      });
      if (error) throw error;
      res.json(aggregateOtherSegments(data || {}));
    } catch (error) {
      sendError(res, error);
    }
  });
};
