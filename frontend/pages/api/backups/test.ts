import type { NextApiRequest, NextApiResponse } from 'next';
import { randomUUID, createHash } from 'crypto';
import { createWriteStream } from 'fs';
import { readFile, writeFile } from 'fs/promises';
import { join } from 'path';
import { sendEmail } from '@/lib/backups/makeBackup';
import { explain } from '@/lib/backups/net';
import { inFolder, srv } from '@/lib/backups/server';
import { openStore } from '@/lib/backups/stores';
import type { Destination } from '@/lib/backups/types';
import { overLimit, RouteError, sendError } from '@/lib/serverDb';
import { noStore } from '@/lib/serverRpc';

// POST /api/backups/test {pass}
// Tries one storage for real: saves a small file, reads it back, removes it. The pass comes from core.backup_pass, which checks
// that the person is the company's owner.
export const config = { maxDuration: 120 };

async function tryStore(d: Destination, tenant: string, pass: string) {
  if (d.kind === 'email') { await sendEmail(d.id, null, null, false); return null; }
  return inFolder(async (dir) => {
    const text = `ErpJoy storage test ${randomUUID()}`;
    const file = join(dir, 'out');
    const back = join(dir, 'back');
    await writeFile(file, text);
    const store = openStore(d, { tenant, pass });
    const { path, hostKey } = await store.put({ file, name: `erpjoy-test-${randomUUID().slice(0, 8)}.txt`, size: text.length, sha256: createHash('sha256').update(text).digest('hex') });
    try {
      await store.get(path, createWriteStream(back));
      if (await readFile(back, 'utf8') !== text) throw new RouteError('The test file came back different');
    } finally { await store.remove(path).catch(() => undefined); }
    return hostKey || null;
  });
}

export default async function handler(req: NextApiRequest, res: NextApiResponse) {
  noStore(res);
  if (req.method !== 'POST') { res.setHeader('Allow', 'POST'); return res.status(405).json({ error: 'Use POST' }); }
  if (await overLimit(req, res, 'backup-test', 20)) return;
  try {
    const t = await srv<{ tenant: string; destination: Destination; pass: string }>('open', { p_pass: String(req.body?.pass || ''), p_kind: 'test' });
    let error: string | null = null;
    let hostKey: string | null = null;
    try { hostKey = await tryStore(t.destination, t.tenant, t.pass); } catch (err) { error = explain(err); }
    await srv('tested', { p_destination: t.destination.id, p_ok: !error, p_error: error, p_host_key: hostKey });
    return res.status(200).json({ ok: !error, error });
  } catch (err) { return sendError(res, err); }
}
