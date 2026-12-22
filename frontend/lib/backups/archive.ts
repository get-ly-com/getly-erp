// Server only. The backup file: a zip holding
//   manifest.json     what is inside, with a fingerprint of every part
//   signature.json    the manifest's fingerprint, signed by the database for this company
//   data/*.jsonl      one list per file, one record per line, exactly as the database wrote it
//   files/<bucket>/   the company's uploaded files
// Reading checks the signature before anything else is believed, and each part against its fingerprint while it is read.
import { createHash, timingSafeEqual } from 'crypto';
import { createReadStream, createWriteStream } from 'fs';
import { rm, stat } from 'fs/promises';
import { once } from 'events';
import { PassThrough, Transform, type Readable } from 'stream';
import { finished, pipeline } from 'stream/promises';
import * as yauzl from 'yauzl';
import { ZipFile } from 'yazl';
import { RouteError } from '../serverDb';
import { encryptor } from './crypto';
import type { FileDoc, TableDoc } from './types';

type Part = { entry: string; bytes: number; sha256: string };
export type ManifestTable = TableDoc & { parts: Part[] };
export type ManifestFile = FileDoc & Part;
export type Manifest = {
  app: 'ErpJoy'; format: 1; tenant: string; company: string; taken_at: string;
  // Whether records were asked for at all, and the lists that were looked at and held nothing. Going back to a backup needs both.
  records: boolean; empty: string[];
  tables: ManifestTable[]; files: ManifestFile[]; files_left_out: { bucket: string; path: string; reason: string }[];
};
export type Sign = (digest: string) => Promise<string>;

const MANIFEST_MAX = 60 * 1024 * 1024;
const sha256 = (value: Buffer | string) => createHash('sha256').update(value).digest('hex');

const README = (company: string, takenAt: string) => [
  `Backup of ${company}, taken ${takenAt} (UTC).`, '',
  'To restore it, open ErpJoy > Backups > Restore and choose this file. It only restores into the company it came from, and only if it has not been changed.', '',
  'data/ holds one file per list. Each line is one record, written as JSON.', 'files/ holds the documents and pictures you uploaded.', '',
  'Passwords, keys and card tokens are never in a backup.', ''].join('\r\n');

// Watches bytes go past, counting and fingerprinting them
function meter() {
  const hash = createHash('sha256');
  let bytes = 0;
  const stream = new Transform({ transform(chunk, _e, done) { hash.update(chunk); bytes += chunk.length; done(null, chunk); } });
  return { stream, result: () => ({ bytes, sha256: hash.digest('hex') }) };
}

type Input = {
  file: string; password: string | null; tenant: string; company: string; takenAt: string; records: boolean; empty: string[]; tables: TableDoc[];
  chunks: AsyncIterable<{ tbl: string; lines: string }>;
  files: AsyncIterable<{ doc: FileDoc; local: string } | { doc: FileDoc; reason: string }>;
  sign: Sign;
};

export async function writeArchive(o: Input): Promise<{ size: number; sha256: string; files: number; leftOut: number }> {
  const zip = new ZipFile();
  const whole = meter();
  const out = zip.outputStream as unknown as Readable;
  const steps: any[] = [out, ...(o.password ? [await encryptor(o.password)] : []), whole.stream, createWriteStream(o.file)];
  let failed: any = null;
  const saving = pipeline(steps).catch((err) => { failed = err; });
  zip.on('error', (err) => { failed = failed || err; });
  const options = { mtime: new Date(o.takenAt) };
  // When saving breaks, nothing reads the zip any more: stop waiting instead of waiting for ever
  const unlessBroken = <T>(step: Promise<T>) => Promise.race([step, saving.then<never>(() => { throw failed || new Error('The backup file closed early'); })]);

  const parts = new Map<string, Part[]>();
  let open: { tbl: string; entry: string; into: PassThrough; meter: ReturnType<typeof meter> } | null = null;
  const close = async () => {
    if (!open) return;
    const { tbl, entry, into, meter: m } = open;
    open = null;
    into.end();
    await unlessBroken(finished(m.stream));
    parts.set(tbl, [...(parts.get(tbl) || []), { entry, ...m.result() }]);
  };
  for await (const chunk of o.chunks) {
    if (failed) throw failed;
    if (!open || open.tbl !== chunk.tbl) {
      await close();
      const n = (parts.get(chunk.tbl) || []).length;
      const entry = `data/${chunk.tbl}${n ? `.${n + 1}` : ''}.jsonl`;
      const into = new PassThrough();
      const m = meter();
      into.pipe(m.stream);
      zip.addReadStream(m.stream, entry, options);
      open = { tbl: chunk.tbl, entry, into, meter: m };
    }
    if (!open.into.write(`${chunk.lines}\n`)) await unlessBroken(once(open.into, 'drain'));
  }
  await close();

  const files: ManifestFile[] = [];
  const left: Manifest['files_left_out'] = [];
  for await (const f of o.files) {
    if (failed) throw failed;
    if ('reason' in f) { left.push({ bucket: f.doc.bucket, path: f.doc.path, reason: f.reason }); continue; }
    const entry = `files/${f.doc.bucket}/${f.doc.path}`;
    const m = meter();
    zip.addReadStream(m.stream, entry, { ...options, compress: !/^(image|video|audio)\/|zip|pdf/.test(f.doc.type || '') });
    await unlessBroken(pipeline(createReadStream(f.local), m.stream));
    await rm(f.local, { force: true });
    files.push({ ...f.doc, entry, ...m.result() });
  }

  const manifest: Manifest = { app: 'ErpJoy', format: 1, tenant: o.tenant, company: o.company, taken_at: o.takenAt, records: o.records, empty: o.empty,
    tables: o.tables.map((t) => ({ ...t, parts: parts.get(t.tbl) || [] })), files, files_left_out: left };
  const text = Buffer.from(JSON.stringify(manifest));
  const digest = sha256(text);
  zip.addBuffer(text, 'manifest.json', options);
  zip.addBuffer(Buffer.from(JSON.stringify({ digest, signature: await o.sign(digest) })), 'signature.json', options);
  zip.addBuffer(Buffer.from(README(o.company, o.takenAt)), 'README.txt', options);
  zip.end();
  await saving;
  if (failed) throw failed;
  return { size: (await stat(o.file)).size, sha256: whole.result().sha256, files: files.length, leftOut: left.length };
}

const notOurs = () => new RouteError('That file couldn’t be opened. Check that it is an ErpJoy backup and that the password is right.');
const changed = () => new RouteError('This backup was changed after it was made, so it can’t be trusted. Nothing was restored.');

export type Archive = {
  manifest: Manifest;
  // Reads one part and fails at the end if it is not what the manifest says
  read(part: Part): Promise<Readable>;
  close(): void;
};

export async function openArchive(file: string, tenant: string, sign: Sign): Promise<Archive> {
  const zip = await new Promise<yauzl.ZipFile>((ok, no) => yauzl.open(file, { lazyEntries: true, autoClose: false }, (err, z) => (err || !z ? no(notOurs()) : ok(z))));
  try {
    const entries = new Map<string, yauzl.Entry>();
    await new Promise<void>((ok, no) => {
      zip.on('entry', (e: yauzl.Entry) => {
        // Two entries with one name could show one thing and restore another
        if (entries.has(e.fileName)) return no(changed());
        entries.set(e.fileName, e);
        zip.readEntry();
      });
      zip.on('end', ok);
      zip.on('error', () => no(notOurs()));
      zip.readEntry();
    });
    const stream = (e: yauzl.Entry) => new Promise<Readable>((ok, no) => zip.openReadStream(e, (err, s) => (err || !s ? no(changed()) : ok(s))));
    const small = async (name: string, max: number) => {
      const e = entries.get(name);
      if (!e || e.uncompressedSize > max) throw notOurs();
      const got: Buffer[] = [];
      for await (const c of await stream(e)) got.push(c as Buffer);
      return Buffer.concat(got);
    };
    const text = await small('manifest.json', MANIFEST_MAX);
    let seal: { digest?: string; signature?: string };
    let manifest: Manifest;
    try { seal = JSON.parse((await small('signature.json', 10000)).toString()); manifest = JSON.parse(text.toString()); } catch { throw notOurs(); }
    if (manifest.app !== 'ErpJoy') throw notOurs();
    if (manifest.tenant !== tenant) throw new RouteError('That backup belongs to another company. A backup only restores into the company it came from.');
    const digest = sha256(text);
    const given = Buffer.from(String(seal.signature || ''));
    const right = Buffer.from(await sign(digest));
    if (given.length !== right.length || !timingSafeEqual(given, right)) throw changed();
    if (manifest.format !== 1) throw new RouteError('That backup was made by a newer version of ErpJoy');

    return {
      manifest,
      async read(part) {
        const e = entries.get(part.entry);
        if (!e || e.uncompressedSize !== part.bytes) throw changed();
        const hash = createHash('sha256');
        const check = new Transform({
          transform(chunk, _e, done) { hash.update(chunk); done(null, chunk); },
          flush(done) { done(hash.digest('hex') === part.sha256 ? null : changed()); },
        });
        const from = await stream(e);
        from.on('error', () => check.destroy(changed()));
        return from.pipe(check);
      },
      close: () => zip.close(),
    };
  } catch (err) { zip.close(); throw err; }
}

// Whole lines, gathered into batches of about `max` characters
export async function* lineBatches(from: Readable, max: number): AsyncGenerator<string> {
  from.setEncoding('utf8');
  let held = '';
  for await (const chunk of from) {
    held += chunk;
    if (held.length < max) continue;
    const cut = held.lastIndexOf('\n');
    if (cut < 0) continue;
    yield held.slice(0, cut);
    held = held.slice(cut + 1);
  }
  if (held.trim()) yield held.replace(/\n$/, '');
}
