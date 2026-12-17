// Interview feedback: scorecards an interviewer fills in after an interview, and the hiring
// manager's decision informed by them. Deterministic data entry and a read rollup -- no AI/ML
// scoring of interview performance. Needs the service middleware to set req.tenantId and req.db,
// as hr-service does.
const calc = require('./interview-feedback-calc');

module.exports = function register(app, { sendError, UUID }) {
  const hr = (req) => req.db.schema('hr');
  const badRequest = (message) => Object.assign(new Error(message), { status: 400 });

  const uuid = (value, message) => {
    if (typeof value !== 'string' || !UUID.test(value)) throw badRequest(message);
    return value;
  };

  const optionalUuid = (value, message) => (value === '' || value === null || value === undefined ? null : uuid(value, message));

  // The gateway forwards the caller's own bearer token; this is the only way for a service to
  // learn who is calling (there is no separate x-user-id header), and matches api-gateway's own
  // requireUser check. The client cannot claim to be a different author -- the token says who they are.
  const currentUserId = async (req) => {
    const [scheme, token] = String(req.headers.authorization || '').split(' ');
    if (scheme !== 'Bearer' || !token) throw Object.assign(new Error('Sign in required'), { status: 401 });
    const { data, error } = await req.db.auth.getUser(token);
    if (error || !data?.user) throw Object.assign(new Error('Sign in required'), { status: 401 });
    return data.user.id;
  };

  // Submit a scorecard for a candidate, optionally tied to one interview. The database decides
  // who may author it: owner/admin for anyone, or the interviewer listed on that interview.
  app.post('/recruit/scorecards', async (req, res) => {
    try {
      const body = req.body || {};
      const authorId = await currentUserId(req);
      const record = {
        tenant_id: req.tenantId,
        applicant_id: uuid(body.applicant_id, 'Choose a candidate'),
        interview_id: optionalUuid(body.interview_id, 'Choose a valid interview'),
        author_id: authorId,
        ratings: calc.validateRatings(body.ratings),
        overall: calc.validateOverall(body.overall),
        recommendation: calc.validateRecommendation(body.recommendation),
        notes: calc.validateNotes(body.notes)
      };
      const { data, error } = await hr(req).from('scorecards').insert([record]).select('*').single();
      if (error) throw error;
      res.status(201).json(data);
    } catch (error) {
      sendError(res, error);
    }
  });

  // Edit a scorecard. Only its author, or an owner/admin, can reach it -- the database enforces that.
  app.put('/recruit/scorecards/:id', async (req, res) => {
    try {
      const body = req.body || {};
      const scorecardId = uuid(req.params.id, 'Scorecard not found');
      const update = {
        ratings: calc.validateRatings(body.ratings),
        overall: calc.validateOverall(body.overall),
        recommendation: calc.validateRecommendation(body.recommendation),
        notes: calc.validateNotes(body.notes),
        updated_at: new Date().toISOString()
      };
      const { data, error } = await hr(req).from('scorecards').update(update)
        .eq('id', scorecardId).eq('tenant_id', req.tenantId).select('*').maybeSingle();
      if (error) throw error;
      if (!data) return res.status(404).json({ error: 'Scorecard not found, or you cannot edit it' });
      res.json(data);
    } catch (error) {
      sendError(res, error);
    }
  });

  // Scorecards for one candidate. Database policies decide which rows come back: owner/admin see
  // every scorecard for the tenant, anyone else sees only the ones they authored.
  app.get('/recruit/scorecards', async (req, res) => {
    try {
      const applicantId = uuid(req.query.applicant_id, 'Choose a candidate');
      const { data, error } = await hr(req).from('scorecards').select('*')
        .eq('tenant_id', req.tenantId).eq('applicant_id', applicantId)
        .order('created_at', { ascending: true });
      if (error) throw error;
      res.json(data || []);
    } catch (error) {
      sendError(res, error);
    }
  });

  // Average per-competency and overall score across whichever scorecards the caller can see for
  // this candidate. A plain arithmetic mean -- no weighting, no model.
  app.get('/recruit/scorecards/rollup', async (req, res) => {
    try {
      const applicantId = uuid(req.query.applicant_id, 'Choose a candidate');
      const { data, error } = await hr(req).from('scorecards').select('overall, recommendation, ratings')
        .eq('tenant_id', req.tenantId).eq('applicant_id', applicantId);
      if (error) throw error;
      res.json(calc.rollupScorecards(data || []));
    } catch (error) {
      sendError(res, error);
    }
  });

  // Record a hiring decision for one stage. Owner/admin only -- there is no separate "manager" role.
  app.post('/recruit/decisions', async (req, res) => {
    try {
      const body = req.body || {};
      const decidedBy = await currentUserId(req);
      const record = {
        tenant_id: req.tenantId,
        applicant_id: uuid(body.applicant_id, 'Choose a candidate'),
        stage: calc.validateStage(body.stage),
        decision: calc.validateDecision(body.decision),
        reason: calc.validateReason(body.reason),
        decided_by: decidedBy
      };
      const { data, error } = await hr(req).from('manager_decisions').insert([record]).select('*').single();
      if (error) throw error;
      res.status(201).json(data);
    } catch (error) {
      sendError(res, error);
    }
  });

  // Update a decision already on record -- correcting a reason, or moving a hold to a final call.
  // Re-stamps who decided it, so the record always says who is answering for the latest decision.
  app.put('/recruit/decisions/:id', async (req, res) => {
    try {
      const body = req.body || {};
      const decisionId = uuid(req.params.id, 'Decision not found');
      const decidedBy = await currentUserId(req);
      const update = {
        decision: calc.validateDecision(body.decision),
        reason: calc.validateReason(body.reason),
        decided_by: decidedBy,
        decided_at: new Date().toISOString()
      };
      const { data, error } = await hr(req).from('manager_decisions').update(update)
        .eq('id', decisionId).eq('tenant_id', req.tenantId).select('*').maybeSingle();
      if (error) throw error;
      if (!data) return res.status(404).json({ error: 'Decision not found, or only owners and admins can do that' });
      res.json(data);
    } catch (error) {
      sendError(res, error);
    }
  });

  // Decisions recorded for one candidate, latest first. Owner/admin only.
  app.get('/recruit/decisions', async (req, res) => {
    try {
      const applicantId = uuid(req.query.applicant_id, 'Choose a candidate');
      const { data, error } = await hr(req).from('manager_decisions').select('*')
        .eq('tenant_id', req.tenantId).eq('applicant_id', applicantId)
        .order('decided_at', { ascending: false });
      if (error) throw error;
      res.json(data || []);
    } catch (error) {
      sendError(res, error);
    }
  });
};
