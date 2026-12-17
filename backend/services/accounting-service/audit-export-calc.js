// Pure helpers for the audit-log CSV export and time-series breakdown (gap register category 58:
// "Log visualization dashboards" and "Log export automation"). No database access here -- see
// audit-export.js for the route that loads rows from accounting.audit_log and calls these.

const DATE = /^\d{4}-\d{2}-\d{2}$/;
const BUCKETS = ['day', 'week', 'month'];

// A CSV export is for a dated period, not the whole history; a time-series chart can cover more
// ground since it only carries counts back to the caller, not every row's full detail.
const MAX_EXPORT_ROWS = 10000;
const MAX_EXPORT_DAYS = 92;
const MAX_TIMESERIES_DAYS = 366;

class AuditExportError extends Error {
  constructor(message, status = 400) {
    super(message);
    this.status = status;
  }
}

function daysBetween(from, to) {
  return Math.round((new Date(`${to}T00:00:00Z`) - new Date(`${from}T00:00:00Z`)) / 86400000);
}

function dateRange(query, { maxDays }) {
  const from = String((query && query.from) || '');
  const to = String((query && query.to) || '');
  if (!DATE.test(from) || !DATE.test(to)) throw new AuditExportError('Give a from and to date (YYYY-MM-DD)');
  if (from > to) throw new AuditExportError('The from date must not be after the to date');
  if (daysBetween(from, to) > maxDays) throw new AuditExportError(`Choose a range of ${maxDays} days or less`);
  return { from, to };
}

const CSV_COLUMNS = ['id', 'created_at', 'action', 'schema_name', 'table_name', 'row_id', 'label', 'user_email', 'changes'];

function csvField(value) {
  if (value === null || value === undefined) return '';
  const text = typeof value === 'object' ? JSON.stringify(value) : String(value);
  if (/["\n\r,]/.test(text)) return `"${text.replace(/"/g, '""')}"`;
  return text;
}

function rowsToCsv(rows, columns = CSV_COLUMNS) {
  const header = columns.join(',');
  const lines = rows.map((row) => columns.map((column) => csvField(row[column])).join(','));
  return [header, ...lines].join('\r\n') + '\r\n';
}

function assertExportSize(rows, limit = MAX_EXPORT_ROWS) {
  if (rows.length >= limit) {
    throw new AuditExportError(`That range has ${limit} rows or more -- choose a narrower date range`);
  }
}

// Bucket key for a row's created_at, for day/week/month grouping. Returns null for a bad date
// so a malformed row is dropped from the series instead of breaking the whole chart.
function bucketKey(createdAt, bucket) {
  const date = new Date(createdAt);
  if (Number.isNaN(date.getTime())) return null;
  if (bucket === 'month') return date.toISOString().slice(0, 7);
  if (bucket === 'week') {
    const dayIndex = (date.getUTCDay() + 6) % 7; // Monday = 0
    const monday = new Date(Date.UTC(date.getUTCFullYear(), date.getUTCMonth(), date.getUTCDate() - dayIndex));
    return monday.toISOString().slice(0, 10);
  }
  return date.toISOString().slice(0, 10);
}

function timeseries(rows, { bucket = 'day' } = {}) {
  if (!BUCKETS.includes(bucket)) throw new AuditExportError('bucket must be day, week or month');
  const buckets = new Map();
  for (const row of rows) {
    const key = bucketKey(row.created_at, bucket);
    if (!key) continue;
    if (!buckets.has(key)) buckets.set(key, { bucket: key, total: 0, by_action: {} });
    const entry = buckets.get(key);
    entry.total += 1;
    const action = row.action || 'unknown';
    entry.by_action[action] = (entry.by_action[action] || 0) + 1;
  }
  return [...buckets.values()].sort((a, b) => (a.bucket < b.bucket ? -1 : a.bucket > b.bucket ? 1 : 0));
}

module.exports = {
  AuditExportError,
  MAX_EXPORT_ROWS,
  MAX_EXPORT_DAYS,
  MAX_TIMESERIES_DAYS,
  dateRange,
  CSV_COLUMNS,
  csvField,
  rowsToCsv,
  assertExportSize,
  bucketKey,
  timeseries,
};
