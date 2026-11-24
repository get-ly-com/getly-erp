import type { NextApiRequest, NextApiResponse } from 'next';
import { overLimit } from '@/lib/serverDb';

// Listed option quotes for one ticker from Yahoo Finance's public options endpoint (no key).
// Yahoo wants a session cookie and a "crumb" token, which we pick up once and reuse for an hour.
//   ?symbol=AAPL                 expiries spread from about a week to two years (for the smile and term structure)
//   ?symbol=AAPL&target=2027-02-19  just the listed expiry nearest that date (for pricing one contract)
// Strikes are limited to 50% to 160% of the share price. Vercel's edge cache keeps a copy for 5 minutes.

export type OptionQuote = { strike: number; bid: number | null; ask: number | null; last: number | null; iv: number | null; volume: number | null; oi: number | null };
export type Chain = { expiry: string; calls: OptionQuote[]; puts: OptionQuote[] };
export type OptionsResponse = {
  symbol: string; spot: number; currency: string | null; time: string | null; dividendYield: number | null;
  expirations: string[]; chains: Chain[]; fetched_at: string;
};

const UA = 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/124 Safari/537.36';
const SYMBOL = /^[A-Z0-9][A-Z0-9.\-^=]{0,14}$/;
// Days out for the expiries we sample when building the term structure
const SPREAD = [7, 14, 30, 60, 90, 180, 270, 365, 540, 730];

let session: { cookie: string; crumb: string; at: number } | null = null;

async function getSession(fresh = false) {
  if (!fresh && session && Date.now() - session.at < 3600000) return session;
  const first = await fetch('https://fc.yahoo.com', { headers: { 'User-Agent': UA }, redirect: 'manual', signal: AbortSignal.timeout(8000) });
  const raw = typeof (first.headers as any).getSetCookie === 'function' ? (first.headers as any).getSetCookie() as string[] : [first.headers.get('set-cookie') || ''];
  const cookie = raw.map((c) => c.split(';')[0]).filter(Boolean).join('; ');
  if (!cookie) throw new Error('no cookie');
  const crumbResponse = await fetch('https://query2.finance.yahoo.com/v1/test/getcrumb', { headers: { 'User-Agent': UA, Cookie: cookie }, signal: AbortSignal.timeout(8000) });
  const crumb = (await crumbResponse.text()).trim();
  if (!crumbResponse.ok || !crumb || crumb.includes('{') || crumb.length > 40) throw new Error('no crumb');
  session = { cookie, crumb, at: Date.now() };
  return session;
}

async function chain(symbol: string, date?: number) {
  for (let attempt = 0; attempt < 2; attempt += 1) {
    const s = await getSession(attempt > 0);
    const url = `https://query2.finance.yahoo.com/v7/finance/options/${encodeURIComponent(symbol)}?crumb=${encodeURIComponent(s.crumb)}${date ? `&date=${date}` : ''}`;
    const response = await fetch(url, { headers: { 'User-Agent': UA, Cookie: s.cookie, Accept: 'application/json' }, signal: AbortSignal.timeout(8000) });
    if (response.status === 401 || response.status === 403) continue;
    if (!response.ok) throw new Error(String(response.status));
    const result = (await response.json())?.optionChain?.result?.[0];
    if (!result) throw new Error('no chain');
    return result;
  }
  throw new Error('unauthorised');
}

const day = (seconds: number) => new Date(seconds * 1000).toISOString().slice(0, 10);
const num = (v: unknown) => (typeof v === 'number' && Number.isFinite(v) ? v : null);

function quotes(list: any[], spot: number): OptionQuote[] {
  return (list || [])
    .filter((o) => o.strike >= spot * 0.5 && o.strike <= spot * 1.6)
    .map((o) => ({
      strike: o.strike, bid: num(o.bid), ask: num(o.ask), last: num(o.lastPrice),
      iv: num(o.impliedVolatility), volume: num(o.volume), oi: num(o.openInterest)
    }));
}

export default async function handler(req: NextApiRequest, res: NextApiResponse) {
  if (await overLimit(req, res, 'finance:options', 60)) return;
  const symbol = String(req.query.symbol || '').trim().toUpperCase();
  if (!SYMBOL.test(symbol)) return res.status(400).json({ error: 'Send a ticker, for example ?symbol=AAPL' });
  const target = /^\d{4}-\d{2}-\d{2}$/.test(String(req.query.target || '')) ? String(req.query.target) : null;

  try {
    const first = await chain(symbol);
    const quote = first.quote || {};
    const spot = Number(quote.regularMarketPrice);
    const dates: number[] = first.expirationDates || [];
    if (!spot || !dates.length) return res.status(404).json({ error: `No listed options for ${symbol}` });

    const now = Date.now() / 1000;
    const nearest = (t: number) => dates.reduce((best, d) => (Math.abs(d - t) < Math.abs(best - t) ? d : best), dates[0]);
    const wanted = target
      ? [nearest(Date.parse(`${target}T00:00:00Z`) / 1000)]
      : Array.from(new Set(SPREAD.map((days) => nearest(now + days * 86400)))).sort((a, b) => a - b);

    const fetched = await Promise.allSettled(wanted.map((d) => (d === first.options?.[0]?.expirationDate ? Promise.resolve(first) : chain(symbol, d))));
    const chains: Chain[] = [];
    fetched.forEach((r, i) => {
      const o = r.status === 'fulfilled' ? r.value.options?.[0] : null;
      if (o) chains.push({ expiry: day(wanted[i]), calls: quotes(o.calls, spot), puts: quotes(o.puts, spot) });
    });

    // Yahoo gives dividendYield in percent; trailingAnnualDividendYield as a fraction
    const dividendYield = typeof quote.dividendYield === 'number' ? quote.dividendYield / 100
      : typeof quote.trailingAnnualDividendYield === 'number' ? quote.trailingAnnualDividendYield : null;

    res.setHeader('Cache-Control', 's-maxage=300, stale-while-revalidate=1800');
    const body: OptionsResponse = {
      symbol, spot, currency: quote.currency || null,
      time: quote.regularMarketTime ? new Date(quote.regularMarketTime * 1000).toISOString() : null,
      dividendYield, expirations: dates.map(day), chains, fetched_at: new Date().toISOString()
    };
    res.status(200).json(body);
  } catch {
    res.setHeader('Cache-Control', 's-maxage=60');
    res.status(502).json({ error: 'Option quotes aren’t available right now' });
  }
}
