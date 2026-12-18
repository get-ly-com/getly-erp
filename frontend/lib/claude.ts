// Server only. One Messages API call, the same way the analytics service makes them: the key comes
// from ANTHROPIC_API_KEY on this server, a refused request can fall back on Anthropic's side, and a
// 400 for an optional setting is tried once more without it. Only the status is ever logged.

import { AiGuardBlocked, DEFAULT_GUARD, guardRequest, unmaskDeep, type Finding, type GuardSettings } from '@/lib/aiGuard';

export const MODEL = () => process.env.INTELLIGENCE_MODEL || 'claude-haiku-4-5';
// AI is off across the ERP for now (founder, 2026-11-21): every feature runs its rule-based path or says it is off.
// Set AI_ENABLED=true on the server to switch it back on; the key alone no longer does.
export const aiKey = () => (process.env.AI_ENABLED === 'true' ? process.env.ANTHROPIC_API_KEY : undefined);
export const aiConnected = () => Boolean(aiKey());
// Discovery prospect research only (founder, 2026-12-12): AI_RESEARCH_ENABLED=true switches AI on for
// that one route while every other AI feature stays off. Its spend is capped per tenant in the database.
export const researchAiKey = () =>
  (process.env.AI_ENABLED === 'true' || process.env.AI_RESEARCH_ENABLED === 'true' ? process.env.ANTHROPIC_API_KEY : undefined);
export const researchAiConnected = () => Boolean(researchAiKey());
export const AI_OFF_MESSAGE = 'AI features are switched off in ErpJoy for now.';

const FALLBACK_MODELS = /^claude-(sonnet-5-5|opus-5-5|opus-5|fable-5-1)$/;

// Anthropic answers 400 "You have reached your specified API usage limits. You will regain access on
// 2026-12-01 at 00:00 UTC." when the account's monthly spend limit is used up. Returns a clear sentence, or null.
export function usageLimitMessage(status: number, json: any): string | null {
  const msg = String(json?.error?.message || '');
  if (status !== 400 || !/usage limits/i.test(msg)) return null;
  const when = msg.match(/regain access on ([^.]+?)(?:\.|$)/i)?.[1]?.trim();
  return `Claude’s monthly usage limit for this server is used up.${when ? ` It resets on ${when}.` : ' It resets at the start of next month.'}`;
}

export type Block = { type: string; text?: string; name?: string; input?: any; id?: string };

export type Usage = { input_tokens: number; output_tokens: number };
export type Reply = { content: Block[]; stop_reason: string; usage: Usage };

export type GuardEvent = { verdict: 'flag' | 'block'; findings: Finding[]; masked: number };
export type GuardOptions = { settings?: GuardSettings; onEvent?: (e: GuardEvent) => Promise<void> | void };

// One Messages API call with a given key and model. Used by claude() (server key, AI_ENABLED) and by
// lib/aiGate.ts (per-company opt-in: the company's own key or ErpJoy AI).
// The AI guard (lib/aiGuard.ts, migration 8610) runs here, so no caller can skip it: the request is checked for
// prompt injection and personal data is masked before it leaves; the reply gets the real values back.
export async function send(key: string, model: string, body: Record<string, any>, plain = false, timeoutMs = 30000, guard?: GuardOptions): Promise<Reply> {
  const g = guardRequest(body, guard?.settings || DEFAULT_GUARD);
  if (g.verdict !== 'ok' && guard?.onEvent) {
    try { await guard.onEvent({ verdict: g.verdict, findings: g.findings, masked: g.masked }); } catch (e: any) { console.error('AI guard log failed:', e?.message); }
  }
  if (g.verdict === 'block') throw new AiGuardBlocked(g.findings);
  const reply = await post(key, model, g.body, plain, timeoutMs);
  return { ...reply, content: unmaskDeep(reply.content, g.vault) };
}

async function post(key: string, model: string, body: Record<string, any>, plain: boolean, timeoutMs: number): Promise<Reply> {
  const fallback = !plain && FALLBACK_MODELS.test(model);
  const payload: Record<string, any> = { model, ...body };
  if (fallback) payload.fallbacks = 'default';
  if (plain) delete payload.output_config;
  // Haiku 4.5 rejects effort but supports structured output, so only effort is dropped
  if (/^claude-haiku-4-5/.test(model) && payload.output_config) {
    const { effort, ...rest } = payload.output_config;
    payload.output_config = rest;
    if (!Object.keys(rest).length) delete payload.output_config;
  }
  const response = await fetch('https://api.anthropic.com/v1/messages', {
    method: 'POST',
    headers: {
      'x-api-key': key,
      'anthropic-version': '2023-06-01',
      'content-type': 'application/json',
      ...(fallback ? { 'anthropic-beta': 'server-side-fallback-2026-07-01' } : {})
    },
    body: JSON.stringify(payload),
    signal: AbortSignal.timeout(timeoutMs)
  });
  const json = await response.json().catch(() => null);
  if (!response.ok) {
    console.error('Ask model error:', response.status, json?.error?.type || '', String(json?.error?.message || '').slice(0, 200));
    const limited = usageLimitMessage(response.status, json);
    if (limited) throw new Error(limited);
    if (response.status === 401) throw new Error('The API key was refused. Check it in Settings → AI.');
    if (response.status === 400 && !plain) return post(key, model, body, true, timeoutMs);
    throw new Error(`model ${response.status}`);
  }
  const usage: Usage = { input_tokens: Number(json?.usage?.input_tokens || 0) + Number(json?.usage?.cache_read_input_tokens || 0) + Number(json?.usage?.cache_creation_input_tokens || 0),
    output_tokens: Number(json?.usage?.output_tokens || 0) };
  if (json?.stop_reason === 'refusal') throw Object.assign(new Error('refused'), { usage });
  return { content: json?.content || [], stop_reason: json?.stop_reason || '', usage };
}

export async function claude(body: Record<string, any>, plain = false): Promise<Reply> {
  const key = aiKey();
  if (!key) throw new Error(AI_OFF_MESSAGE);
  return send(key, MODEL(), body, plain);
}

export const textOf = (blocks: Block[]) => blocks.filter((b) => b.type === 'text').map((b) => b.text || '').join('\n').trim();
