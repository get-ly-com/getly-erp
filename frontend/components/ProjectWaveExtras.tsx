import { useEffect, useState } from 'react';
import ErrorNotice from '@/components/ErrorNotice';
import { SkeletonText } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { api } from '@/lib/api';

const when = (value: string) => new Date(value).toLocaleString(undefined, { dateStyle: 'medium', timeStyle: 'short' });

// "Since you last looked": changes on tasks I watch, shown once, then marked as seen
export function ProjectSinceBanner({ projectId, onOpen }: { projectId: string; onOpen: (id: string) => void }) {
  const [items, setItems] = useState<any[]>([]);
  useEffect(() => {
    let live = true;
    api.get(`/api/projects/since/${projectId}?mark=1`).then((r) => { if (live) setItems(r.items || []); }).catch(() => { if (live) setItems([]); });
    return () => { live = false; };
  }, [projectId]);
  if (!items.length) return null;
  return (
    <div className="card" role="status" aria-label="Since you last looked">
      <div style={{ display: 'flex', justifyContent: 'space-between', gap: 8 }}>
        <strong>Since you last looked ({items.length})</strong>
        <button type="button" className="small ghost always" onClick={() => setItems([])}>Dismiss</button>
      </div>
      <ul style={{ margin: '6px 0 0', paddingLeft: 18 }}>
        {items.slice(0, 8).map((i, n) => (
          <li key={`${i.task_id}-${n}`}><button type="button" className="link" onClick={() => onOpen(i.task_id)}>{i.task_title}</button>: {i.text}</li>
        ))}
      </ul>
    </div>
  );
}

// Start a task (with its checklist and subtasks) from a saved template
export function ProjectTemplatePicker({ projectId, stageId, onChanged, onOpen }: {
  projectId: string; stageId?: string; onChanged: () => Promise<void>; onOpen: (id: string) => void;
}) {
  const [list, setList] = useState<any[] | null>(null);
  const [busy, setBusy] = useState(false);
  useEffect(() => { api.get('/api/projects/task-templates').then(setList).catch(() => setList([])); }, [projectId]);
  if (!list || list.length === 0) return null;
  const create = async (templateId: string) => {
    if (!templateId || busy) return;
    setBusy(true);
    try {
      const r = await api.post(`/api/projects/task-templates/${templateId}/create`, { project_id: projectId, stage_id: stageId });
      toast.success('Task created from the template');
      await onChanged();
      onOpen(r.id);
    } catch (err) {
      toast.error(err instanceof Error ? err.message : 'Could not create the task');
    } finally { setBusy(false); }
  };
  return (
    <select aria-label="New task from template" value="" disabled={busy} onChange={(e) => create(e.target.value)}>
      <option value="">New from template…</option>
      {list.map((t) => <option key={t.id} value={t.id}>{t.name} ({t.subtasks} subtasks)</option>)}
    </select>
  );
}

// Latest changes across the whole project, in plain sentences
export function ProjectActivityFeed({ projectId, onOpen }: { projectId: string; onOpen: (id: string) => void }) {
  const [open, setOpen] = useState(false);
  const [rows, setRows] = useState<any[] | null>(null);
  const [error, setError] = useState('');
  const load = () => api.get(`/api/projects/activity/${projectId}?limit=60`).then((r) => { setRows(r); setError(''); })
    .catch((err) => setError(err instanceof Error ? err.message : 'Could not load activity'));
  useEffect(() => { if (open) load(); }, [open, projectId]); // eslint-disable-line react-hooks/exhaustive-deps
  return (
    <div>
      <button type="button" className="small ghost always" aria-expanded={open} onClick={() => setOpen(!open)}>{open ? 'Hide activity' : 'Show project activity'}</button>
      {open && (
        <div className="card" style={{ marginTop: 8 }}>
          <ErrorNotice message={error} onRetry={load} />
          {!rows && !error ? <SkeletonText lines={4} /> : rows && rows.length === 0 ? <p className="muted" style={{ margin: 0 }}>Nothing has happened yet.</p> : (
            <ul style={{ listStyle: 'none', margin: 0, padding: 0, display: 'grid', gap: 6, maxHeight: 320, overflow: 'auto' }}>
              {(rows || []).map((r) => (
                <li key={r.id}><button type="button" className="link" onClick={() => onOpen(r.task_id)}>{r.task_title}</button>: {r.text} <small className="muted">{when(r.at)}</small></li>
              ))}
            </ul>
          )}
        </div>
      )}
    </div>
  );
}
