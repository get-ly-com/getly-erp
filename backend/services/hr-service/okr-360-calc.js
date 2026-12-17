// OKR and 360 feedback calculations. Rules only, no model calls, no database access.
//
// OKRs: a key result moves from start_value toward target_value, either up or down. Progress is 0-100 and is
// capped at 100 (achievement keeps the uncapped figure). An objective's own progress is the weighted mean of its
// key results. Rolled progress also counts the objectives aligned under it: it is the plain mean of the own
// progress (when it has key results) and each child's rolled progress (when it has one). Status compares
// progress with the share of the period that has passed.
//
// 360: takes the anonymised results the database already returns (hr.feedback_results) and adds scores per
// competency, per relationship group and the gap between self and everyone else. Peer, report and other groups
// are shown only when they have at least 3 answers (or the round's higher limit); this is checked again here so
// a smaller group can never leak through this service.

const LEVELS = ['company', 'team', 'person'];
const DIRECTIONS = ['up', 'down'];
const STATUS_ON_TRACK_GAP = 10;
const STATUS_AT_RISK_GAP = 25;
const LOW_CONFIDENCE = 3;
const MAX_CONFIDENCE = 10;
const MAX_WEIGHT = 100;
const MAX_TITLE = 200;
const MAX_TREE = 2000;
const MIN_ANONYMOUS_GROUP = 3;
const DAY_MS = 24 * 60 * 60 * 1000;
const DATE = /^\d{4}-\d{2}-\d{2}$/;

const BUCKET_ORDER = ['self', 'manager', 'peer', 'report', 'other', 'others'];
const GATED_BUCKETS = new Set(['peer', 'report', 'other', 'others']);
const GENERAL = 'General';

const badRequest = (message) => Object.assign(new Error(message), { status: 400 });

const round = (value, places) => {
  const factor = 10 ** places;
  return Math.round(value * factor) / factor;
};

const clamp = (value, low, high) => Math.min(high, Math.max(low, value));

const toNumber = (value, message) => {
  if (value === '' || value === null || value === undefined || typeof value === 'boolean') throw badRequest(message);
  const parsed = Number(value);
  if (!Number.isFinite(parsed) || Math.abs(parsed) >= 1e12) throw badRequest(message);
  return parsed;
};

const optionalNumber = (value, message) => (value === '' || value === null || value === undefined ? null : toNumber(value, message));

const cleanText = (value, max) => {
  if (value === null || value === undefined) return '';
  return String(value).trim().slice(0, max);
};

// ---------------------------------------------------------------- key results

const validateConfidence = (value) => {
  const confidence = optionalNumber(value, 'Confidence goes from 1 to 10');
  if (confidence === null) return null;
  if (!Number.isInteger(confidence) || confidence < 1 || confidence > MAX_CONFIDENCE) throw badRequest('Confidence goes from 1 to 10');
  return confidence;
};

const validateKeyResult = (input = {}) => {
  const title = cleanText(input.title, MAX_TITLE + 1);
  if (!title || title.length > MAX_TITLE) throw badRequest(`Give the key result a title of up to ${MAX_TITLE} characters`);
  const direction = input.direction === undefined || input.direction === null || input.direction === '' ? 'up' : input.direction;
  if (!DIRECTIONS.includes(direction)) throw badRequest('Direction is up or down');
  const start = toNumber(input.start_value, 'Enter a start value');
  const target = toNumber(input.target_value, 'Enter a target value');
  if (direction === 'up' && target < start) throw badRequest('For a key result that goes up, the target must be at or above the start');
  if (direction === 'down' && target > start) throw badRequest('For a key result that goes down, the target must be at or below the start');
  const current = optionalNumber(input.current_value, 'Enter a valid current value');
  const weight = optionalNumber(input.weight, 'Weight must be above 0 and up to 100');
  if (weight !== null && (weight <= 0 || weight > MAX_WEIGHT)) throw badRequest('Weight must be above 0 and up to 100');
  const unit = cleanText(input.unit, 30);
  return {
    title,
    unit: unit || null,
    direction,
    start_value: start,
    target_value: target,
    current_value: current === null ? start : current,
    weight: weight === null ? 1 : weight,
    confidence: validateConfidence(input.confidence)
  };
};

// Progress 0-100 (capped) and achievement (uncapped, can pass 100) for one key result
const keyResultProgress = (kr = {}) => {
  const start = Number(kr.start_value) || 0;
  const target = Number(kr.target_value) || 0;
  const hasCurrent = kr.current_value !== null && kr.current_value !== undefined && kr.current_value !== '';
  const current = hasCurrent ? Number(kr.current_value) : start;
  const down = kr.direction === 'down';

  if (target === start) {
    const met = down ? current <= target : current >= target;
    const value = met ? 100 : 0;
    return { progress: value, achievement: value };
  }
  const ratio = down ? (start - current) / (start - target) : (current - start) / (target - start);
  const achievement = round(Math.max(0, ratio) * 100, 1);
  return { progress: clamp(achievement, 0, 100), achievement };
};

const weightOf = (kr) => {
  const weight = Number(kr.weight);
  return Number.isFinite(weight) && weight > 0 ? weight : 1;
};

// Weighted mean of the key results' capped progress; null when there are none
const objectiveProgress = (keyResults) => {
  const list = Array.isArray(keyResults) ? keyResults : [];
  if (!list.length) return null;
  const total = list.reduce((sum, kr) => sum + weightOf(kr), 0);
  const weighted = list.reduce((sum, kr) => sum + keyResultProgress(kr).progress * weightOf(kr), 0);
  return round(weighted / total, 1);
};

// Mean of the key results' latest confidence, ignoring ones with none
const objectiveConfidence = (keyResults) => {
  const values = (keyResults || []).map((kr) => kr.confidence).filter((value) => Number.isFinite(Number(value)) && value !== null);
  if (!values.length) return null;
  return round(values.reduce((sum, value) => sum + Number(value), 0) / values.length, 1);
};

// ---------------------------------------------------------------- status

const dayStart = (value) => {
  if (typeof value !== 'string' || !DATE.test(value)) return NaN;
  return Date.parse(`${value}T00:00:00Z`);
};

// Share of the period passed, 0-100. The end date counts as a whole day.
const timeElapsed = ({ period_start: start, period_end: end } = {}, now = new Date()) => {
  const from = dayStart(start);
  const to = dayStart(end) + DAY_MS;
  if (!Number.isFinite(from) || !Number.isFinite(to) || to <= from) return null;
  const at = now.getTime();
  return round(clamp((at - from) / (to - from), 0, 1) * 100, 1);
};

// done, on_track, at_risk, off_track or not_started (nothing to measure)
const okrStatus = ({ progress, confidence, period_start: start, period_end: end } = {}, now = new Date()) => {
  if (progress === null || progress === undefined) return 'not_started';
  if (progress >= 100) return 'done';
  const elapsed = timeElapsed({ period_start: start, period_end: end }, now);
  const behind = elapsed === null ? 0 : elapsed - progress;
  let status = 'off_track';
  if (behind <= STATUS_ON_TRACK_GAP) status = 'on_track';
  else if (behind <= STATUS_AT_RISK_GAP) status = 'at_risk';
  if (status === 'on_track' && confidence !== null && confidence !== undefined && Number(confidence) <= LOW_CONFIDENCE) status = 'at_risk';
  return status;
};

// ---------------------------------------------------------------- alignment tree

// Throws when giving objective `id` the parent `parentId` would make a loop
const assertNoCycle = (objectives, id, parentId) => {
  if (!parentId) return;
  if (parentId === id) throw badRequest('An objective cannot be its own parent');
  const parentOf = new Map((objectives || []).map((item) => [item.id, item.parent_id || null]));
  const seen = new Set();
  let cursor = parentId;
  while (cursor) {
    if (cursor === id) throw badRequest('That parent would make a loop in the alignment');
    if (seen.has(cursor)) throw badRequest('The alignment already has a loop. Fix it before changing parents.');
    seen.add(cursor);
    cursor = parentOf.get(cursor) || null;
  }
};

const assertNoStoredLoops = (byId) => {
  const clean = new Set();
  for (const id of byId.keys()) {
    const path = new Set();
    let cursor = id;
    while (cursor && byId.has(cursor) && !clean.has(cursor)) {
      if (path.has(cursor)) throw badRequest('The alignment has a loop. Change one of the parents to fix it.');
      path.add(cursor);
      cursor = byId.get(cursor).parent_id || null;
    }
    path.forEach((item) => clean.add(item));
  }
};

const meanOrNull = (values) => (values.length ? round(values.reduce((sum, value) => sum + value, 0) / values.length, 1) : null);

// Nests objectives under their parents and works out progress and status for each.
// A parent that is not in the list (another period, or deleted) makes the objective a root.
const buildTree = (objectives, keyResults, now = new Date()) => {
  const list = Array.isArray(objectives) ? objectives : [];
  if (list.length > MAX_TREE) throw badRequest(`Show up to ${MAX_TREE} objectives at a time`);
  const byId = new Map(list.map((item) => [item.id, item]));
  assertNoStoredLoops(byId);

  const krsFor = new Map();
  for (const kr of keyResults || []) {
    if (!krsFor.has(kr.objective_id)) krsFor.set(kr.objective_id, []);
    krsFor.get(kr.objective_id).push(kr);
  }

  const nodes = new Map(list.map((item) => {
    const krs = krsFor.get(item.id) || [];
    return [item.id, {
      ...item,
      key_results: krs.map((kr) => ({ ...kr, ...keyResultProgress(kr) })),
      progress: objectiveProgress(krs),
      confidence: objectiveConfidence(krs),
      children: []
    }];
  }));

  const roots = [];
  for (const node of nodes.values()) {
    const parent = node.parent_id ? nodes.get(node.parent_id) : null;
    if (parent) parent.children.push(node);
    else roots.push(node);
  }

  // Post-order, so children are rolled up before their parent
  const finish = (node) => {
    node.children.forEach(finish);
    const parts = node.children.map((child) => child.rolled_progress).filter((value) => value !== null);
    if (node.progress !== null) parts.unshift(node.progress);
    node.rolled_progress = meanOrNull(parts);
    node.status = okrStatus({ progress: node.rolled_progress, confidence: node.confidence, period_start: node.period_start, period_end: node.period_end }, now);
  };
  roots.forEach(finish);
  return { roots, count: nodes.size };
};

// ---------------------------------------------------------------- objectives input

const validateObjective = (input = {}, UUID) => {
  const title = cleanText(input.title, MAX_TITLE + 1);
  if (!title || title.length > MAX_TITLE) throw badRequest(`Give the objective a title of up to ${MAX_TITLE} characters`);
  const level = input.level || 'company';
  if (!LEVELS.includes(level)) throw badRequest('Level is company, team or person');
  const optionalId = (value, message) => {
    if (value === '' || value === null || value === undefined) return null;
    if (typeof value !== 'string' || !UUID.test(value)) throw badRequest(message);
    return value;
  };
  const departmentId = optionalId(input.department_id, 'Choose a team from your company');
  const ownerId = optionalId(input.owner_employee_id, 'Choose a person from your team');
  if (level === 'team' && !departmentId) throw badRequest('Choose the team this objective belongs to');
  if (level === 'person' && !ownerId) throw badRequest('Choose the person this objective belongs to');
  const start = input.period_start;
  const end = input.period_end;
  if (!Number.isFinite(dayStart(start))) throw badRequest('Choose a period start date');
  if (!Number.isFinite(dayStart(end))) throw badRequest('Choose a period end date');
  if (dayStart(end) < dayStart(start)) throw badRequest('The period must end on or after it starts');
  return {
    title,
    description: cleanText(input.description, 2000) || null,
    level,
    department_id: level === 'team' ? departmentId : null,
    owner_employee_id: ownerId,
    parent_id: optionalId(input.parent_id, 'Choose a parent objective from your company'),
    period_label: cleanText(input.period_label, 40) || null,
    period_start: start,
    period_end: end
  };
};

// ---------------------------------------------------------------- 360 report

const bucketRank = (bucket) => {
  const index = BUCKET_ORDER.indexOf(bucket);
  return index === -1 ? BUCKET_ORDER.length : index;
};

// Count-weighted mean of { average, count } rows
const pool = (rows) => {
  const usable = rows.filter((row) => Number.isFinite(Number(row.average)) && row.average !== null && Number(row.count) > 0);
  const count = usable.reduce((sum, row) => sum + Number(row.count), 0);
  if (!count) return { average: null, count: 0 };
  const total = usable.reduce((sum, row) => sum + Number(row.average) * Number(row.count), 0);
  return { average: round(total / count, 2), count };
};

const scoreRows = (rows) => {
  const byBucket = new Map();
  rows.forEach((row) => {
    if (!byBucket.has(row.bucket)) byBucket.set(row.bucket, []);
    byBucket.get(row.bucket).push(row);
  });
  const byGroup = [...byBucket.entries()]
    .map(([bucket, items]) => ({ bucket, ...pool(items) }))
    .filter((group) => group.count > 0)
    .sort((a, b) => bucketRank(a.bucket) - bucketRank(b.bucket));
  const self = pool(rows.filter((row) => row.bucket === 'self'));
  const others = pool(rows.filter((row) => row.bucket !== 'self'));
  const gap = self.average !== null && others.average !== null ? round(self.average - others.average, 2) : null;
  return { by_group: byGroup, self_average: self.average, others_average: others.average, others_count: others.count, gap };
};

// results: the JSON from hr.feedback_results. competencies: { question_id: competency name }.
const report360 = (results = {}, competencies = {}) => {
  const minGroup = Math.max(MIN_ANONYMOUS_GROUP, Number(results.anonymous_min) || 0);
  const groups = Array.isArray(results.groups) ? results.groups : [];
  const size = new Map(groups.map((group) => [group.bucket, Number(group.answers) || 0]));
  const visible = (bucket) => {
    if (!bucket || bucket === 'hidden') return false;
    if (!GATED_BUCKETS.has(bucket)) return true;
    return (size.get(bucket) || 0) >= minGroup;
  };
  const hiddenGroups = groups.filter((group) => !visible(group.bucket) && Number(group.answers) > 0).map((group) => group.bucket);

  const questions = (Array.isArray(results.questions) ? results.questions : []).map((question) => {
    const name = cleanText(competencies?.[question.id], 80);
    return {
      id: question.id,
      kind: question.kind,
      text: question.text,
      competency: question.kind === 'rating' ? (name || GENERAL) : null,
      by_group: (question.by_group || []).filter((group) => visible(group.bucket))
        .map((group) => ({ bucket: group.bucket, average: group.average === null ? null : Number(group.average), count: Number(group.count) || 0 })),
      comments: (question.comments || []).filter((comment) => visible(comment.bucket))
    };
  });

  const ratingRows = (items) => items.flatMap((question) => question.by_group);
  const ratingQuestions = questions.filter((question) => question.kind === 'rating');
  const order = [];
  ratingQuestions.forEach((question) => { if (!order.includes(question.competency)) order.push(question.competency); });

  const competencyScores = order.map((competency) => {
    const items = ratingQuestions.filter((question) => question.competency === competency);
    return { competency, question_ids: items.map((question) => question.id), ...scoreRows(ratingRows(items)) };
  });
  const overall = scoreRows(ratingRows(ratingQuestions));

  return {
    round_id: results.round_id || null,
    title: results.title || null,
    subject: results.subject || null,
    status: results.status || null,
    min_group: minGroup,
    responses: groups.reduce((sum, group) => sum + (Number(group.answers) || 0), 0),
    groups: groups.filter((group) => visible(group.bucket)),
    hidden_groups: hiddenGroups,
    overall: { self: overall.self_average, others: overall.others_average, gap: overall.gap, by_group: overall.by_group },
    competencies: competencyScores,
    questions
  };
};

module.exports = {
  LEVELS,
  DIRECTIONS,
  MIN_ANONYMOUS_GROUP,
  MAX_TREE,
  validateKeyResult,
  validateConfidence,
  validateObjective,
  keyResultProgress,
  objectiveProgress,
  objectiveConfidence,
  timeElapsed,
  okrStatus,
  assertNoCycle,
  buildTree,
  report360
};
