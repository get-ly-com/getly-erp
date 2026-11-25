import type { NextApiRequest, NextApiResponse } from 'next';
import { overLimit } from '@/lib/serverDb';

// Latest prices and today's 5-minute bars for up to 30 tickers, from Yahoo Finance's public chart
// endpoint (no key), for the Trading desk's one-minute refresh. `open` is true while the ticker's
// exchange is in its regular session and the last trade is recent, so holidays read as closed.
// Vercel's edge cache keeps a copy for 30 seconds.

export type LiveQuote = {
  symbol: string; name: string | null; type: string | null; currency: string | null;
  price: number; prev: number | null; time: string | null; open: boolean;
  bars: [string, number][];
};

const HOSTS = ['https://query1.finance.yahoo.com', 'https://query2.finance.yahoo.com'];
const SYMBOL = /^[A-Z0-9][A-Z0-9.\-^=]{0,14}$/;

async function live(symbol: string): Promise<LiveQuote> {
  let last: unknown;
  for (const host of HOSTS) {
    try {
      const response = await fetch(`${host}/v8/finance/chart/${encodeURIComponent(symbol)}?range=1d&interval=5m`, {
        headers: { 'User-Agent': 'Mozilla/5.0 (compatible; Get-ly/1.0)', Accept: 'application/json' },
        signal: AbortSignal.timeout(8000)
      });
      if (!response.ok) throw new Error(String(response.status));
      const result = (await response.json())?.chart?.result?.[0];
      const meta = result?.meta;
      if (!meta?.regularMarketPrice) throw new Error('no price');
      const times: number[] = result.timestamp || [];
      const closes: (number | null)[] = result.indicators?.quote?.[0]?.close || [];
      const bars = times
        .map((t, i) => [new Date(t * 1000).toISOString(), closes[i]] as [string, number | null])
        .filter((row): row is [string, number] => typeof row[1] === 'number' && row[1] > 0);
      const now = Date.now() / 1000;
      const session = meta.currentTradingPeriod?.regular;
      const traded = Number(meta.regularMarketTime) || 0;
      return {
        symbol,
        name: meta.longName || meta.shortName || null,
        type: meta.instrumentType || null,
        currency: meta.currency || null,
        price: meta.regularMarketPrice,
        prev: meta.previousClose ?? meta.chartPreviousClose ?? null,
        time: traded ? new Date(traded * 1000).toISOString() : null,
        open: Boolean(session && now >= session.start && now < session.end && now - traded < 15 * 60),
        bars
      };
    } catch (err) {
      last = err;
    }
  }
  throw last;
}

export default async function handler(req: NextApiRequest, res: NextApiResponse) {
  if (await overLimit(req, res, 'finance:live', 60)) return;
  const symbols = Array.from(new Set(String(req.query.symbols || '').toUpperCase().split(',').map((s) => s.trim()).filter(Boolean)));
  if (!symbols.length || symbols.length > 30 || symbols.some((s) => !SYMBOL.test(s))) {
    return res.status(400).json({ error: 'Send up to 30 tickers, for example ?symbols=VTI,AGG' });
  }

  const results = await Promise.allSettled(symbols.map(live));
  const quotes: Record<string, LiveQuote> = {};
  const missing: string[] = [];
  results.forEach((r, i) => (r.status === 'fulfilled' ? (quotes[symbols[i]] = r.value) : missing.push(symbols[i])));

  res.setHeader('Cache-Control', missing.length ? 's-maxage=15' : 's-maxage=30, stale-while-revalidate=30');
  res.status(200).json({ quotes, missing, fetched_at: new Date().toISOString() });
}
