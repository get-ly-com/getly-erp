// The whole journey against real local servers. LOCAL TEST DATABASE ONLY. Needs the containers in scripts/backups-test/README.md.
// Run from frontend/:  STORAGE_ENV=<file with ANON_KEY, SERVICE_KEY, AUTH_JWT_SECRET> node --import ./tests/_alias.mjs ../scripts/backups-test/e2e.mts
import assert from 'node:assert/strict';
import { execFileSync } from 'node:child_process';
import { createHmac, randomUUID } from 'node:crypto';
import { readFileSync } from 'node:fs';
import http from 'node:http';
import { Writable } from 'node:stream';

const env = Object.fromEntries(readFileSync(process.env.STORAGE_ENV!, 'utf8').split('\n').filter(Boolean).map((l) => [l.slice(0, l.indexOf('=')), l.slice(l.indexOf('=') + 1).trim()]));
const T = '1614ba27-eb23-4281-8e77-27a2d3e87b45';
const OWNER = 'b6488aec-a98f-4b6a-99be-bb4b0e5a2e3f';
const OTHER = 'eabf2fa1-e7d7-4c49-bef8-05643056b08d';
const OTHER_OWNER = '684da5d4-b128-4226-b8b8-e191b2544688';
const PASS = 'local-test-pass';
const LOCK = 'a password for the backup';

// One address in front of the database API and the storage API, as in production
const proxy = http.createServer((req, res) => {
  const storage = req.url!.startsWith('/storage/v1');
  const up = http.request({ host: '127.0.0.1', port: storage ? 56401 : 56321, path: storage ? req.url!.slice(11) : req.url, method: req.method, headers: req.headers }, (r) => { res.writeHead(r.statusCode!, r.headers); r.pipe(res); });
  up.on('error', () => res.destroy());
  req.pipe(up);
});
await new Promise<void>((ok) => proxy.listen(56400, '127.0.0.1', ok));
Object.assign(process.env, { NEXT_PUBLIC_SUPABASE_URL: 'http://127.0.0.1:56400', NEXT_PUBLIC_SUPABASE_ANON_KEY: env.ANON_KEY,
  SERVER_KEY_BACKUPS: 'local-test-only-backups-key-0000000000', BACKUPS_ALLOW_PRIVATE_HOSTS: '1' });

const { userClient } = await import('../../frontend/lib/serverDb.ts');
const { work } = await import('../../frontend/lib/backups/worker.ts');
const { fetchArchive, inFolder } = await import('../../frontend/lib/backups/server.ts');
const routes = { test: (await import('../../frontend/pages/api/backups/test.ts')).default, look: (await import('../../frontend/pages/api/backups/look.ts')).default,
  download: (await import('../../frontend/pages/api/backups/download.ts')).default, run: (await import('../../frontend/pages/api/backups/run.ts')).default };

const sql = (q: string) => execFileSync('docker', ['exec', '-i', 'supabase_db_getly-localtest', 'psql', '-U', 'postgres', '-d', 'postgres', '-qAtv', 'ON_ERROR_STOP=1'], { input: q }).toString().trim();
const jwt = (user: string) => {
  const b = (o: unknown) => Buffer.from(JSON.stringify(o)).toString('base64url');
  const head = `${b({ alg: 'HS256', typ: 'JWT' })}.${b({ sub: user, role: 'authenticated', aud: 'authenticated', aal: 'aal2', exp: Math.floor(Date.now() / 1000) + 3600 })}`;
  return `${head}.${createHmac('sha256', env.AUTH_JWT_SECRET).update(head).digest('base64url')}`;
};
const as = async (user: string, name: string, args: Record<string, unknown>) => { const { data, error } = await userClient(jwt(user)).schema('core').rpc(name, { p_tenant: T, ...args }); if (error) throw new Error(error.message); return data as any; };
const object = (method: string, path: string, token: string, extra: Record<string, string> = {}, body?: Buffer | string) =>
  fetch(`http://127.0.0.1:56400/storage/v1/object/${path}`, { method, headers: { authorization: `Bearer ${token}`, apikey: env.ANON_KEY, 'content-type': 'image/png', ...extra }, body: body as BodyInit });
class Res extends Writable {
  code = 200; heads: Record<string, unknown> = {}; got: Buffer[] = []; json_: any; headersSent = false;
  _write(c: Buffer, _e: unknown, done: () => void) { this.headersSent = true; this.got.push(c); done(); }
  status(c: number) { this.code = c; return this; } json(v: any) { this.json_ = v; return this; }
  setHeader(k: string, v: unknown) { this.heads[k] = v; } removeHeader(k: string) { delete this.heads[k]; }
}
const post = async (route: keyof typeof routes, body: unknown, headers = {}) => { const res = new Res(); await routes[route]({ method: 'POST', body, headers, query: {}, socket: {} } as any, res as any); return res; };
const t0 = Date.now();
const ok = (name: string) => console.log(`PASS ${((Date.now() - t0) / 1000).toFixed(1)}s ${name}`);

const FILE = `${T}/bk-test/photo ü.png`.replace('ü', 'u');
const PNG = Buffer.from('89504e470d0a1a0a' + 'ab'.repeat(5000), 'hex');
const clean = () => {
  sql(`delete from vault.secrets where id in (select secret_id from backup.destinations where tenant_id='${T}' union select password_secret_id from backup.runs where tenant_id='${T}' union select password_secret_id from backup.settings where tenant_id='${T}' union select password_secret_id from backup.restores where tenant_id='${T}');
  delete from backup.restores where tenant_id='${T}'; delete from backup.runs where tenant_id='${T}'; delete from backup.destinations where tenant_id='${T}'; delete from backup.settings where tenant_id='${T}';
  delete from backup.log where tenant_id='${T}'; delete from backup.tickets where tenant_id='${T}';`);
};
const state = () => sql(`select md5(string_agg(to_jsonb(c)::text, ',' order by id)) from crm.contacts c where tenant_id='${T}'`);
const work1 = async () => { const d = await work(); assert.equal(d.length, 1, JSON.stringify(d)); return d[0]; };
const restore = async (args: Record<string, unknown>) => (await as(OWNER, 'backup_restore_start', { p_run: null, p_upload: null, p_file_name: null, p_password: null, p_mode: 'add', ...args })).id as string;

try {
  clean();
  const before = state();
  await as(OWNER, 'backup_settings_save', { p_prefix: 'e2e', p_include_data: true, p_include_files: true, p_frequency: 'off', p_run_time: '02:00', p_weekday: 1, p_month_day: 1, p_timezone: 'UTC', p_keep_count: 1, p_password: LOCK });
  const has = JSON.parse(sql(`select json_agg(kind) from backup.destinations where tenant_id='${T}'`) || 'null') || [];
  if (!has.includes('erpjoy')) await as(OWNER, 'backup_destination_save', { p_id: null, p_kind: 'erpjoy', p_name: 'ErpJoy', p_config: {}, p_secret: null, p_enabled: true });
  // The save function refuses private addresses, as it should, so the local servers go in directly
  const add = (kind: string, config: unknown, secret: string) => sql(`insert into backup.destinations (tenant_id, kind, name, config, secret_id, enabled) values ('${T}','${kind}','${kind}','${JSON.stringify(config)}', vault.create_secret('${secret}','bk_e2e_${randomUUID()}'), true)`);
  add('sftp', { host: '127.0.0.1', port: 56402, user: 'bk', folder: 'erp/daily', auth: 'password' }, PASS);
  add('ftp', { host: '127.0.0.1', port: 56403, user: 'bk', folder: 'erp/daily', secure: false }, PASS);
  add('webdav', { url: 'http://127.0.0.1:56404', user: 'bk', folder: 'erp/my backups' }, PASS);
  add('s3', { endpoint: 'http://127.0.0.1:56405', bucket: 'erp-backups', region: 'us-east-1', access_key: 'testaccesskey01', folder: 'erp/my backups' }, 'local-test-secret');
  const ids: Record<string, string> = JSON.parse(sql(`select json_object_agg(kind, id) from backup.destinations where tenant_id='${T}'`));
  assert.equal(Object.keys(ids).length, 5);
  assert.ok([200, 400, 409].includes((await object('POST', `record-files/${encodeURI(FILE)}`, env.SERVICE_KEY, { 'x-upsert': 'true' }, PNG)).status));

  // Where the file scan gate (8680) is installed, a file is hidden until it is scanned. Pass our own test file, as the scanner would.
  const gate = sql(`select to_regclass('security.file_scans') is not null`) === 't';
  if (gate) sql(`update security.file_scans set status='clean' where bucket_id='record-files' and object_name='${FILE}'`);
  for (const kind of Object.keys(ids)) {
    const pass = await as(OWNER, 'backup_pass', { p_kind: 'test', p_id: ids[kind] });
    const res = await post('test', { pass });
    assert.deepEqual(res.json_, { ok: true, error: null }, `${kind}: ${JSON.stringify(res.json_)}`);
  }
  ok('testing a storage saves, reads back and removes a file on all five');
  add('sftp', { host: '127.0.0.1', port: 56402, user: 'bk', folder: '', auth: 'password' }, 'wrong');
  const bad = sql(`select id from backup.destinations where tenant_id='${T}' and config->>'folder'='' and kind='sftp'`);
  assert.match((await post('test', { pass: await as(OWNER, 'backup_pass', { p_kind: 'test', p_id: bad }) })).json_.error, /refused that user name/);
  sql(`delete from backup.destinations where id='${bad}'`);
  ok('a wrong password gives a plain reason');

  await as(OWNER, 'backup_run_now', {});
  assert.equal((await post('run', {}, { 'x-einvoice-key': 'nope' })).code, 403);
  assert.ok((await work1()).ok);
  let run = JSON.parse(sql(`select row_to_json(r) from backup.runs r where tenant_id='${T}'`));
  const copies = JSON.parse(sql(`select json_agg(json_build_object('kind',c.kind,'status',c.status,'error',c.error,'path',c.path)) from backup.copies c where run_id='${run.id}'`));
  assert.equal(run.status, 'done', JSON.stringify({ run, copies }));
  assert.equal(copies.filter((c: any) => c.status === 'stored').length, 5);
  assert.ok(run.row_count > 50 && run.file_count >= 1);
  ok(`one backup saved to five storages: ${run.row_count} records, ${run.file_count} files, ${run.bytes} bytes`);

  const pass = sql(`select backup.new_pass('${T}','files','${run.id}',false,'5 minutes')`);
  for (const c of copies) {
    const destination = JSON.parse(sql(`select backup.destination_doc(d) from backup.destinations d where id='${ids[c.kind]}'`));
    await inFolder(async (dir) => { const a = await fetchArchive(dir, { access: { tenant: T, pass }, copies: [{ path: c.path, destination }], password: LOCK, sha256: run.sha256 }); assert.ok(a.manifest.tables.length > 5); a.close(); });
  }
  ok('every copy comes back, opens and matches its fingerprint');

  const look = await post('look', { pass: await as(OWNER, 'backup_pass', { p_kind: 'look', p_id: run.id }), table: 'crm.contacts' });
  assert.equal(look.json_.rows.length, Number(sql(`select count(*) from crm.contacts where tenant_id='${T}'`)));
  const down = await post('download', { pass: await as(OWNER, 'backup_pass', { p_kind: 'download', p_id: run.id }) });
  assert.equal(Buffer.concat(down.got).length, Number(run.bytes));
  assert.equal(Buffer.concat(down.got).subarray(0, 8).toString(), 'Salted__');
  assert.equal((await post('download', { pass: 'x' })).code, 400);
  ok('looking inside and downloading work, and a made-up pass does not');

  // Storage rules, asked directly
  const anon = env.ANON_KEY;
  const p1 = encodeURI(copies.find((c: any) => c.kind === 'erpjoy').path);
  const get = async (path: string, token: string, extra = {}) => (await object('GET', `authenticated/${path}`, token, extra)).status;
  assert.notEqual(await get(`company-backups/${p1}`, anon), 200);
  assert.notEqual(await get(`company-backups/${p1}`, jwt(OTHER_OWNER)), 200);
  assert.equal(await get(`company-backups/${p1}`, anon, { 'x-backup-pass': pass }), 200);
  const foreign = sql(`select backup.new_pass('${OTHER}','files','${run.id}',true,'5 minutes')`);
  assert.notEqual(await get(`company-backups/${p1}`, anon, { 'x-backup-pass': foreign }), 200);
  assert.notEqual(await get(`record-files/${encodeURI(FILE)}`, anon, { 'x-backup-pass': foreign }), 200);
  assert.notEqual((await object('DELETE', `company-backups/${p1}`, anon, { 'x-backup-pass': pass })).status, 200);
  assert.notEqual((await object('POST', `company-backups/${T}/new`, anon, { 'x-backup-pass': pass }, 'x')).status, 200);
  assert.notEqual((await object('POST', `company-backups/${T}/uploads/${randomUUID()}`, jwt(OTHER_OWNER), {}, 'x')).status, 200);
  assert.equal(await get(`company-backups/${p1}`, anon, { 'x-backup-pass': pass }), 200);
  ok('files open only with a pass for that company, and a read pass cannot write or delete');

  // Lose a contact and a file, then bring them back
  const lose = async () => { sql(`delete from crm.contacts where id=(select id from crm.contacts where tenant_id='${T}' order by id limit 1)`); assert.equal((await object('DELETE', `record-files/${encodeURI(FILE)}`, env.SERVICE_KEY)).status, 200); };
  const company = sql(`select name from public.tenants where id='${T}'`);
  await lose();
  const damaged = state();
  let id = await restore({ p_run: run.id });
  assert.ok((await work1()).ok);
  let view = JSON.parse(sql(`select row_to_json(r) from backup.restores r where id='${id}'`));
  assert.equal(view.status, 'ready', view.error);
  assert.equal(view.files_missing, 1);
  await as(OWNER, 'backup_restore_confirm', { p_restore: id, p_modules: ['crm'], p_files: true, p_company: company });
  assert.ok((await work1()).ok);
  view = JSON.parse(sql(`select row_to_json(r) from backup.restores r where id='${id}'`));
  assert.equal(view.status, 'done', view.error);
  assert.equal(view.files_restored, 1, JSON.stringify(view));
  assert.equal(state(), before);
  const back = await object('GET', `authenticated/record-files/${encodeURI(FILE)}`, env.SERVICE_KEY);
  assert.deepEqual(Buffer.from(await back.arrayBuffer()), PNG);
  assert.equal(back.headers.get('content-type'), 'image/png');
  ok('a lost contact and a lost file came back exactly');
  await as(OWNER, 'backup_restore_undo', { p_restore: id });
  assert.ok((await work1()).ok);
  assert.equal(state(), damaged);
  ok('undo works through the worker');

  // From an uploaded file, as after losing the storage: wrong password first
  const up = async () => { const path = `${T}/uploads/${randomUUID()}`; const r = await object('POST', `company-backups/${path}`, jwt(OWNER), { 'content-type': 'application/octet-stream' }, Buffer.concat(down.got)); assert.equal(r.status, 200, await r.text()); return path; };
  id = await restore({ p_upload: await up(), p_file_name: 'mine.zip.enc', p_password: 'not the password' });
  assert.ok(!(await work1()).ok);
  assert.match(sql(`select error from backup.restores where id='${id}'`), /password/);
  id = await restore({ p_upload: await up(), p_file_name: 'mine.zip.enc', p_password: LOCK, p_mode: 'rewind' });
  assert.ok((await work1()).ok);
  await as(OWNER, 'backup_restore_confirm', { p_restore: id, p_modules: ['crm'], p_files: false, p_company: company });
  assert.ok((await work1()).ok);
  assert.equal(state(), before);
  ok('an uploaded file restores with the right password and not with a wrong one');
  assert.equal(sql(`select count(*) from storage.objects where bucket_id='company-backups' and name like '${T}/uploads/%'`), '0');
  assert.equal(sql(`select count(*) from backup.restores where tenant_id='${T}' and upload_path is not null and password_secret_id is not null`), '0');
  ok('uploaded files and their passwords are gone afterwards');

  // Keep 1: the next backup removes the older copies. And a changed server identity stops the SFTP copy.
  sql(`update backup.destinations set host_key='SHA256:somethingelse' where id='${ids.sftp}'`);
  await as(OWNER, 'backup_run_now', {});
  assert.ok((await work1()).ok);
  const removed = () => sql(`select coalesce(string_agg(kind, ',' order by kind), '') from backup.copies where run_id='${run.id}' and status='removed'`);
  if (gate) {
    // The file that came back waits for a scan, so this backup lacks it and must not push out the complete one
    assert.equal(sql(`select files_left_out from backup.runs where tenant_id='${T}' order by created_at desc limit 1`), '1');
    assert.equal(removed(), '');
    ok('an incomplete backup leaves the last complete one alone');
    sql(`update security.file_scans set status='clean' where bucket_id='record-files' and object_name='${FILE}'`);
    await as(OWNER, 'backup_run_now', {});
    assert.ok((await work1()).ok);
  }
  const newer = JSON.parse(sql(`select row_to_json(r) from backup.runs r where tenant_id='${T}' order by created_at desc limit 1`));
  assert.equal(newer.status, 'partial');
  assert.match(sql(`select error from backup.copies where run_id='${newer.id}' and kind='sftp'`), /identity has changed/);
  assert.equal(removed(), 'erpjoy,ftp,s3,webdav');
  assert.notEqual(await get(`company-backups/${p1}`, anon, { 'x-backup-pass': pass }), 200);
  ok('old copies are removed, and a server with a changed identity gets nothing');
  console.log('ALL PASSED');
} finally {
  const paths = JSON.parse(sql(`select coalesce(json_agg(bucket_id||'/'||name),'[]') from storage.objects where bucket_id='company-backups' and name like '${T}/%' or name like '${T}/bk-test/%'`));
  for (const p of paths) await object('DELETE', encodeURI(p), env.SERVICE_KEY);
  if (sql(`select to_regclass('security.file_scans') is not null`) === 't') sql(`delete from security.file_scans where object_name like '${T}/bk-test/%' or object_name like '${T}/uploads/%'`);
  clean();
  proxy.close();
}
