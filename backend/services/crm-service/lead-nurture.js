// Lead scoring and nurture due-step routes. Compute only: these routes read the posted data, write nothing
// and send nothing. Sending is done by the sequence runner, which records each step once per lead.
const { scoreLead, dueNurtureSteps } = require('./lead-nurture-calc');

const requireObject = (value, label) => {
  if (!value || typeof value !== 'object' || Array.isArray(value)) throw new Error(`${label} must be an object`);
  return value;
};

const parseNow = (value) => {
  if (value === undefined || value === null || value === '') return Date.now();
  const time = Date.parse(value);
  if (!Number.isFinite(time)) throw new Error('now must be a date');
  return time;
};

const parseTargets = (options) => {
  requireObject(options, 'options');
  const list = (value) => (Array.isArray(value) ? value.filter((item) => typeof item === 'string').slice(0, 100) : []);
  return { target_industries: list(options.target_industries), target_countries: list(options.target_countries) };
};

module.exports = function register(app, { sendError, UUID }) {
  // Body: { lead_id?, lead, signals?, options? } -> { lead_id, score, fit, engagement, reasons }
  app.post('/lead-nurture/score', (req, res) => {
    try {
      const body = req.body || {};
      const leadId = body.lead_id ?? null;
      if (leadId !== null && !UUID.test(leadId)) throw new Error('lead_id must be an id');
      const result = scoreLead(
        requireObject(body.lead, 'lead'),
        requireObject(body.signals ?? {}, 'signals'),
        { ...parseTargets(body.options ?? {}), now: parseNow(body.now) }
      );
      res.json({ lead_id: leadId, ...result });
    } catch (error) {
      sendError(res, error);
    }
  });

  // Body: { steps: [{ delay_days }], enrollment: { enrolled_at, status, sent_step_indexes, replied_at?, converted_at? }, now? }
  // -> { due, next, stopped_reason, completed }. Returns what is due; sends nothing.
  app.post('/lead-nurture/due', (req, res) => {
    try {
      const body = req.body || {};
      if (!Array.isArray(body.steps)) throw new Error('steps must be a list');
      const enrollment = requireObject(body.enrollment, 'enrollment');
      res.json(dueNurtureSteps(body.steps, enrollment, { now: parseNow(body.now) }));
    } catch (error) {
      sendError(res, error);
    }
  });
};
