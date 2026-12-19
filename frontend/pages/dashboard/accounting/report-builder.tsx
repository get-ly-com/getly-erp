import { useCallback, useEffect, useState } from 'react';
import { useRouter } from 'next/router';
import AccountingNav from '@/components/AccountingNav';
import { PageHead } from '@/components/AccountingKit';
import AppShell from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import { confirmDialog } from '@/components/ConfirmDialog';
import { toast } from '@/components/Toast';
import { money } from '@/lib/api';
import { currentTenantId, rows as readRows, rpc } from '@/lib/db';
import SheetFeeds from '@/components/SheetFeeds';

export default function ReportBuilder() {
  return <AppShell><ReportBuilderApp /></AppShell>;
}

type Period = 'month' | 'quarter' | 'year';
type RowSpec = { label: string; kind: 'group' | 'each'; types: string[]; code_from: string | null; code_to: string | null };
type Layout = { period: Period; count: number; end: string | null; budget_id: string | null; prior: boolean; rows: RowSpec[] };
type Saved = { id: string; name: string; layout: Layout; updated_at: string };
type Col = { i: number; label: string; from: string; to: string };
type GridRow = { label: string; group: string; kind: string; accounts: number; actual: number[]; budget: number[] | null; prior: number[] | null };
type Grid = { name: string; columns: Col[]; rows: GridRow[]; has_budget: boolean; has_prior: boolean; sign_rule: string };
type Budget = { id: string; name: string; fiscal_year: number };
type Schedule = { id: string; name: string; what: 'report' | 'board_pack'; report_id: string | null; report: string | null;
  day_of_month: number; recipients: string[]; active: boolean; last_period: string | null; last_run_at: string | null };
type Run = { id: string; schedule: string; period: string; status: string; sent: number; note: string | null; manual: boolean; ran_at: string };

const TYPES = ['revenue', 'expense', 'asset', 'liability', 'equity'];
const TYPE_LABEL: Record<string, string> = { revenue: 'Sales', expense: 'Costs', asset: 'Assets', liability: 'Liabilities', equity: 'Equity' };
const lastMonth = () => { const d = new Date(); d.setDate(1); d.setMonth(d.getMonth() - 1); return d.toISOString().slice(0, 7); };
const blankRow = (): RowSpec => ({ label: '', kind: 'group', types: ['revenue'], code_from: null, code_to: null });
const starter = (): Layout => ({
  period: 'month', count: 6, end: null, budget_id: null, prior: false,
  rows: [{ label: 'Sales', kind: 'group', types: ['revenue'], code_from: null, code_to: null },
         { label: 'Costs', kind: 'group', types: ['expense'], code_from: null, code_to: null }]
});
const sum = (a: number[] | null) => (a || []).reduce((s, v) => s + Number(v || 0), 0);
const pct = (a: number, b: number) => (b ? `${(((a - b) / Math.abs(b)) * 100).toFixed(1)}%` : '—');

function ReportBuilderApp() {
  const router = useRouter();
  const [tab, setTab] = useState<'build' | 'schedules' | 'sheets'>('build');
  const [tenantId, setTenantId] = useState('');
  useEffect(() => { currentTenantId().then(setTenantId).catch(() => setTenantId('')); }, []);
  const [saved, setSaved] = useState<Saved[]>([]);
  const [budgets, setBudgets] = useState<Budget[]>([]);
  const [current, setCurrent] = useState<string>('');
  const [name, setName] = useState('');
  const [layout, setLayout] = useState<Layout>(starter());
  const [grid, setGrid] = useState<Grid | null>(null);
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState('');

  const loadSaved = useCallback(async () => {
    try { setSaved(await rpc<Saved[]>('accounting', 'cr_list_reports')); setError(''); } catch (e: any) { setError(e.message); }
  }, []);
  useEffect(() => {
    loadSaved();
    readRows<Budget>('accounting', 'budgets', (q) => q.order('fiscal_year', { ascending: false })).then(setBudgets).catch(() => setBudgets([]));
  }, [loadSaved]);

  const pick = (id: string, list = saved) => {
    setCurrent(id); setGrid(null);
    const s = list.find((x) => x.id === id);
    if (s) { setName(s.name); setLayout({ ...starter(), ...s.layout }); } else { setName(''); setLayout(starter()); }
  };
  useEffect(() => {
    const q = router.query.report;
    if (typeof q === 'string' && saved.some((s) => s.id === q) && current !== q) pick(q);
  }, [router.query.report, saved]);

  const run = async () => {
    setBusy(true);
    try { setGrid(await rpc<Grid>('accounting', 'cr_run_report', { p_layout: layout, p_end: layout.end })); setError(''); }
    catch (e: any) { toast.error(e.message); }
    setBusy(false);
  };
  const save = async () => {
    try {
      const id = await rpc<string>('accounting', 'cr_save_report', { p_id: current || null, p_name: name, p_layout: layout });
      toast.success('Report saved');
      const list = await rpc<Saved[]>('accounting', 'cr_list_reports');
      setSaved(list); setCurrent(id);
    } catch (e: any) { toast.error(e.message); }
  };
  const remove = async () => {
    if (!current || !(await confirmDialog('Delete this saved report? Schedules that send it stop too.'))) return;
    try { await rpc('accounting', 'cr_delete_report', { p_id: current }); toast.success('Report deleted'); pick(''); loadSaved(); }
    catch (e: any) { toast.error(e.message); }
  };

  const setRow = (i: number, patch: Partial<RowSpec>) =>
    setLayout((l) => ({ ...l, rows: l.rows.map((r, j) => (j === i ? { ...r, ...patch } : r)) }));
  const toggleType = (i: number, t: string) => {
    const r = layout.rows[i];
    setRow(i, { types: r.types.includes(t) ? r.types.filter((x) => x !== t) : [...r.types, t] });
  };

  return (
    <div className="stack">
      <AccountingNav />
      <PageHead title="Report builder" line="Build your own report: pick the rows, the periods, and compare to budget or last year. Save it and email it each month." />
      <div className="tabs" role="tablist" aria-label="Report builder">
        <button role="tab" aria-selected={tab === 'build'} className={tab === 'build' ? 'active' : ''} onClick={() => setTab('build')}>Build</button>
        <button role="tab" aria-selected={tab === 'schedules'} className={tab === 'schedules' ? 'active' : ''} onClick={() => setTab('schedules')}>Monthly emails</button>
        <button role="tab" aria-selected={tab === 'sheets'} className={tab === 'sheets' ? 'active' : ''} onClick={() => setTab('sheets')}>Spreadsheet links</button>
      </div>
      <ErrorNotice message={error} onRetry={loadSaved} />

      {tab === 'sheets' ? (tenantId ? <SheetFeeds tenantId={tenantId} /> : null) : tab === 'schedules' ? <Schedules reports={saved} /> : <>
        <div className="card stack">
          <div className="report-filters">
            <label>Saved report
              <select value={current} onChange={(e) => pick(e.target.value)}>
                <option value="">New report</option>
                {saved.map((s) => <option key={s.id} value={s.id}>{s.name}</option>)}
              </select>
            </label>
            <label>Name<input value={name} maxLength={120} onChange={(e) => setName(e.target.value)} placeholder="Monthly P&L" /></label>
          </div>
          <div className="report-filters">
            <label>Columns
              <select value={layout.period} onChange={(e) => setLayout({ ...layout, period: e.target.value as Period })}>
                <option value="month">Months</option><option value="quarter">Quarters</option><option value="year">Years</option>
              </select>
            </label>
            <label>How many<input type="number" min={1} max={24} value={layout.count}
              onChange={(e) => setLayout({ ...layout, count: Math.min(24, Math.max(1, Number(e.target.value) || 1)) })} style={{ width: 70 }} /></label>
            <label>Last period<input type="month" value={layout.end || lastMonth()} onChange={(e) => setLayout({ ...layout, end: e.target.value || null })} /></label>
            <label>Budget
              <select value={layout.budget_id || ''} onChange={(e) => setLayout({ ...layout, budget_id: e.target.value || null })}>
                <option value="">No budget</option>
                {budgets.map((b) => <option key={b.id} value={b.id}>{b.name} ({b.fiscal_year})</option>)}
              </select>
            </label>
            <label style={{ flexDirection: 'row', alignItems: 'center', gap: 6 }}>
              <input type="checkbox" checked={layout.prior} onChange={(e) => setLayout({ ...layout, prior: e.target.checked })} /> Compare to last year
            </label>
          </div>

          <div className="table-wrap">
            <table>
              <thead><tr><th style={{ textAlign: 'left' }}>Row name</th><th>Show</th><th>Account types</th><th>Code from</th><th>Code to</th><th /></tr></thead>
              <tbody>{layout.rows.map((r, i) => (
                <tr key={i}>
                  <td><input value={r.label} maxLength={80} onChange={(e) => setRow(i, { label: e.target.value })} aria-label="Row name" /></td>
                  <td><select value={r.kind} onChange={(e) => setRow(i, { kind: e.target.value as RowSpec['kind'] })} aria-label="Show">
                    <option value="group">One total</option><option value="each">Each account</option></select></td>
                  <td>{TYPES.map((t) => (
                    <label key={t} style={{ display: 'inline-flex', gap: 4, marginRight: 8 }}>
                      <input type="checkbox" checked={r.types.includes(t)} onChange={() => toggleType(i, t)} />{TYPE_LABEL[t]}
                    </label>))}</td>
                  <td><input value={r.code_from || ''} maxLength={20} style={{ width: 80 }} onChange={(e) => setRow(i, { code_from: e.target.value || null })} aria-label="Code from" /></td>
                  <td><input value={r.code_to || ''} maxLength={20} style={{ width: 80 }} onChange={(e) => setRow(i, { code_to: e.target.value || null })} aria-label="Code to" /></td>
                  <td><button className="danger" disabled={layout.rows.length < 2}
                    onClick={() => setLayout({ ...layout, rows: layout.rows.filter((_, j) => j !== i) })}>Remove</button></td>
                </tr>))}</tbody>
            </table>
          </div>
          <div className="report-filters">
            <button disabled={layout.rows.length >= 30} onClick={() => setLayout({ ...layout, rows: [...layout.rows, blankRow()] })}>Add row</button>
            <button className="primary" disabled={busy} onClick={run}>{busy ? 'Running…' : 'Run report'}</button>
            <button onClick={save} disabled={!name.trim()}>{current ? 'Save changes' : 'Save report'}</button>
            {current && <button className="danger" onClick={remove}>Delete</button>}
          </div>
        </div>
        {grid ? <GridView grid={grid} /> : <div className="card"><EmptyState icon="accounting" title="No report run yet"
          line="Set the rows and periods, then run it. Saving needs a manager." /></div>}
      </>}
    </div>
  );
}

function GridView({ grid }: { grid: Grid }) {
  const right = { textAlign: 'right' as const, whiteSpace: 'nowrap' as const };
  return (
    <div className="card table-wrap">
      <table>
        <thead><tr>
          <th style={{ textAlign: 'left' }}>Row</th>
          {grid.columns.map((c) => <th key={c.i} style={right}>{c.label}</th>)}
          <th style={right}>Total</th>
          {grid.has_budget && <><th style={right}>Budget</th><th style={right}>Vs budget</th></>}
          {grid.has_prior && <><th style={right}>Last year</th><th style={right}>Change</th></>}
        </tr></thead>
        <tbody>{grid.rows.map((r, n) => {
          const total = sum(r.actual); const bud = sum(r.budget); const pri = sum(r.prior);
          return <tr key={n}>
            <td>{r.label}{r.accounts === 0 && <span className="muted small"> (no accounts match)</span>}</td>
            {r.actual.map((v, i) => <td key={i} style={right} title={r.budget ? `Budget ${money(r.budget[i])}` : undefined}>{money(v)}</td>)}
            <td style={right}><strong>{money(total)}</strong></td>
            {grid.has_budget && <><td style={right}>{money(bud)}</td><td style={right}>{money(total - bud)} ({pct(total, bud)})</td></>}
            {grid.has_prior && <><td style={right}>{money(pri)}</td><td style={right}>{money(total - pri)} ({pct(total, pri)})</td></>}
          </tr>;
        })}</tbody>
      </table>
      <p className="muted small">{grid.sign_rule}</p>
    </div>
  );
}

const EMAIL_RE = /^[^@\s<>,;"]+@[^@\s<>,;"]+\.[a-z]{2,}$/i;

function Schedules({ reports }: { reports: Saved[] }) {
  const [data, setData] = useState<{ schedules: Schedule[]; runs: Run[] } | null>(null);
  const [error, setError] = useState('');
  const [form, setForm] = useState({ id: '', name: '', what: 'board_pack' as Schedule['what'], report: '', day: 3, to: '', active: true });

  const load = useCallback(async () => {
    try { setData(await rpc('accounting', 'rs_list')); setError(''); } catch (e: any) { setError(e.message); }
  }, []);
  useEffect(() => { load(); }, [load]);

  const save = async () => {
    const list = form.to.split(/[\s,;]+/).map((x) => x.trim()).filter(Boolean);
    const bad = list.find((x) => !EMAIL_RE.test(x));
    if (bad) { toast.error(`"${bad}" is not a valid email address`); return; }
    try {
      await rpc('accounting', 'rs_save_schedule', { p_id: form.id || null, p_name: form.name, p_what: form.what,
        p_report: form.what === 'report' ? form.report || null : null, p_day: form.day, p_recipients: list, p_active: form.active });
      toast.success('Schedule saved');
      setForm({ id: '', name: '', what: 'board_pack', report: '', day: 3, to: '', active: true });
      load();
    } catch (e: any) { toast.error(e.message); }
  };
  const runNow = async (s: Schedule) => {
    if (!(await confirmDialog(`Email "${s.name}" now to ${s.recipients.length} address(es)?`))) return;
    try {
      const r = await rpc<{ status: string; sent: number; note?: string }>('accounting', 'rs_run_now', { p_id: s.id });
      if (r.status === 'queued') toast.success(`Queued ${r.sent} email(s)`); else toast.error(r.note || 'It did not send');
      load();
    } catch (e: any) { toast.error(e.message); }
  };
  const remove = async (s: Schedule) => {
    if (!(await confirmDialog(`Stop and delete "${s.name}"?`))) return;
    try { await rpc('accounting', 'rs_delete', { p_id: s.id }); load(); } catch (e: any) { toast.error(e.message); }
  };

  if (error) return <ErrorNotice title="Monthly emails didn’t load" message={error} onRetry={load} />;
  return (
    <div className="stack">
      <div className="card stack">
        <p className="muted small">Each month, on the day you pick, we email last month’s report to the addresses below. Only managers can set this up.</p>
        <div className="report-filters">
          <label>Name<input value={form.name} maxLength={120} onChange={(e) => setForm({ ...form, name: e.target.value })} placeholder="Board, monthly" /></label>
          <label>Send
            <select value={form.what} onChange={(e) => setForm({ ...form, what: e.target.value as Schedule['what'] })}>
              <option value="board_pack">Board pack notice</option><option value="report">A saved report</option>
            </select>
          </label>
          {form.what === 'report' && <label>Report
            <select value={form.report} onChange={(e) => setForm({ ...form, report: e.target.value })}>
              <option value="">Pick a report</option>
              {reports.map((r) => <option key={r.id} value={r.id}>{r.name}</option>)}
            </select>
          </label>}
          <label>Day of month<input type="number" min={1} max={28} value={form.day} style={{ width: 70 }}
            onChange={(e) => setForm({ ...form, day: Math.min(28, Math.max(1, Number(e.target.value) || 1)) })} /></label>
          <label style={{ flexDirection: 'row', alignItems: 'center', gap: 6 }}>
            <input type="checkbox" checked={form.active} onChange={(e) => setForm({ ...form, active: e.target.checked })} /> On
          </label>
        </div>
        <label>Email to (up to 20, separated by commas)
          <textarea rows={2} value={form.to} onChange={(e) => setForm({ ...form, to: e.target.value })} placeholder="chair@example.com, cfo@example.com" />
        </label>
        <div className="report-filters">
          <button className="primary" onClick={save} disabled={!form.name.trim() || !form.to.trim()}>{form.id ? 'Save changes' : 'Add schedule'}</button>
          {form.id && <button onClick={() => setForm({ id: '', name: '', what: 'board_pack', report: '', day: 3, to: '', active: true })}>Cancel</button>}
        </div>
      </div>

      {!data ? null : data.schedules.length === 0 ? (
        <div className="card"><EmptyState icon="accounting" title="No monthly emails yet" line="Add one above to send the board pack or a saved report each month." /></div>
      ) : (
        <div className="card table-wrap"><table>
          <thead><tr><th style={{ textAlign: 'left' }}>Name</th><th>Sends</th><th>Day</th><th>To</th><th>Last sent</th><th /></tr></thead>
          <tbody>{data.schedules.map((s) => <tr key={s.id}>
            <td>{s.name}{!s.active && <span className="muted small"> (off)</span>}</td>
            <td>{s.what === 'board_pack' ? 'Board pack notice' : s.report}</td>
            <td>{s.day_of_month}</td>
            <td className="small">{s.recipients.join(', ')}</td>
            <td>{s.last_period || '—'}</td>
            <td style={{ whiteSpace: 'nowrap' }}>
              <button onClick={() => setForm({ id: s.id, name: s.name, what: s.what, report: s.report_id || '', day: s.day_of_month, to: s.recipients.join(', '), active: s.active })}>Edit</button>{' '}
              <button onClick={() => runNow(s)}>Send now</button>{' '}
              <button className="danger" onClick={() => remove(s)}>Delete</button>
            </td>
          </tr>)}</tbody>
        </table></div>
      )}

      {data && data.runs.length > 0 && (
        <div className="card table-wrap"><h3>Send log</h3><table>
          <thead><tr><th style={{ textAlign: 'left' }}>When</th><th>Schedule</th><th>Month</th><th>Result</th><th>Emails</th><th>Note</th></tr></thead>
          <tbody>{data.runs.map((r) => <tr key={r.id}>
            <td>{new Date(r.ran_at).toLocaleString()}{r.manual ? ' (by hand)' : ''}</td>
            <td>{r.schedule}</td><td>{r.period}</td>
            <td>{r.status === 'queued' ? 'Queued' : 'Failed'}</td><td>{r.sent}</td><td className="small">{r.note || ''}</td>
          </tr>)}</tbody>
        </table></div>
      )}
    </div>
  );
}
