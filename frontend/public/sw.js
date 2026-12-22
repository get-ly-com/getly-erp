/* ErpJoy service worker, written by hand.
   - Next's build files (/_next/static/*) and the app shell are served from the cache first.
   - The app's own pages (/dashboard, /login) go to the network first and fall back to the last copy, then to the
     offline page. Public pages are left alone: payment, signing and portal links carry private codes.
   - API calls, Next data requests and anything on another site are never touched or cached.
   - Push notifications (approvals and alerts) are shown here, and a tap opens the right page.
   - When the connection comes back, open pages are told to send their offline updates: on the
     browser's background sync, and also the first time a request gets through after one failed.
   - Pages can ask for other pages to be kept ahead of time ("getly-warm"), so a field technician's
     screens open with no signal even if they were never visited on this phone. */
const VERSION = 'v5';
const SHELL_CACHE = `getly-shell-${VERSION}`;
const STATIC_CACHE = `getly-static-${VERSION}`;
const PAGE_CACHE = `getly-pages-${VERSION}`;
const KEEP = [SHELL_CACHE, STATIC_CACHE, PAGE_CACHE];
const MAX_PAGES = 40;
const MAX_STATIC = 600; // each release brings new build files, so the oldest are dropped

const SHELL = [
  '/offline.html',
  '/manifest.webmanifest',
  '/icons/icon-192.png',
  '/icons/icon-512.png',
  '/icons/icon-maskable-512.png',
  '/icons/apple-touch-icon.png'
];

self.addEventListener('install', (event) => {
  event.waitUntil(
    caches.open(SHELL_CACHE)
      .then((cache) => cache.addAll(SHELL))
      .then(() => self.skipWaiting())
  );
});

self.addEventListener('activate', (event) => {
  event.waitUntil(
    caches.keys()
      .then((names) => Promise.all(names.filter((name) => name.startsWith('getly-') && !KEEP.includes(name)).map((name) => caches.delete(name))))
      .then(() => self.clients.claim())
  );
});

// Only plain, complete, same-site answers are worth keeping
const cacheable = (response) => response && response.ok && response.type === 'basic' && response.status === 200
  && !/no-store/i.test(response.headers.get('Cache-Control') || '');

// /saas is where the app used to live
const isAppPage = (url) => /^\/(dashboard|saas|login)(\/|$)/.test(url.pathname);

const neverCache = (url) =>
  url.pathname.startsWith('/api/') ||
  url.pathname.startsWith('/_next/data/') ||
  url.pathname.startsWith('/_next/image') ||
  url.pathname.startsWith('/_next/webpack-hmr') ||
  url.pathname === '/sw.js';

async function cacheFirst(request, cacheName) {
  const cache = await caches.open(cacheName);
  const hit = await cache.match(request);
  if (hit) return hit;
  const response = await fetch(request);
  if (cacheable(response)) {
    const copy = response.clone();
    cache.put(request, copy).then(() => trim(cache, MAX_STATIC)).catch(() => {});
  }
  return response;
}

async function trim(cache, max) {
  const keys = await cache.keys();
  for (let i = 0; i < keys.length - max; i++) await cache.delete(keys[i]);
}

// Remembers a failed request, so the next one that gets through can tell pages the signal is back
let lastFailed = false;
const tellPages = () =>
  self.clients.matchAll({ type: 'window', includeUncontrolled: true })
    .then((list) => list.forEach((client) => client.postMessage({ type: 'getly-sync' })));
const noteSuccess = () => {
  if (lastFailed) {
    lastFailed = false;
    tellPages();
  }
};

// The app moved from /saas to /dashboard (see redirects in next.config.js)
const movedPath = (pathname) => {
  if (pathname === '/saas' || pathname === '/saas/') return '/dashboard/today';
  if (pathname.startsWith('/saas/')) return '/dashboard/' + pathname.slice(6);
  return null;
};

async function networkFirstPage(request) {
  const cache = await caches.open(PAGE_CACHE);
  try {
    const response = await fetch(request);
    noteSuccess();
    if (cacheable(response)) {
      // Query strings are dropped so each page is kept once
      const url = new URL(request.url);
      await cache.put(url.origin + url.pathname, response.clone());
      trim(cache, MAX_PAGES);
    }
    return response;
  } catch (err) {
    lastFailed = true;
    const url = new URL(request.url);
    const copy = await cache.match(url.origin + url.pathname);
    if (copy) return copy;
    // An old /saas/... address (a bookmark, an emailed link, an older phone app) is a redirect to
    // /dashboard/..., which needs the network, so open the saved copy of the page it points to
    const moved = movedPath(url.pathname);
    if (moved) {
      const movedCopy = await cache.match(url.origin + moved);
      if (movedCopy) return movedCopy;
    }
    const offline = await caches.match('/offline.html');
    return offline || new Response('You are offline.', { status: 503, headers: { 'Content-Type': 'text/plain; charset=utf-8' } });
  }
}

self.addEventListener('fetch', (event) => {
  const { request } = event;
  if (request.method !== 'GET') return;

  const url = new URL(request.url);
  if (url.origin !== self.location.origin) return; // other sites, including the API, go straight to the network
  if (neverCache(url)) return;

  if (request.mode === 'navigate') {
    if (!isAppPage(url)) return;
    event.respondWith(networkFirstPage(request));
    return;
  }
  if (url.pathname.startsWith('/_next/static/')) {
    event.respondWith(cacheFirst(request, STATIC_CACHE));
    return;
  }
  if (SHELL.includes(url.pathname)) {
    event.respondWith(cacheFirst(request, SHELL_CACHE));
  }
});

// Web Push: the payload is { title, body, link, tag } from /api/push/dispatch
self.addEventListener('push', (event) => {
  let data = {};
  try {
    data = event.data ? event.data.json() : {};
  } catch (err) {
    data = { body: event.data ? event.data.text() : '' };
  }
  const title = data.title || 'ErpJoy';
  event.waitUntil(self.registration.showNotification(title, {
    body: data.body || '',
    icon: '/icons/icon-192.png',
    badge: '/icons/icon-192.png',
    tag: data.tag || undefined,
    data: { link: typeof data.link === 'string' ? data.link : '/dashboard/today' }
  }));
});

self.addEventListener('notificationclick', (event) => {
  event.notification.close();
  let target = new URL('/dashboard/today', self.location.origin);
  try {
    const link = new URL((event.notification.data && event.notification.data.link) || '/dashboard/today', self.location.origin);
    // Only ever open a page of this app
    if (link.origin === self.location.origin) target = link;
  } catch (err) {
    // Keep the default
  }
  event.waitUntil(
    self.clients.matchAll({ type: 'window', includeUncontrolled: true }).then((list) => {
      for (const client of list) {
        if (client.url.startsWith(self.location.origin) && 'focus' in client) {
          return client.focus().then((focused) => (focused && 'navigate' in focused ? focused.navigate(target.href) : focused));
        }
      }
      return self.clients.openWindow(target.href);
    })
  );
});

// A page asks for some pages to be kept now (same site only, at most 20)
self.addEventListener('message', (event) => {
  const data = event.data || {};
  if (data.type !== 'getly-warm' || !Array.isArray(data.urls)) return;
  event.waitUntil((async () => {
    const cache = await caches.open(PAGE_CACHE);
    for (const raw of data.urls.slice(0, 20)) {
      try {
        const url = new URL(raw, self.location.origin);
        if (url.origin !== self.location.origin || neverCache(url) || !isAppPage(url)) continue;
        const response = await fetch(url.origin + url.pathname, { credentials: 'same-origin' });
        if (!cacheable(response)) continue;
        await cache.put(url.origin + url.pathname, response.clone());
        // The page's own scripts and styles, so it can start with no signal
        const html = await response.text();
        const assets = Array.from(new Set(html.match(/\/_next\/static\/[^"'\s)]+/g) || [])).slice(0, 60);
        const statics = await caches.open(STATIC_CACHE);
        for (const asset of assets) {
          if (await statics.match(asset)) continue;
          const file = await fetch(asset).catch(() => null);
          if (cacheable(file)) await statics.put(asset, file);
        }
      } catch (err) {
        // Offline right now: it will be kept on the next visit
      }
    }
    trim(cache, MAX_PAGES);
  })());
});

// Background sync: the browser says the connection is back, so pages send what is waiting
self.addEventListener('sync', (event) => {
  if (event.tag !== 'getly-offline') return;
  event.waitUntil(
    self.clients.matchAll({ type: 'window', includeUncontrolled: true })
      .then((list) => list.forEach((client) => client.postMessage({ type: 'getly-sync' })))
  );
});
