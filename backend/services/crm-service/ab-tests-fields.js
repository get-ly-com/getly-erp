// Pure validation/shaping helpers for marketing.ab_tests (A/B testing on a campaign's subject,
// preheader and blocks). One row per campaign (campaign_id is the primary key and FK to
// marketing.campaigns(id) ON DELETE CASCADE), so "create" really means "attach a test to a
// campaign" and is implemented as an upsert by the route layer.
//
// These mirror the table's own CHECK constraints (migration already live) so the route gives a
// friendly 400 before the database would reject it with a less readable error:
//   - metric: 'open' | 'click'
//   - stage: 'ready' | 'waiting' | 'testing' | 'done'
//   - winner: 'a' | 'b'
//   - test_percent: 2-100, wait_hours: 1-72
//   - subject_b <= 200 chars, preheader_b <= 200 chars, problem <= 300 chars
//   - blocks_b, when present, must be a JSON array

const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const METRICS = ['open', 'click'];
const WINNERS = ['a', 'b'];

const requireUuid = (value, label) => {
  if (typeof value !== 'string' || !UUID.test(value)) throw new Error(`${label} must be an id`);
  return value;
};

const optionalText = (value, label, max) => {
  if (value === undefined) return undefined;
  if (value === null || value === '') return null;
  if (typeof value !== 'string' || value.length > max) throw new Error(`${label} must be text up to ${max} characters`);
  return value;
};

const optionalBlocks = (value) => {
  if (value === undefined) return undefined;
  if (value === null) return null;
  if (!Array.isArray(value)) throw new Error('blocks_b must be a list of blocks');
  return value;
};

const optionalInt = (value, label, min, max) => {
  if (value === undefined) return undefined;
  const parsed = Number(value);
  if (!Number.isInteger(parsed) || parsed < min || parsed > max) throw new Error(`${label} must be a whole number from ${min} to ${max}`);
  return parsed;
};

const optionalBool = (value, label) => {
  if (value === undefined) return undefined;
  if (typeof value !== 'boolean') throw new Error(`${label} must be true or false`);
  return value;
};

const optionalMetric = (value) => {
  if (value === undefined) return undefined;
  if (!METRICS.includes(value)) throw new Error("metric must be 'open' or 'click'");
  return value;
};

// Drops keys whose value is undefined, so a PATCH-style update only touches what was sent
const compact = (fields) => Object.fromEntries(Object.entries(fields).filter(([, value]) => value !== undefined));

// Fields accepted when attaching/updating a test's own settings (not its lifecycle, which the
// start/winner actions below own instead)
const settingsFields = (body) => compact({
  subject_b: optionalText(body.subject_b, 'subject_b', 200),
  preheader_b: optionalText(body.preheader_b, 'preheader_b', 200),
  blocks_b: optionalBlocks(body.blocks_b),
  test_percent: optionalInt(body.test_percent, 'test_percent', 2, 100),
  wait_hours: optionalInt(body.wait_hours, 'wait_hours', 1, 72),
  metric: optionalMetric(body.metric),
  enabled: optionalBool(body.enabled, 'enabled')
});

// POST /ab-tests body -> upsert fields, including the campaign it attaches to
const createFields = (body) => ({
  campaign_id: requireUuid(body.campaign_id, 'campaign_id'),
  ...settingsFields(body)
});

// PUT /ab-tests/:campaignId body -> fields to patch; campaign_id is not one of them
const updateFields = (body) => {
  const fields = settingsFields(body);
  if (!Object.keys(fields).length) throw new Error('Nothing to update');
  return fields;
};

// Moves a ready test into its waiting window: sets start_at to now and decide_at to
// start_at + wait_hours, the same window the table's own wait_hours describes.
const startFields = (waitHours, now = new Date()) => {
  const start = now;
  const decide = new Date(start.getTime() + waitHours * 3600 * 1000);
  return { stage: 'waiting', start_at: start.toISOString(), decide_at: decide.toISOString() };
};

// Declares a winner and closes the test out. `result` is optional free-form jsonb (e.g. the
// open/click counts that led to the call); it is stored as-is, never computed here.
const winnerFields = (body, now = new Date()) => {
  if (!WINNERS.includes(body.winner)) throw new Error("winner must be 'a' or 'b'");
  if (body.result !== undefined && body.result !== null && (typeof body.result !== 'object' || Array.isArray(body.result))) {
    throw new Error('result must be an object');
  }
  return {
    winner: body.winner,
    result: body.result ?? null,
    stage: 'done',
    decided_at: now.toISOString()
  };
};

module.exports = { createFields, updateFields, startFields, winnerFields, settingsFields };
