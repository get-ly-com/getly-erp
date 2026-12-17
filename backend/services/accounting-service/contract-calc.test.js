const { test } = require('node:test');
const assert = require('node:assert/strict');
const {
  deriveContractStatus,
  validateContract,
  obligationWindow,
  resolveContractClauses,
  validateClause,
  parseWindowDays,
  parseAsOf,
  withDateStatus,
  nextClausePosition,
  validateStatusAction,
  validateDecideNote,
} = require('./contract-calc');

const AS_OF = '2026-12-15';

test('contract with a start date after today is upcoming', () => {
  // Arrange
  const contract = { start_date: '2027-01-01', end_date: '2027-12-31' };

  // Act
  const status = deriveContractStatus(contract, AS_OF);

  // Assert
  assert.equal(status, 'upcoming');
});

test('contract whose end date has passed is expired', () => {
  const contract = { start_date: '2025-01-01', end_date: '2026-12-14' };

  assert.equal(deriveContractStatus(contract, AS_OF), 'expired');
});

test('contract ending today is expiring, not expired', () => {
  const contract = { start_date: '2025-01-01', end_date: AS_OF };

  assert.equal(deriveContractStatus(contract, AS_OF), 'expiring');
});

test('contract ending within the alert window is expiring', () => {
  const contract = { start_date: '2025-01-01', end_date: '2027-01-14' };

  assert.equal(deriveContractStatus(contract, AS_OF, { alertDays: 30 }), 'expiring');
});

test('contract ending beyond the alert window is active', () => {
  const contract = { start_date: '2025-01-01', end_date: '2027-06-30' };

  assert.equal(deriveContractStatus(contract, AS_OF), 'active');
});

test('contract with no end date is active', () => {
  const contract = { start_date: '2025-01-01', end_date: null };

  assert.equal(deriveContractStatus(contract, AS_OF), 'active');
});

test('terminated flag overrides the date-derived status', () => {
  const contract = { start_date: '2025-01-01', end_date: '2027-06-30', terminated: true };

  assert.equal(deriveContractStatus(contract, AS_OF), 'terminated');
});

test('derivation rejects an invalid as-of date', () => {
  assert.throws(() => deriveContractStatus({ start_date: '2025-01-01' }, '15/12/2026'), /YYYY-MM-DD/);
});

test('validateContract trims fields and normalises value and currency', () => {
  const input = {
    party: '  Acme Trading LLC ',
    title: ' Supply agreement ',
    start_date: '2026-01-01',
    end_date: '2026-12-31',
    value: '12500.5',
    currency: 'usd',
  };

  const result = validateContract(input);

  assert.deepEqual(result, {
    party: 'Acme Trading LLC',
    title: 'Supply agreement',
    start_date: '2026-01-01',
    end_date: '2026-12-31',
    value: 12500.5,
    currency: 'USD',
    terminated: false,
  });
  assert.notEqual(result, input);
});

test('validateContract rejects a missing party', () => {
  assert.throws(
    () => validateContract({ party: '  ', title: 'NDA', start_date: '2026-01-01' }),
    /party is required/,
  );
});

test('validateContract rejects an end date before the start date', () => {
  assert.throws(
    () => validateContract({ party: 'Acme', title: 'NDA', start_date: '2026-06-01', end_date: '2026-05-31' }),
    /end_date must be on or after start_date/,
  );
});

test('validateContract rejects a negative or non-numeric value', () => {
  assert.throws(() => validateContract({ party: 'Acme', title: 'NDA', value: -1 }), /value must be a non-negative number/);
  assert.throws(() => validateContract({ party: 'Acme', title: 'NDA', value: 'abc' }), /value must be a non-negative number/);
});

test('validateContract allows a null value', () => {
  const result = validateContract({ party: 'Acme', title: 'NDA', value: null });

  assert.equal(result.value, null);
});

test('obligationWindow lists overdue items and items due within the window, soonest first', () => {
  const obligations = [
    { id: 'a', title: 'Renewal notice', due_date: '2026-12-10', status: 'open' },
    { id: 'b', title: 'Quarterly report', due_date: '2027-01-05', status: 'open' },
    { id: 'c', title: 'Insurance certificate', due_date: '2027-03-01', status: 'open' },
    { id: 'd', title: 'Audit pack', due_date: '2026-12-20', status: 'open' },
  ];

  const result = obligationWindow(obligations, AS_OF, 30);

  assert.deepEqual(result.overdue.map((o) => o.id), ['a']);
  assert.equal(result.overdue[0].days_until, -5);
  assert.deepEqual(result.due_within_window.map((o) => o.id), ['d', 'b']);
  assert.equal(result.due_within_window[0].days_until, 5);
});

test('obligationWindow excludes done obligations and those without a due date', () => {
  const obligations = [
    { id: 'a', title: 'Old notice', due_date: '2026-12-01', status: 'done' },
    { id: 'b', title: 'Open with no date', due_date: null, status: 'open' },
    { id: 'c', title: 'Due tomorrow', due_date: '2026-12-16', status: 'open' },
  ];

  const result = obligationWindow(obligations, AS_OF);

  assert.deepEqual(result.overdue, []);
  assert.deepEqual(result.due_within_window.map((o) => o.id), ['c']);
});

test('obligationWindow defaults to a 30 day window', () => {
  const obligations = [
    { id: 'in', title: 'Day 30', due_date: '2027-01-14', status: 'open' },
    { id: 'out', title: 'Day 31', due_date: '2027-01-15', status: 'open' },
  ];

  const result = obligationWindow(obligations, AS_OF);

  assert.deepEqual(result.due_within_window.map((o) => o.id), ['in']);
});

test('obligationWindow does not mutate its input', () => {
  const obligations = [{ id: 'a', title: 'Notice', due_date: '2026-12-10', status: 'open' }];
  const snapshot = JSON.stringify(obligations);

  obligationWindow(obligations, AS_OF);

  assert.equal(JSON.stringify(obligations), snapshot);
});

test('obligationWindow rejects a negative window', () => {
  assert.throws(() => obligationWindow([], AS_OF, -1), /windowDays must be a non-negative integer/);
});

test('validateClause requires a name and category and trims them', () => {
  const clause = validateClause({ name: ' Limitation of liability ', category: ' Liability ', body: 'Text' });

  assert.deepEqual(clause, { name: 'Limitation of liability', category: 'Liability', body: 'Text' });
  assert.throws(() => validateClause({ name: '', category: 'Liability', body: 'x' }), /name is required/);
  assert.throws(() => validateClause({ name: 'Indemnity', category: ' ', body: 'x' }), /category is required/);
});

test('resolveContractClauses returns referenced clauses and reports missing ids', () => {
  const library = [
    { id: 'c1', name: 'Confidentiality', category: 'Legal', body: 'Keep it secret.' },
    { id: 'c2', name: 'Payment terms', category: 'Commercial', body: 'Net 30.' },
  ];
  const contract = { clause_ids: ['c2', 'missing', 'c1'] };

  const result = resolveContractClauses(contract, library);

  assert.deepEqual(result.clauses.map((c) => c.name), ['Payment terms', 'Confidentiality']);
  assert.deepEqual(result.missing_ids, ['missing']);
});

test('resolveContractClauses returns empty results for a contract with no clauses', () => {
  assert.deepEqual(resolveContractClauses({}, []), { clauses: [], missing_ids: [] });
});

test('parseWindowDays defaults to 30 and accepts whole days up to 365', () => {
  assert.equal(parseWindowDays(undefined), 30);
  assert.equal(parseWindowDays(''), 30);
  assert.equal(parseWindowDays('0'), 0);
  assert.equal(parseWindowDays('90'), 90);
  assert.equal(parseWindowDays(365), 365);
});

test('parseWindowDays rejects negatives, fractions, text and values over 365', () => {
  for (const bad of ['-1', '1.5', 'abc', '366', 'Infinity']) {
    assert.throws(() => parseWindowDays(bad), /window_days must be a whole number from 0 to 365/);
  }
});

test('parseAsOf uses the given date or falls back to today', () => {
  assert.equal(parseAsOf('2026-02-28', '2026-12-15'), '2026-02-28');
  assert.equal(parseAsOf(undefined, '2026-12-15'), '2026-12-15');
  assert.throws(() => parseAsOf('2026-02-30', '2026-12-15'), /as_of must be YYYY-MM-DD/);
});

test('withDateStatus adds a date-derived status using each contract alert window', () => {
  // Arrange
  const rows = [
    { id: 'a', status: 'active', start_date: '2025-01-01', end_date: '2027-01-10', alert_days: 30 },
    { id: 'b', status: 'active', start_date: '2025-01-01', end_date: '2027-01-10', alert_days: 7 },
    { id: 'c', status: 'terminated', start_date: '2025-01-01', end_date: '2027-06-30', alert_days: 30 },
    { id: 'd', status: 'draft', start_date: null, end_date: null, alert_days: 30 },
  ];

  // Act
  const result = withDateStatus(rows, AS_OF);

  // Assert
  assert.deepEqual(result.map((r) => r.date_status), ['expiring', 'active', 'terminated', 'active']);
  assert.equal(result[0].status, 'active');
  assert.equal(rows[0].date_status, undefined);
});

test('withDateStatus filters to one date status when asked', () => {
  const rows = [
    { id: 'a', status: 'active', start_date: '2025-01-01', end_date: '2026-12-01', alert_days: 30 },
    { id: 'b', status: 'active', start_date: '2027-01-01', end_date: null, alert_days: 30 },
  ];

  assert.deepEqual(withDateStatus(rows, AS_OF, 'upcoming').map((r) => r.id), ['b']);
});

test('withDateStatus rejects an unknown status filter', () => {
  assert.throws(() => withDateStatus([], AS_OF, 'paused'), /status must be one of/);
});

test('nextClausePosition is one past the highest position, or 1 for none', () => {
  assert.equal(nextClausePosition([]), 1);
  assert.equal(nextClausePosition([{ position: 2 }, { position: 5 }, { position: 3 }]), 6);
});

test('validateStatusAction rejects an unknown action', () => {
  assert.throws(() => validateStatusAction('cancel', {}), /action must be one of/);
});

test('validateStatusAction carries an optional date for signed and terminate', () => {
  assert.deepEqual(validateStatusAction('signed', { date: '2026-12-01' }),
    { action: 'signed', date: '2026-12-01', note: undefined });
  assert.deepEqual(validateStatusAction('terminate', { date: '2026-12-01', note: ' done ' }),
    { action: 'terminate', date: '2026-12-01', note: 'done' });
});

test('validateStatusAction ignores date and note for link_signature and renew', () => {
  assert.deepEqual(validateStatusAction('link_signature', { date: '2026-12-01', note: 'x' }),
    { action: 'link_signature', date: undefined, note: undefined });
  assert.deepEqual(validateStatusAction('renew', {}), { action: 'renew', date: undefined, note: undefined });
});

test('validateStatusAction rejects a malformed date', () => {
  assert.throws(() => validateStatusAction('signed', { date: '12/01/2026' }), /date must be YYYY-MM-DD/);
});

test('validateDecideNote requires a note when rejecting', () => {
  assert.throws(() => validateDecideNote(false, ''), /Say what needs to change/);
  assert.throws(() => validateDecideNote(false, '   '), /Say what needs to change/);
});

test('validateDecideNote allows an empty note when approving', () => {
  assert.equal(validateDecideNote(true, ''), undefined);
  assert.equal(validateDecideNote(true, '  looks good  '), 'looks good');
});

test('validateDecideNote trims a rejection note', () => {
  assert.equal(validateDecideNote(false, '  needs a new price  '), 'needs a new price');
});
