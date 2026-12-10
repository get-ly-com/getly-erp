import { splitCsv } from './statements';

type Account = { id: string; code: string; name: string };
export type PastedLine = { account_id: string; cost_center_id: string; debit: string; credit: string };

const amount = (text: string) => {
  const clean = text.replace(/[,\s]/g, '');
  if (!clean) return 0;
  return /^\d+(\.\d{1,2})?$/.test(clean) ? Number(clean) : NaN;
};

// Rows copied from a spreadsheet: account (code, name or "code name"), debit, credit
export function parseJournalRows(text: string, accounts: Account[]) {
  const rows = text.includes('\t')
    ? text.split(/\r?\n/).map((row) => row.split('\t'))
    : splitCsv(text);
  const lookup = new Map<string, string>();
  accounts.forEach((account) => {
    [account.code, account.name, `${account.code} ${account.name}`]
      .forEach((label) => lookup.set(label.trim().toLowerCase(), account.id));
  });

  const lines: PastedLine[] = [];
  const errors: string[] = [];
  rows.forEach((cells, index) => {
    const [label = '', debitText = '', creditText = ''] = cells.map((cell) => cell.trim());
    if (!label && !debitText && !creditText) return;
    if (index === 0 && label.toLowerCase() === 'account') return;
    const row = `Row ${index + 1}`;
    const account_id = lookup.get(label.toLowerCase());
    const debit = amount(debitText);
    const credit = amount(creditText);
    if (!account_id) errors.push(`${row}: no account matches “${label}”`);
    else if (Number.isNaN(debit) || Number.isNaN(credit)) errors.push(`${row}: the amount is not a number`);
    else if ((debit > 0) === (credit > 0)) errors.push(`${row}: give a debit or a credit, not both or neither`);
    else lines.push({ account_id, cost_center_id: '', debit: debit ? String(debit) : '', credit: credit ? String(credit) : '' });
  });
  return { lines, errors };
}
