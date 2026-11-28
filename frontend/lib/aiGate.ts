// Server only. The one way an AI-only feature may call a model (migration 928).
// AI is off unless the company switched it on in Settings → AI, choosing either its own Anthropic key
// (billed by Anthropic to them; Get-ly charges nothing) or Get-ly AI (our key, claude-haiku-5-5, metered at 3x
// our provider cost, with a hard monthly cap). Every call checks the choice and cap first and meters after.
// Features that have a rule-based path keep using rules and never come here.
import { createCipheriv, createDecipheriv, createHash, hkdfSync, randomBytes } from 'crypto';
import { send, textOf, type Reply } from '@/lib/claude';
import { RouteError } from '@/lib/serverDb';
import { createClient } from '@supabase/supabase-js';

export const GETLY_MODEL = 'claude-haiku-5-5';

// Encryption key for companies' own API keys. AI_KEYS_SECRET if set; otherwise derived from a secret this
// server already holds. If that source secret changes, stored keys stop decrypting and must be re-entered.
function encKey(): Buffer {
  const own = process.env.AI_KEYS_SECRET;
  if (own) return createHash('sha256').update(own).digest();
  const base = process.env.ANTHROPIC_API_KEY || process.env.SUPABASE_SERVICE_ROLE_KEY;
  if (!base) throw new RouteError('Storing API keys isn’t set up on this server yet.', 503);
  return Buffer.from(hkdfSync('sha256', base, 'getly-ai-keys', 'v1-tenant-api-keys', 32));
}

export function sealKey(plain: string): string {
  const iv = randomBytes(12);
  const c = createCipheriv('aes-256-gcm', encKey(), iv);
  const data = Buffer.concat([c.update(plain, 'utf8'), c.final()]);
  return `v1:${iv.toString('base64')}:${c.getAuthTag().toString('base64')}:${data.toString('base64')}`;
}

function openKey(sealed: string): string {
  const [v, iv, tag, data] = sealed.split(':');
  if (v !== 'v1' || !iv || !tag || !data) throw new RouteError('The saved API key can’t be read. Add it again in Settings → AI.', 409);
  try {
    const d = createDecipheriv('aes-256-gcm', encKey(), Buffer.from(iv, 'base64'));
    d.setAuthTag(Buffer.from(tag, 'base64'));
    return Buffer.concat([d.update(Buffer.from(data, 'base64')), d.final()]).toString('utf8');
  } catch {
    throw new RouteError('The saved API key can’t be read. Add it again in Settings → AI.', 409);
  }
}

// Checks a key without spending anything (token counting is free)
export async function testKey(key: string): Promise<void> {
  const r = await fetch('https://api.anthropic.com/v1/messages/count_tokens', {
    method: 'POST',
    headers: { 'x-api-key': key, 'anthropic-version': '2023-06-01', 'content-type': 'application/json' },
    body: JSON.stringify({ model: GETLY_MODEL, messages: [{ role: 'user', content: 'ping' }] }),
    signal: AbortSignal.timeout(15000)
  }).catch(() => null);
  if (!r) throw new RouteError('Couldn’t reach Anthropic to check the key. Try again.', 502);
  if (r.status === 401 || r.status === 403) throw new RouteError('Anthropic refused that key. Check it and try again.', 400);
  if (!r.ok) throw new RouteError(`Anthropic answered ${r.status} while checking the key. Try again shortly.`, 502);
}

export type AiGate = { mode: 'own_key' | 'getly'; call: (body: Record<string, any>, opts?: { timeoutMs?: number }) => Promise<Reply> };

export const AI_OFF = (canManage: boolean) =>
  `This feature uses AI, which is off for your company. ${canManage ? 'Turn it on in Settings → AI: use your own Anthropic key, or Get-ly AI.' : 'Ask the owner or an admin to turn it on in Settings → AI.'}`;

// Throws a RouteError (403) with a clear message when AI is off or the month's limit is used up.
export async function aiFor(db: any, tenant: string, feature: string): Promise<AiGate> {
  if (process.env.AI_OPTIN_DISABLED === 'true') throw new RouteError('AI features are paused on this server.', 503);
  const { data: gate, error } = await db.schema('core').rpc('ai_begin', { p_tenant: tenant, p_feature: feature });
  if (error) throw new RouteError(error.message || 'Couldn’t check the AI setting', error.code === '42501' ? 403 : 400);
  if (!gate?.allowed) {
    if (gate?.reason === 'cap') throw new RouteError(`This month’s AI limit (${gate.cap} USD) is used up. ${gate.can_manage ? 'Raise it in Settings → AI.' : 'Ask the owner or an admin to raise it in Settings → AI.'}`, 403);
    const ask = gate?.can_manage ? '' : 'Ask the owner or an admin to ';
    if (gate?.reason === 'billing_card') throw new RouteError(`Get-ly AI is charged to a card each month and none is saved. ${ask ? `${ask}add` : 'Add'} one in Developer API → Billing, or use your own key in Settings → AI.`, 402);
    if (gate?.reason === 'billing_failed') throw new RouteError(`The last Get-ly AI bill could not be charged. ${ask ? `${ask}update` : 'Update'} the card in Developer API → Billing.`, 402);
    throw new RouteError(AI_OFF(Boolean(gate?.can_manage)), 403);
  }
  return opened(gate, feature, async (input, output) => {
    const { error: e } = await db.schema('core').rpc('ai_record', { p_tenant: tenant, p_feature: feature, p_model: GETLY_MODEL, p_input: input, p_output: output });
    if (e) console.error('AI meter failed:', feature, e.message);
  });
}

// An allowed gate answer -> a metered caller (the company's own key, or Get-ly AI on our key)
function opened(gate: any, feature: string, record: (input: number, output: number) => Promise<void>): AiGate {
  const mode = gate.mode as 'own_key' | 'getly';
  const key = mode === 'own_key' ? openKey(String(gate.key_cipher || '')) : process.env.ANTHROPIC_API_KEY;
  if (!key) throw new RouteError('Get-ly AI isn’t available on this server right now. Use your own key in Settings → AI.', 503);
  const model = GETLY_MODEL;
  return {
    mode,
    call: async (body, opts) => {
      // Haiku 5.5 thinks by default; keep these short tasks cheap unless a feature asks for more
      const req = { ...body, output_config: { effort: 'low', ...(body.output_config || {}) } };
      try {
        const reply = await send(key, model, req, false, opts?.timeoutMs);
        await record(reply.usage.input_tokens, reply.usage.output_tokens);
        return reply;
      } catch (err: any) {
        if (err?.usage) await record(err.usage.input_tokens, err.usage.output_tokens);
        throw err;
      }
    }
  };
}

// For server work with no signed-in person (bills arriving by email or WhatsApp, the scheduled morning email).
// Same opt-in, cap and metering as aiFor, through accounting.ai_srv_begin / ai_srv_record (migration 1633,
// service role only). Returns null whenever AI may not be used (company not opted in, cap reached, card missing,
// functions not there yet, no service key), so the caller keeps to its rules-only path. Never falls back to our key.
export async function aiForServer(tenant: string, feature: string): Promise<AiGate | null> {
  if (process.env.AI_OPTIN_DISABLED === 'true' || !tenant) return null;
  const url = process.env.NEXT_PUBLIC_SUPABASE_URL;
  const service = process.env.SUPABASE_SERVICE_ROLE_KEY;
  if (!url || !service) return null;
  const acc = createClient(url, service, { auth: { persistSession: false, autoRefreshToken: false } }).schema('accounting');
  const { data: gate, error } = await acc.rpc('ai_srv_begin', { p_tenant: tenant, p_feature: feature });
  if (error || !(gate as any)?.allowed) return null;
  try {
    return opened(gate, feature, async (input, output) => {
      const { error: e } = await acc.rpc('ai_srv_record', { p_tenant: tenant, p_feature: feature, p_model: GETLY_MODEL, p_input: input, p_output: output });
      if (e) console.error('AI meter failed:', feature, e.message);
    });
  } catch {
    return null;
  }
}

// Same as aiFor, but answers null instead of throwing, for features that have a rules-only path to fall back on
export async function aiIfOn(db: any, tenant: string, feature: string): Promise<AiGate | null> {
  try { return await aiFor(db, tenant, feature); } catch { return null; }
}

export { textOf };
