import type { NextApiRequest, NextApiResponse } from 'next';
import { overLimit } from '@/lib/serverDb';

// Live data for the Fixed income screens, from free public sources that need no key:
//   Yield curve     US Treasury daily par yield curve (home.treasury.gov), this year and last, so
//                   the screen can show today, the day before, about a month ago and about a year ago
//   Credit spreads  ICE BofA option-adjusted spreads published by FRED (St. Louis Fed)
// Each source is fetched on its own, so one being down still leaves the other. Vercel's edge cache
// keeps a copy for 30 minutes; both only update once a day.

export type CurveDay = { date: string; points: { tenor: string; yld: number }[] };
export type Spread = { id: string; label: string; date: string; oas: number; change: number; min: number; max: number; history: [string, number][] };

const LABEL: Record<string, string> = {
  '1 Mo': '1M', '1.5 Month': '1.5M', '2 Mo': '2M', '3 Mo': '3M', '4 Mo': '4M', '6 Mo': '6M', '1 Yr': '1Y',
  '2 Yr': '2Y', '3 Yr': '3Y', '5 Yr': '5Y', '7 Yr': '7Y', '10 Yr': '10Y', '20 Yr': '20Y', '30 Yr': '30Y'
};
const SERIES = [
  { id: 'BAMLC0A0CM', label: 'Investment grade' },
  { id: 'BAMLC0A1CAAA', label: 'AAA' },
  { id: 'BAMLC0A4CBBB', label: 'BBB' },
  { id: 'BAMLH0A0HYM2', label: 'High yield' }
];

const text = async (url: string) => {
  const response = await fetch(url, { headers: { Accept: 'text/csv' }, signal: AbortSignal.timeout(9000) });
  if (!response.ok) throw new Error(`${response.status}`);
  return response.text();
};
const day = (date: Date) => date.toISOString().slice(0, 10);

async function curveYear(year: number): Promise<CurveDay[]> {
  const csv = await text(`https://home.treasury.gov/resource-center/data-chart-center/interest-rates/daily-treasury-rates.csv/${year}/all?type=daily_treasury_yield_curve&field_tdr_date_value=${year}&page&_format=csv`);
  const lines = csv.trim().split(/\r?\n/);
  const head = lines[0].split(',').map((h) => h.replace(/"/g, '').trim());
  return lines.slice(1).map((line) => {
    const cells = line.split(',');
    const [m, d, y] = cells[0].split('/');
    // Blank cells (a tenor not published that day) are left out rather than read as zero
    const points = head.map((h, i) => ({ tenor: LABEL[h], yld: cells[i]?.trim() ? Number(cells[i]) : NaN }))
      .filter((p) => p.tenor && Number.isFinite(p.yld) && p.yld > 0);
    return { date: `${y}-${m}-${d}`, points };
  }).filter((c) => c.points.length > 5);
}

// The latest curve, the one before it, and the last ones on or before a month and a year earlier
async function curves() {
  const year = new Date().getUTCFullYear();
  const [now, last] = await Promise.allSettled([curveYear(year), curveYear(year - 1)]);
  const all = [...(now.status === 'fulfilled' ? now.value : []), ...(last.status === 'fulfilled' ? last.value : [])]
    .sort((a, b) => (a.date < b.date ? 1 : -1));
  if (!all.length) throw new Error('no curve');
  const latest = all[0];
  const onOrBefore = (date: string) => all.find((c) => c.date <= date) || null;
  const back = (months: number) => {
    const d = new Date(`${latest.date}T00:00:00Z`);
    d.setUTCMonth(d.getUTCMonth() - months);
    return onOrBefore(day(d));
  };
  return { latest, previous: all[1] || null, month: back(1), year: back(12) };
}

async function spread(id: string, label: string): Promise<Spread> {
  const from = new Date(Date.now() - 372 * 86400000);
  const csv = await text(`https://fred.stlouisfed.org/graph/fredgraph.csv?id=${id}&cosd=${day(from)}`);
  const history = csv.trim().split(/\r?\n/).slice(1)
    .map((line) => line.split(','))
    .map(([d, v]) => [d, Number(v) * 100] as [string, number]) // percent to basis points
    .filter(([d, v]) => /^\d{4}-\d{2}-\d{2}$/.test(d) && Number.isFinite(v) && v > 0);
  if (history.length < 2) throw new Error('no data');
  const values = history.map(([, v]) => v);
  const [date, oas] = history[history.length - 1];
  return { id, label, date, oas, change: oas - history[history.length - 2][1], min: Math.min(...values), max: Math.max(...values), history };
}

export default async function handler(req: NextApiRequest, res: NextApiResponse) {
  if (await overLimit(req, res, 'finance:bonds', 60)) return;
  const [curveResult, ...spreadResults] = await Promise.allSettled([curves(), ...SERIES.map((s) => spread(s.id, s.label))]);
  const spreads = spreadResults.filter((r): r is PromiseFulfilledResult<Spread> => r.status === 'fulfilled').map((r) => r.value);
  const errors: string[] = [];
  if (curveResult.status === 'rejected') errors.push('Treasury yields');
  if (spreads.length < SERIES.length) errors.push(spreads.length ? 'some credit spreads' : 'Credit spreads');

  res.setHeader('Cache-Control', errors.length ? 's-maxage=120' : 's-maxage=1800, stale-while-revalidate=86400');
  res.status(200).json({
    curves: curveResult.status === 'fulfilled' ? curveResult.value : null,
    spreads,
    errors,
    fetched_at: new Date().toISOString()
  });
}
