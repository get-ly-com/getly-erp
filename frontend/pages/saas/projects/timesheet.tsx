import Link from 'next/link';
import { FormEvent, useEffect, useState } from 'react';
import AppShell, { useAccount } from '@/components/AppShell';
import ErrorNotice from '@/components/ErrorNotice';
import EmptyState from '@/components/EmptyState';
import { TimeStatus } from '@/components/ProjectForms';
import ProjectsNav from '@/components/ProjectsNav';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { api, formatDate, today } from '@/lib/api';
import useSubmit from '@/lib/useSubmit';
import Icon from '@/components/Icon';
import s from '@/styles/projects.module.css';

export default function Timesheet() {
  return <AppShell><TimesheetApp /></AppShell>;
}

// Monday of the week a day falls in, as YYYY-MM-DD
const mondayOf = (day: string) => {
  const date = new Date(`${day}T00:00:00`);
  date.setDate(date.getDate() - ((date.getDay() + 6) % 7));
  return plain(date);
};
const plain = (date: Date) => new Date(date.getTime() - date.getTimezoneOffset() * 60000).toISOString().slice(0, 10);
const addDays = (day: string, days: number) => {
  const date = new Date(`${day}T00:00:00`);
  date.setDate(date.getDate() + days);
  return plain(date);
};
const weekday = (day: string) => new Date(`${day}T00:00:00`).toLocaleDateString(undefined, { weekday: 'short', day: 'numeric' });

function TimesheetApp() {
  const canEdit = useAccount()?.canEdit;
  const [from, setFrom] = useState(() => mondayOf(today()));
  const [sheet, setSheet] = useState<any>(null);
  const [projects, setProjects] = useState<any[]>([]);
  const [tasks, setTasks] = useState<any[]>([]);
  const [form, setForm] = useState({ project_id: '', task_id: '', entry_date: today(), hours: '', note: '' });
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();

  const load = async () => {
    try {
      setSheet(await api.get(`/api/projects/timesheet?from=${from}`));
      setError('');
    } catch (err: any) {
      setError(err.message);
    }
  };

  useEffect(() => {
    setSheet(null);
    load();
  }, [from]);

  useEffect(() => {
    api.get('/api/projects').then((list) => setProjects(list.filter((row: any) => !['done', 'cancelled'].includes(row.status)))).catch(() => setProjects([]));
  }, []);

  useEffect(() => {
    setTasks([]);
    if (!form.project_id) return;
    api.get(`/api/projects/${form.project_id}`)
      .then((detail) => setTasks((detail.tasks || []).filter((task: any) => !task.is_done)))
      .catch(() => setTasks([]));
  }, [form.project_id]);

  const log = (event: FormEvent) => {
    event.preventDefault();
    return run(async () => {
      try {
        await api.post('/api/projects/time', {
          project_id: form.project_id, task_id: form.task_id || null, entry_date: form.entry_date, hours: Number(form.hours), note: form.note
        });
        toast.success('Time logged', { detail: `${form.hours} hours on ${formatDate(form.entry_date)}` });
        setForm({ ...form, hours: '', note: '' });
        const week = mondayOf(form.entry_date);
        if (week !== from) setFrom(week); else await load();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };

  const remove = (entry: any) => run(async () => {
    try {
      await api.delete(`/api/projects/time/${entry.id}`);
      await load();
      toast.success('Time removed', { detail: `${Number(entry.hours)} hours on ${entry.project_name}` });
    } catch (err: any) {
      setError(err.message);
    }
  });

  const submit = () => run(async () => {
    try {
      const result = await api.post('/api/projects/time/submit', { from, to: addDays(from, 6) });
      await load();
      toast.success('Week sent for approval', { detail: `${Number(result.hours || 0)} hours in ${result.entries || 0} entries` });
    } catch (err: any) {
      setError(err.message);
    }
  });

  const entries: any[] = sheet?.entries || [];
  const total = entries.reduce((sum, row) => sum + Number(row.hours || 0), 0);
  const capacity = (sheet?.days || []).reduce((sum: number, day: any) => sum + Number(day.capacity || 0), 0);
  const unsent = entries.filter((row) => row.status === 'draft' || row.status === 'rejected');

  return (
    <div className="stack">
      <ProjectsNav />
      <div className="page-head">
        <div>
          <h1>Timesheet</h1>
          <p className="muted">Log the hours you work on each project, then send the week for approval.</p>
        </div>
        {canEdit && <button className="primary" disabled={busy || unsent.length === 0} onClick={submit}>Send week for approval</button>}
      </div>

      <div className={s.weekNav}>
        <button className={s.iconButton} aria-label="Previous week" onClick={() => setFrom(addDays(from, -7))}><Icon name="chevron-left" size={16} /></button>
        <strong>{formatDate(from)} – {formatDate(addDays(from, 6))}</strong>
        <button className={s.iconButton} aria-label="Next week" onClick={() => setFrom(addDays(from, 7))}><Icon name="chevron-right" size={16} /></button>
        {from !== mondayOf(today()) && <button onClick={() => setFrom(mondayOf(today()))}>This week</button>}
        <span className={s.toolbarEnd} aria-live="polite"><strong style={{ color: 'var(--text)' }}>{total}</strong> of {capacity} hours{unsent.length > 0 && ` · ${unsent.length} not sent`}</span>
      </div>

      <ErrorNotice message={error} onRetry={() => load()} />

      {sheet && (
        <div className={s.week}>
          {sheet.days.map((day: any) => {
            const hours = entries.filter((row) => row.entry_date === day.date).reduce((sum, row) => sum + Number(row.hours), 0);
            const cap = Number(day.capacity || 0);
            const pct = cap ? Math.min(100, Math.round((hours / cap) * 100)) : hours ? 100 : 0;
            return (
              <button type="button" key={day.date} className={`${s.day} ${day.date === today() ? s.isToday : ''} ${cap === 0 ? s.isOff : ''}`}
                style={{ font: 'inherit', textAlign: 'left', cursor: canEdit ? 'pointer' : 'default' }}
                onClick={() => canEdit && setForm({ ...form, entry_date: day.date })} aria-label={`${weekday(day.date)}: ${hours} hours. Log time on this day`}>
                <span className={s.dayName}>{weekday(day.date)}</span>
                <span className={s.dayHours}>{hours || '0'}<span className="muted" style={{ fontSize: 'var(--text-sm)', fontWeight: 500 }}> h</span></span>
                <span className={`${s.dayBar} ${cap && hours > cap ? s.over : ''}`}><span style={{ width: `${pct}%` }} /></span>
                <span className={s.dayNote}>{day.holiday || (day.leave ? 'On leave' : cap ? `of ${cap} h` : 'Day off')}</span>
              </button>
            );
          })}
        </div>
      )}

      {canEdit && (
        <div className="card">
          <h2 style={{ marginTop: 0 }}>Log time</h2>
          {projects.length === 0 ? (
            <p className="muted">There are no open projects to log time on. <Link href="/saas/projects">Make a project first.</Link></p>
          ) : (
            <form onSubmit={log}>
              <div className="form-grid">
                <label>Project
                  <select required value={form.project_id} onChange={(e) => setForm({ ...form, project_id: e.target.value, task_id: '' })}>
                    <option value="">Choose a project</option>
                    {projects.map((row) => <option key={row.id} value={row.id}>{row.number} {row.name}</option>)}
                  </select>
                </label>
                <label>Task
                  <select value={form.task_id} disabled={!form.project_id} onChange={(e) => setForm({ ...form, task_id: e.target.value })}>
                    <option value="">No particular task</option>
                    {tasks.map((row) => <option key={row.id} value={row.id}>{row.title}</option>)}
                  </select>
                </label>
                <label>Day<input required type="date" value={form.entry_date} onChange={(e) => setForm({ ...form, entry_date: e.target.value })} /></label>
                <label>Hours<input required type="number" min="0.25" max="24" step="0.25" value={form.hours} onChange={(e) => setForm({ ...form, hours: e.target.value })} /></label>
                <label style={{ gridColumn: '1 / -1' }}>Note<input maxLength={1000} value={form.note} onChange={(e) => setForm({ ...form, note: e.target.value })} /></label>
              </div>
              <div className="form-actions"><button className="primary" disabled={busy}>Log time</button></div>
            </form>
          )}
        </div>
      )}

      {!sheet ? (error ? null : <SkeletonTable rows={3} columns={6} />) : entries.length === 0 ? (
        <div className="card"><EmptyState compact icon="clock" title="No time this week" line="Log what you worked on above. It counts toward the project's budget and bill." /></div>
      ) : (
        <div className="card table-wrap">
          <table>
            <thead><tr><th>Day</th><th>Project</th><th>Task</th><th>Note</th><th>Hours</th><th>Status</th><th /></tr></thead>
            <tbody>
              {entries.map((row) => (
                <tr key={row.id}>
                  <td>{formatDate(row.entry_date)}</td>
                  <td className="wrap"><Link href={`/saas/projects/${row.project_id}`}>{row.project_name}</Link></td>
                  <td className="wrap">{row.task_title || <span className="muted">—</span>}</td>
                  <td className="wrap">{row.note || <span className="muted">—</span>}</td>
                  <td className="num">{Number(row.hours)}</td>
                  <td><TimeStatus status={row.status} />{row.decision_note && <div className="muted">{row.decision_note}</div>}</td>
                  <td>
                    {canEdit && (row.status === 'draft' || row.status === 'rejected') && !row.invoiced && (
                      <div className="row-actions"><button disabled={busy} onClick={() => remove(row)}>Remove</button></div>
                    )}
                  </td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      )}
    </div>
  );
}
