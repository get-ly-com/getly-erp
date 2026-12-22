import type { NextApiRequest, NextApiResponse } from 'next';
import { openToTools, rpc, siteOrigin } from '@/lib/mcp/site';
import { overLimit } from '@/lib/serverDb';

// RFC 7009: an AI tool signs itself out. Always 200 for a token we don't know, so it can't be used to test tokens.
export const config = { api: { bodyParser: { sizeLimit: '16kb' } } };

export default async function handler(req: NextApiRequest, res: NextApiResponse) {
  if (!siteOrigin(req)) return res.status(404).json({ error: 'Not found' });
  if (openToTools(req, res, 'POST')) return;
  if (await overLimit(req, res, 'mcp-revoke', 60, 60)) return;
  const token = req.body?.token;
  if (typeof token !== 'string' || !token) return res.status(400).json({ error: 'invalid_request' });
  try {
    await rpc('mcp_revoke_token', { p_token: token });
    return res.status(200).json({});
  } catch (err: any) {
    console.error('MCP revoke failed:', err?.code, err?.message);
    return res.status(503).json({ error: 'temporarily_unavailable' });
  }
}
