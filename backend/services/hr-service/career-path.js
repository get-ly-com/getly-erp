// Career pathing routes: manage the explicit career-step graph (hr.career_steps) and report one employee's
// path options with the competency gap left to close for each, reusing the skills-gap maths.
// Graph edges come first from hr.career_steps (844/6361); when a role has none, a path is derived from
// comp.grades.rank: same department, one grade up is a promotion, same grade is sideways (career-path-calc.js).
// Gap-to-close reuses competency-certs-calc.employeeGaps with the candidate role's title standing in for the
// employee's own, so the required-level data (hr.competency_role_levels, 6280) is read, never duplicated.
// Needs the service middleware to set req.tenantId and req.db (signed-in user's client), as hr-service does.
const calc = require('./competency-certs-calc');
const path = require('./career-path-calc');

const MAX_LIST = 1000;
const MAX_ROWS = 20000;
const KINDS = ['promotion', 'sideways'];

module.exports = function register(app, { sendError, UUID }) {
  const hr = (req) => req.db.schema('hr');
  const comp = (req) => req.db.schema('comp');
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

  const text = (value, { max, message, required = false }) => {
    if (value === undefined || value === null || (typeof value === 'string' && value.trim() === '')) {
      if (required) throw badRequest(message);
      return null;
    }
    if (typeof value !== 'string' || value.trim().length > max) throw badRequest(message);
    return value.trim();
  };

  const integerIn = (value, min, max, message) => {
    const number = typeof value === 'string' && value.trim() !== '' ? Number(value) : value;
    if (!Number.isInteger(number) || number < min || number > max) throw badRequest(message);
    return number;
  };

  const optionalMonths = (value) => (value === undefined || value === null || value === ''
    ? null : integerIn(value, 0, 240, 'Typical time to get there is 0 to 240 months'));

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

  // ---------------------------------------------------------------- the explicit graph: hr.career_steps

  const stepSelect = '*, from:role_profiles!career_steps_from_role_fkey(id, title, department_id), to:role_profiles!career_steps_to_role_fkey(id, title, department_id)';

  app.get('/career-paths', async (req, res) => {
    try {
      let query = hr(req).from('career_steps').select(stepSelect).eq('tenant_id', req.tenantId)
        .order('created_at', { ascending: true }).limit(MAX_LIST);
      if (req.query.from_role) query = query.eq('from_role', bodyId(req.query.from_role, 'Choose a role from your company'));
      if (req.query.to_role) query = query.eq('to_role', bodyId(req.query.to_role, 'Choose a role from your company'));
      res.json(await rows(query));
    } catch (error) {
      sendError(res, error);
    }
  });

  const assertRoleInTenant = async (req, roleId, message) => {
    const { data, error } = await hr(req).from('role_profiles').select('id').eq('tenant_id', req.tenantId).eq('id', roleId).maybeSingle();
    if (error) throw error;
    if (!data) throw badRequest(message);
  };

  app.post('/career-paths', async (req, res) => {
    try {
      const body = req.body || {};
      const fromRole = bodyId(body.from_role, 'Choose the starting role');
      const toRole = bodyId(body.to_role, 'Choose the next role');
      if (fromRole === toRole) throw badRequest('The next role must be different from the starting role');
      const kind = body.kind === undefined ? 'promotion' : body.kind;
      if (!KINDS.includes(kind)) throw badRequest(`Kind is one of: ${KINDS.join(', ')}`);
      await Promise.all([
        assertRoleInTenant(req, fromRole, 'Choose a starting role from your company'),
        assertRoleInTenant(req, toRole, 'Choose a next role from your company')
      ]);
      const data = await one(hr(req).from('career_steps').insert({
        tenant_id: req.tenantId,
        from_role: fromRole,
        to_role: toRole,
        kind,
        typical_months: optionalMonths(body.typical_months),
        notes: text(body.notes, { max: 500, message: 'Keep notes under 500 characters' })
      }).select(stepSelect), 'Not saved');
      res.status(201).json(data);
    } catch (error) {
      sendError(res, error);
    }
  });

  app.patch('/career-paths/:id', async (req, res) => {
    try {
      const stepId = pathId(req.params.id, 'Career step not found');
      const body = req.body || {};
      const patch = {};
      if ('kind' in body) {
        if (!KINDS.includes(body.kind)) throw badRequest(`Kind is one of: ${KINDS.join(', ')}`);
        patch.kind = body.kind;
      }
      if ('typical_months' in body) patch.typical_months = optionalMonths(body.typical_months);
      if ('notes' in body) patch.notes = text(body.notes, { max: 500, message: 'Keep notes under 500 characters' });
      if (!Object.keys(patch).length) throw badRequest('Nothing to change');
      const data = await one(hr(req).from('career_steps').update(patch).eq('tenant_id', req.tenantId).eq('id', stepId)
        .select(stepSelect), 'Career step not found');
      res.json(data);
    } catch (error) {
      sendError(res, error);
    }
  });

  app.delete('/career-paths/:id', async (req, res) => {
    try {
      const stepId = pathId(req.params.id, 'Career step not found');
      await one(hr(req).from('career_steps').delete().eq('tenant_id', req.tenantId).eq('id', stepId).select('id'), 'Career step not found');
      res.status(204).end();
    } catch (error) {
      sendError(res, error);
    }
  });

  // ---------------------------------------------------------------- report: one employee's path options

  // Required levels, the competency catalogue, and this employee's own assessed levels: the same inputs
  // the skills-gap report (competency-certs.js) loads, scoped to one person.
  const loadGapInputs = async (req, employeeId) => {
    const [competencies, roleLevels, assessments] = await Promise.all([
      rows(hr(req).from('competencies').select('id, name').eq('tenant_id', req.tenantId).limit(MAX_LIST)),
      rows(hr(req).from('competency_role_levels').select('job_title, competency_id, required_level, is_critical')
        .eq('tenant_id', req.tenantId).limit(MAX_ROWS)),
      rows(hr(req).from('competency_assessments').select('employee_id, competency_id, level, assessed_on, created_at')
        .eq('tenant_id', req.tenantId).eq('employee_id', employeeId).limit(MAX_ROWS))
    ]);
    return { competencies, roleLevels, assessments };
  };

  // comp.grades is a different module's schema; if it is ever unreachable, fall back to no derived options
  // rather than failing the whole report (the explicit graph, if any, still works).
  const loadGradesById = async (req) => {
    try {
      const grades = await rows(comp(req).from('grades').select('id, rank').eq('tenant_id', req.tenantId).limit(MAX_LIST));
      return new Map(grades.map((grade) => [grade.id, grade]));
    } catch (error) {
      return new Map();
    }
  };

  app.get('/career-paths/options', async (req, res) => {
    try {
      const employeeId = bodyId(req.query.employee_id, 'Choose a person');
      const employee = await one(hr(req).from('employees').select('id, first_name, last_name, job_title, department_id')
        .eq('tenant_id', req.tenantId).eq('id', employeeId), 'Person not found');

      const roleProfiles = await rows(hr(req).from('role_profiles').select('id, title, department_id, grade_id, status')
        .eq('tenant_id', req.tenantId).eq('status', 'active').limit(MAX_LIST));
      const currentProfile = path.matchRoleProfile(roleProfiles, employee);

      const base = {
        employee_id: employee.id,
        name: [employee.first_name, employee.last_name].filter(Boolean).join(' '),
        job_title: employee.job_title || null,
        role_profile_id: currentProfile?.id || null
      };
      if (!currentProfile) return res.json({ ...base, options: [], note: 'No active role profile matches this job title' });

      const [stepsRaw, gapInputs, gradesById] = await Promise.all([
        rows(hr(req).from('career_steps').select(stepSelect).eq('tenant_id', req.tenantId).eq('from_role', currentProfile.id)),
        loadGapInputs(req, employee.id),
        loadGradesById(req)
      ]);
      const steps = stepsRaw.map((step) => ({ to: step.to, kind: step.kind, typical_months: step.typical_months, notes: step.notes }));
      const derived = steps.length ? [] : path.deriveCandidates({ currentProfile, roleProfiles, gradesById });
      const options = path.buildOptions({ currentProfile, steps, derived }).map((option) => {
        const gaps = calc.employeeGaps({ employee: { ...employee, job_title: option.to_title }, ...gapInputs });
        return { ...option, gap_to_close: gaps.gaps, readiness_pct: gaps.readiness_pct };
      });
      res.json({ ...base, department_id: currentProfile.department_id || null, options });
    } catch (error) {
      sendError(res, error);
    }
  });
};
