import type { NextApiRequest, NextApiResponse } from 'next';
import { overLimit } from '@/lib/serverDb';
import { noStore } from '@/lib/serverRpc';
import { wakeKey } from '@/lib/serverKeys';
import { sameSecret } from '@/lib/waServer';
import { scanJob, serviceDeps, sweep } from '@/lib/fileScanServer';

// POST /api/security/file-scan (migration 8680)
//   * { bucket, name }: check one file now. Called by the web app straight after an upload (lib/supabase.ts).
//     Needs no sign-in: it only checks a file that is already waiting and answers its status, never its content.
//   * X-Einvoice-Key header (pg_cron via security.file_scan_kick): check everything still waiting.
// Without SUPABASE_SERVICE_ROLE_KEY on this server nothing is checked and files stay pending (never opened).

export const config = { maxDuration: 60, api: { bodyParser: { sizeLimit: '4kb' } } };

const BUCKET = /^[a-z0-9-]{1,100}$/;

export default async function handler(req: NextApiRequest, res: NextApiResponse) {
  noStore(res);
  if (req.method !== 'POST') { res.setHeader('Allow', 'POST'); return res.status(405).json({ error: 'Use POST' }); }

  const given = String(req.headers['x-einvoice-key'] || '');
  if (given) {
    const wake = wakeKey();
    if (!wake || !sameSecret(given, wake)) return res.status(403).json({ error: 'Not allowed' });
    const deps = serviceDeps();
    if (!deps) return res.status(503).json({ error: 'File scanning is not set up on this server' });
    try {
      return res.status(200).json(await sweep(deps));
    } catch (err: any) {
      console.error('file scan sweep failed', err?.message || err);
      return res.status(500).json({ error: 'The scan run stopped. Files stay waiting and are tried again.' });
    }
  }

  if (await overLimit(req, res, 'file-scan', 120, 60)) return;
  const bucket = String(req.body?.bucket || '');
  const name = String(req.body?.name || '');
  if (!BUCKET.test(bucket) || !name || name.length > 1024) return res.status(400).json({ error: 'Say which file to check' });

  const deps = serviceDeps();
  if (!deps) return res.status(200).json({ status: 'pending', reason: 'This file will be checked before anyone can open it.' });
  try {
    const [job] = await deps.claim(bucket, name, 1);
    if (!job) return res.status(200).json({ status: 'not_waiting' });
    const out = await scanJob(job, deps);
    return res.status(200).json({ status: out.status, reason: out.reason });
  } catch (err: any) {
    console.error('file scan failed', err?.message || err);
    return res.status(200).json({ status: 'pending', reason: 'This file will be checked before anyone can open it.' });
  }
}
