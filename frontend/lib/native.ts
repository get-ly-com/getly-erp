// The ErpJoy phone app (Android / iOS, built from mobile/) loads this same website inside a native
// shell. When the page runs there, these helpers use the phone's own camera, share sheet, network
// status, notifications and links. Anywhere else they fall back to what the browser can do, so
// pages can call them without checking where they run.
//
// No Capacitor package is bundled into the website: the shell injects window.Capacitor with a
// small bridge (nativePromise / nativeCallback) and a list of its plugins (PluginHeaders).

type Bridge = {
  isNativePlatform?: () => boolean;
  getPlatform?: () => string;
  PluginHeaders?: { name: string }[];
  nativePromise?: (plugin: string, method: string, options?: unknown) => Promise<any>;
  nativeCallback?: (plugin: string, method: string, options: unknown, callback: (data: any, err?: any) => void) => string;
};

const bridge = (): Bridge | null => {
  if (typeof window === 'undefined') return null;
  const cap = (window as any).Capacitor as Bridge | undefined;
  return cap && typeof cap.nativePromise === 'function' && cap.isNativePlatform?.() ? cap : null;
};

/** True inside the ErpJoy phone app, false in any browser (including the installed web app). */
export const isNativeApp = () => !!bridge();

export const nativePlatform = (): 'android' | 'ios' | 'web' => {
  const p = bridge()?.getPlatform?.();
  return p === 'android' || p === 'ios' ? p : 'web';
};

const hasPlugin = (name: string) => !!bridge()?.PluginHeaders?.some((h) => h.name === name);

const call = <T = any>(plugin: string, method: string, options: Record<string, unknown> = {}): Promise<T> => {
  const cap = bridge();
  if (!cap || !hasPlugin(plugin)) return Promise.reject(new Error(`${plugin} is not available on this device`));
  return cap.nativePromise!(plugin, method, options);
};

/** Listen to a native event; returns a function that stops listening. */
function listen(plugin: string, eventName: string, fn: (data: any) => void): () => void {
  const cap = bridge();
  if (!cap || !hasPlugin(plugin) || typeof cap.nativeCallback !== 'function') return () => undefined;
  const callbackId = cap.nativeCallback(plugin, 'addListener', { eventName }, (data) => fn(data));
  return () => {
    try {
      cap.nativeCallback!(plugin, 'removeListener', { eventName, callbackId }, () => undefined);
    } catch {
      // The page is going away anyway
    }
  };
}

const base64ToBlob = (b64: string, type: string) => {
  const raw = window.atob(b64.replace(/^data:[^,]*,/, ''));
  const bytes = new Uint8Array(raw.length);
  for (let i = 0; i < raw.length; i++) bytes[i] = raw.charCodeAt(i);
  return new Blob([bytes], { type });
};

const blobToBase64 = async (blob: Blob) => {
  const bytes = new Uint8Array(await blob.arrayBuffer());
  let raw = '';
  // In slices, so a large PDF doesn't overflow the call stack
  for (let i = 0; i < bytes.length; i += 0x8000) raw += String.fromCharCode.apply(null, Array.from(bytes.subarray(i, i + 0x8000)));
  return window.btoa(raw);
};

const safeName = (name: string) => (name || 'file').replace(/[\\/:*?"<>|]+/g, '-').slice(0, 120);

// ---------------------------------------------------------------------------------------------
// Camera and photos: receipts, bills, job photos

export type PhotoSource = 'camera' | 'library';

/** Browser fallback: a hidden file picker; `capture` asks phones to open the camera directly. */
function pickWithInput(source: PhotoSource): Promise<File | null> {
  return new Promise((resolve) => {
    const input = document.createElement('input');
    input.type = 'file';
    input.accept = 'image/*';
    if (source === 'camera') input.setAttribute('capture', 'environment');
    input.style.display = 'none';
    let settled = false;
    const done = (file: File | null) => {
      if (settled) return;
      settled = true;
      input.remove();
      resolve(file);
    };
    input.addEventListener('change', () => done(input.files?.[0] || null));
    // Browsers that support it say when the picker was closed without a choice
    input.addEventListener('cancel', () => done(null));
    document.body.appendChild(input);
    input.click();
  });
}

/**
 * Take a photo or pick one from the phone. Resolves to an image File ready to upload, or null if
 * the person closed the camera without choosing. Photos are reduced to about 1600 px, plenty for
 * reading a receipt and much lighter on a weak signal.
 */
export async function takePhoto(source: PhotoSource = 'camera'): Promise<File | null> {
  if (!hasPlugin('Camera') || !hasPlugin('Filesystem')) return pickWithInput(source);
  try {
    const shot =
      source === 'camera'
        ? await call('Camera', 'takePhoto', { quality: 70, targetWidth: 1600, targetHeight: 1600, correctOrientation: true })
        : (await call('Camera', 'chooseFromGallery', { allowMultipleSelection: false, limit: 1, quality: 70, targetWidth: 1600, targetHeight: 1600 }))?.results?.[0];
    if (!shot?.uri) return null;
    const read = await call<{ data: string }>('Filesystem', 'readFile', { path: shot.uri });
    const type = /\.png$/i.test(shot.uri) ? 'image/png' : 'image/jpeg';
    const ext = type === 'image/png' ? 'png' : 'jpg';
    return new File([base64ToBlob(read.data, type)], `photo-${Date.now()}.${ext}`, { type });
  } catch (err: any) {
    // Closing the camera is not an error to show
    if (/cancel/i.test(String(err?.message || err))) return null;
    throw new Error('The camera could not be opened. Check that ErpJoy is allowed to use the camera in your phone settings.');
  }
}

// ---------------------------------------------------------------------------------------------
// Files: PDFs, payment files, exports

/**
 * Save a file the page made (a PDF, a bank payment file, a CSV). In the phone app the file is
 * written to the app's cache and the share sheet opens, so it can go to Files, WhatsApp, email or
 * a printer. In a browser it downloads as usual.
 */
export async function saveFile(blob: Blob, filename: string): Promise<void> {
  const name = safeName(filename);
  if (hasPlugin('Filesystem') && hasPlugin('Share')) {
    const data = await blobToBase64(blob);
    const written = await call<{ uri: string }>('Filesystem', 'writeFile', { path: `downloads/${name}`, data, directory: 'CACHE', recursive: true });
    try {
      await call('Share', 'share', { title: name, files: [written.uri], dialogTitle: 'Save or send this file' });
    } catch (err: any) {
      if (!/cancel/i.test(String(err?.message || err))) throw new Error('The file was made but could not be opened for sharing.');
    }
    return;
  }
  const url = URL.createObjectURL(blob);
  const a = document.createElement('a');
  a.href = url;
  a.download = name;
  a.rel = 'noopener';
  document.body.appendChild(a);
  a.click();
  a.remove();
  setTimeout(() => URL.revokeObjectURL(url), 30_000);
}

/** Share a link (an invoice link, a payment link) with the phone's share sheet or the browser's. */
export async function shareLink(url: string, title = 'ErpJoy', text?: string): Promise<'shared' | 'copied' | 'cancelled'> {
  try {
    if (hasPlugin('Share')) {
      await call('Share', 'share', { title, text, url, dialogTitle: 'Send this link' });
      return 'shared';
    }
    if (typeof navigator !== 'undefined' && (navigator as any).share) {
      await (navigator as any).share({ title, text, url });
      return 'shared';
    }
  } catch (err: any) {
    if (/cancel|abort/i.test(String(err?.name || err?.message || err))) return 'cancelled';
  }
  await navigator.clipboard?.writeText(url);
  return 'copied';
}

// ---------------------------------------------------------------------------------------------
// Network status

export type NetworkStatus = { connected: boolean; type: 'wifi' | 'cellular' | 'none' | 'unknown' };

export async function networkStatus(): Promise<NetworkStatus> {
  if (hasPlugin('Network')) {
    try {
      const s = await call('Network', 'getStatus');
      return { connected: !!s.connected, type: s.connectionType || 'unknown' };
    } catch {
      // Fall through to the browser's answer
    }
  }
  const online = typeof navigator === 'undefined' ? true : navigator.onLine;
  return { connected: online, type: online ? 'unknown' : 'none' };
}

/** Called whenever the connection drops or comes back. Returns a function that stops watching. */
export function onNetworkChange(fn: (status: NetworkStatus) => void): () => void {
  if (typeof window === 'undefined') return () => undefined;
  if (hasPlugin('Network')) {
    return listen('Network', 'networkStatusChange', (s) => fn({ connected: !!s?.connected, type: s?.connectionType || 'unknown' }));
  }
  const up = () => fn({ connected: true, type: 'unknown' });
  const down = () => fn({ connected: false, type: 'none' });
  window.addEventListener('online', up);
  window.addEventListener('offline', down);
  return () => {
    window.removeEventListener('online', up);
    window.removeEventListener('offline', down);
  };
}

// ---------------------------------------------------------------------------------------------
// Notifications

export type NativePushToken = { platform: 'android' | 'ios'; token: string };

/**
 * Phone app only: ask to show notifications and get this phone's push token (Firebase on Android,
 * Apple on iOS). Web Push (lib/push.ts) does not run inside the app's web view, so the server has
 * to send to this token instead. Resolves to null in a browser or when the person says no.
 * Android needs the founder's Firebase file in the app first (see mobile/README.md).
 */
export async function enableNativePush(): Promise<NativePushToken | null> {
  if (!hasPlugin('PushNotifications')) return null;
  let perm = await call('PushNotifications', 'checkPermissions');
  if (perm?.receive === 'prompt' || perm?.receive === 'prompt-with-rationale') perm = await call('PushNotifications', 'requestPermissions');
  if (perm?.receive !== 'granted') throw new Error('Notifications are switched off for ErpJoy. Turn them on in your phone settings, then try again.');
  const platform = nativePlatform() as 'android' | 'ios';
  return new Promise<NativePushToken>((resolve, reject) => {
    let stopOk: () => void = () => undefined;
    let stopErr: () => void = () => undefined;
    const timer = setTimeout(() => finish(null, new Error('The phone did not answer in time. Try again in a moment.')), 20_000);
    function finish(token: string | null, err?: Error) {
      clearTimeout(timer);
      stopOk();
      stopErr();
      if (token) resolve({ platform, token });
      else reject(err || new Error('This phone could not be registered for notifications.'));
    }
    stopOk = listen('PushNotifications', 'registration', (t) => finish(t?.value || null));
    stopErr = listen('PushNotifications', 'registrationError', () => finish(null));
    call('PushNotifications', 'register').catch(() => finish(null));
  });
}

// ---------------------------------------------------------------------------------------------
// Links into the app

// The get-ly.com addresses are gone from the web, but a notification from before the move can still carry one
const LIVE_HOSTS = /^(app\.erpjoy\.com|(api\.)?get-ly\.com)$/i;

/**
 * Turn a link the phone handed to the app into a page path of this app, or null if it isn't ours.
 *   getly://dashboard/sales/invoices?id=5   -> /dashboard/sales/invoices?id=5
 *   getly:///dashboard/today                -> /dashboard/today
 *   https://app.erpjoy.com/portal/x         -> /portal/x
 * Old /saas/... links (the app's earlier address) become /dashboard/..., the same page the website
 * redirects them to. Opening it directly also works with no signal, because the phone keeps its
 * saved copy under /dashboard/...; a redirect needs the network.
 */
/** /saas and /saas/x are the app's old addresses; the website redirects them to /dashboard/today and /dashboard/x. */
export function fromOldAddress(path: string): string {
  if (path === '/saas' || path === '/saas/') return '/dashboard/today';
  if (path.startsWith('/saas/')) return `/dashboard/${path.slice(6)}`;
  return path;
}

export function linkToPath(link: string): string | null {
  try {
    const url = new URL(link);
    let path: string;
    if (url.protocol === 'getly:') path = `/${url.host}${url.pathname}`.replace(/^\/+/, '/');
    else if (url.protocol === 'https:' && LIVE_HOSTS.test(url.hostname)) path = url.pathname || '/';
    else return null;
    if (!path.startsWith('/') || path.startsWith('//')) return null;
    return `${fromOldAddress(path)}${url.search}${url.hash}`;
  } catch {
    return null;
  }
}

// ---------------------------------------------------------------------------------------------
// Start-up inside the phone app

let started = false;

/**
 * Wire the phone app's links, back button, notification taps and file downloads into the page.
 * Safe to call on every page load; does nothing in a browser. `navigate` opens a path of this app
 * (pass the Next.js router's push for smooth page changes).
 */
export function startNativeShell(navigate: (path: string) => void = (p) => window.location.assign(p)): () => void {
  if (started || !isNativeApp()) return () => undefined;
  started = true;
  const stops: (() => void)[] = [];

  const open = (link?: string) => {
    const path = link ? linkToPath(link) || (link.startsWith('/') && !link.startsWith('//') ? fromOldAddress(link) : null) : null;
    if (path) navigate(path);
  };

  // getly:// and https://app.erpjoy.com links tapped elsewhere on the phone
  stops.push(listen('App', 'appUrlOpen', (e) => open(e?.url)));
  // A cold start from a link: the app was closed when the link was tapped
  call('App', 'getLaunchUrl').then((r) => r?.url && open(r.url)).catch(() => undefined);

  // Android back button: go back a page, or close the app from the first page
  stops.push(
    listen('App', 'backButton', (e) => {
      if (e?.canGoBack ?? window.history.length > 1) window.history.back();
      else call('App', 'minimizeApp').catch(() => call('App', 'exitApp').catch(() => undefined));
    })
  );

  // Tapping a notification opens its page. The server sends { link } in the data, as for Web Push.
  stops.push(listen('PushNotifications', 'pushNotificationActionPerformed', (e) => open(e?.notification?.data?.link)));

  // Web views can't download files: links with `download` (blob:, data: or our own files) go to
  // the share sheet instead, so PDFs, payment files and exports still reach the phone.
  const onClick = (event: MouseEvent) => {
    const a = (event.target as Element | null)?.closest?.('a[download]') as HTMLAnchorElement | null;
    if (!a || event.defaultPrevented) return;
    const href = a.href;
    const ours = href.startsWith('blob:') || href.startsWith('data:') || (() => {
      try { return new URL(href).origin === window.location.origin; } catch { return false; }
    })();
    if (!ours) return;
    event.preventDefault();
    const name = a.getAttribute('download') || href.split('/').pop()?.split('?')[0] || 'file';
    fetch(href)
      .then((r) => r.blob())
      .then((blob) => saveFile(blob, name))
      .catch(() => window.alert('The file could not be saved. Try again.'));
  };
  document.addEventListener('click', onClick, true);
  stops.push(() => document.removeEventListener('click', onClick, true));

  return () => {
    stops.forEach((stop) => stop());
    started = false;
  };
}
