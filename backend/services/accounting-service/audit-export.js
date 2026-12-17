// Audit log export + time-series breakdown (gap register category 58: "Log visualization
// dashboards" and "Log export automation"). Reads the same accounting.audit_log table as the
// existing GET /audit (server.js) -- same tenant scoping, and relies on the same RLS that route
// already relies on (owners/admins always see it; others per accounting.audit_privacy). Pure
// reads: no new table, no migration.
//
// A parallel gap-fill agent is building aggregation dashboards + anomaly detection over this same
// table. This file deliberately stays narrow: a CSV/JSON export of a date-range slice, and a
// simple day/week/month count breakdown for a first chart. If that other work lands first and
// already covers the breakdown, drop this file's /audit/timeseries route and keep /audit/export.

const { MAX_EXPORT_ROWS, MAX_EXPORT_DAYS, MAX_TIMESERIES_DAYS, dateRange, rowsToCsv, assertExportSize, timeseries } = require('./audit-export-calc');

module.exports = function registerAuditExport(app, { ledger, sendError }) {
  const auditLog = (req) => ledger(req).from('audit_log');

  const loadRows = async (req, { from, to }) => {
    const { data, error } = await auditLog(req)
      .select('*')
      .eq('tenant_id', req.tenantId)
      .gte('created_at', `${from}T00:00:00`)
      .lte('created_at', `${to}T23:59:59.999`)
      .order('created_at', { ascending: false })
      .limit(MAX_EXPORT_ROWS);
    if (error) throw error;
    return data || [];
  };

  // A date-range slice of the audit log, as CSV (default, for an auditor or a spreadsheet) or
  // JSON (?format=json). Capped at MAX_EXPORT_ROWS and MAX_EXPORT_DAYS -- narrow the range if
  // either is hit, rather than risk an unbounded export.
  app.get('/audit/export', async (req, res) => {
    try {
      const range = dateRange(req.query, { maxDays: MAX_EXPORT_DAYS });
      const rows = await loadRows(req, range);
      assertExportSize(rows);

      if (String(req.query.format || 'csv').toLowerCase() === 'json') {
        res.json(rows);
        return;
      }

      res.setHeader('Content-Type', 'text/csv; charset=utf-8');
      res.setHeader('Content-Disposition', `attachment; filename="audit-log-${range.from}-to-${range.to}.csv"`);
      res.send(rowsToCsv(rows));
    } catch (error) {
      sendError(res, error);
    }
  });

  // Counts over time for a simple visualization: total events and a per-action breakdown, bucketed
  // by day (default), week or month. Built from the same rows as /audit/export, aggregated here
  // in JS rather than in SQL since the row count is already capped for the export route.
  app.get('/audit/timeseries', async (req, res) => {
    try {
      const range = dateRange(req.query, { maxDays: MAX_TIMESERIES_DAYS });
      const bucket = String(req.query.bucket || 'day');
      const rows = await loadRows(req, range);
      assertExportSize(rows);
      res.json({ from: range.from, to: range.to, bucket, series: timeseries(rows, { bucket }) });
    } catch (error) {
      sendError(res, error);
    }
  });
};
