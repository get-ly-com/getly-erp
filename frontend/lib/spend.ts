import { useCallback, useEffect, useState } from 'react';
import { rpc } from './db';

export type Card = { id: string; name: string; last4: string; network: string; card_limit: number | null; is_active: boolean;
  employee_id: string; holder: string; to_review: number; posted: number; paid: number };
export type Txn = { id: string; card_id: string; txn_date: string; merchant: string; amount: number; status: string;
  category_id: string | null; note: string | null; claim_id: string | null };
export type Advance = { id: string; employee_id: string; person: string; amount: number; issued_on: string; status: string;
  note: string | null; outstanding: number };
export type Option = { id: string; name: string };
export type SpendData = { cards: Card[]; transactions: Txn[]; advances: Advance[]; categories: Option[];
  employees: Option[]; cash_accounts: Option[] };

export function useSpend() {
  const [data, setData] = useState<SpendData | null>(null);
  const [error, setError] = useState('');
  const load = useCallback(async () => {
    try {
      setData(await rpc<SpendData>('spend', 'overview'));
      setError('');
    } catch (err: any) {
      setError(err.message);
    }
  }, []);
  useEffect(() => { load(); }, [load]);
  return { data, error, setError, load };
}

export const TXN_STATUS: Record<string, string> = {
  open: 'To review', posted: 'Posted', personal: 'Personal', ignored: 'Ignored', matched: 'On a claim', settled: 'Settled'
};

// Reads a bank or card CSV export. Finds the date, description and amount columns by their
// headers; a statement with separate debit and credit columns is also handled.
// Charges come out positive and refunds negative.
export function parseStatement(text: string) {
  const rowsOf = (line: string) => {
    const out: string[] = [];
    let cur = '';
    let quoted = false;
    for (let i = 0; i < line.length; i += 1) {
      const ch = line[i];
      if (ch === '"') {
        if (quoted && line[i + 1] === '"') { cur += '"'; i += 1; } else quoted = !quoted;
      } else if ((ch === ',' || ch === ';' || ch === '\t') && !quoted) { out.push(cur.trim()); cur = ''; } else cur += ch;
    }
    out.push(cur.trim());
    return out;
  };
  const lines = text.split(/\r?\n/).filter((l) => l.trim());
  if (lines.length < 2) throw new Error('The file has no transactions');
  const head = rowsOf(lines[0]).map((h) => h.toLowerCase());
  const find = (...names: string[]) => head.findIndex((h) => names.some((n) => h.includes(n)));
  const iDate = find('date', 'posted');
  const iDesc = find('description', 'merchant', 'payee', 'details', 'narrative', 'name');
  const iAmt = find('amount', 'value');
  const iDebit = find('debit', 'withdrawal', 'charge');
  const iCredit = find('credit', 'deposit', 'refund');
  const iRef = find('reference', 'transaction id', 'id');
  if (iDate < 0 || iDesc < 0 || (iAmt < 0 && iDebit < 0)) {
    throw new Error('Could not find date, description and amount columns in this file');
  }
  const num = (v: string | undefined) => {
    if (!v) return 0;
    const negative = /^\(.*\)$/.test(v.trim()) || v.trim().startsWith('-');
    const n = Number(v.replace(/[^0-9.]/g, ''));
    return Number.isFinite(n) ? (negative ? -n : n) : 0;
  };
  const isoDate = (v: string) => {
    const s = v.trim();
    if (/^\d{4}-\d{2}-\d{2}/.test(s)) return s.slice(0, 10);
    const m = s.match(/^(\d{1,2})[/.-](\d{1,2})[/.-](\d{2,4})$/);
    if (m) {
      const year = m[3].length === 2 ? `20${m[3]}` : m[3];
      // Day first unless the first number can only be a month
      const [d, mo] = Number(m[1]) > 12 ? [m[1], m[2]] : Number(m[2]) > 12 ? [m[2], m[1]] : [m[1], m[2]];
      return `${year}-${mo.padStart(2, '0')}-${d.padStart(2, '0')}`;
    }
    const t = Date.parse(s);
    return Number.isNaN(t) ? '' : new Date(t).toISOString().slice(0, 10);
  };
  return lines.slice(1).map((line) => {
    const cells = rowsOf(line);
    const amount = iAmt >= 0 ? num(cells[iAmt]) : num(cells[iDebit]) - num(cells[iCredit]);
    return {
      date: isoDate(cells[iDate] || ''),
      merchant: cells[iDesc] || '',
      amount,
      external_id: iRef >= 0 && iRef !== iDate && iRef !== iDesc ? cells[iRef] || undefined : undefined
    };
  }).filter((l) => l.date && l.merchant && l.amount !== 0);
}
