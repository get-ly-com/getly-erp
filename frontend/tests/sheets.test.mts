import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { test } from 'node:test';
import { byProject, contentKey, embedCode, fileName, folderTree, insideFolder, openContent, packContent, sheetsIn, type SheetRow } from '@/lib/sheets';
// @ts-ignore plain script
import { patchSource, run, SCALES } from '../scripts/patch-fortune-sheet.mjs';

const folder = (id: string, parent_id: string | null) => ({ id, parent_id, name: id, can_delete: true });
const row = (over: Partial<SheetRow>): SheetRow => ({ id: 'a', name: 'Budget', folder_id: null, tags: [], right: 'edit', mine: true, owner: null, updated_at: '', updated_by: null, company_access: 'none', deleted: false, shared: false, outside: false, projects: [], ...over });

test('saving keeps only filled cells and drops what one person selected', () => {
  const [tab] = packContent([{ name: 'A', id: '1', status: 1, luckysheet_select_save: [1], data: [[{ v: 1 }, null], [null, { v: 2, f: '=A1+1' }]] }]);
  assert.deepEqual(tab.celldata, [{ r: 0, c: 0, v: { v: 1 } }, { r: 1, c: 1, v: { v: 2, f: '=A1+1' } }]);
  assert.equal(tab.row, 2);
  assert.ok(!('data' in tab) && !('luckysheet_select_save' in tab) && !('status' in tab));
});
test('saving a sheet that was never opened keeps its cells', () => {
  assert.equal(packContent([{ name: 'B', celldata: [{ r: 0, c: 0, v: { v: 1 } }] }])[0].celldata!.length, 1);
});
test('opening repairs missing names, repeated ids and bad cells, and opens the first visible sheet', () => {
  const out = openContent([{ id: 'x', hide: 1, name: 'H' }, { id: 'x', name: '', celldata: [{ r: 200, c: 30, v: 1 }, { r: -1, c: 0, v: 1 }, { r: 1e9, c: 0, v: 1 }, null] }]);
  assert.notEqual(out[0].id, out[1].id);
  assert.equal(out[1].name, 'Sheet2');
  assert.deepEqual([out[1].celldata!.length, out[1].row, out[1].column], [1, 201, 31]);
  assert.deepEqual(out.map((t) => t.status), [0, 1]);
});
test('opening nothing gives a blank sheet, and a workbook with everything hidden still opens', () => {
  assert.equal(openContent(null).length, 1);
  assert.equal(openContent([{ name: 'A', hide: 1 }])[0].hide, 0);
});
test('open then save then open changes nothing', () => {
  const once = openContent([{ name: 'A', id: 'q', celldata: [{ r: 0, c: 0, v: { v: 'x' } }], hyperlink: {} }]);
  assert.deepEqual(openContent(packContent(once)), once);
});
test('folders come out as a tree and a missing parent never hides one, and a loop never hangs', () => {
  const folders = [folder('b', 'a'), folder('a', null), folder('c', 'b'), folder('d', 'gone')];
  assert.deepEqual(folderTree(folders).map((f) => [f.id, f.depth]), [['a', 0], ['b', 1], ['c', 2], ['d', 0]]);
  assert.deepEqual([...insideFolder(folders, 'b')], ['b', 'c']);
  assert.equal(folderTree([folder('x', 'y'), folder('y', 'x')]).length, 0);
});
test('search looks at names and tags, and a folder shows what is in its sub-folders', () => {
  const folders = [folder('a', null), folder('b', 'a')];
  const rows = [row({ id: '1', folder_id: 'b', tags: ['q1'] }), row({ id: '2', name: 'Costs', mine: false }), row({ id: '3', deleted: true })];
  const ids = (list: SheetRow[]) => list.map((s) => s.id);
  assert.deepEqual(ids(sheetsIn(rows, folders, 'folder:a')), ['1']);
  assert.deepEqual(ids(sheetsIn(rows, folders, 'all', 'budget Q1')), ['1']);
  assert.deepEqual(ids(sheetsIn(rows, folders, 'shared')), ['2']);
  assert.deepEqual(ids(sheetsIn(rows, folders, 'bin')), ['3']);
});
test('groups by project with the rest last', () => {
  const groups = byProject([row({ id: '1' }), row({ id: '2', projects: [{ id: 'p', name: 'Project · Tower' }] })]);
  assert.deepEqual(groups.map((g) => g.name), ['Tower', 'No project']);
});
test('embed code can not be broken out of by a name', () => {
  assert.ok(!embedCode('https://app.example', 'abc', '"><script>').includes('<script>'));
  assert.equal(fileName('Q1/Q2: "plan"'), 'Q1 Q2 plan');
});
test('the editor in node_modules is patched, and a changed package stops the build', () => {
  run();
  for (const file of ['core/dist/index.esm.js', 'core/dist/index.js', 'react/dist/index.esm.js', 'react/dist/index.js']) {
    const text = readFileSync(new URL(`../../node_modules/@fortune-sheet/${file}`, import.meta.url), 'utf8');
    assert.ok(!text.includes('new Function('), `${file} still builds code from text`);
    const raw = text.split('\n').filter((l) => /\.innerHTML = /.test(l) && !/__ejClean\(|box\.innerHTML = html/.test(l));
    assert.deepEqual(raw, [], `${file} still writes raw HTML`);
  }
  assert.throws(() => patchSource('a.innerHTML = b;', 2, 0, 0, 0, 0, 0), /not what was expected/);
});

test('a sheet tab dragged to another place stays there after saving and opening', () => {
  const saved = packContent([{ name: 'A', order: 1, data: [[1]] }, { name: 'B', order: 0, data: [[2]] }]);
  assert.deepEqual(saved.map((t) => t.name), ['B', 'A']);
  assert.deepEqual(openContent(saved).map((t) => [t.name, t.order]), [['B', 0], ['A', 1]]);
});

test('the same content gives the same text whatever order the grid keeps its parts in', () => {
  const cells = [{ r: 0, c: 0, v: { v: 1 } }];
  assert.equal(contentKey(packContent([{ name: 'A', celldata: cells, config: {} }])), contentKey(packContent([{ name: 'A', config: {}, celldata: cells }])));
});

test('content sized to freeze the browser is not opened', () => {
  assert.throws(() => openContent([{ name: 'A', row: 100000, column: 1000 }]), /too many rows/);
  assert.throws(() => openContent([{ name: 'A', celldata: [{ r: 99999, c: 999, v: 1 }] }]), /too many rows/);
});

test('data bars and colour scales use decimals, minus numbers and skip text', () => {
  const { bars, scale } = new Function(`${SCALES}; return { bars: __ejBars, scale: __ejScale };`)();
  const d = [[{ v: 0.25, ct: { t: 'n' } }], [{ v: 0.5, ct: { t: 'n' } }], [{ v: 'Total', ct: { t: 'g' } }], [null], [{ v: 1 }]];
  const all = [{ row: [0, 99999], column: [0, 0] }];
  const plain: any = {};
  bars(plain, all, ['#638ec6', '#ffffff'], d);
  assert.deepEqual(Object.entries(plain).map(([k, x]: any) => [k, x.dataBar.valueLen, x.dataBar.plusLen]), [['0_0', 0.25, 1], ['1_0', 0.5, 1], ['4_0', 1, 1]]);
  const mixed: any = {};
  bars(mixed, all, ['#638ec6'], [[{ v: -5 }], [{ v: 15 }]]);
  assert.deepEqual([mixed['0_0'].dataBar.valueType, mixed['0_0'].dataBar.minusLen, mixed['1_0'].dataBar.plusLen], ['minus', 0.25, 0.75]);
  const coloured: any = { '0_0': { textColor: '#f00' } };
  scale(coloured, all, ['#000000', '#ffffff'], d);
  assert.deepEqual([coloured['0_0'], coloured['4_0'].cellColor], [{ textColor: '#f00', cellColor: 'rgb(255, 255, 255)' }, 'rgb(0, 0, 0)']);
});
