const test = require('node:test');
const assert = require('node:assert/strict');
const {
  generateRawToken,
  hashToken,
  expiryFromDays,
  isTokenUsable,
  normalizeMessageBody,
  invoiceBalance,
  MIN_TOKEN_LENGTH,
} = require('./customer-portal-calc');

test('generateRawToken returns a long, unguessable hex string that varies each call', () => {
  const a = generateRawToken();
  const b = generateRawToken();
  assert.equal(typeof a, 'string');
  assert.ok(a.length >= MIN_TOKEN_LENGTH);
  assert.match(a, /^[0-9a-f]+$/);
  assert.notEqual(a, b);
});

test('hashToken is deterministic and rejects a token that is too short', () => {
  const token = generateRawToken();
  assert.equal(hashToken(token), hashToken(token));
  assert.match(hashToken(token), /^[0-9a-f]{64}$/);
  assert.throws(() => hashToken('short'), /not valid/);
  assert.throws(() => hashToken(null), /not valid/);
});

test('expiryFromDays adds whole days and rejects out-of-range input', () => {
  const now = new Date('2026-01-01T00:00:00.000Z');
  const expires = expiryFromDays(90, now);
  assert.equal(expires.toISOString(), '2026-04-01T00:00:00.000Z');
  assert.throws(() => expiryFromDays(0, now), /Days must be/);
  assert.throws(() => expiryFromDays(366, now), /Days must be/);
  assert.throws(() => expiryFromDays(1.5, now), /Days must be/);
});

test('isTokenUsable is false once revoked or past expiry, true otherwise', () => {
  const now = new Date('2026-06-01T00:00:00.000Z');
  assert.equal(isTokenUsable(null, now), false);
  assert.equal(isTokenUsable({ revoked_at: now.toISOString(), expires_at: '2027-01-01' }, now), false);
  assert.equal(isTokenUsable({ revoked_at: null, expires_at: '2026-01-01' }, now), false);
  assert.equal(isTokenUsable({ revoked_at: null, expires_at: '2027-01-01' }, now), true);
});

test('normalizeMessageBody trims, rejects empty and over-long bodies', () => {
  assert.equal(normalizeMessageBody('  hello  '), 'hello');
  assert.throws(() => normalizeMessageBody(''), /cannot be empty/);
  assert.throws(() => normalizeMessageBody('   '), /cannot be empty/);
  assert.throws(() => normalizeMessageBody('x'.repeat(2001)), /limited to/);
});

test('invoiceBalance is amount minus settled, clamped to zero and rounded to cents', () => {
  assert.equal(invoiceBalance({ base_amount: 100, base_settled: 40 }), 60);
  assert.equal(invoiceBalance({ base_amount: 100, base_settled: 100 }), 0);
  assert.equal(invoiceBalance({ base_amount: 100, base_settled: 150 }), 0);
  assert.equal(invoiceBalance({ base_amount: 10.005, base_settled: 0 }), 10.01);
  assert.equal(invoiceBalance({}), 0);
});
