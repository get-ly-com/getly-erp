import { FormEvent, useCallback, useEffect, useState } from 'react';
import Link from 'next/link';
import { useAccount } from '@/components/AppShell';
import { confirmDialog } from '@/components/ConfirmDialog';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import Icon from '@/components/Icon';
import Modal from '@/components/Modal';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { CompanyLink, LINK_ICONS, LinkInput, LinkList, Named, Place, companyLinksChanged, isAppPage, linkUrlOk, linksApi, tidyUrl } from '@/lib/companyLinks';
import useSubmit from '@/lib/useSubmit';
import s from '@/styles/companyLinks.module.css';

// The list and form behind Setup > Company links (staff menu) and Marketing > Portal links (customer portal)

const BLANK: LinkInput = { name: '', url: '', icon: 'external', new_tab: true, active: true, role_ids: [], user_ids: [], group_ids: [] };
const ICON_NAMES: Record<string, string> = { external: 'Link', bank: 'Bank', money: 'Money', invoice: 'Invoice', inventory: 'Stock', team: 'People',
  scheduler: 'Calendar', chat: 'Chat', docs: 'Documents', help: 'Help', info: 'Information', star: 'Star' };

const seenBy = (link: CompanyLink, place: Place, list: LinkList) => {
  const chosen = place === 'staff' ? [...link.role_ids, ...link.user_ids] : link.group_ids;
  if (!chosen.length) return place === 'staff' ? 'Everyone' : 'All customers';
  const names = [...list.roles, ...list.people, ...list.groups].filter(({ id }) => chosen.includes(id)).map(({ name }) => name);
  return names.length ? names.join(', ') : place === 'staff' ? 'Owners and admins only' : 'Nobody (the group was deleted)';
};

export default function LinkManager({ place }: { place: Place }) {
  const account = useAccount();
  const manager = account?.isManager === true;
  const [list, setList] = useState<LinkList | null>(null);
  const [error, setError] = useState('');
  const [editing, setEditing] = useState<CompanyLink | 'new' | null>(null);
  const { busy, run } = useSubmit();

  const load = useCallback(async () => {
    try { setList(await linksApi.list(place)); setError(''); }
    catch (err: any) { setError(err.message); }
  }, [place]);
  useEffect(() => { if (manager) load(); }, [load, manager]);

  const changed = async () => { await load(); if (place === 'staff') companyLinksChanged(); };

  const attempt = (what: string, task: () => Promise<unknown>) => run(async () => {
    try { await task(); await changed(); }
    catch (err: any) { toast.error(what, { detail: err.message }); }
  });

  const move = (at: number, by: number) => {
    const ids = list!.links.map(({ id }) => id);
    [ids[at], ids[at + by]] = [ids[at + by], ids[at]];
    attempt('Couldn’t move the link', () => linksApi.order(place, ids));
  };
  const toggle = ({ id, ...link }: CompanyLink) => attempt('Couldn’t change the link', () => linksApi.save(place, id, { ...link, active: !link.active }));
  const remove = async (link: CompanyLink) => {
    if (await confirmDialog(`Delete the link “${link.name}”?`)) attempt('Couldn’t delete the link', () => linksApi.remove(link.id));
  };

  if (!account) return <SkeletonTable rows={3} columns={4} />;
  if (!manager) return <div className="card"><EmptyState icon="lock" title="Only owners and admins can change links" /></div>;
  if (error) return <ErrorNotice title="Links didn’t load" message={error} onRetry={load} />;
  if (!list) return <SkeletonTable rows={3} columns={4} />;

  return (
    <>
      {list.links.length === 0 ? (
        <div className="card"><EmptyState icon="external" title="No links yet"
          line={place === 'staff' ? 'Add the sites your team uses most, such as your bank, a supplier or a shared drive.' : 'Add pages your customers ask for, such as your price list or returns form.'}
          action={{ label: 'Add a link', onClick: () => setEditing('new') }} /></div>
      ) : (
        <>
          <div className="row"><button type="button" className="primary" onClick={() => setEditing('new')}>Add a link</button></div>
          <div className="card table-wrap"><table>
            <thead><tr><th>Link</th><th>Opens</th><th>Who sees it</th><th>Status</th><th><span className="sr-only">Actions</span></th></tr></thead>
            <tbody>{list.links.map((link, at) => (
              <tr key={link.id}>
                <td><span className={s.name}><Icon name={link.icon} size={16} /><strong>{link.name}</strong></span></td>
                <td className={s.address}>{link.url}{link.new_tab && <span className="muted"> (new tab)</span>}</td>
                <td className="wrap">{seenBy(link, place, list)}</td>
                <td><span className={`badge ${link.active ? 'active' : 'inactive'}`}>{link.active ? 'Showing' : 'Hidden'}</span></td>
                <td><div className="row-actions">
                  <button type="button" className="ghost" disabled={busy || at === 0} aria-label={`Move ${link.name} up`} onClick={() => move(at, -1)}><Icon name="chevron-down" size={14} className={s.up} /></button>
                  <button type="button" className="ghost" disabled={busy || at === list.links.length - 1} aria-label={`Move ${link.name} down`} onClick={() => move(at, 1)}><Icon name="chevron-down" size={14} /></button>
                  <button type="button" disabled={busy} onClick={() => setEditing(link)}>Edit</button>
                  <button type="button" disabled={busy} onClick={() => toggle(link)}>{link.active ? 'Hide' : 'Show'}</button>
                  <button type="button" disabled={busy} onClick={() => remove(link)}>Delete</button>
                </div></td>
              </tr>
            ))}</tbody>
          </table></div>
        </>
      )}
      {editing && <LinkForm place={place} link={editing === 'new' ? null : editing} list={list} onClose={() => setEditing(null)} onSaved={async () => { setEditing(null); await changed(); }} />}
    </>
  );
}

function LinkForm({ place, link, list, onClose, onSaved }: { place: Place; link: CompanyLink | null; list: LinkList; onClose: () => void; onSaved: () => Promise<void> }) {
  const [value, setValue] = useState<LinkInput>(link || BLANK);
  const [problem, setProblem] = useState('');
  const wasLimited = value.role_ids.length + value.user_ids.length + value.group_ids.length > 0;
  const [limited, setLimited] = useState(wasLimited);
  const { busy, run } = useSubmit();
  const set = (change: Partial<LinkInput>) => setValue((old) => ({ ...old, ...change }));

  const save = (event: FormEvent) => {
    event.preventDefault();
    const url = tidyUrl(place, value.url, window.location.origin);
    if (!value.name.trim()) { setProblem('Give the link a name.'); return; }
    if (!linkUrlOk(place, url)) {
      setProblem(place === 'staff' ? 'Use a full address starting with https://, or an ErpJoy page starting with /dashboard.' : 'Use a full address starting with https://.');
      return;
    }
    if (limited && !(value.role_ids.length + value.user_ids.length + value.group_ids.length)) { setProblem('Choose who sees it, or pick everyone.'); return; }
    run(async () => {
      try {
        await linksApi.save(place, link?.id || null, { ...value, url, ...(limited ? {} : { role_ids: [], user_ids: [], group_ids: [] }) });
        toast.success(link ? 'Link saved' : 'Link added');
        await onSaved();
      } catch (err: any) { setProblem(err.message); }
    });
  };

  const choices = (title: string, items: Named[], key: 'role_ids' | 'user_ids' | 'group_ids') => items.length > 0 && (
    <fieldset className={s.choices}>
      <legend>{title}</legend>
      {items.map((item) => (
        <label key={item.id} className={s.check}>
          <input type="checkbox" checked={value[key].includes(item.id)}
            onChange={(e) => set({ [key]: e.target.checked ? [...value[key], item.id] : value[key].filter((id) => id !== item.id) })} />{item.name}
        </label>
      ))}
    </fieldset>
  );
  const nobody = place === 'staff' ? !list.roles.length && !list.people.length : !list.groups.length;

  return (
    <Modal title={link ? 'Edit link' : 'Add a link'} onClose={onClose}>
      <form className={s.form} onSubmit={save} noValidate>
        <label>Name<input value={value.name} maxLength={40} autoFocus onChange={(e) => set({ name: e.target.value })} placeholder={place === 'staff' ? 'Company bank' : 'Price list'} /></label>
        <label>Address<input value={value.url} maxLength={1000} inputMode="url" onChange={(e) => set({ url: e.target.value })} placeholder="https://" />
          {place === 'staff' && <span className="muted small">A website, or an ErpJoy page such as /dashboard/crm/leads</span>}</label>
        <label>Icon<select value={value.icon} onChange={(e) => set({ icon: e.target.value })}>
          {LINK_ICONS.map((name) => <option key={name} value={name}>{ICON_NAMES[name]}</option>)}</select></label>
        <label className={s.check}><input type="checkbox" checked={value.new_tab} onChange={(e) => set({ new_tab: e.target.checked })} />Open in a new tab</label>
        <fieldset className={s.choices}>
          <legend>Who sees it</legend>
          <label className={s.check}><input type="radio" name="who" checked={!limited} onChange={() => setLimited(false)} />{place === 'staff' ? 'Everyone in the company' : 'All customers'}</label>
          <label className={s.check}><input type="radio" name="who" checked={limited} disabled={nobody && !limited} onChange={() => setLimited(true)} />{place === 'staff' ? 'Only some roles or people' : 'Only some customer groups'}</label>
          {nobody && <span className="muted small">{place === 'staff' ? <>Add <Link href="/dashboard/setup/roles">roles</Link> or invite people first.</> : 'You have no customer groups yet.'}</span>}
        </fieldset>
        {limited && <>{choices('Roles', list.roles, 'role_ids')}{choices('People', list.people, 'user_ids')}{choices('Customer groups', list.groups, 'group_ids')}</>}
        {place === 'staff' && <p className="muted small">Owners and admins see every link. This only tidies the menu: it doesn’t stop anyone opening the address another way.</p>}
        {problem && <p className="error" role="alert">{problem}</p>}
        <div className="form-actions">
          <button type="submit" className="primary" disabled={busy}>{link ? 'Save' : 'Add link'}</button>
          <button type="button" className="ghost" onClick={onClose}>Cancel</button>
        </div>
      </form>
    </Modal>
  );
}
