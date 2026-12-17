// Succession planning routes: a key-role register (hr.key_roles) with a bench of possible successors
// per role (hr.successors), and a bench-strength report. Rules only, no model calls.
// Tables were already live with seed rows but no write policy and no route anywhere in the repo;
// migration 6410 adds the missing owner/admin INSERT/UPDATE/DELETE policies (read access is unchanged,
// still the existing broader hr.view policy). The database enforces who may write; this file does not
// re-check roles itself, same as every other route in this service.
// Needs the service middleware to set req.tenantId and req.db (signed-in user's client), as hr-service does.
const calc = require('./succession-calc');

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

  const text = (value, { max, message, required = false }) => {
    if (value === undefined || value === null || (typeof value === 'string' && value.trim() === '')) {
      if (required) throw badRequest(message);
      return null;
    }
    if (typeof value !== 'string' || value.trim().length > max) throw badRequest(message);
    return value.trim();
  };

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

  const create = async (req, res, table, record) => {
    const data = await one(hr(req).from(table).insert({ ...record, tenant_id: req.tenantId }).select('*'), 'Not saved');
    res.status(201).json(data);
  };

  const update = async (req, res, table, idValue, patch, message) => {
    const data = await one(hr(req).from(table)
      .update({ ...patch, updated_at: new Date().toISOString() })
      .eq('tenant_id', req.tenantId).eq('id', idValue).select('*'), message);
    res.json(data);
  };

  const remove = async (req, res, table, idValue, message) => {
    await one(hr(req).from(table).delete().eq('tenant_id', req.tenantId).eq('id', idValue).select('id'), message);
    res.status(204).end();
  };

  const pick = (body, rules) => {
    const out = {};
    Object.entries(rules).forEach(([key, check]) => {
      if (Object.prototype.hasOwnProperty.call(body, key)) out[key] = check(body[key]);
    });
    if (!Object.keys(out).length) throw badRequest('Nothing to change');
    return out;
  };

  // ---------------------------------------------------------------- key roles

  const keyRoleRules = {
    title: (value) => text(value, { max: 120, message: 'Name the role (up to 120 characters)', required: true }),
    incumbent_id: (value) => optionalBodyId(value, 'Choose a person from your company'),
    criticality: calc.validateCriticality,
    incumbent_flight_risk: (value) => (value === null || value === undefined ? null : calc.validateFlightRisk(value)),
    notes: (value) => text(value, { max: 2000, message: 'Keep notes under 2000 characters' }),
    is_active: (value) => value === true || value === false ? value : true
  };

  app.get('/succession/key-roles', async (req, res) => {
    try {
      res.json(await rows(hr(req).from('key_roles').select('*, incumbent:employees(id, first_name, last_name, job_title)')
        .eq('tenant_id', req.tenantId).order('title', { ascending: true }).limit(MAX_LIST)));
    } catch (error) {
      sendError(res, error);
    }
  });

  app.post('/succession/key-roles', async (req, res) => {
    try {
      const body = req.body || {};
      const incumbentId = keyRoleRules.incumbent_id(body.incumbent_id);
      if (incumbentId) await assertInTenant(req, 'employees', incumbentId, 'Choose a person from your company');
      await create(req, res, 'key_roles', {
        title: keyRoleRules.title(body.title),
        incumbent_id: incumbentId,
        criticality: keyRoleRules.criticality(body.criticality),
        incumbent_flight_risk: keyRoleRules.incumbent_flight_risk(body.incumbent_flight_risk),
        notes: keyRoleRules.notes(body.notes),
        is_active: keyRoleRules.is_active(body.is_active)
      });
    } catch (error) {
      sendError(res, error);
    }
  });

  app.patch('/succession/key-roles/:id', async (req, res) => {
    try {
      const roleId = pathId(req.params.id, 'Key role not found');
      const patch = pick(req.body || {}, keyRoleRules);
      if ('incumbent_id' in patch && patch.incumbent_id) {
        await assertInTenant(req, 'employees', patch.incumbent_id, 'Choose a person from your company');
      }
      await update(req, res, 'key_roles', roleId, patch, 'Key role not found');
    } catch (error) {
      sendError(res, error);
    }
  });

  app.delete('/succession/key-roles/:id', async (req, res) => {
    try {
      await remove(req, res, 'key_roles', pathId(req.params.id, 'Key role not found'), 'Key role not found');
    } catch (error) {
      sendError(res, error);
    }
  });

  // ---------------------------------------------------------------- successors

  const successorRules = {
    employee_id: (value) => bodyId(value, 'Choose a person'),
    readiness: calc.validateReadiness,
    flight_risk: calc.validateFlightRisk,
    performance: (value) => (value === null || value === undefined ? null : calc.validateRating1to3(value, 'Performance is 1 to 3')),
    potential: (value) => calc.validateRating1to3(value, 'Potential is 1 to 3'),
    development_note: (value) => text(value, { max: 3000, message: 'Keep the development note under 3000 characters' })
  };

  app.get('/succession/key-roles/:id/successors', async (req, res) => {
    try {
      const roleId = pathId(req.params.id, 'Key role not found');
      await assertInTenant(req, 'key_roles', roleId, 'Key role not found');
      res.json(await rows(hr(req).from('successors').select('*, employee:employees(id, first_name, last_name, job_title)')
        .eq('tenant_id', req.tenantId).eq('role_id', roleId).order('readiness', { ascending: true }).limit(MAX_LIST)));
    } catch (error) {
      sendError(res, error);
    }
  });

  app.post('/succession/successors', async (req, res) => {
    try {
      const body = req.body || {};
      const roleId = bodyId(body.role_id, 'Choose a key role');
      const employeeId = successorRules.employee_id(body.employee_id);
      await Promise.all([
        assertInTenant(req, 'key_roles', roleId, 'Choose a key role from your company'),
        assertInTenant(req, 'employees', employeeId, 'Choose a person from your company')
      ]);
      await create(req, res, 'successors', {
        role_id: roleId,
        employee_id: employeeId,
        readiness: successorRules.readiness(body.readiness),
        flight_risk: successorRules.flight_risk(body.flight_risk),
        performance: successorRules.performance(body.performance),
        potential: successorRules.potential(body.potential),
        development_note: successorRules.development_note(body.development_note)
      });
    } catch (error) {
      sendError(res, error);
    }
  });

  app.patch('/succession/successors/:id', async (req, res) => {
    try {
      const successorId = pathId(req.params.id, 'Successor not found');
      const patch = pick(req.body || {}, successorRules);
      if ('employee_id' in patch) await assertInTenant(req, 'employees', patch.employee_id, 'Choose a person from your company');
      await update(req, res, 'successors', successorId, patch, 'Successor not found');
    } catch (error) {
      sendError(res, error);
    }
  });

  app.delete('/succession/successors/:id', async (req, res) => {
    try {
      await remove(req, res, 'successors', pathId(req.params.id, 'Successor not found'), 'Successor not found');
    } catch (error) {
      sendError(res, error);
    }
  });

  // ---------------------------------------------------------------- bench-strength report

  app.get('/succession/bench-strength', async (req, res) => {
    try {
      const [keyRoles, successors] = await Promise.all([
        rows(hr(req).from('key_roles').select('id, title, criticality, incumbent_id, incumbent_flight_risk, is_active')
          .eq('tenant_id', req.tenantId).limit(MAX_LIST)),
        rows(hr(req).from('successors').select('role_id, readiness').eq('tenant_id', req.tenantId).limit(MAX_LIST))
      ]);
      res.json(calc.benchStrengthReport({ keyRoles, successors }));
    } catch (error) {
      sendError(res, error);
    }
  });
};
