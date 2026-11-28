// SOPs and how-tos (migration 1632). Built on the knowledge base: published SOPs are knowledge base pages,
// every publish keeps the previous version, and editors can restore one. Adds owner, category, linked module,
// drafts only editors see, a review date with an overdue list, and staff acknowledgements. Rules only, no AI.
import Link from 'next/link';
import { FormEvent, ReactNode, useEffect, useRef, useState } from 'react';
import AppShell from '@/components/AppShell';
import { confirmDialog } from '@/components/ConfirmDialog';
import DocsEditor, { EditorHandle } from '@/components/DocsEditor';
import DocsNav from '@/components/DocsNav';
import { cleanHtml } from '@/components/DocsUi';
import Drawer from '@/components/Drawer';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import { ListFilter, Meter, Person, PersonSelect, Pill, Stat, day, openRow, todayIso, when } from '@/components/GovKit';
import Modal from '@/components/Modal';
import { SkeletonText } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';
import { ALL_PRODUCTS } from '@/lib/nav';
import useSubmit from '@/lib/useSubmit';
import d from '@/styles/docs.module.css';
import g from '@/styles/governance.module.css';

export default function Sops() {
  return <AppShell><SopsApp /></AppShell>;
}

type Sop = {
  id: string; page_id: string | null; title: string; status: 'draft' | 'published' | 'trash'; has_changes: boolean;
  category: string; owner_id: string | null; owner: string | null; module: string | null; requires_ack: boolean;
  review_by: string | null; overdue: boolean; version: number | null; updated_at: string;
  mine: boolean | null; needed: number | null; acked: number | null;
};
type ListData = { can_edit: boolean; sops: Sop[]; people: Person[]; pages: { id: string; title: string }[] };
type Detail = {
  id: string; page_id: string | null; status: Sop['status']; can_edit: boolean; category: string; owner_id: string | null; owner: string | null;
  module: string | null; requires_ack: boolean; review_by: string | null; last_reviewed_at: string | null; last_reviewed_by: string | null;
  title: string; body_html: string | null; version: number | null; published_at: string | null; published_by: string | null;
  draft: { title: string; body_html: string; by: string | null; at: string } | null;
  versions: { id: string; version: number; title: string; body_html: string; by: string | null; at: string }[];
  mine: boolean | null;
  acks: { user_id: string; name: string; role: string; acked_at: string | null; older_version: number | null }[] | null;
};
type View = 'all' | 'unread' | 'review' | 'draft';

const TITLE = 'SOPs and how-tos';
const LINE = 'Step-by-step guides your team follows. Every published version is kept, so know-how stays when people move on.';
const CATEGORIES = ['General', 'Operations', 'Customer service', 'Sales', 'Finance', 'People', 'IT', 'Health and safety', 'Onboarding', 'How-to', 'Checklist'];
const MODULES = ALL_PRODUCTS.filter((p) => !p.alias).map((p) => ({ key: p.key, name: p.name, path: p.path }));
const moduleOf = (key: string | null) => MODULES.find((m) => m.key === key);

function SopsApp() {
  const [data, setData] = useState<ListData | null>(null);
  const [off, setOff] = useState(false);
  const [error, setError] = useState('');
  const [q, setQ] = useState('');
  const [view, setView] = useState<View>('all');
  const [openId, setOpenId] = useState<string | null>(null);
  const [editing, setEditing] = useState<Detail | 'new' | null>(null);

  const load = async (query = q) => {
    try {
      setData(await rpc<ListData>('docs', 'sop_list', { p_query: query.trim() || null }));
      setError('');
    } catch (err: any) {
      // Before migration 1632 is applied the function does not exist: say so plainly instead of showing an error
      if (err?.status === 501) setOff(true); else setError(err.message);
    }
  };
  useEffect(() => {
    const timer = setTimeout(() => load(q), q ? 300 : 0);
    return () => clearTimeout(timer);
  }, [q]);

  const head = (actions?: ReactNode) => (
    <>
      <DocsNav />
      <div className="page-head">
        <div><h1>{TITLE}</h1><p className="muted">{LINE}</p></div>
        {actions}
      </div>
    </>
  );

  if (off) return <div className={`stack ${d.page}`}>{head()}<EmptyState icon="docs" title="Not switched on yet" line="SOPs and how-tos will appear here once they are switched on for your company." /></div>;
  if (!data) return <div className={`stack ${d.page}`}>{head()}{error ? <ErrorNotice message={error} onRetry={() => load()} /> : <div className="card" role="status" aria-label="Loading"><SkeletonText lines={6} /></div>}</div>;

  const canEdit = data.can_edit;
  const live = data.sops.filter((s) => s.status === 'published');
  const unread = live.filter((s) => s.mine === false);
  const overdue = live.filter((s) => s.overdue);
  const drafts = data.sops.filter((s) => s.status === 'draft' || s.has_changes);
  const inView = (s: Sop, v: View) => v === 'all' || (v === 'unread' ? s.status === 'published' && s.mine === false : v === 'review' ? s.overdue : s.status === 'draft' || s.has_changes);
  const shown = data.sops.filter((s) => inView(s, view));
  const count = (v: View) => data.sops.filter((s) => inView(s, v)).length;
  const options: { value: View; label: string }[] = [
    { value: 'all', label: `All (${count('all')})` },
    { value: 'unread', label: `For you to read (${count('unread')})` },
    ...(canEdit ? [{ value: 'review' as View, label: `Review overdue (${count('review')})` }, { value: 'draft' as View, label: `Drafts (${count('draft')})` }] : [])
  ];

  return (
    <div className={`stack ${d.page}`}>
      {head(canEdit ? <button className="primary" onClick={() => setEditing('new')}>New SOP</button> : undefined)}
      <ErrorNotice message={error} onRetry={() => load()} />

      <div className="stats">
        <Stat label="Published" value={live.length} note={canEdit ? `${drafts.length} with drafts` : undefined} />
        <Stat label="For you to read" value={unread.length} tone={unread.length ? 'warn' : 'good'} note={unread.length ? 'Open one to read and tick it' : 'You are up to date'} />
        {canEdit && <Stat label="Review overdue" value={overdue.length} tone={overdue.length ? 'bad' : 'good'} note="Past their review date" />}
      </div>

      <div className="card table-wrap">
        {data.sops.length === 0 && !q ? (
          <EmptyState icon="docs" title="No SOPs yet" line="Write down how a job is done, step by step. Start with the tasks only one person knows."
            action={canEdit ? { label: 'New SOP', onClick: () => setEditing('new') } : undefined} />
        ) : (
          <>
            <ListFilter<View> q={q} onQ={setQ} placeholder="Search titles and text" value={view} onChange={setView} options={options} shown={shown.length} noun="SOPs" />
            {shown.length === 0 ? (
              <EmptyState compact icon="docs" title="No SOPs match" line="Try another search or filter." action={{ label: 'Clear filters', onClick: () => { setQ(''); setView('all'); } }} />
            ) : (
              <table>
                <thead><tr><th>SOP</th><th>Owner</th><th>Version</th><th>Read by</th><th>Review by</th><th>Status</th></tr></thead>
                <tbody>
                  {shown.map((s) => (
                    <tr key={s.id} {...openRow(() => setOpenId(s.id))}>
                      <td className="wrap"><strong>{s.title}</strong><div className="muted small">{s.category}{s.module ? ` · ${moduleOf(s.module)?.name || s.module}` : ''}{s.has_changes ? ' · draft changes not published' : ''}</div></td>
                      <td>{s.owner || <span className="muted">No owner</span>}</td>
                      <td className="num">{s.version ?? '-'}</td>
                      <td style={{ minWidth: 130 }}>
                        {s.status !== 'published' || !s.requires_ack ? <span className="muted small">{s.requires_ack ? 'After publishing' : 'Not needed'}</span>
                          : s.needed !== null ? <><Meter pct={s.needed ? ((s.acked || 0) / s.needed) * 100 : 0} label="Read" /><span className="muted small">{s.acked} of {s.needed}{s.mine === false ? ' · not you yet' : ''}</span></>
                            : s.mine ? <Pill tone="good">You read it</Pill> : <Pill tone="warn">Not yet</Pill>}
                      </td>
                      <td>{s.review_by ? <span className={s.overdue ? g.bad : ''}>{day(s.review_by)}</span> : '-'}</td>
                      <td><Pill tone={s.status === 'published' ? 'good' : s.status === 'draft' ? 'info' : 'muted'}>{s.status === 'published' ? 'Published' : s.status === 'draft' ? 'Draft' : 'In trash'}</Pill></td>
                    </tr>
                  ))}
                </tbody>
              </table>
            )}
          </>
        )}
      </div>

      <Drawer open={!!openId} title={data.sops.find((s) => s.id === openId)?.title || ''} width={680} onClose={() => setOpenId(null)}>
        {openId && <SopDetail id={openId} onEdit={setEditing} onChanged={() => load()} onGone={() => { setOpenId(null); load(); }} />}
      </Drawer>

      {editing && <SopForm sop={editing === 'new' ? null : editing} people={data.people} pages={data.pages}
        onClose={() => setEditing(null)} onSaved={(id) => { setEditing(null); load(); setOpenId(null); setTimeout(() => setOpenId(id), 0); }} />}
    </div>
  );
}

function SopDetail({ id, onEdit, onChanged, onGone }: { id: string; onEdit: (s: Detail) => void; onChanged: () => void; onGone: () => void }) {
  const [data, setData] = useState<Detail | null>(null);
  const [error, setError] = useState('');
  const [shownVersion, setShownVersion] = useState<string>('current');
  const [showDraft, setShowDraft] = useState(false);
  const [nextReview, setNextReview] = useState('');
  const { busy, run } = useSubmit();

  const load = () => rpc<Detail>('docs', 'sop_get', { p_sop: id }).then((x) => { setData(x); setError(''); }).catch((err) => setError(err.message));
  useEffect(() => { setData(null); setShownVersion('current'); setShowDraft(false); load(); }, [id]);
  const refresh = () => { load(); onChanged(); };

  const act = (fn: () => Promise<void>) => run(async () => {
    try { await fn(); } catch (err: any) { toast.error('That didn’t work', { detail: err.message }); }
  });

  if (error) return <ErrorNotice message={error} onRetry={load} />;
  if (!data) return <div role="status" aria-label="Loading"><SkeletonText lines={6} /></div>;

  const old = data.versions.find((v) => v.id === shownVersion);
  const mod = moduleOf(data.module);
  const unread = (data.acks || []).filter((a) => !a.acked_at);
  const overdue = data.status === 'published' && !!data.review_by && data.review_by < todayIso();

  const acknowledge = () => act(async () => {
    const v = await rpc<number>('docs', 'sop_acknowledge', { p_sop: id });
    toast.success('Thanks, marked as read', { detail: `Version ${v}` });
    refresh();
  });
  const publish = () => act(async () => {
    const res = await rpc<{ version: number }>('docs', 'sop_publish', { p_sop: id });
    toast.success(`Version ${res.version} published`, { detail: data.requires_ack ? 'Staff are asked to read the new version.' : undefined });
    setShowDraft(false);
    refresh();
  });
  const discard = () => act(async () => {
    if (!(await confirmDialog(data.page_id ? 'Throw away the draft changes? The published version stays as it is.' : 'Delete this draft SOP? It was never published.'))) return;
    const res = await rpc<string>('docs', 'sop_discard', { p_sop: id });
    toast.success(res === 'deleted' ? 'Draft deleted' : 'Draft changes thrown away');
    if (res === 'deleted') onGone(); else refresh();
  });
  const restore = (rev: Detail['versions'][number]) => act(async () => {
    if (!(await confirmDialog(`Bring back version ${rev.version} as the newest version? The current text is kept in the history.`, { confirmLabel: 'Restore' }))) return;
    await rpc('docs', 'sop_restore', { p_sop: id, p_revision: rev.id });
    toast.success(`Version ${rev.version} restored`);
    setShownVersion('current');
    refresh();
  });
  const reviewed = () => act(async () => {
    const next = await rpc<string>('docs', 'sop_reviewed', { p_sop: id, p_next: nextReview || null });
    toast.success('Marked as reviewed', { detail: `Next review ${day(next)}` });
    setNextReview('');
    refresh();
  });

  return (
    <div>
      <p className="muted small" style={{ marginTop: 0 }}>
        {data.category}
        {mod ? <> · <Link href={mod.path}>{mod.name}</Link></> : data.module ? ` · ${data.module}` : ''}
        {' · '}{data.owner ? `Owner: ${data.owner}` : 'No owner'}
        {data.version ? ` · version ${data.version}` : ' · not published yet'}
      </p>

      {data.status === 'trash' && <p className="notice">This SOP’s page is in the knowledge base Trash. Restore it there to show it to staff again.</p>}

      {data.status === 'published' && data.requires_ack && data.mine === false && (
        <div className={g.section}>
          <p className="notice" style={{ margin: 0 }}>Please read version {data.version} below, then tick that you have read it.</p>
          <div><button className="primary always" disabled={busy} onClick={acknowledge}>I have read this</button></div>
        </div>
      )}

      {data.can_edit && data.draft && (
        <div className={g.section}>
          <h4>Draft{data.draft.by ? <span className="muted small">by {data.draft.by}, {when(data.draft.at)}</span> : null}</h4>
          <span className="muted small">{data.page_id ? 'These changes are not published. Staff still see the published version.' : 'Not published yet. Only editors can see it.'}</span>
          <div className={g.actions}>
            <button className="small" onClick={() => setShowDraft(!showDraft)}>{showDraft ? 'Hide draft' : 'Show draft'}</button>
            <button className="small" disabled={busy} onClick={discard}>{data.page_id ? 'Discard changes' : 'Delete draft'}</button>
            <button className="primary small" disabled={busy} onClick={publish}>Publish {data.version ? `version ${data.version + 1}` : ''}</button>
          </div>
          {showDraft && <><strong>{data.draft.title}</strong><div className={d.prose} dangerouslySetInnerHTML={{ __html: cleanHtml(data.draft.body_html) }} /></>}
        </div>
      )}

      {data.page_id && (
        <div className={g.section}>
          <h4>
            {old ? `Version ${old.version}` : `Version ${data.version} (current)`}
            {data.versions.length > 0 && (
              <select value={shownVersion} onChange={(e) => setShownVersion(e.target.value)} aria-label="Show version">
                <option value="current">Version {data.version} (current)</option>
                {data.versions.map((v) => <option key={v.id} value={v.id}>Version {v.version}, {day(v.at)}</option>)}
              </select>
            )}
          </h4>
          <span className="muted small">
            {old ? `Saved ${when(old.at)}${old.by ? ` by ${old.by}` : ''}` : `Published ${when(data.published_at)}${data.published_by ? ` by ${data.published_by}` : ''}`}
          </span>
          {old && old.title !== data.title && <strong>{old.title}</strong>}
          <div className={d.prose} dangerouslySetInnerHTML={{ __html: cleanHtml(old ? old.body_html : data.body_html || '') }} />
          {old && data.can_edit && <div className={g.actions}><button className="small" disabled={busy} onClick={() => restore(old)}>Restore version {old.version}</button></div>}
        </div>
      )}

      {data.can_edit && data.page_id && (
        <div className={g.section}>
          <h4>Review</h4>
          <span className="muted small">
            {data.review_by ? <>Review by <span className={overdue ? g.bad : ''}>{day(data.review_by)}</span>{overdue ? ' (overdue)' : ''}</> : 'No review date'}
            {data.last_reviewed_at ? `. Last reviewed ${day(data.last_reviewed_at)}${data.last_reviewed_by ? ` by ${data.last_reviewed_by}` : ''}.` : ''}
          </span>
          <div className={g.actions}>
            <label className="small">Next review <input type="date" min={todayIso()} value={nextReview} onChange={(e) => setNextReview(e.target.value)} aria-label="Next review date" /></label>
            <button className="small" disabled={busy} onClick={reviewed}>Mark reviewed</button>
          </div>
          <span className="muted small">Leave the date empty to review again in a year.</span>
        </div>
      )}

      {data.acks && (
        <div className={g.section}>
          <h4>Read by, version {data.version}<span className="muted small">{data.acks.length - unread.length} of {data.acks.length}</span></h4>
          <ul className={g.list}>
            {data.acks.map((a) => (
              <li key={a.user_id}>
                <div className={g.grow}><strong>{a.name}</strong>
                  {a.acked_at ? <span className="muted small">Read {day(a.acked_at)}</span> : a.older_version ? <span className="muted small">Read version {a.older_version}, not this one</span> : null}
                </div>
                {a.acked_at ? <Pill tone="good">Read</Pill> : <Pill tone="warn">Not yet</Pill>}
              </li>
            ))}
          </ul>
          <span className="muted small">Only people with a login can tick. A new version asks everyone again.</span>
        </div>
      )}

      {data.can_edit && (
        <div className={g.actions} style={{ marginTop: 16 }}>
          <button onClick={() => onEdit(data)}>Edit</button>
          {data.page_id && <Link className="button" href={{ pathname: '/dashboard/docs/knowledge', query: { page: data.page_id } }}>Open in knowledge base</Link>}
        </div>
      )}
    </div>
  );
}

function SopForm({ sop, people, pages, onClose, onSaved }: {
  sop: Detail | null; people: Person[]; pages: { id: string; title: string }[]; onClose: () => void; onSaved: (id: string) => void;
}) {
  const editor = useRef<EditorHandle>(null);
  const [from, setFrom] = useState('');
  const [form, setForm] = useState({
    title: sop ? (sop.draft?.title ?? sop.title) : '',
    category: sop?.category || 'General',
    owner_id: sop ? sop.owner_id || '' : people.find((p) => p.is_me)?.id || '',
    module: sop?.module || '',
    review_by: sop?.review_by || '',
    requires_ack: sop?.requires_ack ?? true
  });
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const set = (k: keyof typeof form, v: any) => setForm((now) => ({ ...now, [k]: v }));
  const initial = sop ? (sop.draft?.body_html ?? sop.body_html ?? '') : '';

  const submit = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      try {
        const meta = { category: form.category, owner_id: form.owner_id || null, module: form.module || null, review_by: form.review_by || null, requires_ack: form.requires_ack };
        const payload = from ? { ...meta, page_id: from } : { ...meta, title: form.title, body_html: editor.current?.html() ?? initial };
        const id = await rpc<string>('docs', 'sop_save', { p_sop: sop?.id || null, p_data: payload });
        toast.success(from ? 'SOP added' : 'Draft saved', { detail: from ? 'The page is now tracked as an SOP.' : 'Publish it from the SOP when it is ready.' });
        onSaved(id);
      } catch (err: any) { setError(err.message); }
    });
  };

  return (
    <Modal title={sop ? 'Edit SOP' : 'New SOP'} onClose={onClose}>
      <form onSubmit={submit} className={g.fields}>
        {!sop && pages.length > 0 && (
          <label>Start from
            <select value={from} onChange={(e) => setFrom(e.target.value)}>
              <option value="">A blank SOP</option>
              {pages.map((p) => <option key={p.id} value={p.id}>Knowledge base page: {p.title}</option>)}
            </select>
          </label>
        )}
        {!from && <label>Title<input required maxLength={200} value={form.title} onChange={(e) => set('title', e.target.value)} placeholder="For example: Opening the shop in the morning" /></label>}
        <div className="form-grid">
          <label>Category
            <input list="sop-categories" maxLength={60} value={form.category} onChange={(e) => set('category', e.target.value)} />
            <datalist id="sop-categories">{CATEGORIES.map((c) => <option key={c} value={c} />)}</datalist>
          </label>
          <PersonSelect people={people} value={form.owner_id} onChange={(v) => set('owner_id', v)} />
          <label>Linked module
            <select value={form.module} onChange={(e) => set('module', e.target.value)}>
              <option value="">None</option>
              {MODULES.map((m) => <option key={m.key} value={m.key}>{m.name}</option>)}
            </select>
          </label>
          <label>Review by<input type="date" value={form.review_by} onChange={(e) => set('review_by', e.target.value)} /></label>
        </div>
        <label className={g.check}><input type="checkbox" checked={form.requires_ack} onChange={(e) => set('requires_ack', e.target.checked)} /> Staff must tick that they have read it</label>
        {!from && (
          <div>
            <span className="small">Steps{sop?.page_id ? ' (changes stay a draft until you publish them)' : ''}</span>
            <DocsEditor ref={editor} initial={initial} label="SOP text" />
          </div>
        )}
        {error && <ErrorNotice message={error} />}
        <div className="form-actions"><button type="button" onClick={onClose}>Cancel</button><button className="primary" disabled={busy}>{from ? 'Add as SOP' : 'Save draft'}</button></div>
      </form>
    </Modal>
  );
}
