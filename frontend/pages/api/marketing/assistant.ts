import type { NextApiRequest, NextApiResponse } from 'next';
import { aiConnected, claude, textOf } from '@/lib/claude';
import { RouteError, limit, sendError, signedIn, subOf } from '@/lib/serverDb';

// POST /api/marketing/assistant { tenant, kind: 'segment' | 'journey', prompt }
// Turns a sentence ("customers who haven't bought in 3 months and opened our last email") into a
// segment, or a whole journey draft. Nothing is saved: the person reviews it in the editor first.

const STAGES = ['new', 'engaged', 'lead', 'customer', 'dormant'];
const RFM = ['champions', 'loyal', 'new_customer', 'needs_attention', 'at_risk', 'hibernating'];
const CHANNELS = ['web', 'email', 'sms', 'whatsapp'];

const AUDIENCE = {
  type: 'object', additionalProperties: false,
  required: ['stages', 'rfm', 'channels', 'sources', 'churn', 'inactive_days', 'min_score', 'max_score', 'last_event'],
  properties: {
    stages: { type: 'array', items: { type: 'string', enum: STAGES } },
    rfm: { type: 'array', items: { type: 'string', enum: RFM } },
    channels: { type: 'array', items: { type: 'string', enum: CHANNELS } },
    sources: { type: 'array', items: { type: 'string' } },
    churn: { type: 'string', enum: ['', 'high', 'medium', 'low'] },
    inactive_days: { type: 'integer' },
    min_score: { type: 'integer' },
    max_score: { type: 'integer' },
    last_event: { type: 'string' }
  }
};
const STEP = {
  type: 'object', additionalProperties: false,
  required: ['type', 'subject', 'text', 'button', 'url', 'hours', 'if', 'value', 'goto', 'best_time'],
  properties: {
    type: { type: 'string', enum: ['email', 'sms', 'wait', 'branch', 'inapp', 'exit'] },
    subject: { type: 'string' }, text: { type: 'string' }, button: { type: 'string' }, url: { type: 'string' },
    hours: { type: 'number' }, if: { type: 'string', enum: ['', 'opened', 'clicked', 'customer', 'stage', 'score', 'event', 'rfm'] },
    value: { type: 'string' }, goto: { type: 'integer' }, best_time: { type: 'boolean' }
  }
};
const JOURNEY = {
  type: 'object', additionalProperties: false, required: ['name', 'trigger', 'steps'],
  properties: {
    name: { type: 'string' },
    trigger: {
      type: 'object', additionalProperties: false, required: ['type', 'event', 'exit_on_purchase', 'audience'],
      properties: { type: { type: 'string', enum: ['form', 'segment', 'event', 'purchase', 'manual'] }, event: { type: 'string' }, exit_on_purchase: { type: 'boolean' }, audience: AUDIENCE }
    },
    steps: { type: 'array', items: STEP }
  }
};

const SYSTEM = `You build marketing automation for a small business in an ERP.
Profiles have: stage (new, engaged, lead, customer, dormant), score 0-100 from engagement, best channel, utm source,
RFM group from invoices (champions, loyal, new_customer, needs_attention, at_risk, hibernating), churn risk, days since last seen,
and the last website/app event (snake_case names like page_view, signup, cart_abandoned, trial_started).
Write in plain, warm, short English. Emails may use {{first_name}}, {{recommendations}} and {{offer_headline}}/{{offer_text}}.
For journeys: waits are in hours; a branch jumps to step "goto" (1-based) when true, otherwise continues; keep 3 to 10 steps;
SMS must end with "Reply STOP to opt out". Leave fields that don't apply as empty strings, 0 or false.
Never invent discounts or prices; say "[your offer]" if the business should fill one in.`;

const clean = (a: any) => ({
  stages: (a?.stages || []).filter((x: string) => STAGES.includes(x)),
  rfm: (a?.rfm || []).filter((x: string) => RFM.includes(x)),
  channels: (a?.channels || []).filter((x: string) => CHANNELS.includes(x)),
  sources: (a?.sources || []).map((s: string) => String(s).toLowerCase().trim()).filter(Boolean).slice(0, 10),
  ...(a?.churn ? { churn: a.churn } : {}),
  ...(a?.inactive_days > 0 ? { inactive_days: Math.min(3650, Math.round(a.inactive_days)) } : {}),
  ...(a?.min_score > 0 ? { min_score: Math.min(100, Math.round(a.min_score)) } : {}),
  ...(a?.max_score > 0 && a.max_score < 100 ? { max_score: Math.round(a.max_score) } : {}),
  ...(a?.last_event ? { last_event: String(a.last_event).toLowerCase().replace(/[^a-z0-9_ .:-]/g, '').slice(0, 60) } : {})
});

const cleanStep = (s: any, n: number) => {
  switch (s?.type) {
    case 'email': return { type: 'email', subject: String(s.subject || '').slice(0, 200), text: String(s.text || '').slice(0, 4000), ...(s.button && /^https:\/\//.test(s.url) ? { button: s.button, url: s.url } : {}), ...(s.best_time ? { best_time: true } : {}) };
    case 'sms': return { type: 'sms', text: String(s.text || '').slice(0, 1000) };
    case 'wait': return { type: 'wait', hours: Math.max(1, Math.min(24 * 365, Math.round(Number(s.hours) || 24))) };
    case 'branch': return { type: 'branch', if: s.if || 'opened', ...(s.value ? { value: String(s.value) } : {}), goto: Math.max(1, Math.min(n + 1, Math.round(Number(s.goto) || n + 1))) };
    case 'inapp': return { type: 'inapp', title: String(s.subject || s.text || '').slice(0, 200), text: String(s.text || '').slice(0, 2000) };
    case 'exit': return { type: 'exit' };
    default: return null;
  }
};

export default async function handler(req: NextApiRequest, res: NextApiResponse) {
  if (req.method !== 'POST') return res.status(405).json({ error: 'Use POST' });
  try {
    const { token, tenant, db } = signedIn(req);
    const prompt = String(req.body?.prompt || '').trim().slice(0, 1500);
    const kind = req.body?.kind === 'journey' ? 'journey' : 'segment';
    if (prompt.length < 4) throw new RouteError('Describe it in a sentence first');
    limit(`mkt-ai:${subOf(token) || token.slice(-16)}`, 10);
    // Members only (the cheapest check that proves it)
    const { error } = await db.schema('marketing').rpc('experience_list', { p_tenant: tenant });
    if (error) throw new RouteError('Not found', 404);
    if (!aiConnected()) throw new RouteError('The AI assistant isn’t switched on for this server yet', 503);

    const reply = await claude({
      max_tokens: 3000,
      output_config: { format: { type: 'json_schema', schema: kind === 'journey' ? JOURNEY : AUDIENCE } },
      system: SYSTEM,
      messages: [{ role: 'user', content: kind === 'journey' ? `Build a journey for: ${prompt}` : `Build a segment (audience filter) for: ${prompt}` }]
    });
    const text = textOf(reply.content);
    let out: any;
    try { out = JSON.parse(text.slice(text.indexOf('{'), text.lastIndexOf('}') + 1)); } catch { throw new RouteError('The assistant didn’t give a usable answer. Try rewording it.', 502); }

    if (kind === 'segment') return res.status(200).json({ audience: clean(out) });
    const raw = Array.isArray(out?.steps) ? out.steps.slice(0, 20) : [];
    const steps = raw.map((s: any) => cleanStep(s, raw.length)).filter(Boolean);
    const t = out?.trigger || {};
    return res.status(200).json({
      name: String(out?.name || 'New journey').slice(0, 150),
      trigger: {
        type: ['form', 'segment', 'event', 'purchase', 'manual'].includes(t.type) ? t.type : 'manual',
        ...(t.type === 'event' && t.event ? { event: String(t.event).toLowerCase().slice(0, 60) } : {}),
        ...(t.type === 'segment' ? { audience: clean(t.audience) } : {}),
        ...(t.exit_on_purchase ? { exit_on_purchase: true } : {})
      },
      steps
    });
  } catch (err) {
    sendError(res, err);
  }
}
