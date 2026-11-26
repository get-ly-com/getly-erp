import type { NextApiRequest, NextApiResponse } from 'next';
import { userClient } from '@/lib/serverDb';

// POST /api/intelligence/hooks/shopify?c=<connection id>
// Shopify's webhooks for new orders and product changes. The raw body and Shopify's HMAC go to
// planning.shopify_webhook, which checks the signature with the company's app secret before
// keeping anything. Kept items wait in the Connectors page for someone to import them.

export const config = { api: { bodyParser: false } };

const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const MAX = 500000;

async function rawBody(req: NextApiRequest) {
  const chunks: Buffer[] = [];
  let size = 0;
  for await (const chunk of req) {
    size += chunk.length;
    if (size > MAX) throw new Error('too large');
    chunks.push(Buffer.from(chunk));
  }
  return Buffer.concat(chunks).toString('utf8');
}

export default async function handler(req: NextApiRequest, res: NextApiResponse) {
  if (req.method !== 'POST') return res.status(405).end();
  const connection = String(req.query.c || '');
  if (!UUID.test(connection)) return res.status(404).end();
  let raw = '';
  try { raw = await rawBody(req); } catch { return res.status(413).end(); }
  const { data, error } = await userClient('').schema('planning').rpc('shopify_webhook', {
    p_connection: connection,
    p_topic: String(req.headers['x-shopify-topic'] || ''),
    p_raw: raw,
    p_hmac: String(req.headers['x-shopify-hmac-sha256'] || '')
  });
  if (error) {
    console.error('Shopify webhook failed:', error.code);
    return res.status(500).end();
  }
  res.status(Number(data?.status) || 200).end();
}
