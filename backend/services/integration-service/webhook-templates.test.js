const { test } = require('node:test');
const assert = require('node:assert/strict');
const { templateKey, fromTemplateFields } = require('./webhook-templates');

test('templateKey accepts a lowercase slug', () => {
  assert.equal(templateKey('slack_deal_won'), 'slack_deal_won');
});

test('templateKey lowercases and trims the value', () => {
  assert.equal(templateKey('  Slack_Deal_Won  '), 'slack_deal_won');
});

test('templateKey rejects an empty value', () => {
  assert.throws(() => templateKey(''), /Template not found/);
});

test('templateKey rejects a value with spaces or punctuation', () => {
  assert.throws(() => templateKey('not a key!'), /Template not found/);
});

test('templateKey rejects a value starting with a separator', () => {
  assert.throws(() => templateKey('_slack'), /Template not found/);
});

test('templateKey rejects a value over 80 characters', () => {
  assert.throws(() => templateKey('a'.repeat(81)), /Template not found/);
});

test('templateKey error carries a 404 status', () => {
  try {
    templateKey('');
    assert.fail('expected to throw');
  } catch (error) {
    assert.equal(error.status, 404);
  }
});

test('fromTemplateFields trims and carries the url', () => {
  const fields = fromTemplateFields({ url: '  https://hooks.example.com/abc  ' });
  assert.equal(fields.p_url, 'https://hooks.example.com/abc');
});

test('fromTemplateFields defaults the url to an empty string when missing', () => {
  const fields = fromTemplateFields({});
  assert.equal(fields.p_url, '');
});

test('fromTemplateFields truncates an overlong url to 500 characters', () => {
  const longUrl = 'https://hooks.example.com/' + 'a'.repeat(600);
  const fields = fromTemplateFields({ url: longUrl });
  assert.equal(fields.p_url.length, 500);
});

test('fromTemplateFields carries a trimmed custom name', () => {
  const fields = fromTemplateFields({ url: 'https://hooks.example.com/abc', name: '  My Webhook  ' });
  assert.equal(fields.p_name, 'My Webhook');
});

test('fromTemplateFields defaults name to null when missing', () => {
  const fields = fromTemplateFields({ url: 'https://hooks.example.com/abc' });
  assert.equal(fields.p_name, null);
});

test('fromTemplateFields defaults name to null when blank after trimming', () => {
  const fields = fromTemplateFields({ url: 'https://hooks.example.com/abc', name: '   ' });
  assert.equal(fields.p_name, null);
});

test('fromTemplateFields truncates an overlong name to 80 characters', () => {
  const fields = fromTemplateFields({ url: 'https://hooks.example.com/abc', name: 'a'.repeat(100) });
  assert.equal(fields.p_name.length, 80);
});
