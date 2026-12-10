export type Compare = 'none' | 'previous' | 'last_year';
export type Preset = 'this_month' | 'last_month' | 'this_quarter' | 'last_quarter' | 'this_year' | 'last_year';
export type Range = { from: string; to: string };

const DAY = 86400000;
const parts = (date: string) => date.split('-').map(Number) as [number, number, number];
const utc = (date: string) => {
  const [y, m, d] = parts(date);
  return Date.UTC(y, m - 1, d);
};
const iso = (time: number) => new Date(time).toISOString().slice(0, 10);
// month is zero based and may run outside 0..11; day 0 is the last day of the month before
const on = (year: number, month: number, day: number) => iso(Date.UTC(year, month, day));
const isMonthEnd = (date: string) => parts(iso(utc(date) + DAY))[2] === 1;

const yearBefore = (date: string) => {
  const [y, m, d] = parts(date);
  const lastDay = parts(on(y - 1, m, 0))[2];
  return on(y - 1, m - 1, isMonthEnd(date) ? lastDay : Math.min(d, lastDay));
};

export function comparisonRange(from: string, to: string, compare: Exclude<Compare, 'none'>): Range {
  if (compare === 'last_year') return { from: yearBefore(from), to: yearBefore(to) };
  const [fy, fm, fd] = parts(from);
  const [ty, tm] = parts(to);
  if (fd === 1 && isMonthEnd(to)) {
    const months = (ty - fy) * 12 + (tm - fm) + 1;
    return { from: on(fy, fm - 1 - months, 1), to: on(fy, fm - 1, 0) };
  }
  const length = utc(to) - utc(from);
  const end = utc(from) - DAY;
  return { from: iso(end - length), to: iso(end) };
}

export function comparisonDate(asOf: string, compare: Exclude<Compare, 'none'>): string {
  if (compare === 'last_year') return yearBefore(asOf);
  const [y, m] = parts(asOf);
  return on(y, m - 1, 0);
}

export function presetRange(preset: Preset, today: string): Range {
  const [y, m] = parts(today);
  const month = m - 1;
  const quarter = month - (month % 3);
  switch (preset) {
    case 'this_month': return { from: on(y, month, 1), to: today };
    case 'last_month': return { from: on(y, month - 1, 1), to: on(y, month, 0) };
    case 'this_quarter': return { from: on(y, quarter, 1), to: today };
    case 'last_quarter': return { from: on(y, quarter - 3, 1), to: on(y, quarter, 0) };
    case 'this_year': return { from: on(y, 0, 1), to: today };
    case 'last_year': return { from: on(y - 1, 0, 1), to: on(y - 1, 11, 31) };
  }
}

// Account lines of the current period, with the other period's amount beside each one
export function mergeRows(current: any[], previous: any[]) {
  const key = (row: any) => row.account_id || row.code || row.name;
  const before = new Map(previous.map((row) => [key(row), row]));
  const rows = current.map((row) => ({ ...row, previous: Number(before.get(key(row))?.amount || 0) }));
  const seen = new Set(current.map(key));
  previous.forEach((row) => {
    if (!seen.has(key(row))) rows.push({ ...row, amount: 0, previous: Number(row.amount) });
  });
  return rows.sort((a, b) => String(a.code || a.name).localeCompare(String(b.code || b.name)));
}
