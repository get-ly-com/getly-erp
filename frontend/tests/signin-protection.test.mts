import { test } from 'node:test';
import assert from 'node:assert/strict';
import { blockable, endOfDay, minutesText } from '../lib/signinProtection.ts';

test('writes minutes as days, hours and minutes', () => {
  assert.equal(minutesText(1), '1 minute');
  assert.equal(minutesText(15), '15 minutes');
  assert.equal(minutesText(90), '1 hour 30 minutes');
  assert.equal(minutesText(1440), '1 day');
  assert.equal(minutesText(10080), '7 days');
  assert.equal(minutesText(0), '0 minutes');
});

test('a block with an end date lasts through that day, and no date means no end', () => {
  const end = endOfDay('2027-01-31');
  assert.equal(new Date(end as string).getDate(), 31);
  assert.equal(new Date(end as string).getHours(), 23);
  assert.equal(endOfDay(''), null);
  assert.equal(endOfDay('nonsense'), null);
});

const members = [
  { user_id: 'o', email: 'o@x', role: 'owner' }, { user_id: 'a', email: 'a@x', role: 'admin' },
  { user_id: 'b', email: 'b@x', role: 'admin' }, { user_id: 'v', email: 'v@x', role: 'viewer' }
];
const ids = (my_id: string, my_role: 'owner' | 'admin') => blockable({ members, my_id, my_role }).map((m) => m.user_id);

test('an owner can block admins and staff but no owner', () => assert.deepEqual(ids('o', 'owner'), ['a', 'b', 'v']));
test('an admin can block staff only, never another admin or themselves', () => assert.deepEqual(ids('a', 'admin'), ['v']));
