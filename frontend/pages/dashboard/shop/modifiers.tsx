import { FormEvent, useEffect, useMemo, useState } from 'react';
import AppShell, { useAccount } from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import Icon from '@/components/Icon';
import Modal from '@/components/Modal';
import ShopNav, { amount } from '@/components/ShopNav';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import { confirmDialog } from '@/components/ConfirmDialog';

export default function ShopModifiers() {
  return <AppShell><ModifiersApp /></AppShell>;
}

type Option = { id?: string; name: string; price_add: string; component_item_id: string; is_default: boolean; active: boolean };

function ModifiersApp() {
  const account = useAccount();
  const canEdit = !!account?.canEdit;
  const [groups, setGroups] = useState<any[] | null>(null);
  const [items, setItems] = useState<any[]>([]);
  const [currency, setCurrency] = useState('USD');
  const [error, setError] = useState('');
  const [editing, setEditing] = useState<any>(null);

  const load = async () => {
    try {
      const [list, reg] = await Promise.all([rpc('commerce', 'menu_modifiers_list'), rpc('commerce', 'register_data')]);
      setGroups(list || []);
      setItems((reg as any)?.items || []);
      if ((reg as any)?.currency) setCurrency((reg as any).currency);
      setError('');
    } catch (err: any) { setError(err.message); }
  };
  useEffect(() => { load(); }, []);

  const byItem = useMemo(() => {
    const map = new Map<string, any[]>();
    (groups || []).forEach((g) => map.set(g.item_id, [...(map.get(g.item_id) || []), g]));
    return Array.from(map.entries());
  }, [groups]);

  const remove = async (g: any) => {
    if (!(await confirmDialog(`Delete the ${g.name} options on ${g.item_name}? The till stops asking for them.`))) return;
    try { await rpc('commerce', 'menu_delete_modifier_group', { p_id: g.id }); toast.success('Option group deleted'); load(); }
    catch (err: any) { toast.error('That didn’t delete', { detail: err.message }); }
  };

  return (
    <div className="stack">
      <ShopNav />
      <div className="page-head">
        <div>
          <h1>Menu options</h1>
          <p className="muted">Sizes, extras and combo choices for dishes. The register asks for required choices, adds the price of extras, and the kitchen ticket prints every option.</p>
        </div>
        {canEdit && <button className="primary" onClick={() => setEditing({ kind: 'modifier', min_choices: 0, max_choices: 1, options: [] })}><Icon name="plus" size={16} /> New option group</button>}
      </div>
      <ErrorNotice title={groups ? undefined : 'Could not load menu options'} message={error} onRetry={load} />
      {!groups ? (error ? null : <SkeletonTable rows={4} columns={4} />) : groups.length === 0 ? (
        <div className="card"><EmptyState icon="money" title="No menu options yet" line="Add a group like Crust (pick one) or Extra toppings (up to four), or make a meal deal with Choose a side and Choose a drink."
          action={canEdit ? { label: 'New option group', onClick: () => setEditing({ kind: 'modifier', min_choices: 0, max_choices: 1, options: [] }) } : undefined} /></div>
      ) : byItem.map(([itemId, list]) => (
        <div key={itemId} className="card stack">
          <h2>{list[0].item_name} <span className="muted">{amount(Number(list[0].item_price || 0), currency)}{list.some((g) => g.kind === 'combo') ? ' combo price' : ''}</span></h2>
          <div className="table-wrap"><table>
            <thead><tr><th>Group</th><th>Rule</th><th>Options</th>{canEdit && <th />}</tr></thead>
            <tbody>
              {list.map((g) => (
                <tr key={g.id}>
                  <td><strong>{g.name}</strong>{g.kind === 'combo' && <div><span className="badge booked">Combo</span></div>}</td>
                  <td>{g.min_choices > 0 ? `Required, ${g.min_choices === g.max_choices ? g.min_choices : `${g.min_choices} to ${g.max_choices}`}` : `Optional, up to ${g.max_choices}`}</td>
                  <td>{(g.options || []).map((o: any) => `${o.name}${Number(o.price_add) > 0 ? ` +${amount(Number(o.price_add), currency)}` : ''}${o.active ? '' : ' (off)'}`).join(', ')}</td>
                  {canEdit && <td style={{ whiteSpace: 'nowrap' }}><button type="button" className="small" onClick={() => setEditing(g)}>Edit</button> <button type="button" className="small ghost" onClick={() => remove(g)}>Delete</button></td>}
                </tr>
              ))}
            </tbody>
          </table></div>
        </div>
      ))}
      {editing && <GroupForm group={editing} items={items} onClose={() => setEditing(null)} onSaved={() => { setEditing(null); load(); }} />}
    </div>
  );
}

function GroupForm({ group, items, onClose, onSaved }: { group: any; items: any[]; onClose: () => void; onSaved: () => void }) {
  const { busy, run } = useSubmit();
  const [error, setError] = useState('');
  const [form, setForm] = useState({ item_id: group.item_id || '', name: group.name || '', kind: group.kind || 'modifier', min_choices: String(group.min_choices ?? 0), max_choices: String(group.max_choices ?? 1) });
  const [options, setOptions] = useState<Option[]>(() => (group.options?.length ? group.options : [{}, {}]).map((o: any) => ({
    id: o.id, name: o.name || '', price_add: o.price_add != null ? String(o.price_add) : '0', component_item_id: o.component_item_id || '', is_default: !!o.is_default, active: o.active ?? true
  })));
  const setOpt = (i: number, patch: Partial<Option>) => setOptions((all) => all.map((o, n) => (n === i ? { ...o, ...patch } : o)));

  const save = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      try {
        await rpc('commerce', 'menu_save_modifier_group', { p_id: group.id || null, p_data: {
          ...form, min_choices: Number(form.min_choices), max_choices: Number(form.max_choices),
          options: options.filter((o) => o.name.trim()).map((o) => ({ ...o, price_add: Number(o.price_add) || 0, component_item_id: o.component_item_id || null }))
        } });
        toast.success('Menu options saved');
        onSaved();
      } catch (err: any) { setError(err.message); }
    });
  };

  return (
    <Modal title={group.id ? `Edit ${group.name}` : 'New option group'} onClose={onClose}>
      <form className="stack" onSubmit={save}>
        <ErrorNotice message={error} />
        <label>Menu item
          <select required value={form.item_id} onChange={(e) => setForm({ ...form, item_id: e.target.value })}>
            <option value="">Choose a dish or meal</option>
            {items.map((i) => <option key={i.id} value={i.id}>{i.name}</option>)}
          </select>
        </label>
        <label>Group name<input required maxLength={60} value={form.name} onChange={(e) => setForm({ ...form, name: e.target.value })} placeholder="Crust, Extra toppings, Choose a drink" /></label>
        <div style={{ display: 'flex', gap: 8, flexWrap: 'wrap' }}>
          <label>Type
            <select value={form.kind} onChange={(e) => setForm({ ...form, kind: e.target.value })}>
              <option value="modifier">Options and extras</option>
              <option value="combo">Combo choice (meal deal)</option>
            </select>
          </label>
          <label>Required choices<input type="number" min={0} max={10} value={form.min_choices} onChange={(e) => setForm({ ...form, min_choices: e.target.value })} /></label>
          <label>Most choices<input type="number" min={1} max={10} value={form.max_choices} onChange={(e) => setForm({ ...form, max_choices: e.target.value })} /></label>
        </div>
        <fieldset className="stack" style={{ border: 0, padding: 0, margin: 0 }}>
          <legend><strong>Options</strong></legend>
          {options.map((o, i) => (
            <div key={o.id || i} style={{ display: 'flex', gap: 8, flexWrap: 'wrap', alignItems: 'end' }}>
              <label style={{ flex: '2 1 160px' }}>Name<input maxLength={60} value={o.name} onChange={(e) => setOpt(i, { name: e.target.value })} placeholder="Stuffed crust" /></label>
              <label style={{ flex: '1 1 80px' }}>Adds<input type="number" min={0} step="0.01" value={o.price_add} onChange={(e) => setOpt(i, { price_add: e.target.value })} /></label>
              {form.kind === 'combo' && (
                <label style={{ flex: '2 1 160px' }}>Item in the meal
                  <select value={o.component_item_id} onChange={(e) => setOpt(i, { component_item_id: e.target.value })}>
                    <option value="">None</option>
                    {items.map((it) => <option key={it.id} value={it.id}>{it.name}</option>)}
                  </select>
                </label>
              )}
              <label><input type="checkbox" checked={o.is_default} onChange={(e) => setOpt(i, { is_default: e.target.checked })} /> Default</label>
              <label><input type="checkbox" checked={o.active} onChange={(e) => setOpt(i, { active: e.target.checked })} /> On sale</label>
              <button type="button" className="ghost small" aria-label={`Remove option ${o.name || i + 1}`} onClick={() => setOptions((all) => all.filter((_, n) => n !== i))}><Icon name="x" size={14} /></button>
            </div>
          ))}
          <div><button type="button" className="small" onClick={() => setOptions((all) => [...all, { name: '', price_add: '0', component_item_id: '', is_default: false, active: true }])}><Icon name="plus" size={14} /> Add an option</button></div>
        </fieldset>
        <div style={{ display: 'flex', gap: 8, justifyContent: 'flex-end' }}>
          <button type="button" onClick={onClose}>Cancel</button>
          <button className="primary" disabled={busy}>Save</button>
        </div>
      </form>
    </Modal>
  );
}
