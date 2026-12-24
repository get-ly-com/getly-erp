import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import test from 'node:test';
import { INVITE_ROLES, type MyRole, OWNER, ROLES, codeProblem, emailProblem, mayChange, maySee } from '../lib/adminTeam.ts';
import { signUpLanding } from '../lib/landing.ts';
import { PLATFORM_SECTIONS } from '../lib/platformAdmin.ts';

const read = (path: string) => readFileSync(new URL(path, import.meta.url), 'utf8');
const sql = read('../../supabase/migrations/9400_admin_team_roles.sql');

// The allow list in the database: action -> area, and whether it changes anything
const list = sql.slice(sql.indexOf('insert into sysadmin.admin_actions'), sql.indexOf(') v(area, changes, names)'));
const actions = new Map<string, { area: string; changes: boolean }>();
for (const [, area, changes, names] of list.matchAll(/\('(\w+)', (true|false), array\[([^\]]+)\]\)/g)) {
  for (const [, name] of names.matchAll(/'(\w+)'/g)) actions.set(name, { area, changes: changes === 'true' });
}
// Later migrations add single rows: ('name', 'area', changes)
for (const [, name, area, changes] of read('../../supabase/migrations/9500_plan_refunds_credits_codes.sql').matchAll(/\('(\w+)', '(\w+)', (true|false)\)/g)) actions.set(name, { area, changes: changes === 'true' });
const callsIn = (files: string[]) => [...new Set(files.flatMap((f) => [...read(`../${f}`).matchAll(/'((?:platform|shield|books)_[a-z_]+)'/g)].map((m) => m[1])))];

test('the allow list was read', () => {
  assert.ok(actions.size > 70);
  assert.deepEqual(actions.get('platform_flag_save'), { area: 'technical', changes: true });
});

test('an owner sees and changes everything, others only their areas', () => {
  const support: MyRole = { role: 'support', areas: { companies: 'change', technical: 'view' } };
  assert.ok(maySee(OWNER, 'owner') && mayChange(OWNER, 'money'));
  assert.ok(maySee(support, 'technical') && !mayChange(support, 'technical') && mayChange(support, 'companies'));
  assert.ok(!maySee(support, 'money') && !maySee(support, 'owner') && !mayChange(support, 'owner'));
});

test('nobody can be invited as an owner, and every role is explained', () => {
  assert.ok(!INVITE_ROLES.includes('owner'));
  for (const role of Object.keys(ROLES)) assert.ok(sql.includes(`'${role}'`) && ROLES[role as keyof typeof ROLES].line);
});

test('checks the code and the address before asking the server', () => {
  assert.equal(codeProblem('123 456'), null);
  assert.ok(codeProblem('12345') && codeProblem('abcdef') && codeProblem(''));
  assert.equal(emailProblem(' a@b.co '), null);
  assert.ok(emailProblem('a@b') && emailProblem('a b@c.co') && emailProblem(''));
});

// What each open page asks for. If a page starts using an action the database doesn't list, its role would only see an error.
const PAGES: Record<string, { files: string[]; ownerOnly: string[]; elsewhere?: string[] }> = {
  health: { files: ['lib/customerHealth.ts'], ownerOnly: ['platform_lc_draft_decide'] },
  lifecycle: { files: ['lib/companyLifecycle.ts'], ownerOnly: ['platform_lifecycle_erase', 'platform_lifecycle_policy_set', 'platform_lifecycle_set'] },
  features: { files: ['lib/platformFeatures.ts'], ownerOnly: [] },
  sandboxes: { files: ['lib/practiceCopies.ts'], ownerOnly: [] },
  'books-check': { files: ['pages/dashboard/platform/books-check.tsx'], ownerOnly: [] },
  'abuse-shield': { files: ['lib/abuseShield.ts'], ownerOnly: ['platform_shield_save'] },
  'visitor-blocking': { files: ['components/shield/ShieldScreen.tsx'], ownerOnly: ['shield_save_settings', 'shield_new_key'] },
  money: { files: ['lib/platformRevenue.ts', 'lib/planMoney.ts'], ownerOnly: ['platform_set_company_env'] }
};
for (const [name, page] of Object.entries(PAGES)) {
  test(`the ${name} page only asks for what its area covers`, () => {
    const section = PLATFORM_SECTIONS.find((s) => s.path.endsWith(`/${name}`));
    assert.ok(section, 'in the menu');
    for (const call of callsIn(page.files)) {
      if (page.ownerOnly.includes(call)) assert.ok(!actions.has(call), `${call} is for owners`);
      else assert.equal(actions.get(call)?.area, section.needs, `${call} belongs to ${section.needs}`);
    }
  });
}

test('the help and status tabs only ask for what support covers, apart from the owner\u2019s support link', () => {
  for (const call of callsIn(['lib/help.ts'])) {
    if (call === 'platform_help_settings_save') assert.ok(!actions.has(call));
    else assert.ok(['help', 'status', 'overview'].includes(actions.get(call)?.area || ''), call);
  }
});

test('someone invited who signs up goes back to the invitation, everyone else to company set-up', () => {
  assert.equal(signUpLanding('/admin-invite', false), '/admin-invite');
  assert.equal(signUpLanding('/dashboard/today', false), '/start');
  assert.equal(signUpLanding('//evil.example/admin-invite', true), '/start?audit=1');
});

test('the most dangerous pages are for owners', () => {
  const owners = PLATFORM_SECTIONS.filter((s) => s.needs === 'owner').map((s) => s.path.split('/').pop());
  for (const page of ['approvals', 'ask', 'instructions', 'setup', 'add-ons', 'company-api', 'file-scanner', 'sso-setup', 'distribution', 'ai-stop', 'trends']) assert.ok(owners.includes(page), page);
});
