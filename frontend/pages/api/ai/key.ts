import type { NextApiRequest, NextApiResponse } from 'next';
import { sealKey, testKey } from '@/lib/aiGate';
import { RouteError, limit, sendError, signedIn, subOf } from '@/lib/serverDb';

// POST /api/ai/key { tenant, key } -> { success, last4 }
// Settings → AI: checks the company's own Anthropic key with a free token count, encrypts it on this server
// (AES-256-GCM) and stores only the ciphertext and last 4 characters (core.ai_set_key, owner/admin only).
// The plain key is never stored, logged or sent back.
const KEY = /^sk-ant-[A-Za-z0-9_-]{20,300}$/;

export default async function handler(req: NextApiRequest, res: NextApiResponse) {
  try {
    if (req.method !== 'POST') throw new RouteError('POST only', 405);
    const { token, tenant, db } = signedIn(req);
    limit(`ai-key:${subOf(token) || token.slice(-16)}`, 5);
    const key = String(req.body?.key || '').trim();
    if (!KEY.test(key)) throw new RouteError('That doesn’t look like an Anthropic API key. It starts with sk-ant-.');
    // Owner/admin is checked again inside core.ai_set_key; checking first avoids testing a key for nothing
    const { data: status, error: se } = await db.schema('core').rpc('ai_status', { p_tenant: tenant });
    if (se) throw new RouteError(se.message, se.code === '42501' ? 403 : 400);
    if (!status?.can_manage) throw new RouteError('Only the owner or an admin can add an API key', 403);
    await testKey(key);
    const last4 = key.slice(-4);
    const { error } = await db.schema('core').rpc('ai_set_key', { p_tenant: tenant, p_cipher: sealKey(key), p_last4: last4 });
    if (error) throw new RouteError(error.message, error.code === '42501' ? 403 : 400);
    res.json({ success: true, last4 });
  } catch (err) {
    sendError(res, err);
  }
}
