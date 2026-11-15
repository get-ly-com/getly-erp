import Link from 'next/link';
import { ReactNode, useCallback, useEffect, useState } from 'react';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import GovernanceNav from '@/components/GovernanceNav';
import { SkeletonStats, SkeletonTable } from '@/components/Skeleton';
import { rpc } from '@/lib/db';
import g from '@/styles/governance.module.css';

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

export const confirmDelete = (what: string) => typeof window !== 'undefined' && window.confirm(`Delete ${what}? This can’t be undone.`);

// Monthly bars, stacked by series. values: [{label, parts: number[]}]
export function Bars({ rows, series, format }: { rows: { label: string; parts: number[] }[]; series: string[]; format: (v: number) => string }) {
  const max = Math.max(1, ...rows.map((r) => r.parts.reduce((a, b) => a + b, 0)));
  const totals = rows.map((r) => ({ label: r.label, total: r.parts.reduce((a, b) => a + b, 0) }));
  const sum = totals.reduce((a, b) => a + b.total, 0);
  const peak = totals.reduce((a, b) => (b.total > a.total ? b : a), totals[0] || { label: '', total: 0 });
  const summary = sum ? `${format(sum)} across ${rows.length} periods. Highest: ${peak.label} at ${format(peak.total)}.` : 'Nothing recorded in this period yet.';
  return (
    <div role="group" aria-label={summary}>
      <p className="muted" aria-live="polite">{summary}</p>
      <div className={g.bars} aria-hidden="true">
        {rows.map((r) => {
          const total = r.parts.reduce((a, b) => a + b, 0);
          return (
            <div key={r.label} className={g.barCol} title={`${r.label}: ${format(total)}`}>
              <span className={g.barValue}>{total ? format(total) : ''}</span>
              <div className={g.barStack} style={{ height: `${(total / max) * 100}%` }}>
                {r.parts.map((p, i) => p > 0 && <div key={i} className={g[`s${i + 1}`]} style={{ flexGrow: p }} />)}
              </div>
              <span className={g.barLabel}>{r.label}</span>
            </div>
          );
        })}
      </div>
      {series.length > 1 && (
        <div className={g.legend}>
          {series.map((s, i) => <span key={s}><i className={g[`s${i + 1}`]} />{s}</span>)}
        </div>
      )}
    </div>
  );
}
