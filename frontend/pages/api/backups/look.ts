import type { NextApiRequest, NextApiResponse } from 'next';
import { lineBatches } from '@/lib/backups/archive';
import { fetchArchive, inFolder, srv } from '@/lib/backups/server';
import type { StoredCopy } from '@/lib/backups/types';
import { overLimit, RouteError, sendError } from '@/lib/serverDb';
import { noStore } from '@/lib/serverRpc';

// POST /api/backups/look {pass, table}
// The first 50 records of one list, read out of the backup file itself (not out of the database).
export const config = { maxDuration: 120 };
const ROWS = 50;

type Opened = { tenant: string; sha256: string | null; password: string | null; pass: string; copies: StoredCopy[] };

export default async function handler(req: NextApiRequest, res: NextApiResponse) {
  noStore(res);
  if (req.method !== 'POST') { res.setHeader('Allow', 'POST'); return res.status(405).json({ error: 'Use POST' }); }
  if (await overLimit(req, res, 'backup-look', 30)) return;
  try {
    const t = await srv<Opened>('open', { p_pass: String(req.body?.pass || ''), p_kind: 'look' });
    const out = await inFolder(async (dir) => {
      const archive = await fetchArchive(dir, { access: { tenant: t.tenant, pass: t.pass }, copies: t.copies, password: t.password, sha256: t.sha256 });
      try {
        const table = archive.manifest.tables.find((x) => x.tbl === String(req.body?.table || ''));
        if (!table) throw new RouteError('That list isn’t in this backup', 404);
        const lines: string[] = [];
        for (const part of table.parts) {
          for await (const batch of lineBatches(await archive.read(part), 200000)) { lines.push(...batch.split('\n')); if (lines.length >= ROWS) break; }
          if (lines.length >= ROWS) break;
        }
        return { columns: table.columns, rows: lines.slice(0, ROWS).map((l) => JSON.parse(l)), total: table.rows };
      } finally { archive.close(); }
    });
    return res.status(200).json(out);
  } catch (err) { return sendError(res, err); }
}
