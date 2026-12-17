// Server only. The one way an AI-only feature may call a model (migration 928).
// AI is off unless the company switched it on in Settings → AI, choosing either its own Anthropic key
// (billed by Anthropic to them; ErpJoy charges nothing) or ErpJoy AI (our key, claude-haiku-5-5, metered at 3x
// our provider cost, with a hard monthly cap). Every call checks the choice and cap first and meters after.
// Features that have a rule-based path keep using rules and never come here.
import { createCipheriv, createDecipheriv, createHash, hkdfSync, randomBytes } from 'crypto';
import { send, textOf, type GuardOptions, type Reply } from '@/lib/claude';
import { AiGuardBlocked, DEFAULT_GUARD, type GuardSettings } from '@/lib/aiGuard';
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

export type AiGate = { mode: 'own_key' | 'getly'; model: string; task: string | null; call: (body: Record<string, any>, opts?: { timeoutMs?: number }) => Promise<Reply> };

// Model routing (migration 3000): core.ai_route picks the model for this feature from the company's policy, or
// refuses (keep data inside, way of reaching a model not allowed, no model for the task). Before 3000 is applied
// the function does not exist and the old behaviour stays: claude-haiku-5-5.
const ROUTE_REFUSED: Record<string, string> = {
  local_only: 'Your company keeps its data inside: AI that sends data to an outside provider is off. A self-hosted model can be saved in Settings → AI, but ErpJoy can’t call one yet, so this feature uses its rules.',
  channel_blocked: 'Your company’s AI policy doesn’t allow this way of reaching a model. Change “Model routing” in Settings → AI.',
  no_model: 'No connected model can do this kind of task. Change its task type in Settings → AI → Model routing.',
  model_unfit: 'The model chosen for this feature can’t do its task type. Pick another in Settings → AI → Model routing.'
};

async function routeFor(db: any, tenant: string, feature: string): Promise<{ model: string | null; task: string | null }> {
  const { data: route, error } = await db.schema('core').rpc('ai_route', { p_tenant: tenant, p_feature: feature });
  if (error) {
    // Not installed yet: same default as before routing existed
    if (error.code === 'PGRST202' || error.code === '42883') return { model: null, task: null };
    throw new RouteError(error.message || 'Couldn’t check the AI routing', error.code === '42501' ? 403 : 400);
  }
  if (!route?.allowed) {
    if (route?.reason === 'off') throw new RouteError(AI_OFF(Boolean(route?.can_manage)), 403);
    const why = ROUTE_REFUSED[String(route?.reason)] || 'Your company’s AI policy doesn’t allow this feature to use a model.';
    throw new RouteError(route?.can_manage ? why : `${why.replace(/ (Change|Pick) .*$/, '')} Ask the owner or an admin to check Settings → AI.`, 403);
  }
  return { model: route.model ? String(route.model) : null, task: route.task ? String(route.task) : null };
}

export const AI_OFF = (canManage: boolean) =>
  `This feature uses AI, which is off for your company. ${canManage ? 'Turn it on in Settings → AI: use your own Anthropic key, or ErpJoy AI.' : 'Ask the owner or an admin to turn it on in Settings → AI.'}`;

// Throws a RouteError (403) with a clear message when AI is off or the month's limit is used up.
export async function aiFor(db: any, tenant: string, feature: string): Promise<AiGate> {
  if (process.env.AI_OPTIN_DISABLED === 'true') throw new RouteError('AI features are paused on this server.', 503);
  const { data: gate, error } = await db.schema('core').rpc('ai_begin', { p_tenant: tenant, p_feature: feature });
  if (error) throw new RouteError(error.message || 'Couldn’t check the AI setting', error.code === '42501' ? 403 : 400);
  if (!gate?.allowed) {
    if (gate?.reason === 'cap') throw new RouteError(`This month’s AI limit (${gate.cap} USD) is used up. ${gate.can_manage ? 'Raise it in Settings → AI.' : 'Ask the owner or an admin to raise it in Settings → AI.'}`, 403);
    const ask = gate?.can_manage ? '' : 'Ask the owner or an admin to ';
    if (gate?.reason === 'billing_card') throw new RouteError(`ErpJoy AI is charged to a card each month and none is saved. ${ask ? `${ask}add` : 'Add'} one in Developer API → Billing, or use your own key in Settings → AI.`, 402);
    if (gate?.reason === 'billing_failed') throw new RouteError(`The last ErpJoy AI bill could not be charged. ${ask ? `${ask}update` : 'Update'} the card in Developer API → Billing.`, 402);
    throw new RouteError(AI_OFF(Boolean(gate?.can_manage)), 403);
  }
  // Opt-in passed (1633 gate); now the company's model routing (3000), which may still refuse
  const route = await routeFor(db, tenant, feature);
  const guard = await guardFor(db, tenant, feature, 'ai_guard_settings_get', 'ai_guard_record');
  return opened(gate, feature, route, async (model, input, output) => {
    const { error: e } = await db.schema('core').rpc('ai_record', { p_tenant: tenant, p_feature: feature, p_model: model, p_input: input, p_output: output });
    if (e) console.error('AI meter failed:', feature, e.message);
  }, guard);
}

// The company's AI guard switches (migration 8610) and a logger for what the guard flags or blocks.
// Before 8610 is applied the functions do not exist: the guard still runs with its safe defaults, unlogged.
async function guardFor(db: any, tenant: string, feature: string, getFn: string, recordFn: string): Promise<GuardOptions> {
  let settings: GuardSettings = DEFAULT_GUARD;
  const { data, error } = await db.rpc(getFn, { p_tenant: tenant });
  if (!error && data) {
    settings = { enabled: data.enabled !== false, block_injection: data.block_injection !== false, mask_pii: data.mask_pii !== false };
  } else if (error && error.code !== 'PGRST202' && error.code !== '42883') {
    console.error('AI guard settings failed:', feature, error.message);
  }
  return {
    settings,
    onEvent: async (ev) => {
      const { error: e } = await db.rpc(recordFn, {
        p_tenant: tenant, p_feature: feature, p_verdict: ev.verdict, p_masked: ev.masked,
        p_reasons: ev.findings.map((f) => ({ rule: f.rule, label: f.label, severity: f.severity, sample: f.sample }))
      });
      if (e && e.code !== 'PGRST202' && e.code !== '42883') console.error('AI guard log failed:', feature, e.message);
    }
  };
}

// An allowed gate answer -> a metered caller (the company's own key, or ErpJoy AI on our key)
function opened(gate: any, feature: string, route: { model: string | null; task: string | null },
  record: (model: string, input: number, output: number) => Promise<void>, guard: GuardOptions): AiGate {
  const mode = gate.mode as 'own_key' | 'getly';
  const key = mode === 'own_key' ? openKey(String(gate.key_cipher || '')) : process.env.ANTHROPIC_API_KEY;
  if (!key) throw new RouteError('ErpJoy AI isn’t available on this server right now. Use your own key in Settings → AI.', 503);
  // ErpJoy AI is always Haiku 5.5, whatever the route says (founder rule); own keys may use the model routed for the feature
  const model = mode === 'getly' ? GETLY_MODEL : route.model || GETLY_MODEL;
  return {
    mode,
    model,
    task: route.task,
    call: async (body, opts) => {
      // Haiku 5.5 thinks by default; keep these short tasks cheap unless a feature asks for more
      const req = { ...body, output_config: { effort: 'low', ...(body.output_config || {}) } };
      try {
        const reply = await send(key, model, req, false, opts?.timeoutMs, guard);
        await record(model, reply.usage.input_tokens, reply.usage.output_tokens);
        return reply;
      } catch (err: any) {
        if (err instanceof AiGuardBlocked) throw new RouteError(err.message, 422);
        if (err?.usage) await record(model, err.usage.input_tokens, err.usage.output_tokens);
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
    const pub = createClient(url, service, { auth: { persistSession: false, autoRefreshToken: false } });
    const guard = await guardFor(pub, tenant, feature, 'ai_guard_srv_settings', 'ai_guard_srv_record');
    // No signed-in person here, so core.ai_route (membership-checked) can't run: default model, Haiku 5.5 for ErpJoy AI
    return opened(gate, feature, { model: null, task: null }, async (model, input, output) => {
      const { error: e } = await acc.rpc('ai_srv_record', { p_tenant: tenant, p_feature: feature, p_model: model, p_input: input, p_output: output });
      if (e) console.error('AI meter failed:', feature, e.message);
    }, guard);
  } catch {
    return null;
  }
}

// Same as aiFor, but answers null instead of throwing, for features that have a rules-only path to fall back on
export async function aiIfOn(db: any, tenant: string, feature: string): Promise<AiGate | null> {
  try { return await aiFor(db, tenant, feature); } catch { return null; }
}

export { textOf };
