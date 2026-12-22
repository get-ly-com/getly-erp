import type { NextApiRequest, NextApiResponse } from 'next';
import { explain } from '@/lib/backups/net';
import { srv } from '@/lib/backups/server';
import { openStore } from '@/lib/backups/stores';
import type { StoredCopy } from '@/lib/backups/types';
import { overLimit, sendError } from '@/lib/serverDb';
import { noStore } from '@/lib/serverRpc';

// POST /api/backups/download (a form post with `pass`, so the pass is never in an address or a log)
// Passes the stored file straight on to the browser, still protected by its password if it has one.
export const config = { maxDuration: 300, api: { responseLimit: false } };

type Opened = { tenant: string; file_name: string; pass: string; copies: StoredCopy[] };

export default async function handler(req: NextApiRequest, res: NextApiResponse) {
  noStore(res);
  if (req.method !== 'POST') { res.setHeader('Allow', 'POST'); return res.status(405).json({ error: 'Use POST' }); }
  if (await overLimit(req, res, 'backup-download', 20)) return;
  try {
    const t = await srv<Opened>('open', { p_pass: String(req.body?.pass || ''), p_kind: 'download' });
    let last = 'No storage still holds this backup';
    for (const copy of t.copies) {
      res.setHeader('Content-Type', 'application/octet-stream');
      res.setHeader('Content-Disposition', `attachment; filename="${t.file_name.replace(/[^\w.-]/g, '_')}"`);
      try { await openStore(copy.destination, { tenant: t.tenant, pass: t.pass }).get(copy.path, res); return; } catch (err) {
        last = explain(err);
        // Once bytes have gone out the only honest thing left is to cut the download short
        if (res.headersSent) { res.destroy(); return; }
      }
    }
    res.removeHeader('Content-Type');
    res.removeHeader('Content-Disposition');
    return res.status(502).json({ error: last });
  } catch (err) { return sendError(res, err); }
}
