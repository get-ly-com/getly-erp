import test from 'node:test';
import assert from 'node:assert/strict';
import { costOfSalesCodes, flattenAccounts, selfAndBelow, treeRows } from '../lib/accountTree.ts';

const accounts = [
  { id: 's', code: '4000', name: 'Sales', parent_id: null },
  { id: 'h', code: '4010', name: 'Hardware', parent_id: 's' },
  { id: 'l', code: '4011', name: 'Laptops', parent_id: 'h' },
  { id: 'o', code: '4200', name: 'Other income', parent_id: null },
  { id: 'c', code: '5000', name: 'Cost of sales', parent_id: null },
  { id: 'f', code: '5900', name: 'Freight', parent_id: 'c' },
];
const shape = (lines: any[]) => lines.map((l) => `${l.kind}${l.depth} ${l.row.name} ${l.row.amount}`);

test('accounts read in order with sub-accounts under their parent', () => {
  assert.deepEqual(
    flattenAccounts(accounts).map(({ account, depth }) => `${depth}${account.code}`),
    ['04000', '14010', '24011', '04200', '05000', '15900'],
  );
});

test('a sub-account whose parent is filtered out moves to the top', () => {
  assert.deepEqual(
    flattenAccounts(accounts.filter((a) => a.id !== 's'))
      .map(({ depth, account }) => `${depth}${account.code}`)
      .slice(0, 2),
    ['04010', '14011'],
  );
});

test('an account and everything under it is found', () => {
  assert.deepEqual([...selfAndBelow(accounts, 's')].sort(), ['h', 'l', 's']);
});

test('cost of sales includes accounts under 5000', () => {
  assert.deepEqual([...costOfSalesCodes(accounts)].sort(), ['5000', '5100', '5900']);
});

test('rows come back unchanged when nothing has a parent', () => {
  const rows = [
    { account_id: 's', code: '4000', name: 'Sales', amount: 5 },
    { name: 'Earnings', amount: 2 },
  ];
  const lines = treeRows(
    rows,
    accounts.map((a) => ({ ...a, parent_id: null })),
  );
  assert.deepEqual(
    lines.map((l) => l.row),
    rows,
  );
  assert.ok(lines.every((l) => l.kind === 'line' && l.depth === 0));
});

test('parents get a total, and a parent with no figure of its own gets a heading', () => {
  const lines = treeRows(
    [
      { account_id: 's', code: '4000', name: 'Sales', amount: '100.10', previous: 1 },
      { account_id: 'l', code: '4011', name: 'Laptops', amount: 0.2, previous: 2 },
      { account_id: 'o', code: '4200', name: 'Other income', amount: 7 },
    ],
    accounts,
  );
  assert.deepEqual(shape(lines), [
    'line0 Sales 100.10',
    'heading1 Hardware 0',
    'line2 Laptops 0.2',
    'total1 Total Hardware 0.2',
    'total0 Total Sales 100.3',
    'line0 Other income 7',
  ]);
  assert.equal(lines[4].row.previous, 3);
});

test('no figure is lost or counted twice', () => {
  const rows = [
    { account_id: 'l', code: '4011', name: 'Laptops', amount: 3 },
    { account_id: 'gone', code: '9', name: 'Not in the chart', amount: 4 },
    { name: 'Loose', amount: 5 },
  ];
  const sum = treeRows(rows, accounts)
    .filter((l) => l.kind === 'line')
    .reduce((t, l) => t + Number(l.row.amount), 0);
  assert.equal(sum, 12);
});
