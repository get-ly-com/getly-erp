// Pure field validation/shaping for marketing.campaigns and marketing.journeys.
// No I/O, no AI/ML, no send/dispatch logic lives here -- just turning a request body into the
// row shape the database expects, or throwing a user-facing message. See marketing.js for the
// routes that use these, and the migration 6420 header comment for the live-schema findings
// behind this scope.

const CAMPAIGN_CHANNELS = ['email', 'sms', 'push', 'whatsapp'];

// Deterministic step kinds only. "send_email"/"send_sms" describe what a step is FOR, not an
// actual integration call -- nothing in this wave ever dispatches a message.
const STEP_TYPES = ['send_email', 'send_sms', 'wait', 'condition'];

const STEP_ID = /^[a-zA-Z0-9_-]{1,64}$/;

const optional = (value) => (value === '' || value === undefined ? null : value);

const requireNonEmptyString = (value, label) => {
  if (typeof value !== 'string' || !value.trim()) throw new Error(`${label} is required`);
  return value;
};

const parseChannel = (value) => {
  if (!CAMPAIGN_CHANNELS.includes(value)) throw new Error(`Choose a channel: ${CAMPAIGN_CHANNELS.join(', ')}`);
  return value;
};

const parseJsonObject = (value, label) => {
  if (value === null || value === undefined) return {};
  if (typeof value !== 'object' || Array.isArray(value)) throw new Error(`${label} must be an object`);
  return value;
};

const parseJsonArray = (value, label) => {
  if (value === null || value === undefined) return [];
  if (!Array.isArray(value)) throw new Error(`${label} must be a list`);
  return value;
};

// A list of marketing.lists ids; the database checks they belong to this tenant
const parseListIds = (value) => {
  const ids = parseJsonArray(value, 'list_ids');
  if (ids.length > 200 || !ids.every((id) => typeof id === 'string')) throw new Error('list_ids must be a list of list ids');
  return ids;
};

const parseSteps = (value) => {
  const steps = parseJsonArray(value, 'steps');
  steps.forEach((step, index) => {
    if (!step || typeof step !== 'object' || Array.isArray(step)) throw new Error(`Step ${index + 1} must be an object`);
    if (!STEP_ID.test(step.id || '')) throw new Error(`Step ${index + 1} needs a short id (letters, numbers, - or _)`);
    if (!STEP_TYPES.includes(step.type)) throw new Error(`Step ${index + 1} type must be one of ${STEP_TYPES.join(', ')}`);
  });
  return steps;
};

// Only the fields that were sent, so a partial PUT can't wipe the rest of a row
const pick = (body, fields) => Object.fromEntries(
  Object.entries(fields)
    .filter(([field]) => body[field] !== undefined)
    .map(([field, parse]) => [field, parse(body[field])])
);

const campaignCreateFields = (body) => ({
  name: requireNonEmptyString(body.name, 'Name'),
  channel: parseChannel(body.channel),
  ...pick(body, {
    subject: optional,
    preheader: optional,
    from_name: optional,
    html: optional,
    text_body: optional,
    sms_body: optional,
    utm_campaign: optional,
    topic_id: optional,
    blocks: (value) => parseJsonArray(value, 'blocks'),
    links: (value) => parseJsonArray(value, 'links'),
    list_ids: parseListIds,
    audience: (value) => parseJsonObject(value, 'audience')
  })
});

const campaignUpdateFields = (body) => {
  if (body.name !== undefined) requireNonEmptyString(body.name, 'Name');
  return pick(body, {
    name: (value) => value,
    channel: parseChannel,
    subject: optional,
    preheader: optional,
    from_name: optional,
    html: optional,
    text_body: optional,
    sms_body: optional,
    utm_campaign: optional,
    topic_id: optional,
    blocks: (value) => parseJsonArray(value, 'blocks'),
    links: (value) => parseJsonArray(value, 'links'),
    list_ids: parseListIds,
    audience: (value) => parseJsonObject(value, 'audience')
  });
};

const journeyCreateFields = (body) => ({
  name: requireNonEmptyString(body.name, 'Name'),
  steps: parseSteps(body.steps),
  ...pick(body, {
    trigger: (value) => parseJsonObject(value, 'trigger'),
    graph: (value) => parseJsonObject(value, 'graph'),
    entry: optional
  })
});

const journeyUpdateFields = (body) => {
  if (body.name !== undefined) requireNonEmptyString(body.name, 'Name');
  return pick(body, {
    name: (value) => value,
    trigger: (value) => parseJsonObject(value, 'trigger'),
    graph: (value) => parseJsonObject(value, 'graph'),
    entry: optional,
    steps: parseSteps
  });
};

module.exports = {
  CAMPAIGN_CHANNELS,
  STEP_TYPES,
  campaignCreateFields,
  campaignUpdateFields,
  journeyCreateFields,
  journeyUpdateFields
};
