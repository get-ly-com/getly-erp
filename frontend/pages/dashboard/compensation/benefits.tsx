import { FormEvent, useState } from 'react';
import AppShell from '@/components/AppShell';
import CompNav from '@/components/CompNav';
import Drawer from '@/components/Drawer';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import { SkeletonStats, SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { money } from '@/lib/api';
import { rpc } from '@/lib/db';
import { Plan, useComp } from '@/lib/comp';
import useSubmit from '@/lib/useSubmit';
import k from '@/styles/compensation.module.css';
import { confirmDialog } from '@/components/ConfirmDialog';

export default function CompBenefits() {
  return <AppShell><Benefits /></AppShell>;
}

const KIND: Record<string, string> = { health: 'Health', life: 'Life', pension: 'Pension', other: 'Other' };
const BLANK = { id: '', name: '', kind: 'health', provider: '', cost_basis: 'fixed', employee_cost: '0', employer_cost: '0', is_active: true };

function Benefits() {
  const { data, error, setError, load } = useComp();
  const [form, setForm] = useState<typeof BLANK | null>(null);
  const { busy, run } = useSubmit();
  const [openId, setOpenId] = useState<string | null>(null);

  const save = (event: FormEvent, override?: Partial<typeof BLANK>) => {
    event.preventDefault();
    const f = { ...(form || BLANK), ...override };
    return run(async () => {
      try {
        await rpc('comp', 'save_benefit_plan', {
          p_plan: f.id || null, p_name: f.name, p_kind: f.kind, p_provider: f.provider, p_cost_basis: f.cost_basis,
          p_employee_cost: Number(f.employee_cost), p_employer_cost: Number(f.employer_cost), p_active: f.is_active
        });
        toast.success(f.id ? 'Plan saved' : 'Plan added');
        setForm(null);
        await load();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };

  const toForm = (p: Plan) => ({ id: p.id, name: p.name, kind: p.kind, provider: p.provider || '', cost_basis: p.cost_basis,
    employee_cost: String(p.employee_cost), employer_cost: String(p.employer_cost), is_active: p.is_active });

  if (!data) {
    return <div className="stack"><CompNav />{error ? <ErrorNotice title="Could not load compensation" message={error} onRetry={() => load()} /> : <><SkeletonStats count={3} /><SkeletonTable rows={3} columns={5} /></>}</div>;
  }

  const cur = data.currency;
  const cost = (basis: string, n: number) => (basis === 'percent' ? `${Number(n)}% of pay` : `${money(n, cur)} / month`);

  return (
    <div className="stack">
      <CompNav />
      <div className="page-head">
        <div>
          <h1>Benefit plans</h1>
          <p className="muted">Health, life and pension plans with what the employee and the company each pay.</p>
        </div>
        {data.can_edit && <button className="primary" onClick={() => setForm(BLANK)}>Add plan</button>}
      </div>

      <ErrorNotice message={error} />

      {data.plans.length > 0 && (() => {
        const live = data.plans.filter((p) => p.is_active);
        const empty = live.filter((p) => !Number(p.enrolled));
        return <>
          <div className="stats">
            <div className="card"><span className="stat-label">Open plans</span><span className="stat-value">{live.length}</span></div>
            <div className="card"><span className="stat-label">Enrolments</span><span className="stat-value">{live.reduce((s, p) => s + Number(p.enrolled || 0), 0)}</span><span className="muted">across open plans</span></div>
          </div>
          {empty.length > 0 && (
            <div className={`card ${k.attention}`} role="note" aria-label="Needs attention">
              <strong>Needs attention</strong>
              <ul><li>{empty.map((p) => p.name).join(', ')} {empty.length === 1 ? 'has' : 'have'} nobody enrolled. Enrol people from their HR record, or close the plan.</li></ul>
            </div>
          )}
        </>;
      })()}

      {form && (
        <form className="card" onSubmit={(e) => save(e)}>
          <h2>{form.id ? `Edit ${form.name}` : 'Add a plan'}</h2>
          <div className="form-grid">
            <label>Name<input required maxLength={100} placeholder="Health Gold" value={form.name} onChange={(e) => setForm({ ...form, name: e.target.value })} /></label>
            <label>Type
              <select value={form.kind} onChange={(e) => setForm({ ...form, kind: e.target.value })}>
                {Object.entries(KIND).map(([k, v]) => <option key={k} value={k}>{v}</option>)}
              </select>
            </label>
            <label>Provider<input maxLength={100} value={form.provider} onChange={(e) => setForm({ ...form, provider: e.target.value })} /></label>
            <label>Cost is
              <select value={form.cost_basis} onChange={(e) => setForm({ ...form, cost_basis: e.target.value })}>
                <option value="fixed">A fixed amount per month</option><option value="percent">A percent of pay</option>
              </select>
            </label>
            <label>Employee pays{form.cost_basis === 'percent' ? ' (%)' : ` (${cur})`}<input required type="number" min="0" max={form.cost_basis === 'percent' ? 100 : undefined} step="any" value={form.employee_cost} onChange={(e) => setForm({ ...form, employee_cost: e.target.value })} /></label>
            <label>Company pays{form.cost_basis === 'percent' ? ' (%)' : ` (${cur})`}<input required type="number" min="0" max={form.cost_basis === 'percent' ? 100 : undefined} step="any" value={form.employer_cost} onChange={(e) => setForm({ ...form, employer_cost: e.target.value })} /></label>
          </div>
          <div className="form-actions">
            <button type="button" onClick={() => setForm(null)}>Cancel</button>
            <button className="primary" disabled={busy}>Save plan</button>
          </div>
        </form>
      )}

      <div className="card table-wrap">
        {data.plans.length === 0 ? (
          <EmptyState compact icon="team" title="No benefit plans yet" line="Add the plans your company offers." />
        ) : (
          <table className={k.collapse}>
            <thead><tr><th>Plan</th><th className={k.lo}>Type</th><th className="num">Employee pays</th><th className="num">Company pays</th><th className="num">Enrolled</th><th /></tr></thead>
            <tbody>
              {data.plans.map((p) => (
                <tr key={p.id} className={p.is_active ? '' : 'muted'} tabIndex={0} style={{ cursor: 'pointer' }} aria-label={`Open plan ${p.name}`} onClick={(e) => { if (!(e.target as HTMLElement).closest('button, a, input, select')) { setOpenId(p.id); } }} onKeyDown={(e) => { if ((e.key === 'Enter' || e.key === ' ') && e.target === e.currentTarget) { e.preventDefault(); setOpenId(p.id); } }}>
                  <td>{p.name} {p.provider && <span className="muted">{p.provider}</span>}{!p.is_active && <> <span className="badge closed">Closed</span></>}</td>
                  <td className={k.lo}>{KIND[p.kind] || p.kind}</td>
                  <td className="num">{cost(p.cost_basis, p.employee_cost)}</td>
                  <td className="num">{cost(p.cost_basis, p.employer_cost)}</td>
                  <td className="num">{p.enrolled}</td>
                  <td className="num">
                    {data.can_edit && (
                      <>
                        <button type="button" className="ghost small" onClick={() => setForm(toForm(p))}>Edit</button>
                        <button type="button" className="ghost small" disabled={busy} onClick={async (e) => { if (p.is_active && !(await confirmDialog(`Close ${p.name}? Nobody new can join it.`))) return; setForm(null); save(e as any, { ...toForm(p), is_active: !p.is_active }); }}>{p.is_active ? 'Close' : 'Reopen'}</button>
                      </>
                    )}
                  </td>
                </tr>
              ))}
            </tbody>
          </table>
        )}
      </div>

      {(() => {
        const open = data.plans.find((p) => p.id === openId) || null;
        return (
          <Drawer open={!!open} title={open?.name || ''} subtitle={open ? `${KIND[open.kind] || open.kind}${open.provider ? ` · ${open.provider}` : ''}` : undefined} onClose={() => setOpenId(null)}
            footer={open && data.can_edit ? <button type="button" className="primary" onClick={() => { setForm(toForm(open)); setOpenId(null); }}>Edit plan</button> : undefined}>
            {open && (
              <dl className="stack">
                <div><dt className="stat-label">Employee pays</dt><dd className="stat-value">{cost(open.cost_basis, open.employee_cost)}</dd></div>
                <div><dt className="stat-label">Company pays</dt><dd>{cost(open.cost_basis, open.employer_cost)}</dd></div>
                <div><dt className="stat-label">Enrolled</dt><dd>{open.enrolled}</dd></div>
                <div><dt className="stat-label">Status</dt><dd>{open.is_active ? 'Open' : 'Closed'}</dd></div>
              </dl>
            )}
          </Drawer>
        );
      })()}
    </div>
  );
}
