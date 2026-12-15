import { FormEvent, useCallback, useEffect, useState } from 'react';
import AppShell from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import HrNav from '@/components/HrNav';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import Segmented from '@/components/ui/Segmented';
import Stat from '@/components/ui/Stat';
import { formatDate, money, today } from '@/lib/api';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';

// Leave in hours, leave and pay, and sharing the leave calendar (8110, 8111, 8112).
// Shift workers lose hours, not days; payroll needs to know who was off unpaid; teams want leave in their own calendar.
export default function LeaveHoursPay() {
  return <AppShell><LeaveHoursPayApp /></AppShell>;
}

type View = 'hours' | 'pay' | 'share';

type HoursRow = { id: string; employee: string; leave_type: string; paid: boolean; start: string; end: string; days: number; shifts: number; hours: number; why: string };
type HoursData = { total_hours: number; total_days: number; without_shifts: number; rows: HoursRow[] };
type PayRow = { id: string; employee: string; leave_type: string; paid: boolean; start: string; end: string; days_in_period: number; daily_rate: number | null; deduction: number | null; why: string };
type PayData = { unpaid_days: number; paid_days: number; deduction_total: number; missing_pay: number; rows: PayRow[] };

const monthStart = () => `${today().slice(0, 8)}01`;
const monthEnd = () => {
  const d = new Date(`${monthStart()}T00:00:00`);
  const last = new Date(d.getFullYear(), d.getMonth() + 1, 0);
  return `${last.getFullYear()}-${String(last.getMonth() + 1).padStart(2, '0')}-${String(last.getDate()).padStart(2, '0')}`;
};
const num = (n: number) => Number(n).toLocaleString(undefined, { maximumFractionDigits: 2 });

function LeaveHoursPayApp() {
  const [view, setView] = useState<View>('hours');
  const [from, setFrom] = useState(monthStart());
  const [to, setTo] = useState(monthEnd());

  return (
    <div className="stack">
      <HrNav />
      <div className="page-head">
        <div>
          <h1>Leave in hours and pay</h1>
          <p className="muted">See approved leave as rota hours, what it means for this month’s pay, and download it for your own calendar.</p>
        </div>
      </div>
      <div className="card">
        <div className="form-grid">
          <label>From<input type="date" value={from} onChange={(e) => setFrom(e.target.value)} /></label>
          <label>To<input type="date" value={to} onChange={(e) => setTo(e.target.value)} /></label>
        </div>
        <Segmented<View> label="Show" value={view} onChange={setView}
          options={[{ value: 'hours', label: 'Leave in hours' }, { value: 'pay', label: 'Leave and pay' }, { value: 'share', label: 'Share calendar' }]} />
      </div>
      {view === 'hours' && <HoursView from={from} to={to} />}
      {view === 'pay' && <PayView from={from} to={to} />}
      {view === 'share' && <ShareView from={from} to={to} />}
    </div>
  );
}

function useLoad<T>(name: string, from: string, to: string) {
  const [data, setData] = useState<T | null>(null);
  const [error, setError] = useState('');
  const load = useCallback(async () => {
    setData(null);
    try { setData(await rpc<T>('hr', name, { p_from: from, p_to: to })); setError(''); }
    catch (err: any) { setError(err.message); }
  }, [name, from, to]);
  useEffect(() => { if (from && to) load(); }, [load, from, to]);
  return { data, error, load };
}

function HoursView({ from, to }: { from: string; to: string }) {
  const { data, error, load } = useLoad<HoursData>('lv8110_leave_hours', from, to);
  if (error) return <ErrorNotice title="Leave in hours didn’t load" message={error} onRetry={load} />;
  if (!data) return <SkeletonTable rows={4} columns={6} />;
  if (!data.rows.length) return <div className="card"><EmptyState icon="calendar" title="No approved leave in these dates" line="Approved leave shows here with the rota hours it covers." /></div>;
  return (
    <>
      <div className="stats">
        <Stat label="Days off" value={num(data.total_days)} note="Approved leave in these dates" />
        <Stat label="Rota hours off" value={num(data.total_hours)} note="Shift hours, after breaks" />
        <Stat label="No shifts on rota" value={data.without_shifts} tone={data.without_shifts ? 'warn' : undefined} note="Counted in days only" />
      </div>
      <div className="card">
        <table>
          <thead><tr><th>Person</th><th>Leave</th><th>Dates</th><th>Days</th><th>Shifts</th><th>Hours</th><th>Why</th></tr></thead>
          <tbody>
            {data.rows.map((r) => (
              <tr key={r.id}>
                <td>{r.employee}</td>
                <td>{r.leave_type}{!r.paid && <span className="badge"> Unpaid</span>}</td>
                <td>{formatDate(r.start)}{r.end !== r.start ? ` to ${formatDate(r.end)}` : ''}</td>
                <td>{num(r.days)}</td><td>{r.shifts}</td><td>{num(r.hours)}</td>
                <td className="muted small">{r.why}</td>
              </tr>
            ))}
          </tbody>
        </table>
      </div>
    </>
  );
}

function PayView({ from, to }: { from: string; to: string }) {
  const { data, error, load } = useLoad<PayData>('lv8111_period_leave', from, to);
  if (error) return <ErrorNotice title="Leave and pay didn’t load" message={error} onRetry={load} />;
  if (!data) return <SkeletonTable rows={4} columns={6} />;
  if (!data.rows.length) return <div className="card"><EmptyState icon="calendar" title="No approved leave in this pay period" line="Pick the dates of your pay period to see who was off and what it means for pay." /></div>;
  return (
    <>
      <div className="stats">
        <Stat label="Unpaid days" value={num(data.unpaid_days)} />
        <Stat label="Paid days off" value={num(data.paid_days)} />
        <Stat label="Estimated deductions" value={money(data.deduction_total)} note="Check before payroll" />
        <Stat label="No pay set" value={data.missing_pay} tone={data.missing_pay ? 'warn' : undefined} note="Unpaid leave we could not cost" />
      </div>
      <div className="card">
        <p className="muted small">These are estimates for payroll to check. Nothing is taken off pay automatically.</p>
        <table>
          <thead><tr><th>Person</th><th>Leave</th><th>Dates</th><th>Days in period</th><th>Daily rate</th><th>Deduction</th><th>Why</th></tr></thead>
          <tbody>
            {data.rows.map((r) => (
              <tr key={r.id}>
                <td>{r.employee}</td>
                <td>{r.leave_type}{r.paid ? '' : ' (unpaid)'}</td>
                <td>{formatDate(r.start)}{r.end !== r.start ? ` to ${formatDate(r.end)}` : ''}</td>
                <td>{num(r.days_in_period)}</td>
                <td>{r.daily_rate == null ? '-' : money(r.daily_rate)}</td>
                <td>{r.deduction == null ? '-' : money(r.deduction)}</td>
                <td className="muted small">{r.why}</td>
              </tr>
            ))}
          </tbody>
        </table>
      </div>
    </>
  );
}

function ShareView({ from, to }: { from: string; to: string }) {
  const { busy, run } = useSubmit();
  const download = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      try {
        const text = await rpc<string>('hr', 'lv8112_leave_ics', { p_from: from, p_to: to });
        const url = URL.createObjectURL(new Blob([text], { type: 'text/calendar;charset=utf-8' }));
        const a = document.createElement('a');
        a.href = url;
        a.download = `team-leave-${from}-to-${to}.ics`;
        a.click();
        URL.revokeObjectURL(url);
        toast.success('Calendar file downloaded');
      } catch (err: any) {
        toast.error('Could not make the calendar file', { detail: err.message });
      }
    });
  };
  return (
    <form className="card stack" onSubmit={download}>
      <h2>Share the leave calendar</h2>
      <p className="muted">
        Download approved leave for these dates as a calendar file. Open it in Outlook, Google Calendar or Apple Calendar,
        or send it to your team. It shows each person’s name and type of leave only, never the reason, and only people you are allowed to see.
      </p>
      <div><button className="primary" type="submit" disabled={busy}>{busy ? 'Making file…' : 'Download calendar file'}</button></div>
    </form>
  );
}
