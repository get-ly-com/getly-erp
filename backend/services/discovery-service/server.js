require('dotenv').config();
// AI is off across the ERP for now (founder, 2026-11-21). Without AI_ENABLED=true every AI path sees no key and runs its rule-based fallback or says it is off.
if (process.env.AI_ENABLED !== 'true') delete process.env.ANTHROPIC_API_KEY;
const crypto = require('crypto');
const express = require('express');
const { svcClient } = require('./svc-client');
const { guardBody, guardOptions, unmaskDeep } = require('./ai-guard');

// Discovery agents: each agent asks Claude to search the web for REAL companies in one industry
// that fit a tenant's ideal customer, then saves them as scored prospects in discovery.prospects
// (one discovery.sources row per agent, kind 'agent'). People review them on the Discovery page and
// send the good ones to CRM. Nothing is invented: a contact detail is only kept when Claude found
// it published.
//
// This replaces the separate "getly-discovery-workers" Railway project (discovery-backend).
//
//   GET  /health                      what is on, what is running
//   GET  /agents                      the agents and their last run (needs the job secret)
//   POST /internal/run/:code|all      start runs (needs the job secret; the worker calls /all daily)
//
// Env: SUPABASE_URL, SUPABASE_ANON_KEY, SERVER_KEY_DISCOVERY, ANTHROPIC_API_KEY, DISCOVERY_JOB_SECRET (16+ chars,
// same value on the worker), DISCOVERY_TENANT_ID (the tenant whose prospects these are: ErpJoy's own),
// optional DISCOVERY_MODEL, PROSPECTS_PER_RUN, ICP (used when the tenant saved no ideal customer).

const app = express();
app.use(express.json({ limit: '16kb' }));
const PORT = process.env.PORT || 3014;

const MODEL = process.env.DISCOVERY_MODEL || 'claude-opus-5-5';
const PER_RUN = Math.min(Math.max(Number(process.env.PROSPECTS_PER_RUN || 10) || 10, 1), 25);
const TENANT = process.env.DISCOVERY_TENANT_ID || '';
const SECRET = process.env.DISCOVERY_JOB_SECRET || '';
const DEFAULT_ICP = process.env.ICP
  || 'Small and mid-size businesses (5-500 employees) that would benefit from an all-in-one business suite: CRM, invoicing, accounting, inventory, HR and AI business insights. Growing companies juggling several separate tools are the best fit.';

const AGENTS = {
  'AGT-001-SAAS': { name: 'SaaS & Tech', spec: 'B2B SaaS and software companies' },
  'AGT-002-HEALTH': { name: 'Healthcare', spec: 'healthcare clinics, practices and health-tech companies' },
  'AGT-003-FINTECH': { name: 'FinTech', spec: 'fintech and financial services firms' },
  'AGT-004-MANUFACTURING': { name: 'Manufacturing', spec: 'small and mid-size manufacturers and industrial suppliers' },
  'AGT-005-RETAIL': { name: 'Retail', spec: 'retail and e-commerce businesses' },
  'AGT-006-REALESTATE': { name: 'Real Estate', spec: 'real estate agencies, property managers and proptech' },
  'AGT-007-PROFESSIONAL': { name: 'Professional Services', spec: 'agencies, consultancies, accounting and law firms' },
  'AGT-008-EDUCATION': { name: 'Education', spec: 'training providers, schools and edtech companies' },
  'AGT-009-HOSPITALITY': { name: 'Hospitality', spec: 'hotels, restaurant groups and travel companies' },
  'AGT-010-LOGISTICS': { name: 'Logistics', spec: 'logistics, delivery and distribution companies' }
};

// The Discovery key (SERVER_KEY_DISCOVERY) through public.svc_call; no service-role key (migration 3214)
const db = svcClient('SERVER_KEY_DISCOVERY', 'discovery');
const configured = () => Boolean(db && TENANT && process.env.ANTHROPIC_API_KEY);

const rpc = async (name, params) => {
  const { data, error } = await db.rpc(name, params);
  if (error) throw new Error(`${name}: ${error.message}`);
  return data;
};

// Claude with web search; continues while the server pauses a long search turn
// AI guard (8610): the prompt carries record content (company profile, offer, known prospects), so it is checked
// for injection and personal data is masked before it leaves; the reply gets the real values back. Uses the
// Discovery company's AI guard switches and logs to its AI guard screen when this service's key may (fails open).
const searchWithClaude = async (prompt) => {
  const guard = await guardOptions(db, TENANT, 'discovery_prospects', { srv: true });
  const guarded = await guardBody({ messages: [{ role: 'user', content: prompt }] }, guard);
  const messages = guarded.body.messages;
  let payload;
  for (let turn = 0; turn < 5; turn++) {
    const response = await fetch('https://api.anthropic.com/v1/messages', {
      method: 'POST',
      headers: {
        'x-api-key': process.env.ANTHROPIC_API_KEY,
        'anthropic-version': '2023-06-01',
        'anthropic-beta': 'server-side-fallback-2026-07-01',
        'content-type': 'application/json'
      },
      body: JSON.stringify({
        model: MODEL,
        fallbacks: 'default',
        max_tokens: 32000,
        output_config: { effort: 'medium' },
        tools: [{ type: 'web_search_20260209', name: 'web_search', max_uses: 15 }],
        messages
      }),
      signal: AbortSignal.timeout(10 * 60 * 1000)
    });
    payload = await response.json().catch(() => null);
    if (!response.ok) throw new Error(`Claude answered ${response.status} ${payload?.error?.type || ''}`.trim());
    if (payload.stop_reason !== 'pause_turn') break;
    messages.push({ role: 'assistant', content: payload.content });
  }
  if (payload?.stop_reason === 'refusal') throw new Error('Claude declined this search');
  return unmaskDeep((payload?.content || []).filter((b) => b.type === 'text').map((b) => b.text).join(''), guarded.vault);
};

const findProspects = async (code) => {
  const agent = AGENTS[code];
  const ctx = await rpc('agent_context', { p_tenant: TENANT, p_code: code });
  const icp = ctx.ideal_customer || DEFAULT_ICP;
  const text = await searchWithClaude(`You are a B2B prospecting researcher for ${ctx.company || 'ErpJoy'}.
${ctx.offer ? `What they sell: ${ctx.offer}\n` : ''}Ideal customer profile: ${icp}
Industry focus: ${agent.spec}.

Use web search to find ${PER_RUN} REAL, currently operating companies in this industry that fit the ICP. For each, find a decision maker (founder, CEO, owner, ops or finance lead) and public business contact details only if they are published on the company's own site or a public profile. Never invent names, emails or phone numbers: leave a field empty when you can't verify it.
Skip these companies, already found: ${(ctx.known || []).join('; ') || 'none'}.

Finish with ONLY a JSON array, no prose, each item:
{"company":string,"website":string,"name":string,"job_title":string,"email":string,"phone":string,"country":string,"icp_score":number 0-100,"reason":string (one sentence on fit),"source_url":string}`);
  // Prose before the JSON can hold brackets (citations, "[ity]"), so try each '[' until an array parses
  const end = text.lastIndexOf(']');
  let list = null;
  for (let i = text.indexOf('['); i !== -1 && i < end && list === null; i = text.indexOf('[', i + 1)) {
    try { const parsed = JSON.parse(text.slice(i, end + 1)); if (Array.isArray(parsed)) list = parsed; } catch { /* next '[' */ }
  }
  if (!list) throw new Error('No prospect list in Claude’s answer');
  return (Array.isArray(list) ? list : [])
    .filter((p) => p && typeof p.company === 'string' && p.company.trim() && typeof p.icp_score === 'number')
    .map((p) => ({
      company: p.company.trim(),
      website: p.website || '',
      // discovery.prospects has no contact columns; the found contact goes in the signal, for the lead's notes
      signal: [
        [p.name, p.job_title].filter(Boolean).join(', '),
        p.email && `Email: ${String(p.email).trim().toLowerCase()}`,
        p.phone && `Phone: ${p.phone}`,
        p.country && `Country: ${p.country}`,
        `Found by the ${agent.name} agent`
      ].filter(Boolean).join(' · '),
      link: p.source_url || '',
      score: Math.max(0, Math.min(100, Math.round(p.icp_score))),
      reason: String(p.reason || '')
    }));
};

const running = new Set();

const runAgent = async (code) => {
  if (running.has(code)) return;
  running.add(code);
  const started = Date.now();
  try {
    const items = await findProspects(code);
    const result = await rpc('agent_save', { p_tenant: TENANT, p_code: code, p_name: `${AGENTS[code].name} agent`, p_items: items, p_error: null });
    console.log(`[${code}] found ${items.length}, added ${result.added} in ${Math.round((Date.now() - started) / 1000)}s`);
  } catch (error) {
    console.error(`[${code}] failed:`, error.message);
    await rpc('agent_save', { p_tenant: TENANT, p_code: code, p_name: `${AGENTS[code].name} agent`, p_items: [], p_error: error.message })
      .catch((e) => console.error(`[${code}] could not record the failure:`, e.message));
  } finally {
    running.delete(code);
  }
};

const digest = (value) => crypto.createHash('sha256').update(String(value)).digest();
const fromWorker = (req, res, next) => {
  const given = req.headers['x-discovery-secret'] || '';
  if (SECRET.length < 16 || !crypto.timingSafeEqual(digest(SECRET), digest(given))) return res.status(404).json({ error: 'Not found' });
  next();
};

app.get('/health', (req, res) => res.json({
  status: 'ok', service: 'discovery-service', configured: configured(), ai: Boolean(process.env.ANTHROPIC_API_KEY),
  model: MODEL, agents: Object.keys(AGENTS).length, running: [...running]
}));

app.get('/agents', fromWorker, async (req, res, next) => {
  try {
    const ctx = configured() ? await rpc('agent_context', { p_tenant: TENANT, p_code: 'NONE' }) : { runs: [] };
    const last = Object.fromEntries((ctx.runs || []).map((r) => [r.code, r]));
    res.json({
      agents: Object.entries(AGENTS).map(([id, a]) => ({ id, name: a.name, specialization: a.spec, batchSize: PER_RUN,
        status: running.has(id) ? 'RUNNING' : 'IDLE', last_run: last[id] || null }))
    });
  } catch (error) { next(error); }
});

app.post('/internal/run/:code', fromWorker, (req, res) => {
  if (!configured()) return res.status(503).json({ error: 'Set SUPABASE_URL, SUPABASE_ANON_KEY, SERVER_KEY_DISCOVERY, ANTHROPIC_API_KEY and DISCOVERY_TENANT_ID first' });
  const codes = req.params.code === 'all' ? Object.keys(AGENTS) : [req.params.code];
  if (!codes.every((c) => Object.prototype.hasOwnProperty.call(AGENTS, c))) return res.status(404).json({ error: 'Agent not found' });
  const started = codes.filter((c) => !running.has(c));
  // one at a time keeps the web-search spend and rate limits predictable
  (async () => { for (const c of started) await runAgent(c); })();
  res.status(202).json({ started, already_running: codes.filter((c) => !started.includes(c)) });
});

app.use((err, req, res, next) => {
  if (res.headersSent) return next(err);
  console.error('Error:', err.message);
  res.status(500).json({ error: 'Internal server error' });
});

process.on('unhandledRejection', (reason) => console.error('Unhandled rejection:', reason));

app.listen(PORT, () => console.log(`Discovery service on ${PORT}: ${Object.keys(AGENTS).length} agents, ${configured() ? 'ready' : 'not configured'} (${MODEL})`));
