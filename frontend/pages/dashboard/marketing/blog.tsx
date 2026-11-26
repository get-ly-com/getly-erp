import { useRouter } from 'next/router';
import { FormEvent, useCallback, useEffect, useRef, useState } from 'react';
import { PageHead } from '@/components/AccountingKit';
import AppShell from '@/components/AppShell';
import DocsEditor, { EditorHandle } from '@/components/DocsEditor';
import Drawer from '@/components/Drawer';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import Icon from '@/components/Icon';
import MarketingNav from '@/components/MarketingNav';
import Modal from '@/components/Modal';
import { SkeletonStats, SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import Segmented from '@/components/ui/Segmented';
import Stat from '@/components/ui/Stat';
import { safeHtml } from '@/lib/blogHtml';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import m from '@/styles/marketing.module.css';
import { confirmDialog } from '@/components/ConfirmDialog';

// Blog: posts for search engines and for sharing. Write with the same editor as the knowledge base,
// add a cover image, author, category, tags and the search title and description, then save a draft,
// schedule it or publish it. Live posts show at /blog/<address> with share tags, an RSS feed and a
// sitemap. All reads and writes go through marketing.blog_* (migration 880).

export default function BlogPage() {
  return <AppShell><BlogApp /></AppShell>;
}

type Status = 'draft' | 'scheduled' | 'published';
type Post = {
  id: string; title: string; slug: string; excerpt: string | null; cover_url: string | null; cover_alt: string | null;
  author_id: string | null; author: string | null; category: string | null; tags: string[]; seo_title: string | null;
  seo_description: string | null; status: Status; publish_at: string | null; published_at: string | null; live: boolean;
  date: string; updated_at: string; created_at: string; words: number;
};
type Full = Post & { body_html: string; created_by_name: string | null; updated_by_name: string | null; can_edit: boolean; can_manage: boolean };
type Settings = { slug: string; title: string | null; intro: string | null; is_on: boolean };
type Overview = {
  posts: Post[]; stats: { live: number; scheduled: number; drafts: number; last_30: number };
  settings: Settings | null; suggested_slug: string; categories: string[]; tags: string[];
  people: { id: string; name: string; is_me: boolean }[]; url: string; can_edit: boolean; can_manage: boolean;
};

type View = 'all' | 'live' | 'scheduled' | 'draft';
const VIEWS: { value: View; label: string }[] = [
  { value: 'all', label: 'All' }, { value: 'live', label: 'Live' }, { value: 'scheduled', label: 'Scheduled' }, { value: 'draft', label: 'Drafts' }
];
const inView = (p: Post, v: View) => v === 'all' || (v === 'live' ? p.live : v === 'scheduled' ? p.status === 'scheduled' && !p.live : p.status === 'draft');
const statusOf = (p: Post) => (p.live ? { label: 'Live', badge: 'active' } : p.status === 'scheduled' ? { label: 'Scheduled', badge: 'pending' } : { label: 'Draft', badge: 'draft' });
const when = (v?: string | null) => (v ? new Date(v).toLocaleString(undefined, { day: 'numeric', month: 'short', year: 'numeric', hour: 'numeric', minute: '2-digit' }) : '-');
const pad = (n: number) => String(n).padStart(2, '0');
const toLocal = (v?: string | null) => {
  const d = v ? new Date(v) : new Date(Date.now() + 24 * 3600 * 1000);
  if (!v) d.setHours(9, 0, 0, 0);
  return `${d.getFullYear()}-${pad(d.getMonth() + 1)}-${pad(d.getDate())}T${pad(d.getHours())}:${pad(d.getMinutes())}`;
};
const slugify = (t: string) => t.toLowerCase().replace(/[^a-z0-9]+/g, '-').replace(/^-+|-+$/g, '').slice(0, 120);

function BlogApp() {
  const router = useRouter();
  const [data, setData] = useState<Overview | null>(null);
  const [error, setError] = useState('');
  const [q, setQ] = useState('');
  const [view, setView] = useState<View>('all');
  const [settingsOpen, setSettingsOpen] = useState(false);
  const openId = typeof router.query.id === 'string' ? router.query.id : '';

  const load = useCallback(async () => {
    try { setData(await rpc<Overview>('marketing', 'blog_overview')); setError(''); } catch (err: any) { setError(err.message); }
  }, []);
  useEffect(() => { load(); }, [load]);
  const open = (id: string | null) => router.replace({ pathname: router.pathname, query: id ? { id } : {} }, undefined, { shallow: true, scroll: false });

  const blogUrl = data?.settings ? `${data.url}${data.settings.slug}` : '';
  const head = (
    <PageHead title="Blog" line="Write posts that people find on search engines and share. Save a draft, schedule it or publish it now.">
      {data?.settings && <a className="button ghost" href={blogUrl} target="_blank" rel="noopener noreferrer"><Icon name="external" size={14} /> View blog</a>}
      {data?.can_manage && <button className="ghost" onClick={() => setSettingsOpen(true)}><Icon name="settings" size={14} /> Blog settings</button>}
      {data?.can_edit && <button className="primary" onClick={() => open('new')}>New post</button>}
    </PageHead>
  );

  if (error) return <div className="stack"><MarketingNav />{head}<ErrorNotice title="The blog didn’t load" message={error} onRetry={load} /></div>;
  if (!data) return <div className="stack" aria-busy="true"><MarketingNav />{head}<SkeletonStats count={3} /><SkeletonTable rows={4} columns={4} /></div>;

  const term = q.trim().toLowerCase();
  const matches = data.posts.filter((p) => !term || `${p.title} ${p.category || ''} ${p.tags.join(' ')} ${p.author || ''}`.toLowerCase().includes(term));
  const shown = matches.filter((p) => inView(p, view));
  const s = data.stats;

  return (
    <div className="stack">
      <MarketingNav />
      {head}
      {data.settings && !data.settings.is_on && (
        <div className="card" role="status"><strong>Your blog is switched off.</strong> <span className="muted">Nobody can read it until you switch it on in Blog settings.</span></div>
      )}
      {data.posts.length === 0 ? (
        <div className="card"><EmptyState icon="docs" title="No posts yet"
          line={<>Write about what you do, answer questions customers ask, share news. Your blog will be at <strong>{data.url}{data.suggested_slug}</strong> and you can change the address.</>}
          action={data.can_edit ? { label: 'Write your first post', onClick: () => open('new') } : undefined} /></div>
      ) : (
        <>
          <div className="stats">
            <Stat label="Live posts" value={s.live.toLocaleString()} note={`${s.last_30.toLocaleString()} in the last 30 days`} />
            <Stat label="Scheduled" value={s.scheduled.toLocaleString()} note={s.scheduled ? 'Go live on their own' : 'Nothing waiting'} />
            <Stat label="Drafts" value={s.drafts.toLocaleString()} note="Only your team can see these" />
          </div>
          <div className={m.toolbar}>
            <input type="search" value={q} onChange={(e) => setQ(e.target.value)} placeholder="Search by title, category, tag or author" aria-label="Search posts" />
            <Segmented label="Filter posts" value={view} onChange={setView}
              options={VIEWS.map((v) => ({ value: v.value, label: `${v.label} ${matches.filter((p) => inView(p, v.value)).length}` }))} />
          </div>
          <p className="sr-only" role="status" aria-live="polite">{shown.length} {shown.length === 1 ? 'post' : 'posts'} shown</p>
          {shown.length === 0 ? (
            <div className="card"><EmptyState compact icon="docs" title="No posts match" line="Nothing fits this search and filter." action={{ label: 'Clear filters', onClick: () => { setQ(''); setView('all'); } }} /></div>
          ) : (
            <div className="card table-wrap">
              <table>
                <caption className="sr-only">Blog posts</caption>
                <thead><tr><th scope="col">Post</th><th scope="col">Status</th><th scope="col" className={m.hideSm}>Category</th><th scope="col" className={m.hideSm}>Date</th><th scope="col"><span className="sr-only">Actions</span></th></tr></thead>
                <tbody>
                  {shown.map((p) => {
                    const st = statusOf(p);
                    return (
                      <tr key={p.id}>
                        <td className="wrap"><button type="button" className="link" onClick={() => open(p.id)}><strong>{p.title}</strong></button>
                          <div className="muted small">{p.author || 'No author'} · {p.words.toLocaleString()} words{p.tags.length ? ` · ${p.tags.map((t) => `#${t}`).join(' ')}` : ''}</div></td>
                        <td><span className={`badge ${st.badge}`}>{st.label}</span></td>
                        <td className={m.hideSm}>{p.category || <span className="muted">-</span>}</td>
                        <td className={`${m.hideSm} small`}>{p.status === 'draft' ? `Edited ${when(p.updated_at)}` : when(p.date)}</td>
                        <td className="row-actions">
                          {p.live && data.settings && <a className="button small ghost" href={`${blogUrl}/${p.slug}`} target="_blank" rel="noopener noreferrer" aria-label={`View ${p.title}`}>View</a>}
                          <button className="small" onClick={() => open(p.id)} aria-label={`Open ${p.title}`}>{data.can_edit ? 'Edit' : 'Open'}</button>
                        </td>
                      </tr>
                    );
                  })}
                </tbody>
              </table>
            </div>
          )}
        </>
      )}
      {data.settings && (
        <p className={m.hint}>Blog address {blogUrl}. Search engines can read the feed at {blogUrl}/rss.xml and the sitemap at {blogUrl}/sitemap.xml. Drafts and posts scheduled for later are never shown.</p>
      )}

      {openId && <PostEditor id={openId === 'new' ? null : openId} data={data} blogUrl={blogUrl} onClose={() => open(null)}
        onSaved={(id) => { load(); if (id) open(id); }} onDeleted={() => { load(); open(null); }} />}
      {settingsOpen && <SettingsForm initial={data.settings} suggested={data.suggested_slug} base={data.url} onClose={() => setSettingsOpen(false)} onSaved={() => { setSettingsOpen(false); load(); }} />}
    </div>
  );
}

// ------------------------------------------------------------------ write and publish a post
function PostEditor({ id, data, blogUrl, onClose, onSaved, onDeleted }: {
  id: string | null; data: Overview; blogUrl: string; onClose: () => void; onSaved: (id: string | null) => void; onDeleted: () => void;
}) {
  const [post, setPost] = useState<Full | null>(null);
  const [loadErr, setLoadErr] = useState('');
  const [f, setF] = useState({ title: '', slug: '', excerpt: '', cover_url: '', cover_alt: '', author_id: '', category: '', tags: '', seo_title: '', seo_description: '' });
  const [slugTouched, setSlugTouched] = useState(false);
  const [mode, setMode] = useState<'now' | 'later'>('now');
  const [at, setAt] = useState(toLocal(null));
  const [err, setErr] = useState('');
  const editor = useRef<EditorHandle>(null);
  const { busy, run } = useSubmit();
  const me = data.people.find((p) => p.is_me)?.id || '';

  useEffect(() => {
    if (!id) {
      setPost(null);
      setF((x) => ({ ...x, author_id: me }));
      return;
    }
    rpc<Full>('marketing', 'blog_post', { p_id: id }).then((p) => {
      setPost(p);
      setF({ title: p.title, slug: p.slug, excerpt: p.excerpt || '', cover_url: p.cover_url || '', cover_alt: p.cover_alt || '', author_id: p.author_id || '',
        category: p.category || '', tags: p.tags.join(', '), seo_title: p.seo_title || '', seo_description: p.seo_description || '' });
      setSlugTouched(true);
      if (p.status === 'scheduled' && p.publish_at) { setMode('later'); setAt(toLocal(p.publish_at)); }
    }, (ex) => setLoadErr(ex.message));
  }, [id, me]);

  const canEdit = id ? !!post?.can_edit : data.can_edit;
  const set = (k: keyof typeof f, v: string) => setF((x) => ({ ...x, [k]: v, ...(k === 'title' && !slugTouched ? { slug: slugify(v) } : {}) }));

  const save = (status: Status) => run(async () => {
    setErr('');
    let publishAt: string | null = null;
    if (status === 'scheduled') {
      const d = new Date(at);
      if (Number.isNaN(d.getTime())) { setErr('Choose when to publish it'); return; }
      publishAt = d.toISOString();
    }
    try {
      const saved = await rpc<Post>('marketing', 'blog_save', {
        p_id: id, p_data: {
          ...f, slug: slugTouched ? f.slug : '', body_html: editor.current?.html() || '', status, publish_at: publishAt,
          tags: f.tags.split(',').map((t) => t.trim()).filter(Boolean)
        }
      });
      toast.success(status === 'published' ? (post?.live ? 'Post updated' : 'Post is live') : status === 'scheduled' ? `Scheduled for ${when(publishAt)}` : 'Draft saved');
      onSaved(saved.id);
      if (id) {
        const fresh = await rpc<Full>('marketing', 'blog_post', { p_id: saved.id });
        setPost(fresh);
        setF((x) => ({ ...x, slug: fresh.slug }));
      }
    } catch (ex: any) { setErr(ex.message); }
  });

  const unpublish = () => run(async () => {
    if (!post || !(await confirmDialog('Take this post off your blog? It goes back to a draft. You can publish it again later.'))) return;
    try { await rpc('marketing', 'blog_set_status', { p_id: post.id, p_status: 'draft' }); toast.success('Moved back to draft'); onSaved(post.id); setPost({ ...post, status: 'draft', live: false }); }
    catch (ex: any) { toast.error('That didn’t work', { detail: ex.message }); }
  });

  const remove = () => run(async () => {
    if (!post || !(await confirmDialog(`Delete “${post.title}”? This can’t be undone.`))) return;
    try { await rpc('marketing', 'blog_delete', { p_id: post.id }); toast.success('Post deleted'); onDeleted(); }
    catch (ex: any) { toast.error('Couldn’t delete', { detail: ex.message }); }
  });

  const submit = (e: FormEvent) => { e.preventDefault(); save(mode === 'later' ? 'scheduled' : 'published'); };

  if (loadErr) return <Drawer open title="Post" onClose={onClose}><ErrorNotice title="The post didn’t load" message={loadErr} /></Drawer>;
  if (id && !post) return <Drawer open title="Post" onClose={onClose}><SkeletonTable rows={6} columns={1} /></Drawer>;

  const seoTitle = f.seo_title || f.title || 'Your post title';
  const seoDesc = f.seo_description || f.excerpt || 'Add a search description so people know what the post is about.';
  const live = !!post?.live;
  const st = post ? statusOf(post) : null;

  return (
    <Drawer open width={820} onClose={onClose} title={id ? (canEdit ? 'Edit post' : post?.title) : 'New post'}
      subtitle={post ? <>{st && <span className={`badge ${st.badge}`}>{st.label}</span>} {post.status === 'scheduled' && !live ? `Goes live ${when(post.publish_at)}` : live ? `Published ${when(post.date)}` : `Last saved ${when(post.updated_at)}`}</> : 'Drafts are only seen by your team.'}
      footer={canEdit ? (
        <div className={m.row} style={{ width: '100%', justifyContent: 'space-between' }}>
          <div className={m.row}>
            {post && (data.can_manage || (post.status === 'draft' && !post.published_at)) && <button type="button" className="ghost danger" onClick={remove} disabled={busy}>Delete</button>}
            {live && <button type="button" className="ghost" onClick={unpublish} disabled={busy}>Unpublish</button>}
          </div>
          <div className={m.row}>
            <button type="button" className="ghost" onClick={() => save('draft')} disabled={busy}>{live ? 'Save as draft' : 'Save draft'}</button>
            <button className="primary" form="blog-form" disabled={busy}>{busy ? 'Saving…' : mode === 'later' ? 'Schedule' : live ? 'Update live post' : 'Publish now'}</button>
          </div>
        </div>
      ) : <button type="button" onClick={onClose}>Close</button>}>
      <form id="blog-form" onSubmit={submit} className="stack">
        <fieldset disabled={!canEdit} className={m.fields}>
          <label>Title<input required maxLength={200} value={f.title} onChange={(e) => set('title', e.target.value)} placeholder="For example, How to choose the right boiler" /></label>
          <label>Web address
            <input maxLength={120} value={f.slug} onChange={(e) => { setSlugTouched(true); setF({ ...f, slug: e.target.value.toLowerCase().replace(/[^a-z0-9-]/g, '-') }); }} placeholder="made from the title" />
            <span className={m.hint}>{blogUrl || `${data.url}${data.suggested_slug}`}/{f.slug || slugify(f.title) || '…'}</span>
          </label>
          <label>Summary<textarea rows={2} maxLength={400} value={f.excerpt} onChange={(e) => set('excerpt', e.target.value)} placeholder="One or two sentences shown on the blog page and in the feed" /></label>
          <div>
            <span className="small" id="body-label">Post</span>
            {canEdit
              ? <DocsEditor ref={editor} initial={post?.body_html || ''} label="Post text" />
              : <div className="card" dangerouslySetInnerHTML={{ __html: safeHtml(post?.body_html || '') }} />}
          </div>
          <div className="form-grid">
            <label>Cover image link<input type="url" maxLength={1000} value={f.cover_url} onChange={(e) => set('cover_url', e.target.value)} placeholder="https://" /></label>
            <label>Describe the image<input maxLength={200} value={f.cover_alt} onChange={(e) => set('cover_alt', e.target.value)} placeholder="For people using screen readers" disabled={!f.cover_url} /></label>
          </div>
          {/^https:\/\//i.test(f.cover_url) && <img src={f.cover_url} alt={f.cover_alt || 'Cover preview'} style={{ width: '100%', maxHeight: 220, objectFit: 'cover', borderRadius: 12, border: '1px solid var(--border)' }} />}
          <div className="form-grid">
            <label>Author<select value={f.author_id} onChange={(e) => set('author_id', e.target.value)}>
              <option value="">No author shown</option>
              {data.people.map((p) => <option key={p.id} value={p.id}>{p.name}</option>)}
            </select></label>
            <label>Category<input maxLength={60} list="blog-categories" value={f.category} onChange={(e) => set('category', e.target.value)} placeholder="For example, Guides" />
              <datalist id="blog-categories">{data.categories.map((c) => <option key={c} value={c} />)}</datalist></label>
          </div>
          <label>Tags<input value={f.tags} onChange={(e) => set('tags', e.target.value)} placeholder="Separate with commas, up to 10" />
            {data.tags.length > 0 && <span className={m.hint}>Used before: {data.tags.slice(0, 15).join(', ')}</span>}</label>

          <fieldset className="stack" style={{ border: '1px solid var(--border)', borderRadius: 12, padding: 12, gap: 10 }}>
            <legend className="small">How it shows on search engines</legend>
            <label>Search title<input maxLength={70} value={f.seo_title} onChange={(e) => set('seo_title', e.target.value)} placeholder={f.title || 'Uses the post title'} />
              <span className={m.hint}>{(f.seo_title || f.title).length} of 70 characters. About 60 shows in full.</span></label>
            <label>Search description<textarea rows={2} maxLength={170} value={f.seo_description} onChange={(e) => set('seo_description', e.target.value)} placeholder={f.excerpt || 'Uses the summary'} />
              <span className={m.hint}>{(f.seo_description || f.excerpt).length} of 170 characters. Aim for 120 to 160.</span></label>
            <div aria-label="Search result preview" style={{ padding: 12, borderRadius: 10, background: 'var(--surface-2)' }}>
              <div className="small muted" style={{ overflowWrap: 'anywhere' }}>{blogUrl || `${data.url}${data.suggested_slug}`}/{f.slug || slugify(f.title)}</div>
              <div style={{ color: 'var(--link)', fontSize: 18, lineHeight: 1.3, margin: '2px 0' }}>{seoTitle.length > 60 ? `${seoTitle.slice(0, 60)}…` : seoTitle}</div>
              <div className="small" style={{ color: 'var(--text-2)' }}>{seoDesc.length > 160 ? `${seoDesc.slice(0, 160)}…` : seoDesc}</div>
            </div>
          </fieldset>

          <div>
            <span className="small">When it goes live</span>
            <Segmented label="When to publish" value={mode} onChange={setMode}
              options={[{ value: 'now', label: live ? 'Live now' : 'Publish now' }, { value: 'later', label: 'Schedule' }]} />
          </div>
          {mode === 'later' && (
            <label>Publish on<input type="datetime-local" required value={at} min={toLocal(new Date(Date.now() + 60000).toISOString())} onChange={(e) => setAt(e.target.value)} />
              <span className={m.hint}>Your local time. It goes live on its own within a few minutes of this time.</span></label>
          )}
        </fieldset>
        {post && <p className={m.hint}>Created by {post.created_by_name || 'someone on your team'}{post.updated_by_name ? `, last edited by ${post.updated_by_name}` : ''}.</p>}
        {err && <p className="error" role="alert">{err}</p>}
      </form>
    </Drawer>
  );
}

// ------------------------------------------------------------------ the blog's address and intro
function SettingsForm({ initial, suggested, base, onClose, onSaved }: {
  initial: Settings | null; suggested: string; base: string; onClose: () => void; onSaved: () => void;
}) {
  const [f, setF] = useState({ slug: initial?.slug || suggested, title: initial?.title || '', intro: initial?.intro || '', is_on: initial ? initial.is_on : true });
  const [err, setErr] = useState('');
  const { busy, run } = useSubmit();
  const save = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      setErr('');
      try { await rpc('marketing', 'blog_save_settings', { p_data: f }); toast.success('Blog settings saved'); onSaved(); }
      catch (ex: any) { setErr(ex.message); }
    });
  };
  return (
    <Modal title="Blog settings" onClose={onClose}>
      <form onSubmit={save} className="stack">
        <label>Blog address<input required minLength={3} maxLength={40} value={f.slug} onChange={(e) => setF({ ...f, slug: e.target.value.toLowerCase().replace(/[^a-z0-9-]/g, '-') })} />
          <span className={m.hint}>{base}{f.slug}. Changing it breaks links people already shared.</span></label>
        <label>Blog title<input maxLength={120} value={f.title} onChange={(e) => setF({ ...f, title: e.target.value })} placeholder="Uses your company name and “blog”" /></label>
        <label>Introduction<textarea rows={3} maxLength={500} value={f.intro} onChange={(e) => setF({ ...f, intro: e.target.value })} placeholder="A line or two at the top of the blog page and in search results" /></label>
        <label className={m.check}><input type="checkbox" checked={f.is_on} onChange={(e) => setF({ ...f, is_on: e.target.checked })} /> The blog is on (anyone can read live posts)</label>
        {err && <p className="error" role="alert">{err}</p>}
        <div className={m.row} style={{ justifyContent: 'flex-end' }}>
          <button type="button" className="ghost" onClick={onClose}>Cancel</button>
          <button className="primary" disabled={busy}>{busy ? 'Saving…' : 'Save'}</button>
        </div>
      </form>
    </Modal>
  );
}
