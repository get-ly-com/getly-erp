import test from 'node:test';
import assert from 'node:assert/strict';
import { createHash, randomBytes } from 'node:crypto';
import { createWriteStream } from 'node:fs';
import { mkdtemp, readFile, rm, writeFile } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { spawnSync } from 'node:child_process';
import { Readable } from 'node:stream';
import { pipeline } from 'node:stream/promises';
import { ZipFile } from 'yazl';
import { decryptor, encryptor } from '../lib/backups/crypto.ts';
import { lineBatches, openArchive, writeArchive } from '../lib/backups/archive.ts';
import { explain, folderOf, hostAddress, send } from '../lib/backups/net.ts';
import { within } from '../lib/backups/makeBackup.ts';
import { fetchArchive } from '../lib/backups/server.ts';
import { RouteError } from '../lib/serverDb.ts';

const TENANT = '11111111-1111-4111-8111-111111111111';
const sign = async (digest: string) => createHash('sha256').update(`key:${digest}`).digest('hex');
const inDir = async (work: (dir: string) => Promise<void>) => { const dir = await mkdtemp(join(tmpdir(), 'bk-')); try { await work(dir); } finally { await rm(dir, { recursive: true, force: true }); } };
const all = async (s: AsyncIterable<unknown>) => { const out: Buffer[] = []; for await (const c of s) out.push(Buffer.from(c as Buffer)); return Buffer.concat(out); };
const table = (tbl: string, rows: number) => ({ tbl, module: 'crm', mode: 'restore', rows, columns: ['id'], left_out: null });

async function make(dir: string, over: Record<string, unknown> = {}) {
  const file = join(dir, 'b.zip');
  const picture = randomBytes(300000);
  await writeFile(join(dir, 'pic'), picture);
  const made = await writeArchive({
    file, password: null, tenant: TENANT, company: 'Test Ltd', takenAt: '2026-12-22T10:00:00Z', tables: [table('crm.contacts', 3), table('crm.deals', 1)],
    chunks: (async function* () { yield { tbl: 'crm.contacts', lines: '{"id":1,"n":12345678901234567890.123}\n{"id":2}' }; yield { tbl: 'crm.contacts', lines: '{"id":3,"t":"é"}' }; yield { tbl: 'crm.deals', lines: '{"id":9}' }; })(),
    files: (async function* () { yield { doc: { bucket: 'docs', path: `${TENANT}/a b.png`, size: 300000, type: 'image/png' }, local: join(dir, 'pic') }; yield { doc: { bucket: 'docs', path: 'x', size: 1, type: null }, reason: 'too big' }; })(),
    sign, ...over,
  } as Parameters<typeof writeArchive>[0]);
  return { file, made, picture };
}

test('a protected file opens again with its password and with plain OpenSSL', () => inDir(async (dir) => {
  const plain = randomBytes(200001);
  const file = join(dir, 'x.enc');
  await pipeline(Readable.from([plain.subarray(0, 5), plain.subarray(5)]), await encryptor('correct horse battery'), createWriteStream(file));
  const enc = await readFile(file);
  assert.deepEqual(await all(Readable.from([enc.subarray(0, 3), enc.subarray(3, 40), enc.subarray(40)]).pipe(decryptor('correct horse battery'))), plain);
  const ssl = spawnSync('openssl', ['enc', '-d', '-aes-256-cbc', '-pbkdf2', '-iter', '600000', '-md', 'sha256', '-in', file, '-pass', 'pass:correct horse battery'], { maxBuffer: 1e7 });
  assert.equal(ssl.status, 0, String(ssl.stderr || ssl.error));
  assert.deepEqual(ssl.stdout, plain);
}));

test('a missing password is asked for and a file that is not a backup is refused', async () => {
  const run = (bytes: Buffer, password: string | null) => pipeline(Readable.from([bytes]), decryptor(password), async (s) => { await all(s); });
  await assert.rejects(run(Buffer.concat([Buffer.from('Salted__'), randomBytes(40)]), null), /Enter its password/);
  await assert.rejects(run(Buffer.from('short'), null), /isn’t an ErpJoy backup/);
});

test('an archive gives back every record and file exactly', () => inDir(async (dir) => {
  const { file, made, picture } = await make(dir);
  assert.equal(made.files, 1);
  assert.equal(made.leftOut, 1);
  assert.equal(made.sha256, createHash('sha256').update(await readFile(file)).digest('hex'));
  const a = await openArchive(file, TENANT, sign);
  const contacts = a.manifest.tables[0];
  assert.equal(String(await all(await a.read(contacts.parts[0]))), '{"id":1,"n":12345678901234567890.123}\n{"id":2}\n{"id":3,"t":"é"}\n');
  assert.deepEqual(await all(await a.read(a.manifest.files[0])), picture);
  assert.equal(a.manifest.files_left_out[0].reason, 'too big');
  a.close();
}));

test('an empty company still makes a valid backup', () => inDir(async (dir) => {
  const { file } = await make(dir, { tables: [], chunks: (async function* () {})(), files: (async function* () {})() });
  const a = await openArchive(file, TENANT, sign);
  assert.equal(a.manifest.tables.length, 0);
  a.close();
}));

test('another company, a wrong signature and a wrong password are all refused', () => inDir(async (dir) => {
  const { file } = await make(dir);
  await assert.rejects(openArchive(file, TENANT.replace(/1/g, '2'), sign), /another company/);
  await assert.rejects(openArchive(file, TENANT, async () => 'f'.repeat(64)), /changed after it was made/);
  await writeFile(join(dir, 'junk'), randomBytes(5000));
  await assert.rejects(openArchive(join(dir, 'junk'), TENANT, sign), /couldn’t be opened/);
}));

test('a part swapped for another is caught while it is read', () => inDir(async (dir) => {
  const { file } = await make(dir);
  const a = await openArchive(file, TENANT, sign);
  const zip = new ZipFile();
  zip.addBuffer(await all(await a.read(a.manifest.files[0])), a.manifest.files[0].entry);
  // Same length, one record altered
  zip.addBuffer(Buffer.from('{"id":1,"n":12345678901234567890.123}\n{"id":7}\n{"id":3,"t":"é"}\n'), 'data/crm.contacts.jsonl');
  const manifest = Buffer.from(JSON.stringify(a.manifest));
  const digest = createHash('sha256').update(manifest).digest('hex');
  zip.addBuffer(manifest, 'manifest.json');
  zip.addBuffer(Buffer.from(JSON.stringify({ digest, signature: await sign(digest) })), 'signature.json');
  zip.end();
  const forged = join(dir, 'forged.zip');
  await pipeline(zip.outputStream as unknown as Readable, createWriteStream(forged));
  a.close();
  const b = await openArchive(forged, TENANT, sign);
  await assert.rejects(async () => all(await b.read(b.manifest.tables[0].parts[0])), /changed after it was made/);
  b.close();
}));

test('making a backup stops with an error when the disk write fails, instead of hanging', { timeout: 10000 }, () => inDir(async (dir) => {
  const many = (async function* () { for (let i = 0; i < 400; i++) yield { tbl: 'crm.contacts', lines: randomBytes(100000).toString('hex') }; })();
  await assert.rejects(make(dir, { file: join(dir, 'no-such-folder', 'b.zip'), chunks: many }));
}));

test('lines are batched whole, whatever the chunk edges', async () => {
  const rows = Array.from({ length: 500 }, (_, i) => `{"id":${i},"t":"é${'x'.repeat(i % 37)}"}`);
  const bytes = Buffer.from(`${rows.join('\n')}\n`);
  const pieces = Array.from({ length: Math.ceil(bytes.length / 101) }, (_, i) => bytes.subarray(i * 101, (i + 1) * 101));
  const got: string[] = [];
  for await (const b of lineBatches(Readable.from(pieces, { objectMode: false }), 1000)) got.push(...b.split('\n'));
  assert.deepEqual(got, rows);
});

test('private addresses are refused before any connection', async () => {
  for (const host of ['127.0.0.1', '10.1.2.3', '169.254.169.254', '192.168.1.1', '[::1]', '::ffff:10.0.0.1', '64:ff9b::a00:1', 'localhost']) await assert.rejects(hostAddress(host), /public internet/, host);
  await assert.rejects(send('http://example.com/x', { method: 'GET' }), /https/);
  await assert.rejects(send('https://localhost/x', { method: 'GET' }), /public internet/);
});

test('folders lose dots and blanks, and errors never repeat what the server said', () => {
  assert.deepEqual(folderOf({ folder: '/a//../b/./c ' }), ['a', 'b', 'c']);
  assert.equal(explain(Object.assign(new Error('/home/secret/path'), { code: 'EWHATEVER' })), 'Something went wrong while talking to that storage');
  assert.match(explain(Object.assign(new Error('x'), { code: 530 })), /refused that user name/);
});

test('a storage that lost the file, or stops halfway, does not hang: the next one is tried', { timeout: 10000 }, () => inDir(async (dir) => {
  const tried: string[] = [];
  const copy = (name: string) => ({ path: name, destination: { id: name, kind: 's3' as const, name, config: {}, secret: null, host_key: null } });
  const from = (c: { path: string }) => ({
    async get(_path: string, out: NodeJS.WritableStream) {
      tried.push(c.path);
      if (c.path === 'gone') throw new RouteError('That backup file is no longer there');
      out.write(randomBytes(1000));
      if (c.path === 'halfway') throw new Error('socket closed');
      out.end();
    },
  });
  const copies = ['gone', 'halfway', 'not-a-backup'].map(copy);
  await assert.rejects(fetchArchive(dir, { access: { tenant: TENANT, pass: '' }, copies, password: null }, from as any), /couldn’t be opened/);
  assert.deepEqual(tried, ['gone', 'halfway', 'not-a-backup']);
}));

test('a storage that never answers is given up on, and a quick one is not', { timeout: 5000 }, async () => {
  await assert.rejects(within(50, new Promise(() => undefined)), /too long/);
  assert.equal(await within(1000, Promise.resolve('saved')), 'saved');
  await assert.rejects(within(1000, Promise.reject(new Error('its own reason'))), /its own reason/);
});
