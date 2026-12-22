import { test } from 'node:test';
import assert from 'node:assert/strict';
import { atWork, hoursSoFar, minutesText, placeProblem, reportCsv, scanLink, screenKeyFrom, screenLink, tokenFrom, varianceText } from '@/lib/qrAttendance';
import { fromWallTime, wallTime } from '@/lib/zoneTime';
import { qrSvgPath } from '@/lib/qr';

const TOKEN = '0123456789abcdef0123456789abcdef';

test('reads its own code, from a link or bare', () => {
  assert.equal(tokenFrom(scanLink('https://app.erpjoy.com', TOKEN)), TOKEN);
  assert.equal(tokenFrom(` ${TOKEN} `), TOKEN);
});

test('ignores any other QR code', () => {
  for (const other of ['', 'https://example.com', `https://app.erpjoy.com/dashboard/hr/scan#t=${TOKEN}0`, 'https://app.erpjoy.com/dashboard/hr/scan#t=XYZ', TOKEN.toUpperCase()]) assert.equal(tokenFrom(other), '');
});

test('screen link round trip', () => {
  const key = TOKEN + TOKEN;
  assert.equal(screenKeyFrom(new URL(screenLink('https://app.erpjoy.com', key)).hash), key);
  assert.equal(screenKeyFrom('#k=short'), '');
});

test('the link fits in a QR code', () => {
  assert.ok(qrSvgPath(scanLink('https://multi-saas-frontend-git-build-qr-attendance.vercel.app', TOKEN)).size > 20);
});

test('variance reads as hours and minutes', () => {
  assert.equal(varianceText(1.5), '+1h 30m');
  assert.equal(varianceText(-0.25), '-0h 15m');
  assert.equal(varianceText(0.999), '+1h');
  assert.equal(varianceText(-0.001), '0h');
  assert.equal(varianceText(null), '—');
});

test('report rows line up with the headings', () => {
  const [head, row] = reportCsv([{ employee_id: 'x', name: 'Ann', employee_number: 2, department: null, day: '2026-03-02', plan: 'usual', plan_start: null, plan_end: null, plan_hours: 8,
    first_in: '2026-03-02T04:00:00Z', last_out: null, sessions: 1, is_open: true, open_since: '2026-03-02T04:00:00Z', hours: 0, late_min: 0, early_min: 0, variance: null, status: 'present' }], 'Asia/Karachi');
  assert.equal(head.length, row.length);
  assert.match(String(row[6]), /09:00/);
  assert.equal(row[13], 'Yes');
});

test('someone still at work is counted up to now', () => {
  const now = Date.parse('2026-03-02T12:30:00Z');
  assert.equal(hoursSoFar({ hours: 3, open_since: '2026-03-02T11:00:00Z' }, now), 4.5);
  assert.equal(hoursSoFar({ hours: 8, open_since: null }, now), 8);
  assert.equal(hoursSoFar({ hours: 0, open_since: '2026-03-02T12:31:00Z' }, now), 0);
});

test('minutes read as hours once they pass one', () => {
  assert.deepEqual([0, 45, 60, 180, 227].map(minutesText), ['0 min', '45 min', '1 h', '3 h', '3 h 47 min']);
});

test('a forgotten check-out stops counting as at work', () => {
  const row = { is_open: true, open_since: '2026-03-02T09:00:00Z' };
  assert.equal(atWork(row, Date.parse('2026-03-02T18:00:00Z')), true);
  assert.equal(atWork(row, Date.parse('2026-03-03T09:00:00Z')), false);
  assert.equal(atWork({ is_open: false, open_since: null }), false);
});

test('company time to a moment and back, also next to a clock change', () => {
  assert.equal(fromWallTime('2026-12-22T09:00', 'Asia/Karachi'), '2026-12-22T04:00:00.000Z');
  assert.equal(wallTime('2026-12-22T19:30:00Z', 'Asia/Karachi'), '2026-12-23T00:30');
  assert.equal(fromWallTime('2026-03-29T00:30', 'Europe/London'), '2026-03-29T00:30:00.000Z');
  assert.equal(fromWallTime('2026-03-29T09:00', 'Europe/London'), '2026-03-29T08:00:00.000Z');
  for (const zone of ['America/New_York', 'Australia/Lord_Howe', 'Asia/Kathmandu', 'Pacific/Auckland']) {
    for (let day = 1; day < 360; day += 7) {
      const local = `${new Date(Date.UTC(2026, 0, day)).toISOString().slice(0, 10)}T09:15`;
      assert.equal(wallTime(fromWallTime(local, zone), zone), local);
    }
  }
});

test('no location: the app says how to allow it, and older app versions are still sent to the browser', () => {
  for (const problem of ['blocked', 'lost'] as const) {
    const text = placeProblem(true, problem);
    assert.match(text, /settings/);
    assert.match(text, /older version: update it, or open ErpJoy in your phone’s browser/);
    assert.doesNotMatch(placeProblem(false, problem), /app/);
  }
  assert.notEqual(placeProblem(false, 'blocked'), placeProblem(false, 'lost'));
});
