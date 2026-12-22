// Server only. A restore in two visits: "checking" unpacks the backup into a waiting area and counts what would change;
// after the owner confirms, "applying" makes the change in one database step and then brings missing files back.
import { createWriteStream } from 'fs';
import { rm, stat } from 'fs/promises';
import { join } from 'path';
import { pipeline } from 'stream/promises';
import { lineBatches, type Archive } from './archive';
import { scanAll } from './makeBackup';
import { send } from './net';
import { fetchArchive, srv } from './server';
import type { Access } from './stores';
import { BUCKET, storageCall } from './stores/erpjoy';
import type { StoredCopy } from './types';

export type RestoreJob = {
  type: 'restore'; id: string; tenant: string; step: 'checking' | 'applying' | 'undoing'; include_files: boolean; modules: string[];
  upload_path: string | null; password: string | null; applied: boolean; pass: string; copies: StoredCopy[];
};

const BATCH = 3000000;
const sources = (job: RestoreJob): StoredCopy[] => (job.upload_path
  ? [{ path: job.upload_path, destination: { id: '', kind: 'erpjoy', name: BUCKET, config: {}, secret: null, host_key: null } }] : job.copies);

async function unpack(job: RestoreJob, archive: Archive) {
  const { tables, empty, records, taken_at } = archive.manifest;
  await srv('restore_tables', { p_restore: job.id, p_tables: tables.map(({ parts: _parts, ...t }) => t), p_empty: empty, p_records: records, p_taken_at: taken_at });
  for (const t of tables) for (const part of t.parts) {
    for await (const lines of lineBatches(await archive.read(part), BATCH)) await srv('restore_rows', { p_restore: job.id, p_tbl: t.tbl, p_lines: lines });
  }
  await scanAll('restore', job.id);
  await srv('restore_step', { p_restore: job.id, p_step: 'compare' });
}

const missingFiles = async (job: RestoreJob, archive: Archive) => {
  const all = archive.manifest.files;
  const gone = await srv<{ bucket: string; path: string }[]>('files_missing', { p_restore: job.id, p_files: all.map(({ bucket, path }) => ({ bucket, path })) });
  const names = new Set(gone.map((f) => `${f.bucket}/${f.path}`));
  return all.filter((f) => names.has(`${f.bucket}/${f.path}`));
};

// Files that are still there are never overwritten
async function bringFilesBack(job: RestoreJob, dir: string, archive: Archive, access: Access) {
  const at = storageCall(access);
  const missing = await missingFiles(job, archive);
  let back = 0;
  for (const f of missing) {
    const local = join(dir, 'one-file');
    await pipeline(await archive.read(f), createWriteStream(local));
    const { url, headers } = at.write(f.bucket, f.path);
    const r = await send(url, { method: 'POST', headers: { ...headers, 'content-type': f.type || 'application/octet-stream' }, file: local, size: (await stat(local)).size, own: true });
    if (r.status === 200) back += 1;
    await rm(local, { force: true });
  }
  return { back, failed: missing.length - back };
}

export async function runRestore(job: RestoreJob, dir: string) {
  const access: Access = { tenant: job.tenant, pass: job.pass };
  if (job.step === 'undoing') return void await srv('restore_step', { p_restore: job.id, p_step: 'undo' });
  const open = () => fetchArchive(dir, { access, copies: sources(job), password: job.password });
  if (job.step === 'checking') {
    const archive = await open();
    try { await missingFiles(job, archive); await unpack(job, archive); } finally { archive.close(); }
    return;
  }
  if (!job.applied) {
    // Hours may have passed since the check. If more would change than the owner agreed to, the database hands it back to them.
    await scanAll('restore', job.id);
    const { again } = await srv<{ again?: boolean }>('restore_step', { p_restore: job.id, p_step: 'compare' });
    if (again) return;
    await srv('restore_step', { p_restore: job.id, p_step: 'apply' });
  }
  let files = { back: 0, failed: 0 };
  if (job.include_files) {
    const archive = await open();
    try { files = await bringFilesBack(job, dir, archive, access); } finally { archive.close(); }
  }
  await srv('restore_step', { p_restore: job.id, p_step: 'done', p_files: files.back, p_error: files.failed ? `${files.failed} files couldn’t be brought back` : null });
}
