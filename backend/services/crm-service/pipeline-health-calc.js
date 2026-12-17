// Deterministic, rule-based pipeline health scoring for open crm.deals. No AI/ML: every signal
// below is a plain threshold check over data the service already reads (crm.deals, crm.stages,
// crm.deal_history, crm.activities).
//
// LIMITATIONS (also noted in the migration and the report back to the requester):
//  - "stalled" and "aging in stage" both ultimately depend on stage_changed_at / last activity
//    touch, because crm.deals has no dedicated per-field audit log -- only deal_history (stage
//    changes) and activities (notes/calls/tasks). This mirrors the proxy crm.deal_signals already
//    uses for its own 'stale' flag.
//  - "slipping close date" only sees pushes that happened alongside a stage change, because
//    deal_history's from_close/to_close columns are only written by the trigger that fires on a
//    stage change. A close date edited in place with no stage change leaves no history row, so a
//    deal that is slipping only on close date (never changing stage) can be undercounted.

const DAY_MS = 24 * 60 * 60 * 1000;

const DEFAULTS = {
  // Used when a deal's stage has no rot_days set, so a stall threshold still exists.
  stallDays: 14,
  // A single open deal at or above this share of total open pipeline value is a concentration risk.
  concentrationShare: 0.25,
  // Score bands, matching crm.health_settings' own defaults (70 / 40) for one consistent meaning
  // of "healthy" / "at risk" / "critical" across the app. Not a read of that table -- a separate,
  // deliberately identical pair of constants for this different (deal-level, not company-level) score.
  healthyFrom: 70,
  criticalBelow: 40
};

// Point lost per triggered signal. Kept flat and transparent on purpose: no weighting by deal
// value or stage, so the score stays easy to explain to a sales manager.
const SIGNAL_WEIGHTS = {
  stalled: 25,
  aging_in_stage: 15,
  slipping_close: 20,
  missing_close_date: 10,
  missing_next_step: 10,
  concentration_risk: 20
};

const daysBetween = (fromIso, nowMs) => {
  if (!fromIso) return null;
  const from = Date.parse(fromIso);
  if (!Number.isFinite(from)) return null;
  return Math.max(0, (nowMs - from) / DAY_MS);
};

// activities: [{ done_at, created_at, automation_id }]. Mirrors crm.deal_signals' own last-touch
// proxy: the latest of done_at, or created_at for anything a person (not an automation) logged.
const lastActivityTouch = (activities) => {
  let latest = null;
  for (const activity of activities || []) {
    const candidates = [activity.done_at, activity.automation_id ? null : activity.created_at];
    for (const candidate of candidates) {
      if (!candidate) continue;
      const time = Date.parse(candidate);
      if (Number.isFinite(time) && (latest === null || time > latest)) latest = time;
    }
  }
  return latest === null ? null : new Date(latest).toISOString();
};

const hasOpenActivity = (activities) => (activities || []).some((activity) => !activity.done_at);

// historyRows: deal_history rows for one deal, oldest first: [{ from_close, to_close }].
// A "push" is a to_close strictly later than the from_close recorded in the same row -- i.e. the
// close date moved further out at the same time as that stage change. Rows where from_close is
// null (the deal's very first history row) never count: there is nothing to have slipped from yet.
const closeDatePushCount = (historyRows) => {
  let pushes = 0;
  for (const row of historyRows || []) {
    if (!row.from_close || !row.to_close) continue;
    if (Date.parse(row.to_close) > Date.parse(row.from_close)) pushes += 1;
  }
  return pushes;
};

const round1 = (value) => Math.round(value * 10) / 10;

// deal: {
//   id, title, value, stage_id, stage_name, rot_days, stage_changed_at, created_at, expected_close,
//   last_touch, close_date_pushes, has_open_activity
// }
const scoreDeal = (deal, { totalOpenValue, nowMs, options = {} } = {}) => {
  const stallDays = deal.rot_days ?? options.stallDays ?? DEFAULTS.stallDays;
  const concentrationShare = options.concentrationShare ?? DEFAULTS.concentrationShare;

  const touchedAt = deal.last_touch || deal.stage_changed_at || deal.created_at;
  const idleDays = daysBetween(touchedAt, nowMs);
  const daysInStage = daysBetween(deal.stage_changed_at, nowMs);

  const flags = [];

  if (idleDays !== null && idleDays > stallDays) {
    flags.push({ id: 'stalled', label: `No activity or stage change in ${round1(idleDays)} days`, idle_days: round1(idleDays), threshold_days: stallDays });
  }
  if (deal.rot_days != null && daysInStage !== null && daysInStage > deal.rot_days) {
    flags.push({ id: 'aging_in_stage', label: `${round1(daysInStage)} days in ${deal.stage_name || 'this stage'}, expected ${deal.rot_days}`, days_in_stage: round1(daysInStage), rot_days: deal.rot_days });
  } else if (deal.rot_days == null) {
    flags.push({ id: 'aging_unknown', label: 'This stage has no expected duration set, so aging cannot be checked', informational: true });
  }
  if ((deal.close_date_pushes || 0) >= 2) {
    flags.push({ id: 'slipping_close', label: `Close date pushed out ${deal.close_date_pushes} times`, pushes: deal.close_date_pushes });
  }
  if (!deal.expected_close) {
    flags.push({ id: 'missing_close_date', label: 'No close date set' });
  }
  if (!deal.has_open_activity) {
    flags.push({ id: 'missing_next_step', label: 'No next step scheduled' });
  }
  const value = Number(deal.value) || 0;
  const share = totalOpenValue > 0 ? value / totalOpenValue : 0;
  if (totalOpenValue > 0 && share >= concentrationShare) {
    flags.push({ id: 'concentration_risk', label: `${round1(share * 100)}% of total open pipeline value`, share: round1(share * 100) });
  }

  const scoring = flags.filter((flag) => !flag.informational);
  const score = Math.max(0, 100 - scoring.reduce((sum, flag) => sum + (SIGNAL_WEIGHTS[flag.id] || 0), 0));
  const healthyFrom = options.healthyFrom ?? DEFAULTS.healthyFrom;
  const criticalBelow = options.criticalBelow ?? DEFAULTS.criticalBelow;
  const band = score >= healthyFrom ? 'healthy' : score < criticalBelow ? 'stalled' : 'at_risk';

  return {
    deal_id: deal.id,
    title: deal.title ?? null,
    value,
    stage_id: deal.stage_id ?? null,
    stage_name: deal.stage_name ?? null,
    score,
    band,
    idle_days: idleDays === null ? null : round1(idleDays),
    days_in_stage: daysInStage === null ? null : round1(daysInStage),
    flags
  };
};

// deals: raw deal rows as read from the DB, each already carrying last_touch, close_date_pushes
// and has_open_activity (computed by the route from deal_history/activities before calling this).
const pipelineHealthReport = (deals, options = {}) => {
  const nowMs = options.now ?? Date.now();
  const totalOpenValue = (deals || []).reduce((sum, deal) => sum + (Number(deal.value) || 0), 0);
  const scored = (deals || []).map((deal) => scoreDeal(deal, { totalOpenValue, nowMs, options }));

  const byBand = { healthy: 0, at_risk: 0, stalled: 0 };
  let valueAtRisk = 0;
  let unknownAging = 0;
  for (const deal of scored) {
    byBand[deal.band] += 1;
    if (deal.band !== 'healthy') valueAtRisk += deal.value;
    if (deal.flags.some((flag) => flag.id === 'aging_unknown')) unknownAging += 1;
  }
  const total = scored.length;
  const pct = (count) => (total > 0 ? round1((count / total) * 100) : 0);

  return {
    generated_at: new Date(nowMs).toISOString(),
    thresholds: {
      stall_days_default: options.stallDays ?? DEFAULTS.stallDays,
      concentration_share: options.concentrationShare ?? DEFAULTS.concentrationShare,
      healthy_from: options.healthyFrom ?? DEFAULTS.healthyFrom,
      critical_below: options.criticalBelow ?? DEFAULTS.criticalBelow
    },
    summary: {
      total_open_deals: total,
      total_open_value: round1(totalOpenValue),
      healthy_count: byBand.healthy,
      at_risk_count: byBand.at_risk,
      stalled_count: byBand.stalled,
      healthy_pct: pct(byBand.healthy),
      at_risk_pct: pct(byBand.at_risk),
      stalled_pct: pct(byBand.stalled),
      value_at_risk: round1(valueAtRisk),
      value_at_risk_pct: totalOpenValue > 0 ? round1((valueAtRisk / totalOpenValue) * 100) : 0,
      deals_missing_stage_duration: unknownAging
    },
    deals: scored
  };
};

module.exports = {
  DEFAULTS,
  SIGNAL_WEIGHTS,
  lastActivityTouch,
  hasOpenActivity,
  closeDatePushCount,
  scoreDeal,
  pipelineHealthReport
};
