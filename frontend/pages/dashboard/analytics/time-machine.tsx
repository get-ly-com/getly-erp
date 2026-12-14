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
      <Replay from={then} />
    </div>
  );
}

type ReplayResult = {
  base: string; from: string; today: string; cash_now: number; cash_what_if: number;
  sales: number; costs: number; price_effect: number; cost_effect: number; on_time_effect: number;
  late: { invoices: number; amount: number; avg_days_late: number; still_unpaid: number;
          customers: { customer: string; invoices: number; amount: number; avg_days_late: number }[] };
  top_costs: { account: string; spent: number; saving: number }[];
};

// "What if I had...": replays history from the "Then" date with different choices (migration 5201)
function Replay({ from }: { from: string }) {
  const [pricePct, setPricePct] = useState(5);
  const [costPct, setCostPct] = useState(0);
  const [onTime, setOnTime] = useState(true);
  const [data, setData] = useState<ReplayResult | null>(null);
  const [error, setError] = useState('');

  useEffect(() => {
    if (from >= isoDay(0)) { setData(null); setError('Pick a "Then" day before today to replay from it.'); return; }
    let live = true;
    setError('');
    const timer = setTimeout(async () => {
      try {
        const r = await rpc<ReplayResult>('analytics', 'time_machine_replay',
          { p_from: from, p_price_pct: pricePct, p_cost_pct: costPct, p_paid_on_time: onTime });
        if (live) setData(r);
      } catch (e) {
        if (live) setError(e instanceof Error ? e.message : 'Could not replay that period');
      }
    }, 300);
    return () => { live = false; clearTimeout(timer); };
  }, [from, pricePct, costPct, onTime]);

  const base = data?.base ?? 'USD';
  const gain = data ? Number(data.cash_what_if) - Number(data.cash_now) : 0;
  return (
    <Card title={`What if, since ${from}, you had…`}>
      <div className="form-grid">
        <label>Prices changed by {pricePct}%
          <input type="range" min={-20} max={30} step={1} value={pricePct} onChange={(e) => setPricePct(Number(e.target.value))} />
        </label>
        <label>Costs cut by {costPct}%
          <input type="range" min={0} max={50} step={1} value={costPct} onChange={(e) => setCostPct(Number(e.target.value))} />
        </label>
        <label style={{ display: 'flex', gap: 8, alignItems: 'center' }}>
          <input type="checkbox" checked={onTime} onChange={(e) => setOnTime(e.target.checked)} />
          Every customer paid on their due date
        </label>
      </div>

      {error && <ErrorNotice message={error} />}
      {!error && data && (
        <>
          <div className="stats" style={{ marginTop: 16 }}>
            <Stat label="Cash today, for real" value={money(data.cash_now, base)} />
            <Stat label="Cash today, in the replay" value={money(data.cash_what_if, base)}
              note={`${gain >= 0 ? '+' : '−'}${money(Math.abs(gain), base)}`} tone={gain >= 0 ? 'good' : 'bad'} />
            <Stat label="From prices" value={money(data.price_effect, base)} note={`on ${money(data.sales, base)} of sales`} />
            <Stat label="From costs" value={money(data.cost_effect, base)} note={`on ${money(data.costs, base)} of costs`} />
            <Stat label="From paying on time" value={money(data.on_time_effect, base)}
              note={`${data.late.invoices} late invoices, ${data.late.avg_days_late} days late on average`} />
          </div>
          <p className="muted small">
            Cost cuts are applied evenly to every cost, including non-cash ones like depreciation. Paying on time
            counts only money that is still unpaid past its due date; late money that already arrived is shown as days of waiting.
          </p>

          {data.late.customers.length > 0 && (
            <>
              <h4>Who paid late</h4>
              <table className="table">
                <thead><tr><th>Customer</th><th>Late invoices</th><th>Amount</th><th>Days late (avg)</th></tr></thead>
                <tbody>
                  {data.late.customers.map((c) => (
                    <tr key={c.customer}><td>{c.customer}</td><td>{c.invoices}</td><td>{money(c.amount, base)}</td><td>{c.avg_days_late}</td></tr>
                  ))}
                </tbody>
              </table>
            </>
          )}

          {costPct > 0 && data.top_costs.length > 0 && (
            <>
              <h4>Where a {costPct}% cut would come from</h4>
              <table className="table">
                <thead><tr><th>Cost</th><th>Spent</th><th>Saving</th></tr></thead>
                <tbody>
                  {data.top_costs.map((c) => (
                    <tr key={c.account}><td>{c.account}</td><td>{money(c.spent, base)}</td><td>{money(c.saving, base)}</td></tr>
                  ))}
                </tbody>
              </table>
            </>
          )}
        </>
      )}
    </Card>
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
