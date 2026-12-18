import { FormEvent, useEffect, useMemo, useState } from 'react';
import { DocsIcon, ago, cleanHtml, plainText } from '@/components/DocsUi';
import Drawer from '@/components/Drawer';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import Icon from '@/components/Icon';
import { SkeletonText } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import d from '@/styles/docs.module.css';
import { EmailSetting, MyTasks, Reaction, Reactions } from '@/components/KbExtras';

// Team-wiki parts of the knowledge base (migration 8470): spaces, labels, watching, views,
// comments with @mentions, an "updates for you" inbox, templates and version compare.

export type Space = { id: string; name: string; icon: string; description: string; pages: number };
export type Template = { id: string; name: string; icon: string; description: string; body_html: string; built_in: boolean };
export type Member = { id: string; email: string; role: string; is_me: boolean };
type Meta = {
  space_id: string | null; labels: string[]; watching: boolean; watchers: number;
  views: number; viewers: number; open_comments: number; can_edit: boolean;
};
type Comment = {
  id: string; parent_id: string | null; quote: string | null; body: string; deleted: boolean;
  resolved: boolean; resolved_at: string | null; resolved_by: string | null;
  author_id: string; author: string; created_at: string; edited_at: string | null; mine: boolean; can_manage: boolean;
  reactions?: Reaction[];
};
type InboxItem = {
  id: string; kind: 'edit' | 'comment' | 'reply' | 'mention' | 'task' | 'task_done' | 'review'; page_id: string; page_title: string; page_icon: string;
  snippet: string; actor: string | null; created_at: string; read: boolean;
};

const KIND_TEXT: Record<InboxItem['kind'], string> = {
  edit: 'changed', comment: 'commented on', reply: 'replied on', mention: 'mentioned you on',
  task: 'gave you a task on', task_done: 'finished your task on', review: 'asks for a review of' // review: kb-share 8474
};

// ---------- Spaces ----------

export function SpacePicker({ spaces, value, onChange, canEdit, onChanged }: {
  spaces: Space[]; value: string; onChange: (id: string) => void; canEdit: boolean; onChanged: (id?: string) => void;
}) {
  const [adding, setAdding] = useState(false);
  const [name, setName] = useState('');
  const { busy, run } = useSubmit();
  const current = spaces.find((s) => s.id === value);

  const add = (event: FormEvent) => {
    event.preventDefault();
    return run(async () => {
      try {
        const saved = await rpc<{ id: string }>('docs', 'kb_space_save', { p_space: null, p_data: { name } });
        toast.success('Space added', { detail: name });
        setName('');
        setAdding(false);
        onChanged(saved.id);
      } catch (err: any) {
        toast.error('Space not added', { detail: err.message });
      }
    });
  };

  const remove = () => run(async () => {
    if (!current || !window.confirm(`Remove the space “${current.name}”? Its pages stay, under All pages.`)) return;
    try {
      await rpc('docs', 'kb_space_delete', { p_space: current.id });
      toast.success('Space removed', { detail: 'Its pages are now under All pages' });
      onChanged('');
    } catch (err: any) {
      toast.error('Space not removed', { detail: err.message });
    }
  });

  return (
    <div className={d.spaceBox}>
      <label className={d.spaceLabel}>Space
        <select value={value} onChange={(e) => onChange(e.target.value)}>
          <option value="">All spaces</option>
          {spaces.map((s) => <option key={s.id} value={s.id}>{s.icon ? `${s.icon} ` : ''}{s.name} ({s.pages})</option>)}
        </select>
      </label>
      {canEdit && !adding && (
        <div className={d.inlineActions}>
          <button type="button" className="small" onClick={() => setAdding(true)}><Icon name="plus" size={13} /> New space</button>
          {current && <button type="button" className="small" disabled={busy} onClick={remove}>Remove</button>}
        </div>
      )}
      {adding && (
        <form className={d.inlineActions} onSubmit={add}>
          <input aria-label="Space name" required maxLength={80} autoFocus value={name} onChange={(e) => setName(e.target.value)} placeholder="e.g. Sales team" />
          <button className="small primary" disabled={busy}>Add</button>
          <button type="button" className="small" onClick={() => setAdding(false)}>Cancel</button>
        </form>
      )}
    </div>
  );
}

// ---------- Labels, watching, views and space for one page ----------

export function PageMeta({ pageId, version, spaces, onMoved, onOpenComments }: {
  pageId: string; version: number; spaces: Space[]; onMoved: () => void; onOpenComments: () => void;
}) {
  const [meta, setMeta] = useState<Meta | null>(null);
  const [editLabels, setEditLabels] = useState(false);
  const [labelText, setLabelText] = useState('');
  const { busy, run } = useSubmit();

  useEffect(() => {
    setMeta(null);
    rpc<Meta>('docs', 'kb_open', { p_page: pageId }).then(setMeta).catch(() => setMeta(null));
  }, [pageId, version]);

  if (!meta) return null;

  const watch = () => run(async () => {
    try {
      const next = !meta.watching;
      await rpc('docs', 'kb_watch', { p_page: pageId, p_on: next });
      setMeta({ ...meta, watching: next, watchers: meta.watchers + (next ? 1 : -1) });
      toast.success(next ? 'Watching this page' : 'Stopped watching', { detail: next ? 'You will see edits and comments in Updates' : undefined });
    } catch (err: any) {
      toast.error(err.message);
    }
  });

  const saveLabels = (event: FormEvent) => {
    event.preventDefault();
    return run(async () => {
      try {
        const res = await rpc<{ labels: string[] }>('docs', 'kb_label_set', { p_page: pageId, p_labels: labelText.split(',') });
        setMeta({ ...meta, labels: res.labels || [] });
        setEditLabels(false);
      } catch (err: any) {
        toast.error('Labels not saved', { detail: err.message });
      }
    });
  };

  const move = (space: string) => run(async () => {
    try {
      const res = await rpc<{ moved: number }>('docs', 'kb_set_space', { p_page: pageId, p_space: space || null });
      setMeta({ ...meta, space_id: space || null });
      toast.success('Page moved', { detail: res.moved > 1 ? `With ${res.moved - 1} pages inside it` : undefined });
      onMoved();
    } catch (err: any) {
      toast.error('Not moved', { detail: err.message });
    }
  });

  return (
    <div className={d.metaBar}>
      <div className={d.labelRow} aria-label="Labels">
        {editLabels ? (
          <form className={d.inlineActions} onSubmit={saveLabels}>
            <input aria-label="Labels, separated by commas" autoFocus value={labelText} onChange={(e) => setLabelText(e.target.value)} placeholder="hr, policy, onboarding" />
            <button className="small primary" disabled={busy}>Save</button>
            <button type="button" className="small" onClick={() => setEditLabels(false)}>Cancel</button>
          </form>
        ) : (
          <>
            {meta.labels.map((l) => <span key={l} className={d.labelChip}>#{l}</span>)}
            {meta.can_edit && (
              <button type="button" className={d.linkButton} onClick={() => { setLabelText(meta.labels.join(', ')); setEditLabels(true); }}>
                {meta.labels.length ? 'Edit labels' : '+ Add labels'}
              </button>
            )}
          </>
        )}
      </div>
      <div className={d.inlineActions}>
        <span className="muted" title="Total opens, and how many different people">{meta.views} {meta.views === 1 ? 'view' : 'views'} · {meta.viewers} {meta.viewers === 1 ? 'person' : 'people'}</span>
        <button type="button" className="small" onClick={onOpenComments}>
          <Icon name="discuss" size={14} /> Comments{meta.open_comments ? ` (${meta.open_comments} open)` : ''}
        </button>
        <button type="button" className="small" aria-pressed={meta.watching} disabled={busy} onClick={watch}>
          <Icon name="bell" size={14} /> {meta.watching ? 'Watching' : 'Watch'}
        </button>
        {meta.can_edit && spaces.length > 0 && (
          <select aria-label="Move to space" className="small" value={meta.space_id || ''} disabled={busy} onChange={(e) => move(e.target.value)}>
            <option value="">No space</option>
            {spaces.map((s) => <option key={s.id} value={s.id}>Space: {s.name}</option>)}
          </select>
        )}
      </div>
    </div>
  );
}

// ---------- Comments ----------

// kb-coedit2: inline comments pass the text anchor of a new comment, the thread to show, and threads whose text is gone
export type CommentAnchorInput = { block: string; quote: string; prefix: string; suffix: string; start: number; end: number };

export function CommentsDrawer({ open, pageId, pageTitle, quote, onClose, onQuoteUsed, anchor, focusId, orphaned, onChanged }: {
  open: boolean; pageId: string; pageTitle: string; quote: string; onClose: () => void; onQuoteUsed: () => void;
  anchor?: CommentAnchorInput | null; focusId?: string | null; orphaned?: Set<string>; onChanged?: () => void;
}) {
  const [comments, setComments] = useState<Comment[] | null>(null);
  const [members, setMembers] = useState<Member[]>([]);
  const [showResolved, setShowResolved] = useState(false);
  const [error, setError] = useState('');

  const load = () => rpc<Comment[]>('docs', 'kb_comments_list', { p_page: pageId })
    .then((list) => { setComments(list); setError(''); onChanged?.(); })
    .catch((err) => setError(err.message));

  useEffect(() => {
    if (!open) return;
    setComments(null);
    load();
    rpc<Member[]>('docs', 'members').then(setMembers).catch(() => setMembers([]));
  }, [open, pageId]);

  const threads = useMemo(() => (comments || []).filter((c) => !c.parent_id), [comments]);
  const replies = (id: string) => (comments || []).filter((c) => c.parent_id === id);
  const shown = threads.filter((t) => showResolved || !t.resolved || t.id === focusId);
  useEffect(() => {   // kb-coedit2: bring the clicked thread into view
    if (open && focusId && comments) document.getElementById(`kb-comment-${focusId}`)?.scrollIntoView({ block: 'nearest', behavior: 'smooth' });
  }, [open, focusId, comments]);
  const resolvedCount = threads.filter((t) => t.resolved).length;

  return (
    <Drawer open={open} title="Comments" subtitle={pageTitle} onClose={onClose}>
      <div className="stack">
        <CommentForm pageId={pageId} members={members} quote={quote} anchor={anchor} onQuoteUsed={onQuoteUsed} onSaved={load} />
        <ErrorNotice message={error} onRetry={load} />
        {!comments ? <SkeletonText lines={4} /> : shown.length === 0 ? (
          <EmptyState compact icon="discuss" title={threads.length ? 'All comments are resolved' : 'No comments yet'}
            line="Ask a question or suggest a change. Select text on the page first to comment on that part." />
        ) : (
          <ul className={d.commentList}>
            {shown.map((t) => (
              <li key={t.id} id={`kb-comment-${t.id}`} className={`${d.commentThread} ${t.resolved ? d.commentResolved : ''}`}
                style={t.id === focusId ? { outline: '2px solid var(--accent, #2563eb)' } : undefined}>
                {orphaned?.has(t.id) && <span className={`${d.flag} ${d.flagWarn}`}>Text was changed: the commented words are no longer on the page</span>}
                <CommentItem c={t} pageId={pageId} onChanged={load} />
                {replies(t.id).map((r) => <div key={r.id} className={d.commentReply}><CommentItem c={r} pageId={pageId} onChanged={load} /></div>)}
                {!t.resolved && !t.deleted && <CommentForm pageId={pageId} members={members} parent={t.id} onSaved={load} />}
              </li>
            ))}
          </ul>
        )}
        {resolvedCount > 0 && (
          <button type="button" className="small" onClick={() => setShowResolved(!showResolved)}>
            {showResolved ? 'Hide resolved' : `Show ${resolvedCount} resolved`}
          </button>
        )}
      </div>
    </Drawer>
  );
}

function CommentItem({ c, pageId, onChanged }: { c: Comment; pageId: string; onChanged: () => void }) {
  const [editing, setEditing] = useState(false);
  const [text, setText] = useState(c.body);
  const { busy, run } = useSubmit();

  const act = (action: 'resolve' | 'reopen' | 'delete') => run(async () => {
    if (action === 'delete' && !window.confirm('Remove this comment?')) return;
    try {
      await rpc('docs', 'kb_comment_manage', { p_comment: c.id, p_action: action });
      onChanged();
    } catch (err: any) {
      toast.error(err.message);
    }
  });

  const save = (event: FormEvent) => {
    event.preventDefault();
    return run(async () => {
      try {
        await rpc('docs', 'kb_comment_edit', { p_comment: c.id, p_body: text });
        setEditing(false);
        onChanged();
      } catch (err: any) {
        toast.error('Not saved', { detail: err.message });
      }
    });
  };

  if (c.deleted) return <p className="muted" style={{ margin: 0 }}>Comment removed.</p>;
  return (
    <div className={d.comment} data-page={pageId}>
      <div className={d.commentHead}>
        <strong>{c.author || 'Someone'}</strong>
        <span className="muted">{ago(c.created_at)}{c.edited_at ? ' · edited' : ''}</span>
        {c.resolved && <span className={`${d.flag}`}><Icon name="check" size={12} /> Resolved{c.resolved_by ? ` by ${c.resolved_by}` : ''}</span>}
      </div>
      {c.quote && <blockquote className={d.commentQuote}>{c.quote}</blockquote>}
      {editing ? (
        <form className="stack" onSubmit={save}>
          <textarea aria-label="Edit comment" rows={3} maxLength={4000} value={text} onChange={(e) => setText(e.target.value)} />
          <div className={d.inlineActions}>
            <button className="small primary" disabled={busy}>Save</button>
            <button type="button" className="small" onClick={() => setEditing(false)}>Cancel</button>
          </div>
        </form>
      ) : <p className={d.commentBody}>{c.body}</p>}
      {!editing && <Reactions commentId={c.id} reactions={c.reactions || []} onChanged={onChanged} />}
      {!editing && (
        <div className={d.inlineActions}>
          {!c.parent_id && <button type="button" className={d.linkButton} disabled={busy} onClick={() => act(c.resolved ? 'reopen' : 'resolve')}>{c.resolved ? 'Reopen' : 'Resolve'}</button>}
          {c.mine && <button type="button" className={d.linkButton} onClick={() => setEditing(true)}>Edit</button>}
          {c.can_manage && <button type="button" className={d.linkButton} disabled={busy} onClick={() => act('delete')}>Remove</button>}
        </div>
      )}
    </div>
  );
}

function CommentForm({ pageId, members, parent, quote, anchor, onQuoteUsed, onSaved }: {
  pageId: string; members: Member[]; parent?: string; quote?: string; anchor?: CommentAnchorInput | null; onQuoteUsed?: () => void; onSaved: () => void;
}) {
  const [body, setBody] = useState('');
  const [mentions, setMentions] = useState<string[]>([]);
  const [open, setOpen] = useState(!parent);
  const { busy, run } = useSubmit();
  const others = members.filter((m) => !m.is_me && !mentions.includes(m.id));

  const submit = (event: FormEvent) => {
    event.preventDefault();
    return run(async () => {
      try {
        const added = await rpc<{ id: string }>('docs', 'kb_comment_add', { p_page: pageId, p_body: body, p_parent: parent || null, p_quote: parent ? null : quote || null, p_mentions: mentions });
        // kb-coedit2: pin it to the selected text (8483); the comment itself is already saved if this fails
        if (!parent && anchor && added?.id && quote) await rpc('docs', 'kb_comment_anchor', { p_comment: added.id, p_anchor: anchor }).catch(() => undefined);
        setBody('');
        setMentions([]);
        if (parent) setOpen(false);
        onQuoteUsed?.();
        onSaved();
      } catch (err: any) {
        toast.error('Comment not added', { detail: err.message });
      }
    });
  };

  if (!open) return <button type="button" className={d.linkButton} onClick={() => setOpen(true)}>Reply</button>;
  return (
    <form className={`stack ${d.commentForm}`} onSubmit={submit}>
      {!parent && quote && (
        <div className={d.inlineActions}>
          <blockquote className={d.commentQuote} style={{ flex: 1 }}>{quote}</blockquote>
          <button type="button" className="small" onClick={onQuoteUsed} aria-label="Don't quote the selected text">✕</button>
        </div>
      )}
      <textarea aria-label={parent ? 'Reply' : 'New comment'} rows={parent ? 2 : 3} maxLength={4000} value={body}
        onChange={(e) => setBody(e.target.value)} placeholder={parent ? 'Write a reply' : 'Write a comment'} />
      <div className={d.inlineActions}>
        {mentions.map((id) => {
          const m = members.find((x) => x.id === id);
          return <span key={id} className={d.labelChip}>@{m?.email || 'someone'} <button type="button" className={d.linkButton} aria-label="Remove mention" onClick={() => setMentions(mentions.filter((x) => x !== id))}>✕</button></span>;
        })}
        {others.length > 0 && (
          <select aria-label="Mention someone" className="small" value="" onChange={(e) => e.target.value && setMentions([...mentions, e.target.value])}>
            <option value="">@ Mention someone</option>
            {others.map((m) => <option key={m.id} value={m.id}>{m.email}</option>)}
          </select>
        )}
        <button className="small primary" disabled={busy || !body.trim()}>{parent ? 'Reply' : 'Comment'}</button>
        {parent && <button type="button" className="small" onClick={() => setOpen(false)}>Cancel</button>}
      </div>
    </form>
  );
}

// ---------- Updates for you ----------

export function useInboxCount(refreshKey: unknown) {
  const [unread, setUnread] = useState(0);
  useEffect(() => {
    rpc<{ unread: number }>('docs', 'kb_inbox_list').then((r) => setUnread(Number(r.unread) || 0)).catch(() => setUnread(0));
  }, [refreshKey]);
  return [unread, setUnread] as const;
}

export function UpdatesDrawer({ open, onClose, onGo, onCount }: {
  open: boolean; onClose: () => void; onGo: (pageId: string) => void; onCount: (n: number) => void;
}) {
  const [items, setItems] = useState<InboxItem[] | null>(null);

  const load = () => rpc<{ unread: number; items: InboxItem[] }>('docs', 'kb_inbox_list')
    .then((r) => { setItems(r.items); onCount(Number(r.unread) || 0); })
    .catch(() => setItems([]));

  useEffect(() => { if (open) { setItems(null); load(); } }, [open]);

  const openItem = async (item: InboxItem) => {
    if (!item.read) await rpc('docs', 'kb_inbox_read', { p_item: item.id }).catch(() => undefined);
    onClose();
    onGo(item.page_id);
    load();
  };

  const readAll = async () => {
    await rpc('docs', 'kb_inbox_read', { p_item: null }).catch((err) => toast.error(err.message));
    load();
  };

  return (
    <Drawer open={open} title="Updates for you" subtitle="Your tasks, and edits, comments and mentions on pages you watch." onClose={onClose}>
      {open && <div className="stack" style={{ marginBottom: 'var(--s-4)' }}><MyTasks onGo={(id) => { onClose(); onGo(id); }} /></div>}
      {!items ? <SkeletonText lines={4} /> : items.length === 0 ? (
        <EmptyState compact icon="bell" title="Nothing new" line="Press Watch on a page to hear when it changes." />
      ) : (
        <div className="stack">
          {items.some((i) => !i.read) && <div><button type="button" className="small" onClick={readAll}>Mark all as read</button></div>}
          <ul className={d.versionList}>
            {items.map((item) => (
              <li key={item.id} className={item.read ? '' : d.unread}>
                <span aria-hidden="true">{item.page_icon || <DocsIcon name="file" size={16} />}</span>
                <button type="button" className={d.nameStack} style={{ textAlign: 'left', background: 'none', border: 0, padding: 0, cursor: 'pointer' }} onClick={() => openItem(item)}>
                  <span><strong>{item.actor || 'Someone'}</strong> {KIND_TEXT[item.kind]} <strong>{item.page_title}</strong></span>
                  {item.snippet && <span className="muted">{item.snippet}</span>}
                </button>
                <span className="muted">{ago(item.created_at)}</span>
              </li>
            ))}
          </ul>
        </div>
      )}
      {open && <div style={{ marginTop: 'var(--s-4)' }}><EmailSetting /></div>}
    </Drawer>
  );
}

// ---------- Recently viewed ----------

export function RecentlyViewed({ onGo }: { onGo: (id: string) => void }) {
  const [list, setList] = useState<{ id: string; title: string; icon: string; viewed_at: string }[] | null>(null);
  useEffect(() => { rpc<any[]>('docs', 'kb_recent', { p_limit: 6 }).then(setList).catch(() => setList([])); }, []);
  if (!list || list.length === 0) return null;
  return (
    <div className="card">
      <h3 style={{ marginTop: 0 }}>Recently viewed by you</h3>
      <ul className={d.versionList}>
        {list.map((p) => (
          <li key={p.id}>
            <span aria-hidden="true">{p.icon || <DocsIcon name="file" size={16} />}</span>
            <button type="button" className={d.nameButton} onClick={() => onGo(p.id)}>{p.title}</button>
            <span className="muted">{ago(p.viewed_at)}</span>
          </li>
        ))}
      </ul>
    </div>
  );
}

// ---------- Templates ----------

export function TemplatePicker({ onPick, onCancel }: { onPick: (t: Template | null) => void; onCancel: () => void }) {
  const [list, setList] = useState<Template[] | null>(null);
  const [error, setError] = useState('');
  const load = () => rpc<Template[]>('docs', 'kb_templates_list').then(setList).catch((err) => setError(err.message));
  useEffect(() => { load(); }, []);

  const remove = async (t: Template) => {
    if (!window.confirm(`Remove the template “${t.name}”?`)) return;
    try {
      await rpc('docs', 'kb_template_delete', { p_template: t.id });
      load();
    } catch (err: any) {
      toast.error(err.message);
    }
  };

  return (
    <div className={`card stack ${d.article}`}>
      <div className={d.inlineActions} style={{ justifyContent: 'space-between' }}>
        <h2 style={{ margin: 0 }}>Start a new page</h2>
        <button type="button" onClick={onCancel}>Cancel</button>
      </div>
      <ErrorNotice message={error} onRetry={load} />
      {!list ? <SkeletonText lines={3} /> : (
        <div className={d.cardGrid}>
          <button type="button" className={d.pageCard} onClick={() => onPick(null)}>
            <span className={d.pageCardIcon} aria-hidden="true"><DocsIcon name="file" size={20} /></span>
            <strong>Blank page</strong><span className="muted">Start from nothing.</span>
          </button>
          {list.map((t) => (
            <div key={t.id} className={d.templateCard}>
              <button type="button" className={d.pageCard} onClick={() => onPick(t)}>
                <span className={d.pageCardIcon} aria-hidden="true">{t.icon || <DocsIcon name="file" size={20} />}</span>
                <strong>{t.name}</strong><span className="muted">{t.description || (t.built_in ? 'Built in' : 'Your template')}</span>
              </button>
              {!t.built_in && <button type="button" className={`small ${d.templateRemove}`} aria-label={`Remove template ${t.name}`} onClick={() => remove(t)}>Remove</button>}
            </div>
          ))}
        </div>
      )}
    </div>
  );
}

export async function saveAsTemplate(title: string, icon: string, html: string) {
  const name = window.prompt('Template name', title);
  if (!name) return;
  try {
    await rpc('docs', 'kb_template_save', { p_template: null, p_data: { name, icon, body_html: html } });
    toast.success('Saved as a template', { detail: `“${name}” now shows when someone starts a new page` });
  } catch (err: any) {
    toast.error('Template not saved', { detail: err.message });
  }
}

// ---------- Compare two versions ----------

const MAX_DIFF_WORDS = 4000;

// Word-level difference (longest common subsequence). Returns null when the texts are too long to compare.
export function diffWords(before: string, after: string): { text: string; kind: 'same' | 'add' | 'del' }[] | null {
  const a = before.split(/(\s+)/).filter(Boolean);
  const b = after.split(/(\s+)/).filter(Boolean);
  if (a.length > MAX_DIFF_WORDS || b.length > MAX_DIFF_WORDS) return null;
  const rows = a.length + 1;
  const cols = b.length + 1;
  const table = new Uint16Array(rows * cols);
  for (let i = a.length - 1; i >= 0; i--) {
    for (let j = b.length - 1; j >= 0; j--) {
      table[i * cols + j] = a[i] === b[j] ? table[(i + 1) * cols + j + 1] + 1 : Math.max(table[(i + 1) * cols + j], table[i * cols + j + 1]);
    }
  }
  const out: { text: string; kind: 'same' | 'add' | 'del' }[] = [];
  const push = (text: string, kind: 'same' | 'add' | 'del') => {
    const last = out[out.length - 1];
    if (last && last.kind === kind) last.text += text; else out.push({ text, kind });
  };
  let i = 0;
  let j = 0;
  while (i < a.length && j < b.length) {
    if (a[i] === b[j]) { push(a[i], 'same'); i++; j++; }
    else if (table[(i + 1) * cols + j] >= table[i * cols + j + 1]) { push(a[i], 'del'); i++; }
    else { push(b[j], 'add'); j++; }
  }
  while (i < a.length) push(a[i++], 'del');
  while (j < b.length) push(b[j++], 'add');
  return out;
}

export function CompareView({ olderHtml, newerHtml, olderLabel, newerLabel }: { olderHtml: string; newerHtml: string; olderLabel: string; newerLabel: string }) {
  const parts = useMemo(() => diffWords(plainText(cleanHtml(olderHtml)), plainText(cleanHtml(newerHtml))), [olderHtml, newerHtml]);
  if (!parts) return <p className="muted">These versions are too long to compare word by word. Use Preview instead.</p>;
  const changed = parts.some((p) => p.kind !== 'same');
  return (
    <div className={d.revPreview}>
      <p className="muted" style={{ marginTop: 0 }}>
        <span className={d.diffDel}>Removed</span> since {olderLabel} · <span className={d.diffAdd}>Added</span> in {newerLabel}
      </p>
      {!changed ? <p className="muted">The text is the same. Only the title or formatting changed.</p> : (
        <div className={d.diffBody}>
          {parts.map((p, n) => p.kind === 'same' ? <span key={n}>{p.text}</span>
            : p.kind === 'add' ? <ins key={n} className={d.diffAdd}>{p.text}</ins>
              : <del key={n} className={d.diffDel}>{p.text}</del>)}
        </div>
      )}
    </div>
  );
}
