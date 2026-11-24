import Link from 'next/link';
import { Fragment, useCallback, useEffect, useState } from 'react';
import Icon from '@/components/Icon';
import { timeOf, timeZone } from '@/components/HrWork';
import { MobileExpenseForm, MobileLeaveForm } from '@/components/MobileForms';
import { toast } from '@/components/Toast';
import { api, money } from '@/lib/api';
import { rpc } from '@/lib/db';
import { isOffline, recall, remember, runOrQueue, useOffline } from '@/lib/offline';
import { clearStaffNotes, keepCopy, keepPayslip, keptPayslips, queueStaff, readCopy, StaffOp, useStaffQueue } from '@/lib/offlineStaff';
import s from '@/styles/mobile.module.css';

// One simple phone home: clock in or out, new expense, request leave, my payslips and approvals
// waiting for me. Everything here opens and works with no signal, from the last copy kept on the
// phone; what was done offline waits on the phone and is sent once when the signal is back.

type Home = { me: any; categories: any[]; types: any[]; approvals: any[]; at: number };
type View = 'home' | 'approvals' | 'payslips';

const HOME_KEY = 'mobile-home';
const ATTENDANCE_KEY = 'hr-attendance-me'; // shared with the Attendance page, so both show the same clock
const OFFLINE_KINDS = ['leave', 'expense'];

const ago = (at: number) => {
  const minutes = Math.round((Date.now() - at) / 60000);
  if (minutes < 1) return 'just now';
  if (minutes < 60) return `${minutes} min ago`;
  const hours = Math.round(minutes / 60);
  if (hours < 24) return `${hours} h ago`;
  return new Date(at).toLocaleDateString(undefined, { day: 'numeric', month: 'short' });
};

const monthOf = (iso?: string) => (iso ? new Date(`${iso.slice(0, 10)}T00:00:00`).toLocaleDateString(undefined, { month: 'long', year: 'numeric' }) : 'Payslip');

export default function MobileHome() {
  const [home, setHome] = useState<Home | null>(null);
  const [clock, setClock] = useState<any>(null);
  const [view, setView] = useState<View>('home');
  const [form, setForm] = useState<'expense' | 'leave' | null>(null);
  const [busy, setBusy] = useState(false);
  const [loadError, setLoadError] = useState('');
  const staff = useStaffQueue();
  const clockQueue = useOffline();
  const online = staff.online;

  const load = useCallback(async () => {
    const kept = readCopy<Home>(HOME_KEY);
    if (kept) setHome(kept.value);
    const att = recall(ATTENDANCE_KEY);
    if (att) setClock(att.value);
    if (isOffline()) return;
    try {
      const [me, categories, types, inbox, attendance] = await Promise.all([
        rpc('hr', 'me'),
        api.get('/api/hr/expense-categories').catch(() => kept?.value.categories || []),
        api.get('/api/hr/leave-types').catch(() => kept?.value.types || []),
        rpc('core', 'approvals_inbox').catch(() => null),
        api.get(`/api/hr/attendance/me?tz=${encodeURIComponent(timeZone())}`).catch(() => null)
      ]);
      const next: Home = {
        me, categories: categories || [], types: types || [],
        approvals: inbox?.items || kept?.value.approvals || [], at: Date.now()
      };
      setHome(next);
      keepCopy(HOME_KEY, next);
      if (attendance) {
        setClock(attendance);
        remember(ATTENDANCE_KEY, attendance);
      }
      setLoadError('');
    } catch (err: any) {
      if (!kept) setLoadError(err.message);
    }
  }, []);

  useEffect(() => { load(); }, [load]);
  // Fresh copy once what was waiting has gone out
  useEffect(() => {
    const again = () => { setTimeout(load, 1500); };
    window.addEventListener('online', again);
    return () => window.removeEventListener('online', again);
  }, [load]);

  const employee = home?.me?.employee || null;
  const decisions = staff.ops.filter((op) => op.kind === 'decision');
  const decidedIds = new Set(decisions.map((op) => op.args.id));
  const waitingApprovals = (home?.approvals || []).filter((item) => !decidedIds.has(String(item.key).split(':')[1]));
  const clockedIn = Boolean(clock?.clocked_in_since);
  const waitingCount = staff.ops.length + clockQueue.pending.length;

  const doClock = async () => {
    if (busy) return;
    if (!employee && !clock) return toast.error('Your sign-in isn’t linked to an employee', { detail: 'Ask an owner or admin to link it.' });
    setBusy(true);
    const action = clockedIn ? 'out' : 'in';
    try {
      const sent = await runOrQueue('clock', { p_action: action, p_tz: timeZone() }, action === 'in' ? 'Clock in' : 'Clock out');
      const now = new Date().toISOString();
      if (sent.queued) {
        const next = { ...(clock || {}), clocked_in_since: action === 'in' ? now : null };
        setClock(next);
        remember(ATTENDANCE_KEY, next);
        toast.info(`${action === 'in' ? 'Clocked in' : 'Clocked out'} at ${timeOf(now)}`, { detail: 'Saved on this phone. It sends when you’re back online.' });
      } else {
        if (sent.result?.already) toast.info(action === 'in' ? 'You were already clocked in' : 'You were already clocked out');
        else toast.success(action === 'in' ? `Clocked in at ${timeOf(now)}` : `Clocked out at ${timeOf(now)}`);
        const fresh = await api.get(`/api/hr/attendance/me?tz=${encodeURIComponent(timeZone())}`).catch(() => null);
        const next = fresh || { ...(clock || {}), clocked_in_since: action === 'in' ? now : null };
        setClock(next);
        remember(ATTENDANCE_KEY, next);
      }
    } catch (err: any) {
      toast.error('That did not go through', { detail: err.message });
    } finally {
      setBusy(false);
    }
  };

  const decide = async (item: any, status: 'approved' | 'rejected') => {
    const [kind, id] = String(item.key).split(':');
    const note = status === 'rejected' ? window.prompt('Reason for saying no (optional, they will see it)', '') : '';
    if (note === null) return;
    try {
      const sent = await queueStaff('decision', { kind, id, status, note }, `${status === 'approved' ? 'Approve' : 'Decline'}: ${item.title}`);
      if (sent.queued) {
        toast.info(status === 'approved' ? 'Approval saved on this phone' : 'Decline saved on this phone', { detail: 'It is applied when you’re back online.' });
      } else if (sent.result?.already) {
        const who = sent.result.by === 'you' ? 'You had' : `${sent.result.by} had`;
        toast.info('Already decided', { detail: `${who} already ${sent.result.status === 'rejected' ? 'declined' : sent.result.status} it.` });
        load();
      } else {
        toast.success(status === 'approved' ? 'Approved' : 'Declined', { detail: 'They will get a note.' });
        load();
      }
    } catch (err: any) {
      toast.error('That did not go through', { detail: err.message });
    }
  };

  if (!home && loadError) {
    return (
      <div className={s.home}>
        <p className="error">{loadError}</p>
        <button onClick={load}>Try again</button>
      </div>
    );
  }
  if (!home) {
    return (
      <div className={s.home}>
        <StatusLine online={online} waiting={waitingCount} at={null} />
        <p className="muted">{online ? 'Loading…' : 'Nothing is kept on this phone yet. Open this screen once with signal, then it works offline.'}</p>
      </div>
    );
  }

  if (view === 'approvals') {
    return (
      <div className={s.home}>
        <button className={`ghost ${s.back}`} onClick={() => setView('home')}>← Back</button>
        <h2 style={{ margin: 0 }}>Waiting for you <span className="count-pill">{waitingApprovals.length}</span></h2>
        <StatusLine online={online} waiting={waitingCount} at={home.at} />
        {decisions.length > 0 && (
          <ul className={s.list} aria-label="Decisions waiting to send">
            {decisions.map((op) => <QueuedRow key={op.id} op={op} />)}
          </ul>
        )}
        {waitingApprovals.length === 0 ? <p className="muted">Nothing is waiting for you.</p> : (
          <ul className={s.list}>
            {waitingApprovals.map((item) => {
              const canHere = OFFLINE_KINDS.includes(item.kind);
              return (
                <li key={item.key} className={s.item}>
                  <div>
                    <strong>{item.title}</strong>
                    <span className="muted small">{item.detail}{item.amount ? ` · ${money(item.amount)}` : ''}</span>
                  </div>
                  <div className={s.itemActions}>
                    {canHere ? (
                      <>
                        <button className="small" onClick={() => decide(item, 'rejected')}>Decline</button>
                        <button className="primary small" onClick={() => decide(item, 'approved')}><Icon name="check" size={14} /> Approve</button>
                      </>
                    ) : online ? <Link className="button small" href={item.link || '/dashboard/today'}>Open</Link> : <span className="muted small">Needs signal</span>}
                  </div>
                </li>
              );
            })}
          </ul>
        )}
        <p className="muted small">Leave and expense claims can be decided with no signal; they are applied in the order you made them. If someone else decided first, you’ll be told who.</p>
      </div>
    );
  }

  if (view === 'payslips') return <Payslips list={home.me?.payslips || []} online={online} onBack={() => setView('home')} />;

  return (
    <div className={s.home}>
      <StatusLine online={online} waiting={waitingCount} at={home.at} />
      <div className={s.tiles}>
        <button className={`${s.tile} ${s.tileWide} ${clockedIn ? s.clockOut : s.clockIn}`} onClick={doClock} disabled={busy}>
          <span className={s.tileIcon}><Icon name="clock" size={22} /></span>
          <strong>{clockedIn ? 'Clock out' : 'Clock in'}</strong>
          <small>{clockedIn ? `In since ${timeOf(clock.clocked_in_since)}` : 'Tap to start your day'}</small>
        </button>
        <button className={s.tile} onClick={() => (employee ? setForm('expense') : toast.error('Your sign-in isn’t linked to an employee', { detail: 'Ask an owner or admin to link it.' }))}>
          <span className={s.tileIcon}><Icon name="money" size={22} /></span>
          <strong>New expense</strong><small>Snap the receipt</small>
        </button>
        <button className={s.tile} onClick={() => (employee ? setForm('leave') : toast.error('Your sign-in isn’t linked to an employee', { detail: 'Ask an owner or admin to link it.' }))}>
          <span className={s.tileIcon}><Icon name="leave" size={22} /></span>
          <strong>Request leave</strong><small>Days off, sick, half day</small>
        </button>
        <button className={s.tile} onClick={() => setView('payslips')}>
          <span className={s.tileIcon}><Icon name="paid" size={22} /></span>
          <strong>My payslips</strong><small>Last 3 opened work offline</small>
        </button>
        <button className={s.tile} onClick={() => setView('approvals')}>
          <span className={s.tileTop}><span className={s.tileIcon}><Icon name="inbox" size={22} /></span>{waitingApprovals.length > 0 && <span className={s.count}>{waitingApprovals.length}</span>}</span>
          <strong>Approvals</strong><small>{waitingApprovals.length ? 'Waiting for you' : 'Nothing waiting'}</small>
        </button>
      </div>

      {(staff.ops.length > 0 || clockQueue.pending.length > 0) && (
        <section>
          <h3 className="small muted" style={{ margin: '0 0 6px' }}>Waiting to send</h3>
          <ul className={s.list}>
            {clockQueue.pending.map((op) => (
              <li key={op.id} className={`${s.item} ${s.queued}`}><div><strong>{op.label}</strong><span className="muted small">Made {new Date(op.at).toLocaleTimeString(undefined, { hour: 'numeric', minute: '2-digit' })}</span></div></li>
            ))}
            {staff.ops.map((op) => <QueuedRow key={op.id} op={op} />)}
          </ul>
          {online && <div className={s.formActions} style={{ marginTop: 8 }}><button onClick={() => { staff.flush(); clockQueue.flush(); }}>Send now</button></div>}
        </section>
      )}

      {staff.notes.length > 0 && (
        <section>
          <h3 className="small muted" style={{ margin: '0 0 6px' }}>Sent from offline</h3>
          <ul className={s.list}>
            {staff.notes.slice(0, 5).map((note) => (
              <li key={note.id} className={`${s.item} ${note.tone === 'error' ? s.noteError : note.tone === 'info' ? s.noteInfo : s.noteOk}`}>
                <div><strong>{note.label}</strong><span className="muted small">{note.tone === 'error' ? 'Didn’t go through: ' : ''}{note.text}</span></div>
              </li>
            ))}
          </ul>
          <button className="ghost small" onClick={clearStaffNotes}>Clear</button>
        </section>
      )}

      {form === 'expense' && employee && (
        <MobileExpenseForm employee={employee} categories={home.categories} onClose={() => setForm(null)} onDone={(queued) => { if (!queued) load(); }} />
      )}
      {form === 'leave' && employee && (
        <MobileLeaveForm employee={employee} types={home.types} balances={home.me?.balances} onClose={() => setForm(null)} onDone={(queued) => { if (!queued) load(); }} />
      )}
    </div>
  );
}

function StatusLine({ online, waiting, at }: { online: boolean; waiting: number; at: number | null }) {
  return (
    <div className={s.status} role="status" aria-live="polite">
      <span className={`${s.badge} ${online ? s.online : s.offline}`}>{online ? 'Online' : 'Offline'}</span>
      {waiting > 0 && <span className={`${s.badge} ${s.waiting}`}>{waiting} waiting to send</span>}
      {!online && at && <span className="muted small">Last updated {ago(at)}</span>}
    </div>
  );
}

function QueuedRow({ op }: { op: StaffOp }) {
  return (
    <li className={`${s.item} ${s.queued}`}>
      <div>
        <strong>{op.label}</strong>
        <span className="muted small">Saved on this phone {new Date(op.at).toLocaleTimeString(undefined, { hour: 'numeric', minute: '2-digit' })}{op.photo ? ', with receipt' : ''}</span>
      </div>
    </li>
  );
}

function Payslips({ list, online, onBack }: { list: any[]; online: boolean; onBack: () => void }) {
  const [open, setOpen] = useState<{ id: string; slip: any } | null>(null);
  const [error, setError] = useState('');
  const kept = keptPayslips();
  const keptIds = new Set(kept.map((row) => row.id));
  // Offline, the payslips kept on the phone are listed even if the list itself is older
  const rows = list.length ? list : kept.map((row) => ({ id: row.id, period_start: row.slip?.run?.period_start, pay_date: row.slip?.run?.pay_date, net: row.slip?.line?.net }));

  const show = async (id: string) => {
    setError('');
    const copy = kept.find((row) => row.id === id);
    if (!online || isOffline()) {
      if (copy) return setOpen(copy);
      return setError('This payslip isn’t kept on this phone. Open it once with signal and it stays readable offline.');
    }
    try {
      const slip = await rpc('hr', 'payslip', { p_line: id });
      keepPayslip(id, slip);
      setOpen({ id, slip });
    } catch (err: any) {
      if (copy) return setOpen(copy);
      setError(err.message);
    }
  };

  if (open) {
    const { line, run, employee, currency, company } = open.slip || {};
    const m = (v: any) => money(Number(v || 0), currency || undefined);
    const deductions: [string, any][] = [
      ['Income tax', line?.income_tax], ['Employee contributions', line?.employee_contributions], ['Benefits', line?.benefit_deduction],
      ['Loan repayment', line?.loan_deduction], ['Unpaid days', line?.unpaid_deduction], ['Other deductions', line?.other_deductions]
    ];
    return (
      <div className={s.home}>
        <button className={`ghost ${s.back}`} onClick={() => setOpen(null)}>← Payslips</button>
        <section className="card">
          <h2 style={{ marginTop: 0 }}>{monthOf(run?.period_start)}</h2>
          <p className="muted small" style={{ marginTop: 0 }}>{company}{employee?.name ? ` · ${employee.name}` : ''}{run?.pay_date ? ` · Paid ${new Date(`${run.pay_date}T00:00:00`).toLocaleDateString()}` : ''}</p>
          <dl className={s.slip}>
            <dt>Base pay</dt><dd>{m(line?.base_pay)}</dd>
            {Number(line?.overtime_amount) > 0 && <><dt>Overtime</dt><dd>{m(line.overtime_amount)}</dd></>}
            {Number(line?.additions) > 0 && <><dt>Additions</dt><dd>{m(line.additions)}</dd></>}
            <dt><strong>Gross</strong></dt><dd><strong>{m(line?.gross)}</strong></dd>
            {deductions.filter(([, v]) => Number(v) > 0).map(([label, v]) => <Fragment key={label}><dt>{label}</dt><dd>−{m(v)}</dd></Fragment>)}
            <dt className={s.slipNet}>Take-home pay</dt><dd className={s.slipNet}>{m(line?.net)}</dd>
          </dl>
          {online && <p style={{ marginBottom: 0 }}><Link href={`/dashboard/hr/payslip/${open.id}`}>Open the full payslip to print or save</Link></p>}
        </section>
      </div>
    );
  }

  return (
    <div className={s.home}>
      <button className={`ghost ${s.back}`} onClick={onBack}>← Back</button>
      <h2 style={{ margin: 0 }}>My payslips</h2>
      {error && <p className="error" role="alert">{error}</p>}
      {rows.length === 0 ? <p className="muted">No payslips yet. They show here once a pay run is approved.</p> : (
        <ul className={s.list}>
          {rows.map((row) => (
            <li key={row.id}>
              <button className={s.item} style={{ width: '100%', textAlign: 'left', font: 'inherit', cursor: 'pointer' }} onClick={() => show(row.id)}>
                <div>
                  <strong>{monthOf(row.period_start)}</strong>
                  <span className="muted small">{keptIds.has(row.id) ? 'Kept on this phone' : online ? 'Tap to open' : 'Needs signal'}</span>
                </div>
                {row.net !== undefined && row.net !== null && <span>{money(Number(row.net))}</span>}
              </button>
            </li>
          ))}
        </ul>
      )}
      <p className="muted small">The last 3 payslips you open stay readable with no signal. Older copies are removed from the phone.</p>
    </div>
  );
}
