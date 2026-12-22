import { FormEvent, useEffect, useState } from 'react';
import AppShell from '@/components/AppShell';
import Icon from '@/components/Icon';
import EmptyState from '@/components/EmptyState';
import { SkeletonStats, SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import MediaPicker from '@/components/MediaPicker';
import Modal from '@/components/Modal';
import { priceText } from '@/components/SchedulerForms';
import SchedulerNav, { LOCATIONS } from '@/components/SchedulerNav';
import { api } from '@/lib/api';
import { currentTenantId, rpc } from '@/lib/db';
import ErrorNotice from '@/components/ErrorNotice';
import useSubmit from '@/lib/useSubmit';
import Segmented from '@/components/ui/Segmented';
import Stat from '@/components/ui/Stat';
import s from '@/styles/scheduler.module.css';
import { confirmDialog } from '@/components/ConfirmDialog';

export default function Services() {
  return <AppShell><ServiceList /></AppShell>;
}

const blank = { name: '', description: '', duration_minutes: '30', buffer_minutes: '0', price: '', location_type: 'in_person', location_detail: '', staff_ids: [] as string[], capacity: '1', questions: [] as any[], recall_months: '',
  needs_approval: false, buffer_before_minutes: '0', max_guests: '0', image_url: '' };

// Saved on their own, after the service itself (migration 9100)
const EXTRAS = ['needs_approval', 'buffer_before_minutes', 'max_guests', 'image_url'];
const extrasOf = (row: any) => Object.fromEntries(EXTRAS.map((k) => [k, k === 'needs_approval' ? Boolean(row[k]) : String(row[k] ?? '')]));

const KINDS: Record<string, string> = { text: 'Short answer', long: 'Long answer', choice: 'Pick one', yes_no: 'Yes or no' };

function ServiceList() {
  const [data, setData] = useState<any>(null);
  const [services, setServices] = useState<any[] | null>(null);
  const [recall, setRecall] = useState<Record<string, number>>({});
  const [editing, setEditing] = useState<any>(null);
  const [error, setError] = useState('');
  const [query, setQuery] = useState('');
  const [show, setShow] = useState<'all' | 'on' | 'off'>('all');

  const load = async () => {
    try {
      const [overview, rows, reminders] = await Promise.all([
        api.get('/api/scheduler/overview'), api.get('/api/scheduler/services'),
        rpc('scheduler', 'reminder_overview').catch(() => null)
      ]);
      setData(overview);
      setServices(rows);
      setRecall(reminders?.recall || {});
      setError('');
    } catch (err: any) {
      setError(err.message);
    }
  };

  useEffect(() => {
    load();
  }, []);

  const { busy, run: once } = useSubmit();
  // One action at a time, so a double click cannot repeat it
  const act = (work: () => Promise<any>, done?: string) => once(async () => {
    try {
      await work();
      await load();
      if (done) toast.success(done);
    } catch (err: any) {
      toast.error('Could not update the service', { detail: err.message });
    }
  });
  const list = services || [];
  const live = list.filter((row) => row.is_active).length;
  const groups = list.filter((row) => row.capacity > 1).length;
  const paid = list.filter((row) => Number(row.price) > 0).length;
  const needle = query.trim().toLowerCase();
  const shown = list.filter((row) => (show === 'all' || (show === 'on' ? row.is_active : !row.is_active))
    && (!needle || `${row.name} ${row.description || ''}`.toLowerCase().includes(needle)));
  const clearFilters = () => { setQuery(''); setShow('all'); };

  const nameOf = (userId: string) => data?.staff.find((row: any) => row.user_id === userId)?.display_name || 'Former team member';

  return (
    <div className="stack">
      <SchedulerNav />
      <div className="page-head">
        <div><h1>Services</h1><p className="muted">What customers can book, how long it takes and who offers it.</p></div>
        {data?.is_manager && <button className="primary" onClick={() => setEditing(blank)}><Icon name="plus" size={16} />Add a service</button>}
      </div>
      {error && (
        <ErrorNotice message={error} onRetry={() => { setError(''); load(); }} />
      )}

      {!services ? (error ? null : <><SkeletonStats count={4} /><div className="card"><SkeletonTable rows={5} columns={6} /></div></>) : (<>
      <p className="sr-only" role="status" aria-live="polite">{list.length} services, {live} bookable now</p>
      {list.length > 0 && live === 0 && (
        <section className={`${s.attention} ${s.danger}`} aria-labelledby="svc-attention">
          <h2 id="svc-attention"><Icon name="warn" size={16} />Nothing can be booked</h2>
          <p>Every service is turned off, so customers cannot book online. Turn one on below.</p>
        </section>
      )}
      {list.length > 0 && (
        <div className="stats">
          <Stat label="Services" value={<span className={s.num}>{list.length}</span>} />
          <Stat label="Bookable now" value={<span className={s.num}>{live}</span>} tone={live ? 'good' : 'bad'} note={list.length - live ? `${list.length - live} turned off` : 'All on'} />
          <Stat label="Group sessions" value={<span className={s.num}>{groups}</span>} />
          <Stat label="Paid" value={<span className={s.num}>{paid}</span>} />
        </div>
      )}
      <div className="card table-wrap">
        {list.length > 0 && (
          <div className={`${s.searchRow} ${s.phoneTargets}`} role="search">
            <input type="search" aria-label="Search services" placeholder="Search services" value={query} onChange={(e) => setQuery(e.target.value)} />
            <Segmented label="Show" value={show} onChange={setShow} options={[
              { value: 'all', label: `All (${list.length})` }, { value: 'on', label: `Bookable (${live})` }, { value: 'off', label: `Off (${list.length - live})` }
            ]} />
            {(needle || show !== 'all') && <button type="button" className="link" onClick={clearFilters}>Clear filters</button>}
          </div>
        )}
        <table>
          <caption className="sr-only">Services customers can book</caption>
          <thead><tr><th>Service</th><th className="num">Length</th><th className={`num ${s.hidePhone}`}>Buffer</th><th className="num">Price</th><th className={s.hidePhone}>Where</th><th className={`num ${s.hidePhone}`}>Places</th><th className={s.hidePhone}>Who offers it</th><th>Status</th><th><span className="sr-only">Actions</span></th></tr></thead>
          <tbody>
            {list.length === 0 && <tr><td colSpan={9}><EmptyState compact icon="scheduler" title="No services yet" line={'Add what people can book, like "30 minute consultation".'} action={data?.is_manager ? { label: 'Add a service', onClick: () => setEditing(blank) } : undefined} /></td></tr>}
            {list.length > 0 && shown.length === 0 && <tr><td colSpan={9}><EmptyState compact icon="search" title="No services match" action={{ label: 'Clear filters', onClick: clearFilters }} /></td></tr>}
            {shown.map((row) => (
              <tr key={row.id}>
                <td className="wrap"><strong>{row.name}</strong>{row.description && <div className="muted">{row.description}</div>}</td>
                <td className="num">{row.duration_minutes} min{recall[row.id] ? <div className="muted">Recall {recall[row.id]} mo</div> : null}</td>
                <td className={`num ${s.hidePhone}`}>{row.buffer_minutes || row.buffer_before_minutes ? [row.buffer_before_minutes && `${row.buffer_before_minutes} before`, row.buffer_minutes && `${row.buffer_minutes} after`].filter(Boolean).join(', ') : '—'}</td>
                <td className="num">{priceText(row.price)}</td>
                <td className={s.hidePhone}>{LOCATIONS[row.location_type]}{row.location_detail ? `: ${row.location_detail}` : ''}</td>
                <td className={`num ${s.hidePhone}`}>{row.capacity > 1 ? `Group, ${row.capacity}` : '1'}{row.questions?.length ? <div className="muted">{row.questions.length} question{row.questions.length === 1 ? '' : 's'}</div> : null}</td>
                <td className={`wrap ${s.hidePhone}`}>{row.staff_ids.length ? row.staff_ids.map(nameOf).join(', ') : 'Anyone who takes bookings'}</td>
                <td><span className={`badge ${row.is_active ? 'active' : 'inactive'}`}>{row.is_active ? 'Bookable' : 'Off'}</span>{row.needs_approval && <div className="muted">Needs approval</div>}</td>
                <td>
                  {data?.is_manager && (
                    <div className={`row-actions ${s.phoneTargets}`}>
                      <button className="small" aria-label={`Edit ${row.name}`} onClick={() => setEditing({ ...row, ...extrasOf(row), price: row.price ?? '', duration_minutes: String(row.duration_minutes), buffer_minutes: String(row.buffer_minutes), capacity: String(row.capacity ?? 1), questions: (row.questions || []).map((q: any) => ({ ...q, options: q.options || [] })), recall_months: recall[row.id] ? String(recall[row.id]) : '' })}>Edit</button>
                      <button className="small" disabled={busy} aria-label={`${row.is_active ? 'Turn off' : 'Turn on'} ${row.name}`} onClick={() => act(() => api.put(`/api/scheduler/services/${row.id}`, { ...row, is_active: !row.is_active }), row.is_active ? `${row.name} turned off` : `${row.name} is bookable`)}>{row.is_active ? 'Turn off' : 'Turn on'}</button>
                      <button className="small danger" disabled={busy} aria-label={`Delete ${row.name}`} onClick={async () => (await confirmDialog(`Delete ${row.name}? People will no longer be able to book it.`)) && act(() => api.delete(`/api/scheduler/services/${row.id}`), 'Service deleted')}>Delete</button>
                    </div>
                  )}
                </td>
              </tr>
            ))}
          </tbody>
        </table>
        <p className="muted">The buffer is free time kept before or after each booking, for getting ready, travel or tidying up. A service with more than 1 place is a group session: several people book the same time. Only owners and admins can change services.</p>
      </div>
      </>)}

      {editing && data && <ServiceForm initial={editing} staff={data.staff.filter((row: any) => row.set_up)} onClose={() => setEditing(null)} onSaved={load} />}
    </div>
  );
}

function ServiceForm({ initial, staff, onClose, onSaved }: { initial: any; staff: any[]; onClose: () => void; onSaved: () => void }) {
  const [form, setForm] = useState<any>(initial);
  const [error, setError] = useState('');
  const [tenant, setTenant] = useState('');
  useEffect(() => { currentTenantId().then((id) => setTenant(id || '')); }, []);
  // From the latest values: a photo upload can finish after more has been typed
  const set = (field: string, value: any) => setForm((now: any) => ({ ...now, [field]: value }));
  const toggle = (userId: string) =>
    set('staff_ids', form.staff_ids.includes(userId) ? form.staff_ids.filter((id: string) => id !== userId) : [...form.staff_ids, userId]);

  const { busy, run } = useSubmit();
  const submit = async (event: FormEvent) => {
    event.preventDefault();
    return run(async () => {
      try {
        const saved: any = form.id ? await api.put(`/api/scheduler/services/${form.id}`, form) : await api.post('/api/scheduler/services', form);
        const id = form.id || saved?.id;
        // From here on it exists, so pressing save again after a problem changes it and doesn't add it twice
        if (!form.id && id) { setForm((now: any) => ({ ...now, id })); onSaved(); }
        const months = form.recall_months === '' ? null : Number(form.recall_months);
        if (id && months !== (initial.recall_months === '' || initial.recall_months == null ? null : Number(initial.recall_months))) {
          await rpc('scheduler', 'service_recall_save', { p_service: id, p_months: months });
        }
        const extras = extrasOf(form);
        if (id && JSON.stringify(extras) !== JSON.stringify(extrasOf(initial))) {
          await rpc('scheduler', 'service_extras_save', { p_service: id, p_data: extras });
        }
        await onSaved();
        toast.success(form.id ? 'Service saved' : 'Service added', { detail: form.name });
        onClose();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };

  return (
    <Modal title={form.id ? `Edit ${initial.name}` : 'Add a service'} onClose={onClose}>
      <form onSubmit={submit}>
        <div className="form-grid">
          <label>Name<input required maxLength={100} value={form.name} onChange={(e) => set('name', e.target.value)} /></label>
          <label>Length (minutes)<input type="number" required min={5} max={480} value={form.duration_minutes} onChange={(e) => set('duration_minutes', e.target.value)} /></label>
          <label>Free time before (minutes)<input type="number" min={0} max={240} value={form.buffer_before_minutes} onChange={(e) => set('buffer_before_minutes', e.target.value)} /></label>
          <label>Free time after (minutes)<input type="number" min={0} max={240} value={form.buffer_minutes} onChange={(e) => set('buffer_minutes', e.target.value)} /></label>
          <label>Places per time (1 = one-to-one)<input type="number" min={1} max={200} required value={form.capacity} onChange={(e) => set('capacity', e.target.value)} /></label>
          <label>Extra people one booking can bring<input type="number" min={0} max={50} value={form.max_guests} onChange={(e) => set('max_guests', e.target.value)} /></label>
          <label>Price (optional)<input inputMode="decimal" placeholder="Free" value={form.price} onChange={(e) => set('price', e.target.value)} /></label>
          <label>Recall after (months, optional)
            <input type="number" min={1} max={60} placeholder="No recall" value={form.recall_months ?? ''} onChange={(e) => set('recall_months', e.target.value)} />
          </label>
          <label>Where
            <select value={form.location_type} onChange={(e) => set('location_type', e.target.value)}>
              {Object.entries(LOCATIONS).map(([value, label]) => <option key={value} value={value}>{label}</option>)}
            </select>
          </label>
          {form.location_type !== 'video' && (
            <label>{form.location_type === 'phone' ? 'Call details (optional)' : 'Address (optional)'}
              <input maxLength={300} value={form.location_detail || ''} onChange={(e) => set('location_detail', e.target.value)} />
            </label>
          )}
        </div>
        {form.location_type === 'video' && <p className="muted">{Number(form.capacity) > 1 ? 'The group shares one video room.' : 'Each booking gets its own link: Zoom, Meet or Teams if you set that up under Calendars, or else a free Jitsi Meet room.'}</p>}
        {form.location_type === 'phone' && <p className="muted">Visitors must leave a phone number.</p>}
        <label style={{ marginTop: 12 }}>Description<textarea rows={2} maxLength={1000} value={form.description || ''} onChange={(e) => set('description', e.target.value)} /></label>
        {Number(form.capacity) > 1 && <p className="muted">Group session: up to {form.capacity} people can book the same time with the same person.{form.location_type === 'video' ? ' They all share one video room.' : ''}</p>}
        <label className="check" style={{ marginTop: 12 }}>
          <input type="checkbox" checked={form.needs_approval} onChange={(e) => set('needs_approval', e.target.checked)} /> We approve online bookings first (the time is held while you decide)
        </label>
        {tenant && (
          <div style={{ marginTop: 12 }}>
            <div className="stat-label">Photo on the booking page (optional)</div>
            <MediaPicker tenantId={tenant} folder="booking" max={1} value={form.image_url ? [form.image_url] : []} onChange={(urls) => set('image_url', urls[0] || '')} />
          </div>
        )}
        <QuestionEditor questions={form.questions} onChange={(questions) => set('questions', questions)} />
        <div style={{ marginTop: 12 }}>
          <div className="stat-label">Who offers it (none ticked means anyone who takes bookings)</div>
          {staff.length === 0 && <p className="muted">Nobody has set up opening hours yet.</p>}
          {staff.map((row) => (
            <label className="check" key={row.user_id}>
              <input type="checkbox" checked={form.staff_ids.includes(row.user_id)} onChange={() => toggle(row.user_id)} /> {row.display_name}
            </label>
          ))}
        </div>
        <ErrorNotice message={error} />
        <div className="form-actions">
          <button disabled={busy} aria-busy={busy} className="primary">{busy ? 'Saving…' : form.id ? 'Save service' : 'Add service'}</button>
          <button type="button" onClick={onClose}>Cancel</button>
        </div>
      </form>
    </Modal>
  );
}

// Questions asked on the booking form. Answers are kept on the booking and the CRM timeline.
function QuestionEditor({ questions, onChange }: { questions: any[]; onChange: (questions: any[]) => void }) {
  const change = (index: number, field: string, value: any) =>
    onChange(questions.map((row, i) => (i === index ? { ...row, [field]: value } : row)));
  const move = (index: number, by: number) => {
    const next = [...questions];
    const [row] = next.splice(index, 1);
    next.splice(index + by, 0, row);
    onChange(next);
  };

  return (
    <div style={{ marginTop: 12 }}>
      <div className="stat-label">Questions on the booking form (optional)</div>
      {questions.length === 0 && <p className="muted">None. Add questions like "What would you like to talk about?"</p>}
      {questions.map((row, index) => (
        <div className="card sched-question" key={row.id || `new-${index}`}>
          <div className="form-grid">
            <label>Question<input required maxLength={200} value={row.label} onChange={(e) => change(index, 'label', e.target.value)} /></label>
            <label>Answer
              <select value={row.kind || 'text'} onChange={(e) => change(index, 'kind', e.target.value)}>
                {Object.entries(KINDS).map(([value, label]) => <option key={value} value={value}>{label}</option>)}
              </select>
            </label>
          </div>
          {row.kind === 'choice' && (
            <label>Options, one per line (2 to 10)
              <textarea rows={3} value={(row.options || []).join('\n')}
                onChange={(e) => change(index, 'options', e.target.value.split('\n').slice(0, 10))} />
            </label>
          )}
          <div className="row-actions">
            <label className="check" style={{ marginTop: 0 }}>
              <input type="checkbox" checked={row.required === true} onChange={(e) => change(index, 'required', e.target.checked)} /> Must be answered online
            </label>
            <button type="button" disabled={index === 0} onClick={() => move(index, -1)} aria-label={`Move question ${index + 1} up`}>↑</button>
            <button type="button" disabled={index === questions.length - 1} onClick={() => move(index, 1)} aria-label={`Move question ${index + 1} down`}>↓</button>
            <button type="button" className="danger" aria-label={`Remove question ${index + 1}`} onClick={async () => (!row.label || (await confirmDialog(`Remove the question "${row.label}"?`))) && onChange(questions.filter((_, i) => i !== index))}>Remove</button>
          </div>
        </div>
      ))}
      {questions.length < 10 && (
        <button type="button" onClick={() => onChange([...questions, { label: '', kind: 'text', required: false, options: [] }])}>Add a question</button>
      )}
    </div>
  );
}
