// Excel in and out for spreadsheets, in the browser. The converter is large, so it loads only when it is used.
import { cellsIn, fileName, MAX_CELLS, MAX_FILE_BYTES, openContent, packContent, type SheetTab } from './sheets';

type Format = (format: string, value: number) => string;

// The converter hands numbers over as text, wraps plain text as rich text and leaves out what a cell shows.
// Put right here, or sums skip those cells and the portal and embed codes have nothing to show
function tidy(tabs: SheetTab[], format: Format): SheetTab[] {
  const cell = (v: any) => {
    if (!v || typeof v !== 'object') return v;
    if (v.ct?.t === 'inlineStr') {
      const runs = v.ct.s || [];
      const text = runs.map((run: any) => run.v ?? '').join('');
      return runs.length > 1 ? v : { ...v, ct: { fa: 'General', t: 'g' }, v: text, m: text };
    }
    if (v.v === undefined || v.v === null || v.v === '') return v;
    const type = v.ct?.t;
    const number = (type === 'n' || type === 'd') && Number.isFinite(Number(v.v)) ? Number(v.v) : null;
    return { ...v, v: number ?? v.v, m: v.m ?? (number === null ? String(v.v) : format(v.ct?.fa || 'General', number)) };
  };
  return tabs.map((tab) => ({ ...tab, celldata: (tab.celldata || []).map((x) => ({ ...x, v: cell(x.v) })) }));
}

export async function readExcel(file: File): Promise<SheetTab[]> {
  if (!/\.(xlsx|csv)$/i.test(file.name)) throw new Error('Choose an .xlsx or .csv file. Save older .xls files as .xlsx in Excel first.');
  if (file.size > MAX_FILE_BYTES) throw new Error('That file is over 10 MB. Split it into smaller workbooks.');
  if (/\.csv$/i.test(file.name)) {
    // The converter splits on every comma, even inside quotes, so CSV is read by the app's own reader
    const { parseCsv } = await import('./csv');
    const rows = parseCsv(await file.text());
    const celldata = rows.flatMap((row: string[], r: number) => row.flatMap((text, c) => {
      if (text === '') return [];
      const isNumber = /^-?(0|[1-9]\d{0,14})(\.\d+)?$/.test(text);
      return [{ r, c, v: isNumber ? { v: Number(text), m: text, ct: { fa: 'General', t: 'n' } } : { v: text, m: text, ct: { fa: 'General', t: 'g' } } }];
    }));
    return openContent([{ name: 'Sheet1', celldata }]);
  }
  const { transformExcelToFortune } = await import('@corbe30/fortune-excel');
  let found: SheetTab[] | null = null;
  try {
    await transformExcelToFortune(file, (tabs: SheetTab[]) => { found = tabs; }, () => {}, { current: null });
  } catch (err: any) {
    console.error('Excel file could not be read:', err?.message);
  }
  if (!found || !(found as SheetTab[]).length) throw new Error('That file could not be read. Check that it opens in Excel and has no password.');
  const { update } = await import('@fortune-sheet/core');
  const content = tidy(packContent(found), update as Format);
  if (content.some((tab) => (tab.celldata || []).some((x) => x.r >= 100000 || x.c >= 1000)) || cellsIn(content) > MAX_CELLS) throw new Error('That workbook has too many rows and columns. Delete the ones you don’t use, then try again.');
  return openContent(content);
}

export const gridOf = (tab: SheetTab): any[][] => {
  const cells = tab.celldata || [];
  const rows = cells.reduce((n, x) => Math.max(n, x.r + 1), 1);
  const columns = cells.reduce((n, x) => Math.max(n, x.c + 1), 1);
  const grid: any[][] = Array.from({ length: rows }, () => Array(columns).fill(null));
  cells.forEach(({ r, c, v }) => {
    // A link whose address is missing makes the converter stop, so it goes out as plain text
    const cell = v?.hl && !tab.hyperlink?.[`${v.hl.r}_${v.hl.c}`] ? { ...v, hl: undefined } : v;
    // The converter guesses a date from what the cell shows (05/12 can become 12 May). As a number with its date format it stays exact
    grid[r][c] = cell?.ct?.t === 'd' && typeof cell.v === 'number' ? { ...cell, ct: { ...cell.ct, t: 'n' } } : cell;
  });
  return grid;
};

export async function buildExcel(tabs: SheetTab[]): Promise<Blob> {
  const { transformFortuneToExcel } = await import('@corbe30/fortune-excel');
  const book = { getAllSheets: () => tabs, getSheet: () => tabs[0] };
  const blob = await transformFortuneToExcel({ current: book }, 'xlsx' as any, false);
  const type = 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet';
  const hidden = tabs.filter((tab) => tab.hide).map((tab) => tab.name);
  if (!hidden.length) return new Blob([blob], { type });
  // The converter forgets which sheets are hidden
  const { default: ExcelJS } = await import('exceljs');
  const workbook = new ExcelJS.Workbook();
  await workbook.xlsx.load(await new Blob([blob]).arrayBuffer());
  hidden.forEach((name) => { const sheet = workbook.getWorksheet(name); if (sheet) sheet.state = 'hidden'; });
  return new Blob([await workbook.xlsx.writeBuffer()], { type });
}

// Goes through the company's export rules like every other download. False when they stopped it
export async function downloadExcel(name: string, packed: SheetTab[]): Promise<boolean> {
  const file = `${fileName(name)}.xlsx`;
  const { guardExport, HIDDEN_CELL } = await import('./exportGate');
  const guarded = await guardExport<any>(file, 'xlsx', packed.map(gridOf), () => ({ v: HIDDEN_CELL, m: HIDDEN_CELL }));
  if (!guarded) return false;
  const tabs = packed.map((tab, i) => ({ ...tab, data: guarded.watermark ? [...guarded.sheets[i], [], [{ v: guarded.watermark, m: guarded.watermark }]] : guarded.sheets[i] }));
  const url = URL.createObjectURL(await buildExcel(tabs));
  const a = document.createElement('a');
  a.href = url; a.download = file;
  document.body.appendChild(a); a.click(); a.remove();
  setTimeout(() => URL.revokeObjectURL(url), 2000);
  guarded.done();
  return true;
}
