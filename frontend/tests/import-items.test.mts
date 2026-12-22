import { test } from 'node:test';
import assert from 'node:assert/strict';
import { buildItem, categoryPath, ITEM_EXAMPLE, ITEM_FIELDS, itemPlanTotals, mergeRows, planItems } from '../lib/importItems.ts';

const from = (row: Record<string, string>) => (key: string) => row[key] || '';
const LISTS = {
  categories: [
    { id: 'c1', name: 'Clothing', path: 'Clothing', parent_id: null },
    { id: 'c2', name: 'Shirts', path: 'Clothing / Shirts', parent_id: 'c1' },
    { id: 'c4', name: 'Sale', path: 'Sale', parent_id: null }
  ],
  suppliers: [{ id: 's1', name: 'Acme Ltd' }],
  places: [
    { id: 'p1', name: 'Main', active: true, is_main: true }, { id: 'p2', name: 'North', active: true },
    { id: 'p3', name: 'Old shed', active: false }, { id: 'p4', name: 'Twin', active: true }, { id: 'p5', name: 'twin', active: true }
  ],
  barcodes: new Map([['501', 'a-1']])
};
const build = (row: Record<string, string>) => buildItem(from({ name: 'Lamp', sku: 'L-1', ...row }), LISTS);

test('reads a full row', () => {
  const { body, key, problem } = build({ barcode: '777', category: 'Clothing > Shirts', supplier: 'acme ltd', price: '1,234.50', unit_cost: '0.125', stock: '1,200', warehouse: 'north', unit: 'pcs', reorder_level: '5', reorder_to: '20', tags: 'a, b;c', photo: 'https://x.test/a.jpg' });
  assert.equal(problem, undefined);
  assert.equal(key, 'l-1');
  assert.deepEqual(body, {
    item: { sku: 'L-1', name: 'Lamp', price: 1234.5, reorder_level: 5, reorder_to: 20, barcode: '777', unit: 'pcs', vendor_id: 's1' },
    category: ['Clothing', 'Shirts'],
    stock: [{ quantity: 1200, unit_cost: 0.125, location_id: 'p2', place: 'North' }],
    tags: ['a', 'b', 'c'], photos: ['https://x.test/a.jpg'], cost: 0.125
  });
});

test('a name and SKU are enough, and stock goes to the main warehouse', () => {
  assert.deepEqual(build({}).body.stock, []);
  assert.equal(build({}).body.item.price, null);
  assert.deepEqual(build({ stock: '10.00' }).body.stock, [{ quantity: 10, unit_cost: null, location_id: 'p1', place: 'Main' }]);
});

test('says why a row is refused', () => {
  const cases: [Record<string, string>, RegExp][] = [
    [{ name: '' }, /No item name/], [{ sku: '' }, /No SKU/], [{ price: 'abc' }, /price "abc"/], [{ price: '1.234' }, /two decimals/], [{ price: '-5' }, /below zero/],
    [{ stock: '2.5' }, /whole number/], [{ stock: '-3' }, /below zero/], [{ stock: '10.000' }, /whole number/], [{ unit_cost: 'x' }, /cost "x"/], [{ reorder_level: '1.5' }, /reorder level/],
    [{ stock: '1', warehouse: 'Nowhere' }, /isn't one of your warehouses/], [{ stock: '1', warehouse: 'Old shed' }, /archived/], [{ stock: '1', warehouse: 'Twin' }, /more than one/],
    [{ supplier: 'Nobody' }, /isn't one of your suppliers/], [{ barcode: '501' }, /already on SKU A-1/], [{ barcode: '5.01235E+12' }, /shortened the barcode/], [{ photo: 'http://x.test/a.jpg' }, /https/],
    [{ photo: Array.from({ length: 10 }, (_, n) => `https://x.test/${n}`).join(' ') }, /up to 9/]
  ];
  for (const [row, why] of cases) assert.match(buildItem(from({ name: 'Lamp', sku: 'L-1', ...row }), LISTS).problem || '', why, JSON.stringify(row));
  assert.equal(buildItem(from({ name: 'Lamp', sku: 'A-1', barcode: '501' }), LISTS).problem, undefined, 'the same item keeps its own barcode');
});

test('categories: how a path is written', () => {
  assert.deepEqual(categoryPath('All / Clothing / Shirts'), ['Clothing', 'Shirts']);
  assert.deepEqual(categoryPath('Clothing:Shirts'), ['Clothing', 'Shirts']);
  assert.deepEqual(categoryPath('Nuts/Bolts'), ['Nuts/Bolts']);
});

test('rows of one item: stock from each, empty details filled in, the cost shared both ways', () => {
  const first = build({ stock: '5', tags: 'a' }).body;
  const both = mergeRows(first, build({ stock: '3', warehouse: 'North', unit_cost: '4.00', tags: 'a, b', category: 'Sale', price: '9' }).body);
  assert.deepEqual(both.stock.map((row) => [row.location_id, row.quantity, row.unit_cost]), [['p1', 5, 4], ['p2', 3, 4]]);
  assert.deepEqual([both.tags, both.category, both.item.price], [['a', 'b'], ['Sale'], 9]);
  assert.equal(first.stock.length, 1, 'the first row is not changed');
  assert.equal(mergeRows(build({ unit_cost: '7.00' }).body, build({ stock: '3' }).body).stock[0].unit_cost, 7);
});

test('totals for the check step', () => {
  const totals = itemPlanTotals([build({ stock: '3', unit_cost: '1.50', category: 'Lighting' }).body, build({ stock: '2', category: 'Lighting' }).body, build({ unit_cost: '4.00', category: 'Clothing' }).body], LISTS.categories);
  assert.deepEqual(totals, { units: 5, value: 4.5, uncosted: 1, costUnused: 1, newCategories: ['Lighting'] });
});

test('the example file imports as it is', () => {
  const [, ...rows] = ITEM_EXAMPLE;
  for (const row of rows) {
    const cells = Object.fromEntries(ITEM_FIELDS.map(({ key }, n) => [key, row[n]]));
    assert.equal(row.length, ITEM_FIELDS.length);
    assert.equal(buildItem(from(cells), LISTS).problem, undefined);
  }
});

const plan = (rows: Record<string, string>[], existing: string[] = []) => planItems(rows.map((row) => from({ name: 'Lamp', ...row })), LISTS, new Set(existing));

test('plan: new, already here, repeats and problems', () => {
  const { add, duplicates, failed } = plan([
    { sku: 'N1', stock: '5' }, { sku: 'n1', stock: '2', warehouse: 'North' }, { sku: 'N1', tags: 'x' }, { sku: 'OLD' }, { sku: 'N2', price: 'x' }, { sku: '' }
  ], ['old']);
  assert.deepEqual(add.map(({ rows, body }) => [rows, body.stock.length, body.tags]), [[[0, 1, 2], 2, ['x']]]);
  assert.deepEqual(duplicates.map(({ index }) => index), [3]);
  assert.deepEqual(failed.map(({ index }) => index), [4, 5]);
});

test('plan: a problem on one row holds back every row of that item, in either order', () => {
  for (const rows of [[{ sku: 'H', stock: '5' }, { sku: 'H', stock: '1', warehouse: 'Nowhere' }], [{ sku: 'H', stock: '1', warehouse: 'Nowhere' }, { sku: 'h', stock: '5' }]]) {
    const { add, failed } = plan(rows);
    assert.equal(add.length, 0);
    assert.deepEqual(failed.map(({ index }) => index), [0, 1]);
  }
});

test('plan: a barcode used by two items in the file is refused, and the saved list is not changed', () => {
  const { add, failed } = plan([{ sku: 'B1', barcode: '900' }, { sku: 'B2', barcode: '900' }]);
  assert.equal(add.length, 1);
  assert.match(failed[0].reason, /already on SKU B1/);
  assert.equal(LISTS.barcodes.size, 1);
});

test('plan: stock for the same warehouse twice is refused, never dropped', () => {
  const { add, duplicates, failed } = plan([{ sku: 'A', stock: '30' }, { sku: 'A', stock: '20', warehouse: 'Main' }, { sku: 'B' }]);
  assert.deepEqual([add.map(({ key }) => key), duplicates.length, failed.map(({ index }) => index)], [['b'], 0, [0, 1]]);
  assert.match(failed[1].reason, /Main on more than one row/);
});

test('plan: a category name can only be in one place', () => {
  const at = (...paths: string[]) => plan(paths.map((category, n) => ({ sku: `S${n}`, category })));
  assert.deepEqual(at('shirts', 'clothing / SHIRTS', 'Clothing').add.map(({ body }) => body.category), [['Clothing', 'Shirts'], ['Clothing', 'Shirts'], ['Clothing']]);
  assert.match(at('Kids / Shirts').failed[0].reason, /"Shirts" is already used by "Clothing \/ Shirts"/);
  assert.match(at('Shirts / Linen').failed[0].reason, /already used/);
  assert.match(at('Men / Hats', 'Women / Hats').failed[0].reason, /"Men \/ Hats"/);
  assert.match(at('Hats / hats').failed[0].reason, /same name twice/);
  assert.deepEqual(at('Men / Hats', 'Hats', 'Men').add.map(({ body }) => body.category), [['Men', 'Hats'], ['Men', 'Hats'], ['Men']]);
});
