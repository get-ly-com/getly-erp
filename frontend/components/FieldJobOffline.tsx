import { FormEvent, PointerEvent, useEffect, useMemo, useRef, useState } from 'react';
import { CompleteModal, GLYPHS, Glyph, JobStatus, Priority, TravelModal, clock, dateTime, duration, mapsLink, signedUrls } from '@/components/FieldParts';
import Icon from '@/components/Icon';
import OfflineBar from '@/components/OfflineBar';
import { toast } from '@/components/Toast';
import { money } from '@/lib/api';
import { queueField } from '@/lib/offline';
import { idbGet } from '@/lib/offlineStore';
import { FieldPack } from '@/lib/offlineStoreField';
import s from '@/styles/field.module.css';

// One job on the technician's phone. Everything here works with no signal: the address, contact,
// notes and checklist come from the copy kept on the phone, and every change (ticks, notes, time,
// parts, photos, signature, on my way / arrived / completed) is saved on the phone first and sent
// when there is signal. The server applies each change once and never overwrites the office's edits.

type Props = { job: any; pack: FieldPack; canEdit: boolean; online: boolean; onBack: () => void };

// True when someone has signed in on this phone (the sign-in is kept even when it needs refreshing)
export const hasSavedSignIn = () => {
  try {
    return Object.keys(window.localStorage).some((key) => /^sb-.+-auth-token$/.test(key) && !!window.localStorage.getItem(key));
  } catch {
    return false;
  }
};

// A plain frame for screens opened with no signal: the full menu needs the account check, which needs signal
export function OfflineShell({ children }: { children: React.ReactNode }) {
  return (
    <div style={{ minHeight: '100vh', background: 'var(--bg)' }}>
      <header style={{ display: 'flex', alignItems: 'center', gap: 12, padding: '12px 16px', borderBottom: '1px solid var(--border)', background: 'var(--surface)' }}>
        <img src="/icons/icon-192.png" alt="" width={28} height={28} style={{ borderRadius: 6 }} />
        <strong>Get-ly</strong>
        <span className="muted" style={{ marginLeft: 'auto', fontSize: 'var(--text-sm)' }}>Offline · the full menu comes back with signal</span>
      </header>
      <main style={{ maxWidth: 1100, margin: '0 auto', padding: 16 }}>{children}</main>
    </div>
  );
}

const say = (queued: boolean, done: string, detail?: string) =>
  toast.success(done, { detail: queued ? 'Saved on this phone. It sends when you’re back online.' : detail });

export default function FieldJobOffline({ job, pack, canEdit, online, onBack }: Props) {
  const [modal, setModal] = useState<'' | 'travel' | 'complete'>('');
  const closed = job.status === 'completed' || job.status === 'cancelled';
  const editable = canEdit && job.status !== 'cancelled';
  const working = canEdit && !closed;
  const baseTech = job.technician_id || '';

  const arrive = async () => {
    try {
      await queueField(job.id, 'status', { status: 'on_site', data: {}, base_technician: baseTech }, `Arrived at ${job.number}`);
      say(!online, 'Marked as arrived', job.customer_name);
    } catch (err: any) {
      toast.error('Couldn’t mark as arrived', { detail: err.message });
    }
  };

  return (
    <div className="stack">
      <div>
        <button type="button" className="ghost small" onClick={onBack}><Icon name="chevron-left" size={14} /> My day</button>
      </div>
      <header className={s.hero}>
        <div className={s.heroTop}>
          <div style={{ minWidth: 0 }}>
            <span className="muted" style={{ fontSize: 'var(--text-xs)' }}>{job.number}{job.job_type ? ` · ${job.job_type}` : ''}{job.date ? ` · ${clock(job.start_time)} to ${clock(job.end_time)}` : ''}</span>
            <h1 className={s.heroTitle}>{job.title}</h1>
            <div className={s.facts}>
              <span><Icon name="company" size={14} /><strong>{job.customer_name}</strong></span>
              <span><Icon name="clock" size={14} />{duration(job.estimated_minutes)}</span>
            </div>
          </div>
          <div className={s.heroActions}>
            <Priority priority={job.priority} />
            <JobStatus status={job.status} />
          </div>
        </div>
        {working && (
          <div className={s.bigActions}>
            {job.status === 'scheduled' && <button type="button" className="primary" onClick={() => setModal('travel')}><Glyph d={GLYPHS.van} /> On my way</button>}
            {(job.status === 'scheduled' || job.status === 'travelling') && (
              <button type="button" className={job.status === 'travelling' ? 'primary' : ''} onClick={arrive}><Glyph d={GLYPHS.pin} /> I’ve arrived</button>
            )}
            {job.status === 'on_site' && <button type="button" className="primary" onClick={() => setModal('complete')}><Icon name="check" size={16} /> Complete job</button>}
          </div>
        )}
      </header>

      <OfflineBar job={job.id} />
      {job.status === 'cancelled' && <div className={s.callout}><Icon name="info" size={16} /><span>The office cancelled this job{job.cancel_reason ? `: ${job.cancel_reason}` : ''}.</span></div>}

      <div className={s.layout}>
        <div className={s.col}>
          <ChecklistPanel job={job} editable={editable} />
          <TimePanel job={job} editable={editable} />
          <PartsPanel job={job} pack={pack} editable={working} />
          <PhotosPanel job={job} editable={editable} online={online} />
          <SignPanel job={job} editable={editable} online={online} />
        </div>
        <div className={s.col}>
          <section className={`card ${s.panel}`} aria-labelledby="where">
            <div className={s.panelHead}><h2 id="where"><Icon name="contact" size={16} /> Customer and site</h2></div>
            <strong>{job.customer_name}</strong>
            <div className={s.contactLinks}>
              {job.site_address && <a href={mapsLink(job.site_address)} target="_blank" rel="noreferrer"><Glyph d={GLYPHS.pin} /><span>{job.site_address}</span></a>}
              {job.customer_phone && <a href={`tel:${job.customer_phone.replace(/[^\d+]/g, '')}`}><Glyph d={GLYPHS.phone} /><span>Call {job.customer_phone}</span></a>}
              {job.customer_email && <a href={`mailto:${job.customer_email}`}><Icon name="chat" size={16} /><span>{job.customer_email}</span></a>}
            </div>
            {!job.site_address && !job.customer_phone && !job.customer_email && <p className="muted" style={{ margin: 0 }}>No contact details on this job.</p>}
          </section>
          <section className={`card ${s.panel}`} aria-labelledby="notes">
            <div className={s.panelHead}><h2 id="notes"><Icon name="info" size={16} /> Job notes</h2></div>
            {job.description ? <p style={{ margin: 0, whiteSpace: 'pre-wrap' }}>{job.description}</p> : <p className="muted" style={{ margin: 0 }}>No notes from the office.</p>}
            <dl className={s.dl}>
              {job.eta_at && job.status === 'travelling' && <><dt>Arriving</dt><dd>about {dateTime(job.eta_at)}</dd></>}
              {job.arrived_at && <><dt>Arrived</dt><dd>{dateTime(job.arrived_at)}</dd></>}
              {job.completed_at && <><dt>Finished</dt><dd>{dateTime(job.completed_at)}</dd></>}
            </dl>
          </section>
          <NotesPanel job={job} editable={editable} />
        </div>
      </div>

      {modal === 'travel' && <TravelModal offline job={job} onClose={() => setModal('')} onSaved={() => undefined} />}
      {modal === 'complete' && <CompleteModal offline job={job} onClose={() => setModal('')} onSaved={() => undefined} />}
    </div>
  );
}

// Ticks save at once. Each tick sends what the phone showed before, so an office change is never undone.
function ChecklistPanel({ job, editable }: { job: any; editable: boolean }) {
  const list: any[] = job.checklist || [];
  const [step, setStep] = useState('');
  const done = list.filter((row) => row.done).length;
  const tick = async (row: any, value: boolean) => {
    try {
      await queueField(job.id, 'work', { checklist: [{ label: row.label, done: value, base: !!row.done }] }, `${value ? 'Ticked' : 'Unticked'} “${row.label}” on ${job.number}`);
    } catch (err: any) {
      toast.error('The tick wasn’t saved', { detail: err.message });
    }
  };
  const add = async (event: FormEvent) => {
    event.preventDefault();
    const label = step.trim();
    if (!label) return;
    if (list.length >= 40) return toast.error('A checklist can have up to 40 steps');
    setStep('');
    try {
      await queueField(job.id, 'work', { add: [label] }, `Added step “${label}” to ${job.number}`);
    } catch (err: any) {
      toast.error('The step wasn’t added', { detail: err.message });
    }
  };
  return (
    <section className={`card ${s.panel}`} aria-labelledby="checklist">
      <div className={s.panelHead}>
        <h2 id="checklist"><Icon name="check" size={16} /> Checklist</h2>
        {list.length > 0 && <span className="muted" style={{ fontSize: 'var(--text-sm)' }}>{done} of {list.length} done</span>}
      </div>
      {list.length > 0 && (
        <div className={s.meterBar} role="progressbar" aria-label="Checklist progress" aria-valuemin={0} aria-valuemax={list.length} aria-valuenow={done}>
          <span style={{ width: `${(done / list.length) * 100}%` }} />
        </div>
      )}
      {list.length === 0 && <p className="muted" style={{ margin: 0 }}>No checklist for this job.</p>}
      <div className={s.checklist}>
        {list.map((row) => (
          <label key={row.label} className={`${s.checkItem} ${row.done ? s.done : ''}`}>
            <input type="checkbox" checked={!!row.done} disabled={!editable} onChange={(e) => tick(row, e.target.checked)} />
            <span>{row.label}</span>
          </label>
        ))}
      </div>
      {editable && (
        <form onSubmit={add} style={{ display: 'flex', gap: 8 }}>
          <input aria-label="New checklist step" placeholder="Add a step" maxLength={200} value={step} onChange={(e) => setStep(e.target.value)} style={{ flex: 1, minWidth: 0 }} />
          <button type="submit" disabled={!step.trim()}>Add</button>
        </form>
      )}
    </section>
  );
}

// What was done (the customer sees it) and notes for the team
function NotesPanel({ job, editable }: { job: any; editable: boolean }) {
  const [form, setForm] = useState({ work_summary: job.work_summary || '', internal_notes: job.internal_notes || '' });
  const [dirty, setDirty] = useState(false);
  useEffect(() => {
    if (!dirty) setForm({ work_summary: job.work_summary || '', internal_notes: job.internal_notes || '' });
  }, [job.work_summary, job.internal_notes]);
  const save = async (event: FormEvent) => {
    event.preventDefault();
    const fields: Record<string, { base: string; value: string }> = {};
    if (form.work_summary !== (job.work_summary || '')) fields.work_summary = { base: job.work_summary || '', value: form.work_summary };
    if (form.internal_notes !== (job.internal_notes || '')) fields.internal_notes = { base: job.internal_notes || '', value: form.internal_notes };
    if (!Object.keys(fields).length) return;
    try {
      await queueField(job.id, 'work', { fields }, `Notes on ${job.number}`);
      setDirty(false);
      say(typeof navigator !== 'undefined' && navigator.onLine === false, 'Notes saved');
    } catch (err: any) {
      toast.error('The notes weren’t saved', { detail: err.message });
    }
  };
  return (
    <section className={`card ${s.panel}`} aria-labelledby="work-notes">
      <div className={s.panelHead}><h2 id="work-notes"><Glyph d={GLYPHS.pen} /> Your notes</h2></div>
      <form onSubmit={save} style={{ display: 'grid', gap: 10 }}>
        <label>What was done
          <textarea rows={3} maxLength={4000} value={form.work_summary} disabled={!editable} placeholder="The customer sees this"
            onChange={(e) => { setDirty(true); setForm({ ...form, work_summary: e.target.value }); }} />
        </label>
        <label>Notes for the team
          <textarea rows={2} maxLength={4000} value={form.internal_notes} disabled={!editable} placeholder="Only your team sees this"
            onChange={(e) => { setDirty(true); setForm({ ...form, internal_notes: e.target.value }); }} />
        </label>
        {editable && <div className="form-actions" style={{ marginTop: 0 }}><button disabled={!dirty}>Save notes</button></div>}
      </form>
    </section>
  );
}

// Time is added, never replaced, so two people logging time can't clash
function TimePanel({ job, editable }: { job: any; editable: boolean }) {
  const [minutes, setMinutes] = useState('');
  const [note, setNote] = useState('');
  const log = async (event: FormEvent) => {
    event.preventDefault();
    const value = Math.round(Number(minutes));
    if (!value || value < 1 || value > 1440) return toast.error('Enter the minutes worked, up to 24 hours');
    try {
      await queueField(job.id, 'time', { minutes: value, note: note.trim() }, `${value} min on ${job.number}`);
      say(typeof navigator !== 'undefined' && navigator.onLine === false, `${duration(value)} logged`);
      setMinutes('');
      setNote('');
    } catch (err: any) {
      toast.error('The time wasn’t logged', { detail: err.message });
    }
  };
  return (
    <section className={`card ${s.panel}`} aria-labelledby="time">
      <div className={s.panelHead}>
        <h2 id="time"><Icon name="clock" size={16} /> Time</h2>
        <span className="muted" style={{ fontSize: 'var(--text-sm)' }}>{job.labour_minutes ? `${duration(job.labour_minutes)} logged` : 'Nothing logged yet'}</span>
      </div>
      {editable && (
        <form onSubmit={log} style={{ display: 'grid', gap: 8 }}>
          <div className={s.chips}>
            {[15, 30, 45, 60, 90].map((value) => (
              <button key={value} type="button" aria-pressed={minutes === String(value)} onClick={() => setMinutes(String(value))}>{duration(value)}</button>
            ))}
          </div>
          <div className="form-grid">
            <label>Minutes<input type="number" inputMode="numeric" min="1" max="1440" value={minutes} onChange={(e) => setMinutes(e.target.value)} /></label>
            <label>What for (optional)<input maxLength={200} value={note} onChange={(e) => setNote(e.target.value)} placeholder="e.g. waiting for parts" /></label>
          </div>
          <div><button disabled={!minutes}>Log time</button></div>
        </form>
      )}
    </section>
  );
}

// Parts from the van and price book items, all from the copy kept on the phone
function PartsPanel({ job, pack, editable }: { job: any; pack: FieldPack; editable: boolean }) {
  const [adding, setAdding] = useState<'' | 'part' | 'service'>('');
  const [search, setSearch] = useState('');
  const [pick, setPick] = useState('');
  const [qty, setQty] = useState('1');
  const currency = pack.price_book.currency;
  const van = pack.van.location;

  // Van stock first (it can be taken now), then price book items not in the van
  const options = useMemo(() => {
    const inVan = (pack.van.items || []).map((row: any) => ({ id: row.id, name: row.name, sku: row.sku, price: Number(row.price || 0), left: Number(row.quantity), from: van?.name || 'Van', location: van?.id || null }));
    const seen = new Set(inVan.map((row) => row.id));
    const book = (pack.price_book.materials || []).filter((row: any) => !seen.has(row.item_id))
      .map((row: any) => ({ id: row.item_id, name: row.name, sku: row.sku, price: Number(row.sell || 0), left: Number(row.in_stock), from: 'Stock', location: null }));
    const q = search.trim().toLowerCase();
    return [...inVan, ...book].filter((row) => !q || row.name.toLowerCase().includes(q) || String(row.sku || '').toLowerCase().includes(q));
  }, [pack, search]);
  const services = (pack.price_book.services || []).filter((row: any) => !search.trim() || `${row.code} ${row.name}`.toLowerCase().includes(search.trim().toLowerCase()));

  const reset = () => { setAdding(''); setPick(''); setQty('1'); setSearch(''); };
  const addPart = async (event: FormEvent) => {
    event.preventDefault();
    const item = options.find((row) => row.id === pick);
    const n = Math.round(Number(qty));
    if (!item || !n || n < 1) return;
    try {
      await queueField(job.id, 'part', { item_id: item.id, quantity: n, location_id: item.location, name: item.name, unit_price: item.price, location_name: item.from }, `${n} × ${item.name} on ${job.number}`);
      say(typeof navigator !== 'undefined' && navigator.onLine === false, 'Part added', `${n} × ${item.name}`);
      reset();
    } catch (err: any) {
      toast.error('The part wasn’t added', { detail: err.message });
    }
  };
  const addService = async (event: FormEvent) => {
    event.preventDefault();
    const service = services.find((row: any) => row.id === pick);
    const n = Number(qty);
    if (!service || !n || n <= 0) return;
    try {
      await queueField(job.id, 'line', { service_id: service.id, quantity: n, location_id: van?.id || null }, `${service.name} on ${job.number}`);
      say(typeof navigator !== 'undefined' && navigator.onLine === false, 'Charge added', service.name);
      reset();
    } catch (err: any) {
      toast.error('The charge wasn’t added', { detail: err.message });
    }
  };

  const parts: any[] = job.parts || [];
  const lines: any[] = job.lines || [];
  const total = parts.reduce((sum, row) => sum + Number(row.unit_price || 0) * Number(row.quantity || 0), 0) + lines.reduce((sum, row) => sum + Number(row.amount || 0), 0);
  const Waiting = ({ row }: { row: any }) => (row.pending ? <span className="muted" style={{ fontSize: 'var(--text-xs)' }}> · waiting to send</span> : null);

  return (
    <section className={`card ${s.panel}`} aria-labelledby="parts">
      <div className={s.panelHead}>
        <h2 id="parts"><Icon name="inventory" size={16} /> Parts and charges</h2>
        {editable && !adding && (
          <span style={{ display: 'flex', gap: 6 }}>
            <button className="small" onClick={() => setAdding('part')}><Icon name="plus" size={14} /> Part</button>
            {(pack.price_book.services || []).length > 0 && <button className="small" onClick={() => setAdding('service')}><Icon name="plus" size={14} /> Price book</button>}
          </span>
        )}
      </div>
      {parts.length === 0 && lines.length === 0 && !adding && <p className="muted" style={{ margin: 0 }}>{editable ? 'Add anything you fit or use, so it comes off stock and onto the invoice.' : 'Nothing used.'}</p>}
      {lines.map((line) => (
        <div key={line.id} className={s.partRow}>
          <div style={{ minWidth: 0 }}><div style={{ fontWeight: 550, overflowWrap: 'anywhere' }}>{line.description}</div><div className="muted" style={{ fontSize: 'var(--text-xs)' }}>{line.code || 'Charge'}<Waiting row={line} /></div></div>
          <span className="num">{Number(line.quantity)} × {money(line.unit_price, currency)}</span><span />
        </div>
      ))}
      {parts.map((part) => (
        <div key={part.id} className={s.partRow}>
          <div style={{ minWidth: 0 }}><div style={{ fontWeight: 550, overflowWrap: 'anywhere' }}>{part.name}</div><div className="muted" style={{ fontSize: 'var(--text-xs)' }}>{part.sku ? `${part.sku} · ` : ''}{part.location ? `from ${part.location}` : ''}<Waiting row={part} /></div></div>
          <span className="num">{part.quantity} × {money(part.unit_price, currency)}</span><span />
        </div>
      ))}
      {(parts.length > 0 || lines.length > 0) && <div className={s.statLine} style={{ paddingTop: 8 }}><span className="muted">Total so far</span><strong>{money(total, currency)}</strong></div>}
      {adding && (
        <form onSubmit={adding === 'part' ? addPart : addService} style={{ display: 'grid', gap: 8, paddingTop: 8, borderTop: '1px solid var(--border)' }}>
          <label>{adding === 'part' ? 'Find a part' : 'Find a price book item'}<input type="search" value={search} onChange={(e) => { setSearch(e.target.value); setPick(''); }} placeholder={adding === 'part' ? 'Name or SKU' : 'Name or code'} /></label>
          <div className={s.addPart}>
            <label>{adding === 'part' ? 'Part' : 'Item'}
              <select value={pick} onChange={(e) => setPick(e.target.value)} required>
                <option value="">{(adding === 'part' ? options.length : services.length) ? 'Choose one' : 'Nothing matches'}</option>
                {adding === 'part'
                  ? options.map((row) => <option key={row.id} value={row.id}>{row.name} · {money(row.price, currency)} ({row.left} in {row.from.toLowerCase() === 'stock' ? 'stock' : row.from})</option>)
                  : services.map((row: any) => <option key={row.id} value={row.id}>{row.code} {row.name} · {money(row.price, currency)}</option>)}
              </select>
            </label>
            <label>How many<input type="number" inputMode="decimal" min={adding === 'part' ? '1' : '0.25'} step={adding === 'part' ? '1' : '0.25'} required value={qty} onChange={(e) => setQty(e.target.value)} /></label>
            <button disabled={!pick}>Add</button>
          </div>
          <p className="muted" style={{ margin: 0, fontSize: 'var(--text-xs)' }}>Prices and stock as of the last update. Stock comes off when this reaches the office.</p>
          <div><button type="button" className="ghost small" onClick={reset}>Cancel</button></div>
        </form>
      )}
    </section>
  );
}

// A picture saved on the phone, shown before it is sent
function useLocalFile(id?: string) {
  const [url, setUrl] = useState('');
  useEffect(() => {
    if (!id) return;
    let made = '';
    idbGet<{ blob: Blob }>('files', id).then((row) => { if (row?.blob) { made = URL.createObjectURL(row.blob); setUrl(made); } });
    return () => { if (made) URL.revokeObjectURL(made); };
  }, [id]);
  return url;
}

function LocalPhoto({ file, alt }: { file?: string; alt: string }) {
  const url = useLocalFile(file);
  return url ? <img src={url} alt={alt} /> : <span className="muted" style={{ fontSize: 'var(--text-xs)', padding: 8 }}>Sent</span>;
}

// Photos are made smaller on the phone (about 1600 px), so they send quickly on a weak signal
async function shrink(file: Blob): Promise<Blob> {
  if (!file.type.startsWith('image/') || file.size < 400 * 1024) return file;
  try {
    const bitmap = await createImageBitmap(file);
    const scale = Math.min(1, 1600 / Math.max(bitmap.width, bitmap.height));
    const canvas = document.createElement('canvas');
    canvas.width = Math.round(bitmap.width * scale);
    canvas.height = Math.round(bitmap.height * scale);
    canvas.getContext('2d')?.drawImage(bitmap, 0, 0, canvas.width, canvas.height);
    const out = await new Promise<Blob | null>((resolve) => canvas.toBlob(resolve, 'image/jpeg', 0.8));
    return out && out.size < file.size ? out : file;
  } catch {
    return file;
  }
}

function PhotosPanel({ job, editable, online }: { job: any; editable: boolean; online: boolean }) {
  const photos: any[] = job.photos || [];
  const sent = photos.filter((row) => !row.pending);
  const [urls, setUrls] = useState<Record<string, string>>({});
  useEffect(() => {
    if (!online || !sent.length) return;
    signedUrls(sent.map((row) => row.storage_path)).then(setUrls).catch(() => setUrls({}));
  }, [online, sent.map((row) => row.id).join()]);

  const save = async (files: Blob[]) => {
    if (photos.length + files.length > 30) return toast.error('A job can have up to 30 photos');
    let added = 0;
    for (const file of files) {
      if (file.size > 15 * 1024 * 1024) { toast.error('That picture is too big', { detail: 'Choose pictures under 15 MB' }); continue; }
      try {
        await queueField(job.id, 'photo', { caption: '' }, `Photo on ${job.number}`, await shrink(file));
        added += 1;
      } catch (err: any) {
        toast.error('A picture wasn’t saved', { detail: err.message });
      }
    }
    if (added) say(!online, added === 1 ? 'Photo added' : `${added} photos added`);
  };
  const camera = async () => {
    try {
      const { takePhoto } = await import('@/lib/native');
      const file = await takePhoto('camera');
      if (file) await save([file]);
    } catch (err: any) {
      toast.error('The camera didn’t open', { detail: err.message });
    }
  };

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
            {photo.pending ? <LocalPhoto file={photo.file} alt={`Photo from ${job.number}, waiting to send`} />
              : urls[photo.storage_path] ? <a href={urls[photo.storage_path]} target="_blank" rel="noreferrer"><img src={urls[photo.storage_path]} alt={photo.caption || `Photo from ${job.number}`} loading="lazy" /></a>
              : <span className="muted" style={{ fontSize: 'var(--text-xs)', padding: 8 }}>{online ? 'Loading…' : 'Shows when online'}</span>}
            {photo.pending && <figcaption>Waiting to send</figcaption>}
          </figure>
        ))}
        {editable && photos.length < 30 && (
          <>
            <button type="button" className={s.upload} onClick={camera}><Glyph d={GLYPHS.camera} size={22} /><span>Take photo</span></button>
            <label className={s.upload} style={{ position: 'relative' }}>
              <input type="file" accept="image/*" multiple aria-label="Attach photos"
                onChange={(e) => { const files = Array.from(e.target.files || []).filter((f) => f.type.startsWith('image/')); e.target.value = ''; if (files.length) save(files); }} />
              <Icon name="plus" size={20} />
              <span>Attach</span>
            </label>
          </>
        )}
      </div>
    </section>
  );
}

// The customer signs on the screen. With no signal the signature is kept on the phone and sent later.
function SignPanel({ job, editable, online }: { job: any; editable: boolean; online: boolean }) {
  const canvas = useRef<HTMLCanvasElement>(null);
  const drawing = useRef(false);
  const [inked, setInked] = useState(false);
  const [signing, setSigning] = useState(false);
  const [name, setName] = useState('');
  const [rating, setRating] = useState(0);
  const [comment, setComment] = useState('');
  const [signatureUrl, setSignatureUrl] = useState('');
  const localSignature = useLocalFile(job.signature_file);

  useEffect(() => {
    if (!job.signature_path || !online) return setSignatureUrl('');
    signedUrls([job.signature_path]).then((map) => setSignatureUrl(map[job.signature_path] || '')).catch(() => setSignatureUrl(''));
  }, [job.signature_path, online]);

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
  const up = () => { drawing.current = false; };
  const clear = () => {
    const pad = canvas.current;
    pad?.getContext('2d')?.clearRect(0, 0, pad.width, pad.height);
    setInked(false);
  };

  const save = async (event: FormEvent) => {
    event.preventDefault();
    const pad = canvas.current;
    if (!pad || !inked) return toast.error('Ask the customer to sign first');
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
    if (!blob) return toast.error('The signature couldn’t be saved');
    try {
      // base_signed_at: if someone else signs this job in the meantime, the phone asks instead of replacing it
      await queueField(job.id, 'sign', { name: name.trim(), rating: rating || null, comment, base_signed_at: job.signPending ? null : job.signed_at || null }, `Signature on ${job.number}`, blob);
      say(!online, 'Signed off', `Signed by ${name.trim()}${rating ? `, ${rating} stars` : ''}`);
      setSigning(false);
      clear();
    } catch (err: any) {
      toast.error('The sign-off wasn’t saved', { detail: err.message });
    }
  };

  const image = job.signPending ? localSignature : signatureUrl;
  return (
    <section className={`card ${s.panel}`} aria-labelledby="sign">
      <div className={s.panelHead}>
        <h2 id="sign"><Glyph d={GLYPHS.pen} /> Customer sign-off</h2>
        {editable && !signing && <button className="small" onClick={() => setSigning(true)}>{job.signed_at ? 'Sign again' : 'Get a signature'}</button>}
      </div>
      {job.signed_at ? (
        <div className={s.signed}>
          {image && <img src={image} alt={`Signature of ${job.signed_name}`} />}
          <span>Signed by <strong>{job.signed_name}</strong> · {dateTime(job.signed_at)}{job.signPending ? ' · waiting to send' : ''}</span>
          {job.rating && (
            <span className={s.stars} aria-label={`${job.rating} of 5 stars`} style={{ color: 'var(--warn)' }}>
              {[1, 2, 3, 4, 5].map((n) => <Glyph key={n} d={GLYPHS.star} size={16} fill={n <= job.rating} />)}
            </span>
          )}
        </div>
      ) : !signing && <p className="muted" style={{ margin: 0 }}>{editable ? 'Hand the phone to the customer at the end of the visit. Works with no signal.' : 'Not signed yet.'}</p>}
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
            <button disabled={!inked || !name.trim()}>Save sign-off</button>
            <button type="button" onClick={() => { setSigning(false); clear(); }}>Cancel</button>
          </div>
        </form>
      )}
    </section>
  );
}
