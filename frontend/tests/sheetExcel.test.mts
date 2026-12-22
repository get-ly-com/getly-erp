import { test } from 'node:test';
import assert from 'node:assert/strict';
import { buildExcel, gridOf, readExcel } from '../lib/sheetExcel.ts';
import { openContent, packContent } from '../lib/sheets.ts';

const cell = (tab: any, r: number, c: number) => packContent([tab])[0].celldata!.find((x: any) => x.r === r && x.c === c)?.v as any;

test('a CSV file keeps commas inside quotes, numbers, and codes that start with 0', async () => {
  const [tab] = await readExcel(new File(['Name,Total,Code\n"Smith, J",12.5,007\n'], 'people.csv'));
  assert.equal(cell(tab, 1, 0).v, 'Smith, J');
  assert.equal(cell(tab, 1, 1).v, 12.5);
  assert.equal(cell(tab, 1, 2).v, '007');
});

test('other file types and oversized files are refused in plain words', async () => {
  await assert.rejects(readExcel(new File(['x'], 'old.xls')), /xlsx or .csv/);
  await assert.rejects(readExcel(new File(['x'], 'a.html')), /xlsx or .csv/);
  await assert.rejects(readExcel({ name: 'big.xlsx', size: 11 * 1024 * 1024 } as File), /over 10 MB/);
  await assert.rejects(readExcel(new File(['not a workbook'], 'bad.xlsx')), /could not be read/);
});

test('a workbook sent to Excel and read back keeps values, formulas and bold', async () => {
  const content = [{ name: 'Costs', celldata: [
    { r: 0, c: 0, v: { v: 'Steel', m: 'Steel', bl: 1, ct: { fa: 'General', t: 'g' } } },
    { r: 0, c: 1, v: { v: 20, m: '20', ct: { fa: 'General', t: 'n' } } },
    { r: 0, c: 2, v: { v: 0.25, m: '25%', ct: { fa: '0%', t: 'n' } } },
    { r: 1, c: 1, v: { v: 40, m: '40', f: '=B1*2', ct: { fa: 'General', t: 'n' } } }
  ] }];
  const tabs = openContent(content).map((tab: any) => ({ ...tab, data: [[content[0].celldata[0].v, content[0].celldata[1].v, content[0].celldata[2].v], [null, content[0].celldata[3].v]] }));
  const blob = await buildExcel(tabs);
  const [back] = await readExcel(new File([blob], 'costs.xlsx'));
  assert.equal(back.name, 'Costs');
  assert.equal(cell(back, 0, 0).v, 'Steel');
  assert.equal(cell(back, 0, 0).bl, 1);
  assert.strictEqual(cell(back, 0, 1).v, 20);
  assert.equal(cell(back, 0, 2).m, '25%');
  assert.equal(cell(back, 1, 1).m, '40');
  assert.match(cell(back, 1, 1).f, /B1\*2/);
});

test('dates keep their day whatever way they are shown, and hidden sheets stay hidden', async () => {
  const formats = [['dd/mm/yyyy', '05/12/2026'], ['m/d/yyyy', '12/5/2026'], ['d-mmm-yy', '5-Dec-26']];
  const row = formats.map(([fa, m]) => ({ v: 46361, m, ct: { fa, t: 'd' } }));
  const packed = [{ name: 'Dates', celldata: row.map((v, c) => ({ r: 0, c, v })) }, { name: 'Secret', hide: 1, celldata: [{ r: 0, c: 0, v: { v: 1, m: '1' } }] }];
  const back = await readExcel(new File([await buildExcel(packed.map((tab: any) => ({ ...tab, data: gridOf(tab) })))], 'd.xlsx'));
  formats.forEach(([, shown], c) => { assert.strictEqual(cell(back[0], 0, c).v, 46361); assert.equal(cell(back[0], 0, c).m, shown); });
  assert.equal(back[1].hide, 1);
});
