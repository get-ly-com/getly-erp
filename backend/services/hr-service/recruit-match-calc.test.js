// Tests for the rule-based recruiting calculations. Run from this folder: node --test recruit-match-calc.test.js
const { test } = require('node:test');
const assert = require('node:assert/strict');
const {
  parseResume,
  scoreCandidate,
  proposeSlots,
  validateMeetingLink
} = require('./recruit-match-calc');

const NOW = new Date('2027-01-01T00:00:00Z');

const SAMPLE_CV = [
  'Amara Okafor',
  'Senior Sales Engineer',
  'amara.okafor@example.com | +44 20 7946 0958',
  '',
  'Experience',
  'Acme Ltd, Account Manager, 2015 - 2019',
  'Globex, Sales Lead, 2018 - 2022',
  'Initech, Consultant, 2022 - Present',
  '',
  'Skills: JavaScript, Node.js, PostgreSQL, Excel and customer service',
  '',
  'Education',
  'University of Lagos, BSc Computer Science, 2008 - 2012',
  'Lagos Business School, MBA, 2013 - 2015'
].join('\n');

test('parseResume extracts name, email and phone from a typical CV', () => {
  // Arrange / Act
  const profile = parseResume(SAMPLE_CV, { now: NOW });

  // Assert
  assert.equal(profile.name, 'Amara Okafor');
  assert.equal(profile.email, 'amara.okafor@example.com');
  assert.equal(profile.phone, '+442079460958');
});

test('parseResume uses a Name label when the CV has one', () => {
  const profile = parseResume('Name: Li Wei\nPhone: 555-012-3456', { now: NOW });

  assert.equal(profile.name, 'Li Wei');
  assert.equal(profile.phone, '5550123456');
});

test('parseResume skips section headings when looking for a name', () => {
  const profile = parseResume('Curriculum Vitae\nJane Smith\njane@example.com', { now: NOW });

  assert.equal(profile.name, 'Jane Smith');
});

test('parseResume returns null for fields it cannot find', () => {
  const profile = parseResume('- worked hard\n- good at things', { now: NOW });

  assert.equal(profile.name, null);
  assert.equal(profile.email, null);
  assert.equal(profile.phone, null);
  assert.equal(profile.years_experience, null);
});

test('parseResume does not read years or date ranges as a phone number', () => {
  const profile = parseResume('Worked 2015 - 2019 and 2020-2022', { now: NOW });

  assert.equal(profile.phone, null);
});

test('parseResume matches skills from the vocabulary and their aliases', () => {
  const profile = parseResume('Built APIs in Node.js and React.js, with postgres and k8s.', { now: NOW });

  assert.deepEqual(profile.skills, ['Kubernetes', 'Node.js', 'PostgreSQL', 'React']);
});

test('parseResume does not match skills inside longer words', () => {
  const profile = parseResume('Reactive programming in a digital agency, not git-free', { now: NOW });

  assert.ok(!profile.skills.includes('React'));
  assert.ok(profile.skills.includes('Git'));
});

test('parseResume adds extra skills the caller asks for', () => {
  const profile = parseResume('Ran Salesforce reports every week', { now: NOW, extraSkills: ['Salesforce'] });

  assert.ok(profile.skills.includes('Salesforce'));
});

test('parseResume reads an explicit years-of-experience statement', () => {
  const profile = parseResume('Summary: 7+ years of experience in logistics.', { now: NOW });

  assert.equal(profile.years_experience, 7);
});

test('parseResume works out years from job date ranges and merges overlaps', () => {
  // 2015-2019 is 4 years, 2018-2022 overlaps it so the union is 2015-2022 = 7 years
  const profile = parseResume([
    'Acme, Account Manager, 2015 - 2019',
    'Globex, Sales Lead, 2018 - 2022'
  ].join('\n'), { now: NOW });

  assert.equal(profile.years_experience, 7);
});

test('parseResume counts a current job up to the present year', () => {
  const profile = parseResume('Initech, Consultant, 2022 - Present', { now: NOW });

  assert.equal(profile.years_experience, 5);
});

test('parseResume ignores education dates when counting experience', () => {
  const profile = parseResume([
    'University of Lagos, BSc Computer Science, 2008 - 2012',
    'Acme, Engineer, 2020 - 2021'
  ].join('\n'), { now: NOW });

  assert.equal(profile.years_experience, 1);
});

test('parseResume reports the education keywords and the highest level', () => {
  const profile = parseResume('MBA from Lagos Business School; BSc in Computer Science; diploma in sales', { now: NOW });

  assert.deepEqual(profile.education.keywords, ['bachelors', 'diploma', 'masters']);
  assert.equal(profile.education.highest, 'masters');
});

test('parseResume output never contains the raw resume text', () => {
  const profile = parseResume(SAMPLE_CV, { now: NOW });

  assert.ok(!JSON.stringify(profile).includes('Lagos Business School'));
  assert.deepEqual(Object.keys(profile).sort(), ['education', 'email', 'name', 'phone', 'skills', 'years_experience']);
});

test('parseResume rejects input that is not text or is too large', () => {
  assert.throws(() => parseResume(42, { now: NOW }), /text/i);
  assert.throws(() => parseResume('a'.repeat(200001), { now: NOW }), /too long/i);
});

test('scoreCandidate gives 100 when every required and nice skill is present and years are met', () => {
  const result = scoreCandidate(
    { skills: ['JavaScript', 'SQL', 'Excel'], years_experience: 5 },
    { required_skills: ['JavaScript', 'SQL'], nice_skills: ['Excel'], min_years: 3 }
  );

  assert.equal(result.score, 100);
  assert.deepEqual(result.missing_required, []);
  assert.deepEqual(result.missing_nice, []);
});

test('scoreCandidate lists missing required and nice-to-have skills', () => {
  const result = scoreCandidate(
    { skills: ['JavaScript'], years_experience: 5 },
    { required_skills: ['JavaScript', 'SQL'], nice_skills: ['Excel', 'Tableau'], min_years: null }
  );

  assert.deepEqual(result.missing_required, ['SQL']);
  assert.deepEqual(result.missing_nice, ['Excel', 'Tableau']);
  assert.deepEqual(result.required, { matched: 1, total: 2 });
});

test('scoreCandidate weights required skills above nice-to-have skills', () => {
  // Required 60 weight, nice 20 weight: missing the one nice skill costs less than missing a required one
  const missingNice = scoreCandidate(
    { skills: ['SQL'], years_experience: null },
    { required_skills: ['SQL'], nice_skills: ['Excel'], min_years: null }
  );
  const missingRequired = scoreCandidate(
    { skills: ['Excel'], years_experience: null },
    { required_skills: ['SQL'], nice_skills: ['Excel'], min_years: null }
  );

  assert.ok(missingNice.score > missingRequired.score);
  assert.equal(missingNice.score, 75);
  assert.equal(missingRequired.score, 25);
});

test('scoreCandidate scales the experience score when the minimum years is not reached', () => {
  const result = scoreCandidate(
    { skills: [], years_experience: 2 },
    { required_skills: [], nice_skills: [], min_years: 4 }
  );

  assert.equal(result.experience.met, false);
  assert.equal(result.score, 50);
});

test('scoreCandidate scores 0 on experience when years are unknown', () => {
  const result = scoreCandidate(
    { skills: ['SQL'], years_experience: null },
    { required_skills: ['SQL'], nice_skills: [], min_years: 2 }
  );

  assert.equal(result.score, 75);
  assert.equal(result.experience.met, false);
});

test('scoreCandidate returns a null score when the job lists no requirements', () => {
  const result = scoreCandidate({ skills: ['SQL'], years_experience: 3 }, { required_skills: [], nice_skills: [], min_years: null });

  assert.equal(result.score, null);
});

test('scoreCandidate treats a skill listed as required and nice once, as required', () => {
  const result = scoreCandidate(
    { skills: ['SQL'], years_experience: null },
    { required_skills: ['SQL'], nice_skills: ['sql', 'Excel'], min_years: null }
  );

  assert.deepEqual(result.nice, { matched: 0, total: 1 });
  assert.deepEqual(result.missing_nice, ['Excel']);
});

test('scoreCandidate matches aliases such as Node.js and nodejs', () => {
  const result = scoreCandidate(
    { skills: ['Node.js'], years_experience: null },
    { required_skills: ['nodejs'], nice_skills: [], min_years: null }
  );

  assert.equal(result.score, 100);
});

test('scoreCandidate rejects a negative or non-numeric minimum years', () => {
  assert.throws(() => scoreCandidate({ skills: [] }, { required_skills: ['SQL'], min_years: -1 }), /years/i);
  assert.throws(() => scoreCandidate({ skills: [] }, { required_skills: ['SQL'], min_years: 'lots' }), /years/i);
});

const at = (iso) => new Date(iso).toISOString();

test('proposeSlots returns slots inside availability that avoid busy time', () => {
  const result = proposeSlots({
    durationMinutes: 30,
    count: 5,
    windowStart: '2027-01-04T00:00:00Z',
    windowEnd: '2027-01-05T00:00:00Z',
    stepMinutes: 30,
    now: NOW,
    panel: [{
      id: 'a',
      availability: [{ start: '2027-01-04T09:00:00Z', end: '2027-01-04T10:30:00Z' }],
      busy: [{ start: '2027-01-04T09:30:00Z', end: '2027-01-04T10:00:00Z' }]
    }]
  });

  assert.deepEqual(result.slots, [
    { start: at('2027-01-04T09:00:00Z'), end: at('2027-01-04T09:30:00Z') },
    { start: at('2027-01-04T10:00:00Z'), end: at('2027-01-04T10:30:00Z') }
  ]);
});

test('proposeSlots only offers times when every panel member is free', () => {
  const result = proposeSlots({
    durationMinutes: 30,
    count: 5,
    windowStart: '2027-01-04T00:00:00Z',
    windowEnd: '2027-01-05T00:00:00Z',
    stepMinutes: 30,
    now: NOW,
    panel: [
      {
        id: 'a',
        availability: [{ start: '2027-01-04T09:00:00Z', end: '2027-01-04T12:00:00Z' }],
        busy: [{ start: '2027-01-04T09:30:00Z', end: '2027-01-04T10:00:00Z' }]
      },
      {
        id: 'b',
        availability: [{ start: '2027-01-04T09:00:00Z', end: '2027-01-04T11:00:00Z' }],
        busy: []
      }
    ]
  });

  assert.deepEqual(result.slots.map((s) => s.start), [
    at('2027-01-04T09:00:00Z'),
    at('2027-01-04T10:00:00Z'),
    at('2027-01-04T10:30:00Z')
  ]);
});

test('proposeSlots keeps proposed slots from overlapping each other and respects the count', () => {
  const result = proposeSlots({
    durationMinutes: 60,
    count: 2,
    windowStart: '2027-01-04T00:00:00Z',
    windowEnd: '2027-01-05T00:00:00Z',
    stepMinutes: 30,
    now: NOW,
    panel: [{ id: 'a', availability: [{ start: '2027-01-04T09:00:00Z', end: '2027-01-04T13:00:00Z' }], busy: [] }]
  });

  assert.equal(result.slots.length, 2);
  assert.ok(new Date(result.slots[1].start) >= new Date(result.slots[0].end));
});

test('proposeSlots never proposes a time earlier than the minimum notice', () => {
  const result = proposeSlots({
    durationMinutes: 30,
    count: 1,
    windowStart: '2027-01-04T00:00:00Z',
    windowEnd: '2027-01-05T00:00:00Z',
    stepMinutes: 30,
    minNoticeMinutes: 60,
    now: new Date('2027-01-04T09:45:00Z'),
    panel: [{ id: 'a', availability: [{ start: '2027-01-04T09:00:00Z', end: '2027-01-04T12:00:00Z' }], busy: [] }]
  });

  assert.equal(result.slots[0].start, at('2027-01-04T11:00:00Z'));
});

test('proposeSlots also avoids the applicant busy times', () => {
  const result = proposeSlots({
    durationMinutes: 30,
    count: 5,
    windowStart: '2027-01-04T00:00:00Z',
    windowEnd: '2027-01-05T00:00:00Z',
    stepMinutes: 30,
    now: NOW,
    busy: [{ start: '2027-01-04T10:00:00Z', end: '2027-01-04T10:30:00Z' }],
    panel: [{ id: 'a', availability: [{ start: '2027-01-04T09:00:00Z', end: '2027-01-04T11:00:00Z' }], busy: [] }]
  });

  assert.deepEqual(result.slots.map((s) => s.start), [
    at('2027-01-04T09:00:00Z'),
    at('2027-01-04T09:30:00Z'),
    at('2027-01-04T10:30:00Z')
  ]);
});

test('proposeSlots rejects bad durations, windows and panels', () => {
  const base = {
    durationMinutes: 30,
    count: 1,
    windowStart: '2027-01-04T00:00:00Z',
    windowEnd: '2027-01-05T00:00:00Z',
    now: NOW,
    panel: [{ id: 'a', availability: [], busy: [] }]
  };

  assert.throws(() => proposeSlots({ ...base, durationMinutes: 5 }), /duration/i);
  assert.throws(() => proposeSlots({ ...base, windowEnd: '2027-01-04T00:00:00Z' }), /window/i);
  assert.throws(() => proposeSlots({ ...base, windowEnd: '2027-03-30T00:00:00Z' }), /window/i);
  assert.throws(() => proposeSlots({ ...base, panel: [] }), /interviewer/i);
  assert.throws(() => proposeSlots({ ...base, count: 0 }), /count/i);
});

test('validateMeetingLink accepts an https link and rejects anything else', () => {
  assert.equal(validateMeetingLink('https://meet.example.com/abc-123'), 'https://meet.example.com/abc-123');
  assert.throws(() => validateMeetingLink('http://meet.example.com/abc'), /https/i);
  assert.throws(() => validateMeetingLink('javascript:alert(1)'), /https/i);
  assert.throws(() => validateMeetingLink(''), /meeting link/i);
  assert.throws(() => validateMeetingLink(`https://e.com/${'a'.repeat(600)}`), /too long/i);
});
