// Audit log analytics and anomaly detection (gap register category 58, "Audit Logs").
// Access is read-only and additive: it only reads accounting.audit_log through three new database
// functions (migration 6396), each of which calls accounting.audit_require, the same "owner or admin
// only" check that already guards the raw GET /audit route above. Accountants and viewers get neither.
//
// The database functions do the GROUP BY; the actual anomaly rules (what counts as a "spike" or
// "off hours") live in ./audit-analytics-calc.js so they stay small, pure and unit-tested with
// node:test - this file only validates input, calls the database, and runs those rules.
const { clampDateRange, dailyVolumeAnomalies, offHoursEvents, DEFAULT_OPTIONS } = require('./audit-analytics-calc');

module.exports = function registerAuditAnalytics(app, { sendError }) {
  const ledger = (req) => req.db.schema('accounting');

  const badRequest = (message) => Object.assign(new Error(message), { status: 400 });

  const rangeFromQuery = (req) => {
    try {
      return clampDateRange(req.query.from || undefined, req.query.to || undefined);
    } catch (error) {
      throw badRequest(error.message);
    }
  };

  // Tenant-wide aggregates: total actions, actions per day, per user and the busiest tables.
  app.get('/audit/activity-summary', async (req, res) => {
    try {
      const { from, to } = rangeFromQuery(req);
      const { data, error } = await ledger(req).rpc('audit_activity_summary', {
        p_tenant: req.tenantId,
        p_from: from,
        p_to: to,
      });
      if (error) throw error;
      res.json(data);
    } catch (error) {
      sendError(res, error);
    }
  });

  // Rule-based anomaly flags. Deterministic thresholds only, no AI/ML - see audit-analytics-calc.js
  // for the exact rules and the honest caveat on how much history they need to mean anything.
  app.get('/audit/anomalies', async (req, res) => {
    try {
      const { from, to } = rangeFromQuery(req);
      const [volumeResult, offHoursResult] = await Promise.all([
        ledger(req).rpc('audit_user_daily_counts', {
          p_tenant: req.tenantId,
          p_from: from,
          p_to: to,
          p_lookback_days: DEFAULT_OPTIONS.lookbackDays,
        }),
        ledger(req).rpc('audit_off_hours_events', {
          p_tenant: req.tenantId,
          p_from: from,
          p_to: to,
        }),
      ]);
      if (volumeResult.error) throw volumeResult.error;
      if (offHoursResult.error) throw offHoursResult.error;

      const dailyCounts = (volumeResult.data || []).map((row) => ({
        userId: row.user_id,
        userEmail: row.user_email,
        day: row.day,
        actionCount: row.action_count,
      }));
      const events = (offHoursResult.data || []).map((row) => ({
        id: row.id,
        userId: row.user_id,
        userEmail: row.user_email,
        tableName: row.table_name,
        action: row.action,
        createdAt: row.created_at,
      }));

      // Only report volume-spike days that fall within the requested range; the extra trailing
      // history fetched above exists purely to give those in-range days a baseline.
      const volumeSpikes = dailyVolumeAnomalies(dailyCounts).filter((finding) => finding.day >= from && finding.day <= to);
      const offHours = offHoursEvents(events);

      res.json({
        from,
        to,
        rules: {
          volume_spike: `A user's daily action count is at least ${DEFAULT_OPTIONS.multiplier}x their own trailing ${DEFAULT_OPTIONS.lookbackDays}-day average, with at least ${DEFAULT_OPTIONS.minBaselineDays} active days of history and at least ${DEFAULT_OPTIONS.minDayActions} actions that day.`,
          off_hours: `An action logged before ${String(DEFAULT_OPTIONS.startHour).padStart(2, '0')}:00 or at/after ${String(DEFAULT_OPTIONS.endHour).padStart(2, '0')}:00 UTC. Tenants have no stored timezone, so this is UTC clock time, not local business hours.`,
        },
        volume_spikes: volumeSpikes,
        off_hours: offHours,
      });
    } catch (error) {
      sendError(res, error);
    }
  });
};
