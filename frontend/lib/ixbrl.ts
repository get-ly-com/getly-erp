// Inline XBRL 1.1 generator (IFRS Accounting Taxonomy) for ESEF and UK filings.
// Pure functions with no browser dependencies so they can be tested in Node.

export const IFRS_ENTRY_POINT = 'https://xbrl.ifrs.org/taxonomy/2024-03-27/full_ifrs_entry_point_2024-03-27.xsd';
export const IFRS_NS = 'https://xbrl.ifrs.org/taxonomy/2024-03-27/ifrs-full';

export type ContextKey = 'D0' | 'D1' | 'I0' | 'I1' | 'I2';
export type Context = { type: 'duration'; start: string; end: string } | { type: 'instant'; date: string };
export type Fact = {
  concept: string; label: string; statement: 'fp_assets' | 'fp_liabilities' | 'fp_equity' | 'pl';
  balance: 'debit' | 'credit'; sort_order: number; values: Partial<Record<ContextKey, number>>;
};
export type Entity = {
  lei: string | null; legal_name: string | null; country: string | null; currency: string;
  decimals: number; framework: 'esef' | 'uk';
};
export type IxbrlInput = { entity: Entity; contexts: Record<ContextKey, Context>; facts: Fact[] };

export function esc(s: unknown): string {
  return String(s ?? '').replace(/[&<>"']/g, (c) => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c] as string));
}

function fmtNum(v: number, decimals: number): string {
  const d = Math.max(0, decimals);
  const abs = Math.abs(v);
  const fixed = decimals < 0 ? (Math.round(abs / 10 ** -decimals) * 10 ** -decimals).toFixed(0) : abs.toFixed(d);
  const [i, f] = fixed.split('.');
  return i.replace(/\B(?=(\d{3})+(?!\d))/g, ',') + (f ? '.' + f : '');
}

// One ix:nonFraction. Value is always shown as an absolute number; negatives carry sign="-" and brackets.
export function nonFraction(name: string, ctx: ContextKey, unit: string, value: number, decimals: number): string {
  const neg = value < 0;
  const tag = `<ix:nonFraction name="${esc(name)}" contextRef="${ctx}" unitRef="${esc(unit)}" decimals="${decimals}" scale="0" format="ixt:num-dot-decimal"${neg ? ' sign="-"' : ''}>${fmtNum(value, decimals)}</ix:nonFraction>`;
  return neg ? `(${tag})` : tag;
}

function contextXml(id: ContextKey, c: Context, lei: string): string {
  const period = c.type === 'duration'
    ? `<xbrli:startDate>${esc(c.start)}</xbrli:startDate><xbrli:endDate>${esc(c.end)}</xbrli:endDate>`
    : `<xbrli:instant>${esc(c.date)}</xbrli:instant>`;
  return `<xbrli:context id="${id}"><xbrli:entity><xbrli:identifier scheme="http://standards.iso.org/iso/17442">${esc(lei)}</xbrli:identifier></xbrli:entity><xbrli:period>${period}</xbrli:period></xbrli:context>`;
}

const sum = (fs: Fact[], k: ContextKey) => fs.reduce((s, f) => s + Number(f.values[k] || 0), 0);
const val = (fs: Fact[], concept: string, k: ContextKey) => Number(fs.find((f) => f.concept === concept)?.values[k] || 0);

export function buildIxbrl(input: IxbrlInput): string {
  const { entity: e, contexts: cx, facts } = input;
  const lei = e.lei || '00000000000000000000';
  const unit = 'u_' + e.currency.replace(/[^A-Z]/g, '');
  const dec = e.decimals;
  const name = e.legal_name || 'Reporting entity';
  const pl = facts.filter((f) => f.statement === 'pl');
  const assets = facts.filter((f) => f.statement === 'fp_assets');
  const liabs = facts.filter((f) => f.statement === 'fp_liabilities');
  const equity = facts.filter((f) => f.statement === 'fp_equity');
  const nf = (c: string, k: ContextKey, v: number) => nonFraction(c, k, unit, v, dec);
  const dateOf = (k: ContextKey) => { const c = cx[k]; return c.type === 'instant' ? c.date : c.end; };

  const row = (label: string, cells: string[], cls = '') =>
    `<tr${cls ? ` class="${cls}"` : ''}><td>${esc(label)}</td>${cells.map((c) => `<td class="num">${c}</td>`).join('')}</tr>`;
  const head = (a: string, b: string) => `<tr><th></th><th class="num">${esc(a)}</th><th class="num">${esc(b)}</th></tr>`;

  // P&L: debit concepts are expenses, presented as negatives in the face statement but tagged as positive
  // values of an expense concept, so the tag shows the absolute and the brackets are outside the tag.
  const plRow = (f: Fact) => {
    const cell = (k: ContextKey) => {
      const v = Number(f.values[k] || 0);
      const tag = nf(f.concept, k, v);
      return f.balance === 'debit' && v > 0 ? `(${tag})` : tag;
    };
    return row(f.label, [cell('D0'), cell('D1')]);
  };
  const profit = (k: ContextKey) => pl.reduce((s, f) => s + (f.balance === 'credit' ? 1 : -1) * Number(f.values[k] || 0), 0);

  const fpRows = (fs: Fact[]) => fs.map((f) => row(f.label, [nf(f.concept, 'I0', Number(f.values.I0 || 0)), nf(f.concept, 'I1', Number(f.values.I1 || 0))])).join('');
  const eqTotal = (k: ContextKey) => sum(equity, k);
  const cash = (k: ContextKey) => val(assets, 'ifrs-full:CashAndCashEquivalents', k);

  const soce = (open: ContextKey, dur: ContextKey, close: ContextKey) => {
    const other = eqTotal(close) - eqTotal(open) - profit(dur);
    return row(`Equity at ${dateOf(open)}`, [nf('ifrs-full:Equity', open, eqTotal(open))])
      + row('Profit (loss) for the period', [nf('ifrs-full:ProfitLoss', dur, profit(dur))])
      + row('Other changes in equity (capital, dividends, other comprehensive income)', [nf('ifrs-full:IncreaseDecreaseThroughOtherChangesEquity', dur, other)])
      + row('Total increase (decrease) in equity', [nf('ifrs-full:ChangesInEquity', dur, eqTotal(close) - eqTotal(open))])
      + row(`Equity at ${dateOf(close)}`, [nf('ifrs-full:Equity', close, eqTotal(close))], 'total');
  };

  const contexts = (Object.keys(cx) as ContextKey[]).map((k) => contextXml(k, cx[k], lei)).join('');
  const title = `${name} annual financial report ${dateOf('I0')}`;

  return `<?xml version="1.0" encoding="UTF-8"?>
<html xmlns="http://www.w3.org/1999/xhtml" xmlns:ix="http://www.xbrl.org/2013/inlineXBRL" xmlns:ixt="http://www.xbrl.org/inlineXBRL/transformation/2020-02-12" xmlns:xbrli="http://www.xbrl.org/2003/instance" xmlns:link="http://www.xbrl.org/2003/linkbase" xmlns:xlink="http://www.w3.org/1999/xlink" xmlns:iso4217="http://www.xbrl.org/2003/iso4217" xmlns:xbrldi="http://xbrl.org/2006/xbrldi" xmlns:ifrs-full="${IFRS_NS}" xml:lang="en">
<head>
<meta http-equiv="Content-Type" content="text/html; charset=UTF-8"/>
<title>${esc(title)}</title>
<style type="text/css">body{font-family:Arial,sans-serif;margin:2em;color:#111}table{border-collapse:collapse;margin:1em 0 2em;min-width:60%}td,th{padding:4px 10px;border-bottom:1px solid #ddd}.num{text-align:right}tr.total td{font-weight:bold;border-top:2px solid #111}h2{margin-top:2em}</style>
</head>
<body>
<div style="display:none">
<ix:header>
<ix:hidden>
<ix:nonNumeric name="ifrs-full:NameOfReportingEntityOrOtherMeansOfIdentification" contextRef="D0">${esc(name)}</ix:nonNumeric>
<ix:nonNumeric name="ifrs-full:DomicileOfEntity" contextRef="D0">${esc(e.country || '')}</ix:nonNumeric>
<ix:nonNumeric name="ifrs-full:DescriptionOfPresentationCurrency" contextRef="D0">${esc(e.currency)}</ix:nonNumeric>
</ix:hidden>
<ix:references>
<link:schemaRef xlink:type="simple" xlink:href="${IFRS_ENTRY_POINT}"/>
</ix:references>
<ix:resources>
${contexts}
<xbrli:unit id="${unit}"><xbrli:measure>iso4217:${esc(e.currency)}</xbrli:measure></xbrli:unit>
</ix:resources>
</ix:header>
</div>
<h1>${esc(name)}</h1>
<p>LEI ${esc(lei)}. Financial statements for the period ${esc((cx.D0 as any).start)} to ${esc((cx.D0 as any).end)}, prepared under IFRS. Amounts in ${esc(e.currency)}.</p>

<h2>Statement of financial position</h2>
<table>${head(dateOf('I0'), dateOf('I1'))}
${fpRows(assets)}
${row('Total assets', [nf('ifrs-full:Assets', 'I0', sum(assets, 'I0')), nf('ifrs-full:Assets', 'I1', sum(assets, 'I1'))], 'total')}
${fpRows(equity)}
${row('Total equity', [nf('ifrs-full:Equity', 'I0', eqTotal('I0')), nf('ifrs-full:Equity', 'I1', eqTotal('I1'))], 'total')}
${fpRows(liabs)}
${row('Total liabilities', [nf('ifrs-full:Liabilities', 'I0', sum(liabs, 'I0')), nf('ifrs-full:Liabilities', 'I1', sum(liabs, 'I1'))], 'total')}
${row('Total equity and liabilities', [nf('ifrs-full:EquityAndLiabilities', 'I0', eqTotal('I0') + sum(liabs, 'I0')), nf('ifrs-full:EquityAndLiabilities', 'I1', eqTotal('I1') + sum(liabs, 'I1'))], 'total')}
</table>

<h2>Statement of profit or loss and other comprehensive income</h2>
<table>${head(`${(cx.D0 as any).start} to ${(cx.D0 as any).end}`, `${(cx.D1 as any).start} to ${(cx.D1 as any).end}`)}
${pl.map(plRow).join('')}
${row('Profit (loss)', [nf('ifrs-full:ProfitLoss', 'D0', profit('D0')), nf('ifrs-full:ProfitLoss', 'D1', profit('D1'))], 'total')}
${row('Other comprehensive income', [nf('ifrs-full:OtherComprehensiveIncome', 'D0', 0), nf('ifrs-full:OtherComprehensiveIncome', 'D1', 0)])}
${row('Comprehensive income', [nf('ifrs-full:ComprehensiveIncome', 'D0', profit('D0')), nf('ifrs-full:ComprehensiveIncome', 'D1', profit('D1'))], 'total')}
</table>

<h2>Statement of changes in equity</h2>
<table><tr><th></th><th class="num">Total equity</th></tr>
${soce('I1', 'D0', 'I0')}
${soce('I2', 'D1', 'I1')}
</table>

<h2>Statement of cash flows (summary)</h2>
<table>${head(dateOf('D0'), dateOf('D1'))}
${row('Profit (loss)', [nf('ifrs-full:ProfitLoss', 'D0', profit('D0')), nf('ifrs-full:ProfitLoss', 'D1', profit('D1'))])}
${row('Net increase (decrease) in cash and cash equivalents', [nf('ifrs-full:IncreaseDecreaseInCashAndCashEquivalents', 'D0', cash('I0') - cash('I1')), nf('ifrs-full:IncreaseDecreaseInCashAndCashEquivalents', 'D1', cash('I1') - cash('I2'))])}
${row('Cash and cash equivalents at beginning of period', [nf('ifrs-full:CashAndCashEquivalents', 'I1', cash('I1')), nf('ifrs-full:CashAndCashEquivalents', 'I2', cash('I2'))])}
${row('Cash and cash equivalents at end of period', [nf('ifrs-full:CashAndCashEquivalents', 'I0', cash('I0')), nf('ifrs-full:CashAndCashEquivalents', 'I1', cash('I1'))], 'total')}
</table>
</body>
</html>
`;
}

// ---- Minimal ZIP (stored, no compression) for the ESEF report package ----
const CRC_TABLE = (() => {
  const t = new Uint32Array(256);
  for (let n = 0; n < 256; n++) { let c = n; for (let k = 0; k < 8; k++) c = c & 1 ? 0xedb88320 ^ (c >>> 1) : c >>> 1; t[n] = c >>> 0; }
  return t;
})();
function crc32(b: Uint8Array): number {
  let c = 0xffffffff;
  for (let i = 0; i < b.length; i++) c = CRC_TABLE[(c ^ b[i]) & 0xff] ^ (c >>> 8);
  return (c ^ 0xffffffff) >>> 0;
}

export function zipStore(files: { name: string; data: string }[]): Uint8Array {
  const enc = new TextEncoder();
  const parts: Uint8Array[] = []; const central: Uint8Array[] = [];
  let offset = 0;
  for (const f of files) {
    const name = enc.encode(f.name); const data = enc.encode(f.data); const crc = crc32(data);
    const lh = new DataView(new ArrayBuffer(30));
    lh.setUint32(0, 0x04034b50, true); lh.setUint16(4, 20, true); lh.setUint16(6, 0x0800, true); lh.setUint16(8, 0, true);
    lh.setUint32(14, crc, true); lh.setUint32(18, data.length, true); lh.setUint32(22, data.length, true); lh.setUint16(26, name.length, true);
    parts.push(new Uint8Array(lh.buffer), name, data);
    const ch = new DataView(new ArrayBuffer(46));
    ch.setUint32(0, 0x02014b50, true); ch.setUint16(4, 20, true); ch.setUint16(6, 20, true); ch.setUint16(8, 0x0800, true);
    ch.setUint32(16, crc, true); ch.setUint32(20, data.length, true); ch.setUint32(24, data.length, true); ch.setUint16(28, name.length, true);
    ch.setUint32(42, offset, true);
    central.push(new Uint8Array(ch.buffer), name);
    offset += 30 + name.length + data.length;
  }
  const cdSize = central.reduce((s, p) => s + p.length, 0);
  const end = new DataView(new ArrayBuffer(22));
  end.setUint32(0, 0x06054b50, true); end.setUint16(8, files.length, true); end.setUint16(10, files.length, true);
  end.setUint32(12, cdSize, true); end.setUint32(16, offset, true);
  const all = [...parts, ...central, new Uint8Array(end.buffer)];
  const out = new Uint8Array(all.reduce((s, p) => s + p.length, 0));
  let p = 0; for (const a of all) { out.set(a, p); p += a.length; }
  return out;
}

// ESEF report package: <root>/META-INF/reportPackage.json + <root>/reports/<file>.xhtml
export function esefPackage(lei: string, periodEnd: string, xhtml: string): { filename: string; bytes: Uint8Array } {
  const root = `${lei}-${periodEnd}-en`;
  const pkg = JSON.stringify({ documentInfo: { documentType: 'https://xbrl.org/report-package/2023/xbri' } }, null, 2);
  return {
    filename: `${root}.zip`,
    bytes: zipStore([
      { name: `${root}/META-INF/reportPackage.json`, data: pkg },
      { name: `${root}/reports/${root}.xhtml`, data: xhtml }
    ])
  };
}
