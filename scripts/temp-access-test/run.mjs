// End-to-end test of temporary access links (8810) against the LOCAL Supabase copy: real sign-in service, real data API.
//   node scripts/temp-access-test/run.mjs
// Makes two throwaway companies and removes them again. Refuses anything that isn't on this computer.
import { spawn } from 'node:child_process';
import { readFileSync } from 'node:fs';
import { createHmac } from 'node:crypto';
const DB = process.env.TEST_DB || 'supabase_db_getly-flowtest';
const URL_ = process.env.TEST_URL || 'http://127.0.0.1:55321';
const env = readFileSync(process.env.TEST_ENV || 'D:/getly-restore/godseed-app/frontend/.env.local', 'utf8');
const ANON = /ANON_KEY=(.+)/.exec(env)[1].trim();
if (!/^http:\/\/(127\.0\.0\.1|localhost)/.test(URL_)) throw new Error('Local only');
// One database session for the whole run: starting `docker exec` costs seconds each time on Windows
const psql = spawn('docker', ['exec', '-i', DB, 'sh', '-c', 'psql -U postgres -At -q 2>&1']);
let buf = ''; const waiting = [];
psql.stdout.setEncoding('utf8').on('data', (d) => {
  buf += d; let i;
  while ((i = buf.indexOf('__END__\n')) >= 0) {
    const out = buf.slice(0, i).trim(); buf = buf.slice(i + 8); const w = waiting.shift();
    const bad = out.split('\n').find((l) => /^(ERROR|FATAL):/.test(l)); if (bad) w.no(new Error(bad)); else w.yes(out.split('\n').filter((l) => !/^(NOTICE|WARNING|DETAIL|HINT|CONTEXT):/.test(l)).join('\n').trim());
  }
});
psql.on('exit', () => waiting.splice(0).forEach((w) => w.no(new Error('database session closed'))));
const sql = (q) => new Promise((yes, no) => { waiting.push({ yes, no }); psql.stdin.write(`${q.trim().replace(/;?$/, ';')}\nrollback;\n\\echo __END__\n`); });
const run = Date.now().toString(36);
let pass = 0; const fails = [];
const ok = (name, cond, got) => { if (cond) pass++; else fails.push(`${name}  got: ${JSON.stringify(got)?.slice(0, 300)}`); };

const api = async (method, path, { token = ANON, schema = 'public', body, headers = {} } = {}) => {
  const r = await fetch(`${URL_}/rest/v1${path}`, { method, headers: { apikey: ANON, Authorization: `Bearer ${token}`, 'Content-Type': 'application/json',
    'Accept-Profile': schema, 'Content-Profile': schema, Prefer: 'return=representation', ...headers }, body: body === undefined ? undefined : JSON.stringify(body) });
  const t = await r.text(); let j = null; try { j = t ? JSON.parse(t) : null; } catch { j = t; }
  return { s: r.status, j };
};
const call = (name, body = {}, token, schema) => api('POST', `/rpc/${name}`, { token, schema, body });
const signIn = async (email, password) => {
  const r = await fetch(`${URL_}/auth/v1/token?grant_type=password`, { method: 'POST', headers: { apikey: ANON, 'Content-Type': 'application/json' }, body: JSON.stringify({ email, password }) });
  return { s: r.status, j: await r.json() };
};
const refresh = async (refresh_token) => (await fetch(`${URL_}/auth/v1/token?grant_type=refresh_token`, { method: 'POST', headers: { apikey: ANON, 'Content-Type': 'application/json' }, body: JSON.stringify({ refresh_token }) })).status;
// Managers need two-step sign-in, so set up an authenticator the way the app does
const code = (secret) => {
  const bits = [...secret.replace(/=+$/, '')].map((c) => 'ABCDEFGHIJKLMNOPQRSTUVWXYZ234567'.indexOf(c).toString(2).padStart(5, '0')).join('');
  const key = Buffer.from(bits.match(/.{8}/g).map((b) => parseInt(b, 2))); const t = Buffer.alloc(8); t.writeBigUInt64BE(BigInt(Math.floor(Date.now() / 30000)));
  const h = createHmac('sha1', key).update(t).digest(); const o = h[19] & 15; return String((h.readUInt32BE(o) & 0x7fffffff) % 1e6).padStart(6, '0');
};
const auth = async (path, token, body) => (await fetch(`${URL_}/auth/v1/${path}`, { method: 'POST', headers: { apikey: ANON, Authorization: `Bearer ${token}`, 'Content-Type': 'application/json' }, body: JSON.stringify(body) })).json();
const managerIn = async (email) => {
  const t = (await signIn(email, `${run}-Test-9x`)).j.access_token;
  const f = await auth('factors', t, { factor_type: 'totp', friendly_name: 'test' }); const c = await auth(`factors/${f.id}/challenge`, t, {});
  return (await auth(`factors/${f.id}/verify`, t, { challenge_id: c.id, code: code(f.totp.secret) })).access_token;
};
const hours = (n) => new Date(Date.now() + n * 3600e3).toISOString();

const user = (mail) => `insert into auth.users (instance_id,id,aud,role,email,encrypted_password,email_confirmed_at,raw_app_meta_data,raw_user_meta_data,created_at,updated_at,confirmation_token,recovery_token,email_change_token_new,email_change,email_change_token_current,reauthentication_token)
 values ('00000000-0000-0000-0000-000000000000',gen_random_uuid(),'authenticated','authenticated','${mail}',extensions.crypt('${run}-Test-9x',extensions.gen_salt('bf',4)),now(),'{"provider":"email","providers":["email"]}','{"temp_access":"spoof"}',now(),now(),'','','','','','') returning id`;
const own = `ta-owner-${run}@example.invalid`, own2 = `ta-owner2-${run}@example.invalid`;
const O = await sql(user(own)), O2 = await sql(user(own2));
const T = await sql(`insert into public.tenants(name) values ('TA Test ${run}') returning id`), F = await sql(`insert into public.tenants(name) values ('TA Free ${run}') returning id`);
await sql(`insert into public.tenant_members(tenant_id,user_id,role) values ('${T}','${O}','owner'),('${T}','${O2}','admin'),('${F}','${O}','owner');
 insert into projects.projects(tenant_id,number,name) values ('${T}','P-1','Temp test project');`);
const cleanup = () => sql(`delete from auth.users where id in (select guest_user from temp_access.links where tenant_id in ('${T}','${F}'));
 set session_replication_role = default; delete from sysadmin.audit where target_tenant in ('${T}','${F}');
 delete from public.tenant_members where tenant_id in ('${T}','${F}'); delete from auth.users where id in ('${O}','${O2}');
 do $$ begin delete from public.tenants where id in ('${T}','${F}'); exception when others then raise notice 'left test company: %', sqlerrm; end $$;`);

try {
  const [me, admin, weak] = await Promise.all([managerIn(own), managerIn(own2), signIn(own, `${run}-Test-9x`).then((r) => r.j.access_token)]);
  ok('manager without two-step refused', (await call('temp_access_overview', { p_tenant: T }, weak)).s === 403, '');
  const first = await call('temp_access_overview', { p_tenant: T }, me); ok('owner signs in; made-up user metadata changes nothing', !!me && first.s === 200, first);
  const make = (o = {}, tok = me, tenant = T) => call('temp_access_create', { p_tenant: tenant, p_name: 'Sam', p_kind: 'customer', p_areas: ['projects'], p_level: 'view', p_ends: hours(2), ...o }, tok);
  const open = async (token, pin = null) => { const r = await call('temp_access_open', { p_token: token, p_pin: pin }); return r.j; };
  const enter = async (token, pin) => { const o = await open(token, pin); const s = await signIn(o.email, o.password); return { o, t: s.j.access_token, r: s.j.refresh_token, s: s.s }; };
  const seeProjects = (t) => api('GET', `/projects?tenant_id=eq.${T}&select=id,name`, { token: t, schema: 'projects' });

  // Independent parts run side by side
  await Promise.all([
    (async () => { // form rules
      const bad = await Promise.all([make({ p_areas: [] }), make({ p_areas: ['access'] }), make({ p_level: 'admin' }), make({ p_ends: hours(-1) }), make({ p_ends: hours(24 * 40) }), make({ p_pin: '12' }), make({ p_name: ' ' }), make({}, ANON), make({}, me, '00000000-0000-0000-0000-000000000001')]);
      bad.forEach((r, i) => ok(`bad form ${i} refused`, r.s >= 400, r));
      const f1 = await make({}, me, F), f2 = await make({}, me, F);
      ok('free plan: one link, then refused', f1.s === 200 && f2.s >= 400 && /free plan/.test(f2.j.message), f2);
    })(),
    (async () => { // look only
      const { j } = await make(); const g = await enter(j.token);
      ok('link opens and signs in', g.s === 200 && !!g.t, g);
      ok('token and hashes never in the overview', !JSON.stringify((await call('temp_access_overview', { p_tenant: T }, me)).j).match(new RegExp(`${j.token}|_hash|\\$2a`)), 'leak');
      await call('temp_access_started', {}, g.t);
      ok('one-use password is thrown away', (await signIn(g.o.email, g.o.password)).s === 400, 'still works');
      const [p, crm, crmTbl, hr, core, pubFn, gql, tm, access, boot, mePage] = await Promise.all([
        seeProjects(g.t), call('my_notifications', { p_tenant: T }, g.t, 'crm'), api('GET', '/contacts?select=id', { token: g.t, schema: 'crm' }), api('GET', '/employees?select=id', { token: g.t, schema: 'hr' }),
        call('boot', { p_tenant: T }, g.t, 'core'), call('create_tenant', { company_name: 'x' }, g.t), call('graphql', { query: '{__typename}' }, g.t, 'graphql_public'),
        api('GET', '/tenant_members?select=role', { token: g.t }), call('access_me', { p_tenant: T }, g.t), call('temp_access_boot', {}, g.t), call('temp_access_me', {}, g.t)]);
      ok('sees projects', p.s === 200 && p.j.length === 1, p);
      ok('other areas, core, account functions and GraphQL refused', [crm, crmTbl, hr, core, pubFn, gql].every((r) => r.s === 403), [crm, crmTbl, hr, core, pubFn, gql].map((r) => r.s));
      ok('team table refused, access list works', tm.s === 403 && access.s === 200 && access.j.allowed.every((k) => k === 'projects.view'), access);
      ok('boot and me', boot.j?.tenant?.id === T && mePage.j?.areas?.[0]?.key === 'projects', boot);
      // fake or doubled schema headers
      const fake = await Promise.all([api('GET', '/contacts?select=id', { token: g.t, schema: 'crm', headers: { 'Content-Profile': 'projects' } }), api('GET', '/contacts?select=id', { token: g.t, schema: 'crm, projects' }), api('GET', '/', { token: g.t })]);
      ok('fake schema headers refused', fake.every((r) => r.s >= 400), fake.map((r) => r.s));
      const w = await Promise.all([api('POST', '/projects', { token: g.t, schema: 'projects', body: { tenant_id: T, number: 'P-9', name: 'x' } }), api('PATCH', `/projects?tenant_id=eq.${T}`, { token: g.t, schema: 'projects', body: { name: 'hacked' } }), api('DELETE', `/projects?tenant_id=eq.${T}`, { token: g.t, schema: 'projects' })]);
      ok('look only cannot write', w.every((r) => r.s >= 400) && await sql(`select name from projects.projects where tenant_id='${T}'`) === 'Temp test project', w.map((r) => r.s));
      ok('guest cannot make or list links', (await make({}, g.t)).s === 403 && (await call('temp_access_overview', { p_tenant: T }, g.t)).s === 403, '');
      await call('temp_access_page', { p_path: '/dashboard/projects' }, g.t); await call('temp_access_page', { p_path: '/dashboard/<script>' }, g.t);
      const act = (await call('temp_access_activity', { p_tenant: T, p_link: j.link.id }, me)).j;
      ok('activity has created, opened, one page', ['created', 'opened', 'page'].every((k) => act.filter((a) => a.kind === k).length === 1), act);
      // revoke: the very next request with the same signed token is refused
      ok('revoke', (await call('temp_access_revoke', { p_tenant: T, p_link: j.link.id }, admin)).s === 204, '');
      const after = await seeProjects(g.t);
      ok('blocked at once after revoke', after.s === 403 && /ended/.test(after.j.message), after);
      ok('cannot refresh or reopen after revoke', (await refresh(g.r)) >= 400 && (await open(j.token)).why === 'revoked', '');
      ok('membership and overrides gone', await sql(`select (select count(*) from public.tenant_members m join temp_access.links l on l.guest_user=m.user_id where l.id='${j.link.id}') + (select count(*) from access.overrides o join temp_access.links l on l.guest_user=o.user_id where l.id='${j.link.id}')`) === '0', '');
    })(),
    (async () => { // expiry, before the timer has run
      const { j } = await make({ p_name: 'Expiry' }); const g = await enter(j.token);
      ok('works before expiry', (await seeProjects(g.t)).s === 200, '');
      await sql(`update temp_access.links set ends_at = now() - interval '1 second' where id='${j.link.id}'`);
      const r = await seeProjects(g.t);
      ok('blocked the moment it expires', r.s === 403, r);
      ok('expired link does not reopen', (await open(j.token)).why === 'expired', '');
    })(),
    (async () => { // PIN
      const { j } = await make({ p_name: 'Pin', p_pin: '4821' });
      ok('asks for the PIN and says nothing else', JSON.stringify(await open(j.token)) === '{"ok": false, "why": "pin"}'.replace(/: /g, ':').replace(/, /g, ','), await open(j.token));
      ok('right PIN opens', (await open(j.token, '4821')).ok === true, '');
      for (let i = 0; i < 4; i++) await open(j.token, '0000');
      const fifth = await open(j.token, '0000');
      ok('fifth wrong PIN locks, even the right one waits', fifth.why === 'pin_wait' && (await open(j.token, '4821')).why === 'pin_wait', fifth);
      await sql(`update temp_access.links set pin_fails=14, pin_locked_until=null where id='${j.link.id}'`);
      await open(j.token, '0000');
      ok('15 wrong in total blocks it', (await open(j.token, '4821')).why === 'pin_blocked', '');
      ok('a new PIN from a manager unblocks it', (await call('temp_access_change', { p_tenant: T, p_link: j.link.id, p_pin: '775533' }, me)).s === 200 && (await open(j.token, '775533')).ok, '');
    })(),
    (async () => { // guesses sent at the same moment all count
      const { j } = await make({ p_name: 'Race', p_pin: '1111' });
      const r = await Promise.all(Array.from({ length: 12 }, () => open(j.token, '9999')));
      ok('12 guesses at once: only 5 are checked', r.filter((x) => x.why === 'pin_wrong').length === 4 && await sql(`select pin_fails from temp_access.links where id='${j.link.id}'`) === '5', r.map((x) => x.why));
    })(),
    (async () => { // look and edit
      const { j } = await make({ p_name: 'Editor', p_areas: ['crm'], p_level: 'edit', p_kind: 'staff' }); const g = await enter(j.token);
      const add = await api('POST', '/contacts', { token: g.t, schema: 'crm', body: { tenant_id: T, name: 'Made by guest' } });
      ok('editor can add a contact', add.s === 201, add);
      ok('editor cannot delete', (await api('DELETE', `/contacts?tenant_id=eq.${T}`, { token: g.t, schema: 'crm' })).s === 403, '');
      ok('editor cannot reach projects', (await seeProjects(g.t)).s === 403, '');
      const act = (await call('temp_access_activity', { p_tenant: T, p_link: j.link.id, p_changes: true }, me)).j;
      ok('the change is in the log', act.some((a) => a.kind === 'change' && a.what === 'post contacts'), act);
    })(),
    (async () => { // 9400: the records themselves refuse a guest, whatever the function is called
      const { j } = await make({ p_name: 'Keeper', p_areas: ['crm', 'docs', 'accounting'], p_level: 'edit', p_kind: 'staff' }); const g = await enter(j.token);
      const id = async (q) => (await sql(q)).split('\n').pop(); const no = /can't (delete|void|approve)/;
      const [a, b] = [await id(`insert into crm.contacts(tenant_id,name) values ('${T}','Keep A') returning id`), await id(`insert into crm.contacts(tenant_id,name) values ('${T}','Keep B') returning id`)];
      const bulk = (tok, ids, action) => call('bulk_update', { p_tenant: T, p_entity: 'contact', p_ids: ids, p_action: action, p_value: null, p_reason: null }, tok, 'crm');
      const del = await bulk(g.t, [a], 'delete'); ok('guest bulk delete refused', del.s === 403 && no.test(del.j.message), del);
      const own1 = await bulk(g.t, [a], 'owner'); ok('guest bulk change still works', own1.s === 200, own1);
      const mrg = await call('merge_contacts', { p_tenant: T, p_keep: a, p_drop: b }, g.t, 'crm'); ok('guest merge refused', mrg.s >= 400, mrg);
      ok('both contacts still there', await id(`select count(*) from crm.contacts where id in ('${a}','${b}')`) === '2', '');
      const ws = await id(`insert into docs.workspaces(tenant_id,name) values ('${T}','Keep') returning id`);
      const doc = await id(`insert into docs.documents(tenant_id,workspace_id,name,mime_type,storage_path) values ('${T}','${ws}','Keep.txt','text/plain','${T}/keep') returning id`);
      const bin = await call('document_trash', { p_tenant: T, p_document: doc }, g.t, 'docs'); ok('guest Trash refused', bin.s === 403 && no.test(bin.j.message), bin);
      const mine = await call('document_trash', { p_tenant: T, p_document: doc }, me, 'docs'); ok('owner Trash works', mine.s < 300 && await id(`select deleted_at is not null from docs.documents where id='${doc}'`) === 't', mine);
      const back = await call('document_restore', { p_tenant: T, p_document: doc }, g.t, 'docs'); ok('guest can take a file out of Trash', back.s < 300, back);
      // Bills need suppliers, accounts and tax rules, so the triggers are asked directly
      const dec = await call('decide_purchase_order', { p_tenant: T, p_order: a, p_approve: true, p_note: null }, g.t, 'accounting'); ok('guest deciding an approval refused', dec.s === 403 && no.test(dec.j.message), dec);
      const trg = await id(`select string_agg(tgrelid::regclass || '.' || tgname, ',' order by 1) from pg_trigger where tgname in ('a0_temp_access_void','a0_temp_access_approve')`);
      ok('voiding and approving are guarded', trg.split(',').length === 3, trg);
      const od = await bulk(me, [a, b], 'delete'); ok('owner bulk delete works', od.s === 200 && od.j.changed === 2, od);
    })(),
    (async () => { // what the security review found (1): share links, deletes, reading around the guard
      const all = ['projects', 'accounting', 'scheduler', 'marketing', 'docs', 'crm', 'inventory'];
      const { j } = await make({ p_name: 'Review edit', p_areas: all, p_level: 'edit' }); const g = await enter(j.token);
      // Ask the guard itself about every function in these areas whose name or body should be refused, and a few that must work
      const names = JSON.parse(await sql(`begin; select set_config('request.method','POST',true), set_config('request.jwt.claims',(select json_build_object('sub',l.guest_user,'aal','aal1','session_id',(select x.id from auth.sessions x where x.user_id=l.guest_user limit 1),'app_metadata',json_build_object('temp_access',json_build_object('link','x')))::text from temp_access.links l where l.id='${j.link.id}'),true);
        create temp table seen(f text, said text) on commit drop;
        do $$ declare p record; m text; begin
          for p in select distinct n.nspname s, f.proname f from pg_proc f join pg_namespace n on n.oid=f.pronamespace where n.nspname in ('accounting','scheduler','marketing','docs','projects','crm','inventory') loop
            perform set_config('request.path','/rpc/'||p.f,true); m := 'allowed';
            begin perform temp_access.guard(p.s,null); exception when sqlstate 'PT403' then m := sqlerrm; end;
            insert into seen values (p.s||'.'||p.f, m);
          end loop; end $$;
        select json_object_agg(f, said) from seen; commit;`).then((x) => x.split('\n').pop()));
      const wrong = (list, want) => list.filter((f) => names[f] !== undefined && !want.test(names[f])).map((f) => `${f}: ${names[f]}`);
      const L = 'accounting.lender_pack_share accounting.share_board_pack accounting.payment_link_for docs.share_create docs.sign_send docs.sign_get projects.onboarding_share projects.client_share_save projects.share_link scheduler.new_feed_link crm.quote_share crm.g8452_new_key'.split(' ');
      const D = 'marketing.wa_delete_template marketing.person_erase marketing.blog_delete scheduler.remove_busy_feed crm.g8452_delete_form docs.link_remove docs.sop_discard accounting.clear_book_line accounting.recurring_plan_delete accounting.void_payment projects.delete_task'.split(' ');
      const Y = 'projects.project_detail projects.save_task crm.save_quote inventory.drop_ship_create inventory.link_barcode accounting.feed_hub_overview accounting.accept_feed_line accounting.ignore_feed_line'.split(' ');
      const known = [...L, ...D, ...Y].filter((f) => names[f] !== undefined).length;
      ok('share, portal, key and signing functions refused', wrong(L, /public links/).length === 0, wrong(L, /public links/));
      ok('delete functions refused', wrong(D, /can't delete/).length === 0, wrong(D, /can't delete/));
      ok('everyday functions still allowed', wrong(Y, /^allowed$/).length === 0, wrong(Y, /^allowed$/));
      ok('enough of those functions exist here to mean something', known >= 18, known);
      if (process.env.SHOW) console.log(Object.entries(names).filter(([, m]) => /public links/.test(m)).map(([f]) => f).join(' '));
      await sql(`insert into accounting.bill_capture_settings(tenant_id, inbox_token) values ('${T}', 'secret-${run}') on conflict do nothing`).catch(() => null);
      const tables = await Promise.all([['accounting', 'lender_packs'], ['accounting', 'board_packs'], ['accounting', 'payment_links'], ['accounting', 'bill_capture_settings'], ['docs', 'sign_signers'], ['docs', 'share_links'], ['projects', 'onboardings']].map(([schema, t]) => api('GET', `/${t}?select=*`, { token: g.t, schema })));
      ok('tables holding link secrets show guests nothing', tables.every((r) => r.s === 200 ? r.j.length === 0 : r.s >= 400), tables.map((r) => [r.s, r.j?.length]));
      ok('other public tables can’t be read through tenants', (await api('GET', '/tenants?select=name,switch_imports(source)', { token: g.t })).s === 403, '');
      ok('encoded names refused', (await api('POST', '/rpc/%64elete_automation', { token: g.t, schema: 'crm', body: { p_tenant: T } })).s >= 400, '');
      const look = await call('my_industry', { p_tenant: T }, g.t, 'core'); ok('the company’s trade can be read', look.s === 200, look);
      const gone = await call('export_guard_check', { p_tenant: T, p_source: 'x', p_format: 'csv', p_rows: 1 }, g.t); ok('exports refused', gone.s >= 400, gone);
    })().catch((e) => fails.push(`review 1: ${e.message}`)),
    (async () => { // (2): the guest account itself, and a new PIN
      const { j } = await make({ p_name: 'Review self', p_pin: '2468' }); const g = await enter(j.token, '2468');
      await call('temp_access_started', {}, g.t);
      const put = await fetch(`${URL_}/auth/v1/user`, { method: 'PUT', headers: { apikey: ANON, Authorization: `Bearer ${g.t}`, 'Content-Type': 'application/json' }, body: JSON.stringify({ password: `Own-${run}-9x`, data: { full_name: 'The CEO' } }) });
      ok('a guest can’t set a password or another name', (await signIn(g.o.email, `Own-${run}-9x`)).s === 400 && !/CEO/.test(await sql(`select raw_user_meta_data::text from auth.users where email='${g.o.email}'`)), put.status);
      const f = await auth('factors', g.t, { factor_type: 'totp', friendly_name: 'x' });
      if (f.totp) { const c = await auth(`factors/${f.id}/challenge`, g.t, {}); const v = await auth(`factors/${f.id}/verify`, g.t, { challenge_id: c.id, code: code(f.totp.secret) });
        ok('a guest’s own authenticator counts for nothing', !v.access_token || (await seeProjects(v.access_token)).s === 403, v); }
      const g2 = await enter(j.token, '2468'); ok('same link opens again', (await seeProjects(g2.t)).s === 200, g2.s);
      await call('temp_access_change', { p_tenant: T, p_link: j.link.id, p_pin: '9753' }, me);
      const old = await seeProjects(g2.t); ok('a new PIN puts everyone out at once', old.s === 403 && old.j.details === 'signed_out' && (await refresh(g2.r)) >= 400, old);
      const g3 = await enter(j.token, '9753'); ok('and the new PIN lets them back in', (await seeProjects(g3.t)).s === 200, g3.s);
    })().catch((e) => fails.push(`review 2: ${e.message}`)),
    (async () => { // voucher loses their role
      const { j } = await make({ p_name: 'Voucher' }, admin); const g = await enter(j.token);
      ok('admin-made link works', (await seeProjects(g.t)).s === 200, '');
      await sql(`update public.tenant_members set role='viewer' where user_id='${O2}'`);
      const r = await seeProjects(g.t);
      await sql(`update public.tenant_members set role='admin' where user_id='${O2}'`);
      ok('link stops when its maker is no longer an admin', r.s === 403, r);
    })().catch((e) => fails.push(`voucher: ${e.message}`)),
    (async () => { // ordinary people and visitors are untouched
      ok('members and anonymous calls work as before', (await seeProjects(me)).s === 200 && (await api('GET', '/tenant_members?select=role', { token: me })).s === 200, '');
      ok('guessing a link', (await open('a'.repeat(64))).why === 'unknown' && (await open("x' or 1=1")).why === 'unknown', '');
      const anon = await Promise.all(['temp_access_overview', 'temp_access_revoke', 'platform_temp_access_overview'].map((f) => call(f, f.startsWith('plat') ? {} : { p_tenant: T, p_link: T })));
      ok('visitors cannot call the management functions', anon.every((r) => r.s >= 400), anon.map((r) => r.s));
    })(),
  ]);

  // platform admin: asks a company, waits for approval. Files: checked as the storage service does (role + signed claims).
  const adminId = await sql('select user_id from sysadmin.admins limit 1');
  const asAdmin = async (q, aal = 'aal2') => (await sql(`begin; select set_config('request.jwt.claims','{"sub":"${adminId}","role":"authenticated","aal":"${aal}"}',true) is null; set local role authenticated; ${q}; commit;`)).split('\n').pop();
  const req = JSON.parse(await asAdmin(`select public.platform_temp_access_request('${T}','Support engineer',array['projects'],'view',now()+interval '1 hour','Check a report problem')`));
  ok('platform request waits for the company', (await open(req.token)).why === 'pending', req);
  ok('company approves, then it opens', (await call('temp_access_decide', { p_tenant: T, p_link: req.link.id, p_approve: true }, me)).s === 204 && (await open(req.token)).ok, '');
  ok('platform sees it and can end it', JSON.parse(await asAdmin(`select public.platform_temp_access_overview('TA Test ${run}','all')`)).links.length >= 7 && (await asAdmin(`select public.platform_temp_access_revoke('${req.link.id}')`), (await open(req.token)).why === 'revoked'), '');
  let refused = false; try { await asAdmin('select public.platform_temp_access_overview()', 'aal1'); } catch { refused = true; } ok('platform panel needs two-step', refused, '');
  ok('ordinary owner refused on platform functions', (await call('platform_temp_access_overview', {}, me)).s >= 400, '');
  const file = async (link, bucket, write) => (await sql(`begin; select set_config('request.jwt.claims', json_build_object('sub',(select guest_user from temp_access.links where id='${link}'),'app_metadata',json_build_object('temp_access',json_build_object('link','x')))::text,true) is null; set local role authenticated; select temp_access.file_ok('${bucket}',${write}); commit;`)).split('\n').pop();
  const fe = (await make({ p_name: 'Files edit', p_level: 'edit' })).j; await open(fe.token);
  const signed = await sql(`begin; select set_config('request.jwt.claims', json_build_object('sub',(select guest_user from temp_access.links where id='${fe.link.id}'),'app_metadata',json_build_object('temp_access',json_build_object('link','x')))::text,true) is null; select set_config('storage.operation','storage.object.sign',true) is null; set local role authenticated; select temp_access.file_ok('project-files',false), temp_access.not_guest(); commit;`);
  ok('files: no signed addresses, no deleting', signed.split('\n').pop() === 'f|f' && await file(fe.link.id, 'project-files', true) === 't', signed);
  const fl = (await make({ p_name: 'Files' })).j; await open(fl.token);
  ok('files: own area read only, other areas refused', await file(fl.link.id, 'project-files', false) === 't' && await file(fl.link.id, 'project-files', true) === 'f' && await file(fl.link.id, 'hr-documents', false) === 'f', '');
  await sql(`update temp_access.links set ends_at = now() - interval '1 second' where id='${fl.link.id}'; select temp_access.tick()`);
  ok('files stop at expiry, timer marks it ended', await file(fl.link.id, 'project-files', false) === 'f' && await sql(`select status from temp_access.links where id='${fl.link.id}'`) === 'expired', '');
} catch (e) { fails.push(`stopped: ${e.stack}`); }
finally { if (!process.env.KEEP) try { await cleanup(); } catch (e) { fails.push(`cleanup: ${String(e.stderr || e.message).slice(0, 400)}`); } }
console.log(`${pass} passed, ${fails.length} failed`); fails.forEach((f) => console.log(' FAIL', f)); psql.stdin.end(); process.exit(fails.length ? 1 : 0);
