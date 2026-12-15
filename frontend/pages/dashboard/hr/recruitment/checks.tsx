import Link from 'next/link';
import { FormEvent, useEffect, useState } from 'react';
import AppShell from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import HrNav from '@/components/HrNav';
import Modal from '@/components/Modal';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { confirmDialog } from '@/components/ConfirmDialog';
import { formatDate } from '@/lib/api';
import { rpc } from '@/lib/db';
import { stageOf } from '@/lib/people';
import useSubmit from '@/lib/useSubmit';

export default function PreHireChecks() {
  return <AppShell><ChecksApp /></AppShell>;
}

type Check = {
  id: string; kind: string; provider: string | null; provider_ref: string | null; referee_name: string | null;
  referee_contact: string | null; referee_relationship: string | null; status: string; rating: number | null;
  would_rehire: boolean | null; notes: string | null; due_on: string | null; done_at: string | null; overdue: boolean;
};
type Readiness = { total: number; done: number; failed: number; concerns: number; references: number; state: string; why: string };
type Person = { id: string; full_name: string; stage: string; job_id: string; job: string; readiness: Readiness; checks: Check[] };
type Data = { is_manager: boolean; applicants: Person[] };

const KINDS: Record<string, string> = {
  reference: 'Reference', criminal: 'Criminal record', employment: 'Past employment', education: 'Education',
  identity: 'Identity', right_to_work: 'Right to work', credit: 'Credit', other: 'Other'
};
const STATUS: Record<string, { label: string; badge: string }> = {
  not_started: { label: 'Not started', badge: 'draft' }, in_progress: { label: 'In progress', badge: 'pending' },
  clear: { label: 'Clear', badge: 'paid' }, concern: { label: 'Concern', badge: 'overdue' }, failed: { label: 'Failed', badge: 'declined' }
};
const READY: Record<string, { label: string; badge: string }> = {
  none: { label: 'No checks yet', badge: 'draft' }, waiting: { label: 'Waiting', badge: 'pending' },
  review: { label: 'Needs a look', badge: 'overdue' }, blocked: { label: 'Blocked', badge: 'declined' }, clear: { label: 'Clear to hire', badge: 'paid' }
};
const BLANK = {
  kind: 'reference', provider: '', provider_ref: '', referee_name: '', referee_contact: '', referee_relationship: '',
  status: 'not_started', rating: '', would_rehire: '', notes: '', due_on: ''
};
type Form = typeof BLANK & { applicant: Person; check: string | null };

function ChecksApp() {
  const [data, setData] = useState<Data | null>(null);
  const [error, setError] = useState('');
  const [form, setForm] = useState<Form | null>(null);
  const { busy, run } = useSubmit();

  const load = async () => {
    try {
      setData(await rpc<Data>('hr', 'pre_hire_board'));
      setError('');
    } catch (err: any) {
      setError(err.message);
    }
  };
  useEffect(() => { load(); }, []);

  const set = (key: keyof typeof BLANK, value: string) => form && setForm({ ...form, [key]: value });
  const open = (applicant: Person, check?: Check) => setForm(check ? {
    applicant, check: check.id, kind: check.kind, provider: check.provider || '', provider_ref: check.provider_ref || '',
    referee_name: check.referee_name || '', referee_contact: check.referee_contact || '', referee_relationship: check.referee_relationship || '',
    status: check.status, rating: check.rating ? String(check.rating) : '', would_rehire: check.would_rehire === null ? '' : String(check.would_rehire),
    notes: check.notes || '', due_on: check.due_on || ''
  } : { ...BLANK, applicant, check: null });

  const save = (event: FormEvent) => {
    event.preventDefault();
    if (!form) return;
    return run(async () => {
      try {
        const { applicant, check, ...rest } = form;
        const result = await rpc<Readiness>('hr', 'save_pre_hire_check', { p_applicant: applicant.id, p_check: check, p_data: rest });
        toast.success('Check saved', { detail: result.why });
        setForm(null);
        await load();
      } catch (err: any) {
        toast.error('Could not save', { detail: err.message });
      }
    });
  };

  const remove = (check: Check) => run(async () => {
    if (!(await confirmDialog('Remove this check?'))) return;
    try {
      await rpc('hr', 'delete_pre_hire_check', { p_check: check.id });
      toast.success('Check removed');
      await load();
    } catch (err: any) {
      toast.error('Could not remove', { detail: err.message });
    }
  });

  if (!data) return <div className="stack"><HrNav />{error ? <ErrorNotice message={error} onRetry={() => load()} /> : <SkeletonTable rows={4} columns={4} />}</div>;

  const count = (state: string) => data.applicants.filter((p) => p.readiness.state === state).length;

  return (
    <div className="stack">
      <HrNav />
      <div className="page-head">
        <div>
          <div className="muted small"><Link href="/dashboard/hr/recruitment">Recruitment</Link> / Background and reference checks</div>
          <h1 style={{ margin: '4px 0' }}>Background and reference checks</h1>
          <p className="muted">Track every check for people at interview or offer, and for anyone hired in the last 90 days.
            A person is clear to hire only when every check is back and none failed.</p>
        </div>
      </div>

      <div className="stats">
        <div className="card"><div className="stat-label">Clear to hire</div><div className="stat-value">{count('clear')}</div></div>
        <div className="card"><div className="stat-label">Waiting on checks</div><div className="stat-value">{count('waiting')}</div></div>
        <div className="card"><div className="stat-label">Needs a look or blocked</div><div className="stat-value">{count('review') + count('blocked')}</div></div>
        <div className="card"><div className="stat-label">No checks yet</div><div className="stat-value">{count('none')}</div></div>
      </div>

      {data.applicants.length === 0 ? (
        <div className="card"><EmptyState icon="shield" title="Nobody to check yet" line="When someone reaches the interview or offer stage, they show up here." /></div>
      ) : data.applicants.map((p) => (
        <div key={p.id} className="card stack">
          <div className="page-head" style={{ margin: 0 }}>
            <div>
              <strong>{p.full_name}</strong> <span className={`badge ${stageOf(p.stage).badge}`}>{stageOf(p.stage).label}</span>
              <div className="muted small"><Link href={`/dashboard/hr/recruitment/${p.job_id}`}>{p.job}</Link></div>
            </div>
            <div className="row-actions">
              <span className={`badge ${READY[p.readiness.state]?.badge || 'draft'}`} title={p.readiness.why}>{READY[p.readiness.state]?.label || p.readiness.state}</span>
              {data.is_manager && <button className="small" onClick={() => open(p)}>Add check</button>}
            </div>
          </div>
          <p className="muted small" style={{ margin: 0 }}>Why: {p.readiness.why}</p>
          {p.checks.length > 0 && (
            <div className="table-wrap">
              <table>
                <thead><tr><th>Check</th><th>Details</th><th>Status</th><th>Due</th><th><span className="sr-only">Actions</span></th></tr></thead>
                <tbody>
                  {p.checks.map((c) => (
                    <tr key={c.id}>
                      <td>{KINDS[c.kind] || c.kind}</td>
                      <td className="wrap">
                        {c.kind === 'reference'
                          ? <>{c.referee_name}{c.referee_relationship ? ` (${c.referee_relationship})` : ''}{c.referee_contact ? <div className="muted small">{c.referee_contact}</div> : null}</>
                          : <>{c.provider || <span className="muted">Done in-house</span>}{c.provider_ref ? <div className="muted small">Ref {c.provider_ref}</div> : null}</>}
                        {c.rating ? <div className="muted small">Rating {c.rating} of 5{c.would_rehire === null ? '' : c.would_rehire ? ', would hire again' : ', would not hire again'}</div> : null}
                        {c.notes ? <div className="muted small">{c.notes}</div> : null}
                      </td>
                      <td><span className={`badge ${STATUS[c.status].badge}`}>{STATUS[c.status].label}</span></td>
                      <td>{c.due_on ? <span className={c.overdue ? 'badge overdue' : ''}>{formatDate(c.due_on)}</span> : <span className="muted">-</span>}</td>
                      <td className="row-actions">
                        {data.is_manager && <>
                          <button className="small" disabled={busy} onClick={() => open(p, c)}>Update</button>
                          <button className="small ghost" disabled={busy} onClick={() => remove(c)}>Remove</button>
                        </>}
                      </td>
                    </tr>
                  ))}
                </tbody>
              </table>
            </div>
          )}
        </div>
      ))}

      {form && (
        <Modal title={`${form.check ? 'Update' : 'Add'} check for ${form.applicant.full_name}`} onClose={() => setForm(null)}>
          <form className="stack" onSubmit={save}>
            <label>Type of check
              <select value={form.kind} disabled={!!form.check} onChange={(e) => set('kind', e.target.value)}>
                {Object.entries(KINDS).map(([k, label]) => <option key={k} value={k}>{label}</option>)}
              </select>
            </label>
            {form.kind === 'reference' ? (
              <>
                <label>Referee name<input required maxLength={120} value={form.referee_name} onChange={(e) => set('referee_name', e.target.value)} /></label>
                <label>Email or phone<input maxLength={200} value={form.referee_contact} onChange={(e) => set('referee_contact', e.target.value)} /></label>
                <label>How they know the applicant<input maxLength={120} placeholder="Former line manager" value={form.referee_relationship} onChange={(e) => set('referee_relationship', e.target.value)} /></label>
                <label>Overall rating
                  <select value={form.rating} onChange={(e) => set('rating', e.target.value)}>
                    <option value="">Not rated yet</option>
                    {[5, 4, 3, 2, 1].map((n) => <option key={n} value={n}>{n} of 5</option>)}
                  </select>
                </label>
                <label>Would they hire this person again?
                  <select value={form.would_rehire} onChange={(e) => set('would_rehire', e.target.value)}>
                    <option value="">Not asked yet</option><option value="true">Yes</option><option value="false">No</option>
                  </select>
                </label>
              </>
            ) : (
              <>
                <label>Provider (optional)<input maxLength={120} placeholder="Leave blank if you check it yourselves" value={form.provider} onChange={(e) => set('provider', e.target.value)} /></label>
                <label>Provider reference (optional)<input maxLength={120} value={form.provider_ref} onChange={(e) => set('provider_ref', e.target.value)} /></label>
              </>
            )}
            <label>Status
              <select value={form.status} onChange={(e) => set('status', e.target.value)}>
                {Object.entries(STATUS).map(([k, s]) => <option key={k} value={k}>{s.label}</option>)}
              </select>
            </label>
            <label>Due by (optional)<input type="date" value={form.due_on} onChange={(e) => set('due_on', e.target.value)} /></label>
            <label>Notes<textarea rows={3} maxLength={2000} value={form.notes} onChange={(e) => set('notes', e.target.value)} /></label>
            <div className="row-actions">
              <button type="button" onClick={() => setForm(null)}>Cancel</button>
              <button className="primary" type="submit" disabled={busy}>{busy ? 'Saving...' : 'Save check'}</button>
            </div>
          </form>
        </Modal>
      )}
    </div>
  );
}
