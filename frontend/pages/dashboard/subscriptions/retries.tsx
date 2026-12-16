import { useEffect, useState } from 'react';
import ErrorNotice from '@/components/ErrorNotice';
import AppShell, { useAccount } from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import Modal from '@/components/Modal';
import { SkeletonStats } from '@/components/Skeleton';
import SubscriptionsNav from '@/components/SubscriptionsNav';
import { toast } from '@/components/Toast';
import { formatDate, money } from '@/lib/api';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';

// Payment retry schedule (8031): your own rhythm for chasing unpaid subscription bills, and a record of every try.
export default function Retries() {
  return <AppShell><RetriesApp /></AppShell>;
}

const ACTIONS: Record<string, string> = {
  remind: 'Send a reminder', card: 'Try the saved card again', call: 'Call the customer', pause: 'Pause the subscription'
};
const OUTCOMES: Record<string, string> = { due: 'To do', later: 'Later', done: 'Tried, still unpaid', paid: 'Paid', skipped: 'Skipped' };

type Step = { day: number; action: string };

function RetriesApp() {
  const canEdit = !!useAccount()?.isManager;
  const [plan, setPlan] = useState<any>(null);
  const [error, setError] = useState('');
  const [editing, setEditing] = useState(false);
  const [recording, setRecording] = useState<{ inv: any; step: any } | null>(null);
  const { busy, run } = useSubmit();

  const load = async () => {
    try { setPlan(await rpc<any>('billing', 'r8031_plan')); setError(''); } catch (err: any) { setError(err.message); }
  };
  useEffect(() => { load(); }, []);

  const invoices: any[] = plan?.invoices || [];
  const schedule = plan?.schedule;

  return (
    <div className="stack">
      <SubscriptionsNav />
      <div className="page-head">
        <div>
          <h1>Payment retries</h1>
          <p className="muted">When a subscription bill is not paid, follow the same steps every time: remind, try the card again, call, then pause. Record each try so everyone can see what was done.</p>
        </div>
        {canEdit && schedule && <button className="primary" onClick={() => setEditing(true)}>Change the steps</button>}
      </div>

      <ErrorNotice title="Could not load late bills" message={error} onRetry={load} />

      {!plan ? (error ? null : <SkeletonStats count={3} />) : (
        <>
          <div className="card">
            <strong>Your steps{schedule?.is_default ? ' (the starting set)' : ''}{schedule && !schedule.enabled ? ' (daily reminder is off)' : ''}</strong>
            <ol>{(schedule?.steps || []).map((s: Step) => <li key={s.day}>{s.day} day{s.day === 1 ? '' : 's'} after the due date: {ACTIONS[s.action] || s.action}</li>)}</ol>
            <p className="muted small">Every morning the steps that fall due are added to the list below and owners get a note. Nothing is charged or paused on its own.</p>
          </div>
          <div className="stats">
            <div className="card"><span className="muted small">Late subscription bills</span><strong style={{ display: 'block', fontSize: 'var(--text-xl)' }}>{plan.late_invoices}</strong></div>
            <div className="card"><span className="muted small">Bills with a step to do now</span><strong style={{ display: 'block', fontSize: 'var(--text-xl)' }}>{plan.steps_due}</strong></div>
          </div>
          {invoices.length === 0 ? (
            <div className="card"><EmptyState icon="money" title="No late subscription bills" line="Every subscription bill past its due date has been paid." /></div>
          ) : (
            <div className="card table-wrap">
              <table>
                <thead><tr><th>Customer</th><th>Bill</th><th className="num">Still owed</th><th className="num">Days late</th><th>Steps</th></tr></thead>
                <tbody>
                  {invoices.map((inv) => (
                    <tr key={inv.invoice_id}>
                      <td className="wrap"><strong>{inv.customer_name || 'No customer'}</strong><div className="muted small">{inv.subscription}</div></td>
                      <td>{inv.invoice_number}<div className="muted small">Due {formatDate(inv.due_date)}</div></td>
                      <td className="num">{money(inv.balance, inv.currency)}</td>
                      <td className="num">{inv.days_late}</td>
                      <td className="wrap">
                        {(inv.steps || []).map((st: any) => (
                          <div key={st.step} className="small">
                            {formatDate(st.due_on)}: {ACTIONS[st.action] || st.action}{' '}
                            <span className={`badge ${st.outcome === 'due' ? 'pending' : st.outcome === 'paid' ? 'active' : 'archived'}`}>{OUTCOMES[st.outcome] || st.outcome}</span>
                            {st.note && <span className="muted"> {st.note}</span>}
                            {canEdit && st.outcome === 'due' && (
                              <button type="button" className="small ghost" disabled={busy} onClick={() => setRecording({ inv, step: st })}>Record</button>
                            )}
                          </div>
                        ))}
                      </td>
                    </tr>
                  ))}
                </tbody>
              </table>
            </div>
          )}
        </>
      )}

      {editing && schedule && <ScheduleForm schedule={schedule} onClose={() => setEditing(false)} onSaved={load} />}
      {recording && (
        <RecordForm inv={recording.inv} step={recording.step} onClose={() => setRecording(null)}
          onSaved={() => run(load)} />
      )}
    </div>
  );
}

function ScheduleForm({ schedule, onClose, onSaved }: { schedule: any; onClose: () => void; onSaved: () => Promise<void> }) {
  const [steps, setSteps] = useState<Step[]>(schedule.steps || []);
  const [enabled, setEnabled] = useState<boolean>(schedule.enabled !== false);
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();

  const change = (i: number, patch: Partial<Step>) => setSteps(steps.map((s, j) => (j === i ? { ...s, ...patch } : s)));

  const save = () => run(async () => {
    try {
      await rpc('billing', 'r8031_save', { p_enabled: enabled, p_steps: steps });
      toast.success('Steps saved', { detail: `${steps.length} step${steps.length === 1 ? '' : 's'} for every late subscription bill.` });
      await onSaved();
      onClose();
    } catch (err: any) { setError(err.message); }
  });

  return (
    <Modal title="Payment retry steps" onClose={onClose}>
      <div className="stack">
        {steps.map((s, i) => (
          <div key={i} className="form-grid">
            <label>Days after the due date<input type="number" min="0" max="365" value={s.day} onChange={(e) => change(i, { day: Number(e.target.value) })} /></label>
            <label>What to do
              <select value={s.action} onChange={(e) => change(i, { action: e.target.value })}>
                {Object.entries(ACTIONS).map(([k, v]) => <option key={k} value={k}>{v}</option>)}
              </select>
            </label>
            <button type="button" className="small ghost" onClick={() => setSteps(steps.filter((_, j) => j !== i))} disabled={steps.length <= 1}>Remove</button>
          </div>
        ))}
        {steps.length < 8 && (
          <button type="button" className="ghost" onClick={() => setSteps([...steps, { day: (steps[steps.length - 1]?.day ?? 0) + 7, action: 'remind' }])}>Add a step</button>
        )}
        <label><input type="checkbox" checked={enabled} onChange={(e) => setEnabled(e.target.checked)} /> Add due steps to the list every morning and tell owners</label>
        {error && <p className="error" role="alert">{error}</p>}
        <div className="row-actions">
          <button type="button" className="primary" disabled={busy} onClick={save}>Save steps</button>
          <button type="button" className="ghost" onClick={onClose}>Cancel</button>
        </div>
      </div>
    </Modal>
  );
}

function RecordForm({ inv, step, onClose, onSaved }: { inv: any; step: any; onClose: () => void; onSaved: () => void }) {
  const [outcome, setOutcome] = useState('done');
  const [note, setNote] = useState('');
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();

  const save = () => run(async () => {
    try {
      await rpc('billing', 'r8031_record', { p_invoice: inv.invoice_id, p_step: step.step, p_outcome: outcome, p_note: note || null });
      toast.success('Recorded', { detail: `${ACTIONS[step.action]} for ${inv.customer_name || inv.invoice_number}: ${OUTCOMES[outcome]}.` });
      onSaved();
      onClose();
    } catch (err: any) { setError(err.message); }
  });

  return (
    <Modal title={`${ACTIONS[step.action] || step.action}: ${inv.invoice_number}`} onClose={onClose}>
      <div className="stack">
        <label>What happened
          <select value={outcome} onChange={(e) => setOutcome(e.target.value)}>
            <option value="done">Tried, still unpaid</option>
            <option value="paid">They paid (record the payment on the invoice too)</option>
            <option value="skipped">Skipped this step</option>
          </select>
        </label>
        <label>Note<textarea maxLength={1000} value={note} onChange={(e) => setNote(e.target.value)} placeholder="Card declined again; customer will pay Friday" /></label>
        {error && <p className="error" role="alert">{error}</p>}
        <div className="row-actions">
          <button type="button" className="primary" disabled={busy} onClick={save}>Save</button>
          <button type="button" className="ghost" onClick={onClose}>Cancel</button>
        </div>
      </div>
    </Modal>
  );
}
