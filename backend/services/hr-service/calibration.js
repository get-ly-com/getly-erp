// Calibration session routes: a deterministic record of a calibration meeting -- a fixed set of
// employees for one review cycle, the managers/HR who took part, and every rating/potential
// adjustment made with a reason. NOT an AI tool: no automatic ranking, no forced distribution,
// no model call anywhere in this file.
//
// Tables (hr.calibration_sessions, hr.calibration_session_members, hr.calibration_session_employees,
// hr.calibration_adjustments) and the missing owner/admin policies on hr.calibration_ratings come
// from migration 6422. Every table is owner/admin only end to end -- see that migration's header for
// why participant-scoped access was NOT attempted here. The database enforces who may read or write;
// this file does not re-check roles itself, same as every other route in this service.
// Needs the service middleware to set req.tenantId and req.db (signed-in user's client), as hr-service does.
const calc = require('./calibration-calc');

const MAX_LIST = 500;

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

  const assertInTenant = async (req, table, ids, label) => {
    if (!ids.length) return;
    const found = await rows(hr(req).from(table).select('id').eq('tenant_id', req.tenantId).in('id', ids));
    if (found.length !== ids.length) throw badRequest(`Choose ${label} from your company`);
  };

  // ------------------------------------------------------------- list & create

  app.get('/calibration/sessions', async (req, res) => {
    try {
      let query = hr(req).from('calibration_sessions').select('*').eq('tenant_id', req.tenantId);
      if (req.query.cycle_id) query = query.eq('cycle_id', bodyId(req.query.cycle_id, 'Choose a review cycle'));
      res.json(await rows(query.order('created_at', { ascending: false }).limit(MAX_LIST)));
    } catch (error) {
      sendError(res, error);
    }
  });

  app.post('/calibration/sessions', async (req, res) => {
    try {
      const body = req.body || {};
      const name = calc.validateName(body.name);
      const cycleId = bodyId(body.cycle_id, 'Choose a review cycle');
      const employeeIds = calc.uniqueIds(body.employee_ids, 'employee', calc.MAX_EMPLOYEES_PER_SESSION);
      const memberIds = Array.isArray(body.member_ids) && body.member_ids.length
        ? calc.uniqueIds(body.member_ids, 'participant', calc.MAX_MEMBERS_PER_SESSION)
        : [];

      await assertInTenant(req, 'review_cycles', [cycleId], 'a review cycle');
      await assertInTenant(req, 'employees', employeeIds, 'people');

      const session = await one(
        hr(req).from('calibration_sessions').insert({ tenant_id: req.tenantId, cycle_id: cycleId, name }).select('*'),
        'Not saved'
      );

      const employeeInsert = await hr(req).from('calibration_session_employees').insert(
        employeeIds.map((employeeId) => ({ session_id: session.id, employee_id: employeeId }))
      );
      if (employeeInsert.error) throw employeeInsert.error;

      const { data: who } = await req.db.auth.getUser();
      const currentUserId = who?.user?.id || null;
      const members = [...new Set([currentUserId, ...memberIds].filter(Boolean))];
      if (members.length) {
        const memberInsert = await hr(req).from('calibration_session_members').insert(
          members.map((userId) => ({ session_id: session.id, user_id: userId }))
        );
        if (memberInsert.error) throw memberInsert.error;
      }

      res.status(201).json(session);
    } catch (error) {
      sendError(res, error);
    }
  });

  // ------------------------------------------------------------- read one session

  app.get('/calibration/sessions/:id', async (req, res) => {
    try {
      const sessionId = pathId(req.params.id, 'Calibration session not found');
      const session = await one(
        hr(req).from('calibration_sessions').select('*').eq('tenant_id', req.tenantId).eq('id', sessionId),
        'Calibration session not found'
      );

      const [members, sessionEmployees, adjustments] = await Promise.all([
        rows(hr(req).from('calibration_session_members').select('user_id, added_at').eq('session_id', sessionId)),
        rows(hr(req).from('calibration_session_employees').select('employee_id').eq('session_id', sessionId)),
        rows(hr(req).from('calibration_adjustments').select('*').eq('session_id', sessionId).order('created_at', { ascending: false }))
      ]);

      const employeeIds = sessionEmployees.map((row) => row.employee_id);
      const [employeeRows, appraisalRows, ratingRows] = employeeIds.length
        ? await Promise.all([
          rows(hr(req).from('employees').select('id, first_name, last_name, job_title, department_id')
            .eq('tenant_id', req.tenantId).in('id', employeeIds)),
          rows(hr(req).from('appraisals').select('employee_id, manager_rating').eq('tenant_id', req.tenantId)
            .eq('cycle_id', session.cycle_id).in('employee_id', employeeIds)),
          rows(hr(req).from('calibration_ratings').select('employee_id, rating, potential, note').eq('tenant_id', req.tenantId)
            .eq('cycle_id', session.cycle_id).in('employee_id', employeeIds))
        ])
        : [[], [], []];

      res.json(calc.buildSessionView({
        session,
        members,
        employeeRows,
        appraisalRows,
        ratingRows,
        adjustmentRows: adjustments
      }));
    } catch (error) {
      sendError(res, error);
    }
  });

  // ------------------------------------------------------------- record an adjustment

  app.post('/calibration/sessions/:id/adjustments', async (req, res) => {
    try {
      const sessionId = pathId(req.params.id, 'Calibration session not found');
      const session = await one(
        hr(req).from('calibration_sessions').select('*').eq('tenant_id', req.tenantId).eq('id', sessionId),
        'Calibration session not found'
      );
      if (session.status !== 'open') throw badRequest('This calibration session is closed');

      const body = req.body || {};
      const employeeId = bodyId(body.employee_id, 'Choose a person');
      const newRating = calc.validateRating(body.rating);
      const newPotential = calc.validatePotential(body.potential);
      const reason = calc.validateReason(body.reason);

      const inSession = await one(
        hr(req).from('calibration_session_employees').select('employee_id')
          .eq('session_id', sessionId).eq('employee_id', employeeId),
        'That person is not part of this calibration session'
      );
      void inSession;

      const [existingRating, appraisal] = await Promise.all([
        rows(hr(req).from('calibration_ratings').select('rating, potential').eq('tenant_id', req.tenantId)
          .eq('cycle_id', session.cycle_id).eq('employee_id', employeeId)),
        rows(hr(req).from('appraisals').select('manager_rating').eq('tenant_id', req.tenantId)
          .eq('cycle_id', session.cycle_id).eq('employee_id', employeeId))
      ]);

      const previousRating = existingRating[0]?.rating ?? appraisal[0]?.manager_rating ?? null;
      const previousPotential = existingRating[0]?.potential ?? null;

      const { data: who } = await req.db.auth.getUser();

      const adjustment = await one(
        hr(req).from('calibration_adjustments').insert({
          session_id: sessionId,
          tenant_id: req.tenantId,
          cycle_id: session.cycle_id,
          employee_id: employeeId,
          previous_rating: previousRating,
          new_rating: newRating,
          previous_potential: previousPotential,
          new_potential: newPotential,
          reason,
          adjusted_by: who?.user?.id || null
        }).select('*'),
        'Not saved'
      );

      await hr(req).from('calibration_ratings').upsert({
        tenant_id: req.tenantId,
        cycle_id: session.cycle_id,
        employee_id: employeeId,
        rating: newRating,
        potential: newPotential ?? previousPotential,
        note: reason,
        updated_by: who?.user?.id || null,
        updated_at: new Date().toISOString()
      }, { onConflict: 'cycle_id,employee_id' });

      res.status(201).json(adjustment);
    } catch (error) {
      sendError(res, error);
    }
  });

  // ------------------------------------------------------------- close a session

  app.post('/calibration/sessions/:id/close', async (req, res) => {
    try {
      const sessionId = pathId(req.params.id, 'Calibration session not found');
      const session = await one(
        hr(req).from('calibration_sessions')
          .update({ status: 'closed', closed_at: new Date().toISOString() })
          .eq('tenant_id', req.tenantId).eq('id', sessionId).eq('status', 'open')
          .select('*'),
        'Calibration session not found, or already closed'
      );
      res.json(session);
    } catch (error) {
      sendError(res, error);
    }
  });
};
