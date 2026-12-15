// Compensation planning: pay equity audit and raise-budget scenarios. Rules only, no model calls.
// Pay, grades, bands, gender and ratings come from hr.pay_equity_source (6290), which only owners and admins can run,
// so nobody else gets individual pay through these routes. Bands are managed by the existing comp.save_grade RPC.
// Needs the service middleware to set req.tenantId and req.db (signed-in user's client), as hr-service does.
const calc = require('./pay-equity-calc');

const GROUP_BY = ['job_title', 'grade', 'department', 'job_title_grade'];
const MAX_LIST = 100;
const MAX_COMPARE = 5;
const MAX_OVERRIDES = 10000;
const ATTRIBUTE_NAME = /^[a-z][a-z0-9_]{0,39}$/;
const LIST_FIELDS_AUDIT = 'id, name, group_by, attribute, reference, min_group_size, outlier_pct, currency, headcount, outlier_count, created_at';
const LIST_FIELDS_SCENARIO = 'id, name, method, group_by, attribute, currency, budget, total_cost, headcount, created_at';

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

  const groupByOf = (value) => {
    const groupBy = value === undefined || value === null || value === '' ? 'job_title' : value;
    if (!GROUP_BY.includes(groupBy)) throw badRequest(`Choose how to group comparable roles: ${GROUP_BY.join(', ')}`);
    return groupBy;
  };

  const attributeOf = (value) => {
    const attribute = value === undefined || value === null || value === '' ? 'gender' : String(value).trim().toLowerCase();
    if (!ATTRIBUTE_NAME.test(attribute)) throw badRequest('Name the attribute with letters, numbers and _ only');
    return attribute;
  };

  // { employee_id: value } sent by the caller, e.g. a grouping that is not stored in HR
  const overrides = (value, label, parse) => {
    if (value === undefined || value === null) return new Map();
    if (typeof value !== 'object' || Array.isArray(value)) throw badRequest(`Send ${label} as { employee id: value }`);
    const entries = Object.entries(value);
    if (entries.length > MAX_OVERRIDES) throw badRequest(`Send ${label} for up to ${MAX_OVERRIDES} people`);
    return new Map(entries.map(([key, raw]) => {
      if (!UUID.test(key)) throw badRequest(`Send ${label} keyed by employee id`);
      return [key, parse(raw)];
    }));
  };

  const attributeValue = (raw) => {
    if (raw === null || raw === '') return null;
    if (typeof raw !== 'string' && typeof raw !== 'number') throw badRequest('Each attribute value must be text');
    return String(raw).trim().slice(0, 60) || null;
  };

  const ratingValue = (raw) => {
    if (raw === null || raw === '') return null;
    const rating = Number(raw);
    if (!Number.isInteger(rating) || rating < 1 || rating > 5) throw badRequest('Ratings go from 1 to 5');
    return rating;
  };

  const source = async (req) => {
    const { data, error } = await hr(req).rpc('pay_equity_source', { p_tenant: req.tenantId });
    if (error) throw error;
    return { currency: data?.currency || null, people: data?.people || [], bands: data?.bands || [] };
  };

  // Pay in the base currency; a grade with a band only in another currency is passed through so the calc rejects it
  const bandFor = (bands, gradeId, currency) => {
    const forGrade = bands.filter((band) => band.grade_id === gradeId);
    const chosen = forGrade.find((band) => band.currency === currency) || forGrade[0];
    return chosen ? { min: chosen.min, mid: chosen.mid, max: chosen.max, currency: chosen.currency } : null;
  };

  const groupKey = (person, groupBy) => {
    const title = person.job_title || 'No job title';
    const grade = person.grade_code || 'No grade';
    if (groupBy === 'grade') return grade;
    if (groupBy === 'department') return person.department || 'No department';
    if (groupBy === 'job_title_grade') return `${title} / ${grade}`;
    return title;
  };

  // Reads the company's pay and turns it into calc input, with the caller's overrides applied
  const loadEmployees = async (req, body) => {
    const groupBy = groupByOf(body.group_by);
    const attribute = attributeOf(body.attribute);
    const attributes = overrides(body.attributes, 'attributes', attributeValue);
    const ratings = overrides(body.ratings, 'ratings', ratingValue);
    if (attribute !== 'gender' && attributes.size === 0) {
      throw badRequest(`Send each person's ${attribute} in attributes, as only gender is stored in HR`);
    }
    const data = await source(req);
    if (!data.currency) throw badRequest('Set the company base currency first');
    const employees = calc.normalizeEmployees(data.people.map((person) => ({
      id: person.employee_id,
      salary: person.annual,
      currency: data.currency,
      group: groupKey(person, groupBy),
      attribute: attributes.has(person.employee_id)
        ? attributes.get(person.employee_id)
        : (attribute === 'gender' ? person.gender : null),
      band: person.grade_id ? bandFor(data.bands, person.grade_id, data.currency) : null,
      rating: ratings.has(person.employee_id) ? ratings.get(person.employee_id) : person.rating
    })));
    return { employees, groupBy, attribute };
  };

  const auditOptions = (body) => ({
    reference: body.reference,
    minGroupSize: body.min_group_size,
    outlierPct: body.outlier_pct
  });

  const list = async (req, table, fields) => {
    const { data, error } = await hr(req).from(table).select(fields)
      .eq('tenant_id', req.tenantId)
      .order('created_at', { ascending: false })
      .limit(MAX_LIST);
    if (error) throw error;
    return data || [];
  };

  const getOne = async (req, table, id, label) => {
    const { data, error } = await hr(req).from(table).select('*')
      .eq('tenant_id', req.tenantId).eq('id', uuid(id, `${label} not found`)).maybeSingle();
    if (error) throw error;
    if (!data) throw notFound(`${label} not found`);
    return data;
  };

  const removeOne = async (req, table, id, label) => {
    const { data, error } = await hr(req).from(table).delete()
      .eq('tenant_id', req.tenantId).eq('id', uuid(id, `${label} not found`)).select('id');
    if (error) throw error;
    if (!data || data.length === 0) throw notFound(`${label} not found`);
  };

  // Grades and their bands, as stored by comp.save_grade
  app.get('/pay-equity/bands', async (req, res) => {
    try {
      const data = await source(req);
      res.json({ currency: data.currency, bands: data.bands });
    } catch (error) {
      sendError(res, error);
    }
  });

  // Run the audit. With save: true it is kept and returned with its id.
  app.post('/pay-equity/audit', async (req, res) => {
    try {
      const body = req.body || {};
      const { employees, groupBy, attribute } = await loadEmployees(req, body);
      const result = calc.auditEquity(employees, auditOptions(body));
      const report = { group_by: groupBy, attribute, ...result };
      if (body.save !== true) return res.json(report);

      const { data, error } = await hr(req).from('pay_equity_audits').insert({
        tenant_id: req.tenantId,
        name: name(body.name, `Pay equity ${new Date().toISOString().slice(0, 10)}`),
        group_by: groupBy,
        attribute,
        reference: result.reference,
        min_group_size: result.min_group_size,
        outlier_pct: result.outlier_pct,
        currency: result.currency,
        headcount: result.headcount,
        outlier_count: result.outliers.length,
        result: report
      }).select(LIST_FIELDS_AUDIT).single();
      if (error) throw error;
      res.status(201).json({ ...data, result: report });
    } catch (error) {
      sendError(res, error);
    }
  });

  app.get('/pay-equity/audits', async (req, res) => {
    try {
      res.json(await list(req, 'pay_equity_audits', LIST_FIELDS_AUDIT));
    } catch (error) {
      sendError(res, error);
    }
  });

  app.get('/pay-equity/audits/:id', async (req, res) => {
    try {
      res.json(await getOne(req, 'pay_equity_audits', req.params.id, 'Audit'));
    } catch (error) {
      sendError(res, error);
    }
  });

  app.delete('/pay-equity/audits/:id', async (req, res) => {
    try {
      await removeOne(req, 'pay_equity_audits', req.params.id, 'Audit');
      res.json({ success: true });
    } catch (error) {
      sendError(res, error);
    }
  });

  // Model a raise budget. Preview by default; save: true keeps it for comparing.
  app.post('/pay-equity/scenarios/run', async (req, res) => {
    try {
      const body = req.body || {};
      const { employees, groupBy, attribute } = await loadEmployees(req, body);
      const result = calc.runScenario(employees, {
        method: body.method,
        budget: body.budget,
        pct: body.pct,
        matrix: body.matrix,
        then: body.then,
        reference: body.reference,
        minGroupSize: body.min_group_size
      });
      const report = { group_by: groupBy, attribute, ...result };
      if (body.save !== true) return res.json(report);

      const { data, error } = await hr(req).from('comp_scenarios').insert({
        tenant_id: req.tenantId,
        name: name(body.name, `Raise scenario ${new Date().toISOString().slice(0, 10)}`),
        method: result.method,
        group_by: groupBy,
        attribute,
        currency: result.currency,
        budget: result.budget,
        total_cost: result.total_cost,
        headcount: result.headcount,
        settings: result.settings,
        result: report
      }).select(LIST_FIELDS_SCENARIO).single();
      if (error) throw error;
      res.status(201).json({ ...data, result: report });
    } catch (error) {
      sendError(res, error);
    }
  });

  app.get('/pay-equity/scenarios', async (req, res) => {
    try {
      res.json(await list(req, 'comp_scenarios', LIST_FIELDS_SCENARIO));
    } catch (error) {
      sendError(res, error);
    }
  });

  // ?ids=a,b[,c...] — before /:id so "compare" is not read as an id
  app.get('/pay-equity/scenarios/compare', async (req, res) => {
    try {
      const raw = typeof req.query?.ids === 'string' ? req.query.ids : '';
      const ids = [...new Set(raw.split(',').map((item) => item.trim()).filter(Boolean))];
      if (ids.length < 2 || ids.length > MAX_COMPARE) throw badRequest(`Choose 2 to ${MAX_COMPARE} scenarios to compare`);
      ids.forEach((item) => uuid(item, 'Scenario not found'));

      const { data, error } = await hr(req).from('comp_scenarios').select('id, name, result')
        .eq('tenant_id', req.tenantId).in('id', ids);
      if (error) throw error;
      if ((data || []).length !== ids.length) throw notFound('Scenario not found');
      const ordered = ids.map((item) => data.find((row) => row.id === item));
      res.json(calc.compareScenarios(ordered));
    } catch (error) {
      sendError(res, error);
    }
  });

  app.get('/pay-equity/scenarios/:id', async (req, res) => {
    try {
      res.json(await getOne(req, 'comp_scenarios', req.params.id, 'Scenario'));
    } catch (error) {
      sendError(res, error);
    }
  });

  app.delete('/pay-equity/scenarios/:id', async (req, res) => {
    try {
      await removeOne(req, 'comp_scenarios', req.params.id, 'Scenario');
      res.json({ success: true });
    } catch (error) {
      sendError(res, error);
    }
  });
};
