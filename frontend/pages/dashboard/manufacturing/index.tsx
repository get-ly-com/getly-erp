import Link from 'next/link';
import { useRouter } from 'next/router';
import { useEffect, useMemo, useState } from 'react';
import AppShell, { useAccount } from '@/components/AppShell';
import Drawer from '@/components/Drawer';
import ErrorNotice from '@/components/ErrorNotice';
import EmptyState from '@/components/EmptyState';
import Icon from '@/components/Icon';
import ManufacturingNav from '@/components/ManufacturingNav';
import { Attention, ORDER_STATUS, PartsPill, Progress, Status, addDays, qty, ref, useLookups, withCount } from '@/components/MfgKit';
import Segmented from '@/components/ui/Segmented';
import { OrderForm } from '@/components/MfgOrderForms';
import { SkeletonStats, SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { formatDate, money, today } from '@/lib/api';
import { rows, rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import s from '@/styles/manufacturing.module.css';

export default function ManufacturingOrders() {
  return <AppShell><OrdersApp /></AppShell>;
}

const OPEN = ['draft', 'confirmed', 'in_progress'];
const COLUMNS = [
  { key: 'draft', tone: 'var(--stage-1)', empty: 'Plans not yet promised' },
  { key: 'confirmed', tone: 'var(--stage-2)', empty: 'Nothing waiting to start' },
  { key: 'in_progress', tone: 'var(--accent)', empty: 'Nothing on the floor' },
  { key: 'done', tone: 'var(--good)', empty: 'Finished orders show here' }
];
const NEXT: Record<string, [string, string]> = { draft: ['confirm', 'Confirm'], confirmed: ['start', 'Start'] };

function OrdersApp() {
  const [preview, setPreview] = useState<any>(null);
  const router = useRouter();
  const canEdit = useAccount()?.canEdit;
  const lookups = useLookups();
  const [orders, setOrders] = useState<any[] | null>(null);
  const [boms, setBoms] = useState<any[]>([]);
  const [steps, setSteps] = useState<any[]>([]);
  const [made, setMade] = useState<any[]>([]);
  const [parts, setParts] = useState<Record<string, any>>({});
  const [error, setError] = useState('');
  const [adding, setAdding] = useState(false);
  const [view, setView] = useState<'board' | 'list'>('board');
  const [show, setShow] = useState('open');
  const [search, setSearch] = useState('');
  const { run, busy } = useSubmit();
  const [working, setWorking] = useState('');

  const load = async () => {
    try {
      const since = new Date(Date.now() - 30 * 86400000).toISOString();
      const [list, billOfMaterials, productions] = await Promise.all([
        rows('mfg', 'orders', (q) => q.order('created_at', { ascending: false }).limit(500)),
        rows('mfg', 'boms'),
        rows('mfg', 'productions', (q) => q.gte('created_at', since))
      ]);
      setOrders(list);
      setBoms(billOfMaterials);
      setMade(productions);
      setError('');
      const open = list.filter((row) => OPEN.includes(row.status));
      if (open.length) {
        setSteps(await rows('mfg', 'work_orders', (q) => q.in('order_id', open.map((row) => row.id))));
        // Parts for each open order, so the board can show what is ready to go
        const checks = await Promise.all(open.slice(0, 60).map((row) =>
          rpc('mfg', 'order_availability', { p_order: row.id }).then((result) => [row.id, result] as const).catch(() => [row.id, null] as const)));
        setParts(Object.fromEntries(checks.filter(([, result]) => result)));
      } else {
        setSteps([]);
        setParts({});
      }
    } catch (err: any) {
      setError(err.message);
    }
  };

  useEffect(() => {
    load();
  }, []);

  useEffect(() => {
    if ((router.query.new === '1' || router.query.item) && canEdit) setAdding(true);
  }, [router.query.new, router.query.item, canEdit]);

  const preset = router.query.item ? {
    item_id: String(router.query.item),
    quantity: Number(router.query.qty) || 1,
    due_date: typeof router.query.due === 'string' ? router.query.due : undefined,
    origin: 'Planning suggestion'
  } : undefined;

  const shown = useMemo(() => {
    const words = search.trim().toLowerCase();
    return (orders || [])
      .filter((row) => show === 'all' || (show === 'open' ? OPEN.includes(row.status) : row.status === show))
      .filter((row) => !words || `${ref('MO', row.number)} ${lookups.itemName(row.item_id)} ${row.origin || ''} ${row.note || ''}`.toLowerCase().includes(words));
  }, [orders, show, search, lookups.items]);

  const boardRows = useMemo(() => {
    const words = search.trim().toLowerCase();
    const cutoff = addDays(today(), -30);
    return (orders || [])
      .filter((row) => row.status !== 'cancelled' && (row.status !== 'done' || (row.done_at || '').slice(0, 10) >= cutoff))
      .filter((row) => !words || `${ref('MO', row.number)} ${lookups.itemName(row.item_id)} ${row.origin || ''}`.toLowerCase().includes(words));
  }, [orders, search, lookups.items]);

  const open = (orders || []).filter((row) => OPEN.includes(row.status));
  const total = (orders || []).length;
  const counts: Record<string, number> = {};
  for (const row of open) counts[row.status] = (counts[row.status] || 0) + 1;
  const short = open.filter((row) => row.status !== 'in_progress' && parts[row.id] && !parts[row.id].ready);
  const weekEnd = addDays(today(), 7);
  const late = open.filter((row) => row.due_date && row.due_date < today());
  const dueSoon = open.filter((row) => row.due_date && row.due_date >= today() && row.due_date <= weekEnd);
  const madeUnits = made.reduce((sum, row) => sum + Number(row.quantity || 0), 0);
  const madeValue = made.reduce((sum, row) => sum + Number(row.made_value || 0), 0);
  const scrapUnits = made.reduce((sum, row) => sum + Number(row.scrapped || 0), 0);

  const stepsOf = (orderId: string) => steps.filter((row) => row.order_id === orderId);

  const advance = (order: any) => run(async () => {
    const [action, label] = NEXT[order.status];
    setWorking(order.id);
    try {
      await rpc('mfg', 'order_action', { p_order: order.id, p_action: action });
      toast.success(action === 'confirm' ? 'Order confirmed' : 'Order started', { detail: `${ref('MO', order.number)} · ${label === 'Start' ? 'Work can begin on the floor' : 'Parts are now set aside for it'}` });
      await load();
    } catch (err: any) {
      toast.error(err.message);
    } finally {
      setWorking('');
    }
  });

  const card = (row: any) => {
    const isLate = OPEN.includes(row.status) && row.due_date && row.due_date < today();
    const rowSteps = stepsOf(row.id);
    const stepsDone = rowSteps.filter((step) => step.status === 'done').length;
    const running = rowSteps.some((step) => step.status === 'running');
    return (
      <article key={row.id} className={`${s.card} ${isLate ? s.isLate : ''}`}>
        <div className={s.cardTop}>
          <span className={s.ref}>{ref('MO', row.number)}</span>
          {running && <span className={s.live}>Running</span>}
        </div>
        <Link href={`/dashboard/manufacturing/orders/${row.id}`} className={s.cardTitle}>
          {qty(row.quantity)} × {lookups.itemName(row.item_id)}
        </Link>
        {row.origin && <span className="muted" style={{ fontSize: 'var(--text-xs)' }}>{row.origin}</span>}
        {row.status === 'in_progress' || row.status === 'done'
          ? <Progress done={row.produced} total={row.quantity} label={`${ref('MO', row.number)} made so far`} />
          : null}
        <div className={s.cardMeta}>
          {row.due_date && <span className={isLate ? s.late : ''}><Icon name="clock" size={12} /> {isLate ? 'Late · ' : ''}{formatDate(row.due_date)}</span>}
          {rowSteps.length > 0 && row.status !== 'done' && <span>{stepsDone}/{rowSteps.length} steps</span>}
          {row.status === 'done' && <span>{money(row.made_value)}</span>}
        </div>
        {OPEN.includes(row.status) && (
          <div className={s.cardFoot}>
            {row.status !== 'in_progress' ? <PartsPill availability={parts[row.id]} /> : <span />}
            {canEdit && NEXT[row.status] && (
              <button type="button" className="small" disabled={busy} aria-busy={working === row.id || undefined}
                aria-label={`${NEXT[row.status][1]} ${ref('MO', row.number)}`} onClick={() => advance(row)}>
                {working === row.id ? 'Working…' : NEXT[row.status][1]}
              </button>
            )}
          </div>
        )}
      </article>
    );
  };

  return (
    <div className={`stack ${s.page}`}>
      <ManufacturingNav />
      <div className="page-head">
        <div>
          <h1>Manufacturing</h1>
          <p className="muted">Plan what to make, check the parts are there, and track every order from the floor to the shelf.</p>
        </div>
        {canEdit && <button className="primary" onClick={() => setAdding(true)}><Icon name="plus" size={16} /> New order</button>}
      </div>

      <ErrorNotice message={error} onRetry={() => load()} />

      {orders && (
        <p className="sr-only" role="status">{open.length} open orders, {late.length} late, {short.length} waiting on parts.</p>
      )}
      {orders && (
        <Attention tone={late.length ? 'danger' : 'warn'}
          calm={open.length ? 'Nothing late and every order not yet started has its parts.' : undefined}
          items={[
            ...late.sort((a, b) => a.due_date.localeCompare(b.due_date)).map((row) => ({
              key: `late-${row.id}`, tag: 'Late',
              text: <>{ref('MO', row.number)} · {qty(row.quantity)} × {lookups.itemName(row.item_id)} was due {formatDate(row.due_date)}</>,
              href: `/dashboard/manufacturing/orders/${row.id}`, action: 'Open order'
            })),
            ...short.map((row) => ({
              key: `short-${row.id}`, tag: 'Parts short',
              text: <>{ref('MO', row.number)} · {lookups.itemName(row.item_id)}: {Number(parts[row.id]?.missing || 0)} parts not in stock</>,
              href: `/dashboard/manufacturing/orders/${row.id}`, action: 'See parts'
            }))
          ]} />
      )}

      {!orders ? (error ? null : <SkeletonStats count={4} />) : (
        <div className={s.tiles}>
          <div className={s.tile}>
            <span className={s.tileLabel}><Icon name="inventory" size={15} /> Open orders</span>
            <span className={s.tileValue}>{open.length}</span>
            {open.length > 0 ? (
              <>
                <div className={s.split} aria-hidden="true">
                  {COLUMNS.filter((c) => counts[c.key]).map((c) => <span key={c.key} style={{ flexGrow: counts[c.key], background: c.tone }} />)}
                </div>
                <div className={s.legend}>
                  {COLUMNS.filter((c) => counts[c.key]).map((c) => <span key={c.key}><i style={{ background: c.tone }} />{ORDER_STATUS[c.key][0]} {counts[c.key]}</span>)}
                </div>
              </>
            ) : <span className={s.tileNote}>Nothing planned right now</span>}
          </div>
          <div className={`${s.tile} ${short.length ? s.tileBad : open.length ? s.tileGood : ''}`}>
            <span className={s.tileLabel}><Icon name="warn" size={15} /> Waiting on parts</span>
            <span className={s.tileValue}>{short.length}</span>
            <span className={s.tileNote}>{short.length ? 'Not enough stock to make them all' : 'Every order not yet started has its parts'}</span>
          </div>
          <div className={`${s.tile} ${late.length ? s.tileBad : ''}`}>
            <span className={s.tileLabel}><Icon name="clock" size={15} /> Due this week</span>
            <span className={s.tileValue}>{dueSoon.length}</span>
            <span className={s.tileNote}>{late.length ? <span className={s.late}>{late.length} late</span> : 'Nothing late'}</span>
          </div>
          <div className={s.tile}>
            <span className={s.tileLabel}><Icon name="money" size={15} /> Made in 30 days</span>
            <span className={s.tileValue}>{money(madeValue)}</span>
            <span className={s.tileNote}>{qty(madeUnits)} made{scrapUnits ? ` · ${qty(scrapUnits)} scrapped` : ''}</span>
          </div>
        </div>
      )}

      <div className={s.toolbar}>
        <input type="search" aria-label="Search orders" placeholder="Search by number, product or what it is for" value={search} onChange={(e) => setSearch(e.target.value)} />
        <Segmented label="View" value={view} onChange={setView}
          options={[{ value: 'board', label: 'Board' }, { value: 'list', label: 'List' }]} />
        {view === 'list' && (
          <Segmented label="Show orders" value={show} onChange={setShow}
            options={[
              { value: 'open', label: withCount('Open', open.length) },
              { value: 'done', label: withCount('Done', (orders || []).filter((row) => row.status === 'done').length) },
              { value: 'cancelled', label: withCount('Cancelled', (orders || []).filter((row) => row.status === 'cancelled').length) },
              { value: 'all', label: withCount('All', total) }
            ]} />
        )}
        {(search || (view === 'list' && show !== 'open')) && (
          <button type="button" className="ghost small" onClick={() => { setSearch(''); setShow('open'); }}>Clear filters</button>
        )}
        {orders && view === 'list' && <span className={s.toolbarEnd} aria-live="polite">{shown.length} {shown.length === 1 ? 'order' : 'orders'}</span>}
      </div>

      {!orders ? (error ? null : <SkeletonTable rows={4} columns={6} />) : total === 0 ? (
        <div className="card">
          <EmptyState icon="inventory" title="No manufacturing orders yet"
            line={boms.length ? 'Make an order for each batch you want to produce. Parts and work steps come from the bill of materials.' : 'Start with a bill of materials: the parts that go into a product and the steps to make it. Then order a batch.'}
            action={canEdit ? (boms.length ? { label: 'New order', onClick: () => setAdding(true) } : { label: 'New bill of materials', href: '/dashboard/manufacturing/boms?new=1' }) : undefined}
            secondary={boms.length ? undefined : { label: 'Set up work centres', href: '/dashboard/manufacturing/work-centres' }} />
        </div>
      ) : view === 'board' ? (
        <div className={s.board}>
          {COLUMNS.map((column) => {
            const items = boardRows.filter((row) => row.status === column.key)
              .sort((a, b) => (a.due_date || '9999').localeCompare(b.due_date || '9999'));
            return (
              <section key={column.key} className={s.column} style={{ ['--tone' as any]: column.tone }} aria-label={ORDER_STATUS[column.key][0]}>
                <div className={s.columnHead}>
                  <span className={s.stagePill}>{ORDER_STATUS[column.key][0]}</span>
                  <span className={s.count}>{items.length}</span>
                </div>
                {items.length ? items.map(card) : <div className={s.empty}>{column.empty}</div>}
              </section>
            );
          })}
        </div>
      ) : shown.length === 0 ? (
        <div className="card"><EmptyState compact icon="search" title="Nothing matches" line="Try another word or show all orders." action={{ label: 'Clear filters', onClick: () => { setShow('all'); setSearch(''); } }} /></div>
      ) : (
        <div className="card table-wrap">
          <table>
            <thead>
              <tr><th>Order</th><th>Status</th><th className={s.hideSm}>Parts</th><th className={s.hideSm}>Made</th><th>Due</th><th className={`num ${s.hideSm}`}>Cost</th></tr>
            </thead>
            <tbody>
              {shown.map((row) => {
                const isLate = OPEN.includes(row.status) && row.due_date && row.due_date < today();
                const cost = Number(row.material_cost || 0) + Number(row.labour_cost || 0);
                return (
                  <tr key={row.id} className={s.clickRow} onClick={(e) => { if (!(e.target as HTMLElement).closest('a,button')) setPreview(row); }}>
                    <td className="wrap">
                      <div className={s.name}>
                        <Link href={`/dashboard/manufacturing/orders/${row.id}`}>{qty(row.quantity)} × {lookups.itemName(row.item_id)}</Link>
                        <span className={s.ref}>{ref('MO', row.number)}{row.origin ? ` · ${row.origin}` : ''}</span>
                      </div>
                    </td>
                    <td><Status map={ORDER_STATUS} value={row.status} /></td>
                    <td className={s.hideSm}>{['draft', 'confirmed'].includes(row.status) ? <PartsPill availability={parts[row.id]} /> : <span className="muted">—</span>}</td>
                    <td className={s.hideSm}><Progress done={row.produced} total={row.quantity} label={`${ref('MO', row.number)} made`} /></td>
                    <td>{row.due_date ? <span className={isLate ? s.late : ''}>{isLate ? 'Late · ' : ''}{formatDate(row.due_date)}</span> : <span className="muted">—</span>}</td>
                    <td className={`num ${s.hideSm}`}>{cost ? money(cost) : <span className="muted">—</span>}</td>
                  </tr>
                );
              })}
            </tbody>
          </table>
        </div>
      )}

      <Drawer open={!!preview} title={preview ? `${qty(preview.quantity)} × ${lookups.itemName(preview.item_id)}` : ''}
        subtitle={preview ? `${ref('MO', preview.number)}${preview.origin ? ` · ${preview.origin}` : ''}` : undefined}
        onClose={() => setPreview(null)}
        footer={preview && <Link href={`/dashboard/manufacturing/orders/${preview.id}`} className="button primary">Open order</Link>}>
        {preview && (
          <div className="stack">
            <div><Status map={ORDER_STATUS} value={preview.status} /></div>
            <Progress done={preview.produced} total={preview.quantity} label={`${ref('MO', preview.number)} made`} />
            <div className="card table-wrap">
              <table>
                <tbody>
                  <tr><td>Due</td><td className="num">{preview.due_date ? formatDate(preview.due_date) : '—'}</td></tr>
                  <tr><td>Materials</td><td className="num">{money(Number(preview.material_cost || 0))}</td></tr>
                  <tr><td>Labour</td><td className="num">{money(Number(preview.labour_cost || 0))}</td></tr>
                  <tr><td><strong>Total cost</strong></td><td className="num"><strong>{money(Number(preview.material_cost || 0) + Number(preview.labour_cost || 0))}</strong></td></tr>
                </tbody>
              </table>
            </div>
          </div>
        )}
      </Drawer>

      {adding && (
        <OrderForm lookups={lookups} boms={boms} preset={preset}
          onClose={() => { setAdding(false); if (router.query.new || router.query.item) router.replace('/dashboard/manufacturing', undefined, { shallow: true }); }}
          onSaved={(id) => router.push(`/dashboard/manufacturing/orders/${id}`)} />
      )}
    </div>
  );
}
