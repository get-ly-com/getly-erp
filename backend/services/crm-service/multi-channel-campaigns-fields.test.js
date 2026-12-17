const test = require('node:test');
const assert = require('node:assert/strict');
const { CHANNELS, launchFields, finishFields } = require('./multi-channel-campaigns-fields');

const TEMPLATE = '7d123c67-5dd9-4e02-9cd7-0106c6f39314';
const TAG = '36690c5e-9297-452e-af53-3d8031901a92';

// ---------- sms ----------

test('sms createFields requires name and body', () => {
  assert.throws(() => CHANNELS.sms.createFields({}), /name/);
  assert.throws(() => CHANNELS.sms.createFields({ name: 'Flash sale' }), /body/);
});

test('sms createFields accepts a minimal campaign', () => {
  assert.deepEqual(CHANNELS.sms.createFields({ name: 'Flash sale', body: 'Save 20% today' }), {
    name: 'Flash sale',
    body: 'Save 20% today'
  });
});

test('sms createFields rejects a body over 1000 characters', () => {
  assert.throws(() => CHANNELS.sms.createFields({ name: 'x', body: 'y'.repeat(1001) }), /body/);
});

test('sms createFields rejects an invalid mode', () => {
  assert.throws(() => CHANNELS.sms.createFields({ name: 'x', body: 'y', mode: 'draft' }), /mode/);
});

test('sms updateFields rejects an empty body', () => {
  assert.throws(() => CHANNELS.sms.updateFields({}), /Nothing to update/);
});

test('sms updateFields allows clearing tag_id', () => {
  assert.deepEqual(CHANNELS.sms.updateFields({ tag_id: null }), { tag_id: null });
});

// ---------- wa ----------

test('wa createFields requires a template_id', () => {
  assert.throws(() => CHANNELS.wa.createFields({ name: 'Reminder' }), /template_id/);
});

test('wa createFields defaults variable_values to an empty list', () => {
  const result = CHANNELS.wa.createFields({ name: 'Reminder', template_id: TEMPLATE });
  assert.deepEqual(result, { name: 'Reminder', template_id: TEMPLATE, variable_values: [] });
});

test('wa createFields carries through tag, list and variables', () => {
  const result = CHANNELS.wa.createFields({
    name: 'Reminder',
    template_id: TEMPLATE,
    tag_id: TAG,
    variable_values: ['Ali', '5pm']
  });
  assert.deepEqual(result, { name: 'Reminder', template_id: TEMPLATE, tag_id: TAG, variable_values: ['Ali', '5pm'] });
});

test('wa createFields rejects a non-string variable', () => {
  assert.throws(() => CHANNELS.wa.createFields({ name: 'x', template_id: TEMPLATE, variable_values: [1] }), /variable_values/);
});

test('wa updateFields rejects a template_id that is not an id', () => {
  assert.throws(() => CHANNELS.wa.updateFields({ template_id: 'nope' }), /template_id/);
});

// ---------- mms ----------

test('mms createFields requires name, message and audience', () => {
  assert.throws(() => CHANNELS.mms.createFields({ name: 'x', message: 'y' }), /audience/);
});

test('mms createFields accepts a minimal campaign', () => {
  const result = CHANNELS.mms.createFields({ name: 'Promo', message: 'See the new range', audience: { list_id: TAG } });
  assert.deepEqual(result, { name: 'Promo', message: 'See the new range', audience: { list_id: TAG } });
});

test('mms createFields rejects an audience that is not an object', () => {
  assert.throws(() => CHANNELS.mms.createFields({ name: 'x', message: 'y', audience: 'everyone' }), /audience/);
});

test('mms updateFields rejects an empty body', () => {
  assert.throws(() => CHANNELS.mms.updateFields({}), /Nothing to update/);
});

// ---------- push ----------

test('push createFields requires name, title, message and audience', () => {
  assert.throws(() => CHANNELS.push.createFields({ name: 'x', title: 'y', message: 'z' }), /audience/);
});

test('push createFields accepts a full campaign', () => {
  const result = CHANNELS.push.createFields({
    name: 'Win-back',
    title: 'We miss you',
    message: 'Come back for 10% off',
    image_url: 'https://example.com/a.png',
    audience: { segment: 'lapsed' }
  });
  assert.deepEqual(result, {
    name: 'Win-back',
    title: 'We miss you',
    message: 'Come back for 10% off',
    image_url: 'https://example.com/a.png',
    audience: { segment: 'lapsed' }
  });
});

// ---------- launchFields / finishFields ----------

test('launchFields refuses a campaign that is not a draft', () => {
  assert.throws(() => launchFields('sms', 'sent'), /draft/);
});

test('launchFields moves sms/wa to sending with launched_at', () => {
  const now = new Date('2026-12-17T08:00:00.000Z');
  assert.deepEqual(launchFields('sms', 'draft', now), { status: 'sending', launched_at: '2026-12-17T08:00:00.000Z' });
  assert.deepEqual(launchFields('wa', 'draft', now), { status: 'sending', launched_at: '2026-12-17T08:00:00.000Z' });
});

test('launchFields moves mms/push straight to sent with sent_at', () => {
  const now = new Date('2026-12-17T08:00:00.000Z');
  assert.deepEqual(launchFields('mms', 'draft', now), { status: 'sent', sent_at: '2026-12-17T08:00:00.000Z' });
  assert.deepEqual(launchFields('push', 'draft', now), { status: 'sent', sent_at: '2026-12-17T08:00:00.000Z' });
});

test('finishFields refuses a campaign that is not sending', () => {
  assert.throws(() => finishFields('draft'), /sending/);
  assert.throws(() => finishFields('sent'), /sending/);
});

test('finishFields moves a sending campaign to sent with finished_at', () => {
  const now = new Date('2026-12-17T09:00:00.000Z');
  assert.deepEqual(finishFields('sending', now), { status: 'sent', finished_at: '2026-12-17T09:00:00.000Z' });
});
