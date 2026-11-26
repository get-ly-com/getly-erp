import { useState } from 'react';
import AccountingNav from '@/components/AccountingNav';
import { PageHead } from '@/components/AccountingKit';
import AppShell from '@/components/AppShell';
import { Tabs, useAccountingData, useAction } from '@/components/IndustryKit';
import ErrorNotice from '@/components/ErrorNotice';
import kit from '@/styles/accounting.module.css';
import { SkeletonTable } from '@/components/Skeleton';
import { formatDate, money } from '@/lib/api';
import { rpc } from '@/lib/db';
import { confirmDialog } from '@/components/ConfirmDialog';

// Capital projects over several years, carrying unspent budget into next year, and transfers between budget lines
// that go through your approval chain.
export default function BudgetPlanning() {
  return <AppShell><PlanningApp /></AppShell>;
}

const WHO: Record<string, string> = { owner: 'An owner', manager: 'An owner or admin', user: 'A named person' };

function PlanningApp() {
  const { data, error, reload } = useAccountingData<any>('ps_budget_planning');
  const { busy, act } = useAction(reload);
  const [tab, setTab] = useState<'projects' | 'carry' | 'transfers'>('projects');
  const [project, setProject] = useState<any | null>(null);
  const [carry, setCarry] = useState<any | null>(null);
  const [rules, setRules] = useState<any[] | null>(null);
  const [transfer, setTransfer] = useState<any | null>(null);

  if (!data) return <div className="stack"><AccountingNav />{error ? <ErrorNotice title="Budget planning didn’t load" message={error} onRetry={reload} /> : <SkeletonTable rows={5} columns={6} />}</div>;
  const fy = data.fiscal_year;
  const lineLabel = (l: any) => `${l.fiscal_year} · ${l.fund} · ${l.account} (${money(l.available)} free)`;
  const years = (p: any) => Array.from({ length: Math.max(0, Number(p.end_fy) - Number(p.start_fy) + 1) }, (_, i) => Number(p.start_fy) + i);

  const mine = data.transfers.filter((t: any) => t.can_decide);
  const unadopted = data.projects.filter((p: any) => p.phases.some((h: any) => Number(h.fiscal_year) === Number(fy) && !h.adopted && Number(h.amount) > 0));

  return (
    <div className="stack">
      <AccountingNav />
      <PageHead title="Multi-year budgets and transfers" line="Capital projects phased over several years, carry-forward of unspent money, and budget transfers with approvals." />
      {(mine.length > 0 || unadopted.length > 0) && (
        <div className={`card ${kit.attention}`} role="note" aria-label="Needs attention">
          <strong>Needs attention</strong>
          <ul>
            {mine.length > 0 && <li>{mine.length} budget transfer{mine.length === 1 ? '' : 's'} waiting for your approval <button type="button" className="small ghost" onClick={() => setTab('transfers')}>Review</button></li>}
            {unadopted.length > 0 && <li>{unadopted.length} capital project{unadopted.length === 1 ? ' has' : 's have'} {fy} money not yet in the budget <button type="button" className="small ghost" onClick={() => setTab('projects')}>See projects</button></li>}
          </ul>
        </div>
      )}
      <Tabs value={tab} onChange={setTab} options={[['projects', 'Capital projects'], ['carry', 'Carry forward'], ['transfers', 'Transfers']]} />

      {tab === 'projects' && <>
        {data.can_edit && <button onClick={() => setProject({ start_fy: fy, end_fy: fy + 2, phases: {} })}>New project</button>}
        {project && (
          <form className="card" onSubmit={(e) => { e.preventDefault();
            act(() => rpc('accounting', 'ps_project_save', { p_data: { ...project, phases: years(project).map((y) => ({ fiscal_year: y, amount: Number(project.phases[y] || 0) })) } }), 'Project saved').then((r) => r && setProject(null)); }}>
            <div className="form-grid">
              <label>Project<input required value={project.name || ''} onChange={(e) => setProject({ ...project, name: e.target.value })} /></label>
              <label>Fund<select required value={project.fund_id || ''} onChange={(e) => setProject({ ...project, fund_id: e.target.value })}><option value="">Choose…</option>{data.funds.map((f: any) => <option key={f.id} value={f.id}>{f.name}</option>)}</select></label>
              <label>Account<select required value={project.account_id || ''} onChange={(e) => setProject({ ...project, account_id: e.target.value })}><option value="">Choose…</option>{data.accounts.map((a: any) => <option key={a.id} value={a.id}>{a.code} {a.name}</option>)}</select></label>
              <label>First year<input type="number" value={project.start_fy} onChange={(e) => setProject({ ...project, start_fy: e.target.value })} /></label>
              <label>Last year<input type="number" value={project.end_fy} onChange={(e) => setProject({ ...project, end_fy: e.target.value })} /></label>
            </div>
            <h3>Money per year</h3>
            <div className="form-grid">{years(project).map((y) => <label key={y}>{y}<input type="number" min="0" step="0.01" value={project.phases[y] ?? ''} onChange={(e) => setProject({ ...project, phases: { ...project.phases, [y]: e.target.value } })} /></label>)}</div>
            <div className="form-actions"><button type="button" onClick={() => setProject(null)}>Cancel</button><button className="primary" disabled={busy}>Save</button></div>
          </form>
        )}
        {data.projects.map((p: any) => (
          <div key={p.id} className="card">
            <div className="row" style={{ justifyContent: 'space-between', flexWrap: 'wrap' }}><strong>{p.name}</strong><span className="muted small">{p.fund} · {p.account} · {p.start_fy}–{p.end_fy}</span></div>
            <p className="small">Total {money(p.total)} · spent so far {money(p.spent)}</p>
            <table><thead><tr><th>Year</th><th className="num">Phased</th><th>In the budget</th></tr></thead>
              <tbody>{p.phases.map((h: any) => <tr key={h.fiscal_year}><td>{h.fiscal_year}</td><td className="num">{money(h.amount)}</td>
                <td>{h.adopted ? 'Yes' : data.can_edit && Number(h.amount) > 0 ? <button className="small" onClick={() => act(() => rpc('accounting', 'ps_project_adopt_year', { p_project: p.id, p_fy: h.fiscal_year }), `${h.fiscal_year} added to the budget`)}>Add to {h.fiscal_year} budget</button> : 'No'}</td></tr>)}</tbody></table>
            {data.can_edit && <button className="small" onClick={() => setProject({ ...p, phases: Object.fromEntries(p.phases.map((h: any) => [h.fiscal_year, h.amount])) })}>Edit</button>}
          </div>
        ))}
        {data.projects.length === 0 && <p className="muted">No capital projects yet.</p>}
      </>}

      {tab === 'carry' && <>
        <p className="muted small">Budget lines marked “carry forward” move their unspent, uncommitted money into the same fund and account next year. Capital project lines are marked automatically.</p>
        <div className="row" style={{ gap: 8 }}>
          {[fy - 1, fy].map((y) => <button key={y} onClick={async () => { try { setCarry(await rpc('accounting', 'ps_carry_forward', { p_from_fy: y, p_apply: false })); } catch (err: any) { window.alert(err.message); } }}>Preview {y} → {y + 1}</button>)}
        </div>
        {carry && (
          <div className="card">
            <h2>{carry.from_fy} → {carry.from_fy + 1}: {money(carry.total)}</h2>
            {carry.lines.map((l: any) => <div key={l.appropriation_id} className="small">{l.fund} · {l.account}: {money(l.amount)}</div>)}
            {carry.lines.length === 0 && <p className="muted">Nothing to carry forward.</p>}
            <div className="form-actions"><button onClick={() => setCarry(null)}>Close</button>
              {data.can_edit && carry.lines.length > 0 && <button className="primary" disabled={busy} onClick={() => act(() => rpc('accounting', 'ps_carry_forward', { p_from_fy: carry.from_fy, p_apply: true }), 'Carried forward').then((r) => r && setCarry(null))}>Carry forward</button>}</div>
          </div>
        )}
        <div className="card table-wrap">
          <table><thead><tr><th>Year</th><th>Fund</th><th>Account</th><th className="num">Budget</th><th className="num">Free</th><th>Carry forward</th></tr></thead>
            <tbody>{data.lines.map((l: any) => <tr key={l.id}><td>{l.fiscal_year}</td><td>{l.fund}</td><td>{l.account}</td><td className="num">{money(l.budget)}</td><td className="num">{money(l.available)}</td>
              <td><input type="checkbox" checked={l.carry_forward} disabled={!data.can_edit} onChange={(e) => act(() => rpc('accounting', 'ps_set_carry_forward', { p_appropriation: l.id, p_on: e.target.checked }), 'Saved')} /></td></tr>)}</tbody></table>
        </div>
        {data.carry_runs.map((r: any) => <div key={r.from_fy} className="small muted">{r.from_fy} carried forward {money(r.total)} on {formatDate(r.created_at)}</div>)}
      </>}

      {tab === 'transfers' && <>
        <div className="row" style={{ gap: 8 }}>
          <button onClick={() => setTransfer({})}>Request a transfer</button>
          {data.can_edit && <button onClick={() => setRules(data.rules.length ? data.rules : [{ label: 'Finance approval', min_amount: 0, approver: 'manager' }])}>Approval chain</button>}
        </div>
        {rules && (
          <form className="card" onSubmit={(e) => { e.preventDefault(); act(() => rpc('accounting', 'ps_transfer_rules_save', { p_rules: rules.map((r, i) => ({ ...r, step: i + 1 })) }), 'Approval chain saved').then((r) => r && setRules(null)); }}>
            <p className="muted small">Steps run in order. A transfer goes through every step whose amount it reaches. Nobody approves their own request or two steps of one transfer.</p>
            {rules.map((r, i) => (
              <div key={i} className="form-grid">
                <label>Step {i + 1}<input required value={r.label} onChange={(e) => { const x = [...rules]; x[i] = { ...r, label: e.target.value }; setRules(x); }} /></label>
                <label>From amount<input type="number" min="0" value={r.min_amount} onChange={(e) => { const x = [...rules]; x[i] = { ...r, min_amount: e.target.value }; setRules(x); }} /></label>
                <label>Approved by<select value={r.approver} onChange={(e) => { const x = [...rules]; x[i] = { ...r, approver: e.target.value }; setRules(x); }}>{Object.entries(WHO).map(([k, v]) => <option key={k} value={k}>{v}</option>)}</select></label>
                {r.approver === 'user' && <label>Person<select value={r.approver_user || ''} onChange={(e) => { const x = [...rules]; x[i] = { ...r, approver_user: e.target.value }; setRules(x); }}><option value="">Choose…</option>
                  {data.members.map((m: any) => <option key={m.user_id} value={m.user_id}>{m.email || m.user_id} ({m.role})</option>)}</select></label>}
                <button type="button" className="small" onClick={() => setRules(rules.filter((_, k) => k !== i))}>Remove</button>
              </div>
            ))}
            <button type="button" onClick={() => setRules([...rules, { label: 'Owner sign-off', min_amount: 10000, approver: 'owner' }])}>Add step</button>
            <div className="form-actions"><button type="button" onClick={() => setRules(null)}>Cancel</button><button className="primary" disabled={busy}>Save</button></div>
          </form>
        )}
        {transfer && (
          <form className="card" onSubmit={(e) => { e.preventDefault(); act(() => rpc('accounting', 'ps_transfer_request', { p_from: transfer.from, p_to: transfer.to, p_amount: Number(transfer.amount), p_reason: transfer.reason }), 'Transfer sent for approval').then((r) => r && setTransfer(null)); }}>
            <div className="form-grid">
              <label>Move from<select required value={transfer.from || ''} onChange={(e) => setTransfer({ ...transfer, from: e.target.value })}><option value="">Choose…</option>{data.lines.map((l: any) => <option key={l.id} value={l.id}>{lineLabel(l)}</option>)}</select></label>
              <label>Move to<select required value={transfer.to || ''} onChange={(e) => setTransfer({ ...transfer, to: e.target.value })}><option value="">Choose…</option>{data.lines.map((l: any) => <option key={l.id} value={l.id}>{lineLabel(l)}</option>)}</select></label>
              <label>Amount<input required type="number" min="0.01" step="0.01" value={transfer.amount || ''} onChange={(e) => setTransfer({ ...transfer, amount: e.target.value })} /></label>
              <label>Reason<input required value={transfer.reason || ''} onChange={(e) => setTransfer({ ...transfer, reason: e.target.value })} /></label>
            </div>
            <div className="form-actions"><button type="button" onClick={() => setTransfer(null)}>Cancel</button><button className="primary" disabled={busy}>Send for approval</button></div>
          </form>
        )}
        <div className="card table-wrap">
          <table className={kit.collapse}><thead><tr><th className={kit.lo}>#</th><th>From → to</th><th className="num">Amount</th><th className={kit.lo}>Reason</th><th>Approvals</th><th /></tr></thead>
            <tbody>{data.transfers.map((t: any) => (
              <tr key={t.id}><td className={kit.lo}>{t.number}</td><td>{t.from}<div className="muted small">→ {t.to}</div></td><td className="num">{money(t.amount)}</td><td className={kit.lo}>{t.reason}</td>
                <td>{t.status === 'pending' ? `Step ${t.current_step} of ${t.steps.length}: ${t.steps[t.current_step - 1]?.label}` : t.status}
                  {t.approvals.map((a: any, i: number) => <div key={i} className="muted small">Step {a.step} {a.decision}{a.note ? ` · ${a.note}` : ''}</div>)}</td>
                <td>{t.can_decide && <span className="row" style={{ gap: 6 }}>
                  <button className="small" onClick={() => act(() => rpc('accounting', 'ps_transfer_decide', { p_id: t.id, p_approve: true, p_note: null }), 'Approved')}>Approve</button>
                  <button className="small" onClick={() => { const n = window.prompt('Why turn it down?'); if (n) act(() => rpc('accounting', 'ps_transfer_decide', { p_id: t.id, p_approve: false, p_note: n }), 'Turned down'); }}>Turn down</button></span>}
                  {t.status === 'pending' && t.requested_by === data.me && <button className="small" onClick={async () => (await confirmDialog(`Withdraw transfer ${t.number}?`)) && act(() => rpc('accounting', 'ps_transfer_decide', { p_id: t.id, p_approve: false, p_note: null }), 'Withdrawn')}>Withdraw</button>}</td></tr>
            ))}</tbody></table>
          {data.transfers.length === 0 && <p className="muted">No transfers yet.</p>}
        </div>
      </>}
    </div>
  );
}
