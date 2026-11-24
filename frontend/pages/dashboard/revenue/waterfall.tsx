import Link from 'next/link';
import ErrorNotice from '@/components/ErrorNotice';
import { useCallback, useEffect, useState } from 'react';
import { BarChart } from '@/components/ui/DataViz';
import Segmented from '@/components/ui/Segmented';
import AppShell from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import RevenueNav from '@/components/RevenueNav';
import { SkeletonTable } from '@/components/Skeleton';
import { today } from '@/lib/api';
import { rpc } from '@/lib/db';
import { cur, errorText, month } from '@/lib/revenue';
import r from '@/styles/revenue.module.css';
import { rcLabel } from './index';

export default function Waterfall() {
  return <AppShell><WaterfallApp /></AppShell>;
}

type Row = { currency: string; month: string; earned: number; posted: number; billed: number; deferred_end: number };
type Data = {
  from: string; months: number; currencies: string[]; rows: Row[];
  contracts: { id: string; number: number; name: string; currency: string; customer: string; price: number; before: number; after: number; unscheduled: number; by_month: number[] }[];
};

const startOf = (offset: number) => {
  const d = new Date(`${today()}T00:00:00`);
  d.setMonth(d.getMonth() + offset, 1);
  return `${d.getFullYear()}-${String(d.getMonth() + 1).padStart(2, '0')}-01`;
};

function WaterfallApp() {
  const [from, setFrom] = useState(startOf(-3));
  const [months, setMonths] = useState(12);
  const [currency, setCurrency] = useState('');
  const [data, setData] = useState<Data | null>(null);
  const [error, setError] = useState('');

  const load = useCallback(async () => {
    try {
      const next = await rpc<Data>('revenue', 'waterfall', { p_from: from, p_months: months });
      setData(next);
      setCurrency((c) => (next.currencies.includes(c) ? c : next.currencies[0] || ''));
      setError('');
    } catch (err) { setError(errorText(err)); }
  }, [from, months]);
  useEffect(() => { load(); }, [load]);

  const head = (
    <div className="page-head">
      <div>
        <h1>Revenue waterfall</h1>
        <p className="muted">What each contract earns month by month, what is already posted, and what is still waiting in Deferred Revenue at the end of each month.</p>
      </div>
    </div>
  );
  const filters = (
    <div className="report-filters">
      <label>From<input type="month" value={from.slice(0, 7)} onChange={(e) => e.target.value && setFrom(`${e.target.value}-01`)} /></label>
      {data && data.currencies.length > 1 && (
        <label>Currency
          <select value={currency} onChange={(e) => setCurrency(e.target.value)}>
            {data.currencies.map((c) => <option key={c} value={c}>{c}</option>)}
          </select>
        </label>
      )}
    </div>
  );

  if (error && !data) return <div className="stack"><RevenueNav />{head}<ErrorNotice title="The waterfall didn’t load" message={error} onRetry={load} /></div>;
  if (!data) return <div className="stack"><RevenueNav />{head}<SkeletonTable rows={6} columns={8} /></div>;

  const rows = data.rows.filter((x) => x.currency === currency);
  const contracts = data.contracts.filter((x) => x.currency === currency);
  const thisMonth = startOf(0);

  return (
    <div className="stack">
      <RevenueNav />
      {head}
      {filters}
      <p className="sr-only" role="status" aria-live="polite">{rows.length} {rows.length === 1 ? 'month' : 'months'} in {currency}, {cur(rows.reduce((s, x) => s + Number(x.earned), 0), currency)} earned across {contracts.length} {contracts.length === 1 ? 'contract' : 'contracts'}</p>
      {(() => {
        const late = rows.filter((x) => x.month < thisMonth && Number(x.earned) > Number(x.posted));
        const short = rows.filter((x) => Number(x.deferred_end) < 0);
        if (!late.length && !short.length) return null;
        return (
          <div className={`card ${r.attention}`} role="note" aria-label="Needs attention">
            <strong>Needs attention</strong>
            <ul>
              {late.length > 0 && <li>{cur(late.reduce((s, x) => s + Number(x.earned) - Number(x.posted), 0), currency)} earned in past months is not posted yet. <Link href="/dashboard/revenue">Post earned revenue</Link></li>}
              {short.length > 0 && <li>Revenue is earned ahead of billing in {short.length} {short.length === 1 ? 'month' : 'months'} (deferred below zero, flagged in the table).</li>}
            </ul>
          </div>
        );
      })()}
      {rows.length === 0 ? (
        <div className="card"><EmptyState icon="clock" title="Nothing to show yet" line="Start a revenue contract and its schedule appears here." action={{ label: 'Revenue contracts', href: '/dashboard/revenue' }} /></div>
      ) : (
        <>
          <section className="card" aria-labelledby="wf-chart">
            <h3 id="wf-chart" className={r.title}>Earned by month <span className="muted small">{currency}</span></h3>
            <BarChart label={`Revenue earned each month in ${currency}`} fmt={(n) => cur(n, currency)}
              rows={rows.map((x) => ({ key: x.month, label: month(x.month).split(' ')[0], value: Number(x.earned) }))}
              summary={<><b>{cur(rows.reduce((s, x) => s + Number(x.earned), 0), currency)}</b> earned over {rows.length} months, {cur(rows.reduce((s, x) => s + Number(x.posted), 0), currency)} posted</>}
              toolbar={<Segmented label="Months shown" size="sm" value={String(months) as '6' | '12' | '18' | '24'} onChange={(v) => setMonths(Number(v))}
                options={[{ value: '6', label: '6 mo' }, { value: '12', label: '12 mo' }, { value: '18', label: '18 mo' }, { value: '24', label: '24 mo' }]} />} />
          </section>

          <section className="card table-wrap">
            <table>
              <thead><tr><th>Month</th><th className="num">Billed</th><th className="num">Earned</th><th className="num">Of which posted</th><th className="num">Deferred at month end</th></tr></thead>
              <tbody>
                {rows.map((x) => (
                  <tr key={x.month} className={x.month === thisMonth ? r.current : ''}>
                    <td>{month(x.month)}{x.month === thisMonth && <span className="muted small"> this month</span>}</td>
                    <td className="num">{cur(x.billed, currency)}</td>
                    <td className="num">{cur(x.earned, currency)}</td>
                    <td className="num">{cur(x.posted, currency)}</td>
                    <td className={`num ${Number(x.deferred_end) < 0 ? r.warn : ''}`}>{Number(x.deferred_end) < 0 && <span className="badge warn">Ahead of billing</span>} {cur(x.deferred_end, currency)}</td>
                  </tr>
                ))}
              </tbody>
            </table>
            <p className="muted small" style={{ padding: '0 var(--s-3)' }}>Deferred at month end is everything billed so far less everything earned so far. Below zero means revenue was earned before it was billed.</p>
          </section>

          <section className="card">
            <h3 className={r.title}>By contract</h3>
            <div className={r.scroll}>
              <table>
                <thead><tr><th>Contract</th><th className="num">Before</th>{rows.map((x) => <th key={x.month} className="num">{month(x.month)}</th>)}<th className="num">Later</th><th className="num">Not yet scheduled</th></tr></thead>
                <tbody>
                  {contracts.map((k) => (
                    <tr key={k.id}>
                      <td><Link href={`/dashboard/revenue/contracts/${k.id}`}>{rcLabel(k.number)}</Link><div className="muted small">{k.customer}</div></td>
                      <td className="num">{Number(k.before) ? cur(k.before, currency) : '-'}</td>
                      {k.by_month.map((v, i) => <td key={i} className="num">{Number(v) ? cur(v, currency) : '-'}</td>)}
                      <td className="num">{Number(k.after) ? cur(k.after, currency) : '-'}</td>
                      <td className="num">{Number(k.unscheduled) ? cur(k.unscheduled, currency) : '-'}</td>
                    </tr>
                  ))}
                </tbody>
              </table>
            </div>
          </section>
        </>
      )}
    </div>
  );
}
