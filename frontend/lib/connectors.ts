// Ready-made connectors and the import wizard's fields. Shared by the pages and the API routes.
// Every record that comes in, from a file or a connector, goes through planning.import_rows, so a
// dry run shows exactly what will be made before anything is.

export type Provider = 'quickbooks' | 'xero' | 'shopify' | 'stripe';
export type ImportKind = 'customers' | 'vendors' | 'items' | 'opening_balances' | 'invoices' | 'bills' | 'bank_lines';

export const PROVIDERS: Record<Provider, {
  name: string; badge: string; line: string; kinds: ImportKind[]; needs: string; console: string; consoleName: string;
}> = {
  quickbooks: {
    name: 'QuickBooks Online', badge: 'QB', line: 'Bring in customers, vendors, items and open invoices and bills when you move over.',
    kinds: ['customers', 'vendors', 'items', 'invoices', 'bills'], needs: 'your own Intuit app (client ID and secret)',
    console: 'https://developer.intuit.com/app/developer/dashboard', consoleName: 'Intuit Developer'
  },
  xero: {
    name: 'Xero', badge: 'X', line: 'Bring in contacts, items and open sales and purchase invoices.',
    kinds: ['customers', 'vendors', 'items', 'invoices', 'bills'], needs: 'your own Xero app (client ID and secret)',
    console: 'https://developer.xero.com/app/manage', consoleName: 'Xero Developer'
  },
  shopify: {
    name: 'Shopify', badge: 'S', line: 'Products become stock items, unpaid orders become invoices, and new orders arrive as they happen.',
    kinds: ['customers', 'items', 'invoices'], needs: 'a custom app for your store (client ID and secret)',
    console: 'https://partners.shopify.com', consoleName: 'Shopify Partners or your store admin'
  },
  stripe: {
    name: 'Stripe payouts', badge: 'St', line: 'Payouts from Stripe to your bank arrive as bank lines, ready to match.',
    kinds: ['bank_lines'], needs: 'a restricted key that can read payouts',
    console: 'https://dashboard.stripe.com/apikeys', consoleName: 'Stripe dashboard'
  }
};

export const KIND_LABEL: Record<ImportKind, string> = {
  customers: 'Customers', vendors: 'Vendors', items: 'Stock items', opening_balances: 'Opening balances',
  invoices: 'Open invoices (what customers owe)', bills: 'Open bills (what you owe)', bank_lines: 'Bank lines'
};

export type Field = { key: string; label: string; required?: boolean; kind?: 'date' | 'money' | 'int'; hints: string[] };

export const FIELDS: Record<ImportKind, Field[]> = {
  customers: [
    { key: 'name', label: 'Name', required: true, hints: ['name', 'customer', 'company', 'display name', 'contact'] },
    { key: 'email', label: 'Email', hints: ['email', 'e-mail'] },
    { key: 'phone', label: 'Phone', hints: ['phone', 'mobile', 'tel'] },
    { key: 'address', label: 'Address', hints: ['address', 'street', 'billing address'] },
    { key: 'external_ref', label: 'Their ID in the old system', hints: ['id', 'customer id', 'ref'] }
  ],
  vendors: [
    { key: 'name', label: 'Name', required: true, hints: ['name', 'vendor', 'supplier', 'company', 'display name'] },
    { key: 'email', label: 'Email', hints: ['email', 'e-mail'] },
    { key: 'phone', label: 'Phone', hints: ['phone', 'mobile', 'tel'] },
    { key: 'address', label: 'Address', hints: ['address', 'street'] },
    { key: 'external_ref', label: 'Their ID in the old system', hints: ['id', 'vendor id', 'supplier id', 'ref'] }
  ],
  items: [
    { key: 'sku', label: 'SKU or item code', required: true, hints: ['sku', 'code', 'item code', 'product code'] },
    { key: 'name', label: 'Name', required: true, hints: ['name', 'item', 'product', 'description', 'title'] },
    { key: 'price', label: 'Sale price', kind: 'money', hints: ['price', 'sale price', 'sales price', 'unit price', 'rate'] },
    { key: 'quantity', label: 'In stock now', kind: 'int', hints: ['quantity', 'qty', 'on hand', 'stock', 'inventory'] },
    { key: 'unit_cost', label: 'Cost each', kind: 'money', hints: ['cost', 'unit cost', 'purchase cost', 'buy price'] },
    { key: 'reorder_level', label: 'Reorder at', kind: 'int', hints: ['reorder', 'reorder point', 'reorder level', 'min'] }
  ],
  opening_balances: [
    { key: 'account_code', label: 'Account code', required: true, hints: ['code', 'account code', 'account number', 'account'] },
    { key: 'debit', label: 'Debit', kind: 'money', hints: ['debit', 'dr'] },
    { key: 'credit', label: 'Credit', kind: 'money', hints: ['credit', 'cr'] }
  ],
  invoices: [
    { key: 'number', label: 'Invoice number', hints: ['number', 'invoice', 'invoice no', 'invoice number', 'doc number', 'num'] },
    { key: 'customer', label: 'Customer', required: true, hints: ['customer', 'client', 'name', 'contact'] },
    { key: 'date', label: 'Invoice date', required: true, kind: 'date', hints: ['date', 'invoice date', 'issue date', 'txn date'] },
    { key: 'due_date', label: 'Due date', kind: 'date', hints: ['due', 'due date'] },
    { key: 'amount', label: 'Still owed', required: true, kind: 'money', hints: ['balance', 'open balance', 'amount due', 'owed', 'outstanding', 'amount', 'total'] },
    { key: 'currency', label: 'Currency', hints: ['currency', 'ccy'] },
    { key: 'description', label: 'Description', hints: ['description', 'memo', 'reference'] }
  ],
  bills: [
    { key: 'number', label: 'Their bill number', hints: ['number', 'bill', 'bill no', 'reference', 'doc number', 'invoice'] },
    { key: 'vendor', label: 'Vendor', required: true, hints: ['vendor', 'supplier', 'name', 'contact'] },
    { key: 'date', label: 'Bill date', required: true, kind: 'date', hints: ['date', 'bill date', 'txn date'] },
    { key: 'due_date', label: 'Due date', kind: 'date', hints: ['due', 'due date'] },
    { key: 'amount', label: 'Still owed', required: true, kind: 'money', hints: ['balance', 'open balance', 'amount due', 'owed', 'outstanding', 'amount', 'total'] },
    { key: 'account_code', label: 'Expense account code', hints: ['account', 'account code', 'category'] },
    { key: 'description', label: 'Description', hints: ['description', 'memo'] }
  ],
  bank_lines: [
    { key: 'date', label: 'Date', required: true, kind: 'date', hints: ['date', 'posted', 'transaction date'] },
    { key: 'description', label: 'Description', required: true, hints: ['description', 'details', 'memo', 'narrative', 'payee'] },
    { key: 'amount', label: 'Amount (money in is positive)', required: true, kind: 'money', hints: ['amount', 'value'] },
    { key: 'external_ref', label: 'Reference', hints: ['id', 'reference', 'ref'] }
  ]
};

export type DateFormat = 'iso' | 'dmy' | 'mdy';

// "1,234.50", "$1,234.50", "(120.00)" and "-120" all become plain numbers
export const cleanMoney = (raw: string) => {
  const text = String(raw ?? '').trim();
  if (!text) return '';
  const negative = /^\(.*\)$/.test(text) || /^-/.test(text) || /-$/.test(text);
  const digits = text.replace(/[^0-9.]/g, '');
  if (!digits || !/^\d*\.?\d*$/.test(digits)) return text;
  return `${negative ? '-' : ''}${digits}`;
};

export const cleanDate = (raw: string, format: DateFormat, serial?: (n: number) => string) => {
  const text = String(raw ?? '').trim();
  if (!text) return '';
  if (/^\d{5}(\.\d+)?$/.test(text) && serial) return serial(Number(text));
  let m = text.match(/^(\d{4})[-/.](\d{1,2})[-/.](\d{1,2})/);
  if (m) return `${m[1]}-${m[2].padStart(2, '0')}-${m[3].padStart(2, '0')}`;
  m = text.match(/^(\d{1,2})[-/.](\d{1,2})[-/.](\d{2,4})/);
  if (m) {
    const year = m[3].length === 2 ? `20${m[3]}` : m[3];
    const [d, mo] = format === 'mdy' ? [m[2], m[1]] : [m[1], m[2]];
    return `${year}-${mo.padStart(2, '0')}-${d.padStart(2, '0')}`;
  }
  const parsed = new Date(text);
  return Number.isNaN(parsed.getTime()) ? text : parsed.toISOString().slice(0, 10);
};

// Picks the likeliest column for each field from the header row
export const guessMapping = (kind: ImportKind, header: string[]) => {
  const lower = header.map((h) => h.trim().toLowerCase());
  const used = new Set<number>();
  const map: Record<string, number> = {};
  for (const f of FIELDS[kind]) {
    let best = -1;
    for (const hint of f.hints) {
      const exact = lower.findIndex((h, i) => !used.has(i) && h === hint);
      if (exact >= 0) { best = exact; break; }
    }
    if (best < 0) {
      for (const hint of f.hints) {
        const part = lower.findIndex((h, i) => !used.has(i) && h.includes(hint));
        if (part >= 0) { best = part; break; }
      }
    }
    if (best >= 0) { map[f.key] = best; used.add(best); }
  }
  return map;
};

export const template = (kind: ImportKind) => [FIELDS[kind].map((f) => f.key)];
