// Bank statement file parsers for Accounting, Bank feeds. They run in the browser (no upload of the raw file).
// CSV (any bank, with or without lines above the header), mobile money statements (M-Pesa, MTN MoMo,
// Airtel Money and similar), OFX/QFX and SWIFT MT940. CAMT.053 XML is parsed in the page with DOMParser.

export type Parsed = {
  provider_txn_id?: string; date: string; amount: number; description: string; counterparty?: string; reference?: string;
  currency?: string; occurrence?: number;
};

// Dates like 2026-11-21, 20261121, 21/11/2026, 21.11.26, also with a time after them
export const isoDate = (raw: string): string => {
  const s = String(raw || '').trim().replace(/[T\s]+\d{1,2}:\d{2}(:\d{2})?(\.\d+)?\s*(AM|PM)?.*$/i, '');
  let m = s.match(/^(\d{4})-?(\d{2})-?(\d{2})/);
  if (m) return `${m[1]}-${m[2]}-${m[3]}`;
  m = s.match(/^(\d{1,2})[/.-](\d{1,2})[/.-](\d{2,4})$/);
  if (m) {
    const y = m[3].length === 2 ? `20${m[3]}` : m[3];
    // Day first unless the first number can only be a month
    const [d, mo] = Number(m[2]) > 12 ? [m[2], m[1]] : [m[1], m[2]];
    return `${y}-${mo.padStart(2, '0')}-${d.padStart(2, '0')}`;
  }
  m = s.match(/^(\d{1,2})[\s-]([A-Za-z]{3,9})[\s-,]+(\d{2,4})$/);
  if (m) {
    const months = ['jan', 'feb', 'mar', 'apr', 'may', 'jun', 'jul', 'aug', 'sep', 'oct', 'nov', 'dec'];
    const mo = months.indexOf(m[2].slice(0, 3).toLowerCase()) + 1;
    if (mo > 0) return `${m[3].length === 2 ? `20${m[3]}` : m[3]}-${String(mo).padStart(2, '0')}-${m[1].padStart(2, '0')}`;
  }
  return '';
};

// Amounts like 1,234.56  1.234,56  (12.00)  -5  KES 1,200.00  12.50 CR
export const num = (raw: string | undefined | null) => {
  if (!raw) return NaN;
  const credit = /\bCR\b/i.test(raw);
  const debit = /\bDR\b/i.test(raw);
  let s = raw.replace(/[^\d,.\-()]/g, '');
  if (/^\(.*\)$/.test(s)) s = `-${s.slice(1, -1)}`;
  if (/,\d{2}$/.test(s) && !/\.\d{2}$/.test(s)) s = s.replace(/\./g, '').replace(',', '.');
  const n = Number(s.replace(/,/g, ''));
  return debit && n > 0 ? -n : credit ? Math.abs(n) : n;
};

export function splitCsv(text: string): string[][] {
  const rows: string[][] = [];
  let row: string[] = []; let cell = ''; let quoted = false;
  const sample = text.split('\n').slice(0, 20).join('\n');
  const counts = { ',': (sample.match(/,/g) || []).length, ';': (sample.match(/;/g) || []).length, '\t': (sample.match(/\t/g) || []).length };
  const delim = (Object.entries(counts).sort((a, b) => b[1] - a[1])[0][0]);
  for (let i = 0; i < text.length; i++) {
    const c = text[i];
    if (quoted) {
      if (c === '"' && text[i + 1] === '"') { cell += '"'; i++; } else if (c === '"') quoted = false; else cell += c;
    } else if (c === '"') quoted = true;
    else if (c === delim) { row.push(cell); cell = ''; }
    else if (c === '\n' || c === '\r') {
      if (c === '\r' && text[i + 1] === '\n') i++;
      row.push(cell); cell = '';
      if (row.some((x) => x.trim())) rows.push(row);
      row = [];
    } else cell += c;
  }
  row.push(cell);
  if (row.some((x) => x.trim())) rows.push(row);
  return rows;
}

// Header words in English first, then the languages banks commonly export in
// (German, French, Spanish, Portuguese, Italian, Dutch, Turkish, Indonesian/Malay, Arabic)
const DATE = ['transaction date', 'trans date', 'txn date', 'completion time', 'booking date', 'posting date', 'value date', 'date', 'posted', 'time',
  'buchungstag', 'buchungsdatum', 'datum', 'valuta', 'date opération', 'date operation', 'fecha', 'data', 'tarih', 'tanggal', 'التاريخ', 'تاريخ'];
const DESC = ['description', 'details', 'narrative', 'narration', 'particulars', 'memo', 'payee', 'remarks', 'transaction details', 'name',
  'verwendungszweck', 'buchungstext', 'libellé', 'libelle', 'concepto', 'descripción', 'descripcion', 'descrição', 'descricao', 'histórico', 'historico',
  'descrizione', 'causale', 'omschrijving', 'açıklama', 'aciklama', 'keterangan', 'البيان', 'الوصف', 'التفاصيل', 'transaction type', 'type'];
const AMOUNT = ['amount', 'value', 'transaction amount', 'betrag', 'montant', 'importe', 'valor', 'importo', 'bedrag', 'tutar', 'jumlah', 'nominal', 'المبلغ'];
const DEBIT = ['debit', 'paid out', 'withdrawal', 'withdrawn', 'money out', 'dr', 'soll', 'débit', 'cargo', 'débito', 'addebiti', 'dare', 'af', 'borç', 'mutasi debit', 'مدين', 'سحب'];
const CREDIT = ['credit', 'paid in', 'deposit', 'money in', 'received', 'cr', 'haben', 'crédit', 'abono', 'crédito', 'accrediti', 'avere', 'bij', 'alacak', 'mutasi kredit', 'دائن', 'إيداع'];
const REF = ['reference', 'ref', 'cheque', 'check no', 'referenz', 'référence', 'referencia', 'riferimento', 'kenmerk', 'المرجع'];
const ID = ['receipt no', 'receipt', 'transaction id', 'txn id', 'trans id', 'fitid'];
const STATUS = ['transaction status', 'status'];

// Header words matched as whole words, so "paid in" never matches "id" and "credit card" counts as credit
const has = (header: string, name: string) => new RegExp(`(^|[^a-z])${name.replace(/[.*+?^${}()|[\]\\]/g, '\\$&')}([^a-z]|$)`).test(header);
const find = (head: string[], names: string[], not: number[] = []) => {
  for (const name of names) {
    const i = head.findIndex((h, j) => !not.includes(j) && has(h, name));
    if (i >= 0) return i;
  }
  return -1;
};

export const isMobileMoney = (name: string, head: string[]) =>
  /m-?pesa|momo|airtel|mobile.?money|tigo|orange.?money|wave|easypaisa|jazzcash|bkash|gcash/i.test(name)
  || (head.some((h) => has(h, 'receipt no') || has(h, 'receipt')) && head.some((h) => has(h, 'paid in') || has(h, 'withdrawn')));

export function parseCsv(text: string, fileName = ''): { lines: Parsed[]; mobile: boolean } {
  const rows = splitCsv(text);
  // Banks often put the account name and period above the real header: use the first row that looks like one
  const headerAt = rows.slice(0, 25).findIndex((r) => {
    const head = r.map((h) => h.trim().toLowerCase());
    return find(head, DATE) >= 0 && (find(head, AMOUNT) >= 0 || find(head, DEBIT) >= 0 || find(head, CREDIT) >= 0);
  });
  if (headerAt < 0 || rows.length < headerAt + 2) throw new Error('The CSV needs a header row with date, description and amount (or debit and credit) columns');
  const head = rows[headerAt].map((h) => h.trim().toLowerCase());
  const date = find(head, DATE);
  const id = find(head, ID, [date]);
  const status = find(head, STATUS, [date]);
  const debit = find(head, DEBIT, [date]);
  const credit = find(head, CREDIT, [date, debit]);
  const amount = find(head, AMOUNT, [date, debit, credit]);
  const desc = find(head, DESC, [date, debit, credit, amount, id, status]);
  const ref = find(head, REF, [date, desc, id]);
  if (desc < 0 || (amount < 0 && debit < 0 && credit < 0)) {
    throw new Error('The CSV needs columns for date, description and amount (or debit and credit)');
  }
  const mobile = isMobileMoney(fileName, head);
  const lines = rows.slice(headerAt + 1)
    // Mobile money statements list failed and cancelled attempts too; only completed ones moved money
    .filter((r) => status < 0 || !r[status]?.trim() || /complet|success|done|posted|paid/i.test(r[status]))
    .map((r) => {
      const value = amount >= 0 && r[amount]?.trim()
        ? num(r[amount])
        : (Math.abs(num(r[credit])) || 0) - (Math.abs(num(r[debit])) || 0);
      return {
        date: isoDate(r[date] || ''), description: (r[desc] || '').trim(), amount: value,
        reference: ref >= 0 ? r[ref]?.trim() || undefined : undefined,
        provider_txn_id: id >= 0 ? r[id]?.trim() || undefined : undefined
      };
    });
  return { lines, mobile };
}

export function parseOfx(text: string): Parsed[] {
  const tag = (block: string, name: string) => block.match(new RegExp(`<${name}>([^<\\r\\n]*)`, 'i'))?.[1]?.trim() || '';
  const blocks = text.split(/<STMTTRN>/i).slice(1);
  if (!blocks.length) throw new Error('No transactions were found in the OFX / QFX file');
  return blocks.map((b) => {
    const name = tag(b, 'NAME'); const memo = tag(b, 'MEMO');
    return { provider_txn_id: tag(b, 'FITID') || undefined, date: isoDate(tag(b, 'DTPOSTED')), amount: num(tag(b, 'TRNAMT')),
      description: [name, memo].filter(Boolean).join(' · ') || tag(b, 'TRNTYPE'), counterparty: name || undefined,
      reference: tag(b, 'CHECKNUM') || tag(b, 'REFNUM') || undefined };
  });
}

export const isMt940 = (text: string) => /(^|\n):20:/.test(text) && /(^|\n):61:/.test(text);

// SWIFT MT940 customer statement: :61: statement lines, each optionally followed by :86: details
export function parseMt940(text: string): Parsed[] {
  const body = text.replace(/\r\n?/g, '\n').replace(/^\{[^\n]*\{4:\n?/m, '');
  // Split into tagged fields; a field runs until the next line that starts with :NN: or :NNa:
  const fields: { tag: string; value: string }[] = [];
  for (const line of body.split('\n')) {
    const m = line.match(/^:(\d{2}[A-Z]?):(.*)$/);
    if (m) fields.push({ tag: m[1], value: m[2] });
    else if (fields.length && !/^-\}?$/.test(line.trim())) fields[fields.length - 1].value += `\n${line}`;
  }
  let currency = '';
  const out: Parsed[] = [];
  for (let i = 0; i < fields.length; i++) {
    const f = fields[i];
    if (f.tag === '60F' || f.tag === '60M') currency = f.value.match(/^[CD]\d{6}([A-Z]{3})/)?.[1] || currency;
    if (f.tag !== '61') continue;
    const [first, ...extra] = f.value.split('\n');
    // YYMMDD [MMDD] (R)D|C [funds code] amount N|F|S + 3-char type, customer ref [//bank ref]
    const m = first.match(/^(\d{2})(\d{2})(\d{2})(\d{4})?(RC|RD|C|D)([A-Z])?(\d+,\d{0,2})([NSF][A-Z0-9]{3})([^/]*)(?:\/\/(.*))?$/);
    if (!m) continue;
    const [, yy, mm, dd, , mark, , amt, , custRef, bankRef] = m;
    const sign = mark === 'C' || mark === 'RD' ? 1 : -1;
    const next = fields[i + 1]?.tag === '86' ? fields[i + 1].value : '';
    // Structured details (?20..?29 purpose, ?32/?33 name) or plain text, flattened to one line
    const name = (next.match(/\?3[23]([^?]*)/g) || []).map((x) => x.slice(3)).join('').trim()
      || next.match(/\/NAME\/([^/\n]*)/)?.[1]?.trim() || '';
    const details = next.replace(/\n/g, '').replace(/\?3[0-9][^?]*/g, '').replace(/\?\d{2}/g, ' ').replace(/\/(NAME|REMI|EREF|ORDP|BENM)\//g, ' ')
      .replace(/\s+/g, ' ').trim();
    const ref = custRef.trim() && custRef.trim().toUpperCase() !== 'NONREF' ? custRef.trim() : '';
    out.push({
      date: `20${yy}-${mm}-${dd}`,
      amount: sign * num(amt),
      description: (details || extra.join(' ').trim() || ref || 'Bank entry').slice(0, 500),
      counterparty: name || undefined,
      reference: ref || undefined,
      provider_txn_id: bankRef?.trim() ? `${yy}${mm}${dd}-${bankRef.trim()}` : undefined,
      currency: currency || undefined
    });
  }
  if (!out.length) throw new Error('No statement lines (:61:) were found. Is this an MT940 file?');
  return out;
}
