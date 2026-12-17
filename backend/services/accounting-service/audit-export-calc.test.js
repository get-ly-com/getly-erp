// Tests for the audit-log export + time-series helpers (pure functions, no database).
const test = require('node:test');
const assert = require('node:assert/strict');
const {
  AuditExportError,
  MAX_EXPORT_ROWS,
  MAX_EXPORT_DAYS,
  dateRange,
  csvField,
  rowsToCsv,
  assertExportSize,
  bucketKey,
  timeseries,
} = require('./audit-export-calc');

// ---- dateRange ----

test('dateRange rejects a missing or malformed from/to', () => {
  assert.throws(() => dateRange({}, { maxDays: 92 }), /from and to date/i);
  assert.throws(() => dateRange({ from: 'not-a-date', to: '2026-12-01' }, { maxDays: 92 }), /from and to date/i);
});

test('dateRange rejects a from date after the to date', () => {
  assert.throws(
    () => dateRange({ from: '2026-12-10', to: '2026-12-01' }, { maxDays: 92 }),
    /must not be after/i
  );
});

test('dateRange rejects a range longer than maxDays', () => {
  assert.throws(
    () => dateRange({ from: '2026-01-01', to: '2026-12-01' }, { maxDays: 92 }),
    /92 days or less/i
  );
});

test('dateRange accepts a valid range within maxDays', () => {
  const result = dateRange({ from: '2026-12-01', to: '2026-12-15' }, { maxDays: MAX_EXPORT_DAYS });
  assert.deepEqual(result, { from: '2026-12-01', to: '2026-12-15' });
});

test('dateRange errors carry a 400 status, matching the service error-handling convention', () => {
  try {
    dateRange({}, { maxDays: 92 });
    assert.fail('expected a throw');
  } catch (error) {
    assert.ok(error instanceof AuditExportError);
    assert.equal(error.status, 400);
  }
});

// ---- CSV ----

test('csvField passes plain text through unchanged', () => {
  assert.equal(csvField('insert'), 'insert');
  assert.equal(csvField(null), '');
  assert.equal(csvField(undefined), '');
});

test('csvField quotes a value containing a comma, quote or newline, doubling inner quotes', () => {
  assert.equal(csvField('a,b'), '"a,b"');
  assert.equal(csvField('he said "hi"'), '"he said ""hi"""');
  assert.equal(csvField('line1\nline2'), '"line1\nline2"');
});

test('csvField stringifies an object field (e.g. the jsonb changes column)', () => {
  assert.equal(csvField({ a: 1 }), '"{""a"":1}"');
});

test('rowsToCsv writes a header row and one line per row, comma-joined, CRLF-terminated', () => {
  const csv = rowsToCsv(
    [{ id: '1', action: 'insert' }, { id: '2', action: 'update, bulk' }],
    ['id', 'action']
  );
  const lines = csv.split('\r\n');
  assert.equal(lines[0], 'id,action');
  assert.equal(lines[1], '1,insert');
  assert.equal(lines[2], '2,"update, bulk"');
  assert.equal(lines[3], ''); // trailing CRLF
});

test('rowsToCsv on an empty list is just the header', () => {
  const csv = rowsToCsv([], ['id', 'action']);
  assert.equal(csv, 'id,action\r\n');
});

// ---- export size cap ----

test('assertExportSize throws once rows reach the limit, not before', () => {
  assert.doesNotThrow(() => assertExportSize(new Array(MAX_EXPORT_ROWS - 1), MAX_EXPORT_ROWS));
  assert.throws(() => assertExportSize(new Array(MAX_EXPORT_ROWS), MAX_EXPORT_ROWS), /narrower date range/i);
});

// ---- bucketing ----

test('bucketKey returns the date for day, the ISO week Monday for week, and YYYY-MM for month', () => {
  assert.equal(bucketKey('2026-12-17T10:30:00Z', 'day'), '2026-12-17');
  assert.equal(bucketKey('2026-12-17T10:30:00Z', 'month'), '2026-12');
  // 2026-12-17 is a Thursday; ISO week starts Monday 2026-12-14
  assert.equal(bucketKey('2026-12-17T10:30:00Z', 'week'), '2026-12-14');
});

test('bucketKey returns null for an unparseable date', () => {
  assert.equal(bucketKey('not-a-date', 'day'), null);
});

// ---- timeseries ----

test('timeseries groups rows by day and counts actions within each bucket', () => {
  const rows = [
    { created_at: '2026-12-17T01:00:00Z', action: 'insert' },
    { created_at: '2026-12-17T23:00:00Z', action: 'insert' },
    { created_at: '2026-12-17T12:00:00Z', action: 'update' },
    { created_at: '2026-12-16T12:00:00Z', action: 'delete' },
  ];
  const series = timeseries(rows, { bucket: 'day' });
  assert.equal(series.length, 2);
  assert.equal(series[0].bucket, '2026-12-16');
  assert.equal(series[0].total, 1);
  assert.deepEqual(series[0].by_action, { delete: 1 });
  assert.equal(series[1].bucket, '2026-12-17');
  assert.equal(series[1].total, 3);
  assert.deepEqual(series[1].by_action, { insert: 2, update: 1 });
});

test('timeseries treats a missing action as "unknown" and skips unparseable dates', () => {
  const series = timeseries([{ created_at: 'bad', action: 'x' }, { created_at: '2026-12-01T00:00:00Z' }], { bucket: 'day' });
  assert.equal(series.length, 1);
  assert.deepEqual(series[0].by_action, { unknown: 1 });
});

test('timeseries rejects an unknown bucket', () => {
  assert.throws(() => timeseries([], { bucket: 'year' }), /day, week or month/i);
});

test('timeseries defaults to a day bucket and returns rows sorted ascending by bucket', () => {
  const rows = [
    { created_at: '2026-12-02T00:00:00Z', action: 'a' },
    { created_at: '2026-12-01T00:00:00Z', action: 'a' },
  ];
  const series = timeseries(rows);
  assert.deepEqual(series.map((entry) => entry.bucket), ['2026-12-01', '2026-12-02']);
});
