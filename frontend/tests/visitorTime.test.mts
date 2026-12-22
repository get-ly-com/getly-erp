import assert from 'node:assert/strict';
import { test } from 'node:test';
import { guestLimit, localTime } from '../lib/visitorTime.ts';

test('no second time when the visitor is in the company time zone', () => {
  assert.equal(localTime('2027-01-05T10:00:00Z', 'Asia/Dubai', 'Asia/Dubai'), null);
});
test('no second time when two zones show the same clock', () => {
  assert.equal(localTime('2027-01-05T10:00:00Z', 'Europe/London', 'UTC'), null);
});
test('shows the visitor time, and the next day when it differs', () => {
  assert.deepEqual(localTime('2027-01-05T10:00:00Z', 'Europe/London', 'Asia/Karachi'), { date: '2027-01-05', time: '15:00' });
  assert.deepEqual(localTime('2027-01-05T22:30:00Z', 'Europe/London', 'Asia/Dubai'), { date: '2027-01-06', time: '02:30' });
});
test('midnight is 00:00, not 24:00', () => {
  assert.equal(localTime('2027-01-05T20:00:00Z', 'Europe/London', 'Asia/Dubai')?.time, '00:00');
});
test('an unknown zone is ignored', () => {
  assert.equal(localTime('2027-01-05T10:00:00Z', 'Europe/London', 'Mars/Base'), null);
});
test('guests are limited by the service and by the places left', () => {
  assert.equal(guestLimit(3, 2), 1);
  assert.equal(guestLimit(3, null), 3);
  assert.equal(guestLimit(3, 1), 0);
  assert.equal(guestLimit(undefined, 10), 0);
});
