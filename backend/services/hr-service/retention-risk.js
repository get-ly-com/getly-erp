// Retention risk scoring: who is likely to leave, and why. Rules only, no model calls.
// Tenure, ratings, pay, moves and grievances come from hr.retention_risk_source (6362), which only
// owners and admins can run, so nobody else gets individual scores through these routes. Aggregate
// counts (how many high/medium/low, no names) were considered for viewers and accountants but left
// out: this stays owner/admin only end to end, the same split pay-equity (6290) already uses.
// Needs the service middleware to set req.tenantId and req.db (signed-in user's client), as hr-service does.
const calc = require('./retention-risk-calc');

const MAX_LIST = 100;
const LIST_FIELDS = 'id, name, headcount, scored, high_count, medium_count, low_count, average_score, created_at';

module.exports = function register(app, { sendError, UUID }) {
  const hr = (req) => req.db.schema('hr');
  const badRequest = (message) => Object.assign(new Error(message), { status: 400 });
  const notFound = (message) => Object.assign(new Error(message), { status: 404 });

  const uuid = (value, message) => {
    if (typeof value !== 'string' || !UUID.test(value)) throw notFound(message);
    return value;
  };

  const name = (value, fallback) => {
    const text = value === undefined || value === null ? fallback : String(value).trim();
    if (!text || text.length > 120) throw badRequest('Give it a name of up to 120 characters');
    return text;
  };

  // Pay in the base currency; a grade with a band only in another currency is passed through so the calc rejects it
  const bandFor = (bands, gradeId, currency) => {
    if (!gradeId) return null;
    const forGrade = bands.filter((band) => band.grade_id === gradeId);
    const chosen = forGrade.find((band) => band.currency === currency) || forGrade[0];
    return chosen ? { min: chosen.min, mid: chosen.mid, max: chosen.max, currency: chosen.currency } : null;
  };

  const source = async (req) => {
    const { data, error } = await hr(req).rpc('retention_risk_source', { p_tenant: req.tenantId });
    if (error) throw error;
    return { currency: data?.currency || null, people: data?.people || [], bands: data?.bands || [] };
  };

  const loadEmployees = async (req) => {
    const data = await source(req);
    const employees = calc.normalizeEmployees(data.people.map((person) => ({
      id: person.employee_id,
      name: person.name,
      job_title: person.job_title,
      start_date: person.start_date,
      currency: data.currency,
      annual: person.annual,
      band: bandFor(data.bands, person.grade_id, data.currency),
      ratings: person.ratings,
      last_move_date: person.last_move_date,
      open_grievance: person.open_grievance
    })));
    return employees;
  };

  // Run the score. With save: true it is kept and returned with its id.
  app.post('/retention-risk/score', async (req, res) => {
    try {
      const body = req.body || {};
      const employees = await loadEmployees(req);
      const result = calc.scoreEmployees(employees);
      if (body.save !== true) return res.json(result);

      const { data, error } = await hr(req).from('retention_risk_runs').insert({
        tenant_id: req.tenantId,
        name: name(body.name, `Retention risk ${new Date().toISOString().slice(0, 10)}`),
        headcount: result.headcount,
        scored: result.scored,
        high_count: result.high,
        medium_count: result.medium,
        low_count: result.low,
        average_score: result.average_score,
        result
      }).select(LIST_FIELDS).single();
      if (error) throw error;
      res.status(201).json({ ...data, result });
    } catch (error) {
      sendError(res, error);
    }
  });

  app.get('/retention-risk/runs', async (req, res) => {
    try {
      const { data, error } = await hr(req).from('retention_risk_runs').select(LIST_FIELDS)
        .eq('tenant_id', req.tenantId)
        .order('created_at', { ascending: false })
        .limit(MAX_LIST);
      if (error) throw error;
      res.json(data || []);
    } catch (error) {
      sendError(res, error);
    }
  });

  app.get('/retention-risk/runs/:id', async (req, res) => {
    try {
      const { data, error } = await hr(req).from('retention_risk_runs').select('*')
        .eq('tenant_id', req.tenantId).eq('id', uuid(req.params.id, 'Run not found')).maybeSingle();
      if (error) throw error;
      if (!data) throw notFound('Run not found');
      res.json(data);
    } catch (error) {
      sendError(res, error);
    }
  });

  app.delete('/retention-risk/runs/:id', async (req, res) => {
    try {
      const { data, error } = await hr(req).from('retention_risk_runs').delete()
        .eq('tenant_id', req.tenantId).eq('id', uuid(req.params.id, 'Run not found')).select('id');
      if (error) throw error;
      if (!data || data.length === 0) throw notFound('Run not found');
      res.json({ success: true });
    } catch (error) {
      sendError(res, error);
    }
  });
};
