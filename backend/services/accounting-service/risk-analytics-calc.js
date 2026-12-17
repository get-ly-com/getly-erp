// Risk analytics rollup (Risk Management gap register item "Risk analytics AI", MEDIUM
// priority -- built deterministic, no AI/ML, per the brief: cross-cutting rollups over the
// existing risk register).
//
// Checked live before writing this (grc schema, project tgnlwebvbuppafytztym): grc.risks has
// no score-history table anywhere, and no related table (risk_actions, risk_controls,
// risk_kris/risk_kri_readings, risk_appetite) keeps a history of a risk's score over time --
// only the current value. So "analytics" here is an honest point-in-time rollup of the
// register grc.risk_register(p_tenant) already returns (by category, by treatment, by
// appetite status, open/closed, and a severity-band breakdown), NOT a trend. There is
// deliberately no "trend" field: see risk-snapshot-calc.js for the narrow, additive first
// step that makes a real trend possible going forward.
//
// Pure function, no I/O, so it is unit-testable without a database -- same shape as
// risk-heatmap-calc.js's buildHeatmap, operating on the same risks[] grc.risk_register returns.

function riskBand(score) {
  if (score == null) return null;
  if (score >= 15) return 'critical';
  if (score >= 10) return 'high';
  if (score >= 5) return 'medium';
  return 'low';
}

function rollup(risks, key, labelForMissing) {
  const groups = new Map();
  for (const risk of risks) {
    const raw = risk[key];
    const label = raw === null || raw === undefined || raw === '' ? labelForMissing : raw;
    if (!groups.has(label)) groups.set(label, { count: 0, scoreSum: 0 });
    const group = groups.get(label);
    group.count += 1;
    group.scoreSum += risk.residual_score || 0;
  }
  return [...groups.entries()]
    .map(([label, group]) => ({
      [key]: label,
      count: group.count,
      avg_residual_score: group.count ? Math.round((group.scoreSum / group.count) * 100) / 100 : 0
    }))
    .sort((a, b) => b.count - a.count);
}

function buildAnalytics(risks = []) {
  const open = risks.filter((r) => r.status === 'open');
  const closed = risks.filter((r) => r.status !== 'open');

  const bandCounts = { low: 0, medium: 0, high: 0, critical: 0 };
  for (const risk of open) {
    const band = riskBand(risk.residual_score);
    if (band) bandCounts[band] += 1;
  }

  return {
    total: risks.length,
    open: open.length,
    closed: closed.length,
    by_category: rollup(risks, 'category', 'uncategorized'),
    by_treatment: rollup(risks, 'treatment', 'not_set'),
    by_appetite: rollup(risks, 'appetite', 'not_set'),
    band_counts: bandCounts,
    point_in_time: true,
    note: 'Point-in-time rollup of the current register. No score-history table exists '
      + '(checked grc.risks and every related risk table), so this is not a trend -- see '
      + '/risk-trend for the honest, forward-only alternative once snapshots accumulate.'
  };
}

module.exports = { buildAnalytics, riskBand };
