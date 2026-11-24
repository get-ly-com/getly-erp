import { FormEvent, useEffect, useState } from 'react';
import AppShell, { useAccount } from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import Icon from '@/components/Icon';
import ManufacturingNav from '@/components/ManufacturingNav';
import { STEP_STATUS, Status, minutes, qty } from '@/components/MfgKit';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { formatDate, money } from '@/lib/api';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import s from '@/styles/manufacturing.module.css';

export default function OperatorTerminal() {
  return <AppShell><TerminalApp /></AppShell>;
}

// Big buttons for gloved hands: pick a work order, start/pause/finish a step, report good and scrap.
// Clocked time is charged to the order's labour cost at the work centre rate when output is reported.
const big = { minHeight: 64, fontSize: 20, fontWeight: 700, flex: '1 1 180px', justifyContent: 'center' } as const;

function TerminalApp() {
  const canEdit = !!useAccount()?.canEdit;
  const [data, setData] = useState<any>(null);
  const [error, setError] = useState('');
  const [centre, setCentre] = useState('');
  const [orderId, setOrderId] = useState<string | null>(null);
  const [good, setGood] = useState('');
  const [scrap, setScrap] = useState('');
  const [tick, setTick] = useState(0);
  const { busy, run } = useSubmit();

  const load = async (wc = centre) => {
    try {
      setData(await rpc('mfg', 'terminal_queue', { p_work_centre: wc || null }));
      setError('');
    } catch (err: any) { setError(err.message); }
  };
  useEffect(() => { load(centre); }, [centre]);
  // Keep running clocks moving and pick up changes from other terminals
  useEffect(() => { const t = setInterval(() => setTick((n) => n + 1), 30000); return () => clearInterval(t); }, []);
  useEffect(() => { if (tick) load(); }, [tick]);

  const orders: any[] = data?.orders || [];
  const order = orders.find((o) => o.id === orderId);

  const timer = (step: any, action: 'start' | 'pause' | 'finish') => run(async () => {
    try {
      await rpc('mfg', 'work_timer', { p_work_order: step.id, p_action: action });
      toast.success(action === 'start' ? `Started ${step.name}` : action === 'pause' ? `Paused ${step.name}` : `Finished ${step.name}`);
      await load();
    } catch (err: any) { toast.error(err.message); }
  });

  const report = (e: FormEvent, finish = false) => {
    e.preventDefault();
    if (!order) return;
    run(async () => {
      try {
        const r = await rpc('mfg', 'produce', { p_order: order.id, p_quantity: Number(good || 0), p_scrap: Number(scrap || 0), p_finish: finish });
        toast.success(`Booked ${qty(r.produced)} good${r.scrapped ? `, ${qty(r.scrapped)} scrap` : ''}`, { detail: `Labour ${money(r.labour)} · material ${money(r.material)}${r.done ? ' · order done' : ''}` });
        setGood(''); setScrap('');
        if (r.done) setOrderId(null);
        await load();
      } catch (err: any) { toast.error(err.message); }
    });
  };

  const liveMinutes = (step: any) => Number(step.logged_minutes || 0);

  return (
    <div className={`stack ${s.page}`}>
      <ManufacturingNav />
      <div className="page-head">
        <div>
          <h1>Shop-floor terminal</h1>
          <p className="muted">Pick a work order, start the step you are on, and report what you made. Your clocked time goes onto the order's labour cost.</p>
        </div>
        <div className={s.heroActions}>
          <select aria-label="Work centre" value={centre} onChange={(e) => { setCentre(e.target.value); setOrderId(null); }} style={{ minHeight: 48, fontSize: 16 }}>
            <option value="">All work centres</option>
            {(data?.work_centres || []).map((w: any) => <option key={w.id} value={w.id}>{w.name}</option>)}
          </select>
          <button type="button" onClick={() => load()} style={{ minHeight: 48 }}><Icon name="today" size={16} /> Refresh</button>
        </div>
      </div>
      <ErrorNotice message={error} onRetry={() => load()} />

      {!data ? (error ? null : <SkeletonTable rows={4} columns={3} />) : !order ? (
        orders.length === 0 ? (
          <div className="card"><EmptyState icon="inventory" title="Nothing on the floor" line="Confirmed manufacturing orders show here, ready to start." action={{ label: 'Open orders', href: '/dashboard/manufacturing' }} /></div>
        ) : (
          <div style={{ display: 'grid', gap: 12, gridTemplateColumns: 'repeat(auto-fill, minmax(260px, 1fr))' }} role="list" aria-label="Work orders">
            {orders.map((o) => {
              const running = (o.steps || []).filter((st: any) => st.status === 'running');
              const late = o.due_date && o.due_date < String(data.now).slice(0, 10);
              return (
                <button key={o.id} type="button" role="listitem" className="card" onClick={() => setOrderId(o.id)}
                  style={{ textAlign: 'left', display: 'grid', gap: 6, padding: 18, minHeight: 140, cursor: 'pointer' }} aria-label={`Open ${o.ref} ${o.item_name}`}>
                  <span style={{ fontSize: 13 }} className="muted">{o.ref}{o.due_date ? ` · due ${formatDate(o.due_date)}` : ''}{late ? ' · late' : ''}</span>
                  <strong style={{ fontSize: 20 }}>{o.item_name}</strong>
                  <span style={{ fontSize: 16 }}>{qty(o.produced)} of {qty(o.quantity)} made{Number(o.scrapped) ? ` · ${qty(o.scrapped)} scrap` : ''}</span>
                  <span className={running.length ? s.good : 'muted'}>{running.length ? `Running: ${running.map((st: any) => st.name).join(', ')}` : `${(o.steps || []).filter((st: any) => st.status === 'done').length} of ${(o.steps || []).length} steps done`}</span>
                </button>
              );
            })}
          </div>
        )
      ) : (
        <div className="stack">
          <div className="card" style={{ display: 'flex', gap: 12, alignItems: 'center', flexWrap: 'wrap' }}>
            <button type="button" onClick={() => setOrderId(null)} style={{ minHeight: 48 }}>All orders</button>
            <div style={{ flex: 1, minWidth: 200 }}>
              <div className="muted">{order.ref}{order.sku ? ` · ${order.sku}` : ''}{order.due_date ? ` · due ${formatDate(order.due_date)}` : ''}</div>
              <h2 style={{ margin: 0 }}>{order.item_name}</h2>
            </div>
            <div style={{ textAlign: 'right' }}>
              <div style={{ fontSize: 28, fontWeight: 700 }}>{qty(order.produced)} / {qty(order.quantity)}</div>
              <div className="muted">{qty(order.left)} left · labour so far {money(order.labour_cost)}</div>
            </div>
          </div>

          {(order.steps || []).length === 0 && <div className="card"><EmptyState compact icon="clock" title="No steps on this order" line="Add operations to the bill of materials to clock time against them." /></div>}
          {(order.steps || []).map((st: any) => (
            <div key={st.id} className="card" style={{ display: 'grid', gap: 12 }}>
              <div style={{ display: 'flex', gap: 12, alignItems: 'baseline', flexWrap: 'wrap' }}>
                <strong style={{ fontSize: 18 }}>{st.position}. {st.name}</strong>
                <Status map={STEP_STATUS} value={st.status} />
                <span className="muted">{st.work_centre || 'No work centre'}{Number(st.hourly_cost) ? ` · ${money(st.hourly_cost)}/h` : ''}</span>
                <span style={{ marginLeft: 'auto' }} className={st.status === 'running' ? s.good : 'muted'}>
                  {minutes(liveMinutes(st))} clocked of {minutes(st.planned_minutes)} planned
                </span>
              </div>
              {canEdit && st.status !== 'done' && (
                <div style={{ display: 'flex', gap: 12, flexWrap: 'wrap' }}>
                  {st.status !== 'running'
                    ? <button type="button" className="primary" style={big} disabled={busy} onClick={() => timer(st, 'start')}><Icon name="clock" size={20} /> Start</button>
                    : <button type="button" style={big} disabled={busy} onClick={() => timer(st, 'pause')}>Pause</button>}
                  <button type="button" style={big} disabled={busy} onClick={() => timer(st, 'finish')}><Icon name="check" size={20} /> Finish step</button>
                </div>
              )}
            </div>
          ))}

          {canEdit && (
            <form className="card" onSubmit={(e) => report(e)} style={{ display: 'grid', gap: 12 }} aria-label="Report output">
              <h2 style={{ margin: 0 }}>Report output</h2>
              <div style={{ display: 'flex', gap: 12, flexWrap: 'wrap' }}>
                <label style={{ flex: '1 1 160px', display: 'grid', gap: 4 }}>
                  <span>Good {order.unit ? `(${order.unit})` : ''}</span>
                  <input type="number" inputMode="numeric" min={0} max={order.left} step={1} value={good} onChange={(e) => setGood(e.target.value)} style={{ fontSize: 28, minHeight: 64, textAlign: 'center' }} />
                </label>
                <label style={{ flex: '1 1 160px', display: 'grid', gap: 4 }}>
                  <span>Scrap</span>
                  <input type="number" inputMode="numeric" min={0} max={order.left} step={1} value={scrap} onChange={(e) => setScrap(e.target.value)} style={{ fontSize: 28, minHeight: 64, textAlign: 'center' }} />
                </label>
              </div>
              <div style={{ display: 'flex', gap: 12, flexWrap: 'wrap' }}>
                <button type="submit" className="primary" style={big} disabled={busy || (!Number(good) && !Number(scrap))}>Book output</button>
                <button type="button" style={big} disabled={busy} onClick={(e) => report(e as any, true)}>Book and close order</button>
              </div>
              <p className="muted" style={{ margin: 0 }}>Booking uses components from stock, puts the good units into stock and charges clocked minutes at each work centre's rate.</p>
            </form>
          )}
        </div>
      )}
    </div>
  );
}
