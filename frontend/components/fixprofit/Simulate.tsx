import { FormEvent, useCallback, useEffect, useState } from 'react';
import EmptyState from '@/components/EmptyState';
import { Card, Stat } from '@/components/PlanningKit';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';
import { money } from '@/lib/planning';
import useSubmit from '@/lib/useSubmit';
import s from '@/styles/fixprofit.module.css';
import { Inputs, Projection, Scenario, Simulation, Totals } from './types';

// Step 2: what-if on the company's real books (analytics.fix_simulate). The base numbers and every assumption are
// shown with the result. Scenarios are saved by name and compared side by side, recomputed on today's books.

const FIELDS: { key: keyof Inputs; label: string; hint: string; min: number; max: number; step?: number }[] = [
  { key: 'price_pct', label: 'Price change %', hint: 'on every sale', min: -50, max: 100, step: 0.5 },
  { key: 'volume_pct', label: 'Amount sold change %', hint: 'customers buy more or less', min: -90, max: 200, step: 0.5 },
  { key: 'cost_pct', label: 'Supplier / cost of sales change %', hint: 'what you pay for what you sell', min: -50, max: 100, step: 0.5 },
  { key: 'overhead_pct', label: 'Other running costs change %', hint: 'rent, software, fees', min: -50, max: 100, step: 0.5 },
  { key: 'payroll_pct', label: 'Pay change %', hint: 'for everyone on payroll', min: -50, max: 100, step: 0.5 },
  { key: 'headcount_change', label: 'People hired (+) or leaving (-)', hint: 'at today\'s average pay', min: -1000, max: 1000 },
  { key: 'collection_days_change', label: 'Collection days change', hint: '-15 = customers pay 15 days sooner', min: -120, max: 120 },
  { key: 'added_customers', label: 'New customers', hint: 'at today\'s average sales each', min: 0, max: 1000 }
];

const Horizons = ({ p, cur }: { p: Projection; cur: string }) => {
  const rows: [string, keyof Totals, boolean][] = [['Sales', 'revenue', true], ['Gross profit', 'gross_profit', true], ['Gross margin', 'gross_margin_pct', false], ['Profit', 'profit', true], ['Cash at the end', 'cash_end', true]];
  const show = (v: number | null, isMoney: boolean) => (v === null || v === undefined ? '-' : isMoney ? money(v, cur) : `${v}%`);
  return (
    <div className="table-wrap">
      <table>
        <thead>
          <tr><th />{(['3', '6', '12'] as const).map((h) => <th key={h} className="num" colSpan={2}>{h} months</th>)}</tr>
          <tr><th />{(['3', '6', '12'] as const).map((h) => [<th key={`${h}b`} className="num muted">Now</th>, <th key={`${h}s`} className="num">What-if</th>])}</tr>
        </thead>
        <tbody>
          {rows.map(([label, key, isMoney]) => (
            <tr key={key}>
              <th scope="row">{label}</th>
              {(['3', '6', '12'] as const).map((h) => {
                const b = p.horizons?.[h]?.base?.[key] ?? null;
                const v = p.horizons?.[h]?.scenario?.[key] ?? null;
                const better = v !== null && b !== null && v !== b ? (v > b ? s.good : s.bad) : '';
                return [<td key={`${h}b`} className="num muted">{show(b, isMoney)}</td>, <td key={`${h}s`} className={`num ${better}`}>{show(v, isMoney)}</td>];
              })}
            </tr>
          ))}
        </tbody>
      </table>
    </div>
  );
};

const runwayText = (months: number | null | undefined, outIn: number | null | undefined) => {
  if (outIn) return `Cash runs out in month ${outIn}`;
  if (months === null || months === undefined) return 'Cash is not falling';
  return `About ${months} months of cash`;
};

export default function Simulate() {
  const [inputs, setInputs] = useState<Inputs>({});
  const [sim, setSim] = useState<Simulation | null>(null);
  const [error, setError] = useState('');
  const [saved, setSaved] = useState<Scenario[]>([]);
  const [name, setName] = useState('');
  const [chosen, setChosen] = useState<string[]>([]);
  const [compare, setCompare] = useState<any>(null);
  const { busy, run } = useSubmit();

  const runSim = useCallback(async (next: Inputs) => {
    try { setSim(await rpc<Simulation>('analytics', 'fix_simulate', { p_inputs: next })); setError(''); } catch (err: any) { setError(err.message); }
  }, []);
  const loadSaved = useCallback(() => rpc<Scenario[]>('analytics', 'fix_scenarios').then(setSaved).catch(() => setSaved([])), []);
  useEffect(() => { runSim({}); loadSaved(); }, [runSim, loadSaved]);

  const submit = (event: FormEvent) => { event.preventDefault(); run(() => runSim(inputs)); };
  const set = (key: keyof Inputs, raw: string) => {
    const next = { ...inputs };
    if (raw === '' || raw === null) delete next[key]; else (next as any)[key] = key === 'lost_customer' ? raw : Number(raw);
    setInputs(next);
  };
  const save = () => run(async () => {
    try {
      await rpc('analytics', 'fix_scenario_save', { p_name: name.trim(), p_inputs: inputs });
      toast.success('Scenario saved');
      setName('');
      loadSaved();
    } catch (err: any) { toast.error('Could not save', { detail: err.message }); }
  });
  const remove = (id: string) => run(async () => {
    try { await rpc('analytics', 'fix_scenario_delete', { p_id: id }); setChosen(chosen.filter((c) => c !== id)); setCompare(null); loadSaved(); }
    catch (err: any) { toast.error('Could not delete', { detail: err.message }); }
  });
  const doCompare = () => run(async () => {
    try { setCompare(await rpc('analytics', 'fix_scenario_compare', { p_ids: chosen })); } catch (err: any) { toast.error('Could not compare', { detail: err.message }); }
  });

  if (error) return <p className={s.warn}>{error}</p>;
  if (!sim) return <p className="muted">Working it out from your books…</p>;
  const b = sim.base;
  const cur = b.base || 'USD';
  if (!sim.result.enough_data) {
    return <EmptyState icon="receipt_long" title="Not enough data to simulate" line={sim.reason || 'Add more invoices and bills first.'} />;
  }
  const r = sim.result;

  return (
    <div className="stack">
      <Card title="Your numbers today" aside={<span className="muted small">Last 90 days, as a monthly average</span>}>
        <div style={{ display: 'grid', gridTemplateColumns: 'repeat(auto-fit, minmax(160px, 1fr))', gap: 12 }}>
          <Stat label="Sales earned a month" value={money(b.monthly.revenue, cur)} />
          <Stat label="Cost of sales a month" value={money(b.monthly.cost_of_sales, cur)} note={b.gross_margin_pct === null ? undefined : `${b.gross_margin_pct}% gross margin`} />
          <Stat label="Payroll a month" value={money(b.monthly.payroll, cur)} note={`${b.headcount} active ${b.headcount === 1 ? 'employee' : 'employees'}`} />
          <Stat label="Other costs a month" value={money(Number(b.monthly.other_costs) + Number(b.monthly.depreciation), cur)} />
          <Stat label="Profit a month" value={money(b.monthly.profit, cur)} tone={b.monthly.profit < 0 ? 'bad' : 'good'} />
          <Stat label="Cash today" value={money(b.cash, cur)} note={`${money(b.receivables, cur)} owed to you, ${b.dso ?? '-'} days to collect`} />
        </div>
      </Card>

      <Card title="What if…">
        <form onSubmit={submit} className="stack">
          <div className={s.form}>
            {FIELDS.map((f) => (
              <label key={f.key}>
                {f.label}
                <input type="number" inputMode="decimal" min={f.min} max={f.max} step={f.step || 1} value={(inputs[f.key] as any) ?? ''} placeholder="0"
                  onChange={(e) => set(f.key, e.target.value)} />
                <span className="muted small">{f.hint}</span>
              </label>
            ))}
            <label>
              A customer stops buying
              <select value={inputs.lost_customer || ''} onChange={(e) => set('lost_customer', e.target.value)}>
                <option value="">Nobody</option>
                {sim.customers.map((c) => <option key={c.key} value={c.key}>{c.name} ({money(c.monthly, cur)} a month)</option>)}
              </select>
              <span className="muted small">customers who bought in the last 90 days</span>
            </label>
          </div>
          <div className="row" style={{ gap: 8, flexWrap: 'wrap' }}>
            <button type="submit" className="btn" disabled={busy}>Work it out</button>
            <button type="button" className="btn ghost" disabled={busy} onClick={() => { setInputs({}); run(() => runSim({})); }}>Reset</button>
          </div>
        </form>
      </Card>

      <Card title="Result" aside={<span className="muted small">Now = carry on as the last 90 days</span>}>
        {(r.warnings || []).map((w) => <p key={w} className={s.warn}>{w}</p>)}
        <div style={{ display: 'grid', gridTemplateColumns: 'repeat(auto-fit, minmax(200px, 1fr))', gap: 12 }}>
          <Stat label="Profit a month, what-if" value={money(r.monthly?.scenario.profit, cur)} tone={Number(r.monthly?.scenario.profit) < 0 ? 'bad' : 'good'}
            note={`Now ${money(r.monthly?.base.profit, cur)}`} />
          <Stat label="Cash runway, what-if" value={runwayText(r.runway?.scenario_months, r.runway?.scenario_runs_out_in_month)}
            note={`Now: ${runwayText(r.runway?.base_months, r.runway?.base_runs_out_in_month)}`} />
          {Number(r.cash_effect_month1) !== 0 && <Stat label="One-off cash in month 1" value={money(r.cash_effect_month1, cur)} note="from customers paying sooner or later" />}
        </div>
        <Horizons p={r} cur={cur} />
        <details>
          <summary className="small">Every assumption ({(r.assumptions || []).length})</summary>
          <ul className={s.list}>{(r.assumptions || []).map((a) => <li key={a}>{a}</li>)}</ul>
        </details>
        <div className="row" style={{ gap: 8, marginTop: 12, flexWrap: 'wrap' }}>
          <input value={name} maxLength={80} placeholder="Name this scenario" onChange={(e) => setName(e.target.value)} aria-label="Scenario name" />
          <button type="button" className="btn ghost" disabled={busy || !name.trim()} onClick={save}>Save scenario</button>
        </div>
      </Card>

      <Card title="Saved scenarios" aside={<button type="button" className="btn ghost small" disabled={busy || !chosen.length} onClick={doCompare}>Compare {chosen.length || ''}</button>}>
        {!saved.length && <p className="muted">None yet. Save a what-if above to compare it with others.</p>}
        <ul className={s.list}>
          {saved.map((sc) => (
            <li key={sc.id} className="row" style={{ justifyContent: 'space-between', gap: 8 }}>
              <label className="row" style={{ gap: 8 }}>
                <input type="checkbox" checked={chosen.includes(sc.id)} disabled={!chosen.includes(sc.id) && chosen.length >= 4}
                  onChange={() => setChosen(chosen.includes(sc.id) ? chosen.filter((c) => c !== sc.id) : [...chosen, sc.id])} />
                <span>{sc.name}</span>
              </label>
              <span className="row" style={{ gap: 8 }}>
                <button type="button" className="btn ghost small" onClick={() => { setInputs(sc.inputs || {}); run(() => runSim(sc.inputs || {})); }}>Open</button>
                <button type="button" className="btn ghost small" onClick={() => remove(sc.id)}>Delete</button>
              </span>
            </li>
          ))}
        </ul>
        {compare?.scenarios?.length > 0 && (
          <div className="table-wrap" style={{ marginTop: 12 }}>
            <table>
              <caption className="muted small" style={{ textAlign: 'left' }}>Recomputed on today&apos;s books, 12 months</caption>
              <thead><tr><th /><th className="num">Now</th>{compare.scenarios.map((x: any) => <th key={x.id} className="num">{x.name}</th>)}</tr></thead>
              <tbody>
                {([['Sales', 'revenue'], ['Gross profit', 'gross_profit'], ['Profit', 'profit'], ['Cash at the end', 'cash_end']] as const).map(([label, key]) => (
                  <tr key={key}>
                    <th scope="row">{label}</th>
                    <td className="num">{money(compare.base?.horizons?.['12']?.scenario?.[key], cur)}</td>
                    {compare.scenarios.map((x: any) => <td key={x.id} className="num">{money(x.result?.horizons?.['12']?.scenario?.[key], cur)}</td>)}
                  </tr>
                ))}
                <tr>
                  <th scope="row">Cash runway</th>
                  <td className="num">{runwayText(compare.base?.runway?.scenario_months, compare.base?.runway?.scenario_runs_out_in_month)}</td>
                  {compare.scenarios.map((x: any) => <td key={x.id} className="num">{runwayText(x.result?.runway?.scenario_months, x.result?.runway?.scenario_runs_out_in_month)}</td>)}
                </tr>
              </tbody>
            </table>
          </div>
        )}
      </Card>
    </div>
  );
}
