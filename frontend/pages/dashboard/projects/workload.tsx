import Link from 'next/link';
import { FormEvent, useCallback, useEffect, useState } from 'react';
import AppShell from '@/components/AppShell';
import ErrorNotice from '@/components/ErrorNotice';
import EmptyState from '@/components/EmptyState';
import Modal from '@/components/Modal';
import ProjectsNav from '@/components/ProjectsNav';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { formatDate } from '@/lib/api';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import s from '@/styles/dashboards.module.css';
import ps from '@/styles/projects.module.css';
import Segmented from '@/components/ui/Segmented';

export default function Workload() {
  return <AppShell><WorkloadApp /></AppShell>;
}

type TaskSlice = { id: string; title: string; project_id: string; project: string; hours: number; start: string; due: string; estimate: number };
type Week = { week: string; capacity: number; hours: number; tasks: TaskSlice[] };
type Person = { user_id: string; name: string; weekly_hours: number; is_me: boolean; weeks: Week[] };
type Data = {
  from: string; to: string; weeks: string[]; is_manager: boolean; people: Person[];
  unscheduled: { id: string; title: string; project_id: string; project_name: string; hours: number; assignees: string[] }[];
};

const iso = (d: Date) => `${d.getFullYear()}-${String(d.getMonth() + 1).padStart(2, '0')}-${String(d.getDate()).padStart(2, '0')}`;
const monday = (d: Date) => { const x = new Date(d); x.setDate(x.getDate() - ((x.getDay() + 6) % 7)); return x; };
const addDays = (value: string, days: number) => { const d = new Date(`${value}T00:00:00`); d.setDate(d.getDate() + days); return iso(d); };
const weekLabel = (value: string) => new Date(`${value}T00:00:00`).toLocaleDateString(undefined, { day: 'numeric', month: 'short' });
const hrs = (n: number) => `${Number(n).toLocaleString(undefined, { maximumFractionDigits: 1 })}h`;

// Planned hours per person per week, from task estimates spread evenly over the working days
// between each task's start and due date, against the hours they have that week.
function WorkloadApp() {
  const [from, setFrom] = useState(iso(monday(new Date())));
  const [weeks, setWeeks] = useState(8);
  const [data, setData] = useState<Data | null>(null);
  const [error, setError] = useState('');
  const [open, setOpen] = useState<{ person: Person; week: Week } | null>(null);
  const [capacity, setCapacity] = useState<Person | null>(null);
  const [show, setShow] = useState<'all' | 'over' | 'room'>('all');
  const [search, setSearch] = useState('');

  const load = useCallback(() => {
    rpc<Data>('projects', 'workload', { p_from: from, p_weeks: weeks }).then((d) => { setData(d); setError(''); }).catch((err) => setError(err.message));
  }, [from, weeks]);
  useEffect(() => { load(); }, [load]);

  const isOver = (w: Week) => w.hours > w.capacity + 0.05;
  const overCount = (data?.people || []).reduce((n, p) => n + p.weeks.filter(isOver).length, 0);
  const overPeople = (data?.people || []).filter((p) => p.weeks.some(isOver));
  const roomPeople = (data?.people || []).filter((p) => !p.weeks.some(isOver));
  const words = search.trim().toLowerCase();
  const people = (data?.people || [])
    .filter((p) => show === 'all' || (show === 'over' ? p.weeks.some(isOver) : !p.weeks.some(isOver)))
    .filter((p) => !words || p.name.toLowerCase().includes(words));
  const clear = () => { setShow('all'); setSearch(''); };
  const names = new Map((data?.people || []).map((p) => [p.user_id, p.name]));

  return (
    <div className="stack">
      <ProjectsNav />
      <div className="page-head">
        <div>
          <h1>Workload</h1>
          <p className="muted">Who has too much on, week by week, across every project. Hours come from task estimates, spread over the working days from each task’s start to its due date.</p>
        </div>
        <div className="row-actions">
          <button type="button" onClick={() => setFrom(addDays(from, -7 * weeks))} aria-label="Earlier weeks">←</button>
          <button type="button" onClick={() => setFrom(iso(monday(new Date())))}>This week</button>
          <button type="button" onClick={() => setFrom(addDays(from, 7 * weeks))} aria-label="Later weeks">→</button>
          <Segmented label="How many weeks" size="sm" value={String(weeks)} onChange={(v) => setWeeks(Number(v))}
            options={[{ value: '4', label: '4 wks' }, { value: '8', label: '8 wks' }, { value: '12', label: '12 wks' }]} />
        </div>
      </div>
      <ErrorNotice message={error} onRetry={load} />

      {data && data.people.length > 0 && (
        <p className={ps.headline} aria-live="polite">
          {overPeople.length ? `${overPeople.length} of ${data.people.length} people are over-booked in at least one week.` : `Everyone has room in the next ${data.weeks.length} weeks.`}
        </p>
      )}
      {overPeople.length > 0 && (
        <div className={`${ps.callout} ${ps.calloutDanger}`} role="status">
          <span><b>Over-booked:</b> {overPeople.slice(0, 4).map((p) => `${p.name} (${p.weeks.filter(isOver).length} wk)`).join(', ')}{overPeople.length > 4 ? ` and ${overPeople.length - 4} more` : ''}. Move dates or share tasks to someone with room.</span>
          {show !== 'over' && <button type="button" className="small always" onClick={() => setShow('over')}>Show them</button>}
        </div>
      )}

      {data && (
        <div className="stats">
          <div className="card"><div className="stat-label">People</div><div className="stat-value">{data.people.length}</div></div>
          <div className="card"><div className="stat-label">Over-booked weeks</div><div className="stat-value">{overCount}</div><div className="muted">{overCount ? 'Marked “over” below' : 'Nobody has more than they can do'}</div></div>
          <div className="card"><div className="stat-label">Tasks with no dates</div><div className="stat-value">{data.unscheduled.length}</div><div className="muted">Not counted until they have a start or due date</div></div>
        </div>
      )}

      {!data ? (error ? null : <SkeletonTable rows={5} columns={8} />) : data.people.length === 0 ? (
        <div className="card"><EmptyState icon="inbox" title="No one to show" line="People in your company show here once they are on tasks." /></div>
      ) : (
        <>
        <div className={ps.toolbar}>
          <input type="search" aria-label="Search people" placeholder="Search by name" value={search} onChange={(e) => setSearch(e.target.value)} />
          <Segmented label="Show people" value={show} onChange={setShow}
            options={[{ value: 'all', label: `All ${data.people.length}` }, { value: 'over', label: `Over-booked ${overPeople.length}` }, { value: 'room', label: `Has room ${roomPeople.length}` }]} />
          {(show !== 'all' || search) && <button type="button" className="small ghost always" onClick={clear}>Clear filters</button>}
        </div>
        {people.length === 0 ? (
          <div className="card"><EmptyState compact icon="search" title="Nobody matches" action={{ label: 'Clear filters', onClick: clear }} /></div>
        ) : (
        <div className="card table-wrap">
          <div className={s.legend} style={{ marginBottom: 8 }}>
            <span><i className={s.swOk} />Has room</span>
            <span><i className={s.swFull} />90% or more booked</span>
            <span><i className={s.swOver} />Over-booked</span>
          </div>
          <table className={s.load}>
            <thead>
              <tr><th scope="col">Person</th>{data.weeks.map((w) => <th scope="col" key={w}>{weekLabel(w)}</th>)}</tr>
            </thead>
            <tbody>
              {people.map((p) => (
                <tr key={p.user_id}>
                  <td className="wrap">
                    <strong>{p.name}</strong>{p.is_me && <span className="muted small"> (you)</span>}
                    <div className="muted small">
                      {hrs(p.weekly_hours)} a week{data.is_manager && <> · <button type="button" className="link small" onClick={() => setCapacity(p)} aria-label={`Change ${p.name}’s working week`}>Change</button></>}
                    </div>
                  </td>
                  {p.weeks.map((w) => {
                    const share = w.capacity > 0 ? w.hours / w.capacity : w.hours > 0 ? 2 : 0;
                    const tone = w.hours > w.capacity + 0.05 ? s.over : share >= 0.9 && w.hours > 0 ? s.full : w.hours === 0 ? s.empty : '';
                    return (
                      <td key={w.week}>
                        <button type="button" className={`${s.cell} ${tone}`} onClick={() => setOpen({ person: p, week: w })}
                          aria-label={`${p.name}, week of ${weekLabel(w.week)}: ${hrs(w.hours)} of ${hrs(w.capacity)}${isOver(w) ? ', over-booked' : share >= 0.9 && w.hours > 0 ? ', nearly full' : ''}`}>
                          <span><strong>{hrs(w.hours)}</strong> / {hrs(w.capacity)}{isOver(w) ? <> · over</> : share >= 0.9 && w.hours > 0 ? <> · full</> : null}</span>
                          <span className={s.meter}><i style={{ width: `${Math.min(100, share * 100)}%` }} /></span>
                        </button>
                      </td>
                    );
                  })}
                </tr>
              ))}
            </tbody>
          </table>
          <p className="muted small">Capacity is each person’s working week, less public holidays and approved leave. Done tasks and tasks without an estimate are left out. A task shared by several people is split between them.</p>
        </div>
        )}
        </>
      )}

      {data && data.unscheduled.length > 0 && (
        <div className="card table-wrap">
          <h2>Tasks with no dates</h2>
          <table>
            <thead><tr><th scope="col">Task</th><th scope="col">Project</th><th scope="col" className={ps.hideSm}>On it</th><th scope="col" className="num">Estimate</th></tr></thead>
            <tbody>
              {data.unscheduled.map((t) => (
                <tr key={t.id}>
                  <td className="wrap">{t.title}</td>
                  <td className="wrap"><Link href={`/dashboard/projects/${t.project_id}`}>{t.project_name}</Link></td>
                  <td className={`wrap ${ps.hideSm}`}>{t.assignees.map((a) => names.get(a) || 'Someone else').join(', ')}</td>
                  <td className="num">{hrs(t.hours)}</td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      )}

      {open && (
        <Modal title={`${open.person.name}, week of ${weekLabel(open.week.week)}`} onClose={() => setOpen(null)}>
          <p className="muted">{hrs(open.week.hours)} planned of {hrs(open.week.capacity)} available{open.week.hours > open.week.capacity + 0.05 ? `, ${hrs(open.week.hours - open.week.capacity)} too many` : ''}.</p>
          {open.week.tasks.length === 0 ? <EmptyState compact icon="inbox" title="Nothing planned this week" /> : (
            <div className="table-wrap">
              <table>
                <thead><tr><th>Task</th><th>Project</th><th>Dates</th><th className="num">This week</th></tr></thead>
                <tbody>
                  {open.week.tasks.map((t) => (
                    <tr key={t.id}>
                      <td className="wrap">{t.title}</td>
                      <td className="wrap"><Link href={`/dashboard/projects/${t.project_id}`}>{t.project}</Link></td>
                      <td className="muted small">{t.start === t.due ? formatDate(t.due) : `${formatDate(t.start)} to ${formatDate(t.due)}`}</td>
                      <td className="num">{hrs(t.hours)} <span className="muted small">of {hrs(t.estimate)}</span></td>
                    </tr>
                  ))}
                </tbody>
              </table>
            </div>
          )}
          <div className="form-actions"><button type="button" onClick={() => setOpen(null)}>Close</button></div>
        </Modal>
      )}
      {capacity && <CapacityForm person={capacity} onClose={() => setCapacity(null)} onSaved={() => { setCapacity(null); load(); }} />}
    </div>
  );
}

function CapacityForm({ person, onClose, onSaved }: { person: Person; onClose: () => void; onSaved: () => void }) {
  const [hours, setHours] = useState(String(person.weekly_hours));
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const submit = (event: FormEvent) => {
    event.preventDefault();
    run(async () => {
      try {
        await rpc('projects', 'set_capacity', { p_user: person.user_id, p_hours: hours === '' ? null : Number(hours) });
        toast.success('Working week saved', { detail: `${person.name} now has ${hours || 'the usual'} hours a week.` });
        onSaved();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };
  return (
    <Modal title={`${person.name}’s working week`} onClose={onClose}>
      <form onSubmit={submit}>
        <label>Hours a week<input type="number" min={0} max={100} step={0.5} autoFocus value={hours} onChange={(e) => setHours(e.target.value)} /></label>
        <p className="muted small">Leave it empty to use their hours from HR, or 40 if HR has none. This is the same working week used for shift planning.</p>
        <ErrorNotice message={error} />
        <div className="form-actions">
          <button type="button" onClick={onClose}>Cancel</button>
          <button className="primary" disabled={busy}>{busy ? 'Saving…' : 'Save'}</button>
        </div>
      </form>
    </Modal>
  );
}
