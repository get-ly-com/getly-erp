import Link from 'next/link';
import { useRouter } from 'next/router';
import { FormEvent, KeyboardEvent, useCallback, useEffect, useMemo, useRef, useState } from 'react';
import AnalyticsNav, { Attention, AttentionItem } from '@/components/AnalyticsNav';
import a from '@/styles/analytics.module.css';
import AppShell, { useAccount } from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import Icon from '@/components/Icon';
import Modal from '@/components/Modal';
import { Card, Stat, StatusPill } from '@/components/PlanningKit';
import { SkeletonStats, SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { queryId } from '@/lib/api';
import { rpc } from '@/lib/db';
import {
  DRIVER_LABEL, Driver, DriverKind, GridRow, Headcount, KIND_LABEL, Overview, SCENARIO_LABEL, VersionDetail,
  driverLine, money, monthLabel, monthRangeLabel
} from '@/lib/planning';
import useSubmit from '@/lib/useSubmit';
import p from '@/styles/planning.module.css';
import { confirmDialog } from '@/components/ConfirmDialog';

export default function PlanPage() {
  return <AppShell><Plan /></AppShell>;
}

type DriverForm = Partial<Record<keyof Driver, any>> & { kind: DriverKind };

function Plan() {
  const router = useRouter();
  const id = queryId(router.query.id as string | undefined);
  const account = useAccount();
  const canEdit = account?.canEdit !== false;
  const manager = account?.role === 'owner' || account?.role === 'admin';
  const [detail, setDetail] = useState<VersionDetail | null>(null);
  const [meta, setMeta] = useState<Overview | null>(null);
  const [error, setError] = useState('');
  const [driver, setDriver] = useState<DriverForm | null>(null);
  const [hire, setHire] = useState<Partial<Headcount> | null>(null);
  const [copy, setCopy] = useState<{ name: string; scenario: string; revenue_pct: string; cost_pct: string } | null>(null);
  const [editing, setEditing] = useState<{ row: GridRow; month: string; value: string } | null>(null);
  const busy = useSubmit();

  const load = useCallback(async () => {
    if (!id) return;
    try {
      const [d, o] = await Promise.all([
        rpc<VersionDetail>('planning', 'version_detail', { p_version: id }),
        rpc<Overview>('planning', 'overview')
      ]);
      setDetail(d); setMeta(o); setError('');
    } catch (err: any) {
      setError(err.status === 404 || /not found/i.test(err.message) ? 'This plan isn’t here. It may have been deleted or belong to another company.' : err.message);
    }
  }, [id]);
  useEffect(() => { if (account?.tenantId) load(); }, [account?.tenantId, load]);

  const cancelled = useRef(false);
  const act = (label: string, task: () => Promise<unknown>, done?: string) => busy.run(async () => {
    try {
      await task();
      if (done) toast.success(done);
      await load();
      return true;
    } catch (err: any) {
      toast.error(label, { detail: err.message });
      return false;
    }
  });

  const v = detail?.version;
  const base = meta?.base || 'USD';
  const draft = v?.status === 'draft';
  const editable = draft && canEdit;

  const totals = useMemo(() => {
    const rows = detail?.rows || [];
    const months = detail?.months || [];
    const sum = (type: string) => months.map((m) => rows.filter((r) => r.type === type).reduce((s, r) => s + Number(r.cells[m]?.amount || 0), 0));
    const revenue = sum('revenue');
    const costs = sum('expense');
    return { revenue, costs, profit: revenue.map((r, i) => r - costs[i]) };
  }, [detail]);

  if (error) return <div className={`stack ${a.touch}`}><AnalyticsNav /><div className="card"><EmptyState icon="error" title="This plan didn’t open" line={error} action={{ label: 'Try again', onClick: () => { setError(''); load(); } }} secondary={{ label: 'All plans', href: '/dashboard/analytics/plans' }} /></div></div>;
  if (!detail || !v || !meta) return <div className={`stack ${a.touch}`} aria-busy="true" aria-label="Loading the plan"><AnalyticsNav /><SkeletonStats count={4} /><SkeletonTable rows={6} columns={6} /></div>;

  const sumAll = (a: number[]) => a.reduce((s, x) => s + x, 0);
  const people = detail.people || {};

  const saveDriver = (event: FormEvent) => {
    event.preventDefault();
    if (!driver) return;
    const { id: driverId, ...data } = driver;
    act('The driver wasn’t saved', () => rpc('planning', 'save_driver', { p_version: v.id, p_driver: driverId || null, p_data: data }), driverId ? 'Driver saved' : 'Driver added')
      .then((ok) => { if (ok) setDriver(null); });
  };

  const saveCell = (value: string) => {
    if (!editing) return;
    if (cancelled.current) { cancelled.current = false; setEditing(null); return; }
    const amount = value.trim() === '' ? null : Number(value.replace(/[^0-9.-]/g, ''));
    if (amount !== null && !Number.isFinite(amount)) { toast.error('Type a number, or leave it empty to use the driver'); return; }
    const { row, month } = editing;
    setEditing(null);
    act('That amount wasn’t saved', () => rpc('planning', 'set_line', {
      p_version: v.id, p_account: row.account_id, p_cost_center: row.cost_center_id, p_month: month, p_amount: amount
    }));
  };

  const cellKey = (event: KeyboardEvent<HTMLInputElement>) => {
    if (event.key === 'Enter') event.currentTarget.blur();
    if (event.key === 'Escape') { cancelled.current = true; event.currentTarget.blur(); }
  };

  const status = (to: string, done: string) => act('The plan didn’t move on', () => rpc('planning', 'set_version_status', { p_version: v.id, p_status: to }), done);

  const actions = (
    <div className={p.headActions}>
      {canEdit && v.status === 'draft' && <button onClick={() => status('submitted', 'Sent for approval')} disabled={busy.busy}>Send for approval</button>}
      {manager && (v.status === 'draft' || v.status === 'submitted') && <button className="primary" onClick={() => status('approved', 'Plan approved')} disabled={busy.busy}>Approve</button>}
      {manager && v.status === 'approved' && <button onClick={() => status('locked', 'Plan locked')} disabled={busy.busy}><Icon name="check" size={14} />Lock</button>}
      {((v.status === 'submitted' && canEdit) || (v.status === 'approved' && manager) || (v.status === 'locked' && account?.role === 'owner')) && (
        <button className="ghost" onClick={() => status('draft', 'Back to draft')} disabled={busy.busy}>{v.status === 'locked' ? 'Unlock' : 'Back to draft'}</button>
      )}
      {canEdit && <button className="ghost" onClick={() => setCopy({ name: `${v.name}: downside`, scenario: 'downside', revenue_pct: '-10', cost_pct: '0' })}>Make a scenario</button>}
    </div>
  );

  const groups: { label: string; type: 'revenue' | 'expense'; total: number[] }[] = [
    { label: 'Sales', type: 'revenue', total: totals.revenue },
    { label: 'Costs', type: 'expense', total: totals.costs }
  ];

  // What needs doing on this plan next
  const lossMonths = detail.months.filter((_, i) => totals.profit[i] < 0);
  const attention: AttentionItem[] = [];
  if (v.status === 'submitted' && manager) attention.push({ key: 'approve', flag: 'Awaiting approval', text: <>This plan was sent for approval. Check the drivers, then approve it or send it back.</> });
  if (draft && detail.drivers.length === 0) attention.push({ key: 'empty', flag: 'Empty', text: <>No drivers yet, so every month is zero.</> });
  if (lossMonths.length) attention.push({ key: 'loss', tone: 'danger', flag: 'Loss', text: <>{lossMonths.length === 1 ? '1 month plans' : `${lossMonths.length} months plan`} a loss: {lossMonths.slice(0, 4).map((m) => monthLabel(m)).join(', ')}{lossMonths.length > 4 ? '…' : ''}. Lowest {money(Math.min(...totals.profit), base)}.</> });
  if (v.status === 'draft' && detail.drivers.length > 0 && canEdit) attention.push({ key: 'draft', flag: 'Draft', text: <>Still a draft. Send it for approval when the numbers are right.</> });

  return (
    <div className={`stack ${a.touch}`}>
      <AnalyticsNav />
      <div className="page-head">
        <div>
          <p className="muted small" style={{ margin: 0 }}><Link href="/dashboard/analytics/plans">Plans</Link></p>
          <h1 style={{ display: 'flex', gap: 10, alignItems: 'center', flexWrap: 'wrap' }}>{v.name} <StatusPill status={v.status} /></h1>
          <div className={p.meta}>
            <span>{KIND_LABEL[v.kind]}{v.scenario ? `, ${SCENARIO_LABEL[v.scenario].toLowerCase()}` : ''}</span>
            <span>{monthRangeLabel(v.start_month, v.months)}</span>
            {v.approved_at && <span>Approved {new Date(v.approved_at).toLocaleDateString()}{v.approved_by && people[v.approved_by] ? ` by ${people[v.approved_by]}` : ''}</span>}
            {v.locked_at && <span>Locked {new Date(v.locked_at).toLocaleDateString()}</span>}
            <Link href={`/dashboard/analytics/variance?v=${v.id}`}>Actual against this plan</Link>
          </div>
        </div>
        {actions}
      </div>

      <p className={a.headline}>
        <span>Planned profit over {detail.months.length} months</span>
        <strong>{money(sumAll(totals.profit), base)}{sumAll(totals.profit) < 0 && <span className={a.word}>loss</span>}</strong>
      </p>
      <Attention items={attention} clear="Nothing to chase: no loss-making months and the plan is settled." />
      <p className="sr-only" role="status" aria-live="polite">{busy.busy ? 'Saving…' : ''}</p>
      {v.notes && <p className="notice" style={{ margin: 0 }}>{v.notes}</p>}
      {!draft && <p className="muted small" style={{ margin: 0 }}>This plan is {v.status === 'submitted' ? 'waiting for approval' : v.status}, so its numbers can’t change. {v.status !== 'locked' ? 'Send it back to draft to edit it.' : ''}</p>}

      <div className="stats">
        <Stat label="Sales" value={money(sumAll(totals.revenue), base)} />
        <Stat label="Costs" value={money(sumAll(totals.costs), base)} />
        <Stat label="Profit" value={money(sumAll(totals.profit), base)} tone={sumAll(totals.profit) < 0 ? 'bad' : undefined}
          note={`Lowest month ${money(Math.min(...totals.profit), base)}`} />
        <Stat label="People in the plan" value={String(detail.headcount_count)} note={detail.sees_pay ? 'From HR, plus planned hires' : 'Pay is visible to people who run payroll'} />
      </div>

      <label className="small" style={{ display: 'flex', gap: 8, alignItems: 'center' }}>
        <input type="checkbox" checked={v.cash_overlay} disabled={!canEdit || busy.busy}
          onChange={(e) => act('That wasn’t changed', () => rpc('planning', 'save_version', { p_version: v.id, p_data: { ...v, cash_overlay: e.target.checked } }),
            e.target.checked ? 'Offered to the cash forecast' : 'Taken off the cash forecast')} />
        Show this plan in the Finance 13-week cash forecast
      </label>

      <Card title="Drivers" aside={editable ? <button className="small" onClick={() => setDriver({ kind: 'volume_price', volume_growth: 0, price_growth: 0, amount_growth: 0, on_cost: 0 })}><Icon name="plus" size={14} />Add driver</button> : undefined}>
        {detail.drivers.length === 0 ? (
          <EmptyState compact icon="analytics" title="No drivers yet"
            line="Drivers fill the plan: orders times price, a monthly amount, a share of sales, or pay from HR."
            action={editable ? { label: 'Start from my last three months', onClick: () => act('The plan wasn’t filled', () => rpc('planning', 'seed_from_actuals', { p_version: v.id }), 'Drivers added from your actuals') } : undefined}
            secondary={editable ? { label: 'Add a driver', onClick: () => setDriver({ kind: 'fixed', amount_growth: 0 }) } : undefined} />
        ) : (
          <ul className={p.drivers}>
            {detail.drivers.map((d) => (
              <li key={d.id}>
                <div>
                  <strong>{d.name}</strong>
                  <p className="muted small">{DRIVER_LABEL[d.kind]}: {driverLine(d, base)}. Goes to {d.account}{d.cost_center ? `, ${d.cost_center}` : ''}.</p>
                </div>
                <div className={p.driverTotal}>
                  {money(d.total || 0, base)}
                  {editable && (
                    <div className="row-actions" style={{ marginTop: 4 }}>
                      <button className="small ghost" onClick={() => setDriver({ ...d })}>Edit</button>
                      <button className="small ghost" disabled={busy.busy} onClick={async () => { if ((await confirmDialog(`Remove the driver “${d.name}”? Its amounts leave the plan.`))) act('The driver wasn’t removed', () => rpc('planning', 'delete_driver', { p_version: v.id, p_driver: d.id }), 'Driver removed'); }}>Remove</button>
                    </div>
                  )}
                </div>
              </li>
            ))}
          </ul>
        )}
      </Card>

      <Card title="Month by month" aside={editable ? 'Click or press Enter on an amount to type your own; leave it empty to go back to the driver. Esc cancels.' : undefined}>
        {detail.rows.length === 0 ? <p className="muted" style={{ margin: 0 }}>Add a driver and the months fill in here.</p> : (
          <div className={p.gridWrap}>
            <table className={p.gridTable}>
              <thead>
                <tr><th>Account</th>{detail.months.map((m) => <th key={m}>{monthLabel(m)}</th>)}<th>Total</th></tr>
              </thead>
              <tbody>
                {groups.map((g) => (
                  <GroupRows key={g.type} label={g.label} rows={detail.rows.filter((r) => r.type === g.type)} total={g.total}
                    months={detail.months} base={base} editable={editable} editing={editing} setEditing={setEditing}
                    saveCell={saveCell} cellKey={cellKey} />
                ))}
                <tr className="total">
                  <td>Profit</td>
                  {totals.profit.map((x, i) => <td key={i} className={x < 0 ? p.bad : ''}>{money(x, base)}</td>)}
                  <td className={sumAll(totals.profit) < 0 ? p.bad : ''}>{money(sumAll(totals.profit), base)}</td>
                </tr>
              </tbody>
            </table>
          </div>
        )}
        <div className={p.legend}>
          <span><i />From a driver</span>
          <span><i className={p.swatchManual} />Typed in</span>
          {v.kind === 'forecast' && <span><i className={p.swatchActual} />Actual (month closed)</span>}
        </div>
      </Card>

      <Card title="Headcount plan" aside={detail.sees_pay && editable ? (
        <span className="row-actions">
          <button className="small" onClick={() => act('HR wasn’t read', () => rpc('planning', 'headcount_from_hr', { p_version: v.id }), 'Refreshed from HR')}>Refresh from HR</button>
          <button className="small" onClick={() => setHire({ kind: 'hire', start_month: v.start_month, annual_cost: 0 })}><Icon name="plus" size={14} />Planned hire</button>
        </span>
      ) : undefined}>
        {!detail.sees_pay ? (
          <p className="muted" style={{ margin: 0 }}>{detail.headcount_count} people are in this plan. Pay is private, so only owners, admins and people who run payroll see who costs what.</p>
        ) : !detail.headcount?.length ? (
          <p className="muted" style={{ margin: 0 }}>Nobody yet. Refresh from HR to bring in everyone with pay set up, then add planned hires.</p>
        ) : (
          <div className="table-wrap">
            <table>
              <thead><tr><th>Role or person</th><th>Department</th><th>From</th><th>Until</th><th className="num">Cost a year</th>{editable && <th />}</tr></thead>
              <tbody>
                {detail.headcount.map((h) => (
                  <tr key={h.id}>
                    <td>{h.title} {h.kind !== 'current' && <span className={`badge ${h.kind === 'hire' ? 'new' : 'pending'}`}>{h.kind === 'hire' ? 'Planned hire' : 'Leaving'}</span>}</td>
                    <td>{h.department || '-'}</td>
                    <td>{monthLabel(h.start_month)}</td>
                    <td>{h.end_month ? monthLabel(h.end_month) : '-'}</td>
                    <td className="num">{money(h.annual_cost, base)}</td>
                    {editable && (
                      <td className="row-actions">
                        {!h.employee_id && <button className="small ghost" onClick={() => setHire({ ...h })}>Edit</button>}
                        <button className="small ghost" disabled={busy.busy} onClick={async () => { if ((await confirmDialog(`Remove “${h.title}” from the headcount plan?`))) act('Not removed', () => rpc('planning', 'delete_headcount', { p_version: v.id, p_row: h.id }), 'Removed'); }}>Remove</button>
                      </td>
                    )}
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
        )}
        <p className={p.source}>People come from HR with what they cost a year today (hourly pay times hours a week times 52). A headcount driver turns this into monthly pay.</p>
      </Card>

      {canEdit && (draft || v.status === 'submitted') && (
        <p className="small" style={{ margin: 0 }}>
          <button className="link danger" onClick={async () => {
            if (!(await confirmDialog(`Delete “${v.name}”? Its drivers, months and comments go too.`))) return;
            busy.run(async () => {
              try { await rpc('planning', 'delete_version', { p_version: v.id }); toast.success('Plan deleted'); router.push('/dashboard/analytics/plans'); }
              catch (err: any) { toast.error('Not deleted', { detail: err.message }); }
            });
          }}>Delete this plan</button>
        </p>
      )}

      {driver && (
        <Modal title={driver.id ? 'Edit driver' : 'Add a driver'} onClose={() => setDriver(null)}>
          <form onSubmit={saveDriver} className="stack">
            <label>What it is<input required maxLength={80} value={driver.name || ''} onChange={(e) => setDriver({ ...driver, name: e.target.value })} placeholder="Online orders" /></label>
            <div className="form-grid">
              <label>Kind
                <select value={driver.kind} onChange={(e) => setDriver({ ...driver, kind: e.target.value as DriverKind })}>
                  {(Object.keys(DRIVER_LABEL) as DriverKind[]).map((k) => <option key={k} value={k}>{DRIVER_LABEL[k]}</option>)}
                </select>
              </label>
              <label>Account
                <select required value={driver.account_id || ''} onChange={(e) => setDriver({ ...driver, account_id: e.target.value })}>
                  <option value="">Choose</option>
                  {meta.accounts.filter((a) => (driver.kind === 'percent_of_revenue' || driver.kind === 'headcount' ? a.type === 'expense' : true))
                    .map((a) => <option key={a.id} value={a.id}>{a.code} {a.name}</option>)}
                </select>
              </label>
              <label>Cost centre
                <select value={driver.cost_center_id || ''} onChange={(e) => setDriver({ ...driver, cost_center_id: e.target.value || null })}>
                  <option value="">None</option>
                  {meta.cost_centers.map((c) => <option key={c.id} value={c.id}>{c.name}</option>)}
                </select>
              </label>
            </div>
            {driver.kind === 'volume_price' && (
              <div className="form-grid">
                <label>How many a month<input required inputMode="decimal" value={driver.volume ?? ''} onChange={(e) => setDriver({ ...driver, volume: e.target.value })} /></label>
                <label>Growth a month, %<input inputMode="decimal" value={driver.volume_growth ?? 0} onChange={(e) => setDriver({ ...driver, volume_growth: e.target.value })} /></label>
                <label>Price each<input required inputMode="decimal" value={driver.price ?? ''} onChange={(e) => setDriver({ ...driver, price: e.target.value })} /></label>
                <label>Price change a month, %<input inputMode="decimal" value={driver.price_growth ?? 0} onChange={(e) => setDriver({ ...driver, price_growth: e.target.value })} /></label>
              </div>
            )}
            {driver.kind === 'fixed' && (
              <div className="form-grid">
                <label>Amount a month<input required inputMode="decimal" value={driver.amount ?? ''} onChange={(e) => setDriver({ ...driver, amount: e.target.value })} /></label>
                <label>Change a month, %<input inputMode="decimal" value={driver.amount_growth ?? 0} onChange={(e) => setDriver({ ...driver, amount_growth: e.target.value })} /></label>
              </div>
            )}
            {driver.kind === 'percent_of_revenue' && (
              <label>Percent of planned sales<input required inputMode="decimal" value={driver.percent ?? ''} onChange={(e) => setDriver({ ...driver, percent: e.target.value })} /></label>
            )}
            {driver.kind === 'headcount' && (
              <>
                <label>Employer costs on top of pay, %<input inputMode="decimal" value={driver.on_cost ?? 0} onChange={(e) => setDriver({ ...driver, on_cost: e.target.value })} /></label>
                <p className="muted small" style={{ margin: 0 }}>Uses the headcount plan below. With a cost centre, only people in that cost centre count.</p>
              </>
            )}
            <div className="form-actions">
              <button type="button" onClick={() => setDriver(null)}>Cancel</button>
              <button className="primary" disabled={busy.busy}>Save driver</button>
            </div>
          </form>
        </Modal>
      )}

      {hire && (
        <Modal title={hire.id ? 'Edit role' : 'Planned hire'} onClose={() => setHire(null)}>
          <form className="stack" onSubmit={(e) => {
            e.preventDefault();
            act('Not saved', () => rpc('planning', 'save_headcount', { p_version: v.id, p_row: hire.id || null, p_data: { ...hire, cost_center_id: hire.cost_center_id || null } }), 'Saved')
              .then((ok) => { if (ok) setHire(null); });
          }}>
            <label>Role<input required maxLength={120} value={hire.title || ''} onChange={(e) => setHire({ ...hire, title: e.target.value })} placeholder="Warehouse assistant" /></label>
            <div className="form-grid">
              <label>Department<input maxLength={80} value={hire.department || ''} onChange={(e) => setHire({ ...hire, department: e.target.value })} /></label>
              <label>Cost a year<input required inputMode="decimal" value={hire.annual_cost ?? ''} onChange={(e) => setHire({ ...hire, annual_cost: e.target.value as any })} /></label>
              <label>Starts<input type="month" required value={(hire.start_month || '').slice(0, 7)} onChange={(e) => setHire({ ...hire, start_month: `${e.target.value}-01` })} /></label>
              <label>Ends (optional)<input type="month" value={(hire.end_month || '').slice(0, 7)} onChange={(e) => setHire({ ...hire, end_month: e.target.value ? `${e.target.value}-01` : null })} /></label>
              <label>Cost centre
                <select value={hire.cost_center_id || ''} onChange={(e) => setHire({ ...hire, cost_center_id: e.target.value || null })}>
                  <option value="">None</option>
                  {meta.cost_centers.map((c) => <option key={c.id} value={c.id}>{c.name}</option>)}
                </select>
              </label>
            </div>
            <div className="form-actions"><button type="button" onClick={() => setHire(null)}>Cancel</button><button className="primary" disabled={busy.busy}>Save</button></div>
          </form>
        </Modal>
      )}

      {copy && (
        <Modal title="Make a scenario from this plan" onClose={() => setCopy(null)}>
          <form className="stack" onSubmit={(e) => {
            e.preventDefault();
            busy.run(async () => {
              try {
                const newId = await rpc<string>('planning', 'copy_version', { p_version: v.id, p_data: { ...copy, kind: 'scenario' } });
                toast.success('Scenario made', { detail: 'Compare it with the original on the Plans page.' });
                router.push(`/dashboard/analytics/plans/${newId}`);
              } catch (err: any) { toast.error('Not made', { detail: err.message }); }
            });
          }}>
            <label>Name<input required maxLength={80} value={copy.name} onChange={(e) => setCopy({ ...copy, name: e.target.value })} /></label>
            <div className="form-grid">
              <label>Scenario
                <select value={copy.scenario} onChange={(e) => setCopy({ ...copy, scenario: e.target.value })}>
                  <option value="base">Base</option><option value="upside">Upside</option><option value="downside">Downside</option>
                </select>
              </label>
              <label>Change sales by, %<input inputMode="decimal" value={copy.revenue_pct} onChange={(e) => setCopy({ ...copy, revenue_pct: e.target.value })} /></label>
              <label>Change costs by, %<input inputMode="decimal" value={copy.cost_pct} onChange={(e) => setCopy({ ...copy, cost_pct: e.target.value })} /></label>
            </div>
            <p className="muted small" style={{ margin: 0 }}>Sales drivers and typed amounts move by the sales change; fixed costs and pay by the cost change. Percent-of-sales costs follow sales on their own.</p>
            <div className="form-actions"><button type="button" onClick={() => setCopy(null)}>Cancel</button><button className="primary" disabled={busy.busy}>Make scenario</button></div>
          </form>
        </Modal>
      )}
    </div>
  );
}

function GroupRows({ label, rows, total, months, base, editable, editing, setEditing, saveCell, cellKey }: {
  label: string; rows: GridRow[]; total: number[]; months: string[]; base: string; editable: boolean;
  editing: { row: GridRow; month: string; value: string } | null;
  setEditing: (e: { row: GridRow; month: string; value: string } | null) => void;
  saveCell: (value: string) => void;
  cellKey: (event: KeyboardEvent<HTMLInputElement>) => void;
}) {
  return (
    <>
      <tr className="section"><td colSpan={months.length + 2}>{label}</td></tr>
      {rows.map((r) => (
        <tr key={`${r.account_id}-${r.cost_center_id}`}>
          <td>{r.code} {r.name}{r.cost_center && <span className="muted small"> · {r.cost_center}</span>}</td>
          {months.map((m) => {
            const c = r.cells[m];
            const isEditing = editing && editing.row === r && editing.month === m;
            const actual = c?.source === 'actual';
            if (isEditing) {
              return (
                <td key={m}>
                  <input className={p.cellInput} autoFocus defaultValue={c?.source === 'manual' ? String(c.amount) : ''}
                    placeholder={c ? String(Math.round(c.amount)) : '0'} aria-label={`Amount for ${r.name} in ${monthLabel(m)}`}
                    onKeyDown={cellKey} onBlur={(e) => saveCell(e.currentTarget.value)} />
                </td>
              );
            }
            const cls = `${p.cell} ${editable && !actual ? p.cellEdit : ''} ${c?.source === 'manual' ? p.cellManual : ''} ${actual ? p.cellActual : ''}`;
            return (
              <td key={m} className={cls} title={actual ? 'Actual from the ledger' : c?.source === 'manual' ? 'Typed in' : 'From a driver'}>
                {editable && !actual ? (
                  <button type="button" className={a.cellButton} onClick={() => setEditing({ row: r, month: m, value: '' })}
                    aria-label={`${r.name}, ${monthLabel(m)}: ${c ? money(c.amount, base) : 'empty'}${c?.source === 'manual' ? ', typed in' : ', from a driver'}. Change`}>
                    {c ? money(c.amount, base) : '-'}
                  </button>
                ) : (c ? money(c.amount, base) : '-')}
                {actual && <span className="sr-only"> (actual)</span>}
              </td>
            );
          })}
          <td>{money(r.total, base)}</td>
        </tr>
      ))}
      <tr className="total">
        <td>Total {label.toLowerCase()}</td>
        {total.map((x, i) => <td key={i}>{money(x, base)}</td>)}
        <td>{money(total.reduce((s, x) => s + x, 0), base)}</td>
      </tr>
    </>
  );
}
