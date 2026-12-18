import { FormEvent, useCallback, useEffect, useRef, useState } from 'react';
import { toast } from '@/components/Toast';
import { api } from '@/lib/api';
import useSubmit from '@/lib/useSubmit';
import v from '@/styles/ProjectViews.module.css';

export type ViewConfig = { view: string; group: string; sort: string; dir: 1 | -1; filter: string; search: string };

// Saved views: remember the screen, grouping, sorting and filters; share with the project or keep private
export default function ProjectSavedViews({ projectId, current, editable, onApply }: {
  projectId: string; current: ViewConfig; editable: boolean; onApply: (config: ViewConfig) => void;
}) {
  const [views, setViews] = useState<any[]>([]);
  const [defaultId, setDefaultId] = useState<string | null>(null);
  const [activeId, setActiveId] = useState<string | null>(null);
  const [saving, setSaving] = useState(false);
  const [name, setName] = useState('');
  const [shared, setShared] = useState(false);
  const [error, setError] = useState('');
  const applied = useRef(false);
  const { busy, run } = useSubmit();

  const load = useCallback(async () => {
    try {
      const data = await api.get(`/api/projects/views/${projectId}`);
      setViews(data.views || []);
      setDefaultId(data.default_id || null);
      setError('');
      return data;
    } catch (err) {
      setError(err instanceof Error ? err.message : 'Could not load saved views');
      return null;
    }
  }, [projectId]);

  useEffect(() => {
    applied.current = false;
    load().then((data) => {
      const wanted = data?.views?.find((x: any) => x.id === data.default_id);
      if (wanted && !applied.current) { applied.current = true; setActiveId(wanted.id); onApply(wanted.config); }
    });
    // Only when the project changes: the default view is applied once on opening
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [projectId]);

  const save = (event: FormEvent) => {
    event.preventDefault();
    return run(async () => {
      try {
        const res = await api.post(`/api/projects/views/${projectId}`, { name, config: current, shared });
        toast.success('View saved');
        setSaving(false); setName(''); setShared(false); setActiveId(res.id);
        await load();
      } catch (err) {
        toast.error(err instanceof Error ? err.message : 'Could not save the view');
      }
    });
  };
  const pin = (id: string | null) => run(async () => {
    try {
      await api.post(`/api/projects/views/${projectId}/default`, { view_id: id });
      toast.success(id ? 'This view opens first for you' : 'Default view cleared');
      await load();
    } catch (err) {
      toast.error(err instanceof Error ? err.message : 'Could not pin the view');
    }
  });
  const remove = (id: string) => run(async () => {
    try {
      await api.delete(`/api/projects/views/item/${id}`);
      if (activeId === id) setActiveId(null);
      await load();
    } catch (err) {
      toast.error(err instanceof Error ? err.message : 'Could not delete the view');
    }
  });

  const active = views.find((x) => x.id === activeId);
  if (!views.length && !editable && !error) return null;
  return (
    <div className={v.viewsBar} role="group" aria-label="Saved views">
      <span>Saved views:</span>
      {views.length === 0 && !error && <small>None yet</small>}
      {views.map((x) => (
        <button key={x.id} type="button" aria-pressed={x.id === activeId} className={`${v.chip} ${x.id === activeId ? v.chipOn : ''}`}
          onClick={() => { setActiveId(x.id); onApply(x.config); }}>
          {x.id === defaultId ? '★ ' : ''}{x.name}{x.shared ? ' (shared)' : ''}
        </button>
      ))}
      {active && (
        <>
          <button type="button" className="small ghost always" disabled={busy} onClick={() => pin(active.id === defaultId ? null : active.id)}>
            {active.id === defaultId ? 'Unpin' : 'Open this first'}
          </button>
          {active.mine && <button type="button" className="small ghost always" disabled={busy} onClick={() => remove(active.id)}>Delete view</button>}
        </>
      )}
      {editable && !saving && <button type="button" className="small always" onClick={() => setSaving(true)}>Save this view</button>}
      {saving && (
        <form onSubmit={save} className={v.viewsBar}>
          <input aria-label="View name" placeholder="Name this view" maxLength={60} required value={name} onChange={(e) => setName(e.target.value)} />
          <label><input type="checkbox" checked={shared} onChange={(e) => setShared(e.target.checked)} /> Share with the project</label>
          <button type="submit" className="small always" disabled={busy}>Save</button>
          <button type="button" className="small ghost always" onClick={() => setSaving(false)}>Cancel</button>
        </form>
      )}
      {error && <span role="alert">{error} <button type="button" className="small ghost always" onClick={load}>Retry</button></span>}
    </div>
  );
}
