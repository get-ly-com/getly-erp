import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { cleanText, pathShape, placeOf, worthReporting } from '@/lib/errorReport';
import { FIXES, NEXT_STEP, PROBLEM, type ProblemKind, type Robot, everyProblem, howLong, reach, robotHeadline, seconds } from '@/lib/platformWatch';

const ROOT = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..');

// The same cases as supabase/tests/9310_app_error_inbox.sql, so the app and the database agree
test('nothing that could identify someone leaves the browser', () => {
  for (const [from, to] of [
    ['Bad address sara@shop.ae here', 'Bad address <email> here'], ['Invoice 48213 failed', 'Invoice <n> failed'],
    ['id 5f3c2b1a-0000-4000-8000-1234567890ab gone', 'id <id> gone'], ['Unexpected "Ahmed Khan" at', 'Unexpected <text> at'],
    ['crm.list_opportunities_by_stage failed', 'crm.list_opportunities_by_stage failed'], ['key abcdefGHIJKLmnopqrstuvwxyz gone', 'key <id> gone'],
    ["Bad name 'Sarah Khan' given", 'Bad name <text> given'], ["He said 'Pat O'Neil, +44 20' twice", 'He said <text> twice'], ['open "Sara Al', 'open <text>'],
    [`Unexpected token 'P', "Patricia O'N"... is not valid JSON`, 'SyntaxError: an answer was not valid JSON'],
    ["Cannot read properties of undefined (reading 'total')", "Cannot read properties of undefined (reading 'total')"],
    ['see https://x.test/a?token=1', 'see <link>'], ['a\nb\tc', 'a b c'], [undefined, '']
  ]) assert.equal(cleanText(from), to);
  assert.equal(cleanText('Minified React error #418; visit https://react.dev/errors/418?args[]=Sara for more'), 'React error 4-1-8');
  assert.equal(cleanText('x '.repeat(3000)).length <= 300, true);
});

test('an address keeps its shape but not its ids', () => {
  assert.equal(pathShape('/api/invoices/5f3c2b1a-0000-4000-8000-1234567890ab/lines/12?email=a@b.c'), '/api/invoices/[id]/lines/[id]');
  assert.equal(pathShape('/api/v1/customers/sara@shop.ae'), '/api/v1/customers/[id]');
  assert.equal(pathShape('/api/crm/deals'), '/api/crm/deals');
});

test('only faults in ErpJoy are worth reporting', () => {
  assert.equal(worthReporting(new TypeError('x is not a function')), true);
  assert.equal(worthReporting('something odd'), true);
  for (const noise of [null, undefined, '', new Error(''), new TypeError('Failed to fetch'), new Error('Loading chunk 12 failed.'), 'Script error.', new Error('ResizeObserver loop completed with undelivered notifications.'),
    Object.assign(new Error('You don’t have access to that'), { status: 403 }), Object.assign(new Error('stop'), { name: 'AbortError' }),
    Object.assign(new Error('boom'), { stack: 'Error: boom\n    at f (chrome-extension://abc/x.js:1:2)' })]) assert.equal(worthReporting(noise), false, String(noise));
});

test('the place is function names only', () => {
  assert.equal(placeOf('Error: Sara broke\n    at saveDeal (https://app.erpjoy.com/a.js:1:2)\n    at async run (https://x/b.js:3:4)\n    at https://x/c.js:1:1'), 'saveDeal');
  assert.equal(placeOf('\n    at DealCard (http://x/y.js)\n    at div\n    at Board'), 'DealCard < div < Board');
  assert.equal(placeOf(undefined), '');
});

const NOW = Date.parse('2026-12-23T12:00:00Z');
const ago = (minutes: number) => new Date(NOW - minutes * 60_000).toISOString();
const robot = (over: Partial<Robot> = {}): Robot => ({ set_up: true, is_on: true, every_minutes: 10, email_alerts: true, running: false, steps: [], last_run: { state: 'ok', at: ago(4) }, alerts: [], ...over });

test('the alarm says plainly how things are', () => {
  assert.deepEqual(robotHeadline(robot(), NOW), { tone: 'note', text: 'Everything worked in the last check, 4 minutes ago.' });
  assert.equal(robotHeadline(robot({ alerts: [{ id: 1, name: 'Signing in', opened_at: ago(9), closed_at: null, detail: null }] }), NOW).text, 'Not working now: signing in.');
  assert.equal(robotHeadline(robot({ alerts: [{ id: 1, name: 'Signing in', opened_at: ago(9), closed_at: ago(2), detail: null }] }), NOW).tone, 'note');
  assert.match(robotHeadline(robot({ is_on: false }), NOW).text, /alarm is off/);
  assert.match(robotHeadline(robot({ last_run: null }), NOW).text, /first check/);
  assert.equal(robotHeadline(robot({ last_run: { state: 'failed', at: ago(4) } }), NOW).tone, 'warn');
});

test('a robot that stopped is never shown as good news', () => {
  const stopped = robotHeadline(robot({ last_run: { state: 'ok', at: ago(180) } }), NOW);
  assert.equal(stopped.tone, 'danger');
  assert.match(stopped.text, /3 hours ago/);
});

test('times and counts read well', () => {
  assert.equal(howLong(ago(1), null, NOW), '1 minute');
  assert.equal(howLong(ago(60 * 24 * 3), ago(0), NOW), '3 days');
  assert.equal(seconds(null), '—'); assert.equal(seconds(250), 'under 1 second'); assert.equal(seconds(2340), '2.3 seconds');
  assert.equal(reach({ times: 1, companies: 1, people: 1 }), 'Seen 1 time by 1 company, 1 person');
  assert.equal(reach({ times: 1200, companies: 0, people: 0 }), 'Seen 1,200 times, signed out');
  for (const ok of ['5', '60']) assert.equal(everyProblem(ok), null);
  for (const bad of ['', '4', '61', '7.5', 'x']) assert.ok(everyProblem(bad));
});

test('every billing problem says what to do next', () => {
  for (const kind of Object.keys(PROBLEM) as ProblemKind[]) assert.ok(FIXES[kind].length || NEXT_STEP[kind], kind);
  const sql = readFileSync(path.join(ROOT, '../supabase/migrations/9390_billing_truth.sql'), 'utf8');
  const inDatabase = [...sql.matchAll(/^\s+\('([a-z_]+)', (?:true|false),/gm)].map((m) => m[1]);
  assert.deepEqual([...inDatabase].sort(), Object.keys(PROBLEM).sort());
});

test('previews and local copies report nothing', () => {
  const config = readFileSync(path.join(ROOT, 'next.config.js'), 'utf8');
  assert.match(config, /NEXT_PUBLIC_RELEASE:.*VERCEL_ENV === 'production'/);
});
