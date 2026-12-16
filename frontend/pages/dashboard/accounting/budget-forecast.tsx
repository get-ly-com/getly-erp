import { Fragment, useCallback, useEffect, useMemo, useState } from 'react';
import AccountingNav from '@/components/AccountingNav';
import { PageHead } from '@/components/AccountingKit';
import AppShell from '@/components/AppShell';
import ErrorNotice from '@/components/ErrorNotice';
import EmptyState from '@/components/EmptyState';
import { SkeletonTable } from '@/components/Skeleton';
import { Tabs, useAction } from '@/components/IndustryKit';
import { formatDate, money } from '@/lib/api';
import { rpc } from '@/lib/db';

// Rolling forecast (always the next months from today), what-if changes on top of it, and how accurate past forecasts were.
export default function BudgetForecast() {
  return <AppShell><ForecastApp /></AppShell>;
}

const monthLabel = (iso: string) => new Date(`${iso}T00:00:00`).toLocaleDateString(undefined, { month: 'short', year: '2-digit' });

function useAnalytics<T>(name: string, params: Record<string, unknown>) {
  const key = JSON.stringify(params);
  const [data, setData] = useState<T | null>(null);
  const [error, setError] = useState('');
  const reload = useCallback(async () => {
    try { setData(await rpc<T>('analytics', name, JSON.parse(key))); setError(''); } catch (err: any) { setError(err.message); }
  }, [name, key]);
  useEffect(() => { reload(); }, [reload]);
  return { data, error, reload };
}

function ForecastApp() {
  const [months, setMonths] = useState(12);
  const [tab, setTab] = useState<'forecast' | 'whatif' | 'accuracy'>('forecast');
  const { data, error, reload } = useAnalytics<any>('budget_rolling_forecast', { p_months: months });
  const { busy, act } = useAction(reload);

  return (
    <div className="stack">
      <AccountingNav />
      <PageHead title="Rolling forecast" line="Where income and spending are heading over the coming months, always starting from this month.">
        <button disabled={busy} onClick={() => act(() => rpc('analytics', 'budget_forecast_snapshot', {}), 'Forecast saved for checking later')}>Save this forecast</button>
      </PageHead>
      <Tabs value={tab} onChange={setTab} options={[['forecast', 'Forecast'], ['whatif', 'What if'], ['accuracy', 'How accurate']]} />
      {error && <ErrorNotice title="The forecast didn’t load" message={error} onRetry={reload} />}
      {tab === 'accuracy' ? <Accuracy /> : !data ? (!error && <SkeletonTable rows={6} columns={6} />) : data.rows.length === 0 ? (
        <div className="card"><EmptyState icon="analytics" title="Nothing to forecast yet" line="The forecast uses the last 3 full months of posted income and spending. Post some, then come back." /></div>
      ) : tab === 'forecast' ? (
        <Forecast data={data} months={months} setMonths={setMonths} />
      ) : <WhatIf data={data} />}
    </div>
  );
}

function Forecast({ data, months, setMonths }: { data: any; months: number; setMonths: (n: number) => void }) {
  const [open, setOpen] = useState<string | null>(null);
  return (
    <>
      <div className="report-filters">
        <label>Months ahead
          <select value={months} onChange={(e) => setMonths(Number(e.target.value))}>{[3, 6, 12, 18, 24].map((n) => <option key={n} value={n}>{n}</option>)}</select>
        </label>
        {data.last_snapshot && <span className="muted small">Last saved {formatDate(data.last_snapshot)}</span>}
      </div>
      <div className="card table-wrap">
        <h2>Totals by month</h2>
        <table>
          <thead><tr><th>Month</th><th className="num">Income</th><th className="num">Spending</th><th className="num">Profit</th><th className="num">Budgeted profit</th></tr></thead>
          <tbody>{data.totals.map((t: any) => {
            const hasBudget = t.budget_revenue != null || t.budget_expense != null;
            const bp = Number(t.budget_revenue || 0) - Number(t.budget_expense || 0);
            return <tr key={t.month}><td>{monthLabel(t.month)}</td><td className="num">{money(t.revenue)}</td><td className="num">{money(t.expense)}</td>
              <td className="num"><strong>{money(t.profit)}</strong></td><td className="num">{hasBudget ? money(bp) : <span className="muted">No budget</span>}</td></tr>;
          })}</tbody>
        </table>
      </div>
      <div className="card table-wrap">
        <h2>By account</h2>
        <table>
          <thead><tr><th>Account</th><th className="num">Per month now</th><th className="num">Growth a month</th><th className="num">Total ahead</th><th /></tr></thead>
          <tbody>{data.rows.map((r: any) => (
            <Fragment key={r.account_id}>
              <tr>
                <td>{r.code} {r.name}<div className="muted small">{r.type === 'revenue' ? 'Income' : 'Spending'}</div></td>
                <td className="num">{money(r.base)}</td><td className="num">{r.growth_pct}%</td><td className="num">{money(r.total)}</td>
                <td><button className="small ghost" onClick={() => setOpen(open === r.account_id ? null : r.account_id)}>{open === r.account_id ? 'Hide' : 'Why? and months'}</button></td>
              </tr>
              {open === r.account_id && (
                <tr><td colSpan={5}>
                  <p className="small">{r.why}</p>
                  <div className="row" style={{ flexWrap: 'wrap', gap: 12 }}>
                    {r.months.map((m: any) => <span key={m.month} className="small">{monthLabel(m.month)}: <b>{money(m.forecast)}</b>{m.budget != null && <span className="muted"> (budget {money(m.budget)})</span>}</span>)}
                  </div>
                </td></tr>
              )}
            </Fragment>
          ))}</tbody>
        </table>
      </div>
    </>
  );
}

type Change = { id: number; target: string; pct: string; from: string };

function WhatIf({ data }: { data: any }) {
  const [changes, setChanges] = useState<Change[]>([{ id: 1, target: 'revenue', pct: '-10', from: '' }]);
  const months: string[] = data.totals.map((t: any) => t.month);
  const set = (id: number, patch: Partial<Change>) => setChanges(changes.map((c) => (c.id === id ? { ...c, ...patch } : c)));

  const result = useMemo(() => {
    const factor = (row: any, month: string) => changes.reduce((f, c) => {
      const applies = c.target === row.type || c.target === row.account_id;
      const started = !c.from || month >= c.from;
      return applies && started ? f * (1 + (Number(c.pct) || 0) / 100) : f;
    }, 1);
    return months.map((m) => {
      let rev = 0; let exp = 0; let rev0 = 0; let exp0 = 0;
      for (const row of data.rows) {
        const cell = row.months.find((x: any) => x.month === m);
        if (!cell) continue;
        const base = Number(cell.forecast); const next = base * factor(row, m);
        if (row.type === 'revenue') { rev0 += base; rev += next; } else { exp0 += base; exp += next; }
      }
      return { month: m, before: rev0 - exp0, after: rev - exp, rev, exp };
    });
  }, [changes, data, months]);

  const total = (k: 'before' | 'after') => result.reduce((s, r) => s + r[k], 0);
  const firstLoss = result.find((r) => r.after < 0);

  return (
    <>
      <div className="card">
        <h2>Changes to try</h2>
        <p className="muted small">Each change moves the forecast by a percentage from a chosen month. Changes stack. Nothing is saved.</p>
        {changes.map((c) => (
          <div key={c.id} className="form-grid">
            <label>What changes
              <select value={c.target} onChange={(e) => set(c.id, { target: e.target.value })}>
                <option value="revenue">All income</option><option value="expense">All spending</option>
                {data.rows.map((r: any) => <option key={r.account_id} value={r.account_id}>{r.code} {r.name}</option>)}
              </select>
            </label>
            <label>By how much (%)<input type="number" step="1" value={c.pct} onChange={(e) => set(c.id, { pct: e.target.value })} /></label>
            <label>From
              <select value={c.from} onChange={(e) => set(c.id, { from: e.target.value })}>
                <option value="">Now</option>{months.map((m) => <option key={m} value={m}>{monthLabel(m)}</option>)}
              </select>
            </label>
            <button type="button" className="small" onClick={() => setChanges(changes.filter((x) => x.id !== c.id))}>Remove</button>
          </div>
        ))}
        <button type="button" onClick={() => setChanges([...changes, { id: Date.now(), target: 'expense', pct: '5', from: '' }])}>Add a change</button>
      </div>
      <div className="card" role="note">
        <strong>Profit over {months.length} months: {money(total('after'))}</strong>
        <span className="muted"> against {money(total('before'))} with no changes ({money(total('after') - total('before'))}).</span>
        {firstLoss && <p className="small">The first month that makes a loss is {monthLabel(firstLoss.month)}.</p>}
      </div>
      <div className="card table-wrap">
        <table>
          <thead><tr><th>Month</th><th className="num">Income</th><th className="num">Spending</th><th className="num">Profit</th><th className="num">Without changes</th></tr></thead>
          <tbody>{result.map((r) => <tr key={r.month}><td>{monthLabel(r.month)}</td><td className="num">{money(r.rev)}</td><td className="num">{money(r.exp)}</td>
            <td className="num"><strong>{money(r.after)}</strong></td><td className="num muted">{money(r.before)}</td></tr>)}</tbody>
        </table>
      </div>
    </>
  );
}

function Accuracy() {
  const { data, error, reload } = useAnalytics<any>('budget_forecast_accuracy', {});
  if (error) return <ErrorNotice title="Accuracy didn’t load" message={error} onRetry={reload} />;
  if (!data) return <SkeletonTable rows={4} columns={4} />;
  if (!data.checked) return <div className="card"><EmptyState icon="analytics" title="Nothing to check yet" line={data.sentence} /></div>;
  return (
    <>
      <div className="card">
        <h2>Forecasts were {data.accuracy ?? '–'}% accurate</h2>
        <p className="muted small">{data.sentence} Checked {data.checked} account-months.</p>
        <div className="row" style={{ gap: 16, flexWrap: 'wrap' }}>
          {data.by_ahead.map((b: any) => <span key={b.ahead} className="small">{b.ahead === 0 ? 'Same month' : `${b.ahead} month${b.ahead === 1 ? '' : 's'} ahead`}: <b>{b.accuracy ?? '–'}%</b></span>)}
        </div>
      </div>
      <div className="card table-wrap">
        <h2>Furthest out</h2>
        <table>
          <thead><tr><th>Account</th><th className="num">Forecast</th><th className="num">Actual</th><th className="num">Off by</th><th>Why?</th></tr></thead>
          <tbody>{data.worst.map((w: any) => <tr key={w.account_id}><td>{w.code} {w.name}</td><td className="num">{money(w.forecast)}</td><td className="num">{money(w.actual)}</td>
            <td className="num">{money(w.off)}</td><td className="small">{w.why}</td></tr>)}</tbody>
        </table>
      </div>
    </>
  );
}
