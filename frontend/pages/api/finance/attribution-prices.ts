import type { NextApiRequest, NextApiResponse } from 'next';
import { overLimit } from '@/lib/serverDb';
import type { PriceSeries } from '@/lib/attribution';

// Daily closes, dividends and splits from a start date, for the Attribution screen. Unlike
// /api/finance/quotes this keeps the raw close (not dividend adjusted) and the dividend amounts,
// so returns can be rebuilt from real trades: shares x close for value, shares x dividend for
// income. Yahoo Finance public chart endpoint, no key. Tickers that fail are listed in `missing`.

const HOSTS = ['https://query1.finance.yahoo.com', 'https://query2.finance.yahoo.com'];
const SYMBOL = /^[A-Z0-9][A-Z0-9.\-^=]{0,14}$/;
const day = (t: number) => new Date(t * 1000).toISOString().slice(0, 10);

async function series(symbol: string, from: number, to: number): Promise<PriceSeries> {
  let last: unknown;
  for (const host of HOSTS) {
    try {
      const response = await fetch(`${host}/v8/finance/chart/${encodeURIComponent(symbol)}?period1=${from}&period2=${to}&interval=1d&events=div,split`, {
        headers: { 'User-Agent': 'Mozilla/5.0 (compatible; Get-ly/1.0)', Accept: 'application/json' },
        signal: AbortSignal.timeout(9000)
      });
      if (!response.ok) throw new Error(String(response.status));
      const result = (await response.json())?.chart?.result?.[0];
      const meta = result?.meta;
      if (!meta?.regularMarketPrice) throw new Error('no price');
      const times: number[] = result.timestamp || [];
      const raw: (number | null)[] = result.indicators?.quote?.[0]?.close || [];
      const closes = times
        .map((t, i) => [day(t), raw[i]] as [string, number | null])
        .filter((row): row is [string, number] => typeof row[1] === 'number' && row[1] > 0);
      const divs = Object.values(result.events?.dividends || {}) as { amount: number; date: number }[];
      const splits = Object.values(result.events?.splits || {}) as { numerator: number; denominator: number; date: number }[];
      return {
        symbol,
        name: meta.longName || meta.shortName || null,
        price: meta.regularMarketPrice ?? null,
        time: meta.regularMarketTime ? new Date(meta.regularMarketTime * 1000).toISOString() : null,
        closes,
        dividends: divs.filter((d) => d.amount > 0).map((d) => [day(d.date), d.amount] as [string, number]).sort((a, b) => a[0].localeCompare(b[0])),
        splits: splits.filter((s) => s.numerator > 0 && s.denominator > 0).map((s) => [day(s.date), s.numerator / s.denominator] as [string, number]).sort((a, b) => a[0].localeCompare(b[0]))
      };
    } catch (err) {
      last = err;
    }
  }
  throw last;
}

export default async function handler(req: NextApiRequest, res: NextApiResponse) {
  if (await overLimit(req, res, 'finance:attribution-prices', 60)) return;
  const symbols = Array.from(new Set(String(req.query.symbols || '').toUpperCase().split(',').map((s) => s.trim()).filter(Boolean)));
  const fromDay = String(req.query.from || '');
  if (!symbols.length || symbols.length > 40 || symbols.some((s) => !SYMBOL.test(s))) {
    return res.status(400).json({ error: 'Send up to 40 tickers, for example ?symbols=VTI,AGG&from=2026-01-01' });
  }
  if (!/^\d{4}-\d{2}-\d{2}$/.test(fromDay)) return res.status(400).json({ error: 'Send a start date, for example from=2026-01-01' });

  const now = Math.floor(Date.now() / 1000);
  // A week before the start so the day before the first trade has a close; at most ten years back
  const from = Math.max(now - 10 * 366 * 86400, Math.floor(new Date(`${fromDay}T00:00:00Z`).getTime() / 1000) - 7 * 86400);
  const results = await Promise.allSettled(symbols.map((s) => series(s, from, now + 86400)));
  const out: Record<string, PriceSeries> = {};
  const missing: string[] = [];
  results.forEach((r, i) => (r.status === 'fulfilled' ? (out[symbols[i]] = r.value) : missing.push(symbols[i])));

  res.setHeader('Cache-Control', missing.length ? 's-maxage=60' : 's-maxage=600, stale-while-revalidate=3600');
  res.status(200).json({ series: out, missing, fetched_at: new Date().toISOString() });
}
