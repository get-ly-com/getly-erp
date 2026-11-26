import { useRouter } from 'next/router';
import { FormEvent, useEffect, useState } from 'react';
import ErrorNotice from '@/components/ErrorNotice';
import AppShell from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import Icon from '@/components/Icon';
import Modal from '@/components/Modal';
import { SkeletonTable } from '@/components/Skeleton';
import SocialNav from '@/components/SocialNav';
import { PLATFORMS, PlatformMark } from '@/components/SocialForms';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';
import { socialApi } from '@/lib/socialApi';
import useSubmit from '@/lib/useSubmit';
import Segmented from '@/components/ui/Segmented';
import Stat from '@/components/ui/Stat';
import ss from '@/styles/social.module.css';
import { confirmDialog } from '@/components/ConfirmDialog';

export default function SocialInbox() {
  return <AppShell><Inbox /></AppShell>;
}

const KINDS: Record<string, string> = { comment: 'Comment', mention: 'Mention', message: 'Message', review: 'Review' };
const ago = (value: string) => {
  const minutes = Math.round((Date.now() - new Date(value).getTime()) / 60000);
  if (minutes < 1) return 'just now';
  if (minutes < 60) return `${minutes} min ago`;
  if (minutes < 1440) return `${Math.round(minutes / 60)} h ago`;
  return new Date(value).toLocaleDateString();
};
const platformName = (id?: string | null) => (id ? PLATFORMS[id]?.name || id : '');

// One inbox for what people say to the company on its social accounts. Comments on connected
// accounts arrive by themselves (api/social/sync, every 15 minutes) and replies to them post through
// the network (api/social/reply). Anything else is pasted in by hand, and its reply is copied and
// the post opened, as before.
function Inbox() {
  const [filters, setFilters] = useState({ status: 'open', assigned: '', platform: '', account_id: '', search: '' });
  const [data, setData] = useState<any>(null);
  const [error, setError] = useState('');
  const [adding, setAdding] = useState(false);
  const [replying, setReplying] = useState<any>(null);
  const [sync, setSync] = useState<any>(null);
  const { busy, run } = useSubmit();
  const router = useRouter();

  // Deep links: /dashboard/social/inbox?status=done&assigned=me
  useEffect(() => {
    if (!router.isReady) return;
    const { status, assigned } = router.query;
    const next: Record<string, string> = {};
    if (status === 'open' || status === 'done' || status === 'all') next.status = status === 'all' ? '' : status;
    if (assigned === 'me' || assigned === 'nobody') next.assigned = assigned;
    if (Object.keys(next).length) setFilters((f) => ({ ...f, ...next }));
  }, [router.isReady]);

  const load = async () => {
    try {
      const [inbox, info] = await Promise.all([
        rpc('social', 'inbox', { p_filters: filters }),
        rpc('social', 'inbox_sync_info', {}).catch(() => null)
      ]);
      setData(inbox);
      setSync(info);
      setError('');
    } catch (err: any) {
      setError(err.message);
    }
  };
  useEffect(() => {
    const timer = window.setTimeout(load, filters.search ? 250 : 0);
    return () => window.clearTimeout(timer);
  }, [filters]);

  const update = (item: any, change: Record<string, unknown>, done?: string) => run(async () => {
    try {
      await rpc('social', 'inbox_update', { p_item: item.id, p_data: change });
      if (done) toast.success(done);
      await load();
    } catch (err: any) {
      toast.error('That didn’t work', { detail: err.message });
    }
  });
  const remove = (item: any) => run(async () => {
    if (!(await confirmDialog('Remove this message from the inbox? This can’t be undone.'))) return;
    try {
      await rpc('social', 'delete_inbox_item', { p_item: item.id });
      await load();
    } catch (err: any) {
      toast.error('That didn’t work', { detail: err.message });
    }
  });

  const set = (key: string, value: string) => {
    setFilters((f) => ({ ...f, [key]: value }));
    if (key === 'status' || key === 'assigned') {
      const query: Record<string, any> = { ...router.query, [key]: key === 'status' && !value ? 'all' : value };
      if (!query[key] || (key === 'status' && value === 'open')) delete query[key];
      router.replace({ pathname: router.pathname, query }, undefined, { shallow: true });
    }
  };
  const showUnassigned = () => {
    setFilters((f) => ({ ...f, status: 'open', assigned: 'nobody' }));
    router.replace({ pathname: router.pathname, query: { assigned: 'nobody' } }, undefined, { shallow: true });
  };
  const clearFilters = () => {
    setFilters({ status: 'open', assigned: '', platform: '', account_id: '', search: '' });
    router.replace({ pathname: router.pathname }, undefined, { shallow: true });
  };
  const narrowed = Boolean(filters.search || filters.assigned || filters.platform || filters.account_id || filters.status !== 'open');
  const hoursOld = (value: string) => (Date.now() - new Date(value).getTime()) / 3600000;
  const items: any[] = data?.items || [];
  const members: any[] = data?.members || [];
  const nameOf = (id?: string | null) => (id === data?.me ? 'You' : members.find((m) => m.id === id)?.name || 'Someone');
  const platforms = Array.from(new Set((data?.accounts || []).map((a: any) => a.platform))) as string[];

  return (
    <div className="stack">
      <SocialNav />
      <div className="page-head">
        <div>
          <h1>Inbox</h1>
          <p className="muted">Comments, mentions and messages from all your accounts in one place. Share them out, answer, and tick them off.</p>
        </div>
        {data?.can_edit && <button className="primary" onClick={() => setAdding(true)}><Icon name="plus" size={16} /> Log a comment</button>}
      </div>

      {data && (
        <>
          {data.counts.unassigned > 0 ? (
            <p className={ss.headline}>
              <strong>{data.counts.unassigned}</strong> open {data.counts.unassigned === 1 ? 'message has' : 'messages have'} nobody on {data.counts.unassigned === 1 ? 'it' : 'them'}.{' '}
              <button type="button" className="link" onClick={showUnassigned}>Share them out</button>
            </p>
          ) : data.counts.open > 0 ? (
            <p className={ss.headline}><strong>{data.counts.open}</strong> open, and every one has someone on it.</p>
          ) : null}
          <div className="stats">
            <Stat label="Open" value={data.counts.open} note={data.counts.open ? 'Waiting for an answer' : 'Inbox zero'} tone={data.counts.open ? undefined : 'good'} />
            <Stat label="Assigned to you" value={data.counts.mine} note={data.counts.mine ? 'Yours to answer' : 'Nothing on your plate'} tone={data.counts.mine ? 'warn' : undefined} />
            <Stat label="Nobody on it" value={data.counts.unassigned} note={data.counts.unassigned ? 'Assign these first' : 'All shared out'} tone={data.counts.unassigned ? 'bad' : 'good'} />
          </div>
        </>
      )}

      <div className="card" style={{ display: 'flex', flexWrap: 'wrap', gap: 8, alignItems: 'end' }}>
        <div className={ss.filterRow}>
          <Segmented label="Status" value={filters.status} onChange={(value) => set('status', value)}
            options={[{ value: 'open', label: `Open · ${data?.counts.open ?? '–'}` }, { value: 'done', label: 'Done' }, { value: '', label: 'All' }]} />
          <Segmented label="Assigned" value={filters.assigned} onChange={(value) => set('assigned', value)}
            options={[{ value: '', label: 'Anyone' }, { value: 'me', label: `To me · ${data?.counts.mine ?? '–'}` }, { value: 'nobody', label: `Nobody · ${data?.counts.unassigned ?? '–'}` }]} />
          {narrowed && <button type="button" className="small ghost" onClick={clearFilters}>Clear filters</button>}
        </div>
        <label style={{ flex: '2 1 200px' }}>Search<input type="search" value={filters.search} onChange={(e) => set('search', e.target.value)} placeholder="Words or a name" /></label>
        <label style={{ flex: '1 1 140px' }}>Network
          <select value={filters.platform} onChange={(e) => set('platform', e.target.value)}>
            <option value="">All networks</option>
            {platforms.map((id) => <option key={id} value={id}>{platformName(id)}</option>)}
          </select>
        </label>
        <label style={{ flex: '1 1 160px' }}>Account
          <select value={filters.account_id} onChange={(e) => set('account_id', e.target.value)}>
            <option value="">All accounts</option>
            {(data?.accounts || []).map((a: any) => <option key={a.id} value={a.id}>{a.handle} · {platformName(a.platform)}</option>)}
          </select>
        </label>
      </div>

      {error && <ErrorNotice message={error} onRetry={() => load()} />}
      {!data && !error && <SkeletonTable rows={4} columns={3} />}
      {data && <p className="sr-only" role="status" aria-live="polite">{items.length} {items.length === 1 ? 'message' : 'messages'} shown</p>}
      {data && items.length === 0 && (
        <div className="card">
          {filters.status === 'open' && !filters.search && !filters.assigned && !filters.platform && !filters.account_id ? (
            <EmptyState tone="done" icon="inbox" title="Inbox zero" line="Nothing waiting for an answer. Log a comment when someone writes to you."
              action={data.can_edit ? { label: 'Log a comment', onClick: () => setAdding(true) } : undefined} />
          ) : (
            <EmptyState icon="search" title="Nothing matches" line="Try fewer filters." action={{ label: 'Clear filters', onClick: clearFilters }} />
          )}
        </div>
      )}

      {items.map((item) => (
        <article key={item.id} className={`card ${ss.inboxItem}`} style={{ opacity: item.status === 'done' ? 0.75 : 1 }}
          aria-label={`${KINDS[item.kind] || item.kind} from ${item.author_name}`}>
          <header style={{ display: 'flex', gap: 10, alignItems: 'center', flexWrap: 'wrap' }}>
            {item.platform && <PlatformMark platform={item.platform} />}
            <strong>{item.author_name}</strong>
            <span className="badge">{KINDS[item.kind] || item.kind}</span>
            {sync?.items?.[item.id]?.synced && <span className="badge info" title="Brought in from the network automatically">Synced</span>}
            {sync?.items?.[item.id]?.reply_error && <span className="badge failed" title={sync.items[item.id].reply_error}>Reply didn’t send</span>}
            <span className="muted">{item.handle ? `on ${item.handle}` : ''}{item.post_title ? ` · ${item.post_title}` : ''} · {ago(item.received_at)}</span>
            {item.status === 'done' && <span className="badge done">Done</span>}
            {item.status === 'open' && !item.assigned_to && <span className="badge due">Nobody on it</span>}
            {item.status === 'open' && hoursOld(item.received_at) > 24 && <span className="badge overdue">Waiting over a day</span>}
          </header>
          <p style={{ margin: 0, whiteSpace: 'pre-wrap' }}>{item.body}</p>
          {item.reply_text && (
            <p className="muted" style={{ margin: 0, paddingLeft: 12, borderLeft: '3px solid var(--border)' }}>
              <strong>{nameOf(item.replied_by)} replied:</strong> {item.reply_text}
            </p>
          )}
          <footer className={ss.itemActions}>
            {data.can_edit && (
              <select aria-label="Assign to" value={item.assigned_to || ''} disabled={busy} style={{ width: 'auto' }}
                onChange={(e) => update(item, { assigned_to: e.target.value || null }, e.target.value ? `Assigned to ${nameOf(e.target.value)}` : 'Unassigned')}>
                <option value="">Nobody on it</option>
                {members.map((m) => <option key={m.id} value={m.id}>{m.id === data.me ? 'Me' : m.name}</option>)}
              </select>
            )}
            {!data.can_edit && item.assigned_to && <span className="muted">With {nameOf(item.assigned_to)}</span>}
            {data.can_edit && item.status === 'open' && <button className="small" onClick={() => setReplying(item)}>Reply</button>}
            {(item.link_url || item.profile_url) && (
              <a className="button small ghost" href={item.link_url || item.profile_url} target="_blank" rel="noopener noreferrer">
                Open on {platformName(item.platform) || 'the network'} <Icon name="external" size={13} />
              </a>
            )}
            {data.can_edit && (item.status === 'open'
              ? <button className="small" onClick={() => update(item, { done: true }, 'Marked as done')} disabled={busy} aria-busy={busy || undefined}><Icon name="check" size={14} /> Done</button>
              : <button className="small ghost" onClick={() => update(item, { done: false }, 'Back in the inbox')} disabled={busy}>Reopen</button>)}
            {data.can_edit && <button className="small ghost danger" onClick={() => remove(item)} disabled={busy} style={{ marginLeft: 'auto' }} aria-label={`Remove the message from ${item.author_name}`}>Remove</button>}
          </footer>
        </article>
      ))}

      {adding && data && <AddModal accounts={data.accounts} posts={data.posts} onClose={() => setAdding(false)} onSaved={async () => { setAdding(false); await load(); }} />}
      {replying && <ReplyModal item={replying} sync={sync?.items?.[replying.id]} onClose={() => setReplying(null)} onSaved={async () => { setReplying(null); await load(); }} />}
    </div>
  );
}

function AddModal({ accounts, posts, onClose, onSaved }: { accounts: any[]; posts: any[]; onClose: () => void; onSaved: () => Promise<void> }) {
  const [form, setForm] = useState({ account_id: accounts[0]?.id || '', post_id: '', kind: 'comment', author_name: '', body: '', link_url: '' });
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const set = (key: string, value: string) => setForm((f) => ({ ...f, [key]: value }));
  const submit = (event: FormEvent) => {
    event.preventDefault();
    return run(async () => {
      try {
        await rpc('social', 'save_inbox_item', { p_item: null, p_data: form });
        toast.success('Added to the inbox');
        await onSaved();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };
  return (
    <Modal title="Log a comment" onClose={onClose}>
      <form onSubmit={submit}>
        <p className="muted" style={{ marginTop: 0 }}>Paste in what someone wrote so the team can see it and answer it.</p>
        <div className="form-grid">
          <label>Account
            <select value={form.account_id} onChange={(e) => set('account_id', e.target.value)}>
              <option value="">Not sure</option>
              {accounts.map((a) => <option key={a.id} value={a.id}>{a.handle} · {platformName(a.platform)}</option>)}
            </select>
          </label>
          <label>Kind
            <select value={form.kind} onChange={(e) => set('kind', e.target.value)}>
              {Object.entries(KINDS).map(([id, name]) => <option key={id} value={id}>{name}</option>)}
            </select>
          </label>
          <label>Who wrote it<input required maxLength={120} value={form.author_name} onChange={(e) => set('author_name', e.target.value)} placeholder="@name" /></label>
          <label>On which post (optional)
            <select value={form.post_id} onChange={(e) => set('post_id', e.target.value)}>
              <option value="">None</option>
              {posts.map((p) => <option key={p.id} value={p.id}>{p.title}</option>)}
            </select>
          </label>
          <label style={{ gridColumn: '1 / -1' }}>What they wrote<textarea required rows={4} maxLength={4000} value={form.body} onChange={(e) => set('body', e.target.value)} /></label>
          <label style={{ gridColumn: '1 / -1' }}>Link to it (optional)<input type="url" maxLength={1000} value={form.link_url} onChange={(e) => set('link_url', e.target.value)} placeholder="https://" /></label>
        </div>
        {error && <ErrorNotice message={error} />}
        <div className="form-actions">
          <button className="primary" disabled={busy} aria-busy={busy || undefined}>{busy ? 'Adding…' : 'Add to inbox'}</button>
          <button type="button" onClick={onClose}>Cancel</button>
        </div>
      </form>
    </Modal>
  );
}

function ReplyModal({ item, sync, onClose, onSaved }: { item: any; sync?: any; onClose: () => void; onSaved: () => Promise<void> }) {
  // Synced from a connected account: the reply posts through the network. Otherwise copy and open.
  const direct = Boolean(sync?.can_reply);
  const [text, setText] = useState(item.reply_text || '');
  const [markDone, setMarkDone] = useState(true);
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const target = item.link_url || item.profile_url;
  const submit = (event: FormEvent) => {
    event.preventDefault();
    return run(async () => {
      try {
        if (direct) {
          await socialApi('reply', { item: item.id, text, done: markDone });
          toast.success(`Reply posted on ${platformName(item.platform) || 'the network'}`);
          await onSaved();
          return;
        }
        try { await navigator.clipboard.writeText(text); } catch { /* the reply is still saved */ }
        await rpc('social', 'inbox_update', { p_item: item.id, p_data: { reply_text: text, ...(markDone ? { done: true } : {}) } });
        if (target) window.open(target, '_blank', 'noopener,noreferrer');
        toast.success('Reply copied', { detail: target ? 'Paste it on the post that just opened' : 'Paste it on the network to post it' });
        await onSaved();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };
  return (
    <Modal title={`Reply to ${item.author_name}`} onClose={onClose}>
      <form onSubmit={submit}>
        <blockquote className="muted" style={{ marginTop: 0, whiteSpace: 'pre-wrap' }}>{item.body}</blockquote>
        <label>Your reply<textarea required rows={4} maxLength={4000} value={text} onChange={(e) => setText(e.target.value)} autoFocus /></label>
        <label style={{ display: 'flex', gap: 8, alignItems: 'center', marginTop: 8 }}>
          <input type="checkbox" checked={markDone} onChange={(e) => setMarkDone(e.target.checked)} style={{ width: 'auto' }} /> Mark as done
        </label>
        <p className="muted" style={{ fontSize: 'var(--text-sm)' }}>
          {direct
            ? `This came in from your connected ${platformName(item.platform) || 'account'}, so the reply is posted there straight away.`
            : sync?.synced && sync?.connection !== 'connected'
              ? 'This account needs reconnecting on the Accounts page to reply from here. For now the reply is copied and the post opened for you to paste.'
              : `This account isn’t connected, so the reply is copied and ${target ? `the post opens on ${platformName(item.platform) || 'the network'}` : 'kept here'} for you to paste and post.`}
        </p>
        {error && <ErrorNotice message={error} />}
        <div className="form-actions">
          <button className="primary" disabled={busy || !text.trim()} aria-busy={busy || undefined}>{busy ? 'Working…' : direct ? 'Post reply' : target ? 'Copy and open the post' : 'Save reply'}</button>
          <button type="button" onClick={onClose}>Cancel</button>
        </div>
      </form>
    </Modal>
  );
}
