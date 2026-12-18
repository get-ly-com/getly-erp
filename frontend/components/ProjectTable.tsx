import { Fragment, useMemo, useState } from 'react';
import { PRIORITY_LABELS } from '@/components/ProjectForms';
import { toast } from '@/components/Toast';
import { api, formatDate } from '@/lib/api';
import useSubmit from '@/lib/useSubmit';
import v from '@/styles/ProjectViews.module.css';

export type GroupBy = 'none' | 'stage' | 'assignee' | 'priority' | 'due_week' | 'tag';
export type SortKey = 'title' | 'stage' | 'assignee' | 'priority' | 'due_date' | 'hours';
export const GROUP_LABELS: Record<GroupBy, string> = { none: 'No grouping', stage: 'Stage', assignee: 'Assignee', priority: 'Priority', due_week: 'Due week', tag: 'Tag' };
const PRIORITY_RANK: Record<string, number> = { urgent: 0, high: 1, normal: 2, low: 3 };

const weekLabel = (due?: string | null) => {
  if (!due) return 'No due date';
  const d = new Date(`${due}T00:00:00`);
  const monday = new Date(d.getFullYear(), d.getMonth(), d.getDate() - ((d.getDay() + 6) % 7));
  return `Week of ${monday.toLocaleDateString(undefined, { day: 'numeric', month: 'short' })}`;
};

// Groups a task list; a task with several people or tags appears under each one
export function groupTasks(tasks: any[], by: GroupBy, stageName: (id: string) => string, names: Map<string, string>) {
  if (by === 'none') return [{ key: 'all', label: '', rows: tasks }];
  const keysOf = (t: any): string[] => {
    if (by === 'stage') return [stageName(t.stage_id)];
    if (by === 'priority') return [PRIORITY_LABELS[t.priority] || t.priority];
    if (by === 'due_week') return [weekLabel(t.due_date)];
    if (by === 'assignee') return t.assignees?.length ? t.assignees.map((a: string) => names.get(a) || 'Someone') : ['Unassigned'];
    return t.tags?.length ? t.tags : ['No tag'];
  };
  const groups = new Map<string, any[]>();
  tasks.forEach((t) => keysOf(t).forEach((k) => groups.set(k, [...(groups.get(k) || []), t])));
  return Array.from(groups, ([label, rows]) => ({ key: label, label, rows }));
}

export function sortTasks(tasks: any[], key: SortKey, dir: 1 | -1, stageIndex: (id: string) => number, names: Map<string, string>) {
  const value = (t: any): string | number => {
    if (key === 'title') return t.title.toLowerCase();
    if (key === 'stage') return stageIndex(t.stage_id);
    if (key === 'assignee') return (names.get(t.assignees?.[0]) || '￿').toLowerCase();
    if (key === 'priority') return PRIORITY_RANK[t.priority] ?? 9;
    if (key === 'hours') return Number(t.logged_hours || 0);
    return t.due_date || '9999-12-31';
  };
  return [...tasks].sort((a, b) => (value(a) < value(b) ? -dir : value(a) > value(b) ? dir : 0));
}

const COLUMNS: { key: SortKey; label: string }[] = [
  { key: 'title', label: 'Task' }, { key: 'stage', label: 'Stage' }, { key: 'assignee', label: 'Assigned to' },
  { key: 'priority', label: 'Priority' }, { key: 'due_date', label: 'Due' }, { key: 'hours', label: 'Hours logged' }
];

// Spreadsheet-style task table with sortable columns, grouping and tick boxes for bulk changes
export default function ProjectTable({ tasks, stages, people, names, editable, groupBy, sortKey, sortDir, onSort, onOpen, onChanged }: {
  tasks: any[]; stages: any[]; people: any[]; names: Map<string, string>; editable: boolean; groupBy: GroupBy;
  sortKey: SortKey; sortDir: 1 | -1; onSort: (key: SortKey) => void; onOpen: (id: string) => void; onChanged: () => Promise<void>;
}) {
  const [picked, setPicked] = useState<string[]>([]);
  const stageName = (id: string) => stages.find((x) => x.id === id)?.name || '';
  const sorted = useMemo(
    () => sortTasks(tasks, sortKey, sortDir, (id) => stages.findIndex((x) => x.id === id), names),
    [tasks, stages, names, sortKey, sortDir]
  );
  const groups = useMemo(() => groupTasks(sorted, groupBy, stageName, names), [sorted, groupBy, stages, names]);
  const visibleIds = useMemo(() => new Set(tasks.map((t) => t.id)), [tasks]);
  const chosen = picked.filter((id) => visibleIds.has(id));
  const toggle = (id: string) => setPicked((cur) => (cur.includes(id) ? cur.filter((x) => x !== id) : [...cur, id]));
  const allOn = tasks.length > 0 && chosen.length === tasks.length;

  return (
    <>
      <div className={v.tableWrap}>
        <table className={v.table}>
          <thead>
            <tr>
              {editable && <th scope="col"><input type="checkbox" aria-label="Select all tasks" checked={allOn} onChange={() => setPicked(allOn ? [] : tasks.map((t) => t.id))} /></th>}
              {COLUMNS.map((c) => (
                <th key={c.key} scope="col" aria-sort={sortKey === c.key ? (sortDir === 1 ? 'ascending' : 'descending') : 'none'}>
                  <button type="button" onClick={() => onSort(c.key)}>{c.label}{sortKey === c.key ? (sortDir === 1 ? ' ▲' : ' ▼') : ''}</button>
                </th>
              ))}
              <th scope="col">Tags</th>
            </tr>
          </thead>
          <tbody>
            {groups.map((g) => (
              <Fragment key={g.key}>
                {groupBy !== 'none' && <tr className={v.groupRow}><td colSpan={COLUMNS.length + (editable ? 2 : 1)}>{g.label} ({g.rows.length})</td></tr>}
                {g.rows.map((t: any) => (
                  <tr key={`${g.key}-${t.id}`}>
                    {editable && <td><input type="checkbox" aria-label={`Select ${t.title}`} checked={chosen.includes(t.id)} onChange={() => toggle(t.id)} /></td>}
                    <td className={v.titleCell}><button type="button" className="link" onClick={() => onOpen(t.id)}>{t.title}</button></td>
                    <td>{stageName(t.stage_id)}</td>
                    <td>{t.assignees?.length ? t.assignees.map((a: string) => names.get(a) || 'Someone').join(', ') : '—'}</td>
                    <td>{PRIORITY_LABELS[t.priority] || t.priority}</td>
                    <td>{t.due_date ? formatDate(t.due_date) : '—'}</td>
                    <td>{Number(t.logged_hours || 0) || '—'}</td>
                    <td>{(t.tags || []).join(', ') || '—'}</td>
                  </tr>
                ))}
              </Fragment>
            ))}
          </tbody>
        </table>
      </div>
      {editable && chosen.length > 0 && (
        <ProjectBulkBar ids={chosen} stages={stages} people={people} onClear={() => setPicked([])} onChanged={onChanged} />
      )}
    </>
  );
}

// The bar that appears when tasks are ticked: one request changes them all or none
export function ProjectBulkBar({ ids, stages, people, onClear, onChanged }: {
  ids: string[]; stages: any[]; people: any[]; onClear: () => void; onChanged: () => Promise<void>;
}) {
  const { busy, run } = useSubmit();
  const [confirmDelete, setConfirmDelete] = useState(false);
  const [tag, setTag] = useState('');

  const apply = (action: string, value: Record<string, unknown>, done: string) => run(async () => {
    try {
      await api.post('/api/projects/tasks/bulk', { ids, action, value });
      toast.success(done);
      onClear();
      setConfirmDelete(false);
      await onChanged();
    } catch (err) {
      toast.error(err instanceof Error ? err.message : 'Could not change those tasks');
    }
  });
  const n = ids.length;
  const word = `${n} task${n === 1 ? '' : 's'}`;

  return (
    <div className={v.bulkBar} role="region" aria-label="Change selected tasks">
      <strong>{word} selected</strong>
      <select aria-label="Move to stage" disabled={busy} value="" onChange={(e) => e.target.value && apply('move', { stage_id: e.target.value }, `Moved ${word}`)}>
        <option value="">Move to…</option>
        {stages.map((st) => <option key={st.id} value={st.id}>{st.name}</option>)}
      </select>
      <select aria-label="Assign to" disabled={busy} value="" onChange={(e) => e.target.value && apply('assign', { user_ids: [e.target.value] }, `Assigned ${word}`)}>
        <option value="">Assign to…</option>
        {people.map((p) => <option key={p.user_id || p.id} value={p.user_id || p.id}>{p.name}</option>)}
      </select>
      <select aria-label="Set priority" disabled={busy} value="" onChange={(e) => e.target.value && apply('priority', { priority: e.target.value }, `Priority set on ${word}`)}>
        <option value="">Priority…</option>
        {Object.entries(PRIORITY_LABELS).map(([k, label]) => <option key={k} value={k}>{label}</option>)}
      </select>
      <label>Due <input type="date" aria-label="Set due date" disabled={busy} onChange={(e) => e.target.value && apply('due_date', { due_date: e.target.value }, `Due date set on ${word}`)} /></label>
      <input type="text" aria-label="Tag to add" placeholder="Add a tag" maxLength={40} value={tag} onChange={(e) => setTag(e.target.value)} />
      <button type="button" className="small always" disabled={busy || !tag.trim()} onClick={() => { apply('add_tags', { tags: [tag.trim()] }, `Tagged ${word}`); setTag(''); }}>Add tag</button>
      {confirmDelete ? (
        <>
          <span role="alert">Delete {word}? This cannot be undone.</span>
          <button type="button" className="small danger always" disabled={busy} onClick={() => apply('delete', {}, `Deleted ${word}`)}>Yes, delete</button>
          <button type="button" className="small ghost always" onClick={() => setConfirmDelete(false)}>Keep them</button>
        </>
      ) : (
        <button type="button" className="small danger always" disabled={busy} onClick={() => setConfirmDelete(true)}>Delete</button>
      )}
      <button type="button" className="small ghost always" onClick={onClear}>Clear</button>
    </div>
  );
}
