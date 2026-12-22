// The sums behind Sales targets (migration 8900). Targets are always kept per month; quarters and years are ways of showing them.
export type Period = 'month' | 'quarter' | 'year';
export type Amount = number | null;
export type Settings = { default_period: Period; on_track_pct: number; at_risk_pct: number };
export type Status = 'on_track' | 'at_risk' | 'behind' | 'upcoming' | 'no_target';
export type Person = { user_id: string; email: string | null; member: boolean };
export type YearData = {
  year: number; today: string; currency: string; scope: 'team' | 'own'; can_edit: boolean; settings: Settings; people: Person[];
  targets: { user_id: string | null; month: number; amount: number }[];
  actuals: { user_id: string; month: number; paid: number; forecast: number; invoices: number }[];
  unassigned: { count: number; amount: number; invoices: { id: string; invoice_number: string; customer_name: string; invoice_date: string; amount: number }[] };
};
export type Cell = { target: number; paid: number; forecast: number; total: number; pct: number | null; status: Status };
export type Row = { id: string; name: string; cells: Cell[]; year: Cell };

export const TEAM = 'team';
export const STATUS_LABEL: Record<Status, string> = {
  on_track: 'On track', at_risk: 'At risk', behind: 'Behind', upcoming: 'Not started', no_target: 'No target'
};

const MONTHS = 12;
const SIZE: Record<Period, number> = { month: 1, quarter: 3, year: 12 };
const cents = (value: number) => Math.round(value * 100);
const sum = (values: number[]) => values.reduce((total, value) => total + cents(value), 0) / 100;
export const blankYear = (): Amount[] => Array(MONTHS).fill(null);

// 100 over 3 is 33.33, 33.33, 33.34: every cent is kept, and the last part takes what is left over
export const splitEvenly = (total: number, parts: number): number[] => {
  const all = cents(total);
  const each = Math.floor(all / parts);
  return Array.from({ length: parts }, (_, i) => (i === parts - 1 ? all - each * (parts - 1) : each) / 100);
};

const monthsOf = (period: Period, index: number) => Array.from({ length: SIZE[period] }, (_, i) => index * SIZE[period] + i);

export const periodCount = (period: Period) => MONTHS / SIZE[period];

export const periodLabels = (period: Period, year: number): string[] => {
  if (period === 'year') return [String(year)];
  if (period === 'quarter') return ['Q1', 'Q2', 'Q3', 'Q4'];
  return Array.from({ length: MONTHS }, (_, i) => new Date(year, i, 1).toLocaleDateString(undefined, { month: 'short' }));
};

export const sumMonths = (months: Amount[]): Amount => {
  const set = months.filter((value): value is number => value !== null);
  return set.length ? sum(set) : null;
};

export const toPeriods = (months: Amount[], period: Period): Amount[] =>
  Array.from({ length: periodCount(period) }, (_, i) => sumMonths(monthsOf(period, i).map((m) => months[m])));

// One cell of the grid changed: its months share the new amount evenly
export const setPeriod = (months: Amount[], period: Period, index: number, amount: Amount): Amount[] => {
  const inside = monthsOf(period, index);
  const parts = amount === null ? null : splitEvenly(amount, inside.length);
  return months.map((value, m) => (inside.includes(m) ? (parts ? parts[inside.indexOf(m)] : null) : value));
};

export const setYearTotal = (amount: Amount): Amount[] => (amount === null ? blankYear() : splitEvenly(amount, MONTHS));

export const parseAmount = (text: string): Amount | undefined => {
  if (!text.trim()) return null;
  // Commas only between thousands: 1500,50 or 1.500,50 is refused, never read as another number
  const plain = text.trim();
  if (!/^(\d+|\d{1,3}([ ,]\d{3})+)(\.\d{1,2})?$/.test(plain)) return undefined;
  const value = Number(plain.replace(/[ ,]/g, ''));
  return value < 1e12 ? value : undefined;
};

// Shown the way it can be typed back
export const showAmount = (value: Amount): string => (value === null ? '' : value.toLocaleString('en-US', { maximumFractionDigits: 2 }));

// How much of a month's target should be in by today: all of a past month, none of a future one, a share of this one
const elapsedShare = (year: number, month: number, today: string) => {
  const [y, m, d] = today.split('-').map(Number);
  if (year !== y) return year < y ? 1 : 0;
  if (month !== m) return month < m ? 1 : 0;
  return d / new Date(y, m, 0).getDate();
};

export const statusOf = (total: number, target: number, due: number, settings: Settings): Status => {
  if (target <= 0) return 'no_target';
  if (total >= target) return 'on_track';
  if (due <= 0) return 'upcoming';
  const pct = (total / due) * 100;
  return pct >= settings.on_track_pct ? 'on_track' : pct >= settings.at_risk_pct ? 'at_risk' : 'behind';
};

type MonthRow = { target: number; paid: number; forecast: number };

const cellFor = (rows: MonthRow[], months: number[], data: YearData): Cell => {
  const inside = months.map((m) => rows[m]);
  const target = sum(inside.map((row) => row.target));
  const paid = sum(inside.map((row) => row.paid));
  const forecast = sum(inside.map((row) => row.forecast));
  const total = sum([paid, forecast]);
  const due = months.reduce((all, m) => all + rows[m].target * elapsedShare(data.year, m + 1, data.today), 0);
  return { target, paid, forecast, total, pct: target > 0 ? (total / target) * 100 : null, status: statusOf(total, target, due, data.settings) };
};

const rowFor = (id: string, name: string, rows: MonthRow[], period: Period, data: YearData): Row => ({
  id, name,
  cells: Array.from({ length: periodCount(period) }, (_, i) => cellFor(rows, monthsOf(period, i), data)),
  year: cellFor(rows, monthsOf('year', 0), data)
});

export const nameOf = (person?: Person) => (person?.member && person.email) || (person?.email ? `${person.email} (left)` : 'Former member');

const emptyMonths = (): MonthRow[] => Array.from({ length: MONTHS }, () => ({ target: 0, paid: 0, forecast: 0 }));

// One row per person with a target or a sale, and the whole team. The company's own target wins over adding people up.
export const buildReport = (data: YearData, period: Period): { team: Row; people: Row[]; hasCompanyTarget: boolean } => {
  const byPerson = new Map(data.people.map((person) => [person.user_id, emptyMonths()]));
  const used = new Set<string>();
  const company: Amount[] = blankYear();
  data.targets.forEach(({ user_id, month, amount }) => {
    if (user_id === null) { company[month - 1] = Number(amount); return; }
    const rows = byPerson.get(user_id);
    if (rows) { rows[month - 1].target = Number(amount); used.add(user_id); }
  });
  data.actuals.forEach(({ user_id, month, paid, forecast }) => {
    const rows = byPerson.get(user_id);
    if (rows) { rows[month - 1].paid = Number(paid); rows[month - 1].forecast = Number(forecast); used.add(user_id); }
  });
  const shown = data.people.filter(({ user_id }) => used.has(user_id));
  const teamMonths = emptyMonths().map((_, m) => {
    const inMonth = shown.map(({ user_id }) => byPerson.get(user_id)![m]);
    return {
      target: company[m] ?? sum(inMonth.map((row) => row.target)),
      paid: sum(inMonth.map((row) => row.paid)),
      forecast: sum(inMonth.map((row) => row.forecast))
    };
  });
  return {
    team: rowFor(TEAM, 'Whole team', teamMonths, period, data),
    people: shown.map((person) => rowFor(person.user_id, nameOf(person), byPerson.get(person.user_id)!, period, data)),
    hasCompanyTarget: company.some((amount) => amount !== null)
  };
};

// Which period today falls in, or null when another year is open
export const currentPeriod = (data: YearData, period: Period): number | null => {
  const [year, month] = data.today.split('-').map(Number);
  return year === data.year ? Math.floor((month - 1) / SIZE[period]) : null;
};

// The grid, keyed by person id, with '' for the whole company
export const gridFrom = (data: YearData): Record<string, Amount[]> => {
  const grid: Record<string, Amount[]> = { '': blankYear() };
  data.targets.forEach(({ user_id, month, amount }) => {
    const key = user_id || '';
    grid[key] = (grid[key] || blankYear()).map((value, m) => (m === month - 1 ? Number(amount) : value));
  });
  return grid;
};

// Only the rows that changed, so saving never touches (or undoes) anyone else's targets. A row taken out is sent as blank.
export const changedRows = (data: YearData, grid: Record<string, Amount[]>): { user_id: string | null; months: Amount[] }[] => {
  const before = gridFrom(data);
  return Array.from(new Set([...Object.keys(before), ...Object.keys(grid)]))
    .map((id) => ({ id, from: before[id] || blankYear(), to: grid[id] || blankYear() }))
    .filter(({ from, to }) => from.some((value, m) => value !== to[m]))
    .map(({ id, to }) => ({ user_id: id || null, months: to }));
};
