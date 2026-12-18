import { RouteError } from '@/lib/serverDb';

// Shared shape for saving a card with a company's OWN gateway and charging no-show / late-cancel fees to it
// later without the customer (migrations 981 and 1040). Each gateway has one adapter with three steps:
//   start   - opens the gateway's own hosted page where the customer types the card (we never see it)
//   finish  - after the customer comes back, asks the gateway which card was saved (ids, brand, last 4)
//   charge  - charges a fee to that card, merchant-initiated; bank authentication or a decline becomes
//             'needs_customer' so the fee falls back to a pay link
// Server-side only. Gateway keys come from scheduler.gateway_of (Vault) and never reach the browser.

export type Gateway = { provider: string; mode: 'test' | 'live'; config: Record<string, any>; secret: string };

export type StartInput = {
  customer_ref: string | null;    // the customer id from an earlier card on this gateway and mode, if any
  contact_id: string;             // our contact id (used where the gateway lets us name the customer ourselves)
  name: string; email: string | null; phone?: string | null; consent: string;
  setup_id: string;               // our own id for this setup, already inside return_url
  return_url: string;             // where the gateway sends the customer back
  cancel_url: string;
  booking: string; currency: string; company: string;
  purpose?: string;               // what the card is for, where the gateway shows it (default: no-show and late-cancel fees)
  methods?: string[];             // bank debits to offer besides a card (Stripe only: sepa_debit, us_bank_account, bacs_debit, au_becs_debit)
};
export type Started = { session: string; provider_ref: string | null; url: string; customer: string };

export type SetupRow = { session: string; provider_ref: string | null; customer_ref: string; query: Record<string, string> };
export type SavedCard = {
  method: string; agreement: string | null;
  brand: string | null; last4: string | null; exp_month: number | null; exp_year: number | null;
};

export type ChargeInput = {
  amount: number; currency: string; customer_ref: string; method_ref: string; agreement_ref: string | null;
  description: string; fee_id: string; attempt: number;
  origin?: string;                // our site, for gateways that insist on a return address even off-session
};
// 'pending': a bank debit was sent and the bank confirms it days later (through the gateway's webhook)
export type FeeCharge = { status: 'charged' | 'pending' | 'needs_customer' | 'failed'; ref: string | null; detail: string | null };

export type CardSaver = {
  name: string;
  start(gw: Gateway, input: StartInput): Promise<Started>;
  finish(gw: Gateway, setup: SetupRow): Promise<SavedCard | null>;
  charge(gw: Gateway, input: ChargeInput): Promise<FeeCharge>;
};

export type Reply = { ok: boolean; status: number; json: any };

// One HTTP call to a gateway, with a timeout and no redirects. Tests swap globalThis.fetch.
export async function send(name: string, url: string, init: { method?: string; headers?: Record<string, string>; body?: string }): Promise<Reply> {
  const controller = new AbortController();
  const timer = setTimeout(() => controller.abort(), 20000);
  try {
    const response = await fetch(url, { ...init, signal: controller.signal, redirect: 'error' });
    const text = await response.text();
    let json: any = null;
    try { json = text ? JSON.parse(text) : null; } catch { /* not JSON */ }
    return { ok: response.ok, status: response.status, json };
  } catch (err: any) {
    throw new RouteError(err?.name === 'AbortError' ? `${name} took too long to answer` : `${name} couldn’t be reached`, 502);
  } finally {
    clearTimeout(timer);
  }
}

export const refused = (name: string) => new RouteError(`${name} refused the company’s key. Check it in Shop settings.`, 502);

export const gatewayError = (name: string, r: Reply, message?: unknown) => {
  if (r.status === 401 || r.status === 403) return refused(name);
  const text = message || r.json?.message || r.json?.error?.message || r.json?.errors?.[0]?.message || r.json?.detail || r.json?.error_type;
  return new RouteError(`${name} said: ${text ? String(text).slice(0, 200) : `error ${r.status}`}`, 502);
};

export const validEmail = (value: unknown) => (typeof value === 'string' && /^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(value) ? value : undefined);

export const declined = (message: string) => ({
  status: 'needs_customer' as const, detail: `The card was declined${message ? `: ${message.slice(0, 160)}` : ''}. Send the customer the pay link.`
});
export const NEEDS_AUTH = 'The card’s bank wants the customer to confirm this payment. Send them the pay link.';

export const twoDigitYear = (y: unknown) => {
  const n = Number(y);
  if (!Number.isFinite(n) || n <= 0) return null;
  return n < 100 ? 2000 + n : n;
};
export const month = (m: unknown) => {
  const n = Number(m);
  return Number.isInteger(n) && n >= 1 && n <= 12 ? n : null;
};
export const last4 = (v: unknown) => {
  const s = String(v ?? '').replace(/\D/g, '');
  return s.length >= 4 ? s.slice(-4) : null;
};
