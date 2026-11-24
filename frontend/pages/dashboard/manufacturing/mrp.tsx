import Link from 'next/link';
import { useEffect, useMemo, useState } from 'react';
import AppShell, { useAccount } from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import Icon from '@/components/Icon';
import ManufacturingNav from '@/components/ManufacturingNav';
import { qty, withCount } from '@/components/MfgKit';
import Segmented from '@/components/ui/Segmented';
import { SkeletonStats, SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { formatDate, money } from '@/lib/api';
import { rows, rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import s from '@/styles/manufacturing.module.css';

export default function MrpRun() {
  return <AppShell><MrpApp /></AppShell>;
}

// Server-side MRP: explodes planned makes through every BOM level so component
// demand from planned (not yet created) orders is counted, then releases chosen
// suggestions as draft manufacturing orders and purchase orders.
function MrpApp() {
  const canEdit = !!useAccount()?.canEdit;
  const [run, setRun] = useState<any>(null);
  const [error, setError] = useState('');
  const [includeSent, setIncludeSent] = useState(false);
  const [show, setShow] = useState<'planned' | 'all'>('planned');
  const [picked, setPicked] = useState<Record<string, boolean>>({});
  const [edits, setEdits] = useState<Record<string, { quantity?: string; vendor_id?: string; unit_price?: string }>>({});
  const [vendors, setVendors] = useState<any[]>([]);
  const [released, setReleased] = useState<any>(null);
  const submit = useSubmit();

  const load = async (sent = includeSent) => {
    try {
      const r = await rpc('mfg', 'mrp_run', { p_include_sent: sent });
      setRun(r);
      setPicked(Object.fromEntries((r.suggestions || []).filter((x: any) => x.planned > 0).map((x: any) => [x.item_id, true])));
      setEdits({});
      setError('');
    } catch (err: any) { setError(err.message); }
  };
  useEffect(() => { load(includeSent); }, [includeSent]);
  useEffect(() => {
    rows('accounting', 'vendors', (q: any) => q.order('name')).then(setVendors).catch(() => setVendors([]));
  }, []);

  const all: any[] = run?.suggestions || [];
  const planned = all.filter((x) => x.planned > 0);
  const shown = show === 'planned' ? planned : all;
  const chosen = planned.filter((x) => picked[x.item_id]);
  const line = (x: any) => ({ ...x, ...(edits[x.item_id] || {}) });
  const value = useMemo(() => chosen.reduce((sum, x) => {
    const l = line(x);
    return sum + Number(l.quantity ?? x.planned) * Number(l.unit_price ?? x.unit_cost ?? 0);
  }, 0), [chosen, edits]);
  const setEdit = (id: string, patch: any) => setEdits((e) => ({ ...e, [id]: { ...(e[id] || {}), ...patch } }));

  const release = () => submit.run(async () => {
    const lines = chosen.map((x) => {
      const l = line(x);
      return { how: x.how, item_id: x.item_id, quantity: String(l.quantity ?? x.planned), need_by: x.need_by,
        vendor_id: l.vendor_id ?? x.vendor_id ?? '', unit_price: String(l.unit_price ?? x.unit_cost ?? 0) };
    });
    try {
      const r = await rpc('mfg', 'mrp_release', { p_lines: lines });
      setReleased(r);
      toast.success(`Created ${r.orders.length} manufacturing ${r.orders.length === 1 ? 'order' : 'orders'} and ${r.purchase_orders.length} purchase ${r.purchase_orders.length === 1 ? 'order' : 'orders'}`, { detail: 'All are drafts. Confirm them when ready.' });
      await load();
    } catch (err: any) { toast.error(err.message); }
  });

  return (
    <div className={`stack ${s.page}`}>
      <ManufacturingNav />
      <div className="page-head">
        <div>
          <h1>MRP run</h1>
          <p className="muted">Explodes every bill of materials level by level. What you plan to make creates demand for its parts, so sub-assemblies and raw materials are planned too.</p>
        </div>
        <div className={s.heroActions}>
          <Link href="/dashboard/manufacturing/planning" className="button">Item timeline</Link>
          <button type="button" onClick={() => load()}><Icon name="today" size={16} /> Run again</button>
        </div>
      </div>
      <ErrorNotice message={error} onRetry={() => load()} />

      {released && (
        <div className="card" role="status">
          <strong>Released.</strong>{' '}
          {released.orders.map((o: any) => <Link key={o.order_id} href={`/dashboard/manufacturing/orders/${o.order_id}`} style={{ marginRight: 8 }}>{o.ref}</Link>)}
          {released.purchase_orders.map((p: any) => <span key={p.id} style={{ marginRight: 8 }}>{p.po_number} ({p.vendor})</span>)}
          <button type="button" className="ghost small" onClick={() => setReleased(null)}>Dismiss</button>
        </div>
      )}

      {!run ? (error ? null : <SkeletonStats count={3} />) : (
        <div className={s.tiles}>
          <div className={`${s.tile} ${planned.length ? s.tileWarn : s.tileGood}`}>
            <span className={s.tileLabel}><Icon name="warn" size={15} /> Planned lines</span>
            <span className={s.tileValue}>{planned.length}</span>
            <span className={s.tileNote}>{planned.filter((x) => x.how === 'make').length} make · {planned.filter((x) => x.how === 'buy').length} buy</span>
          </div>
          <div className={s.tile}>
            <span className={s.tileLabel}><Icon name="inventory" size={15} /> BOM levels</span>
            <span className={s.tileValue}>{Number(run.levels) + 1}</span>
            <span className={s.tileNote}>Finished goods down to raw materials</span>
          </div>
          <div className={s.tile}>
            <span className={s.tileLabel}><Icon name="money" size={15} /> Selected value</span>
            <span className={s.tileValue}>{money(value)}</span>
            <span className={s.tileNote}>{chosen.length} chosen, at average cost</span>
          </div>
        </div>
      )}

      <div className={s.toolbar}>
        <Segmented label="Show" value={show} onChange={setShow} options={[
          { value: 'planned', label: withCount('Planned', planned.length) },
          { value: 'all', label: withCount('Everything with demand', all.length) }
        ]} />
        <label className={s.check} style={{ fontSize: 'var(--text-sm)' }}>
          <input type="checkbox" checked={includeSent} onChange={(e) => setIncludeSent(e.target.checked)} /> Count quotes not yet accepted
        </label>
        {canEdit && <button type="button" className="primary" style={{ marginLeft: 'auto' }} disabled={submit.busy || chosen.length === 0} onClick={release}>
          Release {chosen.length} {chosen.length === 1 ? 'suggestion' : 'suggestions'}
        </button>}
      </div>

      {!run ? (error ? null : <SkeletonTable rows={5} columns={7} />) : shown.length === 0 ? (
        <div className="card"><EmptyState tone="done" icon="check" title="Nothing to plan" line="Stock and open orders cover all demand, at every BOM level." action={show === 'planned' ? { label: 'Show everything', onClick: () => setShow('all') } : undefined} /></div>
      ) : (
        <div className="card table-wrap">
          <table>
            <thead><tr><th><span className="sr-only">Pick</span></th><th>Item</th><th className="num">Level</th><th className={`num ${s.hideSm}`}>On hand + coming</th><th className={`num ${s.hideSm}`}>Orders need</th><th className={`num ${s.hideSm}`}>Parents need</th><th>Plan</th><th>Supplier / price</th><th>Start by</th></tr></thead>
            <tbody>
              {shown.map((x) => {
                const l = line(x);
                const late = x.start_by <= run.today;
                return (
                  <tr key={x.item_id}>
                    <td>{x.planned > 0 && <input type="checkbox" aria-label={`Release ${x.name}`} checked={!!picked[x.item_id]} onChange={(e) => setPicked((p) => ({ ...p, [x.item_id]: e.target.checked }))} disabled={!canEdit} />}</td>
                    <td className="wrap">
                      <div className={s.name}>
                        <strong>{x.name}</strong>
                        <span className={s.ref}>{x.sku}{(x.parents || []).length ? ` · for ${(x.parents || []).map((p: any) => `${qty(p.qty)} → ${p.name}`).join(', ')}` : ''}</span>
                      </div>
                    </td>
                    <td className="num">{x.level}</td>
                    <td className={`num ${s.hideSm}`}>{qty(x.on_hand)}{Number(x.incoming) ? ` + ${qty(x.incoming)}` : ''}</td>
                    <td className={`num ${s.hideSm}`}>{Number(x.gross) ? qty(x.gross) : <span className="muted">—</span>}</td>
                    <td className={`num ${s.hideSm}`}>{Number(x.dependent) ? qty(x.dependent) : <span className="muted">—</span>}</td>
                    <td>
                      {x.planned > 0 ? (
                        <div style={{ display: 'flex', gap: 6, alignItems: 'center' }}>
                          <strong>{x.how === 'make' ? 'Make' : 'Buy'}</strong>
                          <input type="number" min={1} step={1} aria-label={`Quantity for ${x.name}`} value={l.quantity ?? String(x.planned)} onChange={(e) => setEdit(x.item_id, { quantity: e.target.value })} style={{ width: 90 }} disabled={!canEdit} />
                        </div>
                      ) : <span className={s.good}>Covered</span>}
                    </td>
                    <td>
                      {x.planned > 0 && x.how === 'buy' ? (
                        <div style={{ display: 'flex', gap: 6 }}>
                          <select aria-label={`Supplier for ${x.name}`} value={l.vendor_id ?? x.vendor_id ?? ''} onChange={(e) => setEdit(x.item_id, { vendor_id: e.target.value })} disabled={!canEdit}>
                            <option value="">Choose supplier</option>
                            {vendors.map((v) => <option key={v.id} value={v.id}>{v.name}</option>)}
                          </select>
                          <input type="number" min={0} step="0.01" aria-label={`Unit price for ${x.name}`} value={l.unit_price ?? String(x.unit_cost ?? 0)} onChange={(e) => setEdit(x.item_id, { unit_price: e.target.value })} style={{ width: 90 }} disabled={!canEdit} />
                        </div>
                      ) : x.planned > 0 ? <span className="muted">Draft manufacturing order</span> : null}
                    </td>
                    <td>{x.planned > 0 ? <span className={late ? s.late : ''}>{late ? 'Now' : formatDate(x.start_by)}</span> : null}<div className="muted" style={{ fontSize: 12 }}>need {formatDate(x.need_by)}</div></td>
                  </tr>
                );
              })}
            </tbody>
          </table>
        </div>
      )}
    </div>
  );
}
