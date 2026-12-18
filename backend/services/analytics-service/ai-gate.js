// The per-company AI opt-in for the backend services: the same checks as frontend/lib/aiGate.ts (migration 928).
// AI is off unless the company switched it on in Settings → AI, with either its own Anthropic key or Get-ly AI
// (our key, claude-haiku-5-5, capped and metered). Without that, callers use their rules-only path or say AI is
// off; nothing here ever falls back to the platform key on its own.
//  - begin(db, tenant, feature): for a signed-in person (db = their own Supabase client). Uses core.ai_begin /
//    core.ai_record. Throws an error with .status and a clear message when AI may not be used.
//  - beginServer(serviceDb, tenant, feature): for work with no person (scheduled jobs). Uses accounting.ai_srv_begin /
//    ai_srv_record (migration 1633, service role only). Returns null when AI may not be used.
// The same file sits in each service folder (accounting-service, analytics-service, brain-service/lib) because
// the services are deployed separately; keep the copies identical.
const crypto = require('crypto');
const { guardOptions } = require('./ai-guard');

const AI_MODEL = 'claude-haiku-5-5';
const gateError = (message, status) => Object.assign(new Error(message), { status, statusCode: status, expose: true });

// Must match sealKey/openKey in frontend/lib/aiGate.ts so a key saved in Settings → AI can be read here
const encKey = () => {
  const own = process.env.AI_KEYS_SECRET;
  if (own) return crypto.createHash('sha256').update(own).digest();
  const base = process.env.ANTHROPIC_API_KEY || process.env.SUPABASE_SERVICE_ROLE_KEY;
  if (!base) throw gateError('The saved API key can’t be read on this server.', 503);
  return Buffer.from(crypto.hkdfSync('sha256', base, 'getly-ai-keys', 'v1-tenant-api-keys', 32));
};

const openKey = (sealed) => {
  const [v, iv, tag, data] = String(sealed || '').split(':');
  if (v !== 'v1' || !iv || !tag || !data) throw gateError('The saved API key can’t be read. Add it again in Settings → AI.', 409);
  try {
    const d = crypto.createDecipheriv('aes-256-gcm', encKey(), Buffer.from(iv, 'base64'));
    d.setAuthTag(Buffer.from(tag, 'base64'));
    return Buffer.concat([d.update(Buffer.from(data, 'base64')), d.final()]).toString('utf8');
  } catch {
    throw gateError('The saved API key can’t be read. Add it again in Settings → AI.', 409);
  }
};

const tokens = (usage) => ({
  input: Number(usage?.input_tokens || 0) + Number(usage?.cache_read_input_tokens || 0) + Number(usage?.cache_creation_input_tokens || 0),
  output: Number(usage?.output_tokens || 0)
});

// gate answer -> { mode, key, model, usage(apiUsage), guard } (usage meters one call; guard = the company's
// AI guard switches and event logger from ./ai-guard, migration 8610: pass it to guardBody before every call)
const opened = (gate, feature, record, guard) => {
  const mode = gate.mode;
  const key = mode === 'own_key' ? openKey(gate.key_cipher) : process.env.ANTHROPIC_API_KEY;
  if (!key) throw gateError('Get-ly AI isn’t available on this server right now. Use your own key in Settings → AI.', 503);
  return {
    mode, key, model: AI_MODEL, guard,
    usage: async (apiUsage) => {
      if (!apiUsage) return;
      const { input, output } = tokens(apiUsage);
      try {
        const { error } = await record({ p_feature: feature, p_model: AI_MODEL, p_input: input, p_output: output });
        if (error) console.error('AI meter failed:', feature, error.message);
      } catch (e) {
        console.error('AI meter failed:', feature, e?.message || 'error');
      }
    }
  };
};

const begin = async (db, tenant, feature) => {
  if (process.env.AI_OPTIN_DISABLED === 'true') throw gateError('AI features are paused on this server.', 503);
  const { data: gate, error } = await db.schema('core').rpc('ai_begin', { p_tenant: tenant, p_feature: feature });
  if (error) throw gateError(error.message || 'Couldn’t check the AI setting', error.code === '42501' ? 403 : 400);
  if (!gate?.allowed) {
    const ask = gate?.can_manage ? '' : 'Ask the owner or an admin to ';
    if (gate?.reason === 'cap') throw gateError(`This month’s AI limit (${gate.cap} USD) is used up. ${gate.can_manage ? 'Raise it in Settings → AI.' : 'Ask the owner or an admin to raise it in Settings → AI.'}`, 403);
    if (gate?.reason === 'billing_card') throw gateError(`Get-ly AI is charged to a card each month and none is saved. ${ask ? `${ask}add` : 'Add'} one in Developer API → Billing, or use your own key in Settings → AI.`, 402);
    if (gate?.reason === 'billing_failed') throw gateError(`The last Get-ly AI bill could not be charged. ${ask ? `${ask}update` : 'Update'} the card in Developer API → Billing.`, 402);
    throw gateError(`This feature uses AI, which is off for your company. ${gate?.can_manage ? 'Turn it on in Settings → AI: use your own Anthropic key, or Get-ly AI.' : 'Ask the owner or an admin to turn it on in Settings → AI.'}`, 403);
  }
  const guard = await guardOptions(db, tenant, feature);
  return opened(gate, feature, (args) => db.schema('core').rpc('ai_record', { p_tenant: tenant, ...args }), guard);
};

const beginServer = async (serviceDb, tenant, feature) => {
  if (process.env.AI_OPTIN_DISABLED === 'true' || !serviceDb || !tenant) return null;
  try {
    const { data: gate, error } = await serviceDb.schema('accounting').rpc('ai_srv_begin', { p_tenant: tenant, p_feature: feature });
    if (error || !gate?.allowed) return null;
    const guard = await guardOptions(serviceDb, tenant, feature, { srv: true });
    return opened(gate, feature, (args) => serviceDb.schema('accounting').rpc('ai_srv_record', { p_tenant: tenant, ...args }), guard);
  } catch {
    return null;
  }
};

module.exports = { AI_MODEL, begin, beginServer };
