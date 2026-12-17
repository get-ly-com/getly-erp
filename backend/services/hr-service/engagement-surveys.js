// Employee engagement surveys. Gap register category "Employee Management", "Employee engagement
// surveys" (MEDIUM). hr.surveys / hr.survey_questions / hr.survey_respondents / hr.survey_responses /
// hr.survey_answers already exist live with seed rows, RLS enabled, but only a single broad read
// policy and zero backend wiring anywhere in this repo. Migration 6424 adds the missing write
// policies, the missing read grants for self-service, and the small helper functions the policies
// use (hr.is_survey_respondent, hr.can_submit_survey). The database enforces who may read or write;
// this file does not re-check roles itself, same as every other route in this service.
//
// Deterministic only: survey/question CRUD and assignment are owner/admin; answering is the
// signed-in respondent, self only; the aggregate report is counts/averages, never a model call.
// Anonymity: hr.survey_responses.user_id is left NULL for an anonymous survey's submissions -- the
// database never records who submitted which anonymous response, so this file cannot (and does not
// try to) show "my" anonymous submission back to anyone, including the person who sent it.
//
// Needs the service middleware to set req.tenantId and req.db (signed-in user's client), as hr-service does.
const calc = require('./engagement-surveys-calc');

const MAX_LIST = 1000;
const MAX_QUESTIONS = 50;
const MAX_RESPONDENTS = 2000;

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

  const futureDate = (value, message) => {
    if (typeof value !== 'string' || !/^\d{4}-\d{2}-\d{2}$/.test(value)) throw badRequest(message);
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

  // ---------------------------------------------------------------- surveys

  const surveyRules = {
    title: (value) => text(value, { max: calc.MAX_TITLE, message: `Name the survey (up to ${calc.MAX_TITLE} characters)`, required: true }),
    intro: (value) => text(value, { max: 2000, message: 'Keep the intro under 2000 characters' }),
    anonymous: (value) => value !== false,
    audience: (value) => (value === undefined ? 'everyone' : calc.validateAudience(value)),
    department_id: (value) => optionalBodyId(value, 'Choose a department from your company'),
    location: (value) => text(value, { max: 120, message: 'Keep the location under 120 characters' }),
    opens_on: (value) => (value === undefined ? undefined : futureDate(value, 'Choose a valid open date')),
    closes_on: (value) => (value === undefined ? undefined : futureDate(value, 'Choose a valid close date'))
  };

  app.get('/engagement-surveys', async (req, res) => {
    try {
      res.json(await rows(hr(req).from('surveys').select('*')
        .eq('tenant_id', req.tenantId).order('created_at', { ascending: false }).limit(MAX_LIST)));
    } catch (error) {
      sendError(res, error);
    }
  });

  // Surveys assigned to the signed-in user, open or already answered -- what "my surveys" shows a respondent.
  app.get('/engagement-surveys/mine', async (req, res) => {
    try {
      const assigned = await rows(hr(req).from('survey_respondents').select('survey_id')
        .eq('tenant_id', req.tenantId).limit(MAX_LIST));
      const surveyIds = [...new Set(assigned.map((row) => row.survey_id))];
      if (!surveyIds.length) return res.json([]);
      res.json(await rows(hr(req).from('surveys').select('*').eq('tenant_id', req.tenantId).in('id', surveyIds)
        .order('closes_on', { ascending: true }).limit(MAX_LIST)));
    } catch (error) {
      sendError(res, error);
    }
  });

  app.get('/engagement-surveys/:id', async (req, res) => {
    try {
      res.json(await one(hr(req).from('surveys').select('*')
        .eq('tenant_id', req.tenantId).eq('id', pathId(req.params.id, 'Survey not found')), 'Survey not found'));
    } catch (error) {
      sendError(res, error);
    }
  });

  app.post('/engagement-surveys', async (req, res) => {
    try {
      const body = req.body || {};
      const record = {
        title: surveyRules.title(body.title),
        intro: surveyRules.intro(body.intro),
        anonymous: surveyRules.anonymous(body.anonymous),
        audience: surveyRules.audience(body.audience),
        department_id: surveyRules.department_id(body.department_id),
        location: surveyRules.location(body.location),
        series_id: body.series_id && UUID.test(body.series_id) ? body.series_id : undefined
      };
      if (!record.series_id) delete record.series_id;
      if (body.opens_on !== undefined) record.opens_on = surveyRules.opens_on(body.opens_on);
      if (body.closes_on !== undefined) record.closes_on = surveyRules.closes_on(body.closes_on);
      const data = await one(hr(req).from('surveys').insert({ ...record, tenant_id: req.tenantId }).select('*'), 'Not saved');
      res.status(201).json(data);
    } catch (error) {
      sendError(res, error);
    }
  });

  app.patch('/engagement-surveys/:id', async (req, res) => {
    try {
      const surveyId = pathId(req.params.id, 'Survey not found');
      const body = req.body || {};
      const patch = {};
      if ('title' in body) patch.title = surveyRules.title(body.title);
      if ('intro' in body) patch.intro = surveyRules.intro(body.intro);
      if ('anonymous' in body) patch.anonymous = surveyRules.anonymous(body.anonymous);
      if ('audience' in body) patch.audience = surveyRules.audience(body.audience);
      if ('department_id' in body) patch.department_id = surveyRules.department_id(body.department_id);
      if ('location' in body) patch.location = surveyRules.location(body.location);
      if ('opens_on' in body) patch.opens_on = surveyRules.opens_on(body.opens_on);
      if ('closes_on' in body) patch.closes_on = surveyRules.closes_on(body.closes_on);
      if ('status' in body) patch.status = calc.validateStatus(body.status);
      if (!Object.keys(patch).length) throw badRequest('Nothing to change');
      patch.updated_at = new Date().toISOString();
      const data = await one(hr(req).from('surveys').update(patch)
        .eq('tenant_id', req.tenantId).eq('id', surveyId).select('*'), 'Survey not found');
      res.json(data);
    } catch (error) {
      sendError(res, error);
    }
  });

  app.delete('/engagement-surveys/:id', async (req, res) => {
    try {
      const surveyId = pathId(req.params.id, 'Survey not found');
      await one(hr(req).from('surveys').delete().eq('tenant_id', req.tenantId).eq('id', surveyId).select('id'), 'Survey not found');
      res.status(204).end();
    } catch (error) {
      sendError(res, error);
    }
  });

  // ---------------------------------------------------------------- questions

  app.get('/engagement-surveys/:id/questions', async (req, res) => {
    try {
      const surveyId = pathId(req.params.id, 'Survey not found');
      res.json(await rows(hr(req).from('survey_questions').select('*')
        .eq('tenant_id', req.tenantId).eq('survey_id', surveyId).order('position', { ascending: true }).limit(MAX_QUESTIONS)));
    } catch (error) {
      sendError(res, error);
    }
  });

  app.post('/engagement-surveys/:id/questions', async (req, res) => {
    try {
      const surveyId = pathId(req.params.id, 'Survey not found');
      const body = req.body || {};
      const kind = calc.validateQuestionKind(body.kind);
      const record = {
        tenant_id: req.tenantId,
        survey_id: surveyId,
        position: Number.isInteger(body.position) ? body.position : 1,
        kind,
        body: text(body.body, { max: calc.MAX_QUESTION_BODY, message: `Write the question text (up to ${calc.MAX_QUESTION_BODY} characters)`, required: true }),
        options: calc.validateOptions(body.options, kind),
        required: body.required !== false
      };
      const data = await one(hr(req).from('survey_questions').insert(record).select('*'), 'Not saved');
      res.status(201).json(data);
    } catch (error) {
      sendError(res, error);
    }
  });

  app.patch('/engagement-surveys/questions/:id', async (req, res) => {
    try {
      const questionId = pathId(req.params.id, 'Question not found');
      const existing = await one(hr(req).from('survey_questions').select('*')
        .eq('tenant_id', req.tenantId).eq('id', questionId), 'Question not found');
      const body = req.body || {};
      const patch = {};
      const kind = 'kind' in body ? calc.validateQuestionKind(body.kind) : existing.kind;
      if ('kind' in body) patch.kind = kind;
      if ('body' in body) patch.body = text(body.body, { max: calc.MAX_QUESTION_BODY, message: `Write the question text (up to ${calc.MAX_QUESTION_BODY} characters)`, required: true });
      if ('position' in body) patch.position = Number.isInteger(body.position) ? body.position : existing.position;
      if ('required' in body) patch.required = body.required !== false;
      if ('options' in body || 'kind' in body) patch.options = calc.validateOptions('options' in body ? body.options : existing.options, kind);
      if (!Object.keys(patch).length) throw badRequest('Nothing to change');
      const data = await one(hr(req).from('survey_questions').update(patch)
        .eq('tenant_id', req.tenantId).eq('id', questionId).select('*'), 'Question not found');
      res.json(data);
    } catch (error) {
      sendError(res, error);
    }
  });

  app.delete('/engagement-surveys/questions/:id', async (req, res) => {
    try {
      const questionId = pathId(req.params.id, 'Question not found');
      await one(hr(req).from('survey_questions').delete().eq('tenant_id', req.tenantId).eq('id', questionId).select('id'), 'Question not found');
      res.status(204).end();
    } catch (error) {
      sendError(res, error);
    }
  });

  // ---------------------------------------------------------------- respondents (the send/assign list)

  app.get('/engagement-surveys/:id/respondents', async (req, res) => {
    try {
      const surveyId = pathId(req.params.id, 'Survey not found');
      res.json(await rows(hr(req).from('survey_respondents').select('*')
        .eq('tenant_id', req.tenantId).eq('survey_id', surveyId).limit(MAX_RESPONDENTS)));
    } catch (error) {
      sendError(res, error);
    }
  });

  // Send the survey to a list of user ids. Idempotent: a user already on the list is left alone.
  app.post('/engagement-surveys/:id/respondents', async (req, res) => {
    try {
      const surveyId = pathId(req.params.id, 'Survey not found');
      const body = req.body || {};
      const userIds = Array.isArray(body.user_ids) ? body.user_ids : [];
      if (!userIds.length) throw badRequest('Choose at least one person to send this to');
      if (userIds.length > MAX_RESPONDENTS) throw badRequest(`Send to at most ${MAX_RESPONDENTS} people at once`);
      const cleaned = [...new Set(userIds.map((value) => bodyId(value, 'Each recipient must be a valid person')))];
      const existing = await rows(hr(req).from('survey_respondents').select('user_id')
        .eq('tenant_id', req.tenantId).eq('survey_id', surveyId).in('user_id', cleaned));
      const already = new Set(existing.map((row) => row.user_id));
      const toInsert = cleaned.filter((userId) => !already.has(userId))
        .map((userId) => ({ tenant_id: req.tenantId, survey_id: surveyId, user_id: userId }));
      if (toInsert.length) {
        const { error } = await hr(req).from('survey_respondents').insert(toInsert);
        if (error) throw error;
      }
      res.status(201).json({ sent: toInsert.length, already_sent: already.size });
    } catch (error) {
      sendError(res, error);
    }
  });

  app.delete('/engagement-surveys/:id/respondents/:userId', async (req, res) => {
    try {
      const surveyId = pathId(req.params.id, 'Survey not found');
      const userId = pathId(req.params.userId, 'Respondent not found');
      await one(hr(req).from('survey_respondents').delete()
        .eq('tenant_id', req.tenantId).eq('survey_id', surveyId).eq('user_id', userId).select('user_id'), 'Respondent not found');
      res.status(204).end();
    } catch (error) {
      sendError(res, error);
    }
  });

  // ---------------------------------------------------------------- submitting an answer (respondent, self only)

  // Submit all answers for one survey in one call. The database (hr.can_submit_survey) rejects this
  // unless the signed-in user is an assigned respondent and the survey is open; for an anonymous
  // survey the response row is inserted with no user_id, so nothing here or in the database ties the
  // answers back to the person who sent them.
  app.post('/engagement-surveys/:id/responses', async (req, res) => {
    try {
      const surveyId = pathId(req.params.id, 'Survey not found');
      const survey = await one(hr(req).from('surveys').select('*').eq('tenant_id', req.tenantId).eq('id', surveyId), 'Survey not found');
      const questions = await rows(hr(req).from('survey_questions').select('*')
        .eq('tenant_id', req.tenantId).eq('survey_id', surveyId).limit(MAX_QUESTIONS));
      const body = req.body || {};
      const rawAnswers = body.answers && typeof body.answers === 'object' ? body.answers : {};
      const answersByQuestionId = new Map(Object.entries(rawAnswers));
      const validated = calc.validateSubmission(questions, answersByQuestionId);

      // user_id is never read from the request: for an identified survey the database fills it from
      // auth.uid() (migration 6424's default on this column, same convention as hr.surveys.created_by);
      // for an anonymous survey it is forced to NULL here so no identity is ever stored.
      const record = {
        tenant_id: req.tenantId,
        survey_id: surveyId,
        department_id: optionalBodyId(body.department_id, 'Choose a department from your company'),
        location: text(body.location, { max: 120, message: 'Keep the location under 120 characters' }),
        submitted_at: new Date().toISOString()
      };
      if (survey.anonymous) record.user_id = null;
      const response = await one(hr(req).from('survey_responses').insert(record).select('*'), 'Not saved');

      if (validated.length) {
        const { error } = await hr(req).from('survey_answers').insert(
          validated.map((answer) => ({ ...answer, response_id: response.id, tenant_id: req.tenantId }))
        );
        if (error) throw error;
      }
      res.status(201).json({ response_id: response.id });
    } catch (error) {
      sendError(res, error);
    }
  });

  // ---------------------------------------------------------------- aggregate summary (owner/admin only)

  app.get('/engagement-surveys/:id/summary', async (req, res) => {
    try {
      const surveyId = pathId(req.params.id, 'Survey not found');
      const questions = await rows(hr(req).from('survey_questions').select('*')
        .eq('tenant_id', req.tenantId).eq('survey_id', surveyId).limit(MAX_QUESTIONS));
      const questionIds = questions.map((question) => question.id);
      const answers = questionIds.length
        ? await rows(hr(req).from('survey_answers').select('response_id, question_id, score, choice, body')
          .eq('tenant_id', req.tenantId).in('question_id', questionIds))
        : [];
      res.json(calc.summarize(questions, answers));
    } catch (error) {
      sendError(res, error);
    }
  });
};
