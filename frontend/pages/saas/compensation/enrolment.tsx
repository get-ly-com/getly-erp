import { FormEvent, useEffect, useState } from 'react';
import AppShell from '@/components/AppShell';
import CompNav from '@/components/CompNav';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import Modal from '@/components/Modal';
import { SkeletonStats, SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { formatDate, money, today } from '@/lib/api';
import { rpc } from '@/lib/db';

// Benefits enrolment for admins: open a window per plan with coverage tiers and costs, then approve
// the choices employees make from My benefits.
export default function CompEnrolment() {
  return <AppShell><Enrolment /></AppShell>;
}

const TIERS: [string, string][] = [
  ['employee', 'Employee only'], ['employee_spouse', 'Employee + spouse or partner'],
  ['employee_children', 'Employee + children'], ['family', 'Family']
];
const TIER_LABEL: Record<string, string> = Object.fromEntries(TIERS);
const TYPES: [string, string][] = [['full_time', 'Full time'], ['part_time', 'Part time'], ['contractor', 'Contractor']];
const STATUS: Record<string, string> = { pending: 'Waiting', approved: 'Approved', rejected: 'Rejected', cancelled: 'Replaced' };

type Tier = { tier: string; employee_cost: number; employer_cost: number };
type Plan = { id: string; name: string; is_active: boolean; tiers: Tier[]; employee_cost: number; employer_cost: number };
type Win = { id: string; plan_id: string; name: string; opens_on: string; closes_on: string; coverage_starts: string; state: string;
  eligible_types: string[] | null; min_tenure_months: number | null; eligible: number; waived: number };
type Enr = { id: string; plan_id: string; window_id: string | null; employee: string; tier: string | null; status: string; coverage_start: string;
  employee_cost: number; employer_cost: number; dependants: string[] };
type Data = { plans: Plan[]; windows: Win[]; enrolments: Enr[] };

function Enrolment() {
  const [data, setData] = useState<Data | null>(null);
  const [error, setError] = useState('');
  const [form, setForm] = useState<any | null>(null);
  const [busy, setBusy] = useState(false);

  const load = async () => {
    try { setData(await rpc<Data>('comp', 'enrolment_admin')); setError(''); } catch (err: any) { setError(err.message); }
  };
  useEffect(() => { load(); }, []);

  const run = async (fn: () => Promise<any>, done: string) => {
    setBusy(true);
    try { await fn(); toast.success(done); await load(); return true; }
    catch (err: any) { toast.error('That didn’t work', { detail: err.message }); return false; }
    finally { setBusy(false); }
  };

  if (!data) return <div className="stack"><CompNav />{error ? <ErrorNotice title="Could not load enrolment" message={error} onRetry={load} /> : <><SkeletonStats count={3} /><SkeletonTable rows={4} columns={5} /></>}</div>;

  const tiersFor = (plan?: Plan) => TIERS.map(([tier]) => {
    const t = plan?.tiers.find((x) => x.tier === tier);
    return { tier, offered: tier === 'employee' || !!t, employee_cost: String(t?.employee_cost ?? (tier === 'employee' ? plan?.employee_cost ?? 0 : 0)), employer_cost: String(t?.employer_cost ?? (tier === 'employee' ? plan?.employer_cost ?? 0 : 0)) };
  });
  const openNew = () => {
    const plan = data.plans.find((p) => p.is_active);
    setForm({ plan_id: plan?.id || '', name: '', opens_on: today(), closes_on: '', coverage_starts: '', eligible_types: [], min_tenure_months: '', tiers: tiersFor(plan) });
  };
  const openEdit = (w: Win) => setForm({ ...w, eligible_types: w.eligible_types || [], min_tenure_months: w.min_tenure_months ?? '', tiers: tiersFor(data.plans.find((p) => p.id === w.plan_id)) });
  const save = (e: FormEvent) => {
    e.preventDefault();
    run(() => rpc('comp', 'enrolment_window_save', { p_data: form }), form.id ? 'Enrolment window saved' : 'Enrolment window opened').then((ok) => ok && setForm(null));
  };
  const waiting = data.enrolments.filter((e) => e.status === 'pending');

  return (
    <div className="stack">
      <CompNav />
      <div className="page-head">
        <div>
          <h1>Benefits enrolment</h1>
          <p className="muted">Open a window for a plan. Eligible employees enrol or opt out from My benefits, and you approve each choice. Costs are per month, which is one pay period.</p>
        </div>
        {data.plans.some((p) => p.is_active) && <button className="primary" onClick={openNew}>Open enrolment</button>}
      </div>

      <div className="stats">
        <div className="card"><div className="stat-label">Open windows</div><div className="stat-value">{data.windows.filter((w) => w.state === 'open').length}</div></div>
        <div className="card"><div className="stat-label">Waiting for approval</div><div className="stat-value">{waiting.length}</div></div>
        <div className="card"><div className="stat-label">Approved enrolments</div><div className="stat-value">{data.enrolments.filter((e) => e.status === 'approved').length}</div></div>
      </div>

      <div className="card" role="note"><strong>Payroll</strong><p className="muted small" style={{ margin: 0 }}>Approved choices flow into every draft pay run: the employee's share is taken off their pay and the company's share is added to employer costs, each shown as its own line on the payslip.</p></div>

      {data.windows.length === 0 ? (
        <div className="card"><EmptyState icon="team" title="No enrolment windows yet" line={data.plans.length ? 'Open enrolment for a plan to let employees sign up.' : 'Add a benefit plan first, then open enrolment for it.'} /></div>
      ) : data.windows.map((w) => {
        const plan = data.plans.find((p) => p.id === w.plan_id);
        const rows = data.enrolments.filter((e) => e.window_id === w.id && e.status !== 'cancelled');
        return (
          <section key={w.id} className="card stack" aria-label={w.name}>
            <div className="page-head">
              <div>
                <h2 style={{ margin: 0 }}>{plan?.name} · {w.name} <span className={`badge ${w.state === 'open' ? 'done' : w.state === 'closed' ? 'closed' : ''}`}>{w.state === 'open' ? 'Open' : w.state === 'closed' ? 'Closed' : 'Upcoming'}</span></h2>
                <p className="muted small" style={{ margin: 0 }}>{formatDate(w.opens_on)} to {formatDate(w.closes_on)} · cover starts {formatDate(w.coverage_starts)} · {w.eligible} eligible · {rows.length} enrolled · {w.waived} opted out</p>
                <p className="muted small" style={{ margin: 0 }}>{(plan?.tiers || []).map((t) => `${TIER_LABEL[t.tier]}: employee ${money(t.employee_cost)}, company ${money(t.employer_cost)}`).join(' · ')}</p>
              </div>
              <button className="ghost small" onClick={() => openEdit(w)}>Edit</button>
            </div>
            {rows.length === 0 ? <p className="muted small">Nobody has enrolled yet.</p> : (
              <div className="table-wrap">
                <table>
                  <thead><tr><th>Employee</th><th>Cover</th><th>Dependants</th><th className="num">Employee / month</th><th className="num">Company / month</th><th>Status</th><th /></tr></thead>
                  <tbody>
                    {rows.map((e) => (
                      <tr key={e.id}>
                        <td>{e.employee}</td>
                        <td>{e.tier ? TIER_LABEL[e.tier] : '—'}</td>
                        <td className="small">{e.dependants.length ? e.dependants.join(', ') : <span className="muted">None</span>}</td>
                        <td className="num">{money(e.employee_cost)}</td>
                        <td className="num">{money(e.employer_cost)}</td>
                        <td><span className={`badge ${e.status === 'approved' ? 'done' : e.status === 'rejected' ? 'closed' : 'overdue'}`}>{STATUS[e.status] || e.status}</span></td>
                        <td className="num">
                          {e.status === 'pending' && (
                            <>
                              <button className="small" disabled={busy} onClick={() => run(() => rpc('comp', 'enrolment_decide', { p_enrolment: e.id, p_approve: true, p_note: null }), 'Enrolment approved')}>Approve</button>
                              <button className="ghost small" disabled={busy} onClick={() => { const note = window.prompt(`Why are you rejecting ${e.employee}'s enrolment? (optional)`); if (note !== null) run(() => rpc('comp', 'enrolment_decide', { p_enrolment: e.id, p_approve: false, p_note: note }), 'Enrolment rejected'); }}>Reject</button>
                            </>
                          )}
                        </td>
                      </tr>
                    ))}
                  </tbody>
                </table>
              </div>
            )}
          </section>
        );
      })}

      {form && (
        <Modal title={form.id ? 'Edit enrolment window' : 'Open enrolment'} onClose={() => setForm(null)}>
          <form className="stack" onSubmit={save}>
            <label>Plan
              <select required value={form.plan_id} onChange={(e) => setForm({ ...form, plan_id: e.target.value, tiers: tiersFor(data.plans.find((p) => p.id === e.target.value)) })}>
                {data.plans.filter((p) => p.is_active || p.id === form.plan_id).map((p) => <option key={p.id} value={p.id}>{p.name}</option>)}
              </select>
            </label>
            <label>Name<input maxLength={100} placeholder="Open enrolment 2027" value={form.name} onChange={(e) => setForm({ ...form, name: e.target.value })} /></label>
            <div className="form-grid">
              <label>Opens<input required type="date" value={form.opens_on} onChange={(e) => setForm({ ...form, opens_on: e.target.value })} /></label>
              <label>Closes<input required type="date" min={form.opens_on} value={form.closes_on} onChange={(e) => setForm({ ...form, closes_on: e.target.value })} /></label>
              <label>Cover starts<input type="date" value={form.coverage_starts} onChange={(e) => setForm({ ...form, coverage_starts: e.target.value })} /></label>
              <label>Months of service needed<input type="number" min="0" max="600" placeholder="0" value={form.min_tenure_months} onChange={(e) => setForm({ ...form, min_tenure_months: e.target.value })} /></label>
            </div>
            <fieldset>
              <legend>Who can enrol (leave all unticked for everyone)</legend>
              {TYPES.map(([k, v]) => (
                <label key={k} style={{ display: 'inline-flex', gap: 6, marginRight: 12 }}>
                  <input type="checkbox" checked={form.eligible_types.includes(k)} onChange={(e) => setForm({ ...form, eligible_types: e.target.checked ? [...form.eligible_types, k] : form.eligible_types.filter((x: string) => x !== k) })} />{v}
                </label>
              ))}
            </fieldset>
            <fieldset>
              <legend>Coverage levels (monthly cost)</legend>
              <table>
                <thead><tr><th>Offer</th><th>Level</th><th>Employee pays</th><th>Company pays</th></tr></thead>
                <tbody>
                  {form.tiers.map((t: any, i: number) => {
                    const set = (patch: any) => setForm({ ...form, tiers: form.tiers.map((x: any, j: number) => (j === i ? { ...x, ...patch } : x)) });
                    return (
                      <tr key={t.tier}>
                        <td><input type="checkbox" aria-label={`Offer ${TIER_LABEL[t.tier]}`} checked={t.offered} onChange={(e) => set({ offered: e.target.checked })} /></td>
                        <td>{TIER_LABEL[t.tier]}</td>
                        <td><input type="number" min="0" step="any" disabled={!t.offered} aria-label={`${TIER_LABEL[t.tier]} employee cost`} value={t.employee_cost} onChange={(e) => set({ employee_cost: e.target.value })} /></td>
                        <td><input type="number" min="0" step="any" disabled={!t.offered} aria-label={`${TIER_LABEL[t.tier]} company cost`} value={t.employer_cost} onChange={(e) => set({ employer_cost: e.target.value })} /></td>
                      </tr>
                    );
                  })}
                </tbody>
              </table>
            </fieldset>
            <div className="form-actions"><button type="button" onClick={() => setForm(null)}>Cancel</button><button className="primary" disabled={busy}>Save</button></div>
          </form>
        </Modal>
      )}
    </div>
  );
}
