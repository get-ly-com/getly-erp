import Link from 'next/link';
import { useRouter } from 'next/router';
import { FormEvent, useCallback, useEffect, useMemo, useState } from 'react';
import { DrawerSection, Facts, PageHead } from '@/components/AccountingKit';
import AppShell, { useAccount } from '@/components/AppShell';
import Drawer from '@/components/Drawer';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import InventoryNav, { Attention, SearchBox } from '@/components/InventoryNav';
import Modal from '@/components/Modal';
import { ops, qty } from '@/components/OpsKit';
import { SkeletonStats, SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import Segmented from '@/components/ui/Segmented';
import Stat from '@/components/ui/Stat';
import { formatDate, money } from '@/lib/api';
import { downloadCsv } from '@/lib/csv';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import styles from '@/styles/inventory.module.css';
import abc from '@/styles/abc.module.css';
import { confirmDialog } from '@/components/ConfirmDialog';

export default function AbcClassification() {
  return <AppShell><AbcApp /></AppShell>;
}

type Cls = 'A' | 'B' | 'C';
type ClassFilter = 'all' | Cls;
type Show = 'all' | 'changed' | 'dead' | 'manual' | 'due';
const CLASSES: Cls[] = ['A', 'B', 'C'];
const XYZ = ['X', 'Y', 'Z'] as const;
const LEVELS = ['80', '85', '90', '95', '97.5', '98', '99', '99.5'];
const CLASS_CSS: Record<string, string> = { A: ops.classA, B: ops.classB, C: ops.classC };
const XYZ_LINE: Record<string, string> = { X: 'steady demand', Y: 'varies', Z: 'irregular' };

const pct = (n: number | string | null | undefined, digits = 1) => `${(Number(n || 0) * 100).toFixed(digits).replace(/\.0+$/, '')}%`;
const every = (days: number) => (days === 30 ? 'monthly' : days === 90 ? 'quarterly' : days === 365 ? 'yearly' : days === 180 ? 'twice a year' : `every ${days} days`);
const msg = (err: unknown) => (err instanceof Error ? err.message : 'Something went wrong');

function ClassPill({ value, xyz }: { value: string | null; xyz?: string | null }) {
  if (!value) return <span className="muted">—</span>;
  return <span className={`${ops.classPill} ${CLASS_CSS[value]}`} style={{ padding: xyz ? '0 6px' : undefined }}>{value}{xyz || ''}</span>;
}

function AbcApp() {
  const router = useRouter();
  const account = useAccount();
  const manager = Boolean(account?.isManager);
  const canEdit = account ? account.canEdit !== false : false;
  const [runId, setRunId] = useState<string | null>(null);
  const [data, setData] = useState<any>(null);
  const [error, setError] = useState('');
  const [search, setSearch] = useState('');
  const [klass, setKlass] = useState<ClassFilter>('all');
  const [xyz, setXyz] = useState<string>('');
  const [show, setShow] = useState<Show>('all');
  const [openId, setOpenId] = useState<string | null>(null);
  const [settings, setSettings] = useState(false);
  const { busy, run } = useSubmit();

  const load = useCallback(async () => {
    try {
      setData(await rpc<any>('inventory', 'abc_overview', { p_run: runId }));
      setError('');
    } catch (err) {
      setError(msg(err));
    }
  }, [runId]);

  useEffect(() => { load(); }, [load]);

  const items: any[] = useMemo(() => data?.items || [], [data]);
  const s = data?.settings;
  const latest = !data?.run || data.run.latest;
  const classed = items.filter((i) => i.abc_class);
  const changed = items.filter((i) => i.changed);
  const dead = items.filter((i) => i.dead);
  const manual = items.filter((i) => i.override);
  const dueIds = new Set((data?.due || []).map((d: any) => d.item_id));
  const total = Number(data?.run?.total_value || 0);
  const byClass = (c: Cls) => classed.filter((i) => i.abc_class === c);
  const valueOf = (rows: any[]) => rows.reduce((sum, r) => sum + Number(r.value || 0), 0);

  const q = search.trim().toLowerCase();
  const shown = items.filter((i) => (klass === 'all' || i.abc_class === klass)
    && (!xyz || i.xyz_class === xyz)
    && (show === 'all' || (show === 'changed' ? i.changed : show === 'dead' ? i.dead : show === 'manual' ? Boolean(i.override) : dueIds.has(i.item_id)))
    && (!q || `${i.name} ${i.sku || ''} ${i.category || ''}`.toLowerCase().includes(q)));
  const filtered = Boolean(q) || klass !== 'all' || Boolean(xyz) || show !== 'all';
  const open = items.find((i) => i.item_id === openId);

  useEffect(() => {
    if (typeof router.query.item === 'string') setOpenId(router.query.item);
  }, [router.query.item]);

  const recalc = () => run(async () => {
    try {
      const result = await rpc<any>('inventory', 'abc_run', {});
      setRunId(null);
      await load();
      toast.success('Classification worked out', { detail: `${result.items} items, ${result.changed} changed class since the last snapshot` });
    } catch (err) {
      toast.error('Could not work out the classes', { detail: msg(err) });
    }
  });

  const removeRun = (r: any) => run(async () => {
    if (!(await confirmDialog(`Delete the snapshot from ${formatDate(r.created_at)}? The classes in it are lost. Manual classes stay.`))) return;
    try {
      await rpc('inventory', 'abc_delete_run', { p_run: r.id });
      if (runId === r.id) setRunId(null);
      await load();
      toast.success('Snapshot deleted');
    } catch (err) {
      toast.error('Could not delete the snapshot', { detail: msg(err) });
    }
  });

  const download = () => downloadCsv(`abc-classification${data?.run ? `-${String(data.run.created_at).slice(0, 10)}` : ''}.csv`, [
    ['Rank', 'SKU', 'Item', 'Category', 'Class', 'XYZ', 'Calculated class', 'Manual reason', 'Previous class', 'Quantity out (12 months)',
      'Consumption value', 'Share', 'Cumulative share', 'Monthly average', 'Variation (CV)', 'On hand', 'Stock value', 'Dead stock',
      'Count every (days)', 'Last counted', 'Next count', 'Service level'],
    ...items.map((i) => [i.rank, i.sku, i.name, i.category, i.abc_class, i.xyz_class, i.calc_class, i.override?.reason, i.prev_class,
      i.qty_out, i.value, i.share, i.cum_share, i.avg_month, i.cv, i.on_hand, i.stock_value, i.dead ? 'yes' : '',
      i.count_days, i.last_counted ? String(i.last_counted).slice(0, 10) : '', i.next_count, i.service_level])
  ]);

  return (
    <div className={`stack ${styles.screen}`}>
      <PageHead title="ABC classification" line="Which items carry most of your stock spend, how steady their demand is, and how often to count and protect them.">
        {items.length > 0 && <button type="button" onClick={download}>Download CSV</button>}
        {manager && <button type="button" onClick={() => setSettings(true)}>Class rules</button>}
        {canEdit && <button type="button" className="primary" disabled={busy} onClick={recalc}>{data?.run ? 'Recalculate now' : 'Classify stock'}</button>}
      </PageHead>
      <InventoryNav />
      <ErrorNotice title="Could not load the classification" message={error} onRetry={load} />
      <p className="sr-only" role="status" aria-live="polite">{data ? `${shown.length} ${shown.length === 1 ? 'item' : 'items'} shown` : 'Loading the classification'}</p>

      {!data && !error && <><SkeletonStats count={4} /><SkeletonTable rows={6} columns={7} /></>}

      {data && !data.run && (
        <div className="card">
          <EmptyState icon="inventory" title="No classification yet"
            line="Work out the classes from the last 12 full months of stock going out. After that it runs by itself on the 1st of every month."
            action={canEdit ? { label: 'Classify stock', onClick: recalc } : undefined} />
        </div>
      )}

      {data?.run && s && (
        <>
          <div className={styles.toolbar}>
            <label>Snapshot
              <select value={runId || ''} onChange={(e) => setRunId(e.target.value || null)}>
                {data.runs.map((r: any, n: number) => (
                  <option key={r.id} value={n === 0 ? '' : r.id}>
                    {formatDate(r.created_at)} · {r.source === 'monthly' ? 'monthly run' : `run by ${r.created_by || 'someone'}`}{n === 0 ? ' (latest)' : ''}
                  </option>
                ))}
              </select>
            </label>
          </div>
          <p className="muted small">
            Stock out from {formatDate(data.run.period_from)} to {formatDate(data.run.period_to)}, valued at cost. Class A is the first {Number(data.run.a_pct)}% of
            the value, B the next {Number(data.run.b_pct)}%, C the rest.{data.run.use_xyz && ` X, Y and Z come from how much monthly demand varies: X under ${Number(data.run.x_cv)}, Y under ${Number(data.run.y_cv)}, Z above.`}
            {!latest && ' You are looking at an older snapshot; manual classes and count lists show on the latest only.'}
          </p>

          {latest && (
            <Attention clear="No class changes, no dead stock and nothing due a count." points={[
              changed.length > 0 && { label: `${changed.length} ${changed.length === 1 ? 'item changed' : 'items changed'} class since the snapshot before`, action: 'Show', onClick: () => { setShow('changed'); setKlass('all'); setXyz(''); } },
              dead.length > 0 && { label: `${dead.length} ${dead.length === 1 ? 'item has' : 'items have'} stock but nothing went out in 12 months, ${money(dead.reduce((sum, i) => sum + Number(i.stock_value || 0), 0))} at cost`, action: 'Show', onClick: () => { setShow('dead'); setKlass('all'); setXyz(''); } },
              dueIds.size > 0 && { label: `${dueIds.size} ${dueIds.size === 1 ? 'item is' : 'items are'} due a count for its class`, action: 'Show', onClick: () => { setShow('due'); setKlass('all'); setXyz(''); } }
            ]} />
          )}

          <div className={styles.statRow}>
            {CLASSES.map((c) => (
              <Stat key={c} label={`Class ${c}`} value={`${byClass(c).length} ${byClass(c).length === 1 ? 'item' : 'items'}`}
                note={`${money(valueOf(byClass(c)))} · ${total ? pct(valueOf(byClass(c)) / total) : '0%'} of value`} />
            ))}
            <Stat label="Consumption value" value={money(total)} note={`${data.run.items} items in the snapshot`} />
          </div>

          <div className={abc.twoCol}>
            <section className="card">
              <h2 style={{ marginTop: 0 }}>Pareto curve</h2>
              <Pareto items={items.filter((i) => i.rank)} aPct={Number(data.run.a_pct)} bPct={Number(data.run.b_pct)} />
            </section>
            <section className="card">
              <h2 style={{ marginTop: 0 }}>Class matrix</h2>
              <Matrix items={classed} useXyz={data.run.use_xyz} total={total} klass={klass} xyz={xyz}
                onPick={(c, x) => { const same = klass === c && xyz === x; setKlass(same ? 'all' : c); setXyz(same ? '' : x); setShow('all'); }} />
              <p className="muted small" style={{ marginBottom: 0 }}>Tap a cell to list its items. Count and value in each.</p>
            </section>
          </div>

          <section className="card">
            <div className={ops.spread} style={{ marginBottom: 'var(--s-3)' }}>
              <h2 style={{ margin: 0 }}>What each class gets</h2>
              {manager && <button type="button" className="small" onClick={() => setSettings(true)}>Change</button>}
            </div>
            <div className={abc.policyGrid}>
              {CLASSES.map((c) => {
                const days = Number(s[`count_days_${c.toLowerCase()}`]);
                const level = Number(s[`service_${c.toLowerCase()}`]);
                return (
                  <div key={c} className={abc.policy}>
                    <h3><ClassPill value={c} /> Class {c}</h3>
                    <p>Count {every(days)} ({days} days)</p>
                    <p>Service level {level}%, safety stock factor {Number(s[`z_${c.toLowerCase()}`]).toFixed(2)}</p>
                  </div>
                );
              })}
            </div>
            <p className="muted small" style={{ marginBottom: 0 }}>
              {s.feed_cycle_counts ? <>Count frequency drives the due list on <Link href="/dashboard/inventory/bins">Bins and cycle counts</Link>.</> : 'Count frequency is switched off for cycle counts, which use their own built-in classes.'}{' '}
              {s.feed_service_levels ? <>The <Link href="/dashboard/inventory/replenishment">replenishment plan</Link> uses the class service level for items without one of their own.</> : 'The replenishment plan keeps the company service level. Switch it on in the class rules to use these instead.'}
            </p>
          </section>

          {latest && (data.due || []).length > 0 && <DueCounts due={data.due} canEdit={canEdit} />}

          <div className={styles.toolbar}>
            <SearchBox value={search} onChange={setSearch} label="Search items" placeholder="Name, SKU or category" />
            <Segmented<ClassFilter> label="Class" value={klass} onChange={(v) => { setKlass(v); setXyz(''); }} options={[
              { value: 'all', label: 'All' }, ...CLASSES.map((c) => ({ value: c, label: `${c} ${byClass(c).length}` }))
            ]} />
            <Segmented<Show> label="Show" value={show} onChange={setShow} options={[
              { value: 'all', label: 'Every item' },
              { value: 'changed', label: `Changed ${changed.length}` },
              { value: 'dead', label: `No movement ${dead.length}` },
              { value: 'manual', label: `Manual ${manual.length}` },
              ...(latest ? [{ value: 'due' as Show, label: `Due a count ${dueIds.size}` }] : [])
            ]} />
          </div>

          {shown.length === 0 ? (
            <div className="card">
              <EmptyState compact icon="search" title={filtered ? 'No items match' : 'No items'} line={filtered ? 'Try another name or filter.' : 'Add items to classify them.'}
                action={filtered ? { label: 'Clear filters', onClick: () => { setSearch(''); setKlass('all'); setXyz(''); setShow('all'); } } : undefined} />
            </div>
          ) : (
            <div className="card table-wrap">
              <table>
                <thead>
                  <tr>
                    <th className={`num ${styles.hideSm}`}>#</th><th>Item</th><th>Class</th><th className={styles.hideSm}>Before</th>
                    <th className="num">Value out</th><th className={`num ${styles.hideMd}`}>Share</th><th className={`num ${styles.hideMd}`}>Running</th>
                    <th className={`num ${styles.hideSm}`}>On hand</th><th className={styles.hideMd}>Next count</th><th><span className="sr-only">Details</span></th>
                  </tr>
                </thead>
                <tbody>
                  {shown.map((i) => (
                    <tr key={i.item_id}>
                      <td className={`num ${styles.hideSm}`}>{i.rank ?? ''}</td>
                      <td className="wrap">
                        <span className={styles.itemName}>{i.name}</span>
                        <span className={ops.sub}><span className={styles.sku}>{i.sku}</span>{i.dead ? ' · no movement in 12 months' : ''}{i.override ? ' · set by hand' : ''}</span>
                      </td>
                      <td><ClassPill value={i.abc_class} xyz={i.xyz_class} /></td>
                      <td className={styles.hideSm}>
                        {i.changed ? (
                          <span className={`${abc.change} ${i.calc_class < i.prev_class ? abc.up : abc.down}`}>was {i.prev_class}</span>
                        ) : i.prev_class ? <span className="muted small">same</span> : <span className="muted small">new</span>}
                      </td>
                      <td className="num">{money(i.value || 0)}<span className={ops.sub}>{qty(i.qty_out || 0)} {i.unit || ''}</span></td>
                      <td className={`num ${styles.hideMd}`}>{pct(i.share)}</td>
                      <td className={`num ${styles.hideMd}`}>{pct(i.cum_share)}</td>
                      <td className={`num ${styles.hideSm}`}>{qty(i.on_hand)}</td>
                      <td className={styles.hideMd}>{i.next_count ? formatDate(i.next_count) : '—'}{dueIds.has(i.item_id) && <span className={`${ops.sub} ${ops.bad}`}>Due</span>}</td>
                      <td><button type="button" className="small" aria-label={`Details for ${i.name}`} onClick={() => setOpenId(i.item_id)}>Open</button></td>
                    </tr>
                  ))}
                </tbody>
              </table>
            </div>
          )}

          <section className="card">
            <h2 style={{ marginTop: 0 }}>Snapshots</h2>
            <div className="table-wrap">
              <table>
                <thead><tr><th>Date</th><th className={styles.hideSm}>How</th><th className="num">A</th><th className="num">B</th><th className="num">C</th><th className="num">Changed</th><th className={`num ${styles.hideSm}`}>Value</th>{manager && <th><span className="sr-only">Delete</span></th>}</tr></thead>
                <tbody>
                  {data.runs.map((r: any, n: number) => (
                    <tr key={r.id}>
                      <td><button type="button" className="link" onClick={() => setRunId(n === 0 ? null : r.id)}>{formatDate(r.created_at)}</button></td>
                      <td className={styles.hideSm}>{r.source === 'monthly' ? 'Monthly' : `By ${r.created_by || 'someone'}`}</td>
                      <td className="num">{r.a}</td><td className="num">{r.b}</td><td className="num">{r.c}</td><td className="num">{r.changed}</td>
                      <td className={`num ${styles.hideSm}`}>{money(r.total_value)}</td>
                      {manager && <td><button type="button" className="small" disabled={busy} onClick={() => removeRun(r)}>Delete</button></td>}
                    </tr>
                  ))}
                </tbody>
              </table>
            </div>
          </section>
        </>
      )}

      <Drawer open={!!open} title={open?.name} subtitle={open && `${open.sku}${open.category ? ` · ${open.category}` : ''}`}
        onClose={() => { setOpenId(null); if (router.query.item) router.replace('/dashboard/inventory/abc', undefined, { shallow: true }); }} width={560}>
        {open && s && (
          <>
            <DrawerSection title="Class">
              <Facts items={[
                ['In force', <ClassPill key="c" value={open.abc_class} xyz={open.xyz_class} />],
                ['Worked out', open.calc_class ? `${open.calc_class}${open.calc_xyz || ''}` : 'Not in this snapshot'],
                ['Snapshot before', open.prev_class ? `${open.prev_class}${open.prev_xyz || ''}` : 'None'],
                ['Rank', open.rank ? `${open.rank} of ${data.run.items}` : '—'],
                ['Value out, 12 months', `${money(open.value || 0)} (${pct(open.share)} of all, ${pct(open.cum_share)} running)`],
                ['Quantity out', `${qty(open.qty_out || 0)} ${open.unit || ''}, ${qty(Number(open.avg_month || 0))} a month on average`],
                ['Demand variation', open.cv === null || open.cv === undefined ? 'No demand' : `${Number(open.cv).toFixed(2)} (${XYZ_LINE[open.calc_xyz] || ''}), moved in ${open.months_moved} of 12 months`],
                ['Last stock movement', open.last_movement_at ? formatDate(open.last_movement_at) : 'Never']
              ]} />
            </DrawerSection>
            <DrawerSection title="What this class gets">
              <Facts items={[
                ['Count', open.count_days ? `${every(open.count_days)}, next by ${formatDate(open.next_count)}` : '—'],
                ['Last counted', open.last_counted ? formatDate(open.last_counted) : 'Never'],
                ['Service level', open.service_level ? `${Number(open.service_level)}%, safety stock factor ${Number(open.z).toFixed(2)}` : '—'],
                ['Used by the replenishment plan', s.feed_service_levels ? 'Yes, unless the item has its own service level' : 'No, switched off in the class rules']
              ]} />
              <p className="small"><Link href={`/dashboard/inventory/replenishment?item=${open.item_id}`}>Open in the replenishment plan</Link></p>
            </DrawerSection>
            {latest && (
              <DrawerSection title="Set the class by hand">
                {open.override && (
                  <p className="small">Set to {open.override.abc_class}{open.override.xyz_class || ''} by {open.override.by || 'someone'} on {formatDate(open.override.at)}: {open.override.reason}</p>
                )}
                {manager ? (
                  <OverrideForm key={open.item_id} item={open} onSaved={async (text) => { await load(); toast.success(text); }} />
                ) : (
                  <p className="muted small">Owners and admins can set a class by hand, for example for a critical spare.</p>
                )}
              </DrawerSection>
            )}
          </>
        )}
      </Drawer>

      {settings && s && <RulesForm settings={s} onClose={() => setSettings(false)} onSaved={async () => { setSettings(false); await load(); toast.success('Class rules saved', { detail: 'New thresholds apply from the next calculation' }); }} />}
    </div>
  );
}

// Bars are each item's consumption value, the line is the running share; up to 60 bars, grouped by rank beyond that
function Pareto({ items, aPct, bPct }: { items: any[]; aPct: number; bPct: number }) {
  const total = items.reduce((sum, i) => sum + Number(i.value || 0), 0);
  if (!items.length || total <= 0) {
    return <EmptyState compact icon="inventory" title="No stock went out" line="Nothing left stock in the 12 months, so every item is class C." />;
  }
  const size = Math.max(1, Math.ceil(items.length / 60));
  const bars: { value: number; cum: number; cls: string; label: string }[] = [];
  for (let n = 0; n < items.length; n += size) {
    const group = items.slice(n, n + size);
    bars.push({
      value: group.reduce((sum, i) => sum + Number(i.value || 0), 0),
      cum: Number(group[group.length - 1].cum_share || 0),
      cls: group[0].calc_class,
      label: size === 1 ? group[0].name : `Items ${n + 1} to ${n + group.length}`
    });
  }
  const W = 600; const H = 240; const L = 44; const R = 36; const T = 10; const B = 26;
  const w = (W - L - R) / bars.length;
  const top = Math.max(...bars.map((b) => b.value));
  const y = (v: number) => T + (H - T - B) * (1 - v / top);
  const yc = (c: number) => T + (H - T - B) * (1 - c);
  const line = bars.map((b, n) => `${L + w * (n + 0.5)},${yc(b.cum)}`).join(' ');
  const cut = (share: number) => yc(share / 100);
  return (
    <>
      <svg className={abc.chart} viewBox={`0 0 ${W} ${H}`} role="img" aria-label={`Pareto chart of ${items.length} items by consumption value`}>
        {bars.map((b, n) => (
          <rect key={n} className={b.cls === 'A' ? abc.barA : b.cls === 'B' ? abc.barB : abc.barC}
            x={L + w * n + Math.min(1, w * 0.1)} width={Math.max(1, w - Math.min(2, w * 0.2))} y={y(b.value)} height={Math.max(0, H - B - y(b.value))}>
            <title>{`${b.label}: ${money(b.value)}, running ${pct(b.cum)}`}</title>
          </rect>
        ))}
        <line className={abc.cut} x1={L} x2={W - R} y1={cut(aPct)} y2={cut(aPct)} />
        <line className={abc.cut} x1={L} x2={W - R} y1={cut(aPct + bPct)} y2={cut(aPct + bPct)} />
        <text x={W - R + 4} y={cut(aPct) + 4}>{aPct}%</text>
        <text x={W - R + 4} y={cut(aPct + bPct) + 4}>{aPct + bPct}%</text>
        <polyline className={abc.cum} points={line} />
        <text x={L - 6} y={T + 8} textAnchor="end">{money(top)}</text>
        <text x={L - 6} y={H - B} textAnchor="end">0</text>
        <text x={L} y={H - 8}>Highest value</text>
        <text x={W - R} y={H - 8} textAnchor="end">Lowest</text>
      </svg>
      <div className={abc.legend}>
        <span><span className={`${abc.swatch} ${abc.barA}`} style={{ background: 'var(--accent)' }} />Class A</span>
        <span><span className={abc.swatch} style={{ background: 'var(--warn)' }} />Class B</span>
        <span><span className={abc.swatch} style={{ background: 'var(--faint)' }} />Class C</span>
        <span>Line: running share of value</span>
      </div>
    </>
  );
}

function Matrix({ items, useXyz, total, klass, xyz, onPick }: { items: any[]; useXyz: boolean; total: number; klass: ClassFilter; xyz: string; onPick: (c: Cls, x: string) => void }) {
  const cols = useXyz ? [...XYZ] : [''];
  return (
    <table className={abc.matrix}>
      <thead>
        <tr><th aria-label="Class" />{cols.map((x) => <th key={x || 'all'}>{x ? `${x} · ${XYZ_LINE[x]}` : 'All'}</th>)}</tr>
      </thead>
      <tbody>
        {CLASSES.map((c) => (
          <tr key={c}>
            <th><ClassPill value={c} /></th>
            {cols.map((x) => {
              const rows = items.filter((i) => i.abc_class === c && (!x || i.xyz_class === x));
              const value = rows.reduce((sum, i) => sum + Number(i.value || 0), 0);
              const on = klass === c && xyz === x;
              return (
                <td key={x || 'all'}>
                  <button type="button" className={`${abc.cell} ${on ? abc.on : ''}`} aria-pressed={on} onClick={() => onPick(c, x)}
                    aria-label={`${c}${x}: ${rows.length} items, ${money(value)}`}>
                    <strong>{rows.length}</strong>
                    <span>{c}{x} · {money(value)}</span>
                    <span>{total ? pct(value / total) : '0%'}</span>
                  </button>
                </td>
              );
            })}
          </tr>
        ))}
      </tbody>
    </table>
  );
}

// Items due a count for their class, one list per warehouse; starting one makes a normal stock count sheet
function DueCounts({ due, canEdit }: { due: any[]; canEdit: boolean }) {
  const router = useRouter();
  const { busy, run } = useSubmit();
  const places = Array.from(new Map(due.map((d) => [d.location_id, d.location])).entries());
  const start = (place: string, name: string, rows: any[]) => run(async () => {
    try {
      const id = await rpc<string>('procure', 'start_cycle_count', { p_location: place, p_bin: null, p_items: rows.map((r) => r.item_id) });
      toast.success('Count started', { detail: `${rows.length} ${rows.length === 1 ? 'item' : 'items'} at ${name}` });
      router.push(`/dashboard/inventory/counts/${id}`);
    } catch (err) {
      toast.error('Could not start the count', { detail: msg(err) });
    }
  });
  return (
    <section className="card">
      <h2 style={{ marginTop: 0 }}>Suggested count lists</h2>
      <p className="muted small">Items whose last count is older than their class allows. Start a list per warehouse, or one class at a time.</p>
      {places.map(([place, name]) => {
        const rows = due.filter((d) => d.location_id === place);
        return (
          <div key={place} className={abc.dueGroup}>
            <div>
              <strong>{name}</strong>
              <span className="muted small"> · {CLASSES.map((c) => `${rows.filter((r) => r.class === c).length} ${c}`).join(', ')}</span>
            </div>
            {canEdit && (
              <div className="form-actions" style={{ margin: 0 }}>
                {CLASSES.filter((c) => rows.some((r) => r.class === c)).map((c) => (
                  <button key={c} type="button" className="small" disabled={busy} onClick={() => start(place, name, rows.filter((r) => r.class === c))}>Count {c} only</button>
                ))}
                <button type="button" className="small primary" disabled={busy} onClick={() => start(place, name, rows)}>Count all {rows.length}</button>
              </div>
            )}
          </div>
        );
      })}
    </section>
  );
}

function OverrideForm({ item, onSaved }: { item: any; onSaved: (text: string) => Promise<void> }) {
  const [form, setForm] = useState({ abc_class: item.override?.abc_class || item.calc_class || 'A', xyz_class: item.override?.xyz_class || '', reason: item.override?.reason || '' });
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const submit = (event: FormEvent) => {
    event.preventDefault();
    run(async () => {
      try {
        await rpc('inventory', 'abc_set_override', { p_item: item.item_id, p_class: form.abc_class, p_xyz: form.xyz_class || null, p_reason: form.reason });
        setError('');
        await onSaved(`${item.name} is now class ${form.abc_class}${form.xyz_class}`);
      } catch (err) {
        setError(msg(err));
      }
    });
  };
  const clear = () => run(async () => {
    try {
      await rpc('inventory', 'abc_clear_override', { p_item: item.item_id });
      setError('');
      await onSaved(`${item.name} is back to its worked-out class`);
    } catch (err) {
      setError(msg(err));
    }
  });
  return (
    <form onSubmit={submit}>
      <div className="form-grid">
        <label>Class
          <select value={form.abc_class} onChange={(e) => setForm({ ...form, abc_class: e.target.value })}>
            {CLASSES.map((c) => <option key={c} value={c}>{c}</option>)}
          </select>
        </label>
        <label>Demand
          <select value={form.xyz_class} onChange={(e) => setForm({ ...form, xyz_class: e.target.value })}>
            <option value="">As worked out</option>
            {XYZ.map((x) => <option key={x} value={x}>{x}, {XYZ_LINE[x]}</option>)}
          </select>
        </label>
      </div>
      <label>Reason<textarea rows={2} maxLength={500} required value={form.reason} placeholder="For example: critical spare, a stock-out stops the line" onChange={(e) => setForm({ ...form, reason: e.target.value })} /></label>
      <ErrorNotice message={error} />
      <div className="form-actions">
        <button className="primary" disabled={busy}>{item.override ? 'Update' : 'Set class'}</button>
        {item.override && <button type="button" disabled={busy} onClick={clear}>Use the worked-out class</button>}
      </div>
    </form>
  );
}

function RulesForm({ settings, onClose, onSaved }: { settings: any; onClose: () => void; onSaved: () => void }) {
  const str = (v: any) => String(Number(v));
  const [form, setForm] = useState({
    a_pct: str(settings.a_pct), b_pct: str(settings.b_pct), use_xyz: Boolean(settings.use_xyz), x_cv: str(settings.x_cv), y_cv: str(settings.y_cv),
    count_days_a: str(settings.count_days_a), count_days_b: str(settings.count_days_b), count_days_c: str(settings.count_days_c),
    service_a: str(settings.service_a), service_b: str(settings.service_b), service_c: str(settings.service_c),
    feed_cycle_counts: Boolean(settings.feed_cycle_counts), feed_service_levels: Boolean(settings.feed_service_levels)
  });
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const set = (key: string, value: any) => setForm({ ...form, [key]: value });
  const cShare = Math.round((100 - Number(form.a_pct || 0) - Number(form.b_pct || 0)) * 100) / 100;
  const submit = (event: FormEvent) => {
    event.preventDefault();
    run(async () => {
      try {
        await rpc('inventory', 'abc_save_settings', { p_data: form });
        onSaved();
      } catch (err) {
        setError(msg(err));
      }
    });
  };
  return (
    <Modal title="Class rules" onClose={onClose}>
      <form onSubmit={submit}>
        <h3 style={{ marginTop: 0 }}>Thresholds</h3>
        <div className="form-grid">
          <label>Class A, share of value (%)<input type="number" min="1" max="98" step="0.5" required value={form.a_pct} onChange={(e) => set('a_pct', e.target.value)} /></label>
          <label>Class B, next share (%)<input type="number" min="1" max="98" step="0.5" required value={form.b_pct} onChange={(e) => set('b_pct', e.target.value)} /></label>
        </div>
        <p className="muted small">Class C is the rest: {cShare > 0 ? `${cShare}%` : 'nothing left, lower A or B'}.</p>
        <label className="check"><input type="checkbox" checked={form.use_xyz} onChange={(e) => set('use_xyz', e.target.checked)} /> Also class demand as X, Y or Z</label>
        {form.use_xyz && (
          <div className="form-grid">
            <label>X when variation is under<input type="number" min="0.05" max="99" step="0.05" value={form.x_cv} onChange={(e) => set('x_cv', e.target.value)} /></label>
            <label>Y when variation is under<input type="number" min="0.1" max="100" step="0.05" value={form.y_cv} onChange={(e) => set('y_cv', e.target.value)} /></label>
          </div>
        )}
        <p className="muted small">Variation is the standard deviation of monthly quantity out divided by the monthly average, over the same 12 months.</p>

        <h3>Count every (days)</h3>
        <div className="form-grid">
          {CLASSES.map((c) => (
            <label key={c}>Class {c}<input type="number" min="1" max="730" required value={(form as any)[`count_days_${c.toLowerCase()}`]} onChange={(e) => set(`count_days_${c.toLowerCase()}`, e.target.value)} /></label>
          ))}
        </div>
        <label className="check"><input type="checkbox" checked={form.feed_cycle_counts} onChange={(e) => set('feed_cycle_counts', e.target.checked)} /> Use these classes and days for cycle counts</label>

        <h3>Service level</h3>
        <div className="form-grid">
          {CLASSES.map((c) => (
            <label key={c}>Class {c}
              <select value={(form as any)[`service_${c.toLowerCase()}`]} onChange={(e) => set(`service_${c.toLowerCase()}`, e.target.value)}>
                {LEVELS.map((l) => <option key={l} value={l}>{l}%</option>)}
              </select>
            </label>
          ))}
        </div>
        <label className="check"><input type="checkbox" checked={form.feed_service_levels} onChange={(e) => set('feed_service_levels', e.target.checked)} /> Use these in the replenishment plan for items without their own service level</label>
        <p className="muted small">A higher service level keeps more safety stock, so it can raise suggested orders. An item&apos;s own setting always wins.</p>

        <ErrorNotice message={error} />
        <div className="form-actions">
          <button className="primary" disabled={busy}>Save rules</button>
          <button type="button" onClick={onClose}>Cancel</button>
        </div>
      </form>
    </Modal>
  );
}
