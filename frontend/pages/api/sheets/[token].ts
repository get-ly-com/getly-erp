// Live sheet feed (migration 8688): GET /api/sheets/<token> returns a report as CSV for
// Google Sheets =IMPORTDATA(url) and Excel "Get Data > From Web".
// The token is hashed here; only the hash goes to the database. planning.sheet_feed_srv_serve
// (9430) asks for the limited "automations" server key, then finds the feed and company itself, applies the export guard (8660), the 60/hour limit and logs.
// Env: NEXT_PUBLIC_SUPABASE_URL, NEXT_PUBLIC_SUPABASE_ANON_KEY, SERVER_KEY_AUTOMATIONS.
import type { NextApiRequest, NextApiResponse } from 'next';
import { createHash } from 'crypto';
import { inboxServer } from '@/lib/billRead';
import { clientIp, overLimit } from '@/lib/serverDb';

const TOKEN = /^[0-9a-f]{64}$/;
const STATUS: Record<string, number> = { not_found: 404, rate_limited: 429, blocked: 403 };

type Cell = string | number | boolean | null | undefined;

// Quote every cell; neutralise spreadsheet formulas (= + - @, plus tab/CR lead-ins) with a leading single quote.
export function csvCell(value: Cell): string {
  let text = value === null || value === undefined ? '' : String(value);
  if (typeof value === 'string' && /^[=+\-@\t\r]/.test(text)) text = `'${text}`;
  return `"${text.replace(/"/g, '""')}"`;
}

const csvLine = (cells: Cell[]) => cells.map(csvCell).join(',');

function plain(res: NextApiResponse, status: number, message: string) {
  res.setHeader('Content-Type', 'text/plain; charset=utf-8');
  res.setHeader('Cache-Control', 'no-store');
  res.status(status).send(message);
}

export default async function handler(req: NextApiRequest, res: NextApiResponse) {
  res.setHeader('X-Robots-Tag', 'noindex');
  res.setHeader('Referrer-Policy', 'no-referrer');
  if (req.method !== 'GET' && req.method !== 'HEAD') {
    res.setHeader('Allow', 'GET, HEAD');
    return plain(res, 405, 'Use GET');
  }
  // Coarse per-address limit in front of the per-feed limit kept in the database
  if (await overLimit(req, res, 'sheet-feed', 120, 60)) return;

  const token = String(req.query.token || '').trim().toLowerCase();
  if (!TOKEN.test(token)) return plain(res, 404, 'This feed link is not valid');

  const server = inboxServer();
  if (!server) return plain(res, 503, 'Feeds are not set up on this server yet');

  const hash = createHash('sha256').update(token, 'utf8').digest('hex');
  const { data, error } = await server.db.schema('planning').rpc('sheet_feed_srv_serve', { p_key: server.key, p_token_hash: hash, p_ip: clientIp(req) || null });
  if (error || !data) {
    console.error('Sheet feed failed:', error?.message || 'no data');
    return plain(res, 500, 'Something went wrong. Please try again.');
  }
  if (data.status !== 'ok') return plain(res, STATUS[data.status] || 400, String(data.message || 'Not available'));

  const lines = [csvLine(data.header || []), ...((data.rows || []) as Cell[][]).map(csvLine)];
  if (data.watermark) lines.push(csvLine([data.watermark]));
  res.setHeader('Content-Type', 'text/csv; charset=utf-8');
  res.setHeader('Content-Disposition', `inline; filename="${String(data.filename || 'feed.csv').replace(/[^a-z0-9.-]/g, '')}"`);
  res.setHeader('Cache-Control', 'no-store, private');
  res.status(200).send(lines.join('\r\n') + '\r\n');
}
