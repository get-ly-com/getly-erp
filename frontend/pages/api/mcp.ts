import type { NextApiRequest, NextApiResponse } from 'next';
import { answer, MAX_BATCH, NotSignedIn, TooMany, VERSIONS } from '@/lib/mcp/protocol';
import { openToTools, rpc, siteOrigin } from '@/lib/mcp/site';
import { clientIp, limit, tokenOf } from '@/lib/serverDb';

// ErpJoy's MCP server: the one address an AI tool (Claude, ChatGPT, Cursor...) connects to. Streamable HTTP, without
// sessions or streams. Sign-in is OAuth (pages/api/oauth, pages/oauth/authorize) or a personal key. See docs/mcp-server.md.
export const config = { api: { bodyParser: { sizeLimit: '256kb' } }, maxDuration: 30 };

const FAILED_PER_MINUTE = 300;
const rpcError = (code: number, message: string) => ({ jsonrpc: '2.0', id: null, error: { code, message } });

export default async function handler(req: NextApiRequest, res: NextApiResponse) {
  const origin = siteOrigin(req);
  if (!origin) return res.status(404).json({ error: 'Not found' });
  if (openToTools(req, res, 'POST')) return;

  const signInFirst = () => {
    // Guessing keys: they are 256 random bits, so this only keeps the noise off the database
    try { limit(`mcp-failed:${clientIp(req)}`, FAILED_PER_MINUTE); } catch { res.setHeader('Retry-After', '60'); return res.status(429).json(rpcError(-32000, 'Too many requests')); }
    const metadata = `${origin}/.well-known/oauth-protected-resource/api/mcp`;
    res.setHeader('WWW-Authenticate', `Bearer ${tokenOf(req) ? 'error="invalid_token", ' : ''}resource_metadata="${metadata}", scope="read write"`);
    return res.status(401).json(rpcError(-32001, 'Connect to ErpJoy first'));
  };

  const token = tokenOf(req);
  if (!/^ejm_(at|key)_[0-9a-f]{64}$/.test(token)) return signInFirst();

  const version = req.headers['mcp-protocol-version'];
  if (version && !VERSIONS.includes(String(version))) return res.status(400).json(rpcError(-32000, `Unsupported protocol version. Use one of: ${VERSIONS.join(', ')}`));

  const body = req.body;
  const messages = Array.isArray(body) ? body : [body];
  if (!messages.length || messages.length > MAX_BATCH) return res.status(400).json(rpcError(-32600, `Send 1 to ${MAX_BATCH} messages`));

  try {
    const answers: object[] = [];
    // One at a time: a later message may rely on what an earlier one saved
    for (const message of messages) {
      try {
        const out = await answer(message, { token, origin, rpc });
        if (out) answers.push(out);
      } catch (err) {
        // Once something in a batch has been answered (and maybe saved), those answers must still arrive
        if (!answers.length) throw err;
        answers.push({ jsonrpc: '2.0', id: message?.id ?? null, error: { code: -32000, message: err instanceof TooMany ? 'Too many requests. Wait a minute and try again.' : 'Not connected any more' } });
      }
    }
    if (!answers.length) return res.status(202).end();
    return res.status(200).json(Array.isArray(body) ? answers : answers[0]);
  } catch (err) {
    if (err instanceof NotSignedIn) return signInFirst();
    if (err instanceof TooMany) {
      res.setHeader('Retry-After', '60');
      return res.status(429).json(rpcError(-32000, 'Too many requests. Wait a minute and try again.'));
    }
    throw err;
  }
}
