// Generic compliance attestation routes (grc.attestations / grc.attestation_responses). Rules
// live in ./attestations-calc.js; this file validates input and talks to the two tables
// directly, the same plain-CRUD convention ./audit-comments.js and ./evidence.js use (no RPC --
// RLS alone enforces who may write what; see migration 6414, NOT yet applied live).
//
// GET  /attestations                  -- any tenant member (attestations_member_read, live)
// GET  /attestations/:id              -- any tenant member; its responses are filtered by RLS
// POST /attestations                  -- owner, admin, accountant (enforced by RLS)
// POST /attestations/:id/responses    -- the caller attesting for themselves (owner, admin,
//                                         accountant; enforced by RLS), confirm or decline-with-
//                                         note, upserted so re-submitting amends the same row
const { validateAttestation, validateResponse, isOverdue } = require('./attestations-calc');

const todayIso = () => new Date().toISOString().slice(0, 10);

module.exports = function registerAttestations(app, { sendError, UUID }) {
  const schema = (req) => req.db.schema('grc');
  const attestations = (req) => schema(req).from('attestations');
  const responses = (req) => schema(req).from('attestation_responses');

  const badRequest = (message) => Object.assign(new Error(message), { status: 400 });
  const notFound = (what) => Object.assign(new Error(`${what} not found`), { status: 404 });

  const requireId = (value, what) => {
    if (!UUID.test(value || '')) throw badRequest(`Invalid ${what} id`);
    return value;
  };

  const text = (value, max) => {
    if (value === undefined || value === null) return null;
    const trimmed = String(value).trim();
    return trimmed ? trimmed.slice(0, max) : null;
  };

  // A control_id, when given, must point at a real control for this tenant -- same
  // subject-must-exist check ./evidence.js and ./audit-comments.js use for their own FKs.
  const checkControl = async (req, controlId) => {
    if (controlId === undefined || controlId === null || controlId === '') return null;
    requireId(controlId, 'control');
    const { data, error } = await schema(req).from('controls').select('id')
      .eq('tenant_id', req.tenantId).eq('id', controlId).maybeSingle();
    if (error) throw error;
    if (!data) throw notFound('Control');
    return controlId;
  };

  const loadAttestation = async (req, id) => {
    const { data, error } = await attestations(req).select('*')
      .eq('tenant_id', req.tenantId).eq('id', id).maybeSingle();
    if (error) throw error;
    if (!data) throw notFound('Attestation');
    return data;
  };

  // Lists every attestation request visible to this tenant member, most urgent first, each
  // carrying whether it is overdue and, if the caller has already answered, their own response.
  // Pass ?overdue=true to see only the ones past their due date.
  app.get('/attestations', async (req, res) => {
    try {
      const { data, error } = await attestations(req).select('*')
        .eq('tenant_id', req.tenantId)
        .order('due_on', { ascending: true, nullsFirst: false })
        .order('created_at', { ascending: false });
      if (error) throw error;
      const rows = data || [];

      let myResponses = [];
      if (rows.length && req.userId) {
        const ids = rows.map((row) => row.id);
        const { data: respData, error: respError } = await responses(req)
          .select('attestation_id, answer, comment, answered_at')
          .eq('tenant_id', req.tenantId).eq('user_id', req.userId).in('attestation_id', ids);
        if (respError) throw respError;
        myResponses = respData || [];
      }
      const myResponseByAttestation = new Map(myResponses.map((row) => [row.attestation_id, row]));

      const today = todayIso();
      const shaped = rows.map((row) => ({
        ...row,
        overdue: isOverdue(row, today),
        my_response: myResponseByAttestation.get(row.id) || null,
      }));

      res.json(req.query.overdue === 'true' ? shaped.filter((row) => row.overdue) : shaped);
    } catch (error) {
      sendError(res, error);
    }
  });

  // One attestation plus every response the caller is allowed to see on it (their own row
  // always; every member's row if owner/admin/accountant, per the live RLS policy).
  app.get('/attestations/:id', async (req, res) => {
    try {
      const id = requireId(req.params.id, 'attestation');
      const attestation = await loadAttestation(req, id);
      const { data, error } = await responses(req).select('*')
        .eq('tenant_id', req.tenantId).eq('attestation_id', id)
        .order('answered_at', { ascending: false });
      if (error) throw error;
      res.json({ ...attestation, overdue: isOverdue(attestation, todayIso()), responses: data || [] });
    } catch (error) {
      sendError(res, error);
    }
  });

  // Creates a new attestation request. RLS restricts this to owner, admin and accountant.
  app.post('/attestations', async (req, res) => {
    try {
      const body = req.body || {};
      const errors = validateAttestation({ title: body.title, statement: body.statement, period: body.period, dueOn: body.due_on });
      if (errors.length) throw badRequest(errors.join('; '));
      const controlId = await checkControl(req, body.control_id);

      const { data, error } = await attestations(req).insert([{
        tenant_id: req.tenantId,
        title: text(body.title, 300),
        statement: text(body.statement, 4000),
        period: text(body.period, 100) || '',
        due_on: body.due_on || null,
        control_id: controlId,
      }]).select();
      if (error) throw error;
      res.status(201).json(data[0]);
    } catch (error) {
      sendError(res, error);
    }
  });

  // The caller attests for themselves: confirm, or decline with a required note. Submitting
  // again amends the same response row (unique on attestation_id + user_id, per the live
  // schema) rather than creating a second one. RLS restricts this to owner, admin and
  // accountant, and to the caller's own user_id -- nobody can respond on another member's behalf.
  app.post('/attestations/:id/responses', async (req, res) => {
    try {
      const id = requireId(req.params.id, 'attestation');
      await loadAttestation(req, id);
      const body = req.body || {};
      const errors = validateResponse({ answer: body.answer, comment: body.comment });
      if (errors.length) throw badRequest(errors.join('; '));

      const { data, error } = await responses(req).upsert([{
        tenant_id: req.tenantId,
        attestation_id: id,
        user_id: req.userId,
        answer: body.answer,
        comment: text(body.comment, 2000) || '',
        answered_at: new Date().toISOString(),
      }], { onConflict: 'attestation_id,user_id' }).select();
      if (error) throw error;
      res.status(201).json(data[0]);
    } catch (error) {
      sendError(res, error);
    }
  });
};
