import { test } from 'node:test';
import assert from 'node:assert/strict';
import { checkLeads, matchesCheck, summarise } from '@/lib/leadChecks';

const lead = (id: string, extra: object = {}) => ({
  id, name: `Lead ${id}`, email: `${id}@example.com`, phone: null, company_name: null, status: 'new', owner_id: 'u1', ...extra
});
const kinds = (leads: any[], id: string, team = true) => (checkLeads(leads, team).get(id) || []).map(({ kind }) => kind);

test('a reachable, owned, unique lead only notes the missing phone', () => {
  assert.deepEqual(kinds([lead('a')], 'a'), ['no_phone']);
  assert.deepEqual(kinds([lead('a', { phone: '0501234567' })], 'a'), []);
});

test('no email and no phone is reported once, as unreachable', () => {
  assert.deepEqual(kinds([lead('a', { email: null })], 'a'), ['unreachable']);
});

test('a broken email or a too short phone does not count as contact details', () => {
  assert.deepEqual(kinds([lead('a', { email: 'not an email', phone: '12' })], 'a'), ['unreachable']);
  assert.deepEqual(kinds([lead('a', { email: 'nobody@', phone: '+971 50 123 4567' })], 'a'), ['no_email']);
});

test('a phone typed in Arabic digits counts as a phone', () => {
  assert.deepEqual(kinds([lead('a', { email: null, phone: '٠٥٠١٢٣٤٥٦٧' })], 'a'), ['no_email']);
});

test('a missing owner is only a problem when there is a team to assign', () => {
  assert.ok(kinds([lead('a', { owner_id: null })], 'a').includes('no_owner'));
  assert.ok(!kinds([lead('a', { owner_id: null })], 'a', false).includes('no_owner'));
});

test('duplicates match on email, phone digits, or name with company', () => {
  const byEmail = [lead('a', { email: 'Sam@Shop.com ' }), lead('b', { email: 'sam@shop.com' })];
  assert.ok(kinds(byEmail, 'a').includes('duplicate') && kinds(byEmail, 'b').includes('duplicate'));
  const byPhone = [lead('a', { phone: '+971 50-123-4567' }), lead('b', { phone: '971501234567' })];
  assert.ok(kinds(byPhone, 'a').includes('duplicate'));
  const byName = [lead('a', { name: 'Sam Lee', company_name: 'Shop' }), lead('b', { name: 'sam lee', company_name: 'SHOP' })];
  assert.ok(kinds(byName, 'b').includes('duplicate'));
  const otherCompany = [lead('a', { name: 'Sam Lee', company_name: 'Shop' }), lead('b', { name: 'Sam Lee', company_name: 'Cafe' })];
  assert.ok(!kinds(otherCompany, 'a').includes('duplicate'));
});

test('missing or short values never make two leads duplicates', () => {
  assert.ok(!kinds([lead('a', { email: null, phone: '123' }), lead('b', { email: null, phone: '123' })], 'a').includes('duplicate'));
});

test('the duplicate detail names the other lead and the strongest reason once', () => {
  const same = { name: 'Sam Lee', email: 'sam@shop.com', phone: '0501234567' };
  const issues = checkLeads([lead('a', same), lead('b', same)], true).get('a')!;
  assert.deepEqual(issues.map(({ detail }) => detail), ['Same email as Sam Lee']);
  const three = checkLeads([lead('a', { email: 'x@y.com' }), lead('b', { email: 'x@y.com' }), lead('c', { email: 'x@y.com' })], true).get('a')!;
  assert.equal(three.find(({ kind }) => kind === 'duplicate')!.detail, 'Same email as Lead b and 1 more');
});

test('closed leads are neither checked nor matched against', () => {
  const rows = [lead('a', { email: 'x@y.com' }), lead('b', { email: 'x@y.com', status: 'converted' }), lead('c', { email: null, status: 'disqualified' })];
  const checks = checkLeads(rows, true);
  assert.ok(!kinds(rows, 'a').includes('duplicate'));
  assert.equal(checks.has('b') || checks.has('c'), false);
});

test('needs fixing covers serious problems, not a single missing email or phone', () => {
  const checks = checkLeads([lead('a'), lead('b', { email: null }), lead('c', { owner_id: null })], true);
  assert.equal(matchesCheck(checks.get('a'), 'any'), false);
  assert.equal(matchesCheck(checks.get('a'), 'no_phone'), true);
  assert.equal(matchesCheck(checks.get('b'), 'any'), true);
  // Unreachable leads are missing both, so both single filters include them
  assert.equal(matchesCheck(checks.get('b'), 'no_email') && matchesCheck(checks.get('b'), 'no_phone'), true);
  assert.equal(matchesCheck(undefined, 'any'), false);
  assert.equal(matchesCheck(undefined, ''), true);
  assert.deepEqual(summarise(checks), { total: 2, unreachable: 1, no_owner: 1, duplicate: 0 });
});
