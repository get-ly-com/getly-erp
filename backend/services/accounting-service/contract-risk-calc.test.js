const { test } = require('node:test');
const assert = require('node:assert/strict');
const { computeContractRisk, STANDARD_CLAUSE_TYPES } = require('./contract-risk-calc');

const AS_OF = '2026-12-17';

const baseContract = () => ({
  value: 10000,
  currency: 'USD',
  auto_renew: false,
  notice_days: 30,
  start_date: '2026-01-01',
  end_date: '2027-06-30',
  status: 'active',
});

const allStandardClauseTexts = () => STANDARD_CLAUSE_TYPES.map((t) => t.label);

test('a contract with every standard clause, no overdue items, no outlier value and a healthy notice window scores low', () => {
  // Arrange
  const input = {
    contract: baseContract(),
    asOf: AS_OF,
    clauseTexts: allStandardClauseTexts(),
    overdueObligationCount: 0,
    historicalValues: [9000, 11000, 10500],
  };

  // Act
  const result = computeContractRisk(input);

  // Assert
  assert.equal(result.score, 0);
  assert.equal(result.level, 'low');
  assert.deepEqual(result.factors, []);
});

test('flags every missing standard clause type by keyword, one factor each', () => {
  // Arrange
  const input = { contract: baseContract(), asOf: AS_OF, clauseTexts: ['Payment terms', 'Governing law'] };

  // Act
  const result = computeContractRisk(input);

  // Assert
  const keys = result.factors.map((f) => f.key).sort();
  assert.deepEqual(keys, [
    'missing_clause:confidentiality',
    'missing_clause:indemnification',
    'missing_clause:liability',
    'missing_clause:termination',
  ].sort());
  assert.equal(result.score, 12 + 12 + 10 + 6);
});

test('clause match is case-insensitive and matches on category text too', () => {
  // Arrange: only the category, not the title, carries the keyword, in a different case
  const input = {
    contract: baseContract(),
    clauseTexts: ['Section 4', 'LIABILITY', 'Termination', 'Indemnification', 'Confidentiality'],
  };

  // Act
  const result = computeContractRisk(input);

  // Assert
  assert.deepEqual(result.factors, []);
});

test('an auto-renewing contract with a short notice window is flagged', () => {
  // Arrange
  const contract = { ...baseContract(), auto_renew: true, notice_days: 5 };

  // Act
  const result = computeContractRisk({ contract, asOf: AS_OF, clauseTexts: allStandardClauseTexts() });

  // Assert
  assert.deepEqual(result.factors, [{
    key: 'short_notice_window',
    label: 'Short notice window on an auto-renewing contract',
    points: 15,
    detail: 'Only 5 day(s) notice to stop it renewing itself.',
  }]);
  assert.equal(result.score, 15);
});

test('an auto-renewing contract with a long notice window is not flagged for short notice', () => {
  // Arrange
  const contract = { ...baseContract(), auto_renew: true, notice_days: 60 };

  // Act
  const result = computeContractRisk({ contract, asOf: AS_OF, clauseTexts: allStandardClauseTexts() });

  // Assert
  assert.equal(result.factors.some((f) => f.key === 'short_notice_window'), false);
});

test('an active contract now inside its own notice window is flagged', () => {
  // Arrange: ends in 10 days, notice window is 30 days
  const contract = { ...baseContract(), notice_days: 30, end_date: '2026-12-27' };

  // Act
  const result = computeContractRisk({ contract, asOf: AS_OF, clauseTexts: allStandardClauseTexts() });

  // Assert
  assert.deepEqual(result.factors, [{
    key: 'inside_notice_window',
    label: 'Inside its own notice window',
    points: 10,
    detail: "Ends in 10 day(s); the 30-day notice window to act is closing.",
  }]);
});

test('an active contract well outside its notice window is not flagged for it', () => {
  // Arrange: ends in 200 days, notice window only 30 days
  const contract = { ...baseContract(), notice_days: 30, end_date: '2027-07-05' };

  // Act
  const result = computeContractRisk({ contract, asOf: AS_OF, clauseTexts: allStandardClauseTexts() });

  // Assert
  assert.equal(result.factors.some((f) => f.key === 'inside_notice_window'), false);
});

test('an auto-renewing contract whose end date has already passed quietly renewed past its window', () => {
  // Arrange: still active and auto-renewing, but end_date is in the past
  const contract = { ...baseContract(), auto_renew: true, notice_days: 30, end_date: '2026-12-01' };

  // Act
  const result = computeContractRisk({ contract, asOf: AS_OF, clauseTexts: allStandardClauseTexts() });

  // Assert
  const keys = result.factors.map((f) => f.key);
  assert.ok(keys.includes('quietly_auto_renewed'));
});

test('a non-auto-renewing contract past its end date is not flagged for quiet renewal', () => {
  // Arrange
  const contract = { ...baseContract(), auto_renew: false, end_date: '2026-12-01' };

  // Act
  const result = computeContractRisk({ contract, asOf: AS_OF, clauseTexts: allStandardClauseTexts() });

  // Assert
  assert.equal(result.factors.some((f) => f.key === 'quietly_auto_renewed'), false);
});

test('a draft contract past its end date is not flagged for notice-window risk at all', () => {
  // Arrange: status draft means it is not yet active, so notice-window logic should not apply
  const contract = { ...baseContract(), status: 'draft', auto_renew: true, end_date: '2026-12-01' };

  // Act
  const result = computeContractRisk({ contract, asOf: AS_OF, clauseTexts: allStandardClauseTexts() });

  // Assert
  assert.deepEqual(result.factors.filter((f) => f.key.includes('notice') || f.key === 'quietly_auto_renewed'), []);
});

test('overdue obligations add points per item, capped', () => {
  // Arrange / Act
  const one = computeContractRisk({
    contract: baseContract(), asOf: AS_OF, clauseTexts: allStandardClauseTexts(), overdueObligationCount: 1,
  });
  const many = computeContractRisk({
    contract: baseContract(), asOf: AS_OF, clauseTexts: allStandardClauseTexts(), overdueObligationCount: 10,
  });

  // Assert
  assert.equal(one.score, 8);
  assert.equal(many.score, 30); // capped, not 80
  assert.deepEqual(many.factors[0], {
    key: 'overdue_obligations',
    label: 'Overdue obligations',
    points: 30,
    detail: '10 obligation(s) past their due date and still open.',
  });
});

test('zero or missing overdue obligations add nothing', () => {
  const a = computeContractRisk({ contract: baseContract(), asOf: AS_OF, clauseTexts: allStandardClauseTexts(), overdueObligationCount: 0 });
  const b = computeContractRisk({ contract: baseContract(), asOf: AS_OF, clauseTexts: allStandardClauseTexts() });

  assert.deepEqual(a.factors, []);
  assert.deepEqual(b.factors, []);
});

test('a contract value far above the counterparty historical average is flagged', () => {
  // Arrange: value is 3x the ~10000 average
  const contract = { ...baseContract(), value: 30000 };

  // Act
  const result = computeContractRisk({
    contract, asOf: AS_OF, clauseTexts: allStandardClauseTexts(), historicalValues: [9000, 10000, 11000],
  });

  // Assert
  assert.equal(result.factors.length, 1);
  assert.equal(result.factors[0].key, 'value_outlier_high');
  assert.equal(result.factors[0].points, 15);
});

test('a contract value far below the counterparty historical average is flagged', () => {
  // Arrange: value is far less than half of the ~10000 average
  const contract = { ...baseContract(), value: 2000 };

  // Act
  const result = computeContractRisk({
    contract, asOf: AS_OF, clauseTexts: allStandardClauseTexts(), historicalValues: [9000, 10000, 11000],
  });

  // Assert
  assert.equal(result.factors[0].key, 'value_outlier_low');
});

test('a contract value within a normal range of its history is not flagged', () => {
  const contract = { ...baseContract(), value: 10500 };

  const result = computeContractRisk({
    contract, asOf: AS_OF, clauseTexts: allStandardClauseTexts(), historicalValues: [9000, 10000, 11000],
  });

  assert.deepEqual(result.factors, []);
});

test('too little history is not enough to call a value an outlier', () => {
  const contract = { ...baseContract(), value: 100000 };

  const result = computeContractRisk({
    contract, asOf: AS_OF, clauseTexts: allStandardClauseTexts(), historicalValues: [9000],
  });

  assert.deepEqual(result.factors, []);
});

test('no historical values at all means no outlier factor, not a crash', () => {
  const contract = { ...baseContract(), value: 100000 };

  const result = computeContractRisk({ contract, asOf: AS_OF, clauseTexts: allStandardClauseTexts(), historicalValues: [] });

  assert.deepEqual(result.factors, []);
});

test('a contract with no value is never scored as a value outlier', () => {
  const contract = { ...baseContract(), value: null };

  const result = computeContractRisk({
    contract, asOf: AS_OF, clauseTexts: allStandardClauseTexts(), historicalValues: [9000, 10000, 11000],
  });

  assert.deepEqual(result.factors, []);
});

test('score is capped at 100 even when every factor fires at once', () => {
  // Arrange: stack every possible factor
  const contract = {
    value: 100000,
    auto_renew: true,
    notice_days: 5,
    start_date: '2025-01-01',
    end_date: '2026-12-01',
    status: 'active',
  };

  // Act
  const result = computeContractRisk({
    contract,
    asOf: AS_OF,
    clauseTexts: [],
    overdueObligationCount: 20,
    historicalValues: [9000, 10000, 11000],
  });

  // Assert
  assert.equal(result.score, 100);
  assert.equal(result.level, 'critical');
});

test('score thresholds map to the documented levels', () => {
  const contract = { ...baseContract(), auto_renew: false, end_date: null };

  // 0 points: every standard clause present, nothing else wrong.
  const low = computeContractRisk({ contract, asOf: AS_OF, clauseTexts: allStandardClauseTexts() });
  assert.equal(low.score, 0);
  assert.equal(low.level, 'low');

  // 24 points: two missing clause types (liability 12 + indemnification 12), nothing else.
  const medium = computeContractRisk({
    contract, asOf: AS_OF, clauseTexts: ['Termination', 'Confidentiality'],
  });
  assert.equal(medium.score, 24);
  assert.equal(medium.level, 'medium');

  // 55 points: every standard clause missing (40) plus a short notice window on an auto-renewer (15).
  const high = computeContractRisk({
    contract: { ...contract, auto_renew: true, notice_days: 5 }, asOf: AS_OF, clauseTexts: [],
  });
  assert.equal(high.score, 55);
  assert.equal(high.level, 'high');

  // Over 70 points: every missing-clause factor plus overdue obligations capped at 30.
  const critical = computeContractRisk({
    contract, asOf: AS_OF, clauseTexts: [], overdueObligationCount: 10,
  });
  assert.equal(critical.score, 70);
  assert.equal(critical.level, 'critical');
});

test('throws when contract is missing', () => {
  assert.throws(() => computeContractRisk({}), /contract is required/);
});
