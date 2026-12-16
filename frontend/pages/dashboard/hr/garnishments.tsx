import { FormEvent, useEffect, useState } from 'react';
import AppShell from '@/components/AppShell';
import Drawer from '@/components/Drawer';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import HrNav from '@/components/HrNav';
import Icon from '@/components/Icon';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { formatDate, money } from '@/lib/api';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';

// Wage garnishments (8080): orders to hold back part of someone's pay and send it to a court, agency or lender.
// The preview works out what to hold back on a pay run, with the reason for each amount; recording keeps the balance.
export default function Garnishments() {
  return <AppShell><GarnishmentsApp /></AppShell>;
}

const KIND: Record<string, string> = {
  court_order: 'Court order', child_support: 'Child support', tax_levy: 'Tax levy', student_loan: 'Student loan', other: 'Other',
};
const STATUS: Record<string, { label: string; badge: string }> = {
  active: { label: 'Active', badge: 'approved' }, paused: { label: 'Paused', badge: 'waiting' },
  done: { label: 'Paid off', badge: 'paid' }, cancelled: { label: 'Cancelled', badge: 'cancelled' },
};
const blank = () => ({
  id: '', employee_id: '', kind: 'court_order', reference: '', payee: '', method: 'fixed', amount: '', percent: '',
  protected_net: '', total_owed: '', priority: '1', start_date: '', end_date: '', notes: '',
});

function GarnishmentsApp() {
  const [data, setData] = useState<any>(null);
  const [error, setError] = useState('');
  const [form, setForm] = useState<any>(null);
  const [runId, setRunId] = useState('');
  const [preview, setPreview] = useState<any[] | null>(null);
  const [previewErr, setPreviewErr] = useState('');
  const { busy, run } = useSubmit();

  const load = async () => {
    try {
      const result = await rpc('hr', 'garnishments_overview', {});
      setData(result);
      setRunId((r) => r || result.runs?.[0]?.id || '');
      setError('');
    } catch (err: any) { setError(err.message); }
  };
  useEffect(() => { load(); }, []);

  const loadPreview = async (id: string) => {
    if (!id) { setPreview(null); return; }
    try { setPreview(await rpc('hr', 'garnishment_preview', { p_run: id })); setPreviewErr(''); } catch (err: any) { setPreviewErr(err.message); }
  };
  useEffect(() => { loadPreview(runId); }, [runId]);

  const save = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      try {
        await rpc('hr', 'garnishment_save', { p_data: form });
        toast.success(form.id ? 'Order updated' : 'Order added');
        setForm(null);
        await load();
        await loadPreview(runId);
      } catch (err: any) { toast.error('That did not go through', { detail: err.message }); }
    });
  };
  const setStatus = (id: string, status: string) => run(async () => {
    try {
      await rpc('hr', 'garnishment_set_status', { p_id: id, p_status: status });
      toast.success(`Marked ${STATUS[status].label.toLowerCase()}`);
      await load();
      await loadPreview(runId);
    } catch (err: any) { toast.error('That did not go through', { detail: err.message }); }
  });
  const record = () => run(async () => {
    try {
      const r = await rpc('hr', 'garnishment_record', { p_run: runId });
      toast.success(r.recorded ? `Recorded ${r.recorded} ${r.recorded === 1 ? 'hold' : 'holds'}, ${money(r.total)} in all` : 'Nothing new to record');
      await load();
      await loadPreview(runId);
    } catch (err: any) { toast.error('That did not go through', { detail: err.message }); }
  });

  const head = (
    <div className="page-head">
      <div>
        <h1>Wage garnishments</h1>
        <p className="muted">Orders to hold back part of someone&apos;s pay for a court, a tax office or a lender, and how much is still owed.</p>
      </div>
      {data && (data.people || []).length > 0 && (
        <div className="row-actions"><button className="primary always" onClick={() => setForm(blank())}><Icon name="plus" size={15} /> New order</button></div>
      )}
    </div>
  );

  if (!data) return <div className="stack"><HrNav />{head}{error ? <ErrorNotice title="Wage garnishments didn’t load" message={error} onRetry={() => load()} /> : <SkeletonTable rows={5} columns={6} />}</div>;

  const orders: any[] = data.orders || [];
  const runs: any[] = data.runs || [];
  const selRun = runs.find((r) => r.id === runId);
  const pending = (preview || []).filter((p) => !p.already_recorded && Number(p.amount) > 0);
  const f = form || {};
  const set = (k: string) => (e: any) => setForm({ ...form, [k]: e.target.value });

  return (
    <div className="stack">
      <HrNav />
      {head}
      {error && <ErrorNotice message={error} onRetry={() => load()} />}

      <div className="card">
        <h2>Orders</h2>
        {orders.length === 0
          ? <EmptyState icon="inbox" title="No orders yet" line="When a court or agency asks you to hold back someone's pay, add the order here." />
          : (
            <div className="table-wrap"><table>
              <thead><tr><th>Person</th><th>Type</th><th>Pay to</th><th>Each pay run</th><th>Held so far</th><th>Still owed</th><th>Status</th><th /></tr></thead>
              <tbody>
                {orders.map((o) => (
                  <tr key={o.id}>
                    <td>{o.name}{o.reference ? <div className="muted small">Ref {o.reference}</div> : null}</td>
                    <td>{KIND[o.kind] || o.kind}</td>
                    <td>{o.payee}</td>
                    <td>{o.method === 'fixed' ? money(o.amount) : `${Number(o.percent)}% of take-home`}{Number(o.protected_net) > 0 ? <div className="muted small">Keeps at least {money(o.protected_net)}</div> : null}</td>
                    <td>{money(o.held)}</td>
                    <td>{o.total_owed == null ? <span className="muted">No total</span> : money(Math.max(Number(o.total_owed) - Number(o.held), 0))}</td>
                    <td><span className={`badge ${STATUS[o.status]?.badge || ''}`}>{STATUS[o.status]?.label || o.status}</span></td>
                    <td className="row-actions">
                      <button disabled={busy} onClick={() => setForm({ ...blank(), ...Object.fromEntries(Object.entries(o).map(([k, v]) => [k, v == null ? '' : String(v)])) })}>Edit</button>
                      {o.status === 'active' && <button disabled={busy} onClick={() => setStatus(o.id, 'paused')}>Pause</button>}
                      {o.status === 'paused' && <button disabled={busy} onClick={() => setStatus(o.id, 'active')}>Resume</button>}
                      {['active', 'paused'].includes(o.status) && <button disabled={busy} onClick={() => setStatus(o.id, 'cancelled')}>Cancel</button>}
                    </td>
                  </tr>
                ))}
              </tbody>
            </table></div>
          )}
      </div>

      <div className="card">
        <h2>What to hold back on a pay run</h2>
        {runs.length === 0 ? <p className="muted">There are no pay runs yet.</p> : (
          <>
            <div className="row-actions" style={{ justifyContent: 'flex-start' }}>
              <select aria-label="Pay run" value={runId} onChange={(e) => setRunId(e.target.value)} style={{ width: 'auto' }}>
                {runs.map((r) => <option key={r.id} value={r.id}>Run {r.run_number}, {formatDate(r.period_start)} ({r.status})</option>)}
              </select>
              {selRun && ['approved', 'paid'].includes(selRun.status) && pending.length > 0 && (
                <button className="primary" disabled={busy} onClick={record}>Record {pending.length} {pending.length === 1 ? 'hold' : 'holds'}</button>
              )}
            </div>
            {selRun && selRun.status === 'draft' && <p className="muted small">This run is still a draft. Approve it, then record what was held back.</p>}
            {previewErr && <ErrorNotice message={previewErr} onRetry={() => loadPreview(runId)} />}
            {preview && preview.length === 0 && <p className="muted">No active order applies to anyone on this run.</p>}
            {preview && preview.length > 0 && (
              <div className="table-wrap"><table>
                <thead><tr><th>Person</th><th>Pay to</th><th>Take-home before</th><th>Hold back</th><th>Why?</th><th /></tr></thead>
                <tbody>
                  {preview.map((p) => (
                    <tr key={p.garnishment_id}>
                      <td>{p.name}</td><td>{p.payee}</td><td>{money(p.take_home)}</td><td><strong>{money(p.amount)}</strong></td>
                      <td className="small">{p.why}</td>
                      <td>{p.already_recorded ? <span className="badge paid">Recorded</span> : null}</td>
                    </tr>
                  ))}
                </tbody>
              </table></div>
            )}
            <p className="muted small">Recording keeps the balance and the list of payments to make to each order holder. It does not change payslips.</p>
          </>
        )}
      </div>

      <Drawer open={!!form} title={f.id ? 'Edit order' : 'New order'} onClose={() => setForm(null)}
        footer={<div className="row-actions"><button onClick={() => setForm(null)}>Cancel</button><button className="primary" form="wg-form" type="submit" disabled={busy}>Save</button></div>}>
        {form && (
          <form id="wg-form" className="form-grid" onSubmit={save}>
            <label>Person<select required value={f.employee_id} onChange={set('employee_id')}>
              <option value="">Choose…</option>
              {(data.people || []).map((p: any) => <option key={p.id} value={p.id}>{p.name}</option>)}
            </select></label>
            <label>Type<select value={f.kind} onChange={set('kind')}>{Object.entries(KIND).map(([k, v]) => <option key={k} value={k}>{v}</option>)}</select></label>
            <label>Pay to<input required maxLength={200} value={f.payee} onChange={set('payee')} placeholder="Court, agency or lender" /></label>
            <label>Order reference<input maxLength={100} value={f.reference} onChange={set('reference')} /></label>
            <label>How much<select value={f.method} onChange={set('method')}><option value="fixed">A fixed amount each pay run</option><option value="percent">A % of take-home pay</option></select></label>
            {f.method === 'fixed'
              ? <label>Amount each pay run<input required type="number" min="0.01" step="0.01" value={f.amount} onChange={set('amount')} /></label>
              : <label>% of take-home<input required type="number" min="0.01" max="100" step="0.01" value={f.percent} onChange={set('percent')} /></label>}
            <label>Person keeps at least<input type="number" min="0" step="0.01" value={f.protected_net} onChange={set('protected_net')} placeholder="0" /></label>
            <label>Total owed (leave empty if open-ended)<input type="number" min="0.01" step="0.01" value={f.total_owed} onChange={set('total_owed')} /></label>
            <label>Order of priority (1 is taken first)<input type="number" min="1" max="99" value={f.priority} onChange={set('priority')} /></label>
            <label>Starts<input type="date" value={f.start_date} onChange={set('start_date')} /></label>
            <label>Ends<input type="date" value={f.end_date} onChange={set('end_date')} /></label>
            <label>Notes<textarea maxLength={2000} value={f.notes} onChange={set('notes')} /></label>
          </form>
        )}
      </Drawer>
    </div>
  );
}
