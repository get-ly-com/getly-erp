// Turns what a tile's source returns (analytics.run_report or planning.ask, through
// analytics.run_tile) into one shape the dashboard tiles and the scheduled emails both draw from.
// No browser or server only code here, so the page and the email route share it.

export type TileKind = 'kpi' | 'line' | 'bar' | 'table';
export type TileSize = 'small' | 'medium' | 'large';
export type Column = { key: string; label: string; kind?: string };
export type Shaped = {
  kpi: { value: number | null; label: string; note: string };
  points: { label: string; value: number }[];
  overTime: boolean;
  columns: Column[];
  rows: Record<string, any>[];
  money: boolean;
  currency: string;
  source: string;
  // Report tiles only: the field this tile groups by, every field its data can be filtered on,
  // and the page filters that actually narrowed it
  groupKey: string | null;
  groupLabel: string;
  groupsAvailable: string[];
  picked: Pick[];
};
export type Pick = { group: string; value: string; label?: string };

export const KINDS: { key: TileKind; label: string }[] = [
  { key: 'kpi', label: 'One number' },
  { key: 'line', label: 'Line chart' },
  { key: 'bar', label: 'Bar chart' },
  { key: 'table', label: 'Table' }
];

export const SIZES: { key: TileSize; label: string }[] = [
  { key: 'small', label: 'Small' },
  { key: 'medium', label: 'Medium' },
  { key: 'large', label: 'Full width' }
];

export const TILE_PERIODS = [
  { id: 'saved', name: 'As saved' },
  { id: 'month', name: 'This month' },
  { id: 'last_month', name: 'Last month' },
  { id: 'quarter', name: 'This quarter' },
  { id: 'year', name: 'This year' },
  { id: '12', name: 'Last 12 months' }
];

const MONTHS = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
export const shortMonth = (iso: string) => {
  const [y, m] = String(iso).slice(0, 7).split('-');
  return `${MONTHS[Number(m) - 1] || m} ${String(y).slice(2)}`;
};

const num = (v: any) => (v === null || v === undefined || v === '' || Number.isNaN(Number(v)) ? null : Number(v));
const isNumeric = (kind?: string) => kind === 'money' || kind === 'number' || kind === 'int' || kind === 'percent' || kind === 'hours';
const humanize = (key: string) => key.replace(/_/g, ' ').replace(/^\w/, (c) => c.toUpperCase());

const KPI_KEYS = ['total', 'value', 'cash', 'revenue', 'profit', 'weighted', 'runway_months'];

export function shape(result: any): Shaped | null {
  if (!result || !result.data) return null;
  const d = result.data;
  if (result.type === 'report') {
    const groups: any[] = d.result?.groups || [];
    const cells: any[] = d.result?.cells || [];
    const months: string[] = d.months || [];
    let points: { label: string; value: number }[];
    let overTime = false;
    if (d.by_month && months.length) {
      overTime = true;
      points = months.map((month) => {
        const inMonth = cells.filter((c) => c.month === month);
        const records = inMonth.reduce((s, c) => s + Number(c.records), 0);
        const value = d.average
          ? (records ? inMonth.reduce((s, c) => s + Number(c.value) * Number(c.records), 0) / records : 0)
          : inMonth.reduce((s, c) => s + Number(c.value), 0);
        return { label: shortMonth(month), value };
      });
    } else {
      points = groups.map((g) => ({ label: String(g.label), value: Number(g.value || 0) }));
    }
    return {
      kpi: {
        value: num(d.result?.total?.value),
        label: `${d.measure}${d.filter ? ` · ${d.filter}` : ''}`,
        note: `${Number(d.result?.total?.records || 0).toLocaleString('en-US')} records${d.from ? ` · ${d.from} to ${d.to}` : ''}`
      },
      points,
      overTime,
      columns: [
        { key: 'label', label: d.group || 'Group' },
        { key: 'value', label: d.measure, kind: d.money ? 'money' : 'number' },
        { key: 'records', label: 'Records', kind: 'int' }
      ],
      rows: groups.map((g) => ({ label: g.label, value: num(g.value), records: Number(g.records) })),
      money: !!d.money,
      currency: d.currency || 'USD',
      source: `${d.dataset}${d.from ? `, ${d.from} to ${d.to}` : ''}`,
      groupKey: d.group_key && d.group_key !== 'none' ? d.group_key : null,
      groupLabel: d.group || '',
      groupsAvailable: d.groups_available || [],
      picked: d.picked || []
    };
  }

  // A catalogue question
  const columns: Column[] = d.columns || [];
  const rows: any[] = d.rows || [];
  const labelCol = columns.find((c) => !isNumeric(c.kind) && c.kind !== 'date') || columns[0];
  const valueCol = columns.find((c) => c.kind === 'money') || columns.find((c) => isNumeric(c.kind))
    || columns.find((c) => rows.length > 0 && rows.every((r) => num(r[c.key]) !== null));
  const summary = d.summary || {};
  const kpiKey = KPI_KEYS.find((k) => num(summary[k]) !== null) || Object.keys(summary).find((k) => num(summary[k]) !== null);
  const kpiValue = kpiKey ? num(summary[kpiKey]) : valueCol ? rows.reduce((s, r) => s + (num(r[valueCol.key]) || 0), 0) : rows.length;
  const moneyKpi = kpiKey ? !/months|count|items|invoices|bills|deals|periods/.test(kpiKey) : valueCol?.kind === 'money';
  const overTime = !!labelCol && labelCol.key === 'period';
  return {
    kpi: {
      value: kpiValue,
      label: kpiKey && kpiKey !== 'total' ? humanize(kpiKey) : valueCol ? `${valueCol.label}, total` : 'Rows',
      note: d.params?.from ? `${d.params.from} to ${d.params.to}` : d.title || ''
    },
    points: labelCol && valueCol ? rows.map((r) => ({ label: String(r[labelCol.key] ?? ''), value: num(r[valueCol.key]) || 0 })) : [],
    overTime,
    columns,
    rows,
    money: !!moneyKpi,
    currency: d.base || 'USD',
    source: d.source || d.title || '',
    groupKey: null,
    groupLabel: '',
    groupsAvailable: [],
    picked: []
  };
}

export const formatValue = (value: number | null | undefined, money: boolean, currency: string) => {
  if (value === null || value === undefined || Number.isNaN(Number(value))) return '—';
  if (money) {
    try {
      return new Intl.NumberFormat('en-US', { style: 'currency', currency, maximumFractionDigits: Math.abs(value) >= 1000 ? 0 : 2 }).format(value);
    } catch {
      return Number(value).toLocaleString('en-US', { maximumFractionDigits: 2 });
    }
  }
  return Number(value).toLocaleString('en-US', { maximumFractionDigits: 2 });
};

export const formatCell = (value: any, kind: string | undefined, currency: string) => {
  if (value === null || value === undefined || value === '') return '—';
  if (kind === 'money') return formatValue(Number(value), true, currency);
  if (isNumeric(kind)) return formatValue(Number(value), false, currency);
  if (kind === 'date') return String(value).slice(0, 10);
  return String(value);
};

// Round numbers for a chart axis, starting from zero unless something is below it
export function niceTicks(min: number, max: number, count = 4) {
  const lo = Math.min(0, min);
  const hi = Math.max(0, max);
  const span = hi - lo || 1;
  const raw = span / count;
  const power = 10 ** Math.floor(Math.log10(raw));
  const step = [1, 2, 2.5, 5, 10].map((m) => m * power).find((s) => s >= raw) || raw;
  const start = Math.floor(lo / step) * step;
  const end = Math.ceil(hi / step) * step;
  const ticks: number[] = [];
  for (let v = start; v <= end + step / 2; v += step) ticks.push(Number(v.toFixed(10)));
  return ticks;
}

export const compact = (value: number, money: boolean, currency: string) => {
  const abs = Math.abs(value);
  if (abs < 1000) return formatValue(value, money, currency);
  try {
    return new Intl.NumberFormat('en-US', { notation: 'compact', maximumFractionDigits: 1, ...(money ? { style: 'currency', currency } : {}) }).format(value);
  } catch {
    return value.toLocaleString('en-US');
  }
};

// CSV text with formula-looking text defused
const csvCell = (value: any) => {
  if (value === null || value === undefined) return '';
  let text = String(value);
  if (typeof value === 'string' && /^[=+\-@\t\r]/.test(text)) text = `'${text}`;
  return /[",\n\r]/.test(text) ? `"${text.replace(/"/g, '""')}"` : text;
};
export const toCsv = (s: Shaped) =>
  [s.columns.map((c) => c.label), ...s.rows.map((r) => s.columns.map((c) => r[c.key]))].map((row) => row.map(csvCell).join(',')).join('\r\n');
