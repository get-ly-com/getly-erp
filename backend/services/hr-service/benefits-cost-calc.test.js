// Tests for the benefits cost projection/preview request helpers. No database, no network.
const test = require('node:test');
const assert = require('node:assert/strict');
const {
  PERIODS_PER_YEAR,
  DEFAULT_MONTHS,
  DEFAULT_PERIODS_PER_YEAR,
  normalizeMonths,
  normalizePeriodsPerYear,
  normalizeDependants,
  periodLabel,
} = require('./benefits-cost-calc');

// ---------- normalizeMonths ----------

test('normalizeMonths defaults to 12 when not given', () => {
  assert.equal(normalizeMonths(undefined), DEFAULT_MONTHS);
  assert.equal(normalizeMonths(null), DEFAULT_MONTHS);
  assert.equal(normalizeMonths(''), DEFAULT_MONTHS);
});

test('normalizeMonths accepts whole numbers in range', () => {
  assert.equal(normalizeMonths(1), 1);
  assert.equal(normalizeMonths('6'), 6);
  assert.equal(normalizeMonths(36), 36);
});

test('normalizeMonths rejects out-of-range or non-integer values', () => {
  assert.throws(() => normalizeMonths(0), /between 1 and 36/);
  assert.throws(() => normalizeMonths(37), /between 1 and 36/);
  assert.throws(() => normalizeMonths(6.5), /between 1 and 36/);
  assert.throws(() => normalizeMonths('nope'), /between 1 and 36/);
});

// ---------- normalizePeriodsPerYear ----------

test('normalizePeriodsPerYear defaults to monthly (12) when not given', () => {
  assert.equal(normalizePeriodsPerYear(undefined), DEFAULT_PERIODS_PER_YEAR);
  assert.equal(normalizePeriodsPerYear(''), 12);
});

test('normalizePeriodsPerYear accepts only the known pay frequencies', () => {
  for (const periods of PERIODS_PER_YEAR) {
    assert.equal(normalizePeriodsPerYear(periods), periods);
    assert.equal(normalizePeriodsPerYear(String(periods)), periods);
  }
  assert.throws(() => normalizePeriodsPerYear(10), /periods_per_year must be one of/);
  assert.throws(() => normalizePeriodsPerYear('weekly'), /periods_per_year must be one of/);
});

// ---------- normalizeDependants ----------

test('normalizeDependants defaults to zero and accepts whole numbers', () => {
  assert.equal(normalizeDependants(undefined), 0);
  assert.equal(normalizeDependants('3'), 3);
});

test('normalizeDependants rejects negative, fractional or oversized values', () => {
  assert.throws(() => normalizeDependants(-1), /between 0 and 50/);
  assert.throws(() => normalizeDependants(1.5), /between 0 and 50/);
  assert.throws(() => normalizeDependants(51), /between 0 and 50/);
});

// ---------- periodLabel ----------

test('periodLabel maps each known pay frequency to its name', () => {
  assert.equal(periodLabel(12), 'monthly');
  assert.equal(periodLabel(24), 'semimonthly');
  assert.equal(periodLabel(26), 'biweekly');
  assert.equal(periodLabel(52), 'weekly');
});

test('periodLabel returns null for an unknown frequency', () => {
  assert.equal(periodLabel(10), null);
});
