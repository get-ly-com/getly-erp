import Link from 'next/link';
import { useCallback, useEffect, useState } from 'react';
import AppShell, { useAccount } from '@/components/AppShell';
import ErrorNotice from '@/components/ErrorNotice';
import HrNav from '@/components/HrNav';
import PayrollWatchCard from '@/components/PayrollWatchCard';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { formatDate, money } from '@/lib/api';
import { rpc } from '@/lib/db';
import MinimumWageCard from '@/components/MinimumWageCard';

// One-tap payroll (migration 5360): check what will go wrong, make the run with approved hours in one tap, see whose
// pay moved against last month, and send every payslip by email or WhatsApp once the run is approved.

export default function OneTapPayroll() {
  return <AppShell><OneTapApp /></AppShell>;
}

type Issue = { key: string; label: string; count: number; names?: string[]; link: string; blocking: boolean };
type Ready = { month: string; employees: number; ready: boolean; issues: Issue[];
  run: { id: string; run_number: number; status: string; net: number; pay_date: string } | null;
  previous: { id: string; period_start: string; net: number } | null;
  country: { country_name: string | null; status: string; source_note?: string } };
type Change = { employee_id: string; name: string; previous: number | null; now: number | null; change: number; why: string };
type Run = { run_id: string; run_number: number; people: number; gross: number; net: number; used_attendance: boolean; changes: Change[] };

const monthStart = (offset: number) => { const d = new Date(); return new Date(d.getFullYear(), d.getMonth() + offset, 1); };
const iso = (d: Date) => `${d.getFullYear()}-${String(d.getMonth() + 1).padStart(2, '0')}-${String(d.getDate()).padStart(2, '0')}`;
const MONTHS = [-1, 0, 1].map((o) => monthStart(o));

function OneTapApp() {
  const account = useAccount();
  const tenant = account?.tenantId || '';
  const [month, setMonth] = useState(iso(MONTHS[1]));
  const [payDate, setPayDate] = useState(() => { const m = MONTHS[1]; return iso(new Date(m.getFullYear(), m.getMonth() + 1, 0)); });
  const [r, setR] = useState<Ready | null>(null);
  const [error, setError] = useState('');
  const [busy, setBusy] = useState(false);
  const [made, setMade] = useState<Run | null>(null);
  const [channels, setChannels] = useState<string[]>(['email']);

  const load = useCallback(async () => {
    setR(null);
    try { setR(await rpc<Ready>('hr', 'payroll_ready', { p_month: month })); setError(''); }
    catch (err: any) { setError(err.message); }
  }, [month]);
  useEffect(() => { load(); }, [load]);

  const pickMonth = (value: string) => {
    setMonth(value); setMade(null);
    const d = new Date(value);
    setPayDate(iso(new Date(d.getFullYear(), d.getMonth() + 1, 0)));
  };
  const run = async () => {
    setBusy(true);
    try {
      const res = await rpc<Run>('hr', 'one_tap_pay_run', { p_month: month, p_pay_date: payDate });
      setMade(res); toast.success(`Pay run ${res.run_number} is ready to check`); load();
    } catch (err: any) { toast.error(err.message); }
    finally { setBusy(false); }
  };
  const send = async (runId: string) => {
    if (channels.length === 0) { toast.error('Choose email, WhatsApp or both'); return; }
    try {
      const res = await rpc<{ sent: number; already_sent: number; no_contact: number }>('hr', 'send_payslips', { p_run: runId, p_channels: channels });
      toast.success(`${res.sent} payslip message${res.sent === 1 ? '' : 's'} sent${res.already_sent ? `, ${res.already_sent} already sent before` : ''}${res.no_contact ? `, ${res.no_contact} with no email or phone` : ''}`);
    } catch (err: any) { toast.error(err.message); }
  };

  const head = (
    <div className="page-head"><div>
      <h1>One-tap payroll</h1>
      <p className="muted">See what would go wrong before you run payroll, make the run in one tap with approved hours and overtime, check whose pay changed, and send everyone their payslip.</p>
    </div></div>
  );
  if (error) return <div className="stack"><HrNav />{head}<ErrorNotice title="Payroll check didn’t load" message={error} onRetry={load} /></div>;

  return (
    <div className="stack">
      <HrNav />
      {head}
      <MinimumWageCard />
      <div className="row" style={{ gap: 16, alignItems: 'end', flexWrap: 'wrap' }}>
        <label>Month{' '}
          <select value={month} onChange={(e) => pickMonth(e.target.value)}>
            {MONTHS.map((m) => <option key={iso(m)} value={iso(m)}>{m.toLocaleDateString(undefined, { month: 'long', year: 'numeric' })}</option>)}
          </select>
        </label>
        <label>Pay date <input type="date" value={payDate} onChange={(e) => setPayDate(e.target.value)} /></label>
      </div>

      {!r ? <SkeletonTable rows={4} columns={3} /> : (
        <>
          <div className="card stack">
            <h3 style={{ margin: 0 }}>Before you run</h3>
            <p className="muted">{r.employees} {r.employees === 1 ? 'person' : 'people'} employed this month
              {r.country?.country_name && <> · rules for {r.country.country_name} ({r.country.status === 'verified' ? 'checked' : r.country.status})</>}</p>
            {r.issues.length === 0 ? <p>Everything looks right.</p> : (
              <ul className="stack" style={{ paddingLeft: 18 }}>
                {r.issues.map((i) => (
                  <li key={i.key} className={i.blocking ? 'text-danger' : undefined}>
                    {i.label}{i.names?.length ? `: ${i.names.join(', ')}${i.count > i.names.length ? '…' : ''}` : ''} · <Link href={i.link}>Fix</Link>
                  </li>
                ))}
              </ul>
            )}
            {r.run ? (
              <p>There is already a pay run for this month (run {r.run.run_number}, {r.run.status}, net {money(r.run.net)}). <Link href={`/dashboard/hr/payroll/${r.run.id}`}>Open it</Link></p>
            ) : (
              <div><button className="primary" disabled={!r.ready || busy} onClick={run}>{busy ? 'Making the run…' : 'Make the pay run'}</button>
                {!r.ready && r.employees > 0 && <span className="muted"> Fix the red items first.</span>}</div>
            )}
          </div>

          {tenant && r.run && r.run.status === 'draft' && <PayrollWatchCard tenant={tenant} runId={r.run.id} />}

          {made && (
            <div className="card stack">
              <h3 style={{ margin: 0 }}>Run {made.run_number}: {made.people} people, net {money(made.net)}</h3>
              <p className="muted">{made.used_attendance ? 'Approved attendance hours were used.' : 'No approved attendance hours this month, so salaries were used as set.'} Check it, then approve it on the run page. Someone other than you has to approve it.</p>
              {made.changes.length > 0 ? (
                <>
                  <strong>Pay that changed against last run</strong>
                  <div className="table-wrap"><table>
                    <thead><tr><th>Person</th><th className="num">Last run</th><th className="num">This run</th><th className="num">Change</th><th>Why</th></tr></thead>
                    <tbody>{made.changes.map((c) => (
                      <tr key={c.employee_id}>
                        <td>{c.name}</td>
                        <td className="num">{c.previous === null ? '—' : money(c.previous)}</td>
                        <td className="num">{c.now === null ? '—' : money(c.now)}</td>
                        <td className="num">{money(c.change)}</td>
                        <td>{c.why || '—'}</td>
                      </tr>
                    ))}</tbody>
                  </table></div>
                </>
              ) : <p>Nobody’s pay moved more than 10% against the last run.</p>}
              <Link href={`/dashboard/hr/payroll/${made.run_id}`}>Open the run to check and approve</Link>
            </div>
          )}

          {r.run && (r.run.status === 'approved' || r.run.status === 'paid') && (
            <div className="card stack">
              <h3 style={{ margin: 0 }}>Send payslips</h3>
              <p className="muted">Each person gets a link to their payslip. The amount is never in the message.</p>
              <div className="row" style={{ gap: 16, alignItems: 'center' }}>
                {['email', 'whatsapp'].map((c) => (
                  <label key={c}><input type="checkbox" checked={channels.includes(c)}
                    onChange={() => setChannels(channels.includes(c) ? channels.filter((x) => x !== c) : [...channels, c])} /> {c === 'email' ? 'Email' : 'WhatsApp'}</label>
                ))}
                <button className="primary" onClick={() => send(r.run!.id)}>Send payslips for {formatDate(r.month)}</button>
              </div>
            </div>
          )}
        </>
      )}
    </div>
  );
}
