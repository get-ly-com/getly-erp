const test = require('node:test');
const assert = require('node:assert/strict');
const {
  campaignCreateFields,
  campaignUpdateFields,
  journeyCreateFields,
  journeyUpdateFields
} = require('./marketing-fields');

test('campaignCreateFields requires a name', () => {
  assert.throws(() => campaignCreateFields({ channel: 'email' }), /Name is required/);
});

test('campaignCreateFields requires a known channel', () => {
  assert.throws(() => campaignCreateFields({ name: 'Autumn sale' }), /Choose a channel/);
  assert.throws(() => campaignCreateFields({ name: 'Autumn sale', channel: 'carrier-pigeon' }), /Choose a channel/);
});

test('campaignCreateFields accepts a minimal valid campaign and leaves optional fields for the database default', () => {
  const fields = campaignCreateFields({ name: 'Autumn sale', channel: 'email' });
  assert.deepEqual(fields, { name: 'Autumn sale', channel: 'email' });
});

test('campaignCreateFields fills in empty defaults when optional jsonb fields are explicitly sent as null', () => {
  const fields = campaignCreateFields({ name: 'Autumn sale', channel: 'email', blocks: null, links: null, list_ids: null, audience: null });
  assert.deepEqual(fields.blocks, []);
  assert.deepEqual(fields.links, []);
  assert.deepEqual(fields.list_ids, []);
  assert.deepEqual(fields.audience, {});
});

test('campaignCreateFields carries through optional content fields', () => {
  const fields = campaignCreateFields({
    name: 'Autumn sale',
    channel: 'email',
    subject: 'Save 20%',
    html: '<p>Hi</p>',
    list_ids: ['11111111-1111-1111-1111-111111111111']
  });
  assert.equal(fields.subject, 'Save 20%');
  assert.equal(fields.html, '<p>Hi</p>');
  assert.deepEqual(fields.list_ids, ['11111111-1111-1111-1111-111111111111']);
});

test('campaignCreateFields rejects a list_ids that is not a list of strings', () => {
  assert.throws(() => campaignCreateFields({ name: 'X', channel: 'email', list_ids: 'not-a-list' }), /list_ids must be a list/);
  assert.throws(() => campaignCreateFields({ name: 'X', channel: 'email', list_ids: [1, 2] }), /list_ids must be a list/);
});

test('campaignCreateFields rejects audience that is not an object', () => {
  assert.throws(() => campaignCreateFields({ name: 'X', channel: 'email', audience: ['nope'] }), /audience must be an object/);
});

test('campaignUpdateFields only includes fields that were sent', () => {
  const fields = campaignUpdateFields({ subject: 'New subject' });
  assert.deepEqual(fields, { subject: 'New subject' });
});

test('campaignUpdateFields rejects blanking the name', () => {
  assert.throws(() => campaignUpdateFields({ name: '' }), /Name is required/);
});

test('campaignUpdateFields validates channel when sent', () => {
  assert.throws(() => campaignUpdateFields({ channel: 'fax' }), /Choose a channel/);
  assert.deepEqual(campaignUpdateFields({ channel: 'sms' }), { channel: 'sms' });
});

test('journeyCreateFields requires a name and defaults steps/trigger/graph to empty', () => {
  assert.throws(() => journeyCreateFields({}), /Name is required/);
  const fields = journeyCreateFields({ name: 'Welcome series' });
  assert.equal(fields.name, 'Welcome series');
  assert.deepEqual(fields.steps, []);
});

test('journeyCreateFields accepts a valid step list', () => {
  const fields = journeyCreateFields({
    name: 'Welcome series',
    steps: [
      { id: 'step-1', type: 'send_email', config: { template: 'welcome' } },
      { id: 'step-2', type: 'wait', config: { days: 3 } }
    ]
  });
  assert.equal(fields.steps.length, 2);
  assert.equal(fields.steps[1].type, 'wait');
});

test('journeyCreateFields rejects an unknown step type', () => {
  assert.throws(
    () => journeyCreateFields({ name: 'X', steps: [{ id: 'a', type: 'send_carrier_pigeon' }] }),
    /Step 1 type must be one of/
  );
});

test('journeyCreateFields rejects a step with a bad id', () => {
  assert.throws(
    () => journeyCreateFields({ name: 'X', steps: [{ id: 'has a space', type: 'wait' }] }),
    /needs a short id/
  );
});

test('journeyCreateFields rejects a step that is not an object', () => {
  assert.throws(() => journeyCreateFields({ name: 'X', steps: ['oops'] }), /Step 1 must be an object/);
});

test('journeyUpdateFields only includes fields that were sent and validates steps when present', () => {
  assert.deepEqual(journeyUpdateFields({ entry: 'step-1' }), { entry: 'step-1' });
  assert.throws(() => journeyUpdateFields({ steps: [{ id: 'bad id', type: 'wait' }] }), /needs a short id/);
});

test('journeyUpdateFields rejects blanking the name', () => {
  assert.throws(() => journeyUpdateFields({ name: '' }), /Name is required/);
});
