import type { NextApiRequest, NextApiResponse } from 'next';
import { clientIp, limitShared, shortHash } from '@/lib/serverDb';
import { serverRpc } from '@/lib/serverRpc';
import { serverKey } from '@/lib/waServer';
import { VISITOR_ID } from '@/lib/visitorTracking';

// POST /api/chat/visitor   { key: chat public key, token: conversation token, vid: ej_vid visitor id }  (migration 8455)
// Sent by the public chat page right after a chat starts, so the chat can later be tied to the visitor's page views.
// The conversation token proves the caller owns the conversation. Always answers 204: the page never learns more.

export const config = { api: { bodyParser: { sizeLimit: '2kb' } } };

const PER_IP_PER_MINUTE = 30;
const CHAT_TOKEN = /^[0-9a-f]{64}$/;
const CHAT_KEY = /^[0-9a-f]{32}$/;

export default async function handler(req: NextApiRequest, res: NextApiResponse) {
  res.setHeader('Cache-Control', 'no-store');
  if (req.method !== 'POST') return res.status(405).end();

  const { key, token, vid } = (req.body && typeof req.body === 'object' ? req.body : {}) as Record<string, unknown>;
  const srvKey = serverKey('messaging');
  if (!srvKey || typeof key !== 'string' || typeof token !== 'string' || typeof vid !== 'string'
    || !CHAT_KEY.test(key) || !CHAT_TOKEN.test(token) || !VISITOR_ID.test(vid)) {
    return res.status(204).end();
  }

  try {
    await limitShared(`chatvid8455:ip:${shortHash(clientIp(req) || 'unknown')}`, PER_IP_PER_MINUTE, 60);
  } catch {
    return res.status(429).end();
  }

  const result = await serverRpc('crm_chat_visitor', { p_key: srvKey, p_chat_key: key, p_token: token, p_visitor: vid });
  if (!result.ok) console.error('Chat visitor link failed:', result.error);
  return res.status(204).end();
}
