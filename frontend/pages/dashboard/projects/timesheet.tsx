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
import Modal from '@/components/Modal';
import Segmented from '@/components/ui/Segmented';
import { TIME_STATUS } from '@/components/ProjectForms';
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
  const [show, setShow] = useState<'all' | 'draft' | 'submitted' | 'approved' | 'rejected'>('all');
  const [search, setSearch] = useState('');
  const [removing, setRemoving] = useState<any>(null);
  const [said, setSaid] = useState('');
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
        setSaid(`${form.hours} hours logged on ${formatDate(form.entry_date)}`);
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
      setRemoving(null);
      setSaid(`${Number(entry.hours)} hours removed`);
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
      setSaid(`Week sent for approval: ${Number(result.hours || 0)} hours`);
      toast.success('Week sent for approval', { detail: `${Number(result.hours || 0)} hours in ${result.entries || 0} entries` });
    } catch (err: any) {
      setError(err.message);
    }
  });

  const entries: any[] = sheet?.entries || [];
  const total = entries.reduce((sum, row) => sum + Number(row.hours || 0), 0);
  const capacity = (sheet?.days || []).reduce((sum: number, day: any) => sum + Number(day.capacity || 0), 0);
  const unsent = entries.filter((row) => row.status === 'draft' || row.status === 'rejected');
  const sentBack = entries.filter((row) => row.status === 'rejected');
  const weekOver = addDays(from, 6) < today();
  const countOf = (key: string) => (key === 'all' ? entries.length : entries.filter((row) => row.status === key).length);
  const words = search.trim().toLowerCase();
  const shown = entries
    .filter((row) => show === 'all' || row.status === show)
    .filter((row) => !words || `${row.project_name} ${row.task_title || ''} ${row.note || ''}`.toLowerCase().includes(words));
  const clear = () => { setShow('all'); setSearch(''); };

  return (
    <div className="stack">
      <ProjectsNav />
      <div className="page-head">
        <div>
          <h1>Timesheet</h1>
          <p className="muted">Log the hours you work on each project, then send the week for approval.</p>
        </div>
        {canEdit && <button className="primary" disabled={busy || unsent.length === 0} aria-busy={busy || undefined} onClick={submit}>{busy ? 'Working…' : `Send week for approval${unsent.length ? ` (${unsent.length})` : ''}`}</button>}
      </div>
      <p className="sr-only" aria-live="polite">{said}</p>

      <div className={s.weekNav}>
        <button type="button" className={s.iconButton} aria-label="Previous week" onClick={() => setFrom(addDays(from, -7))}><Icon name="chevron-left" size={16} /></button>
        <strong>{formatDate(from)} – {formatDate(addDays(from, 6))}</strong>
        <button type="button" className={s.iconButton} aria-label="Next week" onClick={() => setFrom(addDays(from, 7))}><Icon name="chevron-right" size={16} /></button>
        {from !== mondayOf(today()) && <button type="button" onClick={() => setFrom(mondayOf(today()))}>This week</button>}
        <span className={s.toolbarEnd} aria-live="polite"><strong style={{ color: 'var(--text)' }}>{total}</strong> of {capacity} hours{unsent.length > 0 && ` · ${unsent.length} not sent`}</span>
      </div>

      <ErrorNotice message={error} onRetry={() => load()} />

      {sheet && (
        <p className={s.headline}>
          <span className="num">{total}</span> of <span className="num">{capacity}</span> hours logged{capacity ? ` (${Math.round((total / capacity) * 100)}%)` : ''}
          {unsent.length ? `, ${unsent.length} entr${unsent.length === 1 ? 'y' : 'ies'} not sent yet.` : entries.length ? ', all sent.' : '.'}
        </p>
      )}
      {sentBack.length > 0 && (
        <p className={`${s.callout} ${s.calloutDanger}`} role="status">
          <b>{sentBack.length} entr{sentBack.length === 1 ? 'y was' : 'ies were'} sent back.</b> Read the note under each, fix it, then send the week again.
        </p>
      )}
      {sheet && !sentBack.length && weekOver && unsent.length > 0 && (
        <p className={s.callout} role="status"><b>This week is over and {unsent.length} entr{unsent.length === 1 ? 'y is' : 'ies are'} not sent.</b> Send it so your manager can approve and bill it.</p>
      )}

      {sheet && (
        <div className={s.week}>
          {sheet.days.map((day: any) => {
            const hours = entries.filter((row) => row.entry_date === day.date).reduce((sum, row) => sum + Number(row.hours), 0);
            const cap = Number(day.capacity || 0);
            const pct = cap ? Math.min(100, Math.round((hours / cap) * 100)) : hours ? 100 : 0;
            return (
              <button type="button" key={day.date} className={`${s.day} ${day.date === today() ? s.isToday : ''} ${cap === 0 ? s.isOff : ''}`}
                style={{ font: 'inherit', textAlign: 'left', cursor: canEdit ? 'pointer' : 'default' }}
                onClick={() => canEdit && setForm({ ...form, entry_date: day.date })} aria-label={`${weekday(day.date)}: ${hours}${cap ? ` of ${cap}` : ''} hours${cap && hours > cap ? ', over' : ''}${canEdit ? '. Log time on this day' : ''}`}>
                <span className={s.dayName}>{weekday(day.date)}</span>
                <span className={s.dayHours}>{hours || '0'}<span className="muted" style={{ fontSize: 'var(--text-sm)', fontWeight: 500 }}> h</span></span>
                <span className={`${s.dayBar} ${cap && hours > cap ? s.over : ''}`} aria-hidden="true"><span style={{ width: `${pct}%` }} /></span>
                <span className={s.dayNote}>{day.holiday || (day.leave ? 'On leave' : cap ? `of ${cap} h${hours > cap ? ' · over' : ''}` : 'Day off')}</span>
              </button>
            );
          })}
        </div>
      )}

      {canEdit && (
        <div className="card">
          <h2 style={{ marginTop: 0 }}>Log time</h2>
          {projects.length === 0 ? (
            <p className="muted">There are no open projects to log time on. <Link href="/dashboard/projects">Make a project first.</Link></p>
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
              <div className="form-actions"><button disabled={busy} aria-busy={busy || undefined}>{busy ? 'Saving…' : 'Log time'}</button></div>
            </form>
          )}
        </div>
      )}

      {!sheet ? (error ? null : <SkeletonTable rows={3} columns={6} />) : entries.length === 0 ? (
        <div className="card"><EmptyState compact icon="clock" title="No time this week" line="Log what you worked on above. It counts toward the project's budget and bill."
          action={from !== mondayOf(today()) ? { label: 'Go to this week', onClick: () => setFrom(mondayOf(today())) } : undefined} /></div>
      ) : (
        <>
        <div className={s.toolbar}>
          <input type="search" aria-label="Search this week's time" placeholder="Search project, task or note" value={search} onChange={(e) => setSearch(e.target.value)} />
          <Segmented label="Show entries" size="sm" value={show} onChange={setShow}
            options={(['all', 'draft', 'submitted', 'approved', 'rejected'] as const).map((key) => ({ value: key, label: `${key === 'all' ? 'All' : TIME_STATUS[key]} ${countOf(key)}` }))} />
          {(show !== 'all' || search) && <button type="button" className="small ghost always" onClick={clear}>Clear filters</button>}
        </div>
        {shown.length === 0 ? (
          <div className="card"><EmptyState compact icon="search" title="Nothing matches" action={{ label: 'Clear filters', onClick: clear }} /></div>
        ) : (
        <div className="card table-wrap">
          <table>
            <caption className="sr-only">Time logged this week</caption>
            <thead><tr><th scope="col">Day</th><th scope="col">Project</th><th scope="col" className={s.hideSm}>Task</th><th scope="col" className={s.hideSm}>Note</th><th scope="col" className="num">Hours</th><th scope="col">Status</th><th scope="col"><span className="sr-only">Actions</span></th></tr></thead>
            <tbody>
              {shown.map((row) => (
                <tr key={row.id}>
                  <td>{formatDate(row.entry_date)}</td>
                  <td className="wrap"><Link href={`/dashboard/projects/${row.project_id}`}>{row.project_name}</Link></td>
                  <td className={`wrap ${s.hideSm}`}>{row.task_title || <span className="muted">—</span>}</td>
                  <td className={`wrap ${s.hideSm}`}>{row.note || <span className="muted">—</span>}</td>
                  <td className="num">{Number(row.hours)}</td>
                  <td><TimeStatus status={row.status} />{row.decision_note && <div className="muted">{row.decision_note}</div>}</td>
                  <td>
                    {canEdit && (row.status === 'draft' || row.status === 'rejected') && !row.invoiced && (
                      <div className="row-actions"><button type="button" disabled={busy} onClick={() => setRemoving(row)} aria-label={`Remove ${Number(row.hours)} hours on ${row.project_name}, ${formatDate(row.entry_date)}`}>Remove</button></div>
                    )}
                  </td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
        )}
        </>
      )}

      {removing && (
        <Modal title="Remove this time?" onClose={() => setRemoving(null)}>
          <p>{Number(removing.hours)} hours on {removing.project_name}, {formatDate(removing.entry_date)}. This cannot be undone.</p>
          <div className="form-actions">
            <button type="button" className="danger" disabled={busy} aria-busy={busy || undefined} onClick={() => remove(removing)}>{busy ? 'Removing…' : 'Remove time'}</button>
            <button type="button" onClick={() => setRemoving(null)}>Cancel</button>
          </div>
        </Modal>
      )}
    </div>
  );
}
