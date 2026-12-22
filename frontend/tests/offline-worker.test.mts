import { test } from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import vm from 'node:vm';
import { wantsOfflineCache } from '../lib/offlineCache.ts';

const ORIGIN = 'https://app.erpjoy.com';
const code = readFileSync(new URL('../public/sw.js', import.meta.url), 'utf8');

function start() {
  const stores = new Map<string, Map<string, any>>();
  const key = (r: any) => new URL(typeof r === 'string' ? r : r.url, ORIGIN).href;
  const open = async (name: string) => {
    if (!stores.has(name)) stores.set(name, new Map());
    const m = stores.get(name)!;
    return {
      match: async (r: any) => m.get(key(r))?.clone(),
      put: async (r: any, v: any) => {
        m.set(key(r), v);
      },
      keys: async () => [...m.keys()],
      delete: async (k: any) => m.delete(key(k)),
      addAll: async () => {},
    };
  };
  const net = { online: true, headers: {} as Record<string, string> };
  const on: Record<string, (e: any) => void> = {};
  const self: any = {
    location: { origin: ORIGIN },
    addEventListener: (n: string, f: any) => {
      on[n] = f;
    },
    skipWaiting() {},
    clients: { claim() {}, matchAll: async () => [] },
    registration: {},
  };
  const caches = {
    open,
    keys: async () => [...stores.keys()],
    delete: async (n: string) => stores.delete(n),
    match: async () => new Response('offline page'),
  };
  const fetch = async (r: any) => {
    if (!net.online) throw new TypeError('offline');
    const res = new Response(`live ${key(r)}`, { headers: net.headers });
    Object.defineProperty(res, 'type', { value: 'basic' });
    return res;
  };
  vm.runInNewContext(code, { self, caches, fetch, URL, Response, Promise, Array, Set, console });
  // What the page gets, or null when the worker leaves the request to the browser
  const get = async (path: string, mode = 'navigate') => {
    let answer: Promise<Response> | null = null;
    on.fetch({
      request: { method: 'GET', url: ORIGIN + path, mode },
      respondWith: (p: any) => {
        answer = p;
      },
    });
    return answer ? (await (answer as Promise<Response>)).text() : null;
  };
  const settle = () => new Promise((r) => setTimeout(r, 5));
  const saved = (kind: string) =>
    [...stores].filter(([n]) => n.startsWith(`getly-${kind}-`)).flatMap(([, m]) => [...m.keys()]);
  return { get, net, saved, settle, on };
}

test('switched on for the live app only', () => {
  assert.equal(wantsOfflineCache('app.erpjoy.com', '/dashboard/today'), true);
  assert.equal(wantsOfflineCache('app.erpjoy.com', '/login'), true);
  for (const [host, path] of [
    ['app.erpjoy.com', '/pay/x'],
    ['app.erpjoy.com', '/shop/a'],
    ['app.erpjoy.com', '/dashboards'],
    ['erpjoy.com', '/dashboard'],
    ['shop.brand.com', '/dashboard'],
    ['localhost', '/dashboard'],
    ['app.erpjoy.com.evil.com', '/login'],
  ])
    assert.equal(wantsOfflineCache(host, path), false, host + path);
});

test('an app page opens from its saved copy with no signal, without its query string', async () => {
  const w = start();
  await w.get('/dashboard/today?token=abc');
  await w.settle();
  assert.deepEqual(w.saved('pages'), [`${ORIGIN}/dashboard/today`]);
  w.net.online = false;
  assert.match((await w.get('/dashboard/today'))!, /^live/);
  assert.match((await w.get('/saas/today'))!, /^live/);
  assert.equal(await w.get('/dashboard/never-opened'), 'offline page');
});

test('a page is always fetched fresh while there is a signal', async () => {
  const w = start();
  await w.get('/dashboard/today');
  assert.equal(await w.get('/dashboard/today?again=1'), `live ${ORIGIN}/dashboard/today?again=1`);
});

test('public pages and API calls are left alone', async () => {
  const w = start();
  for (const path of ['/pay/secret', '/sign/secret', '/portal/secret', '/shop/a', '/api/v1/contacts'])
    assert.equal(await w.get(path), null, path);
  assert.deepEqual(w.saved('pages'), []);
});

test('a page marked no-store is shown but not saved', async () => {
  const w = start();
  w.net.headers = { 'Cache-Control': 'private, no-store' };
  assert.match((await w.get('/dashboard/security/login-rules'))!, /^live/);
  await w.settle();
  assert.deepEqual(w.saved('pages'), []);
});

test('old build files are dropped after 600', async () => {
  const w = start();
  for (let i = 0; i < 605; i++) await w.get(`/_next/static/${i}.js`, 'cors');
  await w.settle();
  const kept = w.saved('static');
  assert.equal(kept.length, 600);
  assert.ok(kept.includes(`${ORIGIN}/_next/static/604.js`) && !kept.includes(`${ORIGIN}/_next/static/0.js`));
});
