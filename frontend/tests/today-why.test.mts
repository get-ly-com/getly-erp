import { test } from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { approvalWhy, LIMITS, todoWhy } from '@/lib/todayWhy';

const read = (path: string) => readFileSync(new URL(`../../${path}`, import.meta.url), 'utf8');
const business = read('backend/services/analytics-service/business.js');
const assistant = read('backend/services/analytics-service/assistant.js');
const today = read('frontend/pages/dashboard/today.tsx');

const labelKinds = (name: string) => {
  const block = today.match(new RegExp(`const ${name}: Record<string, string> = \\{([^}]*)\\}`))![1];
  return [...block.matchAll(/(\w+):/g)].map((match) => match[1]);
};

test('every kind the to-do feed can send has an explanation', () => {
  const kinds = [...new Set([...business.matchAll(/kind: '(\w+)'/g)].map((match) => match[1]))];
  assert.equal(kinds.length, 7);
  for (const kind of [...kinds, 'setup']) assert.ok(todoWhy(kind), kind);
});

test('every kind of to-do and approval Today can name has an explanation', () => {
  const todos = labelKinds('KIND_LABELS');
  const approvals = labelKinds('APPROVAL_LABELS');
  assert.ok(todos.length >= 8 && approvals.length >= 17);
  for (const kind of todos) assert.ok(todoWhy(kind), kind);
  for (const kind of approvals) assert.ok(approvalWhy(kind), kind);
});

test('every kind the approvals inbox can send has an explanation', () => {
  const inbox = [
    'supabase-migration-888-approvals-inbox-more.sql',
    'supabase/migrations/8910_approval_chain_fixes.sql',
    'supabase/migrations/8960_inventory_controls.sql'
  ].map(read).join('\n');
  const kinds = [...new Set([...inbox.matchAll(/jsonb_build_object\('key', [^\n]*?'kind', '(\w+)'/g)].map((match) => match[1]))];
  assert.equal(kinds.length, 17);
  for (const kind of kinds) assert.ok(approvalWhy(kind), kind);
});

test('the limits in the text are the limits the to-do feed uses', () => {
  assert.equal(Number(business.match(/RESTOCK_DAYS = (\d+)/)![1]), LIMITS.restockDays);
  assert.equal(Number(business.match(/QUIET_DEAL_DAYS = (\d+)/)![1]), LIMITS.quietDealDays);
  assert.equal(Number(business.match(/if \(gap > (\d+)\) continue/)![1]), LIMITS.bankMatchDays);
  assert.equal(Number(business.match(/used\.get\(itemId\) \|\| 0\) \/ (\d+)/)![1]), LIMITS.usageDays);
  assert.equal(Number(assistant.match(/since = `\$\{addDays\(today, -(\d+)\)\}/)![1]), LIMITS.usageDays);
});

test('leave has its own reason as a to-do and as an approval', () => {
  assert.notEqual(todoWhy('leave')!.rule, approvalWhy('leave')!.rule);
});

test('an unknown kind has no explanation, so no button is drawn', () => {
  assert.equal(todoWhy('something_new'), null);
  assert.equal(approvalWhy('toString'), null);
});
