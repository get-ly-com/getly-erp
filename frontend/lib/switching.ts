// Switching from another system in one go. Pure functions, no imports, so the same code runs in the
// browser and in tests. The page reads each file into rows, this works out what each file is and
// which column holds what, and builds one payload for public.switch_import_run (migration 240).
//
// Opening balances come from the old system's trial balance on the switch date. Open invoices and
// bills come in as documents so aging and reminders work at once; the database takes their total
// back out of receivables and payables so the trial balance still matches to the cent.

export type Target = 'accounts' | 'customers' | 'vendors' | 'items' | 'invoices' | 'bills' | 'trial_balance';
export type SourceId = 'quickbooks' | 'quickbooks_desktop' | 'xero' | 'zoho' | 'tally' | 'qoyod' | 'wafeq' | 'sage' | 'odoo' | 'other';
export type Mapping = Record<string, number>;
export type Severity = 'error' | 'warning';
export type Problem = { file: string; row?: number; severity: Severity; message: string };

export type SwitchFile = {
  id: string;
  name: string;
  rows: string[][];       // everything in the file
  headerAt: number;
  headers: string[];
  body: string[][];
  target: Target | null;
  mapping: Mapping;
  confidence: number;     // 0 to 1: share of the needed columns found
  mappedBy: 'rules' | 'claude' | 'you';
};

export type ExistingAccount = { code: string; name: string; type: string };

export type AccountPlan = {
  key: string;            // the old system's code, or its name when it has none
  sourceCode: string;
  name: string;
  sourceType: string;
  type: string | null;
  isCash: boolean;
  code: string;           // the Get-ly code it goes to
  action: 'create' | 'existing';
  reason: string;
};

export type Payload = {
  accounts: { code: string; name: string; type: string; is_cash: boolean }[];
  customers: Party[];
  vendors: Party[];
  items: { sku: string; name: string; price: number | null; unit: string | null; barcode: string | null; ref: string | null }[];
  invoices: { number: string; customer: string; date: string | null; due_date: string | null; balance: number }[];
  bills: { number: string; vendor: string; date: string | null; due_date: string | null; balance: number }[];
  opening: { code: string; debit: number; credit: number }[];
  // Every old account and the Get-ly code it goes to, so a second run offers the same mapping
  account_links: { key: string; code: string }[];
  // Which product it came from: earlier runs from the same source are matched, not repeated
  source_id: SourceId;
};

export type Party = { name: string; email: string | null; phone: string | null; address: string | null; tax_number: string | null; ref: string | null };

export type Plan = {
  payload: Payload;
  accounts: AccountPlan[];
  problems: Problem[];
  totals: { debit: number; credit: number; receivables: number; payables: number; invoices: number; bills: number };
  canImport: boolean;
};

export const TARGETS: { id: Target; label: string }[] = [
  { id: 'trial_balance', label: 'Trial balance (opening balances)' },
  { id: 'accounts', label: 'Chart of accounts' },
  { id: 'customers', label: 'Customers' },
  { id: 'vendors', label: 'Vendors / suppliers' },
  { id: 'items', label: 'Products and services' },
  { id: 'invoices', label: 'Open invoices (money owed to you)' },
  { id: 'bills', label: 'Unpaid bills (money you owe)' }
];

export const SOURCES: { id: SourceId; label: string; howTo: string }[] = [
  { id: 'quickbooks', label: 'QuickBooks', howTo: 'Reports > Trial Balance (as of the day before you switch), Account List, Open Invoices and Unpaid Bills, each exported to Excel or CSV. Customers, vendors and products: open the list and use the export icon.' },
  { id: 'xero', label: 'Xero', howTo: 'Accounting > Reports > Trial Balance, Aged Receivables Detail and Aged Payables Detail, exported to Excel. Chart of accounts and contacts: use Export on each list.' },
  { id: 'sage', label: 'Sage', howTo: 'Reports > Trial Balance, Aged Debtors and Aged Creditors, exported to CSV or Excel. Customers, suppliers, products and the nominal (chart of accounts) list each have an export.' },
  { id: 'tally', label: 'Tally', howTo: 'Display > Trial Balance, Bills Receivable and Bills Payable, then Export (Alt+E) as Excel. Ledgers and stock items can be exported from Display > List of Accounts.' },
  { id: 'odoo', label: 'Odoo', howTo: 'Accounting > Reporting > Trial Balance and Aged Partner Balance, exported to Excel. Contacts, chart of accounts and products: select the rows, then Action > Export.' },
  { id: 'other', label: 'Something else / a spreadsheet', howTo: 'Any CSV or Excel file with a header row works. Bring a trial balance, plus any of the lists below that you have.' }
];

type FieldDef = { key: string; label: string; names: string[]; required?: boolean };

// Header names across QuickBooks, Xero, Sage, Tally, Odoo and common spreadsheets, cleaned
// (lower case, no leading *, no punctuation). Checked in order; the first hit wins.
export const FIELDS: Record<Target, FieldDef[]> = {
  accounts: [
    { key: 'code', label: 'Account code', names: ['code', 'account code', 'account number', 'account no', 'number', 'num', 'nominal code', 'n c', 'gl code', 'ledger code'] },
    { key: 'name', label: 'Account name', names: ['name', 'account name', 'full name', 'account', 'nominal name', 'description', 'ledger name', 'ledger'], required: true },
    { key: 'type', label: 'Account type', names: ['type', 'account type', 'detail type', 'category', 'class', 'group', 'under', 'parent', 'report type'], required: true }
  ],
  customers: [
    { key: 'name', label: 'Name', names: ['customer', 'customer full name', 'contactname', 'contact name', 'display name', 'customer name', 'name', 'company name', 'company', 'account name', 'party name', 'ledger name'], required: true },
    { key: 'email', label: 'Email', names: ['email', 'emailaddress', 'email address', 'e mail', 'emailid'] },
    { key: 'phone', label: 'Phone', names: ['phone', 'phonenumber', 'phone number', 'telephone', 'mobile', 'mobilenumber', 'phone numbers'] },
    { key: 'address', label: 'Address', names: ['billing address', 'billing street', 'poaddressline1', 'address', 'street', 'address line 1', 'street address', 'address 1'] },
    { key: 'city', label: 'City', names: ['billing city', 'pocity', 'city', 'town', 'town city'] },
    { key: 'postcode', label: 'Postcode', names: ['billing zip', 'popostalcode', 'postcode', 'postal code', 'zip', 'zip code', 'pincode', 'pin code'] },
    { key: 'country', label: 'Country', names: ['billing country', 'pocountry', 'country'] }
  ],
  vendors: [],
  items: [
    { key: 'name', label: 'Item name', names: ['product service name', 'product service', 'itemname', 'item name', 'name', 'product', 'product name', 'description', 'stock item', 'stock item name'], required: true },
    { key: 'sku', label: 'SKU / code', names: ['sku', 'itemcode', 'item code', 'product code', 'internal reference', 'stock code', 'part number', 'code', 'part no'] },
    { key: 'price', label: 'Selling price', names: ['sales price rate', 'salesunitprice', 'sales unit price', 'sales price', 'selling price', 'price', 'unit price', 'rate', 'list price'] },
    { key: 'unit', label: 'Unit', names: ['unit', 'unit of measure', 'uom', 'units', 'usage unit'] },
    { key: 'barcode', label: 'Barcode', names: ['barcode', 'upc', 'ean', 'gtin'] }
  ],
  invoices: [
    { key: 'number', label: 'Invoice number', names: ['invoicenumber', 'invoice number', 'invoice no', 'num', 'no', 'number', 'reference', 'invoice', 'ref', 'vch no', 'voucher no', 'document number', 'invoice'], required: true },
    { key: 'party', label: 'Customer', names: ['customer', 'contactname', 'contact name', 'customer name', 'name', 'contact', 'partner', 'party name', 'party', 'account name', 'customer full name'], required: true },
    { key: 'date', label: 'Invoice date', names: ['invoicedate', 'invoice date', 'date', 'transaction date', 'txn date', 'document date'] },
    { key: 'due_date', label: 'Due date', names: ['duedate', 'due date', 'due on', 'due'] },
    { key: 'balance', label: 'Amount still owed', names: ['open balance', 'invoiceamountdue', 'amountdue', 'amount due', 'balance due', 'balance', 'due amount', 'outstanding', 'outstanding amount', 'pending amount', 'amount residual', 'residual', 'unpaid', 'pending'], required: true },
    { key: 'total', label: 'Invoice total', names: ['total', 'amount', 'invoice total', 'invoice amount', 'gross', 'original amount', 'bill amount'] }
  ],
  bills: [],
  trial_balance: [
    { key: 'code', label: 'Account code', names: ['account code', 'code', 'account number', 'account no', 'n c', 'nominal code', 'number'] },
    { key: 'name', label: 'Account', names: ['account', 'account name', 'name', 'nominal name', 'particulars', 'ledger', 'description', 'account title'], required: true },
    { key: 'type', label: 'Account type', names: ['account type', 'type', 'class', 'category'] },
    { key: 'debit', label: 'Debit', names: ['ytd debit', 'closing debit', 'debit', 'dr', 'debits', 'debit balance', 'debit amount', 'closing balance dr'] },
    { key: 'credit', label: 'Credit', names: ['ytd credit', 'closing credit', 'credit', 'cr', 'credits', 'credit balance', 'credit amount', 'closing balance cr'] },
    { key: 'balance', label: 'Balance (if one column)', names: ['balance', 'closing balance', 'net', 'amount', 'net movement'] }
  ]
};
FIELDS.vendors = FIELDS.customers.map((f) => f.key === 'name'
  ? { ...f, names: ['vendor', 'vendor full name', 'supplier', 'supplier name', 'vendor name', ...f.names.filter((n) => !n.startsWith('customer'))] }
  : f);
FIELDS.bills = FIELDS.invoices.map((f) => {
  if (f.key === 'number') return { ...f, label: 'Bill number', names: ['bill number', 'bill no', 'supplier invoice', 'vendor ref', ...f.names] };
  if (f.key === 'party') return { ...f, label: 'Vendor', names: ['vendor', 'supplier', 'vendor name', 'supplier name', ...f.names.filter((n) => !n.startsWith('customer'))] };
  if (f.key === 'date') return { ...f, names: ['bill date', ...f.names] };
  if (f.key === 'total') return { ...f, names: ['bill total', ...f.names] };
  return f;
});

// Lower case, no punctuation. Arabic headers (Qoyod, Wafeq, Arabic Excel) keep their letters, with
// the spelling variants of alef, taa marbuta and yaa folded together and the vowel marks dropped.
export const clean = (header: string) =>
  String(header || '').replace(/^\uFEFF/, '').trim().replace(/^\*/, '').toLowerCase().replace(/#/g, ' no ')
    .replace(/[\u064B-\u065F\u0670\u0640]/g, '').replace(/[\u0622\u0623\u0625]/g, '\u0627').replace(/\u0629/g, '\u0647').replace(/\u0649/g, '\u064A')
    .replace(/[^a-z0-9\u0621-\u064A]+/g, ' ').trim();

const fieldsFor = (target: Target) => FIELDS[target];

// Some reports put a title, company name and date above the header row
export const findHeaderRow = (rows: string[][]) => {
  const known = new Set(Object.values(FIELDS).flat().flatMap((f) => f.names.map(clean)));
  let best = 0;
  let bestScore = 0;
  rows.slice(0, 15).forEach((row, index) => {
    const filled = row.filter((c) => String(c || '').trim()).length;
    if (filled < 2) return;
    const score = row.filter((c) => known.has(clean(c))).length + filled * 0.01;
    if (score > bestScore) { best = index; bestScore = score; }
  });
  return best;
};

export const autoMap = (target: Target, headers: string[]): { mapping: Mapping; confidence: number } => {
  const cleaned = headers.map(clean);
  const used = new Set<number>();
  const mapping: Mapping = {};
  for (const field of fieldsFor(target)) {
    let found = -1;
    const names = field.names.map(clean);
    for (const name of names) {
      const at = cleaned.findIndex((h, i) => h === name && !used.has(i));
      if (at >= 0) { found = at; break; }
    }
    if (found < 0) {
      // "Open balance (USD)", "Debit - YTD": a header that starts with a known name
      for (const name of names) {
        if (name.length < 4) continue;
        const at = cleaned.findIndex((h, i) => !used.has(i) && h.startsWith(name + ' '));
        if (at >= 0) { found = at; break; }
      }
    }
    mapping[field.key] = found;
    if (found >= 0) used.add(found);
  }
  // QuickBooks reports leave the account column's header blank
  if ((target === 'trial_balance' || target === 'accounts') && mapping.name < 0 && !cleaned[0] && !used.has(0)) mapping.name = 0;
  return { mapping, confidence: scoreMapping(target, mapping) };
};

// Share of what the target needs that the mapping has
export const scoreMapping = (target: Target, mapping: Mapping) => {
  const has = (k: string) => (mapping[k] ?? -1) >= 0;
  if (target === 'trial_balance') {
    const parts = [has('name') || has('code'), has('debit') && has('credit') || has('balance')];
    return parts.filter(Boolean).length / parts.length;
  }
  if (target === 'invoices' || target === 'bills') {
    const parts = [has('number'), has('party'), has('balance') || has('total')];
    return parts.filter(Boolean).length / parts.length;
  }
  const needed = fieldsFor(target).filter((f) => f.required);
  const others = fieldsFor(target).filter((f) => !f.required);
  const req = needed.filter((f) => has(f.key)).length / Math.max(needed.length, 1);
  const opt = others.filter((f) => has(f.key)).length / Math.max(others.length, 1);
  return req * 0.8 + opt * 0.2;
};

// What a file is, from its name and its headers
export const detectTarget = (fileName: string, headers: string[], firstRows: string[][] = []): Target | null => {
  const name = fileName.toLowerCase();
  const text = [name, ...firstRows.slice(0, 6).map((r) => r.join(' ').toLowerCase())].join(' ');
  const h = headers.map(clean);
  const hasAny = (...names: string[]) => names.some((n) => h.includes(n));
  if (/trial.?balance/.test(text) || (hasAny('debit', 'dr', 'debit balance', 'ytd debit') && hasAny('credit', 'cr', 'credit balance', 'ytd credit') && !hasAny('date', 'invoicedate'))) return 'trial_balance';
  if (/payable|unpaid.?bill|bills|creditor|supplier.?invoice|purchase/.test(text) && hasAny('open balance', 'amountdue', 'amount due', 'balance', 'outstanding', 'due date', 'duedate', 'pending amount', 'amount residual')) return 'bills';
  if (/receivable|open.?invoice|invoices|debtor|sales.?invoice/.test(text) && hasAny('open balance', 'amountdue', 'amount due', 'balance', 'outstanding', 'due date', 'duedate', 'pending amount', 'amount residual')) return 'invoices';
  if (hasAny('invoicenumber', 'invoice number', 'invoice no') && hasAny('amountdue', 'amount due', 'open balance', 'total', 'balance')) return 'invoices';
  if (hasAny('bill number', 'bill no')) return 'bills';
  if (/account.?list|chart.?of.?accounts|nominal|ledgers|coa/.test(text) || (hasAny('type', 'account type', 'detail type', 'class') && hasAny('code', 'account code', 'account', 'account number', 'name'))) return 'accounts';
  if (/product|item|stock|inventory|service/.test(name) || hasAny('sku', 'itemcode', 'item code', 'internal reference', 'salesunitprice', 'sales price rate')) return 'items';
  if (/vendor|supplier|creditor/.test(text) || hasAny('vendor', 'supplier', 'vendor name', 'supplier name')) return 'vendors';
  if (/customer|contact|client|debtor|partner/.test(text) || hasAny('customer', 'contactname', 'emailaddress', 'email', 'customer name')) return 'customers';
  return null;
};

export const readFileRows = (id: string, name: string, rows: string[][]): SwitchFile => {
  const tidy = rows.map((r) => r.map((c) => String(c ?? '').replace(/^\uFEFF/, '').trim()));
  const headerAt = findHeaderRow(tidy);
  const headers = tidy[headerAt] || [];
  const body = tidy.slice(headerAt + 1).filter((r) => r.some((c) => c));
  const target = detectTarget(name, headers, tidy.slice(0, headerAt));
  let { mapping, confidence } = target ? autoMap(target, headers) : { mapping: {} as Mapping, confidence: 0 };
  // QuickBooks "Open Invoices" / "Unpaid Bills": the customer or vendor is a heading row above its
  // documents, not a column. It becomes a column here, so the rest works the same.
  if ((target === 'invoices' || target === 'bills') && (mapping.party ?? -1) < 0 && (mapping.number ?? -1) >= 0) {
    const number = mapping.number;
    let current = '';
    let found = 0;
    const col = headers.length;
    body.forEach((r) => {
      const filled = r.filter(Boolean);
      if (filled.length === 1 && r[0] && !String(r[number] || '').trim()) {
        current = /^total\b/i.test(r[0]) ? '' : r[0];
        return;
      }
      if (String(r[number] || '').trim() && current) { r[col] = current; found += 1; }
    });
    if (found) {
      headers.push(target === 'invoices' ? 'Customer (from the report headings)' : 'Vendor (from the report headings)');
      mapping = { ...mapping, party: col };
      confidence = scoreMapping(target, mapping);
    }
  }
  return { id, name, rows: tidy, headerAt, headers, body, target, mapping, confidence, mappedBy: 'rules' };
};

// ---------- values ----------

// 1,234.56 / (1,234.56) / -1234.56 / $1 234,56 / 1.234,56 / 1234.56 Dr / 1234.56 Cr
export const parseAmount = (raw: string): number | null => {
  let text = String(raw ?? '').trim();
  if (!text || text === '-' || text === '--') return null;
  let sign = 1;
  if (/\(.*\)/.test(text)) sign = -1;
  if (/\bcr\.?$/i.test(text)) sign = -1;
  text = text.replace(/\b(dr|cr)\.?$/i, '');
  if (/^-|-$/.test(text.replace(/[^0-9.,\-]/g, ''))) sign = -1;
  text = text.replace(/[^0-9.,]/g, '');
  if (!text) return null;
  const lastDot = text.lastIndexOf('.');
  const lastComma = text.lastIndexOf(',');
  if (lastComma > lastDot && text.length - lastComma - 1 !== 3) {
    // 1.234,56: the comma is the decimal point
    text = text.replace(/\./g, '').replace(',', '.');
  } else {
    text = text.replace(/,/g, '');
  }
  const n = Number(text);
  return Number.isFinite(n) ? Math.round(sign * n * 100) / 100 : null;
};

const MONTHS: Record<string, number> = { jan: 1, feb: 2, mar: 3, apr: 4, may: 5, jun: 6, jul: 7, aug: 8, sep: 9, oct: 10, nov: 11, dec: 12 };
const iso = (y: number, m: number, d: number) => {
  const date = new Date(Date.UTC(y < 100 ? 2000 + y : y, m - 1, d));
  if (date.getUTCMonth() !== m - 1 || date.getUTCDate() !== d) return null;
  return date.toISOString().slice(0, 10);
};

// YYYY-MM-DD, 12 Nov 2026, Nov 12, 2026, an Excel serial, or a numeric date in the given order
export const parseDate = (raw: string, order: 'DMY' | 'MDY' = 'MDY'): string | null => {
  const text = String(raw ?? '').trim();
  if (!text) return null;
  if (/^\d{5}(\.\d+)?$/.test(text)) {
    const ms = Math.round((Number(text) - 25569) * 86400000);
    return new Date(ms).toISOString().slice(0, 10);
  }
  let m = /^(\d{4})[-/.](\d{1,2})[-/.](\d{1,2})/.exec(text);
  if (m) return iso(+m[1], +m[2], +m[3]);
  m = /^(\d{1,2})[\s\-/.]+([A-Za-z]{3})[A-Za-z]*[\s\-/.,]+(\d{2,4})/.exec(text);
  if (m && MONTHS[m[2].toLowerCase()]) return iso(+m[3], MONTHS[m[2].toLowerCase()], +m[1]);
  m = /^([A-Za-z]{3})[A-Za-z]*\s+(\d{1,2}),?\s+(\d{2,4})/.exec(text);
  if (m && MONTHS[m[1].toLowerCase()]) return iso(+m[3], MONTHS[m[1].toLowerCase()], +m[2]);
  m = /^(\d{1,2})[-/.](\d{1,2})[-/.](\d{2,4})/.exec(text);
  if (m) {
    const [a, b, y] = [+m[1], +m[2], +m[3]];
    if (a > 12) return iso(y, b, a);
    if (b > 12) return iso(y, a, b);
    return order === 'DMY' ? iso(y, b, a) : iso(y, a, b);
  }
  return null;
};

// Day first unless a value proves otherwise; QuickBooks US exports are month first
export const guessDateOrder = (values: string[], source: SourceId): 'DMY' | 'MDY' => {
  for (const v of values) {
    const m = /^(\d{1,2})[-/.](\d{1,2})[-/.]\d{2,4}/.exec(v.trim());
    if (!m) continue;
    if (+m[1] > 12) return 'DMY';
    if (+m[2] > 12) return 'MDY';
  }
  return source === 'quickbooks' ? 'MDY' : 'DMY';
};

// ---------- accounts ----------

// The other product's account type, read as one of ours. Checked in this order, so
// "Cost of revenue" is an expense and "Other current liability" is not an asset.
const TYPE_WORDS: [string, RegExp][] = [
  ['liability', /payable|liabilit|credit card|output tax|loan|accrual|accrued|overdraft|provision|duties|gst|vat|sales tax|tds|deferred revenue|unearned|current liab|wages payable/],
  ['equity', /equity|earnings|capital|drawings|retained|reserve|owner|shareholder|surplus|share premium/],
  ['expense', /cost of|cogs|expense|overhead|depreciation|direct cost|purchase|indirect exp|direct exp|salar|wages|\brent\b|utilit|insurance|\bfees\b|bank charge|interest exp/],
  ['revenue', /income|revenue|sales|turnover|other income|indirect income|direct income|interest income|discount received/],
  ['asset', /asset|receivable|bank|cash|stock|inventory|prepay|prepaid|input tax|clearing|current|debtor|deposit|investment|fixed|equipment|furniture|vehicle|accumulated|undeposited|loans and advances|petty/]
];

export const accountType = (typeText: string, nameText = ''): string | null => {
  const t = clean(typeText);
  if (t) {
    if (['asset', 'assets', 'bank', 'current', 'fixed', 'inventory', 'noncurrent', 'prepayment', 'currliab'].includes(t)) {
      if (t === 'currliab') return 'liability';
      return 'asset';
    }
    if (['liability', 'liabilities', 'termliab'].includes(t)) return 'liability';
    if (['equity', 'capital'].includes(t)) return 'equity';
    if (['revenue', 'income', 'sales', 'otherincome'].includes(t)) return 'revenue';
    if (['expense', 'expenses', 'directcosts', 'overheads', 'depreciatn'].includes(t)) return 'expense';
    // Sundry Creditors / Sundry Debtors (Tally groups)
    if (/sundry creditor/.test(t)) return 'liability';
    if (/sundry debtor/.test(t)) return 'asset';
    const hit = TYPE_WORDS.find(([, re]) => re.test(t));
    if (hit) return hit[0];
  }
  const n = clean(nameText);
  if (n) {
    if (/sundry creditor/.test(n)) return 'liability';
    if (/sundry debtor/.test(n)) return 'asset';
    const hit = TYPE_WORDS.find(([, re]) => re.test(n));
    if (hit) return hit[0];
  }
  return null;
};

const isCashAccount = (typeText: string, name: string) => /\b(bank|cash|checking|savings|current account|petty cash)\b/i.test(`${typeText} ${name}`) && !/receivable|payable|clearing|undeposited/i.test(`${typeText} ${name}`);

// Accounts every Get-ly company already has. The old system's version of each goes to ours.
const ROLES: { code: string; test: (name: string, type: string) => boolean; why: string }[] = [
  { code: '1200', test: (n, t) => /accounts receivable|trade receivables?|debtors control|trade debtors|sundry debtors|^debtors$|^receivables?$/.test(n) || /accounts receivable/.test(t), why: 'receivables account' },
  { code: '2000', test: (n, t) => (/accounts payable|trade payables?|creditors control|trade creditors|sundry creditors|^creditors$|^payables?$/.test(n) || /accounts payable/.test(t)) && !/tax|vat|gst|wage|payroll|salar|interest|dividend|loan/.test(n), why: 'payables account' },
  { code: '2100', test: (n) => /\b(sales tax|vat|gst|output tax|tax payable|vat control|gst payable|tax collected)\b/.test(n) && !/income tax|withholding|tds|input/.test(n), why: 'sales tax account' },
  { code: '3100', test: (n) => /retained earnings|accumulated (profit|surplus)|profit (and|&) loss a c|opening balance equity|current year earnings/.test(n), why: 'retained earnings' },
  { code: '1400', test: (n, t) => /^(inventory|inventory asset|stock|stock on hand|closing stock)$/.test(n) || t === 'inventory', why: 'inventory account' }
];

const nextFreeCode = (type: string, taken: Set<string>) => {
  const start: Record<string, number> = { asset: 1010, liability: 2010, equity: 3010, revenue: 4010, expense: 6010 };
  for (let c = start[type] || 9010; c < (start[type] || 9010) + 980; c += 1) {
    if (!taken.has(String(c))) { taken.add(String(c)); return String(c); }
  }
  let c = 90000;
  while (taken.has(String(c))) c += 1;
  taken.add(String(c));
  return String(c);
};

type SourceAccount = { key: string; sourceCode: string; name: string; sourceType: string };

const accountKey = (code: string, name: string) => (code ? `code:${code.trim().toLowerCase()}` : `name:${clean(name)}`);

// QuickBooks lists sub-accounts as "Parent:Child"; Tally and Sage often put the code in the name
const splitName = (code: string, name: string) => {
  let n = name.trim();
  let c = code.trim();
  if (!c) {
    // Xero: "Business Bank Account (090)"
    const paren = /^(.+?)\s*\(([A-Za-z0-9.\-]{1,12})\)$/.exec(n);
    const lead = /^(\d{3,6})\s*[-–·:]?\s+(.+)$/.exec(n);
    if (paren && /\d/.test(paren[2])) { c = paren[2]; n = paren[1]; }
    else if (lead) { c = lead[1]; n = lead[2]; }
  }
  if (n.includes(':')) n = n.split(':').pop()!.trim();
  return { code: c, name: n };
};

export const planAccounts = (sources: SourceAccount[], existing: ExistingAccount[], links: Record<string, string> = {}): AccountPlan[] => {
  const taken = new Set(existing.map((a) => a.code));
  const byName = new Map(existing.map((a) => [clean(a.name), a]));
  const byCode = new Map(existing.map((a) => [a.code, a]));
  return sources.map((s) => {
    const n = clean(s.name);
    const t = clean(s.sourceType);
    const type = accountType(s.sourceType, s.name);
    const base = { key: s.key, sourceCode: s.sourceCode, name: s.name, sourceType: s.sourceType, type, isCash: type === 'asset' && isCashAccount(s.sourceType, s.name) };
    // Mapped on an earlier run from the same product: the same place again
    const before = links[s.key] ? byCode.get(links[s.key]) : undefined;
    if (before) return { ...base, type: before.type, isCash: false, code: before.code, action: 'existing' as const, reason: 'Where it went on your last import' };
    const role = ROLES.find((r) => r.test(n, t));
    if (role && byCode.has(role.code)) return { ...base, type: byCode.get(role.code)!.type, isCash: false, code: role.code, action: 'existing' as const, reason: `Your ${role.why} in Get-ly` };
    const same = byName.get(n);
    if (same) return { ...base, type: same.type, code: same.code, action: 'existing' as const, reason: 'Same name in Get-ly' };
    const codeFree = s.sourceCode && !taken.has(s.sourceCode);
    if (codeFree) taken.add(s.sourceCode);
    const code = codeFree ? s.sourceCode : nextFreeCode(type || 'asset', taken);
    return { ...base, code, action: 'create' as const, reason: s.sourceCode && !codeFree ? `Code ${s.sourceCode} is used by a Get-ly account, so this gets ${code}` : 'New account' };
  });
};

// ---------- the whole plan ----------

const cell = (row: string[], mapping: Mapping, key: string) => {
  const at = mapping[key] ?? -1;
  return at >= 0 ? String(row[at] ?? '').trim() : '';
};

const isTotalRow = (text: string) => /^(total|grand total|net income|net profit|difference|balance c d|totals?\b)/i.test(text.trim()) || /^total\s/i.test(text.trim());

const round2 = (n: number) => Math.round(n * 100) / 100;

export type PlanOptions = { source: SourceId; cutover: string; existing: ExistingAccount[]; overrides?: Record<string, Partial<AccountPlan>>; links?: Record<string, string> };

export const buildPlan = (files: SwitchFile[], options: PlanOptions): Plan => {
  const problems: Problem[] = [];
  const of = (t: Target) => files.filter((f) => f.target === t);
  const dates = files.filter((f) => f.target === 'invoices' || f.target === 'bills')
    .flatMap((f) => f.body.slice(0, 200).flatMap((r) => [cell(r, f.mapping, 'date'), cell(r, f.mapping, 'due_date')]));
  const order = guessDateOrder(dates, options.source);

  if (!of('trial_balance').length) {
    problems.push({ file: '', severity: 'warning', message: 'No trial balance yet, so no opening balances will be brought over. Add the trial balance from the day before you switch to carry your bank, receivables, payables and equity across.' });
  }
  files.filter((f) => !f.target).forEach((f) => problems.push({ file: f.name, severity: 'error', message: 'We couldn’t tell what this file holds. Pick what it is, or remove it.' }));

  // Accounts, from the chart of accounts and the trial balance
  const sources = new Map<string, SourceAccount>();
  const addSource = (code: string, name: string, type: string) => {
    const split = splitName(code, name);
    if (!split.name && !split.code) return null;
    const key = accountKey(split.code, split.name);
    const had = sources.get(key);
    if (!had) sources.set(key, { key, sourceCode: split.code, name: split.name || split.code, sourceType: type });
    else if (!had.sourceType && type) had.sourceType = type;
    return key;
  };
  of('accounts').forEach((f) => f.body.forEach((r) => {
    const name = cell(r, f.mapping, 'name');
    if (isTotalRow(name)) return;
    addSource(cell(r, f.mapping, 'code'), name, cell(r, f.mapping, 'type'));
  }));

  type TbLine = { key: string; net: number; file: string; row: number };
  const tb: TbLine[] = [];
  of('trial_balance').forEach((f) => f.body.forEach((r, i) => {
    const name = cell(r, f.mapping, 'name');
    const code = cell(r, f.mapping, 'code');
    if (!name && !code) return;
    if (isTotalRow(name) || isTotalRow(code)) return;
    const hasDrCr = (f.mapping.debit ?? -1) >= 0 || (f.mapping.credit ?? -1) >= 0;
    const debit = hasDrCr ? parseAmount(cell(r, f.mapping, 'debit')) : null;
    const credit = hasDrCr ? parseAmount(cell(r, f.mapping, 'credit')) : null;
    const balance = parseAmount(cell(r, f.mapping, 'balance'));
    if (debit === null && credit === null && balance === null) return; // a heading row
    // A negative debit is a credit, and the other way round
    const net = hasDrCr ? round2((debit || 0) - (credit || 0)) : round2(balance || 0);
    const key = addSource(code, name, cell(r, f.mapping, 'type'));
    if (!key) return;
    if (net !== 0) tb.push({ key, net, file: f.name, row: f.headerAt + i + 2 });
  }));

  const planned = planAccounts(Array.from(sources.values()), options.existing, options.links).map((a) => {
    const o = options.overrides?.[a.key];
    return o ? { ...a, ...o } as AccountPlan : a;
  });
  const byKey = new Map(planned.map((a) => [a.key, a]));
  planned.forEach((a) => {
    if (a.action === 'create' && !a.type) problems.push({ file: '', severity: 'error', message: `We can’t tell what kind of account “${a.name}” is. Pick asset, liability, equity, income or expense for it below.` });
  });
  planned.forEach((a) => {
    if (a.action === 'create' && !a.code) problems.push({ file: '', severity: 'error', message: `Give “${a.name}” an account code below.` });
  });
  const createCodes = new Map<string, AccountPlan>();
  planned.filter((a) => a.action === 'create').forEach((a) => {
    const had = createCodes.get(a.code);
    if (had) problems.push({ file: '', severity: 'error', message: `“${a.name}” and “${had.name}” would both get code ${a.code}. Change one of them below.` });
    else if (options.existing.some((e) => e.code === a.code)) problems.push({ file: '', severity: 'error', message: `Code ${a.code} for “${a.name}” is already used in Get-ly. Change it below or point it at that account.` });
    createCodes.set(a.code, a);
  });

  // Opening balances, netted per Get-ly account
  const openingNet = new Map<string, number>();
  tb.forEach((l) => {
    const a = byKey.get(l.key);
    if (!a) return;
    openingNet.set(a.code, round2((openingNet.get(a.code) || 0) + l.net));
  });
  const opening = Array.from(openingNet.entries()).filter(([, n]) => n !== 0)
    .map(([code, n]) => ({ code, debit: n > 0 ? n : 0, credit: n < 0 ? -n : 0 }));
  const debit = round2(opening.reduce((s, l) => s + l.debit, 0));
  const credit = round2(opening.reduce((s, l) => s + l.credit, 0));
  if (tb.length && Math.abs(debit - credit) >= 0.005) {
    problems.push({ file: of('trial_balance')[0]?.name || '', severity: 'error', message: `The trial balance doesn’t balance: debits ${debit.toFixed(2)}, credits ${credit.toFixed(2)} (off by ${Math.abs(debit - credit).toFixed(2)}). Check the right columns are picked, or that the export includes every account.` });
  }
  planned.forEach((a) => {
    if (a.isCash && a.type !== 'asset') a.isCash = false;
  });

  // Customers and vendors
  const parties = (target: 'customers' | 'vendors') => {
    const seen = new Set<string>();
    const list: Payload['customers'] = [];
    let dupes = 0;
    of(target).forEach((f) => f.body.forEach((r, i) => {
      const name = cell(r, f.mapping, 'name');
      if (!name || isTotalRow(name)) {
        if (r.some(Boolean) && !name) problems.push({ file: f.name, row: f.headerAt + i + 2, severity: 'warning', message: 'No name, so this row is skipped' });
        return;
      }
      const k = clean(name) || name.trim().toLowerCase();
      if (seen.has(k)) { dupes += 1; return; }
      seen.add(k);
      const email = cell(r, f.mapping, 'email').toLowerCase();
      if (email && !/^[^@\s]+@[^@\s]+\.[^@\s]+$/.test(email)) problems.push({ file: f.name, row: f.headerAt + i + 2, severity: 'warning', message: `“${email}” doesn’t look like an email, so it is left off ${name}` });
      const address = ['address', 'city', 'postcode', 'country'].map((key) => cell(r, f.mapping, key)).filter(Boolean).join(', ');
      list.push({
        name, email: email && /^[^@\s]+@[^@\s]+\.[^@\s]+$/.test(email) ? email : null, phone: cell(r, f.mapping, 'phone') || null, address: address || null,
        tax_number: cell(r, f.mapping, 'tax_number') || null, ref: cell(r, f.mapping, 'ref') || null
      });
    }));
    if (dupes) problems.push({ file: of(target)[0]?.name || '', severity: 'warning', message: `${dupes} ${target === 'customers' ? 'customer' : 'vendor'} name${dupes === 1 ? ' appears' : 's appear'} more than once. Each is brought over once, from its first row.` });
    return list;
  };
  const customers = parties('customers');
  const vendors = parties('vendors');

  // Items
  const items: Payload['items'] = [];
  const skus = new Set<string>();
  of('items').forEach((f) => f.body.forEach((r, i) => {
    const name = cell(r, f.mapping, 'name');
    if (!name || isTotalRow(name)) return;
    let sku = cell(r, f.mapping, 'sku');
    if (!sku) sku = name.toUpperCase().replace(/[^A-Z0-9]+/g, '-').replace(/^-|-$/g, '').slice(0, 40);
    if (skus.has(sku.toLowerCase())) { problems.push({ file: f.name, row: f.headerAt + i + 2, severity: 'warning', message: `SKU ${sku} appears twice; the second is skipped` }); return; }
    skus.add(sku.toLowerCase());
    const price = parseAmount(cell(r, f.mapping, 'price'));
    if (price !== null && price < 0) problems.push({ file: f.name, row: f.headerAt + i + 2, severity: 'warning', message: `${name} has a negative price, so it is left blank` });
    items.push({ sku, name, price: price !== null && price >= 0 ? price : null, unit: cell(r, f.mapping, 'unit') || null, barcode: cell(r, f.mapping, 'barcode') || null, ref: cell(r, f.mapping, 'ref') || null });
  }));

  // Open invoices and bills. Xero and Odoo exports have one row per line, so rows are grouped by number.
  const documents = (target: 'invoices' | 'bills') => {
    const grouped = new Map<string, { number: string; party: string; date: string | null; due_date: string | null; balance: number | null; total: number; file: string; row: number }>();
    of(target).forEach((f) => f.body.forEach((r, i) => {
      const number = cell(r, f.mapping, 'number');
      const party = cell(r, f.mapping, 'party');
      if (!number && !party) return;
      if (isTotalRow(number) || isTotalRow(party)) return;
      if (!number || !party) {
        // QuickBooks puts the customer on a heading row above its invoices; carried down below
        return;
      }
      const key = `${clean(party)}|${number.toLowerCase()}`;
      const balance = parseAmount(cell(r, f.mapping, 'balance'));
      const total = parseAmount(cell(r, f.mapping, 'total')) || 0;
      const had = grouped.get(key);
      if (had) {
        // Line rows repeat the document's balance; take it once, but add up line totals
        if (had.balance === null && balance !== null) had.balance = balance;
        had.total = round2(had.total + total);
        return;
      }
      grouped.set(key, {
        number, party,
        date: parseDate(cell(r, f.mapping, 'date'), order),
        due_date: parseDate(cell(r, f.mapping, 'due_date'), order),
        balance, total, file: f.name, row: f.headerAt + i + 2
      });
    }));
    const list: Payload['invoices'] = [];
    grouped.forEach((d) => {
      const owed = d.balance !== null ? d.balance : d.total;
      if (!owed || Math.abs(owed) < 0.005) return; // paid in full: nothing to bring
      if (owed < 0) {
        problems.push({ file: d.file, row: d.row, severity: 'warning', message: `${target === 'invoices' ? 'Invoice' : 'Bill'} ${d.number} for ${d.party} is a credit of ${(-owed).toFixed(2)}. Credits aren’t brought over as documents; the trial balance still carries the amount.` });
        return;
      }
      list.push({ number: d.number, customer: d.party, date: d.date, due_date: d.due_date, balance: round2(owed) });
    });
    return list;
  };

  carryDownParties(of('invoices').concat(of('bills')));

  const invoices = documents('invoices');
  const billsRaw = documents('bills');
  const bills: Payload['bills'] = billsRaw.map((b) => ({ number: b.number, vendor: b.customer, date: b.date, due_date: b.due_date, balance: b.balance }));

  const receivables = round2(opening.filter((l) => l.code === '1200').reduce((s, l) => s + l.debit - l.credit, 0));
  const payables = round2(opening.filter((l) => l.code === '2000').reduce((s, l) => s + l.credit - l.debit, 0));
  const invTotal = round2(invoices.reduce((s, d) => s + d.balance, 0));
  const billTotal = round2(bills.reduce((s, d) => s + d.balance, 0));
  if (tb.length && invoices.length && Math.abs(invTotal - receivables) >= 0.01) {
    problems.push({ file: of('invoices')[0]?.name || '', severity: 'warning', message: `Open invoices add up to ${invTotal.toFixed(2)}, but receivables on the trial balance are ${receivables.toFixed(2)}. The trial balance is what goes on the books; the difference (${round2(receivables - invTotal).toFixed(2)}) stays on receivables without an invoice. Check the invoice report is as of the same date.` });
  }
  if (tb.length && bills.length && Math.abs(billTotal - payables) >= 0.01) {
    problems.push({ file: of('bills')[0]?.name || '', severity: 'warning', message: `Unpaid bills add up to ${billTotal.toFixed(2)}, but payables on the trial balance are ${payables.toFixed(2)}. The trial balance is what goes on the books; the difference (${round2(payables - billTotal).toFixed(2)}) stays on payables without a bill. Check the bills report is as of the same date.` });
  }
  if (!options.cutover) problems.push({ file: '', severity: 'error', message: 'Choose the date you are switching on.' });

  const usedCodes = new Set(opening.map((l) => l.code));
  const accounts = planned
    .filter((a) => a.action === 'create' && a.type)
    // Every account from the chart comes over, plus any trial balance line that had no chart row
    .map((a) => ({ code: a.code, name: a.name, type: a.type as string, is_cash: a.isCash }));
  usedCodes.forEach((code) => {
    if (!accounts.some((a) => a.code === code) && !options.existing.some((e) => e.code === code)) {
      problems.push({ file: '', severity: 'error', message: `Opening balance on account ${code} has nowhere to go.` });
    }
  });

  const account_links = planned.filter((a) => a.code && (a.action === 'existing' || a.type)).map((a) => ({ key: a.key, code: a.code }));
  const payload: Payload = { accounts, customers, vendors, items, invoices, bills, opening, account_links, source_id: options.source };
  return {
    payload,
    accounts: planned,
    problems,
    totals: { debit, credit, receivables, payables, invoices: invTotal, bills: billTotal },
    canImport: !problems.some((p) => p.severity === 'error') &&
      (accounts.length + customers.length + vendors.length + items.length + invoices.length + bills.length + opening.length) > 0
  };
};

// QuickBooks "Open Invoices" and "Unpaid Bills" put the customer or vendor on a heading row and
// leave that column empty on the rows under it. Fills it in, so each row stands on its own.
const carryDownParties = (files: SwitchFile[]) => {
  files.forEach((f) => {
    const party = f.mapping.party ?? -1;
    const number = f.mapping.number ?? -1;
    if (party < 0 || number < 0) return;
    let current = '';
    f.body.forEach((r) => {
      const p = String(r[party] ?? '').trim();
      const n = String(r[number] ?? '').trim();
      const filled = r.filter((c) => String(c ?? '').trim()).length;
      if (p && !n && filled === 1) { current = p; return; }
      if (p && /^total\b/i.test(p)) { current = ''; return; }
      if (!p && n && current) r[party] = current;
      // A heading in the first column with the party column elsewhere
      if (!p && !n && filled === 1 && String(r[0] ?? '').trim() && !/^total\b/i.test(String(r[0]))) current = String(r[0]).trim();
    });
  });
};

// What Claude is shown to match columns: the headers and a few rows, never the whole file
export const sampleFor = (file: SwitchFile, rows = 5) => ({
  name: file.name,
  headers: file.headers,
  rows: file.body.slice(0, rows),
  above: file.rows.slice(Math.max(0, file.headerAt - 4), file.headerAt).map((r) => r.filter(Boolean).join(' ')).filter(Boolean)
});

export const fieldList = (target: Target) => fieldsFor(target).map(({ key, label, required }) => ({ key, label, required: Boolean(required) }));
