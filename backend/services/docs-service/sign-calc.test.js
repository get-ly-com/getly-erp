// Run: node --test sign-calc.test.js
const test = require('node:test');
const assert = require('node:assert/strict');
const calc = require('./sign-calc');

const throws400 = (fn, pattern) => assert.throws(fn, (error) => error.status === 400 && pattern.test(error.message));

test('validateSignRequest rejects neither a template nor a document', () => {
  throws400(() => calc.validateSignRequest({ signers: [{ name: 'Alex' }] }), /template or a document/i);
});

test('validateSignRequest rejects a malformed template_id', () => {
  throws400(() => calc.validateSignRequest({ template_id: 'not-a-uuid' }), /template was not found/i);
});

test('validateSignRequest rejects a malformed document_id', () => {
  throws400(() => calc.validateSignRequest({ document_id: 'not-a-uuid' }), /document was not found/i);
});

test('validateSignRequest requires at least one signer for an ad-hoc document', () => {
  throws400(() => calc.validateSignRequest({ document_id: '11111111-1111-1111-1111-111111111111' }), /at least one signer/i);
});

test('validateSignRequest allows a template with no signers (template supplies roles)', () => {
  const request = calc.validateSignRequest({ template_id: '11111111-1111-1111-1111-111111111111' });
  assert.equal(request.template_id, '11111111-1111-1111-1111-111111111111');
  assert.deepEqual(request.signers, []);
});

test('validateSignRequest rejects more than 10 signers', () => {
  const signers = Array.from({ length: 11 }, (_, i) => ({ name: `Signer ${i}` }));
  throws400(() => calc.validateSignRequest({ document_id: '11111111-1111-1111-1111-111111111111', signers }), /up to 10 signers/i);
});

test('validateSignRequest rejects a signer with no name', () => {
  throws400(
    () => calc.validateSignRequest({ document_id: '11111111-1111-1111-1111-111111111111', signers: [{ name: '' }] }),
    /name/i
  );
});

test('validateSignRequest rejects a bad email for a named signer', () => {
  throws400(
    () =>
      calc.validateSignRequest({
        document_id: '11111111-1111-1111-1111-111111111111',
        signers: [{ name: 'Alex', email: 'not-an-email' }]
      }),
    /Alex/
  );
});

test('validateSignRequest rejects more than 300 fields', () => {
  const fields = Array.from({ length: 301 }, () => ({ kind: 'signature' }));
  throws400(
    () =>
      calc.validateSignRequest({
        document_id: '11111111-1111-1111-1111-111111111111',
        signers: [{ name: 'Alex' }],
        fields
      }),
    /300 fields/i
  );
});

test('validateSignRequest trims and defaults an ad-hoc request', () => {
  const request = calc.validateSignRequest({
    document_id: '11111111-1111-1111-1111-111111111111',
    title: '  NDA  ',
    signers: [{ name: '  Alex  ', email: '  Alex@Example.com  ' }]
  });
  assert.equal(request.title, 'NDA');
  assert.equal(request.signers[0].name, 'Alex');
  assert.equal(request.signers[0].email, 'Alex@Example.com');
  assert.equal(request.send, false);
});

test('validateCancelReason returns undefined for an empty reason', () => {
  assert.equal(calc.validateCancelReason(''), undefined);
  assert.equal(calc.validateCancelReason(undefined), undefined);
});

test('validateCancelReason trims a given reason', () => {
  assert.equal(calc.validateCancelReason('  Wrong document  '), 'Wrong document');
});

test('validateVerificationMethod rejects an out-of-range position', () => {
  throws400(() => calc.validateVerificationMethod(0, 'none'), /signer/i);
  throws400(() => calc.validateVerificationMethod(11, 'none'), /signer/i);
  throws400(() => calc.validateVerificationMethod('x', 'none'), /signer/i);
});

test('validateVerificationMethod rejects an unknown method', () => {
  throws400(() => calc.validateVerificationMethod(1, 'sms'), /no check or an emailed code/i);
});

test('validateVerificationMethod accepts a valid position and method', () => {
  assert.deepEqual(calc.validateVerificationMethod(2, 'email'), { position: 2, method: 'email' });
});

test('validateRecordedSignature rejects a missing reference', () => {
  throws400(() => calc.validateRecordedSignature({}), /how this signature was captured/i);
  throws400(() => calc.validateRecordedSignature({ reference: '   ' }), /how this signature was captured/i);
});

test('validateRecordedSignature rejects a hash that is not a 64-char hex sha256', () => {
  throws400(() => calc.validateRecordedSignature({ reference: 'Scanned copy', hash: 'not-a-hash' }), /SHA-256/i);
});

test('validateRecordedSignature accepts a reference with no hash', () => {
  const result = calc.validateRecordedSignature({ reference: '  Scanned wet-ink copy  ' });
  assert.deepEqual(result, { reference: 'Scanned wet-ink copy', hash: null });
});

test('validateRecordedSignature accepts a reference with a valid hash', () => {
  const hash = 'a'.repeat(64);
  const result = calc.validateRecordedSignature({ reference: 'Notarised copy', hash });
  assert.deepEqual(result, { reference: 'Notarised copy', hash });
});
