import Link from 'next/link';
import { useRouter } from 'next/router';
import { useEffect, useMemo, useState } from 'react';
import AppShell, { useAccount } from '@/components/AppShell';
import ErrorNotice from '@/components/ErrorNotice';
import Drawer from '@/components/Drawer';
import EmptyState from '@/components/EmptyState';
import Icon from '@/components/Icon';
import ManufacturingNav from '@/components/ManufacturingNav';
import { BomForm, BomMode } from '@/components/MfgBomForms';
import { Attention, ECO_STATUS, Status, minutes, qty, ref, useLookups, withCount } from '@/components/MfgKit';
import Segmented from '@/components/ui/Segmented';
import { SkeletonTable, SkeletonText } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { formatDate, money } from '@/lib/api';
import { rows, rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import s from '@/styles/manufacturing.module.css';

export default function ManufacturingBoms() {
  return <AppShell><BomsApp /></AppShell>;
}

function BomsApp() {
  const router = useRouter();
  const account = useAccount();
  const canEdit = account?.canEdit;
  const isManager = account?.isManager;
  const lookups = useLookups();
  const [boms, setBoms] = useState<any[] | null>(null);
  const [lines, setLines] = useState<any[]>([]);
  const [ops, setOps] = useState<any[]>([]);
  const [ecos, setEcos] = useState<any[]>([]);
  const [orders, setOrders] = useState<any[]>([]);
  const [error, setError] = useState('');
  const [tab, setTab] = useState<'boms' | 'changes'>('boms');
  const [search, setSearch] = useState('');
  const [kind, setKind] = useState<'all' | 'normal' | 'kit'>('all');
  const [ecoShow, setEcoShow] = useState<'open' | 'all'>('open');
  const [openBom, setOpenBom] = useState<string | null>(null);
  const [openEco, setOpenEco] = useState<string | null>(null);
  const [tree, setTree] = useState<any>(null);
  const [form, setForm] = useState<{ mode: BomMode; source?: any } | null>(null);
  const { busy, run } = useSubmit();

  const load = async () => {
    try {
      const [b, l, o, e, mo] = await Promise.all([
        rows('mfg', 'boms', (q) => q.order('version', { ascending: false })),
        rows('mfg', 'bom_lines', (q) => q.order('position')),
        rows('mfg', 'bom_operations', (q) => q.order('position')),
        rows('mfg', 'ecos', (q) => q.order('number', { ascending: false })),
        rows('mfg', 'orders')
      ]);
      setBoms(b);
      setLines(l);
      setOps(o);
      setEcos(e);
      setOrders(mo);
      setError('');
    } catch (err: any) {
      setError(err.message);
    }
  };

  useEffect(() => {
    load();
  }, []);

  useEffect(() => {
    if (router.query.new === '1' && canEdit) setForm({ mode: 'new' });
    if (typeof router.query.bom === 'string') setOpenBom(router.query.bom);
    if (router.query.tab === 'changes') setTab('changes');
  }, [router.query.new, router.query.bom, router.query.tab, canEdit]);

  useEffect(() => {
    setTree(null);
    if (!openBom) return;
    rpc('mfg', 'bom_tree', { p_bom: openBom }).then(setTree).catch((err) => { toast.error(err.message); setOpenBom(null); });
  }, [openBom]);

  const source = (bom: any) => ({
    ...bom,
    lines: lines.filter((l) => l.bom_id === bom.id),
    operations: ops.filter((o) => o.bom_id === bom.id)
  });

  // One row per product: its active version (or newest) and how many versions it has
  const allProducts = useMemo(() => {
    const byItem = new Map<string, any[]>();
    for (const b of boms || []) byItem.set(b.item_id, [...(byItem.get(b.item_id) || []), b]);
    return Array.from(byItem.entries())
      .map(([itemId, versions]) => ({ itemId, versions, main: versions.find((v) => v.active) || versions[0] }));
  }, [boms]);
  const products = useMemo(() => {
    const words = search.trim().toLowerCase();
    return allProducts
      .filter((row) => kind === 'all' || row.main.kind === kind)
      .filter((row) => !words || lookups.itemName(row.itemId).toLowerCase().includes(words))
      .sort((a, b) => lookups.itemName(a.itemId).localeCompare(lookups.itemName(b.itemId)));
  }, [allProducts, kind, search, lookups.items]);

  const bom = (boms || []).find((b) => b.id === openBom);
  const inUse = (id: string) => orders.some((o) => o.bom_id === id && o.status !== 'draft') || ecos.some((e) => e.bom_id === id || e.new_bom_id === id);
  const eco = ecos.find((e) => e.id === openEco);
  const waiting = ecos.filter((e) => e.status === 'proposed' || e.status === 'approved').length;
  const shownEcos = ecoShow === 'open' ? ecos.filter((e) => e.status === 'proposed' || e.status === 'approved') : ecos;
  const noActive = allProducts.filter((row) => !row.main.active);
  const clear = () => { setSearch(''); setKind('all'); };

  const closeBom = () => {
    setOpenBom(null);
    if (router.query.bom) router.replace('/dashboard/manufacturing/boms', undefined, { shallow: true });
  };

  const activate = (id: string) => run(async () => {
    try {
      await rpc('mfg', 'activate_bom', { p_bom: id });
      toast.success('Active version changed', { detail: 'New orders will use it' });
      await load();
    } catch (err: any) {
      toast.error(err.message);
    }
  });

  const decide = (approve: boolean) => run(async () => {
    if (!eco) return;
    const note = window.prompt(approve ? 'Approve this change. Add a note (optional):' : 'Reject this change. Say why (optional):', '');
    if (note === null) return;
    try {
      await rpc('mfg', 'decide_eco', { p_id: eco.id, p_approve: approve, p_note: note || null });
      toast.success(approve ? 'Change approved' : 'Change rejected', { detail: approve ? 'Apply it to make the new version' : ref('ECO', eco.number) });
      await load();
    } catch (err: any) {
      toast.error(err.message);
    }
  });

  const apply = () => run(async () => {
    if (!eco) return;
    try {
      const result = await rpc<any>('mfg', 'apply_eco', { p_id: eco.id });
      toast.success('Change applied', { detail: `Version ${result.version} is now active. Draft orders moved to it.` });
      setOpenEco(null);
      await load();
    } catch (err: any) {
      toast.error(err.message);
    }
  });

  // What an ECO changes against the bill it is based on
  const diff = (change: any) => {
    const before = lines.filter((l) => l.bom_id === change.bom_id);
    const after: any[] = change.lines || [];
    const out: { tone: string; text: string }[] = [];
    for (const l of after) {
      const old = before.find((b) => b.item_id === l.item_id);
      if (!old) out.push({ tone: s.diffAdd, text: `Add ${qty(l.quantity)} ${lookups.itemName(l.item_id)}` });
      else if (Number(old.quantity) !== Number(l.quantity) || Number(old.scrap_pct) !== Number(l.scrap_pct || 0)) {
        out.push({ tone: s.diffChange, text: `${lookups.itemName(l.item_id)}: ${qty(old.quantity)} → ${qty(l.quantity)}${Number(old.scrap_pct) !== Number(l.scrap_pct || 0) ? `, scrap ${qty(old.scrap_pct)}% → ${qty(l.scrap_pct || 0)}%` : ''}` });
      }
    }
    for (const b of before) if (!after.some((l) => l.item_id === b.item_id)) out.push({ tone: s.diffDel, text: `Remove ${lookups.itemName(b.item_id)}` });
    const base = (boms || []).find((b) => b.id === change.bom_id);
    if (base && Number(base.output_qty) !== Number(change.output_qty)) out.push({ tone: s.diffChange, text: `Batch makes ${qty(base.output_qty)} → ${qty(change.output_qty)}` });
    const oldSteps = ops.filter((o) => o.bom_id === change.bom_id);
    const newSteps: any[] = change.operations || [];
    if (oldSteps.map((o) => `${o.name}|${o.work_centre_id}|${Number(o.minutes_per_unit)}|${Number(o.setup_minutes)}`).join() !==
      newSteps.map((o) => `${o.name}|${o.work_centre_id}|${Number(o.minutes_per_unit)}|${Number(o.setup_minutes)}`).join()) {
      out.push({ tone: s.diffChange, text: `Work steps changed (${oldSteps.length} → ${newSteps.length})` });
    }
    return out;
  };

  const treeLines = (list: any[], depth = 0): any => (
    <div className={depth ? s.treeChildren : s.tree}>
      {list.map((line: any) => (
        <div key={`${depth}-${line.item_id}`}>
          <div className={s.treeRow}>
            <div className={s.name}>
              <strong>{line.name}</strong>
              <small>{qty(line.gross_quantity)} {line.unit}{Number(line.scrap_pct) ? ` (incl. ${qty(line.scrap_pct)}% scrap)` : ''} · {line.source === 'made' ? 'made here' : line.source === 'kit' ? 'kit' : `${qty(line.on_hand)} in stock`}</small>
            </div>
            <span className="num">{money(line.cost)}</span>
          </div>
          {line.children?.lines?.length > 0 && treeLines(line.children.lines, depth + 1)}
        </div>
      ))}
    </div>
  );

  const versionsOf = bom ? (boms || []).filter((b) => b.item_id === bom.item_id) : [];

  return (
    <div className={`stack ${s.page}`}>
      <ManufacturingNav />
      <div className="page-head">
        <div>
          <h1>Bills of materials</h1>
          <p className="muted">The recipe for each product: the parts that go in, the steps to make it, and what one costs.</p>
        </div>
        {canEdit && <button className="primary" onClick={() => setForm({ mode: 'new' })}><Icon name="plus" size={16} /> New bill of materials</button>}
      </div>

      <ErrorNotice message={error} onRetry={() => load()} />

      {boms && (
        <Attention items={[
          ...ecos.filter((e) => e.status === 'proposed').map((e) => ({
            key: `eco-${e.id}`, tag: 'Waiting for approval', text: <>{ref('ECO', e.number)} · {e.title}</>,
            onClick: () => { setTab('changes'); setOpenEco(e.id); }, action: 'Review'
          })),
          ...ecos.filter((e) => e.status === 'approved').map((e) => ({
            key: `apply-${e.id}`, tag: 'Approved, not applied', text: <>{ref('ECO', e.number)} · {e.title}</>,
            onClick: () => { setTab('changes'); setOpenEco(e.id); }, action: 'Apply'
          })),
          ...noActive.map((row) => ({
            key: `none-${row.itemId}`, tag: 'No version in use', text: <>{lookups.itemName(row.itemId)} cannot be ordered until a version is in use</>,
            onClick: () => setOpenBom(row.main.id), action: 'Choose version'
          }))
        ]} />
      )}

      <div className="tabs" role="tablist">
        <button role="tab" aria-selected={tab === 'boms'} className={tab === 'boms' ? 'active' : ''} onClick={() => setTab('boms')}>Products</button>
        <button role="tab" aria-selected={tab === 'changes'} className={tab === 'changes' ? 'active' : ''} onClick={() => setTab('changes')}>
          Changes {waiting > 0 && <span className="count-pill">{waiting}</span>}
        </button>
      </div>

      {tab === 'boms' ? (
        !boms ? (error ? null : <SkeletonTable rows={3} columns={5} />) : boms.length === 0 ? (
          <div className="card">
            <EmptyState icon="item" title="No bills of materials yet" line="Pick a product from your stock list, then list the parts that go into it and the steps to make it."
              action={canEdit ? { label: 'New bill of materials', onClick: () => setForm({ mode: 'new' }) } : undefined}
              secondary={lookups.centres.length ? undefined : { label: 'Add work centres first', href: '/dashboard/manufacturing/work-centres' }} />
          </div>
        ) : (
          <>
            <div className={s.toolbar}>
              <input type="search" aria-label="Search products" placeholder="Search products" value={search} onChange={(e) => setSearch(e.target.value)} />
              <Segmented label="Type" value={kind} onChange={setKind} options={[
                { value: 'all', label: withCount('All', allProducts.length) },
                { value: 'normal', label: withCount('Made', allProducts.filter((row) => row.main.kind !== 'kit').length) },
                { value: 'kit', label: withCount('Kits', allProducts.filter((row) => row.main.kind === 'kit').length) }
              ]} />
              {(search || kind !== 'all') && <button type="button" className="ghost small" onClick={clear}>Clear filters</button>}
              <span className={s.toolbarEnd} aria-live="polite">{products.length} {products.length === 1 ? 'product' : 'products'}</span>
            </div>
            {products.length === 0 ? (
              <div className="card"><EmptyState compact icon="search" title="No products match" line="Try another word or show every type." action={{ label: 'Clear filters', onClick: clear }} /></div>
            ) : (
            <div className="card table-wrap">
              <table>
                <thead><tr><th>Product</th><th className={s.hideSm}>Type</th><th>Batch</th><th className={s.hideSm}>Components</th><th className={s.hideSm}>Steps</th><th className={s.hideSm}>Versions</th></tr></thead>
                <tbody>
                  {products.map(({ itemId, versions, main }) => {
                    const stepCount = ops.filter((o) => o.bom_id === main.id).length;
                    const mins = ops.filter((o) => o.bom_id === main.id).reduce((sum, o) => sum + Number(o.minutes_per_unit) * main.output_qty + Number(o.setup_minutes), 0);
                    return (
                      <tr key={itemId} className={s.clickRow} onClick={() => setOpenBom(main.id)}>
                        <td className="wrap">
                          <div className={s.name}>
                            <button type="button" className="link" style={{ textAlign: 'left', fontWeight: 600 }} onClick={(e) => { e.stopPropagation(); setOpenBom(main.id); }}>{lookups.itemName(itemId)}</button>
                            <span className={main.active ? s.ref : s.late}>{main.active ? `Version ${main.version} in use` : 'No version in use'}</span>
                          </div>
                        </td>
                        <td className={s.hideSm}>{main.kind === 'kit' ? <span className="badge">Kit</span> : <span className="badge scheduled">Made</span>}</td>
                        <td>{qty(main.output_qty)} {lookups.item(itemId)?.unit || ''}</td>
                        <td className={`num ${s.hideSm}`}>{lines.filter((l) => l.bom_id === main.id).length}</td>
                        <td className={s.hideSm}>{stepCount ? `${stepCount} · ${minutes(mins)}` : <span className="muted">—</span>}</td>
                        <td className={`num ${s.hideSm}`}>{versions.length}</td>
                      </tr>
                    );
                  })}
                </tbody>
              </table>
            </div>
            )}
          </>
        )
      ) : !boms ? <SkeletonTable rows={3} columns={4} /> : ecos.length === 0 ? (
        <div className="card">
          <EmptyState icon="copy" title="No changes proposed"
            line="When a bill of materials is already in use, propose a change instead of editing it. An owner or admin approves it, then it becomes the next version."
            action={boms.length ? { label: 'Open a bill of materials', onClick: () => { setTab('boms'); setOpenBom((boms.find((b) => b.active) || boms[0]).id); } } : undefined} />
        </div>
      ) : (
        <>
        <div className={s.toolbar}>
          <Segmented label="Show changes" value={ecoShow} onChange={setEcoShow} options={[
            { value: 'open', label: withCount('To decide or apply', waiting) },
            { value: 'all', label: withCount('All', ecos.length) }
          ]} />
        </div>
        {shownEcos.length === 0 ? (
          <div className="card"><EmptyState compact tone="done" icon="inbox" title="Nothing waiting" line="Every proposed change has been decided and applied." action={{ label: 'Show all changes', onClick: () => setEcoShow('all') }} /></div>
        ) : (
        <div className="card table-wrap">
          <table>
            <thead><tr><th>Change</th><th className={s.hideSm}>Product</th><th>Status</th><th className={s.hideSm}>Proposed</th></tr></thead>
            <tbody>
              {shownEcos.map((row) => {
                const base = (boms || []).find((b) => b.id === row.bom_id);
                return (
                  <tr key={row.id} className={s.clickRow} onClick={() => setOpenEco(row.id)}>
                    <td className="wrap">
                      <div className={s.name}>
                        <button type="button" className="link" style={{ textAlign: 'left', fontWeight: 600 }} onClick={(e) => { e.stopPropagation(); setOpenEco(row.id); }}>{row.title}</button>
                        <span className={s.ref}>{ref('ECO', row.number)}</span>
                      </div>
                    </td>
                    <td className={`wrap ${s.hideSm}`}>{base ? `${lookups.itemName(base.item_id)} v${base.version}` : '—'}</td>
                    <td><Status map={ECO_STATUS} value={row.status} /></td>
                    <td className={s.hideSm}>{formatDate(row.proposed_at)}</td>
                  </tr>
                );
              })}
            </tbody>
          </table>
        </div>
        )}
        </>
      )}

      <Drawer open={!!bom} onClose={closeBom} width={600}
        title={bom ? lookups.itemName(bom.item_id) : ''}
        subtitle={bom ? `Version ${bom.version}${bom.active ? ' · in use' : ''} · one batch makes ${qty(bom.output_qty)}` : undefined}
        footer={bom && canEdit ? (
          <div className="row-actions" style={{ flexWrap: 'wrap', justifyContent: 'flex-start' }}>
            {!bom.active && <button type="button" className="primary" disabled={busy} aria-busy={busy || undefined} onClick={() => activate(bom.id)}>Use this version</button>}
            {!inUse(bom.id) && <button type="button" onClick={() => setForm({ mode: 'edit', source: source(bom) })}>Edit</button>}
            <button type="button" onClick={() => setForm({ mode: 'version', source: source(bom) })}>New version</button>
            {bom.kind === 'normal' && <button type="button" onClick={() => setForm({ mode: 'eco', source: { ...source(bom), bom_id: bom.id, id: undefined, title: '', reason: '' } })}>Propose a change</button>}
            {bom.kind === 'normal' && bom.active && <Link href={`/dashboard/manufacturing?item=${bom.item_id}&qty=${bom.output_qty}`} className="button ghost">Make a batch</Link>}
          </div>
        ) : undefined}>
        {bom && (
          <>
            <section className={s.drawerSection}>
              {!tree ? <SkeletonText lines={3} /> : (
                <div className={s.tiles}>
                  <div className={s.tile}><span className={s.tileLabel}>Each costs</span><span className={s.tileValue}>{money(tree.unit_cost)}</span><span className={s.tileNote}>{money(tree.total)} a batch</span></div>
                  <div className={s.tile}><span className={s.tileLabel}>Parts</span><span className={s.tileValue}>{money(tree.material)}</span><span className={s.tileNote}>Labour {money(tree.labour)}</span></div>
                </div>
              )}
              {bom.note && <p className="muted" style={{ margin: 0 }}>{bom.note}</p>}
              {inUse(bom.id) && <p className="muted" style={{ margin: 0 }}><Icon name="info" size={14} /> This version is used by orders or changes, so save edits as a new version or propose a change.</p>}
            </section>
            <section className={s.drawerSection}>
              <h3>Components</h3>
              {tree ? treeLines(tree.lines || []) : <SkeletonText lines={2} />}
            </section>
            {bom.kind === 'normal' && (
              <section className={s.drawerSection}>
                <h3>Work steps</h3>
                {!tree ? <SkeletonText lines={2} /> : !tree.operations?.length ? <p className="muted">No steps. Only parts are counted.</p> : (
                  <div className={s.tree}>
                    {tree.operations.map((op: any, n: number) => (
                      <div key={n} className={s.treeRow}>
                        <div className={s.name}><strong>{n + 1}. {op.name}</strong><small>{op.work_centre} · {qty(op.minutes_per_unit)} min each + {qty(op.setup_minutes)} min setup</small></div>
                        <span className="num">{minutes(op.minutes)} · {money(op.cost)}</span>
                      </div>
                    ))}
                  </div>
                )}
              </section>
            )}
            {versionsOf.length > 1 && (
              <section className={s.drawerSection}>
                <h3>Versions</h3>
                <div className={s.tree}>
                  {versionsOf.map((v) => (
                    <div key={v.id} className={s.treeRow}>
                      <div className={s.name}><strong>Version {v.version}</strong><small>{formatDate(v.created_at)}{v.note ? ` · ${v.note}` : ''}</small></div>
                      {v.id === bom.id ? <span className="badge active">{v.active ? 'In use' : 'Viewing'}</span> : (
                        <button type="button" className="small ghost" onClick={() => setOpenBom(v.id)}>{v.active ? 'In use' : 'View'}</button>
                      )}
                    </div>
                  ))}
                </div>
              </section>
            )}
          </>
        )}
      </Drawer>

      <Drawer open={!!eco} onClose={() => setOpenEco(null)} width={560}
        title={eco ? eco.title : ''}
        subtitle={eco ? `${ref('ECO', eco.number)} · ${ECO_STATUS[eco.status]?.[0] || eco.status}` : undefined}
        footer={eco && canEdit ? (
          <div className="row-actions" style={{ flexWrap: 'wrap', justifyContent: 'flex-start' }}>
            {eco.status === 'proposed' && isManager && <button type="button" className="primary" disabled={busy} aria-busy={busy || undefined} onClick={() => decide(true)}>Approve</button>}
            {eco.status === 'proposed' && isManager && <button type="button" className="danger" disabled={busy} aria-busy={busy || undefined} onClick={() => decide(false)}>Reject</button>}
            {eco.status === 'approved' && isManager && <button type="button" className="primary" disabled={busy} aria-busy={busy || undefined} onClick={apply}>Apply as new version</button>}
            {eco.status === 'proposed' && (
              <button type="button" onClick={() => {
                const base = (boms || []).find((b) => b.id === eco.bom_id);
                setForm({ mode: 'eco', source: { ...eco, item_id: base?.item_id, kind: base?.kind } });
              }}>Edit</button>
            )}
            {!isManager && ['proposed', 'approved'].includes(eco.status) && <span className="muted">An owner or admin decides on this.</span>}
          </div>
        ) : undefined}>
        {eco && (
          <>
            <section className={s.drawerSection}>
              <dl className={s.kv}>
                <dt>Product</dt><dd>{(() => { const base = (boms || []).find((b) => b.id === eco.bom_id); return base ? `${lookups.itemName(base.item_id)} · from version ${base.version}` : '—'; })()}</dd>
                <dt>Proposed</dt><dd>{formatDate(eco.proposed_at)}</dd>
                {eco.reason && <><dt>Why</dt><dd>{eco.reason}</dd></>}
                {eco.decided_at && <><dt>Decided</dt><dd>{formatDate(eco.decided_at)}{eco.decision_note ? ` · ${eco.decision_note}` : ''}</dd></>}
                {eco.new_bom_id && <><dt>Result</dt><dd><button type="button" className="link" onClick={() => { setOpenEco(null); setTab('boms'); setOpenBom(eco.new_bom_id); }}>Open the new version</button></dd></>}
              </dl>
            </section>
            <section className={s.drawerSection}>
              <h3>What changes</h3>
              {(() => {
                const changes = diff(eco);
                return changes.length ? (
                  <div className={s.diff}>{changes.map((c, n) => <span key={n} className={c.tone}>{c.text}</span>)}</div>
                ) : <p className="muted">Same parts and steps as the current version.</p>;
              })()}
            </section>
          </>
        )}
      </Drawer>

      {form && (
        <BomForm mode={form.mode} lookups={lookups} source={form.source}
          onClose={() => { setForm(null); if (router.query.new) router.replace('/dashboard/manufacturing/boms', undefined, { shallow: true }); }}
          onSaved={async (id) => {
            await load();
            if (form.mode === 'eco') { setOpenBom(null); setTab('changes'); setOpenEco(id); } else setOpenBom(id);
            if (openBom === id) rpc('mfg', 'bom_tree', { p_bom: id }).then(setTree).catch(() => undefined);
          }} />
      )}
    </div>
  );
}
