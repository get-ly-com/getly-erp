// Server only. The worker's calls into the database: planning.backup_srv_* open with this server's own narrow key.
import { createHash } from 'crypto';
import { createWriteStream } from 'fs';
import { mkdtemp, rm } from 'fs/promises';
import { tmpdir } from 'os';
import { join } from 'path';
import { Transform } from 'stream';
import { pipeline } from 'stream/promises';
import { serviceKey } from '../serverKeys';
import { RouteError, userClient } from '../serverDb';
import { openArchive, type Archive } from './archive';
import { decryptor } from './crypto';
import { explain } from './net';
import { openStore, type Access, type Store } from './stores';
import { LIMITS, type StoredCopy } from './types';

export async function srv<T = any>(name: string, args: Record<string, unknown> = {}): Promise<T> {
  const key = serviceKey('backups');
  if (!key) throw new RouteError('Backups aren’t switched on for this server yet', 503);
  const { data, error } = await userClient('').schema('planning').rpc(`backup_srv_${name}`, { p_key: key, ...args });
  if (error) {
    // P0001 is a message our own functions wrote for a person. Anything else stays in the server log.
    if (error.code === 'P0001') throw new RouteError(error.message);
    console.error(`Backups: ${name} failed:`, error.code, error.message);
    throw new RouteError('The database couldn’t finish that step', 500);
  }
  return data as T;
}

export const signer = (tenant: string) => (digest: string) => srv<string>('sign', { p_tenant: tenant, p_digest: digest });

// A folder of its own for one job, always cleaned up
export async function inFolder<T>(work: (dir: string) => Promise<T>): Promise<T> {
  const dir = await mkdtemp(join(tmpdir(), 'erpjoy-backup-'));
  try { return await work(dir); } finally { await rm(dir, { recursive: true, force: true }).catch(() => undefined); }
}

const cap = (max: number) => {
  let seen = 0;
  return new Transform({ transform(chunk, _e, done) { seen += chunk.length; done(seen > max ? new RouteError('That backup is too big to open here') : null, chunk); } });
};

type Source = { access: Access; copies: StoredCopy[]; password: string | null; sha256?: string | null };

// Brings a backup here from the first storage that still has it, opens it and checks it
export async function fetchArchive(dir: string, s: Source, from = (c: StoredCopy, access: Access): Pick<Store, 'get'> => openStore(c.destination, access)): Promise<Archive> {
  if (!s.copies.length) throw new RouteError('No storage still holds this backup');
  let last: unknown = null;
  for (let i = 0; i < s.copies.length; i++) {
    const file = join(dir, `copy-${i}.zip`);
    const hash = createHash('sha256');
    const watch = new Transform({ transform(chunk, _e, done) { hash.update(chunk); done(null, chunk); } });
    const open = decryptor(s.password);
    try {
      const saving = pipeline(watch, cap(LIMITS.archive), open, cap(LIMITS.archive), createWriteStream(file));
      // Each side stops the other: a storage that says no would otherwise leave the file waiting for ever
      const results = await Promise.allSettled([from(s.copies[i], s.access).get(s.copies[i].path, watch).catch((e) => { watch.destroy(e); throw e; }),
        saving.catch((e) => { watch.destroy(e); throw e; })]);
      const bad = results.filter((r): r is PromiseRejectedResult => r.status === 'rejected').map((r) => r.reason);
      if (bad.length) throw bad.find((e) => e instanceof RouteError) || bad[0];
      if (s.sha256 && hash.digest('hex') !== s.sha256) throw new RouteError('The stored file isn’t the one ErpJoy saved there');
      return await openArchive(file, s.access.tenant, signer(s.access.tenant));
    } catch (err) {
      last = err;
      await rm(file, { force: true });
    }
  }
  throw new RouteError(explain(last));
}
