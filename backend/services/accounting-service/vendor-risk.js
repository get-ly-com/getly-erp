// Vendor risk assessment (Vendor Management gap register, MEDIUM priority, migration: none --
// see vendor-risk-calc.js for why). Thin route layer over the already-live grc.vendor_* schema
// and its deterministic rule functions (grc.vendor_tier, grc.vendor_review_months,
// grc.vendor_rating_of, grc.vendor_risk). Every database function re-validates and enforces
// access itself (accounting.require_member / accounting.require_manager), so this layer only
// adds friendlier 400s and keeps route shapes consistent with the rest of this service.
//
// RLS roles: tenant_members.role is one of owner, admin, accountant, viewer for this tenant
// (enforced by the database, not here) -- grc.must_read allows any member to read, and
// accounting.require_member/require_manager gate writes and deletes respectively.
const {
  VendorRiskError,
  requireId,
  validateProfileInput,
  validateEvidenceInput,
  validateFindingInput,
  validateActionInput,
  validateAssessmentInput
} = require('./vendor-risk-calc');

const DELETABLE_KINDS = ['profile', 'template', 'assessment', 'evidence', 'finding', 'action', 'processing_link'];

module.exports = function vendorRisk(app, { sendError }) {
  const grc = (req) => req.db.schema('grc');
  const rpc = async (req, fn, params) => {
    const { data, error } = await grc(req).rpc(fn, { p_tenant: req.tenantId, ...params });
    if (error) throw error;
    return data;
  };

  // Dashboard: every supplier's profile, tier, rating, evidence/finding/action counts, plus
  // the templates, open risks, processing activities and people needed to act on them.
  app.get('/vendor-risk', async (req, res) => {
    try {
      res.json(await rpc(req, 'vendor_risk', {}));
    } catch (error) {
      sendError(res, error);
    }
  });

  // One supplier's full history: assessments with answers, evidence, findings with their
  // remediation actions, and linked data-processing activities.
  app.get('/vendor-risk/profiles/:id', async (req, res) => {
    try {
      const id = requireId(req.params.id, 'a supplier profile');
      res.json(await rpc(req, 'vendor_risk_detail', { p_id: id }));
    } catch (error) {
      sendError(res, error);
    }
  });

  // Create or update a supplier's risk profile (criticality, data access, owner, review cycle).
  app.post('/vendor-risk/profiles', async (req, res) => {
    try {
      const data = validateProfileInput(req.body || {});
      const id = await rpc(req, 'save_vendor_profile', { p_id: req.body?.id || null, p_data: data });
      res.status(req.body?.id ? 200 : 201).json({ id });
    } catch (error) {
      sendError(res, error);
    }
  });

  // Record a completed manual review and move the next-review date on.
  app.post('/vendor-risk/profiles/:id/review', async (req, res) => {
    try {
      const id = requireId(req.params.id, 'a supplier profile');
      const next_review_on = await rpc(req, 'review_vendor', { p_id: id, p_note: req.body?.note || null });
      res.json({ next_review_on });
    } catch (error) {
      sendError(res, error);
    }
  });

  // Raise this supplier onto the risk register (idempotent: fails if already linked).
  app.post('/vendor-risk/profiles/:id/raise', async (req, res) => {
    try {
      const id = requireId(req.params.id, 'a supplier profile');
      const risk_id = await rpc(req, 'raise_vendor_risk', { p_id: id });
      res.status(201).json({ risk_id });
    } catch (error) {
      sendError(res, error);
    }
  });

  // Add or update financial/compliance evidence on file for a supplier: certifications
  // (SOC2/ISO27001), a DPA, a pen test, insurance, or any other document, with an expiry date
  // the dashboard watches (grc.vendor_risk reports evidence_expired / evidence_expiring).
  app.post('/vendor-risk/evidence', async (req, res) => {
    try {
      const data = validateEvidenceInput(req.body || {});
      const id = await rpc(req, 'save_vendor_evidence', { p_id: req.body?.id || null, p_data: data });
      res.status(req.body?.id ? 200 : 201).json({ id });
    } catch (error) {
      sendError(res, error);
    }
  });

  // Start a risk assessment against a template, either filled in by us or sent to the supplier
  // through the portal (method: 'portal' returns a token for the portal link).
  app.post('/vendor-risk/assessments', async (req, res) => {
    try {
      const profileId = requireId(req.body?.profile_id, 'a supplier profile');
      const data = validateAssessmentInput(req.body || {});
      res.status(201).json(await rpc(req, 'start_vendor_assessment', { p_profile: profileId, p_data: data }));
    } catch (error) {
      sendError(res, error);
    }
  });

  // Close out an assessment: scores the answers, suggests a rating, and (if you pick a
  // different rating than the score suggests) requires a note saying why.
  app.post('/vendor-risk/assessments/:id/complete', async (req, res) => {
    try {
      const id = requireId(req.params.id, 'an assessment');
      res.json(await rpc(req, 'complete_vendor_assessment', { p_id: id, p_rating: req.body?.rating || null, p_note: req.body?.note || null }));
    } catch (error) {
      sendError(res, error);
    }
  });

  // Cancel an assessment that is still open (draft, sent or submitted).
  app.post('/vendor-risk/assessments/:id/cancel', async (req, res) => {
    try {
      const id = requireId(req.params.id, 'an assessment');
      await rpc(req, 'cancel_vendor_assessment', { p_id: id });
      res.status(204).end();
    } catch (error) {
      sendError(res, error);
    }
  });

  // Log a finding (from an assessment or raised directly) against a supplier.
  app.post('/vendor-risk/findings', async (req, res) => {
    try {
      const data = validateFindingInput(req.body || {});
      const id = await rpc(req, 'save_vendor_finding', { p_id: req.body?.id || null, p_data: data });
      res.status(req.body?.id ? 200 : 201).json({ id });
    } catch (error) {
      sendError(res, error);
    }
  });

  // Track a remediation action against a finding.
  app.post('/vendor-risk/actions', async (req, res) => {
    try {
      const data = validateActionInput(req.body || {});
      const id = await rpc(req, 'save_vendor_action', { p_id: req.body?.id || null, p_data: data });
      res.status(req.body?.id ? 200 : 201).json({ id });
    } catch (error) {
      sendError(res, error);
    }
  });

  // Delete a profile, template, assessment, evidence, finding, action or processing link.
  // The database decides who may delete which kind (profiles/templates need a manager).
  app.delete('/vendor-risk/:kind/:id', async (req, res) => {
    try {
      if (!DELETABLE_KINDS.includes(req.params.kind)) throw new VendorRiskError('Unknown record');
      const id = requireId(req.params.id, 'a record');
      res.json(await rpc(req, 'delete_vendor_record', { p_kind: req.params.kind, p_id: id }));
    } catch (error) {
      sendError(res, error);
    }
  });
};
