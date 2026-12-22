// Runs the app against the LOCAL test database so the Backups screens can be used by hand. Never points at anything live.
//   STORAGE_ENV=<file> node scripts/backups-test/ui.mjs      then open http://localhost:3190
// Stands in for the gateway (/api/me), joins the database and storage APIs, and plays the part of the database's wake-up call.
import { spawn } from 'node:child_process';
import { createHmac, randomBytes } from 'node:crypto';
import { readFileSync } from 'node:fs';
import http from 'node:http';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';

const PORT = 3190;
const env = Object.fromEntries(readFileSync(process.env.STORAGE_ENV, 'utf8').split('\n').filter(Boolean).map((l) => [l.slice(0, l.indexOf('=')), l.slice(l.indexOf('=') + 1).trim()]));
const user = { id: 'b6488aec-a98f-4b6a-99be-bb4b0e5a2e3f', email: 'owner@localtest.invalid', aud: 'authenticated', role: 'authenticated', app_metadata: {}, user_metadata: {}, created_at: '2026-01-01T00:00:00Z' };
const tenant = { id: '1614ba27-eb23-4281-8e77-27a2d3e87b45', name: 'LT GB construction', role: 'owner' };
const b64 = (o) => Buffer.from(JSON.stringify(o)).toString('base64url');
const session = () => {
  const exp = Math.floor(Date.now() / 1000) + 86400;
  const head = `${b64({ alg: 'HS256', typ: 'JWT' })}.${b64({ sub: user.id, email: user.email, role: 'authenticated', aud: 'authenticated', aal: 'aal2', exp })}`;
  return { access_token: `${head}.${createHmac('sha256', env.AUTH_JWT_SECRET).update(head).digest('base64url')}`, refresh_token: 'none', token_type: 'bearer', expires_in: 86400, expires_at: exp, user };
};
const open = { 'access-control-allow-origin': '*', 'access-control-allow-headers': '*, authorization, apikey, x-client-info, x-upsert, content-type, cache-control', 'access-control-allow-methods': '*' };
const json = (res, code, body) => { res.writeHead(code, { 'content-type': 'application/json', ...open }); res.end(JSON.stringify(body)); };

http.createServer((req, res) => {
  if (req.url === '/dev-session') return json(res, 200, session());
  if (req.url.startsWith('/api/me')) return json(res, 200, { user, tenant, tenants: [tenant] });
  if (req.url === '/auth/v1/user') return req.method === 'OPTIONS' ? json(res, 200, {}) : json(res, 200, user);
  const storage = req.url.startsWith('/storage/v1');
  if (storage && req.method === 'OPTIONS') return json(res, 200, {});
  if (!storage && !/^\/(rest|auth)\/v1/.test(req.url)) return json(res, 404, { error: 'Not found' });
  const up = http.request({ host: '127.0.0.1', port: storage ? 56401 : 56321, path: storage ? req.url.slice(11) : req.url, method: req.method, headers: req.headers },
    (r) => { res.writeHead(r.statusCode, { ...r.headers, ...(storage ? open : {}) }); r.pipe(res); });
  up.on('error', () => res.destroy());
  req.pipe(up);
}).listen(56400, '127.0.0.1');

const wake = randomBytes(24).toString('hex');
const frontend = join(dirname(fileURLToPath(import.meta.url)), '../../frontend');
const next = spawn(process.execPath, [join(frontend, '../node_modules/next/dist/bin/next'), 'dev', '-p', String(PORT)], { cwd: frontend, stdio: 'inherit', env: { ...process.env,
  NEXT_PUBLIC_API_BASE_URL: 'http://127.0.0.1:56400', NEXT_PUBLIC_SUPABASE_URL: 'http://127.0.0.1:56400', NEXT_PUBLIC_SUPABASE_ANON_KEY: env.ANON_KEY,
  EINVOICE_SERVER_KEY: wake, SERVER_KEY_BACKUPS: 'local-test-only-backups-key-0000000000', BACKUPS_ALLOW_PRIVATE_HOSTS: '1' } });
const timer = setInterval(() => fetch(`http://localhost:${PORT}/api/backups/run`, { method: 'POST', headers: { 'x-einvoice-key': wake } }).catch(() => undefined), 5000);
next.on('exit', (code) => { clearInterval(timer); process.exit(code ?? 0); });
for (const signal of ['SIGINT', 'SIGTERM']) process.on(signal, () => next.kill());
