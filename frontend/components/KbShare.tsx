import type React from 'react';
import { FormEvent, useEffect, useState } from 'react';
import { DocsIcon, ago } from '@/components/DocsUi';
import Drawer from '@/components/Drawer';
import EmptyState from '@/components/EmptyState';
import Icon from '@/components/Icon';
import { SkeletonText } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { formatDate } from '@/lib/api';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import d from '@/styles/docs.module.css';

// Sharing, permissions and page structure for the knowledge base (migration 8474):
// public read-only links, "who can edit" restrictions, owner + verification, copy, archive,
// drag-and-drop tree moves, space home + permissions, and the recently updated feed.

type Member = { id: string; email: string; role: string; is_me: boolean };
type ShareLink = { id: string; token: string; include_children: boolean; expires_at: string | null; created_at: string; created_by: string | null; opens: number; last_opened_at: string | null; active: boolean };
export type PageAccess = {
  mode: 'inherit' | 'own'; roles: string[]; users: string[];
  source: { id: string; title: string; roles: string[]; users: string[] } | null;
  can_edit: boolean; owner_id: string | null; owner: string | null;
  review_status: 'none' | 'verified' | 'needs_review'; review_due: string | null;
  verified_by: string | null; verified_at: string | null; archived_at: string | null;
};
type Activity = { id: string; title: string; icon: string; space_id: string | null; version: number; updated_at: string; action: 'created' | 'updated' | 'archived'; who: string | null };
type SpaceOverview = {
  id: string; name: string; icon: string; description: string; view_roles: string[]; edit_roles: string[]; home_page_id: string | null;
  home: { id: string; title: string; icon: string } | null; pages: number; archived: number;
  contributors: { name: string | null; pages: number }[]; can_manage: boolean; recent: Activity[];
};
type ArchivedPage = { id: string; title: string; icon: string; archived_at: string; archived_by: string | null };

const ROLE_NAMES: Record<string, string> = { admin: 'Admins', accountant: 'Accountants', viewer: 'Viewers' };
const shareUrl = (token: string) => `${typeof window === 'undefined' ? '' : window.location.origin}/kb/share/${token}`;
const tomorrow = () => new Date(Date.now() + 86400000).toISOString().slice(0, 10);
const inMonths = (n: number) => { const t = new Date(); t.setMonth(t.getMonth() + n); return t.toISOString().slice(0, 10); };

function useMembers() {
  const [members, setMembers] = useState<Member[]>([]);
  useEffect(() => { rpc<Member[]>('docs', 'members').then(setMembers).catch(() => setMembers([])); }, []);
  return members;
}

const toggle = <T,>(list: T[], item: T) => (list.includes(item) ? list.filter((x) => x !== item) : [...list, item]);

// ---------- badge shown next to the page title ----------

export function VerifyBadge({ access }: { access: PageAccess | null }) {
  if (!access) return null;
  if (access.archived_at) return <span className={`${d.flag} ${d.flagWarn}`}><DocsIcon name="folder" size={12} /> Archived {formatDate(access.archived_at)}</span>;
  if (access.review_status === 'verified') {
    return <span className={d.flag} title={access.verified_by ? `Verified by ${access.verified_by}` : undefined}><Icon name="check" size={12} /> Verified{access.review_due ? ` until ${formatDate(access.review_due)}` : ''}</span>;
  }
  if (access.review_status === 'needs_review') return <span className={`${d.flag} ${d.flagWarn}`}><Icon name="warn" size={12} /> Needs review</span>;
  return null;
}

// ---------- page tools: share, restrictions, owner/verify, copy, archive ----------

export function KbPageTools({ pageId, pageTitle, hasChildren, canEdit, onChanged, onGo }: {
  pageId: string; pageTitle: string; hasChildren: boolean; canEdit: boolean;
  onChanged: () => void | Promise<void>; onGo: (id: string | null) => void;
}) {
  const [access, setAccess] = useState<PageAccess | null>(null);
  const [panel, setPanel] = useState<'' | 'share' | 'restrict' | 'verify' | 'copy'>('');
  const { busy, run } = useSubmit();

  const load = () => rpc<PageAccess>('docs', 'kb_restrict_get', { p_page: pageId }).then(setAccess).catch(() => setAccess(null));
  useEffect(() => { setAccess(null); setPanel(''); load(); }, [pageId]);

  const archive = (on: boolean) => run(async () => {
    try {
      const res = await rpc<{ pages: number }>('docs', 'kb_archive', { p_page: pageId, p_on: on });
      toast.success(on ? 'Page archived' : 'Page brought back', { detail: res.pages > 1 ? `${res.pages} pages` : pageTitle });
      await load();
      await onChanged();
    } catch (err: any) {
      toast.error(on ? 'Not archived' : 'Not brought back', { detail: err.message });
    }
  });

  const editable = canEdit && !!access?.can_edit;
  return (
    <>
      <div className={d.inlineActions} style={{ flexWrap: 'wrap' }}>
        <VerifyBadge access={access} />
        {access?.owner && <span className="muted small">Owner: {access.owner}</span>}
        {access && (access.mode === 'own' || access.source) && (access.source?.roles.length || access.source?.users.length) ? (
          <span className="muted small"><DocsIcon name="lock" size={12} /> Edit restricted{access.source && access.source.id !== pageId ? ` by "${access.source.title}"` : ''}</span>
        ) : null}
        {canEdit && access && !access.can_edit && <span className="muted small">You can read this page but not edit it.</span>}
        {editable && <button type="button" className="small" onClick={() => setPanel('share')}><DocsIcon name="link" size={14} /> Share link</button>}
        {editable && <button type="button" className="small" onClick={() => setPanel('restrict')}><DocsIcon name="lock" size={14} /> Restrictions</button>}
        {editable && <button type="button" className="small" onClick={() => setPanel('verify')}><Icon name="check" size={14} /> Owner and review</button>}
        {canEdit && <button type="button" className="small" onClick={() => setPanel('copy')}><DocsIcon name="layers" size={14} /> Copy</button>}
        {editable && (access?.archived_at
          ? <button type="button" className="small" disabled={busy} onClick={() => archive(false)}>Bring back from archive</button>
          : <button type="button" className="small" disabled={busy} onClick={() => archive(true)}><DocsIcon name="folder" size={14} /> Archive</button>)}
      </div>
      <ShareDrawer open={panel === 'share'} pageId={pageId} pageTitle={pageTitle} hasChildren={hasChildren} onClose={() => setPanel('')} />
      {access && <RestrictDrawer open={panel === 'restrict'} pageId={pageId} access={access} onClose={() => setPanel('')} onSaved={(a) => { setAccess(a); onChanged(); }} />}
      {access && <VerifyDrawer open={panel === 'verify'} pageId={pageId} access={access} onClose={() => setPanel('')} onSaved={setAccess} />}
      <CopyDrawer open={panel === 'copy'} pageId={pageId} pageTitle={pageTitle} hasChildren={hasChildren} onClose={() => setPanel('')}
        onCopied={async (id) => { setPanel(''); await onChanged(); onGo(id); }} />
    </>
  );
}

function ShareDrawer({ open, pageId, pageTitle, hasChildren, onClose }: { open: boolean; pageId: string; pageTitle: string; hasChildren: boolean; onClose: () => void }) {
  const [links, setLinks] = useState<ShareLink[] | null>(null);
  const [children, setChildren] = useState(false);
  const [expires, setExpires] = useState('');
  const { busy, run } = useSubmit();

  const load = () => rpc<ShareLink[]>('docs', 'kb_share_list', { p_page: pageId }).then(setLinks).catch((err) => { toast.error(err.message); setLinks([]); });
  useEffect(() => { if (open) { setLinks(null); load(); } }, [open, pageId]);

  const copy = (token: string) => navigator.clipboard?.writeText(shareUrl(token)).then(() => toast.success('Link copied')).catch(() => toast.info(shareUrl(token)));

  const create = (event: FormEvent) => {
    event.preventDefault();
    return run(async () => {
      try {
        const res = await rpc<{ token: string }>('docs', 'kb_share_create', { p_page: pageId, p_children: children, p_expires: expires || null });
        copy(res.token);
        setExpires('');
        await load();
      } catch (err: any) {
        toast.error('No link made', { detail: err.message });
      }
    });
  };

  const revoke = (link: ShareLink) => run(async () => {
    try {
      await rpc('docs', 'kb_share_revoke', { p_link: link.id });
      toast.success('Link turned off', { detail: 'Anyone who opens it now sees that it has ended.' });
      await load();
    } catch (err: any) {
      toast.error(err.message);
    }
  });

  return (
    <Drawer open={open} title="Share a read-only link" subtitle={`Anyone with the link can read "${pageTitle}" without signing in.`} onClose={onClose}>
      <form className="stack" onSubmit={create}>
        {hasChildren && <label className={d.check}><input type="checkbox" checked={children} onChange={(e) => setChildren(e.target.checked)} /> Include the pages inside (pages with their own reader limits are left out)</label>}
        <label>Link ends on (optional)
          <input type="date" min={tomorrow()} max={inMonths(12)} value={expires} onChange={(e) => setExpires(e.target.value)} />
        </label>
        <div><button className="primary" disabled={busy}><DocsIcon name="link" size={15} /> Make a link and copy it</button></div>
      </form>
      <h3>Open links</h3>
      {!links ? <SkeletonText lines={3} /> : links.length === 0 ? <p className="muted">No open links for this page.</p> : (
        <ul className={d.versionList}>
          {links.map((link) => (
            <li key={link.id} style={{ flexWrap: 'wrap' }}>
              <span>
                <strong>{link.include_children ? 'Page and pages inside' : 'This page only'}</strong>
                <span className="muted small"> · made {ago(link.created_at)}{link.created_by ? ` by ${link.created_by}` : ''}
                  {link.expires_at ? ` · ${link.active ? 'ends' : 'ended'} ${formatDate(link.expires_at)}` : ' · no end date'} · opened {link.opens} {link.opens === 1 ? 'time' : 'times'}</span>
              </span>
              <span className={d.inlineActions}>
                {link.active && <button type="button" className="small" onClick={() => copy(link.token)}>Copy link</button>}
                <button type="button" className="small danger" disabled={busy} onClick={() => revoke(link)}>Turn off</button>
              </span>
            </li>
          ))}
        </ul>
      )}
      <p className="muted small">Pictures kept in your private files may not show on the shared page.</p>
    </Drawer>
  );
}

function RestrictDrawer({ open, pageId, access, onClose, onSaved }: { open: boolean; pageId: string; access: PageAccess; onClose: () => void; onSaved: (a: PageAccess) => void }) {
  const members = useMembers();
  const [mode, setMode] = useState(access.mode);
  const [roles, setRoles] = useState<string[]>(access.roles);
  const [users, setUsers] = useState<string[]>(access.users);
  const { busy, run } = useSubmit();
  useEffect(() => { if (open) { setMode(access.mode); setRoles(access.roles); setUsers(access.users); } }, [open, access]);

  const save = (event: FormEvent) => {
    event.preventDefault();
    return run(async () => {
      try {
        const res = await rpc<PageAccess>('docs', 'kb_restrict_set', { p_page: pageId, p_mode: mode, p_roles: roles, p_users: users });
        toast.success('Restrictions saved');
        onSaved(res);
        onClose();
      } catch (err: any) {
        toast.error('Not saved', { detail: err.message });
      }
    });
  };

  const inherited = access.source && access.source.id !== pageId ? access.source : null;
  const editors = members.filter((m) => m.role === 'admin' || m.role === 'accountant');
  return (
    <Drawer open={open} title="Who can edit this page" subtitle="Owners and admins can always edit. Who can read is set in the page editor." onClose={onClose}>
      <form className="stack" onSubmit={save}>
        <label className={d.check}><input type="radio" name="kb-edit-mode" checked={mode === 'inherit'} onChange={() => setMode('inherit')} />
          {inherited ? `Same as "${inherited.title}"` : 'Anyone who can edit the knowledge base'}</label>
        <label className={d.check}><input type="radio" name="kb-edit-mode" checked={mode === 'own'} onChange={() => setMode('own')} />
          Only the roles and people below (pages inside follow this unless they set their own)</label>
        {mode === 'own' && (
          <>
            <fieldset className="stack" style={{ border: 0, padding: 0, margin: 0 }}>
              <legend className="small muted">Roles</legend>
              {['admin', 'accountant'].map((r) => (
                <label key={r} className={d.check}><input type="checkbox" checked={roles.includes(r)} onChange={() => setRoles(toggle(roles, r))} /> {ROLE_NAMES[r]}</label>
              ))}
            </fieldset>
            <fieldset className="stack" style={{ border: 0, padding: 0, margin: 0 }}>
              <legend className="small muted">People</legend>
              {editors.length === 0 ? <p className="muted small">No one else can edit pages yet.</p> : editors.map((m) => (
                <label key={m.id} className={d.check}><input type="checkbox" checked={users.includes(m.id)} onChange={() => setUsers(toggle(users, m.id))} /> {m.is_me ? `${m.email} (you)` : m.email}</label>
              ))}
            </fieldset>
            {roles.length === 0 && users.length === 0 && <p className="muted small">Nothing picked: anyone who can edit may edit this page, and pages inside stop following the page above.</p>}
          </>
        )}
        <div className={d.inlineActions}><button className="primary" disabled={busy}>Save</button><button type="button" onClick={onClose}>Cancel</button></div>
      </form>
    </Drawer>
  );
}

function VerifyDrawer({ open, pageId, access, onClose, onSaved }: { open: boolean; pageId: string; access: PageAccess; onClose: () => void; onSaved: (a: PageAccess) => void }) {
  const members = useMembers();
  const [due, setDue] = useState(inMonths(6));
  const { busy, run } = useSubmit();

  const act = (action: string, extra: Record<string, unknown> = {}) => run(async () => {
    try {
      const res = await rpc<PageAccess>('docs', 'kb_verify_set', { p_page: pageId, p_action: action, ...extra });
      onSaved(res);
      toast.success(action === 'verify' ? 'Page verified' : action === 'owner' ? 'Owner changed' : action === 'clear' ? 'Status cleared' : 'Marked as needs review');
    } catch (err: any) {
      toast.error('Not saved', { detail: err.message });
    }
  });

  return (
    <Drawer open={open} title="Owner and review" subtitle="The owner is reminded in Updates when the review date passes." onClose={onClose}>
      <div className="stack">
        <label>Page owner
          <select value={access.owner_id || ''} disabled={busy} onChange={(e) => act('owner', { p_owner: e.target.value || null })}>
            <option value="">No owner</option>
            {members.map((m) => <option key={m.id} value={m.id}>{m.is_me ? `${m.email} (you)` : m.email}</option>)}
          </select>
        </label>
        <p style={{ margin: 0 }}>Status: <VerifyBadge access={{ ...access, archived_at: null }} />{access.review_status === 'none' && <span className="muted">Not verified</span>}
          {access.verified_by && access.verified_at && <span className="muted small"> · verified by {access.verified_by} on {formatDate(access.verified_at)}</span>}</p>
        <form className={d.inlineActions} onSubmit={(e) => { e.preventDefault(); act('verify', { p_due: due }); }}>
          <label>Review again by <input type="date" min={tomorrow()} max={inMonths(24)} value={due} onChange={(e) => setDue(e.target.value)} required /></label>
          <button className="primary" disabled={busy}><Icon name="check" size={15} /> Mark as verified</button>
        </form>
        <div className={d.inlineActions}>
          <button type="button" disabled={busy || access.review_status === 'needs_review'} onClick={() => act('needs_review')}>Mark as needs review</button>
          <button type="button" disabled={busy || access.review_status === 'none'} onClick={() => act('clear')}>Clear status</button>
        </div>
      </div>
    </Drawer>
  );
}

function CopyDrawer({ open, pageId, pageTitle, hasChildren, onClose, onCopied }: {
  open: boolean; pageId: string; pageTitle: string; hasChildren: boolean; onClose: () => void; onCopied: (id: string) => void;
}) {
  const [children, setChildren] = useState(false);
  const { busy, run } = useSubmit();
  const copy = (event: FormEvent) => {
    event.preventDefault();
    return run(async () => {
      try {
        const res = await rpc<{ id: string; pages: number }>('docs', 'kb_copy', { p_page: pageId, p_children: children });
        toast.success('Page copied', { detail: res.pages > 1 ? `${res.pages} pages` : undefined });
        onCopied(res.id);
      } catch (err: any) {
        toast.error('Not copied', { detail: err.message });
      }
    });
  };
  return (
    <Drawer open={open} title="Copy page" subtitle={`Makes "Copy of ${pageTitle}" next to the original. Comments and history are not copied.`} onClose={onClose}>
      <form className="stack" onSubmit={copy}>
        {hasChildren && <label className={d.check}><input type="checkbox" checked={children} onChange={(e) => setChildren(e.target.checked)} /> Copy the pages inside too</label>}
        <div className={d.inlineActions}><button className="primary" disabled={busy}>Copy</button><button type="button" onClick={onClose}>Cancel</button></div>
      </form>
    </Drawer>
  );
}

// ---------- archived pages ----------

export function ArchivedDrawer({ open, onClose, onChanged, onGo }: { open: boolean; onClose: () => void; onChanged: () => void | Promise<void>; onGo: (id: string) => void }) {
  const [list, setList] = useState<ArchivedPage[] | null>(null);
  const { busy, run } = useSubmit();
  const load = () => rpc<ArchivedPage[]>('docs', 'kb_archived_list').then(setList).catch((err) => { toast.error(err.message); setList([]); });
  useEffect(() => { if (open) { setList(null); load(); } }, [open]);

  const restore = (page: ArchivedPage) => run(async () => {
    try {
      await rpc('docs', 'kb_archive', { p_page: page.id, p_on: false });
      toast.success('Page brought back', { detail: page.title });
      await load();
      await onChanged();
    } catch (err: any) {
      toast.error('Not brought back', { detail: err.message });
    }
  });

  return (
    <Drawer open={open} title="Archived" subtitle="Archived pages are hidden from the page list but can still be read and brought back." onClose={onClose}>
      {!list ? <SkeletonText lines={4} /> : list.length === 0 ? <EmptyState compact icon="check" title="Nothing archived" line="Archive pages you no longer need day to day." /> : (
        <ul className={d.versionList}>
          {list.map((page) => (
            <li key={page.id}>
              <span aria-hidden="true">{page.icon || <DocsIcon name="file" size={16} />}</span>
              <button type="button" className={d.nameButton} onClick={() => { onGo(page.id); onClose(); }}>{page.title}</button>
              <span className="muted small">{ago(page.archived_at)}{page.archived_by ? ` by ${page.archived_by}` : ''}</span>
              <button type="button" className="small" disabled={busy} onClick={() => restore(page)}>Bring back</button>
            </li>
          ))}
        </ul>
      )}
    </Drawer>
  );
}

// ---------- recently updated feed ----------

const ACTION_TEXT: Record<Activity['action'], string> = { created: 'created', updated: 'updated', archived: 'archived' };

export function ActivityFeed({ spaceId, onGo, limit = 15, items }: { spaceId?: string | null; onGo: (id: string) => void; limit?: number; items?: Activity[] }) {
  const [list, setList] = useState<Activity[] | null>(items || null);
  useEffect(() => {
    if (items) { setList(items); return; }
    setList(null);
    rpc<Activity[]>('docs', 'kb_activity', { p_space: spaceId || null, p_limit: limit }).then(setList).catch(() => setList([]));
  }, [spaceId, limit, items]);
  return (
    <div className="card">
      <h3 style={{ marginTop: 0 }}>Recently updated</h3>
      {!list ? <SkeletonText lines={4} /> : list.length === 0 ? <p className="muted">No changes yet.</p> : (
        <ul className={d.versionList}>
          {list.map((a) => (
            <li key={a.id}>
              <span aria-hidden="true">{a.icon || <DocsIcon name="file" size={16} />}</span>
              <span style={{ minWidth: 0 }}>
                <strong>{a.who || 'Someone'}</strong> {ACTION_TEXT[a.action]}{' '}
                <button type="button" className={d.nameButton} onClick={() => onGo(a.id)}>{a.title}</button>
                {a.action === 'updated' && <span className="muted small"> · version {a.version}</span>}
              </span>
              <span className="muted">{ago(a.updated_at)}</span>
            </li>
          ))}
        </ul>
      )}
    </div>
  );
}

// ---------- space home: overview + permissions ----------

export function SpaceHome({ spaceId, pages, onGo }: { spaceId: string; pages: { id: string; title: string; space_id: string | null }[]; onGo: (id: string) => void }) {
  const [space, setSpace] = useState<SpaceOverview | null>(null);
  const [editing, setEditing] = useState(false);
  const [form, setForm] = useState({ description: '', home_page_id: '', view_roles: [] as string[], edit_roles: [] as string[] });
  const { busy, run } = useSubmit();

  const load = () => rpc<SpaceOverview>('docs', 'kb_space_overview', { p_space: spaceId }).then(setSpace).catch(() => setSpace(null));
  useEffect(() => { setSpace(null); setEditing(false); load(); }, [spaceId]);

  if (!space) return null;
  const startEdit = () => {
    setForm({ description: space.description, home_page_id: space.home_page_id || '', view_roles: space.view_roles, edit_roles: space.edit_roles });
    setEditing(true);
  };
  const save = (event: FormEvent) => {
    event.preventDefault();
    return run(async () => {
      try {
        setSpace(await rpc<SpaceOverview>('docs', 'kb_space_perms_save', { p_space: spaceId, p_data: form }));
        setEditing(false);
        toast.success('Space saved');
      } catch (err: any) {
        toast.error('Not saved', { detail: err.message });
      }
    });
  };
  const rolesText = (roles: string[], all: string) => (roles.length ? `Owners and ${roles.map((r) => ROLE_NAMES[r] || r).join(', ')}` : all);

  return (
    <div className="stack">
      <section className="card stack" aria-labelledby="kb-space-home">
        <div className={d.articleHead}>
          <div>
            <h2 id="kb-space-home" style={{ margin: 0 }}>{space.icon} {space.name}</h2>
            {space.description && <p className="muted" style={{ margin: '4px 0 0', whiteSpace: 'pre-wrap' }}>{space.description}</p>}
          </div>
          <div className={d.inlineActions}>
            {space.home && <button type="button" className="primary" onClick={() => onGo(space.home!.id)}>{space.home.icon} Open home page</button>}
            {space.can_manage && !editing && <button type="button" onClick={startEdit}><DocsIcon name="lock" size={15} /> Space settings</button>}
          </div>
        </div>
        <p className="muted small" style={{ margin: 0 }}>
          {space.pages} {space.pages === 1 ? 'page' : 'pages'}{space.archived ? ` · ${space.archived} archived` : ''} · Who can view: {rolesText(space.view_roles, 'Everyone')} · Who can edit: {rolesText(space.edit_roles, 'Everyone who can edit')}
        </p>
        {space.contributors.length > 0 && (
          <p className="small" style={{ margin: 0 }}>Contributors: {space.contributors.map((c) => `${c.name || 'Someone'} (${c.pages})`).join(', ')}</p>
        )}
        {editing && (
          <form className="stack" onSubmit={save}>
            <label>Description<textarea rows={3} maxLength={500} value={form.description} onChange={(e) => setForm({ ...form, description: e.target.value })} /></label>
            <label>Home page
              <select value={form.home_page_id} onChange={(e) => setForm({ ...form, home_page_id: e.target.value })}>
                <option value="">None</option>
                {pages.filter((p) => p.space_id === spaceId).map((p) => <option key={p.id} value={p.id}>{p.title}</option>)}
              </select>
            </label>
            <fieldset className="stack" style={{ border: 0, padding: 0, margin: 0 }}>
              <legend className="small muted">Who can view (nothing ticked = everyone)</legend>
              {['admin', 'accountant', 'viewer'].map((r) => (
                <label key={r} className={d.check}><input type="checkbox" checked={form.view_roles.includes(r)} onChange={() => setForm({ ...form, view_roles: toggle(form.view_roles, r) })} /> {ROLE_NAMES[r]}</label>
              ))}
            </fieldset>
            <fieldset className="stack" style={{ border: 0, padding: 0, margin: 0 }}>
              <legend className="small muted">Who can edit (nothing ticked = everyone who can edit)</legend>
              {['admin', 'accountant'].map((r) => (
                <label key={r} className={d.check}><input type="checkbox" checked={form.edit_roles.includes(r)} onChange={() => setForm({ ...form, edit_roles: toggle(form.edit_roles, r) })} /> {ROLE_NAMES[r]}</label>
              ))}
            </fieldset>
            <div className={d.inlineActions}><button className="primary" disabled={busy}>Save</button><button type="button" onClick={() => setEditing(false)}>Cancel</button></div>
          </form>
        )}
      </section>
      <ActivityFeed items={space.recent} onGo={onGo} />
    </div>
  );
}

// ---------- drag and drop in the page tree ----------
// Drop on the top or bottom edge of a row = put it before / after that page; drop in the middle = put it inside.

export function useTreeDrag(enabled: boolean, onMoved: () => void | Promise<void>) {
  const [dragging, setDragging] = useState<string | null>(null);
  const [over, setOver] = useState<{ id: string; where: 'before' | 'after' | 'inside' } | null>(null);

  const zone = (event: React.DragEvent<HTMLElement>): 'before' | 'after' | 'inside' => {
    const box = event.currentTarget.getBoundingClientRect();
    const y = (event.clientY - box.top) / Math.max(1, box.height);
    return y < 0.3 ? 'before' : y > 0.7 ? 'after' : 'inside';
  };

  type RowProps = React.HTMLAttributes<HTMLDivElement> & { draggable?: boolean };
  const rowProps = (page: { id: string; title: string }, parentId: string | null, nextId: string | null): RowProps => {
    if (!enabled) return {};
    return {
      draggable: true,
      onDragStart: (event: React.DragEvent<HTMLElement>) => { event.dataTransfer.effectAllowed = 'move'; event.dataTransfer.setData('text/plain', page.id); setDragging(page.id); },
      onDragEnd: () => { setDragging(null); setOver(null); },
      onDragOver: (event: React.DragEvent<HTMLElement>) => {
        if (!dragging || dragging === page.id) return;
        event.preventDefault();
        const where = zone(event);
        if (over?.id !== page.id || over.where !== where) setOver({ id: page.id, where });
      },
      onDragLeave: () => setOver((o) => (o?.id === page.id ? null : o)),
      onDrop: async (event: React.DragEvent<HTMLElement>) => {
        event.preventDefault();
        const moving = dragging;
        const where = zone(event);
        setDragging(null);
        setOver(null);
        if (!moving || moving === page.id) return;
        try {
          await rpc('docs', 'kb_move', where === 'inside'
            ? { p_page: moving, p_parent: page.id, p_before: null }
            : { p_page: moving, p_parent: parentId, p_before: where === 'before' ? page.id : (nextId === moving ? null : nextId) });
          toast.success(where === 'inside' ? `Moved inside "${page.title}"` : 'Page moved');
          await onMoved();
        } catch (err: any) {
          toast.error('Not moved', { detail: err.message });
        }
      },
      style: over?.id === page.id ? (over.where === 'inside'
        ? { outline: '2px solid var(--accent, #2563eb)', borderRadius: 6 }
        : over.where === 'before' ? { boxShadow: 'inset 0 2px 0 var(--accent, #2563eb)' } : { boxShadow: 'inset 0 -2px 0 var(--accent, #2563eb)' }) : undefined,
      'aria-grabbed': dragging === page.id ? true : undefined
    } as RowProps;
  };

  return { rowProps, dragging };
}
