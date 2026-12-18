import type { GetServerSideProps } from 'next';
import { createHash } from 'crypto';
import { clientIp, limitShared, userClient } from '@/lib/serverDb';
import { serverKey } from '@/lib/waServer';

// Public short link (migration 8615): https://app.erpjoy.com/go/<code>, from flyers, shop windows, receipts and bios.
// Counts the visit and answers 302 to the one address stored for this code. QR codes add ?q=1.
// Kept per visit: device type, country (Vercel header), referring host, QR or not, and a visitor hash made from
// address + browser + a secret that changes daily. No IP address is stored. No sign-in, no app shell.

const CODE = /^[0-9A-Za-z]{7}$/;
const VISITS_PER_MINUTE = 60;

const one = (v: string | string[] | undefined) => String(Array.isArray(v) ? v[0] : v || '');

function deviceOf(ua: string): 'mobile' | 'tablet' | 'desktop' | 'bot' | 'other' {
  if (!ua) return 'other';
  if (/bot|crawl|spider|slurp|preview|facebookexternalhit|whatsapp|curl|wget|python|headless/i.test(ua)) return 'bot';
  if (/ipad|tablet|kindle|silk|playbook|android(?!.*mobile)/i.test(ua)) return 'tablet';
  if (/mobi|iphone|ipod|android|blackberry|opera mini|iemobile/i.test(ua)) return 'mobile';
  if (/windows|macintosh|linux|cros|x11/i.test(ua)) return 'desktop';
  return 'other';
}

const refHost = (ref: string) => {
  try { const u = new URL(ref); return /^https?:$/.test(u.protocol) ? u.hostname.toLowerCase().slice(0, 253) : ''; } catch { return ''; }
};

const safeUrl = (value: unknown) => {
  if (typeof value !== 'string') return '';
  try { const u = new URL(value); return u.protocol === 'https:' || u.protocol === 'http:' ? u.toString() : ''; } catch { return ''; }
};

export const getServerSideProps: GetServerSideProps = async ({ params, query, req, res }) => {
  res.setHeader('Cache-Control', 'no-store, max-age=0');
  res.setHeader('Referrer-Policy', 'no-referrer');
  res.setHeader('X-Robots-Tag', 'noindex');
  const code = one(params?.code as string | string[] | undefined);
  if (!CODE.test(code)) return { notFound: true };

  const srvKey = serverKey('messaging');
  if (!srvKey) return { notFound: true };
  const ip = clientIp(req as any) || 'unknown';
  try { await limitShared(`golink:${createHash('sha256').update(ip).digest('hex').slice(0, 16)}`, VISITS_PER_MINUTE, 60); }
  catch { res.statusCode = 429; return { props: { busy: true } }; }

  const ua = one(req.headers['user-agent']).slice(0, 400);
  const day = new Date().toISOString().slice(0, 10);
  const meta = {
    device: deviceOf(ua),
    country: one(req.headers['x-vercel-ip-country']).slice(0, 2),
    referrer: refHost(one(req.headers.referer)),
    qr: one(query.q as string | string[] | undefined) === '1',
    visitor: createHash('sha256').update(`${day}|${srvKey}|${ip}|${ua}`).digest('hex').slice(0, 16)
  };

  try {
    const { data, error } = await userClient('').rpc('short_link_hit', { p_server_key: srvKey, p_code: code, p_meta: meta });
    if (error) throw new Error(error.message);
    const target = safeUrl((data as any)?.url);
    if (!target) return { notFound: true };
    return { redirect: { destination: target, statusCode: 302 } };
  } catch (err: any) {
    console.error('Short link lookup failed:', err?.message || err);
    return { notFound: true };
  }
};

// Only shown when a visitor is over the per-minute limit; every other case redirects or 404s on the server.
export default function GoLink() {
  return (
    <main style={{ minHeight: '100vh', display: 'grid', placeItems: 'center', padding: 24, font: '15px/1.5 system-ui, sans-serif' }}>
      <p>Too many visits in a minute. Please try again shortly.</p>
    </main>
  );
}
