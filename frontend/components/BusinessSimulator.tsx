import { useRouter } from 'next/router';
import { ChangeEvent, useCallback, useEffect, useMemo, useRef, useState } from 'react';
import { Card, LineChart, Stat } from '@/components/PlanningKit';
import { toast } from '@/components/Toast';
import { confirmDialog } from '@/components/ConfirmDialog';
import { rpc } from '@/lib/db';
import SimRipple from '@/components/SimRipple';
import CheckBack, { CheckBackResult } from '@/components/CheckBack';
import { compact, money, monthLabel } from '@/lib/planning';
import p from '@/styles/planning.module.css';

// Business simulator (migration 1631): combine several changes (hiring, marketing, prices, a new fixed cost,
// sales growth, a one-off investment) and see months of sales, costs, profit, cash and headcount, with a
// low / expected / high range and which change moves the result most. Starts from the company's own books,
// HR pay and cash; plain arithmetic in planning.sim_run, no AI. Hides itself if the functions aren't there
// or the person may not use them (owner, admin, accountant, like the CEO view).

type Totals = { revenue: number; costs: number; profit: number; end_cash: number; end_headcount: number; lowest_cash: number;
  lowest_month: string; below_min_month: string | null; below_zero_month: string | null };
type Row = { m: number; month: string; revenue: number; cost_of_sales: number; payroll: number; marketing: number; fixed: number;
  costs: number; profit: number; investment: number; cash: number; headcount: number; new_people: number;
  low_cash: number; high_cash: number; no_change_cash: number };
type Baseline = { currency: string; from: string; to: string; months_with_data: number; revenue: number; costs: number;
  cost_of_sales: number; payroll_books: number; marketing: number; premises: number; non_cash: number; other: number;
  accounts: { code: string; name: string; group: string; monthly: number }[]; heads: number; hr_monthly: number;
  per_head: number | null; cash: number; min_cash: number; spread: number };
type Sens = { key: string; label: string; low_end_cash: number; high_end_cash: number; swing: number };
type Result = { enough_data: boolean; currency: string; baseline: Baseline; rows?: Row[]; totals?: Totals; low?: Totals; high?: Totals;
  no_change?: Totals; sensitivity?: Sens[]; assumptions?: string[]; warnings?: string[]; note?: string };
type Saved = { id: string; name: string; months: number; base_months: number; levers: Record<string, any>; totals: Totals | null; error: string | null };

const LEVERS = ['hires', 'hire_over', 'hire_start', 'hire_cost', 'marketing_pct', 'marketing_lift_pct', 'price_pct', 'price_start',
  'price_loss_pct', 'growth_pct', 'new_fixed', 'fixed_start', 'investment', 'invest_month'] as const;
type Key = typeof LEVERS[number];
const EMPTY: Record<Key, string> = { hires: '', hire_over: '6', hire_start: '1', hire_cost: '', marketing_pct: '', marketing_lift_pct: '',
  price_pct: '', price_start: '1', price_loss_pct: '', growth_pct: '', new_fixed: '', fixed_start: '1', investment: '', invest_month: '1' };
const GROUPS: Record<string, string> = { cost_of_sales: 'Cost of sales', payroll: 'Payroll', marketing: 'Marketing', premises: 'Rent and premises', non_cash: 'Depreciation', other: 'Other' };

export default function BusinessSimulator({ canEdit }: { canEdit: boolean }) {
  const [levers, setLevers] = useState<Record<Key, string>>(EMPTY);
  const [hrPay, setHrPay] = useState(true);
  const [months, setMonths] = useState(12);
  const [baseMonths, setBaseMonths] = useState(3);
  const [res, setRes] = useState<Result | null>(null);
  const [hidden, setHidden] = useState(false);
  const [error, setError] = useState('');
  const [saved, setSaved] = useState<Saved[]>([]);
  const [compare, setCompare] = useState<string[]>([]);
  const [name, setName] = useState('');
  const [savedId, setSavedId] = useState<string | null>(null);
  const [busy, setBusy] = useState(false);
  // Check back (5204): which saved scenarios are committed; null until it loads (or when 5204 isn't there)
  const [cbKey, setCbKey] = useState(0);
  const [cb, setCb] = useState<CheckBackResult | null>(null);
  const onCheckBack = useCallback((r: CheckBackResult | null) => setCb(r), []);
  const committed = useMemo(() => new Set((cb?.items ?? []).map((c) => c.scenario_id)), [cb]);
  const first = useRef(true);
  const router = useRouter();

  // Opened from Suggested prices with ?price_pct=: start with that price change filled in (once)
  useEffect(() => {
    const raw = router.query.price_pct;
    const v = Number(Array.isArray(raw) ? raw[0] : raw);
    if (router.isReady && raw !== undefined && Number.isFinite(v) && v > -90 && v <= 500) {
      setLevers((l) => ({ ...l, price_pct: String(v) }));
    }
  }, [router.isReady, router.query.price_pct]);

  const payload = useMemo(() => {
    const out: Record<string, any> = { include_hr_payroll: hrPay };
    LEVERS.forEach((k) => { if (levers[k].trim() !== '') out[k] = levers[k].trim(); });
    return out;
  }, [levers, hrPay]);

  const loadSaved = useCallback(async () => {
    try { setSaved((await rpc<{ items: Saved[] }>('planning', 'sim_list')).items); } catch { /* list is optional */ }
  }, []);

  useEffect(() => {
    const t = setTimeout(async () => {
      try {
        const r = await rpc<Result>('planning', 'sim_run', { p_levers: payload, p_months: months, p_base_months: baseMonths });
        setRes(r); setError('');
        if (first.current) { first.current = false; loadSaved(); }
      } catch (err: any) {
        if (first.current) setHidden(true); // not installed yet, or not allowed: leave the page as it was
        else setError(err.message);
      }
    }, first.current ? 0 : 400);
    return () => clearTimeout(t);
  }, [payload, months, baseMonths, loadSaved]);

  if (hidden || !res) return null;
  const cur = res.currency;
  const b = res.baseline;
  const set = (k: Key) => (e: ChangeEvent<HTMLInputElement>) => setLevers({ ...levers, [k]: e.target.value });
  const num = (k: Key, label: string, extra: Record<string, any> = {}) => (
    <label>{label}<input type="number" inputMode="decimal" value={levers[k]} onChange={set(k)} {...extra} /></label>
  );
  const monthPick = (k: Key, label: string) => (
    <label>{label}
      <select value={levers[k]} onChange={(e) => setLevers({ ...levers, [k]: e.target.value })}>
        {Array.from({ length: months }, (_, i) => i + 1).map((m) => <option key={m} value={String(m)}>Month {m}</option>)}
      </select>
    </label>
  );

  const save = async () => {
    setBusy(true);
    try {
      const r = await rpc<{ id: string }>('planning', 'sim_save', { p_id: savedId, p_name: name, p_levers: payload, p_months: months, p_base_months: baseMonths });
      setSavedId(r.id);
      toast.success('Scenario saved');
      await loadSaved();
    } catch (err: any) { toast.error('It wasn’t saved', { detail: err.message }); }
    setBusy(false);
  };
  const open = (s: Saved) => {
    const next = { ...EMPTY };
    LEVERS.forEach((k) => { if (s.levers[k] !== undefined && s.levers[k] !== null) next[k] = String(s.levers[k]); });
    setLevers(next);
    setHrPay(s.levers.include_hr_payroll !== false);
    setMonths(s.months); setBaseMonths(s.base_months);
    setName(s.name); setSavedId(s.id);
  };
  const commit = async (s: Saved) => {
    if (!(await confirmDialog(`Commit to ${s.name}? What it expects today is frozen, and each closed month is checked against your books.`))) return;
    try {
      const r = await rpc<{ first_check: string }>('planning', 'sim_commit', { p_scenario: s.id });
      toast.success(`Committed. First check after ${monthLabel(r.first_check, true)} closes.`);
      setCbKey((k) => k + 1);
    } catch (err: any) { toast.error('It wasn’t committed', { detail: err.message }); }
  };
  const remove = async (s: Saved) => {
    if (!(await confirmDialog(`Delete the scenario ${s.name}? This can't be undone.`))) return;
    try {
      await rpc('planning', 'sim_delete', { p_id: s.id });
      if (savedId === s.id) setSavedId(null);
      setCompare(compare.filter((x) => x !== s.id));
      await loadSaved();
    } catch (err: any) { toast.error('It wasn’t deleted', { detail: err.message }); }
  };

  const head = (
    <>
      <p className="muted small" style={{ marginTop: 0 }}>
        Combine changes and see what happens to sales, costs, profit and cash, month by month, starting from your own books.
        <strong> This is an estimate from the assumptions listed below, not a forecast or a guarantee.</strong>
      </p>
      <div className="form-grid">
        {num('hires', 'People to hire', { min: 0, step: 1 })}
        {num('hire_over', 'Over how many months', { min: 1, max: 24, step: 1 })}
        {monthPick('hire_start', 'Hiring starts')}
        {num('hire_cost', 'Cost per person a month', { min: 0, placeholder: b.per_head ? `${Math.round(b.per_head)} (HR average)` : 'Type a cost' })}
        {num('marketing_pct', 'Marketing spend change %', { placeholder: '100 = double' })}
        {num('marketing_lift_pct', 'Extra sales from marketing %', { placeholder: 'Your estimate, 0 if unsure' })}
        {num('price_pct', 'Price change %')}
        {monthPick('price_start', 'Prices change from')}
        {num('price_loss_pct', 'Sales lost from the price change %', { min: 0, max: 100 })}
        {num('growth_pct', 'Sales growth a year %')}
        {num('new_fixed', 'New fixed cost a month', { min: 0, placeholder: 'e.g. a new branch' })}
        {monthPick('fixed_start', 'New cost starts')}
        {num('investment', 'One-off investment', { min: 0 })}
        {monthPick('invest_month', 'Paid in')}
        <label>Months to show
          <select value={months} onChange={(e) => {
            const m = Number(e.target.value);
            const clip = (v: string) => (Number(v) > m ? String(m) : v);
            setLevers({ ...levers, hire_start: clip(levers.hire_start), price_start: clip(levers.price_start), fixed_start: clip(levers.fixed_start), invest_month: clip(levers.invest_month) });
            setMonths(m);
          }}>
            {[6, 12, 18, 24].map((m) => <option key={m} value={m}>{m} months</option>)}
          </select>
        </label>
        <label>Start from the last
          <select value={baseMonths} onChange={(e) => setBaseMonths(Number(e.target.value))}>
            {[3, 6, 12].map((m) => <option key={m} value={m}>{m} months</option>)}
          </select>
        </label>
      </div>
      {b.payroll_books === 0 && b.hr_monthly > 0 && (
        <label className="small" style={{ display: 'flex', gap: 8, alignItems: 'center', marginTop: 8 }}>
          <input type="checkbox" checked={hrPay} onChange={(e) => setHrPay(e.target.checked)} />
          Count HR pay ({money(b.hr_monthly, cur)} a month) as payroll; your books show no salary costs
        </label>
      )}
      {error && <p className={p.bad} role="alert">{error}</p>}
    </>
  );

  if (!res.enough_data) {
    return (
      <Card title="What if: business simulator">
        {head}
        <p className="muted">There are no sales or costs in your books for the last {baseMonths} months, so there is nothing to start from yet.</p>
      </Card>
    );
  }

  const rows = res.rows || [];
  const t = res.totals!;
  const none = res.no_change!;
  const diff = t.profit - none.profit;
  const ms = rows.map((r) => r.month);
  const maxSwing = Math.max(...(res.sensitivity || []).map((s) => s.swing), 1);
  const chosen = saved.filter((s) => compare.includes(s.id));

  return (
    <Card title="What if: business simulator" aside={<span className="muted small">Estimate, not a guarantee</span>}>
      {head}

      <div className="stats" style={{ marginTop: 12 }}>
        <Stat label={`Profit over ${months} months`} value={money(t.profit, cur)} tone={t.profit < 0 ? 'bad' : 'good'}
          note={`${diff >= 0 ? '+' : '−'}${money(Math.abs(diff), cur)} against no change`} />
        <Stat label="Cash at the end" value={money(t.end_cash, cur)} tone={t.end_cash < b.min_cash ? 'bad' : undefined}
          note={`Low ${money(res.low!.end_cash, cur)} · high ${money(res.high!.end_cash, cur)}`} />
        <Stat label={b.min_cash > 0 ? `Below your minimum (${money(b.min_cash, cur)})` : 'Cash below zero'}
          value={(b.min_cash > 0 ? t.below_min_month : t.below_zero_month) ? monthLabel((b.min_cash > 0 ? t.below_min_month : t.below_zero_month)!, true) : 'Never'}
          tone={(b.min_cash > 0 ? t.below_min_month : t.below_zero_month) ? 'bad' : 'good'}
          note={`Lowest ${money(t.lowest_cash, cur)} in ${monthLabel(t.lowest_month, true)}`} />
        <Stat label="People at the end" value={String(t.end_headcount)} note={`${b.heads} today`} />
      </div>

      <LineChart title="Cash each month: this scenario with its low to high range, and with no change" months={ms}
        series={[
          { key: 'cash', label: 'This scenario', className: p.lineBlend, values: rows.map((r) => r.cash) },
          { key: 'none', label: 'No change', className: p.lineActual, values: rows.map((r) => r.no_change_cash) },
          ...(b.min_cash > 0 ? [{ key: 'min', label: 'Minimum', className: p.linePipe, values: rows.map(() => b.min_cash) }] : [])
        ]}
        band={{ low: rows.map((r) => r.low_cash), high: rows.map((r) => r.high_cash) }}
        format={(n) => compact(n, cur)} />
      <div className={p.chartLegend}>
        <span className={p.legendBlend}><i />Cash, this scenario</span>
        <span className={p.legendBand}><i />Low to high</span>
        <span className={p.legendActual}><i />Cash with no change</span>
        {b.min_cash > 0 && <span className={p.legendPipe}><i />Minimum cash</span>}
      </div>

      {(res.warnings || []).length > 0 && (
        <ul className={`small ${p.warn}`}>{res.warnings!.map((w) => <li key={w}>{w}</li>)}</ul>
      )}

      <SimRipple levers={payload} months={months} baseMonths={baseMonths} />

      <h4>Month by month</h4>
      <div className="table-wrap">
        <table>
          <thead><tr><th>Month</th><th className="num">Sales</th><th className="num">Costs</th><th className="num">Profit</th><th className="num">Cash</th><th className="num">Low to high cash</th><th className="num">People</th></tr></thead>
          <tbody>
            {rows.map((r) => (
              <tr key={r.month}>
                <td>{monthLabel(r.month, true)}{r.investment > 0 && <span className="muted small"> investment</span>}</td>
                <td className="num">{money(r.revenue, cur)}</td>
                <td className="num" title={`Cost of sales ${money(r.cost_of_sales, cur)}, payroll ${money(r.payroll, cur)}, marketing ${money(r.marketing, cur)}, fixed ${money(r.fixed, cur)}`}>{money(r.costs, cur)}</td>
                <td className={`num ${r.profit < 0 ? p.bad : ''}`}>{money(r.profit, cur)}</td>
                <td className={`num ${r.cash < b.min_cash ? p.bad : ''}`}><b>{money(r.cash, cur)}</b></td>
                <td className="num muted">{money(r.low_cash, cur)} to {money(r.high_cash, cur)}</td>
                <td className="num">{r.headcount}</td>
              </tr>
            ))}
          </tbody>
        </table>
      </div>

      <h4>What moves the result most</h4>
      <p className="muted small" style={{ marginTop: 0 }}>Each change made 20% smaller and 20% bigger, one at a time. The wider the bar, the more cash at the end depends on getting that number right.</p>
      <div className="table-wrap">
        <table>
          <thead><tr><th>Change</th><th className="num">20% smaller</th><th className="num">20% bigger</th><th className="num">Swing in end cash</th><th className={p.barCell} aria-hidden="true" /></tr></thead>
          <tbody>
            {(res.sensitivity || []).map((s) => (
              <tr key={s.key}>
                <td>{s.label}</td>
                <td className="num">{money(s.low_end_cash, cur)}</td>
                <td className="num">{money(s.high_end_cash, cur)}</td>
                <td className="num"><b>{money(s.swing, cur)}</b></td>
                <td className={p.barCell}><div className={p.vbar}><i className={p.fav} style={{ left: 0, width: `${(s.swing / maxSwing) * 100}%` }} /></div></td>
              </tr>
            ))}
          </tbody>
        </table>
      </div>

      <h4>Assumptions</h4>
      <ol className="small">{(res.assumptions || []).map((a) => <li key={a}>{a}</li>)}</ol>
      <p className={p.source}>{res.note}</p>

      <details>
        <summary className="small">Where the starting numbers come from</summary>
        <p className="muted small">Monthly averages from your books for {monthLabel(b.from, true)} to {monthLabel(b.to, true)} ({b.months_with_data} month(s) with figures).
          Sales {money(b.revenue, cur)}; cost of sales {money(b.cost_of_sales, cur)}; payroll in the books {money(b.payroll_books, cur)}; marketing {money(b.marketing, cur)};
          rent and premises {money(b.premises, cur)}; depreciation {money(b.non_cash, cur)}; other {money(b.other, cur)}. HR: {b.heads} people, {money(b.hr_monthly, cur)} a month.</p>
        {b.accounts.length > 0 && (
          <div className={p.sourceTable}>
            <table>
              <thead><tr><th>Account</th><th>Counted as</th><th className="num">A month</th></tr></thead>
              <tbody>{b.accounts.map((a) => <tr key={a.code}><td>{a.code} {a.name}</td><td>{GROUPS[a.group] || a.group}</td><td className="num">{money(a.monthly, cur)}</td></tr>)}</tbody>
            </table>
          </div>
        )}
      </details>

      <h4>Saved scenarios</h4>
      {canEdit && (
        <div className="form-grid" style={{ alignItems: 'end' }}>
          <label>Name<input value={name} maxLength={80} placeholder="e.g. Second branch next spring" onChange={(e) => setName(e.target.value)} /></label>
          <div className="form-actions" style={{ margin: 0 }}>
            <button type="button" className="primary" disabled={busy || !name.trim()} onClick={save}>{savedId ? 'Save changes' : 'Save scenario'}</button>
            {savedId && <button type="button" onClick={() => { setSavedId(null); setName(''); }}>Save as new</button>}
          </div>
        </div>
      )}
      {saved.length === 0 ? <p className="muted small">No saved scenarios yet. Save a few to compare them side by side.</p> : (
        <div className="table-wrap">
          <table>
            <thead><tr><th>Compare</th><th>Scenario</th><th className="num">Months</th><th className="num">Profit</th><th className="num">Cash at the end</th><th>Below minimum</th><th className="num">People</th><th /></tr></thead>
            <tbody>
              {saved.map((s) => (
                <tr key={s.id}>
                  <td><input type="checkbox" aria-label={`Compare ${s.name}`} checked={compare.includes(s.id)}
                    onChange={(e) => setCompare(e.target.checked ? [...compare, s.id] : compare.filter((x) => x !== s.id))} /></td>
                  <td>{s.name}{s.error && <span className="muted small"> ({s.error})</span>}</td>
                  <td className="num">{s.months}</td>
                  <td className="num">{s.totals ? money(s.totals.profit, cur) : '-'}</td>
                  <td className="num">{s.totals ? money(s.totals.end_cash, cur) : '-'}</td>
                  <td>{s.totals ? (s.totals.below_min_month ? monthLabel(s.totals.below_min_month, true) : 'Never') : '-'}</td>
                  <td className="num">{s.totals ? s.totals.end_headcount : '-'}</td>
                  <td className="row-actions">
                    <button type="button" className="small" onClick={() => open(s)}>Open</button>
                    {canEdit && cb && (committed.has(s.id)
                      ? <a className="small muted" href="#check-back">Checking back</a>
                      : <button type="button" className="small" onClick={() => commit(s)}>We&apos;re doing this</button>)}
                    {canEdit && <button type="button" className="small" onClick={() => remove(s)}>Delete</button>}
                  </td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      )}
      {chosen.length >= 2 && (
        <div className="table-wrap">
          <table>
            <caption className="small" style={{ textAlign: 'left' }}>Side by side, on today&apos;s starting point</caption>
            <thead><tr><th /> {chosen.map((s) => <th key={s.id} className="num">{s.name}</th>)}</tr></thead>
            <tbody>
              {([
                ['Months', (s: Saved) => String(s.months)],
                ['Sales', (s: Saved) => (s.totals ? money(s.totals.revenue, cur) : '-')],
                ['Costs', (s: Saved) => (s.totals ? money(s.totals.costs, cur) : '-')],
                ['Profit', (s: Saved) => (s.totals ? money(s.totals.profit, cur) : '-')],
                ['Cash at the end', (s: Saved) => (s.totals ? money(s.totals.end_cash, cur) : '-')],
                ['Lowest cash', (s: Saved) => (s.totals ? `${money(s.totals.lowest_cash, cur)} (${monthLabel(s.totals.lowest_month)})` : '-')],
                ['Below minimum', (s: Saved) => (s.totals ? (s.totals.below_min_month ? monthLabel(s.totals.below_min_month, true) : 'Never') : '-')],
                ['People at the end', (s: Saved) => (s.totals ? String(s.totals.end_headcount) : '-')]
              ] as [string, (s: Saved) => string][]).map(([label, f]) => (
                <tr key={label}><td>{label}</td>{chosen.map((s) => <td key={s.id} className="num">{f(s)}</td>)}</tr>
              ))}
            </tbody>
          </table>
        </div>
      )}
      <CheckBack canEdit={canEdit} refreshKey={cbKey} onLoaded={onCheckBack} />
    </Card>
  );
}
