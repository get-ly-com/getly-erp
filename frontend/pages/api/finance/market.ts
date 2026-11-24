import type { NextApiRequest, NextApiResponse } from 'next';
import { overLimit } from '@/lib/serverDb';

// Live market data for the Treasury screens, from free public sources that need no key:
//   FX rates     European Central Bank reference rates, through Frankfurter (api.frankfurter.dev)
//   Yield curve  US Treasury daily par yield curve (home.treasury.gov)
//   SOFR         New York Fed (markets.newyorkfed.org)
// Each source is fetched on its own, so one being down still leaves the others. Vercel's edge
// cache keeps a copy for 30 minutes; these sources only update once a day.

type Curve = { date: string; points: { tenor: string; yld: number; change: number }[] };

const TENORS = ['1 Mo', '3 Mo', '6 Mo', '1 Yr', '2 Yr', '3 Yr', '5 Yr', '7 Yr', '10 Yr', '20 Yr', '30 Yr'];
const LABEL: Record<string, string> = { '1 Mo': '1M', '3 Mo': '3M', '6 Mo': '6M', '1 Yr': '1Y', '2 Yr': '2Y', '3 Yr': '3Y', '5 Yr': '5Y', '7 Yr': '7Y', '10 Yr': '10Y', '20 Yr': '20Y', '30 Yr': '30Y' };

const get = async (url: string) => {
  const response = await fetch(url, { headers: { Accept: 'application/json, text/csv' }, signal: AbortSignal.timeout(8000) });
  if (!response.ok) throw new Error(`${response.status}`);
  return response;
};

const day = (date: Date) => date.toISOString().slice(0, 10);

async function fx(base: string) {
  const start = new Date(Date.now() - 35 * 86400000);
  const data = await (await get(`https://api.frankfurter.dev/v1/${day(start)}..?base=${base}`)).json();
  const dates = Object.keys(data.rates || {}).sort();
  if (!dates.length) throw new Error('no rates');
  const latest = data.rates[dates[dates.length - 1]];
  const first = data.rates[dates[0]];
  const change30: Record<string, number> = {};
  const history: Record<string, number[]> = {};
  for (const ccy of Object.keys(latest)) {
    // Change in the value of the foreign currency against the base, so a rise means it got stronger
    if (first[ccy]) change30[ccy] = (first[ccy] / latest[ccy] - 1) * 100;
    history[ccy] = dates.map((d) => data.rates[d][ccy]).filter(Boolean);
  }
  return { base, date: dates[dates.length - 1], from: dates[0], rates: latest as Record<string, number>, change30, history };
}

async function curve(): Promise<Curve> {
  for (const year of [new Date().getUTCFullYear(), new Date().getUTCFullYear() - 1]) {
    const url = `https://home.treasury.gov/resource-center/data-chart-center/interest-rates/daily-treasury-rates.csv/${year}/all?type=daily_treasury_yield_curve&field_tdr_date_value=${year}&page&_format=csv`;
    const text = await (await get(url)).text();
    const lines = text.trim().split(/\r?\n/);
    if (lines.length < 3) continue;
    const head = lines[0].split(',').map((h) => h.replace(/"/g, '').trim());
    const today = lines[1].split(',');
    const before = lines[2].split(',');
    const points = TENORS.filter((t) => head.includes(t)).map((t) => {
      const i = head.indexOf(t);
      const yld = Number(today[i]);
      return { tenor: LABEL[t], yld, change: Number.isFinite(Number(before[i])) ? yld - Number(before[i]) : 0 };
    }).filter((p) => Number.isFinite(p.yld) && p.yld > 0);
    const [m, d, y] = today[0].split('/');
    return { date: `${y}-${m}-${d}`, points };
  }
  throw new Error('no curve');
}

// The New York Fed publishes SOFR; FRED republishes the same figure and is the backup when the
// Fed's API is down. FRED is fetched without a browser User-Agent, which it can stall on.
async function sofr() {
  try {
    const data = await (await get('https://markets.newyorkfed.org/api/rates/secured/sofr/last/1.json')).json();
    const row = data?.refRates?.[0];
    if (row) return { rate: Number(row.percentRate), date: row.effectiveDate as string, source: 'New York Fed' };
  } catch {
    // fall through to FRED
  }
  const from = new Date(Date.now() - 20 * 86400000).toISOString().slice(0, 10);
  const response = await fetch(`https://fred.stlouisfed.org/graph/fredgraph.csv?id=SOFR&cosd=${from}`, { signal: AbortSignal.timeout(8000) });
  if (!response.ok) throw new Error(String(response.status));
  const rows = (await response.text()).trim().split(/\r?\n/).slice(1).map((l) => l.split(',')).filter(([, v]) => Number.isFinite(Number(v)) && v !== '');
  const last = rows[rows.length - 1];
  if (!last) throw new Error('no SOFR');
  return { rate: Number(last[1]), date: last[0], source: 'FRED' };
}

export default async function handler(req: NextApiRequest, res: NextApiResponse) {
  if (await overLimit(req, res, 'finance:market', 60)) return;
  const base = String(req.query.base || 'USD').toUpperCase();
  if (!/^[A-Z]{3}$/.test(base)) return res.status(400).json({ error: 'Choose a three-letter currency' });

  const [fxResult, curveResult, sofrResult] = await Promise.allSettled([fx(base), curve(), sofr()]);
  const errors: string[] = [];
  if (fxResult.status === 'rejected') errors.push('FX rates');
  if (curveResult.status === 'rejected') errors.push('Treasury yields');
  if (sofrResult.status === 'rejected') errors.push('SOFR');

  res.setHeader('Cache-Control', errors.length ? 's-maxage=120' : 's-maxage=1800, stale-while-revalidate=86400');
  res.status(200).json({
    fx: fxResult.status === 'fulfilled' ? fxResult.value : null,
    curve: curveResult.status === 'fulfilled' ? curveResult.value : null,
    sofr: sofrResult.status === 'fulfilled' ? sofrResult.value : null,
    errors,
    fetched_at: new Date().toISOString()
  });
}
