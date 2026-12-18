import { FormEvent, useEffect, useState } from 'react';
import { useAccount } from '@/components/AppShell';
import ErrorNotice from '@/components/ErrorNotice';
import Modal from '@/components/Modal';
import { toast } from '@/components/Toast';
import { api, today } from '@/lib/api';
import { currentTenantId, rpc } from '@/lib/db';
import { queueField } from '@/lib/offline';
import { getSupabase } from '@/lib/supabase';
import useSubmit from '@/lib/useSubmit';
import fs from '@/styles/field.module.css';

// Shared by the Field service pages: the words for each status, the pills, time helpers
// and the forms that create, schedule and close a job. Everything talks to the field.* functions.

export const STATUS_LABELS: Record<string, string> = {
  new: 'Unscheduled',
  scheduled: 'Scheduled',
  travelling: 'On the way',
  on_site: 'On site',
  completed: 'Completed',
  cancelled: 'Cancelled'
};

export const STATUS_TONE: Record<string, string> = {
  new: fs.tNew, scheduled: fs.tScheduled, travelling: fs.tTravelling, on_site: fs.tOnSite, completed: fs.tCompleted, cancelled: fs.tCancelled
};

export const PRIORITY_LABELS: Record<string, string> = { low: 'Low', normal: 'Normal', high: 'High', urgent: 'Urgent' };

const SLA: Record<string, [string, string]> = {
  on_track: [fs.slaOk, 'On track'],
  at_risk: [fs.slaRisk, 'At risk'],
  breached: [fs.slaBad, 'Target missed'],
  met: [fs.slaMet, 'Target met']
};

export const OPEN = ['new', 'scheduled', 'travelling', 'on_site'];
export const isClosed = (status: string) => status === 'completed' || status === 'cancelled';

export function JobStatus({ status }: { status: string }) {
  return <span className={`${fs.pill} ${STATUS_TONE[status] || ''}`}>{STATUS_LABELS[status] || status}</span>;
}

export function SlaPill({ sla }: { sla?: string | null }) {
  if (!sla || !SLA[sla]) return null;
  const [tone, label] = SLA[sla];
  return <span className={`${fs.pill} ${tone}`} title="Service agreement response and fix targets">{label}<span className="sr-only"> (agreement target)</span></span>;
}

const FLAG = 'M5 21V4M5 4h11l-2 4 2 4H5';
export function Priority({ priority, showNormal }: { priority: string; showNormal?: boolean }) {
  if (priority === 'normal' && !showNormal) return null;
  const color = priority === 'urgent' ? 'var(--danger)' : priority === 'high' ? 'var(--warn)' : 'var(--muted)';
  return (
    <span style={{ display: 'inline-flex', alignItems: 'center', gap: 4, fontWeight: 600, fontSize: 'var(--text-xs)', color }}>
      <Glyph d={FLAG} size={12} />{PRIORITY_LABELS[priority] || priority}
    </span>
  );
}

export function Skills({ skills }: { skills?: string[] }) {
  if (!skills?.length) return null;
  return <span className={fs.skills}>{skills.map((skill) => <span key={skill} className={fs.skill}>{skill}</span>)}</span>;
}

// A few shapes the shared icon set doesn't have. Same 24 grid and stroke as Icon.
export const GLYPHS = {
  phone: 'M5 4h3.5l1.5 4.5-2.2 1.4a11 11 0 0 0 6.3 6.3l1.4-2.2L20 15.5V19a1 1 0 0 1-1 1A16 16 0 0 1 4 5a1 1 0 0 1 1-1z',
  pin: 'M12 21s-7-6.2-7-11.5a7 7 0 0 1 14 0C19 14.8 12 21 12 21zM12 12a2.5 2.5 0 1 0 0-5a2.5 2.5 0 1 0 0 5z',
  van: 'M2 6h11v10H2zM13 9h4.5l3.5 3.5V16h-8M6 19a2 2 0 1 0 0-4a2 2 0 1 0 0 4zM17 19a2 2 0 1 0 0-4a2 2 0 1 0 0 4z',
  wrench: 'M14.7 6.3a4 4 0 0 0-5.4 5.4L3 18l3 3 6.3-6.3a4 4 0 0 0 5.4-5.4l-2.5 2.5-2.4-.6-.6-2.4z',
  camera: 'M4 8h3l2-3h6l2 3h3a1 1 0 0 1 1 1v10a1 1 0 0 1-1 1H4a1 1 0 0 1-1-1V9a1 1 0 0 1 1-1zM12 17a3.5 3.5 0 1 0 0-7a3.5 3.5 0 1 0 0 7z',
  pen: 'M4 20l4-1 11-11-3-3L5 16zM14 7l3 3',
  star: 'M12 3.5l2.6 5.3 5.9.9-4.3 4.1 1 5.8L12 16.9l-5.2 2.7 1-5.8L3.5 9.7l5.9-.9z',
  repeat: 'M4 11V9a3 3 0 0 1 3-3h12l-3-3M20 13v2a3 3 0 0 1-3 3H5l3 3'
};

export function Glyph({ d, size = 16, fill }: { d: string; size?: number; fill?: boolean }) {
  return (
    <svg className={fs.glyph} width={size} height={size} viewBox="0 0 24 24" fill={fill ? 'currentColor' : 'none'} stroke="currentColor" strokeWidth="1.75" strokeLinecap="round" strokeLinejoin="round" aria-hidden="true">
      <path d={d} />
    </svg>
  );
}

// ---------- Time helpers ----------

// "14:30" in the person's own clock style
export const clock = (hhmm?: string | null) => {
  if (!hhmm) return '';
  const [h, m] = hhmm.split(':').map(Number);
  return new Date(2000, 0, 1, h, m).toLocaleTimeString([], { hour: 'numeric', minute: '2-digit' });
};

export const minutesToClock = (minutes: number) => {
  const h = Math.floor(minutes / 60) % 24;
  const m = Math.round(minutes % 60);
  return `${String(h).padStart(2, '0')}:${String(m).padStart(2, '0')}`;
};

export const duration = (minutes?: number | null) => {
  const total = Math.round(Number(minutes) || 0);
  if (!total) return '0 min';
  const h = Math.floor(total / 60);
  const m = total % 60;
  return h ? (m ? `${h} h ${m} min` : `${h} h`) : `${m} min`;
};

export const addDays = (day: string, count: number) => {
  const date = new Date(`${day}T12:00:00Z`);
  date.setUTCDate(date.getUTCDate() + count);
  return date.toISOString().slice(0, 10);
};

export const dayName = (day: string, style: 'long' | 'short' = 'long') => {
  const date = new Date(`${day}T12:00:00`);
  const now = today();
  if (day === now) return 'Today';
  if (day === addDays(now, 1)) return 'Tomorrow';
  if (day === addDays(now, -1)) return 'Yesterday';
  return date.toLocaleDateString(undefined, style === 'long' ? { weekday: 'long', month: 'long', day: 'numeric' } : { weekday: 'short', month: 'short', day: 'numeric' });
};

export const dateTime = (value?: string | null) =>
  value ? new Date(value).toLocaleString(undefined, { month: 'short', day: 'numeric', hour: 'numeric', minute: '2-digit' }) : '—';

// When a job happens, in words: "Today, 9:00 AM to 10:30 AM", or the customer's window
export function when(job: any): { main: string; sub?: string } {
  if (job.date && job.start_time) return { main: `${dayName(job.date, 'short')}, ${clock(job.start_time)}`, sub: `until ${clock(job.end_time)} · ${duration(job.estimated_minutes)}` };
  if (job.window_date) {
    const span = job.window_from && job.window_to && !(job.window_from === '00:00' && job.window_to === '00:00')
      ? `${clock(job.window_from)} to ${clock(job.window_to)}` : 'any time';
    return { main: 'Not booked yet', sub: `Customer asked for ${dayName(job.window_date, 'short')}, ${span}` };
  }
  return { main: 'Not booked yet', sub: duration(job.estimated_minutes) };
}

export const mapsLink = (address: string) => `https://www.google.com/maps/search/?api=1&query=${encodeURIComponent(address)}`;

// ---------- Overview (job types, technicians, settings) ----------

export function useOverview() {
  const [overview, setOverview] = useState<any>(null);
  const [error, setError] = useState('');
  const load = async () => {
    try {
      setOverview(await rpc('field', 'overview'));
      setError('');
    } catch (err: any) {
      setError(err.message);
    }
  };
  useEffect(() => {
    load();
  }, []);
  return { overview, error, reload: load };
}

// ---------- Photos and signatures (Supabase Storage bucket "field-photos") ----------

const BUCKET = 'field-photos';

export async function uploadJobFile(jobId: string, file: Blob, extension: string, prefix = 'photo') {
  const tenant = await currentTenantId();
  const name = `${prefix}-${Date.now()}-${Math.random().toString(36).slice(2, 8)}.${extension}`;
  const path = `${tenant}/${jobId}/${name}`;
  const { error } = await getSupabase().storage.from(BUCKET).upload(path, file, { contentType: file.type || undefined, upsert: false });
  if (error) throw new Error(error.message.includes('row-level') ? 'You can’t add pictures to this job' : 'The picture didn’t upload. Please try again.');
  return path;
}

export async function signedUrls(paths: string[]): Promise<Record<string, string>> {
  if (!paths.length) return {};
  const { data } = await getSupabase().storage.from(BUCKET).createSignedUrls(paths, 3600);
  const out: Record<string, string> = {};
  for (const row of data || []) if (row.path && row.signedUrl) out[row.path] = row.signedUrl;
  return out;
}

export async function removeJobFile(path: string) {
  await getSupabase().storage.from(BUCKET).remove([path]);
}

// ---------- Forms ----------

const blank = (value: any) => (value === null || value === undefined ? '' : String(value));
const skillList = (text: string) => text.split(',').map((item) => item.trim()).filter(Boolean);

// New job, or changes to one. "job" is the detail from job_detail.
export function JobForm({ job, overview, onClose, onSaved }: { job?: any; overview: any; onClose: () => void; onSaved: (result: any) => void }) {
  const [customers, setCustomers] = useState<any[]>([]);
  const [agreements, setAgreements] = useState<any[]>([]);
  const types = (overview?.job_types || []).filter((row: any) => row.active || row.id === job?.job_type_id);
  const [form, setForm] = useState({
    title: blank(job?.title),
    customer_id: blank(job?.customer_id),
    customer_name: job?.customer_id ? '' : blank(job?.customer_name),
    customer_phone: blank(job?.customer_phone),
    customer_email: blank(job?.customer_email),
    site_address: blank(job?.site_address),
    job_type_id: blank(job?.job_type_id),
    priority: job?.priority || 'normal',
    estimated_minutes: blank(job?.estimated_minutes),
    window_date: blank(job?.window_date),
    window_from: blank(job?.window_from === '00:00' ? '' : job?.window_from),
    window_to: blank(job?.window_to === '00:00' ? '' : job?.window_to),
    agreement_id: blank(job?.agreement_id),
    required_skills: (job?.required_skills || []).join(', '),
    description: blank(job?.description)
  });
  const [error, setError] = useState('');
  const set = (key: string, value: string) => setForm((current) => ({ ...current, [key]: value }));

  useEffect(() => {
    api.get('/api/accounting/customers').then(setCustomers).catch(() => setCustomers([]));
    rpc('field', 'list_agreements').then((rows: any[]) => setAgreements(rows.filter((row) => row.status === 'active' || row.id === job?.agreement_id))).catch(() => setAgreements([]));
  }, []);

  // A job type fills in the length and skills, unless they were typed already
  const pickType = (id: string) => {
    const type = types.find((row: any) => row.id === id);
    setForm((current) => ({
      ...current,
      job_type_id: id,
      estimated_minutes: type && !current.estimated_minutes ? String(type.duration_minutes) : current.estimated_minutes,
      required_skills: type && !current.required_skills ? (type.skills || []).join(', ') : current.required_skills
    }));
  };
  const pickCustomer = (id: string) => {
    const customer = customers.find((row) => row.id === id);
    setForm((current) => ({
      ...current,
      customer_id: id,
      customer_name: id ? '' : current.customer_name,
      site_address: customer && !current.site_address ? blank(customer.address) : current.site_address
    }));
  };

  const { busy, run } = useSubmit();
  const submit = (event: FormEvent) => {
    event.preventDefault();
    return run(async () => {
      try {
        const data = { ...form, required_skills: skillList(form.required_skills), window_from: form.window_date ? form.window_from : '', window_to: form.window_date ? form.window_to : '' };
        const result = await rpc('field', 'save_job', { p_job: job?.id || null, p_data: data });
        toast.success(job ? 'Job saved' : 'Job created', { detail: `${result.number} ${result.title}` });
        await onSaved(result);
        onClose();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };

  return (
    <Modal title={job ? `Edit ${job.number}` : 'New job'} onClose={onClose}>
      <form onSubmit={submit}>
        <div className="form-grid">
          <label>Customer
            <select value={form.customer_id} onChange={(e) => pickCustomer(e.target.value)}>
              <option value="">Someone new (type below)</option>
              {customers.map((row) => <option key={row.id} value={row.id}>{row.name}</option>)}
            </select>
          </label>
          {!form.customer_id && (
            <label>Customer name<input required maxLength={200} value={form.customer_name} onChange={(e) => set('customer_name', e.target.value)} placeholder="Who is the visit for?" /></label>
          )}
          <label>Job type
            <select value={form.job_type_id} onChange={(e) => pickType(e.target.value)}>
              <option value="">No type</option>
              {types.map((row: any) => <option key={row.id} value={row.id}>{row.name}</option>)}
            </select>
          </label>
          <label style={{ gridColumn: '1 / -1' }}>What needs doing
            <input maxLength={200} required={!form.job_type_id} value={form.title} onChange={(e) => set('title', e.target.value)} placeholder={form.job_type_id ? 'Leave empty to use the job type' : 'For example: Boiler not heating'} />
          </label>
          <label style={{ gridColumn: '1 / -1' }}>Site address<input maxLength={500} value={form.site_address} onChange={(e) => set('site_address', e.target.value)} placeholder={form.customer_id ? 'The customer’s address if empty' : ''} autoComplete="street-address" /></label>
          <label>Phone<input type="tel" maxLength={40} value={form.customer_phone} onChange={(e) => set('customer_phone', e.target.value)} placeholder={form.customer_id ? 'From the customer if empty' : ''} /></label>
          <label>Email<input type="email" maxLength={254} value={form.customer_email} onChange={(e) => set('customer_email', e.target.value)} placeholder={form.customer_id ? 'From the customer if empty' : ''} /></label>
          <label>Priority
            <select value={form.priority} onChange={(e) => set('priority', e.target.value)}>
              {Object.entries(PRIORITY_LABELS).map(([value, label]) => <option key={value} value={value}>{label}</option>)}
            </select>
          </label>
          <label>Takes about (minutes)<input type="number" min="15" max="1440" step="15" value={form.estimated_minutes} onChange={(e) => set('estimated_minutes', e.target.value)} placeholder="60" /></label>
          <label>Customer’s preferred day<input type="date" value={form.window_date} onChange={(e) => set('window_date', e.target.value)} /></label>
          {form.window_date && (
            <>
              <label>From<input type="time" value={form.window_from} onChange={(e) => set('window_from', e.target.value)} /></label>
              <label>To<input type="time" value={form.window_to} onChange={(e) => set('window_to', e.target.value)} /></label>
            </>
          )}
          {agreements.length > 0 && (
            <label>Service agreement
              <select value={form.agreement_id} onChange={(e) => set('agreement_id', e.target.value)}>
                <option value="">None</option>
                {agreements.map((row) => <option key={row.id} value={row.id}>{row.title} · {row.customer_name}</option>)}
              </select>
            </label>
          )}
          <label style={{ gridColumn: '1 / -1' }}>Skills needed<input value={form.required_skills} onChange={(e) => set('required_skills', e.target.value)} placeholder="Separate with commas, for example: printers, electrical" /></label>
          <label style={{ gridColumn: '1 / -1' }}>Notes for the technician<textarea rows={3} maxLength={4000} value={form.description} onChange={(e) => set('description', e.target.value)} /></label>
        </div>
        {form.agreement_id && <p className="muted">Response and fix targets come from the agreement.</p>}
        <ErrorNotice message={error} />
        <div className="form-actions">
          <button disabled={busy} aria-busy={busy} className="primary">{busy ? 'Saving…' : job ? 'Save' : 'Create job'}</button>
          <button type="button" onClick={onClose}>Cancel</button>
        </div>
      </form>
    </Modal>
  );
}

// Book a job with a technician. Shows who fits best on that day, and asks before
// booking over a clash (another job, time off, missing skills, outside hours).
export function ScheduleModal({ job, technicians, date, techId, time, onClose, onSaved }: {
  job: any; technicians: any[]; date?: string; techId?: string; time?: string; onClose: () => void; onSaved: (result: any) => void;
}) {
  const active = technicians.filter((row) => row.active);
  const manager = !!useAccount()?.isManager;
  // Set when the server refuses a booking because the technician lacks a required certificate
  const [certBlock, setCertBlock] = useState('');
  const [overrideReason, setOverrideReason] = useState('');
  const [form, setForm] = useState({
    tech: techId || job.technician_id || '',
    date: date || job.date || job.window_date || today(),
    time: time || job.start_time || job.window_from || '',
    minutes: String(job.estimated_minutes || 60)
  });
  const [ideas, setIdeas] = useState<any[] | null>(null);
  const [warnings, setWarnings] = useState<any[]>([]);
  const [error, setError] = useState('');
  const set = (key: string, value: string) => {
    setWarnings([]);
    setCertBlock('');
    setForm((current) => ({ ...current, [key]: value }));
  };

  useEffect(() => {
    if (!form.date) return;
    setIdeas(null);
    // Ranked by rules: certificates, skills, parts in the van, free time and distance
    rpc('field', 'suggest_best', { p_job: job.id, p_date: form.date }).then((rows: any[]) => {
      setIdeas(rows);
      // Start with the best fit and their first free slot
      setForm((current) => {
        if (current.tech) return current;
        const best = rows.find((row) => !row.blocked && row.first_free);
        return best ? { ...current, tech: best.technician_id, time: current.time || best.first_free } : current;
      });
    }).catch(() => setIdeas([]));
  }, [form.date]);

  const { busy, run } = useSubmit();
  const book = (force: boolean, uncertified = false) => run(async () => {
    try {
      const args = { p_job: job.id, p_tech: form.tech, p_date: form.date, p_time: form.time, p_minutes: Number(form.minutes) || null, p_force: force };
      const result = uncertified
        ? await rpc('field', 'schedule_job_uncertified', { ...args, p_reason: overrideReason })
        : await rpc('field', 'schedule_job', args);
      if (!result.saved) {
        setWarnings(result.warnings || []);
        return;
      }
      const name = active.find((row) => row.id === form.tech)?.display_name || 'the technician';
      toast.success('Job booked', { detail: `${job.number} with ${name}, ${dayName(form.date, 'short')} at ${clock(form.time)}` });
      await onSaved(result.job);
      onClose();
    } catch (err: any) {
      if (/has no valid .* for this job/.test(err.message || '')) {
        setCertBlock(err.message);
        setError('');
      } else {
        setError(err.message);
      }
    }
  });

  const submit = (event: FormEvent) => {
    event.preventDefault();
    if (!form.tech) return setError('Choose a technician');
    if (!form.time) return setError('Choose a start time');
    setError('');
    book(false);
  };

  const ideaFor = (id: string) => (ideas || []).find((row) => row.technician_id === id);
  const sorted = ideas ? ideas.map((idea) => active.find((row) => row.id === idea.technician_id)).filter(Boolean) : active;

  return (
    <Modal title={`Book ${job.number}`} onClose={onClose}>
      <form onSubmit={submit}>
        <p className="muted" style={{ marginTop: 0 }}>{job.title} · {job.customer_name}</p>
        <div className="form-grid">
          <label>Day<input type="date" required value={form.date} onChange={(e) => set('date', e.target.value)} /></label>
          <label>Start<input type="time" required value={form.time} onChange={(e) => set('time', e.target.value)} /></label>
          <label>Length (minutes)<input type="number" min="15" max="1440" step="15" value={form.minutes} onChange={(e) => set('minutes', e.target.value)} /></label>
        </div>
        <fieldset style={{ border: 0, padding: 0, margin: '16px 0 0' }}>
          <legend style={{ fontWeight: 600, marginBottom: 8 }}>Technician</legend>
          {active.length === 0 ? (
            <p className="muted">Add a technician in Settings first.</p>
          ) : (
            <div className={fs.picks}>
              {sorted.map((tech: any, index: number) => {
                const idea = ideaFor(tech.id);
                const notes = idea ? [
                  idea.away ? idea.away : idea.first_free ? `Free from ${clock(idea.first_free)}` : 'No free slot that day',
                  idea.away ? null : `${duration(idea.free_minutes)} open`,
                  idea.cert_missing?.length ? `No valid ${idea.cert_missing.join(', ')}` : null,
                  idea.missing_count ? `Missing ${idea.missing.join(', ')}` : idea.matched ? 'Has the skills' : null,
                  idea.parts_missing ? `${idea.parts_missing} ${idea.parts_missing === 1 ? 'part' : 'parts'} not in the van`
                    : idea.parts_needed ? 'Parts in the van' : null,
                  idea.distance_km !== null && idea.distance_km !== undefined ? `${Number(idea.distance_km).toFixed(1)} km away` : null
                ].filter(Boolean).join(' · ') : (tech.skills || []).join(', ');
                return (
                  <button key={tech.id} type="button" className={fs.pick} aria-pressed={form.tech === tech.id}
                    onClick={() => setForm((current) => ({ ...current, tech: tech.id, time: current.time || idea?.first_free || '' }))}>
                    <Glyph d={GLYPHS.van} size={18} />
                    <span className={fs.pickInfo}><strong>{tech.display_name}</strong><span>{notes}</span></span>
                    {idea?.best && ideas && ideas.length > 1 && <span className={`${fs.pill} ${fs.slaOk}`}>Best fit</span>}
                    {idea?.cert_missing?.length > 0 && <span className={`${fs.pill} ${fs.slaBad}`}>Not certified</span>}
                  </button>
                );
              })}
            </div>
          )}
        </fieldset>
        {warnings.length > 0 && (
          <div style={{ marginTop: 16 }} role="alert">
            <strong>Before you book, check this:</strong>
            <ul className={fs.warnings} style={{ marginTop: 8 }}>
              {warnings.map((row, index) => <li key={index}>{row.message}</li>)}
            </ul>
          </div>
        )}
        {certBlock && (
          <div style={{ marginTop: 16, display: 'grid', gap: 8 }} role="alert">
            <strong>{certBlock}</strong>
            {manager && (
              <label>Book anyway, because… (saved on the job)
                <input value={overrideReason} maxLength={200} onChange={(e) => setOverrideReason(e.target.value)} placeholder="For example: working under a certified supervisor" />
              </label>
            )}
          </div>
        )}
        <ErrorNotice message={error} />
        <div className="form-actions">
          {certBlock && manager
            ? <button type="button" className="primary" disabled={busy || overrideReason.trim().length < 5} aria-busy={busy} onClick={() => book(true, true)}>{busy ? 'Booking…' : 'Book without the certificate'}</button>
            : warnings.length > 0
            ? <button type="button" className="primary" disabled={busy} aria-busy={busy} onClick={() => book(true)}>{busy ? 'Booking…' : 'Book anyway'}</button>
            : <button className="primary" disabled={busy || !active.length} aria-busy={busy}>{busy ? 'Booking…' : 'Book job'}</button>}
          <button type="button" onClick={onClose}>Cancel</button>
        </div>
      </form>
    </Modal>
  );
}

// "On my way", with a rough arrival time the customer can be told
// offline: from My day, where the step is saved on the phone first and sent when there is signal.
// onSaved then gets { queued: true, status } instead of the full job.
export function TravelModal({ job, onClose, onSaved, offline }: { job: any; onClose: () => void; onSaved: (result: any) => void; offline?: boolean }) {
  const [eta, setEta] = useState('20');
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const submit = (event: FormEvent) => {
    event.preventDefault();
    return run(async () => {
      try {
        if (offline) {
          await queueField(job.id, 'status', { status: 'travelling', data: { eta_minutes: eta }, base_technician: job.technician_id || '' }, `On my way to ${job.number}`);
          const queued = typeof navigator !== 'undefined' && navigator.onLine === false;
          toast.success('On your way', { detail: queued ? 'Saved on this phone. It sends when you’re back online.' : eta ? `Arriving in about ${eta} minutes` : job.title });
          await onSaved({ queued: true, status: 'travelling' });
          onClose();
          return;
        }
        const result = await rpc('field', 'set_status', { p_job: job.id, p_status: 'travelling', p_data: { eta_minutes: eta } });
        toast.success('On your way', { detail: eta ? `Arriving in about ${eta} minutes` : job.title });
        await onSaved(result);
        onClose();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };
  return (
    <Modal title="On my way" onClose={onClose}>
      <form onSubmit={submit}>
        <p className="muted" style={{ marginTop: 0 }}>{job.customer_name}{job.site_address ? ` · ${job.site_address}` : ''}</p>
        <fieldset style={{ border: 0, padding: 0, margin: 0 }}>
          <legend style={{ fontWeight: 600, marginBottom: 8 }}>Arriving in about</legend>
          <div className={fs.chips}>
            {['10', '20', '30', '45', '60'].map((value) => (
              <button key={value} type="button" aria-pressed={eta === value} onClick={() => setEta(value)}>{value} min</button>
            ))}
            <button type="button" aria-pressed={eta === ''} onClick={() => setEta('')}>Not sure</button>
          </div>
        </fieldset>
        <ErrorNotice message={error} />
        <div className="form-actions">
          <button className="primary" disabled={busy} aria-busy={busy}>{busy ? 'Saving…' : 'I’m on my way'}</button>
          <button type="button" onClick={onClose}>Cancel</button>
        </div>
      </form>
    </Modal>
  );
}

// Close the visit: time spent, what was done, and whether someone needs to come back
export function CompleteModal({ job, onClose, onSaved, offline }: { job: any; onClose: () => void; onSaved: (result: any) => void; offline?: boolean }) {
  const sinceArrival = job.arrived_at ? Math.max(1, Math.ceil((Date.now() - new Date(job.arrived_at).getTime()) / 60000)) : null;
  const [form, setForm] = useState({
    labour_minutes: String(job.labour_minutes ?? sinceArrival ?? job.estimated_minutes ?? 60),
    work_summary: blank(job.work_summary),
    needs_return: false,
    return_note: ''
  });
  const [error, setError] = useState('');
  const left = (job.checklist || []).filter((row: any) => !row.done).length;
  const { busy, run } = useSubmit();
  const submit = (event: FormEvent) => {
    event.preventDefault();
    return run(async () => {
      try {
        if (offline) {
          // The summary goes as its own change, checked against the office's version, so completing
          // a job never overwrites what the office wrote while the phone was offline
          if (form.work_summary !== blank(job.work_summary)) {
            await queueField(job.id, 'work', { fields: { work_summary: { base: blank(job.work_summary), value: form.work_summary } } }, `Summary on ${job.number}`);
          }
          const { work_summary: _summary, ...rest } = form;
          await queueField(job.id, 'status', { status: 'completed', data: rest, base_technician: job.technician_id || '' }, `Complete ${job.number}`);
          const queued = typeof navigator !== 'undefined' && navigator.onLine === false;
          toast.success(form.needs_return ? 'Job completed, return visit added' : 'Job completed', {
            detail: queued ? 'Saved on this phone. It sends when you’re back online.' : 'Labour and parts go on the invoice if billing is on.'
          });
          await onSaved({ queued: true, status: 'completed' });
          onClose();
          return;
        }
        const result = await rpc('field', 'set_status', { p_job: job.id, p_status: 'completed', p_data: form });
        const invoice = result.invoice ? `Invoice ${result.invoice.number} drafted` : result.invoice_note || undefined;
        toast.success(form.needs_return ? 'Job completed, return visit added' : 'Job completed', { detail: invoice });
        await onSaved(result);
        onClose();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };
  return (
    <Modal title={`Complete ${job.number}`} onClose={onClose}>
      <form onSubmit={submit}>
        {left > 0 && <div className={`${fs.callout} ${fs.calloutWarn}`} style={{ marginBottom: 12 }}>{left} checklist {left === 1 ? 'step is' : 'steps are'} not ticked yet.</div>}
        <div className="form-grid">
          <label>Time spent (minutes)<input type="number" min="0" max="10080" required value={form.labour_minutes} onChange={(e) => setForm({ ...form, labour_minutes: e.target.value })} /></label>
          <label style={{ gridColumn: '1 / -1' }}>What was done<textarea rows={3} maxLength={4000} value={form.work_summary} onChange={(e) => setForm({ ...form, work_summary: e.target.value })} placeholder="The customer sees this on their visit summary" /></label>
          <label className={fs.inlineCheck} style={{ gridColumn: '1 / -1' }}>
            <input type="checkbox" checked={form.needs_return} onChange={(e) => setForm({ ...form, needs_return: e.target.checked })} /> Someone needs to come back
          </label>
          {form.needs_return && (
            <label style={{ gridColumn: '1 / -1' }}>What the return visit is for<input maxLength={4000} value={form.return_note} onChange={(e) => setForm({ ...form, return_note: e.target.value })} placeholder="e.g. fit the part on order" /></label>
          )}
        </div>
        <p className="muted">Labour and parts go on a draft invoice if billing is switched on.</p>
        <ErrorNotice message={error} />
        <div className="form-actions">
          <button className="primary" disabled={busy} aria-busy={busy}>{busy ? 'Saving…' : 'Complete job'}</button>
          <button type="button" onClick={onClose}>Cancel</button>
        </div>
      </form>
    </Modal>
  );
}

export function CancelModal({ job, onClose, onSaved }: { job: any; onClose: () => void; onSaved: (result: any) => void }) {
  const [reason, setReason] = useState('');
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const submit = (event: FormEvent) => {
    event.preventDefault();
    return run(async () => {
      try {
        const result = await rpc('field', 'cancel_job', { p_job: job.id, p_reason: reason });
        toast.success('Job cancelled', { detail: `${job.number} ${job.title}` });
        await onSaved(result);
        onClose();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };
  return (
    <Modal title={`Cancel ${job.number}?`} onClose={onClose}>
      <form onSubmit={submit}>
        <p className="muted" style={{ marginTop: 0 }}>The job stays in the list as cancelled. This can’t be undone.</p>
        <label>Reason (optional)<input maxLength={500} value={reason} onChange={(e) => setReason(e.target.value)} placeholder="e.g. customer fixed it themselves" /></label>
        <ErrorNotice message={error} />
        <div className="form-actions">
          <button className="danger primary" disabled={busy} aria-busy={busy}>{busy ? 'Cancelling…' : 'Cancel job'}</button>
          <button type="button" onClick={onClose}>Keep job</button>
        </div>
      </form>
    </Modal>
  );
}
