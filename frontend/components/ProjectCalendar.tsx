import { DragEvent, useMemo, useState } from 'react';
import EmptyState from '@/components/EmptyState';
import Segmented from '@/components/ui/Segmented';
import { toast } from '@/components/Toast';
import { api } from '@/lib/api';
import v from '@/styles/ProjectViews.module.css';

type Mode = 'month' | 'week';
const DAY_NAMES = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];

const iso = (d: Date) => `${d.getFullYear()}-${String(d.getMonth() + 1).padStart(2, '0')}-${String(d.getDate()).padStart(2, '0')}`;
const addDays = (d: Date, n: number) => new Date(d.getFullYear(), d.getMonth(), d.getDate() + n);
const mondayOf = (d: Date) => addDays(d, -((d.getDay() + 6) % 7));

// Month or week calendar: tasks sit on their due date, drag a card to another day to reschedule
export default function ProjectCalendar({ tasks, editable, onOpen, onChanged }: {
  tasks: any[]; editable: boolean; onOpen: (id: string) => void; onChanged: () => Promise<void>;
}) {
  const [mode, setMode] = useState<Mode>('month');
  const [anchor, setAnchor] = useState(() => new Date());
  const [dragId, setDragId] = useState<string | null>(null);
  const [overDay, setOverDay] = useState<string | null>(null);
  const todayIso = iso(new Date());

  const days = useMemo(() => {
    if (mode === 'week') return Array.from({ length: 7 }, (_, i) => addDays(mondayOf(anchor), i));
    const first = new Date(anchor.getFullYear(), anchor.getMonth(), 1);
    const start = mondayOf(first);
    const last = new Date(anchor.getFullYear(), anchor.getMonth() + 1, 0);
    const count = Math.ceil((((last.getTime() - start.getTime()) / 86400000) + 1) / 7) * 7;
    return Array.from({ length: count }, (_, i) => addDays(start, i));
  }, [mode, anchor]);

  const byDay = useMemo(() => {
    const map = new Map<string, any[]>();
    tasks.forEach((t) => { if (t.due_date) map.set(t.due_date, [...(map.get(t.due_date) || []), t]); });
    return map;
  }, [tasks]);
  const unscheduled = tasks.filter((t) => !t.due_date && !t.is_done);

  const step = (dir: number) => setAnchor(mode === 'week' ? addDays(anchor, 7 * dir) : new Date(anchor.getFullYear(), anchor.getMonth() + dir, 1));
  const title = mode === 'week'
    ? `Week of ${days[0].toLocaleDateString(undefined, { day: 'numeric', month: 'short' })}`
    : anchor.toLocaleDateString(undefined, { month: 'long', year: 'numeric' });

  const drop = async (event: DragEvent, day: string | null) => {
    event.preventDefault();
    setOverDay(null);
    const task = tasks.find((t) => t.id === dragId);
    setDragId(null);
    if (!task || !editable || task.due_date === day) return;
    try {
      await api.put(`/api/projects/tasks/${task.id}`, { due_date: day });
      toast.success(day ? `Moved to ${day}` : 'Moved to unscheduled');
      await onChanged();
    } catch (err) {
      toast.error(err instanceof Error ? err.message : 'Could not change the date');
    }
  };

  const card = (t: any) => (
    <button key={t.id} type="button" draggable={editable} className={`${v.calCard} ${t.is_done ? v.calDone : ''} ${v[`prio_${t.priority}`] || ''}`}
      onDragStart={() => setDragId(t.id)} onDragEnd={() => { setDragId(null); setOverDay(null); }}
      onClick={() => onOpen(t.id)} title={t.title}>
      {t.title}
    </button>
  );

  return (
    <div className={v.calWrap}>
      <div className={v.calBar}>
        <button type="button" className="small always" aria-label="Previous" onClick={() => step(-1)}>‹</button>
        <strong aria-live="polite">{title}</strong>
        <button type="button" className="small always" aria-label="Next" onClick={() => step(1)}>›</button>
        <button type="button" className="small ghost always" onClick={() => setAnchor(new Date())}>Today</button>
        <Segmented label="Calendar range" size="sm" value={mode} onChange={setMode} options={[{ value: 'month', label: 'Month' }, { value: 'week', label: 'Week' }]} />
      </div>
      <div className={v.calLayout}>
        <div>
          <div className={v.calHead} aria-hidden="true">{DAY_NAMES.map((n) => <span key={n}>{n}</span>)}</div>
          <div className={v.calGrid} role="grid" aria-label={title}>
            {days.map((d) => {
              const key = iso(d);
              const outside = mode === 'month' && d.getMonth() !== anchor.getMonth();
              return (
                <div key={key} role="gridcell" aria-label={`${key}, ${(byDay.get(key) || []).length} tasks`}
                  className={`${v.calDay} ${outside ? v.calOutside : ''} ${key === todayIso ? v.calToday : ''} ${overDay === key ? v.calOver : ''} ${mode === 'week' ? v.calTall : ''}`}
                  onDragOver={(e) => { if (editable && dragId) { e.preventDefault(); setOverDay(key); } }}
                  onDragLeave={() => setOverDay(null)} onDrop={(e) => drop(e, key)}>
                  <span className={v.calNum}>{d.getDate()}</span>
                  {(byDay.get(key) || []).map(card)}
                </div>
              );
            })}
          </div>
        </div>
        <aside className={`${v.tray} ${overDay === 'tray' ? v.calOver : ''}`} aria-label="Unscheduled tasks"
          onDragOver={(e) => { if (editable && dragId) { e.preventDefault(); setOverDay('tray'); } }}
          onDragLeave={() => setOverDay(null)} onDrop={(e) => drop(e, null)}>
          <strong>Unscheduled ({unscheduled.length})</strong>
          {unscheduled.length === 0
            ? <EmptyState compact icon="calendar" title="Everything has a date" line="Drop a card here to clear its date." />
            : unscheduled.map(card)}
          {editable && unscheduled.length > 0 && <small>Drag a card onto a day to schedule it.</small>}
        </aside>
      </div>
    </div>
  );
}
