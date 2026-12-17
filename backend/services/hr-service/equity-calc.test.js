// Tests for the equity grant vesting math. Run from this folder: node --test equity-calc.test.js
const { test } = require('node:test');
const assert = require('node:assert/strict');
const { monthsBetween, vestedUnits, grantVesting, perUnitValue, parseDate } = require('./equity-calc');

const d = (value) => parseDate(value, 'date');

// ---------------------------------------------------------------- monthsBetween

test('monthsBetween is zero on the same day', () => {
  assert.equal(monthsBetween(d('2026-01-15'), d('2026-01-15')), 0);
});

test('monthsBetween counts a month only once the day-of-month is reached', () => {
  assert.equal(monthsBetween(d('2026-01-15'), d('2026-02-14')), 0);
  assert.equal(monthsBetween(d('2026-01-15'), d('2026-02-15')), 1);
  assert.equal(monthsBetween(d('2026-01-15'), d('2026-02-16')), 1);
});

test('monthsBetween spans years', () => {
  assert.equal(monthsBetween(d('2024-06-10'), d('2026-06-10')), 24);
  assert.equal(monthsBetween(d('2024-06-10'), d('2026-06-09')), 23);
});

test('monthsBetween never goes negative when `to` is before `from`', () => {
  assert.equal(monthsBetween(d('2026-06-01'), d('2026-01-01')), 0);
});

test('monthsBetween handles a shorter month on the far side (end-of-month day)', () => {
  // Jan 31 -> Feb has no 31st, so the elapsed day (28/29) is always < 31: not yet a full month.
  assert.equal(monthsBetween(d('2025-01-31'), d('2025-02-28')), 0);
  assert.equal(monthsBetween(d('2025-01-31'), d('2025-03-31')), 2);
});

// ---------------------------------------------------------------- vestedUnits (cliff + linear)

const STANDARD = { units: 48000, vestingStart: d('2024-01-01'), cliffMonths: 12, vestingMonths: 48 };

test('vestedUnits is zero before the cliff', () => {
  assert.equal(vestedUnits(STANDARD, d('2024-06-01')), 0);
  assert.equal(vestedUnits(STANDARD, d('2024-12-31')), 0);
});

test('vestedUnits vests the cliff chunk exactly at the cliff', () => {
  // 12 of 48 months elapsed -> 12/48 of the units, right at the cliff.
  assert.equal(vestedUnits(STANDARD, d('2025-01-01')), 12000);
});

test('vestedUnits floors a partial month between cliff and full term', () => {
  const grant = { units: 100, vestingStart: d('2026-01-01'), cliffMonths: 0, vestingMonths: 36 };
  // 13 whole months elapsed: floor(100 * 13 / 36) = 36 (36.11 truncated), not a rounded 36 or 37.
  assert.equal(vestedUnits(grant, d('2027-02-01')), 36);
});

test('vestedUnits is everything at or after the full vesting term', () => {
  assert.equal(vestedUnits(STANDARD, d('2028-01-01')), 48000);
  assert.equal(vestedUnits(STANDARD, d('2030-01-01')), 48000);
});

test('vestedUnits is zero when asOf is before the vesting start', () => {
  assert.equal(vestedUnits(STANDARD, d('2023-01-01')), 0);
});

test('vestedUnits allows a zero cliff (vests from day one, in a straight line)', () => {
  const grant = { units: 1200, vestingStart: d('2026-01-01'), cliffMonths: 0, vestingMonths: 12 };
  assert.equal(vestedUnits(grant, d('2026-01-01')), 0);
  assert.equal(vestedUnits(grant, d('2026-07-01')), 600);
  assert.equal(vestedUnits(grant, d('2027-01-01')), 1200);
});

test('vestedUnits rejects a vesting term shorter than the cliff', () => {
  assert.throws(() => vestedUnits({ units: 10, vestingStart: d('2026-01-01'), cliffMonths: 24, vestingMonths: 12 }, d('2027-01-01')));
});

test('vestedUnits rejects negative units or a non-positive vesting term', () => {
  assert.throws(() => vestedUnits({ units: -5, vestingStart: d('2026-01-01'), cliffMonths: 0, vestingMonths: 12 }, d('2026-01-01')));
  assert.throws(() => vestedUnits({ units: 5, vestingStart: d('2026-01-01'), cliffMonths: 0, vestingMonths: 0 }, d('2026-01-01')));
});

// ---------------------------------------------------------------- vestedUnits (frequency)

test('vestedUnits with quarterly frequency only vests at quarter marks', () => {
  const grant = { units: 400, vestingStart: d('2026-01-01'), cliffMonths: 0, vestingMonths: 12, frequency: 'quarterly' };
  assert.equal(vestedUnits(grant, d('2026-02-01')), 0); // 1 month: not a full quarter yet
  assert.equal(vestedUnits(grant, d('2026-04-01')), 100); // 3 months: one quarter
  assert.equal(vestedUnits(grant, d('2026-06-01')), 100); // 5 months: still one quarter
  assert.equal(vestedUnits(grant, d('2026-07-01')), 200); // 6 months: two quarters
});

test('vestedUnits with annual frequency only vests at year marks', () => {
  const grant = { units: 300, vestingStart: d('2026-01-01'), cliffMonths: 0, vestingMonths: 36, frequency: 'annual' };
  assert.equal(vestedUnits(grant, d('2026-12-01')), 0);
  assert.equal(vestedUnits(grant, d('2027-01-01')), 100);
  assert.equal(vestedUnits(grant, d('2027-12-01')), 100);
});

test('vestedUnits rejects an unknown frequency', () => {
  assert.throws(() => vestedUnits({ ...STANDARD, frequency: 'weekly' }, d('2025-01-01')));
});

// ---------------------------------------------------------------- grantVesting (forfeiture)

test('grantVesting on an active grant keeps vesting right up to asOf', () => {
  const result = grantVesting({ ...STANDARD, status: 'active', cancelledOn: null }, d('2025-01-01'));
  assert.equal(result.vested, 12000);
  assert.equal(result.unvested, 36000);
  assert.equal(result.forfeited, 0);
});

test('grantVesting on a cancelled grant forfeits the unvested remainder', () => {
  // Cancelled exactly at the cliff: 12000 vested, the other 36000 are forfeited.
  const result = grantVesting({ ...STANDARD, status: 'cancelled', cancelledOn: d('2025-01-01') }, d('2026-01-01'));
  assert.equal(result.vested, 12000);
  assert.equal(result.unvested, 36000);
  assert.equal(result.forfeited, 36000);
});

test('grantVesting caps vesting at the cancellation date even when asked about a later date', () => {
  const grant = { units: 100, vestingStart: d('2026-01-01'), cliffMonths: 0, vestingMonths: 10, status: 'cancelled', cancelledOn: d('2026-06-01') };
  const atCancellation = grantVesting(grant, d('2026-06-01'));
  const wellAfter = grantVesting(grant, d('2030-01-01'));
  assert.equal(atCancellation.vested, 50);
  assert.equal(wellAfter.vested, 50); // never resumes vesting after cancellation
  assert.equal(wellAfter.forfeited, 50);
});

test('grantVesting forfeits everything when cancelled before the cliff', () => {
  const result = grantVesting({ ...STANDARD, status: 'cancelled', cancelledOn: d('2024-06-01') }, d('2026-01-01'));
  assert.equal(result.vested, 0);
  assert.equal(result.forfeited, 48000);
});

test('grantVesting reports the date the grant would be fully vested', () => {
  const result = grantVesting({ ...STANDARD, status: 'active', cancelledOn: null }, d('2024-06-01'));
  assert.equal(result.fullyVestedOn.toISOString().slice(0, 10), '2028-01-01');
});

// ---------------------------------------------------------------- perUnitValue

test('perUnitValue for options is the spread over the strike', () => {
  assert.equal(perUnitValue({ kind: 'options', strikePrice: 10 }, 15), 5);
});

test('perUnitValue for underwater options floors at zero, never negative', () => {
  assert.equal(perUnitValue({ kind: 'options', strikePrice: 20 }, 15), 0);
});

test('perUnitValue for RSUs and shares is the plain share price', () => {
  assert.equal(perUnitValue({ kind: 'rsu', strikePrice: 0 }, 15), 15);
  assert.equal(perUnitValue({ kind: 'shares', strikePrice: 0 }, 15), 15);
});

test('perUnitValue is null with no share price on file, not zero', () => {
  assert.equal(perUnitValue({ kind: 'rsu', strikePrice: 0 }, null), null);
  assert.equal(perUnitValue({ kind: 'options', strikePrice: 10 }, undefined), null);
});
