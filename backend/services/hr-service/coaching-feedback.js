// Continuous feedback notes (hr.feedback_notes) and 1:1 coaching tools (hr.oo_series / hr.oo_meetings /
// hr.oo_actions / hr.oo_goal_links). Deterministic rules only, no AI/ML: nobody here scores or summarises
// free text, they just store it.
//
// Both tables were live with seed rows but had no permissive row policy and no grants at all, so every
// query against them failed before this wave (see migration 6423_coaching_feedback_rls.sql). This module
// is the first backend wiring for either.
//
// A feedback note is visible to whoever it's about, whoever wrote it, and owners/admins (private coaching
// feedback, never public). A 1:1 series, its meetings, actions and goal links are visible to the manager
// and report on that series, plus owners/admins. The database RLS policies enforce this; the checks here
// give a plain message instead of a bare 403 and stop a caller impersonating someone else as the author.
const calc = require('./coaching-feedback-calc');

module.exports = function register(app, { sendError, UUID }) {
  const hr = (req) => req.db.schema('hr');
  const badRequest = (message) => Object.assign(new Error(message), { status: 400 });
  const notFound = (message) => Object.assign(new Error(message), { status: 404 });

  const uuid = (value, message) => {
    if (typeof value !== 'string' || !UUID.test(value)) throw notFound(message);
    return value;
  };

  const bodyUuid = (value, message) => {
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

  // The caller's own employee row in this tenant, or null when they have none (e.g. an owner with no
  // employee record). Used to stop someone claiming to write feedback as a colleague. Runs as a database
  // function (hr.my_employee_id, migration 6423) so it resolves from auth.uid() without this service
  // ever needing to decode the caller's token itself.
  const myEmployeeId = async (req) => {
    const { data, error } = await hr(req).rpc('my_employee_id', { p_tenant: req.tenantId });
    if (error) throw error;
    return data || null;
  };

  // ---------------------------------------------------------------- feedback notes

  // Own, received, or every note when owner/admin (the database decides that last part)
  app.get('/feedback-notes', async (req, res) => {
    try {
      const about = req.query.to_employee_id ? bodyUuid(req.query.to_employee_id, 'Choose a person from your team') : null;
      let query = hr(req).from('feedback_notes').select('*').eq('tenant_id', req.tenantId)
        .order('created_at', { ascending: false }).limit(500);
      if (about) query = query.eq('to_employee_id', about);
      res.json(await rows(query));
    } catch (error) {
      sendError(res, error);
    }
  });

  app.post('/feedback-notes', async (req, res) => {
    try {
      const note = calc.validateFeedbackNote(req.body || {});
      const toEmployeeId = bodyUuid(note.to_employee_id, 'Choose who the feedback is about');
      const fromEmployeeId = await myEmployeeId(req);
      if (!fromEmployeeId) throw badRequest('Only a tenant member with an employee record can leave feedback');
      if (fromEmployeeId === toEmployeeId) throw badRequest('Choose someone other than yourself');
      if (note.reply_to) {
        await one(hr(req).from('feedback_notes').select('id').eq('tenant_id', req.tenantId).eq('id', note.reply_to),
          'The note being replied to was not found');
      }
      const { data, error } = await hr(req).from('feedback_notes')
        .insert({ ...note, to_employee_id: toEmployeeId, from_employee_id: fromEmployeeId, tenant_id: req.tenantId })
        .select('*')
        .single();
      if (error) throw error;
      res.status(201).json(data);
    } catch (error) {
      sendError(res, error);
    }
  });

  // ---------------------------------------------------------------- 1:1 series

  const seriesParticipant = async (req, seriesId) => one(
    hr(req).from('oo_series').select('id, manager_id, employee_id, tenant_id')
      .eq('tenant_id', req.tenantId).eq('id', seriesId),
    'Series not found'
  );

  app.get('/one-on-ones/series', async (req, res) => {
    try {
      res.json(await rows(hr(req).from('oo_series').select('*').eq('tenant_id', req.tenantId)
        .order('next_on', { ascending: true }).limit(500)));
    } catch (error) {
      sendError(res, error);
    }
  });

  app.post('/one-on-ones/series', async (req, res) => {
    try {
      const series = calc.validateSeries(req.body || {});
      const employeeId = bodyUuid(series.employee_id, 'Choose who this series is with');
      const managerId = await myEmployeeId(req);
      if (!managerId) throw badRequest('Only a tenant member with an employee record can start a series');
      if (managerId === employeeId) throw badRequest('Choose someone other than yourself');
      const { data, error } = await hr(req).from('oo_series')
        .insert({ ...series, employee_id: employeeId, manager_id: managerId, tenant_id: req.tenantId })
        .select('*')
        .single();
      if (error) throw error;
      res.status(201).json(data);
    } catch (error) {
      sendError(res, error);
    }
  });

  app.put('/one-on-ones/series/:id', async (req, res) => {
    try {
      const seriesId = uuid(req.params.id, 'Series not found');
      const changes = calc.validateSeriesUpdate(req.body || {});
      const data = await one(hr(req).from('oo_series').update(changes)
        .eq('tenant_id', req.tenantId).eq('id', seriesId)
        .select('*'), 'Series not found');
      res.json(data);
    } catch (error) {
      sendError(res, error);
    }
  });

  // ---------------------------------------------------------------- meetings

  app.get('/one-on-ones/series/:id/meetings', async (req, res) => {
    try {
      const seriesId = uuid(req.params.id, 'Series not found');
      await seriesParticipant(req, seriesId);
      res.json(await rows(hr(req).from('oo_meetings').select('*')
        .eq('tenant_id', req.tenantId).eq('series_id', seriesId)
        .order('meet_on', { ascending: false }).limit(500)));
    } catch (error) {
      sendError(res, error);
    }
  });

  app.post('/one-on-ones/series/:id/meetings', async (req, res) => {
    try {
      const seriesId = uuid(req.params.id, 'Series not found');
      await seriesParticipant(req, seriesId);
      const meeting = calc.validateMeeting(req.body || {});
      const { data, error } = await hr(req).from('oo_meetings')
        .insert({ ...meeting, series_id: seriesId, tenant_id: req.tenantId })
        .select('*')
        .single();
      if (error) throw error;
      res.status(201).json(data);
    } catch (error) {
      sendError(res, error);
    }
  });

  app.put('/one-on-ones/meetings/:id', async (req, res) => {
    try {
      const meetingId = uuid(req.params.id, 'Meeting not found');
      const changes = calc.validateMeetingUpdate(req.body || {});
      const data = await one(hr(req).from('oo_meetings').update(changes)
        .eq('tenant_id', req.tenantId).eq('id', meetingId)
        .select('*'), 'Meeting not found');
      res.json(data);
    } catch (error) {
      sendError(res, error);
    }
  });

  // ---------------------------------------------------------------- actions

  const meetingInTenant = async (req, meetingId) => one(
    hr(req).from('oo_meetings').select('id, series_id').eq('tenant_id', req.tenantId).eq('id', meetingId),
    'Meeting not found'
  );

  app.get('/one-on-ones/meetings/:id/actions', async (req, res) => {
    try {
      const meetingId = uuid(req.params.id, 'Meeting not found');
      await meetingInTenant(req, meetingId);
      res.json(await rows(hr(req).from('oo_actions').select('*')
        .eq('tenant_id', req.tenantId).eq('meeting_id', meetingId)
        .order('created_at', { ascending: true }).limit(500)));
    } catch (error) {
      sendError(res, error);
    }
  });

  app.post('/one-on-ones/meetings/:id/actions', async (req, res) => {
    try {
      const meetingId = uuid(req.params.id, 'Meeting not found');
      const meeting = await meetingInTenant(req, meetingId);
      const action = calc.validateAction(req.body || {});
      const actionOwner = bodyUuid(action.action_owner, 'Choose who owns this action');
      const { data, error } = await hr(req).from('oo_actions')
        .insert({ ...action, action_owner: actionOwner, meeting_id: meetingId, series_id: meeting.series_id, tenant_id: req.tenantId })
        .select('*')
        .single();
      if (error) throw error;
      res.status(201).json(data);
    } catch (error) {
      sendError(res, error);
    }
  });

  app.put('/one-on-ones/actions/:id', async (req, res) => {
    try {
      const actionId = uuid(req.params.id, 'Action not found');
      const changes = calc.validateActionUpdate(req.body || {});
      const data = await one(hr(req).from('oo_actions').update(changes)
        .eq('tenant_id', req.tenantId).eq('id', actionId)
        .select('*'), 'Action not found');
      res.json(data);
    } catch (error) {
      sendError(res, error);
    }
  });

  // ---------------------------------------------------------------- goal links

  app.post('/one-on-ones/meetings/:id/goal-links', async (req, res) => {
    try {
      const meetingId = uuid(req.params.id, 'Meeting not found');
      await meetingInTenant(req, meetingId);
      const goalId = bodyUuid((req.body || {}).goal_id, 'Choose a goal from your company');
      const { data, error } = await hr(req).from('oo_goal_links')
        .insert({ meeting_id: meetingId, goal_id: goalId, tenant_id: req.tenantId })
        .select('*')
        .single();
      if (error) throw error;
      res.status(201).json(data);
    } catch (error) {
      sendError(res, error);
    }
  });

  app.delete('/one-on-ones/meetings/:id/goal-links/:goalId', async (req, res) => {
    try {
      const meetingId = uuid(req.params.id, 'Meeting not found');
      const goalId = uuid(req.params.goalId, 'Goal link not found');
      await one(hr(req).from('oo_goal_links').delete()
        .eq('tenant_id', req.tenantId).eq('meeting_id', meetingId).eq('goal_id', goalId)
        .select('meeting_id'), 'Goal link not found');
      res.json({ success: true });
    } catch (error) {
      sendError(res, error);
    }
  });
};
