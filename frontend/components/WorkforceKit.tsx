import { FormEvent, ReactNode, useEffect, useState } from 'react';
import Modal from '@/components/Modal';
import { toast } from '@/components/Toast';
import { api, getBaseCurrency, money } from '@/lib/api';
import { rows, rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import s from '@/styles/workforce.module.css';

// Shared by the Hiring pages: the words for each status, small display pieces and the forms.
// Every write goes through a workforce.* database function; lists are read straight from the
// tables (row level security decides what each person may see).

// ---------- Status words, with the badge colour from globals.css ----------

type StatusMap = Record<string, [string, string]>;

export const REQUEST_STATUS: StatusMap = {
  submitted: ['waiting', 'Waiting for approval'],
  approved: ['approved', 'Approved'],
  rejected: ['rejected', 'Sent back'],
  sourcing: ['in_progress', 'Finding people'],
  filled: ['done', 'Filled'],
  cancelled: ['cancelled', 'Cancelled']
};
export const CONTRACTOR_STATUS: StatusMap = {
  onboarding: ['pending', 'Onboarding'],
  active: ['active', 'Active'],
  inactive: ['inactive', 'Inactive']
};
export const ENGAGEMENT_STATUS: StatusMap = {
  planned: ['scheduled', 'Starting soon'],
  active: ['active', 'Active'],
  ended: ['closed', 'Ended'],
  cancelled: ['cancelled', 'Cancelled']
};
export const MILESTONE_STATUS: StatusMap = {
  open: ['open', 'Open'],
  submitted: ['waiting', 'Delivered, to review'],
  accepted: ['accepted', 'Accepted'],
  rejected: ['rejected', 'Sent back'],
  billed: ['paid', 'Billed']
};
export const TIMESHEET_STATUS: StatusMap = {
  submitted: ['waiting', 'To approve'],
  approved: ['approved', 'Approved'],
  rejected: ['rejected', 'Sent back'],
  billed: ['paid', 'Billed']
};
export const RISK_LEVEL: StatusMap = {
  low: ['low', 'Low risk'],
  medium: ['waiting', 'Medium risk'],
  high: ['overdue', 'High risk']
};

export function Pill({ map, status }: { map: StatusMap; status: string }) {
  const [tone, label] = map[status] || ['', status];
  return <span className={`badge ${tone}`}>{label}</span>;
}

// Candidate stages on the pipeline board, in order
export const STAGES = [
  { key: 'submitted', label: 'New', tone: 'var(--stage-1)' },
  { key: 'shortlisted', label: 'Shortlisted', tone: 'var(--stage-3)' },
  { key: 'selected', label: 'Hired', tone: 'var(--good)' },
  { key: 'declined', label: 'Declined', tone: 'var(--faint)' }
];

export const ONBOARDING_STEPS = [
  { key: 'nda_signed', label: 'NDA signed' },
  { key: 'tax_form', label: 'Tax form received' },
  { key: 'id_checked', label: 'ID checked' },
  { key: 'bank_details', label: 'Bank details on file' },
  { key: 'access_granted', label: 'Access to systems given' }
];
export const onboardingCount = (row: any) =>
  row ? ONBOARDING_STEPS.filter(({ key }) => (key === 'bank_details' ? String(row[key] || '').trim() !== '' : row[key] === true)).length : 0;

// ---------- Small display pieces ----------

export const perUnit = (unit: string) => (unit === 'day' ? '/day' : '/h');
export const rateText = (value: any, currency: string, unit: string) => `${money(value, currency || undefined)}${perUnit(unit)}`;
export const daysUntil = (date: string) => {
  if (!date) return 0;
  const end = new Date(`${date}T00:00:00`).getTime();
  const now = new Date();
  now.setHours(0, 0, 0, 0);
  return Math.round((end - now.getTime()) / 86400000);
};

export function Skills({ skills, max = 4 }: { skills?: string[] | null; max?: number }) {
  const list = skills || [];
  if (!list.length) return <span className="muted">—</span>;
  return (
    <span className={s.skills}>
      {list.slice(0, max).map((skill) => <span key={skill} className={s.skill}>{skill}</span>)}
      {list.length > max && <span className={s.skill}>+{list.length - max}</span>}
    </span>
  );
}

// A thin bar: part of a whole. Turns green when full, red when over (if overIsBad).
export function Meter({ value, total, label, left, right, overIsBad = true }: {
  value: number; total: number; label: string; left?: ReactNode; right?: ReactNode; overIsBad?: boolean;
}) {
  const pct = total > 0 ? Math.round((Number(value || 0) / total) * 100) : 0;
  const tone = pct > 100 && overIsBad ? s.over : pct >= 100 ? s.full : '';
  return (
    <div className={s.meter}>
      <div className={`${s.meterBar} ${tone}`} role="progressbar" aria-label={label} aria-valuemin={0} aria-valuemax={100} aria-valuenow={Math.min(pct, 100)}>
        <span style={{ width: `${Math.min(pct, 100)}%` }} />
      </div>
      {(left || right) && <span className={s.meterText}><span>{left}</span><span>{right}</span></span>}
    </div>
  );
}

// The public pages agencies and contractors open from a link. These live outside the app shell.
export const PORTAL_PATH = '/work/';
export const portalUrl = (token: string) =>
  `${typeof window === 'undefined' ? '' : window.location.origin}${PORTAL_PATH}${token}`;

export function CopyLink({ url, label }: { url: string; label: string }) {
  const copy = async () => {
    try {
      await navigator.clipboard.writeText(url);
      toast.success('Link copied');
    } catch {
      toast.error('Could not copy', { detail: 'Select the link and copy it yourself.' });
    }
  };
  return (
    <div className={s.linkBox}>
      <input readOnly aria-label={label} value={url} onFocus={(e) => e.target.select()} />
      <button type="button" onClick={copy}>Copy</button>
    </div>
  );
}

// ---------- Things to pick from: agencies, cost centers, departments, people ----------

export type Lookups = { vendors: any[]; costCenters: any[]; departments: any[]; people: any[]; ready: boolean };
const EMPTY: Lookups = { vendors: [], costCenters: [], departments: [], people: [], ready: false };
let lookups: Promise<Lookups> | null = null;
const list = (path: string) => api.get(path).then((data: any) => (Array.isArray(data) ? data : [])).catch(() => []);

export function useLookups() {
  const [value, setValue] = useState<Lookups>(EMPTY);
  useEffect(() => {
    if (!lookups) {
      lookups = Promise.all([
        list('/api/accounting/vendors'), list('/api/accounting/cost-centers'), list('/api/hr/departments'), list('/api/projects/people')
      ]).then(([vendors, costCenters, departments, people]) => ({ vendors, costCenters, departments, people, ready: true }));
    }
    let live = true;
    lookups.then((result) => live && setValue(result));
    return () => { live = false; };
  }, []);
  return value;
}

export const nameOf = (items: any[], id: string | null | undefined, key = 'id') =>
  (id && items.find((item) => item[key] === id)?.name) || '';

// ---------- Form helpers ----------

const blank = (value: any) => (value === null || value === undefined ? '' : String(value));
const skillsText = (skills?: string[] | null) => (skills || []).join(', ');
const skillsList = (text: string) => text.split(',').map((item) => item.trim()).filter(Boolean);
const full = { gridColumn: '1 / -1' };

function Actions({ busy, label, onClose }: { busy: boolean; label: string; onClose: () => void }) {
  return (
    <div className="form-actions">
      <button disabled={busy} className="primary">{busy ? 'Saving…' : label}</button>
      <button type="button" onClick={onClose}>Cancel</button>
    </div>
  );
}

// Asks for a short note before a decision. A note can be required (sending something back).
export function ReasonModal({ title, line, label = 'Note', placeholder, required, confirmLabel, danger, onConfirm, onClose }: {
  title: string; line?: ReactNode; label?: string; placeholder?: string; required?: boolean; confirmLabel: string; danger?: boolean;
  onConfirm: (note: string) => Promise<void>; onClose: () => void;
}) {
  const [note, setNote] = useState('');
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const submit = (event: FormEvent) => {
    event.preventDefault();
    return run(async () => {
      try {
        await onConfirm(note.trim());
        onClose();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };
  return (
    <Modal title={title} onClose={onClose}>
      <form onSubmit={submit}>
        {line && <p className="muted" style={{ marginTop: 0 }}>{line}</p>}
        <label>{label}{!required && <span className="muted"> (optional)</span>}
          <textarea rows={3} maxLength={1000} required={required} placeholder={placeholder} value={note} onChange={(e) => setNote(e.target.value)} />
        </label>
        {error && <p className="error">{error}</p>}
        <div className="form-actions">
          <button disabled={busy} className={danger ? 'danger' : 'primary'}>{confirmLabel}</button>
          <button type="button" onClick={onClose}>Cancel</button>
        </div>
      </form>
    </Modal>
  );
}

// ---------- Job request ----------

export function RequestForm({ request, onClose, onSaved }: { request?: any; onClose: () => void; onSaved: (id: string) => void }) {
  const { costCenters, departments } = useLookups();
  const [form, setForm] = useState({
    role: blank(request?.role),
    description: blank(request?.description),
    skills: skillsText(request?.skills),
    project: blank(request?.project),
    cost_center_id: blank(request?.cost_center_id),
    department_id: blank(request?.department_id),
    start_date: blank(request?.start_date),
    end_date: blank(request?.end_date),
    unit: request?.unit || 'hour',
    currency: request?.currency || getBaseCurrency(),
    budget: blank(request?.budget),
    max_rate: blank(request?.max_rate)
  });
  const [error, setError] = useState('');
  const set = (key: string, value: string) => setForm((current) => ({ ...current, [key]: value }));
  const { busy, run } = useSubmit();

  const submit = (event: FormEvent) => {
    event.preventDefault();
    return run(async () => {
      try {
        const id = await rpc<string>('workforce', 'save_request', {
          p_request: request?.id || null,
          p_data: { ...form, skills: skillsList(form.skills), currency: form.currency.toUpperCase() }
        });
        toast.success(request ? 'Request updated and sent for approval' : 'Request sent for approval', { detail: form.role });
        await onSaved(id);
        onClose();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };

  return (
    <Modal title={request ? `Edit ${request.request_number}` : 'New job request'} onClose={onClose}>
      <form onSubmit={submit}>
        <div className="form-grid">
          <label style={full}>Role you need<input required maxLength={100} placeholder="e.g. Warehouse associate" value={form.role} onChange={(e) => set('role', e.target.value)} /></label>
          <label style={full}>What they will do
            <textarea rows={3} maxLength={5000} placeholder="The work, the shift, anything an agency should know" value={form.description} onChange={(e) => set('description', e.target.value)} />
          </label>
          <label style={full}>Skills<input placeholder="Separate with commas: Forklift, RF scanner" value={form.skills} onChange={(e) => set('skills', e.target.value)} /></label>
          <label>Start<input type="date" required value={form.start_date} onChange={(e) => set('start_date', e.target.value)} /></label>
          <label>End<input type="date" required min={form.start_date || undefined} value={form.end_date} onChange={(e) => set('end_date', e.target.value)} /></label>
          <label>Paid by
            <select value={form.unit} onChange={(e) => set('unit', e.target.value)}>
              <option value="hour">The hour</option>
              <option value="day">The day</option>
            </select>
          </label>
          <label>Currency<input required maxLength={3} pattern="[A-Za-z]{3}" value={form.currency} onChange={(e) => set('currency', e.target.value)} /></label>
          <label>Total budget<input type="number" required min="0.01" step="0.01" value={form.budget} onChange={(e) => set('budget', e.target.value)} /></label>
          <label>Top rate {form.unit === 'day' ? 'a day' : 'an hour'} <span className="muted">(optional)</span>
            <input type="number" min="0.01" step="0.01" value={form.max_rate} onChange={(e) => set('max_rate', e.target.value)} />
          </label>
          <label>Cost center
            <select value={form.cost_center_id} onChange={(e) => set('cost_center_id', e.target.value)}>
              <option value="">None</option>
              {costCenters.map((row) => <option key={row.id} value={row.id}>{row.code ? `${row.code} · ` : ''}{row.name}</option>)}
            </select>
          </label>
          {departments.length > 0 && (
            <label>Department
              <select value={form.department_id} onChange={(e) => set('department_id', e.target.value)}>
                <option value="">None</option>
                {departments.map((row) => <option key={row.id} value={row.id}>{row.name}</option>)}
              </select>
            </label>
          )}
          <label>Project <span className="muted">(optional)</span><input maxLength={100} value={form.project} onChange={(e) => set('project', e.target.value)} /></label>
        </div>
        <p className="muted">{request ? 'Saving a change sends the request back for approval.' : 'An owner or admin approves it, then you can send it to agencies.'}</p>
        {error && <p className="error">{error}</p>}
        <Actions busy={busy} label={request ? 'Save and resend' : 'Send for approval'} onClose={onClose} />
      </form>
    </Modal>
  );
}

// ---------- Contractor ----------

export function ContractorForm({ contractor, onClose, onSaved }: { contractor?: any; onClose: () => void; onSaved: (id: string) => void }) {
  const { vendors } = useLookups();
  const [form, setForm] = useState({
    kind: contractor?.kind || 'individual',
    full_name: blank(contractor?.full_name),
    vendor_id: blank(contractor?.vendor_id),
    email: blank(contractor?.email),
    phone: blank(contractor?.phone),
    country: blank(contractor?.country),
    skills: skillsText(contractor?.skills),
    status: contractor?.status || 'onboarding',
    notes: blank(contractor?.notes)
  });
  const [error, setError] = useState('');
  const set = (key: string, value: string) => setForm((current) => ({ ...current, [key]: value }));
  const { busy, run } = useSubmit();

  const submit = (event: FormEvent) => {
    event.preventDefault();
    return run(async () => {
      try {
        const id = await rpc<string>('workforce', 'save_contractor', {
          p_contractor: contractor?.id || null,
          p_data: { ...form, skills: skillsList(form.skills), vendor_id: form.vendor_id || null }
        });
        toast.success(contractor ? 'Contractor saved' : 'Contractor added', { detail: contractor ? form.full_name : `${form.full_name} starts with an onboarding checklist` });
        await onSaved(id);
        onClose();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };

  return (
    <Modal title={contractor ? 'Edit contractor' : 'New contractor'} onClose={onClose}>
      <form onSubmit={submit}>
        <div className="form-grid">
          <label style={full}>Full name<input required maxLength={150} value={form.full_name} onChange={(e) => set('full_name', e.target.value)} /></label>
          <label>Works
            <select value={form.kind} onChange={(e) => set('kind', e.target.value)}>
              <option value="individual">On their own</option>
              <option value="agency">Through an agency</option>
            </select>
          </label>
          {form.kind === 'agency' ? (
            <label>Agency
              <select required value={form.vendor_id} onChange={(e) => set('vendor_id', e.target.value)}>
                <option value="">Choose…</option>
                {vendors.map((row) => <option key={row.id} value={row.id}>{row.name}</option>)}
              </select>
            </label>
          ) : (
            <label>Country<input maxLength={60} value={form.country} onChange={(e) => set('country', e.target.value)} /></label>
          )}
          <label>Email<input type="email" maxLength={200} value={form.email} onChange={(e) => set('email', e.target.value)} /></label>
          <label>Phone<input type="tel" maxLength={50} value={form.phone} onChange={(e) => set('phone', e.target.value)} /></label>
          {form.kind === 'agency' && <label>Country<input maxLength={60} value={form.country} onChange={(e) => set('country', e.target.value)} /></label>}
          {contractor && (
            <label>Status
              <select value={form.status} onChange={(e) => set('status', e.target.value)}>
                {Object.entries(CONTRACTOR_STATUS).map(([value, [, label]]) => <option key={value} value={value}>{label}</option>)}
              </select>
            </label>
          )}
          <label style={full}>Skills<input placeholder="Separate with commas" value={form.skills} onChange={(e) => set('skills', e.target.value)} /></label>
          <label style={full}>Notes<textarea rows={3} maxLength={5000} value={form.notes} onChange={(e) => set('notes', e.target.value)} /></label>
        </div>
        {form.kind === 'agency' && vendors.length === 0 && <p className="muted">Agencies are vendors in Accounting. Add the agency there first.</p>}
        {error && <p className="error">{error}</p>}
        <Actions busy={busy} label={contractor ? 'Save' : 'Add contractor'} onClose={onClose} />
      </form>
    </Modal>
  );
}

// ---------- Engagement ----------

export function EngagementForm({ engagement, contractorId, onClose, onSaved }: {
  engagement?: any; contractorId?: string; onClose: () => void; onSaved: (id: string) => void;
}) {
  const { costCenters, departments, people } = useLookups();
  const [contractors, setContractors] = useState<any[]>([]);
  const [cards, setCards] = useState<any[]>([]);
  const [contracts, setContracts] = useState<any>(null);
  const [form, setForm] = useState({
    contractor_id: blank(engagement?.contractor_id || contractorId),
    title: blank(engagement?.title),
    role: blank(engagement?.role),
    start_date: blank(engagement?.start_date),
    end_date: blank(engagement?.end_date),
    status: engagement?.status || 'active',
    billing: engagement?.billing || 'time',
    unit: engagement?.unit || 'hour',
    rate: engagement?.rate && Number(engagement.rate) > 0 ? String(engagement.rate) : '',
    hours_per_day: blank(engagement?.hours_per_day ?? 8),
    currency: engagement?.currency || getBaseCurrency(),
    budget: blank(engagement?.budget),
    manager_user_id: blank(engagement?.manager_user_id),
    cost_center_id: blank(engagement?.cost_center_id),
    department_id: blank(engagement?.department_id),
    project: blank(engagement?.project),
    contract_id: blank(engagement?.contract_id),
    document_url: blank(engagement?.document_url),
    scope: blank(engagement?.scope)
  });
  const [error, setError] = useState('');
  const set = (key: string, value: string) => setForm((current) => ({ ...current, [key]: value }));
  const { busy, run } = useSubmit();

  useEffect(() => {
    rows('workforce', 'contractors', (q) => q.neq('status', 'inactive').order('full_name')).then(setContractors).catch(() => setContractors([]));
    rows('workforce', 'rate_cards', (q) => q.eq('is_active', true)).then(setCards).catch(() => setCards([]));
    rpc('workforce', 'contracts').then(setContracts).catch(() => setContracts(null));
  }, []);

  // Picking a contractor fills the role and rate from their rate card, when those are still empty
  const pickContractor = (id: string) => setForm((current) => {
    const card = cards.find((row) => row.contractor_id === id && (!current.role || row.role === current.role));
    if (!card) return { ...current, contractor_id: id };
    return {
      ...current, contractor_id: id, role: current.role || card.role,
      unit: current.rate ? current.unit : card.unit, rate: current.rate || String(card.rate), currency: current.rate ? current.currency : card.currency
    };
  });

  const submit = (event: FormEvent) => {
    event.preventDefault();
    return run(async () => {
      try {
        const id = await rpc<string>('workforce', 'save_engagement', {
          p_engagement: engagement?.id || null,
          p_data: {
            ...form,
            currency: form.currency.toUpperCase(),
            rate: form.billing === 'milestones' && !form.rate ? 0 : form.rate,
            manager_user_id: form.manager_user_id || null,
            contract_id: form.contract_id || null
          }
        });
        toast.success(engagement ? 'Engagement saved' : 'Engagement created', { detail: form.title || form.role });
        await onSaved(id);
        onClose();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };

  const cardsFor = cards.filter((row) => row.contractor_id === form.contractor_id);

  return (
    <Modal title={engagement ? 'Edit engagement' : 'New engagement'} onClose={onClose}>
      <form onSubmit={submit}>
        <div className="form-grid">
          <label style={full}>Contractor
            <select required value={form.contractor_id} onChange={(e) => pickContractor(e.target.value)}>
              <option value="">Choose…</option>
              {contractors.map((row) => <option key={row.id} value={row.id}>{row.full_name}</option>)}
            </select>
          </label>
          <label>Role<input required maxLength={100} list="workforce-roles" value={form.role} onChange={(e) => set('role', e.target.value)} /></label>
          <datalist id="workforce-roles">{cardsFor.map((row) => <option key={row.id} value={row.role} />)}</datalist>
          <label>Title <span className="muted">(optional)</span><input maxLength={150} placeholder={form.role || 'Defaults to the role'} value={form.title} onChange={(e) => set('title', e.target.value)} /></label>
          <label>Start<input type="date" required value={form.start_date} onChange={(e) => set('start_date', e.target.value)} /></label>
          <label>End<input type="date" required min={form.start_date || undefined} value={form.end_date} onChange={(e) => set('end_date', e.target.value)} /></label>
          <label>Status
            <select value={form.status} onChange={(e) => set('status', e.target.value)}>
              {Object.entries(ENGAGEMENT_STATUS).map(([value, [, label]]) => <option key={value} value={value}>{label}</option>)}
            </select>
          </label>
          <label>Pay by
            <select value={form.billing} onChange={(e) => set('billing', e.target.value)}>
              <option value="time">Time worked</option>
              <option value="milestones">Milestones (fixed amounts)</option>
            </select>
          </label>
          <label>Rate per
            <select value={form.unit} onChange={(e) => set('unit', e.target.value)}>
              <option value="hour">Hour</option>
              <option value="day">Day</option>
            </select>
          </label>
          <label>Rate {form.billing === 'milestones' && <span className="muted">(optional)</span>}
            <input type="number" min="0" step="0.01" required={form.billing === 'time'} value={form.rate} onChange={(e) => set('rate', e.target.value)} />
          </label>
          {form.unit === 'day' && (
            <label>Hours in a day<input type="number" min="1" max="24" step="0.5" value={form.hours_per_day} onChange={(e) => set('hours_per_day', e.target.value)} /></label>
          )}
          <label>Currency<input required maxLength={3} pattern="[A-Za-z]{3}" value={form.currency} onChange={(e) => set('currency', e.target.value)} /></label>
          <label>Budget <span className="muted">(optional)</span><input type="number" min="0.01" step="0.01" value={form.budget} onChange={(e) => set('budget', e.target.value)} /></label>
          <label>Manager
            <select value={form.manager_user_id} onChange={(e) => set('manager_user_id', e.target.value)}>
              <option value="">{engagement ? 'Keep current' : 'Me'}</option>
              {people.map((row) => <option key={row.user_id} value={row.user_id}>{row.name || row.email}</option>)}
            </select>
          </label>
          <label>Cost center
            <select value={form.cost_center_id} onChange={(e) => set('cost_center_id', e.target.value)}>
              <option value="">None</option>
              {costCenters.map((row) => <option key={row.id} value={row.id}>{row.code ? `${row.code} · ` : ''}{row.name}</option>)}
            </select>
          </label>
          {departments.length > 0 && (
            <label>Department
              <select value={form.department_id} onChange={(e) => set('department_id', e.target.value)}>
                <option value="">None</option>
                {departments.map((row) => <option key={row.id} value={row.id}>{row.name}</option>)}
              </select>
            </label>
          )}
          <label>Project <span className="muted">(optional)</span><input maxLength={100} value={form.project} onChange={(e) => set('project', e.target.value)} /></label>
          {contracts?.available && contracts.contracts.length > 0 && (
            <label>Contract
              <select value={form.contract_id} onChange={(e) => set('contract_id', e.target.value)}>
                <option value="">None</option>
                {contracts.contracts.map((row: any) => <option key={row.id} value={row.id}>{row.number ? `${row.number} · ` : ''}{row.label}</option>)}
              </select>
            </label>
          )}
          <label style={full}>Signed agreement link <span className="muted">(optional)</span>
            <input type="url" maxLength={500} placeholder="https://" value={form.document_url} onChange={(e) => set('document_url', e.target.value)} />
          </label>
          <label style={full}>Scope of work<textarea rows={3} maxLength={5000} value={form.scope} onChange={(e) => set('scope', e.target.value)} /></label>
        </div>
        {error && <p className="error">{error}</p>}
        <Actions busy={busy} label={engagement ? 'Save' : 'Create engagement'} onClose={onClose} />
      </form>
    </Modal>
  );
}

// ---------- Milestone ----------

export function MilestoneForm({ engagementId, milestone, currency, onClose, onSaved }: {
  engagementId: string; milestone?: any; currency: string; onClose: () => void; onSaved: () => void;
}) {
  const [form, setForm] = useState({
    title: blank(milestone?.title),
    acceptance_criteria: blank(milestone?.acceptance_criteria),
    amount: blank(milestone?.amount),
    due_date: blank(milestone?.due_date)
  });
  const [error, setError] = useState('');
  const set = (key: string, value: string) => setForm((current) => ({ ...current, [key]: value }));
  const { busy, run } = useSubmit();

  const submit = (event: FormEvent) => {
    event.preventDefault();
    return run(async () => {
      try {
        await rpc('workforce', 'save_milestone', { p_milestone: milestone?.id || null, p_data: { ...form, engagement_id: engagementId } });
        toast.success(milestone ? 'Milestone saved' : 'Milestone added', { detail: `${form.title} · ${money(form.amount, currency)}` });
        await onSaved();
        onClose();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };

  return (
    <Modal title={milestone ? 'Edit milestone' : 'New milestone'} onClose={onClose}>
      <form onSubmit={submit}>
        <div className="form-grid">
          <label style={full}>What will be delivered<input required maxLength={150} value={form.title} onChange={(e) => set('title', e.target.value)} /></label>
          <label>Amount ({currency})<input type="number" required min="0.01" step="0.01" value={form.amount} onChange={(e) => set('amount', e.target.value)} /></label>
          <label>Due <span className="muted">(optional)</span><input type="date" value={form.due_date} onChange={(e) => set('due_date', e.target.value)} /></label>
          <label style={full}>How you will know it is done
            <textarea rows={3} maxLength={3000} placeholder="What you need to see before you accept it" value={form.acceptance_criteria} onChange={(e) => set('acceptance_criteria', e.target.value)} />
          </label>
        </div>
        {error && <p className="error">{error}</p>}
        <Actions busy={busy} label={milestone ? 'Save' : 'Add milestone'} onClose={onClose} />
      </form>
    </Modal>
  );
}

// ---------- Rate card ----------

export function RateCardForm({ contractorId, onClose, onSaved }: { contractorId?: string; onClose: () => void; onSaved: () => void }) {
  const [contractors, setContractors] = useState<any[]>([]);
  const [form, setForm] = useState({ contractor_id: contractorId || '', role: '', unit: 'hour', rate: '', currency: getBaseCurrency() });
  const [error, setError] = useState('');
  const set = (key: string, value: string) => setForm((current) => ({ ...current, [key]: value }));
  const { busy, run } = useSubmit();

  useEffect(() => {
    if (!contractorId) rows('workforce', 'contractors', (q) => q.neq('status', 'inactive').order('full_name')).then(setContractors).catch(() => setContractors([]));
  }, [contractorId]);

  const submit = (event: FormEvent) => {
    event.preventDefault();
    return run(async () => {
      try {
        const { contractor_id, ...data } = form;
        await rpc('workforce', 'save_rate_card', { p_contractor: contractor_id, p_data: { ...data, currency: data.currency.toUpperCase() } });
        toast.success('Rate saved', { detail: `${form.role} · ${rateText(form.rate, form.currency.toUpperCase(), form.unit)}` });
        await onSaved();
        onClose();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };

  return (
    <Modal title="New rate" onClose={onClose}>
      <form onSubmit={submit}>
        <div className="form-grid">
          {!contractorId && (
            <label style={full}>Contractor
              <select required value={form.contractor_id} onChange={(e) => set('contractor_id', e.target.value)}>
                <option value="">Choose…</option>
                {contractors.map((row) => <option key={row.id} value={row.id}>{row.full_name}</option>)}
              </select>
            </label>
          )}
          <label style={full}>Role<input required maxLength={100} placeholder="e.g. Delivery driver" value={form.role} onChange={(e) => set('role', e.target.value)} /></label>
          <label>Rate<input type="number" required min="0.01" step="0.01" value={form.rate} onChange={(e) => set('rate', e.target.value)} /></label>
          <label>Per
            <select value={form.unit} onChange={(e) => set('unit', e.target.value)}>
              <option value="hour">Hour</option>
              <option value="day">Day</option>
            </select>
          </label>
          <label>Currency<input required maxLength={3} pattern="[A-Za-z]{3}" value={form.currency} onChange={(e) => set('currency', e.target.value)} /></label>
        </div>
        <p className="muted">The agreed price for this person in this role. New engagements fill it in for you.</p>
        {error && <p className="error">{error}</p>}
        <Actions busy={busy} label="Save rate" onClose={onClose} />
      </form>
    </Modal>
  );
}
