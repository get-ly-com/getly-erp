// Server only. Shared pieces of the Discovery AI routes (research, registry): the model call with
// the AI guard, prices for cost tracking, and the text/URL helpers.
import { AiGuardBlocked, guardRequest, unmaskDeep } from '@/lib/aiGuard';
import { researchAiKey as aiKey, usageLimitMessage } from '@/lib/claude';
import { RouteError } from '@/lib/serverDb';

export const BLOCKED = ['linkedin.com', 'facebook.com', 'fb.com', 'instagram.com'];
export const BLOCKED_RE = /(^|\.)(linkedin\.com|facebook\.com|fb\.com|instagram\.com)$/i;
export const EMAIL_RE = /[A-Z0-9._%+-]+@[A-Z0-9.-]+\.[A-Z]{2,}/gi;
export const SEARCH_PRICE = 0.01; // $10 per 1,000 searches
// $ per million tokens (input, output)
export const PRICES: [RegExp, number, number][] = [
  [/^claude-opus-5-5/, 4, 20], [/^claude-opus/, 5, 25], [/^claude-sonnet-5-5/, 2, 10], [/^claude-sonnet-5/, 2, 10],
  [/^claude-sonnet/, 3, 15], [/^claude-haiku-5-5/, 0.1, 0.5], [/^claude-haiku/, 1, 5], [/^claude-fable/, 10, 50]
];
export const FALLBACK = /^claude-(sonnet-5-5|opus-5-5|opus-5|fable-5-1)$/;

// The email pitches what THIS business needs most, judged from its own website, not a fixed product line
export const NEED_RULE = [
  'Pick the one part of what we sell that this business needs most, from what it actually does: for example stock and purchasing for a trader or',
  'distributor, bookings and a till for a salon or restaurant, job scheduling for a field-service firm, projects and timesheets for a consultancy or',
  'agency, an online shop for a retailer, HR and payroll for a firm hiring fast, invoicing and VAT for a new company setting up its books.',
  'The opener is two plain sentences with no greeting: first, something specific you read on their website or in their registration;',
  'second, how that one part would help a business in their trade with it. No hype, no exclamation marks, never mention AI.',
  'Never put a link, web address or URL in the opener, not even ours: the email only asks for a reply.',
  'Also name their trade as precisely as you can in a few words, for example "dental clinic", "bakery", "electrical contractor", "building materials wholesaler".'
].join('\n');

// Openers never carry links, even if the model slips one in
export const noLinks = (s: string) => s.replace(/https?:\/\/\S+|www\.\S+|\b[a-z0-9-]+\.(com|net|org|io|co|ae|uk|sa|pk)\b\S*/gi, '').replace(/\s{2,}/g, ' ').trim();

export const host = (u: string) => { try { return new URL(u).hostname.toLowerCase().replace(/^www\./, ''); } catch { return ''; } };
export const normUrl = (u: string) => { try { const x = new URL(u); x.hash = ''; return x.toString().replace(/\/$/, ''); } catch { return ''; } };
export const clean = (v: unknown, n: number) => String(v ?? '').replace(EMAIL_RE, '').replace(/\s+/g, ' ').trim().slice(0, n);


export async function ask(model: string, body: Record<string, any>, beta: string[], timeoutMs = 240000) {
  const key = aiKey();
  if (!key) throw new RouteError('AI research isn’t switched on for this server', 503);
  const fallback = FALLBACK.test(model);
  // AI guard (8610): same injection check and personal data masking as every other model call
  const g = guardRequest(body);
  if (g.verdict === 'block') throw new RouteError(new AiGuardBlocked(g.findings).message, 422);
  const payload = { model, ...g.body, ...(fallback ? { fallbacks: 'default' } : {}) };
  const betas = [...beta, ...(fallback ? ['server-side-fallback-2026-07-01'] : [])];
  const response = await fetch('https://api.anthropic.com/v1/messages', {
    method: 'POST',
    headers: {
      'x-api-key': key, 'anthropic-version': '2023-06-01', 'content-type': 'application/json',
      ...(betas.length ? { 'anthropic-beta': betas.join(',') } : {})
    },
    body: JSON.stringify(payload),
    signal: AbortSignal.timeout(timeoutMs)
  });
  const json: any = await response.json().catch(() => null);
  if (!response.ok) {
    console.error('Discovery research model error:', response.status, json?.error?.type || '', String(json?.error?.message || '').slice(0, 300));
    if (response.status === 401 || response.status === 403) throw new RouteError('Research can’t sign in to Claude: the API key on this server needs replacing', 503);
    const limited = usageLimitMessage(response.status, json);
    if (limited) throw new RouteError(limited, 503);
    if (response.status === 429) throw new RouteError('Claude is busy right now. Try again in a minute.', 503);
    throw new RouteError('Research didn’t get an answer. Try again in a minute.', 502);
  }
  return unmaskDeep(json, g.vault);
}

