import Link from 'next/link';
import { useRouter } from 'next/router';
import { useEffect, useState } from 'react';
import AppShell, { useAccount } from '@/components/AppShell';
import ErrorNotice from '@/components/ErrorNotice';
import EmptyState from '@/components/EmptyState';
import Icon from '@/components/Icon';
import ManufacturingNav from '@/components/ManufacturingNav';
import { Attention, CHECK_STATUS, ORDER_STATUS, STEP_STATUS, Progress, Status, StockMeter, minutes, qty, ref, useLookups } from '@/components/MfgKit';
import { OrderForm, ProduceForm } from '@/components/MfgOrderForms';
import { SkeletonStats, SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { formatDate, money, queryId, today } from '@/lib/api';
import { rows, rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import s from '@/styles/manufacturing.module.css';
import { confirmDialog } from '@/components/ConfirmDialog';

export default function ManufacturingOrder() {
  return <AppShell><OrderApp /></AppShell>;
}

const FLOW = ['draft', 'confirmed', 'in_progress', 'done'];
const ACTION_WORDS: Record<string, [string, string]> = {
  confirm: ['Order confirmed', 'Its parts are now set aside'],
  start: ['Order started', 'Work can begin on the floor'],
  draft: ['Back to draft', 'You can change it again'],
  cancel: ['Order cancelled', 'Its parts are free for other orders']
};

function OrderApp() {
  const router = useRouter();
  const orderId = queryId(router.query.id);
  const canEdit = useAccount()?.canEdit;
  const lookups = useLookups();
  const [order, setOrder] = useState<any>(null);
  const [missing, setMissing] = useState(false);
  const [parts, setParts] = useState<any>(null);
  const [steps, setSteps] = useState<any[]>([]);
  const [logs, setLogs] = useState<any[]>([]);
  const [runs, setRuns] = useState<any[]>([]);
  const [checks, setChecks] = useState<any[]>([]);
  const [points, setPoints] = useState<any[]>([]);
  const [boms, setBoms] = useState<any[]>([]);
  const [error, setError] = useState('');
  const [editing, setEditing] = useState(false);
  const [producing, setProducing] = useState<'' | 'record' | 'finish'>('');
  const [, setTick] = useState(0);
  const { busy, run } = useSubmit();

  const load = async () => {
    if (!orderId) return;
    try {
      const [found] = await rows('mfg', 'orders', (q) => q.eq('id', orderId));
      if (!found) {
        setMissing(true);
        return;
      }
      const [availability, workOrders, productions, qc, qcPoints, billOfMaterials] = await Promise.all([
        rpc('mfg', 'order_availability', { p_order: orderId }).catch(() => null),
        rows('mfg', 'work_orders', (q) => q.eq('order_id', orderId).order('position')),
        rows('mfg', 'productions', (q) => q.eq('order_id', orderId).order('created_at', { ascending: false })),
        rows('mfg', 'qc_checks', (q) => q.eq('order_id', orderId).order('created_at', { ascending: false })),
        rows('mfg', 'qc_points'),
        rows('mfg', 'boms')
      ]);
      setOrder(found);
      setParts(availability);
      setSteps(workOrders);
      setRuns(productions);
      setChecks(qc);
      setPoints(qcPoints);
      setBoms(billOfMaterials);
      setLogs(workOrders.length ? await rows('mfg', 'work_logs', (q) => q.in('work_order_id', workOrders.map((w) => w.id))) : []);
      setError('');
    } catch (err: any) {
      setError(err.message);
    }
  };

  useEffect(() => {
    load();
  }, [orderId]);

  // A running step's clock moves every second
  const anyRunning = logs.some((log) => !log.ended_at);
  useEffect(() => {
    if (!anyRunning) return;
    const timer = setInterval(() => setTick((n) => n + 1), 1000);
    return () => clearInterval(timer);
  }, [anyRunning]);

  if (missing) {
    return (
      <div className="stack">
        <ManufacturingNav />
        <div className="card"><EmptyState icon="search" title="Order not found" line="It may have been removed, or it belongs to another company." action={{ label: 'All orders', href: '/dashboard/manufacturing' }} /></div>
      </div>
    );
  }
  if (!order) {
    return (
      <div className={`stack ${s.page}`} aria-busy={!error || undefined}>
        <ManufacturingNav />
        {error ? <ErrorNotice message={error} onRetry={() => load()} /> : <><SkeletonStats count={4} /><SkeletonTable rows={3} columns={4} /></>}
      </div>
    );
  }

  const name = lookups.itemName(order.item_id);
  const unit = lookups.item(order.item_id)?.unit || '';
  const label = ref('MO', order.number);
  const bom = boms.find((b) => b.id === order.bom_id);
  const isOpen = ['draft', 'confirmed', 'in_progress'].includes(order.status);
  const isLate = isOpen && order.due_date && order.due_date < today();
  const canWork = canEdit && ['confirmed', 'in_progress'].includes(order.status);
  const left = Number(order.quantity) - Number(order.produced) - Number(order.scrapped);
  const now = Date.now();
  const loggedMinutes = (stepId: string) => logs.filter((log) => log.work_order_id === stepId)
    .reduce((sum, log) => sum + ((log.ended_at ? Date.parse(log.ended_at) : now) - Date.parse(log.started_at)) / 60000, 0);
  const pointName = (id: string) => points.find((p) => p.id === id)?.name || 'Quality check';
  const cost = Number(order.material_cost || 0) + Number(order.labour_cost || 0);
  const plannedTotal = steps.reduce((sum, step) => sum + Number(step.planned_minutes || 0), 0);

  const act = (action: string) => run(async () => {
    if (action === 'cancel' && !(await confirmDialog(`Cancel ${label}? Its parts go back to being free for other orders.`))) return;
    try {
      await rpc('mfg', 'order_action', { p_order: order.id, p_action: action });
      toast.success(ACTION_WORDS[action][0], { detail: `${label} · ${ACTION_WORDS[action][1]}` });
      await load();
    } catch (err: any) {
      toast.error(err.message);
    }
  });

  const timer = (step: any, action: string) => run(async () => {
    try {
      const result = await rpc<any>('mfg', 'work_timer', { p_work_order: step.id, p_action: action });
      toast.success(action === 'start' ? `${step.name} started` : action === 'pause' ? `${step.name} paused` : `${step.name} finished`,
        { detail: `${minutes(result.minutes)} logged so far` });
      await load();
    } catch (err: any) {
      toast.error(err.message);
    }
  });

  const step = FLOW.indexOf(order.status);

  return (
    <div className={`stack ${s.page}`}>
      <ManufacturingNav />

      <header className={s.hero}>
        <div className={s.heroTop}>
          <div style={{ minWidth: 0 }}>
            <div className={s.crumbs}>
              <Link href="/dashboard/manufacturing">Orders</Link><span aria-hidden="true">/</span><span>{label}</span>
            </div>
            <h1 className={s.heroTitle}>{qty(order.quantity)} × {name}</h1>
            <div className={s.facts}>
              <span><Status map={ORDER_STATUS} value={order.status} /></span>
              {order.due_date && <span className={isLate ? s.late : ''}><Icon name="clock" size={14} /> Due <strong className={isLate ? s.late : ''}>{formatDate(order.due_date)}</strong>{isLate ? ' · late' : ''}</span>}
              {order.origin && <span>For <strong>{order.origin}</strong></span>}
              {bom && <span>Bill of materials <Link href={`/dashboard/manufacturing/boms?bom=${bom.id}`}>v{bom.version}</Link></span>}
              {order.location_id && <span>At <strong>{lookups.locations.find((l) => l.id === order.location_id)?.name || 'a place'}</strong></span>}
            </div>
          </div>
          {canEdit && (
            <div className={s.heroActions}>
              {order.status === 'draft' && <button type="button" onClick={() => setEditing(true)}>Edit</button>}
              {order.status === 'confirmed' && <button type="button" disabled={busy} aria-busy={busy || undefined} onClick={() => act('draft')}>Back to draft</button>}
              {isOpen && order.produced === 0 && order.scrapped === 0 && <button type="button" className="danger" disabled={busy} aria-busy={busy || undefined} onClick={() => act('cancel')}>Cancel order</button>}
              {order.status === 'draft' && <button type="button" disabled={busy} aria-busy={busy || undefined} onClick={() => act('start')}>Start now</button>}
              {order.status === 'draft' && <button type="button" className="primary" disabled={busy} aria-busy={busy || undefined} onClick={() => act('confirm')}>Confirm</button>}
              {order.status === 'confirmed' && <button type="button" disabled={busy} aria-busy={busy || undefined} onClick={() => act('start')}>Start</button>}
              {canWork && left > 0 && <button type="button" onClick={() => setProducing('record')}>Record made</button>}
              {canWork && <button type="button" className="primary" onClick={() => setProducing('finish')}>Finish order</button>}
            </div>
          )}
        </div>
        {order.status !== 'cancelled' && (
          <ol className={s.steps} aria-label="Order progress">
            {FLOW.map((key, n) => (
              <li key={key} className={n < step ? s.past : n === step ? s.now : ''} aria-current={n === step ? 'step' : undefined}>
                {n < step && <Icon name="check" size={12} />}{ORDER_STATUS[key][0]}
              </li>
            ))}
          </ol>
        )}
        {order.note && <p className="muted" style={{ margin: 0 }}>{order.note}</p>}
      </header>

      <ErrorNotice message={error} onRetry={() => load()} />

      {isOpen && (
        <Attention tone={isLate || (parts && !parts.ready) ? 'danger' : 'warn'}
          calm={parts?.ready ? 'On track: parts are in stock and nothing is overdue.' : undefined}
          items={[
            ...(isLate ? [{ key: 'late', tag: 'Late', text: <>Was due {formatDate(order.due_date)}. {left > 0 ? `${qty(left)} ${unit} still to make.` : ''}</> }] : []),
            ...(parts && !parts.ready ? (parts.lines || []).filter((line: any) => line.missing > 0).map((line: any) => ({
              key: `part-${line.item_id}`, tag: 'Short', text: <>{line.name}: {qty(line.missing)} {line.unit} missing</>,
              href: '/dashboard/inventory', action: 'Check stock'
            })) : []),
            ...steps.filter((item) => item.status !== 'done' && Number(item.planned_minutes) > 0 && loggedMinutes(item.id) > Number(item.planned_minutes)).map((item) => ({
              key: `over-${item.id}`, tag: 'Over time', text: <>{item.name}: {minutes(loggedMinutes(item.id))} logged against {minutes(item.planned_minutes)} planned</>
            })),
            ...checks.filter((row) => row.status === 'fail' || row.status === 'todo').map((row) => ({
              key: `qc-${row.id}`, tag: row.status === 'fail' ? 'Failed check' : 'Check to do', text: pointName(row.point_id),
              href: '/dashboard/manufacturing/quality', action: 'Open quality'
            }))
          ]} />
      )}

      <div className={s.tiles}>
        <div className={s.tile}>
          <span className={s.tileLabel}><Icon name="inventory" size={15} /> Made</span>
          <span className={s.tileValue}>{qty(order.produced)} <span className="muted" style={{ fontSize: 'var(--text-md)' }}>of {qty(order.quantity)} {unit}</span></span>
          <Progress done={order.produced} total={order.quantity} label="Made so far" />
        </div>
        <div className={`${s.tile} ${parts && !parts.ready && order.status !== 'done' ? s.tileBad : parts?.ready ? s.tileGood : ''}`}>
          <span className={s.tileLabel}><Icon name="item" size={15} /> Parts</span>
          <span className={s.tileValue}>{!parts ? '—' : parts.ready ? 'Ready' : `${parts.missing} short`}</span>
          <span className={s.tileNote}>{parts?.lines?.length || 0} components</span>
        </div>
        <div className={s.tile}>
          <span className={s.tileLabel}><Icon name="clock" size={15} /> Planned time</span>
          <span className={s.tileValue}>{minutes(plannedTotal)}</span>
          <span className={s.tileNote}>{steps.length} {steps.length === 1 ? 'step' : 'steps'}</span>
        </div>
        <div className={s.tile}>
          <span className={s.tileLabel}><Icon name="money" size={15} /> Cost so far</span>
          <span className={s.tileValue}>{money(cost)}</span>
          <span className={s.tileNote}>{order.produced > 0 ? `${money(Number(order.made_value) / Number(order.produced))} each` : 'Counted as things are made'}</span>
        </div>
      </div>

      <div className={s.two}>
        <div className="stack">
          <section className="card">
            <div className={s.sectionHead}>
              <div>
                <h2>Components</h2>
                <p className="muted">What this order needs, against stock not already promised to an earlier order.</p>
              </div>
            </div>
            {parts && order.status !== 'done' && order.status !== 'cancelled' && (
              <div className={`${s.banner} ${parts.ready ? s.bannerOk : s.bannerShort}`} role="status" style={{ marginBottom: 12 }}>
                <Icon name={parts.ready ? 'check' : 'warn'} size={16} />
                {parts.ready ? 'Everything needed is in stock.' : `${parts.missing} ${parts.missing === 1 ? 'component is' : 'components are'} short. Buy more or make a smaller batch.`}
              </div>
            )}
            {!parts?.lines?.length ? <p className="muted">No components.</p> : (
              <div className="table-wrap">
                <table>
                  <thead><tr><th>Component</th><th>Stock</th><th className="num">Short</th><th className={`num ${s.hideSm}`}>Used</th></tr></thead>
                  <tbody>
                    {parts.lines.map((line: any) => (
                      <tr key={line.item_id}>
                        <td className="wrap">
                          <div className={s.name}>
                            <strong>{line.name}</strong>
                            <span className={s.ref}>{line.sku} · {qty(line.per_unit)} {line.unit} each{line.on_order ? ` · ${qty(line.on_order)} on order` : ''}{line.reserved ? ` · ${qty(line.reserved)} promised to earlier orders` : ''}</span>
                          </div>
                        </td>
                        <td><StockMeter needed={line.needed} available={line.available} unit={line.unit} /></td>
                        <td className="num">{line.missing > 0 ? <span className={s.bad}>{qty(line.missing)}</span> : <span className={s.good}><Icon name="check" size={14} label="Enough" /></span>}</td>
                        <td className={`num ${s.hideSm}`}>{qty(line.consumed)} / {qty(line.required)}</td>
                      </tr>
                    ))}
                  </tbody>
                </table>
              </div>
            )}
          </section>

          <section className="card">
            <div className={s.sectionHead}>
              <div>
                <h2>Work steps</h2>
                <p className="muted">{canWork ? 'Start the clock when work begins. Time logged here is what the order is charged.' : order.status === 'draft' ? 'Confirm the order to start the clock on a step.' : 'Time logged on each step.'}</p>
              </div>
            </div>
            {steps.length === 0 ? <p className="muted">This product has no steps, so only the parts are counted.</p> : (
              <div className="table-wrap">
                <table>
                  <thead><tr><th>Step</th><th className={s.hideSm}>Status</th><th>Time</th><th><span className="sr-only">Actions</span></th></tr></thead>
                  <tbody>
                    {steps.map((item) => {
                      const logged = loggedMinutes(item.id);
                      const running = item.status === 'running';
                      const over = Number(item.planned_minutes) > 0 && logged > Number(item.planned_minutes);
                      return (
                        <tr key={item.id}>
                          <td className="wrap">
                            <div className={s.name}>
                              <strong>{item.name}</strong>
                              <span className={s.ref}>{lookups.centreName(item.work_centre_id)}</span>
                            </div>
                          </td>
                          <td className={s.hideSm}>{running ? <span className={s.live}>Running</span> : <Status map={STEP_STATUS} value={item.status} />}</td>
                          <td>
                            <span className={over ? s.late : ''}>{minutes(logged)}{over ? ' · over plan' : ''}</span>
                            <span className="muted"> / {minutes(item.planned_minutes)}</span>
                          </td>
                          <td>
                            {canWork && item.status !== 'done' && (
                              <div className="row-actions">
                                {running
                                  ? <button type="button" disabled={busy} aria-busy={busy || undefined} aria-label={`Pause ${item.name}`} onClick={() => timer(item, 'pause')}>Pause</button>
                                  : <button type="button" disabled={busy} aria-busy={busy || undefined} aria-label={`${item.status === 'paused' ? 'Resume' : 'Start'} ${item.name}`} onClick={() => timer(item, 'start')}>{item.status === 'paused' ? 'Resume' : 'Start'}</button>}
                                <button type="button" disabled={busy} aria-busy={busy || undefined} aria-label={`Mark ${item.name} done`} onClick={() => timer(item, 'finish')}>Done</button>
                              </div>
                            )}
                          </td>
                        </tr>
                      );
                    })}
                  </tbody>
                </table>
              </div>
            )}
          </section>
        </div>

        <div className="stack">
          <section className="card">
            <div className={s.sectionHead}><h2>Cost</h2></div>
            <div className={s.costs}>
              <div className={s.costRow}><span>Parts</span><span>{money(order.material_cost)}</span></div>
              <div className={s.costRow}><span>Labour</span><span>{money(order.labour_cost)}</span></div>
              {Number(order.scrap_cost) > 0 && <div className={s.costRow}><span className={s.bad}>Lost to scrap</span><span className={s.bad}>{money(order.scrap_cost)}</span></div>}
              <div className={`${s.costRow} ${s.total}`}><span>Value made</span><span>{money(order.made_value)}</span></div>
            </div>
          </section>

          <section className="card">
            <div className={s.sectionHead}><h2>Production</h2></div>
            {runs.length === 0 ? <p className="muted">Nothing recorded yet.{canWork ? ' Use “Record made” as batches come off the line.' : ''}</p> : (
              <div className={s.costs}>
                {runs.map((row) => (
                  <div key={row.id} className={s.costRow}>
                    <span>{formatDate(row.created_at)} · {qty(row.quantity)} made{row.scrapped ? `, ${qty(row.scrapped)} scrapped` : ''}</span>
                    <span>{money(row.made_value)}</span>
                  </div>
                ))}
              </div>
            )}
          </section>

          <section className="card">
            <div className={s.sectionHead}>
              <h2>Quality</h2>
              <Link href="/dashboard/manufacturing/quality" className="button small ghost">Open quality</Link>
            </div>
            {checks.length === 0 ? <p className="muted">No checks on this order. Checks are added when something is made, if a control point covers this product.</p> : (
              <div className={s.costs}>
                {checks.map((row) => (
                  <div key={row.id} className={s.costRow}>
                    <span>{pointName(row.point_id)}{row.measured != null ? ` · ${qty(row.measured)}` : ''}</span>
                    <Status map={CHECK_STATUS} value={row.status} />
                  </div>
                ))}
              </div>
            )}
          </section>
        </div>
      </div>

      {editing && <OrderForm lookups={lookups} boms={boms} order={order} onClose={() => setEditing(false)} onSaved={load} />}
      {producing && <ProduceForm order={order} itemName={name} finish={producing === 'finish'} onClose={() => setProducing('')} onSaved={load} />}
    </div>
  );
}
