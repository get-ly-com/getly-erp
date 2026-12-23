import test from 'node:test';
import assert from 'node:assert/strict';
import { nothingToSay, renderMorning, writeNote, whatsappText, type MorningData } from '../lib/morning';

const base: MorningData = {
  company: 'Acme',
  name: 'Sam',
  date: '2026-12-22',
  currency: 'GBP',
  tenant: 't',
  user: 'u',
  cash: [],
  owed: [],
  owed_total: 0,
  overdue_total: 0,
  proposals: [],
  tasks: [],
};
const personal: MorningData = { ...base, scope: 'personal', shifts: [], approvals: [], failed: [] };
const site = 'https://app.example.test';
const approval = { title: 'Ann wants 2 days off', detail: 'Holiday', link: '/saas/hr/leave', since: null };
const late = { title: 'Fix the till', due_date: '2026-12-20', priority: 'high', overdue: true };
const shift = { start: '09:00', end: '17:00', role: 'Baker', location: 'Main shop' };
const make = async (d: MorningData) => {
  const { text } = await writeNote(d);
  return { note: text, ...renderMorning(d, text, {}, site) };
};

test('a personal email has the shift, approvals and tasks, and no company money', async () => {
  const mail = await make({ ...personal, shifts: [shift], approvals: [approval], tasks: [late] });
  assert.match(mail.text, /09:00 to 17:00, Baker, Main shop/);
  assert.match(mail.text, /Ann wants 2 days off/);
  assert.match(mail.text, /Fix the till/);
  assert.ok(mail.html.includes(`${site}/saas/hr/leave`));
  for (const body of [mail.html, mail.text, mail.note])
    assert.doesNotMatch(body, /cash|shortfall|owes? you|customers owe|yes or no/i);
  assert.equal(mail.subject, 'Acme: 1 to approve, 1 task, shift at 09:00');
});

test('a quiet day is skipped for staff, but not for owners', () => {
  assert.equal(nothingToSay(personal), true);
  assert.equal(nothingToSay({ ...personal, tasks: [late] }), false);
  assert.equal(nothingToSay({ ...base, scope: 'company', shifts: [], approvals: [], failed: [] }), false);
  assert.equal(nothingToSay(base), false);
});

test('a part that could not be read is said out loud and is never skipped', async () => {
  const broken = { ...personal, failed: ['approvals'] };
  assert.equal(nothingToSay(broken), false);
  const mail = await make(broken);
  assert.match(mail.text, /couldn’t check all your approvals/);
  assert.doesNotMatch(mail.text, /Nothing is waiting/);
});

test('names and links from the company are made safe', async () => {
  const mail = await make({
    ...personal,
    approvals: [
      { ...approval, title: '<img src=x>', link: 'https://evil.test' },
      { ...approval, link: '//evil.test' },
    ],
  });
  assert.ok(!mail.html.includes('<img'));
  assert.ok(!mail.html.includes('evil.test'));
  assert.ok(!mail.text.includes('evil.test'));
});

test('owners keep the company email and get their approvals in it', async () => {
  const mail = await make({ ...base, scope: 'company', shifts: [], approvals: [approval], failed: [] });
  assert.match(mail.text, /CASH/);
  assert.match(mail.text, /Ann wants 2 days off/);
  assert.equal(mail.subject, 'Acme this morning: 1 to approve');
});

test('before the database change the email is exactly the company one', async () => {
  const mail = await make(base);
  assert.match(mail.text, /CASH/);
  assert.doesNotMatch(mail.text, /YOUR APPROVAL/);
  assert.equal(mail.subject, 'Acme this morning');
});

test('long lists are cut and say how many are left', async () => {
  const mail = await make({
    ...personal,
    approvals: Array.from({ length: 13 }, (_, i) => ({ ...approval, title: `Request ${i + 1}` })),
  });
  assert.match(mail.text, /Request 10\b/);
  assert.doesNotMatch(mail.text, /Request 11/);
  assert.match(mail.text, /3 more on Today/);
});

test('the WhatsApp text sends staff to Today', () => {
  assert.match(
    whatsappText({ ...personal, approvals: [approval] }, 'Hi', site),
    /1 waiting for you: https:\/\/app\.example\.test\/dashboard\/today/,
  );
});
