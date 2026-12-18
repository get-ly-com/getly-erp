import Link from 'next/link';
import { useCallback, useEffect, useState } from 'react';
import { toast } from '@/components/Toast';
import { api } from '@/lib/api';
import useSubmit from '@/lib/useSubmit';

const WORDS: Record<string, string> = { related: 'Related to', duplicate_of: 'Duplicate of', has_duplicate: 'Has a duplicate' };

// "Related to" and "duplicate of" links for one task, and a merge for duplicates. Shown inside the task drawer.
export default function ProjectTaskRelations({ taskId, projectId, editable, onMerged }: { taskId: string; projectId: string; editable: boolean; onMerged?: () => void }) {
  const [rows, setRows] = useState<any[] | null>(null);
  const [tasks, setTasks] = useState<any[]>([]);
  const [other, setOther] = useState('');
  const [kind, setKind] = useState('related');
  const { busy, run } = useSubmit();
  const load = useCallback(() => { api.get(`/api/projects/tasks/${taskId}/relations`).then(setRows).catch(() => setRows([])); }, [taskId]);
  useEffect(() => { setRows(null); load(); }, [load]);
  useEffect(() => { api.get(`/api/projects/${projectId}`).then((d) => setTasks((d?.tasks || []).filter((t: any) => t.id !== taskId))).catch(() => setTasks([])); }, [projectId, taskId]);

  const act = (task: () => Promise<any>, done: string, after: () => void = load) => run(async () => {
    try { await task(); toast.success(done); after(); } catch (e: any) { toast.error(e.message || 'That did not work'); }
  });
  const add = (e: React.FormEvent) => {
    e.preventDefault();
    if (other) act(async () => { await api.post(`/api/projects/tasks/${taskId}/relations`, { other_id: other, kind }); setOther(''); }, 'Linked');
  };
  const merge = (r: any) => {
    // The task being kept is the one this link points at when this task is the copy
    if (!window.confirm(`Merge "${r.title}" into this task? Its comments, time, files and subtasks move here, and it is removed.`)) return;
    act(() => api.post('/api/projects/tasks/merge', { keep_id: taskId, duplicate_id: r.task_id }), 'Tasks merged', () => { load(); onMerged?.(); });
  };
  return (
    <section aria-label="Linked tasks" style={{ display: 'grid', gap: 6 }}>
      <b>Linked tasks</b>
      {rows === null ? <span className="muted" aria-busy="true">Loading…</span> : rows.length === 0 ? <span className="muted">No links yet.</span> : (
        <ul style={{ listStyle: 'none', margin: 0, padding: 0, display: 'grid', gap: 4 }}>
          {rows.map((r) => (
            <li key={r.id} style={{ display: 'flex', gap: 6, flexWrap: 'wrap', alignItems: 'center' }}>
              <span className="muted">{WORDS[r.direction]}</span>
              <Link href={`/dashboard/projects/${r.project_id}?task=${r.task_id}`}>{r.title}</Link>{r.is_done && <span className="muted">(done)</span>}
              {editable && r.project_id === projectId && r.direction === 'has_duplicate' && <button type="button" className="ghost always" disabled={busy} onClick={() => merge(r)}>Merge into this task</button>}
              {editable && <button type="button" className="ghost always" disabled={busy} aria-label={`Remove link to ${r.title}`} onClick={() => act(() => api.delete(`/api/projects/relations/${r.id}`), 'Link removed')}>Remove</button>}
            </li>
          ))}
        </ul>
      )}
      {editable && (
        <form onSubmit={add} style={{ display: 'flex', gap: 6, flexWrap: 'wrap', alignItems: 'end' }}>
          <label>This task is<select value={kind} onChange={(e) => setKind(e.target.value)}><option value="related">Related to</option><option value="duplicate">A duplicate of</option></select></label>
          <label>Task<select value={other} onChange={(e) => setOther(e.target.value)}><option value="">Choose a task</option>
            {tasks.map((t) => <option key={t.id} value={t.id}>{t.title}</option>)}</select></label>
          <button type="submit" disabled={busy || !other}>Link</button>
        </form>
      )}
    </section>
  );
}
