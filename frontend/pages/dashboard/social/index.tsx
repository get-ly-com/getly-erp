import { useRouter } from 'next/router';
import { useEffect, useRef, useState } from 'react';
import AppShell from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import Icon from '@/components/Icon';
import Skeleton, { SkeletonStats, SkeletonTable } from '@/components/Skeleton';
import SocialNav from '@/components/SocialNav';
import Segmented from '@/components/ui/Segmented';
import Stat from '@/components/ui/Stat';
import {
  PLATFORMS, PlatformMark, PlatformMarks, PostForm, PostView, formatWhen, memberName, statusClass, statusLabel, toLocalInput
} from '@/components/SocialForms';
import { toast } from '@/components/Toast';
import { api, isUuid } from '@/lib/api';
import { rpc } from '@/lib/db';
import ss from '@/styles/social.module.css';

export default function Social() {
  return <AppShell><Planner /></AppShell>;
}

const WEEKDAYS = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
const STATUSES = ['draft', 'needs_approval', 'approved', 'scheduled', 'posted'];
const NO_FILTERS = { campaign: '', tag: '', status: '', account_id: '' };

const dayKey = (date: Date) =>
  `${date.getFullYear()}-${String(date.getMonth() + 1).padStart(2, '0')}-${String(date.getDate()).padStart(2, '0')}`;

// Six weeks from the Monday on or before the 1st, in local time
const monthGrid = (month: Date) => {
  const first = new Date(month.getFullYear(), month.getMonth(), 1);
  const start = new Date(first);
  start.setDate(first.getDate() - ((first.getDay() + 6) % 7));
  return Array.from({ length: 42 }, (_, index) => new Date(start.getFullYear(), start.getMonth(), start.getDate() + index));
};

function Planner() {
  const router = useRouter();
  const [overview, setOverview] = useState<any>(null);
  const [accounts, setAccounts] = useState<any[]>([]);
  const [posts, setPosts] = useState<any[]>([]);
  const [undated, setUndated] = useState<any[]>([]);
  const [view, setViewState] = useState<'calendar' | 'list'>('calendar');
  const [month, setMonth] = useState(() => new Date(new Date().getFullYear(), new Date().getMonth(), 1));
  const [filters, setFilters] = useState(NO_FILTERS);
  const [search, setSearch] = useState('');
  const [loadingPosts, setLoadingPosts] = useState(true);
  const [open, setOpen] = useState<any>(null);
  const [editing, setEditing] = useState<any>(null);
  const [error, setError] = useState('');
  const [dragging, setDragging] = useState<any>(null);
  const [over, setOver] = useState('');
  const latest = useRef(0);

  const loadSetup = async () => {
    const [summary, list] = await Promise.all([api.get('/api/social-media/overview'), api.get('/api/social-media/accounts')]);
    setOverview(summary);
    setAccounts(list);
  };

  const query = (extra: Record<string, string>) => {
    const params = new URLSearchParams();
    Object.entries({ ...filters, ...extra }).forEach(([key, value]) => value && params.set(key, value));
    return params.toString();
  };

  const loadPosts = async () => {
    // Only the newest load is shown, so quick filter changes can't be overwritten by an older answer
    const mine = ++latest.current;
    setLoadingPosts(true);
    try {
      if (view === 'calendar') {
        const days = monthGrid(month);
        const end = new Date(days[41]);
        end.setDate(end.getDate() + 1);
        const [inMonth, noDate] = await Promise.all([
          api.get(`/api/social-media/posts?${query({ from: days[0].toISOString(), to: end.toISOString() })}`),
          api.get(`/api/social-media/posts?${query({ undated: '1' })}`)
        ]);
        if (mine !== latest.current) return;
        setPosts(inMonth);
        setUndated(noDate);
      } else {
        const all = await api.get(`/api/social-media/posts?${query({})}`);
        if (mine !== latest.current) return;
        setPosts(all);
        setUndated([]);
      }
      setError('');
    } catch (err: any) {
      if (mine === latest.current) setError(err.message);
    } finally {
      if (mine === latest.current) setLoadingPosts(false);
    }
  };

  const refresh = async () => {
    await Promise.all([loadPosts(), loadSetup().catch(() => null)]);
    if (open) setOpen(await api.get(`/api/social-media/posts/${open.id}`).catch(() => null));
  };

  useEffect(() => {
    loadSetup().catch((err) => setError(err.message));
    // Bell alerts for posts due today, in case the scheduled check hasn't run yet
    api.post('/api/social-media/check-due', {}).catch(() => null);
  }, []);

  useEffect(() => {
    loadPosts();
  }, [view, month, filters]);

  // Deep links: /dashboard/social?view=list&status=scheduled
  useEffect(() => {
    if (!router.isReady) return;
    const { view: v, status: st } = router.query;
    if (v === 'list' || v === 'calendar') setViewState(v);
    if (typeof st === 'string' && STATUSES.includes(st)) setFilters((f) => ({ ...f, status: st }));
  }, [router.isReady]);

  const syncUrl = (next: { view?: string; status?: string }) => {
    const params: Record<string, string> = {};
    Object.entries(router.query).forEach(([k, v]) => { if (typeof v === 'string' && k !== 'view' && k !== 'status') params[k] = v; });
    const v = next.view ?? view;
    const st = next.status ?? filters.status;
    if (v !== 'calendar') params.view = v;
    if (st) params.status = st;
    router.replace({ pathname: '/dashboard/social', query: params }, undefined, { shallow: true });
  };
  const setView = (v: 'calendar' | 'list') => { setViewState(v); syncUrl({ view: v }); };

  // Opening a post from an alert: /dashboard/social?post=<id>
  useEffect(() => {
    const postId = router.query.post;
    if (!isUuid(postId)) return;
    api.get(`/api/social-media/posts/${postId}`).then(setOpen).catch((err) => setError(err.message));
  }, [router.query.post]);

  const close = () => {
    setOpen(null);
    if (router.query.post) {
      const { post: _post, ...rest } = router.query;
      router.replace({ pathname: '/dashboard/social', query: rest }, undefined, { shallow: true });
    }
  };

  if (!overview) {
    return (
      <div className="stack">
        <SocialNav />
        {error ? <ErrorNotice title="The planner didn’t load" message={error} onRetry={() => { setError(''); loadSetup().catch((err) => setError(err.message)); }} /> : (
          <div className="stack" role="status" aria-label="Loading the planner">
            <div className="page-head"><Skeleton width={190} height={28} /><Skeleton width={104} height={34} /></div>
            <SkeletonStats count={4} />
            <div className="card"><Skeleton width="45%" height={30} /><Skeleton height={520} radius={12} style={{ marginTop: 14 }} /></div>
          </div>
        )}
      </div>
    );
  }

  const counts = overview.counts || {};
  const approvalOn = overview.require_approval;
  const today = dayKey(new Date());

  const setFilter = (field: string, value: string) => {
    setFilters({ ...filters, [field]: value });
    if (field === 'status') syncUrl({ status: value });
  };
  const clearFilters = () => { setFilters(NO_FILTERS); setSearch(''); syncUrl({ status: '' }); };
  const needle = search.trim().toLowerCase();
  const shown = needle ? posts.filter((post) => `${post.title || ''} ${post.campaign || ''}`.toLowerCase().includes(needle)) : posts;
  const shownIds = new Set(shown.map((post) => post.id));

  // What needs a person next: dates that passed without the post going out, then posts waiting for sign-off
  const now = Date.now();
  const overdue = posts
    .filter((post) => post.scheduled_at && post.status !== 'posted' && new Date(post.scheduled_at).getTime() < now)
    .sort((a, b) => +new Date(a.scheduled_at) - +new Date(b.scheduled_at));
  const overdueIds = new Set(overdue.map((post) => post.id));
  const waiting = approvalOn ? Number(counts.needs_approval || 0) : 0;
  const noDate = Number(counts.approved || 0);
  const statusOptions = [{ value: '', label: 'All' }, ...STATUSES.filter((status) => approvalOn || status !== 'needs_approval')
    .map((status) => ({ value: status, label: `${statusLabel(status, approvalOn)} · ${Number(counts[status] || 0)}` }))];

  const byDay = new Map<string, any[]>();
  shown.forEach((post) => {
    if (!post.scheduled_at) return;
    const key = dayKey(new Date(post.scheduled_at));
    byDay.set(key, [...(byDay.get(key) || []), post]);
  });

  const newOn = (date?: Date) => {
    const start = date ? new Date(date.getFullYear(), date.getMonth(), date.getDate(), 9, 0) : null;
    setEditing({ post: null, startDate: start ? toLocalInput(start.toISOString()) : '' });
  };

  // Dropping a post on a day keeps its time; one with no date yet gets 9:00. The date box in the form does the same by keyboard.
  const canMove = (post: any) => overview.can_edit && post.status !== 'posted' && !(post.targets || []).some((target: any) => target.posted_at);
  const drop = async (date: Date) => {
    const post = dragging;
    setDragging(null);
    setOver('');
    if (!post) return;
    const time = post.scheduled_at ? new Date(post.scheduled_at) : new Date(2000, 0, 1, 9, 0);
    if (post.scheduled_at && dayKey(time) === dayKey(date)) return;
    const at = new Date(date.getFullYear(), date.getMonth(), date.getDate(), time.getHours(), time.getMinutes());
    try {
      const moved = await rpc<any>('social', 'move_post', { p_post: post.id, p_at: at.toISOString() });
      toast.success(`Moved to ${formatWhen(at.toISOString())}`, moved.approval_reset ? { detail: 'The date changed, so it needs approval again.' } : undefined);
      await refresh();
    } catch (err: any) {
      toast.error('That post didn’t move', { detail: err.message });
    }
  };

  const moveMonth = (by: number) => setMonth(new Date(month.getFullYear(), month.getMonth() + by, 1));
  const platformsOf = (post: any) => (post.targets || []).map((target: any) => target.platform);
  const filtered = Object.values(filters).some(Boolean) || Boolean(needle);

  const card = (post: any, withTime = true) => (
    <button key={post.id} type="button" className={`${ss.card} ${ss[post.status] || ''}`} onClick={() => setOpen(post)}
      draggable={view === 'calendar' && canMove(post)} onDragEnd={() => { setDragging(null); setOver(''); }}
      onDragStart={(e) => { e.dataTransfer.effectAllowed = 'move'; e.dataTransfer.setData('text/plain', post.title); setDragging(post); }}
      aria-label={`${post.title}, ${statusLabel(post.status, approvalOn)}${post.scheduled_at ? `, ${formatWhen(post.scheduled_at)}` : ''}${overdueIds.has(post.id) ? ', date passed' : ''}`}
      title={`${post.title}, ${statusLabel(post.status, approvalOn)}`}>
      <span className={ss.cardTop}>
        {withTime && post.scheduled_at
          ? <time>{new Date(post.scheduled_at).toLocaleTimeString(undefined, { hour: '2-digit', minute: '2-digit' })}</time>
          : <span className={`badge ${statusClass(post.status)}`}>{statusLabel(post.status, approvalOn)}</span>}
        <PlatformMarks platforms={platformsOf(post)} />
      </span>
      <span className={ss.cardTitle}>{post.title}</span>
      {withTime && post.scheduled_at && (
        <span className={`${ss.cardStatus} ${overdueIds.has(post.id) ? ss.late : ''}`}>
          {overdueIds.has(post.id) ? 'Date passed' : statusLabel(post.status, approvalOn)}
        </span>
      )}
    </button>
  );

  return (
    <div className="stack">
      <SocialNav />
      <div className="page-head">
        <div>
          <h1>Social planner</h1>
          <p className="muted">Plan and approve posts here. Connected accounts post by themselves at the time you set. For the rest, we remind you and you post.</p>
        </div>
        {overview.can_edit && accounts.length > 0 && <button className="primary" onClick={() => newOn()}><Icon name="plus" size={16} />New post</button>}
      </div>
      <ErrorNotice message={error} onRetry={refresh} />

      {accounts.length === 0 ? (
        <div className="card">
          <EmptyState icon="social" title="Add your accounts to start planning"
            line="Connect the company's accounts, or list the ones you post to by hand. Then plan posts for each one here."
            action={{ label: 'Add accounts', href: '/dashboard/social/accounts' }} />
        </div>
      ) : (
        <>
          {overdue.length > 0 || waiting > 0 || noDate > 0 ? (
            <section className={ss.attention} aria-labelledby="social-attention">
              <h2 id="social-attention">Needs attention</h2>
              <ul>
                {overdue.slice(0, 3).map((post) => (
                  <li key={post.id}>
                    <span className="badge overdue">Date passed</span>
                    <button type="button" className="link" onClick={() => setOpen(post)}>{post.title}</button>
                    <span className="muted">was due {formatWhen(post.scheduled_at)}, not marked posted</span>
                  </li>
                ))}
                {overdue.length > 3 && <li className="muted">{overdue.length - 3} more in this view with a date that passed</li>}
                {waiting > 0 && (
                  <li>
                    <span className="badge needs_approval">Approval</span>
                    <button type="button" className="link" onClick={() => setFilter('status', 'needs_approval')}>
                      {waiting} {waiting === 1 ? 'post is' : 'posts are'} waiting for approval
                    </button>
                  </li>
                )}
                {noDate > 0 && (
                  <li>
                    <span className="badge due">No date</span>
                    <button type="button" className="link" onClick={() => setFilter('status', 'approved')}>
                      {noDate} {approvalOn ? 'approved' : 'ready'} {noDate === 1 ? 'post needs' : 'posts need'} a date
                    </button>
                  </li>
                )}
              </ul>
            </section>
          ) : (
            <p className={ss.allClear}><Icon name="check" size={16} /> Nothing overdue, waiting for sign-off or missing a date.</p>
          )}
          <div className="stats">
            {approvalOn && <Stat label="Needs approval" value={counts.needs_approval || 0} tone={waiting ? 'warn' : undefined} note={waiting ? 'Waiting for sign-off' : 'All signed off'} />}
            <Stat label="Scheduled" value={counts.scheduled || 0} tone={overdue.length ? 'bad' : undefined}
              note={overdue.length ? `${overdue.length} past their date in this view` : 'None past their date'} />
            <Stat label={approvalOn ? 'Approved, no date' : 'Ready, no date'} value={counts.approved || 0} tone={noDate ? 'warn' : undefined} note={noDate ? 'Give these a date' : 'Nothing waiting'} />
            <Stat label="Drafts" value={counts.draft || 0} />
            <Stat label="Posted" value={counts.posted || 0} tone={counts.posted ? 'good' : undefined} />
          </div>
        </>
      )}

      <div className="card">
        <div className={ss.toolbar}>
          <Segmented label="View" value={view} onChange={setView}
            options={[{ value: 'calendar', label: 'Calendar' }, { value: 'list', label: 'List' }]} />
          <p className="sr-only" role="status" aria-live="polite">
            {loadingPosts ? 'Loading posts' : `${shown.length} ${shown.length === 1 ? 'post' : 'posts'} shown`}
          </p>
          <div className="report-filters">
            <label className={ss.search}>Search
              <input type="search" value={search} onChange={(e) => setSearch(e.target.value)} placeholder="Title or campaign" />
            </label>
            <label>Campaign
              <select value={filters.campaign} onChange={(e) => setFilter('campaign', e.target.value)}>
                <option value="">All</option>
                {overview.campaigns.map((name: string) => <option key={name} value={name}>{name}</option>)}
              </select>
            </label>
            <label>Tag
              <select value={filters.tag} onChange={(e) => setFilter('tag', e.target.value)}>
                <option value="">All</option>
                {overview.tags.map((tag: string) => <option key={tag} value={tag}>#{tag}</option>)}
              </select>
            </label>
            <label>Account
              <select value={filters.account_id} onChange={(e) => setFilter('account_id', e.target.value)}>
                <option value="">All</option>
                {accounts.map((account) => <option key={account.id} value={account.id}>{PLATFORMS[account.platform].name} · {account.handle}</option>)}
              </select>
            </label>
          </div>
        </div>
        <div className={ss.statusBar}>
          <Segmented label="Status" value={filters.status} onChange={(value) => setFilter('status', value)} options={statusOptions} />
          {filtered && <button type="button" className="small ghost" onClick={clearFilters}>Clear filters</button>}
        </div>

        {view === 'calendar' ? (
          <>
            <div className={ss.monthBar}>
              <button className="icon-button" onClick={() => moveMonth(-1)} aria-label="Previous month"><Icon name="chevron-left" size={18} /></button>
              <button className="icon-button" onClick={() => moveMonth(1)} aria-label="Next month"><Icon name="chevron-right" size={18} /></button>
              <h2 aria-live="polite">{month.toLocaleDateString(undefined, { month: 'long', year: 'numeric' })}</h2>
              <button className="small" onClick={() => setMonth(new Date(new Date().getFullYear(), new Date().getMonth(), 1))}>This month</button>
            </div>
            <ul className={ss.legend} aria-label="Status colours, also written on each post">
              {STATUSES.filter((status) => approvalOn || status !== 'needs_approval').map((status) => (
                <li key={status} className={ss[status]}><i />{statusLabel(status, approvalOn)}</li>
              ))}
            </ul>
            {!loadingPosts && filtered && shown.length === 0 && undated.length === 0 && (
              <EmptyState compact icon="search" title="No posts match these filters this month" line="Try another search, campaign, tag or status."
                action={{ label: 'Clear filters', onClick: clearFilters }} />
            )}
            <div className={ss.calendar} aria-busy={loadingPosts || undefined}>
              {WEEKDAYS.map((name) => <div key={name} className={ss.weekday} aria-hidden="true">{name}</div>)}
              {monthGrid(month).map((date) => {
                const key = dayKey(date);
                const items = byDay.get(key) || [];
                const other = date.getMonth() !== month.getMonth();
                return (
                  <div key={key} className={`${ss.day} ${other ? ss.other : ''} ${key === today ? ss.today : ''} ${key < today ? ss.past : ''} ${dragging && over === key ? ss.dropHere : ''}`}
                    onDragOver={(e) => { if (!dragging || key < today) return; e.preventDefault(); if (over !== key) setOver(key); }}
                    onDrop={(e) => { e.preventDefault(); drop(date); }}>
                    <div className={ss.dayHead}>
                      <span className={ss.date}>
                        <span aria-hidden="true">{date.getDate()}</span>
                        <span className="sr-only">{date.toLocaleDateString(undefined, { weekday: 'long', day: 'numeric', month: 'long' })}{key === today ? ', today' : ''}</span>
                      </span>
                      <span className={ss.dayName} aria-hidden="true">{date.toLocaleDateString(undefined, { weekday: 'short' })}{key === today ? ' · Today' : ''}</span>
                      {overview.can_edit && accounts.length > 0 && (
                        <button className={ss.add} onClick={() => newOn(date)} aria-label={`New post on ${date.toLocaleDateString()}`}><Icon name="plus" size={14} /></button>
                      )}
                    </div>
                    {items.slice(0, 4).map((post) => card(post))}
                    {items.length > 4 && <button type="button" className={`link ${ss.more}`} onClick={() => setView('list')}>{items.length - 4} more in the list view</button>}
                  </div>
                );
              })}
            </div>
            {undated.filter((post) => !needle || `${post.title || ''} ${post.campaign || ''}`.toLowerCase().includes(needle)).length > 0 && (
              <div className={ss.undated}>
                <h3>No date yet</h3>
                <div className={ss.undatedList}>
                  {undated.filter((post) => !needle || `${post.title || ''} ${post.campaign || ''}`.toLowerCase().includes(needle)).map((post) => card(post, false))}
                </div>
              </div>
            )}
          </>
        ) : loadingPosts && posts.length === 0 ? (
          <SkeletonTable rows={5} columns={4} />
        ) : shown.length === 0 ? (
          filtered
            ? <EmptyState compact icon="search" title="No posts match these filters" line="Try another search, campaign, tag or status." action={{ label: 'Clear filters', onClick: clearFilters }} />
            : <EmptyState compact icon="social" title="No posts yet" line="Plan your first post. It can wait as a draft until you're ready."
                action={overview.can_edit && accounts.length > 0 ? { label: 'New post', onClick: () => newOn() } : undefined} />
        ) : (
          <div className="table-wrap" aria-busy={loadingPosts || undefined}>
            <table>
              <thead><tr><th>When</th><th>Post</th><th className={ss.hideSm}>Accounts</th><th className={ss.hideSm}>Campaign</th><th className={ss.hideSm}>Looked after by</th><th>Status</th></tr></thead>
              <tbody>
                {shown.map((post) => (
                  <tr key={post.id} onClick={() => setOpen(post)} style={{ cursor: 'pointer' }}>
                    <td className={ss.when}>
                      {formatWhen(post.scheduled_at)}
                      {overdueIds.has(post.id) && <span className="badge overdue">Date passed</span>}
                    </td>
                    <td className="wrap"><button className="link" onClick={(e) => { e.stopPropagation(); setOpen(post); }}>{post.title}</button></td>
                    <td className={ss.hideSm}>
                      {post.targets.length === 0 ? <span className="muted">None yet</span> : (
                        <span className={ss.postCell}>
                          {post.targets.map((target: any) => (
                            <span key={target.id || target.platform} title={`${PLATFORMS[target.platform].name}${target.posted_at ? ', posted' : ''}`} style={{ opacity: target.posted_at ? 1 : 0.7 }}>
                              <PlatformMark platform={target.platform} />
                              <span className="sr-only">{target.posted_at ? ' posted' : ' not posted yet'}</span>
                            </span>
                          ))}
                        </span>
                      )}
                    </td>
                    <td className={ss.hideSm}>{post.campaign || <span className="muted">None</span>}</td>
                    <td className={ss.hideSm}>{memberName(overview.members, post.assigned_to)}</td>
                    <td><span className={`badge ${statusClass(post.status)}`}>{statusLabel(post.status, approvalOn)}</span></td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
        )}
      </div>


      {open && !editing && (
        <PostView post={open} overview={overview} onClose={close} onChanged={refresh}
          onEdit={() => setEditing({ post: open })} />
      )}
      {editing && (
        <PostForm overview={overview} accounts={accounts} post={editing.post} startDate={editing.startDate}
          onClose={() => setEditing(null)}
          onSaved={async (saved) => {
            await refresh();
            setOpen(await api.get(`/api/social-media/posts/${saved.id}`).catch(() => null));
          }} />
      )}
    </div>
  );
}
