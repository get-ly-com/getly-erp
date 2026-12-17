const test = require('node:test');
const assert = require('node:assert/strict');
const { createFields, updateFields, startFields, winnerFields } = require('./ab-tests-fields');

const CAMPAIGN = '7d123c67-5dd9-4e02-9cd7-0106c6f39314';

// ---------- createFields ----------

test('createFields requires a campaign_id', () => {
  assert.throws(() => createFields({}), /campaign_id/);
});

test('createFields rejects a campaign_id that is not an id', () => {
  assert.throws(() => createFields({ campaign_id: 'not-a-uuid' }), /campaign_id/);
});

test('createFields accepts just a campaign_id', () => {
  assert.deepEqual(createFields({ campaign_id: CAMPAIGN }), { campaign_id: CAMPAIGN });
});

test('createFields carries through valid settings', () => {
  const result = createFields({
    campaign_id: CAMPAIGN,
    subject_b: 'Try this subject',
    preheader_b: 'A short preview',
    blocks_b: [{ type: 'text', value: 'hi' }],
    test_percent: 30,
    wait_hours: 6,
    metric: 'click',
    enabled: true
  });
  assert.deepEqual(result, {
    campaign_id: CAMPAIGN,
    subject_b: 'Try this subject',
    preheader_b: 'A short preview',
    blocks_b: [{ type: 'text', value: 'hi' }],
    test_percent: 30,
    wait_hours: 6,
    metric: 'click',
    enabled: true
  });
});

// ---------- updateFields ----------

test('updateFields rejects an empty body', () => {
  assert.throws(() => updateFields({}), /Nothing to update/);
});

test('updateFields never returns campaign_id even if sent', () => {
  const result = updateFields({ campaign_id: CAMPAIGN, enabled: true });
  assert.deepEqual(result, { enabled: true });
});

test('updateFields rejects subject_b over 200 characters', () => {
  assert.throws(() => updateFields({ subject_b: 'x'.repeat(201) }), /subject_b/);
});

test('updateFields rejects a non-array blocks_b', () => {
  assert.throws(() => updateFields({ blocks_b: { type: 'text' } }), /blocks_b/);
});

test('updateFields allows clearing blocks_b with null', () => {
  assert.deepEqual(updateFields({ blocks_b: null }), { blocks_b: null });
});

test('updateFields rejects test_percent out of range', () => {
  assert.throws(() => updateFields({ test_percent: 1 }), /test_percent/);
  assert.throws(() => updateFields({ test_percent: 101 }), /test_percent/);
});

test('updateFields rejects wait_hours out of range', () => {
  assert.throws(() => updateFields({ wait_hours: 0 }), /wait_hours/);
  assert.throws(() => updateFields({ wait_hours: 73 }), /wait_hours/);
});

test('updateFields rejects an unknown metric', () => {
  assert.throws(() => updateFields({ metric: 'ctr' }), /metric/);
});

test('updateFields rejects a non-boolean enabled', () => {
  assert.throws(() => updateFields({ enabled: 'yes' }), /enabled/);
});

// ---------- startFields ----------

test('startFields sets stage to waiting and decide_at wait_hours after start_at', () => {
  const now = new Date('2026-12-17T00:00:00.000Z');
  const result = startFields(4, now);
  assert.equal(result.stage, 'waiting');
  assert.equal(result.start_at, '2026-12-17T00:00:00.000Z');
  assert.equal(result.decide_at, '2026-12-17T04:00:00.000Z');
});

// ---------- winnerFields ----------

test('winnerFields requires a or b', () => {
  assert.throws(() => winnerFields({ winner: 'c' }), /winner/);
  assert.throws(() => winnerFields({}), /winner/);
});

test('winnerFields sets stage done and decided_at, defaulting result to null', () => {
  const now = new Date('2026-12-17T05:00:00.000Z');
  const result = winnerFields({ winner: 'b' }, now);
  assert.deepEqual(result, { winner: 'b', result: null, stage: 'done', decided_at: '2026-12-17T05:00:00.000Z' });
});

test('winnerFields stores the given result object as-is', () => {
  const result = winnerFields({ winner: 'a', result: { open_a: 40, open_b: 55 } }, new Date());
  assert.deepEqual(result.result, { open_a: 40, open_b: 55 });
});

test('winnerFields rejects a non-object result', () => {
  assert.throws(() => winnerFields({ winner: 'a', result: 'b won' }), /result/);
  assert.throws(() => winnerFields({ winner: 'a', result: [1, 2] }), /result/);
});
