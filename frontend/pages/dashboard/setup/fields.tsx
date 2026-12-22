import { useEffect, useState } from 'react';
import Link from 'next/link';
import AppShell from '@/components/AppShell';
import CustomFieldSettings from '@/components/CustomFieldSettings';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import Modal from '@/components/Modal';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import { confirmDialog } from '@/components/ConfirmDialog';

// Custom fields: extra details a company wants on its records. Customers, suppliers, items and employees
// use core.record_fields (shown on their forms by RecordCustomFields); CRM records keep their own CRM fields.
export default function CustomFieldsSetup() {
  return <AppShell><FieldsApp /></AppShell>;
}

const ENTITIES: [string, string, string][] = [
  ['customer', 'Customers', '/dashboard/accounting/customers'],
  ['vendor', 'Suppliers', '/dashboard/accounting/vendors'],
  ['item', 'Items and products', '/dashboard/inventory'],
  ['employee', 'Employees', '/dashboard/hr'],
  ['location', 'Warehouses', '/dashboard/inventory/locations'],
  ['receipt', 'Goods in', '/dashboard/inventory/receiving'],
  ['purchase_order', 'Purchase orders', '/dashboard/accounting/purchase-orders'],
  ['crm', 'CRM', '/dashboard/crm']
];
// These print on documents and show on forms; their lists have no custom columns
const NO_LIST = ['location', 'receipt', 'purchase_order'];
const KINDS: Record<string, string> = { text: 'Text', number: 'Number', date: 'Date', yes_no: 'Yes or no', choice: 'Choice list' };
const blank = (entity: string) => ({ entity, label: '', kind: 'text', choices: '', required: false, help: '', show_in_list: false });

function FieldsApp() {
  const [tab, setTab] = useState('customer');
  const [data, setData] = useState<any | null>(null);
  const [error, setError] = useState('');
  const [showArchived, setShowArchived] = useState(false);
  const [editing, setEditing] = useState<any | null>(null);
  const { busy, run } = useSubmit();

  const load = () => rpc('core', 'record_fields_list', { p_entity: null, p_archived: true })
    .then((d) => { setData(d); setError(''); }).catch((err) => setError(err.message));
  useEffect(() => { load(); }, []);

  const fields: any[] = (data?.fields || []).filter((f: any) => f.entity === tab && (showArchived || !f.archived));
  const manage = Boolean(data?.can_manage);
  const listed = !NO_LIST.includes(tab);
  const current = ENTITIES.find(([k]) => k === tab)!;

  const save = () => run(async () => {
    try {
      const choices = editing.kind === 'choice' ? String(editing.choices).split(/[\n,]/).map((c) => c.trim()).filter(Boolean) : [];
      const id = await rpc<string>('core', 'record_field_save', { p_field: { ...editing, choices } });
      const before = (data?.fields || []).find((f: any) => f.id === editing.id);
      if (Boolean(editing.show_in_list) !== Boolean(before?.show_in_list)) {
        await rpc('core', 'record_field_show_in_list', { p_field: id || editing.id, p_show: Boolean(editing.show_in_list) });
      }
      toast.success(editing.id ? 'Field saved' : 'Field added', { detail: `It now shows on ${current[1].toLowerCase()} forms.` });
      setEditing(null);
      await load();
    } catch (err: any) { toast.error('Could not save', { detail: err.message }); }
  });

  const archive = (f: any, archived: boolean) => run(async () => {
    if (archived && !(await confirmDialog(`Hide ${f.label} from forms? What people already entered is kept, and you can bring it back.`))) return;
    try { await rpc('core', 'record_field_archive', { p_field: f.id, p_archived: archived }); toast.success(archived ? 'Field hidden' : 'Field back on forms'); await load(); }
    catch (err: any) { toast.error('Could not change it', { detail: err.message }); }
  });

  const toggleList = (f: any) => run(async () => {
    try {
      await rpc('core', 'record_field_show_in_list', { p_field: f.id, p_show: !f.show_in_list });
      toast.success(f.show_in_list ? `${f.label} removed from the list` : `${f.label} now shows in the list`);
      await load();
    } catch (err: any) { toast.error('Could not change it', { detail: err.message }); }
  });

  const move = (f: any, by: number) => run(async () => {
    const list = fields.filter((x) => !x.archived);
    const i = list.findIndex((x) => x.id === f.id);
    const other = list[i + by];
    if (!other) return;
    try {
      const same = f.position === other.position;
      await rpc('core', 'record_field_save', { p_field: { ...f, position: same ? f.position + by : other.position } });
      await rpc('core', 'record_field_save', { p_field: { ...other, position: f.position } });
      await load();
    } catch (err: any) { toast.error('Could not move it', { detail: err.message }); }
  });

  return (
    <div className="stack">
      <div className="page-head">
        <div>
          <h1>Custom fields</h1>
          <p className="muted">Add the extra details your business tracks, like a loyalty tier, a licence number or a size. They show on the record’s form.</p>
        </div>
        <div className="row-actions">
          <Link href="/dashboard/setup" className="button ghost">Back to setup</Link>
          {manage && tab !== 'crm' && <button className="primary" onClick={() => setEditing(blank(tab))}>New field</button>}
        </div>
      </div>

      <div className="tabs" role="tablist" aria-label="Record type">
        {ENTITIES.map(([key, label]) => (
          <button key={key} type="button" role="tab" aria-selected={tab === key} className={tab === key ? 'active' : ''} onClick={() => setTab(key)}>{label}</button>
        ))}
      </div>

      {tab === 'crm' ? (
        <CustomFieldSettings />
      ) : (
        <>
          {error && <ErrorNotice message={error} onRetry={load} />}
          {!data ? (error ? null : <SkeletonTable rows={4} columns={4} />) : (
            <>
              {!manage && <p className="muted">Only owners and admins can add or change fields.</p>}
              <label className="check"><input type="checkbox" checked={showArchived} onChange={(e) => setShowArchived(e.target.checked)} />Show hidden fields</label>
              {!fields.length ? (
                <EmptyState
                  icon="list"
                  title={`No custom fields for ${current[1].toLowerCase()}`}
                  line={<>Add one and it appears on the form in <Link href={current[2]}>{current[1]}</Link>.</>}
                  action={manage ? { label: 'New field', onClick: () => setEditing(blank(tab)) } : undefined}
                />
              ) : (
                <div className="card table-wrap">
                  <table>
                    <thead><tr><th>Name</th><th>Type</th><th>Required</th>{listed && <th>Show in list</th>}<th className="num">Records with a value</th><th><span className="sr-only">Actions</span></th></tr></thead>
                    <tbody>
                      {fields.map((f, i) => (
                        <tr key={f.id}>
                          <td>{f.label}{f.archived && <span className="badge"> Hidden</span>}{f.help && <div className="muted">{f.help}</div>}</td>
                          <td>{KINDS[f.kind]}{f.kind === 'choice' && <div className="muted">{(f.choices || []).join(', ')}</div>}</td>
                          <td>{f.required ? 'Yes' : 'No'}</td>
                          {listed && <td>
                            {manage && !f.archived
                              ? <label className="check"><input type="checkbox" disabled={busy} checked={Boolean(f.show_in_list)} onChange={() => toggleList(f)} aria-label={`Show ${f.label} as a column in the ${current[1].toLowerCase()} list`} />{f.show_in_list ? 'Yes' : 'No'}</label>
                              : (f.show_in_list ? 'Yes' : 'No')}
                          </td>}
                          <td className="num">{f.used}</td>
                          <td>
                            {manage && (
                              <div className="row-actions">
                                {!f.archived && <button type="button" disabled={busy || i === 0} aria-label={`Move ${f.label} up`} onClick={() => move(f, -1)}>↑</button>}
                                {!f.archived && <button type="button" disabled={busy || i === fields.length - 1} aria-label={`Move ${f.label} down`} onClick={() => move(f, 1)}>↓</button>}
                                <button type="button" onClick={() => setEditing({ ...f, choices: (f.choices || []).join('\n'), help: f.help || '' })}>Edit</button>
                                <button type="button" disabled={busy} onClick={() => archive(f, !f.archived)}>{f.archived ? 'Show again' : 'Hide'}</button>
                              </div>
                            )}
                          </td>
                        </tr>
                      ))}
                    </tbody>
                  </table>
                </div>
              )}
            </>
          )}
        </>
      )}

      {editing && (
        <Modal title={editing.id ? `Edit ${editing.label}` : `New field for ${current[1].toLowerCase()}`} onClose={() => setEditing(null)}>
          <form onSubmit={(e) => { e.preventDefault(); save(); }}>
            <div className="form-grid">
              <label>Name<input required maxLength={80} placeholder="e.g. Loyalty tier" value={editing.label} onChange={(e) => setEditing({ ...editing, label: e.target.value })} /></label>
              <label>Type
                <select disabled={Boolean(editing.id && editing.used)} value={editing.kind} onChange={(e) => setEditing({ ...editing, kind: e.target.value })}>
                  {Object.entries(KINDS).map(([k, v]) => <option key={k} value={k}>{v}</option>)}
                </select>
              </label>
            </div>
            {editing.id && editing.used > 0 && <p className="muted">This field already has values, so its type can’t change.</p>}
            {editing.kind === 'choice' && (
              <label>Choices, one per line<textarea rows={4} required value={editing.choices} onChange={(e) => setEditing({ ...editing, choices: e.target.value })} /></label>
            )}
            <label>Help text<input maxLength={200} placeholder="Optional, shown next to the name" value={editing.help} onChange={(e) => setEditing({ ...editing, help: e.target.value })} /></label>
            {editing.kind !== 'yes_no' && (
              <label className="check"><input type="checkbox" checked={Boolean(editing.required)} onChange={(e) => setEditing({ ...editing, required: e.target.checked })} />Required: the form can’t be saved without it</label>
            )}
            {listed && <label className="check"><input type="checkbox" checked={Boolean(editing.show_in_list)} onChange={(e) => setEditing({ ...editing, show_in_list: e.target.checked })} />Show in list: add it as a column in the {current[1].toLowerCase()} list</label>}
            <div className="form-actions">
              <button className="primary" disabled={busy}>Save</button>
              <button type="button" onClick={() => setEditing(null)}>Cancel</button>
            </div>
          </form>
        </Modal>
      )}
    </div>
  );
}
