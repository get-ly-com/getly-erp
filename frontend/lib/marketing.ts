// Shared shapes and helpers for Marketing and the portal

export type EmailBlock =
  | { type: 'heading'; text: string }
  | { type: 'text'; text: string }
  | { type: 'image'; url: string; alt?: string; link?: string }
  | { type: 'button'; label: string; url: string }
  | { type: 'divider' };

export type PageBlock =
  | { type: 'hero'; heading: string; text?: string; image?: string; button?: string }
  | { type: 'text'; heading?: string; text: string }
  | { type: 'image'; image: string; alt?: string }
  | { type: 'form'; heading?: string; fields: FormField[]; button?: string; consent?: string }
  | { type: 'features' | 'steps' | 'faq' | 'proof'; heading?: string; text?: string; items: BlockItem[] }
  | { type: 'cta'; heading?: string; text?: string; button?: string };

// One entry in a list block: a benefit, a step, a question and its answer, or a quote and who said it
export type BlockItem = { title: string; text: string };

export type FormField = 'name' | 'email' | 'phone' | 'company' | 'message';
export const FORM_FIELDS: { key: FormField; label: string }[] = [
  { key: 'name', label: 'Name' },
  { key: 'email', label: 'Email' },
  { key: 'phone', label: 'Phone' },
  { key: 'company', label: 'Company' },
  { key: 'message', label: 'Message' }
];

export type Audience = { source?: 'all' | 'contacts' | 'leads'; lifecycle?: string[]; tags?: string[]; active_days?: string; inactive_days?: string };

export type Stats = {
  recipients: number; queued: number; sent: number; delivered: number; opened: number; clicked: number;
  bounced: number; unsubscribed: number; skipped: number; failed: number;
};

export const CAMPAIGN_STATUS: Record<string, { label: string; badge: string }> = {
  draft: { label: 'Draft', badge: 'draft' },
  scheduled: { label: 'Scheduled', badge: 'scheduled' },
  sending: { label: 'Sending', badge: 'pending' },
  sent: { label: 'Sent', badge: 'paid' },
  cancelled: { label: 'Stopped', badge: 'cancelled' }
};

export const SEND_STATUS: Record<string, { label: string; badge: string }> = {
  queued: { label: 'Waiting', badge: 'pending' },
  held: { label: 'Waiting', badge: 'pending' },
  sending: { label: 'Sending', badge: 'pending' },
  sent: { label: 'Delivered', badge: 'paid' },
  bounced: { label: 'Bounced', badge: 'failed' },
  skipped: { label: 'Not sent', badge: 'cancelled' },
  failed: { label: 'Not sent', badge: 'failed' },
  cancelled: { label: 'Stopped', badge: 'cancelled' }
};

export const pct = (part: number, whole: number) => (whole ? Math.round((part / whole) * 1000) / 10 : 0);
export const pctText = (part: number, whole: number) => (whole ? `${pct(part, whole)}%` : '-');

export const dayText = (value?: string | null) =>
  value ? new Date(value.length === 10 ? `${value}T00:00:00` : value).toLocaleDateString(undefined, { day: 'numeric', month: 'short', year: 'numeric' }) : '-';

export const dateTimeText = (value?: string | null) =>
  value ? new Date(value).toLocaleString(undefined, { day: 'numeric', month: 'short', hour: 'numeric', minute: '2-digit' }) : '-';

export const moneyText = (value: number | string | null | undefined, currency = 'USD') => {
  try {
    return new Intl.NumberFormat(undefined, { style: 'currency', currency: currency || 'USD', maximumFractionDigits: 2 }).format(Number(value) || 0);
  } catch {
    return `${currency} ${(Number(value) || 0).toFixed(2)}`;
  }
};

export const slugify = (value: string) =>
  value.toLowerCase().normalize('NFKD').replace(/[̀-ͯ]/g, '').replace(/[^a-z0-9]+/g, '-').replace(/^-+|-+$/g, '').slice(0, 60);

// A browser id for landing page visits, so a later sign-up can be joined to the first visit
export const visitorId = () => {
  try {
    let id = window.localStorage.getItem('getly-visitor');
    if (!id || !/^[0-9a-f-]{16,40}$/.test(id)) {
      id = (crypto as any).randomUUID ? crypto.randomUUID() : Array.from(crypto.getRandomValues(new Uint8Array(16)), (b) => b.toString(16).padStart(2, '0')).join('');
      window.localStorage.setItem('getly-visitor', id as string);
    }
    return id as string;
  } catch {
    return '';
  }
};

export const utmFromUrl = () => {
  if (typeof window === 'undefined') return {};
  const params = new URLSearchParams(window.location.search);
  const utm: Record<string, string> = {};
  for (const key of ['utm_source', 'utm_medium', 'utm_campaign', 'utm_content', 'utm_term']) {
    const value = (params.get(key) || '').trim().slice(0, 100);
    if (value) utm[key] = value;
  }
  return utm;
};

// RFM groups (marketing.profile_traits → rfm_segment)
export const RFM_LABEL: Record<string, string> = {
  champions: 'Champions', loyal: 'Loyal', new_customer: 'New customers', needs_attention: 'Need attention', at_risk: 'At risk', hibernating: 'Hibernating'
};
