// Competency gaps, certificate expiry and training suggestions. Pure functions, rules only, no model calls.
// Dates are plain 'YYYY-MM-DD' strings worked out in UTC so a server time zone never moves a day.
//
// Certificates: a certificate is valid up to and including its expiry day. It is "expiring" when the days left are
// within the type's renewal lead window (0 days left counts), and "expired" from the day after.
// Expiry: the stored expiry date, else issue date plus the type's validity months (month-end clamped), else never.
// Competencies: gap = required level - assessed level (an unassessed competency is level 0). Over-qualified levels
// are reported as surplus, never as a negative gap. Critical requirements weigh double in the priority.

const MIN_LEVEL = 1;
const MAX_LEVEL = 5;
const CRITICAL_WEIGHT = 2;
const DEFAULT_SUGGESTIONS = 5;
const MAX_SUGGESTIONS = 20;
const DAY_MS = 86400000;
const DATE = /^(\d{4})-(\d{2})-(\d{2})$/;

const badRequest = (message) => Object.assign(new Error(message), { status: 400 });

const round1 = (value) => Math.round(value * 10) / 10;

const normTitle = (value) => (typeof value === 'string' ? value.trim().toLowerCase() : '');

const parseDate = (value) => {
  const match = typeof value === 'string' ? DATE.exec(value) : null;
  if (!match) return null;
  const [year, month, day] = [Number(match[1]), Number(match[2]), Number(match[3])];
  const time = Date.UTC(year, month - 1, day);
  const back = new Date(time);
  if (back.getUTCFullYear() !== year || back.getUTCMonth() !== month - 1 || back.getUTCDate() !== day) return null;
  return time;
};

const toDate = (time) => new Date(time).toISOString().slice(0, 10);

const daysInMonth = (year, monthIndex) => new Date(Date.UTC(year, monthIndex + 1, 0)).getUTCDate();

// Add whole months; a day that does not exist in the target month becomes its last day (31 Jan + 1 = 28/29 Feb)
const addMonths = (date, months) => {
  const time = parseDate(date);
  if (time === null) throw badRequest('Enter a real date');
  const start = new Date(time);
  const total = start.getUTCFullYear() * 12 + start.getUTCMonth() + Number(months);
  const year = Math.floor(total / 12);
  const monthIndex = total - year * 12;
  const day = Math.min(start.getUTCDate(), daysInMonth(year, monthIndex));
  return toDate(Date.UTC(year, monthIndex, day));
};

const daysBetween = (from, to) => Math.round((parseDate(to) - parseDate(from)) / DAY_MS);

const todayDate = (now = new Date()) => toDate(Date.UTC(now.getUTCFullYear(), now.getUTCMonth(), now.getUTCDate()));

// ---------------------------------------------------------------- validation

const validateLevel = (value, message = 'Levels go from 1 to 5') => {
  const level = typeof value === 'string' && value.trim() !== '' ? Number(value) : value;
  if (!Number.isInteger(level) || level < MIN_LEVEL || level > MAX_LEVEL) throw badRequest(message);
  return level;
};

const validateDate = (value, message) => {
  if (parseDate(value) === null) throw badRequest(message);
  return value;
};

const validateEvidenceUrl = (value) => {
  if (value === undefined || value === null || value === '') return null;
  if (typeof value !== 'string' || value.length > 1000 || !/^https?:\/\/[^\s]+$/i.test(value.trim())) {
    throw badRequest('The evidence link must start with https://');
  }
  return value.trim();
};

// ---------------------------------------------------------------- certificates

const certExpiry = (cert, certType) => {
  if (cert.expires_on) return cert.expires_on;
  const months = certType?.validity_months;
  if (!months || !cert.issued_on) return null;
  return addMonths(cert.issued_on, months);
};

const certStatus = (cert, certType, today) => {
  const expiresOn = certExpiry(cert, certType);
  if (cert.issued_on && daysBetween(today, cert.issued_on) > 0) {
    return { status: 'not_yet_valid', expires_on: expiresOn, days_left: expiresOn ? daysBetween(today, expiresOn) : null };
  }
  if (!expiresOn) return { status: 'valid', expires_on: null, days_left: null };
  const daysLeft = daysBetween(today, expiresOn);
  const lead = Number.isInteger(certType?.renewal_lead_days) ? certType.renewal_lead_days : 0;
  let status = 'valid';
  if (daysLeft < 0) status = 'expired';
  else if (daysLeft <= lead) status = 'expiring';
  return { status, expires_on: expiresOn, days_left: daysLeft };
};

const isMandatoryFor = (certType, employee) => {
  const title = normTitle(employee.job_title);
  if (!title) return false;
  return (certType.mandatory_job_titles || []).some((item) => normTitle(item) === title);
};

// Issued certificates beat future ones; among them the one lasting longest (no expiry = forever) wins
const bestCertificate = (certs, certType, today) => {
  const rank = (cert) => {
    const issued = !cert.issued_on || daysBetween(today, cert.issued_on) <= 0;
    const expires = certExpiry(cert, certType);
    return { issued, end: expires ? parseDate(expires) : Infinity };
  };
  return certs.reduce((best, cert) => {
    if (!best) return cert;
    const a = rank(cert);
    const b = rank(best);
    if (a.issued !== b.issued) return a.issued ? cert : best;
    return a.end > b.end ? cert : best;
  }, null);
};

const COMPLIANT = new Set(['valid', 'expiring']);

const employeeCertCompliance = ({ employee, certTypes, certs, today }) => {
  const mine = certs.filter((cert) => cert.employee_id === employee.id);
  const items = [];
  for (const certType of certTypes) {
    const held = mine.filter((cert) => cert.cert_type_id === certType.id);
    const mandatory = isMandatoryFor(certType, employee);
    if (!held.length && !mandatory) continue;
    const base = { cert_type_id: certType.id, cert_type: certType.name, mandatory };
    if (!held.length) {
      items.push({ ...base, status: 'missing', certificate_id: null, issued_on: null, expires_on: null, days_left: null });
      continue;
    }
    const best = bestCertificate(held, certType, today);
    items.push({
      ...base,
      ...certStatus(best, certType, today),
      certificate_id: best.id,
      source: best.source || 'record',
      issued_on: best.issued_on || null,
      evidence_url: best.evidence_url || null
    });
  }
  const mandatoryItems = items.filter((item) => item.mandatory);
  return {
    employee_id: employee.id,
    name: [employee.first_name, employee.last_name].filter(Boolean).join(' '),
    job_title: employee.job_title || null,
    department_id: employee.department_id || null,
    items,
    mandatory_required: mandatoryItems.length,
    mandatory_met: mandatoryItems.filter((item) => COMPLIANT.has(item.status)).length,
    compliant: mandatoryItems.every((item) => COMPLIANT.has(item.status))
  };
};

const emptyCounts = () => ({ valid: 0, expiring: 0, expired: 0, missing: 0, not_yet_valid: 0 });

const summarise = (rows) => {
  const counts = emptyCounts();
  rows.forEach((row) => row.items.forEach((item) => { counts[item.status] += 1; }));
  const required = rows.reduce((sum, row) => sum + row.mandatory_required, 0);
  const met = rows.reduce((sum, row) => sum + row.mandatory_met, 0);
  return {
    people: rows.length,
    compliant_people: rows.filter((row) => row.compliant).length,
    mandatory_required: required,
    mandatory_met: met,
    compliance_pct: required === 0 ? 100 : round1((met / required) * 100),
    counts
  };
};

const complianceReport = ({ employees, certTypes, certs, today }) => {
  const people = employees.map((employee) => employeeCertCompliance({ employee, certTypes, certs, today }));
  const byTeam = new Map();
  people.forEach((row) => {
    const key = row.department_id || null;
    if (!byTeam.has(key)) byTeam.set(key, []);
    byTeam.get(key).push(row);
  });
  const teams = [...byTeam.entries()]
    .map(([departmentId, rows]) => ({ department_id: departmentId, ...summarise(rows) }))
    .sort((a, b) => a.compliance_pct - b.compliance_pct || b.people - a.people);
  return { as_of: today, totals: summarise(people), teams, people };
};

// Each person's best certificate per type that is expired, expiring, or ends within the extra window
const expiringCertificates = ({ employees, certTypes, certs, today, withinDays = null }) => {
  const list = [];
  employees.forEach((employee) => {
    employeeCertCompliance({ employee, certTypes, certs, today }).items.forEach((item) => {
      if (!item.certificate_id || item.days_left === null) return;
      const inWindow = item.status === 'expired' || item.status === 'expiring'
        || (withinDays !== null && item.days_left <= withinDays);
      if (!inWindow) return;
      list.push({
        employee_id: employee.id,
        name: [employee.first_name, employee.last_name].filter(Boolean).join(' '),
        department_id: employee.department_id || null,
        ...item
      });
    });
  });
  return list.sort((a, b) => a.days_left - b.days_left || a.name.localeCompare(b.name));
};

// ---------------------------------------------------------------- competencies

// Newest assessment per person and competency (later date wins, then later created_at)
const latestLevels = (assessments) => {
  const newest = new Map();
  assessments.forEach((row) => {
    const key = `${row.employee_id}|${row.competency_id}`;
    const current = newest.get(key);
    const stamp = `${row.assessed_on || ''}|${row.created_at || ''}`;
    if (!current || stamp > current.stamp) newest.set(key, { row, stamp });
  });
  const levels = new Map();
  newest.forEach(({ row }) => {
    if (!levels.has(row.employee_id)) levels.set(row.employee_id, new Map());
    levels.get(row.employee_id).set(row.competency_id, row.level);
  });
  return levels;
};

// Requirements for one job title; duplicates keep the highest level and stay critical if any copy is
const requirementsFor = (roleLevels, jobTitle) => {
  const title = normTitle(jobTitle);
  const merged = new Map();
  if (!title) return merged;
  roleLevels.filter((row) => normTitle(row.job_title) === title).forEach((row) => {
    const current = merged.get(row.competency_id);
    merged.set(row.competency_id, {
      required_level: Math.max(current?.required_level || 0, row.required_level),
      is_critical: Boolean(current?.is_critical || row.is_critical)
    });
  });
  return merged;
};

const employeeGaps = ({ employee, roleLevels, assessments, competencies, levels = null }) => {
  const names = new Map(competencies.map((row) => [row.id, row.name]));
  const mine = (levels || latestLevels(assessments)).get(employee.id) || new Map();
  const required = requirementsFor(roleLevels, employee.job_title);
  const gaps = [];
  const surplus = [];
  let requiredPoints = 0;
  let heldPoints = 0;
  required.forEach((need, competencyId) => {
    const assessed = mine.has(competencyId);
    const level = assessed ? mine.get(competencyId) : 0;
    requiredPoints += need.required_level;
    heldPoints += Math.min(level, need.required_level);
    const row = {
      competency_id: competencyId,
      competency: names.get(competencyId) || null,
      required_level: need.required_level,
      assessed_level: level,
      assessed,
      is_critical: need.is_critical
    };
    const gap = need.required_level - level;
    if (gap > 0) {
      gaps.push({ ...row, gap, priority: gap * (need.is_critical ? CRITICAL_WEIGHT : 1) });
    } else if (gap < 0) {
      surplus.push({ ...row, surplus: -gap });
    }
  });
  gaps.sort((a, b) => b.priority - a.priority || b.gap - a.gap || String(a.competency).localeCompare(String(b.competency)));
  gaps.forEach((gap, index) => { gap.rank = index + 1; });
  return {
    employee_id: employee.id,
    name: [employee.first_name, employee.last_name].filter(Boolean).join(' '),
    job_title: employee.job_title || null,
    department_id: employee.department_id || null,
    required_count: required.size,
    met_count: required.size - gaps.length,
    readiness_pct: requiredPoints === 0 ? null : round1((heldPoints / requiredPoints) * 100),
    total_gap: gaps.reduce((sum, gap) => sum + gap.gap, 0),
    gaps,
    surplus
  };
};

const teamGaps = ({ employees, roleLevels, assessments, competencies }) => {
  const levels = latestLevels(assessments);
  const people = employees.map((employee) => employeeGaps({ employee, roleLevels, assessments, competencies, levels }));
  const byCompetency = new Map();
  people.forEach((person) => person.gaps.forEach((gap) => {
    const row = byCompetency.get(gap.competency_id)
      || { competency_id: gap.competency_id, competency: gap.competency, people_with_gap: 0, total_gap: 0, total_priority: 0 };
    row.people_with_gap += 1;
    row.total_gap += gap.gap;
    row.total_priority += gap.priority;
    byCompetency.set(gap.competency_id, row);
  }));
  const rows = [...byCompetency.values()]
    .map((row) => ({ ...row, average_gap: round1(row.total_gap / row.people_with_gap) }))
    .sort((a, b) => b.total_priority - a.total_priority || b.total_gap - a.total_gap
      || String(a.competency).localeCompare(String(b.competency)));
  people.sort((a, b) => b.total_gap - a.total_gap || a.name.localeCompare(b.name));
  const scored = people.filter((person) => person.readiness_pct !== null);
  return {
    people,
    competencies: rows,
    people_without_requirements: people.length - scored.length,
    average_readiness_pct: scored.length ? round1(scored.reduce((sum, p) => sum + p.readiness_pct, 0) / scored.length) : null
  };
};

// ---------------------------------------------------------------- training suggestions

const tagsByCourse = (courseCompetencies) => {
  const map = new Map();
  courseCompetencies.forEach((tag) => {
    if (!map.has(tag.course_id)) map.set(tag.course_id, []);
    map.get(tag.course_id).push(tag);
  });
  return map;
};

// What one course would lift, given the current levels: each tag raises a gap competency up to min(target, required)
const courseCoverage = (tags, state) => {
  const covers = [];
  tags.forEach((tag) => {
    const gap = state.get(tag.competency_id);
    if (!gap) return;
    const to = Math.min(tag.target_level, gap.required_level);
    if (to <= gap.current) return;
    covers.push({ competency_id: tag.competency_id, from_level: gap.current, to_level: to, points: to - gap.current, weight: gap.weight });
  });
  return {
    covers,
    points: covers.reduce((sum, c) => sum + c.points, 0),
    weighted: covers.reduce((sum, c) => sum + c.points * c.weight, 0)
  };
};

const gapState = (gaps) => new Map(gaps.map((gap) => [gap.competency_id, {
  required_level: gap.required_level,
  current: gap.assessed_level,
  weight: gap.gap > 0 && gap.priority ? gap.priority / gap.gap : 1,
  competency: gap.competency || null
}]));

const clampLimit = (limit) => {
  const value = Number(limit);
  if (!Number.isInteger(value) || value < 1) return DEFAULT_SUGGESTIONS;
  return Math.min(value, MAX_SUGGESTIONS);
};

// Greedy cover: take the course that closes the most gap points (critical ones weigh more on ties), apply it, repeat
const suggestTraining = ({ gaps, courses, courseCompetencies, limit }) => {
  const max = clampLimit(limit);
  const state = gapState(gaps.filter((gap) => gap.required_level > gap.assessed_level));
  const tags = tagsByCourse(courseCompetencies);
  const remaining = courses.filter((course) => tags.has(course.id));
  const suggestions = [];
  while (suggestions.length < max && remaining.length) {
    let best = null;
    remaining.forEach((course, index) => {
      const cover = courseCoverage(tags.get(course.id), state);
      if (cover.points === 0) return;
      const better = !best
        || cover.weighted > best.cover.weighted
        || (cover.weighted === best.cover.weighted && cover.points > best.cover.points)
        || (cover.weighted === best.cover.weighted && cover.points === best.cover.points
          && String(course.title).localeCompare(String(best.course.title)) < 0);
      if (better) best = { course, cover, index };
    });
    if (!best) break;
    remaining.splice(best.index, 1);
    best.cover.covers.forEach((c) => { state.get(c.competency_id).current = c.to_level; });
    suggestions.push({
      rank: suggestions.length + 1,
      course_id: best.course.id,
      title: best.course.title,
      points: best.cover.points,
      covers: best.cover.covers.map(({ weight, ...rest }) => ({ ...rest, competency: state.get(rest.competency_id).competency }))
    });
  }
  const uncovered = [...state.entries()]
    .filter(([, gap]) => gap.current < gap.required_level)
    .map(([competencyId, gap]) => ({ competency_id: competencyId, competency: gap.competency, remaining_gap: gap.required_level - gap.current }));
  return { suggestions, uncovered };
};

// Courses for a whole team: each course scored on its own against every person's gaps
const suggestTeamTraining = ({ people, courses, courseCompetencies, limit }) => {
  const max = clampLimit(limit);
  const tags = tagsByCourse(courseCompetencies);
  const states = people.map((person) => ({ employee_id: person.employee_id, state: gapState(person.gaps) }));
  return courses
    .filter((course) => tags.has(course.id))
    .map((course) => {
      const reached = [];
      let points = 0;
      let weighted = 0;
      states.forEach(({ employee_id: employeeId, state }) => {
        const cover = courseCoverage(tags.get(course.id), state);
        if (cover.points === 0) return;
        reached.push(employeeId);
        points += cover.points;
        weighted += cover.weighted;
      });
      return { course_id: course.id, title: course.title, people: reached.length, points, weighted, employee_ids: reached };
    })
    .filter((row) => row.people > 0)
    .sort((a, b) => b.weighted - a.weighted || b.people - a.people || String(a.title).localeCompare(String(b.title)))
    .slice(0, max)
    .map(({ weighted, ...row }, index) => ({ rank: index + 1, ...row }));
};

module.exports = {
  MIN_LEVEL,
  MAX_LEVEL,
  addMonths,
  daysBetween,
  todayDate,
  certExpiry,
  certStatus,
  isMandatoryFor,
  employeeCertCompliance,
  complianceReport,
  expiringCertificates,
  latestLevels,
  employeeGaps,
  teamGaps,
  suggestTraining,
  suggestTeamTraining,
  validateLevel,
  validateDate,
  validateEvidenceUrl
};
