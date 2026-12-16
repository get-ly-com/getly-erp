import { useEffect, useState } from 'react';
import AppShell from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import HrNav from '@/components/HrNav';
import { SkeletonTable } from '@/components/Skeleton';
import { rpc } from '@/lib/db';

// Payroll audit trail (8081): every change to pay runs, pay lines, pay rates, bank and tax details and garnishment
// orders, written by the database itself. Bank and tax values are never shown, only that they changed.
export default function PayrollAudit() {
  return <AppShell><AuditApp /></AppShell>;
}

const AREA: Record<string, string> = {
  pay_run: 'Pay runs', pay_line: 'Pay on a run', pay_rate: 'Pay rates', payroll_details: 'Bank and tax details', garnishment: 'Garnishments',
};
const show = (v: any) => (v == null ? 'empty' : typeof v === 'object' ? JSON.stringify(v) : String(v));

function AuditApp() {
  const [data, setData] = useState<any>(null);
  const [error, setError] = useState('');
  const [area, setArea] = useState('');
  const [person, setPerson] = useState('');
  const [from, setFrom] = useState('');
  const [to, setTo] = useState('');
  const [open, setOpen] = useState<number | null>(null);

  const load = async () => {
    try {
      setData(await rpc('hr', 'payroll_audit_trail', {
        p_area: area || null, p_employee: person || null, p_from: from || null, p_to: to || null,
      }));
      setError('');
    } catch (err: any) { setError(err.message); }
  };
  useEffect(() => { load(); }, [area, person, from, to]);

  const head = (
    <div className="page-head"><div>
      <h1>Payroll audit trail</h1>
      <p className="muted">Who changed what in payroll, and when. Lines are written automatically and cannot be edited.</p>
    </div></div>
  );
  if (!data) return <div className="stack"><HrNav />{head}{error ? <ErrorNotice title="The audit trail didn’t load" message={error} onRetry={() => load()} /> : <SkeletonTable rows={8} columns={4} />}</div>;

  const lines: any[] = data.lines || [];
  return (
    <div className="stack">
      <HrNav />
      {head}
      {error && <ErrorNotice message={error} onRetry={() => load()} />}
      <div className="row-actions" style={{ justifyContent: 'flex-start', flexWrap: 'wrap' }}>
        <select aria-label="Area" value={area} onChange={(e) => setArea(e.target.value)} style={{ width: 'auto' }}>
          <option value="">Everything</option>
          {Object.entries(AREA).map(([k, v]) => <option key={k} value={k}>{v}</option>)}
        </select>
        <select aria-label="Person" value={person} onChange={(e) => setPerson(e.target.value)} style={{ width: 'auto' }}>
          <option value="">Every person</option>
          {(data.people || []).map((p: any) => <option key={p.id} value={p.id}>{p.name}</option>)}
        </select>
        <label className="small">From <input type="date" value={from} onChange={(e) => setFrom(e.target.value)} /></label>
        <label className="small">To <input type="date" value={to} onChange={(e) => setTo(e.target.value)} /></label>
      </div>
      <div className="card">
        {lines.length === 0
          ? <EmptyState icon="inbox" title="Nothing recorded" line="Changes to payroll show here from now on." />
          : (
            <div className="table-wrap"><table>
              <thead><tr><th>When</th><th>Who</th><th>Area</th><th>What happened</th></tr></thead>
              <tbody>
                {lines.map((l) => (
                  <tr key={l.id} onClick={() => setOpen(open === l.id ? null : l.id)} style={{ cursor: Object.keys(l.changes || {}).length ? 'pointer' : undefined }}>
                    <td>{new Date(l.happened_at).toLocaleString()}</td>
                    <td>{l.who}</td>
                    <td>{AREA[l.area] || l.area}</td>
                    <td>
                      {l.summary}
                      {open === l.id && Object.keys(l.changes || {}).length > 0 && (
                        <ul className="small muted">
                          {Object.entries(l.changes).map(([k, v]: [string, any]) => (
                            <li key={k}>{k.replace(/_/g, ' ')}: {show(v?.from)} → {show(v?.to)}</li>
                          ))}
                        </ul>
                      )}
                    </td>
                  </tr>
                ))}
              </tbody>
            </table></div>
          )}
        {lines.length >= 500 && <p className="muted small">Showing the newest 500. Narrow the dates to see older lines.</p>}
      </div>
    </div>
  );
}
