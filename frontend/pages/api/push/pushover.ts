import type { NextApiRequest, NextApiResponse } from 'next';
import { PushoverItem, sendAll } from '@/lib/pushoverSend';
import { serverRpc } from '@/lib/serverRpc';

// Delivers waiting Pushover alerts. The database calls this when something is waiting (core.pushover_tick, 8930)
// with the shared secret from Vault. Like /api/push/dispatch, this route keeps no secret of its own.
// Room for a full batch (about 25 s) plus saving the results; a run cut off halfway would send some twice
export const config = { maxDuration: 60 };
const SAVE_TRIES = 3;

export default async function handler(req: NextApiRequest, res: NextApiResponse) {
  res.setHeader('Cache-Control', 'no-store');
  if (req.method !== 'POST') {
    res.setHeader('Allow', 'POST');
    return res.status(405).end();
  }
  const secret = String(req.headers['x-dispatch-secret'] || '');
  if (secret.length < 32 || secret.length > 200) return res.status(403).json({ error: 'Not allowed' });

  const claimed = await serverRpc<PushoverItem[]>('pushover_claim', { p_secret: secret });
  if (!claimed.ok) return res.status(claimed.status).json({ error: claimed.error });
  if (!claimed.data.length) return res.status(200).json({ sent: 0 });

  const save = { p_secret: secret, p_results: await sendAll(claimed.data) };
  let finished = await serverRpc<{ sent: number }>('pushover_finish', save);
  for (let tries = 1; !finished.ok && tries < SAVE_TRIES; tries += 1) finished = await serverRpc<{ sent: number }>('pushover_finish', save);
  if (!finished.ok) {
    console.error('Pushover results were not saved; the messages will be tried again', finished.status, finished.code);
    return res.status(502).json({ error: finished.error });
  }
  return res.status(200).json(finished.data);
}
