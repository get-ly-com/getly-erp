import Link from 'next/link';
import { useRouter } from 'next/router';
import { ChangeEvent, FormEvent, PointerEvent, useEffect, useRef, useState } from 'react';
import AppShell, { useAccount } from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import FieldAlerts from '@/components/FieldAlerts';
import { JobEquipmentPanel } from '@/components/FieldEquipment';
import { JobChargesPanel } from '@/components/FieldPriceBook';
import FieldNav from '@/components/FieldNav';
import {
  CancelModal, CompleteModal, GLYPHS, Glyph, JobForm, JobStatus, Priority, STATUS_LABELS, STATUS_TONE, ScheduleModal, SlaPill, Skills, TravelModal,
  clock, dateTime, dayName, duration, isClosed, mapsLink, removeJobFile, signedUrls, uploadJobFile, useOverview
} from '@/components/FieldParts';
import Icon from '@/components/Icon';
import { SkeletonStats, SkeletonText } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { money, queryId } from '@/lib/api';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import s from '@/styles/field.module.css';
import { confirmDialog } from '@/components/ConfirmDialog';

// With no signal the full job page can't load, so the technician's phone view of the same job opens
// instead: it works from the copy kept on the phone.
export default function FieldJob() {
  const router = useRouter();
  const id = queryId(router.query.id);
  const [offline, setOffline] = useState(false);
  useEffect(() => {
    if (id && navigator.onLine === false) {
      setOffline(true);
      router.replace({ pathname: '/dashboard/field/my-jobs', query: { job: id } });
    }
  }, [id]);
  if (offline) return null;
  return <AppShell><JobApp /></AppShell>;
}

const EVENT_LABELS: Record<string, string> = { ...STATUS_LABELS, new: 'Created', signed: 'Signed off', invoiced: 'Invoiced' };
const EVENT_TONE: Record<string, string> = { ...STATUS_TONE, signed: STATUS_TONE.completed, invoiced: STATUS_TONE.completed };

function JobApp() {
  const router = useRouter();
  const jobId = queryId(router.query.id);
  const canEdit = !!useAccount()?.canEdit;
  const { overview } = useOverview();
  const [job, setJob] = useState<any>(null);
  const [error, setError] = useState('');
  const [modal, setModal] = useState<'' | 'edit' | 'book' | 'travel' | 'complete' | 'cancel'>('');
  const { busy, run } = useSubmit();

  const load = async () => {
    if (!jobId) return;
    try {
      setJob(await rpc('field', 'job_detail', { p_job: jobId }));
      setError('');
    } catch (err: any) {
      // Lost signal while opening: the phone view works from the kept copy
      if (navigator.onLine === false) return void router.replace({ pathname: '/dashboard/field/my-jobs', query: { job: jobId } });
      setError(err.message);
    }
  };

  useEffect(() => {
    load();
  }, [jobId]);

  // Most functions hand back the whole job, so the page can show it at once
  const take = (result: any) => {
    if (result?.id) setJob(result);
    else load();
  };

  const act = (task: () => Promise<any>, done: string, detail?: string) => run(async () => {
    try {
      take(await task());
      toast.success(done, { detail });
    } catch (err: any) {
      toast.error('That didn’t work', { detail: err.message });
    }
  });

  if (!job) {
    return (
      <div className="stack">
        <FieldNav />
        {error ? (
          <>
            <ErrorNotice title="Could not open this job" message={error} onRetry={load} />
            <p><Link href="/dashboard/field">Back to jobs</Link></p>
          </>
        ) : (
          <div aria-hidden="true" style={{ display: 'grid', gap: 16 }}><SkeletonText lines={2} /><SkeletonStats count={3} /><SkeletonText lines={6} /></div>
        )}
      </div>
    );
  }

  const closed = isClosed(job.status);
  const editable = canEdit && !closed;
  const technicians = overview?.technicians || [];
  const arrive = () => act(() => rpc('field', 'set_status', { p_job: job.id, p_status: 'on_site', p_data: {} }), 'Marked as arrived', job.customer_name);
  const unschedule = () => act(() => rpc('field', 'unschedule_job', { p_job: job.id }), 'Back on the waiting list', `${job.number} is no longer booked`);
  const invoice = () => act(() => rpc('field', 'create_invoice', { p_job: job.id }), 'Invoice drafted', 'Check it in Accounting before sending');
  const checklist: any[] = job.checklist || [];
  const unticked = checklist.filter((row: any) => !row.done).length;
  // One plain sentence on what this job needs next
  const nextStep = job.status === 'new' ? 'Book a technician and a time for this visit.'
    : job.status === 'scheduled' ? `Booked${job.technician ? ` with ${job.technician}` : ''}. Tap On my way when leaving.`
    : job.status === 'travelling' ? 'On the way. Tap Arrived on site.'
    : job.status === 'on_site' ? (unticked ? `${unticked} checklist ${unticked === 1 ? 'step is' : 'steps are'} left, then get a signature and complete the job.` : 'Checklist done. Get a signature and complete the job.')
    : job.status === 'completed' && !job.invoice ? 'Finished. Create the invoice so it gets paid.'
    : '';
  const slaWarn = job.sla === 'breached' ? 'This job has missed its agreement target.' : job.sla === 'at_risk' ? 'This job is close to missing its agreement target.' : '';

  return (
    <div className="stack">
      <FieldNav />
      <header className={s.hero}>
        <div className={s.heroTop}>
          <div style={{ minWidth: 0 }}>
            <div className={s.crumbs}><Link href="/dashboard/field">Jobs</Link><Icon name="chevron-right" size={12} /><span>{job.number}</span></div>
            <h1 className={s.heroTitle}>{job.title}</h1>
            <div className={s.facts}>
              <span><Icon name="company" size={14} /><strong>{job.customer_name}</strong></span>
              {job.job_type && <span><Glyph d={GLYPHS.wrench} size={14} />{job.job_type}</span>}
              <span><Icon name="clock" size={14} />{duration(job.estimated_minutes)}</span>
              {job.technician && <span><Glyph d={GLYPHS.van} size={14} />{job.technician}</span>}
            </div>
          </div>
          <div className={s.heroActions}>
            <Priority priority={job.priority} />
            <SlaPill sla={job.sla} />
            <JobStatus status={job.status} />
          </div>
        </div>
        {canEdit && (
          <div className={s.heroActions}>
            {job.status === 'new' && <button className="primary" onClick={() => setModal('book')} disabled={!overview}><Icon name="scheduler" size={15} /> Book a technician</button>}
            {job.status === 'scheduled' && <button className="primary" onClick={() => setModal('travel')}><Glyph d={GLYPHS.van} /> On my way</button>}
            {(job.status === 'scheduled' || job.status === 'travelling') && <button className={job.status === 'travelling' ? 'primary' : ''} onClick={arrive} disabled={busy} aria-busy={busy}><Glyph d={GLYPHS.pin} /> {busy ? 'Saving…' : 'Arrived'}</button>}
            {job.status === 'on_site' && <button className="primary" onClick={() => setModal('complete')}><Icon name="check" size={15} /> Complete job</button>}
            {job.status === 'completed' && !job.invoice && <button className="primary" onClick={invoice} disabled={busy}><Icon name="invoice" size={15} /> Create invoice</button>}
            {job.status === 'scheduled' && <button onClick={() => setModal('book')} disabled={!overview}><Icon name="scheduler" size={15} /> Reschedule</button>}
            {job.status === 'scheduled' && <button className="ghost" onClick={unschedule} disabled={busy}>Back to waiting list</button>}
            {editable && <button className="ghost" onClick={() => setModal('edit')} disabled={!overview}><Icon name="settings" size={15} /> Edit</button>}
            {editable && <button className="ghost danger" onClick={() => setModal('cancel')}>Cancel job</button>}
          </div>
        )}
      </header>

      {(nextStep || slaWarn) && (
        <div className={`${s.attention} ${job.sla === 'breached' ? s.attentionBad : !slaWarn ? s.attentionGood : ''}`} role="status" aria-live="polite">
          <Icon name={slaWarn ? 'warn' : 'info'} size={16} />
          <span>
            <strong>{slaWarn || 'Next step'}</strong>
            {nextStep}
          </span>
        </div>
      )}

      {job.status === 'cancelled' && (
        <div className={s.callout}><Icon name="info" size={16} /><span>Cancelled {dateTime(job.cancelled_at)}{job.cancel_reason ? `: ${job.cancel_reason}` : ''}</span></div>
      )}
      {job.follow_up_of && (
        <div className={s.callout}><Glyph d={GLYPHS.repeat} /><span>Return visit for <Link href={`/dashboard/field/jobs/${job.follow_up_of.id}`}>{job.follow_up_of.number}</Link></span></div>
      )}

      <div className={s.layout}>
        <div className={s.col}>
          <FieldAlerts job={job} canEdit={canEdit} />
          <WorkPanel job={job} editable={canEdit && job.status !== 'cancelled'} onSaved={take} />
          <JobChargesPanel job={job} editable={editable} onChanged={load} />
          <PartsPanel job={job} editable={editable} locations={overview?.locations || []} onSaved={take} />
          <JobEquipmentPanel job={job} editable={canEdit && job.status !== 'cancelled'} />
          <PhotosPanel job={job} editable={canEdit && job.status !== 'cancelled'} onSaved={take} />
          <SignPanel job={job} editable={canEdit && job.status !== 'cancelled'} onSaved={take} />
        </div>

        <div className={s.col}>
          <section className={`card ${s.panel}`} aria-labelledby="visit">
            <div className={s.panelHead}><h2 id="visit"><Icon name="scheduler" size={16} /> Visit</h2></div>
            <dl className={s.dl}>
              <dt>When</dt>
              <dd>{job.date ? `${dayName(job.date, 'short')}, ${clock(job.start_time)} to ${clock(job.end_time)}` : <span className="muted">Not booked yet</span>}</dd>
              {job.window_date && <><dt>Customer asked</dt><dd>{dayName(job.window_date, 'short')}{job.window_from && job.window_from !== '00:00' ? `, ${clock(job.window_from)} to ${clock(job.window_to)}` : ''}</dd></>}
              <dt>Technician</dt>
              <dd>{job.technician || <span className="muted">No one yet</span>}{job.technician_phone && <> · <a href={`tel:${job.technician_phone.replace(/[^\d+]/g, '')}`}>{job.technician_phone}</a></>}</dd>
              {job.eta_at && job.status === 'travelling' && <><dt>Arriving</dt><dd>about {dateTime(job.eta_at)}</dd></>}
              {job.arrived_at && <><dt>Arrived</dt><dd>{dateTime(job.arrived_at)}</dd></>}
              {job.completed_at && <><dt>Finished</dt><dd>{dateTime(job.completed_at)}</dd></>}
              {job.required_skills?.length > 0 && <><dt>Skills</dt><dd><Skills skills={job.required_skills} /></dd></>}
            </dl>
            {job.description && <p style={{ margin: 0, whiteSpace: 'pre-wrap', fontSize: 'var(--text-sm)' }}>{job.description}</p>}
          </section>

          <section className={`card ${s.panel}`} aria-labelledby="customer">
            <div className={s.panelHead}><h2 id="customer"><Icon name="contact" size={16} /> Customer</h2></div>
            <strong>{job.customer_name}</strong>
            <div className={s.contactLinks}>
              {job.site_address && <a href={mapsLink(job.site_address)} target="_blank" rel="noreferrer"><Glyph d={GLYPHS.pin} /><span>{job.site_address}</span></a>}
              {job.customer_phone && <a href={`tel:${job.customer_phone.replace(/[^\d+]/g, '')}`}><Glyph d={GLYPHS.phone} /><span>{job.customer_phone}</span></a>}
              {job.customer_email && <a href={`mailto:${job.customer_email}`}><Icon name="chat" size={16} /><span>{job.customer_email}</span></a>}
            </div>
            {!job.site_address && !job.customer_phone && !job.customer_email && <p className="muted" style={{ margin: 0 }}>No contact details yet.</p>}
          </section>

          {job.agreement && (
            <section className={`card ${s.panel}`} aria-labelledby="agreement">
              <div className={s.panelHead}><h2 id="agreement"><Glyph d={GLYPHS.repeat} /> Service agreement</h2><SlaPill sla={job.sla} /></div>
              <Link href="/dashboard/field/agreements">{job.agreement.title}</Link>
              <dl className={s.dl}>
                {job.response_due && <><dt>Respond by</dt><dd className={job.sla === 'breached' && !job.arrived_at ? s.late : ''}>{dateTime(job.response_due)}</dd></>}
                {job.resolve_due && <><dt>Fix by</dt><dd className={job.sla === 'breached' ? s.late : ''}>{dateTime(job.resolve_due)}</dd></>}
                <dt>Billing</dt><dd>{job.agreement.bill_visits ? 'Visits are billed' : 'Covered by the agreement'}</dd>
              </dl>
            </section>
          )}

          {(job.status === 'completed' || job.invoice || job.invoice_note) && (
            <section className={`card ${s.panel}`} aria-labelledby="billing">
              <div className={s.panelHead}><h2 id="billing"><Icon name="invoice" size={16} /> Billing</h2></div>
              {job.invoice ? (
                <dl className={s.dl}>
                  <dt>Invoice</dt><dd><Link href={`/dashboard/accounting/invoice/${job.invoice.id}`}>{job.invoice.number}</Link> <span className={`badge ${job.invoice.status}`}>{job.invoice.status}</span></dd>
                  <dt>Amount</dt><dd>{money(job.invoice.amount, job.invoice.currency)}</dd>
                </dl>
              ) : (
                <p className="muted" style={{ margin: 0 }}>{job.invoice_note || 'No invoice yet.'}</p>
              )}
              {canEdit && job.status === 'completed' && !job.invoice && <button onClick={invoice} disabled={busy}>Create invoice</button>}
            </section>
          )}

          {job.follow_ups?.length > 0 && (
            <section className={`card ${s.panel}`} aria-labelledby="returns">
              <div className={s.panelHead}><h2 id="returns"><Glyph d={GLYPHS.repeat} /> Return visits</h2></div>
              {job.follow_ups.map((row: any) => (
                <div key={row.id} className={s.statLine}><Link href={`/dashboard/field/jobs/${row.id}`}>{row.number}</Link><JobStatus status={row.status} /></div>
              ))}
            </section>
          )}

          <section className={`card ${s.panel}`} aria-labelledby="activity">
            <div className={s.panelHead}><h2 id="activity"><Icon name="clock" size={16} /> Activity</h2></div>
            <ol className={s.timelineList}>
              {(job.events || []).slice().reverse().map((event: any, index: number) => (
                <li key={index} className={EVENT_TONE[event.status] || ''}>
                  <span className={s.dot} aria-hidden="true" />
                  <div className={s.eventText}>
                    <strong>{EVENT_LABELS[event.status] || event.status}</strong>
                    {event.note && event.note !== EVENT_LABELS[event.status] && <span style={{ color: 'var(--text-2)', fontSize: 'var(--text-sm)' }}>{event.note}</span>}
                    <span>{dateTime(event.at)}</span>
                  </div>
                </li>
              ))}
            </ol>
          </section>
        </div>
      </div>

      {modal === 'edit' && overview && <JobForm job={job} overview={overview} onClose={() => setModal('')} onSaved={take} />}
      {modal === 'book' && overview && <ScheduleModal job={job} technicians={technicians} onClose={() => setModal('')} onSaved={take} />}
      {modal === 'travel' && <TravelModal job={job} onClose={() => setModal('')} onSaved={take} />}
      {modal === 'complete' && <CompleteModal job={job} onClose={() => setModal('')} onSaved={take} />}
      {modal === 'cancel' && <CancelModal job={job} onClose={() => setModal('')} onSaved={take} />}
    </div>
  );
}

// Checklist, time spent, and notes. Ticks save at once; the notes save with a button.
function WorkPanel({ job, editable, onSaved }: { job: any; editable: boolean; onSaved: (job: any) => void }) {
  const [list, setList] = useState<any[]>(job.checklist || []);
  const [notes, setNotes] = useState({ labour_minutes: job.labour_minutes ?? '', work_summary: job.work_summary || '', internal_notes: job.internal_notes || '' });
  const [newStep, setNewStep] = useState('');
  const { busy, run } = useSubmit();

  useEffect(() => {
    setList(job.checklist || []);
    setNotes({ labour_minutes: job.labour_minutes ?? '', work_summary: job.work_summary || '', internal_notes: job.internal_notes || '' });
  }, [job]);

  const saveList = async (next: any[]) => {
    const before = list;
    setList(next);
    try {
      onSaved(await rpc('field', 'save_work', { p_job: job.id, p_data: { checklist: next } }));
    } catch (err: any) {
      setList(before);
      toast.error('The checklist didn’t save', { detail: err.message });
    }
  };

  const addStep = (event: FormEvent) => {
    event.preventDefault();
    if (!newStep.trim()) return;
    saveList([...list, { label: newStep.trim(), done: false }]);
    setNewStep('');
  };

  const saveNotes = (event: FormEvent) => {
    event.preventDefault();
    return run(async () => {
      try {
        onSaved(await rpc('field', 'save_work', { p_job: job.id, p_data: { ...notes, labour_minutes: notes.labour_minutes === '' ? '' : String(notes.labour_minutes) } }));
        toast.success('Work notes saved');
      } catch (err: any) {
        toast.error('The notes didn’t save', { detail: err.message });
      }
    });
  };

  const done = list.filter((row) => row.done).length;
  const changed = String(notes.labour_minutes ?? '') !== String(job.labour_minutes ?? '') || notes.work_summary !== (job.work_summary || '') || notes.internal_notes !== (job.internal_notes || '');

  return (
    <section className={`card ${s.panel}`} aria-labelledby="work">
      <div className={s.panelHead}>
        <h2 id="work"><Icon name="check" size={16} /> Checklist</h2>
        {list.length > 0 && <span className="muted" style={{ fontSize: 'var(--text-sm)' }}>{done} of {list.length} done</span>}
      </div>
      {list.length > 0 && (
        <div className={s.meterBar} role="progressbar" aria-label="Checklist progress" aria-valuemin={0} aria-valuemax={list.length} aria-valuenow={done}>
          <span style={{ width: `${(done / list.length) * 100}%` }} />
        </div>
      )}
      {list.length === 0 && !editable && <p className="muted" style={{ margin: 0 }}>No checklist for this job.</p>}
      <div className={s.checklist}>
        {list.map((row, index) => (
          <label key={index} className={`${s.checkItem} ${row.done ? s.done : ''}`}>
            <input type="checkbox" checked={!!row.done} disabled={!editable}
              onChange={(e) => saveList(list.map((item, n) => (n === index ? { ...item, done: e.target.checked } : item)))} />
            <span>{row.label}</span>
          </label>
        ))}
      </div>
      {editable && (
        <form onSubmit={addStep} style={{ display: 'flex', gap: 8 }}>
          <input aria-label="New checklist step" placeholder="Add a step" maxLength={200} value={newStep} onChange={(e) => setNewStep(e.target.value)} style={{ flex: 1, minWidth: 0 }} />
          <button type="submit" disabled={!newStep.trim()}>Add</button>
        </form>
      )}

      <form onSubmit={saveNotes} className="form-grid" style={{ paddingTop: 12, borderTop: '1px solid var(--border)' }}>
        <label>Time spent (minutes)
          <input type="number" min="0" max="10080" value={notes.labour_minutes} disabled={!editable} onChange={(e) => setNotes({ ...notes, labour_minutes: e.target.value })} placeholder={job.status === 'completed' ? '' : 'Filled in when you complete'} />
        </label>
        <label style={{ gridColumn: '1 / -1' }}>What was done
          <textarea rows={3} maxLength={4000} value={notes.work_summary} disabled={!editable} onChange={(e) => setNotes({ ...notes, work_summary: e.target.value })} placeholder="The customer sees this" />
        </label>
        <label style={{ gridColumn: '1 / -1' }}>Notes for the team
          <textarea rows={2} maxLength={4000} value={notes.internal_notes} disabled={!editable} onChange={(e) => setNotes({ ...notes, internal_notes: e.target.value })} placeholder="Only your team sees this" />
        </label>
        {editable && (
          <div className="form-actions" style={{ gridColumn: '1 / -1', marginTop: 0 }}>
            <button disabled={busy || !changed} aria-busy={busy}>{busy ? 'Saving…' : 'Save notes'}</button>
          </div>
        )}
      </form>
    </section>
  );
}

// Parts taken from the van (or the warehouse). Stock comes off the shelf straight away.
function PartsPanel({ job, editable, locations, onSaved }: { job: any; editable: boolean; locations: any[]; onSaved: (job: any) => void }) {
  const fallback = job.van?.id || locations.find((row) => row.is_main)?.id || '';
  const [location, setLocation] = useState(fallback);
  const [search, setSearch] = useState('');
  const [stock, setStock] = useState<any>(null);
  const [item, setItem] = useState('');
  const [qty, setQty] = useState('1');
  const [adding, setAdding] = useState(false);
  const { busy, run } = useSubmit();

  useEffect(() => {
    if (!location && fallback) setLocation(fallback);
  }, [fallback]);

  useEffect(() => {
    if (!adding) return;
    const timer = setTimeout(() => {
      rpc('field', 'van_stock', { p_location: location || null, p_search: search || null }).then(setStock).catch(() => setStock({ items: [] }));
    }, search ? 250 : 0);
    return () => clearTimeout(timer);
  }, [adding, location, search]);

  const add = (event: FormEvent) => {
    event.preventDefault();
    const picked = (stock?.items || []).find((row: any) => row.id === item);
    if (!picked) return;
    return run(async () => {
      try {
        onSaved(await rpc('field', 'add_part', { p_job: job.id, p_item: item, p_quantity: Number(qty), p_location: location || stock?.location?.id || null }));
        toast.success('Part added', { detail: `${qty} × ${picked.name}, taken from ${stock?.location?.name || 'stock'}` });
        setItem('');
        setQty('1');
        setStock(null);
        setAdding(false);
      } catch (err: any) {
        toast.error('The part wasn’t added', { detail: err.message });
      }
    });
  };

  const remove = (part: any) => run(async () => {
    try {
      onSaved(await rpc('field', 'remove_part', { p_part: part.id }));
      toast.success('Part put back in stock', { detail: `${part.quantity} × ${part.name}` });
    } catch (err: any) {
      toast.error('The part wasn’t removed', { detail: err.message });
    }
  });

  const parts: any[] = job.parts || [];
  const total = parts.reduce((sum, row) => sum + Number(row.unit_price || 0) * Number(row.quantity || 0), 0);
  const items: any[] = stock?.items || [];
  const picked = items.find((row) => row.id === item);

  return (
    <section className={`card ${s.panel}`} aria-labelledby="parts">
      <div className={s.panelHead}>
        <h2 id="parts"><Icon name="inventory" size={16} /> Parts used</h2>
        {editable && !adding && <button className="small" onClick={() => setAdding(true)}><Icon name="plus" size={14} /> Add part</button>}
      </div>
      {parts.length === 0 && !adding && <p className="muted" style={{ margin: 0 }}>{editable ? 'Add anything you fit or use, so it comes off stock and onto the invoice.' : 'No parts used.'}</p>}
      {parts.length > 0 && (
        <div>
          {parts.map((part) => (
            <div key={part.id} className={s.partRow}>
              <div style={{ minWidth: 0 }}>
                <div style={{ fontWeight: 550, overflowWrap: 'anywhere' }}>{part.name}</div>
                <div className="muted" style={{ fontSize: 'var(--text-xs)' }}>{part.sku ? `${part.sku} · ` : ''}from {part.location}</div>
              </div>
              <span className="num">{part.quantity} × {money(part.unit_price)}</span>
              {editable ? <button className="small ghost" onClick={() => remove(part)} disabled={busy} aria-label={`Remove ${part.name}`}><Icon name="x" size={14} /></button> : <span />}
            </div>
          ))}
          <div className={s.statLine} style={{ paddingTop: 8 }}><span className="muted">Parts total</span><strong>{money(total)}</strong></div>
        </div>
      )}
      {adding && (
        <form onSubmit={add} style={{ display: 'grid', gap: 8, paddingTop: 8, borderTop: parts.length ? '1px solid var(--border)' : undefined }}>
          <div className="form-grid">
            {locations.length > 1 && (
              <label>Take from
                <select value={location} onChange={(e) => { setLocation(e.target.value); setItem(''); }}>
                  {locations.map((row) => <option key={row.id} value={row.id}>{row.name}{row.id === job.van?.id ? ' (van)' : ''}</option>)}
                </select>
              </label>
            )}
            <label>Find a part<input type="search" value={search} onChange={(e) => setSearch(e.target.value)} placeholder="Name, SKU or barcode" /></label>
            {stock && <span className="sr-only" role="status" aria-live="polite">{(stock.items || []).length} parts found</span>}
          </div>
          <div className={s.addPart}>
            <label>Part
              <select value={item} onChange={(e) => setItem(e.target.value)} required>
                <option value="">{!stock ? 'Loading…' : items.length ? 'Choose a part' : 'Nothing in stock here'}</option>
                {items.map((row) => <option key={row.id} value={row.id}>{row.name} ({Number(row.quantity)} {row.unit || 'in stock'})</option>)}
              </select>
            </label>
            <label>How many<input type="number" min="1" max={picked ? Number(picked.quantity) : 100000} required value={qty} onChange={(e) => setQty(e.target.value)} /></label>
            <button disabled={busy || !item} aria-busy={busy}>{busy ? 'Adding…' : 'Add part'}</button>
          </div>
          <div><button type="button" className="ghost small" onClick={() => { setAdding(false); setItem(''); }}>Cancel</button></div>
        </form>
      )}
    </section>
  );
}

// Before and after pictures, straight from the phone camera
function PhotosPanel({ job, editable, onSaved }: { job: any; editable: boolean; onSaved: (job: any) => void }) {
  const photos: any[] = job.photos || [];
  const [urls, setUrls] = useState<Record<string, string>>({});
  const [uploading, setUploading] = useState(0);
  const { busy, run } = useSubmit();

  useEffect(() => {
    signedUrls(photos.map((row) => row.storage_path)).then(setUrls).catch(() => setUrls({}));
  }, [photos.map((row) => row.id).join()]);

  const pick = async (event: ChangeEvent<HTMLInputElement>) => {
    const files = Array.from(event.target.files || []).filter((file) => file.type.startsWith('image/'));
    event.target.value = '';
    if (!files.length) return;
    if (files.some((file) => file.size > 15 * 1024 * 1024)) return toast.error('That picture is too big', { detail: 'Choose pictures under 15 MB' });
    setUploading(files.length);
    let latest: any = null;
    let added = 0;
    for (const file of files) {
      try {
        const extension = (file.name.split('.').pop() || 'jpg').toLowerCase().replace(/[^a-z0-9]/g, '').slice(0, 5) || 'jpg';
        const path = await uploadJobFile(job.id, file, extension);
        latest = await rpc('field', 'add_photo', { p_job: job.id, p_path: path, p_caption: '' });
        added += 1;
      } catch (err: any) {
        toast.error('A picture didn’t upload', { detail: err.message });
      }
      setUploading((count) => count - 1);
    }
    if (latest) {
      onSaved(latest);
      toast.success(added === 1 ? 'Photo added' : `${added} photos added`);
    }
  };

  const remove = (photo: any) => run(async () => {
    if (!(await confirmDialog('Remove this photo from the job? It can’t be brought back.'))) return;
    try {
      const result = await rpc('field', 'remove_photo', { p_photo: photo.id });
      await removeJobFile(result.storage_path).catch(() => undefined);
      onSaved(result.job);
      toast.success('Photo removed');
    } catch (err: any) {
      toast.error('The photo wasn’t removed', { detail: err.message });
    }
  });

  return (
    <section className={`card ${s.panel}`} aria-labelledby="photos">
      <div className={s.panelHead}>
        <h2 id="photos"><Glyph d={GLYPHS.camera} /> Photos</h2>
        {photos.length > 0 && <span className="muted" style={{ fontSize: 'var(--text-sm)' }}>{photos.length} of 30</span>}
      </div>
      {photos.length === 0 && !editable && <p className="muted" style={{ margin: 0 }}>No photos.</p>}
      <div className={s.photos}>
        {photos.map((photo) => (
          <figure key={photo.id} className={s.photo}>
            {urls[photo.storage_path] ? (
              <a href={urls[photo.storage_path]} target="_blank" rel="noreferrer"><img src={urls[photo.storage_path]} alt={photo.caption || `Photo from ${job.number}`} loading="lazy" /></a>
            ) : null}
            {photo.caption && <figcaption>{photo.caption}</figcaption>}
            {editable && <button type="button" onClick={() => remove(photo)} disabled={busy} aria-label="Remove photo"><Icon name="x" size={14} /></button>}
          </figure>
        ))}
        {editable && photos.length < 30 && (
          <label className={s.upload} style={{ position: 'relative' }}>
            <input type="file" accept="image/*" capture="environment" multiple onChange={pick} aria-label="Add photos" disabled={uploading > 0} />
            <Glyph d={GLYPHS.camera} size={22} />
            <span>{uploading ? `Uploading ${uploading}…` : 'Add photos'}</span>
          </label>
        )}
      </div>
    </section>
  );
}

// The customer signs on the screen, and can leave a star rating
function SignPanel({ job, editable, onSaved }: { job: any; editable: boolean; onSaved: (job: any) => void }) {
  const canvas = useRef<HTMLCanvasElement>(null);
  const drawing = useRef(false);
  const [inked, setInked] = useState(false);
  const [signing, setSigning] = useState(false);
  const [name, setName] = useState('');
  const [rating, setRating] = useState(0);
  const [comment, setComment] = useState('');
  const [signatureUrl, setSignatureUrl] = useState('');
  const { busy, run } = useSubmit();

  useEffect(() => {
    if (!job.signature_path) return setSignatureUrl('');
    signedUrls([job.signature_path]).then((map) => setSignatureUrl(map[job.signature_path] || '')).catch(() => setSignatureUrl(''));
  }, [job.signature_path]);

  // Sharp lines on high density screens
  useEffect(() => {
    const pad = canvas.current;
    if (!signing || !pad) return;
    const ratio = window.devicePixelRatio || 1;
    pad.width = pad.offsetWidth * ratio;
    pad.height = pad.offsetHeight * ratio;
    const ctx = pad.getContext('2d');
    if (!ctx) return;
    ctx.scale(ratio, ratio);
    ctx.lineWidth = 2.2;
    ctx.lineCap = 'round';
    ctx.lineJoin = 'round';
    ctx.strokeStyle = '#111';
  }, [signing]);

  const point = (event: PointerEvent<HTMLCanvasElement>) => {
    const box = event.currentTarget.getBoundingClientRect();
    return [event.clientX - box.left, event.clientY - box.top];
  };
  const down = (event: PointerEvent<HTMLCanvasElement>) => {
    const ctx = event.currentTarget.getContext('2d');
    if (!ctx) return;
    event.currentTarget.setPointerCapture(event.pointerId);
    drawing.current = true;
    const [x, y] = point(event);
    ctx.beginPath();
    ctx.moveTo(x, y);
    ctx.lineTo(x + 0.1, y + 0.1);
    ctx.stroke();
    setInked(true);
  };
  const move = (event: PointerEvent<HTMLCanvasElement>) => {
    if (!drawing.current) return;
    const ctx = event.currentTarget.getContext('2d');
    if (!ctx) return;
    const [x, y] = point(event);
    ctx.lineTo(x, y);
    ctx.stroke();
  };
  const up = () => {
    drawing.current = false;
  };
  const clear = () => {
    const pad = canvas.current;
    pad?.getContext('2d')?.clearRect(0, 0, pad.width, pad.height);
    setInked(false);
  };

  const save = (event: FormEvent) => {
    event.preventDefault();
    const pad = canvas.current;
    if (!pad || !inked) return toast.error('Ask the customer to sign first');
    return run(async () => {
      try {
        // A white background, so the signature reads in dark mode and on paper
        const flat = document.createElement('canvas');
        flat.width = pad.width;
        flat.height = pad.height;
        const ctx = flat.getContext('2d');
        if (ctx) {
          ctx.fillStyle = '#fff';
          ctx.fillRect(0, 0, flat.width, flat.height);
          ctx.drawImage(pad, 0, 0);
        }
        const blob = await new Promise<Blob | null>((resolve) => flat.toBlob(resolve, 'image/png'));
        if (!blob) throw new Error('The signature couldn’t be saved');
        const path = await uploadJobFile(job.id, blob, 'png', 'signature');
        const result = await rpc('field', 'sign_job', { p_job: job.id, p_path: path, p_name: name, p_rating: rating || null, p_comment: comment });
        onSaved(result);
        toast.success('Signed off', { detail: `Signed by ${name}${rating ? `, ${rating} stars` : ''}` });
        setSigning(false);
        clear();
      } catch (err: any) {
        toast.error('The sign-off didn’t save', { detail: err.message });
      }
    });
  };

  return (
    <section className={`card ${s.panel}`} aria-labelledby="sign">
      <div className={s.panelHead}>
        <h2 id="sign"><Glyph d={GLYPHS.pen} /> Customer sign-off</h2>
        {editable && !signing && <button className="small" onClick={() => setSigning(true)}>{job.signed_at ? 'Sign again' : 'Get a signature'}</button>}
      </div>
      {job.signed_at ? (
        <div className={s.signed}>
          {signatureUrl && <img src={signatureUrl} alt={`Signature of ${job.signed_name}`} />}
          <span>Signed by <strong>{job.signed_name}</strong> · {dateTime(job.signed_at)}</span>
          {job.rating && (
            <span style={{ display: 'inline-flex', alignItems: 'center', gap: 6 }}>
              <span className={s.stars} aria-label={`${job.rating} of 5 stars`} style={{ color: 'var(--warn)' }}>
                {[1, 2, 3, 4, 5].map((n) => <Glyph key={n} d={GLYPHS.star} size={16} fill={n <= job.rating} />)}
              </span>
              {job.rating_comment && <span className="muted">“{job.rating_comment}”</span>}
            </span>
          )}
        </div>
      ) : !signing && <p className="muted" style={{ margin: 0 }}>{editable ? 'Hand the phone to the customer at the end of the visit.' : 'Not signed yet.'}</p>}
      {signing && (
        <form onSubmit={save} style={{ display: 'grid', gap: 10 }}>
          <div>
            <canvas ref={canvas} className={s.signPad} aria-label="Signature pad. Sign with a finger or mouse." role="img"
              onPointerDown={down} onPointerMove={move} onPointerUp={up} onPointerLeave={up} onPointerCancel={up} />
            <div style={{ display: 'flex', justifyContent: 'space-between', marginTop: 4 }}>
              <span className="muted" style={{ fontSize: 'var(--text-xs)' }}>Sign above</span>
              <button type="button" className="ghost small" onClick={clear} disabled={!inked}>Clear</button>
            </div>
          </div>
          <div className="form-grid">
            <label>Name of the person signing<input required maxLength={200} value={name} onChange={(e) => setName(e.target.value)} autoComplete="off" /></label>
            <div>
              <span style={{ display: 'block', fontWeight: 500, marginBottom: 4 }} id="rating-label">How did we do? (optional)</span>
              <span className={s.stars} role="group" aria-labelledby="rating-label">
                {[1, 2, 3, 4, 5].map((n) => (
                  <button key={n} type="button" aria-pressed={n <= rating} aria-label={`${n} ${n === 1 ? 'star' : 'stars'}`} onClick={() => setRating(rating === n ? 0 : n)}>
                    <Glyph d={GLYPHS.star} size={22} fill={n <= rating} />
                  </button>
                ))}
              </span>
            </div>
            {rating > 0 && <label style={{ gridColumn: '1 / -1' }}>Comment<input maxLength={1000} value={comment} onChange={(e) => setComment(e.target.value)} /></label>}
          </div>
          <div className="form-actions" style={{ marginTop: 0 }}>
            <button disabled={busy || !inked || !name.trim()} aria-busy={busy}>{busy ? 'Saving…' : 'Save sign-off'}</button>
            <button type="button" onClick={() => { setSigning(false); clear(); }}>Cancel</button>
          </div>
        </form>
      )}
    </section>
  );
}
