// Runs the app against the LOCAL test database so Words and language can be used by hand. Never points at anything live.
//   STORAGE_ENV=<file with ANON_KEY and AUTH_JWT_SECRET> node scripts/words-test/ui.mjs      then open http://localhost:3195
// Stands in for the gateway (/api/me) and signs in as the test company's owner: open /dev-session on port 56430 for a session.
import { spawn } from 'node:child_process';
import { createHmac } from 'node:crypto';
import { readFileSync } from 'node:fs';
import http from 'node:http';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';

const PORT = 3195;
const PROXY = 56430;
const env = Object.fromEntries(
  readFileSync(process.env.STORAGE_ENV, 'utf8')
    .split('\n')
    .filter(Boolean)
    .map((l) => [l.slice(0, l.indexOf('=')), l.slice(l.indexOf('=') + 1).trim()]),
);
const user = {
  id: 'b6488aec-a98f-4b6a-99be-bb4b0e5a2e3f',
  email: 'owner@localtest.invalid',
  aud: 'authenticated',
  role: 'authenticated',
  app_metadata: {},
  user_metadata: {},
  created_at: '2026-01-01T00:00:00Z',
};
const tenant = { id: '1614ba27-eb23-4281-8e77-27a2d3e87b45', name: 'LT GB construction', role: 'owner' };
const b64 = (o) => Buffer.from(JSON.stringify(o)).toString('base64url');
const session = () => {
  const exp = Math.floor(Date.now() / 1000) + 86400;
  const head = `${b64({ alg: 'HS256', typ: 'JWT' })}.${b64({ sub: user.id, email: user.email, role: 'authenticated', aud: 'authenticated', aal: 'aal2', exp })}`;
  return {
    access_token: `${head}.${createHmac('sha256', env.AUTH_JWT_SECRET).update(head).digest('base64url')}`,
    refresh_token: 'none',
    token_type: 'bearer',
    expires_in: 86400,
    expires_at: exp,
    user,
  };
};
const open = {
  'access-control-allow-origin': '*',
  'access-control-allow-headers':
    '*, authorization, apikey, x-client-info, content-type, content-profile, accept-profile, x-erpjoy-device',
  'access-control-allow-methods': '*',
};
const json = (res, code, body) => {
  res.writeHead(code, { 'content-type': 'application/json', ...open });
  res.end(JSON.stringify(body));
};

http
  .createServer((req, res) => {
    if (req.url === '/dev-session') return json(res, 200, session());
    if (req.url.startsWith('/api/me')) return json(res, 200, { user, tenant, tenants: [tenant] });
    if (req.url === '/auth/v1/user') return json(res, 200, req.method === 'OPTIONS' ? {} : user);
    if (!/^\/(rest|auth)\/v1/.test(req.url)) return json(res, 404, { error: 'Not found' });
    const up = http.request(
      { host: '127.0.0.1', port: 56321, path: req.url, method: req.method, headers: req.headers },
      (r) => {
        res.writeHead(r.statusCode, r.headers);
        r.pipe(res);
      },
    );
    up.on('error', () => res.destroy());
    req.pipe(up);
  })
  .listen(PROXY, '127.0.0.1');

const frontend = join(dirname(fileURLToPath(import.meta.url)), '../../frontend');
const next = spawn(
  process.execPath,
  [join(frontend, '../node_modules/next/dist/bin/next'), 'dev', '-p', String(PORT)],
  {
    cwd: frontend,
    stdio: 'inherit',
    env: {
      ...process.env,
      NEXT_PUBLIC_API_BASE_URL: `http://127.0.0.1:${PROXY}`,
      NEXT_PUBLIC_SUPABASE_URL: `http://127.0.0.1:${PROXY}`,
      NEXT_PUBLIC_SUPABASE_ANON_KEY: env.ANON_KEY,
    },
  },
);
next.on('exit', (code) => process.exit(code ?? 0));
for (const signal of ['SIGINT', 'SIGTERM']) process.on(signal, () => next.kill());
