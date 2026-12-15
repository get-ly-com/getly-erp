// Performance routes: OKRs (objectives, key results, check-ins, alignment tree) and 360 feedback reports.
// Rules only, no model calls. The maths lives in okr-360-calc.js.
//
// 360 feedback cycles reuse the existing feedback rounds (hr.feedback_rounds / hr.feedback_raters and their
// functions from migration 922b). Raw answers are never read here: the report starts from hr.feedback_results,
// which already anonymises them, and adds competency scores and the self vs others gap.
// Needs the service middleware to set req.tenantId and req.db (signed-in user's client), as hr-service does.
const calc = require('./okr-360-calc');

const MAX_LIST = 500;
const MAX_CHECKINS = 200;
const MAX_COMPETENCIES = 20;
const QUESTION_ID = /^[A-Za-z0-9_-]{1,40}$/;
const DATE = /^\d{4}-\d{2}-\d{2}$/;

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

  // The 922b functions raise plain P0001 messages; "... not found" ones are a 404
  const fail = (res, error) => {
    if (error?.code === 'P0001' && /not found/i.test(error.message || '')) {
      return res.status(404).json({ error: error.message });
    }
    return sendError(res, error);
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

  const rpc = async (req, name, params) => {
    const { data, error } = await hr(req).rpc(name, { p_tenant: req.tenantId, ...params });
    if (error) throw error;
    return data;
  };

  // ---------------------------------------------------------------- OKR helpers

  const OBJECTIVE_FIELDS = '*, key_results:okr_key_results(*)';

  const assertInTenant = async (req, table, rowId, message) => {
    if (!rowId) return;
    const found = await rows(hr(req).from(table).select('id').eq('tenant_id', req.tenantId).eq('id', rowId).limit(1));
    if (!found.length) throw badRequest(message);
  };

  const checkObjectiveLinks = async (req, objective) => {
    await Promise.all([
      assertInTenant(req, 'departments', objective.department_id, 'Choose a team from your company'),
      assertInTenant(req, 'employees', objective.owner_employee_id, 'Choose a person from your team'),
      assertInTenant(req, 'okr_objectives', objective.parent_id, 'Choose a parent objective from your company')
    ]);
  };

  const withScores = (objective, now = new Date()) => {
    const krs = objective.key_results || [];
    const progress = calc.objectiveProgress(krs);
    const confidence = calc.objectiveConfidence(krs);
    return {
      ...objective,
      key_results: krs.map((kr) => ({ ...kr, ...calc.keyResultProgress(kr) })),
      progress,
      confidence,
      status: calc.okrStatus({ progress, confidence, period_start: objective.period_start, period_end: objective.period_end }, now)
    };
  };

  const listFilters = (req, query) => {
    let filtered = query;
    const { period_label: label, level, owner_employee_id: owner, department_id: department, active_on: activeOn } = req.query;
    if (label) filtered = filtered.eq('period_label', String(label).slice(0, 40));
    if (level) {
      if (!calc.LEVELS.includes(level)) throw badRequest('Level is company, team or person');
      filtered = filtered.eq('level', level);
    }
    if (owner) filtered = filtered.eq('owner_employee_id', bodyUuid(owner, 'Choose a person from your team'));
    if (department) filtered = filtered.eq('department_id', bodyUuid(department, 'Choose a team from your company'));
    if (activeOn) {
      if (typeof activeOn !== 'string' || !DATE.test(activeOn)) throw badRequest('Choose a valid date');
      filtered = filtered.lte('period_start', activeOn).gte('period_end', activeOn);
    }
    return filtered;
  };

  // ---------------------------------------------------------------- objectives

  app.get('/okr/objectives', async (req, res) => {
    try {
      const query = hr(req).from('okr_objectives').select(OBJECTIVE_FIELDS)
        .eq('tenant_id', req.tenantId)
        .order('period_start', { ascending: false })
        .order('created_at', { ascending: true })
        .limit(MAX_LIST);
      const data = await rows(listFilters(req, query));
      const now = new Date();
      res.json(data.map((objective) => withScores(objective, now)));
    } catch (error) {
      sendError(res, error);
    }
  });

  app.get('/okr/objectives/:id', async (req, res) => {
    try {
      const objectiveId = uuid(req.params.id, 'Objective not found');
      const objective = await one(hr(req).from('okr_objectives').select(OBJECTIVE_FIELDS)
        .eq('tenant_id', req.tenantId).eq('id', objectiveId), 'Objective not found');
      const children = await rows(hr(req).from('okr_objectives').select('id, title, level, period_label')
        .eq('tenant_id', req.tenantId).eq('parent_id', objectiveId).limit(MAX_LIST));
      res.json({ ...withScores(objective), aligned: children });
    } catch (error) {
      sendError(res, error);
    }
  });

  app.post('/okr/objectives', async (req, res) => {
    try {
      const objective = calc.validateObjective(req.body || {}, UUID);
      await checkObjectiveLinks(req, objective);
      const { data, error } = await hr(req).from('okr_objectives')
        .insert({ ...objective, tenant_id: req.tenantId })
        .select(OBJECTIVE_FIELDS)
        .single();
      if (error) throw error;
      res.status(201).json(withScores(data));
    } catch (error) {
      sendError(res, error);
    }
  });

  app.put('/okr/objectives/:id', async (req, res) => {
    try {
      const objectiveId = uuid(req.params.id, 'Objective not found');
      const objective = calc.validateObjective(req.body || {}, UUID);
      await one(hr(req).from('okr_objectives').select('id').eq('tenant_id', req.tenantId).eq('id', objectiveId), 'Objective not found');
      await checkObjectiveLinks(req, objective);
      if (objective.parent_id) {
        // The database checks this too; checking here gives a plain message
        const all = await rows(hr(req).from('okr_objectives').select('id, parent_id').eq('tenant_id', req.tenantId).limit(calc.MAX_TREE));
        calc.assertNoCycle(all, objectiveId, objective.parent_id);
      }
      const data = await one(hr(req).from('okr_objectives')
        .update({ ...objective, updated_at: new Date().toISOString() })
        .eq('tenant_id', req.tenantId).eq('id', objectiveId)
        .select(OBJECTIVE_FIELDS), 'Objective not found');
      res.json(withScores(data));
    } catch (error) {
      sendError(res, error);
    }
  });

  // Aligned objectives stay and become top level; key results and check-ins go with the objective
  app.delete('/okr/objectives/:id', async (req, res) => {
    try {
      const objectiveId = uuid(req.params.id, 'Objective not found');
      await one(hr(req).from('okr_objectives').delete()
        .eq('tenant_id', req.tenantId).eq('id', objectiveId).select('id'), 'Objective not found');
      res.json({ success: true });
    } catch (error) {
      sendError(res, error);
    }
  });

  // Alignment tree with progress rolled up from people to teams to the company
  app.get('/okr/tree', async (req, res) => {
    try {
      const query = hr(req).from('okr_objectives').select(OBJECTIVE_FIELDS)
        .eq('tenant_id', req.tenantId)
        .order('created_at', { ascending: true })
        .limit(calc.MAX_TREE + 1);
      const data = await rows(listFilters(req, query));
      const keyResults = data.flatMap((objective) => objective.key_results || []);
      const objectives = data.map(({ key_results: _ignored, ...objective }) => objective);
      res.json(calc.buildTree(objectives, keyResults));
    } catch (error) {
      sendError(res, error);
    }
  });

  // ---------------------------------------------------------------- key results

  app.post('/okr/key-results', async (req, res) => {
    try {
      const body = req.body || {};
      const objectiveId = bodyUuid(body.objective_id, 'Choose an objective');
      const kr = calc.validateKeyResult(body);
      const ownerId = body.owner_employee_id ? bodyUuid(body.owner_employee_id, 'Choose a person from your team') : null;
      await assertInTenant(req, 'okr_objectives', objectiveId, 'Choose an objective from your company');
      await assertInTenant(req, 'employees', ownerId, 'Choose a person from your team');
      const { data, error } = await hr(req).from('okr_key_results')
        .insert({ ...kr, objective_id: objectiveId, owner_employee_id: ownerId, tenant_id: req.tenantId })
        .select('*')
        .single();
      if (error) throw error;
      res.status(201).json({ ...data, ...calc.keyResultProgress(data) });
    } catch (error) {
      sendError(res, error);
    }
  });

  // Edits the definition. The current value only changes through a check-in, so its history is kept.
  app.put('/okr/key-results/:id', async (req, res) => {
    try {
      const krId = uuid(req.params.id, 'Key result not found');
      const existing = await one(hr(req).from('okr_key_results').select('*')
        .eq('tenant_id', req.tenantId).eq('id', krId), 'Key result not found');
      const body = req.body || {};
      const kr = calc.validateKeyResult({ ...body, current_value: existing.current_value, confidence: existing.confidence });
      const ownerId = body.owner_employee_id ? bodyUuid(body.owner_employee_id, 'Choose a person from your team') : null;
      await assertInTenant(req, 'employees', ownerId, 'Choose a person from your team');
      const { current_value: _current, confidence: _confidence, ...definition } = kr;
      const data = await one(hr(req).from('okr_key_results')
        .update({ ...definition, owner_employee_id: ownerId, updated_at: new Date().toISOString() })
        .eq('tenant_id', req.tenantId).eq('id', krId)
        .select('*'), 'Key result not found');
      res.json({ ...data, ...calc.keyResultProgress(data) });
    } catch (error) {
      sendError(res, error);
    }
  });

  app.delete('/okr/key-results/:id', async (req, res) => {
    try {
      const krId = uuid(req.params.id, 'Key result not found');
      await one(hr(req).from('okr_key_results').delete()
        .eq('tenant_id', req.tenantId).eq('id', krId).select('id'), 'Key result not found');
      res.json({ success: true });
    } catch (error) {
      sendError(res, error);
    }
  });

  // Check-in: records the new value (and confidence 1-10) and updates the key result in one step
  app.post('/okr/key-results/:id/check-ins', async (req, res) => {
    try {
      const krId = uuid(req.params.id, 'Key result not found');
      const body = req.body || {};
      const value = Number(body.value);
      if (body.value === '' || body.value === null || body.value === undefined || !Number.isFinite(value) || Math.abs(value) >= 1e12) {
        throw badRequest('Enter the new value');
      }
      const confidence = calc.validateConfidence(body.confidence);
      const note = body.note === undefined || body.note === null ? null : String(body.note).trim().slice(0, 1000) || null;
      const data = await rpc(req, 'okr_check_in', { p_key_result: krId, p_value: value, p_confidence: confidence, p_note: note });
      res.status(201).json({ ...data, ...calc.keyResultProgress(data) });
    } catch (error) {
      fail(res, error);
    }
  });

  app.get('/okr/key-results/:id/check-ins', async (req, res) => {
    try {
      const krId = uuid(req.params.id, 'Key result not found');
      const data = await rows(hr(req).from('okr_checkins').select('*')
        .eq('tenant_id', req.tenantId).eq('key_result_id', krId)
        .order('created_at', { ascending: false })
        .limit(MAX_CHECKINS));
      res.json(data);
    } catch (error) {
      sendError(res, error);
    }
  });

  // ---------------------------------------------------------------- 360 feedback

  const competencyMap = (value) => {
    if (value === undefined || value === null) return null;
    if (typeof value !== 'object' || Array.isArray(value)) throw badRequest('Competencies are a list of question and competency');
    const entries = Object.entries(value);
    if (entries.length > MAX_COMPETENCIES) throw badRequest(`Label up to ${MAX_COMPETENCIES} questions`);
    return entries.map(([questionId, name]) => {
      const competency = typeof name === 'string' ? name.trim() : '';
      if (!QUESTION_ID.test(questionId)) throw badRequest('Each competency needs a valid question id');
      if (!competency || competency.length > 80) throw badRequest('Give each competency a name of up to 80 characters');
      return { question_id: questionId, competency };
    });
  };

  const saveCompetencies = async (req, roundId, list) => {
    if (list === null) return;
    const { error: removeError } = await hr(req).from('feedback360_competencies').delete()
      .eq('tenant_id', req.tenantId).eq('round_id', roundId);
    if (removeError) throw removeError;
    if (!list.length) return;
    const { error } = await hr(req).from('feedback360_competencies')
      .insert(list.map((item) => ({ ...item, round_id: roundId, tenant_id: req.tenantId })));
    if (error) throw error;
  };

  const roundData = (body, isNew) => {
    const data = {};
    if (isNew) data.subject_employee_id = bodyUuid(body.subject_employee_id, 'Choose who the feedback is about');
    if (body.anonymous_min !== undefined && body.anonymous_min !== null && body.anonymous_min !== '') {
      const min = Number(body.anonymous_min);
      if (!Number.isInteger(min) || min < calc.MIN_ANONYMOUS_GROUP || min > 10) {
        throw badRequest(`Keep groups anonymous with between ${calc.MIN_ANONYMOUS_GROUP} and 10 answers`);
      }
      data.anonymous_min = min;
    } else {
      data.anonymous_min = calc.MIN_ANONYMOUS_GROUP;
    }
    ['title', 'message', 'due_on', 'share_with_subject', 'questions', 'raters'].forEach((key) => {
      if (body[key] !== undefined) data[key] = body[key];
    });
    if (data.raters !== undefined && !Array.isArray(data.raters)) throw badRequest('Raters are a list');
    if (data.questions !== undefined && !Array.isArray(data.questions)) throw badRequest('Questions are a list');
    return data;
  };

  // Rounds the caller can manage or see, plus the ones asked of them
  app.get('/feedback360/cycles', async (req, res) => {
    try {
      res.json(await rpc(req, 'feedback_overview', {}));
    } catch (error) {
      fail(res, error);
    }
  });

  app.post('/feedback360/cycles', async (req, res) => {
    try {
      const body = req.body || {};
      const competencies = competencyMap(body.competencies);
      const roundId = await rpc(req, 'feedback_round_save', { p_id: null, p_data: roundData(body, true) });
      await saveCompetencies(req, roundId, competencies);
      res.status(201).json({ id: roundId });
    } catch (error) {
      fail(res, error);
    }
  });

  app.put('/feedback360/cycles/:id', async (req, res) => {
    try {
      const roundId = uuid(req.params.id, 'Feedback round not found');
      const body = req.body || {};
      const competencies = competencyMap(body.competencies);
      await rpc(req, 'feedback_round_save', { p_id: roundId, p_data: roundData(body, false) });
      await saveCompetencies(req, roundId, competencies);
      res.json({ id: roundId });
    } catch (error) {
      fail(res, error);
    }
  });

  app.put('/feedback360/cycles/:id/competencies', async (req, res) => {
    try {
      const roundId = uuid(req.params.id, 'Feedback round not found');
      const competencies = competencyMap((req.body || {}).competencies) || [];
      await one(hr(req).from('feedback_rounds').select('id').eq('tenant_id', req.tenantId).eq('id', roundId), 'Feedback round not found');
      await saveCompetencies(req, roundId, competencies);
      res.json({ id: roundId, competencies });
    } catch (error) {
      fail(res, error);
    }
  });

  app.post('/feedback360/cycles/:id/status', async (req, res) => {
    try {
      const roundId = uuid(req.params.id, 'Feedback round not found');
      const status = (req.body || {}).status;
      if (!['open', 'closed'].includes(status)) throw badRequest('Choose open or closed');
      await rpc(req, 'feedback_round_status', { p_round: roundId, p_status: status });
      res.json({ id: roundId, status });
    } catch (error) {
      fail(res, error);
    }
  });

  app.delete('/feedback360/cycles/:id', async (req, res) => {
    try {
      const roundId = uuid(req.params.id, 'Feedback round not found');
      await rpc(req, 'feedback_round_delete', { p_round: roundId });
      res.json({ success: true });
    } catch (error) {
      fail(res, error);
    }
  });

  // A reviewer saves or sends their own answers: { rater_id, answers: { q1: { rating, text } }, submit }
  app.post('/feedback360/responses', async (req, res) => {
    try {
      const body = req.body || {};
      const raterId = bodyUuid(body.rater_id, 'Feedback request not found');
      if (!body.answers || typeof body.answers !== 'object' || Array.isArray(body.answers)) throw badRequest('Send your answers');
      const data = await rpc(req, 'feedback_respond', { p_rater: raterId, p_answers: body.answers, p_submit: body.submit === true });
      res.status(201).json(data);
    } catch (error) {
      fail(res, error);
    }
  });

  // Anonymised report: scores per competency and relationship, and the self vs others gap
  app.get('/feedback360/cycles/:id/report', async (req, res) => {
    try {
      const roundId = uuid(req.params.id, 'Feedback round not found');
      const results = await rpc(req, 'feedback_results', { p_round: roundId });
      const labels = await rows(hr(req).from('feedback360_competencies').select('question_id, competency')
        .eq('tenant_id', req.tenantId).eq('round_id', roundId));
      const competencies = Object.fromEntries(labels.map((row) => [row.question_id, row.competency]));
      res.json(calc.report360(results || {}, competencies));
    } catch (error) {
      fail(res, error);
    }
  });
};
