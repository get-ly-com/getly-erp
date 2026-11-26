import { PointerEvent as ReactPointerEvent, useMemo, useRef, useState } from 'react';
import { toast } from '@/components/Toast';
import Segmented from '@/components/ui/Segmented';
import ps from '@/styles/projects.module.css';
import { api, formatDate, today } from '@/lib/api';
import s from '@/styles/timeline.module.css';

type Zoom = 'week' | 'month';

const DAY = 86400000;
const ROW = 36;
const HEAD = 44;
const DAY_WIDTH: Record<Zoom, number> = { week: 32, month: 9 };
const MONTHS = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];

// Dates are plain calendar days. Work in whole UTC days so time zones never shift a bar.
const toDay = (value?: string | null) => {
  if (!value) return null;
  const [y, m, d] = String(value).slice(0, 10).split('-').map(Number);
  if (!y || !m || !d) return null;
  return Math.floor(Date.UTC(y, m - 1, d) / DAY);
};
const fromDay = (day: number) => new Date(day * DAY).toISOString().slice(0, 10);

const CRITICAL = 'var(--warning, #d97706)';
const CRITICAL_BAR = { boxShadow: `inset 0 0 0 2px ${CRITICAL}` };
const BLOCKED_BAR = { backgroundImage: 'repeating-linear-gradient(135deg, transparent 0 6px, rgba(0,0,0,.14) 6px 10px)' };

type Row =
  | { kind: 'stage'; key: string; name: string; count: number }
  | { kind: 'task'; key: string; task: any; start: number; end: number; marker: boolean; late: boolean };

export default function ProjectTimeline({ stages, tasks, milestones, editable, names, onOpen, onChanged }: {
  stages: any[]; tasks: any[]; milestones: any[]; editable: boolean; names: Map<string, string>;
  onOpen: (id: string) => void; onChanged: () => Promise<void>;
}) {
  const [zoom, setZoom] = useState<Zoom>('week');
  const [view, setView] = useState<'chart' | 'list'>('chart');
  const [said, setSaid] = useState('');
  const [drag, setDrag] = useState<{ id: string; startX: number; delta: number; moved: boolean } | null>(null);
  const [saving, setSaving] = useState<string | null>(null);
  const scroller = useRef<HTMLDivElement>(null);
  const now = toDay(today())!;
  const dw = DAY_WIDTH[zoom];

  const { rows, unscheduled, first, last, positions } = useMemo(() => {
    const out: Row[] = [];
    const none: any[] = [];
    let lo = now, hi = now;
    const pos = new Map<string, { y: number; start: number; end: number }>();
    const stageIds = new Set(stages.map((stage) => stage.id));
    const groups = [...stages, ...(tasks.some((t) => !stageIds.has(t.stage_id)) ? [{ id: '__other', name: 'Other' }] : [])];
    for (const stage of groups) {
      const mine = tasks.filter((t) => (stage.id === '__other' ? !stageIds.has(t.stage_id) : t.stage_id === stage.id));
      const scheduled: Row[] = [];
      for (const task of mine) {
        const due = toDay(task.due_date);
        const start = toDay(task.start_date);
        if (due === null && start === null) { none.push(task); continue; }
        const a = start ?? due!;
        const b = Math.max(due ?? a, a);
        lo = Math.min(lo, a); hi = Math.max(hi, b);
        scheduled.push({ kind: 'task', key: task.id, task, start: a, end: b, marker: start === null || due === null,
          late: !task.is_done && due !== null && due < now });
      }
      if (!scheduled.length) continue;
      scheduled.sort((x: any, y: any) => x.start - y.start || x.end - y.end);
      out.push({ kind: 'stage', key: `stage-${stage.id}`, name: stage.name, count: scheduled.length });
      out.push(...scheduled);
    }
    for (const m of milestones) {
      const d = toDay(m.due_date);
      if (d !== null) { lo = Math.min(lo, d); hi = Math.max(hi, d); }
    }
    // Pad the range and snap to whole weeks (Monday) so the grid reads cleanly.
    lo -= 7; hi += 14;
    lo -= (new Date(lo * DAY).getUTCDay() + 6) % 7;
    const minDays = zoom === 'week' ? 42 : 120;
    if (hi - lo < minDays) hi = lo + minDays;
    out.forEach((row, i) => { if (row.kind === 'task') pos.set(row.task.id, { y: HEAD + ROW * i + ROW / 2, start: row.start, end: row.end }); });
    return { rows: out, unscheduled: none, first: lo, last: hi, positions: pos };
  }, [stages, tasks, milestones, now, zoom]);

  const lateCount = rows.filter((row) => row.kind === 'task' && row.late).length;

  // Blocked: an open task waiting on a task that is not done yet.
  // Critical path: the longest chain of dependent scheduled tasks; any slip on it moves the finish date.
  const { blocked, critical, criticalDays } = useMemo(() => {
    const byId = new Map(tasks.map((t) => [t.id, t]));
    const stuck = new Set<string>();
    for (const t of tasks) {
      if (!t.is_done && (t.blocked_by || []).some((b: string) => byId.has(b) && !byId.get(b).is_done)) stuck.add(t.id);
    }
    const finish = new Map<string, { days: number; via: string | null }>();
    const walk = (id: string, seen: Set<string>): number => {
      const known = finish.get(id);
      if (known) return known.days;
      const at = positions.get(id);
      if (!at || seen.has(id)) return 0;
      seen.add(id);
      let best = 0, via: string | null = null;
      for (const b of byId.get(id)?.blocked_by || []) {
        const d = walk(b, seen);
        if (d > best) { best = d; via = b; }
      }
      seen.delete(id);
      const days = best + (at.end - at.start + 1);
      finish.set(id, { days, via });
      return days;
    };
    let end: string | null = null, longest = 0;
    for (const id of Array.from(positions.keys())) { const d = walk(id, new Set()); if (d > longest) { longest = d; end = id; } }
    const path = new Set<string>();
    for (let id = end; id; id = finish.get(id)?.via || null) path.add(id);
    // A lone task is not a chain; only show a path that links two or more tasks.
    return { blocked: stuck, critical: path.size > 1 ? path : new Set<string>(), criticalDays: path.size > 1 ? longest : 0 };
  }, [tasks, positions]);
  const days = last - first + 1;
  const width = days * dw;
  const height = HEAD + rows.length * ROW;
  const x = (day: number) => (day - first) * dw;

  // Header ticks: each day (week zoom) or each month (month zoom), plus week/month bands.
  const ticks = useMemo(() => {
    const list: { left: number; label: string; major: boolean }[] = [];
    for (let d = first; d <= last; d++) {
      const date = new Date(d * DAY);
      if (zoom === 'week') {
        const monday = date.getUTCDay() === 1;
        list.push({ left: (d - first) * dw, label: String(date.getUTCDate()), major: monday });
      } else if (date.getUTCDate() === 1 || d === first) {
        list.push({ left: (d - first) * dw, label: `${MONTHS[date.getUTCMonth()]} ${String(date.getUTCFullYear()).slice(2)}`, major: true });
      }
    }
    return list;
  }, [first, last, zoom, dw]);

  const bands = useMemo(() => {
    if (zoom !== 'week') return [];
    const list: { left: number; label: string }[] = [];
    for (let d = first; d <= last; d++) {
      const date = new Date(d * DAY);
      if (date.getUTCDay() === 1) list.push({ left: (d - first) * dw, label: `${MONTHS[date.getUTCMonth()]} ${date.getUTCDate()}` });
    }
    return list;
  }, [first, last, zoom, dw]);

  const arrows = useMemo(() => {
    const list: { key: string; d: string; late: boolean; critical: boolean }[] = [];
    for (const task of tasks) {
      const to = positions.get(task.id);
      if (!to) continue;
      for (const blocker of task.blocked_by || []) {
        const from = positions.get(blocker);
        if (!from) continue;
        const x1 = x(from.end + 1), x2 = x(to.start);
        const mid = x1 + 8;
        const d = x2 >= x1 + 16
          ? `M${x1},${from.y} H${mid} V${to.y} H${x2 - 2}`
          : `M${x1},${from.y} H${x1 + 8} V${(from.y + to.y) / 2} H${x2 - 10} V${to.y} H${x2 - 2}`;
        list.push({ key: `${blocker}-${task.id}`, d, late: from.end >= to.start, critical: critical.has(blocker) && critical.has(task.id) });
      }
    }
    return list;
  }, [tasks, positions, first, dw, critical]);

  const jumpToToday = () => {
    const el = scroller.current;
    if (el) el.scrollTo({ left: Math.max(0, x(now) - el.clientWidth / 3), behavior: 'smooth' });
  };

  const onDown = (event: ReactPointerEvent, task: any) => {
    if (event.button !== 0) return;
    (event.currentTarget as HTMLElement).setPointerCapture(event.pointerId);
    setDrag({ id: task.id, startX: event.clientX, delta: 0, moved: false });
  };
  const onMove = (event: ReactPointerEvent) => {
    if (!drag || !editable) return;
    const px = event.clientX - drag.startX;
    const moved = drag.moved || Math.abs(px) > 4;
    setDrag({ ...drag, moved, delta: moved ? Math.round(px / dw) : 0 });
  };
  const onUp = async (task: any) => {
    const current = drag;
    setDrag(null);
    if (!current || current.id !== task.id) return;
    if (!current.moved) { onOpen(task.id); return; }
    if (!editable || !current.delta) return;
    await moveBy(task, current.delta);
  };

  // Shared by drag and the keyboard (Alt + arrow keys), so moving dates never needs a pointer
  const moveBy = async (task: any, delta: number) => {
    const shift = (value: string | null) => { const d = toDay(value); return d === null ? null : fromDay(d + delta); };
    const body: any = {};
    if (task.start_date) body.start_date = shift(task.start_date);
    if (task.due_date) body.due_date = shift(task.due_date);
    setSaving(task.id);
    try {
      await api.put(`/api/projects/tasks/${task.id}`, body);
      await onChanged();
      setSaid(`${task.title} moved ${delta > 0 ? 'later' : 'earlier'} by ${Math.abs(delta)} day${Math.abs(delta) === 1 ? '' : 's'}`);
      toast.success('Dates moved', { detail: `${task.title}: ${formatDate(body.start_date || body.due_date)}${body.start_date && body.due_date ? ` → ${formatDate(body.due_date)}` : ''}` });
    } catch (err: any) {
      setSaid(`Could not move ${task.title}`);
      toast.error('Could not move the task', { detail: err.message });
    } finally {
      setSaving(null);
    }
  };

  return (
    <div className="stack">
      <div className={s.bar}>
        <Segmented label="Timeline view" size="sm" value={view} onChange={setView}
          options={[{ value: 'chart', label: 'Chart' }, { value: 'list', label: 'List' }]} />
        {view === 'chart' && (
          <>
            <Segmented label="Zoom" size="sm" value={zoom} onChange={setZoom}
              options={[{ value: 'week', label: 'Weeks' }, { value: 'month', label: 'Months' }]} />
            <button type="button" className={s.todayBtn} onClick={jumpToToday}>Today</button>
          </>
        )}
        <span className={s.legend}>
          <span><i className={s.keyBar} /> Task</span>
          <span><i className={`${s.keyBar} ${s.keyLate}`} /> Late</span>
          <span><i className={s.keyDiamond} /> Milestone</span>
          {critical.size > 0 && <span><i className={s.keyBar} style={CRITICAL_BAR} /> Critical path</span>}
          {blocked.size > 0 && <span><i className={s.keyBar} style={BLOCKED_BAR} /> Blocked</span>}
          {editable && view === 'chart' && <span className={s.hint}>Drag a bar, or focus it and press Alt + ← / →, to move its dates</span>}
        </span>
      </div>
      <p className="sr-only" aria-live="polite">{said}</p>
      {lateCount > 0 && (
        <p className={ps.callout} role="status"><b>{lateCount} task{lateCount === 1 ? ' is' : 's are'} past due.</b> Late bars are marked “late” and outlined in red.</p>
      )}

      {critical.size > 0 && (
        <p className="muted small" role="status">
          <b>Critical path: {critical.size} tasks, {criticalDays} day{criticalDays === 1 ? '' : 's'} end to end.</b>{' '}
          {tasks.filter((t) => critical.has(t.id)).sort((a, b) => (positions.get(a.id)?.start || 0) - (positions.get(b.id)?.start || 0)).map((t) => t.title).join(' → ')}.
          {' '}A slip on any of these moves the finish date.
        </p>
      )}
      {blocked.size > 0 && (
        <p className="muted small" role="status"><b>{blocked.size} task{blocked.size === 1 ? ' is' : 's are'} blocked</b> waiting on work that is not done yet.</p>
      )}

      {rows.length > 0 && view === 'list' ? (
        <div className="card table-wrap">
          <table>
            <caption className="sr-only">Scheduled tasks by stage</caption>
            <thead><tr><th scope="col">Task</th><th scope="col" className={ps.hideSm}>Stage</th><th scope="col">Start</th><th scope="col">Due</th><th scope="col">Waits on</th><th scope="col">State</th></tr></thead>
            <tbody>
              {rows.filter((row) => row.kind === 'task').map((row: any) => (
                <tr key={row.key}>
                  <td className="wrap"><button type="button" className={ps.rowTitle} onClick={() => onOpen(row.task.id)}>{row.task.title}</button></td>
                  <td className={ps.hideSm}>{stages.find((st) => st.id === row.task.stage_id)?.name || 'Other'}</td>
                  <td>{row.task.start_date ? formatDate(row.task.start_date) : <span className="muted">—</span>}</td>
                  <td>{row.task.due_date ? formatDate(row.task.due_date) : <span className="muted">—</span>}</td>
                  <td className="wrap">{(row.task.blocked_by || []).map((b: string) => tasks.find((t) => t.id === b)?.title).filter(Boolean).join(', ') || <span className="muted">—</span>}</td>
                  <td>{critical.has(row.task.id) && <span className="badge overdue" style={{ marginRight: 4 }}>Critical</span>}{blocked.has(row.task.id) && <span className="badge" style={{ marginRight: 4 }}>Blocked</span>}{row.task.is_done ? <span className="badge done">Done</span> : row.late ? <span className="badge overdue">Late</span> : <span className="badge">Open</span>}</td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      ) : rows.length === 0 ? (
        <p className={s.empty}>No task has a date yet. Give tasks a start or due date and they show up here.</p>
      ) : (
        <div className={s.frame}>
          <div className={s.scroller} ref={scroller}>
            <div className={s.grid} style={{ height }}>
              <div className={s.labels} style={{ height }}>
                <div className={s.labelHead} style={{ height: HEAD }}>Task</div>
                {rows.map((row) => row.kind === 'stage' ? (
                  <div key={row.key} className={s.stageLabel} style={{ height: ROW }}>{row.name} <span>{row.count}</span></div>
                ) : (
                  <button key={row.key} type="button" className={`${s.taskLabel} ${row.task.is_done ? s.done : ''}`}
                    style={{ height: ROW }} onClick={() => onOpen(row.task.id)} title={row.task.title}>
                    {row.task.title}
                  </button>
                ))}
              </div>

              <div className={s.chart} style={{ width, height }}>
                <div className={s.head} style={{ height: HEAD }}>
                  {bands.map((band) => <span key={`b${band.left}`} className={s.band} style={{ left: band.left }}>{band.label}</span>)}
                  {ticks.map((tick) => (
                    <span key={`t${tick.left}`} className={`${s.tick} ${tick.major ? s.major : ''} ${zoom === 'month' ? s.monthTick : ''}`} style={{ left: tick.left, width: zoom === 'week' ? dw : undefined }}>
                      {tick.label}
                    </span>
                  ))}
                </div>

                {ticks.filter((t) => t.major).map((tick) => <div key={`g${tick.left}`} className={s.gridLine} style={{ left: tick.left, top: HEAD }} />)}
                {rows.map((row, i) => row.kind === 'stage' && <div key={row.key} className={s.stageBand} style={{ top: HEAD + i * ROW, height: ROW }} />)}

                <svg className={s.arrows} width={width} height={height} aria-hidden="true">
                  <defs>
                    <marker id="tl-arrow" viewBox="0 0 8 8" refX="7" refY="4" markerWidth="7" markerHeight="7" orient="auto">
                      <path d="M0,0 L8,4 L0,8 z" fill="currentColor" />
                    </marker>
                  </defs>
                  {arrows.map((a) => <path key={a.key} d={a.d} className={a.late ? s.arrowLate : s.arrow} style={a.critical && !a.late ? { stroke: CRITICAL, strokeWidth: 2 } : undefined} markerEnd="url(#tl-arrow)" />)}
                </svg>

                {rows.map((row, i) => {
                  if (row.kind !== 'task') return null;
                  const task = row.task;
                  const delta = drag?.id === task.id ? drag.delta : 0;
                  const left = x(row.start + delta);
                  const barWidth = (row.end - row.start + 1) * dw;
                  const who = (task.assignees || []).map((id: string) => names.get(id)).filter(Boolean).join(', ');
                  const isCritical = critical.has(task.id);
                  const isBlocked = blocked.has(task.id);
                  const label = `${task.title}${isCritical ? ', on the critical path' : ''}${isBlocked ? ', blocked' : ''}. ${row.marker ? `Due ${formatDate(task.due_date || task.start_date)}` : `${formatDate(task.start_date)} to ${formatDate(task.due_date)}`}${row.late ? ', late' : ''}${task.is_done ? ', done' : ''}${who ? `. ${who}` : ''}`;
                  return (
                    <button key={row.key} type="button" title={label} aria-label={label}
                      className={`${s.taskBar} ${row.marker ? s.marker : ''} ${row.late ? s.lateBar : ''} ${task.is_done ? s.doneBar : ''} ${editable ? s.draggable : ''} ${saving === task.id ? s.saving : ''}`}
                      style={{ top: HEAD + i * ROW + 7, left, width: row.marker ? Math.max(dw, 12) : barWidth, height: ROW - 14,
                        ...(isCritical && !row.late ? CRITICAL_BAR : null), ...(isBlocked ? BLOCKED_BAR : null) }}
                      onPointerDown={(e) => onDown(e, task)} onPointerMove={onMove} onPointerUp={() => onUp(task)}
                      onPointerCancel={() => setDrag(null)}
                      aria-keyshortcuts={editable ? 'Alt+ArrowLeft Alt+ArrowRight' : undefined}
                      onKeyDown={(e) => {
                        if (e.key === 'Enter' || e.key === ' ') { e.preventDefault(); onOpen(task.id); }
                        else if (editable && e.altKey && (e.key === 'ArrowLeft' || e.key === 'ArrowRight') && saving !== task.id) {
                          e.preventDefault(); moveBy(task, e.key === 'ArrowRight' ? 1 : -1);
                        }
                      }}>
                      {!row.marker && barWidth > 60 && <span>{task.title}</span>}
                    </button>
                  );
                })}

                {milestones.map((m) => {
                  const d = toDay(m.due_date);
                  if (d === null) return null;
                  return (
                    <div key={m.id} className={`${s.milestone} ${m.reached_at ? s.reached : ''}`} style={{ left: x(d) + dw / 2 }}
                      title={`${m.name}, ${formatDate(m.due_date)}${m.reached_at ? ', reached' : ''}`}>
                      <i /><span>{m.name}</span>
                    </div>
                  );
                })}

                {now >= first && now <= last && <div className={s.today} style={{ left: x(now) + dw / 2, height }}><span>Today</span></div>}
              </div>
            </div>
          </div>
        </div>
      )}

      {unscheduled.length > 0 && (
        <div className="card">
          <h3 className={s.unTitle}>Not scheduled <span>{unscheduled.length}</span></h3>
          <ul className={s.unList}>
            {unscheduled.map((task) => (
              <li key={task.id}>
                <button type="button" onClick={() => onOpen(task.id)} className={task.is_done ? s.done : ''}>{task.title}</button>
                <span>{stages.find((st) => st.id === task.stage_id)?.name || ''}</span>
              </li>
            ))}
          </ul>
        </div>
      )}
    </div>
  );
}
