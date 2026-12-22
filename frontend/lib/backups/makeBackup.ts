// Server only. One backup: copy the records in the database, put the file together, send it to every storage, tidy old ones.
import { createWriteStream } from 'fs';
import { readFile, rm } from 'fs/promises';
import { join } from 'path';
import { RouteError } from '../serverDb';
import { writeArchive } from './archive';
import { explain, send, statusProblem } from './net';
import { signer, srv } from './server';
import { openStore, type Access, type LocalFile } from './stores';
import { storageCall } from './stores/erpjoy';
import { LIMITS, sizeText, type Destination, type FileDoc, type TableDoc } from './types';

export type RunJob = {
  type: 'run'; id: string; tenant: string; company: string; file_name: string; include_data: boolean; include_files: boolean;
  password: string | null; encrypted: boolean; pass: string; destinations: Destination[];
};
type Captured = { bytes: number; rows: number; last: number | null; taken_at: string; empty: string[]; tables: TableDoc[] };
type OldCopy = { id: string; path: string; destination: Destination };

const SAVE_ROOM = 15000;
const LEAST_TIME = 10000;

export async function scanAll(type: 'run' | 'restore', id: string) {
  let after: string | null = null;
  do { after = await srv<string | null>('scan', { p_type: type, p_id: id, p_after: after }); } while (after);
}

// The copied rows wait in a table that a database crash empties, so the end is only the end when every row has gone by
async function* chunksOf(run: string, wanted: boolean, all: Captured) {
  let after = 0;
  let rows = 0;
  while (wanted) {
    const page = await srv<{ seq: number; tbl: string; row_count: number; lines: string }[]>('chunks', { p_run: run, p_after: after });
    if (!page?.length) break;
    yield* page;
    after = page[page.length - 1].seq;
    rows += page.reduce((n, c) => n + c.row_count, 0);
  }
  if (wanted && (after !== (all.last || 0) || rows !== all.rows)) throw new RouteError('Some records went missing while the backup was made, so it wasn’t saved');
}

// Storage already asked for more than this long ago leaves the rest of the files out, and says so
async function* filesOf(dir: string, access: Access, list: FileDoc[], deadline: number) {
  const at = storageCall(access);
  let used = 0;
  let n = 0;
  for (const doc of list) {
    if (used + doc.size > LIMITS.files) { yield { doc, reason: `Over ${sizeText(LIMITS.files)} of files in one backup` }; continue; }
    if (Date.now() > deadline) { yield { doc, reason: 'There wasn’t time for it' }; continue; }
    const local = join(dir, `file-${n++}`);
    const { url, headers } = at.read(doc.bucket, doc.path);
    const r = await send(url, { method: 'GET', headers, out: createWriteStream(local), own: true }).catch(() => ({ status: 0, text: '' }));
    if (r.status !== 200) { await rm(local, { force: true }); yield { doc, reason: 'It couldn’t be read' }; continue; }
    used += doc.size;
    yield { doc, local };
  }
}

const pause = (ms: number) => new Promise((ok) => setTimeout(ok, ms));

export async function sendEmail(destination: string, name: string | null, content: string | null, encrypted: boolean) {
  const request = await srv<number>('email', { p_destination: destination, p_file_name: name, p_content: content, p_encrypted: encrypted });
  for (let i = 0; i < 30; i++) {
    await pause(2000);
    const answer = await srv<{ status: number | null; error: string | null } | null>('email_answer', { p_request: request });
    if (!answer) continue;
    if (answer.status && answer.status >= 200 && answer.status < 300) return;
    throw new RouteError(answer.status === 413 ? 'The backup is too big to email' : 'The email couldn’t be sent');
  }
  throw new RouteError('The email service didn’t answer in time');
}

// A storage that hangs must not take the whole backup down with it
export async function within<T>(ms: number, step: Promise<T>): Promise<T> {
  let timer: ReturnType<typeof setTimeout> | undefined;
  const late = new Promise<never>((_ok, no) => { timer = setTimeout(() => no(new RouteError('It took too long to answer')), ms); });
  try { return await Promise.race([step, late]); } finally { clearTimeout(timer); }
}

async function deliver(job: RunJob, access: Access, file: LocalFile, d: Destination, until: number) {
  const report = (status: string, path: string | null, error: string | null, hostKey: string | null = null) => srv('copy',
    { p_run: job.id, p_destination: d.id, p_status: status, p_path: path, p_error: error, p_host_key: hostKey });
  try {
    if (d.kind === 'email') {
      if (file.size > LIMITS.email) throw new RouteError(`This backup is ${sizeText(file.size)}. Email takes up to ${sizeText(LIMITS.email)}, so add another storage for it.`);
      await sendEmail(d.id, file.name, (await readFile(file.file)).toString('base64'), job.encrypted);
      await report('sent', null, null);
      return;
    }
    const { path, hostKey } = await within(Math.max(LEAST_TIME, until - Date.now()), openStore(d, access).put(file));
    await report('stored', path, null, hostKey || null);
  } catch (err) { await report('failed', null, explain(err)); }
}

// Only after the new backup is safely finished. A copy that can't be removed now is tried again after the next one.
async function removeOld(old: OldCopy[], access: Access, until: number) {
  for (const copy of old) {
    const left = until - Date.now();
    if (left < 1000) return;
    try { await within(left, openStore(copy.destination, access).remove(copy.path)); await srv('copy_removed', { p_copy: copy.id }); } catch (err) { console.error('Backups: an old copy stayed:', explain(err)); }
  }
}

export async function makeBackup(job: RunJob, dir: string, deadline: number) {
  const access: Access = { tenant: job.tenant, pass: job.pass };
  if (job.encrypted && !job.password) throw new RouteError('The backup password is missing. Set it again in Schedule and settings.');
  let captured: Captured = { bytes: 0, rows: 0, last: null, taken_at: new Date().toISOString(), empty: [], tables: [] };
  if (job.include_data) {
    await scanAll('run', job.id);
    captured = await srv<Captured>('capture', { p_run: job.id });
    if (captured.bytes > LIMITS.data) throw new RouteError(`Your records come to ${sizeText(captured.bytes)}, over the ${sizeText(LIMITS.data)} one backup can hold`);
  }
  const list = job.include_files ? await srv<FileDoc[]>('files', { p_run: job.id }) : [];
  const file = join(dir, 'backup');
  const made = await writeArchive({
    file, password: job.password, tenant: job.tenant, company: job.company, takenAt: captured.taken_at,
    records: job.include_data, empty: captured.empty, tables: captured.tables, chunks: chunksOf(job.id, job.include_data, captured), files: filesOf(dir, access, list, deadline - 90000), sign: signer(job.tenant),
  });
  const local: LocalFile = { file, name: job.file_name, size: made.size, sha256: made.sha256 };
  const warnings = made.leftOut ? [`${made.leftOut} of ${list.length} uploaded files were left out. The list is in the backup.`] : [];
  await srv('made', { p_run: job.id, p_bytes: made.size, p_sha256: made.sha256, p_files: made.files, p_left_out: made.leftOut, p_warnings: warnings });
  await Promise.all(job.destinations.map((d) => deliver(job, access, local, d, deadline - SAVE_ROOM)));
  await removeOld(await srv<OldCopy[]>('finish', { p_run: job.id, p_error: null }) || [], access, deadline);
}
