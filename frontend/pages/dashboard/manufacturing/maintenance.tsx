import { FormEvent, useEffect, useState } from 'react';
import AppShell, { useAccount } from '@/components/AppShell';
import ErrorNotice from '@/components/ErrorNotice';
import EmptyState from '@/components/EmptyState';
import Icon from '@/components/Icon';
import Modal from '@/components/Modal';
import ManufacturingNav from '@/components/ManufacturingNav';
import { Attention, withCount, Lookups, PRIORITY, REQUEST_STATUS, Status, addDays, minutes, qty, ref, text, useLookups } from '@/components/MfgKit';
import { SkeletonStats, SkeletonTable } from '@/components/Skeleton';
import Segmented from '@/components/ui/Segmented';
import { toast } from '@/components/Toast';
import { api, formatDate, money, today } from '@/lib/api';
import { rows, rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import s from '@/styles/manufacturing.module.css';
import { confirmDialog } from '@/components/ConfirmDialog';

export default function ManufacturingMaintenance() {
  return <AppShell><MaintenanceApp /></AppShell>;
}

const COLUMNS = [
  { key: 'new', tone: 'var(--stage-1)', label: 'New', statuses: ['new'] },
  { key: 'in_progress', tone: 'var(--accent)', label: 'In progress', statuses: ['in_progress'] },
  { key: 'repaired', tone: 'var(--good)', label: 'Repaired', statuses: ['repaired'] },
  { key: 'closed', tone: 'var(--faint)', label: 'Scrapped or cancelled', statuses: ['scrapped', 'cancelled'] }
];

function MaintenanceApp() {
  const canEdit = useAccount()?.canEdit;
  const lookups = useLookups();
  const [metrics, setMetrics] = useState<any>(null);
  const [equipment, setEquipment] = useState<any[] | null>(null);
  const [requests, setRequests] = useState<any[]>([]);
  const [schedules, setSchedules] = useState<any[]>([]);
  const [vendors, setVendors] = useState<any[]>([]);
  const [error, setError] = useState('');
  const [tab, setTab] = useState<'requests' | 'equipment' | 'schedules'>('requests');
  const [requestForm, setRequestForm] = useState<any>(null);
  const [equipmentForm, setEquipmentForm] = useState<any>(null);
  const [scheduleForm, setScheduleForm] = useState<any>(null);
  const [logging, setLogging] = useState<any>(null);
  const { busy, run } = useSubmit();
  const [search, setSearch] = useState('');
  const [kind, setKind] = useState<'all' | 'corrective' | 'preventive'>('all');

  const load = async () => {
    try {
      const [m, e, r, sc] = await Promise.all([
        rpc('mfg', 'maintenance_metrics'),
        rows('mfg', 'equipment', (q) => q.order('name')),
        rows('mfg', 'maint_requests', (q) => q.order('created_at', { ascending: false }).limit(300)),
        rows('mfg', 'maint_schedules', (q) => q.order('name'))
      ]);
      setMetrics(m);
      setEquipment(e);
      setRequests(r);
      setSchedules(sc);
      setError('');
    } catch (err: any) {
      setError(err.message);
    }
  };

  useEffect(() => {
    load();
    api.get('/api/accounting/vendors').then((list) => setVendors(Array.isArray(list) ? list : [])).catch(() => setVendors([]));
  }, []);

  const machine = (id: string) => (equipment || []).find((e) => e.id === id);
  const per = (id: string) => (metrics?.equipment || []).find((e: any) => e.equipment_id === id) || {};

  const move = (request: any, status: string) => run(async () => {
    if ((status === 'scrapped' || status === 'cancelled') &&
      !(await confirmDialog(`${status === 'scrapped' ? 'Scrap' : 'Cancel'} ${ref('MR', request.number)} ${request.title}?`))) return;
    try {
      await rpc('mfg', 'move_request', { p_id: request.id, p_status: status });
      toast.success(`Moved to ${REQUEST_STATUS[status][0].toLowerCase()}`, { detail: `${ref('MR', request.number)} ${request.title}` });
      await load();
    } catch (err: any) {
      toast.error(err.message);
    }
  });

  const plan = () => run(async () => {
    try {
      const made = await rpc<number>('mfg', 'plan_maintenance', { p_days: 14 });
      if (made) toast.success(`${made} maintenance ${made === 1 ? 'request' : 'requests'} planned`, { detail: 'For anything due in the next 14 days' });
      else toast.info('Nothing due in the next 14 days', { detail: 'Every schedule is up to date' });
      await load();
    } catch (err: any) {
      toast.error(err.message);
    }
  });

  const nextDue = (sc: any) => {
    const m = machine(sc.equipment_id);
    const date = sc.every_days ? addDays(sc.last_done_on || sc.created_at.slice(0, 10), sc.every_days) : null;
    const hoursLeft = sc.every_hours ? Number(sc.last_done_hours) + Number(sc.every_hours) - Number(m?.usage_hours || 0) : null;
    return { date, hoursLeft };
  };

  const open = requests.filter((r) => r.status === 'new' || r.status === 'in_progress');
  const overdue = open.filter((r) => r.scheduled_date && r.scheduled_date < today());
  const words = search.trim().toLowerCase();
  const shownRequests = requests
    .filter((r) => kind === 'all' || r.kind === kind)
    .filter((r) => !words || `${ref('MR', r.number)} ${r.title} ${machine(r.equipment_id)?.name || ''}`.toLowerCase().includes(words));
  const clear = () => { setSearch(''); setKind('all'); };
  const highOpen = open.filter((r) => r.priority === 'high' && !overdue.includes(r));
  const dueSchedules = schedules.filter((sc) => {
    if (!sc.active || !equipment) return false;
    const { date, hoursLeft } = nextDue(sc);
    const soon = (date && date <= addDays(today(), 14)) || (hoursLeft != null && hoursLeft <= Number(sc.every_hours) * 0.1);
    return soon && !requests.some((r) => r.schedule_id === sc.id && (r.status === 'new' || r.status === 'in_progress'));
  });

  return (
    <div className={`stack ${s.page}`}>
      <ManufacturingNav />
      <div className="page-head">
        <div>
          <h1>Maintenance</h1>
          <p className="muted">Keep machines running: planned servicing on a schedule, quick repair requests when something breaks, and what it all costs.</p>
        </div>
        {canEdit && <button className="primary" disabled={!equipment?.length} onClick={() => setRequestForm({})}><Icon name="plus" size={16} /> New request</button>}
      </div>

      <ErrorNotice message={error} onRetry={() => load()} />

      {metrics && equipment && (
        <Attention tone={overdue.length ? 'danger' : 'warn'}
          calm={equipment.length ? 'Nothing overdue and every schedule due soon is already planned.' : undefined}
          items={[
            ...overdue.map((r) => ({ key: `o-${r.id}`, tag: 'Overdue', text: <>{ref('MR', r.number)} · {r.title} · was due {formatDate(r.scheduled_date)}</>, onClick: () => setRequestForm(r), action: 'Open' })),
            ...highOpen.map((r) => ({ key: `h-${r.id}`, tag: 'High priority', text: <>{ref('MR', r.number)} · {r.title}</>, onClick: () => setRequestForm(r), action: 'Open' })),
            ...dueSchedules.map((sc) => ({ key: `s-${sc.id}`, tag: 'Servicing due', text: <>{sc.name} on {machine(sc.equipment_id)?.name || 'equipment'} is due within 14 days and not planned</>,
              onClick: canEdit ? plan : () => setTab('schedules'), action: canEdit ? 'Plan servicing' : 'See schedules' }))
          ]} />
      )}

      {!metrics ? (error ? null : <SkeletonStats count={4} />) : (
        <div className={s.tiles}>
          <button type="button" className={`${s.tile} ${overdue.length ? s.tileBad : ''}`} onClick={() => setTab('requests')}>
            <span className={s.tileLabel}><Icon name="settings" size={15} /> Open requests</span>
            <span className={s.tileValue}>{metrics.open}</span>
            <span className={s.tileNote}>{overdue.length ? <span className={s.late}>{overdue.length} overdue</span> : 'Nothing overdue'}</span>
          </button>
          <div className={s.tile}>
            <span className={s.tileLabel}><Icon name="clock" size={15} /> Time between breakdowns</span>
            <span className={s.tileValue}>{metrics.mtbf_days == null ? '—' : `${qty(metrics.mtbf_days)} days`}</span>
            <span className={s.tileNote}>{metrics.failures} {Number(metrics.failures) === 1 ? 'breakdown' : 'breakdowns'} so far</span>
          </div>
          <div className={s.tile}>
            <span className={s.tileLabel}><Icon name="warn" size={15} /> Time to repair</span>
            <span className={s.tileValue}>{metrics.mttr_hours == null ? '—' : `${qty(metrics.mttr_hours)} h`}</span>
            <span className={s.tileNote}>From reported to fixed, on average</span>
          </div>
          <div className={s.tile}>
            <span className={s.tileLabel}><Icon name="money" size={15} /> Spent</span>
            <span className={s.tileValue}>{money(metrics.spend)}</span>
            <span className={s.tileNote}>On {(equipment || []).length} {(equipment || []).length === 1 ? 'machine' : 'machines'}</span>
          </div>
        </div>
      )}

      <div className="tabs" role="tablist">
        <button role="tab" aria-selected={tab === 'requests'} className={tab === 'requests' ? 'active' : ''} onClick={() => setTab('requests')}>Requests {open.length > 0 && <span className="count-pill">{open.length}</span>}</button>
        <button role="tab" aria-selected={tab === 'equipment'} className={tab === 'equipment' ? 'active' : ''} onClick={() => setTab('equipment')}>Equipment</button>
        <button role="tab" aria-selected={tab === 'schedules'} className={tab === 'schedules' ? 'active' : ''} onClick={() => setTab('schedules')}>Schedules</button>
      </div>

      {!equipment ? (error ? null : <SkeletonTable rows={3} columns={5} />) : equipment.length === 0 ? (
        <div className="card">
          <EmptyState icon="settings" title="No equipment yet" line="Add the machines and tools you look after. Then schedule servicing, and log a request when something breaks."
            action={canEdit ? { label: 'Add equipment', onClick: () => setEquipmentForm({}) } : undefined} />
        </div>
      ) : tab === 'requests' ? (
        <>
        <div className={s.toolbar}>
          <input type="search" aria-label="Search requests" placeholder="Search by number, problem or machine" value={search} onChange={(e) => setSearch(e.target.value)} />
          <Segmented label="Kind of request" value={kind} onChange={setKind} options={[
            { value: 'all', label: withCount('All', requests.length) },
            { value: 'corrective', label: withCount('Repairs', requests.filter((r) => r.kind !== 'preventive').length) },
            { value: 'preventive', label: withCount('Planned', requests.filter((r) => r.kind === 'preventive').length) }
          ]} />
          {(search || kind !== 'all') && <button type="button" className="ghost small" onClick={clear}>Clear filters</button>}
          <span className={s.toolbarEnd} aria-live="polite">{shownRequests.length} {shownRequests.length === 1 ? 'request' : 'requests'}</span>
        </div>
        {shownRequests.length === 0 && requests.length > 0 ? (
          <div className="card"><EmptyState compact icon="search" title="No requests match" line="Try another word or show every kind." action={{ label: 'Clear filters', onClick: clear }} /></div>
        ) : (
        <div className={s.board}>
          {COLUMNS.map((col) => {
            const list = shownRequests.filter((r) => col.statuses.includes(r.status));
            return (
              <section key={col.key} className={s.column} style={{ ['--tone' as any]: col.tone }} aria-label={col.label}>
                <div className={s.columnHead}><span className={s.stagePill}>{col.label}</span><span className={s.count}>{list.length}</span></div>
                {list.length === 0 ? <div className={s.empty}>{col.key === 'new' ? (canEdit ? <button type="button" className="ghost small" onClick={() => setRequestForm({})}>Log a request</button> : 'No new requests') : 'None'}</div> : list.slice(0, 40).map((r) => {
                  const late = (r.status === 'new' || r.status === 'in_progress') && r.scheduled_date && r.scheduled_date < today();
                  return (
                    <article key={r.id} className={`${s.card} ${late ? s.isLate : ''}`}>
                      <div className={s.cardTop}>
                        <span className={s.ref}>{ref('MR', r.number)}</span>
                        <span className={`badge ${r.kind === 'preventive' ? 'scheduled' : 'urgent'}`}>{r.kind === 'preventive' ? 'Planned' : 'Repair'}</span>
                      </div>
                      <button type="button" className={s.cardTitle} onClick={() => setRequestForm(r)}>{r.title}</button>
                      <div className={s.cardMeta}>
                        <span>{machine(r.equipment_id)?.name || 'Equipment'}</span>
                        {r.priority === 'high' && <span className={s.late}>High priority</span>}
                        {r.scheduled_date && <span className={late ? s.late : ''}><Icon name="clock" size={12} /> {late ? 'Overdue · ' : ''}{formatDate(r.scheduled_date)}</span>}
                        {Number(r.cost) > 0 && <span>{money(r.cost)}</span>}
                      </div>
                      {canEdit && (
                        <div className={s.cardFoot}>
                          <select aria-label={`Move ${ref('MR', r.number)}`} value={r.status} disabled={busy} onChange={(e) => move(r, e.target.value)}>
                            {Object.entries(REQUEST_STATUS).map(([key, [label]]) => <option key={key} value={key}>{label}</option>)}
                          </select>
                        </div>
                      )}
                    </article>
                  );
                })}
              </section>
            );
          })}
        </div>
        )}
        </>
      ) : tab === 'equipment' ? (
        <>
          {canEdit && <div className={s.toolbar}><button type="button" onClick={() => setEquipmentForm({})}><Icon name="plus" size={14} /> Add equipment</button></div>}
          <div className="card table-wrap">
            <table>
              <thead><tr><th>Equipment</th><th className={s.hideSm}>Where</th><th className="num">Running hours</th><th className={`num ${s.hideSm}`}>Breakdowns</th><th className={s.hideSm}>Warranty</th><th><span className="sr-only">Actions</span></th></tr></thead>
              <tbody>
                {equipment.map((e) => {
                  const m = per(e.id);
                  const warranty = e.warranty_until && e.warranty_until >= today();
                  return (
                    <tr key={e.id} className={e.status === 'active' ? '' : s.inactive}>
                      <td className="wrap">
                        <div className={s.name}>
                          <strong>{e.name}</strong>
                          <span className={s.ref}>{[e.category, e.model, e.serial && `Serial ${e.serial}`].filter(Boolean).join(' · ')}</span>
                        </div>
                      </td>
                      <td className={`wrap ${s.hideSm}`}>{e.work_centre_id ? lookups.centreName(e.work_centre_id) : <span className="muted">—</span>}</td>
                      <td className="num">{qty(e.usage_hours)}</td>
                      <td className={`num ${s.hideSm}`}>{m.failures || 0}{m.mtbf_days ? <span className="muted"> · every {qty(m.mtbf_days)} d</span> : ''}</td>
                      <td className={s.hideSm}>{e.status === 'scrapped' ? <span className="badge failed">Scrapped</span> : warranty ? <span className="badge active">Until {formatDate(e.warranty_until)}</span> : <span className="muted">{e.warranty_until ? 'Ended' : '—'}</span>}</td>
                      <td>
                        {canEdit && (
                          <div className="row-actions">
                            {e.status === 'active' && <button type="button" aria-label={`Log hours for ${e.name}`} onClick={() => setLogging(e)}>Log hours</button>}
                            <button type="button" aria-label={`Report a problem with ${e.name}`} onClick={() => setRequestForm({ equipment_id: e.id })}>Report a problem</button>
                            <button type="button" className="ghost" aria-label={`Edit ${e.name}`} onClick={() => setEquipmentForm(e)}>Edit</button>
                          </div>
                        )}
                      </td>
                    </tr>
                  );
                })}
              </tbody>
            </table>
          </div>
        </>
      ) : (
        <>
          {canEdit && (
            <div className={s.toolbar}>
              <button type="button" onClick={() => setScheduleForm({})}><Icon name="plus" size={14} /> New schedule</button>
              {schedules.length > 0 && <button type="button" disabled={busy} aria-busy={busy || undefined} onClick={plan}><Icon name="scheduler" size={14} /> Plan the next 14 days</button>}
            </div>
          )}
          {schedules.length === 0 ? (
            <div className="card"><EmptyState icon="scheduler" title="No servicing schedules" line="Say how often each machine needs servicing, by days or by running hours. Requests are then planned for you before they are due."
              action={canEdit ? { label: 'New schedule', onClick: () => setScheduleForm({}) } : undefined} /></div>
          ) : (
            <div className="card table-wrap">
              <table>
                <thead><tr><th>Servicing</th><th className={s.hideSm}>Every</th><th className={s.hideSm}>Last done</th><th>Next due</th><th><span className="sr-only">Actions</span></th></tr></thead>
                <tbody>
                  {schedules.map((sc) => {
                    const { date, hoursLeft } = nextDue(sc);
                    const dueSoon = (date && date <= addDays(today(), 14)) || (hoursLeft != null && hoursLeft <= Number(sc.every_hours) * 0.1);
                    const pending = requests.some((r) => r.schedule_id === sc.id && (r.status === 'new' || r.status === 'in_progress'));
                    return (
                      <tr key={sc.id} className={sc.active ? '' : s.inactive}>
                        <td className="wrap"><div className={s.name}><strong>{sc.name}</strong><span className={s.ref}>{machine(sc.equipment_id)?.name} · takes {minutes(sc.duration_minutes)}</span></div></td>
                        <td className={s.hideSm}>{[sc.every_days && `${sc.every_days} days`, sc.every_hours && `${qty(sc.every_hours)} running hours`].filter(Boolean).join(' or ')}</td>
                        <td className={s.hideSm}>{formatDate(sc.last_done_on)}</td>
                        <td>
                          <span className={dueSoon && !pending ? s.late : ''}>{dueSoon && !pending ? 'Due soon · ' : ''}
                            {[date && formatDate(date), hoursLeft != null && `${qty(Math.max(0, Math.round(hoursLeft)))} hours left`].filter(Boolean).join(' · ')}
                          </span>
                          {pending && <span className="badge scheduled" style={{ marginLeft: 6 }}>Planned</span>}
                          {!sc.active && <span className="badge inactive" style={{ marginLeft: 6 }}>Paused</span>}
                        </td>
                        <td>{canEdit && <div className="row-actions"><button type="button" aria-label={`Edit ${sc.name}`} onClick={() => setScheduleForm(sc)}>Edit</button></div>}</td>
                      </tr>
                    );
                  })}
                </tbody>
              </table>
            </div>
          )}
        </>
      )}

      {requestForm && <RequestForm request={requestForm.id ? requestForm : undefined} preset={requestForm} equipment={equipment || []} vendors={vendors} onClose={() => setRequestForm(null)} onSaved={load} />}
      {equipmentForm && <EquipmentForm machine={equipmentForm.id ? equipmentForm : undefined} lookups={lookups} vendors={vendors} onClose={() => setEquipmentForm(null)} onSaved={load} />}
      {scheduleForm && <ScheduleForm schedule={scheduleForm.id ? scheduleForm : undefined} equipment={equipment || []} onClose={() => setScheduleForm(null)} onSaved={load} />}
      {logging && <LogHours machine={logging} onClose={() => setLogging(null)} onSaved={load} />}
    </div>
  );
}

function RequestForm({ request, preset, equipment, vendors, onClose, onSaved }: {
  request?: any; preset?: any; equipment: any[]; vendors: any[]; onClose: () => void; onSaved: () => void;
}) {
  const [form, setForm] = useState({
    equipment_id: text(request?.equipment_id ?? preset?.equipment_id ?? equipment.find((e) => e.status === 'active')?.id),
    kind: request?.kind || 'corrective', title: text(request?.title), description: text(request?.description),
    priority: request?.priority || 'normal', scheduled_date: text(request?.scheduled_date), cost: text(request?.cost ?? ''),
    vendor_id: text(request?.vendor_id), note: text(request?.note)
  });
  const [error, setError] = useState('');
  const set = (key: string, value: any) => setForm((current) => ({ ...current, [key]: value }));
  const { busy, run } = useSubmit();
  const machine = equipment.find((e) => e.id === form.equipment_id);

  const save = async () => {
    await rpc('mfg', 'save_request', {
      p_id: request?.id || null,
      p_data: { ...form, cost: form.cost === '' ? '0' : String(Number(form.cost) || 0), vendor_id: form.vendor_id || null, scheduled_date: form.scheduled_date || null }
    });
  };

  const submit = (event: FormEvent) => {
    event.preventDefault();
    return run(async () => {
      try {
        await save();
        toast.success(request ? 'Request saved' : 'Request logged', { detail: form.title });
        await onSaved();
        onClose();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };

  const bill = () => run(async () => {
    try {
      await save();
      const made = await rpc<any>('mfg', 'bill_request', { p_id: request.id });
      toast.success('Bill drafted', { detail: `${made.bill_number || 'Draft bill'} for ${money(made.amount)} is waiting in Accounting` });
      await onSaved();
      onClose();
    } catch (err: any) {
      setError(err.message);
    }
  });

  return (
    <Modal title={request ? `${ref('MR', request.number)} ${REQUEST_STATUS[request.status]?.[0] || ''}` : 'New maintenance request'} onClose={onClose}>
      <form onSubmit={submit}>
        <div className="form-grid">
          {request ? (
            <p style={{ gridColumn: '1 / -1', margin: 0 }}><strong>{machine?.name}</strong> · {request.kind === 'preventive' ? 'Planned servicing' : 'Repair'}</p>
          ) : (
            <>
              <label>Equipment
                <select required value={form.equipment_id} onChange={(e) => set('equipment_id', e.target.value)}>
                  <option value="">Choose</option>
                  {equipment.filter((e) => e.status === 'active').map((e) => <option key={e.id} value={e.id}>{e.name}</option>)}
                </select>
              </label>
              <label>Kind
                <select value={form.kind} onChange={(e) => set('kind', e.target.value)}>
                  <option value="corrective">Something is broken</option>
                  <option value="preventive">Planned servicing</option>
                </select>
              </label>
            </>
          )}
          <label style={{ gridColumn: '1 / -1' }}>What needs doing<input required maxLength={200} value={form.title} onChange={(e) => set('title', e.target.value)} /></label>
          <label>Priority
            <select value={form.priority} onChange={(e) => set('priority', e.target.value)}>
              {Object.entries(PRIORITY).map(([key, label]) => <option key={key} value={key}>{label}</option>)}
            </select>
          </label>
          <label>Planned for<input type="date" value={form.scheduled_date} onChange={(e) => set('scheduled_date', e.target.value)} /></label>
          <label style={{ gridColumn: '1 / -1' }}>Details<textarea rows={2} maxLength={4000} value={form.description} onChange={(e) => set('description', e.target.value)} /></label>
          <label>Cost<input type="number" min="0" step="0.01" inputMode="decimal" disabled={!!request?.bill_id} value={form.cost} onChange={(e) => set('cost', e.target.value)} /></label>
          <label>Done by
            <select value={form.vendor_id} onChange={(e) => set('vendor_id', e.target.value)}>
              <option value="">{machine?.vendor_id ? 'Equipment supplier' : 'In house'}</option>
              {vendors.map((v) => <option key={v.id} value={v.id}>{v.name}</option>)}
            </select>
          </label>
          <label style={{ gridColumn: '1 / -1' }}>Note<textarea rows={2} maxLength={4000} value={form.note} onChange={(e) => set('note', e.target.value)} /></label>
        </div>
        {request?.bill_id && <p className="muted"><Icon name="check" size={14} /> A bill was drafted in Accounting. Change the amount there.</p>}
        <ErrorNotice message={error} />
        <div className="form-actions">
          <button disabled={busy} aria-busy={busy || undefined} className="primary">{request ? 'Save' : 'Log request'}</button>
          {request && !request.bill_id && Number(form.cost) > 0 && (form.vendor_id || machine?.vendor_id) && (
            <button type="button" disabled={busy} aria-busy={busy || undefined} onClick={bill}>Draft a bill for {money(form.cost)}</button>
          )}
          <button type="button" onClick={onClose}>Cancel</button>
        </div>
      </form>
    </Modal>
  );
}

function EquipmentForm({ machine, lookups, vendors, onClose, onSaved }: { machine?: any; lookups: Lookups; vendors: any[]; onClose: () => void; onSaved: () => void }) {
  const [form, setForm] = useState({
    name: text(machine?.name), category: text(machine?.category), model: text(machine?.model), serial: text(machine?.serial),
    vendor_id: text(machine?.vendor_id), work_centre_id: text(machine?.work_centre_id), location_id: text(machine?.location_id),
    bought_on: text(machine?.bought_on), warranty_until: text(machine?.warranty_until), usage_hours: text(machine?.usage_hours ?? 0), note: text(machine?.note)
  });
  const [error, setError] = useState('');
  const set = (key: string, value: any) => setForm((current) => ({ ...current, [key]: value }));
  const { busy, run } = useSubmit();

  const submit = (event: FormEvent) => {
    event.preventDefault();
    return run(async () => {
      try {
        await rpc('mfg', 'save_equipment', {
          p_id: machine?.id || null,
          p_data: {
            ...form, usage_hours: String(Number(form.usage_hours) || 0), vendor_id: form.vendor_id || null,
            work_centre_id: form.work_centre_id || null, location_id: form.location_id || null
          }
        });
        toast.success(machine ? 'Equipment saved' : 'Equipment added', { detail: form.name });
        await onSaved();
        onClose();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };

  return (
    <Modal title={machine ? 'Edit equipment' : 'Add equipment'} onClose={onClose}>
      <form onSubmit={submit}>
        <div className="form-grid">
          <label style={{ gridColumn: '1 / -1' }}>Name<input required maxLength={120} placeholder="e.g. Heat sealer" value={form.name} onChange={(e) => set('name', e.target.value)} /></label>
          <label>Category<input maxLength={80} value={form.category} onChange={(e) => set('category', e.target.value)} /></label>
          <label>Model<input maxLength={120} value={form.model} onChange={(e) => set('model', e.target.value)} /></label>
          <label>Serial number<input maxLength={120} value={form.serial} onChange={(e) => set('serial', e.target.value)} /></label>
          <label>Work centre
            <select value={form.work_centre_id} onChange={(e) => set('work_centre_id', e.target.value)}>
              <option value="">None</option>
              {lookups.centres.map((c) => <option key={c.id} value={c.id}>{c.name}</option>)}
            </select>
          </label>
          <label>Place
            <select value={form.location_id} onChange={(e) => set('location_id', e.target.value)}>
              <option value="">None</option>
              {lookups.locations.map((l) => <option key={l.id} value={l.id}>{l.name}</option>)}
            </select>
          </label>
          <label>Supplier
            <select value={form.vendor_id} onChange={(e) => set('vendor_id', e.target.value)}>
              <option value="">None</option>
              {vendors.map((v) => <option key={v.id} value={v.id}>{v.name}</option>)}
            </select>
          </label>
          <label>Bought on<input type="date" value={form.bought_on} onChange={(e) => set('bought_on', e.target.value)} /></label>
          <label>Warranty until<input type="date" value={form.warranty_until} onChange={(e) => set('warranty_until', e.target.value)} /></label>
          <label>Running hours<input type="number" min="0" step="0.1" inputMode="decimal" value={form.usage_hours} onChange={(e) => set('usage_hours', e.target.value)} /></label>
          <label style={{ gridColumn: '1 / -1' }}>Note<textarea rows={2} maxLength={2000} value={form.note} onChange={(e) => set('note', e.target.value)} /></label>
        </div>
        <p className="muted">Running hours go up on their own while a step runs at this machine’s work centre.</p>
        <ErrorNotice message={error} />
        <div className="form-actions">
          <button disabled={busy} aria-busy={busy || undefined} className="primary">{machine ? 'Save' : 'Add equipment'}</button>
          <button type="button" onClick={onClose}>Cancel</button>
        </div>
      </form>
    </Modal>
  );
}

function ScheduleForm({ schedule, equipment, onClose, onSaved }: { schedule?: any; equipment: any[]; onClose: () => void; onSaved: () => void }) {
  const [form, setForm] = useState({
    equipment_id: text(schedule?.equipment_id ?? equipment.find((e) => e.status === 'active')?.id), name: text(schedule?.name),
    every_days: text(schedule?.every_days), every_hours: text(schedule?.every_hours), last_done_on: text(schedule?.last_done_on),
    duration_minutes: text(schedule?.duration_minutes ?? 60), active: schedule ? !!schedule.active : true
  });
  const [error, setError] = useState('');
  const set = (key: string, value: any) => setForm((current) => ({ ...current, [key]: value }));
  const { busy, run } = useSubmit();

  const submit = (event: FormEvent) => {
    event.preventDefault();
    return run(async () => {
      try {
        await rpc('mfg', 'save_schedule', {
          p_id: schedule?.id || null,
          p_data: { ...form, last_done_on: form.last_done_on || null, ...(schedule ? {} : { active: undefined }) }
        });
        toast.success(schedule ? 'Schedule saved' : 'Schedule added', { detail: form.name });
        await onSaved();
        onClose();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };

  return (
    <Modal title={schedule ? 'Edit schedule' : 'New servicing schedule'} onClose={onClose}>
      <form onSubmit={submit}>
        <div className="form-grid">
          <label>Equipment
            <select required value={form.equipment_id} onChange={(e) => set('equipment_id', e.target.value)}>
              <option value="">Choose</option>
              {equipment.map((e) => <option key={e.id} value={e.id}>{e.name}</option>)}
            </select>
          </label>
          <label>Servicing<input required maxLength={120} placeholder="e.g. Oil and clean" value={form.name} onChange={(e) => set('name', e.target.value)} /></label>
          <label>Every so many days<input type="number" min="1" max="3650" step="1" inputMode="numeric" value={form.every_days} onChange={(e) => set('every_days', e.target.value)} /></label>
          <label>Or running hours<input type="number" min="0.5" step="0.5" inputMode="decimal" value={form.every_hours} onChange={(e) => set('every_hours', e.target.value)} /></label>
          <label>Last done<input type="date" value={form.last_done_on} onChange={(e) => set('last_done_on', e.target.value)} /></label>
          <label>Takes (minutes)<input type="number" min="0" step="5" inputMode="numeric" value={form.duration_minutes} onChange={(e) => set('duration_minutes', e.target.value)} /></label>
          {schedule && (
            <label className={s.check} style={{ gridColumn: '1 / -1' }}>
              <input type="checkbox" checked={form.active} onChange={(e) => set('active', e.target.checked)} /> On (requests are planned for it)
            </label>
          )}
        </div>
        <p className="muted">Fill in days, running hours, or both. Whichever comes first sets when it is due.</p>
        <ErrorNotice message={error} />
        <div className="form-actions">
          <button disabled={busy} aria-busy={busy || undefined} className="primary">{schedule ? 'Save' : 'Add schedule'}</button>
          <button type="button" onClick={onClose}>Cancel</button>
        </div>
      </form>
    </Modal>
  );
}

function LogHours({ machine, onClose, onSaved }: { machine: any; onClose: () => void; onSaved: () => void }) {
  const [hours, setHours] = useState('');
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const submit = (event: FormEvent) => {
    event.preventDefault();
    return run(async () => {
      try {
        const total = await rpc<number>('mfg', 'log_usage', { p_equipment: machine.id, p_hours: Number(hours) });
        toast.success('Hours logged', { detail: `${machine.name} has run ${qty(total)} hours` });
        await onSaved();
        onClose();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };
  return (
    <Modal title={`Log running hours · ${machine.name}`} onClose={onClose}>
      <form onSubmit={submit}>
        <p className="muted" style={{ marginTop: 0 }}>Now at {qty(machine.usage_hours)} hours.</p>
        <label>Hours it ran<input type="number" required min="0.01" step="0.01" inputMode="decimal" autoFocus value={hours} onChange={(e) => setHours(e.target.value)} /></label>
        <ErrorNotice message={error} />
        <div className="form-actions">
          <button disabled={busy} aria-busy={busy || undefined} className="primary">Add hours</button>
          <button type="button" onClick={onClose}>Cancel</button>
        </div>
      </form>
    </Modal>
  );
}
