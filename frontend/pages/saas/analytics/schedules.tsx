import { plainError } from '../../../lib/plainError';
import Link from 'next/link';
import { useRouter } from 'next/router';
import { FormEvent, useCallback, useEffect, useState } from 'react';
import AnalyticsNav from '@/components/AnalyticsNav';
import ErrorNotice from '@/components/ErrorNotice';
import AppShell from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import Modal from '@/components/Modal';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import s from '@/styles/dashboards.module.css';

export default function Schedules() {
  return <AppShell><SchedulesApp /></AppShell>;
}

type Person = { user_id: string; name: string; email: string };
type Run = { id: string; status: string; manual: boolean; recipients: number; delivered: number; error: string | null; started_at: string; finished_at: string | null };
type Schedule = {
  id: string; name: string; target: 'report' | 'dashboard'; report_id: string | null; dashboard_id: string | null; target_name: string | null;
  period: string; frequency: 'daily' | 'weekly' | 'monthly'; weekday: number; month_day: number; send_time: string; timezone: string;
  recipients: string[]; recipient_names: string[]; format: 'html' | 'html_csv'; active: boolean; next_run_at: string | null;
  created_by_name: string; can_edit: boolean; last_run: Run | null;
};
type Data = { can_create: boolean; email_ready: boolean; schedules: Schedule[]; team: Person[]; reports: { id: string; name: string }[]; dashboards: { id: string; name: string }[] };

const DAYS = ['Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday', 'Sunday'];
const PERIODS = [
  { id: 'month', name: 'This month so far' },
  { id: 'last_month', name: 'Last month' },
  { id: 'quarter', name: 'This quarter' },
  { id: 'year', name: 'This year' },
  { id: '12', name: 'Last 12 months' },
  { id: 'saved', name: 'As saved on the report or tile' }
];
const STATUS: Record<string, { label: string; badge: string }> = {
  running: { label: 'Building', badge: 'pending' },
  sending: { label: 'Sending', badge: 'pending' },
  sent: { label: 'Sent', badge: 'paid' },
  partial: { label: 'Partly sent', badge: 'overdue' },
  failed: { label: 'Didn’t send', badge: 'overdue' },
  skipped: { label: 'Skipped', badge: '' }
};

const when = (iso: string | null) => (iso ? new Date(iso).toLocaleString(undefined, { weekday: 'short', day: 'numeric', month: 'short', hour: 'numeric', minute: '2-digit' }) : '—');
const ordinal = (n: number) => `${n}${n % 10 === 1 && n !== 11 ? 'st' : n % 10 === 2 && n !== 12 ? 'nd' : n % 10 === 3 && n !== 13 ? 'rd' : 'th'}`;
const cadence = (x: Schedule) => {
  const time = x.send_time.slice(0, 5);
  if (x.frequency === 'daily') return `Every day at ${time}`;
  if (x.frequency === 'weekly') return `Every ${DAYS[x.weekday - 1]} at ${time}`;
  return `On the ${ordinal(x.month_day)} of each month at ${time}${x.month_day > 28 ? ' (or the last day)' : ''}`;
};

function SchedulesApp() {
  const router = useRouter();
  const [data, setData] = useState<Data | null>(null);
  const [error, setError] = useState('');
  const [editing, setEditing] = useState<Schedule | 'new' | null>(null);
  const [preset, setPreset] = useState<Partial<Schedule> | null>(null);
  const [history, setHistory] = useState<Schedule | null>(null);

  const load = useCallback(() => rpc<Data>('analytics', 'list_schedules').then((d) => { setData(d); setError(''); return d; }).catch((err) => { setError(err.message); return null; }), []);

  useEffect(() => {
    if (!router.isReady) return;
    load().then((d) => {
      const dash = typeof router.query.dashboard === 'string' ? router.query.dashboard : '';
      if (d?.can_create && dash && d.dashboards.some((x) => x.id === dash)) {
        setPreset({ target: 'dashboard', dashboard_id: dash, name: d.dashboards.find((x) => x.id === dash)?.name });
        setEditing('new');
      }
    });
  }, [router.isReady]);

  const sendNow = async (x: Schedule) => {
    try {
      const r = await rpc<{ skipped?: boolean }>('analytics', 'send_schedule_now', { p_schedule: x.id });
      if (r.skipped) toast.info('Not sent', { detail: 'Emails aren’t sent from the demo company.' });
      else toast.success('On its way', { detail: `"${x.name}" goes out in the next minute or two.` });
      setTimeout(load, 1500);
    } catch (err: any) {
      toast.error('Not sent', { detail: err.message });
    }
  };

  const remove = async (x: Schedule) => {
    if (!window.confirm(`Stop and delete the schedule "${x.name}"? Its send history goes too.`)) return;
    try {
      await rpc('analytics', 'delete_schedule', { p_schedule: x.id });
      load();
    } catch (err: any) {
      setError(err.message);
    }
  };

  return (
    <div className="stack">
      <AnalyticsNav />
      <div className="page-head">
        <div>
          <p className="muted small"><Link href="/saas/analytics/dashboards">Dashboards</Link> · <Link href="/saas/analytics/reports">Reports</Link></p>
          <h1>Scheduled emails</h1>
          <p className="muted">Send a saved report or a dashboard to people on your team every day, week or month. The numbers are worked out fresh each time.</p>
        </div>
        <div className="row-actions">
          {data?.can_create && <button className="primary" onClick={() => { setPreset(null); setEditing('new'); }}>New schedule</button>}
        </div>
      </div>
      {error && <ErrorNotice message={error} onRetry={() => { load(); }} />}
      {data && !data.email_ready && <p className="notice" role="status" aria-live="polite">Email sending isn’t switched on for Get-ly yet, so schedules will be logged as not sent until it is.</p>}

      {!data ? (error ? null : <SkeletonTable rows={3} columns={5} />) : data.schedules.length === 0 ? (
        <div className="card">
          <EmptyState icon="analytics" title="No scheduled emails yet"
            line={data.can_create ? 'Pick a saved report or a dashboard, who gets it, and when.' : 'Schedules your team sets up will show here.'}
            action={data.can_create ? { label: 'New schedule', onClick: () => setEditing('new') } : undefined} />
        </div>
      ) : (
        <div className="card table-wrap">
          <table>
            <thead><tr><th>Name</th><th>Sends</th><th>When</th><th>To</th><th>Last sent</th><th>Next</th><th /></tr></thead>
            <tbody>
              {data.schedules.map((x) => {
                const last = x.last_run ? STATUS[x.last_run.status] : null;
                return (
                  <tr key={x.id}>
                    <td className="wrap"><strong>{x.name}</strong>{!x.active && <> <span className="badge">Paused</span></>}</td>
                    <td className="wrap">{x.target === 'dashboard' ? 'Dashboard' : 'Report'}: {x.target_name || '—'}{x.format === 'html_csv' && <span className="muted small"> · with CSV</span>}</td>
                    <td className="wrap">{cadence(x)} <span className="muted small">({x.timezone})</span></td>
                    <td className="wrap">{x.recipient_names.join(', ')}</td>
                    <td>
                      {last ? <button className="link" onClick={() => setHistory(x)}><span className={`badge ${last.badge}`}>{last.label}</span> {when(x.last_run!.started_at)}</button> : <span className="muted">Not yet</span>}
                    </td>
                    <td>{x.active ? when(x.next_run_at) : '—'}</td>
                    <td>
                      <div className="row-actions">
                        <button className="small ghost" onClick={() => setHistory(x)}>History</button>
                        {x.can_edit && <button className="small ghost" onClick={() => sendNow(x)}>Send now</button>}
                        {x.can_edit && <button className="small ghost" onClick={() => setEditing(x)}>Edit</button>}
                        {x.can_edit && <button className="small ghost danger" onClick={() => remove(x)}>Delete</button>}
                      </div>
                    </td>
                  </tr>
                );
              })}
            </tbody>
          </table>
        </div>
      )}

      {editing && data && (
        <ScheduleForm data={data} schedule={editing === 'new' ? null : editing} preset={preset}
          onClose={() => setEditing(null)} onSaved={() => { setEditing(null); load(); }} />
      )}
      {history && <RunHistory schedule={history} onClose={() => setHistory(null)} />}
    </div>
  );
}

function ScheduleForm({ data, schedule, preset, onClose, onSaved }: {
  data: Data; schedule: Schedule | null; preset: Partial<Schedule> | null; onClose: () => void; onSaved: () => void;
}) {
  const start = schedule || preset || {};
  const zone = (() => { try { return Intl.DateTimeFormat().resolvedOptions().timeZone || 'UTC'; } catch { return 'UTC'; } })();
  const [form, setForm] = useState({
    name: start.name || '',
    target: (start.target || (data.reports.length ? 'report' : 'dashboard')) as 'report' | 'dashboard',
    report_id: start.report_id || data.reports[0]?.id || '',
    dashboard_id: start.dashboard_id || data.dashboards[0]?.id || '',
    period: start.period || 'month',
    frequency: start.frequency || 'weekly',
    weekday: start.weekday || 1,
    month_day: start.month_day || 1,
    send_time: (start.send_time || '08:00').slice(0, 5),
    timezone: start.timezone || zone,
    format: start.format || 'html',
    active: start.active ?? true,
    recipients: new Set<string>(start.recipients || data.team.filter((p) => p.email).slice(0, 1).map((p) => p.user_id))
  });
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const set = (change: Partial<typeof form>) => setForm({ ...form, ...change });
  const toggle = (id: string) => {
    const next = new Set(form.recipients);
    if (next.has(id)) next.delete(id); else next.add(id);
    set({ recipients: next });
  };

  const submit = (event: FormEvent) => {
    event.preventDefault();
    run(async () => {
      try {
        await rpc('analytics', 'save_schedule', { p_id: schedule?.id || null, p_data: { ...form, recipients: Array.from(form.recipients) } });
        toast.success(schedule ? 'Schedule saved' : 'Schedule set up', { detail: `"${form.name.trim()}" will go out ${form.frequency === 'daily' ? 'every day' : form.frequency === 'weekly' ? 'every week' : 'every month'}.` });
        onSaved();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };

  const nothing = form.target === 'report' ? !data.reports.length : !data.dashboards.length;
  return (
    <Modal title={schedule ? 'Edit schedule' : 'New schedule'} onClose={onClose}>
      <form onSubmit={submit}>
        <div className="form-grid">
          <label>Name<input required autoFocus maxLength={80} value={form.name} placeholder="Like Weekly sales for the team" onChange={(e) => set({ name: e.target.value })} /></label>
          <label>Send
            <select value={form.target} onChange={(e) => set({ target: e.target.value as any })}>
              <option value="report">A saved report</option>
              <option value="dashboard">A dashboard</option>
            </select>
          </label>
          {form.target === 'report' ? (
            <label>Report
              <select value={form.report_id} onChange={(e) => set({ report_id: e.target.value })} disabled={!data.reports.length}>
                {data.reports.length === 0 && <option value="">No saved reports yet</option>}
                {data.reports.map((r) => <option key={r.id} value={r.id}>{r.name}</option>)}
              </select>
            </label>
          ) : (
            <label>Dashboard
              <select value={form.dashboard_id} onChange={(e) => set({ dashboard_id: e.target.value })} disabled={!data.dashboards.length}>
                {data.dashboards.length === 0 && <option value="">No dashboards yet</option>}
                {data.dashboards.map((r) => <option key={r.id} value={r.id}>{r.name}</option>)}
              </select>
            </label>
          )}
          <label>Numbers for
            <select value={form.period} onChange={(e) => set({ period: e.target.value })}>
              {PERIODS.map((p) => <option key={p.id} value={p.id}>{p.name}</option>)}
            </select>
          </label>
          <label>How often
            <select value={form.frequency} onChange={(e) => set({ frequency: e.target.value as any })}>
              <option value="daily">Every day</option><option value="weekly">Every week</option><option value="monthly">Every month</option>
            </select>
          </label>
          {form.frequency === 'weekly' && (
            <label>On
              <select value={form.weekday} onChange={(e) => set({ weekday: Number(e.target.value) })}>
                {DAYS.map((d, i) => <option key={d} value={i + 1}>{d}</option>)}
              </select>
            </label>
          )}
          {form.frequency === 'monthly' && (
            <label>Day of the month<input type="number" min={1} max={31} value={form.month_day} onChange={(e) => set({ month_day: Number(e.target.value) })} /></label>
          )}
          <label>At<input type="time" required value={form.send_time} onChange={(e) => set({ send_time: e.target.value })} /></label>
          <label>Time zone<input required value={form.timezone} onChange={(e) => set({ timezone: e.target.value })} placeholder="Like Europe/London" /></label>
          <label>Format
            <select value={form.format} onChange={(e) => set({ format: e.target.value as any })}>
              <option value="html">Email with the numbers</option>
              <option value="html_csv">Email with the numbers and a CSV file</option>
            </select>
          </label>
        </div>
        <fieldset style={{ border: 0, padding: 0, margin: '12px 0 0' }}>
          <legend className="small">Send it to</legend>
          <div className={s.people}>
            {data.team.map((p) => (
              <label key={p.user_id} className="check">
                <input type="checkbox" checked={form.recipients.has(p.user_id)} onChange={() => toggle(p.user_id)} />
                {p.name}{p.email && p.email !== p.name ? <span className="muted small"> · {p.email}</span> : null}
              </label>
            ))}
          </div>
          <p className="muted small">Only people in this company can get it. The numbers are what you can see, so check before sending payroll to the whole team.</p>
        </fieldset>
        {schedule && <label className="check"><input type="checkbox" checked={form.active} onChange={(e) => set({ active: e.target.checked })} /> Keep sending (untick to pause)</label>}
        <ErrorNotice message={error} />
        <div className="form-actions">
          <button type="button" onClick={onClose}>Cancel</button>
          <button className="primary" disabled={busy || nothing}>{busy ? 'Saving…' : 'Save schedule'}</button>
        </div>
      </form>
    </Modal>
  );
}

function RunHistory({ schedule, onClose }: { schedule: Schedule; onClose: () => void }) {
  const [runs, setRuns] = useState<Run[] | null>(null);
  const [error, setError] = useState('');
  useEffect(() => {
    rpc<Run[]>('analytics', 'schedule_runs', { p_schedule: schedule.id }).then(setRuns).catch((err) => setError(err.message));
  }, [schedule.id]);
  return (
    <Modal title={`Sends of ${schedule.name}`} onClose={onClose}>
      <ErrorNotice message={error} />
      {!runs ? (error ? null : <SkeletonTable rows={3} columns={3} />) : runs.length === 0 ? (
        <EmptyState compact icon="inbox" title="Nothing sent yet" line={schedule.next_run_at ? `The first one goes ${when(schedule.next_run_at)}.` : undefined} />
      ) : (
        <div className="table-wrap">
          <table>
            <thead><tr><th>When</th><th>What happened</th><th className="num">Delivered</th></tr></thead>
            <tbody>
              {runs.map((r) => (
                <tr key={r.id}>
                  <td>{when(r.started_at)}{r.manual && <span className="muted small"> · sent by hand</span>}</td>
                  <td className="wrap"><span className={`badge ${STATUS[r.status]?.badge || ''}`}>{STATUS[r.status]?.label || r.status}</span>{r.error && <div className="muted small">{plainError(r.error)}</div>}</td>
                  <td className="num">{r.recipients ? `${r.delivered} of ${r.recipients}` : '—'}</td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      )}
      <div className="form-actions"><button type="button" onClick={onClose}>Close</button></div>
    </Modal>
  );
}
