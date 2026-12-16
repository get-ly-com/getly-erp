import { FormEvent, useCallback, useEffect, useState } from 'react';
import AppShell from '@/components/AppShell';
import PortalNav from '@/components/PortalNav';
import ErrorNotice from '@/components/ErrorNotice';
import EmptyState from '@/components/EmptyState';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import useSubmit from '@/lib/useSubmit';
import { formatDate } from '@/lib/api';
import { rpc } from '@/lib/db';

// Self-service help articles for the customer portal (migration 8280). Articles with 5+ votes and under half
// "helpful" are flagged so they get rewritten.

type Article = { id: string; title: string; body: string; topic: string; published: boolean; views: number;
  helpful: number; not_helpful: number; helpful_pct: number | null; needs_work: boolean; updated_at: string };
type Draft = { id: string | null; title: string; body: string; topic: string; published: boolean };

const BLANK: Draft = { id: null, title: '', body: '', topic: 'General', published: false };

export default function PortalHelp() {
  return <AppShell><Help /></AppShell>;
}

function Help() {
  const [list, setList] = useState<Article[] | null>(null);
  const [error, setError] = useState('');
  const [search, setSearch] = useState('');
  const [draft, setDraft] = useState<Draft | null>(null);
  const { busy, run } = useSubmit();

  const load = useCallback(async () => {
    try { setList(await rpc<Article[]>('crm', 'cp_articles_list', { p_search: search || null })); setError(''); }
    catch (err: any) { setError(err.message); }
  }, [search]);
  useEffect(() => { load(); }, [load]);

  const save = (e: FormEvent) => {
    e.preventDefault();
    if (!draft) return;
    if (draft.title.trim().length < 3) { toast.error('Give the article a title of at least 3 letters'); return; }
    run(async () => {
      try {
        await rpc('crm', 'cp_article_save', { p_id: draft.id, p_title: draft.title, p_body: draft.body,
          p_topic: draft.topic, p_published: draft.published });
        toast.success(draft.published ? 'Article saved and showing to customers' : 'Draft saved');
        setDraft(null); load();
      } catch (err: any) { toast.error('Couldn’t save the article', { detail: err.message }); }
    });
  };

  const remove = (a: Article) => {
    if (!window.confirm(`Delete "${a.title}"? This cannot be undone.`)) return;
    run(async () => {
      try { await rpc('crm', 'cp_article_delete', { p_id: a.id }); toast.success('Article deleted'); load(); }
      catch (err: any) { toast.error('Couldn’t delete the article', { detail: err.message }); }
    });
  };

  const head = (
    <div className="page-head">
      <div>
        <h1>Help articles</h1>
        <p className="muted">Answers customers can find for themselves in the portal, so they don’t need to call or email.</p>
      </div>
      <button className="btn primary" onClick={() => setDraft({ ...BLANK })}>New article</button>
    </div>
  );

  return (
    <div className="stack">
      <PortalNav />
      {head}
      {draft && (
        <form className="card stack" onSubmit={save}>
          <h2>{draft.id ? 'Edit article' : 'New article'}</h2>
          <label>Title<input value={draft.title} maxLength={200} onChange={(e) => setDraft({ ...draft, title: e.target.value })} /></label>
          <label>Topic<input value={draft.topic} maxLength={60} onChange={(e) => setDraft({ ...draft, topic: e.target.value })} /></label>
          <label>Answer<textarea rows={8} value={draft.body} maxLength={20000} onChange={(e) => setDraft({ ...draft, body: e.target.value })} /></label>
          <label className="row" style={{ gap: 8 }}>
            <input type="checkbox" checked={draft.published} onChange={(e) => setDraft({ ...draft, published: e.target.checked })} />
            Show to customers
          </label>
          <div className="row" style={{ gap: 8 }}>
            <button className="btn primary" disabled={busy}>Save</button>
            <button type="button" className="btn" onClick={() => setDraft(null)}>Cancel</button>
          </div>
        </form>
      )}
      <label>Search<input type="search" value={search} placeholder="Title or words in the answer" onChange={(e) => setSearch(e.target.value)} /></label>
      {error ? <ErrorNotice title="Help articles didn’t load" message={error} onRetry={load} />
        : !list ? <SkeletonTable rows={5} columns={5} />
        : list.length === 0 ? <EmptyState icon="menu_book" title={search ? 'No articles match' : 'No help articles yet'}
            line="Start with the questions customers ask most: delivery times, returns, how to pay."
            action={{ label: 'New article', onClick: () => setDraft({ ...BLANK }) }} />
        : (
          <table className="table">
            <thead><tr><th>Title</th><th>Topic</th><th>Showing</th><th>Views</th><th>Found it helpful</th><th>Updated</th><th /></tr></thead>
            <tbody>
              {list.map((a) => (
                <tr key={a.id}>
                  <td>{a.title}{a.needs_work && <div className="text-danger small">Needs work: most readers said it didn’t help</div>}</td>
                  <td>{a.topic}</td>
                  <td>{a.published ? 'Yes' : 'Draft'}</td>
                  <td>{a.views}</td>
                  <td>{a.helpful_pct === null ? '—' : `${a.helpful_pct}% of ${a.helpful + a.not_helpful}`}</td>
                  <td>{formatDate(a.updated_at)}</td>
                  <td className="row" style={{ gap: 6 }}>
                    <button className="btn small" onClick={() => setDraft({ id: a.id, title: a.title, body: a.body, topic: a.topic, published: a.published })}>Edit</button>
                    <button className="btn small" disabled={busy} onClick={() => remove(a)}>Delete</button>
                  </td>
                </tr>
              ))}
            </tbody>
          </table>
        )}
    </div>
  );
}
