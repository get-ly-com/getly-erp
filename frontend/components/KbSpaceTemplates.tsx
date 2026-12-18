import { FormEvent, useEffect, useState } from 'react';
import { DocsIcon } from '@/components/DocsUi';
import Drawer from '@/components/Drawer';
import ErrorNotice from '@/components/ErrorNotice';
import { SkeletonText } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import d from '@/styles/docs.module.css';

// kb-blog (8481): start a new space from a template (the space plus a starter page tree),
// or save the current space's pages as a company space template.

type SpaceTemplate = { id: string; name: string; icon: string; description: string; category: string; built_in: boolean; outline: string[] };

export function SpaceTemplatesDrawer({ open, currentSpace, onClose, onCreated }: {
  open: boolean; currentSpace: { id: string; name: string } | null; onClose: () => void; onCreated: (spaceId: string, homePageId: string | null) => void;
}) {
  const [list, setList] = useState<SpaceTemplate[] | null>(null);
  const [error, setError] = useState('');
  const [pick, setPick] = useState<SpaceTemplate | null>(null);
  const [name, setName] = useState('');
  const { busy, run } = useSubmit();

  const load = () => rpc<SpaceTemplate[]>('docs', 'kb_space_templates_list').then((l) => { setList(l); setError(''); }).catch((err) => setError(err.message));
  useEffect(() => { if (open) { setList(null); setPick(null); load(); } }, [open]);

  const create = (event: FormEvent) => {
    event.preventDefault();
    if (!pick) return;
    return run(async () => {
      try {
        const r = await rpc<{ id: string; home_page_id: string | null; pages: number }>('docs', 'kb_space_from_template', { p_template: pick.id, p_name: name, p_icon: null });
        toast.success('Space created', { detail: `${name}: ${r.pages} starter ${r.pages === 1 ? 'page' : 'pages'}` });
        onCreated(r.id, r.home_page_id);
      } catch (err: any) {
        setError(err.message);
      }
    });
  };

  const saveCurrent = async () => {
    if (!currentSpace) return;
    const tplName = window.prompt('Name for the space template', `${currentSpace.name} template`);
    if (!tplName) return;
    try {
      await rpc('docs', 'kb_space_template_from_space', { p_space: currentSpace.id, p_name: tplName, p_description: `Pages from ${currentSpace.name}` });
      toast.success('Space saved as a template', { detail: tplName });
      load();
    } catch (err: any) {
      toast.error('Template not saved', { detail: err.message });
    }
  };

  const remove = async (t: SpaceTemplate) => {
    if (!window.confirm(`Remove the space template “${t.name}”? Spaces made from it stay.`)) return;
    try {
      await rpc('docs', 'kb_space_template_delete', { p_template: t.id });
      load();
    } catch (err: any) {
      toast.error(err.message);
    }
  };

  return (
    <Drawer open={open} width={640} title="New space from a template" subtitle="Get a space with its starter pages in one step." onClose={onClose}>
      <div className="stack">
        <ErrorNotice message={error} onRetry={load} />
        {currentSpace && <div><button type="button" className="small" onClick={saveCurrent}><DocsIcon name="layers" size={15} /> Save “{currentSpace.name}” as a space template</button></div>}
        {!list ? <SkeletonText lines={4} /> : pick ? (
          <form className="stack" onSubmit={create}>
            <h3 style={{ margin: 0 }}>{pick.icon} {pick.name}</h3>
            <p className="muted" style={{ margin: 0 }}>Starter pages: {pick.outline.join(', ') || 'none'}</p>
            <label>Space name<input required maxLength={80} value={name} onChange={(e) => setName(e.target.value)} /></label>
            <div className={d.inlineActions}>
              <button type="submit" className="primary" disabled={busy}>Create space</button>
              <button type="button" onClick={() => setPick(null)}>Back</button>
            </div>
          </form>
        ) : (
          <div className={d.cardGrid}>
            {list.map((t) => (
              <div key={t.id} className={d.templateCard}>
                <button type="button" className={d.pageCard} onClick={() => { setPick(t); setName(t.name); }}>
                  <span className={d.pageCardIcon} aria-hidden="true">{t.icon || <DocsIcon name="folder" size={20} />}</span>
                  <strong>{t.name}</strong>
                  <span className="muted">{t.category} · {t.description || `${t.outline.length} pages`}</span>
                </button>
                {!t.built_in && <button type="button" className={`small ${d.templateRemove}`} aria-label={`Remove space template ${t.name}`} onClick={() => remove(t)}>Remove</button>}
              </div>
            ))}
          </div>
        )}
      </div>
    </Drawer>
  );
}
