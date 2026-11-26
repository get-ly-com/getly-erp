import type React from 'react';
import { FormEvent, useEffect, useMemo, useState } from 'react';
import AppShell from '@/components/AppShell';
import Drawer from '@/components/Drawer';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import HrNav from '@/components/HrNav';
import Icon from '@/components/Icon';
import { SkeletonStats, SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { formatDate, money, today } from '@/lib/api';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import { confirmDialog } from '@/components/ConfirmDialog';

// Equipment issued to staff: laptops, phones, keys, vehicles, tools, PPE and uniforms. Managers keep the items, issue
// them and record returns; everyone sees what is issued to them and acknowledges it. The full history is kept.
export default function Equipment() {
  return <AppShell><EquipmentApp /></AppShell>;
}

type Tab = 'out' | 'items' | 'people' | 'history' | 'mine';

const KINDS: Record<string, string> = {
  laptop: 'Laptop', phone: 'Phone', tablet: 'Tablet', keys: 'Keys or access card', vehicle: 'Vehicle',
  tool: 'Tool', ppe: 'PPE', uniform: 'Uniform', other: 'Other',
};
const CONDITIONS: Record<string, string> = { new: 'New', good: 'Good', fair: 'Fair', poor: 'Poor', damaged: 'Damaged' };
const STATUS: Record<string, { label: string; badge: string }> = {
  in_store: { label: 'In store', badge: 'active' },
  issued: { label: 'Issued', badge: 'out' },
  in_repair: { label: 'In repair', badge: 'pending' },
  lost: { label: 'Lost', badge: 'lost' },
  retired: { label: 'Retired', badge: 'archived' },
};

const itemLabel = (x: any) => [x.item || x.name, x.asset_tag].filter(Boolean).join(' · ');
const qtyText = (i: any) => (i.tracking === 'quantity' ? `${i.quantity} × ` : '');

function EquipmentApp() {
  const [data, setData] = useState<any>(null);
  const [error, setError] = useState('');
  const [tab, setTab] = useState<Tab | null>(null);
  const [q, setQ] = useState('');
  const [item, setItem] = useState<any>(null);
  const [issuing, setIssuing] = useState<any>(null);
  const [returning, setReturning] = useState<any>(null);
  const { busy, run } = useSubmit();

  const load = async () => {
    try {
      const result = await rpc('hr', 'equipment_overview');
      setData(result);
      setTab((t) => t || (result.role === 'manager' ? 'out' : 'mine'));
      setError('');
    } catch (err: any) {
      setError(err.message);
    }
  };
  useEffect(() => { load(); }, []);

  const act = (work: () => Promise<any>, done: string, detail?: string) => run(async () => {
    try {
      await work();
      toast.success(done, detail ? { detail } : undefined);
      await load();
      return true;
    } catch (err: any) {
      toast.error('That did not go through', { detail: err.message });
      return false;
    }
  });

  const manager = data?.role === 'manager';
  const issues: any[] = data?.issues || [];
  const items: any[] = data?.items || [];
  const mine = issues.filter((i) => i.is_mine);
  const open = issues.filter((i) => i.open);
  const needle = q.trim().toLowerCase();
  const match = (text: string) => !needle || text.toLowerCase().includes(needle);

  const byPerson = useMemo(() => {
    const map = new Map<string, { id: string; name: string; job: string; left: boolean; open: any[]; issued: any[] }>();
    for (const i of issues) {
      if (i.returned_on) continue;
      const row = map.get(i.employee_id) || { id: i.employee_id, name: i.employee, job: i.job_title, left: i.employee_left, open: [], issued: [] };
      (i.open ? row.open : row.issued).push(i);
      map.set(i.employee_id, row);
    }
    return Array.from(map.values()).sort((a, b) => b.open.length - a.open.length || a.name.localeCompare(b.name));
  }, [issues]);

  const head = (
    <div className="page-head">
      <div>
        <h1>Equipment</h1>
        <p className="muted">Laptops, phones, keys, vehicles, tools, PPE and uniforms issued to staff, who has what, and what is due back.</p>
      </div>
      {manager && (
        <div className="row-actions">
          <button className="always" onClick={() => setItem(blankItem())}><Icon name="plus" size={15} /> Add item</button>
          <button className="primary always" onClick={() => setIssuing({})} disabled={!items.some(canIssue)}>Issue equipment</button>
        </div>
      )}
    </div>
  );

  if (!data) return <div className="stack"><HrNav />{head}{error ? <ErrorNotice title="Equipment didn’t load" message={error} onRetry={load} /> : <><SkeletonStats count={4} /><SkeletonTable rows={5} columns={5} /></>}</div>;

  const stats = data.stats;
  const tabs: [Tab, string][] = manager
    ? [['out', `Issued now${open.length ? ` (${open.length})` : ''}`], ['items', 'Items'], ['people', 'By person'], ['history', 'History'], ...(mine.length ? [['mine', 'My equipment'] as [Tab, string]] : [])]
    : [['mine', 'My equipment'], ['history', 'History']];

  const ack = (i: any) => act(() => rpc('hr', 'equipment_acknowledge', { p_issue: i.id }), 'Thanks, you have acknowledged it', itemLabel(i));
  const removeIssue = async (i: any) => {
    if (!(await confirmDialog(`Delete this issue record of ${i.item} to ${i.employee}? Only do this if it was recorded by mistake. ${i.open ? 'The item goes back in store.' : i.tracking === 'quantity' ? 'The quantity goes back into stock.' : ''}`))) return;
    act(() => rpc('hr', 'equipment_issue_delete', { p_id: i.id }), 'Issue record deleted');
  };

  return (
    <div className="stack">
      <HrNav />
      {head}
      {error && <ErrorNotice message={error} onRetry={load} />}

      {manager && stats && (
        <div className="stats">
          <div className="card"><div className="stat-label">Issued</div><div className="stat-value">{stats.issued}</div><div className="muted">{Number(stats.value_out) > 0 ? `Worth ${money(stats.value_out)}` : `${stats.in_store} in store`}</div></div>
          <div className="card"><div className="stat-label">Overdue returns</div><div className="stat-value" style={stats.overdue ? { color: 'var(--bad)' } : undefined}>{stats.overdue}</div><div className="muted">Past the due back date</div></div>
          <div className="card"><div className="stat-label">Awaiting acknowledgement</div><div className="stat-value">{stats.unacknowledged}</div><div className="muted">Not yet confirmed by the person</div></div>
          <div className="card"><div className="stat-label">Lost or damaged</div><div className="stat-value" style={stats.lost_or_damaged ? { color: 'var(--warn)' } : undefined}>{stats.lost_or_damaged}</div><div className="muted">Lost, damaged or in repair</div></div>
        </div>
      )}

      {!manager && mine.some((i) => i.can_acknowledge) && (
        <p className="notice" role="status">You have {mine.filter((i) => i.can_acknowledge).length} {mine.filter((i) => i.can_acknowledge).length === 1 ? 'item' : 'items'} to acknowledge. Check the details and press Acknowledge to confirm you have it.</p>
      )}

      <div className="tabs" role="tablist">
        {tabs.map(([key, label]) => (
          <button key={key} role="tab" aria-selected={tab === key} className={tab === key ? 'active' : ''} onClick={() => setTab(key)}>{label}</button>
        ))}
      </div>

      {manager && tab !== 'mine' && (
        <input type="search" aria-label="Search" placeholder={tab === 'items' ? 'Search name, tag or serial' : 'Search person, item or tag'} value={q} onChange={(e) => setQ(e.target.value)} style={{ maxWidth: 360 }} />
      )}

      {tab === 'out' && manager && (
        <IssueTable rows={open.filter((i) => match(`${i.employee} ${i.item} ${i.asset_tag || ''} ${i.serial_number || ''}`))} busy={busy}
          empty={<EmptyState icon="inventory" title="Nothing is out right now" line="Issue a laptop, phone, keys or anything else to a member of staff and it shows here until it comes back."
            action={items.some(canIssue) ? { label: 'Issue equipment', onClick: () => setIssuing({}) } : { label: 'Add an item', onClick: () => setItem(blankItem()) }} />}
          onReturn={setReturning} onDelete={removeIssue} />
      )}

      {tab === 'items' && manager && (
        <ItemsTable items={items.filter((x) => match(`${x.name} ${x.asset_tag || ''} ${x.serial_number || ''} ${KINDS[x.kind]}`))} busy={busy}
          onEdit={(x) => setItem({ ...x, value: x.value ?? '', stock_qty: x.stock_qty ?? 0 })} onIssue={(x) => setIssuing({ item_id: x.id })}
          onAdd={() => setItem(blankItem())} />
      )}

      {tab === 'people' && manager && (
        byPerson.length === 0 ? <div className="card"><EmptyState compact icon="hr" title="No one has equipment right now" /></div> : (
          <div className="card table-wrap">
            <table>
              <thead><tr><th>Person</th><th>To return</th><th>No return expected</th><th /></tr></thead>
              <tbody>
                {byPerson.filter((p) => match(`${p.name} ${[...p.open, ...p.issued].map((i) => itemLabel(i)).join(' ')}`)).map((p) => (
                  <tr key={p.id}>
                    <td className="wrap"><b>{p.name}</b>{p.job && <div className="muted small">{p.job}</div>}{p.left && <span className="badge overdue">Has left</span>}</td>
                    <td className="wrap">{p.open.length === 0 ? <span className="muted">None</span> : p.open.map((i) => (
                      <div key={i.id}>{itemLabel(i)}{i.overdue && <span className="badge overdue" style={{ marginLeft: 6 }}>Overdue</span>}{!i.acknowledged_at && <span className="badge waiting" style={{ marginLeft: 6 }}>Not acknowledged</span>}</div>
                    ))}</td>
                    <td className="wrap">{p.issued.length === 0 ? <span className="muted">None</span> : p.issued.map((i) => <div key={i.id}>{qtyText(i)}{i.item}</div>)}</td>
                    <td className="row-actions"><button className="small" onClick={() => setIssuing({ employee_id: p.id })}>Issue more</button></td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
        )
      )}

      {tab === 'history' && (
        <HistoryTable rows={issues.filter((i) => match(`${i.employee} ${i.item} ${i.asset_tag || ''}`))} manager={manager} />
      )}

      {tab === 'mine' && (
        mine.length === 0 ? <div className="card"><EmptyState icon="inventory" title="Nothing is issued to you" line="When the company gives you a laptop, phone, keys or other equipment it shows here for you to acknowledge." /></div> : (
          <div className="card table-wrap">
            <h2 style={{ marginTop: 0 }}>My equipment</h2>
            <table>
              <thead><tr><th>Item</th><th>Issued</th><th>Due back</th><th>Condition</th><th /></tr></thead>
              <tbody>
                {mine.filter((i) => !i.returned_on).map((i) => (
                  <tr key={i.id}>
                    <td className="wrap"><b>{qtyText(i)}{i.item}</b><div className="muted small">{[KINDS[i.kind], i.asset_tag, i.serial_number].filter(Boolean).join(' · ')}</div></td>
                    <td>{formatDate(i.issued_on)}</td>
                    <td>{i.returnable ? (i.due_back ? <>{formatDate(i.due_back)}{i.overdue && <span className="badge overdue" style={{ marginLeft: 6 }}>Overdue</span>}</> : <span className="muted">When asked</span>) : <span className="muted">Yours to keep</span>}</td>
                    <td>{CONDITIONS[i.condition_out]}</td>
                    <td className="row-actions">
                      {i.can_acknowledge ? <button className="small primary" disabled={busy} onClick={() => ack(i)}><Icon name="check" size={14} /> Acknowledge</button>
                        : i.acknowledged_at ? <span className="muted small">Acknowledged {formatDate(i.acknowledged_at)}</span> : null}
                    </td>
                  </tr>
                ))}
              </tbody>
            </table>
            {mine.every((i) => i.returned_on) && <p className="muted">Everything issued to you has been returned. See History for the record.</p>}
          </div>
        )
      )}

      {item && manager && <ItemDrawer item={item} data={data} busy={busy} onClose={() => setItem(null)}
        onSave={async (form) => { if (await act(() => rpc('hr', 'equipment_item_save', { p_data: form }), form.id ? 'Item saved' : 'Item added', form.name)) setItem(null); }}
        onDelete={item.id ? async () => {
          if (!(await confirmDialog(`Delete ${item.name}? This cannot be undone.`))) return;
          if (await act(() => rpc('hr', 'equipment_item_delete', { p_id: item.id }), 'Item deleted', item.name)) setItem(null);
        } : undefined} />}
      {issuing && manager && <IssueDrawer start={issuing} data={data} busy={busy} onClose={() => setIssuing(null)}
        onSave={async (form) => { if (await act(() => rpc('hr', 'equipment_issue', { p_data: form }), 'Equipment issued', 'They can acknowledge it under My equipment.')) setIssuing(null); }} />}
      {returning && manager && <ReturnDrawer issue={returning} today={data.today} busy={busy} onClose={() => setReturning(null)}
        onSave={async (form) => { if (await act(() => rpc('hr', 'equipment_return', { p_issue: returning.id, p_data: form }), form.condition_back === 'lost' ? 'Marked as lost' : 'Return recorded', itemLabel(returning))) setReturning(null); }} />}
    </div>
  );
}

const canIssue = (x: any) => (x.tracking === 'unit' ? x.status === 'in_store' : x.status !== 'retired' && x.stock_qty > 0);
const blankItem = () => ({ name: '', kind: 'laptop', tracking: 'unit', asset_tag: '', serial_number: '', value: '', condition: 'good', status: 'in_store', stock_qty: 0, fixed_asset_id: '', serial_id: '', notes: '' });

function IssueTable({ rows, busy, empty, onReturn, onDelete }: { rows: any[]; busy: boolean; empty: React.JSX.Element; onReturn: (i: any) => void; onDelete: (i: any) => void }) {
  if (rows.length === 0) return <div className="card">{empty}</div>;
  return (
    <div className="card table-wrap">
      <table>
        <thead><tr><th>Item</th><th>With</th><th>Issued</th><th>Due back</th><th>Acknowledged</th><th /></tr></thead>
        <tbody>
          {rows.map((i) => (
            <tr key={i.id}>
              <td className="wrap"><b>{i.item}</b><div className="muted small">{[KINDS[i.kind], i.asset_tag, i.serial_number].filter(Boolean).join(' · ')}</div></td>
              <td className="wrap">{i.employee}{i.employee_left && <span className="badge overdue" style={{ marginLeft: 6 }}>Has left</span>}</td>
              <td>{formatDate(i.issued_on)}</td>
              <td>{i.due_back ? <>{formatDate(i.due_back)}{i.overdue && <span className="badge overdue" style={{ marginLeft: 6 }}>Overdue</span>}</> : <span className="muted">None set</span>}</td>
              <td>{i.acknowledged_at ? formatDate(i.acknowledged_at) : <span className="badge waiting">Waiting</span>}</td>
              <td className="row-actions">
                <button className="small primary" disabled={busy} onClick={() => onReturn(i)}>Return</button>
                <button className="small ghost" disabled={busy} onClick={() => onDelete(i)} aria-label={`Delete issue of ${i.item}`}>Delete</button>
              </td>
            </tr>
          ))}
        </tbody>
      </table>
    </div>
  );
}

function ItemsTable({ items, busy, onEdit, onIssue, onAdd }: { items: any[]; busy: boolean; onEdit: (x: any) => void; onIssue: (x: any) => void; onAdd: () => void }) {
  if (items.length === 0) {
    return <div className="card"><EmptyState icon="inventory" title="No items yet" line="Add the laptops, phones, keys, vehicles, tools, PPE and uniforms you hand out. Link a fixed asset or a serial number if you already track it."
      action={{ label: 'Add item', onClick: onAdd }} /></div>;
  }
  return (
    <div className="card table-wrap">
      <table>
        <thead><tr><th>Item</th><th>Type</th><th>Status</th><th>Condition</th><th>Value</th><th /></tr></thead>
        <tbody>
          {items.map((x) => (
            <tr key={x.id}>
              <td className="wrap"><b>{x.name}</b>
                <div className="muted small">{[x.asset_tag, x.serial_number, x.fixed_asset && `Fixed asset: ${x.fixed_asset}`].filter(Boolean).join(' · ')}</div>
              </td>
              <td>{KINDS[x.kind]}</td>
              <td>
                {x.tracking === 'quantity' ? <span className={`badge ${x.status === 'retired' ? 'archived' : x.stock_qty > 0 ? 'active' : 'low'}`}>{x.status === 'retired' ? 'Retired' : `${x.stock_qty} in store`}</span>
                  : <span className={`badge ${STATUS[x.status]?.badge}`}>{STATUS[x.status]?.label}</span>}
                {x.holder && <div className="muted small">With {x.holder}</div>}
              </td>
              <td>{CONDITIONS[x.condition]}</td>
              <td>{x.value != null ? money(x.value) : <span className="muted">Not set</span>}</td>
              <td className="row-actions">
                {canIssue(x) && <button className="small primary" disabled={busy} onClick={() => onIssue(x)}>Issue</button>}
                <button className="small" disabled={busy} onClick={() => onEdit(x)}>Edit</button>
              </td>
            </tr>
          ))}
        </tbody>
      </table>
    </div>
  );
}

function HistoryTable({ rows, manager }: { rows: any[]; manager: boolean }) {
  if (rows.length === 0) return <div className="card"><EmptyState compact icon="inventory" title="No history yet" line="Every issue and return is kept here." /></div>;
  return (
    <div className="card table-wrap">
      <table>
        <thead><tr><th>Item</th>{manager && <th>Person</th>}<th>Issued</th><th>Returned</th><th>Condition</th><th>Notes</th></tr></thead>
        <tbody>
          {rows.map((i) => (
            <tr key={i.id}>
              <td className="wrap"><b>{qtyText(i)}{i.item}</b><div className="muted small">{[i.asset_tag, i.issued_by && `Issued by ${i.issued_by}`].filter(Boolean).join(' · ')}</div></td>
              {manager && <td className="wrap">{i.employee}</td>}
              <td>{formatDate(i.issued_on)}{i.acknowledged_at && <div className="muted small">Acknowledged {formatDate(i.acknowledged_at)}</div>}</td>
              <td>{!i.returnable ? <span className="muted">No return expected</span> : i.returned_on ? formatDate(i.returned_on) : <span className="badge out">Still out</span>}</td>
              <td className="wrap">{CONDITIONS[i.condition_out]} out{i.condition_back && <>, {i.condition_back === 'lost' ? <span className="badge lost">Lost</span> : `${CONDITIONS[i.condition_back]} back`}</>}</td>
              <td className="wrap small">{[i.notes, i.return_notes].filter(Boolean).join(' · ') || <span className="muted">None</span>}</td>
            </tr>
          ))}
        </tbody>
      </table>
    </div>
  );
}

function ItemDrawer({ item, data, busy, onClose, onSave, onDelete }: {
  item: any; data: any; busy: boolean; onClose: () => void; onSave: (form: any) => void; onDelete?: () => void;
}) {
  const [form, setForm] = useState<any>({ ...item, fixed_asset_id: item.fixed_asset_id || '', serial_id: item.serial_id || '', asset_tag: item.asset_tag || '', serial_number: item.serial_number || '', notes: item.notes || '' });
  const set = (patch: any) => setForm((f: any) => ({ ...f, ...patch }));
  const quantity = form.tracking === 'quantity';
  const issued = item.status === 'issued';
  const assets = (data.fixed_assets || []).filter((a: any) => !a.linked || a.id === item.fixed_asset_id);
  const serials = (data.serials || []).filter((x: any) => !x.linked || x.id === item.serial_id);
  const submit = (event: FormEvent) => {
    event.preventDefault();
    const { holder, issues, fixed_asset, serial, ...rest } = form;
    onSave({ ...rest, value: form.value === '' ? null : form.value, stock_qty: Number(form.stock_qty) || 0 });
  };
  return (
    <Drawer open title={item.id ? 'Edit item' : 'Add item'} subtitle={item.id ? item.name : 'Something the company hands out to staff'} onClose={onClose}
      footer={<>
        {onDelete && !item.issues && <button type="button" className="danger" disabled={busy} onClick={onDelete}>Delete</button>}
        <button type="button" onClick={onClose}>Cancel</button>
        <button className="primary" form="equipment-item" disabled={busy}>{item.id ? 'Save item' : 'Add item'}</button>
      </>}>
      <form id="equipment-item" className="form-grid" onSubmit={submit}>
        <label style={{ gridColumn: '1 / -1' }}>Name<input required maxLength={120} placeholder="MacBook Air 13, Van keys or Hard hat" value={form.name} onChange={(e) => set({ name: e.target.value })} /></label>
        <label>Type
          <select value={form.kind} onChange={(e) => set({ kind: e.target.value, tracking: item.issues ? form.tracking : ['ppe', 'uniform'].includes(e.target.value) ? 'quantity' : 'unit' })}>
            {Object.entries(KINDS).map(([k, v]) => <option key={k} value={k}>{v}</option>)}
          </select>
        </label>
        <label>Tracked as
          <select value={form.tracking} disabled={!!item.issues} onChange={(e) => set({ tracking: e.target.value })}>
            <option value="unit">One unit, returned</option>
            <option value="quantity">By quantity, no return</option>
          </select>
        </label>
        {quantity ? (
          <label>Quantity in store<input type="number" min={0} max={100000} required value={form.stock_qty} onChange={(e) => set({ stock_qty: e.target.value })} /></label>
        ) : (
          <>
            <label>Asset tag<input maxLength={60} placeholder="LT-0042" value={form.asset_tag} onChange={(e) => set({ asset_tag: e.target.value })} /></label>
            <label>Serial number<input maxLength={80} value={form.serial_number} onChange={(e) => set({ serial_number: e.target.value })} /></label>
          </>
        )}
        <label>{quantity ? 'Value each' : 'Value'}<input type="number" min={0} step="0.01" inputMode="decimal" value={form.value} onChange={(e) => set({ value: e.target.value })} /></label>
        <label>Condition
          <select value={form.condition} onChange={(e) => set({ condition: e.target.value })}>
            {Object.entries(CONDITIONS).map(([k, v]) => <option key={k} value={k}>{v}</option>)}
          </select>
        </label>
        <label>Status
          <select value={form.status} disabled={issued} onChange={(e) => set({ status: e.target.value })}>
            {Object.entries(STATUS).filter(([k]) => k !== 'issued' || issued).filter(([k]) => !quantity || k === 'in_store' || k === 'retired').map(([k, v]) => <option key={k} value={k}>{v.label}</option>)}
          </select>
          {issued && <span className="muted small">Out with {item.holder}. Record the return to change this.</span>}
        </label>
        {!quantity && (
          <>
            <label style={{ gridColumn: '1 / -1' }}>Fixed asset in accounting
              <select value={form.fixed_asset_id} onChange={(e) => set({ fixed_asset_id: e.target.value })}>
                <option value="">Not linked</option>
                {assets.map((a: any) => <option key={a.id} value={a.id}>{a.name} ({money(a.cost)})</option>)}
              </select>
              <span className="muted small">Optional. Cost and depreciation stay in Fixed assets.</span>
            </label>
            {serials.length > 0 && (
              <label style={{ gridColumn: '1 / -1' }}>Serial-numbered unit in inventory
                <select value={form.serial_id} onChange={(e) => {
                  const pick = serials.find((x: any) => x.id === e.target.value);
                  set({ serial_id: e.target.value, serial_number: form.serial_number || pick?.serial || '' });
                }}>
                  <option value="">Not linked</option>
                  {serials.map((x: any) => <option key={x.id} value={x.id}>{x.item}: {x.serial}</option>)}
                </select>
              </label>
            )}
          </>
        )}
        <label style={{ gridColumn: '1 / -1' }}>Notes<textarea rows={2} maxLength={2000} value={form.notes} onChange={(e) => set({ notes: e.target.value })} /></label>
        {item.issues > 0 && <p className="muted small" style={{ gridColumn: '1 / -1' }}>This item has been issued before, so it cannot be deleted. Set the status to Retired to take it out of use.</p>}
      </form>
    </Drawer>
  );
}

function IssueDrawer({ start, data, busy, onClose, onSave }: { start: any; data: any; busy: boolean; onClose: () => void; onSave: (form: any) => void }) {
  const choices = (data.items || []).filter(canIssue);
  const people = (data.employees || []).filter((e: any) => !e.left);
  const [form, setForm] = useState<any>({
    item_id: start.item_id || choices[0]?.id || '', employee_id: start.employee_id || '', issued_on: data.today || today(), due_back: '', quantity: 1,
    condition_out: '', notes: '',
  });
  const set = (patch: any) => setForm((f: any) => ({ ...f, ...patch }));
  const it = choices.find((x: any) => x.id === form.item_id);
  const quantity = it?.tracking === 'quantity';
  const submit = (event: FormEvent) => {
    event.preventDefault();
    onSave({ ...form, condition_out: form.condition_out || it?.condition, due_back: quantity ? null : form.due_back || null, quantity: quantity ? Number(form.quantity) || 1 : 1 });
  };
  return (
    <Drawer open title="Issue equipment" subtitle="The person acknowledges it under My equipment" onClose={onClose}
      footer={<>
        <button type="button" onClick={onClose}>Cancel</button>
        <button className="primary" form="equipment-issue" disabled={busy || !form.item_id || !form.employee_id}>Issue</button>
      </>}>
      {choices.length === 0 ? <EmptyState compact icon="inventory" title="Nothing is free to issue" line="Every item is out, in repair, lost or retired. Add an item or record a return first." /> : (
        <form id="equipment-issue" className="form-grid" onSubmit={submit}>
          <label style={{ gridColumn: '1 / -1' }}>Item
            <select required value={form.item_id} onChange={(e) => set({ item_id: e.target.value, condition_out: '' })}>
              {!form.item_id && <option value="">Choose an item</option>}
              {Object.entries(KINDS).map(([k, label]) => {
                const group = choices.filter((x: any) => x.kind === k);
                return group.length ? <optgroup key={k} label={label}>{group.map((x: any) => <option key={x.id} value={x.id}>{x.name}{x.asset_tag ? ` (${x.asset_tag})` : ''}{x.tracking === 'quantity' ? `, ${x.stock_qty} in store` : ''}</option>)}</optgroup> : null;
              })}
            </select>
          </label>
          <label style={{ gridColumn: '1 / -1' }}>Issued to
            <select required value={form.employee_id} onChange={(e) => set({ employee_id: e.target.value })}>
              <option value="">Choose a person</option>
              {people.map((e: any) => <option key={e.id} value={e.id}>{e.name}{e.job_title ? `, ${e.job_title}` : ''}</option>)}
            </select>
          </label>
          <label>Issued on<input type="date" required value={form.issued_on} onChange={(e) => set({ issued_on: e.target.value })} /></label>
          {quantity ? (
            <label>Quantity<input type="number" min={1} max={it.stock_qty} required value={form.quantity} onChange={(e) => set({ quantity: e.target.value })} /></label>
          ) : (
            <label>Due back<input type="date" min={form.issued_on} value={form.due_back} onChange={(e) => set({ due_back: e.target.value })} /><span className="muted small">Optional, for loans and temporary kit</span></label>
          )}
          <label>Condition out
            <select value={form.condition_out || it?.condition || 'good'} onChange={(e) => set({ condition_out: e.target.value })}>
              {Object.entries(CONDITIONS).map(([k, v]) => <option key={k} value={k}>{v}</option>)}
            </select>
          </label>
          <label style={{ gridColumn: '1 / -1' }}>Notes<textarea rows={2} maxLength={2000} placeholder="Charger and case included" value={form.notes} onChange={(e) => set({ notes: e.target.value })} /></label>
          {quantity && <p className="muted small" style={{ gridColumn: '1 / -1' }}>Issued by quantity, so no return is expected and the stock count goes down.</p>}
        </form>
      )}
    </Drawer>
  );
}

function ReturnDrawer({ issue, today: day, busy, onClose, onSave }: { issue: any; today: string; busy: boolean; onClose: () => void; onSave: (form: any) => void }) {
  const [form, setForm] = useState({ returned_on: day, condition_back: issue.condition_out || 'good', notes: '' });
  const set = (patch: any) => setForm((f) => ({ ...f, ...patch }));
  const submit = (event: FormEvent) => { event.preventDefault(); onSave(form); };
  return (
    <Drawer open title="Record a return" subtitle={`${itemLabel(issue)} from ${issue.employee}`} onClose={onClose}
      footer={<>
        <button type="button" onClick={onClose}>Cancel</button>
        <button className={form.condition_back === 'lost' ? 'danger' : 'primary'} form="equipment-return" disabled={busy}>{form.condition_back === 'lost' ? 'Mark as lost' : 'Record return'}</button>
      </>}>
      <form id="equipment-return" className="form-grid" onSubmit={submit}>
        <p className="muted small" style={{ gridColumn: '1 / -1' }}>Issued {formatDate(issue.issued_on)} in {CONDITIONS[issue.condition_out]?.toLowerCase()} condition{issue.due_back ? `, due back ${formatDate(issue.due_back)}` : ''}.</p>
        <label>Returned on<input type="date" required min={issue.issued_on} max={day} value={form.returned_on} onChange={(e) => set({ returned_on: e.target.value })} /></label>
        <label>Condition back
          <select value={form.condition_back} onChange={(e) => set({ condition_back: e.target.value })}>
            {Object.entries(CONDITIONS).map(([k, v]) => <option key={k} value={k}>{v}</option>)}
            <option value="lost">Not returned, lost</option>
          </select>
        </label>
        <label style={{ gridColumn: '1 / -1' }}>Notes<textarea rows={3} maxLength={2000} placeholder="Charger missing, screen scratched" value={form.notes} onChange={(e) => set({ notes: e.target.value })} /></label>
        <p className="muted small" style={{ gridColumn: '1 / -1' }}>
          {form.condition_back === 'lost' ? 'The item is marked lost. You can set it back to In store if it turns up.'
            : form.condition_back === 'damaged' ? 'The item goes to In repair until you set it back to In store.'
            : 'The item goes back in store, ready to issue again.'}
        </p>
      </form>
    </Drawer>
  );
}
