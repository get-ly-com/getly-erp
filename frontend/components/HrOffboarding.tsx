import Link from 'next/link';
import { FormEvent, useEffect, useState } from 'react';
import EmptyState from '@/components/EmptyState';
import Modal from '@/components/Modal';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { api, formatDate, today } from '@/lib/api';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import s from '@/styles/people.module.css';
import { confirmDialog } from '@/components/ConfirmDialog';

export const LEAVING_REASONS: Record<string, string> = {
  resigned: 'Resigned', dismissed: 'Dismissed', redundancy: 'Redundancy', contract_end: 'Contract ended', retired: 'Retired', other: 'Other'
};
const WHO: Record<string, string> = { hr: 'HR', manager: 'Their manager', employee: 'The person leaving' };

// Offboarding for one person: last day, reason, checklist steps with owners, and app access to remove
export default function EmployeeOffboarding({ employee, onChanged }: { employee: any; onChanged: () => void }) {
  const [data, setData] = useState<any>(null);
  const [error, setError] = useState('');
  const [starting, setStarting] = useState(false);
  const [kit, setKit] = useState<number | null>(null);
  const [exit, setExit] = useState<any>(null);
  const { busy, run } = useSubmit();

  const load = async () => {
    try {
      setData(await rpc('hr', 'offboarding_get', { p_employee: employee.id }));
      setError('');
      // Equipment still to return; optional, so a failure here never blocks offboarding
      rpc('hr', 'equipment_outstanding', { p_employee: employee.id }).then((r: any) => setKit(Number(r?.count) || 0), () => setKit(null));
      // Exit interview for this leaver; HR managers only, and optional like the equipment count
      rpc('hr', 'exit_interview_for_employee', { p_employee: employee.id }).then(setExit, () => setExit(null));
    } catch (err: any) {
      setError(err.message);
    }
  };
  useEffect(() => { load(); }, [employee.id]);

  const act = (work: () => Promise<unknown>, done: string) => run(async () => {
    try {
      await work();
      toast.success(done);
      await load();
      onChanged();
    } catch (err: any) {
      setError(err.message);
    }
  });

  if (!data && !error) return <SkeletonTable rows={3} columns={4} />;
  if (!data) return <p className="error">{error}</p>;
  const o = data.offboarding;
  const name = `${employee.first_name} ${employee.last_name}`.trim();

  if (!o) {
    return (
      <div className="card">
        <EmptyState icon="hr" title="Not leaving" line={`Start offboarding when ${employee.first_name} hands in notice. You set the last day and the steps to get through before it.`}
          action={{ label: 'Start offboarding', onClick: () => setStarting(true) }} />
        {starting && <StartForm employee={employee} templates={data.templates} onClose={() => setStarting(false)}
          onSaved={() => { setStarting(false); load(); onChanged(); }} />}
      </div>
    );
  }

  const steps = data.steps || [];
  const done = steps.filter((step: any) => step.done_at).length;
  const ended = o.status === 'ended';
  return (
    <div className="stack">
      <div className="card">
        <div className="page-head" style={{ marginBottom: 0 }}>
          <div>
            <h2 style={{ margin: 0 }}>{ended ? `${employee.first_name} has left` : `${employee.first_name} is leaving`}</h2>
            <p className="muted">Last day {formatDate(o.last_day)} · {LEAVING_REASONS[o.reason] || o.reason}
              {o.note && <> · {o.note}</>}</p>
          </div>
          {!ended && (
            <div className="row-actions">
              <button className="primary" disabled={busy} onClick={async () => {
                if ((await confirmDialog(`Mark ${name} as left today? Their last day becomes today if it is later.`))) act(() => rpc('hr', 'offboarding_end', { p_employee: employee.id }), `${name} is marked as left`);
              }}>Mark as left now</button>
              <button className="ghost" disabled={busy} onClick={async () => {
                if ((await confirmDialog(`Stop offboarding ${name}? Their last day is cleared and steps not yet done are removed.`))) act(() => rpc('hr', 'offboarding_cancel', { p_employee: employee.id }), 'Offboarding stopped');
              }}>They are staying</button>
            </div>
          )}
        </div>
        {!ended && <p className="muted small">On the last day they are marked as left automatically.</p>}
        {kit ? <p className="muted small"><Link href="/dashboard/hr/equipment">{kit} {kit === 1 ? 'item' : 'items'} still to return</Link></p> : null}
        {exit?.can && (exit.interview ? (
          <p className="muted small"><Link href="/dashboard/hr/exit-interviews">Exit interview: {({ sent: 'survey sent, waiting for reply', completed: 'completed', declined: 'declined' } as Record<string, string>)[exit.interview.status]}</Link></p>
        ) : (
          <p className="muted small">
            {exit.has_login && <button className="small" disabled={busy} onClick={() => act(() => rpc('hr', 'exit_interview_send', { p_employee: employee.id }), 'Exit survey sent')}>Send exit survey</button>}{' '}
            <Link href="/dashboard/hr/exit-interviews">{exit.has_login ? 'or record one in person' : 'Record an exit interview'}</Link>
          </p>
        ))}
        {error && <p className="error">{error}</p>}
      </div>

      <div className="card table-wrap">
        <h2>Steps <span className="muted small">{done} of {steps.length} done</span></h2>
        {steps.length === 0 ? <p className="muted">No steps. Add an offboarding checklist in HR settings, or add steps on the Checklists tab.</p> : (
          <table>
            <thead><tr><th>Step</th><th>Owner</th><th>Due</th><th /></tr></thead>
            <tbody>
              {steps.map((step: any) => (
                <StepRow key={step.id} step={step} members={data.members} busy={busy}
                  onOwner={(owner, due) => act(() => rpc('hr', 'task_set_owner', { p_task: step.id, p_owner: owner || null, p_due: due || null }), 'Step updated')}
                  onDone={(value) => act(() => rpc('hr', 'set_task_done', { p_task: step.id, p_done: value }), value ? 'Step done' : 'Step reopened')} />
              ))}
            </tbody>
          </table>
        )}
      </div>

      <div className="card table-wrap">
        <h2>App access to remove</h2>
        {data.access.length === 0 ? (
          <p className="muted">{employee.user_id ? 'They no longer have a login to this company.' : 'This person has no login linked, so there is nothing to remove.'}</p>
        ) : (
          <>
            <p className="muted small">Remove their login {ended ? 'now that they have left' : 'on their last day'} so they can no longer open the company.</p>
            <table>
              <thead><tr><th>Login</th><th>Role</th><th>Last signed in</th><th /></tr></thead>
              <tbody>
                {data.access.map((row: any) => (
                  <tr key={row.user_id}>
                    <td>{row.email}</td>
                    <td><span className="badge">{row.role}</span></td>
                    <td>{row.last_sign_in_at ? formatDate(row.last_sign_in_at) : <span className="muted">Never</span>}</td>
                    <td className="row-actions">
                      {row.role !== 'owner' && <button className="small danger" disabled={busy} onClick={async () => {
                        if ((await confirmDialog(`Remove ${row.email} from this company? They lose access straight away.`))) act(() => api.delete(`/api/team/members/${row.user_id}`), 'Access removed');
                      }}>Remove access</button>}
                    </td>
                  </tr>
                ))}
              </tbody>
            </table>
          </>
        )}
      </div>
    </div>
  );
}

function StepRow({ step, members, busy, onOwner, onDone }: {
  step: any; members: any[]; busy: boolean; onOwner: (owner: string, due: string) => void; onDone: (done: boolean) => void;
}) {
  const late = !step.done_at && step.due_date && step.due_date < today();
  return (
    <tr>
      <td className="wrap">
        <label className={s.check}>
          <input type="checkbox" checked={Boolean(step.done_at)} disabled={busy} onChange={(e) => onDone(e.target.checked)} />
          <span style={step.done_at ? { textDecoration: 'line-through' } : undefined}>{step.title}</span>
        </label>
      </td>
      <td>
        <select aria-label="Owner" value={step.owner_id || ''} disabled={busy} onChange={(e) => onOwner(e.target.value, step.due_date || '')}>
          <option value="">{WHO[step.who] || 'HR'}</option>
          {members.map((m: any) => <option key={m.user_id} value={m.user_id}>{m.name}</option>)}
        </select>
      </td>
      <td>
        <input type="date" aria-label="Due date" value={step.due_date || ''} disabled={busy} onChange={(e) => onOwner(step.owner_id || '', e.target.value)} />
        {late && <span className="badge overdue" style={{ marginLeft: 6 }}>Late</span>}
      </td>
      <td />
    </tr>
  );
}

function StartForm({ employee, templates, onClose, onSaved }: { employee: any; templates: any[]; onClose: () => void; onSaved: () => void }) {
  const [form, setForm] = useState({ last_day: employee.end_date || '', reason: 'resigned', note: '', template_id: templates[0]?.id || '' });
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const submit = (event: FormEvent) => {
    event.preventDefault();
    return run(async () => {
      try {
        const result = await rpc('hr', 'offboarding_start', { p_employee: employee.id, p_data: form });
        toast.success('Offboarding started', { detail: result.added ? `${result.added} steps added` : undefined });
        onSaved();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };
  return (
    <Modal title={`Offboard ${employee.first_name}`} onClose={onClose}>
      <form onSubmit={submit}>
        <div className={s.fields}>
          <label>Last day<input type="date" required value={form.last_day} onChange={(e) => setForm({ ...form, last_day: e.target.value })} /></label>
          <label>Reason
            <select value={form.reason} onChange={(e) => setForm({ ...form, reason: e.target.value })}>
              {Object.entries(LEAVING_REASONS).map(([value, label]) => <option key={value} value={value}>{label}</option>)}
            </select>
          </label>
        </div>
        <label style={{ marginTop: 12 }}>Checklist
          <select value={form.template_id} onChange={(e) => setForm({ ...form, template_id: e.target.value })}>
            <option value="">No checklist</option>
            {templates.map((t: any) => <option key={t.id} value={t.id}>{t.name} ({t.steps} steps)</option>)}
          </select>
          <span className={s.fieldHint}>Steps such as returning equipment, removing access, final pay and the exit interview. Edit checklists in HR settings.</span>
        </label>
        <label style={{ marginTop: 12 }}>Note<textarea rows={2} maxLength={2000} value={form.note} onChange={(e) => setForm({ ...form, note: e.target.value })} /></label>
        {error && <p className="error">{error}</p>}
        <div className="form-actions">
          <button className="primary" disabled={busy}>Start offboarding</button>
          <button type="button" onClick={onClose}>Cancel</button>
        </div>
      </form>
    </Modal>
  );
}
