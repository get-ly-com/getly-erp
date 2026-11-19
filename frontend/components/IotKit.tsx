import { useEffect, useMemo, useRef, useState } from 'react';
import s from '@/styles/iot.module.css';

// Shared by the Devices (IoT) pages: words, status pills, value formatting, the sparkline
// on each live tile and the history chart on a device page. Plain SVG, no chart library.

export const KIND_LABELS: Record<string, string> = {
  sensor: 'Sensor',
  scale: 'Scale',
  counter: 'Counter',
  meter: 'Meter',
  gateway: 'Tracker or gateway'
};

export const KIND_HINTS: Record<string, string> = {
  sensor: 'Temperature, humidity, door and similar',
  scale: 'Weighs things',
  counter: 'Counts items or visits',
  meter: 'Power, water or gas',
  gateway: 'Vehicle tracker or a hub for other devices'
};

const STATUS: Record<string, [string, string]> = {
  online: ['active', 'Online'],
  offline: ['overdue', 'Offline'],
  waiting: ['new', 'Waiting for data'],
  archived: ['archived', 'Archived']
};

export function DeviceStatus({ status }: { status: string }) {
  const [tone, label] = STATUS[status] || ['', status];
  return <span className={`badge ${tone}`}>{label}</span>;
}

const ALERT_STATUS: Record<string, [string, string]> = {
  open: ['overdue', 'Open'],
  acknowledged: ['waiting', 'Acknowledged'],
  resolved: ['done', 'Resolved']
};

export function AlertStatus({ status }: { status: string }) {
  const [tone, label] = ALERT_STATUS[status] || ['', status];
  return <span className={`badge ${tone}`}>{label}</span>;
}

export function PracticeTag() {
  return <span className={s.practice} title="Made by Simulate readings. Remove it any time from the overview.">Practice</span>;
}

// "cargo_temp" → "Cargo temp"
export const metricLabel = (metric: string | null | undefined) => {
  const words = String(metric || '').replace(/[_.-]+/g, ' ').trim();
  return words ? words[0].toUpperCase() + words.slice(1) : 'Value';
};

// Fewer decimals for bigger numbers, so tiles stay readable
export const formatValue = (value: number | string | null | undefined) => {
  if (value === null || value === undefined || value === '') return '—';
  const n = Number(value);
  if (!Number.isFinite(n)) return '—';
  const digits = Math.abs(n) >= 100 ? 0 : Math.abs(n) >= 10 ? 1 : 2;
  return n.toLocaleString(undefined, { maximumFractionDigits: digits });
};

export const withUnit = (value: number | string | null | undefined, unit?: string | null) => {
  const text = formatValue(value);
  if (text === '—' || !unit) return text;
  return /^[°%]/.test(unit) ? `${text}${unit === '%' ? '%' : ` ${unit}`}` : `${text} ${unit}`;
};

export const ago = (value: string | null | undefined, now = Date.now()) => {
  if (!value) return 'Never';
  const seconds = Math.max(0, Math.round((now - new Date(value).getTime()) / 1000));
  if (seconds < 45) return 'Just now';
  const minutes = Math.round(seconds / 60);
  if (minutes < 60) return `${minutes} min ago`;
  const hours = Math.round(minutes / 60);
  if (hours < 24) return `${hours} h ago`;
  const days = Math.round(hours / 24);
  if (days < 8) return `${days} d ago`;
  return new Date(value).toLocaleDateString();
};

export const dateTime = (value: string | null | undefined) =>
  value ? new Date(value).toLocaleString(undefined, { day: 'numeric', month: 'short', hour: '2-digit', minute: '2-digit' }) : '—';

// What a rule watches, said as a sentence
export const ruleSentence = (rule: any, unit?: string | null) => {
  if (rule.kind === 'geofence_exit') return `Leaves ${rule.geofence_name || 'an area'}`;
  if (rule.kind === 'geofence_enter') return `Enters ${rule.geofence_name || 'an area'}`;
  if (rule.kind === 'speed') return `Goes faster than ${rule.speed_limit ?? '…'} km/h`;
  if (rule.kind === 'offline') {
    const minutes = Number(rule.offline_minutes) || 0;
    return `Sends nothing for ${minutes >= 60 && minutes % 60 === 0 ? `${minutes / 60} h` : `${minutes} min`}`;
  }
  const lasting = Number(rule.for_minutes) > 0 ? ` for ${rule.for_minutes} min` : '';
  return `${metricLabel(rule.metric)} ${rule.op === 'below' ? 'below' : 'above'} ${withUnit(rule.threshold, unit)}${lasting}`;
};

// Re-runs a loader on a timer while the tab is visible, and once more when it comes back
export function usePoll(load: () => void, every: number, deps: any[] = []) {
  const saved = useRef(load);
  saved.current = load;
  useEffect(() => {
    const tick = () => { if (document.visibilityState === 'visible') saved.current(); };
    const timer = setInterval(tick, every);
    document.addEventListener('visibilitychange', tick);
    return () => {
      clearInterval(timer);
      document.removeEventListener('visibilitychange', tick);
    };
  }, [every, ...deps]);
}

// The clock the "x min ago" labels read, so they move on without a reload
export function useNow(every = 30000) {
  const [now, setNow] = useState(() => Date.now());
  useEffect(() => {
    const timer = setInterval(() => setNow(Date.now()), every);
    return () => clearInterval(timer);
  }, [every]);
  return now;
}

// Six hours of a metric in a few pixels. Red when the metric has an open alert.
export function Sparkline({ values, alert, label }: { values: number[]; alert?: boolean; label: string }) {
  const points = (values || []).map(Number).filter((v) => Number.isFinite(v));
  if (points.length < 2) return <div className={s.sparkEmpty} aria-hidden="true" />;
  const width = 120;
  const height = 32;
  const min = Math.min(...points);
  const max = Math.max(...points);
  const span = max - min || 1;
  const step = width / (points.length - 1);
  const line = points.map((v, i) => `${(i * step).toFixed(1)},${(2 + (height - 4) * (1 - (v - min) / span)).toFixed(1)}`).join(' ');
  return (
    <svg className={`${s.spark} ${alert ? s.sparkAlert : ''}`} viewBox={`0 0 ${width} ${height}`} preserveAspectRatio="none" role="img" aria-label={label}>
      <polygon className={s.sparkFill} points={`0,${height} ${line} ${width},${height}`} />
      <polyline className={s.sparkLine} points={line} />
    </svg>
  );
}

type Point = { t: string; avg: number; min: number; max: number };

const tickTime = (date: Date, range: string) =>
  ['7d', '30d', '1y'].includes(range)
    ? date.toLocaleDateString(undefined, { day: 'numeric', month: 'short' })
    : date.toLocaleTimeString(undefined, { hour: '2-digit', minute: '2-digit' });

// A device's history: the average as a line, the low to high spread as a soft band, and each
// rule's limit as a dashed red line. Gaps in the data stay gaps. Point at it to read a value.
export function HistoryChart({ data, limits = [] }: { data: any; limits?: { value: number; label: string }[] }) {
  const [active, setActive] = useState<number | null>(null);
  const points: Point[] = useMemo(() => (data?.points || []).map((p: any) => ({
    t: p.t, avg: Number(p.avg), min: Number(p.min), max: Number(p.max)
  })), [data]);
  const width = 640;
  const height = 240;
  const left = 48;
  const right = 8;
  const top = 12;
  const bottom = 26;
  const plotW = width - left - right;
  const plotH = height - top - bottom;
  const from = new Date(data?.from).getTime();
  const to = new Date(data?.to).getTime();
  const spanT = to - from || 1;
  const stepMs = (Number(data?.step_seconds) || 60) * 1000;
  const unit = data?.unit;

  const values = points.flatMap((p) => [p.min, p.max]).concat(limits.map((l) => l.value));
  let lo = Math.min(...values);
  let hi = Math.max(...values);
  if (!Number.isFinite(lo)) { lo = 0; hi = 1; }
  const pad = (hi - lo) * 0.12 || Math.max(1, Math.abs(hi) * 0.1);
  lo -= pad;
  hi += pad;
  const x = (t: number) => left + ((t - from) / spanT) * plotW;
  const y = (v: number) => top + ((hi - v) / (hi - lo)) * plotH;

  // Break the line where readings stopped for more than two steps
  const runs: Point[][] = [];
  points.forEach((p, i) => {
    const gap = i > 0 && new Date(p.t).getTime() - new Date(points[i - 1].t).getTime() > stepMs * 2.5;
    if (i === 0 || gap) runs.push([p]);
    else runs[runs.length - 1].push(p);
  });
  const centre = (p: Point) => Math.min(new Date(p.t).getTime() + stepMs / 2, to);
  const path = (run: Point[], key: 'avg' | 'min' | 'max') => run.map((p, i) => `${i ? 'L' : 'M'}${x(centre(p)).toFixed(1)},${y(p[key]).toFixed(1)}`).join('');
  const band = (run: Point[]) => `${path(run, 'max')}${run.slice().reverse().map((p) => `L${x(centre(p)).toFixed(1)},${y(p.min).toFixed(1)}`).join('')}Z`;

  const gridValues = [0, 0.25, 0.5, 0.75, 1].map((share) => lo + (hi - lo) * share);
  const timeTicks = [0, 0.25, 0.5, 0.75, 1].map((share) => from + spanT * share);
  const shown = active === null ? null : points[active];
  const last = points[points.length - 1];

  const pick = (clientX: number, box: DOMRect) => {
    if (!points.length) return;
    const t = from + ((clientX - box.left) / box.width * width - left) / plotW * spanT;
    let best = 0;
    points.forEach((p, i) => {
      if (Math.abs(centre(p) - t) < Math.abs(centre(points[best]) - t)) best = i;
    });
    setActive(best);
  };

  return (
    <figure className={s.chart}>
      <figcaption className={s.chartHead}>
        <span className={s.readout} aria-live="polite">
          {shown ? (
            <><b>{withUnit(shown.avg, unit)}</b> average · {withUnit(shown.min, unit)} to {withUnit(shown.max, unit)} · {new Date(shown.t).toLocaleString(undefined, { day: 'numeric', month: 'short', hour: '2-digit', minute: '2-digit' })}</>
          ) : last ? (
            <>Latest <b>{withUnit(last.avg, unit)}</b> · point at the chart to read any time</>
          ) : 'No readings in this time'}
        </span>
        <span className={s.legend}>
          <span><i className={s.legendLine} />Average</span>
          <span><i className={s.legendBand} />Low to high</span>
          {limits.length > 0 && <span><i className={s.legendLimit} />Rule limit</span>}
        </span>
      </figcaption>
      <svg viewBox={`0 0 ${width} ${height}`} role="img" tabIndex={points.length ? 0 : -1}
        aria-label={`${metricLabel(data?.metric)} over the last ${data?.range}${last ? `, latest ${withUnit(last.avg, unit)}` : ''}. Use left and right arrow keys to read each point.`}
        onKeyDown={(e) => {
          if (!points.length) return;
          const at = active ?? points.length;
          const next = e.key === 'ArrowLeft' ? at - 1 : e.key === 'ArrowRight' ? (active == null ? 0 : at + 1) : e.key === 'Home' ? 0 : e.key === 'End' ? points.length - 1 : e.key === 'Escape' ? -1 : null;
          if (next == null) return;
          e.preventDefault();
          setActive(next < 0 ? null : Math.max(0, Math.min(points.length - 1, next)));
        }}
        onBlur={() => setActive(null)}
        onMouseMove={(e) => pick(e.clientX, e.currentTarget.getBoundingClientRect())}
        onClick={(e) => pick(e.clientX, e.currentTarget.getBoundingClientRect())}
        onMouseLeave={() => setActive(null)}>
        {gridValues.map((v, i) => (
          <g key={i}>
            <line x1={left} x2={width - right} y1={y(v)} y2={y(v)} className={s.grid} />
            <text x={left - 8} y={y(v) + 4} textAnchor="end" className={s.tick}>{formatValue(v)}</text>
          </g>
        ))}
        {timeTicks.map((t, i) => (
          <text key={i} x={x(t)} y={height - 6} textAnchor={i === 0 ? 'start' : i === timeTicks.length - 1 ? 'end' : 'middle'} className={s.tick}>
            {tickTime(new Date(t), data?.range)}
          </text>
        ))}
        {runs.map((run, i) => <path key={`b${i}`} d={band(run)} className={s.band} />)}
        {limits.map((l, i) => (
          <g key={`l${i}`}>
            <line x1={left} x2={width - right} y1={y(l.value)} y2={y(l.value)} className={s.limit} />
            <text x={width - right - 4} y={y(l.value) - 5} textAnchor="end" className={s.limitText}>{l.label}</text>
          </g>
        ))}
        {runs.map((run, i) => (
          run.length === 1
            ? <circle key={`p${i}`} cx={x(centre(run[0]))} cy={y(run[0].avg)} r={2.5} className={s.dot} />
            : <path key={`p${i}`} d={path(run, 'avg')} className={s.line} />
        ))}
        {shown && (
          <g>
            <line x1={x(centre(shown))} x2={x(centre(shown))} y1={top} y2={top + plotH} className={s.cursor} />
            <circle cx={x(centre(shown))} cy={y(shown.avg)} r={4} className={s.cursorDot} />
          </g>
        )}
        <rect x={left} y={top} width={plotW} height={plotH} className={s.hit} />
      </svg>
      {points.length > 0 && (
        <details className={s.dataList}>
          <summary>Show the readings as a table</summary>
          <div className="table-wrap">
            <table>
              <thead><tr><th>Time</th><th className="num">Average</th><th className="num">Low</th><th className="num">High</th></tr></thead>
              <tbody>
                {points.slice().reverse().map((p) => (
                  <tr key={p.t}>
                    <td>{new Date(p.t).toLocaleString(undefined, { day: 'numeric', month: 'short', hour: '2-digit', minute: '2-digit' })}</td>
                    <td className="num">{withUnit(p.avg, unit)}</td>
                    <td className="num">{withUnit(p.min, unit)}</td>
                    <td className="num">{withUnit(p.max, unit)}</td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
        </details>
      )}
    </figure>
  );
}
