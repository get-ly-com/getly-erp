import type { NextApiRequest, NextApiResponse } from 'next';
import { openToTools, rpc, siteOrigin } from '@/lib/mcp/site';
import { overLimit } from '@/lib/serverDb';
import { anyServiceKey } from '@/lib/serverKeys';

// RFC 7591: an AI tool introduces itself before the person signs in. This gives it nothing but an id: the person
// still has to sign in and allow it at /oauth/authorize.
export const config = { api: { bodyParser: { sizeLimit: '32kb' } } };

export default async function handler(req: NextApiRequest, res: NextApiResponse) {
  if (!siteOrigin(req)) return res.status(404).json({ error: 'Not found' });
  if (openToTools(req, res, 'POST')) return;
  if (await overLimit(req, res, 'mcp-register', 60, 60)) return;

  const { client_name: name, redirect_uris: redirects } = req.body || {};
  if (!Array.isArray(redirects) || !redirects.length || redirects.length > 10 || redirects.some((uri) => typeof uri !== 'string')) {
    return res.status(400).json({ error: 'invalid_redirect_uri', error_description: 'Send 1 to 10 redirect_uris' });
  }
  try {
    const out = await rpc('mcp_register_client', { p_key: anyServiceKey(), p_name: typeof name === 'string' ? name.slice(0, 200) : '', p_redirects: redirects });
    if (out?.error === 'temporarily_unavailable') return res.status(503).json(out);
    if (out?.error) return res.status(400).json({ ...out, error_description: 'Use https addresses, http on this computer, or an app address like cursor://' });
    return res.status(201).json({
      ...out,
      client_id_issued_at: Math.floor(Date.now() / 1000),
      token_endpoint_auth_method: 'none',
      grant_types: ['authorization_code', 'refresh_token'],
      response_types: ['code']
    });
  } catch (err: any) {
    console.error('MCP register failed:', err?.code, err?.message);
    return res.status(503).json({ error: 'temporarily_unavailable' });
  }
}
