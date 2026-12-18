import type { NextApiRequest, NextApiResponse } from 'next';
import { RouteError, overLimit, sendError } from '@/lib/serverDb';
import { serviceClient } from '@/lib/scormTicket';

// POST /api/kb/share-media { token, page } — kb-media (migration 8482).
// Pictures and files on a public knowledge base share page (/kb/share/<token>). No login: the token is the key.
// public.kb_shared_media (asked with the anon key) decides which storage paths belong to that one page inside that
// live share; only those paths are signed here, with the server key, for a few minutes. Nothing else can be asked for.

const BASE = (process.env.NEXT_PUBLIC_SUPABASE_URL || '').replace(/\/+$/, '');
const KEY = process.env.NEXT_PUBLIC_SUPABASE_ANON_KEY || '';
const TOKEN = /^[0-9a-f]{64}$/;
const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/;
const IMAGE_PATH = /^[0-9a-f-]{36}\/[0-9a-f-]{36}\.(png|jpe?g|gif|webp)$/;
const FILE_PATH = /^[0-9a-f-]{36}\/[0-9a-f-]{36}\.(pdf|docx?|xlsx?|pptx?|od[tsp]|rtf|csv|txt|md|json|zip|png|jpe?g|gif|webp|mp4|webm)$/;
const LINK_SECONDS = 5 * 60;
const MAX_PATHS = 100;

async function allowedPaths(token: string, page: string): Promise<{ images: string[]; files: string[] }> {
  if (!BASE || !KEY) throw new RouteError('Shared links aren’t set up on this server', 503);
  const response = await fetch(`${BASE}/rest/v1/rpc/kb_shared_media`, {
    method: 'POST',
    headers: { apikey: KEY, Authorization: `Bearer ${KEY}`, 'Content-Type': 'application/json', Accept: 'application/json' },
    body: JSON.stringify({ p_token: token, p_page: page }),
    signal: AbortSignal.timeout(10000)
  });
  const out = await response.json().catch(() => null);
  if (!response.ok || out?.status !== 'ok') return { images: [], files: [] };
  const list = (v: unknown, shape: RegExp) => (Array.isArray(v) ? v.filter((p): p is string => typeof p === 'string' && shape.test(p)).slice(0, MAX_PATHS) : []);
  return { images: list(out.images, IMAGE_PATH), files: list(out.files, FILE_PATH) };
}

async function sign(bucket: string, paths: string[]): Promise<Record<string, string>> {
  if (paths.length === 0) return {};
  const db = serviceClient();
  if (!db) throw new RouteError('Shared files aren’t set up on this server', 503);
  const { data, error } = await db.storage.from(bucket).createSignedUrls(paths, LINK_SECONDS);
  if (error || !data) return {};
  const out: Record<string, string> = {};
  data.forEach((row) => { if (row.path && row.signedUrl && !row.error) out[row.path] = row.signedUrl; });
  return out;
}

export default async function handler(req: NextApiRequest, res: NextApiResponse) {
  res.setHeader('Cache-Control', 'no-store, max-age=0');
  res.setHeader('X-Robots-Tag', 'noindex');
  if (req.method !== 'POST') return res.status(405).json({ error: 'Use POST' });
  try {
    const token = String(req.body?.token || '');
    const page = String(req.body?.page || '');
    if (!TOKEN.test(token) || !UUID.test(page)) throw new RouteError('This link can’t be opened.', 404);
    if (await overLimit(req, res, 'kb-share-media', 60)) return;
    const { images, files } = await allowedPaths(token, page);
    const urls = { ...(await sign('kb-images', images)), ...(await sign('kb-files', files)) };
    return res.status(200).json({ urls });
  } catch (err) {
    sendError(res, err);
  }
}
