// Line managers often have the view-only staff role, whose pages hide buttons that aren't marked "always".
// The kinds core.approvals_inbox sends them (migration 9350) must have approve and reject buttons they can see.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { approvalWhy } from '@/lib/todayWhy';

const read = (path: string) => readFileSync(new URL(`../../${path}`, import.meta.url), 'utf8');
const buttons = (file: string, handler: RegExp) =>
  (read(`frontend/${file}.tsx`).match(/<button[^\n]*/g) || []).filter((tag) => handler.test(tag));

test('approve and reject buttons stay visible for the staff role', () => {
  const found = [
    ...buttons('pages/dashboard/hr/overtime', /onClick=\{\(\) => (onApprove|onReject|onBulkApprove|onDecide)\(/),
    ...buttons('pages/dashboard/hr/rota', /onClick=\{\(\) => decide\(/),
    ...buttons('pages/dashboard/hr/leave', /onClick=\{\(\) => decide\(row, 'approved'\)/),
    ...buttons('components/MobileHome', /onClick=\{\(\) => decide\(/),
  ];
  assert.equal(found.length, 10);
  for (const tag of found) assert.match(tag, /className="[^"]*\balways\b/, tag);
});

test('the kinds a line manager gets are explained on Today', () => {
  const kinds = read('supabase/migrations/9350_team_approvals_for_line_managers.sql')
    .match(/'kind' IN \(([^)]*)\)/)![1]
    .match(/\w+/g)!;
  assert.deepEqual(kinds, ['leave', 'overtime', 'rota_claim']);
  for (const kind of kinds) assert.ok(approvalWhy(kind), kind);
});
