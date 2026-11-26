// Reads a Tally (TallyPrime / Tally.ERP 9) XML export of masters into plain tables the switch
// importer already understands: chart of accounts, customers, suppliers, stock items, an opening
// trial balance and, when the ledgers carry bill-wise details, open invoices and bills.
// No imports, so it runs in the browser and in tests.
//
// Tally's rules this follows:
//   * Every ledger sits in a group, and groups chain up to one of Tally's 15 primary groups, which
//     decide whether it is an asset, liability, equity, income or expense.
//   * Amounts are signed: negative is debit, positive is credit (ISDEEMEDPOSITIVE = debit).
//   * Customers are ledgers under Sundry Debtors, suppliers under Sundry Creditors. Their balances
//     add up to receivables and payables, not to accounts of their own.
//   * OPENINGBALANCE is the balance at the start of the books in Tally (usually 1 April). For a
//     switch on any other day, the Trial Balance report exported to Excel is the one to use.
//   * Exports are often UTF-16 with a byte order mark; decodeTallyBytes handles that.

export type TallyTable = { name: string; rows: string[][] };

export const decodeTallyBytes = (bytes: Uint8Array): string => {
  if (bytes[0] === 0xff && bytes[1] === 0xfe) return new TextDecoder('utf-16le').decode(bytes.subarray(2));
  if (bytes[0] === 0xfe && bytes[1] === 0xff) return new TextDecoder('utf-16be').decode(bytes.subarray(2));
  // UTF-16 without a mark: every other byte of "<ENVELOPE" is zero
  if (bytes.length > 4 && bytes[1] === 0 && bytes[3] === 0) return new TextDecoder('utf-16le').decode(bytes);
  return new TextDecoder('utf-8').decode(bytes);
};

export const looksLikeTallyXml = (text: string) => /<ENVELOPE[\s>]/i.test(text.slice(0, 4000)) && /<TALLYMESSAGE|<LEDGER|<STOCKITEM|<VOUCHER/i.test(text.slice(0, 200000));

const unescape = (s: string) => s
  .replace(/&#(\d+);/g, (_, n) => { const c = Number(n); return c < 32 ? '' : String.fromCharCode(c); })
  .replace(/&#x([0-9a-f]+);/gi, (_, n) => { const c = parseInt(n, 16); return c < 32 ? '' : String.fromCharCode(c); })
  .replace(/&lt;/g, '<').replace(/&gt;/g, '>').replace(/&quot;/g, '"').replace(/&apos;/g, "'").replace(/&amp;/g, '&')
  // eslint-disable-next-line no-control-regex
  .replace(/[\u0000-\u001f]/g, '')
  .trim();

type Node = { tag: string; attrs: Record<string, string>; text: string; children: Node[] };

// A small, forgiving XML reader: enough for Tally's flat, attribute-light files
export const parseXml = (xml: string): Node => {
  const root: Node = { tag: '#root', attrs: {}, text: '', children: [] };
  const stack: Node[] = [root];
  const re = /<!--[\s\S]*?-->|<\?[\s\S]*?\?>|<!\[CDATA\[([\s\S]*?)\]\]>|<(\/?)([A-Za-z_][\w.:\-]*)((?:\s+[^\s=>/]+\s*=\s*(?:"[^"]*"|'[^']*'))*)\s*(\/?)>|([^<]+)/g;
  let m: RegExpExecArray | null;
  while ((m = re.exec(xml))) {
    const top = stack[stack.length - 1];
    if (m[1] !== undefined) { top.text += m[1]; continue; }
    if (m[3]) {
      if (m[2] === '/') {
        // Close up to the matching tag; tolerate stray closers
        for (let i = stack.length - 1; i > 0; i -= 1) {
          if (stack[i].tag === m[3].toUpperCase()) { stack.length = i; break; }
        }
        continue;
      }
      const attrs: Record<string, string> = {};
      (m[4] || '').replace(/([^\s=]+)\s*=\s*(?:"([^"]*)"|'([^']*)')/g, (_, k, a, b) => { attrs[k.toUpperCase()] = unescape(a ?? b ?? ''); return ''; });
      const node: Node = { tag: m[3].toUpperCase(), attrs, text: '', children: [] };
      top.children.push(node);
      if (!m[5]) stack.push(node);
      continue;
    }
    if (m[6] !== undefined && m[6].trim()) top.text += m[6];
  }
  return root;
};

const all = (node: Node, tag: string, out: Node[] = []): Node[] => {
  for (const c of node.children) {
    if (c.tag === tag) out.push(c);
    else all(c, tag, out);
  }
  return out;
};
const child = (node: Node, tag: string) => node.children.find((c) => c.tag === tag);
const textOf = (node: Node | undefined, tag: string) => (node ? unescape(child(node, tag)?.text || '') : '');
const nameOf = (node: Node) => unescape(node.attrs.NAME || '') || textOf(node, 'NAME') || unescape(child(child(node, 'NAME.LIST') || node, 'NAME')?.text || '');

// Tally's 15 primary groups and what kind of account each holds
const PRIMARY: Record<string, string> = {
  'capital account': 'equity',
  'reserves & surplus': 'equity',
  'loans (liability)': 'liability',
  'current liabilities': 'liability',
  'suspense a/c': 'liability',
  'branch / divisions': 'liability',
  'fixed assets': 'asset',
  'investments': 'asset',
  'current assets': 'asset',
  'misc. expenses (asset)': 'asset',
  'sales accounts': 'revenue',
  'direct incomes': 'revenue',
  'indirect incomes': 'revenue',
  'income (direct)': 'revenue',
  'income (indirect)': 'revenue',
  'purchase accounts': 'expense',
  'direct expenses': 'expense',
  'indirect expenses': 'expense',
  'expenses (direct)': 'expense',
  'expenses (indirect)': 'expense'
};
// Tally's built-in sub-groups, for files that leave out the GROUP masters
const BUILT_IN: Record<string, string> = {
  'bank accounts': 'current assets', 'cash-in-hand': 'current assets', 'deposits (asset)': 'current assets',
  'loans & advances (asset)': 'current assets', 'stock-in-hand': 'current assets', 'sundry debtors': 'current assets',
  'duties & taxes': 'current liabilities', 'provisions': 'current liabilities', 'sundry creditors': 'current liabilities',
  'bank od a/c': 'loans (liability)', 'bank occ a/c': 'loans (liability)', 'secured loans': 'loans (liability)', 'unsecured loans': 'loans (liability)',
  'reserves & surplus': 'capital account'
};

const amount = (raw: string) => {
  // "-1000.00", "1,000.00 Dr", "100.00/Nos", "₹ 5,000.00"
  const text = String(raw || '').split('/')[0].trim();
  if (!text) return 0;
  let sign = /^-/.test(text) ? -1 : 1;
  if (/\bdr\b/i.test(text)) sign = -1;
  if (/\bcr\b/i.test(text)) sign = 1;
  const n = Number(text.replace(/[^0-9.]/g, ''));
  return Number.isFinite(n) ? Math.round(sign * n * 100) / 100 : 0;
};

// Tally dates are YYYYMMDD
const tallyDate = (raw: string) => {
  const m = /^(\d{4})(\d{2})(\d{2})$/.exec(String(raw || '').trim());
  return m ? `${m[1]}-${m[2]}-${m[3]}` : String(raw || '').trim();
};

export type TallyRead = { tables: TallyTable[]; notes: string[] };

export const readTallyXml = (xml: string, fileName = 'Tally'): TallyRead => {
  const root = parseXml(xml);
  const base = fileName.replace(/\.[^.]+$/, '');
  const notes: string[] = [];

  const parentOf = new Map<string, string>();
  for (const g of all(root, 'GROUP')) {
    const name = nameOf(g);
    if (name) parentOf.set(name.toLowerCase(), unescape(textOf(g, 'PARENT')).toLowerCase());
  }
  const chain = (group: string) => {
    const seen: string[] = [];
    let at = group.toLowerCase();
    for (let i = 0; i < 30 && at && !seen.includes(at); i += 1) {
      seen.push(at);
      if (PRIMARY[at]) break;
      at = parentOf.get(at) ?? BUILT_IN[at] ?? '';
    }
    return seen;
  };
  const kindOf = (group: string) => {
    const c = chain(group);
    const primary = c.find((g) => PRIMARY[g]);
    return { type: primary ? PRIMARY[primary] : '', debtor: c.includes('sundry debtors'), creditor: c.includes('sundry creditors'), primary: primary || '' };
  };

  const accounts: string[][] = [['Ledger', 'Group', 'Type']];
  const customers: string[][] = [['Customer name', 'Email', 'Phone', 'Address', 'City', 'Pin code', 'Country', 'GSTIN', 'Ledger ID']];
  const vendors: string[][] = [['Supplier name', 'Email', 'Phone', 'Address', 'City', 'Pin code', 'Country', 'GSTIN', 'Ledger ID']];
  const tb: string[][] = [['Particulars', 'Group', 'Debit', 'Credit']];
  const invoices: string[][] = [['Invoice number', 'Customer', 'Invoice date', 'Due date', 'Pending amount']];
  const bills: string[][] = [['Bill number', 'Supplier', 'Bill date', 'Due date', 'Pending amount']];
  let receivables = 0;
  let payables = 0;
  let unknown = 0;

  for (const l of all(root, 'LEDGER')) {
    const name = nameOf(l);
    if (!name) continue;
    const group = unescape(textOf(l, 'PARENT'));
    const kind = kindOf(group);
    const opening = amount(textOf(l, 'OPENINGBALANCE'));
    // Tally's own "Profit & Loss A/c" ledger has no group: it is retained earnings
    const isPL = /^profit\s*&\s*loss a\/?c$/i.test(name) || (l.attrs.RESERVEDNAME || '').toLowerCase() === 'profit & loss a/c';
    if (!kind.type && !isPL) unknown += 1;

    if (kind.debtor || kind.creditor) {
      const addr = all(l, 'ADDRESS').map((a) => unescape(a.text)).filter(Boolean).join(', ');
      const gstin = textOf(l, 'PARTYGSTIN') || all(l, 'GSTIN').map((g) => unescape(g.text)).find(Boolean) || '';
      const row = [name, textOf(l, 'EMAIL'), textOf(l, 'LEDGERMOBILE') || textOf(l, 'LEDGERPHONE'), addr, textOf(l, 'LEDSTATENAME') || textOf(l, 'STATENAME'), textOf(l, 'PINCODE'), textOf(l, 'COUNTRYNAME') || textOf(l, 'COUNTRYOFRESIDENCE'), gstin, unescape(l.attrs.GUID || textOf(l, 'GUID'))];
      (kind.debtor ? customers : vendors).push(row);
      if (kind.debtor) receivables += opening; else payables += opening;
      // Bill-wise opening details: each pending bill is an open invoice or bill
      for (const b of all(l, 'BILLALLOCATIONS.LIST')) {
        const ref = textOf(b, 'NAME');
        const amt = amount(textOf(b, 'OPENINGBALANCE') || textOf(b, 'AMOUNT'));
        if (!ref || !amt) continue;
        const date = tallyDate(textOf(b, 'BILLDATE'));
        const credit = textOf(b, 'BILLCREDITPERIOD');
        const days = Number((/(\d+)/.exec(credit) || [])[1] || 0);
        let due = '';
        if (date && days && /^\d{4}-\d{2}-\d{2}$/.test(date)) {
          const d = new Date(`${date}T00:00:00Z`);
          d.setUTCDate(d.getUTCDate() + days);
          due = d.toISOString().slice(0, 10);
        } else if (/^\d{8}$/.test(credit.trim())) due = tallyDate(credit);
        // Owed to you is a debit (negative); owed by you is a credit (positive)
        if (kind.debtor) invoices.push([ref, name, date, due, String(-amt)]);
        else bills.push([ref, name, date, due, String(amt)]);
      }
      continue;
    }
    accounts.push([name, group || (isPL ? 'Capital Account' : ''), isPL ? 'equity' : kind.type]);
    if (opening) tb.push([isPL ? 'Retained earnings (Tally Profit & Loss A/c)' : name, group, opening < 0 ? String(-opening) : '', opening > 0 ? String(opening) : '']);
  }
  if (receivables) tb.push(['Sundry Debtors', 'Current Assets', receivables < 0 ? String(-receivables) : '', receivables > 0 ? String(receivables) : '']);
  if (payables) tb.push(['Sundry Creditors', 'Current Liabilities', payables < 0 ? String(-payables) : '', payables > 0 ? String(payables) : '']);

  const items: string[][] = [['Stock item', 'Item code', 'Unit', 'Selling price', 'Barcode']];
  let stockValue = 0;
  for (const s of all(root, 'STOCKITEM')) {
    const name = nameOf(s);
    if (!name) continue;
    // The latest selling price from the price list, else the standard selling price
    const prices = all(s, 'STANDARDSELLINGPRICE.LIST').concat(all(s, 'FULLPRICELIST.LIST'));
    const lastPrice = prices.map((p) => textOf(p, 'RATE') || textOf(p, 'PRICELEVELLIST.LIST')).filter(Boolean).pop() || '';
    const code = textOf(s, 'PARTNO') || textOf(s, 'ALIAS') || all(s, 'NAME').map((n) => unescape(n.text)).filter((n) => n && n !== name)[0] || '';
    items.push([name, code, textOf(s, 'BASEUNITS'), lastPrice ? String(Math.abs(amount(lastPrice))) : '', textOf(s, 'BARCODE') || textOf(s, 'GTIN')]);
    stockValue += amount(textOf(s, 'OPENINGVALUE'));
  }

  if (unknown) notes.push(`${unknown} ledger${unknown === 1 ? '' : 's'} sit in groups this file doesn’t describe. Export "All Masters" (not just ledgers) so every group comes with it, or pick the type for each below.`);
  if (stockValue) notes.push('Stock items carry an opening value in Tally. Stock quantities and values come over through a stock count in Get-ly, not here.');

  const tables: TallyTable[] = [];
  if (accounts.length > 1) tables.push({ name: `${base} - chart of accounts (ledgers).csv`, rows: accounts });
  if (customers.length > 1) tables.push({ name: `${base} - customers (Sundry Debtors).csv`, rows: customers });
  if (vendors.length > 1) tables.push({ name: `${base} - suppliers (Sundry Creditors).csv`, rows: vendors });
  if (items.length > 1) tables.push({ name: `${base} - stock items.csv`, rows: items });
  if (tb.length > 1) {
    tables.push({ name: `${base} - trial balance (opening balances in Tally).csv`, rows: tb });
    notes.push('The trial balance from this file is Tally’s opening balances (the start of the books there). If you switch on another day, also add Tally’s Trial Balance exported to Excel and remove this one.');
  }
  if (invoices.length > 1) tables.push({ name: `${base} - open invoices (bill-wise receivables).csv`, rows: invoices });
  if (bills.length > 1) tables.push({ name: `${base} - unpaid bills (bill-wise payables).csv`, rows: bills });
  if (!tables.length) notes.push('No ledgers or stock items were found in this XML. In Tally, use Export > Masters (All Masters) in XML format.');
  return { tables, notes };
};
