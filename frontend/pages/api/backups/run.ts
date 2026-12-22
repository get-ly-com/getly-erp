import type { NextApiRequest, NextApiResponse } from 'next';
import { work } from '@/lib/backups/worker';
import { sendError } from '@/lib/serverDb';
import { wakeKey } from '@/lib/serverKeys';
import { noStore } from '@/lib/serverRpc';
import { sameSecret } from '@/lib/waServer';

// POST /api/backups/run
// The backup worker. The database wakes it (backup.wake) when a backup or restore is waiting. The caller only says "look":
// what to do comes from the database, opened with this server's own SERVER_KEY_BACKUPS.
export const config = { maxDuration: 300 };

export default async function handler(req: NextApiRequest, res: NextApiResponse) {
  noStore(res);
  if (req.method !== 'POST') { res.setHeader('Allow', 'POST'); return res.status(405).json({ error: 'Use POST' }); }
  const cron = process.env.CRON_SECRET && sameSecret(String(req.headers.authorization || ''), `Bearer ${process.env.CRON_SECRET}`);
  if (!sameSecret(String(req.headers['x-einvoice-key'] || ''), wakeKey()) && !cron) return res.status(403).json({ error: 'Not allowed' });
  try { return res.status(200).json({ done: await work() }); } catch (err) { return sendError(res, err); }
}
