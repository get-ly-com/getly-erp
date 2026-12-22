import test from 'node:test';
import assert from 'node:assert/strict';
import { existsSync, readdirSync, readFileSync } from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import type { SupportStatus } from '@/lib/platformAdmin';
import { PLATFORM_SECTIONS, sortRequests, supportProblems, tabFrom, twoStepLink } from '@/lib/platformAdmin';

const ROOT = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..');
const pagesDir = path.join(ROOT, 'pages', 'dashboard', 'platform');

test('every link in the platform menu opens a page that exists', () => {
  for (const { path: link } of PLATFORM_SECTIONS) {
    assert.ok(existsSync(path.join(ROOT, 'pages', `${link}.tsx`)), `${link} has no page`);
  }
});

test('every platform page is in the menu', () => {
  const linked = new Set(PLATFORM_SECTIONS.map((s) => s.path));
  for (const file of readdirSync(pagesDir)) {
    assert.ok(linked.has(`/dashboard/platform/${file.replace('.tsx', '')}`), `${file} is not in the menu`);
  }
});

test('every platform page sits behind the shared admin and two-step check', () => {
  const files = [path.join(pagesDir, '..', 'platform.tsx'), ...readdirSync(pagesDir).map((f) => path.join(pagesDir, f))];
  for (const file of files) assert.match(readFileSync(file, 'utf8'), /<PlatformPage[\s>]/, `${file} is not wrapped`);
});

test('two-step sign-in comes back to the page the admin asked for', () => {
  assert.equal(twoStepLink('/dashboard/platform/money?tab=costs'), '/mfa?next=%2Fdashboard%2Fplatform%2Fmoney%3Ftab%3Dcosts&reason=required');
});

test('two-step sign-in never sends the admin to another site', () => {
  for (const bad of ['//evil.example', 'https://evil.example', '/\\evil.example']) {
    assert.equal(twoStepLink(bad), '/mfa?next=%2Fdashboard%2Fplatform&reason=required');
  }
});

test('an unknown tab in the address opens the first tab', () => {
  assert.equal(tabFrom('audit', ['overview', 'audit'] as const), 'audit');
  assert.equal(tabFrom('nope', ['overview', 'audit'] as const), 'overview');
  assert.equal(tabFrom(undefined, ['overview', 'audit'] as const), 'overview');
});

test('a request to look inside needs a reason and 5 to 60 whole minutes', () => {
  assert.equal(supportProblems({ reason: 'Invoice total looks wrong', minutes: '30' }), null);
  assert.deepEqual(Object.keys(supportProblems({ reason: ' hi ', minutes: '4' })!), ['reason', 'minutes']);
  for (const minutes of ['', '61', '10.5', 'abc']) assert.ok(supportProblems({ reason: 'Check the VAT', minutes })?.minutes, minutes);
});

test('requests still open come first and only the latest finished ones are kept', () => {
  const row = (id: number, status: SupportStatus) => ({ id, status });
  const rows = [row(1, 'used'), row(2, 'pending'), row(3, 'denied'), row(4, 'approved'), row(5, 'expired')];
  assert.deepEqual(sortRequests(rows, 2).map((r) => r.id), [2, 4, 1, 3]);
});
