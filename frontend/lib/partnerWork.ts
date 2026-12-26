// The partner's work, from approval to a customer who pays (migration 9510). Shared by the partner portal and the admin page.
export type Start = { agreed: boolean; payout: boolean; trained: boolean; listed: number; demo: boolean; day: number };
export type StepKey = 'agreement' | 'payout' | 'training' | 'businesses' | 'demo';
export type Contact = { name: string; email: string };
export type DealWork = { next_step: string | null; next_on: string | null; lost_reason: LostReason | null; lost_note: string | null; lead?: boolean; intro_asked?: boolean; declined?: boolean; contact?: Contact | null };
export type Prospect = { id: string; business: string; trade: string | null; contacted: boolean; deal: boolean };
export type PayoutMethod = 'bank' | 'wise' | 'paypal';
export type Work = {
  leads_ok?: boolean;   // from migration 9540
  start: Start; lead_days: number; leads: Record<string, string>; deals: Record<string, DealWork>; prospects: Prospect[];
  agreement: { version: number; body: string; signed: { name: string; at: string } | null } | null;
  payout: { method: PayoutMethod; account_name: string; hint: string; changed_at: string } | null;
};

export const TO_LIST = 10;
export const DEMO_DAYS = 14;
export const METHODS: Record<PayoutMethod, string> = { bank: 'Bank transfer', wise: 'Wise', paypal: 'PayPal' };
export const LOST_REASONS = {
  price: 'Too expensive', missing: 'Something they need is missing', other_product: 'Chose another product',
  no_reply: 'Stopped replying', not_now: 'Not now, maybe later', other: 'Something else'
} as const;
export type LostReason = keyof typeof LOST_REASONS;
export const STAGE_NAMES: Record<string, string> = { registered: 'New', demo: 'Demo', proposal: 'Offer', won: 'Won', lost: 'Lost' };

export function steps(start: Start): { key: StepKey; title: string; done: boolean }[] {
  return [
    { key: 'agreement', title: 'Accept the partner agreement', done: start.agreed },
    { key: 'payout', title: 'Say how you want to be paid', done: start.payout },
    { key: 'training', title: 'Read the training', done: start.trained },
    { key: 'businesses', title: `List ${TO_LIST} businesses you know`, done: start.listed >= TO_LIST },
    { key: 'demo', title: 'Give your first demo', done: start.demo }
  ];
}
export const doneCount = (start: Start) => steps(start).filter((s) => s.done).length;

// Days are compared as dates (YYYY-MM-DD), so the hour and the time zone never move a deal to another day
export const isoDay = (d = new Date()) => `${d.getFullYear()}-${String(d.getMonth() + 1).padStart(2, '0')}-${String(d.getDate()).padStart(2, '0')}`;

export function dueLabel(on: string | null, today = isoDay()): { text: string; late: boolean } {
  if (!on) return { text: '', late: false };
  const days = Math.round((Date.parse(on) - Date.parse(today)) / 86_400_000);
  if (days < 0) return { text: days === -1 ? '1 day late' : `${-days} days late`, late: true };
  if (days === 0) return { text: 'Today', late: false };
  return { text: days === 1 ? 'Tomorrow' : `In ${days} days`, late: false };
}

export function timeLeft(until: string, now = new Date()): string {
  const hours = Math.floor((Date.parse(until) - now.getTime()) / 3_600_000);
  if (hours < 1) return 'Less than an hour left';
  return hours < 48 ? `${hours} hour${hours === 1 ? '' : 's'} left` : `${Math.floor(hours / 24)} days left`;
}

// What needs doing first comes first; finished deals go to the end
export function byNextStep<T extends { id: string; stage: string }>(deals: T[], work: Record<string, DealWork>): T[] {
  const key = (d: T) => (d.stage === 'lost' ? '9999-02' : work[d.id]?.next_on || '9999-01');
  return [...deals].sort((a, b) => (key(a) < key(b) ? -1 : key(a) > key(b) ? 1 : 0));
}
