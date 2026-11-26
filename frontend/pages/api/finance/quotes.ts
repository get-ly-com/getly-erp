import type { NextApiRequest, NextApiResponse } from 'next';
import { overLimit } from '@/lib/serverDb';

// Prices and one year of daily history for up to 30 tickers, from Yahoo Finance's public chart
// endpoint (no key). History uses prices adjusted for dividends and splits, so returns include
// income. Each ticker is fetched on its own; any that fail are listed in `missing`.
// Vercel's edge cache keeps a copy for 5 minutes.

export type Quote = {
  symbol: string; name: string | null; type: string | null; currency: string | null;
  price: number; prev: number | null; time: string | null;
  history: [string, number][];
};

const HOSTS = ['https://query1.finance.yahoo.com', 'https://query2.finance.yahoo.com'];
const SYMBOL = /^[A-Z0-9][A-Z0-9.\-^=]{0,14}$/;

async function quote(symbol: string, range: string): Promise<Quote> {
  let last: unknown;
  for (const host of HOSTS) {
    try {
      const response = await fetch(`${host}/v8/finance/chart/${encodeURIComponent(symbol)}?range=${range}&interval=1d&events=div,split`, {
        headers: { 'User-Agent': 'Mozilla/5.0 (compatible; Get-ly/1.0)', Accept: 'application/json' },
        signal: AbortSignal.timeout(8000)
      });
      if (!response.ok) throw new Error(String(response.status));
      const result = (await response.json())?.chart?.result?.[0];
      const meta = result?.meta;
      if (!meta?.regularMarketPrice) throw new Error('no price');
      const times: number[] = result.timestamp || [];
      const closes: (number | null)[] = result.indicators?.adjclose?.[0]?.adjclose || result.indicators?.quote?.[0]?.close || [];
      const raw: (number | null)[] = result.indicators?.quote?.[0]?.close || [];
      const history = times
        .map((t, i) => [new Date(t * 1000).toISOString().slice(0, 10), closes[i]] as [string, number | null])
        .filter((row): row is [string, number] => typeof row[1] === 'number' && row[1] > 0);
      const rawCloses = raw.filter((c): c is number => typeof c === 'number' && c > 0);
      return {
        symbol,
        name: meta.longName || meta.shortName || null,
        type: meta.instrumentType || null,
        currency: meta.currency || null,
        price: meta.regularMarketPrice,
        // The close before the latest trading day
        prev: rawCloses.length > 1 ? rawCloses[rawCloses.length - 2] : meta.chartPreviousClose ?? null,
        time: meta.regularMarketTime ? new Date(meta.regularMarketTime * 1000).toISOString() : null,
        history
      };
    } catch (err) {
      last = err;
    }
  }
  throw last;
}

export default async function handler(req: NextApiRequest, res: NextApiResponse) {
  if (await overLimit(req, res, 'finance:quotes', 60)) return;
  const symbols = Array.from(new Set(String(req.query.symbols || '').toUpperCase().split(',').map((s) => s.trim()).filter(Boolean)));
  const range = ['1mo', '6mo', '1y', '2y'].includes(String(req.query.range)) ? String(req.query.range) : '1y';
  if (!symbols.length || symbols.length > 30 || symbols.some((s) => !SYMBOL.test(s))) {
    return res.status(400).json({ error: 'Send up to 30 tickers, for example ?symbols=VTI,AGG' });
  }

  const results = await Promise.allSettled(symbols.map((s) => quote(s, range)));
  const quotes: Record<string, Quote> = {};
  const missing: string[] = [];
  results.forEach((r, i) => (r.status === 'fulfilled' ? (quotes[symbols[i]] = r.value) : missing.push(symbols[i])));

  res.setHeader('Cache-Control', missing.length ? 's-maxage=60' : 's-maxage=300, stale-while-revalidate=3600');
  res.status(200).json({ quotes, missing, fetched_at: new Date().toISOString() });
}
