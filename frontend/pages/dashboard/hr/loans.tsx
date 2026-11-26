import { FormEvent, useEffect, useMemo, useState } from 'react';
import AppShell from '@/components/AppShell';
import Drawer from '@/components/Drawer';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import HrNav from '@/components/HrNav';
import Icon from '@/components/Icon';
import { SkeletonStats, SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { formatDate, money } from '@/lib/api';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import { confirmDialog } from '@/components/ConfirmDialog';

// Staff loans and salary advances. A member asks for a salary advance; HR records any loan, approves it, pays it out
// and the instalments come off pay each month. Payroll reads what is due with hr.loans_for_payroll and marks it with
// hr.loans_mark_deducted. HR can also take a repayment by bank or cash, settle early, skip a month or write off.
export default function StaffLoans() {
  return <AppShell><LoansApp /></AppShell>;
}

type Tab = 'queue' | 'all' | 'mine';
type Mode = 'view' | 'issue' | 'repay' | 'settle' | 'skip' | 'writeoff' | 'decline' | 'cancel' | 'details';

const KIND: Record<string, string> = { salary_advance: 'Salary advance', loan: 'Loan', other: 'Other' };
const STATUS: Record<string, { label: string; badge: string }> = {
  requested: { label: 'Waiting', badge: 'waiting' },
  approved: { label: 'Approved', badge: 'approved' },
  active: { label: 'Active', badge: 'new' },
  settled: { label: 'Settled', badge: 'paid' },
  written_off: { label: 'Written off', badge: 'overdue' },
  cancelled: { label: 'Cancelled', badge: 'cancelled' },
};
const INSTALMENT: Record<string, { label: string; badge: string }> = {
  due: { label: 'Due', badge: 'pending' },
  deducted: { label: 'In payroll', badge: 'approved' },
  paid: { label: 'Repaid', badge: 'paid' },
  written_off: { label: 'Written off', badge: 'overdue' },
  cancelled: { label: 'Cancelled', badge: 'cancelled' },
};
const METHOD: Record<string, string> = { bank_transfer: 'Bank transfer', cash: 'Cash', cheque: 'Cheque', other: 'Other' };

const monthLabel = (iso?: string | null) => (iso ? new Date(`${String(iso).slice(0, 7)}-01T00:00:00`).toLocaleDateString(undefined, { month: 'long', year: 'numeric' }) : '');
const monthShort = (iso?: string | null) => (iso ? new Date(`${String(iso).slice(0, 7)}-01T00:00:00`).toLocaleDateString(undefined, { month: 'short', year: 'numeric' }) : '');
const num = (v: any) => Number(v) || 0;
const pct = (v: any) => `${Number(v).toFixed(3).replace(/\.?0+$/, '')}%`;

// The same flat-interest schedule the server builds, for the preview in the form
function preview(form: any) {
  const amount = num(form.amount);
  const r = num(form.interest_rate) / 1200;
  if (amount <= 0) return null;
  if (form.plan === 'count') {
    const n = Math.round(num(form.instalments));
    if (n < 1 || n > 120) return null;
    const interest = Math.round(amount * r * n * 100) / 100;
    const total = amount + interest;
    const each = Math.round((total / n) * 100) / 100;
    return { n, each, last: Math.round((total - each * (n - 1)) * 100) / 100, interest, total };
  }
  const each = num(form.instalment_amount);
  if (each <= amount * r) return { error: 'The instalment must be more than the monthly interest' };
  let n = Math.ceil(amount / (each - amount * r));
  if (n > 120) return { error: `That would take ${n} months. The most is 120` };
  let interest = Math.round(amount * r * n * 100) / 100;
  let total = amount + interest;
  while (n > 1 && each * (n - 1) >= total) { n -= 1; interest = Math.round(amount * r * n * 100) / 100; total = amount + interest; }
  return { n, each: Math.min(each, total), last: Math.round((total - Math.min(each, total) * (n - 1)) * 100) / 100, interest, total };
}

function LoansApp() {
  const [data, setData] = useState<any>(null);
  const [error, setError] = useState('');
  const [tab, setTab] = useState<Tab | null>(null);
  const [q, setQ] = useState('');
  const [status, setStatus] = useState('');
  const [editing, setEditing] = useState<any>(null);
  const [openId, setOpenId] = useState<string | null>(null);
  const { busy, run } = useSubmit();

  const load = async () => {
    try {
      const result = await rpc('hr', 'loans_overview', {});
      setData(result);
      setTab((t) => t || (result.role === 'hr' ? (result.stats?.requested ? 'queue' : 'all') : 'mine'));
      setError('');
    } catch (err: any) {
      setError(err.message);
    }
  };
  useEffect(() => { load(); }, []);

  const act = (work: () => Promise<any>, done: string | ((result: any) => string), detail?: (result: any) => string | undefined) => run(async () => {
    try {
      const result = await work();
      const extra = detail?.(result);
      toast.success(typeof done === 'function' ? done(result) : done, extra ? { detail: extra } : undefined);
      await load();
      return true;
    } catch (err: any) {
      toast.error('That did not go through', { detail: err.message });
      return false;
    }
  });

  const hr = data?.role === 'hr';
  const loans: any[] = data?.loans || [];
  const mine = loans.filter((l) => l.is_mine);
  const queue = loans.filter((l) => l.status === 'requested' && l.can_decide);
  const needle = q.trim().toLowerCase();
  const match = (l: any) => (!needle || `${l.employee} ${l.purpose} ${l.number} ${KIND[l.kind]}`.toLowerCase().includes(needle))
    && (!status || l.status === status || (status === 'open' && ['requested', 'approved', 'active'].includes(l.status)));
  const canAsk = !!data?.me || (hr && (data?.employees || []).length > 0);

  const head = (
    <div className="page-head">
      <div>
        <h1>Staff loans</h1>
        <p className="muted">{hr ? 'Salary advances and loans to staff, repaid from pay in monthly instalments.' : 'Ask for a salary advance and see what you still owe.'}</p>
      </div>
      {data && canAsk && (
        <div className="row-actions">
          <button className="primary always" onClick={() => setEditing(blank(data))}><Icon name="plus" size={15} /> {hr ? 'New loan' : 'Ask for an advance'}</button>
        </div>
      )}
    </div>
  );

  if (!data) return <div className="stack"><HrNav />{head}{error ? <ErrorNotice title="Staff loans didn’t load" message={error} onRetry={() => load()} /> : <><SkeletonStats count={4} /><SkeletonTable rows={5} columns={6} /></>}</div>;

  const s = data.stats || {};
  const tabs: [Tab, string][] = [
    ...(hr ? [['queue', `To approve${queue.length ? ` (${queue.length})` : ''}`] as [Tab, string], ['all', 'All loans'] as [Tab, string]] : []),
    ...(data.me ? [['mine', 'My loans'] as [Tab, string]] : []),
  ];
  const open = loans.find((l) => l.id === openId) || null;

  return (
    <div className="stack">
      <HrNav />
      {head}
      {error && <ErrorNotice message={error} onRetry={() => load()} />}

      <div className="stats">
        <div className="card"><div className="stat-label">{hr ? 'Outstanding' : 'You owe'}</div><div className="stat-value">{money(s.outstanding)}</div><div className="muted">Still to recover on active loans</div></div>
        <div className="card"><div className="stat-label">Due this month</div><div className="stat-value">{money(s.due_now)}</div><div className="muted">{monthLabel(data.month)}{hr && s.due_now_people ? `, ${s.due_now_people} ${s.due_now_people === 1 ? 'person' : 'people'}` : ''}</div></div>
        <div className="card"><div className="stat-label">Overdue</div><div className="stat-value" style={num(s.overdue) > 0 ? { color: 'var(--danger)' } : undefined}>{money(s.overdue)}</div><div className="muted">{s.overdue_loans ? `${s.overdue_loans} ${s.overdue_loans === 1 ? 'loan' : 'loans'} behind schedule` : 'Nothing missed'}</div></div>
        <div className="card"><div className="stat-label">Active loans</div><div className="stat-value">{s.active ?? 0}</div><div className="muted">{s.requested ? `${s.requested} waiting for approval` : s.approved ? `${s.approved} approved, not paid out yet` : 'Paid out and being repaid'}</div></div>
      </div>

      {!data.me && !hr && <p className="muted small">You do not have an employee record in this company, so you cannot ask for an advance here. Ask HR to add you.</p>}
      {hr && !data.books && <p className="muted small"><Icon name="info" size={14} /> No bank or cash account is set up in Accounting, so loans are tracked here but not posted to the books.</p>}

      {tabs.length > 1 && (
        <div className="tabs" role="tablist">
          {tabs.map(([key, label]) => (
            <button key={key} role="tab" aria-selected={tab === key} className={tab === key ? 'active' : ''} onClick={() => setTab(key)}>{label}</button>
          ))}
        </div>
      )}

      {tab === 'all' && hr && (
        <div className="row-actions" style={{ justifyContent: 'flex-start', flexWrap: 'wrap' }}>
          <input type="search" aria-label="Search" placeholder="Search person, purpose or number" value={q} onChange={(e) => setQ(e.target.value)} style={{ maxWidth: 320 }} />
          <select aria-label="Status" value={status} onChange={(e) => setStatus(e.target.value)} style={{ width: 'auto' }}>
            <option value="">Every status</option>
            <option value="open">Open (waiting, approved, active)</option>
            {Object.entries(STATUS).map(([k, v]) => <option key={k} value={k}>{v.label}</option>)}
          </select>
        </div>
      )}

      {tab === 'queue' && hr && (
        queue.length === 0
          ? <div className="card"><EmptyState tone="done" icon="inbox" title="Nothing to approve" line="Requests for salary advances and loans show here." /></div>
          : <LoanTable rows={queue} showPerson onOpen={(l) => setOpenId(l.id)} />
      )}
      {tab === 'all' && hr && (
        loans.length === 0
          ? <div className="card"><EmptyState icon="accounting" title="No staff loans yet" line="Record a salary advance or a loan, and the instalments come off pay each month."
              action={{ label: 'New loan', onClick: () => setEditing(blank(data)) }} /></div>
          : <LoanTable rows={loans.filter(match)} showPerson onOpen={(l) => setOpenId(l.id)} />
      )}
      {tab === 'mine' && (
        mine.length === 0
          ? <div className="card"><EmptyState icon="accounting" title="No loans or advances" line="Need part of your pay early? Ask for a salary advance and HR will be in touch."
              action={data.me ? { label: 'Ask for an advance', onClick: () => setEditing(blank(data, true)) } : undefined} /></div>
          : <LoanTable rows={mine} showPerson={false} onOpen={(l) => setOpenId(l.id)} />
      )}

      {editing && <LoanForm start={editing} data={data} busy={busy} onClose={() => setEditing(null)}
        onSave={async (form) => {
          const ok = await act(() => rpc('hr', 'loan_save', { p_data: form }),
            (res) => (form.id ? 'Loan saved' : res.status === 'approved' ? 'Loan recorded as approved' : hr ? 'Loan recorded, waiting for approval' : 'Request sent to HR'),
            (res) => (res.warnings?.length ? res.warnings.join('. ') : undefined));
          if (ok) setEditing(null);
        }} />}

      {open && <LoanDrawer key={open.id} loan={open} data={data} busy={busy} act={act} onClose={() => setOpenId(null)}
        onEdit={(l) => { setOpenId(null); setEditing(fromRow(l)); }} />}
    </div>
  );
}

const blank = (data: any, self = false) => ({
  employee_id: self || data.role !== 'hr' ? data.me || '' : '',
  kind: data.role === 'hr' && !self ? 'loan' : 'salary_advance', amount: '', issue_date: data.today, interest_rate: '0', plan: 'count',
  instalments: '3', instalment_amount: '', first_month: '', purpose: '', recover_from_final_pay: true, payment_reference: '', approve: false,
});
const fromRow = (l: any) => ({
  id: l.id, status: l.status, employee_id: l.employee_id, kind: l.kind, amount: String(num(l.amount)), issue_date: l.issue_date,
  interest_rate: String(num(l.interest_rate)), plan: l.plan, instalments: l.instalments ? String(l.instalments) : '3',
  instalment_amount: l.instalment_amount ? String(num(l.instalment_amount)) : '', first_month: String(l.first_month).slice(0, 7),
  purpose: l.purpose, recover_from_final_pay: !!l.recover_from_final_pay, payment_reference: l.payment_reference || '', approve: false,
});

function Progress({ l }: { l: any }) {
  const st = l.state || {};
  const scheduled = num(st.scheduled) || num(l.total_repayable);
  const done = Math.min(100, scheduled ? (num(st.recovered) / scheduled) * 100 : 0);
  return (
    <div style={{ minWidth: 120 }}>
      <div style={{ height: 6, borderRadius: 3, background: 'var(--border)', overflow: 'hidden' }} aria-hidden>
        <div style={{ width: `${done}%`, height: '100%', background: 'var(--accent, var(--primary))' }} />
      </div>
      <div className="muted small" style={{ marginTop: 4 }}>{money(st.recovered)} repaid, {money(st.outstanding)} left</div>
    </div>
  );
}

function LoanTable({ rows, showPerson, onOpen }: { rows: any[]; showPerson: boolean; onOpen: (l: any) => void }) {
  if (rows.length === 0) return <div className="card"><EmptyState compact icon="search" title="No loans match" /></div>;
  return (
    <div className="card table-wrap">
      <table>
        <thead><tr>{showPerson && <th>Person</th>}<th>Loan</th><th>Amount</th><th>Instalments</th><th>Balance</th><th>Status</th><th /></tr></thead>
        <tbody>
          {rows.map((l) => {
            const st = l.state || {};
            return (
              <tr key={l.id}>
                {showPerson && <td className="wrap"><b>{l.employee}</b>{l.job_title && <div className="muted small">{l.job_title}</div>}</td>}
                <td className="wrap">{KIND[l.kind]} {l.number}<div className="muted small">{l.purpose}</div></td>
                <td>{money(l.amount)}{num(l.interest_rate) > 0 && <div className="muted small">{pct(l.interest_rate)} a year</div>}</td>
                <td>{st.count || l.instalments} × {money(st.first_amount)}<div className="muted small">From {monthShort(l.first_month)}</div></td>
                <td>{['active', 'settled', 'written_off'].includes(l.status) ? <Progress l={l} /> : <span className="muted">Not paid out</span>}</td>
                <td className="wrap">
                  <span className={`badge ${STATUS[l.status]?.badge}`}>{STATUS[l.status]?.label}</span>
                  {l.status === 'active' && num(st.overdue) > 0 && <div className="small" style={{ color: 'var(--danger)' }}>{money(st.overdue)} overdue</div>}
                  {l.status === 'active' && st.next_due && num(st.overdue) === 0 && <div className="muted small">Next {monthShort(st.next_due)}</div>}
                  {l.leaving && l.status === 'active' && <div className="muted small">Leaving {formatDate(l.end_date)}</div>}
                </td>
                <td className="row-actions"><button className="small" onClick={() => onOpen(l)}>Open</button></td>
              </tr>
            );
          })}
        </tbody>
      </table>
    </div>
  );
}

function LoanForm({ start, data, busy, onClose, onSave }: { start: any; data: any; busy: boolean; onClose: () => void; onSave: (form: any) => void }) {
  const [form, setForm] = useState<any>(start);
  const set = (patch: any) => setForm((f: any) => ({ ...f, ...patch }));
  const hr = data.role === 'hr';
  const people = (data.employees || []).filter((e: any) => !e.left || e.id === start.employee_id);
  const person = people.find((p: any) => p.id === form.employee_id);
  const detailsOnly = start.status === 'active';
  const p: any = useMemo(() => preview(form), [form.amount, form.interest_rate, form.plan, form.instalments, form.instalment_amount]);
  const firstDefault = useMemo(() => {
    const d = new Date(`${form.issue_date || data.today}T00:00:00`);
    d.setMonth(d.getMonth() + 1);
    return `${d.getFullYear()}-${String(d.getMonth() + 1).padStart(2, '0')}`;
  }, [form.issue_date]);
  const pay = num(person?.monthly_pay);
  const submit = (event: FormEvent) => {
    event.preventDefault();
    onSave(detailsOnly
      ? { id: start.id, purpose: form.purpose, payment_reference: form.payment_reference, recover_from_final_pay: form.recover_from_final_pay }
      : {
        id: form.id, employee_id: form.employee_id || null, kind: hr ? form.kind : 'salary_advance', amount: form.amount, issue_date: form.issue_date,
        interest_rate: hr ? form.interest_rate : 0, plan: form.plan, instalments: form.plan === 'count' ? form.instalments : null,
        instalment_amount: form.plan === 'amount' ? form.instalment_amount : null, first_month: `${form.first_month || firstDefault}-01`,
        purpose: form.purpose, recover_from_final_pay: form.recover_from_final_pay,
        ...(hr ? { payment_reference: form.payment_reference, approve: form.approve } : {}),
      });
  };
  const title = detailsOnly ? 'Change loan details' : start.id ? 'Edit loan' : hr ? 'New staff loan' : 'Ask for a salary advance';
  return (
    <Drawer open title={title} subtitle={start.status === 'approved' ? 'Approved, not yet paid out' : hr ? undefined : 'HR reviews your request and tells you the outcome'} onClose={onClose}
      footer={<>
        <button type="button" onClick={onClose}>Cancel</button>
        <button className="primary" form="loan-form" disabled={busy || (!detailsOnly && !!p?.error)}>{detailsOnly || start.id ? 'Save' : hr ? (form.approve ? 'Record as approved' : 'Save for approval') : 'Send request'}</button>
      </>}>
      <form id="loan-form" className="form-grid" onSubmit={submit}>
        {!detailsOnly && hr && (
          <label style={{ gridColumn: '1 / -1' }}>Employee
            <select required value={form.employee_id} disabled={!!start.id} onChange={(e) => set({ employee_id: e.target.value })}>
              <option value="">Choose a person</option>
              {people.map((x: any) => <option key={x.id} value={x.id}>{x.is_me ? `${x.name} (me)` : x.name}{x.job_title ? `, ${x.job_title}` : ''}</option>)}
            </select>
            {person?.end_date && <span className="muted small">Leaves on {formatDate(person.end_date)}</span>}
          </label>
        )}
        {!detailsOnly && hr && (
          <label>Type
            <select value={form.kind} onChange={(e) => set({ kind: e.target.value })}>
              {Object.entries(KIND).map(([k, v]) => <option key={k} value={k}>{v}</option>)}
            </select>
          </label>
        )}
        {!detailsOnly && (
          <>
            <label>Amount<input type="number" required min={1} step={0.01} inputMode="decimal" value={form.amount} onChange={(e) => set({ amount: e.target.value })} />
              {pay > 0 && <span className="muted small">A month’s pay is about {money(pay)}</span>}
            </label>
            <label>{hr ? 'Issue date' : 'Needed by'}<input type="date" required value={form.issue_date} onChange={(e) => set({ issue_date: e.target.value })} /></label>
            {hr && <label>Interest (a year)<input type="number" min={0} max={100} step={0.001} inputMode="decimal" value={form.interest_rate} onChange={(e) => set({ interest_rate: e.target.value })} />
              <span className="muted small">Flat rate on the amount. 0 for none</span></label>}
            <fieldset style={{ gridColumn: '1 / -1', border: 0, padding: 0, margin: 0 }}>
              <legend className="small">Repay by</legend>
              <div style={{ display: 'flex', gap: 16, flexWrap: 'wrap' }}>
                <label style={{ flexDirection: 'row', alignItems: 'center', gap: 6 }}><input type="radio" name="plan" checked={form.plan === 'count'} onChange={() => set({ plan: 'count' })} /> A number of instalments</label>
                <label style={{ flexDirection: 'row', alignItems: 'center', gap: 6 }}><input type="radio" name="plan" checked={form.plan === 'amount'} onChange={() => set({ plan: 'amount' })} /> A fixed amount each month</label>
              </div>
            </fieldset>
            {form.plan === 'count'
              ? <label>Instalments<input type="number" required min={1} max={120} step={1} inputMode="numeric" value={form.instalments} onChange={(e) => set({ instalments: e.target.value })} /></label>
              : <label>Each month<input type="number" required min={0.01} step={0.01} inputMode="decimal" value={form.instalment_amount} onChange={(e) => set({ instalment_amount: e.target.value })} /></label>}
            <label>First deduction<input type="month" required value={form.first_month || firstDefault} onChange={(e) => set({ first_month: e.target.value })} /></label>
            {p && (
              <p className="small" style={{ gridColumn: '1 / -1', margin: 0, color: p.error ? 'var(--danger)' : undefined }}>
                {p.error || <>
                  {p.n} {p.n === 1 ? 'instalment' : 'monthly instalments'} of {money(p.each)}{p.n > 1 && p.last !== p.each ? `, the last ${money(p.last)}` : ''}.
                  {p.interest > 0 ? ` Interest ${money(p.interest)}, total ${money(p.total)}.` : ' No interest.'}
                  {pay > 0 && p.each > pay / 3 && <span style={{ color: 'var(--warn)' }}> More than a third of a month’s pay.</span>}
                </>}
              </p>
            )}
          </>
        )}
        <label style={{ gridColumn: '1 / -1' }}>Purpose<textarea required rows={3} maxLength={1000} placeholder="Rent deposit, medical bill, school fees" value={form.purpose} onChange={(e) => set({ purpose: e.target.value })} /></label>
        {hr && <label style={{ gridColumn: '1 / -1' }}>Payment reference<input maxLength={200} placeholder="Optional, for example the transfer reference" value={form.payment_reference} onChange={(e) => set({ payment_reference: e.target.value })} /></label>}
        <label style={{ gridColumn: '1 / -1', flexDirection: 'row', alignItems: 'center', gap: 8 }}>
          <input type="checkbox" checked={form.recover_from_final_pay} onChange={(e) => set({ recover_from_final_pay: e.target.checked })} disabled={!hr && !!start.id && start.status !== 'requested'} />
          If {hr ? 'they leave' : 'I leave'}, take what is left from the final pay
        </label>
        {hr && !start.id && (
          <label style={{ gridColumn: '1 / -1', flexDirection: 'row', alignItems: 'center', gap: 8 }}>
            <input type="checkbox" checked={form.approve} onChange={(e) => set({ approve: e.target.checked })} disabled={!!person?.is_me} />
            Record as approved by me{person?.is_me ? ' (not for your own loan)' : ''}
          </label>
        )}
        {!hr && <p className="muted small" style={{ gridColumn: '1 / -1' }}>Advances carry no interest. HR may change the number of instalments before approving.</p>}
      </form>
    </Drawer>
  );
}

function LoanDrawer({ loan, data, busy, act, onClose, onEdit }: {
  loan: any; data: any; busy: boolean; onClose: () => void; onEdit: (l: any) => void;
  act: (work: () => Promise<any>, done: string | ((r: any) => string), detail?: (r: any) => string | undefined) => Promise<any>;
}) {
  const [detail, setDetail] = useState<any>(null);
  const [err, setErr] = useState('');
  const [mode, setMode] = useState<Mode>('view');
  const [f, setF] = useState<any>({});
  const set = (patch: any) => setF((x: any) => ({ ...x, ...patch }));

  const fetchDetail = async () => {
    try { setDetail(await rpc('hr', 'loan_detail', { p_loan: loan.id })); setErr(''); } catch (e: any) { setErr(e.message); }
  };
  useEffect(() => { fetchDetail(); }, [loan]);

  const l = detail?.loan || loan;
  const st = l.state || {};
  const schedule: any[] = detail?.schedule || [];
  const dueRows = schedule.filter((i) => i.status === 'due');
  const accounts: any[] = data.accounts || [];
  const go = (m: Mode, init: any = {}) => { setMode(m); setF(init); };
  const doAct = async (work: () => Promise<any>, done: string | ((r: any) => string), detailFn?: (r: any) => string | undefined) => {
    const ok = await act(work, done, detailFn);
    if (ok) { setMode('view'); await fetchDetail(); }
    return ok;
  };

  const submit = (event: FormEvent) => {
    event.preventDefault();
    if (mode === 'issue') doAct(() => rpc('hr', 'loan_issue', { p_loan: l.id, p_data: f }), (r) => (r.posted ? 'Paid out and posted to the books' : 'Paid out'));
    if (mode === 'repay' || mode === 'settle') {
      doAct(() => rpc('hr', 'loan_repay', { p_loan: l.id, p_data: { ...f, settle: mode === 'settle' } }),
        (r) => (r.status === 'settled' ? 'Loan settled' : `${money(r.amount)} repayment recorded`),
        (r) => (num(r.waived_interest) > 0 ? `${money(r.waived_interest)} of interest waived` : num(r.in_payroll) > 0 ? `${money(r.in_payroll)} is still in a draft pay run` : undefined));
    }
    if (mode === 'skip') doAct(() => rpc('hr', 'loan_skip_month', { p_loan: l.id, p_month: f.month, p_note: f.note || null }),
      (r) => `Month skipped. The last instalment is now ${monthLabel(r.last_due)}`);
    if (mode === 'writeoff') doAct(() => rpc('hr', 'loan_write_off', { p_loan: l.id, p_reason: f.reason }), (r) => `${money(r.written_off)} written off`);
    if (mode === 'decline') doAct(() => rpc('hr', 'loan_decide', { p_loan: l.id, p_approve: false, p_note: f.note }), 'Request declined');
    if (mode === 'cancel') doAct(() => rpc('hr', 'loan_cancel', { p_loan: l.id, p_note: f.note || null }), l.is_mine && l.status === 'requested' ? 'Request withdrawn' : 'Loan cancelled');
  };
  const approve = () => doAct(() => rpc('hr', 'loan_decide', { p_loan: l.id, p_approve: true, p_note: null }), 'Approved. Pay it out when the money goes');
  const remove = async () => {
    if (!(await confirmDialog(`Delete ${KIND[l.kind].toLowerCase()} ${l.number}? This cannot be undone.`))) return;
    act(() => rpc('hr', 'loan_delete', { p_loan: l.id }), 'Loan deleted').then((ok: boolean) => { if (ok) onClose(); });
  };
  const undo = async (r: any) => {
    if (!(await confirmDialog(`Undo the ${money(r.amount)} repayment of ${formatDate(r.paid_on)}? Its instalments become due again.`))) return;
    doAct(() => rpc('hr', 'loan_repayment_void', { p_repayment: r.id }), 'Repayment undone');
  };

  const footer = mode !== 'view'
    ? <>
      <button type="button" onClick={() => setMode('view')}>Back</button>
      <button className={['writeoff', 'decline', 'cancel'].includes(mode) ? 'danger' : 'primary'} form="loan-act" disabled={busy}>
        {{ issue: 'Pay out', repay: 'Record repayment', settle: 'Settle loan', skip: 'Skip month', writeoff: 'Write off', decline: 'Decline', cancel: 'Cancel loan', view: '', details: '' }[mode]}
      </button>
    </>
    : <div className="row-actions" style={{ flexWrap: 'wrap', justifyContent: 'flex-end' }}>
      {l.can_delete && <button className="ghost" disabled={busy} onClick={remove}>Delete</button>}
      {l.can_cancel && <button className="ghost" disabled={busy} onClick={() => go('cancel', { note: '' })}>{l.is_mine && l.status === 'requested' ? 'Withdraw' : 'Cancel'}</button>}
      {(l.can_edit || l.can_edit_details) && <button disabled={busy} onClick={() => onEdit(l)}>{l.can_edit_details ? 'Change details' : 'Edit'}</button>}
      {l.can_decide && <button disabled={busy} onClick={() => go('decline', { note: '' })}>Decline</button>}
      {l.can_decide && <button className="primary" disabled={busy} onClick={approve}><Icon name="check" size={14} /> Approve</button>}
      {l.can_issue && <button className="primary" disabled={busy} onClick={() => go('issue', { issue_date: data.today, payment_method: 'bank_transfer', payment_reference: l.payment_reference || '', account_id: accounts[0]?.id || '', first_month: String(l.first_month).slice(0, 10) })}>Pay out</button>}
    </div>;

  return (
    <Drawer open width={640} title={`${KIND[l.kind]} ${l.number}`} subtitle={`${l.employee}${l.job_title ? `, ${l.job_title}` : ''}`} onClose={onClose} footer={footer}>
      {err && <ErrorNotice message={err} onRetry={fetchDetail} />}
      {mode === 'view' && (
        <div className="stack">
          <div className="row-actions" style={{ justifyContent: 'space-between', flexWrap: 'wrap' }}>
            <span className={`badge ${STATUS[l.status]?.badge}`}>{STATUS[l.status]?.label}</span>
            {l.status === 'active' && (
              <div className="row-actions" style={{ flexWrap: 'wrap' }}>
                {l.can_skip && <button className="small" disabled={busy} onClick={() => go('skip', { month: dueRows[0]?.due_month || '', note: '' })}>Skip a month</button>}
                {l.can_repay && <button className="small" disabled={busy} onClick={() => go('repay', { amount: '', paid_on: data.today, method: 'bank_transfer', account_id: accounts[0]?.id || '', reference: '', note: '' })}>Record repayment</button>}
                {l.can_repay && <button className="small" disabled={busy} onClick={() => go('settle', { paid_on: data.today, method: 'bank_transfer', account_id: accounts[0]?.id || '', reference: '', note: '', waive_interest: false })}>Settle early</button>}
                {l.can_write_off && <button className="small ghost" disabled={busy} onClick={() => go('writeoff', { reason: '' })}>Write off</button>}
              </div>
            )}
          </div>

          <dl className="small" style={{ display: 'grid', gridTemplateColumns: 'minmax(120px, auto) 1fr', gap: '6px 12px', margin: 0 }}>
            <dt className="muted">Amount</dt><dd style={{ margin: 0 }}>{money(l.amount)}{num(l.interest_rate) > 0 ? ` at ${pct(l.interest_rate)} a year, ${money(l.total_interest)} interest, ${money(l.total_repayable)} in all` : ', no interest'}</dd>
            <dt className="muted">Instalments</dt><dd style={{ margin: 0 }}>{st.count} × {money(st.first_amount)}, {monthLabel(l.first_month)} to {monthLabel(st.last_due)}</dd>
            {['active', 'settled', 'written_off'].includes(l.status) && <>
              <dt className="muted">Balance</dt><dd style={{ margin: 0 }}>{money(st.recovered)} repaid, {money(st.outstanding)} left{num(st.in_draft_run) > 0 ? ` (${money(st.in_draft_run)} in a draft pay run)` : ''}{num(st.overdue) > 0 && <span style={{ color: 'var(--danger)' }}>, {money(st.overdue)} overdue</span>}</dd>
            </>}
            <dt className="muted">Purpose</dt><dd style={{ margin: 0 }}>{l.purpose}</dd>
            <dt className="muted">Asked</dt><dd style={{ margin: 0 }}>{formatDate(l.requested_at)}{l.requested_by ? ` by ${l.requested_by}` : ''}</dd>
            {l.approver && <><dt className="muted">{l.status === 'cancelled' && !l.approved_at ? 'Declined by' : 'Approved by'}</dt><dd style={{ margin: 0 }}>{l.approver}{l.approved_at ? `, ${formatDate(l.approved_at)}` : ''}{l.decision_note ? `. “${l.decision_note}”` : ''}</dd></>}
            {l.issued_at && <><dt className="muted">Paid out</dt><dd style={{ margin: 0 }}>{formatDate(l.issue_date)}, {METHOD[l.payment_method] || l.payment_method}{l.payment_reference ? `, ref ${l.payment_reference}` : ''}{l.paid_from_name ? `, from ${l.paid_from_name}` : ''}{!l.books && ' (not posted to the books)'}</dd></>}
            <dt className="muted">If they leave</dt><dd style={{ margin: 0 }}>{l.recover_from_final_pay ? 'What is left comes off the final pay' : 'Not taken from the final pay'}{l.leaving ? `. Leaving ${formatDate(l.end_date)}` : ''}</dd>
            {l.status === 'written_off' && <><dt className="muted">Written off</dt><dd style={{ margin: 0 }}>{money(l.written_off_amount)} on {formatDate(l.written_off_at)}. {l.write_off_reason}</dd></>}
          </dl>

          <h3 style={{ margin: '8px 0 0' }}>Schedule</h3>
          {!detail ? <SkeletonTable rows={4} columns={4} /> : (
            <div className="table-wrap">
              <table>
                <thead><tr><th>#</th><th>Month</th><th>Amount</th>{num(l.interest_rate) > 0 && <th>Of which interest</th>}<th>Status</th></tr></thead>
                <tbody>
                  {schedule.map((i) => (
                    <tr key={i.id}>
                      <td>{i.seq}</td>
                      <td>{monthShort(i.due_month)}{i.skipped > 0 && <div className="muted small">Moved on {i.skipped}×</div>}</td>
                      <td>{money(i.amount)}{num(i.paid_amount) > 0 && i.status === 'due' && <div className="muted small">{money(i.paid_amount)} repaid, {money(i.open)} left</div>}</td>
                      {num(l.interest_rate) > 0 && <td>{money(i.interest)}</td>}
                      <td className="wrap">
                        <span className={`badge ${i.overdue ? 'overdue' : INSTALMENT[i.status]?.badge}`}>{i.overdue ? 'Overdue' : i.status === 'deducted' && ['approved', 'paid'].includes(i.run_status) ? 'Deducted' : INSTALMENT[i.status]?.label}</span>
                        {i.pay_run && <div className="muted small">{i.pay_run}{i.run_status === 'draft' ? ', draft' : ''}</div>}
                      </td>
                    </tr>
                  ))}
                </tbody>
              </table>
            </div>
          )}

          {(detail?.repayments || []).length > 0 && (
            <>
              <h3 style={{ margin: '8px 0 0' }}>Repayments outside payroll</h3>
              <div className="table-wrap">
                <table>
                  <thead><tr><th>Date</th><th>Amount</th><th>How</th><th /></tr></thead>
                  <tbody>
                    {detail.repayments.map((r: any) => (
                      <tr key={r.id} style={r.is_void ? { opacity: 0.55 } : undefined}>
                        <td>{formatDate(r.paid_on)}<div className="muted small">{r.kind === 'settlement' ? 'Early settlement' : 'Repayment'}{r.is_void ? ', undone' : ''}</div></td>
                        <td>{money(r.amount)}{num(r.waived_interest) > 0 && <div className="muted small">{money(r.waived_interest)} interest waived</div>}</td>
                        <td className="wrap small">{METHOD[r.method]}{r.reference ? `, ${r.reference}` : ''}{r.account ? <div className="muted">{r.account}</div> : null}{r.note && <div className="muted">{r.note}</div>}</td>
                        <td className="row-actions">{r.can_void && <button className="small ghost" disabled={busy} onClick={() => undo(r)}>Undo</button>}</td>
                      </tr>
                    ))}
                  </tbody>
                </table>
              </div>
            </>
          )}

          {(detail?.events || []).length > 0 && (
            <>
              <h3 style={{ margin: '8px 0 0' }}>History</h3>
              <ul className="small" style={{ margin: 0, paddingLeft: 18 }}>
                {detail.events.map((e: any, n: number) => (
                  <li key={n} style={{ marginBottom: 4 }}>
                    <b>{e.action.charAt(0).toUpperCase() + e.action.slice(1)}</b>{e.amount != null ? ` ${money(e.amount)}` : ''}{e.note ? `. ${e.note}` : ''}
                    <span className="muted"> {e.by ? `${e.by}, ` : ''}{formatDate(e.at)}</span>
                  </li>
                ))}
              </ul>
            </>
          )}
          {l.status === 'active' && <p className="muted small">Instalments come off pay when payroll runs. A month that is not deducted stays due and shows as overdue.</p>}
        </div>
      )}

      {mode !== 'view' && (
        <form id="loan-act" className="form-grid" onSubmit={submit}>
          {mode === 'issue' && (
            <>
              <p className="small" style={{ gridColumn: '1 / -1', margin: 0 }}>Record that {money(l.amount)} has been paid to {l.employee}. The schedule starts from the first deduction month.</p>
              <label>Paid on<input type="date" required max={data.today} value={f.issue_date} onChange={(e) => set({ issue_date: e.target.value })} /></label>
              <label>How<select value={f.payment_method} onChange={(e) => set({ payment_method: e.target.value })}>{Object.entries(METHOD).map(([k, v]) => <option key={k} value={k}>{v}</option>)}</select></label>
              {data.books && <label style={{ gridColumn: '1 / -1' }}>Paid from<select required value={f.account_id} onChange={(e) => set({ account_id: e.target.value })}>
                <option value="">Choose a bank or cash account</option>{accounts.map((a) => <option key={a.id} value={a.id}>{a.name}</option>)}</select>
                <span className="muted small">Posts Dr Staff Loans Receivable, Cr this account</span></label>}
              <label>Reference<input maxLength={200} value={f.payment_reference} onChange={(e) => set({ payment_reference: e.target.value })} placeholder="Optional" /></label>
              <label>First deduction<input type="month" required value={String(f.first_month || '').slice(0, 7)} onChange={(e) => set({ first_month: `${e.target.value}-01` })} /></label>
            </>
          )}
          {(mode === 'repay' || mode === 'settle') && (
            <>
              {mode === 'repay'
                ? <label>Amount<input type="number" required min={0.01} step={0.01} max={dueRows.reduce((t, i) => t + num(i.open), 0)} inputMode="decimal" value={f.amount} onChange={(e) => set({ amount: e.target.value })} />
                  <span className="muted small">Goes against the oldest instalments first. Up to {money(dueRows.reduce((t, i) => t + num(i.open), 0))}</span></label>
                : <div style={{ gridColumn: '1 / -1' }} className="small">
                  <p style={{ margin: 0 }}>Settle everything still due: <b>{money(dueRows.reduce((t, i) => t + num(i.open), 0) - (f.waive_interest ? dueRows.reduce((t, i) => t + Math.round((num(i.open) * num(i.interest) / num(i.amount)) * 100) / 100, 0) : 0))}</b>.</p>
                  {num(st.in_draft_run) > 0 && <p className="muted" style={{ margin: '4px 0 0' }}>{money(st.in_draft_run)} already sits in a draft pay run and is left to payroll.</p>}
                </div>}
              {mode === 'settle' && num(l.interest_rate) > 0 && (
                <label style={{ gridColumn: '1 / -1', flexDirection: 'row', alignItems: 'center', gap: 8 }}>
                  <input type="checkbox" checked={!!f.waive_interest} onChange={(e) => set({ waive_interest: e.target.checked })} /> Waive the interest not yet repaid
                </label>
              )}
              <label>Received on<input type="date" required max={data.today} value={f.paid_on} onChange={(e) => set({ paid_on: e.target.value })} /></label>
              <label>How<select value={f.method} onChange={(e) => set({ method: e.target.value })}>{Object.entries(METHOD).map(([k, v]) => <option key={k} value={k}>{v}</option>)}</select></label>
              {l.books && <label style={{ gridColumn: '1 / -1' }}>Paid into<select required value={f.account_id} onChange={(e) => set({ account_id: e.target.value })}>
                <option value="">Choose a bank or cash account</option>{accounts.map((a) => <option key={a.id} value={a.id}>{a.name}</option>)}</select></label>}
              <label>Reference<input maxLength={200} value={f.reference} onChange={(e) => set({ reference: e.target.value })} placeholder="Optional" /></label>
              <label style={{ gridColumn: '1 / -1' }}>Note<textarea rows={2} maxLength={1000} value={f.note} onChange={(e) => set({ note: e.target.value })} placeholder="Optional" /></label>
            </>
          )}
          {mode === 'skip' && (
            <>
              <label style={{ gridColumn: '1 / -1' }}>Month to skip
                <select required value={f.month} onChange={(e) => set({ month: e.target.value })}>
                  {Array.from(new Set(dueRows.map((i) => i.due_month))).map((m) => <option key={m} value={m}>{monthLabel(m)}</option>)}
                </select>
                <span className="muted small">That instalment and every later one move a month on. Nothing is lost, the loan just ends a month later.</span>
              </label>
              <label style={{ gridColumn: '1 / -1' }}>Reason<textarea rows={2} maxLength={1000} value={f.note} onChange={(e) => set({ note: e.target.value })} placeholder="Optional, for example a holiday month" /></label>
            </>
          )}
          {mode === 'writeoff' && (
            <>
              <p className="small" style={{ gridColumn: '1 / -1', margin: 0 }}>Stop recovering this loan. {money(st.principal_outstanding)} of principal is written off{l.books ? ' to Staff Loans Written Off' : ''}; interest not yet repaid is dropped. This cannot be undone.</p>
              <label style={{ gridColumn: '1 / -1' }}>Reason<textarea required rows={3} maxLength={1000} value={f.reason} onChange={(e) => set({ reason: e.target.value })} placeholder="Left without notice, hardship agreed by the directors" /></label>
            </>
          )}
          {(mode === 'decline' || mode === 'cancel') && (
            <label style={{ gridColumn: '1 / -1' }}>{mode === 'decline' ? 'Reason for declining' : 'Note'}
              <textarea required={mode === 'decline'} rows={3} maxLength={1000} value={f.note} onChange={(e) => set({ note: e.target.value })}
                placeholder={mode === 'decline' ? 'Two advances are already open' : 'Optional'} />
              {mode === 'cancel' && l.status === 'active' && <span className="muted small">The payout is reversed in the books.</span>}
            </label>
          )}
        </form>
      )}
    </Drawer>
  );
}
