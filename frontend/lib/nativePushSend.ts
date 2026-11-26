import crypto from 'crypto';
import http2 from 'http2';

// Server only: sends one notification to a phone running the Get-ly app (migration 1011).
//   Android (and any Firebase token): Firebase Cloud Messaging HTTP v1, signed with a service-account key.
//   iOS: the app's push plugin hands us Apple's own device token (64 hex characters), so those go straight to
//        Apple Push (APNs) with a token-signing key (.p8). If the iOS app later uses Firebase tokens instead,
//        they go through Firebase like Android.
// Nothing is sent until the keys are in Vercel env vars; until then every phone item answers "not set up".
//
// Vercel env vars (Production):
//   FIREBASE_SERVICE_ACCOUNT  the whole service-account JSON file from Firebase (Project settings > Service accounts >
//                             Generate new private key), pasted as is. Base64 of the file also works.
//   APNS_KEY_P8               the .p8 file's text (-----BEGIN PRIVATE KEY----- ...) from Apple Developer > Keys
//   APNS_KEY_ID               that key's 10-character Key ID
//   APNS_TEAM_ID              the Apple Developer Team ID (10 characters)
//   APNS_BUNDLE_ID            optional, defaults to com.getly.app
//   APNS_SANDBOX              optional, "true" only while testing builds installed from Xcode

export type NativeItem = { id: number; kind: 'native'; platform: 'android' | 'ios'; token: string; payload: { title?: string; body?: string; link?: string; tag?: string } };
export type NativeResult = { id: number; ok: boolean; gone?: boolean; status?: string; error?: string };

const b64url = (v: Buffer | string) => Buffer.from(v).toString('base64url');

type ServiceAccount = { project_id: string; client_email: string; private_key: string; token_uri?: string };

function serviceAccount(): ServiceAccount | null {
  const raw = (process.env.FIREBASE_SERVICE_ACCOUNT || '').trim();
  if (!raw) return null;
  try {
    const json = JSON.parse(raw.startsWith('{') ? raw : Buffer.from(raw, 'base64').toString('utf8'));
    if (!json.project_id || !json.client_email || !json.private_key) return null;
    return json;
  } catch {
    return null;
  }
}

const apnsConfig = () => {
  const key = (process.env.APNS_KEY_P8 || '').replace(/\\n/g, '\n').trim();
  const keyId = (process.env.APNS_KEY_ID || '').trim();
  const teamId = (process.env.APNS_TEAM_ID || '').trim();
  if (!key || !keyId || !teamId) return null;
  return { key, keyId, teamId, topic: (process.env.APNS_BUNDLE_ID || 'com.getly.app').trim(), sandbox: process.env.APNS_SANDBOX === 'true' };
};

export const nativePushConfigured = () => ({ firebase: !!serviceAccount(), apns: !!apnsConfig() });

// ---- Firebase Cloud Messaging HTTP v1 ----

let googleToken: { value: string; expires: number; email: string } | null = null;

async function firebaseAccessToken(sa: ServiceAccount) {
  if (googleToken && googleToken.email === sa.client_email && googleToken.expires > Date.now() + 60_000) return googleToken.value;
  const now = Math.floor(Date.now() / 1000);
  const tokenUri = sa.token_uri || 'https://oauth2.googleapis.com/token';
  const unsigned = `${b64url(JSON.stringify({ alg: 'RS256', typ: 'JWT' }))}.${b64url(JSON.stringify({
    iss: sa.client_email, scope: 'https://www.googleapis.com/auth/firebase.messaging', aud: tokenUri, iat: now, exp: now + 3600
  }))}`;
  const signature = crypto.sign('sha256', Buffer.from(unsigned), sa.private_key.replace(/\\n/g, '\n'));
  const response = await fetch(tokenUri, {
    method: 'POST',
    headers: { 'Content-Type': 'application/x-www-form-urlencoded' },
    body: new URLSearchParams({ grant_type: 'urn:ietf:params:oauth:grant-type:jwt-bearer', assertion: `${unsigned}.${b64url(signature)}` }),
    signal: AbortSignal.timeout(8000)
  });
  const body: any = await response.json().catch(() => ({}));
  if (!response.ok || !body.access_token) throw new Error(`Firebase sign-in failed (${response.status})`);
  googleToken = { value: body.access_token, expires: Date.now() + (Number(body.expires_in) || 3600) * 1000, email: sa.client_email };
  return googleToken.value;
}

async function sendFirebase(item: NativeItem, sa: ServiceAccount): Promise<NativeResult> {
  const p = item.payload;
  const access = await firebaseAccessToken(sa);
  const response = await fetch(`https://fcm.googleapis.com/v1/projects/${encodeURIComponent(sa.project_id)}/messages:send`, {
    method: 'POST',
    redirect: 'error',
    headers: { Authorization: `Bearer ${access}`, 'Content-Type': 'application/json' },
    body: JSON.stringify({
      message: {
        token: item.token,
        notification: { title: p.title || 'Get-ly', body: p.body || '' },
        data: { link: p.link || '/dashboard/today', tag: p.tag || '' },
        android: { priority: 'HIGH', notification: { tag: p.tag || undefined } },
        apns: { payload: { aps: { sound: 'default', 'thread-id': 'getly' } } }
      }
    }),
    signal: AbortSignal.timeout(8000)
  });
  if (response.ok) return { id: item.id, ok: true, status: '200' };
  const body: any = await response.json().catch(() => ({}));
  const code = String(body?.error?.details?.find?.((d: any) => d?.errorCode)?.errorCode || body?.error?.status || '');
  const message = String(body?.error?.message || '');
  // The phone uninstalled the app or the token belongs to another Firebase project: forget it
  const gone = response.status === 404 || code === 'UNREGISTERED' || code === 'SENDER_ID_MISMATCH'
    || (code === 'INVALID_ARGUMENT' && /registration token/i.test(message));
  return { id: item.id, ok: false, gone, status: String(response.status), error: `Firebase answered ${response.status}${code ? ` ${code}` : ''}`.slice(0, 200) };
}

// ---- Apple Push (APNs), token-based ----

let appleJwt: { value: string; made: number; keyId: string } | null = null;

function appleToken(cfg: NonNullable<ReturnType<typeof apnsConfig>>) {
  // Apple wants a fresh token at most every 60 minutes and at least every 20
  if (appleJwt && appleJwt.keyId === cfg.keyId && Date.now() - appleJwt.made < 40 * 60_000) return appleJwt.value;
  const unsigned = `${b64url(JSON.stringify({ alg: 'ES256', kid: cfg.keyId }))}.${b64url(JSON.stringify({ iss: cfg.teamId, iat: Math.floor(Date.now() / 1000) }))}`;
  const signature = crypto.sign('sha256', Buffer.from(unsigned), { key: cfg.key, dsaEncoding: 'ieee-p1363' });
  appleJwt = { value: `${unsigned}.${b64url(signature)}`, made: Date.now(), keyId: cfg.keyId };
  return appleJwt.value;
}

function sendApple(items: NativeItem[], cfg: NonNullable<ReturnType<typeof apnsConfig>>): Promise<NativeResult[]> {
  return new Promise((resolve) => {
    const results: NativeResult[] = [];
    let session: http2.ClientHttp2Session;
    try {
      session = http2.connect(cfg.sandbox ? 'https://api.sandbox.push.apple.com' : 'https://api.push.apple.com');
    } catch (err: any) {
      return resolve(items.map((i) => ({ id: i.id, ok: false, error: String(err?.message || 'Could not reach Apple').slice(0, 200) })));
    }
    const finish = () => { session.close(); resolve(results); };
    session.on('error', (err) => {
      for (const i of items) if (!results.find((r) => r.id === i.id)) results.push({ id: i.id, ok: false, error: String(err?.message || 'Apple push connection failed').slice(0, 200) });
      finish();
    });
    const jwt = appleToken(cfg);
    let left = items.length;
    const done = (r: NativeResult) => { results.push(r); if (--left === 0) finish(); };
    for (const item of items) {
      const p = item.payload;
      const req = session.request({
        ':method': 'POST',
        ':path': `/3/device/${item.token}`,
        authorization: `bearer ${jwt}`,
        'apns-topic': cfg.topic,
        'apns-push-type': 'alert',
        'apns-priority': '10',
        'apns-expiration': String(Math.floor(Date.now() / 1000) + 86400),
        ...(p.tag ? { 'apns-collapse-id': p.tag.slice(0, 64) } : {}),
        'content-type': 'application/json'
      });
      let status = 0;
      let text = '';
      req.setTimeout(8000, () => req.close(http2.constants.NGHTTP2_CANCEL));
      req.on('response', (headers) => { status = Number(headers[':status']) || 0; });
      req.on('data', (chunk) => { text += chunk; });
      req.on('close', () => {
        if (status === 200) return done({ id: item.id, ok: true, status: '200' });
        let reason = '';
        try { reason = JSON.parse(text).reason || ''; } catch { /* empty body */ }
        const gone = status === 410 || reason === 'BadDeviceToken' || reason === 'Unregistered' || reason === 'DeviceTokenNotForTopic';
        done({ id: item.id, ok: false, gone, status: String(status || 'none'), error: `Apple answered ${status || 'nothing'}${reason ? ` ${reason}` : ''}`.slice(0, 200) });
      });
      req.end(JSON.stringify({
        aps: { alert: { title: p.title || 'Get-ly', body: p.body || '' }, sound: 'default', 'thread-id': 'getly' },
        link: p.link || '/dashboard/today',
        tag: p.tag || ''
      }));
    }
  });
}

const APPLE_TOKEN = /^[0-9a-f]{64}$/i;

export async function sendNative(items: NativeItem[]): Promise<NativeResult[]> {
  if (!items.length) return [];
  const sa = serviceAccount();
  const apns = apnsConfig();
  const apple = items.filter((i) => i.platform === 'ios' && APPLE_TOKEN.test(i.token));
  const viaFirebase = items.filter((i) => !apple.includes(i));
  const results: NativeResult[] = [];

  if (apple.length) {
    if (!apns) results.push(...apple.map((i) => ({ id: i.id, ok: false, error: 'iPhone notifications are not set up yet (Apple push key missing in Vercel)' })));
    else results.push(...(await sendApple(apple, apns)));
  }
  if (viaFirebase.length) {
    if (!sa) {
      results.push(...viaFirebase.map((i) => ({ id: i.id, ok: false, error: 'Phone notifications are not set up yet (Firebase key missing in Vercel)' })));
    } else {
      for (let i = 0; i < viaFirebase.length; i += 10) {
        results.push(...(await Promise.all(viaFirebase.slice(i, i + 10).map((item) => sendFirebase(item, sa).catch((err: any) => ({
          id: item.id, ok: false, error: String(err?.message || 'No answer from Firebase').slice(0, 200)
        }))))));
      }
    }
  }
  return results;
}
