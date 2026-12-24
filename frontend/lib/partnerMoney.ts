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
  // Below zero: the customer was refunded after the partner was paid
  if (Number(line.amount) < 0) return line.status === 'accrued' ? 'Comes off the next payout' : 'Taken off a payout';
  if (line.status === 'paid') return 'Paid';
  if (line.status === 'approved') return 'In a payout';
  return new Date(line.payable_at) > now ? `Held until ${day(line.payable_at)}` : 'Ready to pay out';
}

const PAYOUT_NAMES: Record<string, string> = { draft: 'Being prepared', approved: 'On its way', paid: 'Paid', cancelled: 'Cancelled' };
export const payoutStatus = (status: string) => PAYOUT_NAMES[status] || status;

// "$20 and €60", or "$0" when there is nothing. Below zero means it comes off the next payout.
export function total(rows: MoneyRow[], pick: (row: MoneyRow) => number): string {
  const parts = rows.map((r) => ({ currency: r.currency, amount: pick(r) })).filter((r) => r.amount !== 0);
  return parts.length ? parts.map((r) => money(r.amount, r.currency)).join(' and ') : money(0);
}
