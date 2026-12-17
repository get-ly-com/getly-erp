// Audit-collaboration routes (migration 6404, compliance.audit_comments). A row here is a dated,
// attributed remark attached to either a whole audit engagement (compliance.audit_engagements) or
// one of its steps (compliance.audit_engagement_steps, see ./audit-sampling.js) -- a running
// discussion thread, not a file. Comments are append-only: there is no PUT/PATCH here, only a new
// comment or a delete by its own author or an owner/admin (moderation).
const { SUBJECT_TYPES, validateComment } = require('./audit-comments-calc');

const SUBJECT_TABLES = {
  audit_engagement: { table: 'audit_engagements', label: 'Audit engagement' },
  audit_engagement_step: { table: 'audit_engagement_steps', label: 'Audit engagement step' },
};

module.exports = function registerAuditComments(app, { sendError, UUID }) {
  const schema = (req) => req.db.schema('compliance');
  const comments = (req) => schema(req).from('audit_comments');

  const badRequest = (message) => Object.assign(new Error(message), { status: 400 });
  const notFound = (what) => Object.assign(new Error(`${what} not found`), { status: 404 });

  const requireId = (value, what) => {
    if (!UUID.test(value || '')) throw badRequest(`Invalid ${what} id`);
    return value;
  };

  // The subject the comment is about must exist for this tenant before we attach anything to it.
  const checkSubject = async (req, subjectType, subjectId) => {
    requireId(subjectId, 'subject');
    const subject = SUBJECT_TABLES[subjectType];
    const { data, error } = await schema(req).from(subject.table).select('id')
      .eq('tenant_id', req.tenantId).eq('id', subjectId).maybeSingle();
    if (error) throw error;
    if (!data) throw notFound(subject.label);
  };

  // Lists the discussion for one subject (an engagement or one of its steps), oldest first.
  app.get('/audit-comments', async (req, res) => {
    try {
      const subjectType = req.query.subject_type;
      const subjectId = req.query.subject_id;
      if (!SUBJECT_TYPES.includes(subjectType)) throw badRequest(`subject_type must be one of: ${SUBJECT_TYPES.join(', ')}`);
      requireId(subjectId, 'subject');
      const { data, error } = await comments(req).select('*')
        .eq('tenant_id', req.tenantId).eq('subject_type', subjectType).eq('subject_id', subjectId)
        .order('created_at', { ascending: true });
      if (error) throw error;
      res.json(data || []);
    } catch (error) {
      sendError(res, error);
    }
  });

  // Posts a new remark on an engagement or a step.
  app.post('/audit-comments', async (req, res) => {
    try {
      const body = req.body || {};
      const subjectType = body.subject_type;
      const commentBody = typeof body.body === 'string' ? body.body.trim() : body.body;
      const errors = validateComment({ subjectType, body: commentBody });
      if (errors.length) throw badRequest(errors.join('; '));
      await checkSubject(req, subjectType, body.subject_id);

      const { data, error } = await comments(req)
        .insert([{ tenant_id: req.tenantId, subject_type: subjectType, subject_id: body.subject_id, body: commentBody }])
        .select();
      if (error) throw error;
      res.status(201).json(data[0]);
    } catch (error) {
      sendError(res, error);
    }
  });

  // Removes one comment. RLS restricts this to the comment's own author or an owner/admin.
  app.delete('/audit-comments/:id', async (req, res) => {
    try {
      const id = requireId(req.params.id, 'comment');
      const { data, error } = await comments(req).delete()
        .eq('tenant_id', req.tenantId).eq('id', id)
        .select();
      if (error) throw error;
      if (!data || !data.length) throw notFound('Comment');
      res.status(204).end();
    } catch (error) {
      sendError(res, error);
    }
  });
};
