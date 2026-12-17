// Pure-logic validation for the workflow-automation routes (no database). Mirrors the checks
// core.workflow_save() already enforces (its PL/pgSQL body, read via Supabase MCP before writing
// this file) so the route can give a friendly error before round-tripping to Postgres -- the RPC
// remains the source of truth and re-validates everything itself, so a gap here is a worse error
// message, never a security hole.
//
// Scope: this wraps the existing core.workflow_* definition-CRUD/read RPCs only (wave 13). It
// does not invent new rules; it restates the ones already live in core.workflow_save()'s body.

const EVENT_TYPE = /^[a-z_]+\.[a-z_]+$/;
const FIELD_NAME = /^[a-zA-Z0-9_.]{1,60}$/;
const PUBLIC_WEBHOOK_URL = /^https:\/\/[^\s/]+\.[^\s/]+/;
const LOCAL_WEBHOOK_URL = /^https:\/\/(localhost|127\.|10\.|192\.168\.|169\.254\.|\[)/i;
const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

const CONDITION_OPS = Object.freeze(['equals', 'not_equals', 'contains', 'greater_than', 'less_than', 'is_set', 'is_empty']);
const ACTION_TYPES = Object.freeze(['notify', 'webhook']);

const MAX_CONDITIONS = 10;
const MIN_ACTIONS = 1;
const MAX_ACTIONS = 5;

// A sane upper bound on array length before it even reaches the RPC -- not a business rule of its
// own, just cheap protection against a huge payload being parsed in a loop below.
const MAX_ARRAY_GUARD = 200;

const isPlainObject = (value) => typeof value === 'object' && value !== null && !Array.isArray(value);

const validateCondition = (condition) => {
  if (!isPlainObject(condition)) throw new Error('A condition isn’t complete');
  const { field, op } = condition;
  if (!CONDITION_OPS.includes(op)) throw new Error('A condition isn’t complete');
  if (typeof field !== 'string' || !FIELD_NAME.test(field)) throw new Error('A condition isn’t complete');
  return { field, op, value: condition.value === undefined ? null : condition.value };
};

const validateNotifyAction = (action) => {
  const title = typeof action.title === 'string' ? action.title.trim() : '';
  if (!title) throw new Error('Give the notification a title');
  const roles = Array.isArray(action.roles) ? action.roles : [];
  const users = Array.isArray(action.users) ? action.users : [];
  if (roles.length + users.length === 0) throw new Error('Choose who to notify');
  if (!users.every((id) => UUID.test(id || ''))) throw new Error('Choose who to notify');
  return {
    type: 'notify',
    title,
    body: typeof action.body === 'string' ? action.body : '',
    link: action.link || null,
    roles,
    users
  };
};

const validateWebhookAction = (action) => {
  const url = typeof action.url === 'string' ? action.url : '';
  if (!PUBLIC_WEBHOOK_URL.test(url) || LOCAL_WEBHOOK_URL.test(url)) {
    throw new Error('The webhook needs a public https:// address');
  }
  return { type: 'webhook', url };
};

const validateAction = (action) => {
  if (!isPlainObject(action) || !ACTION_TYPES.includes(action.type)) throw new Error('Unknown action');
  return action.type === 'notify' ? validateNotifyAction(action) : validateWebhookAction(action);
};

// Validates and normalizes the body of a workflow create/update. Throws the same user-facing
// messages core.workflow_save() raises, so the two layers never disagree about wording.
const validateWorkflowInput = (data) => {
  if (!isPlainObject(data)) throw new Error('Add the workflow’s details');

  const name = typeof data.name === 'string' ? data.name.trim() : '';

  const eventType = typeof data.event_type === 'string' ? data.event_type : '';
  if (!EVENT_TYPE.test(eventType)) throw new Error('Choose what starts the workflow');

  const conditions = Array.isArray(data.conditions) ? data.conditions : [];
  if (conditions.length > MAX_CONDITIONS || conditions.length > MAX_ARRAY_GUARD) throw new Error('Up to 10 conditions');
  const normalizedConditions = conditions.map(validateCondition);

  const actions = Array.isArray(data.actions) ? data.actions : [];
  if (actions.length < MIN_ACTIONS || actions.length > MAX_ACTIONS) throw new Error('Add between one and five actions');
  const normalizedActions = actions.map(validateAction);

  const webhookSecret = typeof data.webhook_secret === 'string' && data.webhook_secret.trim() ? data.webhook_secret.trim() : undefined;
  if (webhookSecret !== undefined && webhookSecret.length < 16) throw new Error('The signing secret needs at least 16 characters');

  return {
    name,
    event_type: eventType,
    conditions: normalizedConditions,
    actions: normalizedActions,
    is_active: data.is_active === undefined ? true : Boolean(data.is_active),
    ...(webhookSecret !== undefined ? { webhook_secret: webhookSecret } : {})
  };
};

const isPositiveInteger = (value) => Number.isInteger(value) && value > 0;

const parseVersion = (value) => {
  const version = Number(value);
  if (!isPositiveInteger(version)) throw new Error('Choose a version');
  return version;
};

// Limit for a test-run preview: clamped the same way core.workflow_test_run() clamps it
// server-side (least(greatest(p_limit, 1), 20)), so the route's own validation error, when it
// fires, matches what the RPC would have done anyway.
const MIN_TEST_LIMIT = 1;
const MAX_TEST_LIMIT = 20;
const DEFAULT_TEST_LIMIT = 5;

const parseTestRunLimit = (value) => {
  if (value === undefined || value === null || value === '') return DEFAULT_TEST_LIMIT;
  const limit = Number(value);
  if (!Number.isInteger(limit)) throw new Error('Limit must be a whole number');
  return Math.min(Math.max(limit, MIN_TEST_LIMIT), MAX_TEST_LIMIT);
};

const parseTestRunEvent = (value) => {
  if (value === undefined || value === null || value === '') return null;
  if (!UUID.test(value)) throw new Error('That isn’t a valid event id');
  return value;
};

module.exports = {
  EVENT_TYPE,
  CONDITION_OPS,
  ACTION_TYPES,
  MAX_CONDITIONS,
  MIN_ACTIONS,
  MAX_ACTIONS,
  MIN_TEST_LIMIT,
  MAX_TEST_LIMIT,
  DEFAULT_TEST_LIMIT,
  validateWorkflowInput,
  validateCondition,
  validateAction,
  parseVersion,
  parseTestRunLimit,
  parseTestRunEvent
};
