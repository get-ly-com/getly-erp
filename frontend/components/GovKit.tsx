import Link from 'next/link';
import { KeyboardEvent, ReactNode, useCallback, useEffect, useState } from 'react';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import GovernanceNav from '@/components/GovernanceNav';
import Segmented from '@/components/ui/Segmented';
import { SkeletonStats, SkeletonTable } from '@/components/Skeleton';
import { rpc } from '@/lib/db';
import g from '@/styles/governance.module.css';
import { confirmDialog } from '@/components/ConfirmDialog';

// Shared parts for the Governance pages

export type Person = { id: string; name: string; email: string; role: string; is_me: boolean };

export function GovPage({ title, line, actions, children }: { title: string; line: string; actions?: ReactNode; children: ReactNode }) {
  return (
    <div className="stack">
      <GovernanceNav />
      <div className="page-head">
        <div>
          <h1>{title}</h1>
          <p className="muted">{line}</p>
        </div>
        {actions && <div className={g.actions}>{actions}</div>}
      </div>
      {children}
    </div>
  );
}

// Loads one rpc result, with error and reload
export function useRpc<T>(name: string, params: Record<string, unknown> = {}, deps: unknown[] = []) {
  const [data, setData] = useState<T | null>(null);
  const [error, setError] = useState('');
  const load = useCallback(async () => {
    try {
      setData(await rpc<T>('grc', name, params));
      setError('');
    } catch (err: any) {
      setError(err.message);
    }
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, deps);
  useEffect(() => { load(); }, [load]);
  return { data, error, reload: load, setData };
}

export function Loading({ title, line, error, onRetry, rows = 6 }: { title: string; line: string; error?: string; onRetry?: () => void; rows?: number }) {
  return (
    <GovPage title={title} line={line}>
      {error
        ? <ErrorNotice title={`${title} didn’t load`} message={error} onRetry={onRetry} />
        : <div className="stack" role="status" aria-label={`Loading ${title}`}><SkeletonStats count={4} /><SkeletonTable rows={rows} columns={5} /></div>}
    </GovPage>
  );
}

export function Stat({ label, value, note, tone, href }: { label: string; value: ReactNode; note?: ReactNode; tone?: 'good' | 'warn' | 'bad'; href?: string }) {
  const body = (
    <>
      <span className="stat-label">{label}</span>
      <span className={`stat-value ${tone ? g[tone] : ''}`}>{value}</span>
      {note && <span className="muted">{note}</span>}
    </>
  );
  return href ? <Link className="card stat-link" href={href}>{body}</Link> : <div className="card">{body}</div>;
}

export function Card({ title, aside, children, className }: { title: ReactNode; aside?: ReactNode; children: ReactNode; className?: string }) {
  return (
    <section className={`card ${className || ''}`}>
      <h3 className={g.cardTitle}>{title}{aside && <span>{aside}</span>}</h3>
      {children}
    </section>
  );
}

export function Tabs<T extends string>({ value, options, onChange }: { value: T; options: { id: T; label: string }[]; onChange: (id: T) => void }) {
  return (
    <div className="tabs" role="tablist">
      {options.map(({ id, label }) => (
        <button key={id} type="button" role="tab" aria-selected={value === id} className={`${value === id ? 'active' : ''} always`} onClick={() => onChange(id)}>{label}</button>
      ))}
    </div>
  );
}

export function Meter({ pct, tone, label }: { pct: number; tone?: 'good' | 'warn' | 'bad'; label?: string }) {
  const level = tone || (pct >= 80 ? 'good' : pct >= 50 ? 'warn' : 'bad');
  return (
    <div className={g.track} role="meter" aria-valuenow={Math.round(pct)} aria-valuemin={0} aria-valuemax={100} aria-label={label}>
      <div className={`${g.fill} ${g[level]}`} style={{ width: `${Math.min(100, Math.max(0, pct))}%` }} />
    </div>
  );
}

// Badge classes from globals.css: green paid, amber pending, red failed, accent new, muted closed
export function Pill({ tone, children }: { tone: 'good' | 'warn' | 'bad' | 'info' | 'muted'; children: ReactNode }) {
  const cls = { good: 'paid', warn: 'pending', bad: 'failed', info: 'new', muted: 'closed' }[tone];
  return <span className={`badge ${cls}`}>{children}</span>;
}

export const CONTROL_STATE: Record<string, { label: string; tone: 'good' | 'warn' | 'bad' | 'muted' }> = {
  effective: { label: 'Working', tone: 'good' },
  failing: { label: 'Failing', tone: 'bad' },
  no_evidence: { label: 'Needs evidence', tone: 'warn' },
  evidence_expired: { label: 'Evidence out of date', tone: 'warn' },
  not_tested: { label: 'Not tested yet', tone: 'warn' },
  test_overdue: { label: 'Test overdue', tone: 'warn' },
  retired: { label: 'Retired', tone: 'muted' }
};

export const SEVERITY: Record<string, { label: string; tone: 'good' | 'warn' | 'bad' | 'info' | 'muted' }> = {
  critical: { label: 'Critical', tone: 'bad' },
  high: { label: 'High', tone: 'bad' },
  medium: { label: 'Medium', tone: 'warn' },
  low: { label: 'Low', tone: 'muted' }
};

export const FREQUENCY: Record<string, string> = { monthly: 'Monthly', quarterly: 'Quarterly', half_yearly: 'Every 6 months', yearly: 'Yearly' };

const asDate = (v: string) => new Date(v.length === 10 ? `${v}T00:00:00` : v);
export const day = (v?: string | null) => (v ? asDate(v).toLocaleDateString('en-US', { month: 'short', day: 'numeric', year: 'numeric' }) : '-');
export const shortDay = (v?: string | null) => (v ? asDate(v).toLocaleDateString('en-US', { month: 'short', day: 'numeric' }) : '-');
export const when = (v?: string | null) => (v ? new Date(v).toLocaleString('en-US', { month: 'short', day: 'numeric', year: 'numeric', hour: 'numeric', minute: '2-digit' }) : '-');
export const monthName = (v: string) => asDate(v.slice(0, 7) + '-01').toLocaleDateString('en-US', { month: 'short' });
export const monthYear = (v: string) => asDate(v.slice(0, 7) + '-01').toLocaleDateString('en-US', { month: 'short', year: 'numeric' });
export const todayIso = () => {
  const now = new Date();
  return new Date(now.getTime() - now.getTimezoneOffset() * 60000).toISOString().slice(0, 10);
};
export const daysFrom = (v?: string | null) => (v ? Math.round((asDate(v.slice(0, 10)).getTime() - asDate(todayIso()).getTime()) / 86400000) : null);
export const dueText = (v?: string | null) => {
  const d = daysFrom(v);
  if (d === null) return 'No due date';
  if (d === 0) return 'Due today';
  if (d < 0) return `${-d} ${d === -1 ? 'day' : 'days'} late`;
  return `In ${d} ${d === 1 ? 'day' : 'days'}`;
};

// Emissions read best in tonnes once they pass a tonne
export const co2 = (kg: number | string | null | undefined) => {
  const v = Number(kg) || 0;
  if (Math.abs(v) >= 1000) return `${(v / 1000).toLocaleString('en-US', { maximumFractionDigits: 1, minimumFractionDigits: 1 })} t`;
  return `${Math.round(v).toLocaleString('en-US')} kg`;
};
export const money = (v: number | string | null | undefined, currency = 'USD') =>
  new Intl.NumberFormat('en-US', { style: 'currency', currency, maximumFractionDigits: 0 }).format(Number(v) || 0);
export const num = (v: number | string | null | undefined, digits = 0) =>
  (Number(v) || 0).toLocaleString('en-US', { maximumFractionDigits: digits });

export function PersonSelect({ people, value, onChange, label = 'Owner', allowNone = true }: {
  people: Person[]; value: string; onChange: (v: string) => void; label?: string; allowNone?: boolean;
}) {
  return (
    <label>{label}
      <select value={value} onChange={(e) => onChange(e.target.value)}>
        {allowNone && <option value="">No one yet</option>}
        {people.map((p) => <option key={p.id} value={p.id}>{p.name}{p.is_me ? ' (you)' : ''}</option>)}
      </select>
    </label>
  );
}

export const confirmDelete = async (what: string) => typeof window !== 'undefined' && (await confirmDialog(`Delete ${what}? This can’t be undone.`));

// Monthly bars, stacked by series. values: [{label, parts: number[]}]
// Hover or arrow keys read one period out; "Show as table" gives the same numbers as a list.
export function Bars({ rows, series, format }: { rows: { label: string; parts: number[] }[]; series: string[]; format: (v: number) => string }) {
  const [at, setAt] = useState<number | null>(null);
  const totals = rows.map((r) => r.parts.reduce((a, b) => a + b, 0));
  const max = Math.max(1, ...totals);
  const sum = totals.reduce((a, b) => a + b, 0);
  const peakIndex = totals.reduce((best, t, i) => (t > totals[best] ? i : best), 0);
  const summary = sum ? `${format(sum)} across ${rows.length} periods. Highest: ${rows[peakIndex]?.label} at ${format(totals[peakIndex])}.` : 'Nothing recorded in this period yet.';
  const active = at !== null ? rows[at] : null;
  const detail = active
    ? `${active.label}: ${format(totals[at as number])}${series.length > 1 ? ` (${series.map((s, i) => `${s} ${format(active.parts[i] || 0)}`).join(', ')})` : ''}`
    : summary;
  const move = (i: number, e: KeyboardEvent<HTMLButtonElement>) => {
    const k = e.key === 'ArrowRight' ? i + 1 : e.key === 'ArrowLeft' ? i - 1 : e.key === 'Home' ? 0 : e.key === 'End' ? rows.length - 1 : null;
    if (k === null) return;
    e.preventDefault();
    (e.currentTarget.parentElement?.children[Math.max(0, Math.min(rows.length - 1, k))] as HTMLElement | undefined)?.focus();
  };
  return (
    <div>
      <p className={g.readout} aria-live="polite">{detail}</p>
      {rows.length > 0 && (
        <div className={g.bars} role="list" aria-label="Use arrow keys to move between periods" onMouseLeave={() => setAt(null)}>
          {rows.map((r, i) => {
            const total = totals[i];
            return (
              <button key={r.label + i} type="button" role="listitem" className={`${g.barCol} ${at === i ? g.barOn : ''}`}
                aria-label={`${r.label}: ${format(total)}`} tabIndex={i === (at ?? 0) ? 0 : -1}
                onMouseEnter={() => setAt(i)} onFocus={() => setAt(i)} onBlur={() => setAt(null)} onKeyDown={(e) => move(i, e)}>
                <span className={g.barValue} aria-hidden="true">{total ? format(total) : ''}</span>
                <span className={g.barStack} style={{ height: `${(total / max) * 100}%` }} aria-hidden="true">
                  {r.parts.map((p, j) => p > 0 && <span key={j} className={g[`s${j + 1}`]} style={{ flexGrow: p }} />)}
                </span>
                <span className={g.barLabel} aria-hidden="true">{r.label}</span>
              </button>
            );
          })}
        </div>
      )}
      {series.length > 1 && (
        <div className={g.legend}>
          {series.map((s, i) => <span key={s}><i className={g[`s${i + 1}`]} aria-hidden="true" />{s}</span>)}
        </div>
      )}
      {rows.length > 0 && (
        <details className={g.asTable}>
          <summary>Show as table</summary>
          <div className="table-wrap">
            <table>
              <thead><tr><th scope="col">Period</th>{series.length > 1 && series.map((s) => <th key={s} scope="col" className="num">{s}</th>)}<th scope="col" className="num">Total</th></tr></thead>
              <tbody>
                {rows.map((r, i) => (
                  <tr key={r.label + i}><th scope="row">{r.label}</th>{series.length > 1 && series.map((s, j) => <td key={s} className="num">{format(r.parts[j] || 0)}</td>)}<td className="num">{format(totals[i])}</td></tr>
                ))}
              </tbody>
            </table>
          </div>
        </details>
      )}
    </div>
  );
}

// A table row that opens something: clickable, and reachable with Tab, Enter and Space.
export const openRow = (open: () => void, extra = '') => ({
  onClick: open,
  onKeyDown: (e: KeyboardEvent<HTMLTableRowElement>) => { if (e.key === 'Enter' || e.key === ' ') { e.preventDefault(); open(); } },
  tabIndex: 0,
  className: `${g.openRow} ${extra}`.trim()
});

// Search box plus a Segmented filter with counts and a spoken result count.
export function ListFilter<T extends string>({ q, onQ, placeholder, value, onChange, options, shown, noun }: {
  q: string; onQ: (v: string) => void; placeholder: string;
  value?: T; onChange?: (v: T) => void; options?: { value: T; label: string }[];
  shown: number; noun: string;
}) {
  return (
    <div className="report-filters">
      <input type="search" aria-label={placeholder} placeholder={placeholder} value={q} onChange={(e) => onQ(e.target.value)} />
      {options && value !== undefined && onChange && <Segmented<T> label={`Show ${noun}`} value={value} onChange={onChange} options={options} />}
      <span className="sr-only" role="status" aria-live="polite">{shown} {noun} shown</span>
    </div>
  );
}

export const hasText = (term: string, ...parts: (string | number | null | undefined)[]) =>
  !term.trim() || parts.filter((p) => p !== null && p !== undefined).join(' ').toLowerCase().includes(term.trim().toLowerCase());
