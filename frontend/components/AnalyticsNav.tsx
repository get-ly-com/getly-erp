import Link from 'next/link';
import { useRouter } from 'next/router';
import { KeyboardEvent, ReactNode, useState } from 'react';
import a from '@/styles/analytics.module.css';

export const SECTIONS = [
  { name: 'Dashboard', path: '/dashboard/analytics' },
  { name: 'CEO view', path: '/dashboard/analytics/ceo' },
  { name: 'Business twin', path: '/dashboard/analytics/twin' },
  { name: 'CFO view', path: '/dashboard/analytics/cfo' },
  { name: 'COO view', path: '/dashboard/analytics/coo' },
  { name: 'Weekly review', path: '/dashboard/analytics/review' },
  { name: 'Reports', path: '/dashboard/analytics/reports' },
  { name: 'Your numbers', path: '/dashboard/analytics/uploads' },
  { name: 'At a glance', path: '/dashboard/analytics/at-a-glance' },
  { name: 'Saved KPIs', path: '/dashboard/analytics/kpis' },
  { name: 'Diagnostic', path: '/dashboard/analytics/diagnostic' },
  { name: 'Lead to cash', path: '/dashboard/analytics/flow' },
  { name: 'Customer profit', path: '/dashboard/analytics/customer-profit' },
  { name: 'Margin map', path: '/dashboard/analytics/margin-map' },
  { name: 'Cost cut', path: '/dashboard/analytics/cost-cut' },
  { name: 'Pricing', path: '/dashboard/analytics/pricing' },
  { name: 'Staff', path: '/dashboard/analytics/staff' },
  { name: 'Growth', path: '/dashboard/analytics/growth' },
  { name: 'Go-live', path: '/dashboard/analytics/go-live' },
  { name: 'Strategic Review', path: '/dashboard/analytics/strategic-review' },
  { name: 'Toolkit', path: '/dashboard/analytics/toolkit' },
  { name: 'Goals', path: '/dashboard/analytics/goals' },
  { name: 'History', path: '/dashboard/analytics/history' },
  { name: 'Time machine', path: '/dashboard/analytics/time-machine' },  { name: 'Alerts', path: '/dashboard/analytics/alerts' },
  { name: 'Plans', path: '/dashboard/analytics/plans' },
  { name: 'Variance', path: '/dashboard/analytics/variance' },
  { name: 'Forecast', path: '/dashboard/analytics/forecast' },
  { name: 'Process timing', path: '/dashboard/analytics/processes' }
];

export default function AnalyticsNav() {
  const { pathname } = useRouter();
  return (
    <nav className="subnav" aria-label="Analytics sections">
      {SECTIONS.map(({ name, path }) => {
        const on = pathname === path || (path !== '/dashboard/analytics' && pathname.startsWith(`${path}/`));
        return <Link key={path} href={path} className={on ? 'active' : ''} aria-current={on ? 'page' : undefined}>{name}</Link>;
      })}
    </nav>
  );
}

// Arrow keys, Home and End step through the points of a chart. Shared by every chart on these screens.
export const stepKey = (event: KeyboardEvent, at: number | null, count: number): number | null => {
  const now = at ?? -1;
  const next = event.key === 'ArrowRight' || event.key === 'ArrowDown' ? Math.min(count - 1, now + 1)
    : event.key === 'ArrowLeft' || event.key === 'ArrowUp' ? Math.max(0, now - 1)
      : event.key === 'Home' ? 0 : event.key === 'End' ? count - 1 : null;
  if (next === null) return null;
  event.preventDefault();
  return next;
};

// The plain table under a chart, for anyone who would rather read the numbers
export function ChartTable({ caption, head, rows }: { caption: string; head: string[]; rows: (string | number)[][] }) {
  if (!rows.length) return null;
  return (
    <details className={a.fallback}>
      <summary>Show as a table</summary>
      <div className="table-wrap">
        <table>
          <caption className="sr-only">{caption}</caption>
          <thead><tr>{head.map((h, n) => <th key={`${h}${n}`} className={n ? 'num' : ''}>{h}</th>)}</tr></thead>
          <tbody>{rows.map((r, i) => <tr key={i}>{r.map((c, n) => <td key={n} className={n ? 'num' : 'wrap'}>{c}</td>)}</tr>)}</tbody>
        </table>
      </div>
    </details>
  );
}

export type AttentionItem = { key: string; tone?: 'warn' | 'danger'; flag: string; text: ReactNode; action?: ReactNode };

// "What needs you next": a short list, each item with a word for its state (never colour alone) and a way to act.
export function Attention({ items, clear, title = 'Needs attention' }: { items: AttentionItem[]; clear: string; title?: string }) {
  return (
    <section className={`${a.attention} ${items.length ? '' : a.clear}`} aria-label={title}>
      <h2>{items.length ? `${title}: ${items.length}` : clear}</h2>
      {items.length > 0 && (
        <ul>
          {items.map((item) => (
            <li key={item.key}>
              <span className={`${a.flag} ${item.tone === 'danger' ? a.danger : ''}`}>{item.flag}</span>
              <span>{item.text}</span>
              {item.action}
            </li>
          ))}
        </ul>
      )}
    </section>
  );
}

// A plain date has no time zone, so dates are built from local parts
export const day = (date: Date) => new Date(date.getTime() - date.getTimezoneOffset() * 60000).toISOString().slice(0, 10);

// Whole calendar periods, so each one can be compared with the same stretch before it
export const PERIODS = [
  { id: 'month', name: 'This month', compare: 'last month' },
  { id: 'last_month', name: 'Last month', compare: 'the month before' },
  { id: 'quarter', name: 'This quarter', compare: 'last quarter' },
  { id: 'year', name: 'This year', compare: 'last year' },
  { id: '12', name: 'Last 12 months', compare: 'the 12 months before' },
  { id: 'custom', name: 'Choose dates', compare: 'the same number of days before' }
];

export const periodDates = (period: string): [string, string] => {
  const now = new Date();
  const year = now.getFullYear();
  const month = now.getMonth();
  const quarter = month - (month % 3);
  if (period === 'last_month') return [day(new Date(year, month - 1, 1)), day(new Date(year, month, 0))];
  if (period === 'quarter') return [day(new Date(year, quarter, 1)), day(new Date(year, quarter + 3, 0))];
  if (period === 'year') return [day(new Date(year, 0, 1)), day(new Date(year, 11, 31))];
  if (period === '12') return [day(new Date(year, month - 11, 1)), day(new Date(year, month + 1, 0))];
  return [day(new Date(year, month, 1)), day(new Date(year, month + 1, 0))];
};

// The same date a year earlier. 29 February becomes 28 February.
export const yearBefore = (value: string) => {
  const [y, m, d] = value.split('-').map(Number);
  const last = new Date(y - 1, m, 0).getDate();
  return `${y - 1}-${String(m).padStart(2, '0')}-${String(Math.min(d, last)).padStart(2, '0')}`;
};

export const monthName = (value: string) =>
  new Date(`${value.slice(0, 10)}T00:00:00`).toLocaleDateString(undefined, { month: 'short', year: '2-digit' });


export type Bar = { label: string; values: number[] };

// Up or down against an earlier number. `upIsGood` says which way is good news, so the colour
// is green for good and red for bad; the arrow always shows the direction.
export function Delta({ now, before, upIsGood = true }: { now: number | string; before: number | string; upIsGood?: boolean }) {
  const value = Number(now || 0);
  const earlier = Number(before || 0);
  if (!earlier) {
    return <span className={a.delta}>{value ? 'New' : 'No change'}</span>;
  }
  const percent = Math.round(((value - earlier) / Math.abs(earlier)) * 100);
  if (percent === 0) return <span className={a.delta}>No change</span>;
  const up = percent > 0;
  const tone = up === upIsGood ? a.good : a.bad;
  return (
    <span className={`${a.delta} ${tone}`} aria-label={`${up ? 'Up' : 'Down'} ${Math.abs(percent)}%`}>
      <svg viewBox="0 0 24 24" aria-hidden="true"><path d={up ? 'M12 19V5M6 11l6-6 6 6' : 'M12 5v14M6 13l6 6 6-6'} /></svg>
      {Math.abs(percent).toLocaleString()}%
    </span>
  );
}

// A progress ring with the percent in the middle. Green once reached, amber when behind pace.
export function Ring({ percent, size = 72, stroke = 7, behind = false, label }: {
  percent: number; size?: number; stroke?: number; behind?: boolean; label?: string;
}) {
  const r = (size - stroke) / 2;
  const length = 2 * Math.PI * r;
  const part = Math.max(0, Math.min(1, (Number(percent) || 0) / 100));
  const done = Number(percent) >= 100;
  const centre = size / 2;
  return (
    <svg className={a.ring} width={size} height={size} viewBox={`0 0 ${size} ${size}`} role="img" aria-label={label || `${Math.round(percent)}% of the goal`}>
      <circle className={a.ringTrack} cx={centre} cy={centre} r={r} strokeWidth={stroke} />
      <circle className={`${a.ringFill} ${done ? a.done : behind ? a.behind : ''}`} cx={centre} cy={centre} r={r} strokeWidth={stroke}
        strokeDasharray={length} strokeDashoffset={length * (1 - part)} />
      <text className={a.ringText} x={centre} y={centre + size * 0.07} textAnchor="middle" style={{ transformOrigin: `${centre}px ${centre}px`, fontSize: Math.max(10, size * 0.22) }}>
        {Math.round(Number(percent) || 0)}%
      </text>
    </svg>
  );
}

// Horizontal bars, one row per label, so long names stay readable. Several values make a group.
export function HBarChart({ rows, series, format, title, onPick, picked }: {
  rows: Bar[];
  series: string[];
  format: (value: number) => string;
  title: string;
  // Optional: clicking a bar (or Enter on it) filters by it; picked marks the chosen bar
  onPick?: (label: string) => void;
  picked?: string | null;
}) {
  const [active, setActive] = useState<number | null>(null);
  const values = rows.flatMap((row) => row.values);
  const max = Math.max(0, ...values);
  const min = Math.min(0, ...values);
  const span = max - min || 1;
  const labelWidth = 170;
  const width = 640;
  const plot = width - labelWidth - 90;
  const barHeight = series.length > 1 ? 10 : 16;
  const rowHeight = barHeight * series.length + 12;
  const height = rows.length * rowHeight + 8;
  const x = (value: number) => labelWidth + ((value - min) / span) * plot;
  const shown = active === null ? null : rows[active];

  if (rows.length === 0) return <p className="empty">Nothing to show for these choices</p>;

  return (
    <figure className={a.chart}>
      <figcaption className={a.chartHead}>
        {title && <strong>{title}</strong>}
        <span className={a.readout} aria-live="polite">
          {shown
            ? <><b>{shown.label}</b>: {shown.values.map((value, n) => `${series.length > 1 ? `${series[n]} ` : ''}${format(value)}`).join(', ')}</>
            : onPick ? 'Click a bar to filter the page by it' : 'Point at a bar, or focus the chart and use the arrow keys'}
        </span>
      </figcaption>
      {series.length > 1 && (
        <div className={a.legend}>
          {series.map((name, n) => <span key={name}><i className={n % 2 ? a.tone2 : a.tone1} />{name}</span>)}
        </div>
      )}
      <svg viewBox={`0 0 ${width} ${height}`} role="img" tabIndex={0}
        aria-label={`${title || series.join(', ')}. ${rows.length} bars. Use the arrow keys to read each one.`}
        onMouseLeave={() => setActive(null)} onBlur={() => setActive(null)}
        onKeyDown={(e) => {
          if (onPick && active !== null && e.key === 'Enter') { e.preventDefault(); onPick(rows[active].label); return; }
          const n = stepKey(e, active, rows.length); if (n !== null) setActive(n);
        }}>
        {[0.25, 0.5, 0.75, 1].map((share) => (
          <line key={share} x1={x(min + span * share)} x2={x(min + span * share)} y1={0} y2={height} className={a.grid} />
        ))}
        <line x1={x(0)} x2={x(0)} y1={0} y2={height} className={a.zero} />
        {rows.map((row, index) => {
          const top = index * rowHeight + 5;
          return (
            <g key={`${row.label}-${index}`} className={active === index || picked === row.label ? a.on : ''}
              opacity={picked && picked !== row.label ? 0.4 : undefined}>
              <rect className={a.column} x={0} y={top - 3} width={width} height={rowHeight - 2} rx={6} />
              <text x={labelWidth - 10} y={top + (rowHeight - 12) / 2 + 4} textAnchor="end" className={a.tick}>
                {row.label.length > 24 ? `${row.label.slice(0, 23)}…` : row.label}
              </text>
              {row.values.map((value, n) => {
                const start = Math.min(x(value), x(0));
                return (
                  <rect key={n} className={`${a.bar} ${n % 2 ? a.tone2 : a.tone1} ${value < 0 ? a.negative : ''}`} x={start} y={top + n * barHeight}
                    width={Math.max(Math.abs(x(value) - x(0)), value ? 2 : 0)} height={barHeight - 2} rx={Math.min(4, (barHeight - 2) / 2)} />
                );
              })}
              {series.length === 1 && (
                <text x={Math.max(x(row.values[0]), x(0)) + 6} y={top + barHeight - 4} className={a.tick}>{format(row.values[0])}</text>
              )}
              <rect className={a.hit} x={0} y={top - 3} width={width} height={rowHeight}
                style={onPick ? { cursor: 'pointer' } : undefined}
                onMouseEnter={() => setActive(index)} onClick={() => { setActive(index); onPick?.(row.label); }}>
                <title>{`${row.label}: ${row.values.map((value, n) => `${series[n]} ${format(value)}`).join(', ')}`}</title>
              </rect>
            </g>
          );
        })}
      </svg>
      <ChartTable caption={title || series.join(', ')} head={['', ...series]} rows={rows.map((row) => [row.label, ...row.values.map(format)])} />
    </figure>
  );
}

// A simple line for a daily number, with a soft fill under it. Gaps (days with no snapshot) are skipped.
export function Sparkline({ points, label, format = (n: number) => n.toLocaleString() }: { points: { day: string; value: number }[]; label: string; format?: (n: number) => string }) {
  const [active, setActive] = useState<number | null>(null);
  const width = 300;
  const height = 60;
  if (points.length < 2) return <p className="muted small" style={{ margin: '8px 0 0' }}>The trend shows once there are two days of history.</p>;
  const values = points.map((point) => point.value);
  const max = Math.max(...values);
  const min = Math.min(...values);
  const span = max - min || 1;
  const first = new Date(`${points[0].day}T00:00:00`).getTime();
  const last = new Date(`${points[points.length - 1].day}T00:00:00`).getTime();
  const x = (value: string) => ((new Date(`${value}T00:00:00`).getTime() - first) / (last - first || 1)) * (width - 4) + 2;
  const y = (value: number) => height - 4 - ((value - min) / span) * (height - 8);
  const path = points.map((point, n) => `${n ? 'L' : 'M'}${x(point.day).toFixed(1)},${y(point.value).toFixed(1)}`).join(' ');
  const end = points[points.length - 1];
  const on = active === null ? null : points[active];
  const dayText = (d: string) => new Date(`${d}T00:00:00`).toLocaleDateString(undefined, { day: 'numeric', month: 'short' });
  return (
    <>
      <svg className={`sparkline ${a.spark}`} viewBox={`0 0 ${width} ${height}`} role="img" tabIndex={0} style={{ overflow: 'visible' }}
        aria-label={`${label}. Lowest ${format(min)}, highest ${format(max)}. Use the arrow keys to read each day.`}
        onBlur={() => setActive(null)} onMouseLeave={() => setActive(null)}
        onMouseMove={(e) => { const box = e.currentTarget.getBoundingClientRect(); setActive(Math.max(0, Math.min(points.length - 1, Math.round(((e.clientX - box.left) / (box.width || 1)) * (points.length - 1))))); }}
        onKeyDown={(e) => { const n = stepKey(e, active, points.length); if (n !== null) setActive(n); }}>
        <path d={`${path} L${x(end.day).toFixed(1)},${height} L${x(points[0].day).toFixed(1)},${height} Z`} style={{ fill: 'var(--accent-soft)', stroke: 'none' }} />
        <path d={path} />
        {on && <line x1={x(on.day)} x2={x(on.day)} y1={0} y2={height} style={{ stroke: 'var(--border-strong)', strokeWidth: 1 }} />}
        <circle cx={x((on || end).day)} cy={y((on || end).value)} r={3} style={{ fill: 'var(--series-1)', stroke: 'var(--surface)', strokeWidth: 1.5 }} />
      </svg>
      <div className={a.sparkReadout} aria-live="polite">
        {on ? <><b>{format(on.value)}</b> on {dayText(on.day)}</> : `Low ${format(min)} · high ${format(max)}`}
      </div>
    </>
  );
}
