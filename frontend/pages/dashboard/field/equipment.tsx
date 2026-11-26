import Link from 'next/link';
import { useRouter } from 'next/router';
import { ChangeEvent, FormEvent, useEffect, useMemo, useState } from 'react';
import AppShell, { useAccount } from '@/components/AppShell';
import { Facts, rowOpener } from '@/components/AccountingKit';
import Drawer from '@/components/Drawer';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import { SERVICE_LABEL, WARRANTY_LABEL, removeEquipmentFiles, uploadEquipmentPhoto } from '@/components/FieldEquipment';
import FieldNav from '@/components/FieldNav';
import { STATUS_LABELS, signedUrls } from '@/components/FieldParts';
import Icon from '@/components/Icon';
import Modal from '@/components/Modal';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import Segmented from '@/components/ui/Segmented';
import Stat from '@/components/ui/Stat';
import { formatDate } from '@/lib/api';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import s from '@/styles/field.module.css';
import { confirmDialog } from '@/components/ConfirmDialog';

export default function FieldEquipment() {
  return <AppShell><EquipmentApp /></AppShell>;
}

type Show = 'all' | 'attention' | 'active' | 'retired';
const blank = (value: any) => (value === null || value === undefined ? '' : String(value));
const needsAttention = (e: any) => e.status === 'active' && (e.warranty_state === 'ending' || e.service_state === 'due' || e.service_state === 'overdue');

function EquipmentApp() {
  const router = useRouter();
  const account = useAccount();
  const [data, setData] = useState<any>(null);
  const [error, setError] = useState('');
  const [editing, setEditing] = useState<any>(null);
  const [openId, setOpenId] = useState('');
  const [settings, setSettings] = useState(false);
  const [show, setShow] = useState<Show>('all');
  const [search, setSearch] = useState('');

  const load = async () => {
    try {
      setData(await rpc('field', 'equipment_list'));
      setError('');
    } catch (err: any) {
      setError(err.message);
    }
  };
  useEffect(() => { load(); }, []);

  // ?unit=<id> opens a unit (bell alerts link here); ?new=1&customer=… starts a new one from a job
  useEffect(() => {
    if (!router.isReady) return;
    const { unit, new: fresh, customer, customer_id: customerId } = router.query;
    if (typeof unit === 'string') setOpenId(unit);
    if (fresh === '1') setEditing({ customer_name: typeof customer === 'string' ? customer : '', customer_id: typeof customerId === 'string' ? customerId : '' });
  }, [router.isReady]);

  const close = () => {
    setOpenId('');
    if (router.query.unit) router.replace({ pathname: router.pathname }, undefined, { shallow: true });
  };

  const canEdit = !!data?.can_edit && !!account?.canEdit;
  const canManage = !!data?.can_manage || !!account?.isManager;
  const list: any[] = data?.equipment || [];
  const stats = data?.stats || {};
  const countOf = (key: Show) => list.filter((e) => key === 'all' || (key === 'attention' ? needsAttention(e) : e.status === key)).length;
  const shown = useMemo(() => {
    const q = search.trim().toLowerCase();
    return list.filter((e) => (show === 'all' || (show === 'attention' ? needsAttention(e) : e.status === show))
      && (!q || [e.label, e.customer_name, e.serial_number, e.site_address, e.location_note].some((v) => String(v || '').toLowerCase().includes(q))));
  }, [list, show, search]);
  const filtered = show !== 'all' || !!search.trim();
  const clear = () => { setShow('all'); setSearch(''); };

  return (
    <div className="stack">
      <FieldNav />
      <div className="page-head">
        <div>
          <h1>Equipment</h1>
          <p className="muted">The units you look after at customer sites. Link them to jobs and each one keeps its own service history.</p>
        </div>
        <div style={{ display: 'flex', gap: 8, flexWrap: 'wrap' }}>
          {canManage && data && <button className="ghost" onClick={() => setSettings(true)}><Icon name="bell" size={15} /> Alerts</button>}
          {canEdit && <button className="primary" onClick={() => setEditing({})}><Icon name="plus" size={16} /> New unit</button>}
        </div>
      </div>
      <ErrorNotice message={error} onRetry={load} />

      {data && list.length > 0 && (
        <div className={s.tiles}>
          <Stat label="In use" value={<span className={s.num}>{stats.active || 0}</span>} note={`${list.length - (stats.active || 0)} retired`} />
          <Stat label="Warranty ending" value={<span className={s.num}>{stats.warranty_ending || 0}</span>} note={`In the next ${data.settings?.warranty_lead_days || 30} days`} tone={stats.warranty_ending ? 'warn' : undefined} />
          <Stat label="Service due" value={<span className={s.num}>{stats.service_due || 0}</span>} note="In the next 14 days" tone={stats.service_due ? 'warn' : undefined} />
          <Stat label="Service overdue" value={<span className={s.num}>{stats.service_overdue || 0}</span>} note={stats.service_overdue ? 'Book a visit' : 'Nothing late'} tone={stats.service_overdue ? 'bad' : 'good'} />
        </div>
      )}

      {data && countOf('attention') > 0 && show !== 'attention' && (
        <div className={s.attention} role="note" aria-label="Needs attention">
          <Icon name="warn" size={16} />
          <span><strong>Needs attention</strong>{countOf('attention')} {countOf('attention') === 1 ? 'unit has' : 'units have'} a warranty ending or a service due</span>
          <button type="button" className="small" onClick={() => setShow('attention')}>Show them</button>
        </div>
      )}

      {data && list.length > 0 && (
        <div className={s.toolbar} role="search" aria-label="Find equipment">
          <input type="search" aria-label="Search equipment" placeholder="Search by unit, customer, serial or site" value={search} onChange={(e) => setSearch(e.target.value)} />
          <div className={s.segWrap}>
            <Segmented label="Show equipment" value={show} onChange={setShow}
              options={([['all', 'All'], ['attention', 'Needs attention'], ['active', 'In use'], ['retired', 'Retired']] as const).map(([value, label]) => ({ value, label: `${label} (${countOf(value)})` }))} />
          </div>
          {filtered && <button type="button" className="small ghost" onClick={clear}>Clear filters</button>}
          <span className={`${s.toolbarEnd} ${s.num}`} role="status" aria-live="polite">{shown.length} {shown.length === 1 ? 'unit' : 'units'}</span>
        </div>
      )}

      {!data && !error && <SkeletonTable rows={4} columns={5} />}
      {data && list.length === 0 && (
        <div className="card">
          <EmptyState icon="settings" title="No equipment yet" line="Record the boilers, air conditioners, lifts or machines you service, with serial numbers and warranty dates."
            action={canEdit ? { label: 'New unit', onClick: () => setEditing({}) } : undefined} />
        </div>
      )}
      {list.length > 0 && shown.length === 0 && (
        <div className="card"><EmptyState compact icon="search" title="No units match" line="Try another word or show every unit." action={{ label: 'Clear filters', onClick: clear }} /></div>
      )}
      {shown.length > 0 && (
        <div className="card table-wrap">
          <table>
            <thead><tr><th>Unit</th><th className={s.hidePhone}>Customer and site</th><th className={s.hidePhone}>Warranty</th><th>Service</th><th><span className="sr-only">Actions</span></th></tr></thead>
            <tbody>
              {shown.map((e) => (
                <tr key={e.id} {...rowOpener(() => setOpenId(e.id))} aria-label={`Open ${e.label}`}>
                  <td>
                    <strong>{e.label}</strong>
                    {e.status === 'retired' && <span className="badge" style={{ marginLeft: 6 }}>Retired</span>}
                    <div className="muted" style={{ fontSize: 'var(--text-xs)' }}>{[e.serial_number ? `Serial ${e.serial_number}` : '', e.location_note].filter(Boolean).join(' · ')}</div>
                    <div className={`muted ${s.phoneOnly}`} style={{ fontSize: 'var(--text-xs)' }}>{e.customer_name}</div>
                  </td>
                  <td className={s.hidePhone}>{e.customer_name}<div className="muted" style={{ fontSize: 'var(--text-xs)' }}>{e.site_address}</div></td>
                  <td className={s.hidePhone}>
                    {e.warranty_ends ? <>{formatDate(e.warranty_ends)}{e.warranty_state && e.warranty_state !== 'covered' && <div><span className={`badge ${WARRANTY_LABEL[e.warranty_state][1]}`}>{WARRANTY_LABEL[e.warranty_state][0]}</span></div>}</> : <span className="muted">Not recorded</span>}
                  </td>
                  <td>
                    {e.next_service_on ? <>{formatDate(e.next_service_on)}{e.service_state && e.service_state !== 'planned' && <div><span className={`badge ${SERVICE_LABEL[e.service_state][1]}`}>{SERVICE_LABEL[e.service_state][0]}</span></div>}</> : <span className="muted">No plan</span>}
                    {e.jobs > 0 && <div className="muted" style={{ fontSize: 'var(--text-xs)' }}>{e.jobs} {e.jobs === 1 ? 'visit' : 'visits'}</div>}
                  </td>
                  <td className={s.rowActions}>
                    {canEdit && <button className="small ghost" onClick={() => setEditing(e)} aria-label={`Edit ${e.label}`}>Edit</button>}
                  </td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      )}

      {openId && <UnitDrawer id={openId} canEdit={canEdit} canManage={canManage} onClose={close}
        onEdit={(unit) => { close(); setEditing(unit); }} onChanged={load} onDeleted={async () => { close(); await load(); }} />}
      {editing && <UnitForm unit={editing} customers={data?.customers || []} kinds={data?.kinds || []}
        onClose={() => setEditing(null)} onSaved={async (saved) => { setEditing(null); await load(); setOpenId(saved.id); }} />}
      {settings && data && <AlertSettings value={data.settings} onClose={() => setSettings(false)} onSaved={async () => { setSettings(false); await load(); }} />}
    </div>
  );
}

function UnitDrawer({ id, canEdit, canManage, onClose, onEdit, onChanged, onDeleted }: {
  id: string; canEdit: boolean; canManage: boolean; onClose: () => void; onEdit: (unit: any) => void; onChanged: () => void; onDeleted: () => Promise<void>;
}) {
  const [unit, setUnit] = useState<any>(null);
  const [error, setError] = useState('');
  const [urls, setUrls] = useState<Record<string, string>>({});
  const [uploading, setUploading] = useState(0);
  const { busy, run } = useSubmit();

  useEffect(() => {
    rpc('field', 'equipment_detail', { p_id: id }).then((row) => { setUnit(row); setError(''); }).catch((err) => setError(err.message));
  }, [id]);
  const photos: any[] = unit?.photos || [];
  useEffect(() => {
    signedUrls(photos.map((p) => p.storage_path)).then(setUrls).catch(() => setUrls({}));
  }, [photos.map((p) => p.id).join()]);

  const pick = async (event: ChangeEvent<HTMLInputElement>) => {
    const files = Array.from(event.target.files || []).filter((file) => file.type.startsWith('image/'));
    event.target.value = '';
    if (!files.length) return;
    if (files.some((file) => file.size > 15 * 1024 * 1024)) return toast.error('That picture is too big', { detail: 'Choose pictures under 15 MB' });
    setUploading(files.length);
    let latest: any = null;
    for (const file of files) {
      try {
        const path = await uploadEquipmentPhoto(id, file);
        latest = await rpc('field', 'equipment_add_photo', { p_id: id, p_path: path, p_caption: '' });
      } catch (err: any) {
        toast.error('A picture didn’t upload', { detail: err.message });
      }
      setUploading((count) => count - 1);
    }
    if (latest) {
      setUnit(latest);
      onChanged();
      toast.success('Photos added');
    }
  };

  const removePhoto = (photo: any) => run(async () => {
    if (!(await confirmDialog('Remove this photo? It can’t be brought back.'))) return;
    try {
      const result = await rpc('field', 'equipment_remove_photo', { p_photo: photo.id });
      await removeEquipmentFiles([result.storage_path]).catch(() => undefined);
      setUnit(result.equipment);
      onChanged();
      toast.success('Photo removed');
    } catch (err: any) {
      toast.error('The photo wasn’t removed', { detail: err.message });
    }
  });

  const remove = () => run(async () => {
    if (!(await confirmDialog(`Delete ${unit.label}? Its photos and links to jobs go too. The jobs stay. This can’t be undone.`))) return;
    try {
      const result = await rpc('field', 'equipment_delete', { p_id: id });
      await removeEquipmentFiles(result.storage_paths || []).catch(() => undefined);
      toast.success('Unit deleted');
      await onDeleted();
    } catch (err: any) {
      toast.error('The unit wasn’t deleted', { detail: err.message });
    }
  });

  const custom = Object.entries(unit?.custom || {});
  const history: any[] = unit?.history || [];
  return (
    <Drawer open title={unit?.label || 'Equipment'} subtitle={unit ? `${unit.customer_name}${unit.site_address ? `, ${unit.site_address}` : ''}` : undefined} onClose={onClose}
      footer={unit ? <>
        {canManage && <button className="ghost danger" onClick={remove} disabled={busy}>Delete</button>}
        {canEdit && <button className="primary" onClick={() => onEdit(unit)}>Edit</button>}
      </> : undefined}>
      {error && <ErrorNotice message={error} />}
      {!unit && !error && <p className="muted">Loading…</p>}
      {unit && (
        <div style={{ display: 'grid', gap: 16 }}>
          <Facts items={[
            ['Type', unit.kind], ['Make', unit.make], ['Model', unit.model], ['Serial number', unit.serial_number],
            ['Where on site', unit.location_note], ['Installed', unit.installed_on ? formatDate(unit.installed_on) : null],
            ['Warranty ends', unit.warranty_ends ? <>{formatDate(unit.warranty_ends)} {unit.warranty_state && <span className={`badge ${WARRANTY_LABEL[unit.warranty_state][1]}`}>{WARRANTY_LABEL[unit.warranty_state][0]}</span>}</> : null],
            ['Service every', unit.service_every_months ? `${unit.service_every_months} ${unit.service_every_months === 1 ? 'month' : 'months'}` : null],
            ['Last service', unit.last_service_on ? formatDate(unit.last_service_on) : null],
            ['Next service', unit.next_service_on ? <>{formatDate(unit.next_service_on)} {unit.service_state && <span className={`badge ${SERVICE_LABEL[unit.service_state][1]}`}>{SERVICE_LABEL[unit.service_state][0]}</span>}</> : null],
            ['Status', unit.status === 'retired' ? 'Retired' : 'In use'],
            ...custom.map(([key, value]) => [key, String(value)] as [string, string]),
            ['Notes', unit.notes],
          ]} />

          <section aria-labelledby="unit-photos">
            <h3 id="unit-photos" style={{ margin: '0 0 8px' }}>Photos</h3>
            {photos.length === 0 && !canEdit && <p className="muted" style={{ margin: 0 }}>No photos.</p>}
            <div className={s.photos}>
              {photos.map((photo) => (
                <figure key={photo.id} className={s.photo}>
                  {urls[photo.storage_path] ? <a href={urls[photo.storage_path]} target="_blank" rel="noreferrer"><img src={urls[photo.storage_path]} alt={photo.caption || `Photo of ${unit.label}`} loading="lazy" /></a> : null}
                  {canEdit && <button type="button" onClick={() => removePhoto(photo)} disabled={busy} aria-label="Remove photo"><Icon name="x" size={14} /></button>}
                </figure>
              ))}
              {canEdit && photos.length < 20 && (
                <label className={s.upload} style={{ position: 'relative' }}>
                  <input type="file" accept="image/*" capture="environment" multiple onChange={pick} aria-label="Add photos" disabled={uploading > 0} />
                  <Icon name="plus" size={20} />
                  <span>{uploading ? `Uploading ${uploading}…` : 'Add photos'}</span>
                </label>
              )}
            </div>
          </section>

          <section aria-labelledby="unit-history">
            <h3 id="unit-history" style={{ margin: '0 0 8px' }}>Service history</h3>
            {history.length === 0 && <p className="muted" style={{ margin: 0 }}>No visits yet. Link this unit on a job page and the visit shows here.</p>}
            {history.map((h) => (
              <div key={h.job_id} className={s.partRow}>
                <div style={{ minWidth: 0 }}>
                  <Link href={`/dashboard/field/jobs/${h.job_id}`}><strong>{h.number}</strong></Link> {h.title}
                  <div className="muted" style={{ fontSize: 'var(--text-xs)' }}>{[h.technician, h.note, h.work_summary].filter(Boolean).join(' · ')}</div>
                </div>
                <span className="muted" style={{ fontSize: 'var(--text-sm)' }}>{formatDate(h.date)}</span>
                <span className="badge">{STATUS_LABELS[h.status] || h.status}</span>
              </div>
            ))}
          </section>
        </div>
      )}
    </Drawer>
  );
}

function UnitForm({ unit, customers, kinds, onClose, onSaved }: {
  unit: any; customers: any[]; kinds: string[]; onClose: () => void; onSaved: (saved: any) => Promise<void>;
}) {
  const [form, setForm] = useState({
    customer_id: blank(unit.customer_id), customer_name: blank(unit.customer_name), site_address: blank(unit.site_address), kind: blank(unit.kind),
    make: blank(unit.make), model: blank(unit.model), serial_number: blank(unit.serial_number), installed_on: blank(unit.installed_on),
    warranty_ends: blank(unit.warranty_ends), location_note: blank(unit.location_note), service_every_months: blank(unit.service_every_months),
    last_service_on: blank(unit.last_service_on), next_service_on: blank(unit.next_service_on), notes: blank(unit.notes), status: unit.status || 'active'
  });
  const [custom, setCustom] = useState<{ key: string; value: string }[]>(
    Object.entries(unit.custom || {}).map(([key, value]) => ({ key, value: String(value) })));
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const set = (key: string, value: string) => setForm((f) => ({ ...f, [key]: value }));
  const chooseCustomer = (cid: string) => {
    const c = customers.find((row) => row.id === cid);
    setForm((f) => ({ ...f, customer_id: cid, customer_name: c ? c.name : f.customer_name, site_address: f.site_address || (c?.address || '') }));
  };

  const submit = (event: FormEvent) => {
    event.preventDefault();
    return run(async () => {
      try {
        const fields: Record<string, string> = {};
        for (const row of custom) if (row.key.trim() && row.value.trim()) fields[row.key.trim()] = row.value.trim();
        const saved = await rpc('field', 'equipment_save', { p_id: unit.id || null, p_data: { ...form, custom: fields } });
        toast.success(unit.id ? 'Unit saved' : 'Unit recorded');
        await onSaved(saved);
      } catch (err: any) {
        setError(err.message);
      }
    });
  };

  return (
    <Modal title={unit.id ? `Edit ${unit.label}` : 'New unit'} onClose={onClose}>
      <form onSubmit={submit} style={{ display: 'grid', gap: 14 }}>
        <div className="form-grid">
          <label>Customer
            <select value={form.customer_id} onChange={(e) => chooseCustomer(e.target.value)}>
              <option value="">Not in accounting yet (type the name)</option>
              {customers.map((c) => <option key={c.id} value={c.id}>{c.name}</option>)}
            </select>
          </label>
          <label>Customer name<input required maxLength={200} value={form.customer_name} onChange={(e) => set('customer_name', e.target.value)} /></label>
          <label style={{ gridColumn: '1 / -1' }}>Site address<input maxLength={500} value={form.site_address} onChange={(e) => set('site_address', e.target.value)} /></label>
          <label>Type<input required maxLength={80} list="equipment-kinds" value={form.kind} onChange={(e) => set('kind', e.target.value)} placeholder="Boiler" />
            <datalist id="equipment-kinds">{kinds.map((k) => <option key={k} value={k} />)}</datalist>
          </label>
          <label>Make<input maxLength={80} value={form.make} onChange={(e) => set('make', e.target.value)} placeholder="Worcester Bosch" /></label>
          <label>Model<input maxLength={120} value={form.model} onChange={(e) => set('model', e.target.value)} placeholder="Greenstar 30i" /></label>
          <label>Serial number<input maxLength={80} value={form.serial_number} onChange={(e) => set('serial_number', e.target.value)} /></label>
          <label>Installed on<input type="date" value={form.installed_on} onChange={(e) => set('installed_on', e.target.value)} /></label>
          <label>Warranty ends<input type="date" value={form.warranty_ends} onChange={(e) => set('warranty_ends', e.target.value)} /></label>
          <label style={{ gridColumn: '1 / -1' }}>Where it is on site<input maxLength={500} value={form.location_note} onChange={(e) => set('location_note', e.target.value)} placeholder="Kitchen cupboard, left of the sink" /></label>
          <label>Service every (months)<input type="number" min="1" max="120" value={form.service_every_months} onChange={(e) => set('service_every_months', e.target.value)} placeholder="12" /></label>
          <label>Last service<input type="date" value={form.last_service_on} onChange={(e) => set('last_service_on', e.target.value)} /></label>
          <label>Next service<input type="date" value={form.next_service_on} onChange={(e) => set('next_service_on', e.target.value)} /></label>
          <label>Status
            <select value={form.status} onChange={(e) => set('status', e.target.value)}>
              <option value="active">In use</option>
              <option value="retired">Retired</option>
            </select>
          </label>
        </div>
        <p className="muted" style={{ margin: 0, fontSize: 'var(--text-sm)' }}>Leave the next service empty to plan it from the last service or the install date. A finished job linked to the unit moves it on.</p>

        <fieldset className="card" style={{ display: 'grid', gap: 8, margin: 0 }}>
          <legend style={{ fontWeight: 600 }}>Custom fields</legend>
          {custom.length === 0 && <p className="muted" style={{ margin: 0, fontSize: 'var(--text-sm)' }}>Anything else worth knowing, like refrigerant type, fuel or filter size.</p>}
          {custom.map((row, i) => (
            <div key={i} style={{ display: 'grid', gridTemplateColumns: 'minmax(0, 1fr) minmax(0, 1.5fr) auto', gap: 6, alignItems: 'end' }}>
              <label>{i === 0 ? 'Name' : <span className="sr-only">Name</span>}<input maxLength={60} value={row.key} onChange={(e) => setCustom(custom.map((r, n) => (n === i ? { ...r, key: e.target.value } : r)))} /></label>
              <label>{i === 0 ? 'Value' : <span className="sr-only">Value</span>}<input maxLength={500} value={row.value} onChange={(e) => setCustom(custom.map((r, n) => (n === i ? { ...r, value: e.target.value } : r)))} /></label>
              <button type="button" className="ghost small" aria-label="Remove field" onClick={() => setCustom(custom.filter((_, n) => n !== i))}><Icon name="x" size={14} /></button>
            </div>
          ))}
          {custom.length < 50 && <div><button type="button" className="small ghost" onClick={() => setCustom([...custom, { key: '', value: '' }])}><Icon name="plus" size={14} /> Add a field</button></div>}
        </fieldset>

        <label>Notes<textarea rows={2} maxLength={4000} value={form.notes} onChange={(e) => set('notes', e.target.value)} /></label>
        <ErrorNotice message={error} />
        <div className="form-actions" style={{ marginTop: 0 }}>
          <button className="primary" disabled={busy} aria-busy={busy}>{busy ? 'Saving…' : unit.id ? 'Save' : 'Record unit'}</button>
          <button type="button" onClick={onClose}>Cancel</button>
        </div>
      </form>
    </Modal>
  );
}

function AlertSettings({ value, onClose, onSaved }: { value: any; onClose: () => void; onSaved: () => Promise<void> }) {
  const [on, setOn] = useState(value?.equipment_alerts !== false);
  const [lead, setLead] = useState(String(value?.warranty_lead_days || 30));
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const submit = (event: FormEvent) => {
    event.preventDefault();
    return run(async () => {
      try {
        await rpc('field', 'equipment_save_settings', { p_data: { equipment_alerts: on, warranty_lead_days: lead } });
        toast.success('Alerts saved');
        await onSaved();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };
  return (
    <Modal title="Equipment alerts" onClose={onClose}>
      <form onSubmit={submit} style={{ display: 'grid', gap: 12 }}>
        <p className="muted" style={{ margin: 0 }}>Owners and admins get a bell alert each morning when a warranty is ending or has ended, and when a service is due within 14 days or is overdue.</p>
        <label className={s.inlineCheck}><input type="checkbox" checked={on} onChange={(e) => setOn(e.target.checked)} /> Send equipment alerts</label>
        <label>Warn this many days before a warranty ends<input type="number" min="1" max="365" required value={lead} onChange={(e) => setLead(e.target.value)} /></label>
        <ErrorNotice message={error} />
        <div className="form-actions" style={{ marginTop: 0 }}>
          <button className="primary" disabled={busy} aria-busy={busy}>{busy ? 'Saving…' : 'Save'}</button>
          <button type="button" onClick={onClose}>Cancel</button>
        </div>
      </form>
    </Modal>
  );
}
