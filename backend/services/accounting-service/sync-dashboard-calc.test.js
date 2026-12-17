const test = require('node:test');
const assert = require('node:assert/strict');
const { buildSyncDashboard } = require('./sync-dashboard-calc');

const NOW = new Date('2026-12-17T12:00:00Z');
const JOB_A = '11111111-1111-1111-1111-111111111111';
const JOB_B = '22222222-2222-2222-2222-222222222222';

test('an empty tenant gets an empty-but-shaped dashboard, not an error', () => {
  const dashboard = buildSyncDashboard({ now: NOW });
  assert.equal(dashboard.generic_sync.jobs.length, 0);
  assert.equal(dashboard.generic_sync.totals.total, 0);
  assert.equal(dashboard.generic_sync.totals.error_rate, null);
  assert.equal(dashboard.bank_feeds.connections.length, 0);
  assert.equal(dashboard.fx_feed.last_run, null);
  assert.equal(dashboard.fx_feed.window.error_rate, null);
});

test('rolls up a job\'s runs inside the window into done/partial/failed counts and an error rate', () => {
  const jobs = [{ id: JOB_A, name: 'Orders -> CRM', connector: 'shopify', entity: 'orders', direction: 'in', active: true }];
  const runs = [
    { job_id: JOB_A, status: 'done', queued_at: '2026-12-16T00:00:00Z', written: 10, skipped: 2, failed: 0 },
    { job_id: JOB_A, status: 'failed', queued_at: '2026-12-15T00:00:00Z', written: 0, skipped: 0, failed: 3, message: 'timeout' },
    { job_id: JOB_A, status: 'partial', queued_at: '2026-12-14T00:00:00Z', written: 5, skipped: 1, failed: 1 },
  ];
  const dashboard = buildSyncDashboard({ jobs, runs, now: NOW });
  const job = dashboard.generic_sync.jobs[0];
  assert.equal(job.window.total, 3);
  assert.equal(job.window.done, 1);
  assert.equal(job.window.partial, 1);
  assert.equal(job.window.failed, 1);
  // 1 failed out of 3 counted (none pending) = 0.3333
  assert.equal(job.window.error_rate, 0.3333);
  assert.equal(job.last_run.status, 'done');
  assert.equal(job.last_run.records_synced, 12);
});

test('a run outside the window still counts as the last run', () => {
  const jobs = [{ id: JOB_A, name: 'Stale sync', connector: 'x', entity: 'y', direction: 'in', active: false }];
  const runs = [
    { job_id: JOB_A, status: 'failed', queued_at: '2025-01-01T00:00:00Z', written: 0, skipped: 0, failed: 1 },
  ];
  const dashboard = buildSyncDashboard({ jobs, runs, windowDays: 30, now: NOW });
  const job = dashboard.generic_sync.jobs[0];
  assert.equal(job.window.total, 0, 'the old run falls outside the 30-day window');
  assert.equal(job.last_run.status, 'failed', 'but it is still reported as the last run');
});

test('queued and running runs are pending, not counted toward the error rate', () => {
  const jobs = [{ id: JOB_A, name: 'In flight', connector: 'x', entity: 'y', direction: 'out', active: true }];
  const runs = [
    { job_id: JOB_A, status: 'queued', queued_at: '2026-12-17T00:00:00Z' },
    { job_id: JOB_A, status: 'running', queued_at: '2026-12-16T23:00:00Z' },
  ];
  const dashboard = buildSyncDashboard({ jobs, runs, now: NOW });
  const job = dashboard.generic_sync.jobs[0];
  assert.equal(job.window.pending, 2);
  assert.equal(job.window.error_rate, null, 'nothing counted yet, so no rate to show');
});

test('keeps two jobs\' runs separate from each other', () => {
  const jobs = [
    { id: JOB_A, name: 'A', connector: 'a', entity: 'a', direction: 'in', active: true },
    { id: JOB_B, name: 'B', connector: 'b', entity: 'b', direction: 'in', active: true },
  ];
  const runs = [
    { job_id: JOB_A, status: 'done', queued_at: '2026-12-16T00:00:00Z', written: 1, skipped: 0, failed: 0 },
    { job_id: JOB_B, status: 'failed', queued_at: '2026-12-16T00:00:00Z', written: 0, skipped: 0, failed: 1 },
  ];
  const dashboard = buildSyncDashboard({ jobs, runs, now: NOW });
  const [a, b] = dashboard.generic_sync.jobs;
  assert.equal(a.window.done, 1);
  assert.equal(a.window.failed, 0);
  assert.equal(b.window.done, 0);
  assert.equal(b.window.failed, 1);
  assert.equal(dashboard.generic_sync.totals.total, 2);
  assert.equal(dashboard.generic_sync.totals.failed, 1);
});

test('bank feed connections are reported by status, with an error rate over connections needing reconnect', () => {
  const bankFeeds = [
    { id: '1', provider: 'lean', bank_name: 'Emirates NBD', account_name: 'Main', status: 'connected', last_sync_at: '2026-12-17T00:00:00Z', synced_through: '2026-12-16' },
    { id: '2', provider: 'lean', bank_name: 'ADCB', account_name: 'Payroll', status: 'reconnect', last_sync_at: '2026-12-10T00:00:00Z', last_error: 'Token expired' },
  ];
  const dashboard = buildSyncDashboard({ bankFeeds, now: NOW });
  assert.equal(dashboard.bank_feeds.totals.connections, 2);
  assert.equal(dashboard.bank_feeds.totals.connected, 1);
  assert.equal(dashboard.bank_feeds.totals.needs_reconnect, 1);
  assert.equal(dashboard.bank_feeds.totals.error_rate, 0.5);
  assert.equal(dashboard.bank_feeds.connections[1].last_error, 'Token expired');
});

test('the fx feed rolls up ok/partial/failed runs in the window and excludes skipped ones from the error rate', () => {
  const fxFeedLog = [
    { status: 'ok', trigger_kind: 'scheduled', run_at: '2026-12-16T15:20:00Z', saved: 8 },
    { status: 'failed', trigger_kind: 'scheduled', run_at: '2026-12-15T15:20:00Z', saved: 0, message: 'ECB file had no rates' },
    { status: 'skipped', trigger_kind: 'scheduled', run_at: '2026-12-14T15:20:00Z', saved: 0 },
  ];
  const dashboard = buildSyncDashboard({ fxFeedLog, now: NOW });
  assert.equal(dashboard.fx_feed.window.total, 3);
  assert.equal(dashboard.fx_feed.window.ok, 1);
  assert.equal(dashboard.fx_feed.window.failed, 1);
  assert.equal(dashboard.fx_feed.window.skipped, 1);
  // 1 failed out of 2 counted (ok + failed, skipped excluded) = 0.5
  assert.equal(dashboard.fx_feed.window.error_rate, 0.5);
  assert.equal(dashboard.fx_feed.last_run.status, 'ok', 'most recent run, not the worst one');
  assert.equal(dashboard.fx_feed.window.records_synced, 8);
});

test('a custom window_days is echoed back and respected', () => {
  const fxFeedLog = [{ status: 'ok', trigger_kind: 'manual', run_at: '2026-11-01T00:00:00Z', saved: 3 }];
  const dashboard = buildSyncDashboard({ fxFeedLog, windowDays: 90, now: NOW });
  assert.equal(dashboard.window_days, 90);
  assert.equal(dashboard.fx_feed.window.total, 1, 'inside a 90-day window');
});
