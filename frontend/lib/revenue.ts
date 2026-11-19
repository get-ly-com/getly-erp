// Shared helpers for Revenue (pricing, recognition, orders, usage), Contracts and Travel.
// Every rule lives in the database (the revenue schema); these only format what it returns.

export const cur = (value: number | string | null | undefined, currency = 'USD') => {
  const n = Number(value || 0);
  try {
    return n.toLocaleString(undefined, { style: 'currency', currency });
  } catch {
    return `${currency} ${n.toFixed(2)}`;
  }
};

export const pct = (value: number | string | null | undefined, digits = 2) => {
  const n = Number(value || 0);
  return `${Number.isInteger(n) ? n : n.toFixed(digits).replace(/\.?0+$/, '')}%`;
};

export const day = (value: string | null | undefined) =>
  value ? new Date(`${value.slice(0, 10)}T00:00:00`).toLocaleDateString(undefined, { day: 'numeric', month: 'short', year: 'numeric' }) : '-';

export const month = (value: string) =>
  new Date(`${value.slice(0, 10)}T00:00:00`).toLocaleDateString(undefined, { month: 'short', year: 'numeric' });

export const daysUntil = (value: string | null | undefined) => {
  if (!value) return null;
  const now = new Date();
  const start = Date.UTC(now.getFullYear(), now.getMonth(), now.getDate());
  const [y, m, d] = value.slice(0, 10).split('-').map(Number);
  return Math.round((Date.UTC(y, m - 1, d) - start) / 86400000);
};

export const inDays = (value: string | null | undefined) => {
  const n = daysUntil(value);
  if (n === null) return '';
  if (n === 0) return 'today';
  if (n === 1) return 'tomorrow';
  if (n === -1) return 'yesterday';
  return n > 0 ? `in ${n} days` : `${-n} days ago`;
};

export const addDays = (value: string, days: number) => {
  const [y, m, d] = value.split('-').map(Number);
  const date = new Date(Date.UTC(y, m - 1, d + days));
  return date.toISOString().slice(0, 10);
};

// Pill class from globals.css, and the words, for each status in this schema
export const RC_STATUS: Record<string, [string, string]> = {
  draft: ['', 'Draft'], active: ['active', 'Earning'], completed: ['paid', 'Fully earned'], cancelled: ['cancelled', 'Cancelled']
};
export const ORDER_STATUS: Record<string, [string, string]> = {
  open: ['open', 'Open'], invoiced: ['posted', 'Invoiced'], cancelled: ['cancelled', 'Cancelled']
};
export const APPROVAL_STATUS: Record<string, [string, string]> = {
  not_needed: ['', 'No approval needed'], pending: ['pending', 'Waiting for approval'], approved: ['approved', 'Approved'], rejected: ['rejected', 'Not approved']
};
export const CONTRACT_STATUS: Record<string, [string, string]> = {
  draft: ['', 'Draft'], in_review: ['pending', 'In review'], approved: ['approved', 'Approved'], out_for_signature: ['sent', 'Out for signature'],
  active: ['active', 'Active'], expired: ['expired', 'Expired'], terminated: ['closed', 'Ended']
};
export const TRIP_STATUS: Record<string, [string, string]> = {
  draft: ['', 'Draft'], submitted: ['pending', 'Waiting for approval'], approved: ['approved', 'Approved'], rejected: ['rejected', 'Not approved'],
  booked: ['booked', 'Booked'], completed: ['paid', 'Done'], cancelled: ['cancelled', 'Cancelled']
};

export const KIND_LABEL: Record<string, string> = {
  customer: 'Customer', vendor: 'Vendor', nda: 'NDA', partner: 'Partner', employment: 'Employment', other: 'Other'
};
export const CLASS_LABEL: Record<string, string> = {
  economy: 'Economy', premium_economy: 'Premium economy', business: 'Business', first: 'First'
};
export const RULE_KIND: Record<string, string> = { volume: 'Volume tier', bundle: 'Bundle', discount: 'Discount' };
export const SSP_METHOD: Record<string, string> = {
  observed: 'Seen in standalone sales', market: 'Market price', cost_plus: 'Cost plus margin', residual: 'Residual'
};

export const pill = (map: Record<string, [string, string]>, status: string) => map[status] || ['', status];

export const errorText = (err: any) => (err && err.message) || 'That didn’t work. Please try again.';
