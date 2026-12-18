import Link from 'next/link';
import { useRouter } from 'next/router';
import { FormEvent, ReactNode, useCallback, useEffect, useState } from 'react';
import AppShell, { useAccount } from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import { Pill, day, hasText, num, todayIso } from '@/components/GovKit';
import HrNav from '@/components/HrNav';
import Modal from '@/components/Modal';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import g from '@/styles/governance.module.css';

// Job history: each person's job and pay over time, by the date each change takes effect. HR can schedule a
// change for a future date (it applies by itself on the day) or record one in the past. See what was true on
// any date. Server side (already live): hr.employment_history_people / _list / employment_change_save / _delete.
export default function JobHistory() {
  return <AppShell><JobHistoryApp /></AppShell>;
}

type PersonRow = { id: string; name: string; job_title: string | null; next_change: string | null };
type People = { can_edit: boolean; due: number; people: PersonRow[] };
type Row = {
  id: string; effective_from: string; reason: string; job_title: string | null; department: string | null; manager: string | null;
  employment_type: string | null; work_location: string | null; pay_type: string | null; pay_amount: number | null; hours_per_week: number | null;
  note: string | null; applied: boolean; future: boolean; by: string | null;
};
type History = {
  employee: { id: string; name: string; start_date: string | null; end_date: string | null };
  can_edit: boolean;
  as_of: { as_of: string; job_title: string | null; department: string | null; manager: string | null; employment_type: string | null;
    work_location: string | null; pay_type: string | null; pay_amount: number | null; hours_per_week: number | null };
  rows: Row[];
  departments: { id: string; name: string }[] | null;
  people: { id: string; name: string }[] | null;
};

const REASON: Record<string, string> = {
  start: 'Started', promotion: 'Promotion', transfer: 'Transfer', pay_change: 'Pay change', hours_change: 'Hours change',
  manager_change: 'New manager', contract_change: 'Contract change', correction: 'Correction', change: 'Change', edited: 'Record edited'
};
const TYPE: Record<string, string> = { full_time: 'Full time', part_time: 'Part time', contractor: 'Contractor' };

function Page({ children }: { children: ReactNode }) {
  return (
    <div className="stack">
      <HrNav />
      <div className="page-head">
        <div><h1>Job history</h1><p className="muted">Every job and pay change by the date it takes effect. Schedule changes ahead, or see what was true on any day.</p></div>
      </div>
      {children}
    </div>
  );
}

const what = (r: Row) => [
  r.job_title && `Title: ${r.job_title}`, r.department && `Department: ${r.department}`, r.manager && `Manager: ${r.manager}`,
  r.employment_type && TYPE[r.employment_type], r.work_location && `Location: ${r.work_location}`,
  r.pay_amount !== null && `Pay: ${num(r.pay_amount, 2)}${r.pay_type === 'hourly' ? ' an hour' : ' a year'}`,
  r.hours_per_week !== null && `${r.hours_per_week} hours a week`
].filter(Boolean).join(' · ');

function JobHistoryApp() {
  const router = useRouter();
  const account = useAccount();
  const canWrite = account?.canEdit !== false;
  const [people, setPeople] = useState<People | null>(null);
  const [error, setError] = useState('');
  const [q, setQ] = useState('');
  const [selected, setSelected] = useState<string | null>(null);
  const { busy, run } = useSubmit();

  const loadPeople = useCallback(async () => {
    try { setPeople(await rpc<People>('hr', 'employment_history_people')); setError(''); } catch (err: any) { setError(err.message); }
  }, []);
  useEffect(() => { loadPeople(); }, [loadPeople]);
  useEffect(() => {
    if (typeof router.query.id === 'string') setSelected(router.query.id);
    else if (people && !selected && people.people.length === 1) setSelected(people.people[0].id);
  }, [router.query.id, people, selected]);

  const applyDue = () => run(async () => {
    try { const n = await rpc<number>('hr', 'employment_history_apply_due'); toast.success(`${n} change${n === 1 ? '' : 's'} applied`); loadPeople(); }
    catch (err: any) { toast.error('That did not go through', { detail: err.message }); }
  });

  if (!people) return <Page>{error ? <ErrorNotice message={error} onRetry={loadPeople} /> : <SkeletonTable rows={8} />}</Page>;
  const shown = people.people.filter((p) => hasText(q, p.name, p.job_title));

  return (
    <Page>
      {people.can_edit && people.due > 0 && (
        <p className="notice">{people.due} dated change{people.due === 1 ? ' is' : 's are'} due but not applied yet.{' '}
          <button className="small" disabled={busy || !canWrite} onClick={applyDue}>Apply now</button></p>
      )}
      <div style={{ display: 'grid', gridTemplateColumns: 'minmax(220px, 300px) 1fr', gap: 16, alignItems: 'start' }}>
        <div className="card">
          <input type="search" placeholder="Search people" value={q} onChange={(e) => setQ(e.target.value)} style={{ width: '100%', marginBottom: 8 }} />
          {shown.length === 0 ? <p className="muted small">Nobody matches.</p> : (
            <ul className={g.list} style={{ maxHeight: 560, overflow: 'auto' }}>
              {shown.map((p) => (
                <li key={p.id}>
                  <button className={selected === p.id ? 'small primary' : 'small'} style={{ width: '100%', textAlign: 'left' }} onClick={() => setSelected(p.id)}>
                    {p.name}{p.next_change && <span className="muted"> · change {day(p.next_change)}</span>}
                  </button>
                </li>
              ))}
            </ul>
          )}
        </div>
        {selected ? <PersonHistory key={selected} id={selected} canWrite={canWrite} onChanged={loadPeople} />
          : <div className="card"><EmptyState icon="users" title="Pick a person" line="Choose someone on the left to see their job and pay over time." /></div>}
      </div>
    </Page>
  );
}

function PersonHistory({ id, canWrite, onChanged }: { id: string; canWrite: boolean; onChanged: () => void }) {
  const [asOf, setAsOf] = useState(todayIso());
  const [data, setData] = useState<History | null>(null);
  const [error, setError] = useState('');
  const [adding, setAdding] = useState(false);
  const { busy, run } = useSubmit();

  const load = useCallback(async () => {
    try { setData(await rpc<History>('hr', 'employment_history_list', { p_employee: id, p_as_of: asOf || null })); setError(''); } catch (err: any) { setError(err.message); }
  }, [id, asOf]);
  useEffect(() => { load(); }, [load]);

  const remove = (r: Row) => run(async () => {
    try { await rpc('hr', 'employment_change_delete', { p_id: r.id }); toast.success('Scheduled change removed'); load(); onChanged(); }
    catch (err: any) { toast.error('Couldn’t remove it', { detail: err.message }); }
  });

  if (error) return <div className="card"><ErrorNotice message={error} onRetry={load} /></div>;
  if (!data) return <SkeletonTable rows={6} />;
  const a = data.as_of;
  const edit = data.can_edit && canWrite;

  return (
    <div className="stack">
      <div className="card">
        <div className="page-head" style={{ marginBottom: 8 }}>
          <div>
            <h3 style={{ margin: 0 }}><Link href={`/dashboard/hr/employee/${data.employee.id}`}>{data.employee.name}</Link></h3>
            <div className="muted small">{data.employee.start_date ? `Started ${day(data.employee.start_date)}` : ''}{data.employee.end_date ? ` · last day ${day(data.employee.end_date)}` : ''}</div>
          </div>
          {edit && <button className="primary small" onClick={() => setAdding(true)}>Add a change</button>}
        </div>
        <label className="small">What was true on <input type="date" value={asOf} onChange={(e) => setAsOf(e.target.value)} /></label>
        <dl className={g.kv}>
          <div><dt>Job title</dt><dd>{a.job_title || '-'}</dd></div>
          <div><dt>Department</dt><dd>{a.department || '-'}</dd></div>
          <div><dt>Manager</dt><dd>{a.manager || '-'}</dd></div>
          <div><dt>Contract</dt><dd>{a.employment_type ? TYPE[a.employment_type] : '-'}</dd></div>
          <div><dt>Location</dt><dd>{a.work_location || '-'}</dd></div>
          {a.pay_amount !== null && a.pay_amount !== undefined && <div><dt>Pay</dt><dd>{num(a.pay_amount, 2)}{a.pay_type === 'hourly' ? ' an hour' : ' a year'}{a.hours_per_week ? `, ${a.hours_per_week} h/week` : ''}</dd></div>}
        </dl>
      </div>

      <div className="card table-wrap">
        {data.rows.length === 0 ? <EmptyState compact icon="clock" title="No history yet" line="Changes appear here as they are made." /> : (
          <table>
            <thead><tr><th>From</th><th>What</th><th>Changes</th><th></th></tr></thead>
            <tbody>
              {data.rows.map((r) => (
                <tr key={r.id}>
                  <td>{day(r.effective_from)}{r.future && <div><Pill tone="warn">Scheduled</Pill></div>}{!r.future && !r.applied && <div><Pill tone="bad">Due</Pill></div>}</td>
                  <td>{REASON[r.reason] || r.reason}</td>
                  <td className="wrap small">{what(r) || '-'}{r.note && <div className="muted">{r.note}</div>}{r.by && <div className="muted">by {r.by}</div>}</td>
                  <td>{edit && !r.applied && <button className="small danger" disabled={busy} onClick={() => remove(r)}>Remove</button>}</td>
                </tr>
              ))}
            </tbody>
          </table>
        )}
      </div>

      {adding && <ChangeForm data={data} onClose={() => setAdding(false)} onSaved={() => { setAdding(false); load(); onChanged(); }} />}
    </div>
  );
}

function ChangeForm({ data, onClose, onSaved }: { data: History; onClose: () => void; onSaved: () => void }) {
  const [f, setF] = useState({ effective_from: todayIso(), reason: 'promotion', job_title: '', department_id: '', manager_id: '', employment_type: '',
    work_location: '', pay_type: '', pay_amount: '', hours_per_week: '', note: '' });
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const set = (k: keyof typeof f) => (e: { target: { value: string } }) => setF({ ...f, [k]: e.target.value });
  const submit = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      try {
        const r = await rpc<{ applied: boolean }>('hr', 'employment_change_save', { p_employee: data.employee.id, p_data: f });
        toast.success(r.applied ? 'Change saved and applied' : `Scheduled for ${day(f.effective_from)}`); onSaved();
      } catch (err: any) { setError(err.message); }
    });
  };
  return (
    <Modal title={`Change for ${data.employee.name}`} onClose={onClose} wide>
      <form onSubmit={submit} className={g.fields}>
        <p className="muted small" style={{ margin: 0 }}>Fill in only what changes. A future date is scheduled and applies by itself that day.</p>
        <div className="form-grid">
          <label>Takes effect<input type="date" required value={f.effective_from} onChange={set('effective_from')} /></label>
          <label>Reason<select value={f.reason} onChange={set('reason')}>
            {['promotion', 'transfer', 'pay_change', 'hours_change', 'manager_change', 'contract_change', 'correction', 'change'].map((k) => <option key={k} value={k}>{REASON[k]}</option>)}
          </select></label>
          <label>New job title<input maxLength={100} value={f.job_title} onChange={set('job_title')} placeholder={data.as_of.job_title || ''} /></label>
          <label>New department<select value={f.department_id} onChange={set('department_id')}>
            <option value="">No change</option>{(data.departments || []).map((d) => <option key={d.id} value={d.id}>{d.name}</option>)}
          </select></label>
          <label>New manager<select value={f.manager_id} onChange={set('manager_id')}>
            <option value="">No change</option>{(data.people || []).map((p) => <option key={p.id} value={p.id}>{p.name}</option>)}
          </select></label>
          <label>Contract<select value={f.employment_type} onChange={set('employment_type')}>
            <option value="">No change</option>{Object.entries(TYPE).map(([k, v]) => <option key={k} value={k}>{v}</option>)}
          </select></label>
          <label>Location<input maxLength={120} value={f.work_location} onChange={set('work_location')} /></label>
          <label>Pay type<select value={f.pay_type} onChange={set('pay_type')}>
            <option value="">No change</option><option value="salary">Salary (a year)</option><option value="hourly">Hourly</option>
          </select></label>
          <label>New pay<input type="number" min={0} step="0.01" value={f.pay_amount} onChange={set('pay_amount')} /></label>
          <label>Hours a week<input type="number" min={1} max={168} step="0.5" value={f.hours_per_week} onChange={set('hours_per_week')} /></label>
        </div>
        <label>Note<textarea rows={2} maxLength={500} value={f.note} onChange={set('note')} /></label>
        {error && <ErrorNotice message={error} />}
        <div className={g.actions}>
          <button type="button" onClick={onClose}>Cancel</button>
          <button type="submit" className="primary" disabled={busy}>Save</button>
        </div>
      </form>
    </Modal>
  );
}
