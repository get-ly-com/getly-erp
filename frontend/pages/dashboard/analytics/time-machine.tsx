import { useCallback, useEffect, useState } from 'react';
import AnalyticsNav from '@/components/AnalyticsNav';
import AppShell from '@/components/AppShell';
import ErrorNotice from '@/components/ErrorNotice';
import { Card, Stat } from '@/components/PlanningKit';
import { SkeletonStats } from '@/components/Skeleton';
import { rpc } from '@/lib/db';
import { money } from '@/lib/planning';
import p from '@/styles/planning.module.css';

// Business Time Machine: the company as it stood on any past date, rebuilt from its own records
// (ledger, invoices, bills, staff), side by side with another date, plus what moved and why.
// Worked out by analytics.time_machine (migration 5200). Rules only, no AI.

type State = {
  date: string; cash: number; assets: number; liabilities: number; revenue_30d: number; expenses_30d: number;
  owed_to_us: number; owed_to_us_count: number; overdue_to_us: number; we_owe: number; we_owe_count: number; staff: number;
};
type Why = { account: string; type: string; change: number; entries: number };
type Result = {
  base: string; then: State; now: State; why: Why[];
  events: Record<'invoices_issued' | 'invoices_paid' | 'bills_received' | 'people_joined' | 'people_left' | 'entries', number>;
};

const DAY_MS = 86_400_000;
const isoDay = (offsetDays: number) => new Date(Date.now() - offsetDays * DAY_MS).toISOString().slice(0, 10);
const PRESETS = [
  { label: '30 days ago', days: 30 }, { label: '3 months ago', days: 91 },
  { label: '6 months ago', days: 182 }, { label: '1 year ago', days: 365 }
];

// Higher is better for every row except what the company owes and overdue money
const ROWS: { key: keyof State; label: string; kind: 'money' | 'count'; lowerIsBetter?: boolean }[] = [
  { key: 'cash', label: 'Cash', kind: 'money' },
  { key: 'owed_to_us', label: 'Customers owe you', kind: 'money' },
  { key: 'overdue_to_us', label: 'Of that, overdue', kind: 'money', lowerIsBetter: true },
  { key: 'we_owe', label: 'You owe suppliers', kind: 'money', lowerIsBetter: true },
  { key: 'revenue_30d', label: 'Sales in the 30 days before', kind: 'money' },
  { key: 'expenses_30d', label: 'Costs in the 30 days before', kind: 'money', lowerIsBetter: true },
  { key: 'assets', label: 'Everything you own', kind: 'money' },
  { key: 'liabilities', label: 'Everything you owe', kind: 'money', lowerIsBetter: true },
  { key: 'staff', label: 'Staff', kind: 'count' }
];

export default function TimeMachinePage() {
  return <AppShell><TimeMachine /></AppShell>;
}

function TimeMachine() {
  const [then, setThen] = useState(isoDay(91));
  const [now, setNow] = useState(isoDay(0));
  const [data, setData] = useState<Result | null>(null);
  const [error, setError] = useState('');
  const [loading, setLoading] = useState(false);

  const load = useCallback(async () => {
    setLoading(true); setError('');
    try {
      setData(await rpc<Result>('analytics', 'time_machine', { p_then: then, p_now: now }));
    } catch (e) {
      setError(e instanceof Error ? e.message : 'Could not rebuild that date');
    } finally {
      setLoading(false);
    }
  }, [then, now]);

  useEffect(() => { load(); }, [load]);

  const today = isoDay(0);
  return (
    <div className="stack">
      <AnalyticsNav />
      <div className="page-head">
        <div>
          <h1>Time machine</h1>
          <p className="muted">See your business exactly as it stood on any day, and what changed since.</p>
        </div>
      </div>

      <Card title="Pick two days">
        <div className="form-grid">
          <label>Then<input type="date" value={then} max={today} onChange={(e) => setThen(e.target.value)} /></label>
          <label>Compare with<input type="date" value={now} max={today} onChange={(e) => setNow(e.target.value)} /></label>
        </div>
        <div className="row" style={{ gap: 8, flexWrap: 'wrap', marginTop: 12 }}>
          {PRESETS.map((preset) => (
            <button key={preset.days} type="button" className="small ghost"
              onClick={() => { setThen(isoDay(preset.days)); setNow(today); }}>{preset.label}</button>
          ))}
        </div>
      </Card>

      {error && <ErrorNotice message={error} onRetry={load} />}
      {!error && (loading || !data) && <SkeletonStats />}
      {!error && !loading && data && <Results data={data} />}
    </div>
  );
}

function fmt(value: number, kind: 'money' | 'count', base: string) {
  return kind === 'money' ? money(value, base) : String(Number(value) || 0);
}

function Results({ data }: { data: Result }) {
  const { base, then, now, why, events } = data;
  const cashMove = Number(now.cash) - Number(then.cash);
  return (
    <>
      <div className="stats">
        <Stat label={`Cash on ${then.date}`} value={money(then.cash, base)} />
        <Stat label={`Cash on ${now.date}`} value={money(now.cash, base)}
          note={`${cashMove >= 0 ? 'Up' : 'Down'} ${money(Math.abs(cashMove), base)}`} tone={cashMove >= 0 ? 'good' : 'bad'} />
        <Stat label="Invoices sent / paid" value={`${events.invoices_issued} / ${events.invoices_paid}`} />
        <Stat label="People joined / left" value={`${events.people_joined} / ${events.people_left}`} />
      </div>

      <Card title="Side by side">
        <table className="table">
          <thead><tr><th>What</th><th>{then.date}</th><th>{now.date}</th><th>Change</th></tr></thead>
          <tbody>
            {ROWS.map((r) => {
              const diff = Number(now[r.key]) - Number(then[r.key]);
              const better = r.lowerIsBetter ? diff < 0 : diff > 0;
              return (
                <tr key={r.key}>
                  <td>{r.label}</td>
                  <td>{fmt(Number(then[r.key]), r.kind, base)}</td>
                  <td>{fmt(Number(now[r.key]), r.kind, base)}</td>
                  <td className={diff === 0 ? 'muted' : better ? p.good : p.bad}>
                    {diff === 0 ? 'No change' : `${diff > 0 ? '+' : '−'}${fmt(Math.abs(diff), r.kind, base)}`}
                  </td>
                </tr>
              );
            })}
          </tbody>
        </table>
      </Card>

      <Card title="Why it moved" aside={<span className="muted small">{events.entries} entries in between</span>}>
        {why.length === 0
          ? <p className="muted">Nothing was booked between these two days.</p>
          : (
            <ul className="stack" style={{ gap: 8, listStyle: 'none', padding: 0 }}>
              {why.map((w) => (
                <li key={w.account}>
                  <strong>{w.account}</strong> {Number(w.change) >= 0 ? 'went up' : 'went down'} by{' '}
                  {money(Math.abs(Number(w.change)), base)} <span className="muted">across {w.entries} entries</span>
                </li>
              ))}
            </ul>
          )}
      </Card>
    </>
  );
}
