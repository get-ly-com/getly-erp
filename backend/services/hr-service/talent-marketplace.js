// Talent marketplace routes: an internal opportunity board (hr.opportunities) -- a stretch project,
// an open role, or a temporary assignment that a manager posts -- and a simple express/withdraw
// interest flow (hr.opportunity_interest) for staff. Deterministic only: no matching algorithm, no
// ranking, no model calls.
// Tables were already live with 0 rows, RLS enabled but no policies and no grants, and no route
// anywhere in the repo. Migration 6422 adds the missing grants, read policy and owner/admin write
// policy (read access for open opportunities is new, not pre-existing like succession's).
// Needs the service middleware to set req.tenantId and req.db (signed-in user's client), as hr-service does.
const calc = require('./talent-marketplace-calc');

const MAX_LIST = 1000;

module.exports = function register(app, { sendError, UUID }) {
  const hr = (req) => req.db.schema('hr');
  const badRequest = (message) => Object.assign(new Error(message), { status: 400 });
  const notFound = (message) => Object.assign(new Error(message), { status: 404 });

  const pathId = (value, message) => {
    if (typeof value !== 'string' || !UUID.test(value)) throw notFound(message);
    return value;
  };

  const bodyId = (value, message) => {
    if (typeof value !== 'string' || !UUID.test(value)) throw badRequest(message);
    return value;
  };

  const optionalBodyId = (value, message) => (value === '' || value === null || value === undefined ? null : bodyId(value, message));

  const rows = async (query) => {
    const { data, error } = await query;
    if (error) throw error;
    return data || [];
  };

  const one = async (query, message) => {
    const { data, error } = await query.maybeSingle();
    if (error) throw error;
    if (!data) throw notFound(message);
    return data;
  };

  const assertInTenant = async (req, table, idValue, message) => {
    const { data, error } = await hr(req).from(table).select('id').eq('tenant_id', req.tenantId).eq('id', idValue).maybeSingle();
    if (error) throw error;
    if (!data) throw badRequest(message);
  };

  // The caller's own employee record in this tenant, via the existing hr.my_employee(p_tenant) function.
  const myEmployee = async (req) => {
    const { data, error } = await hr(req).rpc('my_employee', { p_tenant: req.tenantId });
    if (error) throw error;
    if (!data || !data.id) throw badRequest('You are not set up as an employee of this company');
    return data;
  };

  const pick = (body, rules) => {
    const out = {};
    Object.entries(rules).forEach(([key, check]) => {
      if (Object.prototype.hasOwnProperty.call(body, key)) out[key] = check(body[key]);
    });
    if (!Object.keys(out).length) throw badRequest('Nothing to change');
    return out;
  };

  // ---------------------------------------------------------------- opportunities

  const opportunityCreateRules = {
    title: calc.validateTitle,
    description: calc.validateDescription,
    kind: (value) => (value === undefined ? 'project' : calc.validateKind(value)),
    department_id: (value) => optionalBodyId(value, 'Choose a department from your company'),
    skill_ids: calc.validateSkillIds,
    hours_per_week: calc.validateHoursPerWeek,
    starts_on: (value) => calc.validateDate(value, 'Enter a valid start date'),
    closes_on: (value) => calc.validateDate(value, 'Enter a valid closing date')
  };

  const opportunityPatchRules = {
    ...opportunityCreateRules,
    status: calc.validateStatus
  };

  const OPPORTUNITY_FIELDS = '*, department:departments(id, name)';

  app.get('/opportunities', async (req, res) => {
    try {
      let query = hr(req).from('opportunities').select(OPPORTUNITY_FIELDS).eq('tenant_id', req.tenantId);
      // Database policy decides what each caller may actually see: owner/admin get every status,
      // everyone else only 'open' -- this is just an optional narrowing on top of that.
      if (req.query.status) query = query.eq('status', calc.validateStatus(req.query.status));
      res.json(await rows(query.order('created_at', { ascending: false }).limit(MAX_LIST)));
    } catch (error) {
      sendError(res, error);
    }
  });

  app.get('/opportunities/:id', async (req, res) => {
    try {
      const opportunityId = pathId(req.params.id, 'Opportunity not found');
      res.json(await one(hr(req).from('opportunities').select(OPPORTUNITY_FIELDS)
        .eq('tenant_id', req.tenantId).eq('id', opportunityId), 'Opportunity not found'));
    } catch (error) {
      sendError(res, error);
    }
  });

  app.post('/opportunities', async (req, res) => {
    try {
      const body = req.body || {};
      const departmentId = opportunityCreateRules.department_id(body.department_id);
      if (departmentId) await assertInTenant(req, 'departments', departmentId, 'Choose a department from your company');
      const data = await one(hr(req).from('opportunities').insert({
        tenant_id: req.tenantId,
        title: opportunityCreateRules.title(body.title),
        description: opportunityCreateRules.description(body.description),
        kind: opportunityCreateRules.kind(body.kind),
        department_id: departmentId,
        skill_ids: opportunityCreateRules.skill_ids(body.skill_ids),
        hours_per_week: opportunityCreateRules.hours_per_week(body.hours_per_week),
        starts_on: opportunityCreateRules.starts_on(body.starts_on),
        closes_on: opportunityCreateRules.closes_on(body.closes_on)
      }).select(OPPORTUNITY_FIELDS), 'Not saved');
      res.status(201).json(data);
    } catch (error) {
      sendError(res, error);
    }
  });

  app.patch('/opportunities/:id', async (req, res) => {
    try {
      const opportunityId = pathId(req.params.id, 'Opportunity not found');
      const patch = pick(req.body || {}, opportunityPatchRules);
      if ('department_id' in patch && patch.department_id) {
        await assertInTenant(req, 'departments', patch.department_id, 'Choose a department from your company');
      }
      const data = await one(hr(req).from('opportunities').update(patch)
        .eq('tenant_id', req.tenantId).eq('id', opportunityId).select(OPPORTUNITY_FIELDS), 'Opportunity not found');
      res.json(data);
    } catch (error) {
      sendError(res, error);
    }
  });

  app.post('/opportunities/:id/close', async (req, res) => {
    try {
      const opportunityId = pathId(req.params.id, 'Opportunity not found');
      const data = await one(hr(req).from('opportunities').update({ status: 'closed' })
        .eq('tenant_id', req.tenantId).eq('id', opportunityId).select(OPPORTUNITY_FIELDS), 'Opportunity not found');
      res.json(data);
    } catch (error) {
      sendError(res, error);
    }
  });

  // ---------------------------------------------------------------- interest

  const INTEREST_FIELDS = '*, employee:employees(id, first_name, last_name, job_title)';

  // Who is interested in an opportunity. Database policy limits this to owner/admin (the only ones
  // who can post an opportunity, so "the posting manager" is always covered) and, separately, an
  // employee's own row -- so this also works as "did I already express interest".
  app.get('/opportunities/:id/interest', async (req, res) => {
    try {
      const opportunityId = pathId(req.params.id, 'Opportunity not found');
      res.json(await rows(hr(req).from('opportunity_interest').select(INTEREST_FIELDS)
        .eq('tenant_id', req.tenantId).eq('opportunity_id', opportunityId)
        .order('created_at', { ascending: true }).limit(MAX_LIST)));
    } catch (error) {
      sendError(res, error);
    }
  });

  app.post('/opportunities/:id/interest', async (req, res) => {
    try {
      const opportunityId = pathId(req.params.id, 'Opportunity not found');
      await assertInTenant(req, 'opportunities', opportunityId, 'Opportunity not found');
      const employee = await myEmployee(req);
      const note = calc.validateNote((req.body || {}).note);
      const data = await one(hr(req).from('opportunity_interest').insert({
        tenant_id: req.tenantId,
        opportunity_id: opportunityId,
        employee_id: employee.id,
        note
      }).select(INTEREST_FIELDS), 'Not saved');
      res.status(201).json(data);
    } catch (error) {
      sendError(res, error);
    }
  });

  app.delete('/opportunities/:id/interest', async (req, res) => {
    try {
      const opportunityId = pathId(req.params.id, 'Opportunity not found');
      const employee = await myEmployee(req);
      await one(hr(req).from('opportunity_interest').delete()
        .eq('tenant_id', req.tenantId).eq('opportunity_id', opportunityId).eq('employee_id', employee.id)
        .select('opportunity_id'), 'You have not expressed interest in this opportunity');
      res.status(204).end();
    } catch (error) {
      sendError(res, error);
    }
  });
};
