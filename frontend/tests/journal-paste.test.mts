import assert from 'node:assert/strict';
import { test } from 'node:test';
import { parseJournalRows } from '../lib/journalPaste.ts';

const accounts = [
  { id: 'cash', code: '1000', name: 'Cash' },
  { id: 'rent', code: '6100', name: 'Rent' }
];

test('reads tab separated rows by code, name, or both', () => {
  const { lines, errors } = parseJournalRows('6100\t1,500.00\t\nCash\t\t1500\n1000 Cash\t2\t', accounts);
  assert.deepEqual(errors, []);
  assert.deepEqual(lines.map((l) => [l.account_id, l.debit, l.credit]), [['rent', '1500', ''], ['cash', '', '1500'], ['cash', '2', '']]);
});

test('skips a header row and blank lines', () => {
  const { lines, errors } = parseJournalRows('Account\tDebit\tCredit\n\n6100\t10\t\n', accounts);
  assert.equal(lines.length, 1);
  assert.deepEqual(errors, []);
});

test('reads comma separated rows with quoted amounts', () => {
  const { lines } = parseJournalRows('6100,"1,200.50",', accounts);
  assert.equal(lines[0].debit, '1200.5');
});

test('reports unknown accounts and bad amounts without guessing', () => {
  const { lines, errors } = parseJournalRows('9999\t10\t\n6100\tten\t\n6100\t5\t5\n6100\t\t', accounts);
  assert.equal(lines.length, 0);
  assert.equal(errors.length, 4);
  assert.match(errors[0], /Row 1.*9999/);
});
