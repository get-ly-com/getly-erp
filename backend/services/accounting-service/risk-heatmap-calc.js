// Risk heat map (Risk Management gap register, MEDIUM priority).
//
// There is no new calc here, by design: grc.risks already stores inherent_likelihood,
// inherent_impact, residual_likelihood, residual_impact (all 1-5, CHECK-constrained) plus
// generated inherent_score/residual_score columns (likelihood * impact), and grc.risk_band
// already turns a score into low/medium/high/critical. The grc.risk_register(p_tenant) RPC
// already returns every risk with those fields computed. What was missing was a view that
// buckets the register into the classic 5x5 likelihood x impact grid -- that bucketing is
// what this file does, in pure JS, from the RPC's own JSON. No new table, no new column, no
// new database function: a read-only aggregation over data the database already serves.
//
// This file only holds client-side input validation and the pure bucketing function, so it
// can be unit tested without a live database connection.

class RiskHeatmapError extends Error {
  constructor(message, status = 400) {
    super(message);
    this.status = status;
  }
}

const BASES = ['inherent', 'residual'];
const STATUSES = ['open', 'closed', 'all'];

function validateQuery(query = {}) {
  const basis = query.basis || 'residual';
  const status = query.status || 'open';
  if (!BASES.includes(basis)) throw new RiskHeatmapError('Choose inherent or residual');
  if (!STATUSES.includes(status)) throw new RiskHeatmapError('Choose open, closed or all');
  return { basis, status };
}

// Mirrors grc.risk_band(score) -- pure, deterministic, no I/O.
function riskBand(score) {
  if (score >= 15) return 'critical';
  if (score >= 10) return 'high';
  if (score >= 5) return 'medium';
  return 'low';
}

// Buckets a list of risks (as returned by grc.risk_register's "risks" array) into a 5x5
// likelihood x impact grid for the chosen basis (inherent or residual), with a count and the
// list of risks plotted in each cell, colour-banded by severity score.
function buildHeatmap(risks = [], options = {}) {
  const { basis, status } = validateQuery(options);
  const likelihoodKey = `${basis}_likelihood`;
  const impactKey = `${basis}_impact`;
  const scoreKey = `${basis}_score`;

  const filtered = status === 'all' ? risks : risks.filter((r) => r.status === status);

  const cells = [];
  for (let likelihood = 5; likelihood >= 1; likelihood -= 1) {
    for (let impact = 1; impact <= 5; impact += 1) {
      const score = likelihood * impact;
      cells.push({ likelihood, impact, score, band: riskBand(score), risks: [] });
    }
  }
  const byCell = new Map(cells.map((cell) => [`${cell.likelihood}:${cell.impact}`, cell]));

  const unplotted = [];
  for (const risk of filtered) {
    const likelihood = risk[likelihoodKey];
    const impact = risk[impactKey];
    const inRange = Number.isInteger(likelihood) && Number.isInteger(impact)
      && likelihood >= 1 && likelihood <= 5 && impact >= 1 && impact <= 5;
    if (!inRange) {
      unplotted.push({ id: risk.id, ref: risk.ref, title: risk.title });
      continue;
    }
    byCell.get(`${likelihood}:${impact}`).risks.push({
      id: risk.id,
      ref: risk.ref,
      title: risk.title,
      category: risk.category,
      score: risk[scoreKey]
    });
  }

  for (const cell of cells) cell.count = cell.risks.length;

  const bandCounts = { low: 0, medium: 0, high: 0, critical: 0 };
  for (const cell of cells) bandCounts[cell.band] += cell.count;

  return {
    basis,
    status,
    total: filtered.length,
    plotted: filtered.length - unplotted.length,
    unplotted,
    band_counts: bandCounts,
    cells
  };
}

module.exports = {
  RiskHeatmapError,
  validateQuery,
  riskBand,
  buildHeatmap
};
