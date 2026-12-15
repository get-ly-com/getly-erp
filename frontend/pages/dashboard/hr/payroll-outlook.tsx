import { useEffect, useState } from 'react';
import AppShell from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import HrNav from '@/components/HrNav';
import { SkeletonStats, SkeletonTable } from '@/components/Skeleton';
import { formatDate, money } from '@/lib/api';
import { rpc } from '@/lib/db';

// Payroll outlook (8082): what past pay runs cost, what stands out, and a month-by-month forecast built from
// current pay rates, start and end dates, and recent overtime and employer cost shares. Rules only.
export default function PayrollOutlook() {
  return <AppShell><OutlookApp /></AppShell>;
}

const month = (iso: string) => new Date(`${String(iso).slice(0, 7)}-01T00:00:00`).toLocaleDateString(undefined, { month: 'short', year: 'numeric' });

function OutlookApp() {
  const [data, setData] = useState<any>(null);
  const [error, setError] = useState('');
  const [months, setMonths] = useState(6);
  const [why, setWhy] = useState<string | null>(null);

  const load = async () => {
    try { setData(await rpc('hr', 'payroll_outlook', { p_months: months })); setError(''); } catch (err: any) { setError(err.message); }
  };
  useEffect(() => { load(); }, [months]);

  const head = (
    <div className="page-head"><div>
      <h1>Payroll outlook</h1>
      <p className="muted">What payroll has cost, what stands out, and what the coming months are likely to cost.</p>
    </div></div>
  );
  if (!data) return <div className="stack"><HrNav />{head}{error ? <ErrorNotice title="Payroll outlook didn’t load" message={error} onRetry={() => load()} /> : <><SkeletonStats count={3} /><SkeletonTable rows={6} columns={6} /></>}</div>;

  const hist: any[] = data.history || [];
  const fc: any[] = data.forecast || [];
  const notes: any[] = data.notes || [];
  const last = hist[hist.length - 1];
  const next = fc[0];
  const fcTotal = fc.reduce((s, m) => s + Number(m.total_cost || 0), 0);

  return (
    <div className="stack">
      <HrNav />
      {head}
      {error && <ErrorNotice message={error} onRetry={() => load()} />}

      <div className="stats">
        <div className="card"><div className="stat-label">Last pay run</div><div className="stat-value">{last ? money(last.total_cost) : '—'}</div><div className="muted">{last ? `${month(last.month)}, ${last.headcount} people` : 'No approved runs yet'}</div></div>
        <div className="card"><div className="stat-label">Next month</div><div className="stat-value">{next ? money(next.total_cost) : '—'}</div><div className="muted">{next ? `${next.headcount} people expected` : ''}</div></div>
        <div className="card"><div className="stat-label">Next {fc.length} months</div><div className="stat-value">{money(fcTotal)}</div><div className="muted">Overtime {data.overtime_share}% · employer costs {data.employer_share}% of pay</div></div>
      </div>

      {notes.length > 0 && (
        <div className="card">
          <h2>Worth a look</h2>
          <ul>{notes.map((n, i) => <li key={i}><strong>{month(n.month)}:</strong> {n.text}</li>)}</ul>
        </div>
      )}

      <div className="card">
        <div className="row-actions" style={{ justifyContent: 'space-between' }}>
          <h2>Forecast</h2>
          <select aria-label="Months ahead" value={months} onChange={(e) => setMonths(Number(e.target.value))} style={{ width: 'auto' }}>
            {[3, 6, 12].map((m) => <option key={m} value={m}>Next {m} months</option>)}
          </select>
        </div>
        {fc.length === 0 ? <EmptyState icon="inbox" title="Nothing to forecast" line="Add staff and their pay rates to see a forecast." /> : (
          <div className="table-wrap"><table>
            <thead><tr><th>Month</th><th>People</th><th>Pay</th><th>Overtime</th><th>Employer costs</th><th>Total cost</th><th /></tr></thead>
            <tbody>
              {fc.map((m) => (
                <tr key={m.month}>
                  <td>{month(m.month)}</td>
                  <td>{m.headcount}{m.missing_rate > 0 ? <div className="muted small">{m.missing_rate} without a pay rate</div> : null}</td>
                  <td>{money(m.base)}</td><td>{money(m.overtime)}</td><td>{money(m.employer_costs)}</td><td><strong>{money(m.total_cost)}</strong></td>
                  <td><button onClick={() => setWhy(why === m.month ? null : m.month)}>Why?</button>{why === m.month && <div className="small muted" style={{ maxWidth: 320 }}>{m.why}</div>}</td>
                </tr>
              ))}
            </tbody>
          </table></div>
        )}
      </div>

      <div className="card">
        <h2>Past pay runs</h2>
        {hist.length === 0 ? <EmptyState icon="inbox" title="No approved pay runs yet" line="Approved and paid runs show here." /> : (
          <div className="table-wrap"><table>
            <thead><tr><th>Month</th><th>People</th><th>Gross</th><th>Take-home</th><th>Employer costs</th><th>Total cost</th><th>Average gross</th><th>Overtime</th><th>Change</th></tr></thead>
            <tbody>
              {[...hist].reverse().map((r) => (
                <tr key={r.run_id}>
                  <td>{month(r.month)}<div className="muted small">Run {r.run_number}, {formatDate(r.month)}</div></td>
                  <td>{r.headcount}</td><td>{money(r.gross)}</td><td>{money(r.net)}</td><td>{money(r.employer_costs)}</td>
                  <td>{money(r.total_cost)}</td><td>{r.average_gross == null ? '—' : money(r.average_gross)}</td>
                  <td>{money(r.overtime)}{r.overtime_share != null ? <span className="muted small"> ({r.overtime_share}%)</span> : null}</td>
                  <td>{r.change == null ? '—' : `${r.change > 0 ? '+' : ''}${r.change}%`}</td>
                </tr>
              ))}
            </tbody>
          </table></div>
        )}
      </div>
    </div>
  );
}
