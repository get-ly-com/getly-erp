import { rpc } from './db';
import { enableNativePush, isNativeApp } from './native';

// Web Push on this device: approvals and alerts arrive as notifications even when the app is
// closed. The browser asks first; the company must also have notifications switched on.
// Inside the Get-ly phone app Web Push doesn't run, so the phone's own push token is saved instead
// (marketing.native_push_tokens, migration 1011) and /api/push/dispatch sends to it.

const NATIVE_KEY = 'getly_native_push_token';
const nativeToken = () => { try { return window.localStorage.getItem(NATIVE_KEY) || ''; } catch { return ''; } };
const setNativeToken = (token: string) => { try { if (token) window.localStorage.setItem(NATIVE_KEY, token); else window.localStorage.removeItem(NATIVE_KEY); } catch { /* private mode */ } };

export const pushSupported = () =>
  typeof window !== 'undefined' && (isNativeApp() || ('serviceWorker' in navigator && 'PushManager' in window && 'Notification' in window));

const keyBytes = (base64url: string) => {
  const padded = (base64url + '='.repeat((4 - (base64url.length % 4)) % 4)).replace(/-/g, '+').replace(/_/g, '/');
  const raw = window.atob(padded);
  return Uint8Array.from(raw, (c) => c.charCodeAt(0));
};

async function registration() {
  const existing = await navigator.serviceWorker.getRegistration('/');
  return existing || navigator.serviceWorker.register('/sw.js', { scope: '/' });
}

async function webSubscription() {
  if (!pushSupported()) return null;
  const reg = await navigator.serviceWorker.getRegistration('/');
  return reg ? reg.pushManager.getSubscription() : null;
}

// In the phone app this is { endpoint: 'app:<token>' }, matching the device list from push_status
export async function currentSubscription(): Promise<{ endpoint: string } | null> {
  if (typeof window !== 'undefined' && isNativeApp()) {
    const token = nativeToken();
    return token ? { endpoint: `app:${token}` } : null;
  }
  return webSubscription();
}

async function enableAppPush() {
  const native = await enableNativePush();
  if (!native) throw new Error('This version of the Get-ly app can’t show notifications. Update the app, then try again.');
  await rpc('marketing', 'native_push_register', { p_platform: native.platform, p_token: native.token });
  setNativeToken(native.token);
  return { endpoint: `app:${native.token}` };
}

export async function enablePush(publicKey: string) {
  if (isNativeApp()) return enableAppPush();
  if (!pushSupported()) throw new Error('This browser can’t show notifications from websites');
  const permission = await Notification.requestPermission();
  if (permission !== 'granted') throw new Error('Notifications are blocked for this site. Allow them in your browser settings, then try again.');
  const reg = await registration();
  await navigator.serviceWorker.ready;
  let sub = await reg.pushManager.getSubscription();
  if (!sub) sub = await reg.pushManager.subscribe({ userVisibleOnly: true, applicationServerKey: keyBytes(publicKey) });
  const json = sub.toJSON();
  await rpc('marketing', 'push_subscribe', {
    p_endpoint: json.endpoint,
    p_p256dh: json.keys?.p256dh,
    p_auth: json.keys?.auth,
    p_agent: navigator.userAgent.slice(0, 300)
  });
  return sub;
}

export async function disablePush() {
  if (isNativeApp()) {
    const token = nativeToken();
    if (token) await rpc('marketing', 'native_push_unregister', { p_token: token }, false).catch(() => undefined);
    setNativeToken('');
    return;
  }
  const sub = await webSubscription();
  if (!sub) return;
  await rpc('marketing', 'push_unsubscribe', { p_endpoint: sub.endpoint }, false).catch(() => undefined);
  await sub.unsubscribe().catch(() => undefined);
}
