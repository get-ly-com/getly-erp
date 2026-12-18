import { useState } from 'react';
import { ChartTable, HBarChart, stepKey } from '@/components/AnalyticsNav';
import { compact, formatCell, formatValue, niceTicks, Shaped, TileKind } from '@/lib/dashboardTiles';
import a from '@/styles/analytics.module.css';
import s from '@/styles/dashboards.module.css';

// What one tile draws. Charts are inline SVG on a true zero baseline, coloured with theme
// tokens so they read the same in light and dark mode.
// onPick: clicking a bar or a table row filters the whole page by that value (report tiles only).
export default function TileBody({ kind, data, onPick, picked }: { kind: TileKind; data: Shaped; onPick?: (value: string) => void; picked?: string | null }) {
  const pickable = !!onPick && !!data.groupKey;
  const fmt = (v: number) => formatValue(v, data.money, data.currency);
  if (kind === 'kpi') {
    return (
      <div className={s.kpi}>
        <div className={s.kpiValue} title={fmt(data.kpi.value ?? 0)}>{formatValue(data.kpi.value, data.money, data.currency)}</div>
        <div className="muted small">{data.kpi.label}</div>
        {data.kpi.note && <div className="muted small">{data.kpi.note}</div>}
      </div>
    );
  }
  if (kind === 'table') {
    if (!data.rows.length) return <p className="muted">Nothing to show for this period.</p>;
    return (
      <div className={`table-wrap ${s.tileTable}`}>
        <table>
          <thead><tr>{data.columns.map((c) => <th key={c.key} className={c.kind && c.kind !== 'date' && c.kind !== 'text' ? 'num' : ''}>{c.label}</th>)}</tr></thead>
          <tbody>
            {data.rows.slice(0, 50).map((row, i) => (
              <tr key={i}
                className={pickable ? s.pickRow : undefined}
                aria-selected={pickable ? picked === String(row.label) : undefined}
                tabIndex={pickable ? 0 : undefined}
                onClick={pickable ? () => onPick!(String(row.label)) : undefined}
                onKeyDown={pickable ? (e) => { if (e.key === 'Enter') onPick!(String(row.label)); } : undefined}>{data.columns.map((c) => <td key={c.key} className={c.kind && c.kind !== 'date' && c.kind !== 'text' ? 'num' : 'wrap'}>{formatCell(row[c.key], c.kind, data.currency)}</td>)}</tr>
            ))}
          </tbody>
        </table>
      </div>
    );
  }
  if (!data.points.length) return <p className="muted">Nothing to show for this period.</p>;
  if (kind === 'bar') {
    return <HBarChart title="" series={[data.kpi.label]} format={fmt} rows={data.points.slice(0, 21).map((p) => ({ label: p.label, values: [p.value] }))}
      onPick={pickable && !data.overTime ? onPick : undefined} picked={picked} />;
  }
  return <LineChart points={data.points} money={data.money} currency={data.currency} label={data.kpi.label} />;
}

export function LineChart({ points, money, currency, label }: { points: { label: string; value: number }[]; money: boolean; currency: string; label: string }) {
  const [active, setActive] = useState<number | null>(null);
  const width = 640;
  const height = 220;
  const left = 64;
  const right = 16;
  const top = 12;
  const bottom = 28;
  const values = points.map((p) => p.value);
  const ticks = niceTicks(Math.min(...values), Math.max(...values));
  const lo = ticks[0];
  const hi = ticks[ticks.length - 1];
  const plotW = width - left - right;
  const plotH = height - top - bottom;
  const x = (i: number) => left + (points.length === 1 ? plotW / 2 : (i / (points.length - 1)) * plotW);
  const y = (v: number) => top + plotH - ((v - lo) / (hi - lo || 1)) * plotH;
  const path = points.map((p, i) => `${i ? 'L' : 'M'}${x(i).toFixed(1)},${y(p.value).toFixed(1)}`).join(' ');
  const every = Math.max(1, Math.ceil(points.length / 8));
  const shown = active === null ? null : points[active];
  const fmt = (v: number) => formatValue(v, money, currency);

  return (
    <figure className={a.chart}>
      <figcaption className={a.chartHead}>
        <span className={a.readout} aria-live="polite">{shown ? <><b>{shown.label}</b>: {fmt(shown.value)}</> : 'Point at the line, or focus it and use the arrow keys'}</span>
      </figcaption>
      <svg viewBox={`0 0 ${width} ${height}`} role="img" tabIndex={0} aria-label={`${label}, ${points.length} points. Use the arrow keys to read each one.`}
        onMouseLeave={() => setActive(null)} onBlur={() => setActive(null)}
        onKeyDown={(e) => { const n = stepKey(e, active, points.length); if (n !== null) setActive(n); }}>
        {ticks.map((t) => (
          <g key={t}>
            <line x1={left} x2={width - right} y1={y(t)} y2={y(t)} className={t === 0 ? a.zero : a.grid} />
            <text x={left - 8} y={y(t) + 4} textAnchor="end" className={a.tick}>{compact(t, money, currency)}</text>
          </g>
        ))}
        {points.map((p, i) => (i % every === 0 || i === points.length - 1) && (
          <text key={`l${i}`} x={x(i)} y={height - 8} textAnchor="middle" className={a.tick}>{p.label.length > 10 ? `${p.label.slice(0, 9)}…` : p.label}</text>
        ))}
        <path d={`${path} L${x(points.length - 1).toFixed(1)},${y(Math.max(lo, 0))} L${x(0).toFixed(1)},${y(Math.max(lo, 0))} Z`} className={s.area} />
        <path d={path} className={s.line} />
        {points.map((p, i) => (
          <g key={`p${i}`}>
            <circle cx={x(i)} cy={y(p.value)} r={active === i ? 5 : 3} className={s.dot} />
            <rect x={x(i) - plotW / Math.max(points.length, 1) / 2} y={top} width={plotW / Math.max(points.length, 1)} height={plotH}
              className={a.hit} onMouseEnter={() => setActive(i)} onClick={() => setActive(i)}>
              <title>{`${p.label}: ${fmt(p.value)}`}</title>
            </rect>
          </g>
        ))}
      </svg>
      <ChartTable caption={label} head={['', label]} rows={points.map((p) => [p.label, fmt(p.value)])} />
    </figure>
  );
}
