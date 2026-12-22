import type { NextApiRequest, NextApiResponse } from 'next';
import { openToTools, resourceOk, rpc, siteOrigin } from '@/lib/mcp/site';
import { overLimit } from '@/lib/serverDb';

// OAuth 2.1 token endpoint for AI tools: swaps a sign-in code (with its PKCE verifier) or a refresh token for new tokens
export const config = { api: { bodyParser: { sizeLimit: '16kb' } } };

export default async function handler(req: NextApiRequest, res: NextApiResponse) {
  const origin = siteOrigin(req);
  if (!origin) return res.status(404).json({ error: 'Not found' });
  if (openToTools(req, res, 'POST')) return;
  res.setHeader('Pragma', 'no-cache');
  if (await overLimit(req, res, 'mcp-token', 300, 60)) return;

  const body = req.body && typeof req.body === 'object' ? req.body : {};
  const field = (name: string) => (typeof body[name] === 'string' ? body[name] as string : '');
  // A field sent twice arrives as a list: refuse it rather than pick one
  if (Object.values(body).some((value) => typeof value !== 'string')) return res.status(400).json({ error: 'invalid_request' });
  if (!resourceOk(origin, body.resource)) return res.status(400).json({ error: 'invalid_target' });

  try {
    let out: any;
    if (field('grant_type') === 'authorization_code') {
      if (!field('code') || !field('code_verifier') || !field('redirect_uri') || !field('client_id')) return res.status(400).json({ error: 'invalid_request' });
      out = await rpc('mcp_exchange_code', { p_client: field('client_id'), p_code: field('code'), p_redirect: field('redirect_uri'), p_verifier: field('code_verifier') });
    } else if (field('grant_type') === 'refresh_token') {
      if (!field('refresh_token') || !field('client_id')) return res.status(400).json({ error: 'invalid_request' });
      out = await rpc('mcp_refresh', { p_client: field('client_id'), p_refresh: field('refresh_token') });
    } else {
      return res.status(400).json({ error: 'unsupported_grant_type' });
    }
    return res.status(out?.error ? 400 : 200).json(out);
  } catch (err: any) {
    console.error('MCP token failed:', err?.code, err?.message);
    return res.status(503).json({ error: 'temporarily_unavailable' });
  }
}
