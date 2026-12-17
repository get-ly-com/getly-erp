// Processing-activity register + DPIA routes. grc.processing (read), grc.save_dpia (create/edit)
// and grc.sign_off_dpia (the Article 36 sign-off) already exist live and already enforce
// everything (owner/admin for every write, via accounting.require_manager; the Article 36
// high-residual-risk gate; the live RLS on grc.dpias/grc.dpia_risks: a RESTRICTIVE access_view
// plus a PERMISSIVE managers_only). This file only gives them a route -- see migration 6432's
// header for the read-only findings that led here.
//
// GET  /privacy/processing             -- any tenant member; dpias/risks come back empty unless
//                                           the caller is a processing manager (grc.processing
//                                           itself decides that, not this route)
// POST /privacy/dpias                  -- create; owner/admin only (grc.save_dpia)
// PUT  /privacy/dpias/:id               -- edit; owner/admin only (grc.save_dpia)
// POST /privacy/dpias/:id/sign-off      -- owner/admin only (grc.sign_off_dpia)
const { validateDpiaInput, validateSignOff } = require('./dpias-calc');

module.exports = function registerDpias(app, { sendError, UUID }) {
  const schema = (req) => req.db.schema('grc');

  const badRequest = (message) => Object.assign(new Error(message), { status: 400 });

  const requireId = (value, what) => {
    if (!UUID.test(value || '')) throw badRequest(`Invalid ${what} id`);
    return value;
  };

  // grc.*'s SECURITY DEFINER functions raise plain messages (Postgres error P0001) for a role
  // refusal, a missing activity and a missing DPIA alike -- the same split sox-controls.js and
  // mobile-sync.js already use: "not found" reads as 404, anything else as 400.
  const fromRpcError = (error) => {
    if (error?.code === 'P0001') {
      const status = /not found$/i.test(error.message || '') ? 404 : 400;
      return Object.assign(new Error(error.message), { status });
    }
    return error;
  };

  const callRpc = async (req, name, params = {}) => {
    const { data, error } = await schema(req).rpc(name, { p_tenant: req.tenantId, ...params });
    if (error) throw fromRpcError(error);
    return data;
  };

  const toDpiaPayload = (body) => ({
    activity_id: body.activity_id,
    title: body.title,
    description: body.description,
    necessity: body.necessity,
    proportionality: body.proportionality,
    status: body.status,
    dpo_advice: body.dpo_advice,
    dpo_advice_on: body.dpo_advice_on,
    risks: body.risks,
  });

  // The full processing-activity register plus every DPIA (with its nested risks) the caller may
  // manage, retention schedule and stats -- grc.processing already shapes all of it.
  app.get('/privacy/processing', async (req, res) => {
    try {
      res.json(await callRpc(req, 'processing'));
    } catch (error) {
      sendError(res, error);
    }
  });

  app.post('/privacy/dpias', async (req, res) => {
    try {
      const body = req.body || {};
      const errors = validateDpiaInput({
        activityId: body.activity_id, description: body.description, necessity: body.necessity,
        proportionality: body.proportionality, dpoAdvice: body.dpo_advice, risks: body.risks,
      });
      if (errors.length) throw badRequest(errors.join('; '));
      const id = await callRpc(req, 'save_dpia', { p_id: null, p_data: toDpiaPayload(body) });
      res.status(201).json({ id });
    } catch (error) {
      sendError(res, error);
    }
  });

  app.put('/privacy/dpias/:id', async (req, res) => {
    try {
      const id = requireId(req.params.id, 'DPIA');
      const body = req.body || {};
      const errors = validateDpiaInput({
        activityId: body.activity_id, description: body.description, necessity: body.necessity,
        proportionality: body.proportionality, dpoAdvice: body.dpo_advice, risks: body.risks,
      });
      if (errors.length) throw badRequest(errors.join('; '));
      const savedId = await callRpc(req, 'save_dpia', { p_id: id, p_data: toDpiaPayload(body) });
      res.json({ id: savedId });
    } catch (error) {
      sendError(res, error);
    }
  });

  // Signs off the DPIA: records the outcome (proceed / proceed_with_changes / consult_regulator),
  // who signed it off and the next review date. grc.sign_off_dpia itself refuses a 'proceed'-style
  // outcome while a high residual risk is still on the register (Article 36).
  app.post('/privacy/dpias/:id/sign-off', async (req, res) => {
    try {
      const id = requireId(req.params.id, 'DPIA');
      const body = req.body || {};
      const errors = validateSignOff({ outcome: body.outcome, signoffBy: body.signoff_by, outcomeNote: body.outcome_note });
      if (errors.length) throw badRequest(errors.join('; '));
      const nextReviewOn = await callRpc(req, 'sign_off_dpia', {
        p_id: id,
        p_data: { outcome: body.outcome, signoff_by: body.signoff_by, signoff_on: body.signoff_on, next_review_on: body.next_review_on, outcome_note: body.outcome_note },
      });
      res.json({ next_review_on: nextReviewOn });
    } catch (error) {
      sendError(res, error);
    }
  });
};
