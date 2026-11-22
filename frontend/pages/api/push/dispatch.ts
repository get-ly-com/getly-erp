import crypto from 'crypto';
import type { NextApiRequest, NextApiResponse } from 'next';
import { NativeItem, sendNative } from '@/lib/nativePushSend';
import { serverRpc } from '@/lib/serverRpc';

// Delivers queued Web Push notifications. The database calls this every minute when something is
// waiting (marketing.push_dispatch), with the shared secret from Vault. This route keeps no secret
// of its own: it hands the secret back to claim the batch and the VAPID key to sign it.
// Encryption is RFC 8291 (aes128gcm) and the sender is identified with VAPID (RFC 8292).
// Phone app items (kind 'native', migration 1011) go out through Firebase / Apple push in lib/nativePushSend.ts,
// which does nothing until its keys are in Vercel env vars.

type Item = { id: number; kind?: 'web'; endpoint: string; p256dh: string; auth: string; payload: Record<string, unknown> };
type Claim = { public_key: string; private_jwk: string | null; subject: string; items: (Item | NativeItem)[] };

const b64url = (value: Buffer) => value.toString('base64url');

const hkdf = (salt: Buffer, ikm: Buffer, info: Buffer, length: number) => {
  const prk = crypto.createHmac('sha256', salt).update(ikm).digest();
  return crypto.createHmac('sha256', prk).update(Buffer.concat([info, Buffer.from([1])])).digest().subarray(0, length);
};

function encrypt(payload: string, p256dh: string, authSecret: string) {
  const uaPublic = Buffer.from(p256dh, 'base64url');
  const auth = Buffer.from(authSecret, 'base64url');
  const ecdh = crypto.createECDH('prime256v1');
  const asPublic = ecdh.generateKeys();
  const shared = ecdh.computeSecret(uaPublic);
  const ikm = hkdf(auth, shared, Buffer.concat([Buffer.from('WebPush: info\0'), uaPublic, asPublic]), 32);
  const salt = crypto.randomBytes(16);
  const cek = hkdf(salt, ikm, Buffer.from('Content-Encoding: aes128gcm\0'), 16);
  const nonce = hkdf(salt, ikm, Buffer.from('Content-Encoding: nonce\0'), 12);
  const cipher = crypto.createCipheriv('aes-128-gcm', cek, nonce);
  // One record: the payload, then the 0x02 delimiter that marks the last record
  const body = Buffer.concat([cipher.update(Buffer.concat([Buffer.from(payload, 'utf8'), Buffer.from([2])])), cipher.final(), cipher.getAuthTag()]);
  const header = Buffer.alloc(21);
  salt.copy(header, 0);
  header.writeUInt32BE(4096, 16);
  header.writeUInt8(asPublic.length, 20);
  return Buffer.concat([header, asPublic, body]);
}

function vapidHeader(endpoint: string, key: crypto.KeyObject, publicKey: string, subject: string) {
  const audience = new URL(endpoint).origin;
  const head = b64url(Buffer.from(JSON.stringify({ typ: 'JWT', alg: 'ES256' })));
  const claims = b64url(Buffer.from(JSON.stringify({ aud: audience, exp: Math.floor(Date.now() / 1000) + 12 * 3600, sub: subject })));
  const signature = crypto.sign('sha256', Buffer.from(`${head}.${claims}`), { key, dsaEncoding: 'ieee-p1363' });
  return `vapid t=${head}.${claims}.${b64url(signature)}, k=${publicKey}`;
}

// Chrome/Edge/Android (FCM), Firefox (Mozilla autopush), Windows (WNS), Safari (Apple)
const PUSH_HOSTS = /^(fcm\.googleapis\.com|android\.googleapis\.com|updates\.push\.services\.mozilla\.com|[a-z0-9-]+\.push\.services\.mozilla\.com|[a-z0-9-]+\.notify\.windows\.com|web\.push\.apple\.com|[a-z0-9-]+\.push\.apple\.com)$/i;

async function deliver(item: Item, key: crypto.KeyObject, claim: Claim) {
  try {
    const endpoint = new URL(item.endpoint);
    if (endpoint.protocol !== 'https:') return { id: item.id, ok: false, error: 'Not a secure push address' };
    // Subscriptions come from browsers, so only ever post to the real browser push services
    if (!PUSH_HOSTS.test(endpoint.hostname) || endpoint.port) return { id: item.id, ok: false, error: 'Not a known push service' };
    const response = await fetch(item.endpoint, {
      method: 'POST',
      redirect: 'error',
      headers: {
        Authorization: vapidHeader(item.endpoint, key, claim.public_key, claim.subject),
        'Content-Encoding': 'aes128gcm',
        'Content-Type': 'application/octet-stream',
        TTL: '86400',
        Urgency: 'normal'
      },
      body: encrypt(JSON.stringify(item.payload), item.p256dh, item.auth),
      signal: AbortSignal.timeout(8000)
    });
    return { id: item.id, ok: response.status >= 200 && response.status < 300, status: String(response.status) };
  } catch (err: any) {
    return { id: item.id, ok: false, error: String(err?.message || 'No answer from the push service').slice(0, 200) };
  }
}

export default async function handler(req: NextApiRequest, res: NextApiResponse) {
  res.setHeader('Cache-Control', 'no-store');
  if (req.method !== 'POST') {
    res.setHeader('Allow', 'POST');
    return res.status(405).end();
  }
  const secret = String(req.headers['x-dispatch-secret'] || '');
  if (secret.length < 32 || secret.length > 200) return res.status(403).json({ error: 'Not allowed' });

  const claimed = await serverRpc<Claim>('push_claim', { p_secret: secret });
  if (!claimed.ok) return res.status(claimed.status).json({ error: claimed.error });
  const claim = claimed.data;
  if (!claim.items.length) return res.status(200).json({ sent: 0 });

  const web = claim.items.filter((item): item is Item => item.kind !== 'native');
  const phones = claim.items.filter((item): item is NativeItem => item.kind === 'native');
  const results: { id: number; ok: boolean; gone?: boolean; status?: string; error?: string }[] = [];

  if (web.length) {
    let key: crypto.KeyObject | null = null;
    let problem = '';
    if (!claim.private_jwk) problem = 'Push is not set up';
    else {
      try {
        key = crypto.createPrivateKey({ key: JSON.parse(claim.private_jwk), format: 'jwk' });
      } catch {
        problem = 'The push key could not be read';
      }
    }
    if (!key) results.push(...web.map((item) => ({ id: item.id, ok: false, error: problem })));
    else {
      for (let i = 0; i < web.length; i += 10) {
        results.push(...(await Promise.all(web.slice(i, i + 10).map((item) => deliver(item, key!, claim)))));
      }
    }
  }
  results.push(...(await sendNative(phones)));

  const finished = await serverRpc('push_finish', { p_secret: secret, p_results: results });
  return res.status(200).json(finished.ok ? finished.data : { sent: results.filter((r) => r.ok).length });
}
