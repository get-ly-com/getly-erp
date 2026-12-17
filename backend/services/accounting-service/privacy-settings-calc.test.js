const test = require('node:test');
const assert = require('node:assert/strict');
const { ALLOWED_KEYS, validateSettingUpdate } = require('./privacy-settings-calc');

test('ALLOWED_KEYS lists exactly the four live core.privacy_settings boolean columns', () => {
  assert.deepEqual(ALLOWED_KEYS, ['allow_indexing', 'allow_insights', 'allow_transcription', 'short_emails']);
});

test('validateSettingUpdate accepts every allowed key with a boolean value', () => {
  ALLOWED_KEYS.forEach((key) => {
    assert.deepEqual(validateSettingUpdate({ key, value: true }), []);
    assert.deepEqual(validateSettingUpdate({ key, value: false }), []);
  });
});

test('validateSettingUpdate rejects an unknown key', () => {
  const errors = validateSettingUpdate({ key: 'allow_everything', value: true });
  assert.equal(errors.length, 1);
  assert.match(errors[0], /key must be one of/);
});

test('validateSettingUpdate rejects a non-boolean value', () => {
  const errors = validateSettingUpdate({ key: 'allow_indexing', value: 'yes' });
  assert.equal(errors.length, 1);
  assert.match(errors[0], /value must be true or false/);
});

test('validateSettingUpdate rejects a missing key and value together', () => {
  const errors = validateSettingUpdate({});
  assert.equal(errors.length, 2);
});
