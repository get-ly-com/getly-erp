import { test } from 'node:test';
import assert from 'node:assert/strict';
import { parseDescription, validateWorkflow } from '@/lib/nlWorkflow';

const ok = (text: string, opts: { me?: string } = {}) => {
  const r = parseDescription(text, opts);
  assert.equal(r.complete, true, `${text} -> not understood: ${JSON.stringify(r.notUnderstood)}`);
  return r.workflow!;
};
const fails = (text: string, hint?: RegExp) => {
  const r = parseDescription(text);
  assert.equal(r.complete, false, `${text} should fail but gave ${JSON.stringify(r.workflow)}`);
  assert.ok(r.notUnderstood.length > 0);
  if (hint) assert.ok(r.notUnderstood.some((x) => hint.test(x)), `${text}: ${JSON.stringify(r.notUnderstood)}`);
  return r;
};

// ---- must parse ----
test('invoice created -> notify admins', () => {
  const w = ok('When an invoice is created, notify every admin');
  assert.equal(w.event_type, 'invoice.created');
  assert.deepEqual(w.conditions, []);
  assert.deepEqual(w.actions, [{ type: 'notify', roles: ['admin'], users: [], title: 'An invoice is created', body: '', link: '' }]);
  assert.equal(w.is_active, false);
});
test('amount threshold with thousands separator', () => {
  const w = ok('When an invoice is created and the amount is over 10,000, tell the owner');
  assert.deepEqual(w.conditions, [{ field: 'amount', op: 'greater_than', value: '10000' }]);
  assert.deepEqual((w.actions[0] as any).roles, ['owner']);
});
test('shorthand "if it is over N"', () => {
  const w = ok('Whenever a bill is entered, if it is over 5000 then alert the accountants');
  assert.equal(w.event_type, 'bill.created');
  assert.deepEqual(w.conditions, [{ field: 'amount', op: 'greater_than', value: '5000' }]);
  assert.deepEqual((w.actions[0] as any).roles, ['accountant']);
});
test('quote accepted -> owners and admins', () => {
  const w = ok('When a quote is accepted, notify owners and admins');
  assert.equal(w.event_type, 'quote.accepted');
  assert.deepEqual((w.actions[0] as any).roles, ['owner', 'admin']);
});
test('customer pays phrasing', () => assert.equal(ok('When a customer pays, let the accountant know').event_type, 'payment.received'));
test('payment comes in', () => assert.equal(ok('When a payment comes in, ping the owner').event_type, 'payment.received'));
test('supplier is paid', () => assert.equal(ok('When a supplier is paid, tell the accountants').event_type, 'payment.made'));
test('stock runs low', () => {
  const w = ok('When stock runs low, notify everyone');
  assert.equal(w.event_type, 'stock.low');
  assert.deepEqual((w.actions[0] as any).roles, ['owner', 'admin', 'accountant', 'member', 'viewer']);
});
test('PO waits for approval', () => assert.equal(ok('When a PO needs approval, notify admins').event_type, 'po.pending'));
test('purchase order approved', () => assert.equal(ok('When a purchase order is approved, tell the members').event_type, 'po.approved'));
test('purchase request rejected', () => assert.equal(ok('When a purchase request is rejected, notify the owner').event_type, 'request.rejected'));
test('field job completed', () => assert.equal(ok('When a field job is completed, notify admins').event_type, 'job.completed'));
test('invoice voided', () => assert.equal(ok('When an invoice is voided notify the owner').event_type, 'invoice.void'));
test('equals condition on a text field', () => {
  const w = ok('When an invoice is sent, only if currency is USD, notify the accountant');
  assert.equal(w.event_type, 'invoice.sent');
  assert.deepEqual(w.conditions, [{ field: 'currency', op: 'equals', value: 'usd' }]);
});
test('two conditions', () => {
  const w = ok('When an invoice is created, if amount is more than 1000 and customer name contains acme, notify admins');
  assert.deepEqual(w.conditions, [{ field: 'amount', op: 'greater_than', value: '1000' }, { field: 'customer_name', op: 'contains', value: 'acme' }]);
});
test('less than and is empty', () => {
  const w = ok('When a quote is sent, if amount is less than 50, notify admins');
  assert.deepEqual(w.conditions, [{ field: 'amount', op: 'less_than', value: '50' }]);
  const w2 = ok('When a bill is approved, if reference is empty, tell the accountant');
  assert.deepEqual(w2.conditions, [{ field: 'reference', op: 'is_empty', value: '' }]);
});
test('quoted message becomes the body', () => {
  const w = ok('When a quote is declined, notify admins saying "Call the customer back"');
  assert.equal((w.actions[0] as any).body, 'Call the customer back');
});
test('webhook action', () => {
  const r = parseDescription('When a sales order is confirmed, send it to https://hooks.example.com/getly');
  assert.equal(r.complete, true, JSON.stringify(r.notUnderstood));
  assert.deepEqual(r.workflow!.actions, [{ type: 'webhook', url: 'https://hooks.example.com/getly' }]);
  assert.ok(r.sensitive.includes('sends company data to another app'));
});
test('notify me uses the signed-in person', () => {
  const w = ok('When a bill is voided, notify me', { me: 'u-1' });
  assert.deepEqual((w.actions[0] as any).users, ['u-1']);
});
test('two actions', () => {
  const w = ok('When a quote is accepted, notify the owner and then send it to https://hooks.example.com/x');
  assert.equal(w.actions.length, 2);
});
test('plain English read-back', () => {
  const r = parseDescription('When an invoice is created and the amount is over 10,000, tell the owner');
  assert.equal(r.plain, 'When an invoice is created, and only if amount is more than 10000, notify every owner in ErpJoy (“An invoice is created”).');
});

// ---- must fail (not understood, never guessed) ----
test('overdue N days is refused', () => fails('When an invoice is overdue 30 days, notify the owner', /overdue/));
test('delays are refused', () => fails('When a quote is sent, after 3 days notify admins', /delays/));
test('email action is refused', () => fails('When an invoice is created, send an email to the customer', /email/));
test('assign is refused', () => fails('When a field job is completed, assign it to Sara', /assign/));
test('create task is refused', () => fails('When a bill is entered, create a task for the accountant', /task/));
test('update status is refused', () => fails('When a payment comes in, update the status to paid', /status/));
test('delete is refused and flagged sensitive', () => {
  const r = fails('When an invoice is voided, delete it', /delet/);
  assert.ok(r.sensitive.includes('mentions deleting'));
});
test('payroll is refused', () => fails('When a timesheet is approved, run payroll', /payroll/));
test('paying is refused', () => fails('When a bill is approved, pay the supplier', /money/));
test('unknown event is refused', () => fails('When a customer signs up, notify admins', /not a known event/));
test('unknown status for a known record', () => fails('When an invoice is printed, notify admins', /not a known event/));
test('unknown audience is not guessed', () => fails('When a quote is accepted, notify the sales managers'));
test('schedule is refused', () => fails('Every Monday notify admins about open quotes', /schedule/));
test('no action is refused', () => fails('When an invoice is created', /what to do/));
test('empty text', () => fails('   ', /empty/));
test('http webhook is refused', () => fails('When a quote is sent, send it to http://hooks.example.com/x'));
test('all customers flagged sensitive', () => {
  const r = parseDescription('When a quote is sent, email all customers');
  assert.equal(r.complete, false);
  assert.ok(r.sensitive.includes('mentions sending to all customers'));
});
test('non-numeric threshold is refused', () => fails('When an invoice is created, if amount is more than lots, notify admins', /condition/));

// ---- AI output goes through the same vocabulary ----
test('validateWorkflow rejects invented events, ops and actions', () => {
  const r = validateWorkflow({ event_type: 'invoice.overdue', conditions: [{ field: 'days', op: 'between', value: '1-5' }], actions: [{ type: 'email', to: 'x' }] }, 'x');
  assert.equal(r.complete, false);
  assert.equal(r.workflow, null);
  assert.equal(r.notUnderstood.length, 3);
});
test('validateWorkflow accepts a valid candidate and rejects unknown people', () => {
  const good = validateWorkflow({ event_type: 'quote.accepted', conditions: [], actions: [{ type: 'notify', roles: ['admin'], users: [] }] }, 'x', { memberIds: ['a'] });
  assert.equal(good.complete, true);
  const bad = validateWorkflow({ event_type: 'quote.accepted', conditions: [], actions: [{ type: 'notify', roles: [], users: ['zzz'] }] }, 'x', { memberIds: ['a'] });
  assert.equal(bad.complete, false);
});
