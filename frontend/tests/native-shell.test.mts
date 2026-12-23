// node --import ./tests/_alias.mjs tests/native-shell.test.mts  (Node 22.6+ strips the types)
// lib/native.ts: link mapping, the browser fallbacks, and the phone-app path against a fake
// Capacitor bridge shaped like the one the Android / iOS shell injects (nativePromise,
// nativeCallback, PluginHeaders).
import assert from 'node:assert/strict';

const tests: [string, () => unknown][] = [];
const test = (name: string, fn: () => unknown) => tests.push([name, fn]);

// --- A tiny browser ---------------------------------------------------------------------------
const listeners: Record<string, ((e: any) => void)[]> = {};
const clicked: { href: string; download: string }[] = [];
const g = globalThis as any;
g.window = g;
g.atob = (s: string) => Buffer.from(s, 'base64').toString('binary');
g.btoa = (s: string) => Buffer.from(s, 'binary').toString('base64');
g.addEventListener = (t: string, fn: any) => (listeners[t] ||= []).push(fn);
g.removeEventListener = (t: string, fn: any) => (listeners[t] = (listeners[t] || []).filter((f) => f !== fn));
let online = true;
let copied = '';
Object.defineProperty(g, 'navigator', { configurable: true, value: { get onLine() { return online; }, clipboard: { writeText: async (t: string) => { copied = t; } } } });
g.document = {
  body: { appendChild() {} },
  addEventListener: g.addEventListener,
  removeEventListener: g.removeEventListener,
  createElement: (tag: string) => {
    const el: any = { tag, style: {}, attrs: {}, setAttribute(k: string, v: string) { el.attrs[k] = v; }, remove() {}, addEventListener(t: string, fn: any) { el['on' + t] = fn; } };
    el.click = () => { if (tag === 'a') clicked.push({ href: el.href, download: el.download }); else el.oncancel?.(); };
    return el;
  }
};
g.URL.createObjectURL = () => 'blob:test';
g.URL.revokeObjectURL = () => undefined;
g.location = { origin: 'https://app.erpjoy.com', assign() {} };

const native = await import('../lib/native.ts');

// --- Links ------------------------------------------------------------------------------------
test('getly:// and https links become page paths; others are refused', () => {
  assert.equal(native.linkToPath('getly://dashboard/sales/invoices?id=5'), '/dashboard/sales/invoices?id=5');
  assert.equal(native.linkToPath('getly:///dashboard/today'), '/dashboard/today');
  // Old /saas addresses open the /dashboard page directly (works offline, no redirect needed)
  assert.equal(native.linkToPath('getly://saas/sales/invoices?id=5'), '/dashboard/sales/invoices?id=5');
  assert.equal(native.linkToPath('getly:///saas/today'), '/dashboard/today');
  assert.equal(native.linkToPath('https://app.erpjoy.com/saas'), '/dashboard/today');
  assert.equal(native.linkToPath('https://app.erpjoy.com/saasy/x'), '/saasy/x');
  assert.equal(native.linkToPath('https://app.erpjoy.com/portal/abc#top'), '/portal/abc#top');
  assert.equal(native.linkToPath('https://app.erpjoy.com/dashboard/hr/scan#t=abc'), '/dashboard/hr/scan#t=abc');
  // A notification from before the move from get-ly.com still opens the same page
  assert.equal(native.linkToPath('https://api.get-ly.com/portal/abc#top'), '/portal/abc#top');
  assert.equal(native.linkToPath('https://get-ly.com/pricing'), '/pricing');
  assert.equal(native.linkToPath('https://evil.example/saas/today'), null);
  assert.equal(native.linkToPath('http://app.erpjoy.com/saas/today'), null);
  assert.equal(native.linkToPath('https://app.erpjoy.com.evil.example/dashboard/today'), null);
  assert.equal(native.linkToPath('javascript:alert(1)'), null);
  assert.equal(native.linkToPath('not a url'), null);
});

// --- Browser fallback (no shell) --------------------------------------------------------------
test('browser: not the phone app, platform is web', () => {
  assert.equal(native.isNativeApp(), false);
  assert.equal(native.nativePlatform(), 'web');
});

test('browser: network status follows navigator.onLine and the online/offline events', async () => {
  online = false;
  assert.deepEqual(await native.networkStatus(), { connected: false, type: 'none' });
  online = true;
  assert.deepEqual(await native.networkStatus(), { connected: true, type: 'unknown' });
  const seen: boolean[] = [];
  const stop = native.onNetworkChange((s) => seen.push(s.connected));
  listeners.offline.forEach((f) => f({}));
  listeners.online.forEach((f) => f({}));
  stop();
  assert.deepEqual(seen, [false, true]);
  assert.equal((listeners.online || []).length, 0);
});

test('browser: saveFile downloads through a link', async () => {
  await native.saveFile(new Blob(['%PDF-1.4']), 'Invoice INV/001.pdf');
  assert.deepEqual(clicked.pop(), { href: 'blob:test', download: 'Invoice INV-001.pdf' });
});

test('browser: shareLink copies when there is no share sheet', async () => {
  assert.equal(await native.shareLink('https://app.erpjoy.com/pay/x'), 'copied');
  assert.equal(copied, 'https://app.erpjoy.com/pay/x');
});

test('browser: takePhoto opens a file picker that asks for the camera, null when closed', async () => {
  assert.equal(await native.takePhoto('camera'), null);
});

test('browser: no native push, no shell start', async () => {
  assert.equal(await native.enableNativePush(), null);
  native.startNativeShell(() => assert.fail('should not navigate'));
});

// --- Phone app (fake bridge) ------------------------------------------------------------------
const calls: string[] = [];
const events = new Map<string, (data: any) => void>();
const files = new Map<string, string>();
let nextId = 1;
const answers: Record<string, (o: any) => any> = {
  'Camera.takePhoto': () => ({ uri: 'file:///cache/shot.jpg', type: 0 }),
  'Filesystem.readFile': (o) => ({ data: files.get(o.path) ?? Buffer.from('JPEGDATA').toString('base64') }),
  'Filesystem.writeFile': (o) => { files.set(o.path, o.data); return { uri: `file:///cache/${o.path}` }; },
  'Share.share': () => ({}),
  'Network.getStatus': () => ({ connected: true, connectionType: 'cellular' }),
  'PushNotifications.checkPermissions': () => ({ receive: 'prompt' }),
  'PushNotifications.requestPermissions': () => ({ receive: 'granted' }),
  'PushNotifications.register': () => { setTimeout(() => events.get('PushNotifications.registration')?.({ value: 'fcm-token-123' }), 5); },
  'App.getLaunchUrl': () => ({ url: 'getly://saas/field/my-jobs' })
};
const fakeBridge = {
  isNativePlatform: () => true,
  getPlatform: () => 'android',
  PluginHeaders: ['App', 'Camera', 'Filesystem', 'Share', 'Network', 'PushNotifications'].map((name) => ({ name, methods: [] })),
  nativePromise: async (plugin: string, method: string, options: any) => {
    calls.push(`${plugin}.${method}`);
    const answer = answers[`${plugin}.${method}`];
    if (!answer) throw new Error(`unexpected ${plugin}.${method}`);
    return answer(options);
  },
  nativeCallback: (plugin: string, method: string, options: any, cb: (d: any) => void) => {
    calls.push(`${plugin}.${method}:${options?.eventName}`);
    if (method === 'addListener') events.set(`${plugin}.${options.eventName}`, cb);
    if (method === 'removeListener') events.delete(`${plugin}.${options.eventName}`);
    return String(nextId++);
  }
};

test('app: detected as the phone app on android', () => {
  g.Capacitor = fakeBridge;
  assert.equal(native.isNativeApp(), true);
  assert.equal(native.nativePlatform(), 'android');
});

test('app: takePhoto uses the native camera and returns a JPEG file', async () => {
  const file = await native.takePhoto('camera');
  assert.ok(file);
  assert.equal(file.type, 'image/jpeg');
  assert.equal(Buffer.from(await file.arrayBuffer()).toString(), 'JPEGDATA');
  assert.ok(calls.includes('Camera.takePhoto') && calls.includes('Filesystem.readFile'));
});

test('app: saveFile writes to the cache and opens the share sheet', async () => {
  calls.length = 0;
  await native.saveFile(new Blob(['payment file']), 'wps.sif');
  assert.deepEqual(calls, ['Filesystem.writeFile', 'Share.share']);
  assert.equal(Buffer.from(files.get('downloads/wps.sif')!, 'base64').toString(), 'payment file');
});

test('app: network status comes from the phone', async () => {
  assert.deepEqual(await native.networkStatus(), { connected: true, type: 'cellular' });
});

test('app: enableNativePush asks, registers and returns the token', async () => {
  assert.deepEqual(await native.enableNativePush(), { platform: 'android', token: 'fcm-token-123' });
  assert.equal(events.has('PushNotifications.registration'), false, 'listeners removed after');
});

test('app: shell opens launch links, tapped links and notification taps', async () => {
  const went: string[] = [];
  const stop = native.startNativeShell((p) => went.push(p));
  await new Promise((r) => setTimeout(r, 5));
  events.get('App.appUrlOpen')!({ url: 'https://app.erpjoy.com/saas/today' });
  events.get('App.appUrlOpen')!({ url: 'https://evil.example/x' });
  events.get('PushNotifications.pushNotificationActionPerformed')!({ notification: { data: { link: '/saas/approvals' } } });
  assert.deepEqual(went, ['/dashboard/field/my-jobs', '/dashboard/today', '/dashboard/approvals']);
  stop();
  assert.equal(events.has('App.appUrlOpen'), false);
});

let failed = 0;
for (const [name, fn] of tests) {
  try {
    await fn();
    console.log('ok -', name);
  } catch (err) {
    failed++;
    console.error('FAIL -', name, '\n', err);
  }
}
console.log(`${tests.length - failed}/${tests.length} passed`);
if (failed) process.exitCode = 1;
