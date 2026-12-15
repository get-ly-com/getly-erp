import { useCallback, useEffect, useMemo, useState } from 'react';
import AnalyticsNav from '@/components/AnalyticsNav';
import AppShell, { useAccount } from '@/components/AppShell';
import ErrorNotice from '@/components/ErrorNotice';
import { Card, LineChart, Stat } from '@/components/PlanningKit';
import { SkeletonStats } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';
import { money } from '@/lib/planning';
import useSubmit from '@/lib/useSubmit';
import p from '@/styles/planning.module.css';

// Business Twin: move a few levers and see the next months of sales, costs, profit, tax and cash
// next to "no change". Worked out by rules from the company's latest CEO snapshot (migration 5200);
// no AI. Owners and admins can save scenarios; accountants can try them.

type Levers = {
  months: number; price_change_pct: number; volume_change_pct: number; expense_change_pct: number;
  new_staff: number; staff_monthly_cost: number; hire_month: number;
  one_off_spend: number; one_off_month: number; collect_faster_days: number;
};
type Baseline = {
  role: string; base: string; has_data: boolean; as_of: string | null; revenue: number; expenses: number; cash: number;
  ar_outstanding: number; dso_days: number; headcount: number; tax_rate: number; tax_rate_set: boolean; staff_cost_estimate: number;
  staff_cost_source?: 'payroll' | 'estimate';
};
type Month = { month: number; revenue: number; costs: number; tax: number; profit: number; cash: number; base_revenue: number; base_profit: number; base_cash: number };
type Totals = {
  revenue: number; profit: number; end_cash: number; base_revenue: number; base_profit: number; base_end_cash: number;
  lowest_cash: number; lowest_cash_month: number; cash_goes_negative: boolean; first_negative_month: number | null;
};
type Projection = { baseline: Baseline; months: Month[]; totals: Totals; why: string[]; levers: Levers };
type Saved = { id: string; name: string; levers: Levers; updated_at: string };

const START: Omit<Levers, 'staff_monthly_cost'> = {
  months: 12, price_change_pct: 0, volume_change_pct: 0, expense_change_pct: 0, new_staff: 0, hire_month: 1,
  one_off_spend: 0, one_off_month: 1, collect_faster_days: 0
};

const FIELDS: { key: keyof Levers; label: string; hint: string; step?: number }[] = [
  { key: 'price_change_pct', label: 'Price change %', hint: 'e.g. 8 raises every price by 8%' },
  { key: 'volume_change_pct', label: 'More or less work %', hint: 'jobs, orders or customers' },
  { key: 'expense_change_pct', label: 'Running cost change %', hint: 'rent, supplies, everything else' },
  { key: 'new_staff', label: 'New staff', hint: 'negative if people leave' },
  { key: 'staff_monthly_cost', label: 'Cost per person a month', hint: 'pay plus extras' },
  { key: 'hire_month', label: 'Staff start in month', hint: '1 = next month' },
  { key: 'one_off_spend', label: 'One-off spend', hint: 'a van, a fit-out, a deposit' },
  { key: 'one_off_month', label: 'Spend in month', hint: '1 = next month' },
  { key: 'collect_faster_days', label: 'Get paid days sooner', hint: 'shorter payment terms' },
  { key: 'months', label: 'Months ahead', hint: '1 to 36' }
];

const DEBOUNCE_MS = 350;

export default function TwinPage() {
  return <AppShell><Twin /></AppShell>;
}

function Twin() {
  const account = useAccount();
  const tenant = account?.tenantId || '';
  const [levers, setLevers] = useState<Levers | null>(null);
  const [result, setResult] = useState<Projection | null>(null);
  const [saved, setSaved] = useState<Saved[]>([]);
  const [name, setName] = useState('');
  const [editing, setEditing] = useState<string | null>(null);
  const [error, setError] = useState('');
  const busy = useSubmit();

  const loadSaved = useCallback(() => rpc<Saved[]>('analytics', 'twin_scenarios_list').then(setSaved).catch(() => setSaved([])), []);

  // First load: the baseline gives the starting cost per new person
  useEffect(() => {
    if (!tenant) return;
    rpc<Baseline>('analytics', 'twin_baseline')
      .then((b) => setLevers({ ...START, staff_monthly_cost: b.staff_cost_estimate }))
      .catch((err) => setError(err.message));
    loadSaved();
  }, [tenant, loadSaved]);

  // Re-project shortly after the last change
  useEffect(() => {
    if (!levers) return;
    let live = true;
    const t = setTimeout(() => {
      rpc<Projection>('analytics', 'twin_project', { p_levers: levers })
        .then((r) => { if (live) { setResult(r); setError(''); } })
        .catch((err) => { if (live) setError(err.message); });
    }, DEBOUNCE_MS);
    return () => { live = false; clearTimeout(t); };
  }, [levers]);

  const set = (key: keyof Levers, raw: string) => {
    const v = raw === '' || raw === '-' ? 0 : Number(raw);
    if (!Number.isFinite(v)) return;
    setLevers((l) => (l ? { ...l, [key]: v } : l));
  };

  const b = result?.baseline;
  const cur = b?.base || 'USD';
  const canSave = b?.role === 'owner' || b?.role === 'admin';
  const fmt = (v: number) => money(v, cur);

  const save = () => busy.run(async () => {
    if (!levers || !name.trim()) { toast.error('Give the scenario a name'); return; }
    try {
      await rpc('analytics', 'twin_scenario_save', { p_id: editing, p_name: name.trim(), p_levers: levers });
      toast.success('Scenario saved'); setEditing(null); setName(''); loadSaved();
    } catch (err: any) { toast.error('Not saved', { detail: err.message }); }
  });
  const remove = (s: Saved) => busy.run(async () => {
    try { await rpc('analytics', 'twin_scenario_delete', { p_id: s.id }); toast.success('Deleted'); loadSaved(); }
    catch (err: any) { toast.error('Not deleted', { detail: err.message }); }
  });
  const open = (s: Saved) => { setLevers(s.levers); setName(s.name); setEditing(s.id); };
  const reset = () => b && (setLevers({ ...START, staff_monthly_cost: b.staff_cost_estimate }), setEditing(null), setName(''));

  const chart = useMemo(() => {
    if (!result) return null;
    // the chart reads real dates: month 1 is the month after the snapshot
    const from = result.baseline.as_of ? new Date(`${result.baseline.as_of}T00:00:00Z`) : new Date();
    const months = result.months.map((m) => {
      const d = new Date(Date.UTC(from.getUTCFullYear(), from.getUTCMonth() + m.month, 1));
      return d.toISOString().slice(0, 10);
    });
    return {
      months,
      series: [
        { key: 'cash', label: 'Cash with your change', className: p.series1, values: result.months.map((m) => m.cash) },
        { key: 'base', label: 'Cash with no change', className: p.lineActual, values: result.months.map((m) => m.base_cash) }
      ]
    };
  }, [result]);

  if (error && !result) return <div className="stack"><AnalyticsNav /><ErrorNotice message={error} /></div>;

  const t = result?.totals;
  const diff = (a: number, base: number) => {
    const d = a - base;
    return `${d >= 0 ? '+' : ''}${fmt(d)} vs no change`;
  };

  return (
    <div className="stack">
      <AnalyticsNav />
      <div className="page-head">
        <div>
          <h1>Business twin</h1>
          <p className="muted">Try a change before you make it. Move the numbers and see sales, profit and cash month by month,
            next to what happens if nothing changes. Worked out from your last 30 days{b?.as_of ? ` (to ${b.as_of})` : ''}.</p>
        </div>
        <button type="button" className="btn ghost" onClick={reset}>Start again</button>
      </div>

      {error && <ErrorNotice message={error} />}
      {b && !b.has_data && <p className="muted">Your CEO numbers have not been worked out yet, so everything starts at zero. Open the CEO view and press Recalculate now.</p>}

      {!t || !levers ? <SkeletonStats /> : (
        <div className={p.grid3}>
          <Stat label={`Sales over ${levers.months} months`} value={fmt(t.revenue)} note={diff(t.revenue, t.base_revenue)} />
          <Stat label="Profit after tax" value={fmt(t.profit)} note={diff(t.profit, t.base_profit)} tone={t.profit >= t.base_profit ? 'good' : 'bad'} />
          <Stat label="Cash at the end" value={fmt(t.end_cash)} note={diff(t.end_cash, t.base_end_cash)} tone={t.end_cash >= 0 ? 'good' : 'bad'} />
          <Stat label="Lowest cash" value={fmt(t.lowest_cash)} tone={t.cash_goes_negative ? 'bad' : 'good'}
            note={t.cash_goes_negative ? `Below zero from month ${t.first_negative_month}` : 'Stays above zero'} />
        </div>
      )}

      <div className={p.grid2}>
        <Card title="Your change">
          {levers && (
            <div className={p.grid3}>
              {FIELDS.map((f) => (
                <label key={f.key} className="field">
                  <span>{f.label}</span>
                  <input type="number" inputMode="decimal" value={levers[f.key]} onChange={(e) => set(f.key, e.target.value)} />
                  <small className="muted">{f.hint}</small>
                </label>
              ))}
            </div>
          )}
        </Card>
        <Card title="Why these numbers">
          <ul>{(result?.why || []).map((w) => <li key={w}>{w}</li>)}</ul>
          {b && <p className="muted">Starting from: sales {fmt(b.revenue)} and costs {fmt(b.expenses)} a month, cash {fmt(b.cash)},
            {' '}{b.headcount} staff, customers owe {fmt(b.ar_outstanding)}. Cost per new person starts at {fmt(b.staff_cost_estimate)},
            {' '}{b.staff_cost_source === 'payroll' ? 'the average monthly pay on your payroll' : 'a rough guess because payroll is not set up yet; type your own figure'}.</p>}
        </Card>
      </div>

      {chart && <Card title="Cash month by month"><LineChart title="Cash month by month" months={chart.months} series={chart.series} format={fmt} /></Card>}

      {result && (
        <Card title="Month by month">
          <div className={p.gridWrap}>
            <table className={p.gridTable}>
              <thead><tr><th>Month</th><th>Sales</th><th>Costs</th><th>Tax</th><th>Profit</th><th>Cash</th><th>Cash, no change</th></tr></thead>
              <tbody>
                {result.months.map((m) => (
                  <tr key={m.month}>
                    <td>Month {m.month}</td><td>{fmt(m.revenue)}</td><td>{fmt(m.costs)}</td><td>{fmt(m.tax)}</td>
                    <td>{fmt(m.profit)}</td><td>{fmt(m.cash)}</td><td>{fmt(m.base_cash)}</td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
        </Card>
      )}

      <Card title="Saved scenarios" aside={canSave ? undefined : 'Only the owner and admins can save'}>
        {canSave && (
          <div style={{ display: 'flex', gap: 8, flexWrap: 'wrap', marginBottom: 12 }}>
            <input placeholder="Name, e.g. Hire 2 and raise prices 8%" value={name} maxLength={120} onChange={(e) => setName(e.target.value)} style={{ flex: 1, minWidth: 220 }} />
            <button type="button" className="btn" disabled={busy.busy} onClick={save}>{editing ? 'Update scenario' : 'Save scenario'}</button>
          </div>
        )}
        {saved.length === 0 ? <p className="muted">Nothing saved yet.</p> : (
          <ul>
            {saved.map((s) => (
              <li key={s.id} style={{ display: 'flex', gap: 8, alignItems: 'center' }}>
                <span style={{ flex: 1 }}>{s.name}</span>
                <button type="button" className="btn ghost small" onClick={() => open(s)}>Open</button>
                {canSave && <button type="button" className="btn ghost small" disabled={busy.busy} onClick={() => remove(s)}>Delete</button>}
              </li>
            ))}
          </ul>
        )}
      </Card>
    </div>
  );
}
