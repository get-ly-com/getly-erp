// Risk snapshot row (narrow, honest first step toward "Risk forecasting", gap register
// MEDIUM priority). Pure function -- the route layer (./risk-snapshot.js) owns the DB upsert
// into grc.risk_snapshots (migration 6432_risk_snapshots.sql).
//
// Checked live before writing this: no table anywhere under grc keeps a history of a risk's
// score over time -- only the current value. A real forecast needs a trend, and a trend needs
// at least two points over time, so this cannot honestly be built as a forecast today. What
// this computes instead is ONE row of today's aggregate metrics for a tenant, meant to be
// stored once a day/week going forward (never backfilled -- there is nothing honest to
// backfill from). Once a few weeks of these accumulate, a real trend line becomes possible;
// until then, /risk-trend (risk-snapshot.js) just returns whatever rows exist, however few,
// with no fabricated extrapolation.

function buildSnapshotRow(risks = [], snapshotDate) {
  const open = risks.filter((r) => r.status === 'open');
  const scoreSum = open.reduce((sum, r) => sum + (r.residual_score || 0), 0);

  return {
    snapshot_date: snapshotDate,
    open_count: open.length,
    high_count: open.filter((r) => (r.residual_score || 0) >= 10 && (r.residual_score || 0) < 15).length,
    critical_count: open.filter((r) => (r.residual_score || 0) >= 15).length,
    outside_appetite_count: open.filter((r) => r.appetite === 'outside').length,
    avg_residual_score: open.length ? Math.round((scoreSum / open.length) * 100) / 100 : 0
  };
}

module.exports = { buildSnapshotRow };
