import { useState } from 'react';
import { toast } from '@/components/Toast';
import useSubmit from '@/lib/useSubmit';
import { api, formatDate, money } from '@/lib/api';
import s from '@/styles/projects.module.css';

type Task = { id: string; title: string; points: number | null; priority: string; sprint_id: string | null; is_done: boolean; stage: string };
type Sprint = {
  id: string; name: string; goal: string | null; status: 'planned' | 'active' | 'completed'; start_date: string; end_date: string;
  points: number; done_points: number; task_count: number; capacity_hours: number | null; logged_hours: number; cost: number;
};

const STATUS_WORD = { planned: 'Planned', active: 'Running', completed: 'Completed' } as const;
const sum = (tasks: Task[]) => tasks.reduce((n, t) => n + (Number(t.points) || 0), 0);

// Backlog on the left, the chosen sprint on the right. Add with a button, or drag a task across.
export default function SprintPlanner({ sprint, tasks, suggested, reason, onChange, onOpenTask }: {
  sprint: Sprint; tasks: Task[]; suggested: number | null; reason: string; onChange: () => void; onOpenTask: (id: string) => void;
}) {
  const { busy, run } = useSubmit();
  const [over, setOver] = useState<'backlog' | 'sprint' | null>(null);
  const backlog = tasks.filter((t) => !t.sprint_id);
  const planned = tasks.filter((t) => t.sprint_id === sprint.id);
  const editable = sprint.status !== 'completed';
  const total = sum(planned);

  const move = (id: string, to: string | null) => run(async () => {
    try { await api.post('/api/projects/sprints/assign', { tasks: [id], sprint_id: to }); onChange(); }
    catch (err: any) { toast.error(err.message || 'Could not move the task'); }
  });
  const setPoints = (task: Task, value: string) => run(async () => {
    try { await api.put(`/api/projects/tasks/${task.id}`, { points: value === '' ? null : Number(value) }); onChange(); }
    catch (err: any) { toast.error(err.message || 'Could not save the points'); }
  });
  const drop = (to: string | null) => (e: React.DragEvent) => {
    e.preventDefault(); setOver(null);
    const id = e.dataTransfer.getData('text/plain');
    if (id && editable) move(id, to);
  };

  const row = (t: Task, action: { label: string; to: string | null }) => (
    <li key={t.id} draggable={editable} onDragStart={(e) => e.dataTransfer.setData('text/plain', t.id)}
      style={{ display: 'flex', gap: 8, alignItems: 'center', padding: '8px 10px', borderBottom: '1px solid var(--border)' }}>
      <button type="button" className="ghost always" style={{ flex: 1, textAlign: 'left', border: 0 }} onClick={() => onOpenTask(t.id)}>
        <span style={t.is_done ? { textDecoration: 'line-through' } : undefined}>{t.title}</span>
        <span className="muted"> · {t.stage}</span>
      </button>
      <label className="muted" style={{ fontSize: 'var(--text-xs)' }}>
        <span className="sr-only">Story points for {t.title}</span>
        <input type="number" min={0} max={1000} step="0.5" defaultValue={t.points ?? ''} placeholder="pts" disabled={!editable || busy}
          style={{ width: 64 }} onBlur={(e) => { if (e.target.value !== String(t.points ?? '')) setPoints(t, e.target.value); }} />
      </label>
      {editable && <button type="button" className="ghost always" disabled={busy} onClick={() => move(t.id, action.to)}
        aria-label={`${action.label}: ${t.title}`}>{action.label}</button>}
    </li>
  );

  const cap = sprint.capacity_hours;
  return (
    <div style={{ display: 'grid', gap: 'var(--s-3)' }}>
      <div className={s.tiles}>
        <div className={s.tile}><span className={s.tileLabel}>Planned points</span><span className={s.tileValue}>{total}</span>
          <span className={s.tileNote}>{planned.length} task{planned.length === 1 ? '' : 's'}</span></div>
        <div className={s.tile}><span className={s.tileLabel}>Team time</span><span className={s.tileValue}>{cap == null ? '—' : `${cap} h`}</span>
          <span className={s.tileNote}>From allocations and weekly hours</span></div>
        <div className={`${s.tile} ${suggested != null && total > suggested ? s.tileWarn : ''}`}><span className={s.tileLabel}>Suggested</span>
          <span className={s.tileValue}>{suggested ?? '—'}</span><span className={s.tileNote}>{reason}</span></div>
        <div className={s.tile}><span className={s.tileLabel}>Cost so far</span><span className={s.tileValue}>{money(sprint.cost)}</span>
          <span className={s.tileNote}>{sprint.logged_hours} h logged · {formatDate(sprint.start_date)} to {formatDate(sprint.end_date)}</span></div>
      </div>
      {suggested != null && total > suggested && (
        <div className={s.callout} role="status">This sprint holds {total} points, more than the {suggested} suggested. Move something back to the backlog if the team is short on time.</div>
      )}
      <div style={{ display: 'grid', gridTemplateColumns: 'repeat(auto-fit, minmax(300px, 1fr))', gap: 'var(--s-3)' }}>
        {([['backlog', 'Backlog', backlog, { label: 'Add', to: sprint.id }, null],
           ['sprint', sprint.name, planned, { label: 'Remove', to: null }, sprint.id]] as const).map(([key, title, list, action, target]) => (
          <section key={key} className="card" aria-label={title} onDragOver={(e) => { e.preventDefault(); setOver(key); }}
            onDragLeave={() => setOver(null)} onDrop={drop(target)} style={over === key ? { outline: '2px dashed var(--accent)' } : undefined}>
            <h3 style={{ margin: 0, padding: '10px 10px 0' }}>{title} <span className="muted">{list.length} · {sum(list as Task[])} pts</span></h3>
            {list.length === 0 ? <p className="muted" style={{ padding: 10 }}>{key === 'backlog' ? 'Nothing waiting. Every open task is planned.' : 'Add tasks from the backlog or drop them here.'}</p>
              : <ul style={{ listStyle: 'none', margin: 0, padding: 0 }}>{(list as Task[]).map((t) => row(t, action))}</ul>}
          </section>
        ))}
      </div>
      <span className="muted">Status: {STATUS_WORD[sprint.status]}{sprint.goal ? ` · Goal: ${sprint.goal}` : ''}</span>
    </div>
  );
}
