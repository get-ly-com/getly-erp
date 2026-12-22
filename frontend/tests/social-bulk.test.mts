// Run: node --import ./tests/_alias.mjs --test tests/social-bulk.test.mts (from frontend/)
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { BULK_SAMPLE, checkRows, matchAccounts, parseCsv, parseWhen, rowsFromCsv, toImportRows } from '@/lib/socialBulk';

const ACCOUNTS = [
  { id: 'a1', platform: 'x', handle: '@cafenour' },
  { id: 'a2', platform: 'linkedin', handle: 'Cafe Nour Ltd' },
  { id: 'a3', platform: 'facebook', handle: 'Cafe Nour' },
  { id: 'a4', platform: 'pinterest', handle: 'cafenour / Recipes' },
  { id: 'a5', platform: 'youtube', handle: 'Cafe Nour TV' },
  { id: 'a6', platform: 'x', handle: '@old', is_active: false }
];

test('parseCsv handles quotes, doubled quotes, new lines in cells and CRLF', () => {
  const rows = parseCsv('a,b\r\n"x, y","say ""hi""\nthere"\r\n\r\n1,2');
  assert.deepEqual(rows, [['a', 'b'], ['x, y', 'say "hi"\nthere'], ['1', '2']]);
});

test('parseCsv picks semicolons or tabs when the header uses them', () => {
  assert.deepEqual(parseCsv('a;b\n1;2'), [['a', 'b'], ['1', '2']]);
  assert.deepEqual(parseCsv('a\tb\n1\t2'), [['a', 'b'], ['1', '2']]);
});

test('rowsFromCsv maps header words and reports unknown columns', () => {
  const { rows, error, ignored } = rowsFromCsv('Caption,Platforms,Date,Colour\nHello,x,2026-12-24 09:30,red');
  assert.equal(error, null);
  assert.deepEqual(ignored, ['Colour']);
  assert.equal(rows[0].text, 'Hello');
  assert.equal(rows[0].accounts, 'x');
  assert.equal(rows[0].scheduled_at, '2026-12-24 09:30');
});

test('rowsFromCsv needs text and accounts columns and at most 200 rows', () => {
  assert.match(rowsFromCsv('title\nHello').error!, /accounts/);
  assert.match(rowsFromCsv('accounts\nx').error!, /text/);
  assert.match(rowsFromCsv('text').error!, /at least one/);
  const many = ['text,accounts', ...Array.from({ length: 201 }, (_, i) => `p${i},x`)].join('\n');
  assert.match(rowsFromCsv(many).error!, /200/);
});

test('parseWhen reads local and ISO times and refuses others', () => {
  assert.equal(parseWhen(''), '');
  assert.equal(parseWhen('2026-12-24 09:30'), new Date(2026, 11, 24, 9, 30).toISOString());
  assert.equal(parseWhen('2026-12-24'), new Date(2026, 11, 24, 9, 0).toISOString());
  assert.equal(parseWhen('2026-12-24T09:30:00Z'), '2026-12-24T09:30:00.000Z');
  assert.equal(parseWhen('24/12/2026'), null);
  assert.equal(parseWhen('2026-02-31 10:00'), null);
  assert.equal(parseWhen('2026-12-24 25:00'), null);
});

test('matchAccounts uses handles, platform ids and names, and skips turned-off accounts', () => {
  const r = matchAccounts('cafenour, LinkedIn; old', ACCOUNTS);
  assert.deepEqual(r.matched.map((a) => a.id).sort(), ['a1', 'a2']);
  assert.deepEqual(r.unknown, ['old']);
  assert.deepEqual(matchAccounts('x', ACCOUNTS).matched.map((a) => a.id), ['a1']);
});

test('checkRows finds errors and warnings before saving', () => {
  const now = new Date(2026, 11, 1);
  const [ok, long, bad, pin, yt] = checkRows([
    { title: 'Menu', text: 'Soup', accounts: 'x', scheduled_at: '2026-12-24 09:30', link_url: '', campaign: '', tags: '', notes: '' },
    { title: '', text: 'y'.repeat(281), accounts: 'x, facebook', scheduled_at: '', link_url: '', campaign: '', tags: '', notes: '' },
    { title: '', text: '', accounts: 'tiktok', scheduled_at: 'soon', link_url: 'http://a.b', campaign: '', tags: '', notes: '' },
    { title: 'Pin', text: 'Recipe', accounts: 'pinterest', scheduled_at: '2026-11-01 10:00', link_url: '', campaign: '', tags: '', notes: '' },
    { title: 'Clip', text: 'Watch', accounts: 'youtube', scheduled_at: '2026-12-24', link_url: '', campaign: '', tags: '', notes: '' }
  ], ACCOUNTS, now);
  assert.deepEqual(ok.errors, []);
  assert.equal(ok.line, 2);
  assert.deepEqual(long.errors, ['X allows 280 characters and this is 281.']);
  assert.ok(!long.warnings.includes('No date: saved as a draft')); // only said when the row can be saved
  assert.equal(bad.errors.length, 4);
  assert.ok(pin.warnings.some((w) => /need an image/.test(w)));
  assert.ok(pin.errors.includes('This date has passed'));
  assert.ok(yt.warnings.some((w) => /YouTube needs/.test(w)));
  assert.equal(toImportRows([ok, long, bad, pin]).length, 1); // a wrong year must not post everything at once
  assert.equal(toImportRows([ok])[0].scheduled_at, new Date(2026, 11, 24, 9, 30).toISOString());
});

test('a row counts its link, like the planner does', () => {
  const row = { title: 'T', accounts: 'x', scheduled_at: '', campaign: '', tags: '', notes: '', text: 'y'.repeat(270) };
  assert.deepEqual(checkRows([{ ...row, link_url: '' }], ACCOUNTS)[0].errors, []);
  assert.match(checkRows([{ ...row, link_url: 'https://shop.example/a' }], ACCOUNTS)[0].errors[0], /X allows 280 characters.*with the link/);
});

test('the sample CSV reads cleanly', () => {
  const { rows, error } = rowsFromCsv(BULK_SAMPLE);
  assert.equal(error, null);
  assert.equal(rows.length, 2);
  assert.equal(rows[0].tags, 'menu, food');
});
