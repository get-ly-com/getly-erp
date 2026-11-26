import { FormEvent, useEffect, useState } from 'react';
import Modal from '@/components/Modal';
import { toast } from '@/components/Toast';
import { api, today } from '@/lib/api';
import { rpc } from '@/lib/db';
import { RECOMMEND, WORK_MODES, WORK_TYPES } from '@/lib/people';
import useSubmit from '@/lib/useSubmit';
import s from '@/styles/people.module.css';
import { confirmDialog } from '@/components/ConfirmDialog';

const blank = (value: any) => (value === null || value === undefined ? '' : String(value));

// Departments and team members for the pickers, loaded once per page
export function useHrLookups() {
  const [departments, setDepartments] = useState<any[]>([]);
  const [members, setMembers] = useState<any[]>([]);
  useEffect(() => {
    api.get('/api/hr/departments').then(setDepartments).catch(() => setDepartments([]));
    api.get('/api/team').then((team) => setMembers(team.members || [])).catch(() => setMembers([]));
  }, []);
  return { departments, members };
}

export const memberName = (member: any) => member?.full_name || member?.name || member?.email || 'Team member';

export function JobForm({ job, onClose, onSaved }: { job?: any; onClose: () => void; onSaved: (job: any) => void }) {
  const { departments, members } = useHrLookups();
  const [form, setForm] = useState({
    title: blank(job?.title), department_id: blank(job?.department_id), location: blank(job?.location),
    employment_type: job?.employment_type || 'full_time', work_mode: job?.work_mode || 'on_site', salary_text: blank(job?.salary_text),
    openings: blank(job?.openings || 1), hiring_manager_id: blank(job?.hiring_manager_id), description: blank(job?.description)
  });
  const [error, setError] = useState('');
  const set = (field: string, value: string) => setForm({ ...form, [field]: value });
  const { busy, run } = useSubmit();
  const submit = (event: FormEvent) => {
    event.preventDefault();
    return run(async () => {
      try {
        const saved = await rpc('hr', 'save_job', { p_job: job?.id || null, p_data: form });
        toast.success(job ? 'Job saved' : 'Job added', { detail: job ? form.title : 'It stays a draft until you open it.' });
        onSaved(saved);
      } catch (err: any) {
        setError(err.message);
      }
    });
  };
  return (
    <Modal title={job ? 'Edit job' : 'New job'} onClose={onClose}>
      <form onSubmit={submit}>
        <div className="form-grid">
          <label style={{ gridColumn: '1 / -1' }}>Job title<input required maxLength={120} value={form.title} onChange={(e) => set('title', e.target.value)} /></label>
          <label>Department
            <select value={form.department_id} onChange={(e) => set('department_id', e.target.value)}>
              <option value="">None</option>
              {departments.map((row) => <option key={row.id} value={row.id}>{row.name}</option>)}
            </select>
          </label>
          <label>Location<input maxLength={120} placeholder="Riyadh" value={form.location} onChange={(e) => set('location', e.target.value)} /></label>
          <label>Type
            <select value={form.employment_type} onChange={(e) => set('employment_type', e.target.value)}>
              {Object.entries(WORK_TYPES).map(([key, label]) => <option key={key} value={key}>{label}</option>)}
            </select>
          </label>
          <label>Where they work
            <select value={form.work_mode} onChange={(e) => set('work_mode', e.target.value)}>
              {Object.entries(WORK_MODES).map(([key, label]) => <option key={key} value={key}>{label}</option>)}
            </select>
          </label>
          <label>Pay shown on the careers page<input maxLength={120} placeholder="SAR 9,000 to 11,000 a month" value={form.salary_text} onChange={(e) => set('salary_text', e.target.value)} /></label>
          <label>People to hire<input type="number" min="1" max="500" value={form.openings} onChange={(e) => set('openings', e.target.value)} /></label>
          <label>Hiring manager
            <select value={form.hiring_manager_id} onChange={(e) => set('hiring_manager_id', e.target.value)}>
              <option value="">None</option>
              {members.map((member) => <option key={member.user_id} value={member.user_id}>{memberName(member)}</option>)}
            </select>
          </label>
        </div>
        <label style={{ marginTop: 12 }}>About the job<textarea rows={8} maxLength={10000} value={form.description} onChange={(e) => set('description', e.target.value)}
          placeholder="What they will do, what you are looking for, and what you offer." /></label>
        {error && <p className="error">{error}</p>}
        <div className="form-actions">
          <button className="primary" disabled={busy}>{job ? 'Save' : 'Add job'}</button>
          <button type="button" onClick={onClose}>Cancel</button>
        </div>
      </form>
    </Modal>
  );
}

export function CareersForm({ careers, company, onClose, onSaved }: { careers: any; company: string; onClose: () => void; onSaved: () => void }) {
  const suggested = (company || 'careers').toLowerCase().replace(/\(demo\)/g, '').replace(/[^a-z0-9]+/g, '-').replace(/^-+|-+$/g, '').slice(0, 40) || 'careers';
  const [form, setForm] = useState({ slug: careers?.slug || suggested, intro: blank(careers?.intro), is_on: careers?.is_on ?? true });
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const submit = (event: FormEvent) => {
    event.preventDefault();
    return run(async () => {
      try {
        await rpc('hr', 'save_careers', { p_data: form });
        toast.success('Careers page saved', { detail: form.is_on ? `Open jobs show at /careers/${form.slug}` : 'It is switched off.' });
        onSaved();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };
  return (
    <Modal title="Careers page" onClose={onClose}>
      <form onSubmit={submit}>
        <label>Web address
          <div style={{ display: 'flex', alignItems: 'center', gap: 6 }}>
            <span className="muted small">/careers/</span>
            <input required minLength={3} maxLength={40} pattern="[a-z0-9][a-z0-9-]{1,38}[a-z0-9]" value={form.slug}
              onChange={(e) => setForm({ ...form, slug: e.target.value.toLowerCase() })} />
          </div>
        </label>
        <label style={{ marginTop: 12 }}>A few words about working with you
          <textarea rows={4} maxLength={2000} value={form.intro} onChange={(e) => setForm({ ...form, intro: e.target.value })} />
        </label>
        <label className={s.check} style={{ marginTop: 12 }}>
          <input type="checkbox" checked={form.is_on} onChange={(e) => setForm({ ...form, is_on: e.target.checked })} /> Show the careers page
        </label>
        <p className="muted small">Anyone with the link can see your open jobs and apply. Applications come to Recruitment and you get an alert.</p>
        {error && <p className="error">{error}</p>}
        <div className="form-actions">
          <button className="primary" disabled={busy}>Save</button>
          <button type="button" onClick={onClose}>Cancel</button>
        </div>
      </form>
    </Modal>
  );
}

export function TemplateForm({ template, starter, onClose, onSaved }: { template?: any; starter: string; onClose: () => void; onSaved: () => void }) {
  const [form, setForm] = useState({ name: blank(template?.name), body: template?.body || starter });
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const submit = (event: FormEvent) => {
    event.preventDefault();
    return run(async () => {
      try {
        await rpc('hr', 'save_offer_template', { p_template: template?.id || null, p_name: form.name, p_body: form.body });
        toast.success('Template saved', { detail: form.name });
        onSaved();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };
  const remove = () => run(async () => {
    if (!template || !(await confirmDialog(`Delete the ${template.name} template?`))) return;
    try {
      await rpc('hr', 'delete_offer_template', { p_template: template.id });
      toast.success('Template deleted', { detail: template.name });
      onSaved();
    } catch (err: any) {
      setError(err.message);
    }
  });
  return (
    <Modal title={template ? 'Edit offer letter' : 'New offer letter'} onClose={onClose}>
      <form onSubmit={submit}>
        <label>Name<input required maxLength={80} value={form.name} onChange={(e) => setForm({ ...form, name: e.target.value })} /></label>
        <label style={{ marginTop: 12 }}>Letter<textarea rows={14} required maxLength={20000} value={form.body} onChange={(e) => setForm({ ...form, body: e.target.value })} /></label>
        <p className="muted small">
          These fill in by themselves: {'{{today}} {{candidate_name}} {{job_title}} {{company}} {{start_date}} {{pay}} {{employment_type}} {{location}} {{department}} {{hiring_manager}}'}
        </p>
        {error && <p className="error">{error}</p>}
        <div className="form-actions">
          <button className="primary" disabled={busy}>Save</button>
          <button type="button" onClick={onClose}>Cancel</button>
          {template && <button type="button" className="danger" disabled={busy} onClick={remove}>Delete</button>}
        </div>
      </form>
    </Modal>
  );
}

export function ApplicantForm({ jobId, onClose, onSaved }: { jobId: string; onClose: () => void; onSaved: () => void }) {
  const [form, setForm] = useState({ full_name: '', email: '', phone: '', cv_url: '', cover_note: '', source: 'added' });
  const [error, setError] = useState('');
  const set = (field: string, value: string) => setForm({ ...form, [field]: value });
  const { busy, run } = useSubmit();
  const submit = (event: FormEvent) => {
    event.preventDefault();
    return run(async () => {
      try {
        await rpc('hr', 'add_applicant', { p_job: jobId, p_data: form });
        toast.success('Applicant added', { detail: form.full_name });
        onSaved();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };
  return (
    <Modal title="Add an applicant" onClose={onClose}>
      <form onSubmit={submit}>
        <div className="form-grid">
          <label>Name<input required maxLength={200} value={form.full_name} onChange={(e) => set('full_name', e.target.value)} /></label>
          <label>Email<input type="email" required maxLength={254} value={form.email} onChange={(e) => set('email', e.target.value)} /></label>
          <label>Phone<input maxLength={40} value={form.phone} onChange={(e) => set('phone', e.target.value)} /></label>
          <label>How they came
            <select value={form.source} onChange={(e) => set('source', e.target.value)}>
              <option value="added">Added by us</option>
              <option value="referral">Referral</option>
            </select>
          </label>
          <label style={{ gridColumn: '1 / -1' }}>Link to their CV<input type="url" maxLength={500} placeholder="https://" value={form.cv_url} onChange={(e) => set('cv_url', e.target.value)} /></label>
        </div>
        <label style={{ marginTop: 12 }}>Notes<textarea rows={3} maxLength={4000} value={form.cover_note} onChange={(e) => set('cover_note', e.target.value)} /></label>
        {error && <p className="error">{error}</p>}
        <div className="form-actions">
          <button className="primary" disabled={busy}>Add</button>
          <button type="button" onClick={onClose}>Cancel</button>
        </div>
      </form>
    </Modal>
  );
}

export function InterviewForm({ applicantId, onClose, onSaved }: { applicantId: string; onClose: () => void; onSaved: () => void }) {
  const { members } = useHrLookups();
  const [form, setForm] = useState({ date: today(), time: '10:00', duration_minutes: '45', kind: 'video', location: '', interviewer_ids: [] as string[] });
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const toggle = (id: string) => setForm({ ...form, interviewer_ids: form.interviewer_ids.includes(id) ? form.interviewer_ids.filter((x) => x !== id) : [...form.interviewer_ids, id] });
  const submit = (event: FormEvent) => {
    event.preventDefault();
    return run(async () => {
      try {
        const result = await rpc('hr', 'schedule_interview', { p_applicant: applicantId, p_data: form });
        if (form.kind === 'video' && !result.meeting_id) {
          toast.info('Interview booked', { detail: `No video room was made in Scheduler (${result.meeting_problem || 'not available'}). Add a link in the place field.` });
        } else {
          toast.success('Interview booked', { detail: result.room_url ? 'A video room is ready in Scheduler.' : 'Interviewers get an alert.' });
        }
        onSaved();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };
  return (
    <Modal title="Book an interview" onClose={onClose}>
      <form onSubmit={submit}>
        <div className="form-grid">
          <label>Date<input type="date" required value={form.date} onChange={(e) => setForm({ ...form, date: e.target.value })} /></label>
          <label>Time<input type="time" required value={form.time} onChange={(e) => setForm({ ...form, time: e.target.value })} /></label>
          <label>Minutes<input type="number" min="10" max="480" required value={form.duration_minutes} onChange={(e) => setForm({ ...form, duration_minutes: e.target.value })} /></label>
          <label>How
            <select value={form.kind} onChange={(e) => setForm({ ...form, kind: e.target.value })}>
              <option value="video">Video (makes a Scheduler meeting)</option>
              <option value="phone">Phone</option>
              <option value="on_site">In person</option>
            </select>
          </label>
          <label style={{ gridColumn: '1 / -1' }}>{form.kind === 'phone' ? 'Phone number' : form.kind === 'on_site' ? 'Address or room' : 'Notes or another link'}
            <input maxLength={300} value={form.location} onChange={(e) => setForm({ ...form, location: e.target.value })} /></label>
        </div>
        <fieldset style={{ border: 0, padding: 0, margin: '12px 0 0' }}>
          <legend className="small">Interviewers</legend>
          <div style={{ display: 'grid', gap: 6, marginTop: 6 }}>
            {members.map((member) => (
              <label key={member.user_id} className={s.check}>
                <input type="checkbox" checked={form.interviewer_ids.includes(member.user_id)} onChange={() => toggle(member.user_id)} /> {memberName(member)}
              </label>
            ))}
          </div>
        </fieldset>
        <p className="muted small">The time is in your Scheduler time zone. Interviewers can see this applicant and add a scorecard.</p>
        {error && <p className="error">{error}</p>}
        <div className="form-actions">
          <button className="primary" disabled={busy}>Book</button>
          <button type="button" onClick={onClose}>Cancel</button>
        </div>
      </form>
    </Modal>
  );
}

const CRITERIA = ['Skills for the job', 'Experience', 'Communication', 'Team fit'];

export function ScorecardForm({ applicantId, interviews, mine, onClose, onSaved }: {
  applicantId: string; interviews: any[]; mine?: any; onClose: () => void; onSaved: () => void;
}) {
  const [form, setForm] = useState<any>({
    interview_id: blank(mine?.interview_id || interviews.find((row) => row.status !== 'cancelled')?.id),
    ratings: mine?.ratings || {}, overall: mine?.overall || 0, recommendation: mine?.recommendation || '', notes: blank(mine?.notes)
  });
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const submit = (event: FormEvent) => {
    event.preventDefault();
    return run(async () => {
      try {
        await rpc('hr', 'save_scorecard', { p_applicant: applicantId, p_data: form });
        toast.success('Scorecard saved');
        onSaved();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };
  const Stars = ({ value, onPick, label }: { value: number; onPick: (n: number) => void; label: string }) => (
    <span className={s.stars} role="group" aria-label={label}>
      {[1, 2, 3, 4, 5].map((n) => (
        <button key={n} type="button" className="small" aria-pressed={value === n} onClick={() => onPick(n)}>{n}</button>
      ))}
    </span>
  );
  return (
    <Modal title="Scorecard" onClose={onClose}>
      <form onSubmit={submit}>
        {interviews.length > 0 && (
          <label>For the interview
            <select value={form.interview_id} onChange={(e) => setForm({ ...form, interview_id: e.target.value })}>
              <option value="">Not for a particular interview</option>
              {interviews.map((row) => <option key={row.id} value={row.id}>{new Date(row.starts_at).toLocaleString()}</option>)}
            </select>
          </label>
        )}
        <div style={{ display: 'grid', gap: 10, marginTop: 12 }}>
          {CRITERIA.map((name) => (
            <div key={name} style={{ display: 'flex', justifyContent: 'space-between', alignItems: 'center', gap: 12, flexWrap: 'wrap' }}>
              <span>{name}</span>
              <Stars label={name} value={form.ratings[name] || 0} onPick={(n) => setForm({ ...form, ratings: { ...form.ratings, [name]: n } })} />
            </div>
          ))}
          <div style={{ display: 'flex', justifyContent: 'space-between', alignItems: 'center', gap: 12, flexWrap: 'wrap' }}>
            <strong>Overall</strong>
            <Stars label="Overall" value={form.overall} onPick={(n) => setForm({ ...form, overall: n })} />
          </div>
        </div>
        <label style={{ marginTop: 12 }}>Would you hire them?
          <select required value={form.recommendation} onChange={(e) => setForm({ ...form, recommendation: e.target.value })}>
            <option value="">Choose</option>
            {Object.entries(RECOMMEND).map(([key, label]) => <option key={key} value={key}>{label}</option>)}
          </select>
        </label>
        <label style={{ marginTop: 12 }}>Notes<textarea rows={4} maxLength={4000} value={form.notes} onChange={(e) => setForm({ ...form, notes: e.target.value })} /></label>
        <p className="muted small">1 is weak and 5 is excellent. Others on the hiring team can read your scorecard.</p>
        {error && <p className="error">{error}</p>}
        <div className="form-actions">
          <button className="primary" disabled={busy || !form.overall}>Save scorecard</button>
          <button type="button" onClick={onClose}>Cancel</button>
        </div>
      </form>
    </Modal>
  );
}

export function OfferForm({ applicantId, templates, onClose, onSaved }: { applicantId: string; templates: any[]; onClose: () => void; onSaved: () => void }) {
  const [form, setForm] = useState({ template_id: '', pay_type: 'salary', pay_amount: '', start_date: '' });
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const submit = (event: FormEvent) => {
    event.preventDefault();
    return run(async () => {
      try {
        await rpc('hr', 'make_offer', { p_applicant: applicantId, p_data: form });
        toast.success('Offer letter written', { detail: 'Print it or copy it into an email, then mark it as sent.' });
        onSaved();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };
  return (
    <Modal title="Write an offer" onClose={onClose}>
      <form onSubmit={submit}>
        <div className="form-grid">
          <label style={{ gridColumn: '1 / -1' }}>Letter
            <select value={form.template_id} onChange={(e) => setForm({ ...form, template_id: e.target.value })}>
              <option value="">Standard offer letter</option>
              {templates.map((row) => <option key={row.id} value={row.id}>{row.name}</option>)}
            </select>
          </label>
          <label>Pay
            <select value={form.pay_type} onChange={(e) => setForm({ ...form, pay_type: e.target.value })}>
              <option value="salary">A year</option>
              <option value="hourly">An hour</option>
            </select>
          </label>
          <label>Amount<input type="number" required min="0.01" step="0.01" value={form.pay_amount} onChange={(e) => setForm({ ...form, pay_amount: e.target.value })} /></label>
          <label>Start date<input type="date" required value={form.start_date} onChange={(e) => setForm({ ...form, start_date: e.target.value })} /></label>
        </div>
        <p className="muted small">Writing a new offer withdraws any earlier one that wasn&apos;t answered. The pay and start date are used when you hire them.</p>
        {error && <p className="error">{error}</p>}
        <div className="form-actions">
          <button className="primary" disabled={busy}>Write offer</button>
          <button type="button" onClick={onClose}>Cancel</button>
        </div>
      </form>
    </Modal>
  );
}

export function HireForm({ detail, onClose, onSaved }: { detail: any; onClose: () => void; onSaved: (result: any) => void }) {
  const offer = (detail.offers || []).find((row: any) => ['accepted', 'sent', 'draft'].includes(row.status));
  const { departments } = useHrLookups();
  const [form, setForm] = useState({
    start_date: blank(offer?.start_date), pay_type: offer?.pay_type || 'salary', pay_amount: blank(offer?.pay_amount),
    job_title: blank(detail.job?.title), department_id: blank(detail.job?.department_id)
  });
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const submit = (event: FormEvent) => {
    event.preventDefault();
    return run(async () => {
      try {
        onSaved(await rpc('hr', 'hire_applicant', { p_applicant: detail.applicant.id, p_data: form }));
      } catch (err: any) {
        setError(err.message);
      }
    });
  };
  return (
    <Modal title={`Hire ${detail.applicant.full_name}`} onClose={onClose}>
      <form onSubmit={submit}>
        <div className="form-grid">
          <label>Job title<input required maxLength={120} value={form.job_title} onChange={(e) => setForm({ ...form, job_title: e.target.value })} /></label>
          <label>Department
            <select value={form.department_id} onChange={(e) => setForm({ ...form, department_id: e.target.value })}>
              <option value="">None</option>
              {departments.map((row) => <option key={row.id} value={row.id}>{row.name}</option>)}
            </select>
          </label>
          <label>Start date<input type="date" required value={form.start_date} onChange={(e) => setForm({ ...form, start_date: e.target.value })} /></label>
          <label>Pay
            <select value={form.pay_type} onChange={(e) => setForm({ ...form, pay_type: e.target.value })}>
              <option value="salary">Salary a year</option>
              <option value="hourly">An hour</option>
            </select>
          </label>
          <label>Amount<input type="number" required min="0" step="0.01" value={form.pay_amount} onChange={(e) => setForm({ ...form, pay_amount: e.target.value })} /></label>
        </div>
        <p className="muted small">This adds them to People with these details, ready for onboarding checklists and payroll.</p>
        {error && <p className="error">{error}</p>}
        <div className="form-actions">
          <button className="primary" disabled={busy}>Hire and add to People</button>
          <button type="button" onClick={onClose}>Cancel</button>
        </div>
      </form>
    </Modal>
  );
}
