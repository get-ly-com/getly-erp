// Sync analytics dashboard route (gap register category 52, "Sync analytics dashboard"): a single
// read-only rollup of how the ERP's external-data-sync mechanisms are performing -- success/failure
// counts, last run, records synced, error rate -- across the generic sync-job framework
// (planning.sync_jobs/sync_runs), bank feed connections (accounting.bank_feeds) and the FX rate feed
// (accounting.fx_feed_log). Aggregation lives in ./sync-dashboard-calc.js; this file only loads rows.
// Read-only: no new tables, no writes, no change to any existing sync process.
const { buildSyncDashboard } = require('./sync-dashboard-calc');

const DEFAULT_WINDOW_DAYS = 30;
const MAX_WINDOW_DAYS = 365;

module.exports = function registerSyncDashboard(app, { sendError }) {
  const planning = (req) => req.db.schema('planning');
  const accounting = (req) => req.db.schema('accounting');

  const badRequest = (message) => Object.assign(new Error(message), { status: 400 });

  const resolveWindowDays = (req) => {
    const raw = req.query && req.query.window_days;
    if (raw === undefined) return DEFAULT_WINDOW_DAYS;
    const n = Number(raw);
    if (!Number.isInteger(n) || n < 1 || n > MAX_WINDOW_DAYS) {
      throw badRequest(`window_days must be a whole number between 1 and ${MAX_WINDOW_DAYS}`);
    }
    return n;
  };

  app.get('/sync/dashboard', async (req, res) => {
    try {
      const windowDays = resolveWindowDays(req);
      const since = new Date(Date.now() - windowDays * 86400000).toISOString();

      const [jobsResult, runsResult, bankFeedsResult, fxFeedLogResult] = await Promise.all([
        planning(req).from('sync_jobs')
          .select('id, name, connector, entity, direction, active')
          .eq('tenant_id', req.tenantId),
        planning(req).from('sync_runs')
          .select('job_id, status, trigger, read_count, written, skipped, failed, conflicts, message, queued_at, started_at, finished_at')
          .eq('tenant_id', req.tenantId)
          .order('queued_at', { ascending: false })
          .limit(2000),
        accounting(req).from('bank_feeds')
          .select('id, provider, bank_name, account_name, status, last_sync_at, synced_through, last_error')
          .eq('tenant_id', req.tenantId),
        accounting(req).from('fx_feed_log')
          .select('status, trigger_kind, run_at, saved, message')
          .eq('tenant_id', req.tenantId)
          .gte('run_at', since)
          .order('run_at', { ascending: false })
          .limit(2000),
      ]);
      if (jobsResult.error) throw jobsResult.error;
      if (runsResult.error) throw runsResult.error;
      if (bankFeedsResult.error) throw bankFeedsResult.error;
      if (fxFeedLogResult.error) throw fxFeedLogResult.error;

      const dashboard = buildSyncDashboard({
        jobs: jobsResult.data || [],
        runs: runsResult.data || [],
        bankFeeds: bankFeedsResult.data || [],
        fxFeedLog: fxFeedLogResult.data || [],
        windowDays,
      });
      res.json(dashboard);
    } catch (error) {
      sendError(res, error);
    }
  });
};
