import { useRouter } from 'next/router';
import { FormEvent, ReactNode, useCallback, useEffect, useState } from 'react';
import AppShell from '@/components/AppShell';
import Drawer from '@/components/Drawer';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import { ListFilter, Pill, Stat, Tabs, confirmDelete, hasText, openRow, when } from '@/components/GovKit';
import HrNav from '@/components/HrNav';
import Icon from '@/components/Icon';
import Modal from '@/components/Modal';
import { SkeletonStats, SkeletonTable, SkeletonText } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import g from '@/styles/governance.module.css';

// Staff requests: the internal desk for IT, building and facilities, HR and finance questions. Everyone raises and
// follows their own requests. The desk team works a queue with due times from the per-priority targets in settings,
// a thread with replies and internal notes, and a rating once the request is resolved.
export default function Requests() {
  return <AppShell><RequestsApp /></AppShell>;
}

type Role = 'admin' | 'agent' | 'staff';
type Person = { id: string; name: string; role: string; is_me: boolean };
type Request = {
  id: string; number: number; category: string; title: string; description: string | null; priority: string; location: string | null;
  status: string; requester_id: string; requester: string | null; assignee_id: string | null; assignee: string | null;
  due_at: string | null; overdue: boolean; first_response_at: string | null; resolved_at: string | null; closed_at: string | null;
  rating: number | null; rating_comment: string | null; created_at: string; updated_at: string;
  mine: boolean; assigned_to_me: boolean; my_role: 'admin' | 'agent' | 'requester'; comments: number;
};
type ThreadItem = { id: string; kind: 'comment' | 'change'; internal: boolean; body: string; by: string | null; by_requester: boolean; mine: boolean; created_at: string };
type Detail = Request & {
  thread: ThreadItem[];
  can: { work: boolean; note: boolean; reply: boolean; reopen: boolean; close: boolean; rate: boolean; delete: boolean };
};
type Targets = { urgent: number; high: number; normal: number; low: number };
type CategorySetting = { category: string; label: string; assignee_id: string | null; assignee: string | null; team_ids: string[]; team: string[] };
type Stats = {
  open: number; unassigned: number; overdue: number; mine: number; resolved_30d: number;
  avg_resolve_hours_30d: number | null; avg_rating_30d: number | null; rated_30d: number;
};
type Overview = {
  role: Role; me: string; now: string; my_categories: string[]; mine: Request[]; queue: Request[]; stats: Stats | null;
  settings: { targets: Targets; categories: CategorySetting[] }; people: Person[]; can: { settings: boolean; delete: boolean };
};

const CATEGORY: Record<string, string> = {
  it_hardware: 'IT hardware', software_access: 'Software and access', facilities: 'Building and facilities',
  hr_question: 'HR question', finance_question: 'Finance question', other: 'Other'
};
const CATEGORY_HINT: Record<string, string> = {
  it_hardware: 'Laptops, screens, phones, printers',
  software_access: 'Logins, licences, new apps, permissions',
  facilities: 'Heating, lights, cleaning, repairs, furniture',
  hr_question: 'Leave, contracts, policies, payslips',
  finance_question: 'Expenses, purchase orders, invoices',
  other: 'Anything else'
};
const PRIORITY: Record<string, string> = { low: 'Low', normal: 'Normal', high: 'High', urgent: 'Urgent' };
const STATUS: Record<string, string> = { new: 'New', in_progress: 'In progress', waiting: 'Waiting on requester', resolved: 'Resolved', closed: 'Closed' };
const STATUS_TONE: Record<string, 'good' | 'warn' | 'bad' | 'info' | 'muted'> = { new: 'info', in_progress: 'info', waiting: 'warn', resolved: 'good', closed: 'muted' };
const PRIORITY_TONE: Record<string, 'good' | 'warn' | 'bad' | 'info' | 'muted'> = { low: 'muted', normal: 'muted', high: 'warn', urgent: 'bad' };
const OPEN = ['new', 'in_progress', 'waiting'];

type View = 'open' | 'mine' | 'unassigned' | 'overdue' | 'done' | 'all';
const TITLE = 'Staff requests';
const LINE = 'Ask for help with IT, the building, HR or finance, and follow it through. The desk team sees the queue and works to a due time for each priority.';

const hoursText = (h: number) => (h % 24 === 0 ? `${h / 24} ${h / 24 === 1 ? 'day' : 'days'}` : `${h} ${h === 1 ? 'hour' : 'hours'}`);
const durationText = (hours: number | null | undefined) => {
  if (hours === null || hours === undefined) return '-';
  if (hours < 1) return `${Math.max(1, Math.round(hours * 60))} min`;
  if (hours < 48) return `${Math.round(hours * 10) / 10} h`;
  return `${Math.round((hours / 24) * 10) / 10} days`;
};
// "Due in 3 h", "2 days late". Waiting, resolved and closed requests are not counted as late.
const dueText = (r: Pick<Request, 'due_at' | 'status'>) => {
  if (!r.due_at || !OPEN.includes(r.status)) return '';
  const hours = (new Date(r.due_at).getTime() - Date.now()) / 3600000;
  const span = (h: number) => (h < 1 ? `${Math.max(1, Math.round(h * 60))} min` : h < 48 ? `${Math.round(h)} h` : `${Math.round(h / 24)} days`);
  if (r.status === 'waiting') return 'Paused, waiting on requester';
  return hours >= 0 ? `Due in ${span(hours)}` : `${span(-hours)} late`;
};

function Page({ actions, children }: { actions?: ReactNode; children: ReactNode }) {
  return (
    <div className="stack">
      <HrNav />
      <div className="page-head">
        <div>
          <h1>{TITLE}</h1>
          <p className="muted">{LINE}</p>
        </div>
        {actions && <div className={g.actions}>{actions}</div>}
      </div>
      {children}
    </div>
  );
}

function RequestsApp() {
  const router = useRouter();
  const [data, setData] = useState<Overview | null>(null);
  const [error, setError] = useState('');
  const [tab, setTab] = useState<'queue' | 'mine'>('queue');
  const [openId, setOpenId] = useState<string | null>(null);
  const [adding, setAdding] = useState(false);
  const [settings, setSettings] = useState(false);
  const [q, setQ] = useState('');
  const [view, setView] = useState<View>('open');
  const [category, setCategory] = useState('');
  const [version, setVersion] = useState(0);

  const load = useCallback(async () => {
    try {
      setData(await rpc<Overview>('hr', 'desk_overview'));
      setError('');
    } catch (err: any) {
      setError(err.message);
    }
  }, []);
  useEffect(() => { load(); }, [load]);
  useEffect(() => {
    if (typeof router.query.id === 'string') setOpenId(router.query.id);
  }, [router.query.id]);
  const reload = () => { load(); setVersion((v) => v + 1); };

  if (!data) {
    return (
      <Page>
        {error
          ? <ErrorNotice title="Requests didn’t load" message={error} onRetry={load} />
          : <div className="stack" role="status" aria-label="Loading requests"><SkeletonStats count={4} /><SkeletonTable rows={5} columns={6} /></div>}
      </Page>
    );
  }

  const desk = data.role !== 'staff';
  const shownTab = desk ? tab : 'mine';
  const found = data.queue.find((r) => r.id === openId) || data.mine.find((r) => r.id === openId) || null;
  const closeDrawer = () => { setOpenId(null); if (router.query.id) router.replace('/dashboard/hr/requests', undefined, { shallow: true }); };
  const actions = (
    <>
      {data.can.settings && <button onClick={() => setSettings(true)}><Icon name="settings" size={16} /> Settings</button>}
      <button className="primary always" onClick={() => setAdding(true)}><Icon name="plus" size={16} /> New request</button>
    </>
  );

  return (
    <Page actions={actions}>
      {desk && (
        <Tabs<'queue' | 'mine'> value={shownTab} onChange={setTab}
          options={[{ id: 'queue', label: `Queue (${data.stats?.open ?? 0} open)` }, { id: 'mine', label: `My requests (${data.mine.length})` }]} />
      )}
      {shownTab === 'queue' && data.stats
        ? <Queue data={data} q={q} setQ={setQ} view={view} setView={setView} category={category} setCategory={setCategory} onOpen={setOpenId} />
        : <MyRequests rows={data.mine} onOpen={setOpenId} onNew={() => setAdding(true)} />}

      <Drawer open={!!openId} width={680} onClose={closeDrawer}
        title={found ? `Request ${found.number}` : 'Request'}
        subtitle={found ? found.title : undefined}>
        {openId && <RequestDetail key={`${openId}-${version}`} id={openId} people={data.people} onChanged={reload}
          onGone={() => { closeDrawer(); reload(); }} />}
      </Drawer>

      {adding && (
        <NewRequest targets={data.settings.targets} onClose={() => setAdding(false)}
          onSaved={(id) => { setAdding(false); setTab('mine'); reload(); setOpenId(id); }} />
      )}
      {data.can.settings && (
        <Drawer open={settings} width={680} onClose={() => setSettings(false)} title="Request desk settings"
          subtitle="Who picks up each category, and how fast each priority should be dealt with">
          {settings && <SettingsForm data={data} onClose={() => setSettings(false)} onSaved={() => { setSettings(false); reload(); }} />}
        </Drawer>
      )}
    </Page>
  );
}

function Queue({ data, q, setQ, view, setView, category, setCategory, onOpen }: {
  data: Overview; q: string; setQ: (v: string) => void; view: View; setView: (v: View) => void;
  category: string; setCategory: (v: string) => void; onOpen: (id: string) => void;
}) {
  const s = data.stats!;
  const inView = (r: Request, v: View) => v === 'all' || (v === 'open' ? OPEN.includes(r.status)
    : v === 'mine' ? OPEN.includes(r.status) && r.assigned_to_me
    : v === 'unassigned' ? OPEN.includes(r.status) && !r.assignee_id
    : v === 'overdue' ? r.overdue : !OPEN.includes(r.status));
  const matching = data.queue.filter((r) => (!category || r.category === category)
    && hasText(q, r.number, r.title, r.description, r.requester, r.assignee, r.location, CATEGORY[r.category]));
  const shown = matching.filter((r) => inView(r, view));
  const count = (v: View) => matching.filter((r) => inView(r, v)).length;
  const scope = data.role === 'admin' ? 'every category' : data.my_categories.length
    ? data.my_categories.map((c) => CATEGORY[c].toLowerCase()).join(', ') : 'requests given to you';

  return (
    <>
      <div className="stats">
        <Stat label="Open" value={s.open} note={s.mine ? `${s.mine} given to you` : 'None given to you'} />
        <Stat label="Unassigned" value={s.unassigned} tone={s.unassigned ? 'warn' : undefined} note={s.unassigned ? 'Waiting for someone to pick up' : 'Everything has an owner'} />
        <Stat label="Overdue" value={s.overdue} tone={s.overdue ? 'bad' : 'good'} note={s.overdue ? 'Past the due time' : 'On time'} />
        <Stat label="Average time to resolve" value={durationText(s.avg_resolve_hours_30d)}
          note={s.resolved_30d ? `${s.resolved_30d} resolved in 30 days${s.avg_rating_30d ? `, rated ${s.avg_rating_30d} of 5` : ''}` : 'Nothing resolved in 30 days'} />
      </div>

      <div className="card table-wrap">
        {data.queue.length === 0 ? (
          <EmptyState icon="inbox" tone="done" title="The queue is empty"
            line={`New requests for ${scope} show up here.`} />
        ) : (
          <>
            <div style={{ display: 'flex', flexWrap: 'wrap', gap: 'var(--s-3)', alignItems: 'center' }}>
              <div style={{ flex: '1 1 320px', minWidth: 0 }}>
                <ListFilter<View> q={q} onQ={setQ} placeholder="Search requests" value={view} onChange={setView} shown={shown.length} noun="requests"
                  options={[{ value: 'open', label: `Open (${count('open')})` }, { value: 'mine', label: `Mine (${count('mine')})` },
                    { value: 'unassigned', label: `Unassigned (${count('unassigned')})` }, { value: 'overdue', label: `Overdue (${count('overdue')})` },
                    { value: 'done', label: `Done (${count('done')})` }, { value: 'all', label: `All (${count('all')})` }]} />
              </div>
              <select aria-label="Category" value={category} onChange={(e) => setCategory(e.target.value)}>
                <option value="">All categories</option>
                {Object.entries(CATEGORY).map(([k, v]) => <option key={k} value={k}>{v}</option>)}
              </select>
            </div>
            {shown.length === 0 ? (
              <EmptyState compact icon="inbox" title="No requests match" line="Try another search or filter."
                action={{ label: 'Clear filters', onClick: () => { setQ(''); setView('all'); setCategory(''); } }} />
            ) : (
              <table>
                <thead><tr><th>Ref</th><th>Request</th><th>Category</th><th>Priority</th><th>Assignee</th><th>Due</th><th>Status</th></tr></thead>
                <tbody>
                  {shown.map((r) => (
                    <tr key={r.id} {...openRow(() => onOpen(r.id))}>
                      <td><strong>{r.number}</strong></td>
                      <td className="wrap">{r.title}<div className="muted small">{r.requester || 'Someone who left'}{r.location ? `, ${r.location}` : ''}</div></td>
                      <td>{CATEGORY[r.category]}</td>
                      <td><Pill tone={PRIORITY_TONE[r.priority]}>{PRIORITY[r.priority]}</Pill></td>
                      <td>{r.assignee || <span className="muted">Unassigned</span>}</td>
                      <td>{r.overdue ? <span className={g.bad}><Icon name="warn" size={12} /> {dueText(r)}</span> : dueText(r) || <span className="muted">{r.resolved_at ? `Resolved ${when(r.resolved_at)}` : '-'}</span>}</td>
                      <td><Pill tone={STATUS_TONE[r.status]}>{STATUS[r.status]}</Pill></td>
                    </tr>
                  ))}
                </tbody>
              </table>
            )}
          </>
        )}
        <p className="muted small">
          {data.role === 'admin' ? 'Owners and admins see every request. Desk agents see their categories and the requests given to them. Requesters see their own, without internal notes.'
            : `You see requests for ${scope}, and any given to you.`}
        </p>
      </div>
    </>
  );
}

function MyRequests({ rows, onOpen, onNew }: { rows: Request[]; onOpen: (id: string) => void; onNew: () => void }) {
  return (
    <div className="card table-wrap">
      <h2 style={{ marginTop: 0 }}>My requests</h2>
      {rows.length === 0 ? (
        <EmptyState icon="inbox" title="No requests yet" line="Need a new laptop, a login, a repair or an answer from HR or finance? Raise a request and the right team picks it up."
          action={{ label: 'New request', onClick: onNew }} />
      ) : (
        <table>
          <thead><tr><th>Ref</th><th>Request</th><th>Category</th><th>Looked after by</th><th>Status</th><th>Updated</th></tr></thead>
          <tbody>
            {rows.map((r) => (
              <tr key={r.id} {...openRow(() => onOpen(r.id))}>
                <td><strong>{r.number}</strong></td>
                <td className="wrap">{r.title}{r.comments > 0 && <div className="muted small">{r.comments} {r.comments === 1 ? 'message' : 'messages'}</div>}</td>
                <td>{CATEGORY[r.category]}</td>
                <td>{r.assignee || <span className="muted">The {CATEGORY[r.category].toLowerCase()} team</span>}</td>
                <td><Pill tone={STATUS_TONE[r.status]}>{r.status === 'waiting' ? 'Waiting on you' : STATUS[r.status]}</Pill>
                  {r.status === 'resolved' && !r.rating && <div className="muted small">Rate it</div>}
                  {r.rating && <div className="muted small">Rated {r.rating} of 5</div>}
                </td>
                <td>{when(r.updated_at)}</td>
              </tr>
            ))}
          </tbody>
        </table>
      )}
      <p className="muted small">Only you and the desk team see your requests.</p>
    </div>
  );
}

function RequestDetail({ id, people, onChanged, onGone }: { id: string; people: Person[]; onChanged: () => void; onGone: () => void }) {
  const [data, setData] = useState<Detail | null>(null);
  const [error, setError] = useState('');
  const [message, setMessage] = useState('');
  const [internal, setInternal] = useState(false);
  const [editing, setEditing] = useState(false);
  const [rating, setRating] = useState(0);
  const [ratingNote, setRatingNote] = useState('');
  const { busy, run } = useSubmit();

  const load = useCallback(async () => {
    try { setData(await rpc<Detail>('hr', 'desk_get', { p_id: id })); setError(''); } catch (err: any) { setError(err.message); }
  }, [id]);
  useEffect(() => { load(); }, [load]);

  const act = (work: () => Promise<unknown>, done?: string) => run(async () => {
    try { await work(); if (done) toast.success(done); await load(); onChanged(); }
    catch (err: any) { toast.error('That didn’t work', { detail: err.message }); }
  });

  if (error) return <ErrorNotice message={error} onRetry={load} />;
  if (!data) return <div role="status" aria-label="Loading"><SkeletonText lines={6} /></div>;
  const due = dueText(data);
  const setStatus = (status: string, done: string) => act(() => rpc('hr', 'desk_set_status', { p_id: data.id, p_status: status }), done);
  const send = (e: FormEvent) => {
    e.preventDefault();
    if (!message.trim()) return;
    const asNote = data.can.note && internal;
    act(async () => {
      await rpc('hr', 'desk_comment', { p_id: data.id, p_body: message, p_internal: asNote });
      setMessage('');
    }, asNote ? 'Internal note added' : 'Reply sent');
  };
  const remove = () => {
    if (!confirmDelete(`request ${data.number} and its thread`)) return;
    run(async () => {
      try { await rpc('hr', 'desk_delete', { p_id: data.id }); toast.success(`Request ${data.number} deleted`); onGone(); }
      catch (err: any) { toast.error('Couldn’t delete it', { detail: err.message }); }
    });
  };

  return (
    <div>
      <div className={g.section}>
        <h4>{data.title}<span><Pill tone={STATUS_TONE[data.status]}>{STATUS[data.status]}</Pill></span></h4>
        {data.description ? <p className={g.text}>{data.description}</p> : <p className="muted small" style={{ margin: 0 }}>No description.</p>}
        <dl className={g.kv}>
          <div><dt>Category</dt><dd>{CATEGORY[data.category]}</dd></div>
          <div><dt>Priority</dt><dd>{PRIORITY[data.priority]}</dd></div>
          {data.location && <div><dt>Location</dt><dd>{data.location}</dd></div>}
          <div><dt>Raised by</dt><dd>{data.requester || 'Someone who left'}, {when(data.created_at)}</dd></div>
          <div><dt>Looked after by</dt><dd>{data.assignee || <span className="muted">Not assigned yet</span>}</dd></div>
          {due && <div><dt>Due</dt><dd className={data.overdue ? g.bad : ''}>{due} ({when(data.due_at)})</dd></div>}
          {data.resolved_at && <div><dt>Resolved</dt><dd>{when(data.resolved_at)}</dd></div>}
          {data.closed_at && <div><dt>Closed</dt><dd>{when(data.closed_at)}</dd></div>}
          {data.rating && <div><dt>Rating</dt><dd>{data.rating} of 5{data.rating_comment ? `, "${data.rating_comment}"` : ''}</dd></div>}
        </dl>
      </div>

      {data.can.work && (
        <div className={g.section}>
          <h4>Work on it</h4>
          <div className="form-grid">
            <label>Status
              <select value={data.status} disabled={busy} onChange={(e) => setStatus(e.target.value, `Status changed to ${STATUS[e.target.value].toLowerCase()}`)}>
                {Object.entries(STATUS).map(([k, v]) => <option key={k} value={k}>{v}</option>)}
              </select>
            </label>
            <label>Assignee
              <select value={data.assignee_id || ''} disabled={busy}
                onChange={(e) => act(() => rpc('hr', 'desk_assign', { p_id: data.id, p_user: e.target.value || null }), e.target.value ? 'Assigned' : 'Unassigned')}>
                <option value="">Unassigned</option>
                {people.map((p) => <option key={p.id} value={p.id}>{p.name}{p.is_me ? ' (you)' : ''}</option>)}
                {data.assignee_id && !people.some((p) => p.id === data.assignee_id) && <option value={data.assignee_id}>{data.assignee || 'Someone who left'}</option>}
              </select>
            </label>
          </div>
          <div className={g.actions}>
            {!data.assigned_to_me && OPEN.includes(data.status) && (
              <button className="small" disabled={busy} onClick={() => act(() => rpc('hr', 'desk_assign', { p_id: data.id, p_user: people.find((p) => p.is_me)?.id || null }), 'It’s yours')}>Take it</button>
            )}
            {data.status !== 'waiting' && OPEN.includes(data.status) && <button className="small" disabled={busy} onClick={() => setStatus('waiting', 'Waiting on the requester')}>Waiting on requester</button>}
            {OPEN.includes(data.status) && <button className="small primary" disabled={busy} onClick={() => setStatus('resolved', `Request ${data.number} resolved`)}><Icon name="check" size={14} /> Resolve</button>}
            {data.status === 'resolved' && <button className="small" disabled={busy} onClick={() => setStatus('closed', 'Closed')}>Close</button>}
            <button className="small" disabled={busy} onClick={() => setEditing(true)}>Edit</button>
            {data.can.delete && <button className="small danger" disabled={busy} onClick={remove}>Delete</button>}
          </div>
        </div>
      )}

      {data.my_role === 'requester' && (data.can.reopen || data.can.close) && (
        <div className={g.section}>
          <div className={g.actions}>
            <span className="muted small">{data.status === 'resolved' ? 'Is it sorted? Close it, or reopen it if the problem is back.' : 'No longer needed? You can close it.'}</span>
            {data.can.reopen && <button className="small" disabled={busy} onClick={() => setStatus('in_progress', 'Reopened')}>Reopen</button>}
            {data.can.close && <button className="small" disabled={busy} onClick={() => setStatus('closed', 'Closed')}>Close it</button>}
          </div>
        </div>
      )}

      {data.can.rate && (
        <div className={g.section}>
          <h4>{data.rating ? 'Your rating' : 'How did we do?'}</h4>
          <div className={g.actions} role="radiogroup" aria-label="Rating from 1 to 5">
            {[1, 2, 3, 4, 5].map((n) => (
              <button key={n} type="button" role="radio" aria-checked={(rating || data.rating) === n}
                className={`small ${(rating || data.rating || 0) >= n ? 'primary' : ''}`} onClick={() => setRating(n)}
                aria-label={`${n} of 5`}><Icon name="star" size={14} /> {n}</button>
            ))}
          </div>
          {rating > 0 && (
            <form className={g.fields} onSubmit={(e) => { e.preventDefault(); act(() => rpc('hr', 'desk_rate', { p_id: data.id, p_rating: rating, p_comment: ratingNote }), 'Thanks for the rating'); }}>
              <label>Anything to add (optional)<input maxLength={2000} value={ratingNote} onChange={(e) => setRatingNote(e.target.value)} /></label>
              <div className="form-actions"><button className="primary small" disabled={busy}>Send rating</button></div>
            </form>
          )}
        </div>
      )}

      <div className={g.section}>
        <h4>Thread<span className="muted small">{data.can.note ? 'Internal notes are never shown to the requester' : 'Messages between you and the desk team'}</span></h4>
        {data.thread.length === 0 ? <p className="muted small" style={{ margin: 0 }}>No messages yet.</p> : (
          <ul className={g.list}>
            {data.thread.map((t) => t.kind === 'change' ? (
              <li key={t.id}><span className="muted small">{t.body} · {t.by || 'Someone'} · {when(t.created_at)}</span></li>
            ) : (
              <li key={t.id} style={t.internal ? { background: 'var(--sunken)', borderRadius: 'var(--r-md)', padding: '10px 12px' } : undefined}>
                <div className={g.grow}>
                  <span className="small"><strong>{t.by || 'Someone'}</strong>{t.by_requester ? ' (requester)' : ''}{t.internal && <> <Pill tone="warn">Internal note</Pill></>}</span>
                  <span style={{ whiteSpace: 'pre-wrap' }}>{t.body}</span>
                  <span className="muted small">{when(t.created_at)}</span>
                </div>
              </li>
            ))}
          </ul>
        )}
        {data.can.reply ? (
          <form onSubmit={send} className={g.fields}>
            <label>{data.can.note && internal ? 'Internal note' : data.can.note ? 'Reply to the requester' : 'Reply'}
              <textarea maxLength={10000} value={message} onChange={(e) => setMessage(e.target.value)}
                placeholder={data.can.note && internal ? 'Only the desk team sees this' : data.can.note ? 'The requester gets an alert' : 'Add details or answer a question'} />
            </label>
            <div className="form-actions">
              {data.can.note && (
                <label style={{ display: 'flex', gap: 8, alignItems: 'center', marginRight: 'auto' }}>
                  <input type="checkbox" checked={internal} onChange={(e) => setInternal(e.target.checked)} /> Internal note
                </label>
              )}
              <button className="primary small" disabled={busy || !message.trim()}>{data.can.note && internal ? 'Add note' : 'Send'}</button>
            </div>
          </form>
        ) : <p className="muted small" style={{ margin: 0 }}>This request is closed. Raise a new one if you still need help.</p>}
      </div>

      {editing && <EditRequest item={data} onClose={() => setEditing(false)} onSaved={() => { setEditing(false); load(); onChanged(); }} />}
    </div>
  );
}

function RequestFields({ form, set }: { form: { category: string; priority: string; title: string; location: string; description: string }; set: (k: string, v: string) => void }) {
  return (
    <>
      <div className="form-grid">
        <label>Category
          <select value={form.category} onChange={(e) => set('category', e.target.value)}>
            {Object.entries(CATEGORY).map(([k, v]) => <option key={k} value={k}>{v}</option>)}
          </select>
          <span className="muted small">{CATEGORY_HINT[form.category]}</span>
        </label>
        <label>Priority
          <select value={form.priority} onChange={(e) => set('priority', e.target.value)}>
            {Object.entries(PRIORITY).map(([k, v]) => <option key={k} value={k}>{v}</option>)}
          </select>
        </label>
      </div>
      <label>Title<input required maxLength={200} value={form.title} onChange={(e) => set('title', e.target.value)} placeholder="For example, laptop will not charge" /></label>
      <label>Location<input maxLength={200} value={form.location} onChange={(e) => set('location', e.target.value)} placeholder="Building, floor, room or desk" /></label>
      <label>Description<textarea maxLength={10000} value={form.description} onChange={(e) => set('description', e.target.value)}
        placeholder="What is wrong or what you need, since when, and anything you have tried" /></label>
    </>
  );
}

function NewRequest({ targets, onClose, onSaved }: { targets: Targets; onClose: () => void; onSaved: (id: string) => void }) {
  const [form, setForm] = useState({ category: 'it_hardware', priority: 'normal', title: '', location: '', description: '' });
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const set = (k: string, v: string) => setForm((now) => ({ ...now, [k]: v }));
  const submit = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      try {
        const made = await rpc<{ id: string; number: number; assignee: string | null }>('hr', 'desk_submit', { p_data: form });
        toast.success(`Request ${made.number} sent`, { detail: made.assignee ? `${made.assignee} will look after it.` : `The ${CATEGORY[form.category].toLowerCase()} team will pick it up.` });
        onSaved(made.id);
      } catch (err: any) { setError(err.message); }
    });
  };
  return (
    <Modal title="New request" onClose={onClose}>
      <form onSubmit={submit} className={g.fields}>
        <RequestFields form={form} set={set} />
        <p className="muted small" style={{ margin: 0 }}>
          The desk aims to deal with {PRIORITY[form.priority].toLowerCase()} priority requests within {hoursText(targets[form.priority as keyof Targets])}.
          {form.priority === 'urgent' ? ' Use urgent only when work has stopped or someone is at risk.' : ''}
        </p>
        {error && <ErrorNotice message={error} />}
        <div className="form-actions"><button type="button" onClick={onClose}>Cancel</button><button className="primary" disabled={busy || !form.title.trim()}>Send request</button></div>
      </form>
    </Modal>
  );
}

function EditRequest({ item, onClose, onSaved }: { item: Detail; onClose: () => void; onSaved: () => void }) {
  const [form, setForm] = useState({ category: item.category, priority: item.priority, title: item.title, location: item.location || '', description: item.description || '' });
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const set = (k: string, v: string) => setForm((now) => ({ ...now, [k]: v }));
  const submit = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      try {
        await rpc('hr', 'desk_update', { p_id: item.id, p_data: form });
        toast.success('Request saved', form.priority !== item.priority ? { detail: 'The due time moved to match the new priority.' } : undefined);
        onSaved();
      } catch (err: any) { setError(err.message); }
    });
  };
  return (
    <Modal title={`Edit request ${item.number}`} onClose={onClose}>
      <form onSubmit={submit} className={g.fields}>
        <RequestFields form={form} set={set} />
        {form.category !== item.category && <p className="muted small" style={{ margin: 0 }}>The assignee stays the same. Change it after saving if the request should move to another team.</p>}
        {error && <ErrorNotice message={error} />}
        <div className="form-actions"><button type="button" onClick={onClose}>Cancel</button><button className="primary" disabled={busy || !form.title.trim()}>Save</button></div>
      </form>
    </Modal>
  );
}

function SettingsForm({ data, onClose, onSaved }: { data: Overview; onClose: () => void; onSaved: () => void }) {
  const [targets, setTargets] = useState<Targets>(data.settings.targets);
  const [cats, setCats] = useState<CategorySetting[]>(data.settings.categories);
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const setCat = (category: string, patch: Partial<CategorySetting>) => setCats((now) => now.map((c) => (c.category === category ? { ...c, ...patch } : c)));
  const toggleTeam = (c: CategorySetting, user: string) =>
    setCat(c.category, { team_ids: c.team_ids.includes(user) ? c.team_ids.filter((u) => u !== user) : [...c.team_ids, user] });

  const submit = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      try {
        const result = await rpc<{ warnings: string[] }>('hr', 'desk_save_settings', {
          p_data: { targets, categories: cats.map((c) => ({ category: c.category, assignee_id: c.assignee_id || null, team_ids: c.team_ids })) }
        });
        if (result.warnings.length) toast.info('Settings saved', { detail: result.warnings.join(' ') });
        else toast.success('Settings saved');
        onSaved();
      } catch (err: any) { setError(err.message); }
    });
  };

  return (
    <form onSubmit={submit}>
      <div className={g.section}>
        <h4>Due time for each priority<span className="muted small">In hours from when the request is raised</span></h4>
        <div className="form-grid">
          {(['urgent', 'high', 'normal', 'low'] as const).map((p) => (
            <label key={p}>{PRIORITY[p]}
              <input type="number" min={1} max={2000} required value={targets[p]}
                onChange={(e) => setTargets({ ...targets, [p]: Number(e.target.value) })} />
              <span className="muted small">{targets[p] > 0 ? hoursText(targets[p]) : ''}</span>
            </label>
          ))}
        </div>
        <p className="muted small" style={{ margin: 0 }}>Changes apply to new requests and to requests whose priority changes. Time waiting on the requester is not counted as late.</p>
      </div>

      {cats.map((c) => (
        <div className={g.section} key={c.category}>
          <h4>{c.label}<span className="muted small">{CATEGORY_HINT[c.category]}</span></h4>
          <label>Default person
            <select value={c.assignee_id || ''} onChange={(e) => setCat(c.category, { assignee_id: e.target.value || null })}>
              <option value="">No one, leave it in the team queue</option>
              {data.people.map((p) => <option key={p.id} value={p.id}>{p.name}{p.is_me ? ' (you)' : ''}</option>)}
            </select>
          </label>
          <fieldset style={{ border: 0, margin: 0, padding: 0 }}>
            <legend className="small" style={{ marginBottom: 4 }}>Team (sees and works these requests)</legend>
            <div style={{ display: 'flex', flexWrap: 'wrap', gap: '6px 16px' }}>
              {data.people.map((p) => (
                <label key={p.id} className="small" style={{ display: 'flex', gap: 6, alignItems: 'center' }}>
                  <input type="checkbox" checked={c.team_ids.includes(p.id)} onChange={() => toggleTeam(c, p.id)} /> {p.name}
                </label>
              ))}
            </div>
          </fieldset>
          {!c.assignee_id && c.team_ids.length === 0 && <p className={`small ${g.warn}`} style={{ margin: 0 }}>No one set. Only owners and admins will see these requests.</p>}
        </div>
      ))}

      {error && <ErrorNotice message={error} />}
      <div className="form-actions"><button type="button" onClick={onClose}>Cancel</button><button className="primary" disabled={busy}>Save settings</button></div>
    </form>
  );
}
