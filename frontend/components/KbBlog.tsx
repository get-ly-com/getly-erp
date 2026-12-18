import { FormEvent, ReactNode, useEffect, useMemo, useRef, useState } from 'react';
import DocsEditor, { EditorHandle } from '@/components/DocsEditor';
import { DocsIcon, ago, cleanHtml } from '@/components/DocsUi';
import Drawer from '@/components/Drawer';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import Icon from '@/components/Icon';
import { CommentsDrawer } from '@/components/KbCollab';
import { SkeletonText } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { formatDate } from '@/lib/api';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import d from '@/styles/docs.module.css';

// kb-blog (8481): dated announcements per space. Posts are kb_pages rows with kind 'blog',
// so comments reuse the page comments. Publish now or at a set time; watchers of the space hear about it.

export type Post = {
  id: string; space_id: string; title: string; icon: string; cover: string | null;
  publish_at: string; published_at: string | null; status: 'scheduled' | 'published';
  author_id: string | null; author: string | null; mine: boolean;
  likes: number; liked: boolean; comments: number; excerpt: string; body_html?: string | null;
};
type BlogList = { posts: Post[]; watching: boolean; can_post: boolean };

const postDate = (p: Post) => p.published_at || p.publish_at;
const monthOf = (iso: string) => new Date(iso).toLocaleDateString(undefined, { month: 'long', year: 'numeric' });
const localInput = (iso?: string | null) => {
  const t = iso ? new Date(iso) : new Date(Date.now() + 3600000);
  return new Date(t.getTime() - t.getTimezoneOffset() * 60000).toISOString().slice(0, 16);
};

function useBlog(spaceId: string, refresh: unknown) {
  const [data, setData] = useState<BlogList | null>(null);
  const [error, setError] = useState('');
  const load = () => rpc<BlogList>('docs', 'kb_blog_list', { p_space: spaceId, p_limit: 200 })
    .then((r) => { setData(r); setError(''); })
    .catch((err) => { setError(err.message); setData({ posts: [], watching: false, can_post: false }); });
  useEffect(() => { setData(null); load(); }, [spaceId, refresh]);
  return { data, error, load };
}

// ---------- Space home card: latest posts ----------

export function SpaceBlog({ spaceId, spaceName }: { spaceId: string; spaceName: string }) {
  const [open, setOpen] = useState<'list' | 'write' | null>(null);
  const [tick, setTick] = useState(0);
  const { data, load } = useBlog(spaceId, tick);

  const watch = async () => {
    if (!data) return;
    try {
      await rpc('docs', 'kb_space_watch', { p_space: spaceId, p_on: !data.watching });
      toast.success(data.watching ? 'You stopped watching this space' : 'You will hear about new posts in this space');
      load();
    } catch (err: any) {
      toast.error(err.message);
    }
  };

  if (!data) return null;
  const latest = data.posts.filter((p) => p.status === 'published').slice(0, 3);
  return (
    <section className="card stack" aria-labelledby="kb-space-blog">
      <div className={d.articleHead}>
        <h2 id="kb-space-blog" style={{ margin: 0 }}>Blog</h2>
        <div className={d.inlineActions}>
          <button type="button" onClick={watch} aria-pressed={data.watching}>
            <Icon name="bell" size={15} /> {data.watching ? 'Watching' : 'Watch space'}
          </button>
          <button type="button" onClick={() => setOpen('list')}>All posts{data.posts.length ? ` (${data.posts.length})` : ''}</button>
          {data.can_post && <button type="button" className="primary" onClick={() => setOpen('write')}><Icon name="plus" size={15} /> Write a post</button>}
        </div>
      </div>
      {latest.length === 0 ? (
        <p className="muted" style={{ margin: 0 }}>No posts yet. Posts are dated news for {spaceName}: launches, changes, wins.</p>
      ) : (
        <ul className={d.versionList}>
          {latest.map((p) => (
            <li key={p.id}>
              <span aria-hidden="true">{p.icon || <DocsIcon name="file" size={16} />}</span>
              <button type="button" className={d.nameStack} style={{ textAlign: 'left', background: 'none', border: 0, padding: 0, cursor: 'pointer' }}
                onClick={() => setOpen('list')}>
                <strong>{p.title}</strong>
                <span className="muted">{p.excerpt}</span>
              </button>
              <span className="muted">{p.author || 'Someone'} · {ago(postDate(p))}</span>
            </li>
          ))}
        </ul>
      )}
      <BlogDrawer open={!!open} startWriting={open === 'write'} spaceId={spaceId} spaceName={spaceName}
        onClose={() => { setOpen(null); setTick((n) => n + 1); }} />
    </section>
  );
}

// ---------- Blog tab: posts by month, read, write ----------

function BlogDrawer({ open, startWriting, spaceId, spaceName, onClose }: {
  open: boolean; startWriting: boolean; spaceId: string; spaceName: string; onClose: () => void;
}) {
  const [view, setView] = useState<{ mode: 'list' } | { mode: 'read'; id: string } | { mode: 'write'; post: Post | null }>({ mode: 'list' });
  const [tick, setTick] = useState(0);
  const { data, error, load } = useBlog(spaceId, tick);

  useEffect(() => { if (open) setView(startWriting ? { mode: 'write', post: null } : { mode: 'list' }); }, [open, startWriting]);

  const months = useMemo(() => {
    const out = new Map<string, Post[]>();
    for (const p of data?.posts || []) out.set(monthOf(postDate(p)), [...(out.get(monthOf(postDate(p))) || []), p]);
    return [...out.entries()];
  }, [data]);

  return (
    <Drawer open={open} width={720} title={`${spaceName} blog`} subtitle="Dated news and announcements for this space." onClose={onClose}>
      {view.mode === 'write' ? (
        <PostEditor spaceId={spaceId} post={view.post} onCancel={() => setView({ mode: 'list' })}
          onSaved={(p) => { setTick((n) => n + 1); setView({ mode: 'read', id: p.id }); }} />
      ) : view.mode === 'read' ? (
        <div className="stack">
          <div><button type="button" className="small" onClick={() => setView({ mode: 'list' })}>Back to all posts</button></div>
          <PostView postId={view.id} onEdit={(p) => setView({ mode: 'write', post: p })}
            onRemoved={() => { setTick((n) => n + 1); setView({ mode: 'list' }); }} />
        </div>
      ) : (
        <div className="stack">
          <ErrorNotice message={error} onRetry={load} />
          {data?.can_post && <div><button type="button" className="primary" onClick={() => setView({ mode: 'write', post: null })}><Icon name="plus" size={15} /> Write a post</button></div>}
          {!data ? <SkeletonText lines={4} /> : months.length === 0 ? (
            <EmptyState compact icon="sparkle" title="No posts yet" line="Share news with everyone who follows this space." />
          ) : months.map(([month, posts]) => (
            <section key={month} className="stack" aria-label={month}>
              <h3 style={{ margin: 0 }}>{month}</h3>
              <ul className={d.versionList}>
                {posts.map((p) => (
                  <li key={p.id}>
                    <span aria-hidden="true">{p.icon || <DocsIcon name="file" size={16} />}</span>
                    <button type="button" className={d.nameStack} style={{ textAlign: 'left', background: 'none', border: 0, padding: 0, cursor: 'pointer' }}
                      onClick={() => setView({ mode: 'read', id: p.id })}>
                      <strong>{p.title}{p.status === 'scheduled' && <span className={`${d.flag} ${d.flagWarn}`} style={{ marginLeft: 8 }}>Scheduled</span>}</strong>
                      <span className="muted">{p.excerpt}</span>
                    </button>
                    <span className="muted">{p.author || 'Someone'} · {formatDate(postDate(p))} · {p.likes} likes · {p.comments} comments</span>
                  </li>
                ))}
              </ul>
            </section>
          ))}
        </div>
      )}
    </Drawer>
  );
}

// One post, with likes and comments. Used in the blog drawer and when a post is opened from Updates or search.
export function PostView({ postId, onEdit, onRemoved, fallback }: {
  postId: string; onEdit?: (p: Post) => void; onRemoved?: () => void; fallback?: ReactNode;
}) {
  const [post, setPost] = useState<Post | null>(null);
  const [missing, setMissing] = useState(false);
  const [comments, setComments] = useState(false);

  const load = () => rpc<Post>('docs', 'kb_blog_get', { p_post: postId })
    .then((p) => { setPost(p); setMissing(false); })
    .catch(() => setMissing(true));
  useEffect(() => { setPost(null); setMissing(false); load(); }, [postId]);

  if (missing) return <>{fallback ?? <EmptyState compact icon="search" title="That post isn’t here" line="It may have been removed, or you may not have access." />}</>;
  if (!post) return <SkeletonText lines={6} />;

  const like = async () => {
    try {
      const r = await rpc<{ likes: number; liked: boolean }>('docs', 'kb_blog_like', { p_post: post.id, p_on: !post.liked });
      setPost({ ...post, likes: r.likes, liked: r.liked });
    } catch (err: any) {
      toast.error(err.message);
    }
  };
  const remove = async () => {
    if (!window.confirm(`Remove the post “${post.title}”? It moves to Trash.`)) return;
    try {
      await rpc('docs', 'kb_blog_delete', { p_post: post.id });
      toast.info('Post removed', { detail: post.title });
      onRemoved?.();
    } catch (err: any) {
      toast.error(err.message);
    }
  };

  return (
    <article className="stack">
      {post.cover && <img src={post.cover} alt="" style={{ width: '100%', maxHeight: 260, objectFit: 'cover', borderRadius: 8 }} />}
      <div>
        <h2 style={{ margin: 0 }}>{post.icon} {post.title}</h2>
        <p className="muted small" style={{ margin: '4px 0 0' }}>
          {post.author || 'Someone'} · {post.status === 'scheduled' ? `Scheduled for ${new Date(post.publish_at).toLocaleString()}` : formatDate(postDate(post))}
        </p>
      </div>
      <div className={d.prose} dangerouslySetInnerHTML={{ __html: cleanHtml(post.body_html || '') }} />
      <div className={d.inlineActions}>
        {post.status === 'published' && (
          <button type="button" onClick={like} aria-pressed={post.liked}>{post.liked ? '♥ Liked' : '♡ Like'} {post.likes ? `(${post.likes})` : ''}</button>
        )}
        <button type="button" onClick={() => setComments(true)}><DocsIcon name="chat" size={15} /> Comments{post.comments ? ` (${post.comments})` : ''}</button>
        {post.mine && onEdit && <button type="button" onClick={() => onEdit(post)}>Edit</button>}
        {post.mine && <button type="button" onClick={remove}>Remove</button>}
      </div>
      <CommentsDrawer open={comments} pageId={post.id} pageTitle={post.title} quote="" onQuoteUsed={() => undefined}
        onClose={() => { setComments(false); load(); }} />
    </article>
  );
}

function PostEditor({ spaceId, post, onCancel, onSaved }: { spaceId: string; post: Post | null; onCancel: () => void; onSaved: (p: Post) => void }) {
  const editor = useRef<EditorHandle>(null);
  const [title, setTitle] = useState(post?.title || '');
  const [icon, setIcon] = useState(post?.icon || '');
  const [cover, setCover] = useState(post?.cover || '');
  const [when, setWhen] = useState<'now' | 'later'>(post?.status === 'scheduled' ? 'later' : 'now');
  const [at, setAt] = useState(localInput(post?.status === 'scheduled' ? post.publish_at : null));
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const published = post?.status === 'published';

  const submit = (event: FormEvent) => {
    event.preventDefault();
    return run(async () => {
      try {
        const publishAt = !published && when === 'later' ? new Date(at).toISOString() : null;
        if (publishAt && new Date(publishAt).getTime() <= Date.now()) { setError('Pick a time in the future, or publish now.'); return; }
        const saved = await rpc<Post>('docs', 'kb_blog_save', {
          p_post: post?.id || null,
          p_data: { space_id: spaceId, title, icon, cover, body_html: editor.current?.html() || '', publish_at: publishAt }
        });
        toast.success(saved.status === 'scheduled' ? 'Post scheduled' : post ? 'Post saved' : 'Post published', { detail: title });
        onSaved(saved);
      } catch (err: any) {
        setError(err.message);
      }
    });
  };

  return (
    <form className="stack" onSubmit={submit}>
      <ErrorNotice message={error} />
      <label>Title<input required maxLength={200} value={title} onChange={(e) => setTitle(e.target.value)} /></label>
      <div className={d.inlineActions}>
        <label>Icon<input maxLength={16} value={icon} onChange={(e) => setIcon(e.target.value)} placeholder="Optional" /></label>
        <label style={{ flex: 1 }}>Cover picture link<input type="url" maxLength={1000} value={cover} onChange={(e) => setCover(e.target.value)} placeholder="Optional, https://…" /></label>
      </div>
      <DocsEditor ref={editor} initial={post?.body_html || ''} label="Post text" />
      {!published && (
        <fieldset className="stack" style={{ border: 0, padding: 0, margin: 0 }}>
          <legend className="small muted">When should it go out?</legend>
          <label className={d.check}><input type="radio" name="kb-blog-when" checked={when === 'now'} onChange={() => setWhen('now')} /> Publish now</label>
          <label className={d.check}><input type="radio" name="kb-blog-when" checked={when === 'later'} onChange={() => setWhen('later')} /> Schedule for later</label>
          {when === 'later' && <label>Publish at<input type="datetime-local" value={at} onChange={(e) => setAt(e.target.value)} /></label>}
        </fieldset>
      )}
      <div className={d.inlineActions}>
        <button type="submit" className="primary" disabled={busy}>{published ? 'Save' : when === 'later' ? 'Schedule' : 'Publish'}</button>
        <button type="button" onClick={onCancel}>Cancel</button>
      </div>
    </form>
  );
}
