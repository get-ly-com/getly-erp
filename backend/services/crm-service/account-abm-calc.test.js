const test = require('node:test');
const assert = require('node:assert/strict');
const {
  stakeholderCreateFields,
  stakeholderUpdateFields,
  abmListCreateFields,
  abmListUpdateFields,
  abmAccountFields,
  abmAccountTierFields,
  parseAbmListId,
  buildAccountEngagementRollup
} = require('./account-abm-calc');

const CONTACT_ID = '11111111-1111-1111-1111-111111111111';
const COMPANY_A = '22222222-2222-2222-2222-222222222222';
const COMPANY_B = '33333333-3333-3333-3333-333333333333';

// ---------- stakeholders (influence mapping) ----------

test('stakeholderCreateFields requires a contact', () => {
  assert.throws(() => stakeholderCreateFields({}), /Choose a contact/);
  assert.throws(() => stakeholderCreateFields({ contact_id: 'not-a-uuid' }), /Choose a contact/);
});

test('stakeholderCreateFields accepts a minimal valid stakeholder and leaves defaults to the database', () => {
  const fields = stakeholderCreateFields({ contact_id: CONTACT_ID });
  assert.deepEqual(fields, { contact_id: CONTACT_ID });
});

test('stakeholderCreateFields carries through role, support_level and notes', () => {
  const fields = stakeholderCreateFields({
    contact_id: CONTACT_ID, role: 'champion', support_level: 5, notes: 'Pushing hard for us'
  });
  assert.equal(fields.role, 'champion');
  assert.equal(fields.support_level, 5);
  assert.equal(fields.notes, 'Pushing hard for us');
});

test('stakeholderCreateFields rejects an unknown role', () => {
  assert.throws(() => stakeholderCreateFields({ contact_id: CONTACT_ID, role: 'ceo' }), /Choose a role/);
});

test('stakeholderCreateFields rejects a support level outside 1-5', () => {
  assert.throws(() => stakeholderCreateFields({ contact_id: CONTACT_ID, support_level: 0 }), /1 to 5/);
  assert.throws(() => stakeholderCreateFields({ contact_id: CONTACT_ID, support_level: 6 }), /1 to 5/);
  assert.throws(() => stakeholderCreateFields({ contact_id: CONTACT_ID, support_level: 2.5 }), /1 to 5/);
  assert.throws(() => stakeholderCreateFields({ contact_id: CONTACT_ID, support_level: 'high' }), /1 to 5/);
});

test('stakeholderUpdateFields only includes fields that were sent', () => {
  assert.deepEqual(stakeholderUpdateFields({ support_level: 4 }), { support_level: 4 });
  assert.deepEqual(stakeholderUpdateFields({}), {});
});

test('stakeholderUpdateFields never lets contact_id or deal_id through (they are set once, on create)', () => {
  const fields = stakeholderUpdateFields({ contact_id: CONTACT_ID, deal_id: CONTACT_ID, role: 'blocker' });
  assert.deepEqual(fields, { role: 'blocker' });
});

// ---------- ABM lists ----------

test('abmListCreateFields requires a name within 120 characters', () => {
  assert.throws(() => abmListCreateFields({}), /1-120/);
  assert.throws(() => abmListCreateFields({ name: '  ' }), /1-120/);
  assert.throws(() => abmListCreateFields({ name: 'x'.repeat(121) }), /1-120/);
});

test('abmListCreateFields trims the name and carries the goal', () => {
  const fields = abmListCreateFields({ name: '  Enterprise Q1  ', goal: 'Land 5 logos' });
  assert.equal(fields.name, 'Enterprise Q1');
  assert.equal(fields.goal, 'Land 5 logos');
});

test('abmListUpdateFields only includes fields that were sent', () => {
  assert.deepEqual(abmListUpdateFields({ goal: 'New goal' }), { goal: 'New goal' });
});

// ---------- ABM accounts ----------

test('abmAccountFields requires a company id and defaults tier to tier_2', () => {
  assert.throws(() => abmAccountFields({}), /Choose a company/);
  assert.deepEqual(abmAccountFields({ company_id: COMPANY_A }), { company_id: COMPANY_A, tier: 'tier_2' });
});

test('abmAccountFields accepts an explicit tier and rejects an unknown one', () => {
  assert.deepEqual(abmAccountFields({ company_id: COMPANY_A, tier: 'tier_1' }), { company_id: COMPANY_A, tier: 'tier_1' });
  assert.throws(() => abmAccountFields({ company_id: COMPANY_A, tier: 'gold' }), /Choose a tier/);
});

test('abmAccountTierFields validates the tier alone', () => {
  assert.deepEqual(abmAccountTierFields({ tier: 'tier_3' }), { tier: 'tier_3' });
  assert.throws(() => abmAccountTierFields({ tier: 'bronze' }), /Choose a tier/);
});

// ---------- campaign <-> ABM list link ----------

test('parseAbmListId accepts null/empty as "clear the link"', () => {
  assert.equal(parseAbmListId(null), null);
  assert.equal(parseAbmListId(''), null);
});

test('parseAbmListId accepts a list id and rejects anything else', () => {
  assert.equal(parseAbmListId(COMPANY_A), COMPANY_A);
  assert.throws(() => parseAbmListId('not-a-uuid'), /abm_list_id must be a list id/);
});

// ---------- account engagement rollup: red before green — no accounts, no contacts, no sends ----------

test('buildAccountEngagementRollup on an empty list returns an empty report, not a crash', () => {
  assert.deepEqual(buildAccountEngagementRollup([], [], []), []);
});

test('buildAccountEngagementRollup counts contacts, sends and engagement per account', () => {
  const accounts = [
    { company_id: COMPANY_A, company_name: 'Acme', tier: 'tier_1' },
    { company_id: COMPANY_B, company_name: 'Beta Co', tier: 'tier_2' }
  ];
  const contacts = [
    { id: 'c1', company_id: COMPANY_A },
    { id: 'c2', company_id: COMPANY_A },
    { id: 'c3', company_id: COMPANY_B }
  ];
  const sends = [
    { contact_id: 'c1', opened_at: '2026-12-01T00:00:00Z', clicked_at: null, opens: 1, clicks: 0 },
    { contact_id: 'c2', opened_at: null, clicked_at: null, opens: 0, clicks: 0 },
    { contact_id: 'c3', opened_at: null, clicked_at: '2026-12-02T00:00:00Z', opens: 0, clicks: 1 }
  ];

  const report = buildAccountEngagementRollup(accounts, contacts, sends);

  assert.deepEqual(report, [
    { company_id: COMPANY_A, company_name: 'Acme', tier: 'tier_1', contact_count: 2, sent_count: 2, engaged_count: 1 },
    { company_id: COMPANY_B, company_name: 'Beta Co', tier: 'tier_2', contact_count: 1, sent_count: 1, engaged_count: 1 }
  ]);
});

test('buildAccountEngagementRollup treats a company with no contacts as zero, not missing', () => {
  const accounts = [{ company_id: COMPANY_A, company_name: 'Acme', tier: 'tier_1' }];
  const report = buildAccountEngagementRollup(accounts, [], []);
  assert.deepEqual(report, [
    { company_id: COMPANY_A, company_name: 'Acme', tier: 'tier_1', contact_count: 0, sent_count: 0, engaged_count: 0 }
  ]);
});

test('buildAccountEngagementRollup ignores sends for contacts outside the account list', () => {
  const accounts = [{ company_id: COMPANY_A, company_name: 'Acme', tier: 'tier_1' }];
  const contacts = [{ id: 'c1', company_id: COMPANY_A }];
  const sends = [{ contact_id: 'someone-elses-contact', opened_at: '2026-12-01T00:00:00Z' }];
  const report = buildAccountEngagementRollup(accounts, contacts, sends);
  assert.equal(report[0].sent_count, 0);
  assert.equal(report[0].engaged_count, 0);
});
