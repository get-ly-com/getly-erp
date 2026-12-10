import { useCallback, useEffect, useMemo, useState } from 'react';
import st from '@/styles/school.module.css';
import Segmented from '@/components/ui/Segmented';
import AppShell from '@/components/AppShell';
import SchoolNav from '@/components/SchoolNav';
import ErrorNotice from '@/components/ErrorNotice';
import EmptyState from '@/components/EmptyState';
import { SkeletonTable } from '@/components/Skeleton';
import { useSort, SortTh } from '@/components/AccountingKit';
import { toast } from '@/components/Toast';
import { today } from '@/lib/api';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';

// Substitute cover: mark who is away on a day, see the lessons they would have taught, and give each one to a free teacher.
const tomorrow = () => { const d = new Date(`${today()}T12:00:00`); d.setDate(d.getDate() + 1); return d.toISOString().slice(0, 10); };

export default function Cover() {
  return <AppShell><CoverApp /></AppShell>;
}

type Day = { day: string; can_admin: boolean; teachers: { id: string; name: string }[]; away: { id: string; teacher_id: string; teacher: string; reason: string | null }[];
  lessons: { timetable_id: string; period: string; starts_at: string; class: string; subject: string | null; room: string | null; teacher: string;
    substitute_id: string | null; substitute: string | null; free: { id: string; name: string; covers_today: number }[] }[] };

function CoverApp() {
  const [day, setDay] = useState(today());
  const [data, setData] = useState<Day | null>(null);
  const [error, setError] = useState('');
  const [away, setAway] = useState({ teacher: '', reason: '' });
  const { busy, run } = useSubmit();
  const load = useCallback(() => rpc<Day>('learning', 'school_cover_day', { p_day: day }).then((d) => { setData(d); setError(''); }).catch((e) => setError(e.message)), [day]);
  useEffect(() => { load(); }, [load]);
  const act = (task: () => Promise<any>, done: (r: any) => string, fail: string) => run(async () => {
    try { const r = await task(); toast.success(done(r)); await load(); } catch (err: any) { toast.error(fail, { detail: err.message }); }
  });
  const [query, setQuery] = useState('');
  const uncovered = data ? data.lessons.filter((l) => !l.substitute_id).length : 0;
  const lessons = useMemo(() => {
    const q = query.trim().toLowerCase();
    const all = data?.lessons || [];
    return q ? all.filter((l) => [l.period, l.class, l.subject, l.teacher, l.substitute, l.room].some((v) => (v || '').toLowerCase().includes(q))) : all;
  }, [data, query]);
  const { sorted, sort, toggle } = useSort(lessons, (l, key) => (key === 'period' ? l.starts_at : key === 'covered' ? (l.substitute || '') : (l as any)[key]));
  const dayLabel = new Date(`${day}T12:00:00`).toLocaleDateString(undefined, { weekday: 'long', day: 'numeric', month: 'long' });
  return (
    <div className="stack">
      <SchoolNav />
      <div className="page-head">
        <div><h1>Substitute cover</h1><p className="muted">Mark who is away, then give each of their lessons to a teacher who is free that period.</p></div>
        <div className={st.dayPick}>
          <Segmented label="Quick day" size="sm" value={day === today() ? 'today' : day === tomorrow() ? 'tomorrow' : 'other'} onChange={(v) => { if (v === 'today') setDay(today()); else if (v === 'tomorrow') setDay(tomorrow()); }}
            options={[{ value: 'today', label: 'Today' }, { value: 'tomorrow', label: 'Tomorrow' }, { value: 'other', label: 'Other day', disabled: true }]} />
          <label>Day<input type="date" value={day} onChange={(e) => setDay(e.target.value)} /></label>
        </div>
      </div>
      {error ? <ErrorNotice title="Cover didn’t load" message={error} onRetry={load} />
        : !data ? <div role="status" aria-label="Loading cover"><SkeletonTable rows={5} columns={5} /></div>
        : (

          <>
            <div className="stats">
              <div className="card"><div className="stat-label">Away {day === today() ? 'today' : 'on ' + dayLabel}</div><div className="stat-value">{data.away.length.toLocaleString()}</div></div>
              <div className="card"><div className="stat-label">Lessons to cover</div><div className="stat-value">{data.lessons.length.toLocaleString()}</div></div>
              <div className="card"><div className="stat-label">Not covered yet</div><div className="stat-value">{uncovered.toLocaleString()}</div></div>
            </div>
            <section className="card stack">
              <h2>Away on {dayLabel}</h2>
              {data.away.length === 0 ? <EmptyState compact tone="done" icon="team" title="Nobody is marked away" line={data.can_admin ? 'Choose a teacher below if someone is off.' : 'Every teacher is in.'} /> : (
                <ul>{data.away.map((a) => (
                  <li key={a.id}>{a.teacher}{a.reason ? ` (${a.reason})` : ''}
                    {data.can_admin && <button className="ghost small" disabled={busy} aria-label={`Mark ${a.teacher} back in`} onClick={() => act(() => rpc('learning', 'school_absence_set', { p_teacher: a.teacher_id, p_day: day, p_reason: null, p_remove: true }), () => 'No longer away', 'Could not change it')}>Back in</button>}</li>
                ))}</ul>
              )}
              {data.can_admin && (
                <form className="form-grid" onSubmit={(e) => { e.preventDefault(); act(() => rpc('learning', 'school_absence_set', { p_teacher: away.teacher, p_day: day, p_reason: away.reason, p_remove: false }), () => 'Marked away', 'Could not mark away'); setAway({ teacher: '', reason: '' }); }}>
                  <label>Teacher<select required value={away.teacher} onChange={(e) => setAway({ ...away, teacher: e.target.value })}><option value="">Choose</option>{data.teachers.map((t) => <option key={t.id} value={t.id}>{t.name}</option>)}</select></label>
                  <label>Reason<input value={away.reason} onChange={(e) => setAway({ ...away, reason: e.target.value })} placeholder="Sick, training…" /></label>
                  <div className="actions"><button disabled={busy}>Mark away</button></div>
                </form>
              )}
            </section>
            <section className="card stack">
              <div className="page-head">
                <h2>Lessons to cover {uncovered > 0 ? <span className="badge overdue">{uncovered} not covered</span> : data.lessons.length > 0 && <span className="badge done">All covered</span>}</h2>
                {data.can_admin && uncovered > 0 && <button className="primary" disabled={busy} onClick={() => act(() => rpc('learning', 'school_cover_auto', { p_day: day }), (r) => `${r.covered} lessons covered${r.no_one_free ? `, ${r.no_one_free} with nobody free` : ''}`, 'Could not fill the cover')}>Fill cover automatically</button>}
              </div>
              {data.lessons.length === 0 ? <EmptyState compact icon="scheduler" title="No lessons need cover" line="Mark a teacher away above and their lessons show here." /> : (
                <>
                <label className="muted small">Find a lesson<input type="search" value={query} onChange={(e) => setQuery(e.target.value)} placeholder="Class, subject or teacher" /></label>
                {sorted.length === 0 ? <EmptyState compact icon="search" title="No lessons match" line={`Nothing matches “${query}”.`} action={{ label: 'Clear search', onClick: () => setQuery('') }} /> : (
                <div className="table-wrap"><table>
                  <thead><tr><SortTh sortKey="period" sort={sort} onSort={toggle}>Period</SortTh><SortTh sortKey="class" sort={sort} onSort={toggle}>Class</SortTh><SortTh className={st.wide} sortKey="subject" sort={sort} onSort={toggle}>Subject</SortTh><SortTh className={st.wide} sortKey="teacher" sort={sort} onSort={toggle}>Usual teacher</SortTh><SortTh sortKey="covered" sort={sort} onSort={toggle}>Covered by</SortTh></tr></thead>
                  <tbody>{sorted.map((l) => (
                    <tr key={l.timetable_id}>
                      <td>{l.period}<div className="muted small">{l.starts_at}</div></td><td>{l.class}</td><td className={st.wide}>{l.subject || '—'}{l.room && <div className="muted small">{l.room}</div>}</td><td className={st.wide}>{l.teacher}</td>
                      <td>{data.can_admin ? (
                        <select aria-label={`Cover for period ${l.period}, ${l.class}${l.subject ? `, ${l.subject}` : ''}`} value={l.substitute_id || ''} disabled={busy} onChange={(e) => act(() => rpc('learning', 'school_cover_set', { p_day: day, p_timetable: l.timetable_id, p_substitute: e.target.value || null }), () => 'Cover saved', 'Could not save the cover')}>
                          <option value="">Not covered</option>
                          {l.substitute_id && <option value={l.substitute_id}>{l.substitute}</option>}
                          {l.free.map((f) => <option key={f.id} value={f.id}>{f.name}{f.covers_today ? ` (${f.covers_today} covers today)` : ''}</option>)}
                        </select>
                      ) : (l.substitute || <span className="badge overdue">Not covered</span>)}</td>
                    </tr>
                  ))}</tbody>
                </table></div>
                )}
                </>
              )}
            </section>
          </>
        )}
    </div>
  );
}
