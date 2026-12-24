// Partner money, shared by the partner portal and the platform's Distribution page. Amounts stay in the currency paid.
export type MoneyRow = { currency: string; held: number; ready: number; in_payout: number; paid: number };
export type LineStatus = 'accrued' | 'approved' | 'paid' | 'clawed_back';

export function money(amount: number, currency = 'USD'): string {
  const value = Number(amount || 0);
  return value.toLocaleString(undefined, { style: 'currency', currency, minimumFractionDigits: Number.isInteger(value) ? 0 : 2, maximumFractionDigits: 2 });
}

export const day = (value: string) => new Date(value).toLocaleDateString(undefined, { day: 'numeric', month: 'short', year: 'numeric' });

export function lineStatus(line: { status: LineStatus; payable_at: string; amount: number }, now = new Date()): string {
  if (line.status === 'clawed_back') return 'Cancelled';
  if (!Number(line.amount)) return 'No commission';
  if (line.status === 'paid') return 'Paid';
  if (line.status === 'approved') return 'In a payout';
  return new Date(line.payable_at) > now ? `Held until ${day(line.payable_at)}` : 'Ready to pay out';
}

// "$20 and €60", or "$0" when there is nothing
export function total(rows: MoneyRow[], pick: (row: MoneyRow) => number): string {
  const parts = rows.map((r) => ({ currency: r.currency, amount: pick(r) })).filter((r) => r.amount > 0);
  return parts.length ? parts.map((r) => money(r.amount, r.currency)).join(' and ') : money(0);
}
