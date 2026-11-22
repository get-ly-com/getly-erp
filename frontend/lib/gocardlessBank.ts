// Server only. GoCardless Bank Account Data (formerly Nordigen): open-banking feeds for banks in
// the EU and UK. Env: GOCARDLESS_SECRET_ID, GOCARDLESS_SECRET_KEY. The sandbox bank is
// "SANDBOXFINANCE_SFIN0000", which works with any keys.
import type { SupabaseClient } from '@supabase/supabase-js';
import { RouteError } from './serverDb';

const BASE = 'https://bankaccountdata.gocardless.com/api/v2';
export const GC_SANDBOX = 'SANDBOXFINANCE_SFIN0000';
export const gcConfigured = () => Boolean(process.env.GOCARDLESS_SECRET_ID && process.env.GOCARDLESS_SECRET_KEY);

let cached: { token: string; until: number } | null = null;

async function body(response: Response) {
  const json: any = await response.json().catch(() => null);
  if (!response.ok) {
    const detail = json?.detail || json?.summary || (json && typeof json === 'object' ? Object.values(json).flat().map((v: any) => v?.detail || v).join(' ') : '') || response.statusText;
    throw new RouteError(`GoCardless said: ${String(detail).slice(0, 300)}`, response.status === 401 || response.status === 403 ? 409 : 502);
  }
  return json;
}

async function token() {
  if (!gcConfigured()) throw new RouteError('GoCardless Bank Data needs keys on the server first: GOCARDLESS_SECRET_ID, GOCARDLESS_SECRET_KEY', 503);
  if (cached && cached.until > Date.now() + 60000) return cached.token;
  const t = await body(await fetch(`${BASE}/token/new/`, {
    method: 'POST', headers: { 'Content-Type': 'application/json', Accept: 'application/json' },
    body: JSON.stringify({ secret_id: process.env.GOCARDLESS_SECRET_ID, secret_key: process.env.GOCARDLESS_SECRET_KEY })
  }));
  cached = { token: t.access, until: Date.now() + Number(t.access_expires || 3600) * 1000 };
  return cached.token;
}

export async function gc(path: string, init: { method?: string; json?: any } = {}) {
  const response = await fetch(`${BASE}${path}`, {
    method: init.method || 'GET',
    headers: { Authorization: `Bearer ${await token()}`, Accept: 'application/json', 'Content-Type': 'application/json' },
    body: init.json ? JSON.stringify(init.json) : undefined
  });
  return body(response);
}

export async function gcInstitutions(country: string) {
  if (!/^[A-Z]{2}$/.test(country)) throw new RouteError('Choose a country');
  const list = await gc(`/institutions/?country=${country}`);
  return (list as any[]).map((i) => ({ id: i.id, name: i.name, logo: i.logo, days: Number(i.transaction_total_days || 90) }));
}

// The person picks their bank; GoCardless gives a link to the bank's own consent screen
export async function gcStart(institution: string, redirect: string, reference: string, days: number) {
  const agreement = await gc('/agreements/enduser/', {
    method: 'POST',
    json: { institution_id: institution, max_historical_days: Math.min(Math.max(days, 30), 730), access_valid_for_days: 90, access_scope: ['balances', 'details', 'transactions'] }
  }).catch(() => null); // some banks refuse custom agreements; the default (90 days) is then used
  const req = await gc('/requisitions/', {
    method: 'POST',
    json: { redirect, institution_id: institution, reference, user_language: 'EN', ...(agreement?.id ? { agreement: agreement.id } : {}) }
  });
  return { requisition: req.id as string, link: req.link as string };
}

export async function gcAccounts(requisition: string) {
  const r = await gc(`/requisitions/${encodeURIComponent(requisition)}/`);
  if (r.status !== 'LN') throw new RouteError(r.status === 'RJ' ? 'The bank refused the connection' : 'The bank hasn’t finished connecting yet. Try again in a moment.', 409);
  const accounts = await Promise.all((r.accounts || []).map(async (id: string) => {
    const d = await gc(`/accounts/${id}/details/`).catch(() => null);
    return { id, name: d?.account?.name || d?.account?.ownerName || 'Account', iban: d?.account?.iban || null, currency: d?.account?.currency || null };
  }));
  return { accounts, institution: r.institution_id as string };
}

// Booked transactions as feed lines (GoCardless: money in is positive already)
export async function gcLines(account: string, since?: string | null) {
  const from = since ? `?date_from=${since.slice(0, 10)}` : '';
  const r = await gc(`/accounts/${encodeURIComponent(account)}/transactions/${from}`);
  return ((r.transactions?.booked || []) as any[]).map((t) => {
    const amount = Number(t.transactionAmount?.amount);
    return {
      provider_txn_id: t.transactionId || t.internalTransactionId || undefined,
      date: String(t.bookingDate || t.valueDate || '').slice(0, 10),
      amount: Math.round(amount * 100) / 100,
      description: String(t.remittanceInformationUnstructured || (t.remittanceInformationUnstructuredArray || []).join(' ') || t.creditorName || t.debtorName || 'Bank transaction').slice(0, 500),
      counterparty: (amount < 0 ? t.creditorName : t.debtorName) || null,
      reference: t.endToEndId || t.entryReference || null,
      currency: t.transactionAmount?.currency || null
    };
  }).filter((l) => l.date && Number.isFinite(l.amount) && l.amount !== 0);
}

// accounting.* functions, as the signed-in person
export async function ledger<T = any>(db: SupabaseClient, name: string, args: Record<string, unknown>): Promise<T> {
  const { data, error } = await db.schema('accounting').rpc(name, args);
  if (error) throw new RouteError(error.message || 'That didn’t work', error.code === '42501' ? 403 : 400);
  return data as T;
}
