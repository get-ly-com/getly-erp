// Local webhook receiver for testing Getly webhooks.
// Usage: WEBHOOK_SECRET=whsec_... node scripts/webhook-receiver.mjs [port]
// Checks X-Webhook-Signature = sha256=hex(HMAC_SHA256(secret, `${timestamp}.${rawBody}`))
// and rejects requests older than 5 minutes.
import http from 'node:http';
import crypto from 'node:crypto';

const secret = process.env.WEBHOOK_SECRET;
const port = Number(process.argv[2] || 4599);
if (!secret) { console.error('Set WEBHOOK_SECRET'); process.exit(1); }

export function verify(rawBody, stamp, signature, key, now = Date.now()) {
  if (!stamp || !signature) return 'missing headers';
  if (Math.abs(now / 1000 - Number(stamp)) > 300) return 'timestamp too old';
  const want = 'sha256=' + crypto.createHmac('sha256', key).update(`${stamp}.${rawBody}`).digest('hex');
  const a = Buffer.from(want), b = Buffer.from(String(signature));
  return a.length === b.length && crypto.timingSafeEqual(a, b) ? null : 'bad signature';
}

http.createServer((req, res) => {
  let raw = '';
  req.on('data', (c) => (raw += c));
  req.on('end', () => {
    const problem = verify(raw, req.headers['x-webhook-timestamp'], req.headers['x-webhook-signature'], secret);
    const event = req.headers['x-webhook-event'];
    if (problem) { console.log(`REJECTED ${event}: ${problem}`); res.writeHead(401).end(problem); return; }
    const body = JSON.parse(raw);
    console.log(`VERIFIED ${event} delivery=${body.id} company=${body.company_id} data=${JSON.stringify(body.data)}`);
    res.writeHead(200, { 'Content-Type': 'application/json' }).end('{"ok":true}');
  });
}).listen(port, () => console.log(`Webhook receiver on http://localhost:${port}`));
