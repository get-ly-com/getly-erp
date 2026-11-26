import { FormEvent, useCallback, useEffect, useState } from 'react';
import AppShell from '@/components/AppShell';
import CompNav from '@/components/CompNav';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import { SkeletonStats, SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { formatDate, money, today } from '@/lib/api';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import { CompareBars } from '@/components/ui/DataViz';
import k from '@/styles/compensation.module.css';
import { confirmDialog } from '@/components/ConfirmDialog';

export default function CompReviews() {
  return <AppShell><Reviews /></AppShell>;
}

type Cycle = { id: string; name: string; status: string; budget_pct: number; bonus_budget_pct: number; effective_date: string; due_date: string | null; people: number };
type Proposal = { id: string; name: string; pay_type: string; current_amount: number; current_annual: number; new_annual: number;
  compa_before: number | null; rating: number | null; merit_pct: number; suggested_pct: number; new_amount: number;
  bonus_amount: number; comment: string | null; status: string; last_error: string | null };
type Data = { currency: string; can_edit: boolean; cycles: Cycle[]; proposals: Proposal[] };

const BADGE: Record<string, string> = { draft: 'draft', planning: 'pending', calibration: 'pending', approved: 'approved', closed: 'posted', cancelled: 'cancelled' };
const STATUS: Record<string, string> = { draft: 'Draft', planning: 'Planning', approved: 'Approved', closed: 'Applied', cancelled: 'Cancelled', calibration: 'Calibration' };

function Reviews() {
  const [data, setData] = useState<Data | null>(null);
  const [cycleId, setCycleId] = useState('');
  const [error, setError] = useState('');
  const [form, setForm] = useState<null | { name: string; budget: string; bonus: string; effective: string }>(null);
  const [edits, setEdits] = useState<Record<string, { rating: string; merit: string; bonus: string; comment: string }>>({});
  const { busy, run } = useSubmit();

  const load = useCallback(async (id = cycleId) => {
    try {
      const result = await rpc<Data>('comp', 'cycles_overview', { p_cycle: id || null });
      setData(result);
      if (!id && result.cycles[0]) {
        setCycleId(result.cycles[0].id);
        setData(await rpc<Data>('comp', 'cycles_overview', { p_cycle: result.cycles[0].id }));
      }
      setEdits({});
      setError('');
    } catch (err: any) {
      setError(err.message);
    }
  }, [cycleId]);

  useEffect(() => { load(); }, []);

  const act = (label: string, fn: () => Promise<any>) => run(async () => {
    try {
      const result = await fn();
      toast.success(label, result?.applied !== undefined ? { detail: `${result.applied} applied${result.failed ? `, ${result.failed} failed` : ''}` } : undefined);
      await load();
    } catch (err: any) {
      setError(err.message);
    }
  });

  const create = (event: FormEvent) => {
    event.preventDefault();
    if (!form) return;
    return run(async () => {
      try {
        const id = await rpc<string>('comp', 'save_cycle', {
          p_cycle: null, p_name: form.name, p_budget_pct: Number(form.budget), p_bonus_budget_pct: Number(form.bonus),
          p_effective_date: form.effective, p_due_date: null
        });
        toast.success('Cycle created');
        setForm(null);
        setCycleId(id);
        await load(id);
      } catch (err: any) {
        setError(err.message);
      }
    });
  };

  const saveRow = (p: Proposal) => {
    const e = edits[p.id];
    if (!e) return;
    return act('Proposal saved', () => rpc('comp', 'update_proposal', {
      p_proposal: p.id, p_rating: e.rating ? Number(e.rating) : null, p_merit_pct: Number(e.merit), p_bonus: Number(e.bonus || 0), p_comment: e.comment
    }));
  };

  if (!data) {
    return <div className="stack"><CompNav />{error ? <ErrorNotice title="Could not load compensation" message={error} onRetry={() => load()} /> : <><SkeletonStats count={3} /><SkeletonTable rows={5} columns={7} /></>}</div>;
  }

  const cur = data.currency;
  const cycle = data.cycles.find((c) => c.id === cycleId);
  const planning = cycle?.status === 'planning' && data.can_edit;
  const payroll = data.proposals.reduce((s, p) => s + Number(p.current_annual || 0), 0);
  const increase = data.proposals.reduce((s, p) => s + (Number(p.new_annual) - Number(p.current_annual || 0)), 0);
  const bonuses = data.proposals.reduce((s, p) => s + Number(p.bonus_amount || 0), 0);
  const budget = cycle ? payroll * Number(cycle.budget_pct) / 100 : 0;
  const bonusBudget = cycle ? payroll * Number(cycle.bonus_budget_pct) / 100 : 0;
  const editOf = (p: Proposal) => edits[p.id] || { rating: p.rating ? String(p.rating) : '', merit: String(p.merit_pct), bonus: String(p.bonus_amount || 0), comment: p.comment || '' };

  return (
    <div className="stack">
      <CompNav />
      <div className="page-head">
        <div>
          <h1>Review cycles</h1>
          <p className="muted">Plan pay rises and bonuses against a budget. The merit matrix suggests a % from each person's rating and where they sit against their band midpoint.</p>
        </div>
        {data.can_edit && <button className="primary" onClick={() => setForm({ name: `${new Date().getFullYear()} pay review`, budget: '3', bonus: '0', effective: today() })}>New cycle</button>}
      </div>

      <ErrorNotice message={error} />

      {form && (
        <form className="card" onSubmit={create}>
          <h2>New review cycle</h2>
          <div className="form-grid">
            <label>Name<input required maxLength={100} value={form.name} onChange={(e) => setForm({ ...form, name: e.target.value })} /></label>
            <label>Pay rise budget (% of payroll)<input required type="number" min="0" max="50" step="0.1" value={form.budget} onChange={(e) => setForm({ ...form, budget: e.target.value })} /></label>
            <label>Bonus budget (% of payroll)<input required type="number" min="0" max="100" step="0.1" value={form.bonus} onChange={(e) => setForm({ ...form, bonus: e.target.value })} /></label>
            <label>New pay starts<input required type="date" value={form.effective} onChange={(e) => setForm({ ...form, effective: e.target.value })} /></label>
          </div>
          <div className="form-actions">
            <button type="button" onClick={() => setForm(null)}>Cancel</button>
            <button className="primary" disabled={busy}>Create cycle</button>
          </div>
        </form>
      )}

      {data.cycles.length === 0 ? (
        <div className="card"><EmptyState compact icon="money" title="No review cycles yet" line="Create one to plan this year's pay rises." action={data.can_edit ? { label: 'New cycle', onClick: () => setForm({ name: `${new Date().getFullYear()} pay review`, budget: '3', bonus: '0', effective: today() }) } : undefined} /></div>
      ) : (
        <div className="card">
          <div className="report-filters">
            <label>Cycle
              <select value={cycleId} onChange={(e) => { setCycleId(e.target.value); load(e.target.value); }}>
                {data.cycles.map((c) => <option key={c.id} value={c.id}>{c.name} · {STATUS[c.status] || c.status}</option>)}
              </select>
            </label>
          </div>
          {cycle && (
            <>
              <p>
                <span className={`badge ${BADGE[cycle.status] || ''}`}>{STATUS[cycle.status] || cycle.status}</span> · new pay from {formatDate(cycle.effective_date)} · {cycle.people} people
              </p>
              {data.proposals.length > 0 && (
                <div className="stats">
                  <div className="card"><span className="stat-label">Pay rises</span><span className="stat-value">{money(increase, cur)}</span><span className={increase > budget + 0.005 ? 'error small' : 'muted small'}>of {money(budget, cur)} budget</span></div>
                  <div className="card"><span className="stat-label">Bonuses</span><span className="stat-value">{money(bonuses, cur)}</span><span className={bonuses > bonusBudget + 0.005 ? 'error small' : 'muted small'}>of {money(bonusBudget, cur)} budget</span></div>
                  <div className="card"><span className="stat-label">Rise as % of payroll</span><span className="stat-value">{payroll ? ((increase / payroll) * 100).toFixed(2) : '0'}%</span></div>
                </div>
              )}
              {data.proposals.length > 0 && (
                <CompareBars rows={[
                  { label: 'Pay rise budget used', pct: budget ? (increase / budget) * 100 : 0, tone: increase > budget + 0.005 ? 'danger' : 'good' },
                  { label: 'Bonus budget used', pct: bonusBudget ? (bonuses / bonusBudget) * 100 : 0, tone: bonuses > bonusBudget + 0.005 ? 'danger' : 'good' },
                ]} />
              )}
              {planning && (() => {
                const unrated = data.proposals.filter((p) => !p.rating).length;
                const over = increase > budget + 0.005 || bonuses > bonusBudget + 0.005;
                return (unrated > 0 || over) && (
                  <div className={k.attention} role="note" aria-label="Before you approve" style={{ paddingLeft: 'var(--s-3)' }}>
                    <strong>Before you approve</strong>
                    <ul>
                      {unrated > 0 && <li><b>{unrated}</b> {unrated === 1 ? 'person has' : 'people have'} no rating yet.</li>}
                      {over && <li>Proposals are over budget. Lower merit or bonus amounts, or reapply suggestions.</li>}
                    </ul>
                  </div>
                );
              })()}
              {data.proposals.length > 0 && (
                <p aria-live="polite" className="small">
                  Pay rises <strong>{money(increase, cur)}</strong> of {money(budget, cur)} budget ({payroll ? ((increase / payroll) * 100).toFixed(2) : '0'}% of payroll)
                  {' · '}bonuses <strong>{money(bonuses, cur)}</strong> of {money(bonusBudget, cur)}
                  {increase > budget + 0.005 && <span className="error"> · over the pay rise budget</span>}
                  {bonuses > bonusBudget + 0.005 && <span className="error"> · over the bonus budget</span>}
                </p>
              )}
              {data.can_edit && (
                <div className="form-actions">
                  {cycle.status === 'draft' && <button className="primary" disabled={busy} onClick={() => act('Cycle started', () => rpc('comp', 'start_cycle', { p_cycle: cycle.id }))}>Start planning</button>}
                  {cycle.status === 'planning' && (
                    <>
                      <button type="button" disabled={busy} onClick={() => act('Suggestions reapplied', () => rpc('comp', 'resuggest', { p_cycle: cycle.id }))}>Reapply suggestions</button>
                      <button className="primary" disabled={busy} onClick={async () => (await confirmDialog('Approve this cycle? Proposals are locked after this.')) && act('Cycle approved', () => rpc('comp', 'approve_cycle', { p_cycle: cycle.id }))}>Approve</button>
                    </>
                  )}
                  {cycle.status === 'approved' && (
                    <button className="primary" disabled={busy || cycle.effective_date > today()} title={cycle.effective_date > today() ? `Available from ${formatDate(cycle.effective_date)}` : undefined}
                      onClick={async () => (await confirmDialog('Apply these pay changes? Each person\'s pay in HR is updated and bonuses go to payroll.')) && act('Pay changes applied', () => rpc('comp', 'apply_cycle', { p_cycle: cycle.id }))}>
                      {cycle.effective_date > today() ? `Apply from ${formatDate(cycle.effective_date)}` : 'Apply pay changes'}
                    </button>
                  )}
                  {['draft', 'planning', 'approved'].includes(cycle.status) && (
                    <button type="button" className="ghost" disabled={busy} onClick={async () => (await confirmDialog('Cancel this cycle?')) && act('Cycle cancelled', () => rpc('comp', 'cancel_cycle', { p_cycle: cycle.id }))}>Cancel cycle</button>
                  )}
                </div>
              )}
            </>
          )}
        </div>
      )}

      {cycle && data.proposals.length > 0 && (
        <div className="card table-wrap">
          <table className={k.collapse}>
            <thead><tr><th>Employee</th><th className="num">Current</th><th className={`num ${k.lo}`}>Compa</th><th>Rating</th><th className="num">Merit %</th><th className="num">New pay</th><th className="num">Bonus</th><th className={k.lo}>Comment</th><th /></tr></thead>
            <tbody>
              {data.proposals.map((p) => {
                const e = editOf(p);
                const dirty = !!edits[p.id];
                return (
                  <tr key={p.id}>
                    <td>{p.name}{p.last_error && <ErrorNotice message={p.last_error} />}</td>
                    <td className="num">{money(p.current_amount, cur)}{p.pay_type === 'hourly' && '/h'}</td>
                    <td className={`num ${k.lo}`}>{p.compa_before === null ? '—' : Number(p.compa_before).toFixed(2)}</td>
                    <td>
                      {planning ? (
                        <select aria-label={`Rating for ${p.name}`} value={e.rating} onChange={(ev) => setEdits({ ...edits, [p.id]: { ...e, rating: ev.target.value } })}>
                          <option value="">Not rated</option>{[1, 2, 3, 4, 5].map((n) => <option key={n} value={n}>{n}</option>)}
                        </select>
                      ) : (p.rating || '—')}
                    </td>
                    <td className="num">
                      {planning ? (
                        <input aria-label={`Merit % for ${p.name}`} type="number" min="0" max="50" step="0.1" style={{ width: 72 }} value={e.merit} onChange={(ev) => setEdits({ ...edits, [p.id]: { ...e, merit: ev.target.value } })} />
                      ) : `${Number(p.merit_pct)}%`}
                      <div className="muted">suggested {Number(p.suggested_pct)}%</div>
                    </td>
                    <td className="num">{money(planning ? Number(p.current_amount) * (1 + Number(e.merit || 0) / 100) : p.new_amount, cur)}</td>
                    <td className="num">
                      {planning ? (
                        <input aria-label={`Bonus for ${p.name}`} type="number" min="0" step="any" style={{ width: 96 }} value={e.bonus} onChange={(ev) => setEdits({ ...edits, [p.id]: { ...e, bonus: ev.target.value } })} />
                      ) : money(p.bonus_amount, cur)}
                    </td>
                    <td className={k.lo}>
                      {planning ? (
                        <input aria-label={`Comment for ${p.name}`} maxLength={500} value={e.comment} onChange={(ev) => setEdits({ ...edits, [p.id]: { ...e, comment: ev.target.value } })} />
                      ) : <span className="muted">{p.comment || ''}</span>}
                    </td>
                    <td className="num">{planning && dirty && <button type="button" className="small" disabled={busy} onClick={() => saveRow(p)}>Save</button>}</td>
                  </tr>
                );
              })}
            </tbody>
          </table>
        </div>
      )}
    </div>
  );
}
