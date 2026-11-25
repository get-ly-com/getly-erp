import { FormEvent, useEffect, useState } from 'react';
import Modal from '@/components/Modal';
import { toast } from '@/components/Toast';
import { api } from '@/lib/api';
import useSubmit from '@/lib/useSubmit';
import ps from '@/styles/projects.module.css';

// Shared by the Projects pages: the words for each status, the health pill and the project form.

export const STATUS_LABELS: Record<string, string> = {
  planned: 'Planned',
  active: 'Active',
  on_hold: 'On hold',
  done: 'Done',
  cancelled: 'Cancelled'
};

// Borrows the badge colours in globals.css
const STATUS_CLASS: Record<string, string> = {
  planned: 'scheduled',
  active: 'active',
  on_hold: 'waiting',
  done: 'done',
  cancelled: 'cancelled'
};

export const BILLING_LABELS: Record<string, string> = {
  time_materials: 'Hourly (time and materials)',
  fixed: 'Fixed price',
  non_billable: 'Not billed'
};

export const PRIORITY_LABELS: Record<string, string> = { low: 'Low', normal: 'Normal', high: 'High', urgent: 'Urgent' };

export const TIME_STATUS: Record<string, string> = {
  draft: 'Not sent',
  submitted: 'Waiting for approval',
  approved: 'Approved',
  rejected: 'Sent back'
};

const TIME_CLASS: Record<string, string> = { draft: 'new', submitted: 'waiting', approved: 'approved', rejected: 'rejected' };

export function ProjectStatus({ status }: { status: string }) {
  return <span className={`badge ${STATUS_CLASS[status] || ''}`}>{STATUS_LABELS[status] || status}</span>;
}

export function TimeStatus({ status }: { status: string }) {
  return <span className={`badge ${TIME_CLASS[status] || ''}`}>{TIME_STATUS[status] || status}</span>;
}

export function Health({ stats }: { stats?: any }) {
  if (!stats) return null;
  const HEALTH: Record<string, [string, string]> = {
    on_track: ['active', 'On track'],
    at_risk: ['waiting', 'At risk'],
    over_budget: ['overdue', 'Over budget'],
    done: ['done', 'Finished']
  };
  const [tone, label] = HEALTH[stats.health] || ['', stats.health];
  const why = (stats.health_reasons || []).join('. ');
  return <span className={`badge ${tone}`} title={why || undefined}>{label}{why && <span className="sr-only">: {why}</span>}</span>;
}

// Each stage borrows one of the five stage colours; the last (done) stage is always green
export const stageTone = (stage: any, index: number, total: number) =>
  stage?.is_done || index === total - 1 ? 'var(--good)' : `var(--stage-${(index % 4) + 1})`;

const initials = (name: string) => {
  const clean = (name || '?').split('@')[0].replace(/[._-]+/g, ' ').trim();
  const parts = clean.split(/\s+/).filter(Boolean);
  return ((parts[0]?.[0] || '?') + (parts[1]?.[0] || '')).toUpperCase();
};
const hue = (name: string) => Array.from(name || '').reduce((sum, ch) => (sum * 31 + ch.charCodeAt(0)) % 360, 7);

export function Avatar({ name, size = 24 }: { name: string; size?: number }) {
  return (
    <span className={ps.avatar} title={name} aria-label={name} role="img"
      style={{ width: size, height: size, fontSize: Math.round(size * 0.42), background: `hsl(${hue(name)} 55% 45%)` }}>
      {initials(name)}
    </span>
  );
}

// Up to three faces, then "+2"
export function Avatars({ names, size = 24 }: { names: string[]; size?: number }) {
  if (!names.length) return null;
  const shown = names.slice(0, 3);
  return (
    <span className={ps.avatars}>
      {shown.map((name) => <Avatar key={name} name={name} size={size} />)}
      {names.length > 3 && <span className={`${ps.avatar} ${ps.avatarMore}`} style={{ width: size, height: size }}>+{names.length - 3}</span>}
    </span>
  );
}

const FLAG = 'M5 21V4M5 4h11l-2 4 2 4H5';
export function PriorityFlag({ priority, showNormal }: { priority: string; showNormal?: boolean }) {
  if (priority === 'normal' && !showNormal) return null;
  return (
    <span className={`${ps.flag} ${ps[priority] || ''}`}>
      <svg width="12" height="12" viewBox="0 0 24 24" fill="none" stroke="currentColor" strokeWidth="2" strokeLinecap="round" strokeLinejoin="round" aria-hidden="true"><path d={FLAG} /></svg>
      {PRIORITY_LABELS[priority] || priority}
    </span>
  );
}

// A thin bar for how much of the work is done
export function Progress({ value, label, note }: { value: number; label: string; note?: string }) {
  const pct = Math.max(0, Math.min(100, Math.round(Number(value) || 0)));
  return (
    <div className={ps.meter}>
      <div className={ps.meterBar} role="progressbar" aria-label={label} aria-valuemin={0} aria-valuemax={100} aria-valuenow={pct} aria-valuetext={`${pct}% done`}>
        <span style={{ width: `${pct}%` }} />
      </div>
      <span className={ps.meterText}><span>{pct}% done</span>{note && <span>{note}</span>}</span>
    </div>
  );
}

// Hours used against the hour budget; turns red past the budget
export function BudgetMeter({ used, budget }: { used: number; budget?: number | null }) {
  const hours = Number(used || 0);
  if (!budget) return <span className="num">{hours} h</span>;
  const pct = Math.round((hours / Number(budget)) * 100);
  return (
    <div className={ps.meter}>
      <div className={`${ps.meterBar} ${pct > 100 ? ps.over : ''}`} role="progressbar" aria-label="Hours against budget" aria-valuemin={0} aria-valuemax={100} aria-valuenow={Math.min(pct, 100)}
        aria-valuetext={`${hours} of ${Number(budget)} hours, ${pct}%${pct > 100 ? ', over budget' : ''}`}>
        <span style={{ width: `${Math.min(pct, 100)}%`, background: pct > 100 ? undefined : 'var(--accent)' }} />
      </div>
      <span className={ps.meterText}><span>{hours} / {Number(budget)} h</span><span className={pct > 100 ? ps.late : ''}>{pct > 100 ? `Over · ${pct}%` : `${pct}%`}</span></span>
    </div>
  );
}

const blank = (value: any) => (value === null || value === undefined ? '' : String(value));
const numberOrNull = (value: string) => (value.trim() === '' ? null : Number(value));

// New project, or a change to one. "project" is the row from the list or the detail page.
export function ProjectForm({ project, onClose, onSaved }: { project?: any; onClose: () => void; onSaved: (result: any) => void }) {
  const [customers, setCustomers] = useState<any[]>([]);
  const [people, setPeople] = useState<any[]>([]);
  const [form, setForm] = useState({
    name: blank(project?.name),
    description: blank(project?.description),
    customer_id: blank(project?.customer_id),
    manager_id: blank(project?.manager_id),
    status: project?.status || 'planned',
    billing_type: project?.billing_type || 'time_materials',
    hourly_rate: blank(project?.hourly_rate),
    fixed_price: blank(project?.fixed_price),
    budget_hours: blank(project?.budget_hours),
    budget_amount: blank(project?.budget_amount),
    start_date: blank(project?.start_date),
    end_date: blank(project?.end_date)
  });
  const [error, setError] = useState('');
  const set = (key: string, value: string) => setForm((current) => ({ ...current, [key]: value }));

  useEffect(() => {
    api.get('/api/accounting/customers').then(setCustomers).catch(() => setCustomers([]));
    api.get('/api/projects/people').then(setPeople).catch(() => setPeople([]));
  }, []);

  const { busy, run } = useSubmit();
  const submit = (event: FormEvent) => {
    event.preventDefault();
    if (form.start_date && form.end_date && form.end_date < form.start_date) {
      setError('The end date is before the start date.');
      return;
    }
    return run(async () => {
      try {
        const body = {
          name: form.name,
          description: form.description,
          customer_id: form.customer_id || null,
          ...(form.manager_id ? { manager_id: form.manager_id } : {}),
          status: form.status,
          billing_type: form.billing_type,
          hourly_rate: form.billing_type === 'time_materials' ? numberOrNull(form.hourly_rate) : null,
          fixed_price: form.billing_type === 'fixed' ? numberOrNull(form.fixed_price) : null,
          budget_hours: numberOrNull(form.budget_hours),
          budget_amount: numberOrNull(form.budget_amount),
          start_date: form.start_date || null,
          end_date: form.end_date || null
        };
        const result = project
          ? await api.put(`/api/projects/${project.id}`, body)
          : await api.post('/api/projects', body);
        toast.success(project ? 'Project saved' : 'Project created', { detail: `${result.number || project?.number} ${form.name}` });
        await onSaved(result);
        onClose();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };

  return (
    <Modal title={project ? 'Edit project' : 'New project'} onClose={onClose}>
      <form onSubmit={submit}>
        <div className="form-grid">
          <label style={{ gridColumn: '1 / -1' }}>Name <span aria-hidden="true">*</span><input required autoFocus maxLength={200} value={form.name} onChange={(e) => set('name', e.target.value)} /></label>
          <label>Customer
            <select value={form.customer_id} onChange={(e) => set('customer_id', e.target.value)}>
              <option value="">No customer</option>
              {customers.map((row) => <option key={row.id} value={row.id}>{row.name}</option>)}
            </select>
          </label>
          <label>Manager
            <select value={form.manager_id} onChange={(e) => set('manager_id', e.target.value)}>
              <option value="">{project ? 'No manager' : 'Me'}</option>
              {people.map((row) => <option key={row.user_id} value={row.user_id}>{row.name}</option>)}
            </select>
          </label>
          <label>Status
            <select value={form.status} onChange={(e) => set('status', e.target.value)}>
              {Object.entries(STATUS_LABELS).map(([value, label]) => <option key={value} value={value}>{label}</option>)}
            </select>
          </label>
          <label>Billing
            <select value={form.billing_type} onChange={(e) => set('billing_type', e.target.value)}>
              {Object.entries(BILLING_LABELS).map(([value, label]) => <option key={value} value={value}>{label}</option>)}
            </select>
          </label>
          {form.billing_type === 'time_materials' && (
            <label>Hourly rate<input type="number" min="0" step="0.01" value={form.hourly_rate} onChange={(e) => set('hourly_rate', e.target.value)} /></label>
          )}
          {form.billing_type === 'fixed' && (
            <label>Fixed price<input type="number" min="0" step="0.01" value={form.fixed_price} onChange={(e) => set('fixed_price', e.target.value)} /></label>
          )}
          <label>Hour budget<input type="number" min="0" step="0.5" value={form.budget_hours} onChange={(e) => set('budget_hours', e.target.value)} /></label>
          <label>Money budget<input type="number" min="0" step="0.01" value={form.budget_amount} onChange={(e) => set('budget_amount', e.target.value)} /></label>
          <label>Start<input type="date" value={form.start_date} onChange={(e) => set('start_date', e.target.value)} /></label>
          <label>End<input type="date" min={form.start_date || undefined} value={form.end_date} onChange={(e) => set('end_date', e.target.value)} /></label>
          <label style={{ gridColumn: '1 / -1' }}>Description<textarea rows={3} maxLength={5000} value={form.description} onChange={(e) => set('description', e.target.value)} /></label>
        </div>
        {!project && <p className="muted">The board starts with To do, In progress, Review and Done. You can add stages later.</p>}
        {error && <p className="error" role="alert">{error}</p>}
        <div className="form-actions">
          <button disabled={busy} aria-busy={busy || undefined} className="primary">{busy ? 'Saving…' : project ? 'Save' : 'Create project'}</button>
          <button type="button" onClick={onClose}>Cancel</button>
        </div>
      </form>
    </Modal>
  );
}
