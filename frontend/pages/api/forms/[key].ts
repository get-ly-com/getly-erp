// Public endpoint for lead forms on a company's own website (migration 8452, script /embed/form.js).
//   GET  /api/forms/<key>  the form definition (fields, labels, button text, thank-you) and nothing else
//   POST /api/forms/<key>  one submission: { data: { <field key>: value }, website: '' (honeypot), visitor_id?, page_url? }
// Browsers may only call it from the form's own websites (CORS). Rate limited per caller address and per form.
// The database functions need the messaging server key, so this route is the only way in.
import type { NextApiRequest, NextApiResponse } from 'next';
import { clientIp, limitShared, overLimit, shortHash, userClient } from '@/lib/serverDb';
import { serverKey } from '@/lib/waServer';
import { checkSubmission, hostAllowed, hostOf, KEY_RE, type PublicForm } from '@/lib/webForms';

export const config = { api: { bodyParser: { sizeLimit: '32kb' } } };

type Stored = PublicForm & { allowed_domains: string[] };

async function loadForm(srvKey: string, key: string): Promise<Stored | null> {
  const { data, error } = await userClient('').rpc('web_form_public', { p_server_key: srvKey, p_key: key });
  if (error) throw new Error(error.message);
  return (data as Stored) || null;
}

function parseBody(req: NextApiRequest): Record<string, any> {
  if (req.body && typeof req.body === 'object') return req.body;
  if (typeof req.body === 'string') { try { const b = JSON.parse(req.body); return b && typeof b === 'object' ? b : {}; } catch { return {}; } }
  return {};
}

export default async function handler(req: NextApiRequest, res: NextApiResponse) {
  res.setHeader('Cache-Control', 'no-store');
  res.setHeader('Vary', 'Origin');
  const key = String(req.query.key || '');
  if (!KEY_RE.test(key)) return res.status(404).json({ error: 'This form is not available' });
  if (!['GET', 'POST', 'OPTIONS'].includes(req.method || '')) {
    res.setHeader('Allow', 'GET, POST, OPTIONS');
    return res.status(405).json({ error: 'Method not allowed' });
  }
  if (await overLimit(req, res, req.method === 'POST' ? 'webform-post' : 'webform-get', req.method === 'POST' ? 10 : 60)) return;

  const srvKey = serverKey('messaging');
  if (!srvKey) return res.status(503).json({ error: 'Forms aren’t set up on this server yet' });

  let form: Stored | null;
  try { form = await loadForm(srvKey, key); }
  catch (err: any) { console.error('Web form lookup failed:', err?.message || err); return res.status(500).json({ error: 'Something went wrong. Please try again.' }); }
  if (!form) return res.status(404).json({ error: 'This form is not available' });

  const origin = String(req.headers.origin || '');
  const host = hostOf(origin);
  const allowed = hostAllowed(host, form.allowed_domains || []);
  if (allowed) {
    res.setHeader('Access-Control-Allow-Origin', origin);
    res.setHeader('Access-Control-Allow-Methods', 'GET, POST, OPTIONS');
    res.setHeader('Access-Control-Allow-Headers', 'Content-Type');
    res.setHeader('Access-Control-Max-Age', '600');
  }
  if (req.method === 'OPTIONS') return res.status(allowed ? 204 : 403).end();
  if (!allowed) return res.status(403).json({ error: 'This form is not set up for this website' });

  if (req.method === 'GET') {
    const { name, fields, submit_label, thanks_message, redirect_url } = form;
    return res.status(200).json({ name, fields, submit_label, thanks_message, redirect_url });
  }

  const body = parseBody(req);
  // Honeypot: people never see this field, bots fill it. Answer as if it worked and keep nothing.
  if (typeof body.website === 'string' && body.website.trim() !== '') {
    return res.status(200).json({ thanks_message: form.thanks_message, redirect_url: form.redirect_url });
  }
  const data = body.data && typeof body.data === 'object' && !Array.isArray(body.data) ? body.data : {};
  const checked = checkSubmission(form, data);
  if ('error' in checked) return res.status(400).json({ error: checked.error });

  try { await limitShared(`webform-form:${key}`, 30, 60); }
  catch (err: any) { return res.status(429).json({ error: err?.message || 'Too many requests. Try again shortly.' }); }

  const visitor = typeof body.visitor_id === 'string' && /^[A-Za-z0-9_-]{8,64}$/.test(body.visitor_id) ? body.visitor_id : '';
  const pageUrl = typeof body.page_url === 'string' && hostOf(body.page_url) === host ? body.page_url.slice(0, 500) : '';
  const meta = {
    origin_host: host, page_url: pageUrl, visitor_id: visitor,
    ip_hash: shortHash(clientIp(req) || 'unknown'), user_agent: String(req.headers['user-agent'] || '').slice(0, 300)
  };
  const { data: out, error } = await userClient('').rpc('web_form_submit', { p_server_key: srvKey, p_key: key, p_data: checked.values, p_meta: meta });
  if (error) {
    if (error.code === 'P0001') return res.status(400).json({ error: error.message });
    if (error.code === '42501') return res.status(403).json({ error: 'This form is not set up for this website' });
    console.error('Web form submit failed:', error.message);
    return res.status(500).json({ error: 'Something went wrong. Please try again.' });
  }
  return res.status(200).json({ thanks_message: out?.thanks_message || form.thanks_message, redirect_url: out?.redirect_url || null });
}
