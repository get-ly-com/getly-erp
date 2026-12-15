// Rule-based recruiting helpers: resume parsing, candidate scoring and interview slot proposals.
// Pure functions only. No database, no model calls. Resume text is never returned or logged:
// parseResume returns the extracted fields and nothing else.

const MS_PER_MINUTE = 60 * 1000;
const MS_PER_DAY = 24 * 60 * MS_PER_MINUTE;
const MAX_RESUME_CHARS = 200000;
const MAX_LIST_ITEMS = 50;
const MAX_LIST_ITEM_CHARS = 80;
const MAX_TIME_BLOCKS = 500;
const MAX_PANEL = 10;
const MAX_SLOTS = 20;
const MAX_WINDOW_DAYS = 31;
const MAX_MEETING_LINK_CHARS = 500;
const MIN_YEAR = 1950;
const MAX_EXPERIENCE_YEARS = 60;
const DEFAULT_STEP_MINUTES = 30;
const SCORE_WEIGHTS = { required: 60, nice: 20, experience: 20 };

// Canonical skill name and the lowercase phrases that mean it. Phrases are matched on whole words only,
// so "react" does not match "reactive" and "git" does not match "digital".
const SKILL_VOCABULARY = [
  ['JavaScript', ['javascript', 'js', 'ecmascript']],
  ['TypeScript', ['typescript']],
  ['Python', ['python']],
  ['Java', ['java']],
  ['C#', ['c#', 'csharp', 'c sharp']],
  ['C++', ['c++', 'cpp']],
  ['Go', ['golang']],
  ['Rust', ['rust']],
  ['PHP', ['php']],
  ['Ruby', ['ruby']],
  ['SQL', ['sql']],
  ['PostgreSQL', ['postgresql', 'postgres', 'psql']],
  ['MySQL', ['mysql']],
  ['MongoDB', ['mongodb', 'mongo']],
  ['Redis', ['redis']],
  ['React', ['react', 'react.js', 'reactjs']],
  ['Next.js', ['next.js', 'nextjs']],
  ['Node.js', ['node.js', 'nodejs']],
  ['Vue.js', ['vue', 'vue.js', 'vuejs']],
  ['Angular', ['angular', 'angularjs']],
  ['HTML', ['html', 'html5']],
  ['CSS', ['css', 'css3']],
  ['Tailwind CSS', ['tailwind', 'tailwindcss', 'tailwind css']],
  ['REST APIs', ['rest api', 'rest apis', 'restful', 'restful api']],
  ['GraphQL', ['graphql']],
  ['AWS', ['aws', 'amazon web services']],
  ['Azure', ['azure', 'microsoft azure']],
  ['Google Cloud', ['gcp', 'google cloud', 'google cloud platform']],
  ['Docker', ['docker']],
  ['Kubernetes', ['kubernetes', 'k8s']],
  ['Terraform', ['terraform']],
  ['CI/CD', ['ci/cd', 'cicd', 'continuous integration']],
  ['Git', ['git', 'github', 'gitlab']],
  ['Linux', ['linux', 'unix']],
  ['Machine Learning', ['machine learning']],
  ['Data Analysis', ['data analysis', 'data analytics']],
  ['Excel', ['excel', 'microsoft excel', 'spreadsheets']],
  ['Power BI', ['power bi', 'powerbi']],
  ['Tableau', ['tableau']],
  ['Figma', ['figma']],
  ['Agile', ['agile', 'scrum']],
  ['Project Management', ['project management']],
  ['Accounting', ['accounting', 'bookkeeping']],
  ['Payroll', ['payroll']],
  ['Sales', ['sales', 'selling']],
  ['Customer Service', ['customer service', 'customer support', 'customer care']],
  ['Negotiation', ['negotiation', 'negotiating']],
  ['Inventory Management', ['inventory management', 'stock control']],
  ['Logistics', ['logistics', 'supply chain']],
  ['Arabic', ['arabic']],
  ['English', ['english']],
  ['French', ['french']],
  ['Spanish', ['spanish']],
  ['German', ['german']],
  ['Urdu', ['urdu']],
  ['Plumbing', ['plumbing']],
  ['Welding', ['welding']],
  ['Forklift Operation', ['forklift', 'forklift operation']]
];

const escapeRegex = (text) => text.replace(/[.*+?^${}()|[\]\\]/g, '\\$&');
// A dot before the phrase means it is part of a name ("Node.js"), so "js" alone does not match there
const wholePhrase = (phrase) => new RegExp(`(?<![\\p{L}\\p{N}.])${escapeRegex(phrase)}(?![\\p{L}\\p{N}])`, 'iu');

const normalizeSpaces = (value) => value.trim().replace(/\s+/g, ' ');

const ALIAS_TO_NAME = new Map();
for (const [name, aliases] of SKILL_VOCABULARY) {
  for (const phrase of [name, ...aliases]) ALIAS_TO_NAME.set(phrase.toLowerCase(), name);
}
const BASE_PATTERNS = SKILL_VOCABULARY.map(([name, aliases]) => ({ name, patterns: aliases.map(wholePhrase) }));

// Turns what someone typed into the vocabulary name when it is known ("node.js" -> "Node.js")
const canonicalSkill = (input) => {
  const cleaned = normalizeSpaces(String(input));
  return ALIAS_TO_NAME.get(cleaned.toLowerCase()) || cleaned;
};
const keyOf = (name) => canonicalSkill(name).toLowerCase();

// Validates a list of short text items and returns canonical, de-duplicated names
const cleanList = (value, label) => {
  if (value === undefined || value === null) return [];
  if (!Array.isArray(value)) throw new Error(`${label} must be a list`);
  if (value.length > MAX_LIST_ITEMS) throw new Error(`${label} has too many items (limit ${MAX_LIST_ITEMS})`);
  const seen = new Set();
  return value.reduce((out, item) => {
    if (typeof item !== 'string' || !item.trim() || item.trim().length > MAX_LIST_ITEM_CHARS) {
      throw new Error(`${label} must be short text items`);
    }
    const name = canonicalSkill(item);
    if (seen.has(name.toLowerCase())) return out;
    seen.add(name.toLowerCase());
    return [...out, name];
  }, []);
};

// Vocabulary plus any extra skills the caller names (for example a skill only this job asks for)
const buildPatterns = (extraSkills) => {
  const extras = extraSkills
    .filter((name) => !ALIAS_TO_NAME.has(name.toLowerCase()))
    .map((name) => ({ name, patterns: [wholePhrase(name)] }));
  return [...BASE_PATTERNS, ...extras];
};

const extractSkills = (text, extraSkills = []) => {
  const names = buildPatterns(extraSkills)
    .filter((entry) => entry.patterns.some((pattern) => pattern.test(text)))
    .map((entry) => entry.name);
  return [...new Set(names)].sort();
};

const EMAIL = /[A-Za-z0-9._%+-]+@[A-Za-z0-9-]+(?:\.[A-Za-z0-9-]+)*\.[A-Za-z]{2,}/;
const EMAIL_ALL = new RegExp(EMAIL.source, 'g');
// Digit runs with spaces, dots, dashes or brackets between them
const PHONE_CANDIDATE = /\+?\d[\d \t().-]{6,}\d/g;

const extractEmail = (text) => {
  const match = text.match(EMAIL);
  return match ? match[0].toLowerCase() : null;
};

// Phone numbers have 9 to 15 digits (8 with a leading +). Years like "2015 - 2019" have 8 and are skipped.
const extractPhone = (text) => {
  const candidates = text.replace(EMAIL_ALL, ' ').match(PHONE_CANDIDATE) || [];
  const found = candidates.find((candidate) => {
    const digits = candidate.replace(/\D/g, '').length;
    const hasPlus = candidate.startsWith('+');
    return (digits >= 9 && digits <= 15) || (hasPlus && digits >= 8 && digits <= 15);
  });
  if (!found) return null;
  return `${found.startsWith('+') ? '+' : ''}${found.replace(/\D/g, '')}`;
};

const HEADINGS = new Set([
  'curriculum vitae', 'resume', 'cv', 'profile', 'summary', 'professional summary', 'contact',
  'contact details', 'experience', 'work experience', 'education', 'skills', 'references', 'objective',
  'personal details', 'languages', 'certifications', 'hobbies', 'interests'
]);
const NAME_LABEL = /^(?:full\s+)?name\s*[:-]\s*(.+)$/i;
const NAME_SHAPE = /^\p{L}[\p{L}'’. -]{1,58}\p{L}$/u;
const NAME_TOP_LINES = 15;

const isNameLike = (value, minWords) => {
  const words = value.split(/\s+/).length;
  return NAME_SHAPE.test(value) && words >= minWords && words <= 4 && !HEADINGS.has(value.toLowerCase());
};

// A "Name:" label wins. Otherwise the first short line of plain words near the top (not a heading).
const extractName = (lines) => {
  const top = lines.slice(0, NAME_TOP_LINES);
  const labelled = top
    .map((line) => line.match(NAME_LABEL)?.[1]?.trim())
    .find((value) => value && isNameLike(value, 1));
  if (labelled) return labelled;
  return top.find((line) => isNameLike(line, 2)) || null;
};

const EXPERIENCE_STATEMENT = /(\d{1,2}(?:\.\d)?)\s*\+?\s*(?:years?|yrs?)\b(?:\s+of)?\s+(?:[\w&/-]+\s+){0,3}?(?:experience|exp\b)/gi;
const EXPERIENCE_LABEL = /experience\s*[:-]\s*(\d{1,2}(?:\.\d)?)\s*\+?\s*(?:years?|yrs?)\b/gi;
const DATE_RANGE = /\b((?:19|20)\d{2})\s*(?:-|–|—|to|until)\s*((?:19|20)\d{2}|present|current|now|today)\b/gi;
const EDUCATION_LINE = /universit|college|school|institut|academy|degree|bachelor|master|\bph\.?d|doctor|diploma|\bbsc\b|\bmsc\b|\bmba\b|certificat|education/i;

// Job date ranges, skipping lines that look like education
const jobRanges = (lines, nowYear) => lines
  .filter((line) => !EDUCATION_LINE.test(line))
  .flatMap((line) => [...line.matchAll(DATE_RANGE)])
  .map((match) => {
    const endText = match[2].toLowerCase();
    const end = /^\d/.test(endText) ? Number(endText) : nowYear;
    return { start: Number(match[1]), end: Math.min(end, nowYear) };
  })
  .filter((range) => range.start >= MIN_YEAR && range.start <= nowYear && range.end >= range.start);

// Years covered by the ranges, with overlapping jobs counted once. A single-year job counts as 1.
const unionYears = (ranges) => {
  const sorted = [...ranges].sort((a, b) => a.start - b.start);
  const merged = sorted.reduce((out, range) => {
    const last = out[out.length - 1];
    if (last && range.start <= last.end) {
      return [...out.slice(0, -1), { start: last.start, end: Math.max(last.end, range.end) }];
    }
    return [...out, { start: range.start, end: range.end }];
  }, []);
  return merged.reduce((total, range) => total + Math.max(range.end - range.start, 1), 0);
};

// Stated years ("7+ years of experience") or job date ranges, whichever is larger. Null when neither is found.
const extractYears = (lines, nowYear) => {
  const text = lines.join('\n');
  const stated = [...text.matchAll(EXPERIENCE_STATEMENT), ...text.matchAll(EXPERIENCE_LABEL)]
    .map((match) => Number(match[1]))
    .filter((years) => years >= 0 && years <= MAX_EXPERIENCE_YEARS);
  const ranges = jobRanges(lines, nowYear);
  if (!stated.length && !ranges.length) return null;
  const best = Math.max(0, ...stated, unionYears(ranges));
  return Math.floor(best * 10) / 10;
};

// Highest first. Each level lists the phrases that mean it.
const EDUCATION_LEVELS = [
  ['phd', [/\bph\.?\s?d\b/i, /\bdoctorate\b/i, /\bdoctoral\b/i]],
  ['masters', [/\bmaster[’']?s\b/i, /\bmaster of\b/i, /\bmsc\b/i, /\bm\.sc\b/i, /\bmba\b/i, /\bmeng\b/i]],
  ['bachelors', [/\bbachelor[’']?s\b/i, /\bbachelor of\b/i, /\bbsc\b/i, /\bb\.sc\b/i, /\bbeng\b/i, /\bb\.?tech\b/i]],
  ['diploma', [/\bdiploma\b/i, /\bhnd\b/i, /\bassociate degree\b/i]],
  ['certificate', [/\bcertificate\b/i]],
  ['high_school', [/\bhigh school\b/i, /\bsecondary school\b/i]]
];

const extractEducation = (text) => {
  const found = EDUCATION_LEVELS.filter(([, patterns]) => patterns.some((pattern) => pattern.test(text)));
  const keywords = found.map(([level]) => level).sort();
  return { keywords, highest: found.length ? found[0][0] : null };
};

const validateText = (text) => {
  if (typeof text !== 'string') throw new Error('Resume text must be plain text');
  if (text.length > MAX_RESUME_CHARS) throw new Error('Resume text is too long (limit 200,000 characters)');
};

// Extracts fields from plain resume text. Returns only the extracted fields, never the text.
const parseResume = (text, options = {}) => {
  validateText(text);
  const now = options.now ? new Date(options.now) : new Date();
  const extraSkills = cleanList(options.extraSkills, 'Extra skills');
  const normalized = text.replace(/\r\n?/g, '\n');
  const lines = normalized.split('\n').map((line) => line.trim()).filter(Boolean);
  return {
    name: extractName(lines),
    email: extractEmail(normalized),
    phone: extractPhone(normalized),
    skills: extractSkills(normalized, extraSkills),
    years_experience: extractYears(lines, now.getUTCFullYear()),
    education: extractEducation(normalized)
  };
};

const optionalYears = (value, message) => {
  if (value === undefined || value === null) return null;
  if (typeof value !== 'number' || !Number.isFinite(value) || value < 0) throw new Error(message);
  return value;
};

const splitByMatch = (names, have) => ({
  matched: names.filter((name) => have.has(keyOf(name))),
  missing: names.filter((name) => !have.has(keyOf(name)))
});

// Score 0-100. Required skills 60, nice-to-have 20, minimum years 20. A part with nothing to check
// drops out and the rest are scaled up. With no requirements at all the score is null.
const scoreCandidate = (candidate = {}, requirement = {}) => {
  const skills = cleanList(candidate.skills, 'Candidate skills');
  const years = optionalYears(candidate.years_experience, 'Candidate years must be a number of 0 or more');
  const requiredNames = cleanList(requirement.required_skills, 'Required skills');
  const requiredKeys = new Set(requiredNames.map(keyOf));
  const niceNames = cleanList(requirement.nice_skills, 'Nice-to-have skills')
    .filter((name) => !requiredKeys.has(keyOf(name)));
  const minYears = optionalYears(requirement.min_years ?? 0, 'Minimum years must be a number of 0 or more');
  const have = new Set(skills.map(keyOf));
  const required = splitByMatch(requiredNames, have);
  const nice = splitByMatch(niceNames, have);

  const parts = [];
  if (requiredNames.length) parts.push({ weight: SCORE_WEIGHTS.required, ratio: required.matched.length / requiredNames.length });
  if (niceNames.length) parts.push({ weight: SCORE_WEIGHTS.nice, ratio: nice.matched.length / niceNames.length });
  const experienceMet = years !== null && years >= minYears;
  if (minYears > 0) {
    parts.push({ weight: SCORE_WEIGHTS.experience, ratio: years === null ? 0 : Math.min(1, years / minYears) });
  }
  const totalWeight = parts.reduce((sum, part) => sum + part.weight, 0);
  const score = totalWeight === 0
    ? null
    : Math.round((100 * parts.reduce((sum, part) => sum + part.weight * part.ratio, 0)) / totalWeight);

  return {
    score,
    required: { matched: required.matched.length, total: requiredNames.length },
    nice: { matched: nice.matched.length, total: niceNames.length },
    experience: minYears > 0 ? { years, min_years: minYears, met: experienceMet } : null,
    matched_skills: [...required.matched, ...nice.matched],
    missing_required: required.missing,
    missing_nice: nice.missing
  };
};

// Interval helpers. Every list is sorted by start with no overlaps.
const mergeBlocks = (blocks) => [...blocks]
  .sort((a, b) => a.start - b.start)
  .reduce((out, block) => {
    const last = out[out.length - 1];
    if (last && block.start <= last.end) {
      return [...out.slice(0, -1), { start: last.start, end: Math.max(last.end, block.end) }];
    }
    return [...out, { start: block.start, end: block.end }];
  }, []);

const intersectBlocks = (a, b) => {
  const out = [];
  let i = 0;
  let j = 0;
  while (i < a.length && j < b.length) {
    const start = Math.max(a[i].start, b[j].start);
    const end = Math.min(a[i].end, b[j].end);
    if (start < end) out.push({ start, end });
    if (a[i].end < b[j].end) i += 1;
    else j += 1;
  }
  return out;
};

const subtractBlocks = (base, blocks) => base.flatMap((interval) => {
  const pieces = [];
  let cursor = interval.start;
  for (const block of blocks) {
    if (block.end <= cursor) continue;
    if (block.start >= interval.end) break;
    if (block.start > cursor) pieces.push({ start: cursor, end: block.start });
    cursor = Math.max(cursor, block.end);
    if (cursor >= interval.end) break;
  }
  if (cursor < interval.end) pieces.push({ start: cursor, end: interval.end });
  return pieces;
});

const parseInstant = (value, message) => {
  const time = typeof value === 'string' ? Date.parse(value) : NaN;
  if (!Number.isFinite(time)) throw new Error(message);
  return time;
};

const timeBlocks = (list, label) => {
  if (list === undefined || list === null) return [];
  if (!Array.isArray(list)) throw new Error(`${label} must be a list`);
  if (list.length > MAX_TIME_BLOCKS) throw new Error(`${label} has too many entries (limit ${MAX_TIME_BLOCKS})`);
  return list.map((block) => {
    const start = parseInstant(block?.start, `${label} need a valid start time`);
    const end = parseInstant(block?.end, `${label} need a valid end time`);
    if (end <= start) throw new Error(`${label} need an end after their start`);
    return { start, end };
  });
};

const pickSlots = (free, { durationMs, stepMs, count }) => {
  const picked = [];
  let lastEnd = -Infinity;
  for (const block of free) {
    let start = Math.ceil(block.start / stepMs) * stepMs;
    while (start + durationMs <= block.end && picked.length < count) {
      if (start >= lastEnd) {
        picked.push({ start, end: start + durationMs });
        lastEnd = start + durationMs;
        start = Math.ceil(lastEnd / stepMs) * stepMs;
      } else {
        start += stepMs;
      }
    }
    if (picked.length >= count) break;
  }
  return picked;
};

const validatePanel = (panel) => {
  if (!Array.isArray(panel) || panel.length < 1 || panel.length > MAX_PANEL) {
    throw new Error(`Choose at least one interviewer (up to ${MAX_PANEL})`);
  }
  panel.forEach((member) => {
    if (typeof member?.id !== 'string' || !member.id.trim()) throw new Error('Each interviewer needs an id');
  });
};

// Proposes up to `count` slots, each starting on the step grid, that every interviewer on the panel is
// free for, that do not overlap applicant or interviewer busy time, and that do not overlap each other.
const proposeSlots = (input = {}) => {
  const durationMinutes = input.durationMinutes;
  if (!Number.isInteger(durationMinutes) || durationMinutes < 15 || durationMinutes > 240) {
    throw new Error('Interview duration must be between 15 and 240 minutes');
  }
  const count = input.count;
  if (!Number.isInteger(count) || count < 1 || count > MAX_SLOTS) {
    throw new Error(`Slot count must be between 1 and ${MAX_SLOTS}`);
  }
  const stepMinutes = input.stepMinutes ?? DEFAULT_STEP_MINUTES;
  if (!Number.isInteger(stepMinutes) || stepMinutes < 5 || stepMinutes > 120) {
    throw new Error('Slot step must be between 5 and 120 minutes');
  }
  const noticeMinutes = input.minNoticeMinutes ?? 0;
  if (!Number.isFinite(noticeMinutes) || noticeMinutes < 0) throw new Error('Minimum notice must be 0 minutes or more');

  const windowStart = parseInstant(input.windowStart, 'Choose a valid window start');
  const windowEnd = parseInstant(input.windowEnd, 'Choose a valid window end');
  if (windowEnd <= windowStart) throw new Error('The window must end after it starts');
  if (windowEnd - windowStart > MAX_WINDOW_DAYS * MS_PER_DAY) throw new Error(`The window can be at most ${MAX_WINDOW_DAYS} days`);

  const now = input.now === undefined ? Date.now() : new Date(input.now).getTime();
  if (!Number.isFinite(now)) throw new Error('Choose a valid time now');
  validatePanel(input.panel);

  const applicantBusy = timeBlocks(input.busy, 'Busy times');
  const earliest = Math.max(windowStart, now + noticeMinutes * MS_PER_MINUTE);
  const bookable = [{ start: earliest, end: windowEnd }];
  const freeForEach = input.panel.map((member) => {
    const available = intersectBlocks(
      mergeBlocks(timeBlocks(member.availability, 'Availability')),
      mergeBlocks(bookable)
    );
    const blocked = mergeBlocks([...applicantBusy, ...timeBlocks(member.busy, 'Busy times')]);
    return mergeBlocks(subtractBlocks(available, blocked));
  });
  const commonFree = freeForEach.reduce(intersectBlocks);

  const picked = pickSlots(commonFree, {
    durationMs: durationMinutes * MS_PER_MINUTE,
    stepMs: stepMinutes * MS_PER_MINUTE,
    count
  });
  return {
    slots: picked.map((slot) => ({
      start: new Date(slot.start).toISOString(),
      end: new Date(slot.end).toISOString()
    }))
  };
};

// The interview is held on a link the user pastes in (Jitsi, Teams, Zoom). Nothing here creates a meeting.
const validateMeetingLink = (value) => {
  if (typeof value !== 'string' || !value.trim()) throw new Error('Enter the meeting link');
  const link = value.trim();
  if (link.length > MAX_MEETING_LINK_CHARS) throw new Error(`The meeting link is too long (limit ${MAX_MEETING_LINK_CHARS} characters)`);
  let url;
  try {
    url = new URL(link);
  } catch {
    throw new Error('The meeting link must be a valid https link');
  }
  if (url.protocol !== 'https:') throw new Error('The meeting link must start with https://');
  return link;
};

module.exports = {
  MAX_RESUME_CHARS,
  MAX_SLOTS,
  MAX_PANEL,
  canonicalSkill,
  extractSkills,
  parseResume,
  scoreCandidate,
  proposeSlots,
  validateMeetingLink
};
