import Link from 'next/link';
import { FormEvent, useEffect, useState } from 'react';
import AppShell, { useAccount } from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import FieldNav from '@/components/FieldNav';
import { useOverview } from '@/components/FieldParts';
import Icon from '@/components/Icon';
import Modal from '@/components/Modal';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import Segmented from '@/components/ui/Segmented';
import { formatDate } from '@/lib/api';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import s from '@/styles/field.module.css';

export default function FieldPlans() {
  return <AppShell><PlansApp /></AppShell>;
}

const PLAN: Record<string, [string, string]> = { overdue: ['overdue', 'Overdue'], due: ['waiting', 'Due'], ok: ['active', 'On track'], no_plan: ['', 'No plan'] };
const ALLOW: Record<string, [string, string]> = { used_up: ['overdue', 'Used up'], nearly: ['waiting', 'Nearly used'], ok: ['active', 'Within allowance'], none: ['', 'No allowance'] };
const num = (v: any) => (v === null || v === undefined ? '—' : Number(v).toLocaleString());

// Service plans: equipment serviced by meter (hours, km, cycles) or by months, with jobs made by themselves;
// and how much of each agreement's visit or hour allowance is used.
function PlansApp() {
  const manager = !!useAccount()?.isManager;
  const [tab, setTab] = useState<'equipment' | 'allowances'>('equipment');
  return (
    <div className="stack">
      <FieldNav />
      <div className="page-head">
        <div>
          <h1>Service plans</h1>
          <p className="muted">Service equipment by its meter or the calendar, and keep track of how many visits each agreement includes.</p>
        </div>
      </div>
      <Segmented label="Show" value={tab} onChange={setTab} options={[{ value: 'equipment', label: 'Equipment' }, { value: 'allowances', label: 'Agreement allowances' }]} />
      {tab === 'equipment' ? <EquipmentPlans manager={manager} /> : <Allowances manager={manager} />}
    </div>
  );
}

function EquipmentPlans({ manager }: { manager: boolean }) {
  const { overview } = useOverview();
  const [rows, setRows] = useState<any[] | null>(null);
  const [error, setError] = useState('');
  const [editing, setEditing] = useState<any | null>(null);
  const [reading, setReading] = useState<any | null>(null);
  const { busy, run } = useSubmit();

  const load = async () => {
    try {
      setRows(await rpc('field', 'list_equipment_plans'));
      setError('');
    } catch (err: any) {
      setError(err.message);
    }
  };
  useEffect(() => { load(); }, []);

  const makeJobs = () => run(async () => {
    try {
      const made = Number((await rpc('field', 'run_equipment_plans')).created || 0);
      if (made) toast.success(made === 1 ? '1 service job made' : `${made} service jobs made`, { detail: 'They are waiting to be booked on the Dispatch board' });
      else toast.info('Nothing due', { detail: 'Only units with automatic jobs turned on and no open job get one' });
      await load();
    } catch (err: any) {
      toast.error('Jobs weren’t made', { detail: err.message });
    }
  });

  if (!rows) return error ? <ErrorNotice message={error} onRetry={() => load()} /> : <SkeletonTable rows={3} columns={5} />;
  if (rows.length === 0) {
    return <div className="card"><EmptyState icon="settings" title="No equipment yet" line="Add the units you service on the Equipment page, then give each one a service plan here." action={{ label: 'Go to Equipment', href: '/dashboard/field/equipment' }} /></div>;
  }
  const late = rows.filter((r) => r.plan_state === 'overdue' || r.plan_state === 'due').length;

  return (
    <>
      <ErrorNotice message={error} onRetry={() => load()} />
      <div className={s.toolbar}>
        <span className="muted">{late ? `${late} ${late === 1 ? 'unit is' : 'units are'} due or overdue.` : 'Nothing is due.'} Units with automatic jobs get one each night.</span>
        {manager && <button className={s.toolbarEnd} onClick={makeJobs} disabled={busy} aria-busy={busy}>{busy ? 'Making…' : 'Make due jobs now'}</button>}
      </div>
      <div className="card table-wrap">
        <table>
          <thead><tr><th>Unit</th><th>Meter</th><th className={s.hidePhone}>By date</th><th>State</th><th><span className="sr-only">Actions</span></th></tr></thead>
          <tbody>
            {rows.map((r) => {
              const [tone, label] = PLAN[r.plan_state] || ['', r.plan_state];
              return (
                <tr key={r.id}>
                  <td><strong>{r.name}</strong><div className="muted" style={{ fontSize: 'var(--text-xs)' }}>{r.customer_name}</div></td>
                  <td>
                    {r.meter_unit ? <>{num(r.meter_reading)} {r.meter_unit}
                      {r.service_every_meter && <div className="muted" style={{ fontSize: 'var(--text-xs)' }}>Next service at {num(r.next_service_meter)}</div>}</>
                      : <span className="muted">No meter</span>}
                  </td>
                  <td className={s.hidePhone}>{r.next_service_on ? formatDate(r.next_service_on) : <span className="muted">—</span>}</td>
                  <td>
                    <span className={`badge ${tone}`}>{label}</span>
                    {r.open_job && <div style={{ fontSize: 'var(--text-xs)' }}><Link href={`/dashboard/field/jobs/${r.open_job.id}`}>{r.open_job.number}</Link> open</div>}
                    {r.auto_jobs && <div className="muted" style={{ fontSize: 'var(--text-xs)' }}>Automatic jobs</div>}
                  </td>
                  <td className={s.rowActions}>
                    {r.meter_unit && <button className="small" onClick={() => setReading(r)}>Add reading</button>}
                    {manager && <button className="small ghost" onClick={() => setEditing(r)}>Plan</button>}
                  </td>
                </tr>
              );
            })}
          </tbody>
        </table>
      </div>
      {editing && <PlanForm unit={editing} jobTypes={overview?.job_types || []} onClose={() => setEditing(null)} onSaved={load} />}
      {reading && <ReadingForm unit={reading} onClose={() => setReading(null)} onSaved={load} />}
    </>
  );
}

function PlanForm({ unit, jobTypes, onClose, onSaved }: { unit: any; jobTypes: any[]; onClose: () => void; onSaved: () => Promise<void> }) {
  const [form, setForm] = useState({
    meter_unit: unit.meter_unit || '', service_every_meter: unit.service_every_meter ?? '', last_service_meter: unit.last_service_meter ?? '',
    service_every_months: unit.service_every_months ?? '', auto_jobs: !!unit.auto_jobs, plan_job_type_id: unit.plan_job_type_id || ''
  });
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const set = (key: string, value: any) => setForm((current) => ({ ...current, [key]: value }));
  const submit = (event: FormEvent) => {
    event.preventDefault();
    return run(async () => {
      try {
        await rpc('field', 'save_equipment_plan', { p_equipment: unit.id, p_data: form });
        toast.success('Service plan saved', { detail: unit.name });
        await onSaved();
        onClose();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };
  return (
    <Modal title={`Service plan: ${unit.name}`} onClose={onClose}>
      <form onSubmit={submit}>
        <div className="form-grid">
          <label>Meter counts
            <select value={form.meter_unit} onChange={(e) => set('meter_unit', e.target.value)}>
              <option value="">No meter</option><option value="hours">Hours run</option><option value="km">Kilometres</option>
              <option value="miles">Miles</option><option value="cycles">Cycles</option>
            </select>
          </label>
          <label>Service every<input type="number" min="1" step="any" disabled={!form.meter_unit} value={form.service_every_meter} onChange={(e) => set('service_every_meter', e.target.value)} placeholder={form.meter_unit ? `For example 500 ${form.meter_unit}` : ''} /></label>
          <label>Meter at last service<input type="number" min="0" step="any" disabled={!form.meter_unit} value={form.last_service_meter} onChange={(e) => set('last_service_meter', e.target.value)} /></label>
          <label>Or every (months)<input type="number" min="1" max="120" value={form.service_every_months} onChange={(e) => set('service_every_months', e.target.value)} /></label>
          <label>Job type for service visits
            <select value={form.plan_job_type_id} onChange={(e) => set('plan_job_type_id', e.target.value)}>
              <option value="">None</option>
              {jobTypes.map((jt: any) => <option key={jt.id} value={jt.id}>{jt.name}</option>)}
            </select>
          </label>
        </div>
        <label className="check" style={{ marginTop: 12 }}>
          <input type="checkbox" checked={form.auto_jobs} onChange={(e) => set('auto_jobs', e.target.checked)} /> Make a service job by itself when it falls due
        </label>
        <p className="muted">It is due at 90% of the meter interval or 14 days before the date, whichever comes first. One open job per unit at a time.</p>
        <ErrorNotice message={error} />
        <div className="form-actions">
          <button className="primary" disabled={busy} aria-busy={busy}>{busy ? 'Saving…' : 'Save'}</button>
          <button type="button" onClick={onClose}>Cancel</button>
        </div>
      </form>
    </Modal>
  );
}

function ReadingForm({ unit, onClose, onSaved }: { unit: any; onClose: () => void; onSaved: () => Promise<void> }) {
  const [value, setValue] = useState('');
  const [note, setNote] = useState('');
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const submit = (event: FormEvent) => {
    event.preventDefault();
    return run(async () => {
      try {
        const result = await rpc('field', 'record_reading', { p_equipment: unit.id, p_reading: Number(value), p_note: note });
        toast.success('Reading saved', { detail: result.jobs_made ? 'A service job was made, ready to book' : `${num(result.meter_reading)} ${unit.meter_unit}` });
        await onSaved();
        onClose();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };
  return (
    <Modal title={`Meter reading: ${unit.name}`} onClose={onClose}>
      <form onSubmit={submit}>
        <div className="form-grid">
          <label>Reading ({unit.meter_unit})<input type="number" min={unit.meter_reading ?? 0} step="any" required autoFocus value={value} onChange={(e) => setValue(e.target.value)} /></label>
          <label>Note<input maxLength={300} value={note} onChange={(e) => setNote(e.target.value)} /></label>
        </div>
        {unit.meter_reading !== null && unit.meter_reading !== undefined && <p className="muted">Last reading {num(unit.meter_reading)} {unit.meter_unit}.</p>}
        <ErrorNotice message={error} />
        <div className="form-actions">
          <button className="primary" disabled={busy || value === ''} aria-busy={busy}>{busy ? 'Saving…' : 'Save reading'}</button>
          <button type="button" onClick={onClose}>Cancel</button>
        </div>
      </form>
    </Modal>
  );
}

function Allowances({ manager }: { manager: boolean }) {
  const [rows, setRows] = useState<any[] | null>(null);
  const [error, setError] = useState('');
  const [editing, setEditing] = useState<any | null>(null);
  const load = async () => {
    try {
      setRows(await rpc('field', 'list_allowances'));
      setError('');
    } catch (err: any) {
      setError(err.message);
    }
  };
  useEffect(() => { load(); }, []);

  if (!rows) return error ? <ErrorNotice message={error} onRetry={() => load()} /> : <SkeletonTable rows={3} columns={4} />;
  if (rows.length === 0) {
    return <div className="card"><EmptyState icon="scheduler" title="No agreements yet" line="Set up service agreements first, then say how many visits or hours each one includes." /></div>;
  }
  return (
    <>
      <p className="muted" style={{ margin: 0 }}>Planned visits always go ahead. Extra call-outs past the allowance are either marked to bill or stopped, as you choose.</p>
      <div className="card table-wrap">
        <table>
          <thead><tr><th>Agreement</th><th>Visits</th><th className={s.hidePhone}>Hours</th><th>State</th><th><span className="sr-only">Actions</span></th></tr></thead>
          <tbody>
            {rows.map((r) => {
              const [tone, label] = ALLOW[r.state] || ['', r.state];
              return (
                <tr key={r.id}>
                  <td><strong>{r.title}</strong><div className="muted" style={{ fontSize: 'var(--text-xs)' }}>{r.customer_name} · since {formatDate(r.period_starts)}</div></td>
                  <td>{r.visits_used}{r.visits_allowed ? ` of ${r.visits_allowed}` : ''}<div className="muted" style={{ fontSize: 'var(--text-xs)' }}>{r.visits_booked} booked</div></td>
                  <td className={s.hidePhone}>{r.hours_used}{r.hours_allowed ? ` of ${r.hours_allowed}` : ''} h</td>
                  <td><span className={`badge ${tone}`}>{label}</span>{r.state === 'used_up' && <div className="muted" style={{ fontSize: 'var(--text-xs)' }}>{r.when_used_up === 'block' ? 'Extra jobs stopped' : 'Extra jobs billed'}</div>}</td>
                  <td className={s.rowActions}>{manager && <button className="small ghost" onClick={() => setEditing(r)}>Allowance</button>}</td>
                </tr>
              );
            })}
          </tbody>
        </table>
      </div>
      {editing && <AllowanceForm row={editing} onClose={() => setEditing(null)} onSaved={load} />}
    </>
  );
}

function AllowanceForm({ row, onClose, onSaved }: { row: any; onClose: () => void; onSaved: () => Promise<void> }) {
  const [form, setForm] = useState({
    visits_allowed: row.visits_allowed ?? '', hours_allowed: row.hours_allowed ?? '', allowance_period: row.allowance_period || 'year',
    allowance_starts: row.allowance_starts || '', when_used_up: row.when_used_up || 'bill'
  });
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const set = (key: string, value: string) => setForm((current) => ({ ...current, [key]: value }));
  const submit = (event: FormEvent) => {
    event.preventDefault();
    return run(async () => {
      try {
        await rpc('field', 'save_allowance', { p_agreement: row.id, p_data: form });
        toast.success('Allowance saved', { detail: row.title });
        await onSaved();
        onClose();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };
  return (
    <Modal title={`Allowance: ${row.title}`} onClose={onClose}>
      <form onSubmit={submit}>
        <div className="form-grid">
          <label>Visits included<input type="number" min="1" value={form.visits_allowed} onChange={(e) => set('visits_allowed', e.target.value)} placeholder="No limit" /></label>
          <label>Hours included<input type="number" min="0.5" step="0.5" value={form.hours_allowed} onChange={(e) => set('hours_allowed', e.target.value)} placeholder="No limit" /></label>
          <label>Counted
            <select value={form.allowance_period} onChange={(e) => set('allowance_period', e.target.value)}>
              <option value="month">Per month</option><option value="year">Per year</option><option value="contract">For the whole contract</option>
            </select>
          </label>
          <label>Starting from<input type="date" value={form.allowance_starts} onChange={(e) => set('allowance_starts', e.target.value)} /></label>
          <label style={{ gridColumn: '1 / -1' }}>When it is used up
            <select value={form.when_used_up} onChange={(e) => set('when_used_up', e.target.value)}>
              <option value="bill">Still book extra jobs, marked to bill</option><option value="block">Stop extra jobs on this agreement</option>
            </select>
          </label>
        </div>
        <ErrorNotice message={error} />
        <div className="form-actions">
          <button className="primary" disabled={busy} aria-busy={busy}>{busy ? 'Saving…' : 'Save'}</button>
          <button type="button" onClick={onClose}>Cancel</button>
        </div>
      </form>
    </Modal>
  );
}
