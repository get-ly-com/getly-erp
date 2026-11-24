import { useEffect, useState } from 'react';
import AccountingNav from '@/components/AccountingNav';
import { PageHead } from '@/components/AccountingKit';
import AppShell from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import Segmented from '@/components/ui/Segmented';
import { ShareBar } from '@/components/ui/DataViz';
import k from '@/styles/accounting.module.css';
import { SkeletonTable } from '@/components/Skeleton';
import { money, today } from '@/lib/api';
import { rpc } from '@/lib/db';

// Portfolio at risk: the principal still owed on loans whose oldest unpaid repayment is late by
// at least 1, more than 30 and more than 90 days, as an amount and a share of everything lent out.

export default function PortfolioAtRisk() {
  return <AppShell><ParApp /></AppShell>;
}

type Row = { id: string; number: number; borrower: string; principal_left: number; overdue: number; days: number };
type Data = { as_of: string; loans: number; outstanding: number; par1: number; par30: number; par90: number;
  count1: number; count30: number; count90: number; at_risk: Row[] };

function ParApp() {
  const [asOf, setAsOf] = useState(today());
  const [data, setData] = useState<Data | null>(null);
  const [error, setError] = useState('');
  const [q, setQ] = useState('');
  const [band, setBand] = useState<'all' | '30' | '90'>('all');

  const load = () => { rpc<Data>('accounting', 'portfolio_at_risk', { p_as_of: asOf }).then((d) => { setData(d); setError(''); }).catch((err) => setError(err.message)); };
  useEffect(load, [asOf]);
  const needle = q.trim().toLowerCase();
  const rows = (data?.at_risk || []).filter((r) => (band === 'all' || r.days > Number(band)) && (!needle || `${r.number} ${r.borrower}`.toLowerCase().includes(needle)));
  const over = (d: number) => (data?.at_risk || []).filter((r) => r.days > d).length;

  const pct = (n: number) => (data && Number(data.outstanding) > 0 ? `${((Number(n) / Number(data.outstanding)) * 100).toFixed(1)}%` : '0%');

  return (
    <div className="stack">
      <AccountingNav />
      <PageHead title="Portfolio at risk" line="How much of what you have lent out sits with borrowers who are behind. A loan counts from the day its oldest unpaid repayment fell due.">
        <label className="small">As of <input type="date" max={today()} value={asOf} onChange={(e) => setAsOf(e.target.value)} /></label>
      </PageHead>
      {error && <ErrorNotice title="Portfolio at risk didn’t load" message={error} onRetry={load} />}
      {!data ? (!error && <SkeletonTable rows={4} columns={4} />) : Number(data.loans) === 0 ? (
        <EmptyState title="No loans out" line="Once loans are paid out, this shows how much of the portfolio is late." />
      ) : (
        <>
          <div className="stats">
            <div className="card"><span className="muted small">Outstanding</span><strong>{money(data.outstanding)}</strong><span className="muted small">{data.loans} loans</span></div>
            <div className="card"><span className="muted small">PAR 1 (1+ days late)</span><strong>{pct(data.par1)}</strong><span className="muted small">{money(data.par1)} · {data.count1} loans</span></div>
            <div className="card"><span className="muted small">PAR 30</span><strong>{pct(data.par30)}</strong><span className="muted small">{money(data.par30)} · {data.count30} loans</span></div>
            <div className="card"><span className="muted small">PAR 90</span><strong>{pct(data.par90)}</strong><span className="muted small">{money(data.par90)} · {data.count90} loans</span></div>
          </div>
          {Number(data.count90) > 0 && (
            <div className={`card ${k.attention}`} role="note" aria-label="Needs attention">
              <strong>Needs attention</strong>
              <ul>
                <li><b>{data.count90}</b> {Number(data.count90) === 1 ? 'loan is' : 'loans are'} more than 90 days late, {money(data.par90)} of principal ({pct(data.par90)}). Review them for write-off or restructuring. <button type="button" className="link" onClick={() => setBand('90')}>Show them</button></li>
              </ul>
            </div>
          )}
          {Number(data.outstanding) > 0 && (
            <div className="card">
              <ShareBar title="Portfolio by lateness" total={Number(data.outstanding)} fmt={(n: number) => money(n)} parts={[
                { label: 'Up to date', amount: Number(data.outstanding) - Number(data.par1), tone: 'good' },
                { label: '1 to 30 days late', amount: Number(data.par1) - Number(data.par30), tone: 'neutral' },
                { label: '31 to 90 days late', amount: Number(data.par30) - Number(data.par90), tone: 'warn' },
                { label: 'Over 90 days late', amount: Number(data.par90), tone: 'danger' }]} />
            </div>
          )}
          {data.at_risk.length === 0 ? <div className="card"><EmptyState compact tone="done" icon="paid" title="Every borrower is up to date" line="No repayments are late on this date." /></div> : (
            <div className="card table-wrap">
              <div className={k.listBar}>
                {data.at_risk.length > 8 && <label className={k.search}><span className="sr-only">Search loans</span>
                  <input type="search" placeholder="Search loan or borrower" value={q} onChange={(e) => setQ(e.target.value)} /></label>}
                <Segmented label="Show loans" size="sm" value={band} onChange={setBand} options={[
                  { value: 'all', label: `All late ${data.at_risk.length}` }, { value: '30', label: `Over 30 days ${over(30)}` }, { value: '90', label: `Over 90 days ${over(90)}` }]} />
              </div>
              {rows.length === 0 ? <EmptyState compact icon="search" title="No loans match" line="Try another search or band." action={{ label: 'Clear filters', onClick: () => { setQ(''); setBand('all'); } }} /> : (
              <table className={k.collapse}>
                <thead><tr><th>Loan</th><th>Borrower</th><th className="num">Days late</th><th className={`num ${k.lo}`}>Overdue</th><th className="num">Principal at risk</th></tr></thead>
                <tbody>
                  {rows.map((r) => (
                    <tr key={r.id}>
                      <td>{r.number}</td><td>{r.borrower}</td>
                      <td className="num">{r.days > 90 ? <strong>{r.days} · over 90</strong> : r.days}</td>
                      <td className={`num ${k.lo}`}>{money(r.overdue)}</td><td className="num">{money(r.principal_left)}</td>
                    </tr>
                  ))}
                </tbody>
              </table>
              )}
            </div>
          )}
        </>
      )}
    </div>
  );
}
