import type { NextApiRequest, NextApiResponse } from 'next';
import { RouteError, limit, sendError, signedIn, subOf } from '@/lib/serverDb';
import { LeanError, acall, lean } from '@/lib/lean';

// POST /api/banking/lean/sync  { tenant, feed? }
// Pulls booked transactions for each linked bank account since its last sync (with a few days of
// overlap) and imports them as statement lines. Pending lines wait until the bank books them.

const MAX_PAGES = 20;

export default async function handler(req: NextApiRequest, res: NextApiResponse) {
  if (req.method !== 'POST') return res.status(405).json({ error: 'Use POST' });
  try {
    const { token, tenant, db } = signedIn(req);
    limit(`leansync:${subOf(token) || token.slice(-16)}`, 6);
    const feed = typeof req.body?.feed === 'string' && req.body.feed ? req.body.feed : null;
    const feeds = await acall<any[]>(db, 'feeds_to_sync', { p_tenant: tenant, p_feed: feed });
    if (!feeds.length) throw new RouteError('Link a bank account to a cash account first');

    const today = new Date().toISOString().slice(0, 10);
    const results: { feed: string; added?: number; error?: string }[] = [];
    for (const f of feeds) {
      try {
        const lines: { id: string; line_date: string; description: string; amount: number }[] = [];
        for (let page = 0, pages = 1; page < Math.min(pages, MAX_PAGES); page++) {
          const q = new URLSearchParams({ entity_id: f.entity_id, page: String(page), size: '100', start_date: f.from, end_date: today });
          const body = await lean<any>(`/data/v2/accounts/${encodeURIComponent(f.external_account_id)}/transactions?${q}`);
          pages = Number(body?.data?.page?.total_pages || 1);
          for (const t of body?.data?.transactions || []) {
            if (String(t?.status || '').toLowerCase() !== 'booked') continue;
            const value = Number(t?.amount?.amount);
            const sign = t?.credit_debit_indicator === 'DEBIT' ? -1 : t?.credit_debit_indicator === 'CREDIT' ? 1 : 0;
            const date = String(t?.booking_date_time || t?.value_date_time || '').slice(0, 10);
            if (!t?.transaction_id || !sign || !Number.isFinite(value) || !/^\d{4}-\d{2}-\d{2}$/.test(date)) continue;
            lines.push({
              id: String(t.transaction_id),
              line_date: date,
              description: String(t.transaction_information || t.transaction_reference || t.transaction_type || 'Bank transaction').slice(0, 500),
              amount: sign * Math.abs(value)
            });
          }
        }
        const added = await acall<number>(db, 'import_feed_lines', { p_tenant: tenant, p_feed: f.id, p_lines: lines, p_through: today, p_error: null, p_reconnect: false });
        results.push({ feed: f.id, added });
      } catch (err: any) {
        const reconnect = err instanceof LeanError && err.code === 'CONSENT_EXPIRED';
        const message = err?.name === 'TimeoutError' ? 'Lean took too long to answer' : err?.message || 'The bank couldn’t be read';
        await acall(db, 'import_feed_lines', { p_tenant: tenant, p_feed: f.id, p_lines: [], p_through: today, p_error: message, p_reconnect: reconnect }).catch(() => null);
        results.push({ feed: f.id, error: message });
      }
    }
    res.status(200).json({ added: results.reduce((s, r) => s + (r.added || 0), 0), failed: results.filter((r) => r.error).length, results });
  } catch (err) {
    sendError(res, err);
  }
}
