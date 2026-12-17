// Run: node --test pay-equity-calc.test.js
const test = require('node:test');
const assert = require('node:assert/strict');
const calc = require('./pay-equity-calc');

const band = (min, mid, max, currency = 'AED') => ({ min, mid, max, currency });

// n people in one group with the given attribute and salaries
const people = (prefix, group, attribute, salaries, extra = {}) => salaries.map((salary, index) => ({
  id: `${prefix}${String(index).padStart(2, '0')}`,
  salary,
  currency: 'AED',
  group,
  attribute,
  band: band(90000, 100000, 110000),
  rating: 3,
  ...extra
}));

const throws400 = (fn, pattern) => assert.throws(fn, (error) => error.status === 400 && pattern.test(error.message));

test('normalizeEmployees rejects bad salaries and mixed currencies', () => {
  throws400(() => calc.normalizeEmployees([]), /nobody/i);
  throws400(() => calc.normalizeEmployees([{ id: 'a', salary: -1, currency: 'AED', group: 'g' }]), /salary/i);
  throws400(() => calc.normalizeEmployees([{ id: 'a', salary: 'x', currency: 'AED', group: 'g' }]), /salary/i);
  throws400(() => calc.normalizeEmployees([
    { id: 'a', salary: 100, currency: 'AED', group: 'g' },
    { id: 'b', salary: 100, currency: 'USD', group: 'g' }
  ]), /currenc/i);
  throws400(() => calc.normalizeEmployees([
    { id: 'a', salary: 100, currency: 'AED', group: 'g', band: band(90, 100, 110, 'USD') }
  ]), /currenc/i);
  throws400(() => calc.normalizeEmployees([
    { id: 'a', salary: 100, currency: 'AED', group: 'g', band: { min: 200, mid: 100, max: 300, currency: 'AED' } }
  ]), /band/i);
  throws400(() => calc.normalizeEmployees([
    { id: 'a', salary: 100, currency: 'AED', group: 'g' },
    { id: 'a', salary: 100, currency: 'AED', group: 'g' }
  ]), /twice/i);
});

test('normalizeEmployees does not change the input', () => {
  const input = [{ id: 'a', salary: '100', currency: 'aed', group: 'g' }];
  const copy = JSON.parse(JSON.stringify(input));
  const out = calc.normalizeEmployees(input);
  assert.deepEqual(input, copy);
  assert.equal(out[0].salary, 100);
  assert.equal(out[0].currency, 'AED');
});

test('compa-ratio and band position per employee, missing band flagged', () => {
  const result = calc.auditEquity(calc.normalizeEmployees([
    { id: 'low', salary: 80000, currency: 'AED', group: 'g', band: band(90000, 100000, 110000) },
    { id: 'mid', salary: 100000, currency: 'AED', group: 'g', band: band(90000, 100000, 110000) },
    { id: 'high', salary: 120000, currency: 'AED', group: 'g', band: band(90000, 100000, 110000) },
    { id: 'none', salary: 100000, currency: 'AED', group: 'g', band: null }
  ]));
  const byId = Object.fromEntries(result.employees.map((row) => [row.id, row]));
  assert.equal(byId.low.compa_ratio, 0.8);
  assert.equal(byId.low.band_position, 'below_min');
  assert.equal(byId.mid.compa_ratio, 1);
  assert.equal(byId.mid.band_position, 'in_band');
  assert.equal(byId.high.compa_ratio, 1.2);
  assert.equal(byId.high.band_position, 'above_max');
  assert.equal(byId.none.compa_ratio, null);
  assert.equal(byId.none.band_position, 'no_band');
  assert.equal(result.missing_band, 1);
  const outlierIds = result.outliers.map((row) => row.id).sort();
  assert.deepEqual(outlierIds, ['high', 'low']);
});

test('raw and adjusted gap: raw gap from job mix disappears once roles are compared like for like', () => {
  // Engineers earn 200k, assistants 100k. Women are mostly assistants, men mostly engineers,
  // but within each role pay is equal, so the adjusted gap is zero while the raw gap is large.
  const employees = calc.normalizeEmployees([
    ...people('em', 'engineer', 'male', [200000, 200000, 200000, 200000, 200000, 200000, 200000, 200000]),
    ...people('ef', 'engineer', 'female', [200000, 200000, 200000, 200000, 200000]),
    ...people('am', 'assistant', 'male', [100000, 100000, 100000, 100000, 100000]),
    ...people('af', 'assistant', 'female', [100000, 100000, 100000, 100000, 100000, 100000, 100000, 100000])
  ]);
  const result = calc.auditEquity(employees, { reference: 'male' });
  const female = result.raw_gap.find((row) => row.category === 'female');
  // male mean = (8*200 + 5*100)/13 = 161.538k; female mean = (5*200+8*100)/13 = 138.462k
  assert.equal(female.mean_gap_pct, 14.29);
  assert.equal(female.median_gap_pct, 50);
  const adjusted = result.adjusted_gap.find((row) => row.category === 'female');
  assert.equal(adjusted.mean_gap_pct, 0);
  assert.equal(adjusted.median_gap_pct, 0);
  assert.equal(adjusted.groups_used, 2);
});

test('adjusted gap shows real like-for-like gap', () => {
  const employees = calc.normalizeEmployees([
    ...people('m', 'analyst', 'male', [100000, 100000, 100000, 100000, 100000]),
    ...people('f', 'analyst', 'female', [90000, 90000, 90000, 90000, 90000])
  ]);
  const result = calc.auditEquity(employees, { reference: 'male' });
  const adjusted = result.adjusted_gap.find((row) => row.category === 'female');
  assert.equal(adjusted.mean_gap_pct, 10);
  assert.equal(adjusted.median_gap_pct, 10);
  const reference = result.raw_gap.find((row) => row.category === 'male');
  assert.equal(reference.is_reference, true);
  assert.equal(reference.mean_gap_pct, 0);
});

test('one group only still reports, and one category only has no gap', () => {
  const result = calc.auditEquity(calc.normalizeEmployees(people('m', 'analyst', 'male', [1, 2, 3, 4, 5].map((n) => n * 10000))));
  assert.equal(result.groups.length, 1);
  assert.equal(result.groups[0].suppressed, false);
  assert.equal(result.groups[0].headcount, 5);
  assert.equal(result.groups[0].median, 30000);
  assert.equal(result.raw_gap.length, 1);
  assert.equal(result.raw_gap[0].is_reference, true);
  assert.deepEqual(result.adjusted_gap, []);
});

test('small groups and small categories are suppressed, with complementary suppression', () => {
  const employees = calc.normalizeEmployees([
    ...people('s', 'small', 'male', [100000, 100000, 100000, 100000]), // 4 people: whole group hidden
    ...people('bm', 'big', 'male', [100000, 100000, 100000, 100000, 100000, 100000]),
    ...people('bf', 'big', 'female', [90000, 90000, 90000, 90000, 90000, 90000]),
    ...people('bx', 'big', 'non_binary', [95000, 95000]) // 2: hidden inside the group
  ]);
  const result = calc.auditEquity(employees, { reference: 'male' });
  const small = result.groups.find((row) => row.key === 'small');
  assert.equal(small.suppressed, true);
  assert.equal(small.headcount, undefined);
  assert.equal(small.median, undefined);
  const big = result.groups.find((row) => row.key === 'big');
  assert.equal(big.suppressed, false);
  const cells = Object.fromEntries(big.categories.map((row) => [row.category, row]));
  assert.equal(cells.non_binary.suppressed, true);
  assert.equal(cells.non_binary.mean, undefined);
  // With the group mean shown, one hidden cell could be worked out from the others,
  // so the next smallest goes too (female and male tie at 6: alphabetical, female)
  assert.equal(cells.female.suppressed, true);
  assert.equal(cells.female.mean, undefined);
  assert.equal(cells.male.suppressed, false);
  // Overall: non_binary has 2, so its raw gap is hidden
  const nonBinary = result.raw_gap.find((row) => row.category === 'non_binary');
  assert.equal(nonBinary.suppressed, true);
  assert.equal(nonBinary.mean_gap_pct, undefined);
  assert.equal(result.raw_gap.find((row) => row.category === 'female').suppressed, false);
  // The adjusted gap only uses cells that are shown, so the hidden female cell gives no adjusted figure
  assert.deepEqual(result.adjusted_gap.filter((row) => !row.suppressed), []);
});

test('complementary suppression is not applied when nothing is hidden', () => {
  const employees = calc.normalizeEmployees([
    ...people('m', 'g', 'male', [1, 1, 1, 1, 1].map(() => 100000)),
    ...people('f', 'g', 'female', [1, 1, 1, 1, 1].map(() => 95000))
  ]);
  const result = calc.auditEquity(employees);
  assert.ok(result.groups[0].categories.every((row) => row.suppressed === false));
});

test('min group size cannot go below 5', () => {
  throws400(() => calc.auditEquity(calc.normalizeEmployees(people('m', 'g', 'male', [1, 2])), { minGroupSize: 2 }), /5/);
});

test('outlier: more than X% below the group median', () => {
  const employees = calc.normalizeEmployees(people('p', 'g', null, [100000, 100000, 100000, 100000, 85000], { band: null }));
  const result = calc.auditEquity(employees, { outlierPct: 10 });
  assert.deepEqual(result.outliers.map((row) => row.id), ['p04']);
  assert.deepEqual(result.outliers[0].flags, ['below_group_median']);
  const loose = calc.auditEquity(employees, { outlierPct: 20 });
  assert.deepEqual(loose.outliers, []);
});

test('reference defaults to the largest category, ties broken alphabetically', () => {
  const employees = calc.normalizeEmployees([
    ...people('m', 'g', 'male', [100, 100, 100, 100, 100]),
    ...people('f', 'g', 'female', [100, 100, 100, 100, 100])
  ]);
  assert.equal(calc.auditEquity(employees).reference, 'female');
  throws400(() => calc.auditEquity(employees, { reference: 'other' }), /reference/i);
});

test('employees with no attribute value are counted but left out of the gap', () => {
  const employees = calc.normalizeEmployees([
    ...people('m', 'g', 'male', [100, 100, 100, 100, 100]),
    ...people('u', 'g', null, [50, 50])
  ]);
  const result = calc.auditEquity(employees);
  assert.equal(result.headcount, 7);
  assert.equal(result.without_attribute, 2);
});

test('fixed % scenario: everyone gets the same percentage, within budget', () => {
  const employees = calc.normalizeEmployees(people('p', 'g', 'male', [100000, 50000]));
  const result = calc.runScenario(employees, { method: 'fixed_pct', pct: 3, budget: 10000 });
  const byId = Object.fromEntries(result.employees.map((row) => [row.id, row]));
  assert.equal(byId.p00.raise, 3000);
  assert.equal(byId.p00.proposed_salary, 103000);
  assert.equal(byId.p01.raise, 1500);
  assert.equal(result.total_cost, 4500);
  assert.equal(result.unspent, 5500);
  assert.equal(result.scaled_to_budget, false);
});

test('fixed % scenario with no budget is uncapped', () => {
  const result = calc.runScenario(calc.normalizeEmployees(people('p', 'g', 'male', [100000])), { method: 'fixed_pct', pct: 5 });
  assert.equal(result.total_cost, 5000);
  assert.equal(result.budget, null);
  assert.equal(result.unspent, null);
});

test('zero budget gives nobody a raise', () => {
  const employees = calc.normalizeEmployees(people('p', 'g', 'male', [100000, 90000]));
  for (const method of ['fixed_pct', 'merit_matrix', 'close_gap_first']) {
    const result = calc.runScenario(employees, { method, pct: 5, budget: 0 });
    assert.equal(result.total_cost, 0, method);
    assert.ok(result.employees.every((row) => row.raise === 0 && row.proposed_salary === row.current_salary), method);
  }
});

test('merit matrix: rating x compa zone picks the %, and scales down to fit the budget', () => {
  const employees = calc.normalizeEmployees([
    { id: 'star-low', salary: 85000, currency: 'AED', group: 'g', band: band(80000, 100000, 120000), rating: 5 }, // zone 1
    { id: 'avg-mid', salary: 100000, currency: 'AED', group: 'g', band: band(80000, 100000, 120000), rating: 3 }, // zone 3
    { id: 'low-high', salary: 115000, currency: 'AED', group: 'g', band: band(80000, 100000, 120000), rating: 1 } // zone 4
  ]);
  const roomy = calc.runScenario(employees, { method: 'merit_matrix', budget: 1000000 });
  const byId = Object.fromEntries(roomy.employees.map((row) => [row.id, row]));
  assert.equal(byId['star-low'].raise_pct, calc.DEFAULT_MATRIX[5][0]);
  assert.equal(byId['avg-mid'].raise_pct, calc.DEFAULT_MATRIX[3][2]);
  assert.equal(byId['low-high'].raise_pct, calc.DEFAULT_MATRIX[1][3]);
  assert.ok(roomy.unspent > 0);
  assert.equal(roomy.scaled_to_budget, false);

  const tight = calc.runScenario(employees, { method: 'merit_matrix', budget: 1000 });
  assert.equal(tight.total_cost, 1000);
  assert.equal(tight.scaled_to_budget, true);
  assert.equal(tight.over_budget, false);
});

test('merit matrix uses a custom matrix and rating 3 when the rating is missing', () => {
  const matrix = { 1: [0, 0, 0, 0], 2: [1, 1, 1, 1], 3: [2, 2, 2, 2], 4: [3, 3, 3, 3], 5: [4, 4, 4, 4] };
  const employees = calc.normalizeEmployees([
    { id: 'a', salary: 100000, currency: 'AED', group: 'g', band: null, rating: null }
  ]);
  const result = calc.runScenario(employees, { method: 'merit_matrix', budget: 100000, matrix });
  assert.equal(result.employees[0].raise, 2000);
  assert.equal(result.employees[0].rating_used, 3);
  throws400(() => calc.runScenario(employees, { method: 'merit_matrix', budget: 1, matrix: { 1: [1, 2] } }), /matrix/i);
});

test('close the gap first: lifts below-band and the underpaid category, then spreads the rest', () => {
  const employees = calc.normalizeEmployees([
    ...people('m', 'g', 'male', [100000, 100000, 100000, 100000, 100000]),
    ...people('f', 'g', 'female', [95000, 95000, 95000, 95000, 85000])
  ]);
  // Needs: f00-f03 5000 each to reach male median; f04 15000 (also below band min 90000). Total 35000.
  const exact = calc.runScenario(employees, { method: 'close_gap_first', budget: 35000, reference: 'male' });
  const byId = Object.fromEntries(exact.employees.map((row) => [row.id, row]));
  assert.equal(byId.f00.raise, 5000);
  assert.equal(byId.f04.raise, 15000);
  assert.equal(byId.m00.raise, 0);
  assert.equal(exact.total_cost, 35000);
  const before = exact.gap_before.adjusted.find((row) => row.category === 'female');
  const after = exact.gap_after.adjusted.find((row) => row.category === 'female');
  assert.ok(before.mean_gap_pct > 0);
  assert.equal(after.mean_gap_pct, 0);

  // Budget larger than needs: the extra is spread by salary, and the gap stays closed
  const roomy = calc.runScenario(employees, { method: 'close_gap_first', budget: 135000, reference: 'male' });
  assert.equal(roomy.total_cost, 135000);
  assert.equal(roomy.unspent, 0);
  const roomyIds = Object.fromEntries(roomy.employees.map((row) => [row.id, row]));
  assert.ok(roomyIds.m00.raise > 0);
  assert.equal(roomy.gap_after.adjusted.find((row) => row.category === 'female').mean_gap_pct, 0);

  // Budget smaller than needs: shared in proportion to need
  const tight = calc.runScenario(employees, { method: 'close_gap_first', budget: 7000, reference: 'male' });
  const tightIds = Object.fromEntries(tight.employees.map((row) => [row.id, row]));
  assert.equal(tight.total_cost, 7000);
  assert.equal(tightIds.f00.raise, 1000);
  assert.equal(tightIds.f04.raise, 3000);
});

test('close the gap first with remainder "none" leaves extra budget unspent', () => {
  const employees = calc.normalizeEmployees([
    ...people('m', 'g', 'male', [100000, 100000, 100000, 100000, 100000]),
    ...people('f', 'g', 'female', [95000, 95000, 95000, 95000, 95000])
  ]);
  const result = calc.runScenario(employees, { method: 'close_gap_first', budget: 50000, reference: 'male', then: 'none' });
  assert.equal(result.total_cost, 25000);
  assert.equal(result.unspent, 25000);
});

test('ties: leftover cents go to the earliest id, the same every run', () => {
  const employees = calc.normalizeEmployees([
    { id: 'c', salary: 100000, currency: 'AED', group: 'g' },
    { id: 'a', salary: 100000, currency: 'AED', group: 'g' },
    { id: 'b', salary: 100000, currency: 'AED', group: 'g' }
  ]);
  const first = calc.runScenario(employees, { method: 'fixed_pct', pct: 10, budget: 100 });
  const second = calc.runScenario([...employees].reverse(), { method: 'fixed_pct', pct: 10, budget: 100 });
  const raises = (result) => Object.fromEntries(result.employees.map((row) => [row.id, row.raise]));
  // 10000 cents shared three ways: 3334, 3333, 3333
  assert.deepEqual(raises(first), { a: 33.34, b: 33.33, c: 33.33 });
  assert.deepEqual(raises(second), raises(first));
  assert.equal(first.total_cost, 100);
});

test('scenario validation', () => {
  const employees = calc.normalizeEmployees(people('p', 'g', 'male', [100000]));
  throws400(() => calc.runScenario(employees, { method: 'magic', budget: 1 }), /method/i);
  throws400(() => calc.runScenario(employees, { method: 'merit_matrix' }), /budget/i);
  throws400(() => calc.runScenario(employees, { method: 'fixed_pct', budget: -5, pct: 1 }), /budget/i);
  throws400(() => calc.runScenario(employees, { method: 'fixed_pct', pct: 500 }), /%/);
  throws400(() => calc.runScenario(employees, { method: 'close_gap_first', budget: 1, then: 'random' }), /rest/i);
});

test('compareScenarios lines up totals and gaps, and per-person proposals', () => {
  const employees = calc.normalizeEmployees([
    ...people('m', 'g', 'male', [100000, 100000, 100000, 100000, 100000]),
    ...people('f', 'g', 'female', [95000, 95000, 95000, 95000, 95000])
  ]);
  const a = { id: 'A', name: 'Flat', result: calc.runScenario(employees, { method: 'fixed_pct', pct: 3, budget: 50000, reference: 'male' }) };
  const b = { id: 'B', name: 'Gap', result: calc.runScenario(employees, { method: 'close_gap_first', budget: 50000, reference: 'male' }) };
  const comparison = calc.compareScenarios([a, b]);
  assert.equal(comparison.scenarios.length, 2);
  assert.equal(comparison.scenarios[0].total_cost, a.result.total_cost);
  assert.equal(comparison.lowest_adjusted_gap, 'B');
  const f00 = comparison.employees.find((row) => row.id === 'f00');
  assert.equal(f00.proposed.A, a.result.employees.find((row) => row.id === 'f00').proposed_salary);
  assert.equal(f00.proposed.B, b.result.employees.find((row) => row.id === 'f00').proposed_salary);
  throws400(() => calc.compareScenarios([a]), /two/i);
  const usd = { id: 'C', name: 'USD', result: { ...a.result, currency: 'USD' } };
  throws400(() => calc.compareScenarios([a, usd]), /currenc/i);
});
