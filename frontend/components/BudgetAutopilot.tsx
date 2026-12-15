import NewTag from '@/components/NewTag';
import { useCallback, useEffect, useState } from 'react';
import Link from 'next/link';
import { useAccount } from '@/components/AppShell';
import { Card } from '@/components/PlanningKit';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';
import { compactMoney } from '@/lib/format';

// Budget autopilot (migration 5830): next year's budget built from the last 12 months and the trend, for the owner to
// review and accept, and each month the five biggest gaps between budget and actual explained in plain words.
// Owners, admins and accountants see it (accepting is for owners and admins). Nothing is drawn before 5830 is applied.

type Gap = { account_id: string; code: string; account: string; type: 'revenue' | 'expense'; budgeted: number; actual: number; gap: number; gap_pct: number | null; bad: boolean; explain: string };
type Variance = {
  has_budget: boolean; month: string; budget?: string; gaps?: Gap[]; gaps_total?: number;
  revenue_budget?: number; revenue_actual?: number; cost_budget?: number; cost_actual?: number;
};
type Card_ = { currency: string; next_year: number; draft_due: boolean; variance: Variance };
type Item = { account_id: string; code: string; account: string; type: 'revenue' | 'expense'; trailing_12m: number; total: number; growth_pct: number; why: string };
type Plan = { year: number; items: Item[]; left_out: string[]; revenue: number; costs: number; has_budget: boolean };

export default function BudgetAutopilot() {
  const isManager = !!useAccount()?.isManager;
  const [c, setC] = useState<Card_ | null>(null);
  const [plan, setPlan] = useState<Plan | null>(null);
  const [skip, setSkip] = useState<string[]>([]);
  const [busy, setBusy] = useState(false);

  const load = useCallback(() => { rpc<Card_>('analytics', 'budget_autopilot').then(setC).catch(() => setC(null)); }, []);
  useEffect(load, [load]);
  if (!c) return null;

  const v = c.variance;
  const showVariance = v.has_budget && !!v.gaps && v.gaps.length > 0;
  const showDraft = c.draft_due;
  if (!showVariance && !showDraft) return null;

  const m = (n: number) => compactMoney(Number(n) || 0, c.currency);
  const monthName = new Date(v.month + 'T00:00:00').toLocaleString('en', { month: 'long', year: 'numeric' });

  const openPlan = async () => {
    setBusy(true);
    try { setPlan(await rpc<Plan>('analytics', 'budget_autopilot_plan', { p_year: c.next_year })); setSkip([]); }
    catch (err: any) { toast.error('Couldn’t build the draft', { detail: err.message }); }
    finally { setBusy(false); }
  };
  const accept = async () => {
    if (!plan) return;
    setBusy(true);
    try {
      await rpc('analytics', 'budget_autopilot_accept', { p_year: plan.year, p_skip: skip });
      toast.success(`${plan.year} budget saved`, { detail: 'You can edit it on the Budgets page.' });
      setPlan(null);
      load();
    } catch (err: any) { toast.error('That didn’t work', { detail: err.message }); }
    finally { setBusy(false); }
  };
  const toggle = (id: string) => setSkip((s) => (s.includes(id) ? s.filter((x) => x !== id) : [...s, id]));

  return (
    <div id="budget">
      <Card title={<><NewTag />Budget autopilot</>} aside={<Link href="/dashboard/accounting/budgets" className="muted small">Budgets</Link>}>
        {showDraft && (
          <div className="stack" style={{ gap: 8 }}>
            <p style={{ margin: 0 }}><strong>Your {c.next_year} budget can be drafted now.</strong> It is built from your last 12 months, with growth where the year before shows it and the same busy and quiet months.</p>
            {!plan && <p style={{ margin: 0 }}><button type="button" className="button primary" disabled={busy} onClick={openPlan}>Review the {c.next_year} draft</button></p>}
            {plan && (
              <div className="stack" style={{ gap: 8 }}>
                {plan.has_budget && <p className="muted" style={{ margin: 0 }}>A {plan.year} budget already exists, so this draft cannot be saved.</p>}
                {!plan.items.length && <p className="muted" style={{ margin: 0 }}>There are no actuals to build a draft from yet.</p>}
                {!!plan.items.length && (
                  <>
                    <p style={{ margin: 0 }}>Sales {m(plan.revenue)} · Costs {m(plan.costs)} · Result {m(plan.revenue - plan.costs)}. Untick any account you want to leave out.</p>
                    <div style={{ maxHeight: 320, overflow: 'auto' }}>
                      <table>
                        <thead><tr><th /><th>Account</th><th>Last 12 months</th><th>{plan.year} budget</th><th>How</th></tr></thead>
                        <tbody>
                          {plan.items.map((i) => (
                            <tr key={i.account_id} style={skip.includes(i.account_id) ? { opacity: 0.5 } : undefined}>
                              <td><input type="checkbox" aria-label={`Include ${i.account}`} checked={!skip.includes(i.account_id)} onChange={() => toggle(i.account_id)} /></td>
                              <td>{i.code} {i.account}</td>
                              <td>{m(i.trailing_12m)}</td>
                              <td>{m(i.total)}</td>
                              <td className="muted small">{i.why}</td>
                            </tr>
                          ))}
                        </tbody>
                      </table>
                    </div>
                    {!!plan.left_out.length && <p className="muted small" style={{ margin: 0 }}>Left out (no net activity): {plan.left_out.join(', ')}</p>}
                    <p style={{ margin: 0 }}>
                      {isManager && !plan.has_budget && <button type="button" className="button primary" disabled={busy || skip.length >= plan.items.length} onClick={accept}>Accept and save</button>}{' '}
                      <button type="button" className="button" onClick={() => setPlan(null)}>Close</button>
                      {!isManager && <span className="muted small"> Only an owner or admin can accept it.</span>}
                    </p>
                  </>
                )}
              </div>
            )}
          </div>
        )}

        {showVariance && (
          <div className="stack" style={{ gap: 8, marginTop: showDraft ? 16 : 0 }}>
            <p style={{ margin: 0 }}>
              <strong>{monthName} against the budget.</strong>{' '}
              Sales {m(v.revenue_actual || 0)} of {m(v.revenue_budget || 0)} budgeted · Costs {m(v.cost_actual || 0)} of {m(v.cost_budget || 0)}.
              {(v.gaps_total || 0) > (v.gaps?.length || 0) ? ` The ${v.gaps?.length} biggest of ${v.gaps_total} gaps:` : ' The gaps worth a look:'}
            </p>
            <ol style={{ margin: 0, paddingLeft: 20 }}>
              {v.gaps!.map((g) => (
                <li key={g.account_id} style={{ marginBottom: 6 }}>
                  <strong style={{ color: g.bad ? 'var(--danger, #b42318)' : 'var(--ok, #067647)' }}>{g.code} {g.account}</strong>
                  <span> {g.explain}</span>
                </li>
              ))}
            </ol>
          </div>
        )}
      </Card>
    </div>
  );
}
