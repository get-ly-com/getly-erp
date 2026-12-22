import type { NextApiRequest, NextApiResponse } from 'next';
import { overLimit } from '@/lib/serverDb';
import { noStore, sameOrigin, serverRpc } from '@/lib/serverRpc';

// POST /api/secure { action: 'look' | 'take' | 'done', token, proof, password_proof, reader } for the public page /secure/<token>#<key> (migration 8790).
// The key after '#' never reaches this route: the page sends a proof worked out from it. The database checks the proof,
// locks after 5 wrong passwords and gives a read-once message to one browser only ('done' then removes it). This adds a limit per address.

const TOKEN = /^[0-9a-f]{32}$/;
const PROOF = /^[A-Za-z0-9_-]{43}$/;
const READER = /^[A-Za-z0-9_-]{22}$/;
const PER_MINUTE: Record<string, number> = { look: 60, take: 20, done: 20 };

const shaped = (value: unknown, shape: RegExp) => (typeof value === 'string' && shape.test(value) ? value : null);

export default async function handler(req: NextApiRequest, res: NextApiResponse) {
  noStore(res);
  res.setHeader('X-Robots-Tag', 'noindex, nofollow, noarchive');
  if (req.method !== 'POST') {
    res.setHeader('Allow', 'POST');
    return res.status(405).end();
  }
  if (!sameOrigin(req)) return res.status(403).json({ error: 'Not allowed' });
  const { action, token, proof, password_proof: passwordProof, reader } = req.body || {};
  if (typeof action !== 'string' || !Object.hasOwn(PER_MINUTE, action)) return res.status(400).json({ error: 'Unknown action' });
  if (await overLimit(req, res, `secure-${action}`, PER_MINUTE[action])) return undefined;
  const id = shaped(token, TOKEN);
  if (!id) return res.status(200).json({ ok: false, state: 'none' });

  const who = shaped(reader, READER);
  const result = action === 'look' ? await serverRpc('secure_message_look', { p_token: id })
    : action === 'done' ? await serverRpc('secure_message_done', { p_token: id, p_reader: who })
      : await serverRpc('secure_message_take', { p_token: id, p_proof: shaped(proof, PROOF), p_password_proof: shaped(passwordProof, PROOF), p_reader: who });
  if (!result.ok) return res.status(result.status).json({ error: result.error });
  return res.status(200).json(result.data ?? { ok: true });
}
