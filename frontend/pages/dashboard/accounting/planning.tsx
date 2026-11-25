import { useCallback, useEffect, useMemo, useState } from 'react';
import ErrorNotice from '@/components/ErrorNotice';
import AccountingNav from '@/components/AccountingNav';
import { PageHead } from '@/components/AccountingKit';
import AppShell, { useAccount } from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import Modal from '@/components/Modal';
import k from '@/styles/accounting.module.css';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { formatDate, money, today } from '@/lib/api';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import { confirmDialog } from '@/components/ConfirmDialog';

export default function Planning() {
  return <AppShell><PlanningApp /></AppShell>;
}

type Version = { id: string; name: string; scenario: string; status: string; published_at: string | null; copied_from: string | null };
type Plan = { id: string; name: string; start_month: string; months: number; note: string | null; versions: Version[] };
type Account = { id: string; code: string; name: string; type: string };
type CostCenter = { id: string; code: string; name: string };
type Overview = { plans: Plan[]; accounts: Account[]; cost_centers: CostCenter[] };
type Driver = { id: string; code: string; name: string; unit: string | null; source: string; values: number[] };
type Line = {
  id: string; code: string; account_id: string; account_code: string; account_name: string; account_type: string;
  cost_center_id: string | null; cost_center: string | null; method: 'fixed' | 'growth' | 'formula'; values: number[];
  base_amount: number | null; growth_pct: number | null; formula: string | null;
  plan: number[]; actual: (number | null)[]; forecast: number[];
};
type Grid = { version: Version & { plan_id: string; plan_name: string; start_month: string; months: number };
  through: string; months: string[]; closed: number; drivers: Driver[]; lines: Line[] };
type VarRow = { line_id: string; code: string; account_code: string; account_name: string; account_type: string; period: string;
  from: string; to: string; budget: number; budget_to_date: number | null; actual: number | null; forecast: number;
  var_actual: number | null; var_actual_pct: number | null; var_forecast: number; var_forecast_pct: number | null; favorable: boolean };
type Variance = { periods: string[]; rows: VarRow[];
  net: { period: string; budget: number; budget_to_date: number | null; actual: number | null; forecast: number; var_forecast: number; var_forecast_pct: number | null }[] };

const SCENARIOS: Record<string, string> = { base: 'Base', upside: 'Upside', downside: 'Downside', custom: 'Custom' };
const SOURCES: Record<string, string> = { none: 'Typed in', hr_headcount: 'Headcount from HR', ledger_revenue: 'Revenue from ledger', ledger_expense: 'Expenses from ledger' };
const monthLabel = (d: string) => new Date(`${d}T00:00:00`).toLocaleDateString(undefined, { month: 'short', year: '2-digit' });
const lastMonthEnd = () => {
  const d = new Date(`${today()}T00:00:00`);
  d.setDate(0);
  return `${d.getFullYear()}-${String(d.getMonth() + 1).padStart(2, '0')}-${String(d.getDate()).padStart(2, '0')}`;
};
const num = (v: number | null | undefined) => (v === null || v === undefined ? '' : Number(v).toLocaleString(undefined, { maximumFractionDigits: 2 }));
const pct = (v: number | null | undefined) => (v === null || v === undefined ? '' : `${v > 0 ? '+' : ''}${v}%`);

function PlanningApp() {
  const canEdit = useAccount()?.canEdit;
  const [overview, setOverview] = useState<Overview | null>(null);
  const [planId, setPlanId] = useState('');
  const [versionId, setVersionId] = useState('');
  const [through, setThrough] = useState(lastMonthEnd());
  const [grid, setGrid] = useState<Grid | null>(null);
  const [view, setView] = useState<'plan' | 'forecast' | 'actual'>('forecast');
  const [tab, setTab] = useState<'grid' | 'variance' | 'compare'>('grid');
  const [error, setError] = useState('');
  const [planForm, setPlanForm] = useState<any>(null);
  const [lineForm, setLineForm] = useState<any>(null);
  const [driverForm, setDriverForm] = useState<any>(null);
  const [copyForm, setCopyForm] = useState<any>(null);
  const { busy, run } = useSubmit();

  const loadOverview = useCallback(async () => {
    try {
      const o = await rpc<Overview>('accounting', 'fpa_overview');
      setOverview(o);
      setPlanId((cur) => (o.plans.some((p) => p.id === cur) ? cur : o.plans[0]?.id || ''));
      setError('');
    } catch (err: any) {
      setError(err.message);
    }
  }, []);

  useEffect(() => { loadOverview(); }, [loadOverview]);

  const plan = overview?.plans.find((p) => p.id === planId);
  useEffect(() => {
    if (!plan) return setVersionId('');
    setVersionId((cur) => (plan.versions.some((v) => v.id === cur) ? cur : plan.versions[0]?.id || ''));
  }, [plan]);

  const loadGrid = useCallback(async () => {
    if (!versionId) return setGrid(null);
    try {
      setGrid(await rpc<Grid>('accounting', 'fpa_version', { p_version: versionId, p_through: through || null }));
      setError('');
    } catch (err: any) {
      setError(err.message);
    }
  }, [versionId, through]);

  useEffect(() => { loadGrid(); }, [loadGrid]);

  const refresh = async () => { await loadOverview(); await loadGrid(); };
  const draft = grid?.version.status === 'draft';
  const editable = !!canEdit && draft;

  const act = (task: () => Promise<any>, done: string) => run(async () => {
    try {
      await task();
      toast.success(done);
      await refresh();
    } catch (err: any) {
      toast.error(err.message);
    }
  });

  const setStatus = (status: string) => act(() => rpc('accounting', 'fpa_set_status', { p_version: versionId, p_status: status }),
    status === 'draft' ? 'Back to draft' : status === 'approved' ? 'Version approved' : 'Version locked');
  const publish = () => run(async () => {
    try {
      const r = await rpc<any>('accounting', 'fpa_publish', { p_version: versionId, p_name: null });
      const names = r.budgets.map((b: any) => `${b.name} ${b.fiscal_year}`).join(', ');
      toast.success('Published to budgets', { detail: names || 'Nothing to publish' });
      await refresh();
    } catch (err: any) {
      toast.error(err.message);
    }
  });
  const refreshDrivers = () => act(() => rpc('accounting', 'fpa_refresh_drivers', { p_version: versionId, p_through: through || null }),
    'Linked drivers filled from actuals');
  const deletePlan = async () => {
    if (!plan || !(await confirmDialog(`Delete ${plan.name} and all its versions? This can't be undone.`))) return;
    act(() => rpc('accounting', 'fpa_delete_plan', { p_id: plan.id }), 'Plan deleted');
  };
  const deleteVersion = async () => {
    if (!grid || !(await confirmDialog(`Delete version ${grid.version.name}? This can't be undone.`))) return;
    act(() => rpc('accounting', 'fpa_delete_version', { p_version: versionId }), 'Version deleted');
  };

  return (
    <div className="stack">
      <AccountingNav />
      <PageHead title="Planning" line="Build plans from drivers like headcount and price, try different scenarios, and track a rolling forecast against actuals.">
        {canEdit && <button className="primary" onClick={() => setPlanForm({ name: '', start: today().slice(0, 8) + '01', months: 12 })}>New plan</button>}
      </PageHead>

      <ErrorNotice title={overview ? undefined : 'Planning didn’t load'} message={error} onRetry={() => { loadOverview(); }} />

      {!overview ? (error ? null : <SkeletonTable rows={5} columns={6} />) : overview.plans.length === 0 ? (
        <div className="card">
          <EmptyState icon="chart" title="No plans yet" line="A plan covers up to 36 months. Start with a base version, add drivers such as units and price, then lines like revenue = units * price."
            action={canEdit ? { label: 'New plan', onClick: () => setPlanForm({ name: '', start: today().slice(0, 8) + '01', months: 12 }) } : undefined} />
        </div>
      ) : (
        <>
          <div className="report-filters">
            <label>Plan
              <select value={planId} onChange={(e) => setPlanId(e.target.value)}>
                {overview.plans.map((p) => <option key={p.id} value={p.id}>{p.name}</option>)}
              </select>
            </label>
            <label>Scenario
              <select value={versionId} onChange={(e) => setVersionId(e.target.value)}>
                {plan?.versions.map((v) => <option key={v.id} value={v.id}>{v.name} ({SCENARIOS[v.scenario]}, {v.status})</option>)}
              </select>
            </label>
            <label>Actuals up to
              <input type="date" value={through} onChange={(e) => setThrough(e.target.value)} />
            </label>
          </div>

          {grid && (
            <div className="form-actions">
              <span className="muted">
                {grid.version.status === 'draft' ? 'Draft' : grid.version.status === 'approved' ? 'Approved' : 'Locked'}
                {grid.version.published_at ? ` · published ${formatDate(grid.version.published_at)}` : ''}
                {` · ${grid.closed} of ${grid.months.length} months use actuals`}
              </span>
              {canEdit && (
                <>
                  {grid.version.status === 'draft' && <button disabled={busy} onClick={() => setStatus('approved')}>Approve</button>}
                  {grid.version.status === 'approved' && <button disabled={busy} onClick={() => setStatus('draft')}>Back to draft</button>}
                  {grid.version.status === 'approved' && <button disabled={busy} onClick={async () => (await confirmDialog('Lock this version? It can never be changed again.')) && setStatus('locked')}>Lock</button>}
                  {grid.version.status !== 'draft' && <button disabled={busy} onClick={publish}>Publish to budgets</button>}
                  <button disabled={busy} onClick={() => setCopyForm({ name: `${grid.version.name} copy`, scenario: 'custom' })}>Copy version</button>
                  {draft && <button disabled={busy} onClick={refreshDrivers}>Fill drivers from actuals</button>}
                  <button disabled={busy} onClick={() => plan && setPlanForm({ id: plan.id, name: plan.name, start: plan.start_month, months: plan.months })}>Edit plan</button>
                  {draft && <button disabled={busy} className="danger" onClick={deleteVersion}>Delete version</button>}
                  <button disabled={busy} className="danger" onClick={deletePlan}>Delete plan</button>
                </>
              )}
            </div>
          )}

          <div className="tabs" role="tablist" aria-label="Planning views">
            {([['grid', 'Plan grid'], ['variance', 'Budget vs actual'], ['compare', 'Compare scenarios']] as const).map(([id, label]) => (
              <button key={id} type="button" role="tab" aria-selected={tab === id} className={`${tab === id ? 'active' : ''} always`} onClick={() => setTab(id)}>{label}</button>
            ))}
          </div>

          {tab === 'grid' && (!grid ? <SkeletonTable rows={6} columns={8} /> : (
            <>
              <DriversPanel grid={grid} editable={editable} onEdit={(d) => setDriverForm(d)} onChanged={refresh} />
              <div className="card table-wrap">
                <div className="form-actions">
                  <h2 style={{ marginRight: 'auto' }}>Plan lines</h2>
                  <label>Show
                    <select value={view} onChange={(e) => setView(e.target.value as any)}>
                      <option value="forecast">Rolling forecast (actuals then plan)</option>
                      <option value="plan">Plan only</option>
                      <option value="actual">Actuals only</option>
                    </select>
                  </label>
                  {editable && <button onClick={() => setLineForm({ code: '', account_id: '', cost_center_id: '', method: 'fixed', values: [], base_amount: '', growth_pct: '', formula: '' })}>Add line</button>}
                </div>
                <LineGrid grid={grid} view={view} editable={editable} onEdit={(l) => setLineForm({ ...l, cost_center_id: l.cost_center_id || '' })} />
              </div>
            </>
          ))}

          {tab === 'variance' && versionId && <VarianceReport versionId={versionId} through={through} />}
          {tab === 'compare' && plan && <CompareScenarios plan={plan} />}
        </>
      )}

      {planForm && <PlanForm initial={planForm} onClose={() => setPlanForm(null)} onSaved={async (id) => { await loadOverview(); setPlanId(id); }} />}
      {lineForm && grid && overview && (
        <LineForm initial={lineForm} grid={grid} accounts={overview.accounts} costCenters={overview.cost_centers}
          onClose={() => setLineForm(null)} onSaved={loadGrid} />
      )}
      {driverForm && grid && <DriverForm initial={driverForm} grid={grid} onClose={() => setDriverForm(null)} onSaved={loadGrid} />}
      {copyForm && grid && (
        <CopyForm initial={copyForm} versionId={versionId} onClose={() => setCopyForm(null)}
          onSaved={async (id) => { await loadOverview(); setVersionId(id); }} />
      )}
    </div>
  );
}

function DriversPanel({ grid, editable, onEdit, onChanged }: { grid: Grid; editable: boolean; onEdit: (d: any) => void; onChanged: () => void }) {
  const { busy, run } = useSubmit();
  const remove = (d: Driver) => run(async () => {
    if (!(await confirmDialog(`Delete driver ${d.code}?`))) return;
    try {
      await rpc('accounting', 'fpa_delete_driver', { p_id: d.id });
      toast.success('Driver deleted');
      onChanged();
    } catch (err: any) {
      toast.error(err.message);
    }
  });
  return (
    <div className="card table-wrap">
      <div className="form-actions">
        <h2 style={{ marginRight: 'auto' }}>Drivers</h2>
        {editable && <button onClick={() => onEdit({ code: '', name: '', unit: '', source: 'none', values: [] })}>Add driver</button>}
      </div>
      {grid.drivers.length === 0 ? <p className="muted">Drivers are numbers per month, like headcount, units or price. Use their codes in line formulas.</p> : (
        <table>
          <thead><tr><th>Driver</th>{grid.months.map((m) => <th key={m} className="num">{monthLabel(m)}</th>)}<th /></tr></thead>
          <tbody>
            {grid.drivers.map((d) => (
              <tr key={d.id}>
                <td className="wrap"><code>{d.code}</code> {d.name}{d.unit ? ` (${d.unit})` : ''}<br /><span className="muted">{SOURCES[d.source]}</span></td>
                {grid.months.map((m, i) => <td key={m} className="num">{num(d.values[i] ?? 0)}</td>)}
                <td>{editable && <><button onClick={() => onEdit(d)}>Edit</button> <button disabled={busy} className="danger" onClick={() => remove(d)}>Delete</button></>}</td>
              </tr>
            ))}
          </tbody>
        </table>
      )}
    </div>
  );
}

function LineGrid({ grid, view, editable, onEdit }: { grid: Grid; view: 'plan' | 'forecast' | 'actual'; editable: boolean; onEdit: (l: Line) => void }) {
  if (grid.lines.length === 0) return <p className="muted">No lines yet. Add a line per account: a fixed amount each month, a monthly % growth, or a formula.</p>;
  const pick = (l: Line, i: number) => (view === 'plan' ? l.plan[i] : view === 'actual' ? l.actual[i] : l.forecast[i]);
  const total = (type: string, i: number) => grid.lines.filter((l) => l.account_type === type).reduce((s, l) => s + Number(pick(l, i) || 0), 0);
  const describe = (l: Line) => (l.method === 'formula' ? `= ${l.formula}` : l.method === 'growth' ? `${money(l.base_amount)} growing ${l.growth_pct}% a month` : 'Fixed amounts');
  return (
    <table>
      <thead><tr><th>Line</th>{grid.months.map((m, i) => <th key={m} className="num">{monthLabel(m)}{i < grid.closed && view !== 'plan' ? ' ✓' : ''}</th>)}<th className="num">Total</th></tr></thead>
      <tbody>
        {grid.lines.map((l) => (
          <tr key={l.id}>
            <td className="wrap">
              {editable ? <button className="link" onClick={() => onEdit(l)}><code>{l.code}</code></button> : <code>{l.code}</code>}
              {' '}<span className="muted">{l.account_code}</span> {l.account_name}{l.cost_center ? ` · ${l.cost_center}` : ''}
              <br /><span className="muted">{describe(l)}</span>
            </td>
            {grid.months.map((m, i) => <td key={m} className="num">{num(pick(l, i))}</td>)}
            <td className="num"><strong>{num(grid.months.reduce((s, _, i) => s + Number(pick(l, i) || 0), 0))}</strong></td>
          </tr>
        ))}
        {['revenue', 'expense'].map((type) => (
          <tr key={type}>
            <td><strong>{type === 'revenue' ? 'Total income' : 'Total expenses'}</strong></td>
            {grid.months.map((m, i) => <td key={m} className="num"><strong>{num(total(type, i))}</strong></td>)}
            <td className="num"><strong>{num(grid.months.reduce((s, _, i) => s + total(type, i), 0))}</strong></td>
          </tr>
        ))}
        <tr>
          <td><strong>Net</strong></td>
          {grid.months.map((m, i) => <td key={m} className="num"><strong>{num(total('revenue', i) - total('expense', i))}</strong></td>)}
          <td className="num"><strong>{num(grid.months.reduce((s, _, i) => s + total('revenue', i) - total('expense', i), 0))}</strong></td>
        </tr>
      </tbody>
    </table>
  );
}

function VarianceReport({ versionId, through }: { versionId: string; through: string }) {
  const [grain, setGrain] = useState<'month' | 'quarter' | 'year'>('quarter');
  const [data, setData] = useState<Variance | null>(null);
  const [period, setPeriod] = useState('');
  const [drill, setDrill] = useState<{ row: VarRow; lines: any[] } | null>(null);
  const [error, setError] = useState('');

  useEffect(() => {
    setData(null);
    rpc<Variance>('accounting', 'fpa_variance', { p_version: versionId, p_through: through || null, p_grain: grain })
      .then((d) => { setData(d); setPeriod((cur) => (d.periods.includes(cur) ? cur : d.periods[0] || '')); setError(''); })
      .catch((err) => setError(err.message));
  }, [versionId, through, grain]);

  const openDrill = async (row: VarRow) => {
    try {
      const to = row.to < through ? row.to : through;
      setDrill({ row, lines: await rpc<any[]>('accounting', 'fpa_drilldown', { p_line: row.line_id, p_from: row.from, p_to: to }) });
    } catch (err: any) {
      toast.error(err.message);
    }
  };

  const rows = (data?.rows || []).filter((r) => r.period === period);
  const net = data?.net.find((n) => n.period === period);
  return (
    <div className="card table-wrap">
      <div className="report-filters">
        <label>Group by
          <select value={grain} onChange={(e) => setGrain(e.target.value as any)}>
            <option value="month">Month</option><option value="quarter">Quarter</option><option value="year">Year</option>
          </select>
        </label>
        <label>Period
          <select value={period} onChange={(e) => setPeriod(e.target.value)}>
            {data?.periods.map((p) => <option key={p} value={p}>{p}</option>)}
          </select>
        </label>
      </div>
      <ErrorNotice message={error} />
      {data && <p className="sr-only" role="status" aria-live="polite">{`${rows.length} ${rows.length === 1 ? 'line' : 'lines'}`} in {period}</p>}
      {data && (() => {
        const over = rows.filter((r) => !r.favorable && r.var_forecast_pct !== null && Math.abs(Number(r.var_forecast_pct)) >= 10);
        return over.length > 0 && (
          <div className={`card ${k.attention}`} role="note" aria-label="Needs attention">
            <strong>Needs attention</strong>
            <ul>
              <li>{over.length} line{over.length === 1 ? ' is' : 's are'} forecast 10% or more worse than budget in {period}: {over.slice(0, 4).map((r) => r.code).join(', ')}{over.length > 4 ? '…' : ''}</li>
            </ul>
          </div>
        );
      })()}
      {!data ? <SkeletonTable rows={5} columns={8} /> : rows.length === 0 ? <EmptyState compact icon="search" title="No lines in this period" line="Pick another period." /> : (
        <table className={k.collapse}>
          <thead>
            <tr><th>Line</th><th className="num">Budget</th><th className={`num ${k.lo}`}>Budget to date</th><th className="num">Actual</th>
              <th className={`num ${k.lo}`}>Actual vs budget</th><th className="num">Forecast</th><th className="num">Forecast vs budget</th></tr>
          </thead>
          <tbody>
            {rows.map((r) => (
              <tr key={r.line_id}>
                <td className="wrap"><code>{r.code}</code> <span className="muted">{r.account_code}</span> {r.account_name}</td>
                <td className="num">{money(r.budget)}</td>
                <td className={`num ${k.lo}`}>{r.budget_to_date === null ? '' : money(r.budget_to_date)}</td>
                <td className="num">{r.actual === null ? <span className="muted">Not closed</span> : <button className="link" onClick={() => openDrill(r)}>{money(r.actual)}</button>}</td>
                <td className={`num ${k.lo}`}>{r.var_actual === null ? '' : `${money(r.var_actual)} ${pct(r.var_actual_pct)}`}</td>
                <td className="num">{money(r.forecast)}</td>
                <td className="num" style={{ color: r.favorable ? 'var(--success)' : 'var(--danger)' }}>{money(r.var_forecast)} {pct(r.var_forecast_pct)} <span className="small">{r.favorable ? 'Better' : 'Worse'}</span></td>
              </tr>
            ))}
            {net && (
              <tr>
                <td><strong>Net (income less expenses)</strong></td>
                <td className="num"><strong>{money(net.budget)}</strong></td>
                <td className={`num ${k.lo}`}><strong>{net.budget_to_date === null ? '' : money(net.budget_to_date)}</strong></td>
                <td className="num"><strong>{net.actual === null ? '' : money(net.actual)}</strong></td>
                <td className={k.lo} />
                <td className="num"><strong>{money(net.forecast)}</strong></td>
                <td className="num"><strong>{money(net.var_forecast)} {pct(net.var_forecast_pct)}</strong></td>
              </tr>
            )}
          </tbody>
        </table>
      )}
      <p className="muted">Actuals come from posted journal lines for months ending on or before the actuals date. Click an actual to see its journal lines.</p>
      {drill && (
        <Modal title={`${drill.row.account_name} · ${drill.row.period}`} onClose={() => setDrill(null)}>
          {drill.lines.length === 0 ? <p className="muted">No journal lines.</p> : (
            <div className="table-wrap">
              <table>
                <thead><tr><th>Date</th><th>Entry</th><th>Memo</th><th className="num">Debit</th><th className="num">Credit</th></tr></thead>
                <tbody>
                  {drill.lines.map((j, i) => (
                    <tr key={`${j.entry_id}-${i}`}>
                      <td>{formatDate(j.date)}</td><td>#{j.entry_number}</td><td className="wrap">{j.memo}</td>
                      <td className="num">{Number(j.debit) ? money(j.debit) : ''}</td><td className="num">{Number(j.credit) ? money(j.credit) : ''}</td>
                    </tr>
                  ))}
                </tbody>
              </table>
            </div>
          )}
          <div className="form-actions"><button onClick={() => setDrill(null)}>Close</button></div>
        </Modal>
      )}
    </div>
  );
}

function CompareScenarios({ plan }: { plan: Plan }) {
  const [picked, setPicked] = useState<string[]>(() => plan.versions.slice(0, 3).map((v) => v.id));
  const [data, setData] = useState<any>(null);
  const [error, setError] = useState('');
  useEffect(() => { setPicked(plan.versions.slice(0, 3).map((v) => v.id)); }, [plan.id]);
  useEffect(() => {
    if (!picked.length) return setData(null);
    rpc('accounting', 'fpa_compare', { p_versions: picked }).then((d) => { setData(d); setError(''); }).catch((err) => setError(err.message));
  }, [picked]);
  const versions: any[] = data?.versions || [];
  const codes = useMemo(() => Array.from(new Set(versions.flatMap((v) => Object.keys(v.lines || {})))).sort(), [versions]);
  const years = useMemo(() => Array.from(new Set(versions.flatMap((v) => Object.keys(v.years || {})))).sort(), [versions]);
  const base = versions[0];
  const toggle = (id: string) => setPicked((cur) => (cur.includes(id) ? cur.filter((x) => x !== id) : cur.length >= 6 ? cur : [...cur, id]));
  return (
    <div className="card table-wrap">
      <div className="form-actions">
        {plan.versions.map((v) => (
          <label key={v.id}><input type="checkbox" checked={picked.includes(v.id)} onChange={() => toggle(v.id)} /> {v.name}</label>
        ))}
      </div>
      <ErrorNotice message={error} />
      {versions.length > 0 && (
        <table>
          <thead><tr><th>Plan total</th>{versions.map((v) => <th key={v.id} className="num">{v.name}<br /><span className="muted">{SCENARIOS[v.scenario]}</span></th>)}</tr></thead>
          <tbody>
            {(['revenue', 'expense', 'net'] as const).map((k) => (
              <tr key={k}>
                <td><strong>{k === 'revenue' ? 'Income' : k === 'expense' ? 'Expenses' : 'Net'}</strong></td>
                {versions.map((v, i) => (
                  <td key={v.id} className="num"><strong>{money(v[k])}</strong>
                    {i > 0 && <><br /><span className="muted">{money(Number(v[k]) - Number(base[k]))} vs {base.name}</span></>}
                  </td>
                ))}
              </tr>
            ))}
            {years.map((y) => (
              <tr key={y}><td>Net {y}</td>{versions.map((v) => <td key={v.id} className="num">{money(v.years?.[y]?.net ?? 0)}</td>)}</tr>
            ))}
            {codes.map((c) => (
              <tr key={c}><td><code>{c}</code></td>{versions.map((v) => <td key={v.id} className="num">{v.lines?.[c] === undefined ? '' : money(v.lines[c])}</td>)}</tr>
            ))}
          </tbody>
        </table>
      )}
    </div>
  );
}

function PlanForm({ initial, onClose, onSaved }: { initial: any; onClose: () => void; onSaved: (id: string) => Promise<void> }) {
  const [f, setF] = useState(initial);
  const { busy, run } = useSubmit();
  const save = () => run(async () => {
    try {
      const r = await rpc<any>('accounting', 'fpa_save_plan', { p_id: f.id || null, p_name: f.name, p_start: f.start, p_months: Number(f.months), p_note: null });
      toast.success(f.id ? 'Plan saved' : 'Plan created', { detail: f.id ? undefined : 'A Base version is ready to fill in' });
      await onSaved(r.id);
      onClose();
    } catch (err: any) {
      toast.error(err.message);
    }
  });
  return (
    <Modal title={f.id ? 'Edit plan' : 'New plan'} onClose={onClose}>
      <div className="form-grid">
        <label>Name<input value={f.name} onChange={(e) => setF({ ...f, name: e.target.value })} /></label>
        <label>First month<input type="date" value={f.start} onChange={(e) => setF({ ...f, start: e.target.value })} /></label>
        <label>Months (1 to 36)<input type="number" min={1} max={36} value={f.months} onChange={(e) => setF({ ...f, months: e.target.value })} /></label>
      </div>
      <div className="form-actions">
        <button className="primary" disabled={busy || !f.name} onClick={save}>Save plan</button>
        <button onClick={onClose}>Cancel</button>
      </div>
    </Modal>
  );
}

function CopyForm({ initial, versionId, onClose, onSaved }: { initial: any; versionId: string; onClose: () => void; onSaved: (id: string) => Promise<void> }) {
  const [f, setF] = useState(initial);
  const { busy, run } = useSubmit();
  const save = () => run(async () => {
    try {
      const r = await rpc<any>('accounting', 'fpa_copy_version', { p_version: versionId, p_name: f.name, p_scenario: f.scenario });
      toast.success('Version copied', { detail: 'The copy is a draft you can change' });
      await onSaved(r.id);
      onClose();
    } catch (err: any) {
      toast.error(err.message);
    }
  });
  return (
    <Modal title="Copy version" onClose={onClose}>
      <div className="form-grid">
        <label>Name<input value={f.name} onChange={(e) => setF({ ...f, name: e.target.value })} /></label>
        <label>Scenario
          <select value={f.scenario} onChange={(e) => setF({ ...f, scenario: e.target.value })}>
            {Object.entries(SCENARIOS).map(([k, v]) => <option key={k} value={k}>{v}</option>)}
          </select>
        </label>
      </div>
      <div className="form-actions">
        <button className="primary" disabled={busy || !f.name} onClick={save}>Copy</button>
        <button onClick={onClose}>Cancel</button>
      </div>
    </Modal>
  );
}

const toCells = (values: number[] | undefined, n: number) => Array.from({ length: n }, (_, i) => (values?.[i] === undefined || values?.[i] === null ? '' : String(values[i])));
const fromCells = (cells: string[]) => cells.map((c) => (c.trim() === '' ? 0 : Number(c)));

function MonthCells({ months, cells, setCells }: { months: string[]; cells: string[]; setCells: (c: string[]) => void }) {
  return (
    <div className="table-wrap budget-grid" style={{ marginTop: 12 }}>
      <table>
        <thead><tr>{months.map((m) => <th key={m}>{monthLabel(m)}</th>)}</tr></thead>
        <tbody>
          <tr>
            {months.map((m, i) => (
              <td key={m}><input aria-label={monthLabel(m)} type="number" step="any" value={cells[i]}
                onChange={(e) => { const next = [...cells]; next[i] = e.target.value; setCells(next); }} /></td>
            ))}
          </tr>
        </tbody>
      </table>
      <button type="button" onClick={() => setCells(cells.map(() => cells[0]))}>Copy first month to all</button>
    </div>
  );
}

function DriverForm({ initial, grid, onClose, onSaved }: { initial: any; grid: Grid; onClose: () => void; onSaved: () => void }) {
  const [f, setF] = useState({ ...initial, unit: initial.unit || '' });
  const [cells, setCells] = useState(() => toCells(initial.values, grid.months.length));
  const { busy, run } = useSubmit();
  const save = () => run(async () => {
    try {
      await rpc('accounting', 'fpa_save_driver', { p_version: grid.version.id, p_id: f.id || null, p_code: f.code, p_name: f.name,
        p_unit: f.unit || null, p_source: f.source, p_values: fromCells(cells) });
      toast.success('Driver saved');
      onSaved();
      onClose();
    } catch (err: any) {
      toast.error(err.message);
    }
  });
  return (
    <Modal title={f.id ? `Edit driver ${f.code}` : 'New driver'} onClose={onClose}>
      <div className="form-grid">
        <label>Code (used in formulas)<input value={f.code} placeholder="units" onChange={(e) => setF({ ...f, code: e.target.value })} /></label>
        <label>Name<input value={f.name} placeholder="Units sold" onChange={(e) => setF({ ...f, name: e.target.value })} /></label>
        <label>Unit<input value={f.unit} placeholder="pcs, %, people" onChange={(e) => setF({ ...f, unit: e.target.value })} /></label>
        <label>Actuals come from
          <select value={f.source} onChange={(e) => setF({ ...f, source: e.target.value })}>
            {Object.entries(SOURCES).map(([k, v]) => <option key={k} value={k}>{v}</option>)}
          </select>
        </label>
      </div>
      <MonthCells months={grid.months} cells={cells} setCells={setCells} />
      <div className="form-actions">
        <button className="primary" disabled={busy || !f.code || !f.name} onClick={save}>Save driver</button>
        <button onClick={onClose}>Cancel</button>
      </div>
    </Modal>
  );
}

function LineForm({ initial, grid, accounts, costCenters, onClose, onSaved }: {
  initial: any; grid: Grid; accounts: Account[]; costCenters: CostCenter[]; onClose: () => void; onSaved: () => void;
}) {
  const [f, setF] = useState({ ...initial, base_amount: initial.base_amount ?? '', growth_pct: initial.growth_pct ?? '', formula: initial.formula || '' });
  const [cells, setCells] = useState(() => toCells(initial.values, grid.months.length));
  const { busy, run } = useSubmit();
  const refs = [...grid.drivers.map((d) => d.code), ...grid.lines.filter((l) => l.id !== f.id).map((l) => l.code)];
  const save = () => run(async () => {
    try {
      await rpc('accounting', 'fpa_save_line', {
        p_version: grid.version.id, p_id: f.id || null, p_code: f.code, p_account: f.account_id, p_cost_center: f.cost_center_id || null,
        p_method: f.method, p_values: f.method === 'fixed' ? fromCells(cells) : [],
        p_base: f.method === 'growth' ? Number(f.base_amount) : null, p_growth: f.method === 'growth' ? Number(f.growth_pct) : null,
        p_formula: f.method === 'formula' ? f.formula : null
      });
      toast.success('Line saved');
      onSaved();
      onClose();
    } catch (err: any) {
      toast.error(err.message);
    }
  });
  const remove = () => run(async () => {
    if (!(await confirmDialog(`Delete line ${f.code}?`))) return;
    try {
      await rpc('accounting', 'fpa_delete_line', { p_id: f.id });
      toast.success('Line deleted');
      onSaved();
      onClose();
    } catch (err: any) {
      toast.error(err.message);
    }
  });
  return (
    <Modal title={f.id ? `Edit line ${f.code}` : 'New plan line'} onClose={onClose}>
      <div className="form-grid">
        <label>Code (used in formulas)<input value={f.code} placeholder="revenue" onChange={(e) => setF({ ...f, code: e.target.value })} /></label>
        <label>Account
          <select value={f.account_id} onChange={(e) => setF({ ...f, account_id: e.target.value })}>
            <option value="">Choose an account</option>
            {accounts.map((a) => <option key={a.id} value={a.id}>{a.code} {a.name} ({a.type})</option>)}
          </select>
        </label>
        <label>Cost center
          <select value={f.cost_center_id} onChange={(e) => setF({ ...f, cost_center_id: e.target.value })}>
            <option value="">All</option>
            {costCenters.map((c) => <option key={c.id} value={c.id}>{c.code} {c.name}</option>)}
          </select>
        </label>
        <label>How it's worked out
          <select value={f.method} onChange={(e) => setF({ ...f, method: e.target.value })}>
            <option value="fixed">Amount for each month</option>
            <option value="growth">Starting amount plus monthly growth</option>
            <option value="formula">Formula over drivers and lines</option>
          </select>
        </label>
      </div>
      {f.method === 'fixed' && <MonthCells months={grid.months} cells={cells} setCells={setCells} />}
      {f.method === 'growth' && (
        <div className="form-grid">
          <label>First month amount<input type="number" step="any" value={f.base_amount} onChange={(e) => setF({ ...f, base_amount: e.target.value })} /></label>
          <label>Growth each month (%)<input type="number" step="any" value={f.growth_pct} onChange={(e) => setF({ ...f, growth_pct: e.target.value })} /></label>
        </div>
      )}
      {f.method === 'formula' && (
        <>
          <label>Formula<input value={f.formula} placeholder="units * price" onChange={(e) => setF({ ...f, formula: e.target.value })} /></label>
          <p className="muted">Use numbers, + - * / and brackets, and these codes: {refs.length ? refs.map((r) => <code key={r} style={{ marginRight: 6 }}>{r}</code>) : 'add a driver first'}</p>
        </>
      )}
      <div className="form-actions">
        <button className="primary" disabled={busy || !f.code || !f.account_id} onClick={save}>Save line</button>
        {f.id && <button className="danger" disabled={busy} onClick={remove}>Delete line</button>}
        <button onClick={onClose}>Cancel</button>
      </div>
    </Modal>
  );
}
