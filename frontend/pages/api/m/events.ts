import type { NextApiRequest, NextApiResponse } from 'next';
import { serverRpc } from '@/lib/serverRpc';

// Resend's webhook for bounces, spam complaints and deliveries. Point a Resend webhook at
// https://api.get-ly.com/api/m/events and save its signing secret in Supabase Vault as
// 'resend_webhook_secret'. The database checks the signature, so this route keeps no secret.

export const config = { api: { bodyParser: false } };

const readBody = (req: NextApiRequest, limit = 100_000) => new Promise<string>((resolve, reject) => {
  const chunks: Buffer[] = [];
  let size = 0;
  req.on('data', (chunk: Buffer) => {
    size += chunk.length;
    if (size > limit) {
      reject(new Error('too large'));
      req.destroy();
      return;
    }
    chunks.push(chunk);
  });
  req.on('end', () => resolve(Buffer.concat(chunks).toString('utf8')));
  req.on('error', reject);
});

export default async function handler(req: NextApiRequest, res: NextApiResponse) {
  res.setHeader('Cache-Control', 'no-store');
  if (req.method !== 'POST') {
    res.setHeader('Allow', 'POST');
    return res.status(405).end();
  }
  let body: string;
  try {
    body = await readBody(req);
  } catch {
    return res.status(413).json({ error: 'Too large' });
  }
  const header = (name: string) => {
    const value = req.headers[name];
    return Array.isArray(value) ? value[0] : value || '';
  };
  const result = await serverRpc('provider_event', {
    p_id: header('svix-id'),
    p_timestamp: header('svix-timestamp'),
    p_signature: header('svix-signature'),
    p_body: body
  });
  if (!result.ok) return res.status(result.status === 400 ? 401 : result.status).json({ error: result.error });
  return res.status(200).json(result.data);
}
