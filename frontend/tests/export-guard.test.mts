import { test } from 'node:test';
import assert from 'node:assert/strict';
import {
  sensitiveColumns, kindFromName, kindFromValues, maskColumns, watermarkLine, limitVerdict, columnsToMask, DEFAULT_RULES, HIDDEN,
  type ExportRules
} from '@/lib/exportGuard';

const rows = [
  ['Name', 'Contact', 'Mobile', 'Basic salary', 'IBAN', 'Notes', 'Amount'],
  ['Ali', 'ali@example.com', '+971 50 123 4567', 12000, 'GB82 WEST 1234 5698 7654 32', 'paid', 100],
  ['Sara', 'sara@example.com', '', 9000, 'GB82WEST12345698765432', '', 200]
];

test('finds sensitive columns by name and by value', () => {
  assert.deepEqual(sensitiveColumns(rows), { Contact: 'EMAIL', Mobile: 'PHONE', 'Basic salary': 'SALARY', IBAN: 'IBAN' });
});

test('names: national ids, bank accounts, nothing for plain columns', () => {
  assert.equal(kindFromName('Emirates ID'), 'ID');
  assert.equal(kindFromName('Bank account number'), 'IBAN');
  assert.equal(kindFromName('Customer'), null);
  assert.equal(kindFromName('Amount'), null);
});

test('values: a few stray emails in a notes column do not mark it', () => {
  assert.equal(kindFromValues(['ok', 'call later', 'x@y.com', 'fine', 'done', 'n/a', 'ok', 'ok', 'ok', 'ok']), null);
  assert.equal(kindFromValues(['784-1990-1234567-1', '784-1985-7654321-2']), 'ID');
  assert.equal(kindFromValues([100, 250.5, '1,000']), null);
});

test('masking hides only the named columns, keeps header and empty cells, leaves input unchanged', () => {
  const out = maskColumns(rows, ['Contact', 'IBAN'], () => HIDDEN);
  assert.deepEqual(out[0], rows[0]);
  assert.equal(out[1][1], HIDDEN);
  assert.equal(out[1][4], HIDDEN);
  assert.equal(out[1][0], 'Ali');
  assert.equal(out[2][2], '');
  assert.equal(rows[1][1], 'ali@example.com');
});

test('masking works on Excel cells with {v}', () => {
  const x = [[{ v: 'Email', bold: true }, { v: 'Total' }], [{ v: 'a@b.co' }, { v: 5 }]];
  const out = maskColumns(x, ['Email'], () => ({ v: HIDDEN }));
  assert.deepEqual(out[1], [{ v: HIDDEN }, { v: 5 }]);
});

test('defaults allow everything and hide nothing', () => {
  assert.deepEqual(limitVerdict(DEFAULT_RULES, 'viewer', 1_000_000, 5_000_000), { decision: 'allow', reason: null });
  assert.deepEqual(columnsToMask(DEFAULT_RULES, 'viewer', { Contact: 'EMAIL' }), []);
});

const rules: ExportRules = { ...DEFAULT_RULES, export_roles: ['owner', 'admin', 'accountant'], max_rows_per_export: 100,
  max_rows_per_day: 1000, sensitive_kinds: ['EMAIL', 'SALARY'], unmasked_roles: ['owner', 'admin'] };

test('limits: role, per export, per day, approve vs block, owner exempt', () => {
  assert.equal(limitVerdict(rules, 'viewer', 1).decision, 'block');
  assert.equal(limitVerdict(rules, 'accountant', 100).decision, 'allow');
  assert.equal(limitVerdict(rules, 'accountant', 101).decision, 'needs_approval');
  assert.equal(limitVerdict(rules, 'accountant', 50, 960).decision, 'needs_approval');
  assert.match(limitVerdict(rules, 'accountant', 50, 960).reason || '', /daily limit/);
  assert.equal(limitVerdict({ ...rules, over_limit: 'block' }, 'accountant', 101).decision, 'block');
  assert.equal(limitVerdict(rules, 'owner', 10_000_000, 10_000_000).decision, 'allow');
});

test('columns to mask depend on role', () => {
  const s = { Contact: 'EMAIL', Mobile: 'PHONE', Pay: 'SALARY' } as const;
  assert.deepEqual(columnsToMask(rules, 'accountant', s), ['Contact', 'Pay']);
  assert.deepEqual(columnsToMask(rules, 'admin', s), []);
  assert.deepEqual(columnsToMask(rules, 'owner', s), []);
});

test('watermark names the person and the time', () => {
  assert.equal(watermarkLine('a@b.co', new Date('2026-12-18T09:30:00Z')),
    'Exported by a@b.co on 2026-12-18 09:30 UTC. Company data: do not share outside the company.');
});
