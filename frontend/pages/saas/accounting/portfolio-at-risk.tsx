import { useEffect, useState } from 'react';
import AccountingNav from '@/components/AccountingNav';
import { PageHead } from '@/components/AccountingKit';
import AppShell from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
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

  useEffect(() => {
    rpc<Data>('accounting', 'portfolio_at_risk', { p_as_of: asOf }).then((d) => { setData(d); setError(''); }).catch((err) => setError(err.message));
  }, [asOf]);

  const pct = (n: number) => (data && Number(data.outstanding) > 0 ? `${((Number(n) / Number(data.outstanding)) * 100).toFixed(1)}%` : '0%');

  return (
    <div className="stack">
      <AccountingNav />
      <PageHead title="Portfolio at risk" line="How much of what you have lent out sits with borrowers who are behind. A loan counts from the day its oldest unpaid repayment fell due.">
        <label className="small">As of <input type="date" max={today()} value={asOf} onChange={(e) => setAsOf(e.target.value)} /></label>
      </PageHead>
      {error && <p className="error">{error}</p>}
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
          {data.at_risk.length === 0 ? <div className="card"><strong>Every borrower is up to date.</strong></div> : (
            <div className="card table-wrap">
              <table>
                <thead><tr><th>Loan</th><th>Borrower</th><th className="num">Days late</th><th className="num">Overdue</th><th className="num">Principal at risk</th></tr></thead>
                <tbody>
                  {data.at_risk.map((r) => (
                    <tr key={r.id}>
                      <td>{r.number}</td><td>{r.borrower}</td>
                      <td className="num">{r.days > 90 ? <strong>{r.days}</strong> : r.days}</td>
                      <td className="num">{money(r.overdue)}</td><td className="num">{money(r.principal_left)}</td>
                    </tr>
                  ))}
                </tbody>
              </table>
            </div>
          )}
        </>
      )}
    </div>
  );
}
