import { FormEvent, useCallback, useEffect, useState } from 'react';
import AppShell, { useAccount } from '@/components/AppShell';
import ChatNav from '@/components/ChatNav';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { formatDate } from '@/lib/api';
import { rows, rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import { confirmDialog } from '@/components/ConfirmDialog';

// Help centre: articles customers can read at /help/<key>, grouped into topics. The chat bot and the contact form
// suggest these articles by matching words, so a good article answers questions before they become tickets.

type Article = { id: string; title: string; slug: string; body: string; status: 'draft' | 'published'; category_id: string | null;
  views: number; helpful_yes: number; helpful_no: number; updated_at: string };
type Category = { id: string; name: string; description: string | null; position: number };
type Settings = { help_enabled: boolean; help_title: string | null; help_intro: string | null; public_key: string };
type Draft = { id: string | null; title: string; body: string; status: 'draft' | 'published'; category_id: string };

export default function HelpCentreAdmin() {
  return <AppShell><HelpAdmin /></AppShell>;
}

function HelpAdmin() {
  const account = useAccount() as any;
  const manager = account?.role === 'owner' || account?.role === 'admin';
  const [articles, setArticles] = useState<Article[] | null>(null);
  const [categories, setCategories] = useState<Category[]>([]);
  const [settings, setSettings] = useState<Settings | null>(null);
  const [draft, setDraft] = useState<Draft | null>(null);
  const [newCat, setNewCat] = useState('');
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();

  const load = useCallback(async () => {
    try {
      const [a, c] = await Promise.all([
        rows<Article>('chat', 'help_articles', (q) => q.order('title')),
        rows<Category>('chat', 'help_categories', (q) => q.order('position'))
      ]);
      setArticles(a); setCategories(c);
      if (manager) setSettings(await rpc<Settings>('chat', 'save_help_settings', { p_data: {} }));
    } catch (e: any) { setError(e.message); }
  }, [manager]);
  useEffect(() => { load(); }, [load]);

  const saveArticle = (e: FormEvent) => {
    e.preventDefault();
    if (!draft) return;
    return run(async () => {
      try {
        await rpc('chat', 'save_help_article', { p_article: draft.id, p_data: { title: draft.title, body: draft.body, status: draft.status, category_id: draft.category_id || null } });
        toast.success(draft.status === 'published' ? 'Article published' : 'Draft saved');
        setDraft(null); await load();
      } catch (err: any) { setError(err.message); }
    });
  };
  const removeArticle = (a: Article) => run(async () => {
    if (!(await confirmDialog(`Delete “${a.title}”?`))) return;
    try { await rpc('chat', 'delete_help_article', { p_article: a.id }); toast.success('Article deleted'); await load(); } catch (err: any) { setError(err.message); }
  });
  const addCategory = (e: FormEvent) => {
    e.preventDefault();
    return run(async () => {
      try { await rpc('chat', 'save_help_category', { p_category: null, p_data: { name: newCat } }); setNewCat(''); await load(); } catch (err: any) { setError(err.message); }
    });
  };
  const removeCategory = (c: Category) => run(async () => {
    if (!(await confirmDialog(`Delete the topic “${c.name}”? Its articles stay, without a topic.`))) return;
    try { await rpc('chat', 'delete_help_category', { p_category: c.id }); await load(); } catch (err: any) { setError(err.message); }
  });
  const saveSettings = (e: FormEvent) => {
    e.preventDefault();
    if (!settings) return;
    return run(async () => {
      try {
        setSettings(await rpc<Settings>('chat', 'save_help_settings', { p_data: { help_enabled: settings.help_enabled, help_title: settings.help_title || 'Help centre', help_intro: settings.help_intro || '' } }));
        toast.success('Help centre saved');
      } catch (err: any) { setError(err.message); }
    });
  };

  const link = settings && typeof window !== 'undefined' ? `${window.location.origin}/help/${settings.public_key}` : '';
  const catName = Object.fromEntries(categories.map((c) => [c.id, c.name]));

  return (
    <div className="stack">
      <ChatNav />
      <div className="page-head">
        <div><h1>Help centre</h1><p className="muted">Articles your customers can read any time. The chat bot and the contact form suggest them, so many questions never become tickets.</p></div>
        {!draft && <button type="button" className="primary" onClick={() => setDraft({ id: null, title: '', body: '', status: 'published', category_id: '' })}>New article</button>}
      </div>
      <ErrorNotice message={error} />

      {settings && (
        <form className="card stack" onSubmit={saveSettings}>
          <label className="check"><input type="checkbox" checked={settings.help_enabled} onChange={(e) => setSettings({ ...settings, help_enabled: e.target.checked })} /> Public help centre is on</label>
          {settings.help_enabled && link && <p className="small" style={{ margin: 0 }}>Public address: <a href={link} target="_blank" rel="noreferrer">{link}</a></p>}
          <div style={{ display: 'grid', gap: 10, gridTemplateColumns: 'repeat(auto-fit, minmax(220px, 1fr))' }}>
            <label>Title<input value={settings.help_title || ''} maxLength={80} placeholder="Help centre" onChange={(e) => setSettings({ ...settings, help_title: e.target.value })} /></label>
            <label>Welcome line<input value={settings.help_intro || ''} maxLength={300} onChange={(e) => setSettings({ ...settings, help_intro: e.target.value })} /></label>
          </div>
          <div><button type="submit" className="small" disabled={busy}>Save</button></div>
        </form>
      )}

      {draft && (
        <form className="card stack" onSubmit={saveArticle}>
          <label>Title<input required maxLength={200} value={draft.title} onChange={(e) => setDraft({ ...draft, title: e.target.value })} /></label>
          <label>Topic
            <select value={draft.category_id} onChange={(e) => setDraft({ ...draft, category_id: e.target.value })}>
              <option value="">No topic</option>{categories.map((c) => <option key={c.id} value={c.id}>{c.name}</option>)}
            </select>
          </label>
          <label>Article<textarea required rows={14} maxLength={20000} value={draft.body} onChange={(e) => setDraft({ ...draft, body: e.target.value })} /></label>
          <p className="muted small" style={{ margin: 0 }}>Leave a blank line between paragraphs. Use the words your customers would search for.</p>
          <div className="row-actions">
            <button type="submit" className="primary" disabled={busy} onClick={() => setDraft({ ...draft, status: 'published' })}>Publish</button>
            <button type="submit" className="ghost" disabled={busy} onClick={() => setDraft({ ...draft, status: 'draft' })}>Save as draft</button>
            <button type="button" className="ghost" onClick={() => setDraft(null)}>Cancel</button>
          </div>
        </form>
      )}

      <div className="card table-wrap">
        {!articles ? <SkeletonTable rows={4} columns={5} /> : articles.length === 0
          ? <EmptyState compact title="No articles yet" line="Start with the three questions customers ask most." action={{ label: 'New article', onClick: () => setDraft({ id: null, title: '', body: '', status: 'published', category_id: '' }) }} />
          : (
            <table>
              <thead><tr><th>Article</th><th>Topic</th><th className="num">Views</th><th className="num">Helpful</th><th>Updated</th><th /></tr></thead>
              <tbody>{articles.map((a) => (
                <tr key={a.id}>
                  <td>{a.title}{a.status === 'draft' && <span className="badge pending" style={{ marginLeft: 6 }}>Draft</span>}</td>
                  <td className="small">{a.category_id ? catName[a.category_id] || '—' : '—'}</td>
                  <td className="num">{a.views}</td>
                  <td className="num small">{a.helpful_yes + a.helpful_no ? `${Math.round((100 * a.helpful_yes) / (a.helpful_yes + a.helpful_no))}% of ${a.helpful_yes + a.helpful_no}` : '—'}</td>
                  <td className="small">{formatDate(a.updated_at)}</td>
                  <td className="num" style={{ whiteSpace: 'nowrap' }}>
                    {settings?.help_enabled && a.status === 'published' && <a className="button ghost small" href={`/help/${settings.public_key}?a=${a.slug}`} target="_blank" rel="noreferrer">View</a>}
                    <button type="button" className="ghost small" onClick={() => setDraft({ id: a.id, title: a.title, body: a.body, status: a.status, category_id: a.category_id || '' })}>Edit</button>
                    <button type="button" className="ghost small" disabled={busy} onClick={() => removeArticle(a)}>Delete</button>
                  </td>
                </tr>
              ))}</tbody>
            </table>
          )}
      </div>

      {manager && (
        <div className="card stack">
          <h2 style={{ margin: 0 }}>Topics</h2>
          {categories.length > 0 && <ul className="small" style={{ margin: 0 }}>{categories.map((c) => <li key={c.id}>{c.name} <button type="button" className="link small" disabled={busy} onClick={() => removeCategory(c)}>Delete</button></li>)}</ul>}
          <form onSubmit={addCategory} style={{ display: 'flex', gap: 8 }}>
            <input aria-label="New topic" placeholder="New topic, e.g. Delivery" value={newCat} maxLength={80} onChange={(e) => setNewCat(e.target.value)} />
            <button type="submit" className="small" disabled={busy || !newCat.trim()}>Add topic</button>
          </form>
        </div>
      )}
    </div>
  );
}
