import { ReactNode, useState } from 'react';
import { STATUS_LABEL, STATUS_PILL, VersionStatus, monthLabel } from '@/lib/planning';
import p from '@/styles/planning.module.css';

export function StatusPill({ status }: { status: VersionStatus }) {
  return <span className={`badge ${STATUS_PILL[status]}`}>{STATUS_LABEL[status]}</span>;
}

export function Card({ title, aside, children }: { title: ReactNode; aside?: ReactNode; children: ReactNode }) {
  return (
    <section className="card">
      <h3 className={p.cardTitle}>{title}{aside && <span>{aside}</span>}</h3>
      {children}
    </section>
  );
}

export function Stat({ label, value, note, tone }: { label: string; value: ReactNode; note?: ReactNode; tone?: 'good' | 'bad' | 'warn' }) {
  return (
    <div className="card">
      <span className="stat-label">{label}</span>
      <span className={`stat-value ${tone ? p[tone] : ''}`}>{value}</span>
      {note && <span className="muted small">{note}</span>}
    </div>
  );
}

export type Series = { key: string; label: string; className: string; values: (number | null)[] };

// Months across, money up. Gaps (null) break the line. Point at the chart to read a month.
export function LineChart({ months, series, band, markers = [], format, title, divider }: {
  months: string[];
  series: Series[];
  band?: { low: (number | null)[]; high: (number | null)[] };
  markers?: { index: number; label: string }[];
  format: (value: number) => string;
  title: string;
  divider?: number; // index where the forecast starts
}) {
  const [active, setActive] = useState<number | null>(null);
  const W = 720, H = 240, left = 64, right = 12, top = 12, bottom = 28;
  const all = [...series.flatMap((s) => s.values), ...(band ? [...band.low, ...band.high] : [])].filter((v): v is number => v !== null && Number.isFinite(v));
  if (!months.length || !all.length) return <p className="empty">Nothing to show yet</p>;
  const hi = Math.max(...all, 0) * 1.08 || 1;
  const lo = Math.min(0, ...all);
  const x = (i: number) => left + (months.length === 1 ? 0 : (i / (months.length - 1)) * (W - left - right));
  const y = (v: number) => top + (1 - (v - lo) / (hi - lo || 1)) * (H - top - bottom);
  const path = (values: (number | null)[]) => {
    let d = '';
    let pen = false;
    values.forEach((v, i) => {
      if (v === null || !Number.isFinite(v)) { pen = false; return; }
      d += `${pen ? 'L' : 'M'}${x(i).toFixed(1)},${y(v).toFixed(1)} `;
      pen = true;
    });
    return d.trim();
  };
  let bandPath = '';
  if (band) {
    const idx = months.map((_, i) => i).filter((i) => band.low[i] !== null && band.high[i] !== null);
    if (idx.length) {
      bandPath = `${idx.map((i, n) => `${n ? 'L' : 'M'}${x(i)},${y(band.high[i] as number)}`).join(' ')} ${idx.slice().reverse().map((i) => `L${x(i)},${y(band.low[i] as number)}`).join(' ')} Z`;
    }
  }
  const ticks = [0, 0.25, 0.5, 0.75, 1].map((s) => lo + (hi - lo) * s);
  const every = Math.max(1, Math.ceil(months.length / 12));
  return (
    <figure className={p.chart}>
      <figcaption className="sr-only">{title}</figcaption>
      <div className="muted small" style={{ minHeight: 20 }} aria-live="polite">
        {active === null ? 'Point at a month to see its numbers' : (
          <><b style={{ color: 'var(--text)' }}>{monthLabel(months[active], true)}</b>: {series.map((s) => (s.values[active] === null ? null : `${s.label} ${format(s.values[active] as number)}`)).filter(Boolean).join(', ')}
            {band && band.low[active] !== null && <> (likely between {format(band.low[active] as number)} and {format(band.high[active] as number)})</>}</>
        )}
      </div>
      <svg viewBox={`0 0 ${W} ${H}`} role="img" aria-label={title} onMouseLeave={() => setActive(null)}>
        {ticks.map((t) => (
          <g key={t}>
            <line x1={left} x2={W - right} y1={y(t)} y2={y(t)} className={p.gridLine} />
            <text x={left - 8} y={y(t) + 4} textAnchor="end" className={p.tick}>{format(t)}</text>
          </g>
        ))}
        {divider !== undefined && divider > 0 && divider < months.length && (
          <line x1={x(divider - 0.5)} x2={x(divider - 0.5)} y1={top} y2={H - bottom} className={p.axis} strokeDasharray="4 4" />
        )}
        {bandPath && <path d={bandPath} className={p.band} />}
        {series.map((s) => <path key={s.key} d={path(s.values)} className={s.className} />)}
        {markers.map((m) => {
          const v = series[0]?.values[m.index];
          return v === null || v === undefined ? null : <circle key={m.index} cx={x(m.index)} cy={y(v)} r={5} className={p.dotOneOff}><title>{m.label}</title></circle>;
        })}
        {months.map((m, i) => (i % every === 0 || i === months.length - 1) && (
          <text key={m} x={x(i)} y={H - 8} textAnchor="middle" className={p.tick}>{monthLabel(m)}</text>
        ))}
        {months.map((m, i) => (
          <rect key={`hit-${m}`} x={x(i) - (W - left - right) / Math.max(1, months.length - 1) / 2} y={top} width={(W - left - right) / Math.max(1, months.length - 1)}
            height={H - top - bottom} fill="transparent" onMouseEnter={() => setActive(i)} onClick={() => setActive(i)} />
        ))}
        {active !== null && <line x1={x(active)} x2={x(active)} y1={top} y2={H - bottom} className={p.axis} />}
      </svg>
    </figure>
  );
}
