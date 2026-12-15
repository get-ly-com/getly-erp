// Tests for the vendor portal's pure helpers: token hashing/expiry and submitted-line totals.
const test = require('node:test');
const assert = require('node:assert/strict');
const {
  generateRawToken,
  hashToken,
  expiryFromDays,
  isTokenUsable,
  normalizeSubmittedLines,
  normalizeVendorRef,
  normalizeNote,
  normalizeMessageBody,
} = require('./supplier-portal-calc');

// ---------- tokens ----------

test('generateRawToken returns a long, unique hex string each time', () => {
  const a = generateRawToken();
  const b = generateRawToken();
  assert.match(a, /^[0-9a-f]{64}$/);
  assert.match(b, /^[0-9a-f]{64}$/);
  assert.notEqual(a, b);
});

test('hashToken is deterministic and one-way-looking (not the raw value)', () => {
  const raw = generateRawToken();
  const hash1 = hashToken(raw);
  const hash2 = hashToken(raw);
  assert.equal(hash1, hash2);
  assert.notEqual(hash1, raw);
  assert.match(hash1, /^[0-9a-f]{64}$/);
});

test('hashToken rejects short or missing tokens', () => {
  assert.throws(() => hashToken(''), /not valid/);
  assert.throws(() => hashToken('short'), /not valid/);
  assert.throws(() => hashToken(null), /not valid/);
  assert.throws(() => hashToken(123), /not valid/);
});

test('two different raw tokens hash differently', () => {
  assert.notEqual(hashToken(generateRawToken()), hashToken(generateRawToken()));
});

// ---------- expiry ----------

test('expiryFromDays adds whole days to the given time', () => {
  const now = new Date('2026-12-01T00:00:00Z');
  const expires = expiryFromDays(30, now);
  assert.equal(expires.toISOString(), '2026-12-31T00:00:00.000Z');
});

test('expiryFromDays rejects out-of-range or non-whole values', () => {
  assert.throws(() => expiryFromDays(0), /whole number/);
  assert.throws(() => expiryFromDays(366), /whole number/);
  assert.throws(() => expiryFromDays(1.5), /whole number/);
  assert.throws(() => expiryFromDays('abc'), /whole number/);
});

test('isTokenUsable is false for missing, revoked or expired tokens, true otherwise', () => {
  const now = new Date('2026-12-15T00:00:00Z');
  assert.equal(isTokenUsable(null, now), false);
  assert.equal(isTokenUsable({ revoked_at: '2026-12-01T00:00:00Z', expires_at: '2027-01-01T00:00:00Z' }, now), false);
  assert.equal(isTokenUsable({ revoked_at: null, expires_at: '2026-12-01T00:00:00Z' }, now), false);
  assert.equal(isTokenUsable({ revoked_at: null, expires_at: '2027-01-01T00:00:00Z' }, now), true);
});

// ---------- submitted line items ----------

test('normalizeSubmittedLines computes a rounded total from quantity x unit price', () => {
  const { lines, amount } = normalizeSubmittedLines([
    { description: 'Widgets', quantity: 3, unit_price: 10.005 },
    { description: 'Service call', quantity: 1, unit_price: 49.99 },
  ]);
  assert.equal(lines.length, 2);
  assert.equal(lines[0].amount, 30.02);
  assert.equal(amount, 80.01);
});

test('normalizeSubmittedLines rejects an empty or oversized list', () => {
  assert.throws(() => normalizeSubmittedLines([]), /at least one/);
  assert.throws(() => normalizeSubmittedLines(null), /at least one/);
  assert.throws(() => normalizeSubmittedLines(Array.from({ length: 201 }, () => ({ description: 'x', quantity: 1, unit_price: 1 }))), /At most/);
});

test('normalizeSubmittedLines rejects a line with no description, bad quantity or bad price', () => {
  assert.throws(() => normalizeSubmittedLines([{ description: '', quantity: 1, unit_price: 1 }]), /description/);
  assert.throws(() => normalizeSubmittedLines([{ description: 'x', quantity: 0, unit_price: 1 }]), /quantity/);
  assert.throws(() => normalizeSubmittedLines([{ description: 'x', quantity: 1, unit_price: -1 }]), /unit price/);
});

test('normalizeSubmittedLines rejects a total of zero', () => {
  assert.throws(() => normalizeSubmittedLines([{ description: 'Free sample', quantity: 1, unit_price: 0 }]), /above zero/);
});

// ---------- free text ----------

test('normalizeVendorRef trims, allows blank, and caps length', () => {
  assert.equal(normalizeVendorRef('  INV-42  '), 'INV-42');
  assert.equal(normalizeVendorRef(''), null);
  assert.equal(normalizeVendorRef(undefined), null);
  assert.throws(() => normalizeVendorRef('x'.repeat(61)), /limited to/);
});

test('normalizeNote trims, allows blank, and caps length', () => {
  assert.equal(normalizeNote('  hello  '), 'hello');
  assert.equal(normalizeNote(null), null);
  assert.throws(() => normalizeNote('x'.repeat(2001)), /limited to/);
});

test('normalizeMessageBody requires non-empty text within the limit', () => {
  assert.equal(normalizeMessageBody('  hi there  '), 'hi there');
  assert.throws(() => normalizeMessageBody(''), /cannot be empty/);
  assert.throws(() => normalizeMessageBody('   '), /cannot be empty/);
  assert.throws(() => normalizeMessageBody('x'.repeat(2001)), /limited to/);
});
