import { FormEvent, useEffect, useState } from 'react';
import ErrorNotice from '@/components/ErrorNotice';
import { monthName } from '@/components/HrForms';
import Modal from '@/components/Modal';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { formatDate, money } from '@/lib/api';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';

// Corrections after a run is approved (migration 1146): underpaid -> extra pay in the next draft run, taxed;
// overpaid -> taken back from net pay in the next draft run(s), after staff loans
const STATUS: Record<string, [string, string]> = {
  waiting: ['pending', 'Waiting for the next run'],
  in_draft: ['pending', 'In a draft run'],
  done: ['paid', 'Done'],
  cancelled: ['void', 'Cancelled']
};

export default function PayCorrections({ runs }: { runs: any[] }) {
  const [rows, setRows] = useState<any[] | null>(null);
  const [error, setError] = useState('');
  const [adding, setAdding] = useState(false);
  const { busy, run } = useSubmit();

  const load = () => { setError(''); rpc<any[]>('hr', 'pay_corrections_list', {}).then(setRows).catch((err) => setError(err.message)); };
  useEffect(load, []);

  const cancel = (row: any) => run(async () => {
    try {
      const out = await rpc<any>('hr', 'cancel_pay_correction', { p_id: row.id });
      toast.success('Correction cancelled', { detail: out?.recalculate_run ? 'Recalculate the draft run to take it out.' : row.employee });
      load();
    } catch (err: any) { toast.error(err.message); }
  });

  const open = (rows || []).filter((r) => r.status === 'waiting' || r.status === 'in_draft');
  const owedTo = open.filter((r) => Number(r.amount) > 0).reduce((s, r) => s + Number(r.amount), 0);
  const owedBy = open.filter((r) => Number(r.amount) < 0).reduce((s, r) => s - Number(r.amount), 0);

  return (
    <section className="card stack" aria-labelledby="corrections-head">
      <div className="page-head" style={{ margin: 0 }}>
        <div>
          <h2 id="corrections-head" style={{ margin: 0, fontSize: 'var(--text-md)' }}>Pay corrections</h2>
          <p className="muted small" style={{ margin: 0 }}>Someone paid too little or too much in an approved run? Record it here and the next pay run puts it right.
            Underpayments are paid as extra pay and taxed; overpayments are taken back from take-home pay, over more than one run if needed.</p>
        </div>
        <button onClick={() => setAdding(true)}>Record a correction</button>
      </div>
      {error && <ErrorNotice message={error} onRetry={load} />}
      {!rows && !error ? <SkeletonTable rows={2} columns={5} /> : rows && rows.length > 0 && (
        <>
          {open.length > 0 && <p className="small" style={{ margin: 0 }}>Waiting: {owedTo ? <>{money(owedTo)} to pay</> : null}{owedTo && owedBy ? ', ' : ''}{owedBy ? <>{money(owedBy)} to take back</> : null}.</p>}
          <div className="table-wrap">
            <table>
              <thead><tr><th>Person</th><th>What for</th><th>Wrong run</th><th className="num">Amount</th><th>Where it is</th><th><span className="sr-only">Actions</span></th></tr></thead>
              <tbody>
                {rows.map((r) => {
                  const [tone, label] = STATUS[r.status] || ['pending', r.status];
                  return (
                    <tr key={r.id}>
                      <td>{r.employee}<div className="muted small">No. {r.employee_number}</div></td>
                      <td className="wrap">{r.reason}<div className="muted small">Recorded {formatDate(r.created_at)}</div></td>
                      <td>{r.source_run ? monthName(r.source_run.period_start) : <span className="muted">Not given</span>}</td>
                      <td className="num">{Number(r.amount) > 0 ? <>Pay {money(r.amount)}</> : <>Take back {money(-Number(r.amount))}</>}<div className="muted small">{Number(r.amount) > 0 ? (r.basis === 'net' ? 'Take-home, no tax' : 'Extra gross pay') : r.basis === 'gross' ? 'Gross: tax put right' : 'Take-home only'}</div></td>
                      <td><span className={`badge ${tone}`}>{label}</span>{r.applied_run && <div className="muted small">{monthName(r.applied_run.period_start)} run</div>}</td>
                      <td>{(r.status === 'waiting' || r.status === 'in_draft') && <button className="small ghost" disabled={busy} onClick={() => cancel(r)}>Cancel</button>}</td>
                    </tr>
                  );
                })}
              </tbody>
            </table>
          </div>
        </>
      )}
      {adding && <NewCorrection runs={runs} onClose={() => setAdding(false)} onSaved={() => { setAdding(false); load(); }} />}
    </section>
  );
}

function NewCorrection({ runs, onClose, onSaved }: { runs: any[]; onClose: () => void; onSaved: () => void }) {
  const [people, setPeople] = useState<any[]>([]);
  const [form, setForm] = useState({ employee_id: '', source_run_id: '', direction: 'underpaid', basis: 'gross', amount: '', reason: '' });
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const set = (k: string, v: string) => setForm({ ...form, [k]: v });
  const closed = runs.filter((r) => r.status === 'approved' || r.status === 'paid');

  useEffect(() => {
    rpc<any>('hr', 'payroll_setup', {}).then((d) => setPeople((d?.people || []).filter((p: any) => !p.end_date || p.end_date >= new Date(Date.now() - 400 * 864e5).toISOString().slice(0, 10))))
      .catch((err) => setError(err.message));
  }, []);

  const submit = (e: FormEvent) => {
    e.preventDefault();
    return run(async () => {
      setError('');
      try {
        await rpc('hr', 'save_pay_correction', { p_data: form });
        const who = people.find((p) => p.employee_id === form.employee_id);
        toast.success('Correction recorded', { detail: `${who ? `${who.first_name} ${who.last_name}` : ''}: it goes into the next draft pay run. Recalculate a draft run that is already open.` });
        onSaved();
      } catch (err: any) { setError(err.message); }
    });
  };

  return (
    <Modal title="Record a pay correction" onClose={onClose}>
      <form onSubmit={submit} className="stack">
        {error && <ErrorNotice message={error} />}
        <div className="form-grid">
          <label>Person
            <select required value={form.employee_id} onChange={(e) => set('employee_id', e.target.value)}>
              <option value="">Choose…</option>
              {people.map((p) => <option key={p.employee_id} value={p.employee_id}>{p.first_name} {p.last_name} (No. {p.employee_number})</option>)}
            </select>
          </label>
          <label>The run that was wrong
            <select value={form.source_run_id} onChange={(e) => set('source_run_id', e.target.value)}>
              <option value="">Not one run / not sure</option>
              {closed.map((r) => <option key={r.id} value={r.id}>{monthName(r.period_start)} (run {r.run_number})</option>)}
            </select>
          </label>
          <fieldset className="span-2" style={{ border: 0, padding: 0, margin: 0 }}>
            <legend className="small">What happened</legend>
            <label className="check"><input type="radio" name="direction" checked={form.direction === 'underpaid'} onChange={() => set('direction', 'underpaid')} /> They were paid too little: pay the difference</label>
            <label className="check"><input type="radio" name="direction" checked={form.direction === 'overpaid'} onChange={() => set('direction', 'overpaid')} /> They were paid too much: take it back from their take-home pay</label>
          </fieldset>
          {form.direction === 'underpaid' && (
            <fieldset className="span-2" style={{ border: 0, padding: 0, margin: 0 }}>
              <legend className="small">What was too low</legend>
              <label className="check"><input type="radio" name="basis" checked={form.basis === 'gross'} onChange={() => set('basis', 'gross')} /> Gross pay (for example overtime left out): paid as extra pay, with tax and contributions</label>
              <label className="check"><input type="radio" name="basis" checked={form.basis === 'net'} onChange={() => set('basis', 'net')} /> Only take-home pay (for example a deduction taken by mistake): added to take-home pay with no tax, and booked against payroll liabilities</label>
            </fieldset>
          )}
          {form.direction === 'overpaid' && (
            <fieldset className="span-2" style={{ border: 0, padding: 0, margin: 0 }}>
              <legend className="small">What was too high</legend>
              <label className="check"><input type="radio" name="basis" checked={form.basis === 'gross'} onChange={() => set('basis', 'gross')} /> Gross pay (for example a bonus paid twice): the gross amount is taken back and its tax refunded. Where tax is worked out on the year so far (UK, China, Malaysia, Thailand, Turkey) the next payslip does it; elsewhere, pick the wrong run above and the tax on it is refunded with the recovery</label>
              <label className="check"><input type="radio" name="basis" checked={form.basis === 'net'} onChange={() => set('basis', 'net')} /> Only take-home pay (for example a deduction was missed): that amount is taken back, tax is not changed</label>
            </fieldset>
          )}
          <label>{form.direction === 'underpaid' ? (form.basis === 'net' ? 'Take-home amount to pay' : 'Gross amount to pay') : 'Amount to take back'}
            <input required type="number" min="0.01" step="0.01" value={form.amount} onChange={(e) => set('amount', e.target.value)} />
          </label>
          <label>What it is for
            <input required minLength={3} maxLength={200} value={form.reason} onChange={(e) => set('reason', e.target.value)} placeholder="For example: March overtime left out" />
          </label>
        </div>
        <div className="form-actions">
          <button className="primary" disabled={busy}>{busy ? 'Saving…' : 'Record it'}</button>
          <button type="button" onClick={onClose}>Cancel</button>
        </div>
      </form>
    </Modal>
  );
}
