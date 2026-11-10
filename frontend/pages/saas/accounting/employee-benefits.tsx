import { FormEvent, useEffect, useState } from 'react';
import AccountingNav from '@/components/AccountingNav';
import { PageHead } from '@/components/AccountingKit';
import AppShell from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { formatDate, money, today } from '@/lib/api';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';

export default function EmployeeBenefits() {
  return <AppShell><EmployeeBenefitsApp /></AppShell>;
}

type Valuation = { id: string; date: string; discount_rate: number; opening: number; service_cost: number; interest_cost: number;
  benefits_paid: number; remeasurement: number; closing: number; source: string; note: string | null; reversed: boolean };
type Plan = { id: string; name: string; plan_type: string; discount_rate: number; salary_growth: number; opening_obligation: number;
  opening_date: string; notes: string | null; status: string; obligation: number; valuations: Valuation[] };
type Option = { id: string; name: string };
type Data = { plans: Plan[]; ledger_obligation: number; hr_provision: number; cash_accounts: Option[]; source_accounts: Option[]; default_source: string | null };
type EstimateRow = { employee_id: string; name: string; start_date: string; years: number; monthly_basic: number; accrued: number; obligation: number; service_cost: number };
type Estimate = { as_of: string; factor: number; accrued: number; obligation: number; service_cost: number; employees: EstimateRow[] };

const TYPE: Record<string, string> = { end_of_service: 'End-of-service gratuity', defined_benefit: 'Defined benefit pension', other_long_term: 'Other long-term benefit' };

function EmployeeBenefitsApp() {
  const [data, setData] = useState<Data | null>(null);
  const [form, setForm] = useState<null | { name: string; type: string; rate: string; growth: string; opening: string; date: string; account: string; notes: string }>(null);
  const [val, setVal] = useState<null | { p: Plan; date: string; service: string; interest: string; paid: string; cash: string; closing: string; source: string; note: string }>(null);
  const [est, setEst] = useState<null | { p: Plan; days: string; years: string; asOf: string; result: Estimate | null }>(null);
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();

  const load = async () => {
    try {
      setData(await rpc<Data>('accounting', 'employee_benefits_overview'));
      setError('');
    } catch (err: any) {
      setError(err.message);
    }
  };

  useEffect(() => { load(); }, []);

  const create = (event: FormEvent) => {
    event.preventDefault();
    if (!form) return;
    return run(async () => {
      try {
        await rpc('accounting', 'create_benefit_plan', {
          p_name: form.name, p_type: form.type, p_discount_rate: Number(form.rate), p_salary_growth: Number(form.growth),
          p_opening: Number(form.opening || 0), p_opening_date: form.date, p_opening_account: form.account || null, p_notes: form.notes
        });
        toast.success('Benefit plan added', { detail: Number(form.opening) > 0 ? 'Opening obligation posted to 2900' : undefined });
        setForm(null);
        await load();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };

  const saveVal = (event: FormEvent) => {
    event.preventDefault();
    if (!val) return;
    return run(async () => {
      try {
        await rpc('accounting', 'record_benefit_valuation', {
          p_plan: val.p.id, p_date: val.date, p_service_cost: Number(val.service || 0),
          p_interest: val.interest === '' ? null : Number(val.interest), p_benefits_paid: Number(val.paid || 0),
          p_cash_account: Number(val.paid || 0) > 0 ? val.cash : null, p_closing: Number(val.closing), p_source: val.source, p_note: val.note
        });
        toast.success('Valuation posted', { detail: `Closing obligation ${money(Number(val.closing))}` });
        setVal(null);
        await load();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };

  const reverse = (v: Valuation) => run(async () => {
    if (!window.confirm(`Reverse the valuation dated ${formatDate(v.date)}? A mirror entry is posted today.`)) return;
    try {
      await rpc('accounting', 'reverse_benefit_valuation', { p_valuation: v.id, p_date: today() });
      toast.success('Valuation reversed');
      await load();
    } catch (err: any) {
      setError(err.message);
    }
  });

  const runEstimate = (event: FormEvent) => {
    event.preventDefault();
    if (!est) return;
    return run(async () => {
      try {
        const result = await rpc<Estimate>('accounting', 'estimate_end_of_service', {
          p_plan: est.p.id, p_days_per_year: Number(est.days), p_years_to_exit: Number(est.years), p_as_of: est.asOf
        });
        setEst({ ...est, result });
        setError('');
      } catch (err: any) {
        setError(err.message);
      }
    });
  };

  const useEstimate = () => {
    if (!est?.result) return;
    const p = est.p;
    const interest = Math.round(Number(p.obligation) * Number(p.discount_rate)) / 100;
    setVal({ p, date: est.asOf, service: String(est.result.service_cost), interest: String(interest), paid: '0',
      cash: data?.cash_accounts[0]?.id || '', closing: String(est.result.obligation), source: 'estimate', note: '' });
    setEst(null);
  };

  if (!data) {
    return <div className="stack"><AccountingNav />{error ? <p className="error">{error}</p> : <SkeletonTable rows={4} columns={5} />}</div>;
  }

  const active = data.plans.filter((p) => p.status === 'active');
  const total = active.reduce((s, p) => s + Number(p.obligation), 0);

  const startVal = (p: Plan) => setVal({ p, date: today(), service: '', interest: '', paid: '', cash: data.cash_accounts[0]?.id || '',
    closing: '', source: 'actuary', note: '' });

  // Live preview of the remeasurement the valuation will post.
  const preview = val && (() => {
    const opening = Number(val.p.obligation);
    const interest = val.interest === '' ? Math.round(opening * Number(val.p.discount_rate)) / 100 : Number(val.interest);
    const before = opening + Number(val.service || 0) + interest - Number(val.paid || 0);
    return { opening, interest, before, rem: val.closing === '' ? null : Number(val.closing) - before };
  })();

  return (
    <div className="stack">
      <AccountingNav />
      <PageHead title="Employee benefits" line="IAS 19: defined benefit and end-of-service obligations. Each year post the actuary's service cost, interest, benefits paid and closing obligation; the difference goes to other comprehensive income as a remeasurement.">
        <button className="primary" onClick={() => setForm({ name: '', type: 'end_of_service', rate: '5', growth: '3', opening: '0', date: today(), account: data.default_source || '', notes: '' })}>Add plan</button>
      </PageHead>

      {error && <p className="error">{error}</p>}

      <div className="card">
        <p>Defined benefit obligation <strong>{money(total)}</strong> across {active.length} plan{active.length === 1 ? '' : 's'} · ledger 2900 {money(data.ledger_obligation)}</p>
        {Number(data.hr_provision) !== 0 && (
          <p className="muted">HR payroll also accrues {money(data.hr_provision)} in 2450 End of Service Provision. When this plan takes over that obligation, bring 2450 in as the plan's opening obligation so it is not counted twice.</p>
        )}
      </div>

      {form && (
        <form className="card" onSubmit={create}>
          <h2>Add a benefit plan</h2>
          <div className="form-grid">
            <label>Name<input required maxLength={120} placeholder="UAE end-of-service gratuity" value={form.name} onChange={(e) => setForm({ ...form, name: e.target.value })} /></label>
            <label>Type
              <select value={form.type} onChange={(e) => setForm({ ...form, type: e.target.value })}>
                {Object.entries(TYPE).map(([k, v]) => <option key={k} value={k}>{v}</option>)}
              </select>
            </label>
            <label>Discount rate %<input required type="number" min="0" max="50" step="0.001" value={form.rate} onChange={(e) => setForm({ ...form, rate: e.target.value })} /></label>
            <label>Salary growth %<input required type="number" min="0" max="50" step="0.001" value={form.growth} onChange={(e) => setForm({ ...form, growth: e.target.value })} /></label>
            <label>Opening obligation<input type="number" min="0" step="0.01" value={form.opening} onChange={(e) => setForm({ ...form, opening: e.target.value })} /></label>
            <label>Opening date<input required type="date" max={today()} value={form.date} onChange={(e) => setForm({ ...form, date: e.target.value })} /></label>
            {Number(form.opening) > 0 && (
              <label>Brought in from
                <select required value={form.account} onChange={(e) => setForm({ ...form, account: e.target.value })}>
                  <option value="">Choose an account</option>
                  {data.source_accounts.map((a) => <option key={a.id} value={a.id}>{a.name}</option>)}
                </select>
              </label>
            )}
            <label>Notes<input maxLength={1000} value={form.notes} onChange={(e) => setForm({ ...form, notes: e.target.value })} /></label>
          </div>
          <div className="form-actions">
            <button type="button" onClick={() => setForm(null)}>Cancel</button>
            <button className="primary" disabled={busy}>Save</button>
          </div>
        </form>
      )}

      {est && (
        <form className="card" onSubmit={runEstimate}>
          <h2>Estimate the obligation: {est.p.name}</h2>
          <p className="muted">A simple projected unit credit estimate from HR: years of service × days per year × monthly basic ÷ 30, grown at {est.p.salary_growth}% and discounted at {est.p.discount_rate}% over the years until employees leave. Use the actuary's figures when you have them.</p>
          <div className="form-grid">
            <label>Days of wage per year of service<input required type="number" min="0.01" max="365" step="0.01" value={est.days} onChange={(e) => setEst({ ...est, days: e.target.value, result: null })} /></label>
            <label>Expected years until exit<input required type="number" min="0" max="50" step="0.1" value={est.years} onChange={(e) => setEst({ ...est, years: e.target.value, result: null })} /></label>
            <label>As of<input required type="date" max={today()} value={est.asOf} onChange={(e) => setEst({ ...est, asOf: e.target.value, result: null })} /></label>
          </div>
          <div className="form-actions">
            <button type="button" onClick={() => setEst(null)}>Close</button>
            <button className="primary" disabled={busy}>Estimate</button>
          </div>
          {est.result && (
            <div className="table-wrap">
              <p>Obligation <strong>{money(est.result.obligation)}</strong> (accrued today {money(est.result.accrued)}, factor {est.result.factor}) · next year's service cost {money(est.result.service_cost)}</p>
              {est.result.employees.length === 0 ? <p className="muted">No current employees with a start date.</p> : (
                <table>
                  <thead><tr><th>Employee</th><th>Started</th><th className="num">Years</th><th className="num">Monthly basic</th><th className="num">Accrued</th><th className="num">Obligation</th><th className="num">Service cost</th></tr></thead>
                  <tbody>{est.result.employees.map((r) => (
                    <tr key={r.employee_id}><td>{r.name}</td><td>{formatDate(r.start_date)}</td><td className="num">{r.years}</td><td className="num">{money(r.monthly_basic)}</td>
                      <td className="num">{money(r.accrued)}</td><td className="num">{money(r.obligation)}</td><td className="num">{money(r.service_cost)}</td></tr>
                  ))}</tbody>
                </table>
              )}
              <div className="form-actions"><button type="button" className="primary" onClick={useEstimate}>Use in a valuation</button></div>
            </div>
          )}
        </form>
      )}

      {val && preview && (
        <form className="card" onSubmit={saveVal}>
          <h2>Year-end valuation: {val.p.name}</h2>
          <p className="muted">Opening obligation {money(preview.opening)}</p>
          <div className="form-grid">
            <label>Valuation date<input required type="date" max={today()} value={val.date} onChange={(e) => setVal({ ...val, date: e.target.value })} /></label>
            <label>Current service cost<input type="number" min="0" step="0.01" value={val.service} onChange={(e) => setVal({ ...val, service: e.target.value })} /></label>
            <label>Interest cost<input type="number" min="0" step="0.01" placeholder={`${money(preview.interest)} at ${val.p.discount_rate}%`} value={val.interest} onChange={(e) => setVal({ ...val, interest: e.target.value })} /></label>
            <label>Benefits paid<input type="number" min="0" step="0.01" value={val.paid} onChange={(e) => setVal({ ...val, paid: e.target.value })} /></label>
            {Number(val.paid || 0) > 0 && (
              <label>Paid from
                <select required value={val.cash} onChange={(e) => setVal({ ...val, cash: e.target.value })}>
                  {data.cash_accounts.map((a) => <option key={a.id} value={a.id}>{a.name}</option>)}
                </select>
              </label>
            )}
            <label>Closing obligation (actuarial)<input required type="number" min="0" step="0.01" value={val.closing} onChange={(e) => setVal({ ...val, closing: e.target.value })} /></label>
            <label>Figures from
              <select value={val.source} onChange={(e) => setVal({ ...val, source: e.target.value })}>
                <option value="actuary">Actuary's report</option>
                <option value="estimate">Simple estimate</option>
              </select>
            </label>
            <label>Note<input maxLength={500} value={val.note} onChange={(e) => setVal({ ...val, note: e.target.value })} /></label>
          </div>
          <p className="muted">
            Before remeasurement {money(preview.before)}.
            {preview.rem !== null && (preview.rem > 0 ? ` Actuarial loss ${money(preview.rem)}: Dr 3300 Other Reserves (OCI).`
              : preview.rem < 0 ? ` Actuarial gain ${money(-preview.rem)}: Cr 3300 Other Reserves (OCI).` : ' No remeasurement.')}
          </p>
          <div className="form-actions">
            <button type="button" onClick={() => setVal(null)}>Cancel</button>
            <button className="primary" disabled={busy}>Post</button>
          </div>
        </form>
      )}

      {data.plans.length === 0 ? (
        <div className="card"><EmptyState compact icon="money" title="No benefit plans" line="Add your end-of-service gratuity or pension plan to book the IAS 19 obligation." /></div>
      ) : data.plans.map((p) => {
        const live = p.valuations.filter((v) => !v.reversed);
        return (
          <div key={p.id} className="card table-wrap">
            <h2>{p.name} <span className="muted">{TYPE[p.plan_type]}</span></h2>
            <p>Obligation <strong>{money(p.obligation)}</strong> · discount rate {p.discount_rate}% · salary growth {p.salary_growth}% · opened {formatDate(p.opening_date)} at {money(p.opening_obligation)}</p>
            {p.status === 'active' && (
              <div className="form-actions">
                <button type="button" className="ghost small" onClick={() => setEst({ p, days: '30', years: '5', asOf: today(), result: null })}>Estimate from HR</button>
                <button type="button" className="ghost small" onClick={() => startVal(p)}>Record valuation</button>
              </div>
            )}
            {p.valuations.length === 0 ? <p className="muted">No valuations yet.</p> : (
              <table>
                <thead><tr><th>Date</th><th className="num">Opening</th><th className="num">Service cost</th><th className="num">Interest</th>
                  <th className="num">Benefits paid</th><th className="num">Remeasurement</th><th className="num">Closing</th><th>Source</th><th /></tr></thead>
                <tbody>{p.valuations.map((v) => (
                  <tr key={v.id} className={v.reversed ? 'muted' : ''}>
                    <td>{formatDate(v.date)}{v.note && <div className="muted">{v.note}</div>}</td>
                    <td className="num">{money(v.opening)}</td>
                    <td className="num">{money(v.service_cost)}</td>
                    <td className="num">{money(v.interest_cost)} <span className="muted">{v.discount_rate}%</span></td>
                    <td className="num">({money(v.benefits_paid)})</td>
                    <td className="num">{Number(v.remeasurement) >= 0 ? money(v.remeasurement) : `(${money(-v.remeasurement)})`}</td>
                    <td className="num"><strong>{money(v.closing)}</strong></td>
                    <td>{v.reversed ? 'Reversed' : v.source === 'actuary' ? 'Actuary' : 'Estimate'}</td>
                    <td className="num">{!v.reversed && live[0]?.id === v.id && <button type="button" className="ghost small" disabled={busy} onClick={() => reverse(v)}>Reverse</button>}</td>
                  </tr>
                ))}</tbody>
              </table>
            )}
          </div>
        );
      })}
    </div>
  );
}
