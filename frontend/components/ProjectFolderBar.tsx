import { useCallback, useEffect, useMemo, useState } from 'react';
import { toast } from '@/components/Toast';
import { api, money } from '@/lib/api';
import useSubmit from '@/lib/useSubmit';

export type FolderFilter = { ids: Set<string> | null };

// Folder chips above the project list: pick a folder to filter, drop a project on a folder to file it,
// and see the folder's progress and budget. Two levels: a folder and the folders inside it.
export default function ProjectFolderBar({ selected, onSelect, onFiltered, refreshKey }: {
  selected: string; onSelect: (id: string) => void; onFiltered: (ids: Set<string> | null) => void; refreshKey?: number;
}) {
  const [folders, setFolders] = useState<any[]>([]);
  const [name, setName] = useState('');
  const [adding, setAdding] = useState(false);
  const [over, setOver] = useState('');
  const { busy, run } = useSubmit();
  const load = useCallback(() => { api.get('/api/projects/folders').then((l) => setFolders(Array.isArray(l) ? l : [])).catch(() => setFolders([])); }, []);
  useEffect(load, [load, refreshKey]);

  const current = folders.find((f) => f.id === selected) || null;
  const parent = current?.parent_id ? folders.find((f) => f.id === current.parent_id) : null;
  const shownFolders = folders.filter((f) => (current ? f.parent_id === current.id : !f.parent_id));
  const ids = useMemo(() => (current ? new Set<string>(current.project_ids) : null), [current]);
  useEffect(() => { onFiltered(ids); }, [ids, onFiltered]);

  const create = (e: React.FormEvent) => {
    e.preventDefault();
    run(async () => {
      try {
        await api.post('/api/projects/folders', { name, parent_id: current && !current.parent_id ? current.id : null });
        setName(''); setAdding(false); toast.success('Folder created'); load();
      } catch (err: any) { toast.error(err.message || 'Could not create the folder'); }
    });
  };
  const drop = (folderId: string | null) => (e: React.DragEvent) => {
    e.preventDefault(); setOver('');
    const projectId = e.dataTransfer.getData('text/project');
    if (!projectId) return;
    run(async () => {
      try { await api.post(`/api/projects/${projectId}/folder`, { folder_id: folderId }); toast.success('Moved'); load(); }
      catch (err: any) { toast.error(err.message || 'Could not move the project'); }
    });
  };
  const chip = (id: string, label: string, target: string | null, active: boolean) => (
    <button key={id} type="button" className={active ? '' : 'ghost always'} aria-pressed={active} onClick={() => onSelect(target || '')}
      onDragOver={(e) => { e.preventDefault(); setOver(id); }} onDragLeave={() => setOver('')} onDrop={drop(target)}
      style={over === id ? { outline: '2px dashed var(--accent)' } : undefined}>{label}</button>
  );
  if (folders.length === 0 && !adding) {
    return <div><button type="button" className="ghost always" onClick={() => setAdding(true)}>Group projects in a folder</button></div>;
  }
  return (
    <section aria-label="Folders" style={{ display: 'grid', gap: 6 }}>
      <nav aria-label="Folder path" style={{ display: 'flex', gap: 6, flexWrap: 'wrap', alignItems: 'center' }}>
        {chip('all', 'All projects', null, !current)}
        {parent && chip(parent.id, parent.name, parent.id, false)}
        {current && <strong>{current.name}</strong>}
        {shownFolders.map((f) => chip(f.id, `${f.name} (${f.project_count})`, f.id, false))}
        {(!current || !current.parent_id) && <button type="button" className="ghost always" onClick={() => setAdding(!adding)}>New folder</button>}
      </nav>
      {adding && (
        <form onSubmit={create} style={{ display: 'flex', gap: 6 }}>
          <label className="sr-only" htmlFor="folder-name">Folder name</label>
          <input id="folder-name" required maxLength={100} value={name} onChange={(e) => setName(e.target.value)} placeholder="Folder name" />
          <button type="submit" disabled={busy}>Create</button>
        </form>
      )}
      {current && (
        <p className="muted" style={{ margin: 0 }}>
          {current.project_count} project{current.project_count === 1 ? '' : 's'} · {current.tasks_total ? Math.round((current.tasks_done / current.tasks_total) * 100) : 0}% of tasks done · budget {money(current.budget)}
          {' '}<button type="button" className="ghost always" disabled={busy}
            onClick={() => window.confirm(`Delete the folder "${current.name}"? Its projects move up one level.`) && run(async () => {
              try { await api.delete(`/api/projects/folders/${current.id}`); onSelect(parent?.id || ''); load(); } catch (e: any) { toast.error(e.message); }
            })}>Delete folder</button>
        </p>
      )}
    </section>
  );
}
