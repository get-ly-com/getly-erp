// Pure aggregation for the data-sync analytics dashboard (gap register category 52, "Sync analytics
// dashboard"). Three independent sync mechanisms already exist in this codebase and this module rolls
// each of them up the same way -- success/failure counts, last run, records synced, error rate --
// without assuming they share a schema:
//   - planning.sync_jobs / planning.sync_runs: the generic configurable-sync framework (migration
//     predates this one; ticked every 5 minutes by the "data-sync-tick" cron job, but no tenant has
//     configured a sync job yet, so this will be empty until one exists).
//   - accounting.bank_feeds: one row per connected bank feed connection, carrying only its last
//     sync outcome (no per-run history table).
//   - accounting.fx_feed_log: one row per FX-rate-feed run, a real run-history log.
// No writes happen here and no existing sync code is touched -- this only reads what already exists.

const DONE_STATUSES = ['done', 'ok'];
const FAILED_STATUSES = ['failed'];
const PARTIAL_STATUSES = ['partial'];
const PENDING_STATUSES = ['queued', 'running'];

const toIso = (value) => (value ? new Date(value).toISOString() : null);

const errorRate = (failed, countedTotal) => (countedTotal > 0 ? round4(failed / countedTotal) : null);

const round4 = (n) => Math.round(n * 10000) / 10000;

// Runs/log rows outside the window don't count toward the rollup, but still count for "last run" --
// a sync that failed a year ago and never ran again should still show that as its last run.
const withinWindow = (rows, atField, sinceIso) => rows.filter((r) => r[atField] && r[atField] >= sinceIso);

const latestBy = (rows, atField) => rows.reduce((latest, row) => (
  !latest || (row[atField] && row[atField] > latest[atField]) ? row : latest
), null);

function rollupRuns(runs, { atField, doneValues, failedValues, partialValues, pendingValues }) {
  const counted = runs.filter((r) => !pendingValues.includes(r.status));
  const done = counted.filter((r) => doneValues.includes(r.status)).length;
  const partial = counted.filter((r) => partialValues.includes(r.status)).length;
  const failed = counted.filter((r) => failedValues.includes(r.status)).length;
  const pending = runs.length - counted.length;
  return {
    total: runs.length,
    done,
    partial,
    failed,
    pending,
    error_rate: errorRate(failed, counted.length),
    last_run_at: toIso((latestBy(runs, atField) || {})[atField]),
  };
}

function buildJobsSection(jobs, runs, windowStartIso) {
  const jobRows = (jobs || []).map((job) => {
    const jobRuns = (runs || []).filter((r) => r.job_id === job.id);
    const windowRuns = withinWindow(jobRuns, 'queued_at', windowStartIso);
    const lastRun = latestBy(jobRuns, 'queued_at');
    return {
      id: job.id,
      name: job.name,
      connector: job.connector,
      entity: job.entity,
      direction: job.direction,
      active: Boolean(job.active),
      last_run: lastRun ? {
        status: lastRun.status,
        trigger: lastRun.trigger,
        queued_at: toIso(lastRun.queued_at),
        started_at: toIso(lastRun.started_at),
        finished_at: toIso(lastRun.finished_at),
        records_synced: (lastRun.written || 0) + (lastRun.skipped || 0),
        failed: lastRun.failed || 0,
        message: lastRun.message || null,
      } : null,
      window: rollupRuns(windowRuns, {
        atField: 'queued_at', doneValues: DONE_STATUSES, failedValues: FAILED_STATUSES,
        partialValues: PARTIAL_STATUSES, pendingValues: PENDING_STATUSES,
      }),
    };
  });

  const allWindowRuns = withinWindow(runs || [], 'queued_at', windowStartIso);
  const totals = rollupRuns(allWindowRuns, {
    atField: 'queued_at', doneValues: DONE_STATUSES, failedValues: FAILED_STATUSES,
    partialValues: PARTIAL_STATUSES, pendingValues: PENDING_STATUSES,
  });
  totals.last_run_at = toIso((latestBy(runs || [], 'queued_at') || {}).queued_at);
  totals.records_synced = allWindowRuns.reduce((sum, r) => sum + (r.written || 0) + (r.skipped || 0), 0);

  return { jobs: jobRows, totals };
}

function buildBankFeedsSection(bankFeeds) {
  const rows = (bankFeeds || []).map((f) => ({
    id: f.id,
    provider: f.provider,
    bank_name: f.bank_name,
    account_name: f.account_name,
    status: f.status,
    last_sync_at: toIso(f.last_sync_at),
    synced_through: f.synced_through || null,
    last_error: f.last_error || null,
  }));
  const connections = rows.length;
  const connected = rows.filter((f) => f.status === 'connected').length;
  const needsReconnect = rows.filter((f) => f.status === 'reconnect').length;
  return {
    connections: rows,
    totals: {
      connections,
      connected,
      needs_reconnect: needsReconnect,
      error_rate: errorRate(needsReconnect, connections),
    },
  };
}

function buildFxFeedSection(fxFeedLog, windowStartIso) {
  const windowRows = withinWindow(fxFeedLog || [], 'run_at', windowStartIso);
  const counted = windowRows.filter((r) => r.status !== 'skipped');
  const ok = counted.filter((r) => r.status === 'ok').length;
  const partial = counted.filter((r) => r.status === 'partial').length;
  const failed = counted.filter((r) => r.status === 'failed').length;
  const lastRun = latestBy(fxFeedLog || [], 'run_at');
  return {
    last_run: lastRun ? {
      status: lastRun.status,
      trigger_kind: lastRun.trigger_kind,
      run_at: toIso(lastRun.run_at),
      saved: lastRun.saved || 0,
      message: lastRun.message || null,
    } : null,
    window: {
      total: windowRows.length,
      ok,
      partial,
      failed,
      skipped: windowRows.length - counted.length,
      error_rate: errorRate(failed, counted.length),
      records_synced: windowRows.reduce((sum, r) => sum + (r.saved || 0), 0),
    },
  };
}

// windowDays controls how far back the rolling counts look; "last run" always looks at everything
// given to it, since a sync that hasn't run inside the window should still show its last outcome.
function buildSyncDashboard({
  jobs = [], runs = [], bankFeeds = [], fxFeedLog = [], windowDays = 30, now = new Date(),
}) {
  const windowStartIso = new Date(now.getTime() - windowDays * 86400000).toISOString();
  return {
    generated_at: now.toISOString(),
    window_days: windowDays,
    generic_sync: buildJobsSection(jobs, runs, windowStartIso),
    bank_feeds: buildBankFeedsSection(bankFeeds),
    fx_feed: buildFxFeedSection(fxFeedLog, windowStartIso),
  };
}

module.exports = { buildSyncDashboard };
