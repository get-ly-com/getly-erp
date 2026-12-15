import Link from 'next/link';
import { ShareBar } from '@/components/ui/DataViz';
import ErrorNotice from '@/components/ErrorNotice';
import { useRouter } from 'next/router';
import { FormEvent, useEffect, useState } from 'react';
import AppShell, { useAccount } from '@/components/AppShell';
import { celebrate } from '@/components/Celebrate';
import EmptyState from '@/components/EmptyState';
import { PayStepper, PersonCell, fullName, monthName } from '@/components/HrForms';
import HrNav from '@/components/HrNav';
import PayrollConfidenceNotice from '@/components/PayrollConfidenceNotice';
import PayrollWatchCard from '@/components/PayrollWatchCard';
import Icon from '@/components/Icon';
import Modal from '@/components/Modal';
import PayRunFiles from '@/components/PayRunFiles';
import PayrollChangeBridge from '@/components/PayrollChangeBridge';
import FilingSheets from '@/components/FilingSheets';
import Skeleton, { SkeletonStats, SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import styles from '@/styles/hr.module.css';
import { api, formatDate, money, today, queryId } from '@/lib/api';
import { downloadCsv } from '@/lib/csv';
import useSubmit from '@/lib/useSubmit';
import { confirmDialog } from '@/components/ConfirmDialog';

export default function PayRunPage() {
  return <AppShell><PayRunApp /></AppShell>;
}

const deductions = (line: any) => Number(line.income_tax) + Number(line.employee_contributions) + Number(line.other_deductions);

function PayRunApp() {
  const router = useRouter();
  const id = queryId(router.query.id);
  const account = useAccount();
  const tenant = account?.tenantId || '';
  const [run, setRun] = useState<any>(null);
  const [editing, setEditing] = useState<any>(null);
  const [paying, setPaying] = useState(false);
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState('');

  const load = async () => {
    if (!id) return;
    try {
      setRun(await api.get(`/api/hr/pay-runs/${id}`));
      setError('');
    } catch (err: any) {
      setError(err.message);
    }
  };

  useEffect(() => {
    load();
  }, [id]);

  const act = async (work: () => Promise<unknown>, question?: string, done?: { title: string; detail?: string }) => {
    if (question && !(await confirmDialog(question))) return;
    setBusy(true);
    try {
      await work();
      await load();
      if (done) toast.success(done.title, { detail: done.detail });
    } catch (err: any) {
      toast.error('That did not go through', { detail: err.message });
    } finally {
      setBusy(false);
    }
  };

  const remove = async () => {
    if (!(await confirmDialog('Delete this draft pay run?'))) return;
    try {
      await api.delete(`/api/hr/pay-runs/${run.id}`);
      toast.success('Draft deleted', { detail: `Pay run for ${monthName(run.period_start)}` });
      router.push('/dashboard/hr/payroll');
    } catch (err: any) {
      toast.error('Could not delete', { detail: err.message });
    }
  };

  const exportCsv = () => {
    downloadCsv(`payroll-${run.period_start.slice(0, 7)}.csv`, [
      ['Number', 'Name', 'Hours', 'Base pay', 'Unpaid leave', 'Additions', 'Gross', 'Income tax', 'Employee contributions', 'Other deductions', 'Take-home', 'Employer contributions'],
      ...run.lines.map((line: any) => [line.employee?.employee_number, fullName(line.employee), line.hours ?? '', line.base_pay, line.unpaid_deduction,
        line.additions, line.gross, line.income_tax, line.employee_contributions, line.other_deductions, line.net, line.employer_contributions])
    ]);
  };

  if (!run) {
    return (
      <div className="stack">
        <HrNav />
        {error ? <ErrorNotice message={error} onRetry={() => load()} /> : (
          <div className="stack" role="status" aria-label="Loading">
            <div className="card"><Skeleton width={260} height={26} /><Skeleton width={200} height={14} style={{ marginTop: 12 }} /></div>
            <SkeletonStats count={4} />
            <SkeletonTable rows={6} columns={7} />
          </div>
        )}
      </div>
    );
  }

  const draft = run.status === 'draft';
  const sum = (field: string) => run.lines.reduce((total: number, line: any) => total + Number(line[field] || 0), 0);
  const totalDeductions = run.lines.reduce((total: number, line: any) => total + deductions(line), 0);
  const next = draft ? 'Check each line, then approve.' : run.status === 'approved' ? 'Approved and booked. Mark it paid when the wages leave the bank.'
    : run.status === 'paid' ? `Paid${run.paid_on ? ` on ${formatDate(run.paid_on)}` : ''}. Payslips are ready.` : 'This run was voided and its entries reversed.';

  return (
    <div className="stack">
      <HrNav />
      <div className={`card ${styles.runCard}`}>
        <div className={styles.runTop}>
          <div>
            <h1 style={{ margin: 0 }}>Payroll for {monthName(run.period_start)}</h1>
            <div className={styles.chips} style={{ marginTop: 8 }}>
              <span className="chip">Run {run.run_number}</span>
              <span className="chip">Pay date {formatDate(run.pay_date)}</span>
              <span className="chip">{run.lines.length} {run.lines.length === 1 ? 'person' : 'people'}</span>
              {run.status === 'void' && <span className="badge void">Void</span>}
            </div>
          </div>
          <PayStepper status={run.status} large />
        </div>
        <p className="muted" style={{ margin: 0 }}>{next}</p>
        <PayrollConfidenceNotice />
        <div className="row-actions" style={{ justifyContent: 'flex-start' }}>
          <button onClick={exportCsv}>Download CSV</button>
          {draft && (
            <>
              <button disabled={busy} onClick={() => act(() => api.post(`/api/hr/pay-runs/${run.id}/recalculate`, {}), 'Work everyone\'s pay out again from their current pay and leave? Your changes to this run will be lost.', { title: 'Pay worked out again', detail: 'From everyone\'s current pay and leave.' })}>Recalculate</button>
              {run.lines.some((line: any) => line.pay_type === 'hourly') && (
                <button disabled={busy} onClick={() => act(async () => {
                  const result = await api.post(`/api/hr/pay-runs/${run.id}/attendance-hours`, {});
                  const kept = result.kept_usual_hours?.length ? ` Kept usual hours for ${result.kept_usual_hours.join(', ')}, who have no approved time.` : '';
                  const waiting = result.waiting_entries ? ` ${result.waiting_entries} time entries this month still need approving.` : '';
                  toast.success(`Hours taken from attendance for ${result.updated} ${result.updated === 1 ? 'person' : 'people'}`, { detail: `${kept}${waiting}`.trim() || undefined, duration: kept || waiting ? 10000 : undefined });
                }, 'Set hourly staff\'s hours to their approved attendance this month? Their taxes are worked out again from your rates.')}>Use attendance hours</button>
              )}
              <button className="danger" disabled={busy} onClick={remove}>Delete</button>
              <button className="primary" disabled={busy || !run.lines.length} onClick={() => act(() => api.post(`/api/hr/pay-runs/${run.id}/approve`, {}), `Approve ${money(run.gross)} of pay? It's booked in Accounting and can't be changed after, only voided.`, { title: 'Pay run approved', detail: 'The cost is booked in Accounting. Mark it paid when the wages go out.' })}><Icon name="check" size={15} /> Approve</button>
            </>
          )}
          {run.status === 'approved' && <button className="primary" disabled={busy} onClick={() => setPaying(true)}>Mark as paid</button>}
          {['approved', 'paid'].includes(run.status) && (
            <button className="danger" disabled={busy} onClick={() => act(() => api.post(`/api/hr/pay-runs/${run.id}/void`, {}), 'Void this pay run? Its entries in Accounting are reversed.', { title: 'Pay run voided', detail: 'Its entries in Accounting are reversed.' })}>Void</button>
          )}
        </div>
      </div>

      {error && <ErrorNotice message={error} onRetry={() => window.location.reload()} />}

      {tenant && run.status !== 'void' && <PayrollWatchCard tenant={tenant} runId={run.id} />}

      <div className="stats">
        <div className="card"><div className="stat-label">Gross pay</div><div className="stat-value">{money(run.gross)}</div></div>
        <div className="card"><div className="stat-label">Deductions</div><div className="stat-value">{money(run.deductions)}</div><div className="muted">Tax and contributions you pay over</div></div>
        <div className="card"><div className="stat-label">Employer costs</div><div className="stat-value">{money(run.employer_costs)}</div></div>
        <div className="card"><div className="stat-label">Take-home to pay staff</div><div className="stat-value">{money(run.net)}</div></div>
      </div>

      {Number(run.gross) + Number(run.employer_costs) > 0 && (
        <div className="card">
          <ShareBar title="Where this run's cost goes" total={Number(run.gross) + Number(run.employer_costs)} fmt={(n) => money(n)}
            parts={[
              { label: 'Take-home', amount: Number(run.net), tone: 'accent' },
              { label: 'Deductions paid over', amount: Number(run.deductions), tone: 'warn' },
              { label: 'Employer costs', amount: Number(run.employer_costs), tone: 'neutral' }
            ]} />
        </div>
      )}

      {run.status !== 'void' && <HandoffCard handoff={run.handoff} draft={draft} />}

      {run.status !== 'void' && <PayrollChangeBridge runId={run.id} />}

      {run.lines.length === 0 ? (
        <div className="card">
          <EmptyState icon="team" title="No one on this pay run"
            line={draft ? 'Recalculate to bring in everyone employed this month, except contractors.' : 'This run has no lines.'} />
        </div>
      ) : (
      <div className={`card table-wrap ${styles.sheet}`}>
        <table>
          <thead>
            <tr><th>Person</th><th className="num">Hours</th><th className="num">Base pay</th><th className="num">Unpaid leave</th><th className="num">Additions</th>
              <th className="num">Gross</th><th className="num">Deductions</th><th className="num">Take-home</th><th className="num">Employer</th><th><span className="sr-only">Actions</span></th></tr>
          </thead>
          <tbody>
            {run.lines.map((line: any) => (
              <tr key={line.id}>
                <td className="wrap">
                  <Link href={`/dashboard/hr/employee/${line.employee_id}`}>
                    <PersonCell person={line.employee} size="small" sub={line.note || (line.pay_type === 'hourly' ? 'Hourly' : 'Salary')} />
                  </Link>
                </td>
                <td className="num">{line.hours ?? '—'}</td>
                <td className="num">{money(line.base_pay)}</td>
                <td className="num">{Number(line.unpaid_deduction) ? <span className={styles.minus}>−{money(line.unpaid_deduction)}<div className="muted small">{Number(line.unpaid_days)} days</div></span> : '—'}</td>
                <td className="num">{Number(line.additions) ? money(line.additions) : '—'}</td>
                <td className="num">{money(line.gross)}</td>
                <td className="num">{money(deductions(line))}</td>
                <td className={`num ${styles.net}`}>{money(line.net)}</td>
                <td className="num">{money(line.employer_contributions)}</td>
                <td>
                  <div className="row-actions">
                    <Link href={`/dashboard/hr/payslip/${line.id}`} className="button small ghost always">Payslip</Link>
                    {draft && <button className="small" onClick={() => setEditing(line)}>Change</button>}
                    {draft && <button className="danger small" onClick={() => act(() => api.delete(`/api/hr/pay-lines/${line.id}`), `Take ${fullName(line.employee)} off this pay run?`, { title: 'Taken off this run', detail: fullName(line.employee) })}>Remove</button>}
                  </div>
                </td>
              </tr>
            ))}
          </tbody>
          <tfoot>
            <tr>
              <td>Total, {run.lines.length} {run.lines.length === 1 ? 'person' : 'people'}</td>
              <td className="num">{run.lines.some((line: any) => line.hours !== null && line.hours !== undefined) ? sum('hours') : '—'}</td>
              <td className="num">{money(sum('base_pay'))}</td>
              <td className="num">{sum('unpaid_deduction') ? `−${money(sum('unpaid_deduction'))}` : '—'}</td>
              <td className="num">{sum('additions') ? money(sum('additions')) : '—'}</td>
              <td className="num">{money(run.gross)}</td>
              <td className="num">{money(totalDeductions)}</td>
              <td className="num">{money(run.net)}</td>
              <td className="num">{money(sum('employer_contributions'))}</td>
              <td />
            </tr>
          </tfoot>
        </table>
      </div>
      )}
      {draft && <p className="muted small">Taxes start from each person&apos;s rule pack in <Link href="/dashboard/hr/payroll-rules">Payroll rules</Link>, or the flat rates in HR settings. Base pay includes allowances for people on a pack. Change any line to add a bonus or overtime, or to enter the exact tax for that person.</p>}
      {run.lines.length > 0 && run.status !== 'void' && <PayRunFiles run={run} />}
      {run.lines.length > 0 && <FilingSheets run={run} />}

      {editing && <LineForm line={editing} onClose={() => setEditing(null)} onSaved={async () => { await load(); toast.success('Line saved', { detail: fullName(editing.employee) }); }} />}
      {paying && (
        <PayForm run={run} onClose={() => setPaying(false)} onSaved={async () => {
          await load();
          toast.success('Pay run paid', { detail: `${money(run.net)} of take-home pay is on its way. Payslips are ready.` });
          celebrate();
        }} />
      )}
    </div>
  );
}

// Approved overtime and staff loan instalments this run brought in (migration 860), and the ones it left for later
function HandoffCard({ handoff, draft }: { handoff: any; draft: boolean }) {
  if (!handoff || typeof handoff !== 'object') return null;
  const list = (value: any) => (Array.isArray(value) ? value : []);
  const otPaid = list(handoff.overtime?.paid);
  const otHeld = list(handoff.overtime?.held);
  const lnDone = list(handoff.loans?.deducted);
  const lnHeld = list(handoff.loans?.held);
  if (!otPaid.length && !otHeld.length && !lnDone.length && !lnHeld.length) return null;
  const hours = (n: any) => `${Number(n || 0)} h`;
  const held = [
    ...otHeld.map((item: any, i: number) => ({ key: `ot${i}`, who: item.employee, what: `Overtime, ${hours(item.hours)}`, reason: item.reason, link: '/dashboard/hr/overtime' })),
    ...lnHeld.map((item: any, i: number) => ({ key: `ln${i}`, who: item.employee, what: `Staff loan, ${item.instalments} ${Number(item.instalments) === 1 ? 'instalment' : 'instalments'} (${money(item.amount)})`, reason: item.reason, link: '/dashboard/hr/loans' }))
  ];
  return (
    <div className="card">
      <h2 style={{ marginTop: 0 }}>Overtime and staff loans</h2>
      <p className="muted small" style={{ marginTop: 0 }}>
        {otPaid.length > 0 ? `${money(handoff.overtime?.amount)} of approved overtime for ${otPaid.length} ${otPaid.length === 1 ? 'person' : 'people'} is in additions. ` : ''}
        {lnDone.length > 0 ? `${money(handoff.loans?.amount)} of loan repayments for ${lnDone.length} ${lnDone.length === 1 ? 'person' : 'people'} is in other deductions. ` : ''}
        {handoff.at ? `Checked ${formatDate(handoff.at)}.` : ''}
      </p>
      {held.length > 0 && (
        <>
          <h3 style={{ marginBottom: 4 }}>Held for later ({held.length})</h3>
          <p className="muted small" style={{ marginTop: 0 }}>
            These stay approved or due and are not in this run. {draft ? 'Fix the reason, then recalculate to bring them in.' : 'They can go into the next run.'}
          </p>
          <div className="table-wrap">
            <table>
              <thead><tr><th>Person</th><th>Item</th><th>Why it was held</th><th><span className="sr-only">Open</span></th></tr></thead>
              <tbody>
                {held.map((item) => (
                  <tr key={item.key}>
                    <td className="wrap">{item.who || 'Someone'}</td>
                    <td className="wrap">{item.what}</td>
                    <td className="wrap">{item.reason ? item.reason.charAt(0).toUpperCase() + item.reason.slice(1) : '—'}</td>
                    <td><Link href={item.link}>Open</Link></td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
        </>
      )}
    </div>
  );
}

const LINE_FIELDS = [
  { field: 'additions', label: 'Bonus, overtime or other additions' },
  { field: 'income_tax', label: 'Income tax withheld' },
  { field: 'employee_contributions', label: 'Employee contributions' },
  { field: 'other_deductions', label: 'Other deductions' },
  { field: 'employer_contributions', label: 'Employer contributions' }
];

function LineForm({ line, onClose, onSaved }: { line: any; onClose: () => void; onSaved: () => void }) {
  const [form, setForm] = useState<any>({
    hours: line.hours ?? '', note: line.note || '',
    ...Object.fromEntries(LINE_FIELDS.map(({ field }) => [field, line[field]]))
  });
  const [error, setError] = useState('');

  const { busy, run } = useSubmit();
  const submit = async (event: FormEvent) => {
    event.preventDefault();
    return run(async () => {
      // Only changed amounts are sent, so a new bonus still has its tax worked out from the rates
      const body: any = { note: form.note };
      for (const field of ['hours', ...LINE_FIELDS.map(({ field }) => field)]) {
        if (String(form[field]) !== String(line[field] ?? '')) body[field] = form[field];
      }
      try {
        await api.put(`/api/hr/pay-lines/${line.id}`, body);
        await onSaved();
        onClose();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };

  return (
    <Modal title={`Change pay for ${fullName(line.employee)}`} onClose={onClose}>
      <form onSubmit={submit}>
        <div className="form-grid">
          {line.pay_type === 'hourly' && (
            <label>Hours worked<input type="number" min="0" max="744" step="0.25" value={form.hours} onChange={(e) => setForm({ ...form, hours: e.target.value })} /></label>
          )}
          {LINE_FIELDS.map(({ field, label }) => (
            <label key={field}>{label}<input type="number" min="0" step="0.01" value={form[field]} onChange={(e) => setForm({ ...form, [field]: e.target.value })} /></label>
          ))}
        </div>
        <label style={{ marginTop: 12 }}>Note on the payslip<input maxLength={200} value={form.note} onChange={(e) => setForm({ ...form, note: e.target.value })} /></label>
        <p className="muted">If you change hours or additions and leave the taxes as they are, the taxes are worked out again from your rates.</p>
        {error && <ErrorNotice message={error} />}
        <div className="form-actions">
          <button disabled={busy} className="primary">Save</button>
          <button type="button" onClick={onClose}>Cancel</button>
        </div>
      </form>
    </Modal>
  );
}

function PayForm({ run, onClose, onSaved }: { run: any; onClose: () => void; onSaved: () => void }) {
  const [accounts, setAccounts] = useState<any[]>([]);
  const [form, setForm] = useState({ account_id: '', date: run.pay_date || today() });
  const [error, setError] = useState('');

  useEffect(() => {
    api.get('/api/accounting/accounts').then((rows) => {
      const cash = rows.filter((row: any) => row.is_cash && row.is_active !== false);
      setAccounts(cash);
      setForm((current) => ({ ...current, account_id: current.account_id || cash[0]?.id || '' }));
    }).catch((err) => setError(err.message));
  }, []);

  const { busy, run: once } = useSubmit();
  const submit = async (event: FormEvent) => {
    event.preventDefault();
    return once(async () => {
      try {
        await api.post(`/api/hr/pay-runs/${run.id}/pay`, form);
        await onSaved();
        onClose();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };

  return (
    <Modal title="Mark as paid" onClose={onClose}>
      <form onSubmit={submit}>
        <div className="form-grid">
          <label>Paid from
            <select required value={form.account_id} onChange={(e) => setForm({ ...form, account_id: e.target.value })}>
              {accounts.map((row) => <option key={row.id} value={row.id}>{row.code} {row.name}</option>)}
            </select>
          </label>
          <label>Date paid<input type="date" required value={form.date} onChange={(e) => setForm({ ...form, date: e.target.value })} /></label>
        </div>
        <p className="muted">
          This records {money(run.net)} of take-home pay leaving that account. The {money(Number(run.deductions) + Number(run.employer_costs))} of
          tax and contributions stays in Payroll Liabilities until you record paying it to the tax office on the Payroll page.
        </p>
        {error && <ErrorNotice message={error} />}
        <div className="form-actions">
          <button disabled={busy} className="primary">Mark as paid</button>
          <button type="button" onClick={onClose}>Cancel</button>
        </div>
      </form>
    </Modal>
  );
}
