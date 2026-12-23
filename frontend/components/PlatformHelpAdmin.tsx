import { OwnerOnly } from '@/components/admin/RoleArea';
import { FormEvent, useCallback, useEffect, useState } from 'react';
import HelpMarkdown from '@/components/HelpMarkdown';
import PlatformHelpFeedback from '@/components/PlatformHelpFeedback';
import Skeleton from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { formatDate } from '@/lib/api';
import { AdminArticle, HelpSupport, helpApi } from '@/lib/help';
import useSubmit from '@/lib/useSubmit';
import a from '@/styles/access.module.css';
import s from '@/styles/help.module.css';
import { confirmDialog } from '@/components/ConfirmDialog';

// Platform admin: the help articles ErpJoy users see in the Help drawer (migration 892), and where "Contact support"
// points. Every save is written to the platform audit log.
type Settings = { support_url: string | null; support_label: string | null; chat_on: boolean; chat_company: string | null };
const BLANK: Partial<AdminArticle> = { title: '', slug: '', category: 'Getting started', page_path: '', body: '', sort: 100, published: true };

export default function PlatformHelpAdmin() {
  const [rows, setRows] = useState<AdminArticle[] | null>(null);
  const [settings, setSettings] = useState<Settings | null>(null);
  const [support, setSupport] = useState<HelpSupport>(null);
  const [edit, setEdit] = useState<Partial<AdminArticle> | null>(null);
  const [link, setLink] = useState({ url: '', label: '' });
  const [query, setQuery] = useState('');
  const { busy, run } = useSubmit();

  const load = useCallback(() => helpApi.adminList().then((d) => {
    setRows(d.articles || []);
    setSettings(d.settings);
    setSupport(d.support);
    setLink({ url: d.settings?.support_url || '', label: d.settings?.support_label || '' });
  }).catch((err) => toast.error(err.message)), []);
  useEffect(() => { load(); }, [load]);

  const save = (event: FormEvent) => {
    event.preventDefault();
    if (!edit) return;
    run(async () => {
      try {
        await helpApi.adminSave({ ...edit, page_path: edit.page_path?.trim() || null });
        toast.success(edit.id ? 'Article saved' : 'Article added');
        setEdit(null);
        await load();
      } catch (err: any) { toast.error(err.message); }
    });
  };
  const remove = async (row: Partial<AdminArticle>) => {
    if (!row.id || !(await confirmDialog(`Delete “${row.title}”? People will no longer see it in Help.`))) return;
    run(async () => {
      try { await helpApi.adminDelete(row.id!); toast.success('Article deleted'); setEdit(null); await load(); } catch (err: any) { toast.error(err.message); }
    });
  };
  const saveLink = (event: FormEvent) => {
    event.preventDefault();
    run(async () => {
      try { setSupport(await helpApi.adminSupport(link.url.trim(), link.label.trim())); toast.success('Support link saved'); await load(); } catch (err: any) { toast.error(err.message); }
    });
  };

  if (!rows) return <Skeleton width="100%" height={160} />;
  const categories = Array.from(new Set(rows.map((r) => r.category))).sort();
  const q = query.trim().toLowerCase();
  const shown = q ? rows.filter((r) => `${r.title} ${r.category} ${r.page_path || ''}`.toLowerCase().includes(q)) : rows;

  return (
    <div className="stack">
      {edit ? (
        <form className="card" onSubmit={save}>
          <div className={a.section}>
            <h2>{edit.id ? `Edit “${edit.title}”` : 'New help article'}</h2>
            <div className={s.fields}>
              <label>Title<input required minLength={3} maxLength={140} value={edit.title || ''} onChange={(e) => setEdit({ ...edit, title: e.target.value })} /></label>
              <label>Category
                <input required list="help-categories" maxLength={60} value={edit.category || ''} onChange={(e) => setEdit({ ...edit, category: e.target.value })} />
                <datalist id="help-categories">{categories.map((c) => <option key={c} value={c} />)}</datalist>
              </label>
              <label>Page it belongs to (optional)<input placeholder="/dashboard/accounting" value={edit.page_path || ''} onChange={(e) => setEdit({ ...edit, page_path: e.target.value })} /></label>
              <label>Address (leave blank to make one from the title)<input placeholder="send-your-first-invoice" value={edit.slug || ''} onChange={(e) => setEdit({ ...edit, slug: e.target.value })} /></label>
              <label>Order in its category<input type="number" value={edit.sort ?? 100} onChange={(e) => setEdit({ ...edit, sort: Number(e.target.value) })} /></label>
              <label className="checkbox"><input type="checkbox" checked={edit.published !== false} onChange={(e) => setEdit({ ...edit, published: e.target.checked })} /> Shown to users</label>
            </div>
            <p className="muted small" style={{ margin: 0 }}>
              An article with a page shows first in Help on that page and every page under it. Write in markdown: ## heading, - list, 1. steps, **bold**, [link](/dashboard/team).
            </p>
            <div className={s.editor}>
              <label>Article<textarea required value={edit.body || ''} onChange={(e) => setEdit({ ...edit, body: e.target.value })} /></label>
              <div>
                <span className="muted small">Preview</span>
                <div className={s.preview}><HelpMarkdown source={edit.body || ''} /></div>
              </div>
            </div>
            <div style={{ display: 'flex', gap: 8, flexWrap: 'wrap' }}>
              <button className="primary" disabled={busy}>Save</button>
              <button type="button" className="ghost" onClick={() => setEdit(null)}>Cancel</button>
              {edit.id && <button type="button" className="ghost danger" disabled={busy} onClick={() => remove(edit)} style={{ marginLeft: 'auto' }}>Delete</button>}
            </div>
          </div>
        </form>
      ) : (
        <div className="card">
          <div className={a.row}>
            <label>Search articles<input type="search" value={query} onChange={(e) => setQuery(e.target.value)} /></label>
            <span className="muted">{rows.length} articles</span>
            <button className="primary" onClick={() => setEdit({ ...BLANK })}>New article</button>
          </div>
          <div className="table-wrap">
            <table>
              <thead><tr><th>Article</th><th>Category</th><th>Page</th><th>Shown</th><th>Updated</th><th /></tr></thead>
              <tbody>
                {shown.length === 0 && <tr><td colSpan={6} className="muted">No articles match.</td></tr>}
                {shown.map((r) => (
                  <tr key={r.id}>
                    <td><strong>{r.title}</strong><div className="muted small">{r.slug}</div></td>
                    <td>{r.category}</td>
                    <td className="muted">{r.page_path || 'any page'}</td>
                    <td><span className={`badge ${r.published ? 'approved' : 'pending'}`}>{r.published ? 'shown' : 'hidden'}</span></td>
                    <td>{formatDate(r.updated_at)}</td>
                    <td><button className="small ghost" onClick={() => setEdit({ ...r })}>Edit</button></td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
        </div>
      )}

      {!edit && <PlatformHelpFeedback onWrite={(title) => setEdit({ ...BLANK, title: title.charAt(0).toUpperCase() + title.slice(1) })} />}

      <OwnerOnly><form className="card" onSubmit={saveLink}>
        <div className={a.section}>
          <h2>Contact support link</h2>
          <p className="muted" style={{ margin: 0 }}>
            {support ? <>The Help drawer sends people to <strong>{support.url}</strong> ({support.label}).</> : <>No support link is live, so the Help drawer points people to the Assistant and the status page.</>}
            {' '}With no link set here, it uses the live chat of {settings?.chat_company || 'the ErpJoy company'} when that chat is switched on
            ({settings?.chat_on ? 'it is on' : 'it is off: switch it on in that company under Chat, Settings'}).
          </p>
          <div className={a.row}>
            <label>Link (starts with /, https:// or mailto:)<input value={link.url} onChange={(e) => setLink({ ...link, url: e.target.value })} placeholder="Leave blank to use the live chat" /></label>
            <label>Button label<input maxLength={60} value={link.label} onChange={(e) => setLink({ ...link, label: e.target.value })} placeholder="Contact support" /></label>
            <button className="primary" disabled={busy}>Save link</button>
          </div>
        </div>
      </form></OwnerOnly>
    </div>
  );
}
