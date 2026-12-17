// Generic evidence-attachment routes (migration 6395, compliance.evidence_attachments). A row here
// is a reference to a supporting document -- a screenshot, an exported report, a signed sign-off --
// attached to either an audit engagement step (compliance.audit_engagement_steps, see
// ./audit-sampling.js) or a SOX control test sample (compliance.sox_control_samples, see
// ./sox-controls.js). This stores only a path, a file name and a description, the same convention
// grc.vendor_evidence already uses; there is no file-upload mechanism here, that is out of scope.
const { SUBJECT_TYPES, validateEvidence } = require('./evidence-calc');

const SUBJECT_TABLES = {
  audit_engagement_step: { table: 'audit_engagement_steps', label: 'Audit engagement step' },
  sox_control_sample: { table: 'sox_control_samples', label: 'SOX control sample' },
};

module.exports = function registerEvidence(app, { sendError, UUID }) {
  const schema = (req) => req.db.schema('compliance');
  const evidence = (req) => schema(req).from('evidence_attachments');

  const badRequest = (message) => Object.assign(new Error(message), { status: 400 });
  const notFound = (what) => Object.assign(new Error(`${what} not found`), { status: 404 });

  const requireId = (value, what) => {
    if (!UUID.test(value || '')) throw badRequest(`Invalid ${what} id`);
    return value;
  };

  const text = (value, max) => (value === undefined || value === null ? null : String(value).trim().slice(0, max) || null);

  // The subject the evidence points at must exist for this tenant before we attach anything to it.
  const checkSubject = async (req, subjectType, subjectId) => {
    requireId(subjectId, 'subject');
    const subject = SUBJECT_TABLES[subjectType];
    const { data, error } = await schema(req).from(subject.table).select('id')
      .eq('tenant_id', req.tenantId).eq('id', subjectId).maybeSingle();
    if (error) throw error;
    if (!data) throw notFound(subject.label);
  };

  // Lists the evidence attached to one subject (an audit step or a SOX control sample).
  app.get('/evidence', async (req, res) => {
    try {
      const subjectType = req.query.subject_type;
      const subjectId = req.query.subject_id;
      if (!SUBJECT_TYPES.includes(subjectType)) throw badRequest(`subject_type must be one of: ${SUBJECT_TYPES.join(', ')}`);
      requireId(subjectId, 'subject');
      const { data, error } = await evidence(req).select('*')
        .eq('tenant_id', req.tenantId).eq('subject_type', subjectType).eq('subject_id', subjectId)
        .order('uploaded_at', { ascending: false });
      if (error) throw error;
      res.json(data || []);
    } catch (error) {
      sendError(res, error);
    }
  });

  // Attaches an evidence reference to an audit step or a SOX control sample.
  app.post('/evidence', async (req, res) => {
    try {
      const body = req.body || {};
      const subjectType = body.subject_type;
      const filePath = text(body.file_path, 1000);
      const fileName = text(body.file_name, 300);
      const description = text(body.description, 2000);
      const errors = validateEvidence({ subjectType, filePath, fileName, description });
      if (errors.length) throw badRequest(errors.join('; '));
      await checkSubject(req, subjectType, body.subject_id);

      const { data, error } = await evidence(req)
        .insert([{
          tenant_id: req.tenantId,
          subject_type: subjectType,
          subject_id: body.subject_id,
          file_path: filePath,
          file_name: fileName,
          description,
        }])
        .select();
      if (error) throw error;
      res.status(201).json(data[0]);
    } catch (error) {
      sendError(res, error);
    }
  });

  // Removes one evidence reference. Never touches the underlying file -- there isn't one here.
  app.delete('/evidence/:id', async (req, res) => {
    try {
      const id = requireId(req.params.id, 'evidence');
      const { data, error } = await evidence(req).delete()
        .eq('tenant_id', req.tenantId).eq('id', id)
        .select();
      if (error) throw error;
      if (!data || !data.length) throw notFound('Evidence');
      res.status(204).end();
    } catch (error) {
      sendError(res, error);
    }
  });
};
