// Risk scenario modeling: pure, deterministic arithmetic over a risk's own residual likelihood/
// impact and a set of saved "what-if" mitigation scenarios for it (grc.risk_scenarios). No AI/ML,
// no database access here -- the route layer (./risk-scenario.js) does the DB reads/writes and
// calls this module to validate input and rank scenarios by cost-effectiveness.
//
// Scoring: likelihood and impact are each 1-5 (same scale/bounds as grc.risks), score = likelihood
// * impact (max 25), same shape as grc.risks.residual_score. risk_reduction = the risk's current
// residual score minus a scenario's score (positive = the mitigation helps). cost_per_point = a
// scenario's estimated_cost divided by its risk_reduction -- "how much it costs to buy one point of
// risk-score reduction" -- only defined when risk_reduction > 0. Scenarios are ranked best-value
// first (lowest cost_per_point; a free scenario with cost_per_point 0 always ranks first); any
// scenario that does not reduce the risk (risk_reduction <= 0) gets rank: null and is listed last,
// in no particular further order among themselves.

const MIN_SCALE = 1;
const MAX_SCALE = 5;
const MAX_NAME_LENGTH = 200;
const MAX_DESCRIPTION_LENGTH = 2000;
const STATUSES = ['proposed', 'approved', 'rejected', 'implemented'];

class RiskScenarioError extends Error {
  constructor(message) {
    super(message);
    this.name = 'RiskScenarioError';
    this.status = 400;
  }
}

function isInScale(value) {
  return Number.isInteger(value) && value >= MIN_SCALE && value <= MAX_SCALE;
}

function requireScale(value, label) {
  if (!isInScale(value)) throw new RiskScenarioError(`${label} must be a whole number from ${MIN_SCALE} to ${MAX_SCALE}`);
  return value;
}

function requireNonNegativeCost(value) {
  const cost = typeof value === 'string' ? Number(value) : value;
  if (typeof cost !== 'number' || !Number.isFinite(cost) || cost < 0) {
    throw new RiskScenarioError('estimated_cost must be a non-negative number');
  }
  return cost;
}

// score = likelihood * impact, for any object carrying those two fields under the given keys.
function scoreOf(likelihood, impact) {
  return likelihood * impact;
}

function riskScore(risk) {
  if (!risk || typeof risk !== 'object') throw new RiskScenarioError('risk is required');
  const likelihood = requireScale(risk.residual_likelihood, 'residual_likelihood');
  const impact = requireScale(risk.residual_impact, 'residual_impact');
  return scoreOf(likelihood, impact);
}

function scenarioScore(scenario) {
  if (!scenario || typeof scenario !== 'object') throw new RiskScenarioError('scenario is required');
  const likelihood = requireScale(scenario.likelihood, 'likelihood');
  const impact = requireScale(scenario.impact, 'impact');
  return scoreOf(likelihood, impact);
}

// Validates and normalizes one scenario's create/update input. Returns the columns ready to write
// (mitigation_description/status defaulted, name trimmed, estimated_cost coerced to a number).
function parseScenarioInput(body) {
  const name = typeof body?.name === 'string' ? body.name.trim() : '';
  if (!name || name.length > MAX_NAME_LENGTH) {
    throw new RiskScenarioError(`name must be 1-${MAX_NAME_LENGTH} characters`);
  }
  const mitigationDescription = typeof body?.mitigation_description === 'string' ? body.mitigation_description.trim() : '';
  if (mitigationDescription.length > MAX_DESCRIPTION_LENGTH) {
    throw new RiskScenarioError(`mitigation_description must be ${MAX_DESCRIPTION_LENGTH} characters or fewer`);
  }
  const status = body?.status === undefined || body?.status === null ? 'proposed' : body.status;
  if (!STATUSES.includes(status)) {
    throw new RiskScenarioError(`status must be one of: ${STATUSES.join(', ')}`);
  }
  return {
    name,
    mitigation_description: mitigationDescription,
    estimated_cost: requireNonNegativeCost(body?.estimated_cost),
    likelihood: requireScale(body?.likelihood, 'likelihood'),
    impact: requireScale(body?.impact, 'impact'),
    status,
  };
}

// Baseline + every scenario, each with its score, risk_reduction, cost_per_point and rank.
function compareScenarios({ risk, scenarios }) {
  const baselineScore = riskScore(risk);
  const list = Array.isArray(scenarios) ? scenarios : [];

  const scored = list.map((scenario) => {
    const cost = requireNonNegativeCost(scenario.estimated_cost);
    const score = scenarioScore(scenario);
    const riskReduction = baselineScore - score;
    const costPerPoint = riskReduction > 0 ? cost / riskReduction : null;
    return {
      id: scenario.id,
      name: scenario.name,
      estimated_cost: cost,
      likelihood: scenario.likelihood,
      impact: scenario.impact,
      score,
      risk_reduction: riskReduction,
      cost_per_point: costPerPoint,
    };
  });

  const effective = scored.filter((s) => s.cost_per_point !== null)
    .sort((a, b) => a.cost_per_point - b.cost_per_point || b.risk_reduction - a.risk_reduction);
  const ineffective = scored.filter((s) => s.cost_per_point === null);

  const ranked = [
    ...effective.map((s, i) => ({ ...s, rank: i + 1 })),
    ...ineffective.map((s) => ({ ...s, rank: null })),
  ];

  return {
    baseline: {
      likelihood: risk.residual_likelihood,
      impact: risk.residual_impact,
      score: baselineScore,
    },
    scenarios: ranked,
  };
}

module.exports = {
  RiskScenarioError,
  riskScore,
  scenarioScore,
  compareScenarios,
  parseScenarioInput,
};
