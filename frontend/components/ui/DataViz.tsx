import { KeyboardEvent, useState } from 'react';
import s from './DataViz.module.css';

// Shared, dependency-free data visuals for every module. Theme tokens only, so light and dark both work.
// Rules: every value is also shown as text (never colour alone); charts keep a table or list as the fallback;
// keyboard users can reach every value. For filters and period pickers use components/ui/Segmented.

export type Fmt = (n: number) => string;
const usd: Fmt = (n) => new Intl.NumberFormat(undefined, { style: 'currency', currency: 'USD', maximumFractionDigits: 0 }).format(n || 0);
const pctOf = (part: number, whole: number) => (whole > 0 ? Math.max(0, Math.min(100, (part / whole) * 100)) : 0);
const niceMax = (n: number) => { const p = 10 ** Math.floor(Math.log10(n || 1)); return Math.ceil(n / p / 0.5) * 0.5 * p; };

export type Tone = 'good' | 'warn' | 'danger' | 'accent' | 'neutral';

/** One stacked bar showing how a total splits into parts, with a legend of percentages. */
export function ShareBar({ title, total, parts, fmt = usd, loading }: {
  title: string; total: number; fmt?: Fmt; loading?: boolean;
  parts: { label: string; amount: number; tone: Tone }[];
}) {
  return (
    <section className={s.mix} aria-label={title} aria-busy={loading || undefined}>
      <div className={s.mixHead}>
        <span className={s.mixTitle}>{title}</span>
        <span className={s.mixSub}>{loading ? 'Loading…' : `Share of ${fmt(total)} total`}</span>
      </div>
      <div className={s.bar} role="img" aria-label={parts.map((p) => `${p.label} ${fmt(p.amount)}`).join(', ')}>
        {!loading && parts.map((p) => <div key={p.label} className={`${s.seg} ${s[p.tone]}`} style={{ width: `${pctOf(p.amount, total)}%` }} />)}
      </div>
      <ul className={s.legend}>
        {parts.map((p) => (
          <li key={p.label}><span className={`${s.swatch} ${s[p.tone]}`} aria-hidden="true" />{p.label} <b>{loading ? '—' : `${Math.round(pctOf(p.amount, total))}%`}</b></li>
        ))}
      </ul>
    </section>
  );
}

/** Vertical bar chart with a value axis, gridlines, hover/focus readout and arrow-key navigation.
 *  Negative values hang below a zero line (in the danger tone). `detail` adds a second line to a bar's readout. */
export function BarChart({ label, rows, fmt = usd, axisFmt, summary, toolbar }: {
  label: string;
  rows: { key: string; label: string; value: number; detail?: string }[];
  fmt?: Fmt; axisFmt?: Fmt;
  summary?: React.ReactNode;   // shown in the readout when nothing is hovered
  toolbar?: React.ReactNode;   // e.g. a <Segmented> period picker
}) {
  const [focus, setFocus] = useState<number | null>(null);
  const hi = niceMax(Math.max(0, ...rows.map((r) => r.value)));
  const lowest = Math.min(0, ...rows.map((r) => r.value));
  const lo = lowest < 0 ? -niceMax(-lowest) : 0;
  const span = hi - lo || 1;
  const at = (v: number) => ((hi - v) / span) * 100;          // % from the top of the plot
  const zero = at(0);
  const ticks = lo < 0 ? [hi, 0, lo] : [hi, hi / 2, 0];
  const tick = axisFmt ?? ((n: number) => new Intl.NumberFormat(undefined, { notation: 'compact', maximumFractionDigits: 1 }).format(n));
  const active = focus != null ? rows[focus] : null;
  const move = (i: number, e: KeyboardEvent<HTMLButtonElement>) => {
    const k = e.key === 'ArrowRight' ? i + 1 : e.key === 'ArrowLeft' ? i - 1 : e.key === 'Home' ? 0 : e.key === 'End' ? rows.length - 1 : null;
    if (k == null) return;
    e.preventDefault();
    (e.currentTarget.parentElement?.children[Math.max(0, Math.min(rows.length - 1, k))] as HTMLElement | undefined)?.focus();
  };
  return (
    <div className={s.chart}>
      <div className={s.chartHead}>
        <div className={s.readout} aria-live="polite">
          {active ? <><b>{fmt(active.value)}</b> in {active.label}{active.detail && <span className={s.detail}>{active.detail}</span>}</> : summary}
        </div>
        {toolbar}
      </div>
      {rows.length > 0 && (
        <div className={s.plot}>
          <div className={s.axis} aria-hidden="true">{ticks.map((v) => <span key={v} style={{ top: `${at(v)}%` }}>{tick(v)}</span>)}</div>
          <div className={s.area}>
            <div className={s.grid} aria-hidden="true">{ticks.map((v) => <span key={v} className={v === 0 ? s.zero : undefined} style={{ top: `${at(v)}%` }} />)}</div>
            <div className={s.cols} role="list" aria-label={`${label}. Use arrow keys to move between bars.`} onMouseLeave={() => setFocus(null)}>
              {rows.map((r, i) => {
                const neg = r.value < 0;
                return (
                  <button key={r.key} type="button" role="listitem" className={s.col}
                    aria-label={`${r.label}: ${fmt(r.value)}${r.detail ? `. ${r.detail}` : ''}`}
                    tabIndex={i === (focus ?? 0) ? 0 : -1}
                    onMouseEnter={() => setFocus(i)} onFocus={() => setFocus(i)} onKeyDown={(e) => move(i, e)}>
                    <span className={`${s.colBar} ${neg ? s.colNeg : ''}`}
                      style={neg ? { top: `${zero}%`, height: `${at(r.value) - zero}%` } : { top: `${at(r.value)}%`, height: `${zero - at(r.value)}%` }} />
                    <span className={s.colLabel}>{r.label}</span>
                  </button>
                );
              })}
            </div>
          </div>
        </div>
      )}
    </div>
  );
}

/** Two or more labelled progress bars to compare, e.g. time elapsed vs work done. Optional note underneath. */
export function CompareBars({ rows, note }: { rows: { label: string; pct: number; tone: Tone }[]; note?: React.ReactNode }) {
  return (
    <div className={s.term}>
      {rows.map((r) => (
        <div key={r.label} className={s.termRow}>{r.label}
          <div className={s.track}><div className={`${s.fill} ${s[r.tone]}`} style={{ width: `${Math.max(0, Math.min(100, r.pct))}%` }} /></div>
          <output>{Math.round(r.pct)}%</output>
        </div>
      ))}
      {note && <p className={s.note}>{note}</p>}
    </div>
  );
}
