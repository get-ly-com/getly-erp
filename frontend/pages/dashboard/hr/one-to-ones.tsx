import Link from 'next/link';
import { useRouter } from 'next/router';
import { FormEvent, useEffect, useState } from 'react';
import AppShell from '@/components/AppShell';
import Drawer from '@/components/Drawer';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import HrNav from '@/components/HrNav';
import Icon from '@/components/Icon';
import { SkeletonStats, SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { formatDate } from '@/lib/api';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import { confirmDialog } from '@/components/ConfirmDialog';

// 1:1 check-ins. A manager and a report meet on a cadence. Both add to a shared agenda beforehand, keep shared notes,
// agree actions (open ones carry over to the next meeting) and link the report's goals. Each person also has a private
// note only they can see. HR sees coverage figures only, never what was said.
export default function OneToOnes() {
  return <AppShell><OneToOnesApp /></AppShell>;
}

type Tab = 'team' | 'mine' | 'coverage';

const CADENCE: Record<string, string> = { weekly: 'Weekly', fortnightly: 'Fortnightly', monthly: 'Monthly' };
const TOPICS: Record<string, string> = {
  wellbeing: 'Wellbeing', priorities: 'Priorities', blockers: 'Blockers', growth: 'Growth', feedback: 'Feedback', other: 'Other',
};
// Talking-point templates: one tap adds a starter question under that topic
const TEMPLATES: [string, string][] = [
  ['wellbeing', 'How are you doing, really? How is your workload this week?'],
  ['priorities', 'What are your top three priorities until we next meet?'],
  ['blockers', 'Is anything slowing you down or blocking you right now?'],
  ['growth', 'What skill do you want to build next, and how can I help?'],
  ['feedback', 'What is one thing I could do differently to support you?'],
];
const PULSE = ['Very low', 'Low', 'Okay', 'Good', 'Great'];
const MEETING: Record<string, { label: string; badge: string }> = {
  planned: { label: 'Planned', badge: 'waiting' },
  held: { label: 'Held', badge: 'approved' },
  cancelled: { label: 'Cancelled', badge: 'cancelled' },
};

const addDays = (iso: string, days: number) => {
  const d = new Date(`${iso}T00:00:00`);
  d.setDate(d.getDate() + days);
  return `${d.getFullYear()}-${String(d.getMonth() + 1).padStart(2, '0')}-${String(d.getDate()).padStart(2, '0')}`;
};

function StatusBadge({ s, today }: { s: any; today: string }) {
  if (!s) return <span className="badge inactive">Not set up</span>;
  if (!s.active) return <span className="badge inactive">Switched off</span>;
  if (s.overdue) return <span className="badge overdue">Overdue</span>;
  if (s.next_on <= addDays(today, 2)) return <span className="badge waiting">Due soon</span>;
  return <span className="badge approved">On track</span>;
}

function OneToOnesApp() {
  const router = useRouter();
  const [data, setData] = useState<any>(null);
  const [error, setError] = useState('');
  const [tab, setTab] = useState<Tab | null>(null);
  const [setup, setSetup] = useState<any>(null);
  const [seriesId, setSeriesId] = useState<string | null>(null);
  const [meetingId, setMeetingId] = useState<string | null>(null);
  const [seriesKey, setSeriesKey] = useState(0);
  const { busy, run } = useSubmit();

  const load = async () => {
    try {
      const result = await rpc('hr', 'oo_overview');
      setData(result);
      setTab((t) => t || (result.reports?.length ? 'team' : (result.series || []).some((x: any) => x.role === 'report') ? 'mine' : result.is_hr ? 'coverage' : 'mine'));
      setError('');
    } catch (err: any) {
      setError(err.message);
    }
  };
  useEffect(() => { load(); }, []);
  useEffect(() => {
    if (typeof router.query.series === 'string') setSeriesId(router.query.series);
  }, [router.query.series]);

  const act = (work: () => Promise<any>, done: string) => run(async () => {
    try {
      const result = await work();
      toast.success(done);
      await load();
      return result ?? true;
    } catch (err: any) {
      toast.error('That did not go through', { detail: err.message });
      return false;
    }
  });

  const closeSeries = () => {
    setSeriesId(null);
    if (router.query.series) router.replace('/dashboard/hr/one-to-ones', undefined, { shallow: true });
  };

  const head = (
    <div className="page-head">
      <div>
        <h1>1:1 check-ins</h1>
        <p className="muted">Regular one-to-one meetings between a manager and each report. Agenda, notes and actions stay between the two of you.</p>
      </div>
      {data?.is_hr && (
        <div className="row-actions">
          <button className="primary always" onClick={() => setSetup({ hr: true, employee_id: '', cadence: 'fortnightly', next_on: data.today })}><Icon name="plus" size={15} /> Set up a 1:1</button>
        </div>
      )}
    </div>
  );

  if (!data) return <div className="stack"><HrNav />{head}{error ? <ErrorNotice title="1:1s didn’t load" message={error} onRetry={load} /> : <><SkeletonStats count={3} /><SkeletonTable rows={5} columns={5} /></>}</div>;

  const today: string = data.today;
  const reports: any[] = data.reports || [];
  const series: any[] = data.series || [];
  const mine = series.filter((x) => x.role === 'report');
  const formerReports = series.filter((x) => x.role === 'manager' && !reports.some((r) => r.series?.id === x.id));
  const tabs: [Tab, string][] = [
    ...(reports.length || formerReports.length ? [['team', 'My team'] as [Tab, string]] : []),
    ['mine', 'My 1:1s'],
    ...(data.is_hr ? [['coverage', 'Coverage'] as [Tab, string]] : []),
  ];
  const overdue = reports.filter((r) => r.series?.overdue).length;

  return (
    <div className="stack">
      <HrNav />
      {head}
      {error && <ErrorNotice message={error} onRetry={load} />}

      {!data.me && <p className="muted small">You do not have an employee record in this company, so you have no 1:1s of your own.{data.is_hr ? ' You can still set them up for others and see coverage.' : ' Ask HR to add you.'}</p>}

      {(reports.length > 0 || mine.length > 0) && (
        <div className="stats">
          {reports.length > 0 && <div className="card"><div className="stat-label">Reports</div><div className="stat-value">{reports.length}</div><div className="muted">{reports.filter((r) => r.series?.active).length} with a 1:1 running</div></div>}
          {reports.length > 0 && <div className="card"><div className="stat-label">Overdue</div><div className="stat-value" style={overdue ? { color: 'var(--danger)' } : undefined}>{overdue}</div><div className="muted">Past the next due date</div></div>}
          {mine.length > 0 && <div className="card"><div className="stat-label">My next 1:1</div><div className="stat-value">{formatDate(mine.filter((x) => x.active).map((x) => x.next_on).sort()[0]) || 'None'}</div><div className="muted">With {mine[0].manager}</div></div>}
        </div>
      )}

      {tabs.length > 1 && (
        <div className="tabs" role="tablist">
          {tabs.map(([key, label]) => (
            <button key={key} role="tab" aria-selected={tab === key} className={tab === key ? 'active' : ''} onClick={() => setTab(key)}>{label}</button>
          ))}
        </div>
      )}

      {tab === 'team' && (
        <div className="card table-wrap">
          {reports.length === 0 && formerReports.length === 0 ? <EmptyState compact icon="team" title="No direct reports" line="People who list you as their manager show here." /> : (
            <table>
              <thead><tr><th>Person</th><th>Cadence</th><th>Last met</th><th>Next due</th><th>Status</th><th>Open actions</th><th /></tr></thead>
              <tbody>
                {reports.map((r) => (
                  <tr key={r.employee_id}>
                    <td className="wrap"><b>{r.employee}</b>{r.job_title && <div className="muted small">{r.job_title}</div>}</td>
                    <td>{r.series ? CADENCE[r.series.cadence] : <span className="muted">None</span>}</td>
                    <td>{r.series?.last_met ? formatDate(r.series.last_met) : <span className="muted">Never</span>}</td>
                    <td>{r.series ? formatDate(r.series.next_on) : <span className="muted">Not set</span>}</td>
                    <td><StatusBadge s={r.series} today={today} /></td>
                    <td>{r.series?.open_actions ?? 0}</td>
                    <td className="row-actions">
                      {r.series
                        ? <button className="small primary" onClick={() => setSeriesId(r.series.id)}>Open</button>
                        : <button className="small primary" onClick={() => setSetup({ employee_id: r.employee_id, name: r.employee, cadence: 'fortnightly', next_on: today })}>Set up 1:1</button>}
                    </td>
                  </tr>
                ))}
                {formerReports.map((x) => (
                  <tr key={x.id}>
                    <td className="wrap"><b>{x.employee}</b><div className="muted small">No longer reports to you</div></td>
                    <td>{CADENCE[x.cadence]}</td>
                    <td>{x.last_met ? formatDate(x.last_met) : <span className="muted">Never</span>}</td>
                    <td>{formatDate(x.next_on)}</td>
                    <td><StatusBadge s={x} today={today} /></td>
                    <td>{x.open_actions}</td>
                    <td className="row-actions"><button className="small" onClick={() => setSeriesId(x.id)}>Open</button></td>
                  </tr>
                ))}
              </tbody>
            </table>
          )}
        </div>
      )}

      {tab === 'mine' && (
        mine.length === 0 ? (
          <div className="card"><EmptyState icon="meetings" title="No 1:1s yet" line="When your manager sets up a regular 1:1 with you, it shows here. You can add to the agenda before each meeting." /></div>
        ) : (
          <div className="card table-wrap">
            <table>
              <thead><tr><th>With</th><th>Cadence</th><th>Last met</th><th>Next</th><th>Status</th><th>Open actions</th><th /></tr></thead>
              <tbody>
                {mine.map((x) => (
                  <tr key={x.id}>
                    <td className="wrap"><b>{x.manager}</b><div className="muted small">Your manager</div></td>
                    <td>{CADENCE[x.cadence]}</td>
                    <td>{x.last_met ? formatDate(x.last_met) : <span className="muted">Never</span>}</td>
                    <td>{formatDate(x.next_on)}</td>
                    <td><StatusBadge s={x} today={today} /></td>
                    <td>{x.open_actions}</td>
                    <td className="row-actions"><button className="small primary" onClick={() => setSeriesId(x.id)}>Open</button></td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
        )
      )}

      {tab === 'coverage' && data.is_hr && <Coverage cov={data.coverage || {}} people={data.people || []} onSetup={(p) => setSetup({ hr: true, employee_id: p.id, name: p.name, cadence: 'fortnightly', next_on: today })} />}

      {setup && <SetupDrawer start={setup} people={data.people || []} busy={busy} onClose={() => setSetup(null)}
        onSave={async (form) => {
          const id = await act(() => rpc('hr', 'oo_series_save', { p_data: form }), '1:1 set up');
          if (id) { setSetup(null); if (!form.hr || reports.some((r) => r.employee_id === form.employee_id)) setSeriesId(String(id)); }
        }} />}

      {seriesId && <SeriesDrawer key={`${seriesId}-${seriesKey}`} id={seriesId} today={today} onClose={closeSeries} onChanged={load} onOpenMeeting={setMeetingId} />}
      {meetingId && <MeetingDrawer id={meetingId} today={today} onClose={() => { setMeetingId(null); setSeriesKey((k) => k + 1); }} onChanged={load} />}
    </div>
  );
}

function Coverage({ cov, people, onSetup }: { cov: any; people: any[]; onSetup: (p: any) => void }) {
  const without = people.filter((p) => !p.has_series);
  return (
    <>
      <p className="muted small"><Icon name="info" size={14} /> HR sees how many people are meeting their manager. Agendas, notes, actions and pulse ratings stay between the two people in each 1:1.</p>
      <div className="stats">
        <div className="card"><div className="stat-label">Met in the last 30 days</div><div className="stat-value">{cov.pct_30 == null ? 'None' : `${cov.pct_30}%`}</div><div className="muted">{cov.met_30 ?? 0} of {cov.people ?? 0} people with a manager</div></div>
        <div className="card"><div className="stat-label">With a 1:1 running</div><div className="stat-value">{cov.with_series ?? 0}</div><div className="muted">{without.length} without one</div></div>
        <div className="card"><div className="stat-label">Overdue</div><div className="stat-value" style={cov.overdue ? { color: 'var(--danger)' } : undefined}>{cov.overdue ?? 0}</div><div className="muted">People past their next due date</div></div>
        <div className="card"><div className="stat-label">Meetings held</div><div className="stat-value">{cov.held_30 ?? 0}</div><div className="muted">In the last 30 days</div></div>
      </div>
      <div className="card table-wrap">
        <h2 style={{ marginTop: 0 }}>By manager</h2>
        {(cov.by_manager || []).length === 0 ? <EmptyState compact icon="team" title="No 1:1s running yet" line="Managers set up 1:1s from this page, or you can set them up for them." /> : (
          <table>
            <thead><tr><th>Manager</th><th>1:1s running</th><th>Met in 30 days</th><th>Overdue</th></tr></thead>
            <tbody>
              {cov.by_manager.map((m: any) => (
                <tr key={m.manager_id}><td className="wrap">{m.manager}</td><td>{m.series}</td><td>{m.met}</td>
                  <td>{m.overdue ? <span className="badge overdue">{m.overdue}</span> : 0}</td></tr>
              ))}
            </tbody>
          </table>
        )}
      </div>
      {without.length > 0 && (
        <div className="card table-wrap">
          <h2 style={{ marginTop: 0 }}>No 1:1 with their manager</h2>
          <table>
            <thead><tr><th>Person</th><th>Manager</th><th /></tr></thead>
            <tbody>
              {without.map((p) => (
                <tr key={p.id}><td className="wrap">{p.name}</td><td className="wrap">{p.manager}</td>
                  <td className="row-actions"><button className="small" onClick={() => onSetup(p)}>Set up</button></td></tr>
              ))}
            </tbody>
          </table>
        </div>
      )}
    </>
  );
}

function SetupDrawer({ start, people, busy, onClose, onSave }: { start: any; people: any[]; busy: boolean; onClose: () => void; onSave: (form: any) => void }) {
  const [form, setForm] = useState<any>(start);
  const set = (patch: any) => setForm((f: any) => ({ ...f, ...patch }));
  const person = people.find((p) => p.id === form.employee_id);
  const submit = (e: FormEvent) => {
    e.preventDefault();
    onSave({ id: form.id, employee_id: form.employee_id, cadence: form.cadence, next_on: form.next_on, active: form.active ?? true, hr: form.hr });
  };
  return (
    <Drawer open title={form.id ? 'Change 1:1' : 'Set up a 1:1'} subtitle={form.name || person?.name || 'A regular meeting between a manager and a report'} onClose={onClose}
      footer={<><button type="button" onClick={onClose}>Cancel</button><button type="submit" form="oo-setup" className="primary" disabled={busy}>Save</button></>}>
      <form id="oo-setup" className="form-grid" onSubmit={submit}>
        {form.hr && !form.id && !start.employee_id && (
          <label style={{ gridColumn: '1 / -1' }}>Person
            <select required value={form.employee_id} onChange={(e) => set({ employee_id: e.target.value })}>
              <option value="">Choose a person</option>
              {people.map((p) => <option key={p.id} value={p.id} disabled={p.has_series}>{p.name}, manager {p.manager}{p.has_series ? ' (already running)' : ''}</option>)}
            </select>
          </label>
        )}
        {form.hr && person && <p className="muted small" style={{ gridColumn: '1 / -1' }}>The 1:1 is between {person.name} and their line manager, {person.manager}. You will not see its notes.</p>}
        <label>How often
          <select value={form.cadence} onChange={(e) => set({ cadence: e.target.value })}>
            {Object.entries(CADENCE).map(([k, v]) => <option key={k} value={k}>{v}</option>)}
          </select>
        </label>
        <label>Next 1:1<input type="date" required value={form.next_on} onChange={(e) => set({ next_on: e.target.value })} /></label>
        {form.id && (
          <label style={{ gridColumn: '1 / -1', flexDirection: 'row', alignItems: 'center', gap: 8 }}>
            <input type="checkbox" checked={form.active} onChange={(e) => set({ active: e.target.checked })} /> Running (switch off to pause reminders and overdue flags)
          </label>
        )}
      </form>
    </Drawer>
  );
}

function SeriesDrawer({ id, today, onClose, onChanged, onOpenMeeting }: {
  id: string; today: string; onClose: () => void; onChanged: () => void; onOpenMeeting: (id: string) => void;
}) {
  const [d, setD] = useState<any>(null);
  const [error, setError] = useState('');
  const [editing, setEditing] = useState(false);
  const [date, setDate] = useState('');
  const { busy, run } = useSubmit();
  const load = () => rpc('hr', 'oo_series_detail', { p_series: id }).then((x) => { setD(x); setDate((v) => v || x.next_on); setError(''); }).catch((e) => setError(e.message));
  useEffect(() => { load(); }, [id]);

  const open = (when?: string) => run(async () => {
    try {
      const mid = await rpc('hr', 'oo_meeting_open', { p_series: id, ...(when ? { p_date: when } : {}) });
      await load();
      onChanged();
      onOpenMeeting(String(mid));
    } catch (err: any) {
      toast.error('That did not go through', { detail: err.message });
    }
  });
  const save = (form: any) => run(async () => {
    try {
      await rpc('hr', 'oo_series_save', { p_data: { ...form, id } });
      toast.success('1:1 saved');
      setEditing(false);
      await load();
      onChanged();
    } catch (err: any) {
      toast.error('That did not go through', { detail: err.message });
    }
  });
  const remove = async () => {
    if (!(await confirmDialog(`Delete the 1:1 with ${d.employee} and every meeting, note and action in it? This cannot be undone.`))) return;
    run(async () => {
      try {
        await rpc('hr', 'oo_series_delete', { p_series: id });
        toast.success('1:1 deleted');
        onChanged();
        onClose();
      } catch (err: any) {
        toast.error('That did not go through', { detail: err.message });
      }
    });
  };

  const other = d ? (d.role === 'manager' ? d.employee : d.manager) : '';
  return (
    <Drawer open width={640} title={d ? `1:1 with ${other}` : '1:1'} subtitle={d ? `${CADENCE[d.cadence]}, next on ${formatDate(d.next_on)}${d.active ? '' : ' (switched off)'}` : undefined} onClose={onClose}
      footer={d && <>
        {d.role === 'manager' && <button type="button" className="ghost" disabled={busy} onClick={remove}>Delete</button>}
        {d.role === 'manager' && <button type="button" disabled={busy} onClick={() => setEditing(true)}>Change</button>}
        {d.active && <button type="button" className="primary" disabled={busy} onClick={() => open()}>{d.next_meeting ? 'Open next meeting' : 'Prepare next meeting'}</button>}
      </>}>
      {error && <ErrorNotice message={error} onRetry={load} />}
      {!d ? <SkeletonTable rows={4} columns={3} /> : (
        <div className="stack">
          {editing && (
            <div className="card">
              <SeriesForm d={d} busy={busy} onCancel={() => setEditing(false)} onSave={save} />
            </div>
          )}
          <div className="row-actions" style={{ justifyContent: 'flex-start', flexWrap: 'wrap' }}>
            <span className="muted small">Last met {d.last_met ? formatDate(d.last_met) : 'never'}</span>
            <StatusBadge s={d} today={today} />
            <Link className="small" href={`/dashboard/hr/employee/${d.employee_id}?tab=goals`}>{d.role === 'report' ? 'My goals' : `${d.employee}’s goals`}</Link>
          </div>

          <div className="card">
            <h3 style={{ marginTop: 0 }}>Open actions</h3>
            {d.open_actions_list.length === 0 ? <p className="muted small">No open actions. Actions agreed in a meeting stay here until they are done.</p> : (
              <ul style={{ margin: 0, paddingLeft: 18 }}>
                {d.open_actions_list.map((a: any) => (
                  <li key={a.id} className="small">{a.title} <span className="muted">({a.owner}{a.due_on ? `, due ${formatDate(a.due_on)}` : ''}, from {formatDate(a.raised_on)})</span></li>
                ))}
              </ul>
            )}
          </div>

          <div className="card table-wrap">
            <div className="row-actions" style={{ justifyContent: 'space-between', flexWrap: 'wrap' }}>
              <h3 style={{ margin: 0 }}>Meetings</h3>
              {d.active && (
                <div className="row-actions">
                  <input type="date" aria-label="Meeting date" value={date} onChange={(e) => setDate(e.target.value)} style={{ width: 'auto' }} />
                  <button className="small" disabled={busy || !date} onClick={() => open(date)}>Add meeting</button>
                </div>
              )}
            </div>
            {d.meetings.length === 0 ? <p className="muted small">No meetings yet. Prepare the next one to start the shared agenda.</p> : (
              <table>
                <thead><tr><th>Date</th><th>Status</th><th>Agenda</th><th>Actions</th><th>Pulse</th><th /></tr></thead>
                <tbody>
                  {d.meetings.map((m: any) => (
                    <tr key={m.id}>
                      <td>{formatDate(m.meet_on)}</td>
                      <td><span className={`badge ${MEETING[m.status]?.badge}`}>{MEETING[m.status]?.label}</span></td>
                      <td>{m.agenda}</td>
                      <td>{m.actions}</td>
                      <td>{m.mood ? `${m.mood} of 5` : <span className="muted">None</span>}</td>
                      <td className="row-actions"><button className="small" onClick={() => onOpenMeeting(m.id)}>Open</button></td>
                    </tr>
                  ))}
                </tbody>
              </table>
            )}
          </div>
        </div>
      )}
    </Drawer>
  );
}

function SeriesForm({ d, busy, onCancel, onSave }: { d: any; busy: boolean; onCancel: () => void; onSave: (form: any) => void }) {
  const [form, setForm] = useState({ cadence: d.cadence, next_on: d.next_on, active: d.active });
  return (
    <form className="form-grid" onSubmit={(e) => { e.preventDefault(); onSave(form); }}>
      <label>How often
        <select value={form.cadence} onChange={(e) => setForm({ ...form, cadence: e.target.value })}>
          {Object.entries(CADENCE).map(([k, v]) => <option key={k} value={k}>{v}</option>)}
        </select>
      </label>
      <label>Next 1:1<input type="date" required value={form.next_on} onChange={(e) => setForm({ ...form, next_on: e.target.value })} /></label>
      <label style={{ gridColumn: '1 / -1', flexDirection: 'row', alignItems: 'center', gap: 8 }}>
        <input type="checkbox" checked={form.active} onChange={(e) => setForm({ ...form, active: e.target.checked })} /> Running
      </label>
      <div className="row-actions" style={{ gridColumn: '1 / -1' }}>
        <button type="button" onClick={onCancel}>Cancel</button>
        <button className="primary" disabled={busy}>Save</button>
      </div>
    </form>
  );
}

function MeetingDrawer({ id, today, onClose, onChanged }: { id: string; today: string; onClose: () => void; onChanged: () => void }) {
  const [m, setM] = useState<any>(null);
  const [error, setError] = useState('');
  const [item, setItem] = useState({ topic: 'priorities', body: '' });
  const [shared, setShared] = useState('');
  const [priv, setPriv] = useState('');
  const [action, setAction] = useState({ title: '', owner_id: '', due_on: '' });
  const [date, setDate] = useState('');
  const { busy, run } = useSubmit();

  const load = async () => {
    try {
      const x = await rpc('hr', 'oo_meeting_detail', { p_meeting: id });
      setM(x);
      setShared(x.shared_notes || '');
      setPriv(x.private_note || '');
      setDate(x.meet_on);
      setAction((a) => ({ ...a, owner_id: a.owner_id || x.employee_id }));
      setError('');
    } catch (err: any) {
      setError(err.message);
    }
  };
  useEffect(() => { load(); }, [id]);

  const act = (work: () => Promise<any>, done?: string) => run(async () => {
    try {
      await work();
      if (done) toast.success(done);
      await load();
      onChanged();
      return true;
    } catch (err: any) {
      toast.error('That did not go through', { detail: err.message });
      return false;
    }
  });

  if (!m) {
    return <Drawer open width={680} title="1:1 meeting" onClose={onClose}>{error ? <ErrorNotice message={error} onRetry={load} /> : <SkeletonTable rows={5} columns={2} />}</Drawer>;
  }

  const other = m.role === 'manager' ? m.employee : m.manager;
  const addItem = (topic: string, body: string) => act(() => rpc('hr', 'oo_agenda_save', { p_meeting: id, p_data: { topic, body } }), 'Added to the agenda');
  const setStatus = async (status: string) => {
    if (status === 'cancelled' && !(await confirmDialog('Cancel this meeting? The next date moves on by the cadence.'))) return;
    act(() => rpc('hr', 'oo_meeting_status', { p_meeting: id, p_status: status }), status === 'held' ? 'Marked as held. Open actions carry over to the next meeting.' : status === 'cancelled' ? 'Meeting cancelled' : 'Meeting reopened');
  };
  const remove = async () => {
    if (!(await confirmDialog(`Delete the meeting on ${formatDate(m.meet_on)} with its agenda, notes and actions? This cannot be undone.`))) return;
    run(async () => {
      try {
        await rpc('hr', 'oo_meeting_delete', { p_meeting: id });
        toast.success('Meeting deleted');
        onChanged();
        onClose();
      } catch (err: any) {
        toast.error('That did not go through', { detail: err.message });
      }
    });
  };

  return (
    <Drawer open width={680} title={`1:1 with ${other}`} subtitle={`${formatDate(m.meet_on)}, ${MEETING[m.status]?.label.toLowerCase()}`} onClose={onClose}
      footer={<>
        {(m.status !== 'held' || m.role === 'manager') && <button type="button" className="ghost" disabled={busy} onClick={remove}>Delete</button>}
        {m.status === 'planned' && <button type="button" disabled={busy} onClick={() => setStatus('cancelled')}>Cancel meeting</button>}
        {m.status !== 'planned' && <button type="button" disabled={busy} onClick={() => setStatus('planned')}>Reopen</button>}
        {m.status === 'planned' && <button type="button" className="primary" disabled={busy || m.meet_on > today} title={m.meet_on > today ? 'You can mark it held on the day' : undefined} onClick={() => setStatus('held')}><Icon name="check" size={14} /> Mark as held</button>}
      </>}>
      <div className="stack">
        {error && <ErrorNotice message={error} onRetry={load} />}
        {m.status === 'planned' && (
          <div className="row-actions" style={{ justifyContent: 'flex-start', flexWrap: 'wrap' }}>
            <label className="muted small" style={{ display: 'flex', gap: 8, alignItems: 'center' }}>Date
              <input type="date" value={date} onChange={(e) => setDate(e.target.value)} style={{ width: 'auto' }} />
            </label>
            {date && date !== m.meet_on && <button className="small" disabled={busy} onClick={() => act(() => rpc('hr', 'oo_meeting_save', { p_meeting: id, p_data: { meet_on: date } }), 'Meeting moved')}>Move meeting</button>}
          </div>
        )}

        <section className="card">
          <h3 style={{ marginTop: 0 }}>Shared agenda</h3>
          <p className="muted small">You and {other} can both add talking points before the meeting.</p>
          {m.agenda.length === 0 ? <p className="muted small">Nothing on the agenda yet.</p> : (
            <ul style={{ listStyle: 'none', padding: 0, margin: '0 0 12px' }}>
              {m.agenda.map((a: any) => (
                <li key={a.id} style={{ display: 'flex', gap: 8, alignItems: 'flex-start', padding: '6px 0', borderBottom: '1px solid var(--border)' }}>
                  <input type="checkbox" aria-label={`Discussed: ${a.body}`} checked={a.discussed} disabled={busy}
                    onChange={(e) => act(() => rpc('hr', 'oo_agenda_save', { p_meeting: id, p_data: { id: a.id, discussed: e.target.checked } }))} />
                  <div style={{ flex: 1, minWidth: 0 }}>
                    <span className="badge new" style={{ marginRight: 6 }}>{TOPICS[a.topic]}</span>
                    <span style={a.discussed ? { textDecoration: 'line-through', opacity: 0.7 } : undefined}>{a.body}</span>
                    <div className="muted small">Added by {a.mine ? 'you' : a.by}</div>
                  </div>
                  {a.mine && <button className="small ghost" disabled={busy} aria-label={`Remove ${a.body}`} onClick={() => act(() => rpc('hr', 'oo_agenda_delete', { p_item: a.id }), 'Removed')}>Remove</button>}
                </li>
              ))}
            </ul>
          )}
          <div style={{ display: 'flex', gap: 6, flexWrap: 'wrap', marginBottom: 8 }}>
            <span className="muted small" style={{ alignSelf: 'center' }}>Templates:</span>
            {TEMPLATES.map(([topic, body]) => (
              <button key={topic} type="button" className="small" disabled={busy} title={body} onClick={() => addItem(topic, body)}>{TOPICS[topic]}</button>
            ))}
          </div>
          <form className="form-grid" onSubmit={async (e) => { e.preventDefault(); if (await addItem(item.topic, item.body)) setItem({ ...item, body: '' }); }}>
            <label>Topic
              <select value={item.topic} onChange={(e) => setItem({ ...item, topic: e.target.value })}>
                {Object.entries(TOPICS).map(([k, v]) => <option key={k} value={k}>{v}</option>)}
              </select>
            </label>
            <label>Talking point<input required maxLength={2000} value={item.body} onChange={(e) => setItem({ ...item, body: e.target.value })} placeholder="What do you want to talk about?" /></label>
            <div className="row-actions" style={{ gridColumn: '1 / -1' }}><button className="small primary" disabled={busy}>Add to agenda</button></div>
          </form>
        </section>

        <section className="card">
          <h3 style={{ marginTop: 0 }}>Pulse</h3>
          {m.role === 'report' ? (
            <>
              <p className="muted small">How are you feeling about work right now? Optional, and only you and {m.manager} see it.</p>
              <div style={{ display: 'flex', gap: 6, flexWrap: 'wrap' }}>
                {PULSE.map((label, i) => (
                  <button key={label} type="button" className={`small ${m.mood === i + 1 ? 'primary' : ''}`} aria-pressed={m.mood === i + 1} disabled={busy}
                    onClick={() => act(() => rpc('hr', 'oo_meeting_save', { p_meeting: id, p_data: { mood: m.mood === i + 1 ? null : i + 1 } }), 'Pulse saved')}>
                    {i + 1} {label}
                  </button>
                ))}
              </div>
            </>
          ) : <p className="small">{m.mood ? `${m.employee} gave ${m.mood} of 5 (${PULSE[m.mood - 1].toLowerCase()}).` : <span className="muted">{m.employee} has not given a pulse rating.</span>}</p>}
        </section>

        <section className="card">
          <h3 style={{ marginTop: 0 }}>Agreed actions</h3>
          {m.actions.length === 0 ? <p className="muted small">No actions yet. Anything not done carries over to the next meeting.</p> : (
            <ul style={{ listStyle: 'none', padding: 0, margin: '0 0 12px' }}>
              {m.actions.map((a: any) => (
                <li key={a.id} style={{ display: 'flex', gap: 8, alignItems: 'flex-start', padding: '6px 0', borderBottom: '1px solid var(--border)' }}>
                  <input type="checkbox" aria-label={`Done: ${a.title}`} checked={a.done} disabled={busy}
                    onChange={(e) => act(() => rpc('hr', 'oo_action_save', { p_data: { id: a.id, done: e.target.checked } }), e.target.checked ? 'Action done' : 'Action reopened')} />
                  <div style={{ flex: 1, minWidth: 0 }}>
                    <span style={a.done ? { textDecoration: 'line-through', opacity: 0.7 } : undefined}>{a.title}</span>
                    <div className="muted small">
                      {a.owner}{a.due_on ? `, due ${formatDate(a.due_on)}` : ''}
                      {a.carried && `, carried over from ${formatDate(a.raised_on)}`}
                    </div>
                    <div style={{ display: 'flex', gap: 6, marginTop: 2 }}>
                      {a.carried && <span className="badge waiting">Carried over</span>}
                      {a.overdue && <span className="badge overdue">Overdue</span>}
                    </div>
                  </div>
                  {!a.carried && <button className="small ghost" disabled={busy} aria-label={`Delete ${a.title}`} onClick={async () => { if ((await confirmDialog('Delete this action?'))) act(() => rpc('hr', 'oo_action_delete', { p_action: a.id }), 'Action deleted'); }}>Delete</button>}
                </li>
              ))}
            </ul>
          )}
          <form className="form-grid" onSubmit={async (e) => {
            e.preventDefault();
            if (await act(() => rpc('hr', 'oo_action_save', { p_data: { meeting_id: id, ...action, due_on: action.due_on || null } }), 'Action added')) setAction({ ...action, title: '', due_on: '' });
          }}>
            <label style={{ gridColumn: '1 / -1' }}>Action<input required maxLength={500} value={action.title} onChange={(e) => setAction({ ...action, title: e.target.value })} placeholder="What was agreed?" /></label>
            <label>Owner
              <select value={action.owner_id} onChange={(e) => setAction({ ...action, owner_id: e.target.value })}>
                <option value={m.employee_id}>{m.employee}{m.role === 'report' ? ' (me)' : ''}</option>
                <option value={m.manager_id}>{m.manager}{m.role === 'manager' ? ' (me)' : ''}</option>
              </select>
            </label>
            <label>Due<input type="date" value={action.due_on} onChange={(e) => setAction({ ...action, due_on: e.target.value })} /></label>
            <div className="row-actions" style={{ gridColumn: '1 / -1' }}><button className="small primary" disabled={busy}>Add action</button></div>
          </form>
        </section>

        <section className="card">
          <div className="row-actions" style={{ justifyContent: 'space-between', flexWrap: 'wrap' }}>
            <h3 style={{ margin: 0 }}>Goals</h3>
            <Link className="small" href={`/dashboard/hr/employee/${m.employee_id}?tab=goals`}>Open goals</Link>
          </div>
          {m.goals.length === 0 ? <p className="muted small">{m.employee} has no open goals. Add them on the goals page.</p> : (
            <>
              <p className="muted small">Tick the goals you talked about in this meeting.</p>
              <ul style={{ listStyle: 'none', padding: 0, margin: 0 }}>
                {m.goals.map((g: any) => (
                  <li key={g.id} style={{ display: 'flex', gap: 8, alignItems: 'center', padding: '4px 0' }}>
                    <input type="checkbox" aria-label={`Discussed goal ${g.title}`} checked={g.linked} disabled={busy}
                      onChange={(e) => act(() => rpc('hr', 'oo_goal_link', { p_meeting: id, p_goal: g.id, p_linked: e.target.checked }))} />
                    <span style={{ flex: 1, minWidth: 0 }}>{g.title}<span className="muted small"> {Math.round(Number(g.progress) || 0)}%{g.due_date ? `, due ${formatDate(g.due_date)}` : ''}</span></span>
                  </li>
                ))}
              </ul>
            </>
          )}
        </section>

        <section className="card">
          <h3 style={{ marginTop: 0 }}>Shared notes</h3>
          <p className="muted small">Only you and {other} can see these. HR and admins cannot.</p>
          <textarea rows={6} maxLength={20000} value={shared} onChange={(e) => setShared(e.target.value)} placeholder="What you talked about and decided" aria-label="Shared notes" />
          <div className="row-actions" style={{ marginTop: 8 }}>
            <button className="small primary" disabled={busy || shared === (m.shared_notes || '')} onClick={() => act(() => rpc('hr', 'oo_meeting_save', { p_meeting: id, p_data: { shared_notes: shared } }), 'Shared notes saved')}>Save shared notes</button>
          </div>
        </section>

        <section className="card">
          <h3 style={{ marginTop: 0 }}><Icon name="info" size={15} /> My private note</h3>
          <p className="muted small">Only you can see this. {other} cannot, and nor can HR or admins.</p>
          <textarea rows={4} maxLength={20000} value={priv} onChange={(e) => setPriv(e.target.value)} placeholder="Thoughts to keep to yourself" aria-label="Private note" />
          <div className="row-actions" style={{ marginTop: 8 }}>
            <button className="small primary" disabled={busy || priv === (m.private_note || '')} onClick={() => act(() => rpc('hr', 'oo_private_note_save', { p_meeting: id, p_body: priv }), 'Private note saved')}>Save private note</button>
          </div>
        </section>
      </div>
    </Drawer>
  );
}
