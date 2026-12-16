import Link from 'next/link';
import { useCallback, useEffect, useState } from 'react';
import AppShell from '@/components/AppShell';
import ErrorNotice from '@/components/ErrorNotice';
import EmptyState from '@/components/EmptyState';
import ProjectsNav from '@/components/ProjectsNav';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { formatDate, today } from '@/lib/api';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';

// Fill my timesheet (8310): suggested entries for your week, from work you log on the same weekday most weeks and
// tasks you finished on a day with no time logged. Nothing is saved until you pick suggestions and press Add;
// they go in as drafts you can still change on the Timesheet before sending.

type Suggestion = {
  entry_date: string; project_id: string; task_id: string | null; project: string; task: string | null;
  hours: number; why: string; source: 'pattern' | 'task';
};
type View = { week: string; suggestions: Suggestion[] };

const keyOf = (s: Suggestion) => `${s.entry_date}:${s.project_id}:${s.task_id || ''}`;
const shift = (day: string, days: number) => {
  const d = new Date(`${day}T00:00:00`);
  d.setDate(d.getDate() + days);
  return new Date(d.getTime() - d.getTimezoneOffset() * 60000).toISOString().slice(0, 10);
};
const weekday = (day: string) => new Date(`${day}T00:00:00`).toLocaleDateString(undefined, { weekday: 'long' });

export default function TimeSuggestions() {
  return <AppShell><TimeSuggestionsApp /></AppShell>;
}

function TimeSuggestionsApp() {
  const [week, setWeek] = useState(() => today());
  const [view, setView] = useState<View | null>(null);
  const [error, setError] = useState('');
  const [picked, setPicked] = useState<Record<string, number>>({});
  const { busy, run } = useSubmit();

  const load = useCallback(async () => {
    try {
      const data = await rpc<View>('projects', 'ti8310_suggest', { p_week: week });
      setView(data);
      setPicked(Object.fromEntries(data.suggestions.map((s) => [keyOf(s), Number(s.hours)])));
      setError('');
    } catch (err: any) {
      setError(err.message);
    }
  }, [week]);

  useEffect(() => { setView(null); load(); }, [load]);

  const toggle = (s: Suggestion) => {
    const key = keyOf(s);
    setPicked((now) => {
      const next = { ...now };
      if (key in next) delete next[key]; else next[key] = Number(s.hours);
      return next;
    });
  };
  const setHours = (s: Suggestion, hours: number) => setPicked((now) => ({ ...now, [keyOf(s)]: hours }));

  const chosen = (view?.suggestions || []).filter((s) => keyOf(s) in picked);
  const total = chosen.reduce((sum, s) => sum + Number(picked[keyOf(s)] || 0), 0);

  const add = () => run(async () => {
    try {
      const items = chosen.map((s) => ({ project_id: s.project_id, task_id: s.task_id, entry_date: s.entry_date, hours: picked[keyOf(s)] }));
      const result = await rpc<{ added: number }>('projects', 'ti8310_fill', { p_items: items });
      toast.success(`${result.added} ${result.added === 1 ? 'entry' : 'entries'} added as drafts`);
      load();
    } catch (err: any) {
      toast.error('That didn’t work', { detail: err.message });
    }
  });

  return (
    <div className="stack">
      <ProjectsNav />
      <div className="page-head">
        <div>
          <h1>Fill my timesheet</h1>
          <p className="muted">Suggestions for your week, based on what you usually log and the tasks you finished. Pick the ones that are right, change the hours, then add them as drafts.</p>
        </div>
        <div className="row-actions">
          <button type="button" onClick={() => setWeek(shift(view?.week || week, -7))} aria-label="Previous week">←</button>
          <button type="button" onClick={() => setWeek(today())}>This week</button>
          <button type="button" onClick={() => setWeek(shift(view?.week || week, 7))} aria-label="Next week">→</button>
        </div>
      </div>
      <ErrorNotice message={error} onRetry={load} />
      {view && <p className="muted">Week of {formatDate(view.week)}. Days after today are never suggested.</p>}

      {!view ? (error ? null : <SkeletonTable rows={4} columns={5} />) : view.suggestions.length === 0 ? (
        <div className="card">
          <EmptyState icon="inbox" title="Nothing to suggest"
            line="Suggestions appear once you log the same work on the same weekday a few weeks running, or finish tasks without logging time." />
          <p className="muted small" style={{ textAlign: 'center' }}><Link href="/dashboard/projects/timesheet">Open the Timesheet</Link></p>
        </div>
      ) : (
        <div className="card table-wrap">
          <table>
            <thead><tr><th><span className="sr-only">Pick</span></th><th>Day</th><th>Project and task</th><th>Hours</th><th>Why</th></tr></thead>
            <tbody>{view.suggestions.map((s) => {
              const key = keyOf(s);
              const on = key in picked;
              return (
                <tr key={key}>
                  <td><input type="checkbox" checked={on} onChange={() => toggle(s)} aria-label={`Pick ${s.project} on ${weekday(s.entry_date)}`} /></td>
                  <td>{weekday(s.entry_date)}<div className="muted small">{formatDate(s.entry_date)}</div></td>
                  <td>{s.project}{s.task && <div className="muted small">{s.task}</div>}</td>
                  <td>
                    <input type="number" min={0.25} max={24} step={0.25} style={{ width: 80 }} disabled={!on}
                      value={on ? picked[key] : s.hours} aria-label="Hours"
                      onChange={(e) => setHours(s, Number(e.target.value))} />
                  </td>
                  <td className="small">{s.why}</td>
                </tr>
              );
            })}</tbody>
          </table>
          <div className="row-actions" style={{ marginTop: 12 }}>
            <button type="button" className="primary" disabled={busy || chosen.length === 0 || chosen.some((s) => !(picked[keyOf(s)] > 0))} onClick={add}>
              {busy ? 'Adding…' : `Add ${chosen.length} as drafts (${Math.round(total * 100) / 100} h)`}
            </button>
            <Link href="/dashboard/projects/timesheet" className="button ghost">Go to the Timesheet</Link>
          </div>
        </div>
      )}
    </div>
  );
}
