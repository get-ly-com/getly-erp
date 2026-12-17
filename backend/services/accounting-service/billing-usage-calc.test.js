const { test } = require('node:test');
const assert = require('node:assert/strict');
const calc = require('./billing-usage-calc.js');

const TIERS = [
  { from_quantity: 0, unit_price: 1 },
  { from_quantity: 10, unit_price: 0.5 },
  { from_quantity: 100, unit_price: 0.25 }
];

test('graduated: quantity inside the first band is priced at that band only', () => {
  // Arrange, Act
  const amount = calc.graduatedAmount(4, TIERS);
  // Assert
  assert.equal(amount, 4);
});

test('graduated: each band is charged at its own price across the boundary', () => {
  // 10 at 1.00 + 40 at 0.50 + 0 at 0.25
  assert.equal(calc.graduatedAmount(50, TIERS), 30);
  // 10 at 1.00 + 90 at 0.50 + 10 at 0.25
  assert.equal(calc.graduatedAmount(110, TIERS), 10 + 45 + 2.5);
});

test('graduated: quantity exactly on a boundary does not charge the next band', () => {
  assert.equal(calc.graduatedAmount(10, TIERS), 10);
  assert.equal(calc.graduatedAmount(100, TIERS), 10 + 45);
});

test('graduated: zero usage costs nothing and fractional units are priced', () => {
  assert.equal(calc.graduatedAmount(0, TIERS), 0);
  assert.equal(calc.graduatedAmount(10.5, TIERS), 10 + 0.25);
});

test('volume: the whole quantity takes the price of the band it lands in', () => {
  assert.equal(calc.volumeAmount(4, TIERS), 4);
  assert.equal(calc.volumeAmount(10, TIERS), 5);
  assert.equal(calc.volumeAmount(99, TIERS), 49.5);
  assert.equal(calc.volumeAmount(100, TIERS), 25);
});

test('validateTiers rejects a first tier that does not start at 0', () => {
  assert.throws(() => calc.validateTiers([{ from_quantity: 5, unit_price: 1 }]), /start at 0/);
});

test('validateTiers rejects tiers that are not strictly ascending', () => {
  const duplicate = [{ from_quantity: 0, unit_price: 1 }, { from_quantity: 10, unit_price: 1 }, { from_quantity: 10, unit_price: 2 }];
  assert.throws(() => calc.validateTiers(duplicate), /strictly ascending/);
});

test('validateTiers rejects negative or non-numeric prices and empty tier lists', () => {
  assert.throws(() => calc.validateTiers([{ from_quantity: 0, unit_price: -1 }]), /price/);
  assert.throws(() => calc.validateTiers([{ from_quantity: 0, unit_price: 'abc' }]), /price/);
  assert.throws(() => calc.validateTiers([]), /at least one tier/);
});

test('quantity must be a finite number that is not negative', () => {
  assert.throws(() => calc.graduatedAmount(-1, TIERS), /quantity/);
  assert.throws(() => calc.volumeAmount(Number.NaN, TIERS), /quantity/);
});

test('quantity accepts numbers and numeric strings only, not booleans or blanks', () => {
  assert.throws(() => calc.graduatedAmount(true, TIERS), /quantity/);
  assert.throws(() => calc.graduatedAmount('   ', TIERS), /quantity/);
  assert.throws(() => calc.graduatedAmount([5], TIERS), /quantity/);
  assert.equal(calc.graduatedAmount('4', TIERS), 4);
});

test('periodQuantity rejects a record with a missing or unreadable timestamp instead of dropping it', () => {
  assert.throws(() => calc.periodQuantity([{ quantity: 2, recorded_at: 'not a date' }], '2026-03-01', '2026-04-01'), /recorded_at/);
  assert.throws(() => calc.periodQuantity([{ quantity: 2 }], '2026-03-01', '2026-04-01'), /recorded_at/);
});

test('periodQuantity keeps three decimals, the precision the database stores', () => {
  const records = [{ quantity: 0.1234, recorded_at: '2026-03-02T00:00:00Z' }, { quantity: 0.0004, recorded_at: '2026-03-03T00:00:00Z' }];
  assert.equal(calc.periodQuantity(records, '2026-03-01', '2026-04-01'), 0.124);
});

test('usageCharge uses the flat price when there are no tiers or mode is flat', () => {
  assert.deepEqual(calc.usageCharge({ quantity: 12, flatPrice: 2, tiers: [], mode: 'graduated' }), { mode: 'flat', quantity: 12, amount: 24 });
  assert.equal(calc.usageCharge({ quantity: 12, flatPrice: 2, tiers: TIERS, mode: 'flat' }).amount, 24);
});

test('usageCharge defaults to graduated and rounds the amount to cents', () => {
  const result = calc.usageCharge({ quantity: 10.333, flatPrice: 0, tiers: TIERS });
  assert.equal(result.mode, 'graduated');
  assert.equal(result.amount, 10.17);
});

test('usageCharge rejects an unknown mode', () => {
  assert.throws(() => calc.usageCharge({ quantity: 1, flatPrice: 1, tiers: TIERS, mode: 'bulk' }), /mode/);
});

test('periodQuantity includes records from the start and excludes the end instant', () => {
  const records = [
    { quantity: 2, recorded_at: '2026-03-01T00:00:00Z' },
    { quantity: 3, recorded_at: '2026-03-15T12:00:00Z' },
    { quantity: 5, recorded_at: '2026-04-01T00:00:00Z' },
    { quantity: 7, recorded_at: '2026-02-28T23:59:59Z' }
  ];
  assert.equal(calc.periodQuantity(records, '2026-03-01', '2026-04-01'), 5);
});

test('periodQuantity rejects a negative record', () => {
  assert.throws(() => calc.periodQuantity([{ quantity: -1, recorded_at: '2026-03-02T00:00:00Z' }], '2026-03-01', '2026-04-01'), /quantity/);
});

test('periodUsageCharge bills only the period usage at the tier price', () => {
  const records = [{ quantity: 60, recorded_at: '2026-03-10T00:00:00Z' }, { quantity: 1000, recorded_at: '2026-05-10T00:00:00Z' }];
  const result = calc.periodUsageCharge({ records, periodStart: '2026-03-01', periodEnd: '2026-04-01', flatPrice: 0, tiers: TIERS, mode: 'graduated' });
  assert.deepEqual(result, { quantity: 60, amount: 10 + 25 });
});

test('prorate: a plan change on the first day credits the whole old period', () => {
  const result = calc.prorate({ periodStart: '2026-03-01', periodEnd: '2026-04-01', changeDate: '2026-03-01', oldAmount: 30, newAmount: 60 });
  assert.equal(result.cycleDays, 31);
  assert.equal(result.usedDays, 0);
  assert.equal(result.credit, 30);
  assert.equal(result.charge, 60);
  assert.equal(result.net, 30);
});

test('prorate: uses the real cycle length for a 28-day February', () => {
  const result = calc.prorate({ periodStart: '2026-02-01', periodEnd: '2026-03-01', changeDate: '2026-02-15', oldAmount: 28, newAmount: 56 });
  assert.equal(result.cycleDays, 28);
  assert.equal(result.remainingDays, 14);
  assert.equal(result.credit, 14);
  assert.equal(result.charge, 28);
  assert.equal(result.net, 14);
});

test('prorate: a leap-year February has 29 days', () => {
  const result = calc.prorate({ periodStart: '2028-02-01', periodEnd: '2028-03-01', changeDate: '2028-02-15', oldAmount: 29, newAmount: 29 });
  assert.equal(result.cycleDays, 29);
  assert.equal(result.remainingDays, 15);
});

test('prorate: an annual cycle spanning a leap day uses 366 days', () => {
  const result = calc.prorate({ periodStart: '2028-01-01', periodEnd: '2029-01-01', changeDate: '2028-07-01', oldAmount: 366, newAmount: 0 });
  assert.equal(result.cycleDays, 366);
  assert.equal(result.remainingDays, 184);
});

test('prorate: with no price change the credit and the charge cancel to zero', () => {
  const result = calc.prorate({ periodStart: '2026-03-01', periodEnd: '2026-04-01', changeDate: '2026-03-11', oldAmount: 99.99, newAmount: 99.99 });
  assert.equal(result.net, 0);
  assert.equal(result.credit, result.charge);
});

test('prorate: the used part of the old plan plus the credit equals the full old charge', () => {
  const result = calc.prorate({ periodStart: '2026-03-01', periodEnd: '2026-04-01', changeDate: '2026-03-08', oldAmount: 100, newAmount: 40 });
  // Unused credit + used part of the old plan = what the old plan would have cost for the period
  assert.equal(result.usedOld + result.credit, 100);
  // Used part of the old plan + new plan for the rest of the period = full period amount to bill
  assert.equal(result.periodTotal, result.usedOld + result.charge);
});

test('prorate: rounding is to cents and the net is charge minus credit', () => {
  const result = calc.prorate({ periodStart: '2026-03-01', periodEnd: '2026-04-01', changeDate: '2026-03-11', oldAmount: 100, newAmount: 50 });
  assert.equal(result.remainingDays, 21);
  assert.equal(result.credit, 67.74);
  assert.equal(result.charge, 33.87);
  assert.equal(result.net, -33.87);
});

test('prorate: change date must fall inside the period (end is exclusive)', () => {
  const base = { periodStart: '2026-03-01', periodEnd: '2026-04-01', oldAmount: 10, newAmount: 20 };
  assert.throws(() => calc.prorate({ ...base, changeDate: '2026-02-28' }), /inside the period/);
  assert.throws(() => calc.prorate({ ...base, changeDate: '2026-04-01' }), /inside the period/);
  assert.equal(calc.prorate({ ...base, changeDate: '2026-03-31' }).remainingDays, 1);
});

test('prorate: rejects malformed dates, an empty period and negative amounts', () => {
  assert.throws(() => calc.prorate({ periodStart: '03/01/2026', periodEnd: '2026-04-01', changeDate: '2026-03-02', oldAmount: 1, newAmount: 1 }), /date/);
  assert.throws(() => calc.prorate({ periodStart: '2026-03-01', periodEnd: '2026-03-01', changeDate: '2026-03-01', oldAmount: 1, newAmount: 1 }), /period/);
  assert.throws(() => calc.prorate({ periodStart: '2026-03-01', periodEnd: '2026-04-01', changeDate: '2026-03-02', oldAmount: -1, newAmount: 1 }), /amount/);
});
