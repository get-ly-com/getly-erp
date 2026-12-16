import { useCallback, useEffect, useState } from 'react';
import AnalyticsNav from '@/components/AnalyticsNav';
import AppShell from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import a from '@/styles/analytics.module.css';

// Business at a glance: sales, purchases and expenses side by side by month, from the nightly summary (8380),
// with drill-down to who it was with and then the documents (8381).
export default function AtAGlance() {
  return <AppShell><AtAGlanceApp /></AppShell>;
}

type Month = { month: string; sales: number; purchases: number; expenses: number; left_over: number; docs: number };
type Overview = { refreshed_at: string | null; months: Month[]; why: string; rule: string };
type Module = 'sales' | 'purchases' | 'expenses';
type WhoRow = { who: string; amount: number; docs: number; share: number | null };
type DocRow = { ref: string; date: string; amount: number; kind: string };
type Drill = { level: 'who' | 'docs'; module: Module; month: string; who?: string; total: number; rows: (WhoRow | DocRow)[] };

const MODULE_NAME: Record<Module, string> = { sales: 'Sales', purchases: 'Purchases', expenses: 'Expenses' };
const WHO_NAME: Record<Module, string> = { sales: 'Customer', purchases: 'Supplier', expenses: 'Category' };
const RANGES = [6, 12, 24];

const money = (n: number) => Number(n || 0).toLocaleString(undefined, { minimumFractionDigits: 2, maximumFractionDigits: 2 });
const monthName = (d: string) => new Date(`${d.slice(0, 10)}T00:00:00`).toLocaleDateString(undefined, { month: 'long', year: 'numeric' });

function AtAGlanceApp() {
  const [months, setMonths] = useState(12);
  const [data, setData] = useState<Overview | null>(null);
  const [error, setError] = useState('');
  const [drill, setDrill] = useState<Drill | null>(null);
  const [drillError, setDrillError] = useState('');
  const { busy, run } = useSubmit();

  const load = useCallback(() => {
    setError('');
    return rpc<Overview>('analytics', 'bi8380_overview', { p_months: months }).then(setData).catch((err) => setError(err.message));
  }, [months]);
  useEffect(() => { load(); }, [load]);

  const refresh = () => run(async () => {
    try {
      const r = await rpc<{ rows: number }>('analytics', 'bi8380_refresh');
      toast.success('Summary refreshed', { detail: `${r.rows} monthly totals worked out again.` });
      await load();
    } catch (err: any) {
      toast.error('Could not refresh', { detail: err.message });
    }
  });

  const open = async (module: Module, month: string, who?: string) => {
    setDrillError('');
    try {
      setDrill(await rpc<Drill>('analytics', 'bi8381_drill', { p_module: module, p_month: month.slice(0, 10), p_who: who ?? null }));
    } catch (err: any) {
      setDrillError(err.message);
    }
  };

  const rows = data?.months || [];
  const hasData = rows.some((m) => m.docs > 0);

  return (
    <div className={`stack ${a.touch}`}>
      <AnalyticsNav />
      <div className="page-head">
        <div>
          <h1>Business at a glance</h1>
          <p className="muted">Sales, purchases and expenses side by side, month by month. Click any amount to see who it was with, then the documents behind it.</p>
          {data?.refreshed_at && <p className="muted small">Figures as of {new Date(data.refreshed_at).toLocaleString()}. They are worked out again every night.</p>}
        </div>
        <div className="row-actions">
          <label className="small">Show{' '}
            <select value={months} onChange={(e) => setMonths(Number(e.target.value))} aria-label="How many months to show">
              {RANGES.map((n) => <option key={n} value={n}>Last {n} months</option>)}
            </select>
          </label>
          <button className="primary" onClick={refresh} disabled={busy}>{busy ? 'Refreshing…' : 'Refresh now'}</button>
        </div>
      </div>
      {error && <ErrorNotice message={error} onRetry={() => { load(); }} />}

      {data && hasData && (
        <div className="card">
          <p><strong>Why?</strong> {data.why}</p>
          <p className="muted small">{data.rule}</p>
        </div>
      )}

      {!data ? (error ? null : <div aria-busy="true" aria-label="Loading summary"><SkeletonTable rows={6} columns={5} /></div>) : !hasData ? (
        <div className="card">
          <EmptyState icon="analytics" title="No monthly figures yet"
            line="Once you have invoices, bills, expenses or register sales, press Refresh now to build the summary."
            action={{ label: 'Refresh now', onClick: refresh }} />
        </div>
      ) : (
        <div className="card table-wrap">
          <table>
            <caption className="sr-only">Monthly totals by area of the business</caption>
            <thead><tr><th>Month</th><th className="num">Sales</th><th className="num">Purchases</th><th className="num">Expenses</th><th className="num">Left over</th></tr></thead>
            <tbody>
              {rows.map((m) => (
                <tr key={m.month}>
                  <td>{monthName(m.month)}</td>
                  {(['sales', 'purchases', 'expenses'] as Module[]).map((mod) => (
                    <td key={mod} className="num">
                      {m[mod] ? <button type="button" className="link" onClick={() => open(mod, m.month)} aria-label={`${MODULE_NAME[mod]} in ${monthName(m.month)}: see breakdown`}>{money(m[mod])}</button> : money(0)}
                    </td>
                  ))}
                  <td className="num"><strong className={m.left_over < 0 ? 'danger' : undefined}>{money(m.left_over)}</strong></td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      )}

      {drillError && <ErrorNotice message={drillError} />}
      {drill && <DrillPanel drill={drill} onWho={(who) => open(drill.module, drill.month, who)} onBack={() => open(drill.module, drill.month)} onClose={() => setDrill(null)} />}
    </div>
  );
}

function DrillPanel({ drill, onWho, onBack, onClose }: { drill: Drill; onWho: (who: string) => void; onBack: () => void; onClose: () => void }) {
  const title = `${MODULE_NAME[drill.module]} in ${monthName(drill.month)}`;
  return (
    <section className="card" aria-label="Breakdown">
      <div className="page-head">
        <div>
          <p className="muted small">
            <button type="button" className="link" onClick={onBack} disabled={drill.level === 'who'}>{title}</button>
            {drill.level === 'docs' && <> › {drill.who}</>}
          </p>
          <h2>{drill.level === 'who' ? `${title}: by ${WHO_NAME[drill.module].toLowerCase()}` : drill.who}</h2>
          <p className="muted">Month total {money(drill.total)}</p>
        </div>
        <div className="row-actions"><button onClick={onClose}>Close</button></div>
      </div>
      {!drill.rows.length ? <EmptyState compact icon="inbox" title="Nothing here" line="No documents for this month." /> : drill.level === 'who' ? (
        <div className="table-wrap">
          <table>
            <thead><tr><th>{WHO_NAME[drill.module]}</th><th className="num">Amount</th><th className="num">Share of month</th><th className="num">Documents</th></tr></thead>
            <tbody>
              {(drill.rows as WhoRow[]).map((r) => (
                <tr key={r.who}>
                  <td><button type="button" className="link" onClick={() => onWho(r.who)}>{r.who}</button></td>
                  <td className="num">{money(r.amount)}</td>
                  <td className="num">{r.share == null ? '—' : `${(r.share * 100).toFixed(1)}%`}</td>
                  <td className="num">{r.docs}</td>
                </tr>
              ))}
            </tbody>
          </table>
          <p className="muted small">Top 25 shown.</p>
        </div>
      ) : (
        <div className="table-wrap">
          <table>
            <thead><tr><th>Date</th><th>Document</th><th>Type</th><th className="num">Amount</th></tr></thead>
            <tbody>
              {(drill.rows as DocRow[]).map((r, i) => (
                <tr key={`${r.ref}-${i}`}><td>{new Date(`${r.date}T00:00:00`).toLocaleDateString()}</td><td>{r.ref}</td><td>{r.kind}</td><td className="num">{money(r.amount)}</td></tr>
              ))}
            </tbody>
          </table>
          <p className="muted small">Largest 100 shown.</p>
        </div>
      )}
    </section>
  );
}
