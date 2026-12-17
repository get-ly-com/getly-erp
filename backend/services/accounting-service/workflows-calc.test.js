// Pure-logic tests for workflows-calc.js. Run with:
//   node --test workflows-calc.test.js
const test = require('node:test');
const assert = require('node:assert/strict');

const {
  MAX_CONDITIONS,
  MIN_ACTIONS,
  MAX_ACTIONS,
  MIN_TEST_LIMIT,
  MAX_TEST_LIMIT,
  DEFAULT_TEST_LIMIT,
  validateWorkflowInput,
  parseVersion,
  parseTestRunLimit,
  parseTestRunEvent
} = require('./workflows-calc');

const validNotify = { type: 'notify', title: 'Ping the team', roles: ['admin'] };
const validWebhook = { type: 'webhook', url: 'https://example.com/hooks/erp' };

test('validateWorkflowInput accepts a minimal valid workflow and normalizes defaults', () => {
  const result = validateWorkflowInput({
    name: '  Notify on big invoice  ',
    event_type: 'invoice.created',
    conditions: [],
    actions: [validNotify]
  });
  assert.equal(result.name, 'Notify on big invoice');
  assert.equal(result.event_type, 'invoice.created');
  assert.deepEqual(result.conditions, []);
  assert.equal(result.actions.length, 1);
  assert.equal(result.is_active, true);
  assert.equal('webhook_secret' in result, false);
});

test('validateWorkflowInput rejects a malformed event_type', () => {
  for (const bad of ['Invoice.Created', 'invoice', 'invoice.created.extra', '', 'invoice-created']) {
    assert.throws(() => validateWorkflowInput({ event_type: bad, actions: [validNotify] }), /starts the workflow/);
  }
});

test(`validateWorkflowInput rejects more than ${MAX_CONDITIONS} conditions`, () => {
  const conditions = Array.from({ length: MAX_CONDITIONS + 1 }, () => ({ field: 'amount', op: 'is_set' }));
  assert.throws(
    () => validateWorkflowInput({ event_type: 'invoice.created', conditions, actions: [validNotify] }),
    /Up to 10 conditions/
  );
});

test('validateWorkflowInput rejects a condition with an unknown operator or bad field name', () => {
  assert.throws(
    () => validateWorkflowInput({ event_type: 'invoice.created', conditions: [{ field: 'amount', op: 'nope' }], actions: [validNotify] }),
    /condition isn.t complete/
  );
  assert.throws(
    () => validateWorkflowInput({ event_type: 'invoice.created', conditions: [{ field: '!!bad!!', op: 'is_set' }], actions: [validNotify] }),
    /condition isn.t complete/
  );
});

test(`validateWorkflowInput requires between ${MIN_ACTIONS} and ${MAX_ACTIONS} actions`, () => {
  assert.throws(
    () => validateWorkflowInput({ event_type: 'invoice.created', actions: [] }),
    /between one and five actions/
  );
  const tooMany = Array.from({ length: MAX_ACTIONS + 1 }, () => validNotify);
  assert.throws(
    () => validateWorkflowInput({ event_type: 'invoice.created', actions: tooMany }),
    /between one and five actions/
  );
});

test('validateWorkflowInput rejects a notify action with no title', () => {
  assert.throws(
    () => validateWorkflowInput({ event_type: 'invoice.created', actions: [{ type: 'notify', roles: ['admin'] }] }),
    /Give the notification a title/
  );
});

test('validateWorkflowInput rejects a notify action with nobody to notify', () => {
  assert.throws(
    () => validateWorkflowInput({ event_type: 'invoice.created', actions: [{ type: 'notify', title: 'Hi', roles: [], users: [] }] }),
    /Choose who to notify/
  );
});

test('validateWorkflowInput rejects a notify action with a malformed user id', () => {
  assert.throws(
    () => validateWorkflowInput({ event_type: 'invoice.created', actions: [{ type: 'notify', title: 'Hi', users: ['not-a-uuid'] }] }),
    /Choose who to notify/
  );
});

test('validateWorkflowInput accepts a webhook action with a public https url', () => {
  const result = validateWorkflowInput({ event_type: 'invoice.created', actions: [validWebhook] });
  assert.equal(result.actions[0].url, 'https://example.com/hooks/erp');
});

test('validateWorkflowInput rejects a webhook action pointed at a private or local address', () => {
  for (const url of ['http://example.com/hook', 'https://localhost/hook', 'https://127.0.0.1/hook', 'https://10.0.0.5/hook', 'https://192.168.1.5/hook']) {
    assert.throws(
      () => validateWorkflowInput({ event_type: 'invoice.created', actions: [{ type: 'webhook', url }] }),
      /public https:\/\/ address/
    );
  }
});

test('validateWorkflowInput rejects an unknown action type', () => {
  assert.throws(
    () => validateWorkflowInput({ event_type: 'invoice.created', actions: [{ type: 'delete_everything' }] }),
    /Unknown action/
  );
});

test('validateWorkflowInput requires a webhook_secret of at least 16 characters when given', () => {
  assert.throws(
    () => validateWorkflowInput({ event_type: 'invoice.created', actions: [validWebhook], webhook_secret: 'short' }),
    /at least 16 characters/
  );
  const result = validateWorkflowInput({ event_type: 'invoice.created', actions: [validWebhook], webhook_secret: 'a'.repeat(16) });
  assert.equal(result.webhook_secret, 'a'.repeat(16));
});

test('validateWorkflowInput rejects a non-object payload', () => {
  for (const bad of [null, undefined, 'x', 42, []]) {
    assert.throws(() => validateWorkflowInput(bad), /workflow.s details/);
  }
});

test('parseVersion accepts a positive integer and rejects everything else', () => {
  assert.equal(parseVersion('3'), 3);
  assert.equal(parseVersion(3), 3);
  for (const bad of [0, -1, 1.5, 'abc', null, undefined, '']) {
    assert.throws(() => parseVersion(bad), /Choose a version/);
  }
});

test('parseTestRunLimit defaults, clamps, and rejects non-integers', () => {
  assert.equal(parseTestRunLimit(undefined), DEFAULT_TEST_LIMIT);
  assert.equal(parseTestRunLimit(''), DEFAULT_TEST_LIMIT);
  assert.equal(parseTestRunLimit(0), MIN_TEST_LIMIT);
  assert.equal(parseTestRunLimit(-5), MIN_TEST_LIMIT);
  assert.equal(parseTestRunLimit(999), MAX_TEST_LIMIT);
  assert.equal(parseTestRunLimit(7), 7);
  assert.throws(() => parseTestRunLimit('abc'), /whole number/);
  assert.throws(() => parseTestRunLimit(2.5), /whole number/);
});

test('parseTestRunEvent accepts a UUID or empty, rejects anything else', () => {
  const uuid = '11111111-2222-3333-4444-555555555555';
  assert.equal(parseTestRunEvent(uuid), uuid);
  assert.equal(parseTestRunEvent(undefined), null);
  assert.equal(parseTestRunEvent(''), null);
  assert.throws(() => parseTestRunEvent('not-a-uuid'), /valid event id/);
});
