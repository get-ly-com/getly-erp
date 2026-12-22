import Link from 'next/link';
import { useRouter } from 'next/router';
import { FormEvent, useCallback, useEffect, useMemo, useRef, useState } from 'react';
import AppShell, { useAccount } from '@/components/AppShell';
import { confirmDialog } from '@/components/ConfirmDialog';
import CrmNav from '@/components/CrmNav';
import Drawer from '@/components/Drawer';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import Modal from '@/components/Modal';
import SalespersonSelect from '@/components/SalespersonSelect';
import { SkeletonTable } from '@/components/Skeleton';
import TargetChart from '@/components/TargetChart';
import TargetGrid from '@/components/TargetGrid';
import TargetPlan from '@/components/TargetPlan';
import { toast } from '@/components/Toast';
import Segmented from '@/components/ui/Segmented';
import { api, formatDate, money } from '@/lib/api';
import { rpc } from '@/lib/db';
import { plural } from '@/lib/format';
import { Cell, Period, Row, STATUS_LABEL, Settings, TEAM, YearData, buildReport, currentPeriod, periodLabels } from '@/lib/salesTargets';
import useSubmit from '@/lib/useSubmit';
import s from '@/styles/sales-targets.module.css';

const PERIODS: { value: Period; label: string }[] = [{ value: 'month', label: 'Monthly' }, { value: 'quarter', label: 'Quarterly' }, { value: 'year', label: 'Yearly' }];
const YEARS_BACK = 3;
const YEARS_AHEAD = 1;
const LEAVE = 'Leave without saving? The targets you typed will be lost.';

export default function SalesTargets() {
  return <AppShell><SalesTargetsPage /></AppShell>;
}

function SalesTargetsPage() {
  const router = useRouter();
  const thisYear = new Date().getFullYear();
  const [year, setYear] = useState(thisYear);
  const [chosen, setChosen] = useState<Period | null>(null);
  const [data, setData] = useState<YearData | null>(null);
  const [error, setError] = useState('');
  const [dirty, setDirty] = useState(false);
  const [settingsOpen, setSettingsOpen] = useState(false);
  const [version, setVersion] = useState(0);
  const tab = router.query.tab === 'set' ? 'set' : 'report';
  const period = chosen || data?.settings.default_period || 'month';

  // Only the latest answer counts, so changing the year quickly cannot show the wrong one
  const latest = useRef(0);
  const load = useCallback(async () => {
    const mine = ++latest.current;
    try {
      const next = await rpc<YearData>('crm', 'sales_targets_year', { p_year: year });
      if (mine !== latest.current) return;
      setData(next);
      setVersion((n) => n + 1);
      setError('');
    } catch (err: any) {
      if (mine === latest.current) setError(err.message);
    }
  }, [year]);
  useEffect(() => { load(); }, [load]);

  useEffect(() => {
    if (!dirty) return;
    const warn = (event: BeforeUnloadEvent) => event.preventDefault();
    // Links inside the app do not fire beforeunload, so ask here
    const ask = async (event: MouseEvent) => {
      const link = (event.target as Element | null)?.closest?.('a[href]') as HTMLAnchorElement | null;
      if (!link || link.target === '_blank' || event.button !== 0 || event.ctrlKey || event.metaKey || event.shiftKey) return;
      event.preventDefault();
      event.stopPropagation();
      if (await confirmDialog(LEAVE)) { setDirty(false); router.push(link.getAttribute('href')!); }
    };
    window.addEventListener('beforeunload', warn);
    document.addEventListener('click', ask, true);
    return () => { window.removeEventListener('beforeunload', warn); document.removeEventListener('click', ask, true); };
  }, [dirty, router]);

  const leaving = async (then: () => void) => {
    if (dirty && !(await confirmDialog(LEAVE))) return;
    setDirty(false);
    then();
  };
  const openTab = (next: string) => leaving(() => router.replace({ query: next === 'set' ? { tab: 'set' } : {} }, undefined, { shallow: true }));

  return (
    <div className="stack">
      <CrmNav />
      <div className="page-head">
        <h1>Sales targets</h1>
        {data?.can_edit && <div className="row-actions"><button disabled={dirty} title={dirty ? 'Save your targets first' : undefined} onClick={() => setSettingsOpen(true)}>Settings</button></div>}
      </div>
      {data?.scope === 'team' && (
        <div className="tabs">
          <button className={tab === 'report' ? 'active' : ''} aria-pressed={tab === 'report'} onClick={() => openTab('report')}>Team report</button>
          <button className={tab === 'set' ? 'active' : ''} aria-pressed={tab === 'set'} onClick={() => openTab('set')}>Set targets</button>
        </div>
      )}
      <div className="report-filters" style={{ alignItems: 'end' }}>
        <label>Year
          <select value={year} onChange={(e) => { const next = Number(e.target.value); leaving(() => { setData(null); setYear(next); }); }}>
            {Array.from({ length: YEARS_BACK + YEARS_AHEAD + 1 }, (_, i) => thisYear + YEARS_AHEAD - i).map((value) => <option key={value}>{value}</option>)}
          </select>
        </label>
        <Segmented label="Show by" options={PERIODS} value={period} onChange={setChosen} />
      </div>
      <ErrorNotice title="Sales targets did not load" message={error} onRetry={load} />
      {!data && !error && <SkeletonTable />}
      {data && data.year === year && (tab === 'set' && data.scope === 'team'
        ? <TargetGrid key={version} data={data} period={period} onSaved={load} onDirty={setDirty} />
        : <Report data={data} period={period} onSet={() => openTab('set')} onChanged={load} />)}
      {settingsOpen && data && <SettingsForm settings={data.settings} onClose={() => setSettingsOpen(false)} onSaved={async () => { setChosen(null); await load(); }} />}
    </div>
  );
}

function Report({ data, period, onSet, onChanged }: { data: YearData; period: Period; onSet: () => void; onChanged: () => Promise<void> }) {
  const { team, people, hasCompanyTarget } = useMemo(() => buildReport(data, period), [data, period]);
  const labels = periodLabels(period, data.year);
  const now = currentPeriod(data, period);
  const [who, setWho] = useState(TEAM);
  const [picked, setPicked] = useState<number | null>(null);
  const [plan, setPlan] = useState<Row | null>(null);
  useEffect(() => setPicked(null), [period, data.year]);

  const m = (value: number) => money(value, data.currency);
  const isTeam = data.scope === 'team';
  const rows = isTeam && (people.length > 1 || hasCompanyTarget) ? [...people, team] : people;
  const shown = rows.find(({ id }) => id === who) || rows[rows.length - 1];
  const at = picked ?? now ?? 0;
  const cellOf = (row: Row) => (at === labels.length ? row.year : row.cells[at] || row.year);
  const thisMonth = data.year === Number(data.today.slice(0, 4));

  return (
    <>
      {!rows.length ? (
        <div className="card">
          <EmptyState icon="target" title={`No targets for ${data.year} yet`}
            line={isTeam ? 'Set what each person should sell. Paid and forecast then fill in from their invoices.' : 'Your manager has not set a target for you yet.'}
            action={data.can_edit ? { label: 'Set targets', onClick: onSet } : undefined} />
        </div>
      ) : (
        <>
          <section className="card stack" aria-labelledby="targets-chart">
            <div className="section-head">
              <h2 id="targets-chart" style={{ margin: 0 }}>{shown.name}, {data.year}</h2>
              {rows.length > 1 && (
                <label>Show
                  <select value={shown.id} onChange={(e) => setWho(e.target.value)}>
                    {[...rows].reverse().map((row) => <option key={row.id} value={row.id}>{row.name}</option>)}
                  </select>
                </label>
              )}
            </div>
            <TargetChart name={shown.name} labels={labels} cells={shown.cells} fmt={m} />
          </section>

          <section className="card stack" aria-labelledby="targets-summary">
            <div className="section-head">
              <h2 id="targets-summary" style={{ margin: 0 }}>Progress</h2>
              {period !== 'year' && (
                <label>Period
                  <select value={at} onChange={(e) => setPicked(Number(e.target.value))}>
                    {labels.map((label, i) => <option key={label} value={i}>{label} {data.year}</option>)}
                    <option value={labels.length}>Whole year</option>
                  </select>
                </label>
              )}
            </div>
            <div className="table-wrap">
              <table className={s.grid}>
                <thead><tr><th>Salesperson</th><th className="num">Target</th><th className="num">Paid</th><th className="num">Forecast</th><th className="num">Paid + forecast</th><th>Progress</th><th aria-label="Actions" /></tr></thead>
                <tbody>
                  {rows.map((row) => {
                    const cell = cellOf(row);
                    return (
                      <tr key={row.id} className={row.id === TEAM ? s.sumRow : undefined}>
                        <td className="wrap">{row.name}</td>
                        <td className="num">{cell.target ? m(cell.target) : '-'}</td>
                        <td className="num">{m(cell.paid)}<Share part={cell.paid} cell={cell} /></td>
                        <td className="num">{m(cell.forecast)}<Share part={cell.forecast} cell={cell} /></td>
                        <td className="num">{m(cell.total)}<Share part={cell.total} cell={cell} /></td>
                        <td><div className={s.meter} aria-hidden="true"><span className={s[cell.status]} style={{ width: `${Math.min(100, cell.pct || 0)}%` }} /></div><StatusText cell={cell} /></td>
                        <td>{row.id !== TEAM && thisMonth && <button className="small always" onClick={() => setPlan(row)}>How to hit it</button>}</td>
                      </tr>
                    );
                  })}
                </tbody>
              </table>
            </div>
            <p className="muted small" style={{ margin: 0 }}>
              Paid is money received. Forecast is still owed on sent invoices. Both are before tax and go by invoice date.
              On track means at least {data.settings.on_track_pct}% of what should be in by today; at risk means at least {data.settings.at_risk_pct}%.
            </p>
          </section>

          {period !== 'year' && (
            <section className="card stack" aria-labelledby="targets-year">
              <div className="section-head"><h2 id="targets-year" style={{ margin: 0 }}>The whole year</h2></div>
              <div className="table-wrap">
                <table className={s.grid}>
                  <thead><tr><th>Salesperson</th>{labels.map((label) => <th key={label} className="num">{label}</th>)}<th className="num">Year total</th></tr></thead>
                  <tbody>
                    {rows.map((row) => (
                      <tr key={row.id} className={row.id === TEAM ? s.sumRow : undefined}>
                        <td className="wrap">{row.name}</td>
                        {row.cells.map((cell, i) => <YearCell key={labels[i]} cell={cell} fmt={m} />)}
                        <YearCell cell={row.year} fmt={m} />
                      </tr>
                    ))}
                  </tbody>
                </table>
              </div>
            </section>
          )}
        </>
      )}

      {data.unassigned.count > 0 && <NeedsSalesperson data={data} onChanged={onChanged} />}

      <Drawer open={Boolean(plan)} title="How to hit this month's target" subtitle={plan?.name} onClose={() => setPlan(null)}>
        {plan && <TargetPlan user={plan.id} />}
      </Drawer>
    </>
  );
}

// Rounded down, so 59.6% never reads as having reached a 60% mark
const wholePct = (value: number) => `${Math.floor(value + 1e-9)}%`;

const Share = ({ part, cell }: { part: number; cell: Cell }) =>
  cell.target > 0 ? <div className="muted small">{wholePct((part / cell.target) * 100)}</div> : null;

const StatusText = ({ cell }: { cell: Cell }) => <span className={`${s.pill} ${s[`t_${cell.status}`]}`}>{STATUS_LABEL[cell.status]}</span>;

function YearCell({ cell, fmt }: { cell: Cell; fmt: (value: number) => string }) {
  if (!cell.target && !cell.total) return <td className="num muted">-</td>;
  return (
    <td className="num" title={`${fmt(cell.paid)} paid, ${fmt(cell.forecast)} forecast, target ${cell.target ? fmt(cell.target) : 'not set'}. ${STATUS_LABEL[cell.status]}`}>
      {fmt(cell.total)}
      <div className={`small ${s[`t_${cell.status}`]}`}>{cell.pct === null ? 'No target' : wholePct(cell.pct)}</div>
    </td>
  );
}

// Invoices nobody gets credit for, so the report can be put right here
function NeedsSalesperson({ data, onChanged }: { data: YearData; onChanged: () => Promise<void> }) {
  const canEdit = useAccount()?.canEdit !== false;
  const [busy, setBusy] = useState('');
  const { count, amount, invoices } = data.unassigned;
  const assign = async (id: string, person: string) => {
    if (!person) return;
    setBusy(id);
    try {
      const saved = await api.put(`/api/accounting/invoices/${id}`, { salesperson_id: person });
      if (saved?.salesperson_id !== person) throw new Error('The salesperson was not saved. Try again in a few minutes.');
      toast.success('Salesperson saved');
      await onChanged();
    } catch (err: any) {
      toast.error('Could not save the salesperson', { detail: err.message });
    } finally {
      setBusy('');
    }
  };
  return (
    <section className="card stack" aria-labelledby="targets-nobody">
      <div>
        <h2 id="targets-nobody" style={{ margin: 0 }}>{plural(count, 'invoice')} {count === 1 ? 'needs' : 'need'} a salesperson</h2>
        <p className="muted" style={{ margin: '4px 0 0' }}>{money(amount, data.currency)} is not counted for anyone.{count > invoices.length ? ` The newest ${invoices.length} are shown.` : ''}</p>
      </div>
      <div className="table-wrap">
        <table>
          <thead><tr><th>Invoice</th><th>Customer</th><th>Date</th><th className="num">Amount</th>{canEdit && <th>Salesperson</th>}</tr></thead>
          <tbody>
            {invoices.map((row) => (
              <tr key={row.id}>
                <td><Link href={`/dashboard/accounting/invoice/${row.id}`}>{row.invoice_number}</Link></td>
                <td className="wrap">{row.customer_name}</td>
                <td>{formatDate(row.invoice_date)}</td>
                <td className="num">{money(row.amount, data.currency)}</td>
                {canEdit && <td><SalespersonSelect bare label={`Salesperson for ${row.invoice_number}`} disabled={busy !== ''} onChange={(person) => assign(row.id, person)} /></td>}
              </tr>
            ))}
          </tbody>
        </table>
      </div>
    </section>
  );
}

function SettingsForm({ settings, onClose, onSaved }: { settings: Settings; onClose: () => void; onSaved: () => Promise<void> }) {
  const [form, setForm] = useState({ period: settings.default_period, onTrack: String(settings.on_track_pct), atRisk: String(settings.at_risk_pct) });
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const submit = (event: FormEvent) => {
    event.preventDefault();
    return run(async () => {
      try {
        await rpc('crm', 'save_target_settings', { p_default_period: form.period, p_on_track: Number(form.onTrack), p_at_risk: Number(form.atRisk) });
        toast.success('Settings saved');
        await onSaved();
        onClose();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };
  return (
    <Modal title="Target settings" onClose={onClose}>
      <form onSubmit={submit}>
        <div className="form-grid">
          <label>Show by default
            <select value={form.period} onChange={(e) => setForm({ ...form, period: e.target.value as Period })}>
              {PERIODS.map(({ value, label }) => <option key={value} value={value}>{label}</option>)}
            </select>
          </label>
          <label>On track from (%)<input required type="number" min="2" max="100" value={form.onTrack} onChange={(e) => setForm({ ...form, onTrack: e.target.value })} /></label>
          <label>At risk from (%)<input required type="number" min="1" max="99" value={form.atRisk} onChange={(e) => setForm({ ...form, atRisk: e.target.value })} /></label>
        </div>
        <p className="muted">Anything below the at risk percentage shows as behind.</p>
        <ErrorNotice message={error} />
        <div className="form-actions"><button className="primary" disabled={busy}>Save</button><button type="button" onClick={onClose}>Cancel</button></div>
      </form>
    </Modal>
  );
}
