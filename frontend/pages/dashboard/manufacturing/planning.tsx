import Link from 'next/link';
import { useRouter } from 'next/router';
import { FormEvent, useEffect, useMemo, useState } from 'react';
import AppShell, { useAccount } from '@/components/AppShell';
import ErrorNotice from '@/components/ErrorNotice';
import Drawer from '@/components/Drawer';
import EmptyState from '@/components/EmptyState';
import Icon from '@/components/Icon';
import Modal from '@/components/Modal';
import ManufacturingNav from '@/components/ManufacturingNav';
import { Attention, addDays, qty, withCount } from '@/components/MfgKit';
import Segmented from '@/components/ui/Segmented';
import { SkeletonStats, SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { formatDate } from '@/lib/api';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import s from '@/styles/manufacturing.module.css';

export default function ManufacturingPlanning() {
  return <AppShell><PlanningApp /></AppShell>;
}

const SOURCE: Record<string, string> = {
  quote: 'Accepted quote', sent_quote: 'Sent quote', invoice: 'Draft invoice', mo: 'Manufacturing order', po: 'Purchase order', bill: 'Draft bill'
};

type Plan = {
  item: any;
  demand: number;
  incoming: number;
  projected: number;
  events: { date: string; qty: number; source: string; ref: string; balance: number }[];
  shortOn: string | null;
  suggest: number;
  how: 'make' | 'buy';
  startBy: string | null;
};

// Walks each item's demand and supply by date, from what is on hand today
function buildPlans(inputs: any): Plan[] {
  if (!inputs) return [];
  const made = new Set((inputs.boms || []).filter((b: any) => b.kind === 'normal').map((b: any) => b.item_id));
  return (inputs.items || []).map((item: any) => {
    const raw = [
      ...(inputs.demand || []).filter((d: any) => d.item_id === item.id).map((d: any) => ({ date: d.date || inputs.today, qty: -Number(d.quantity), source: d.source, ref: d.ref })),
      ...(inputs.incoming || []).filter((d: any) => d.item_id === item.id).map((d: any) => ({ date: d.date || inputs.today, qty: Number(d.quantity), source: d.source, ref: d.ref }))
    ].sort((a, b) => a.date.localeCompare(b.date) || b.qty - a.qty);
    let balance = Number(item.on_hand || 0);
    let shortOn: string | null = null;
    const events = raw.map((e) => {
      balance += e.qty;
      if (balance < 0 && !shortOn) shortOn = e.date;
      return { ...e, balance };
    });
    const demand = raw.filter((e) => e.qty < 0).reduce((sum, e) => sum - e.qty, 0);
    const incoming = raw.filter((e) => e.qty > 0).reduce((sum, e) => sum + e.qty, 0);
    const projected = Number(item.on_hand || 0) + incoming - demand;
    const floor = Math.max(Number(item.reorder_level || 0), 0);
    let suggest = 0;
    if (projected < floor || projected < 0) {
      const target = Math.max(Number(item.reorder_to || 0), floor, 0);
      const batch = Math.max(1, Number(item.min_batch || 1));
      suggest = Math.max(batch, Math.ceil((target - projected) / batch) * batch);
    }
    const needBy = shortOn || (suggest ? inputs.today : null);
    const startBy = needBy ? addDays(needBy < inputs.today ? inputs.today : needBy, -Number(item.lead_days || 0)) : null;
    return { item, demand, incoming, projected, events, shortOn, suggest, how: made.has(item.id) ? 'make' : 'buy', startBy };
  });
}

function PlanningApp() {
  const router = useRouter();
  const canEdit = useAccount()?.canEdit;
  const [inputs, setInputs] = useState<any>(null);
  const [error, setError] = useState('');
  const [includeSent, setIncludeSent] = useState(false);
  const [show, setShow] = useState<'act' | 'activity' | 'all'>('activity');
  const [search, setSearch] = useState('');
  const [reloading, setReloading] = useState(false);
  const [openId, setOpenId] = useState<string | null>(null);
  const [settings, setSettings] = useState<any>(null);

  const load = async (sent = includeSent) => {
    setReloading(true);
    try {
      setInputs(await rpc('mfg', 'mrp_inputs', { p_include_sent: sent }));
      setError('');
    } catch (err: any) {
      setError(err.message);
    } finally {
      setReloading(false);
    }
  };

  useEffect(() => {
    load(includeSent);
  }, [includeSent]);

  const plans = useMemo(() => buildPlans(inputs), [inputs]);
  const active = (p: Plan) => p.suggest > 0 || p.demand > 0 || p.incoming > 0;
  const words = search.trim().toLowerCase();
  const shown = plans
    .filter((p) => show === 'all' || (show === 'act' ? p.suggest > 0 : active(p)))
    .filter((p) => !words || `${p.item.name} ${p.item.sku || ''}`.toLowerCase().includes(words))
    .sort((a, b) => (b.suggest > 0 ? 1 : 0) - (a.suggest > 0 ? 1 : 0) || (a.startBy || '9999').localeCompare(b.startBy || '9999') || a.item.name.localeCompare(b.item.name));
  const toAct = plans.filter((p) => p.suggest > 0);
  const toMake = toAct.filter((p) => p.how === 'make');
  const toBuy = toAct.filter((p) => p.how === 'buy');
  const urgent = toAct.filter((p) => p.startBy && inputs && p.startBy <= inputs.today);
  const open = plans.find((p) => p.item.id === openId);
  const clear = () => { setSearch(''); setShow('activity'); };

  return (
    <div className={`stack ${s.page}`}>
      <ManufacturingNav />
      <div className="page-head">
        <div>
          <h1>Planning</h1>
          <p className="muted">What you will run short of, and when. It weighs open quotes, draft invoices and orders against stock and what is already coming in.</p>
        </div>
        <div className={s.heroActions}>
          <button type="button" disabled={reloading} aria-busy={reloading || undefined} onClick={() => load()}><Icon name="today" size={16} /> {reloading ? 'Planning…' : 'Plan again'}</button>
          {canEdit && <button className="primary" onClick={() => router.push('/dashboard/manufacturing?new=1')}><Icon name="plus" size={16} /> New order</button>}
        </div>
      </div>

      <ErrorNotice message={error} onRetry={() => load()} />
      <p className="sr-only" role="status" aria-live="polite">{shown.length} {shown.length === 1 ? 'plan' : 'plans'} shown</p>

      {inputs && (
        <Attention tone="danger" title="Start today" items={urgent.map((p) => ({
          key: p.item.id, tag: p.how === 'make' ? 'Make' : 'Buy',
          text: <>{qty(p.suggest)} × {p.item.name}{p.shortOn ? ` · runs out ${formatDate(p.shortOn)}` : ' · below minimum'}</>,
          href: p.how === 'make' ? `/dashboard/manufacturing?item=${p.item.id}&qty=${p.suggest}${p.shortOn ? `&due=${p.shortOn < inputs.today ? inputs.today : p.shortOn}` : ''}` : '/dashboard/inventory/reorder',
          action: p.how === 'make' ? 'Make now' : 'Reorder'
        }))} />
      )}

      {!inputs ? (error ? null : <SkeletonStats count={4} />) : (
        <div className={s.tiles}>
          <div className={`${s.tile} ${urgent.length ? s.tileBad : toAct.length ? s.tileWarn : s.tileGood}`}>
            <span className={s.tileLabel}><Icon name="warn" size={15} /> Needs action</span>
            <span className={s.tileValue}>{toAct.length}</span>
            <span className={s.tileNote}>{urgent.length ? <span className={s.late}>{urgent.length} should start today</span> : toAct.length ? 'Nothing urgent yet' : 'Stock covers everything'}</span>
          </div>
          <div className={s.tile}>
            <span className={s.tileLabel}><Icon name="inventory" size={15} /> To make</span>
            <span className={s.tileValue}>{toMake.length}</span>
            <span className={s.tileNote}>{qty(toMake.reduce((sum, p) => sum + p.suggest, 0))} units</span>
          </div>
          <div className={s.tile}>
            <span className={s.tileLabel}><Icon name="bank" size={15} /> To buy</span>
            <span className={s.tileValue}>{toBuy.length}</span>
            <span className={s.tileNote}>{qty(toBuy.reduce((sum, p) => sum + p.suggest, 0))} units</span>
          </div>
          <div className={s.tile}>
            <span className={s.tileLabel}><Icon name="clock" size={15} /> Looking at</span>
            <span className={s.tileValue}>{(inputs.demand || []).length + (inputs.incoming || []).length}</span>
            <span className={s.tileNote}>Demand and supply lines</span>
          </div>
        </div>
      )}

      <div className={s.toolbar}>
        <input type="search" aria-label="Search items" placeholder="Search items or SKU" value={search} onChange={(e) => setSearch(e.target.value)} />
        <Segmented label="Show items" value={show} onChange={setShow} options={[
          { value: 'act', label: withCount('Needs action', toAct.length) },
          { value: 'activity', label: withCount('With activity', plans.filter(active).length) },
          { value: 'all', label: withCount('All', plans.length) }
        ]} />
        {(search || show !== 'activity') && <button type="button" className="ghost small" onClick={clear}>Clear filters</button>}
        <label className={s.check} style={{ fontSize: 'var(--text-sm)' }}>
          <input type="checkbox" checked={includeSent} onChange={(e) => setIncludeSent(e.target.checked)} /> Count quotes not yet accepted
        </label>
      </div>

      {!inputs ? (error ? null : <SkeletonTable rows={5} columns={6} />) : (inputs.items || []).length === 0 ? (
        <div className="card"><EmptyState icon="inventory" title="No stock items" line="Planning works from your stock list. Add items in Inventory first." action={{ label: 'Open inventory', href: '/dashboard/inventory' }} /></div>
      ) : shown.length === 0 ? (
        search ? <div className="card"><EmptyState compact icon="search" title="No items match" line="Try another word." action={{ label: 'Clear filters', onClick: clear }} /></div>
          : <div className="card"><EmptyState tone="done" icon="check" title="Nothing to plan" line="No open quotes, invoices or orders need stock right now." action={{ label: 'Show all items', onClick: () => setShow('all') }} /></div>
      ) : (
        <div className="card table-wrap">
          <table>
            <thead><tr><th>Item</th><th className={`num ${s.hideSm}`}>On hand</th><th className={`num ${s.hideSm}`}>Needed</th><th className={`num ${s.hideSm}`}>Coming in</th><th className="num">Ends at</th><th>Suggestion</th><th><span className="sr-only">Actions</span></th></tr></thead>
            <tbody>
              {shown.map((p) => {
                const late = p.startBy && inputs && p.startBy <= inputs.today;
                return (
                  <tr key={p.item.id} className={s.clickRow} onClick={(e) => { if (!(e.target as HTMLElement).closest('a,button')) setOpenId(p.item.id); }}>
                    <td className="wrap">
                      <div className={s.name}>
                        <button type="button" className="link" style={{ textAlign: 'left', fontWeight: 600 }} onClick={() => setOpenId(p.item.id)}>{p.item.name}</button>
                        <span className={s.ref}>{p.item.sku}{p.item.lead_days ? ` · ${p.item.lead_days} days lead time` : ''}{Number(p.item.min_batch) > 1 ? ` · batches of ${p.item.min_batch}` : ''}</span>
                      </div>
                    </td>
                    <td className={`num ${s.hideSm}`}>{qty(p.item.on_hand)}</td>
                    <td className={`num ${s.hideSm}`}>{p.demand ? qty(p.demand) : <span className="muted">—</span>}</td>
                    <td className={`num ${s.hideSm}`}>{p.incoming ? qty(p.incoming) : <span className="muted">—</span>}</td>
                    <td className="num"><span className={p.projected < 0 ? s.bad : p.projected < Number(p.item.reorder_level || 0) ? s.late : s.good}>{qty(p.projected)}</span></td>
                    <td className="wrap">
                      {p.suggest > 0 ? (
                        <div className={s.name}>
                          <strong className={late ? s.late : ''}>{p.how === 'make' ? 'Make' : 'Buy'} {qty(p.suggest)}</strong>
                          <span className={s.ref}>{late ? 'Start now' : `Start by ${formatDate(p.startBy)}`}{p.shortOn ? ` · runs out ${formatDate(p.shortOn)}` : ' · below minimum'}</span>
                        </div>
                      ) : <span className={s.good}>Covered</span>}
                    </td>
                    <td>
                      <div className="row-actions">
                        {p.suggest > 0 && canEdit && (p.how === 'make'
                          ? <Link href={`/dashboard/manufacturing?item=${p.item.id}&qty=${p.suggest}${p.shortOn ? `&due=${p.shortOn < inputs.today ? inputs.today : p.shortOn}` : ''}`} className="button" aria-label={`Make ${qty(p.suggest)} ${p.item.name}`}>Make</Link>
                          : <Link href="/dashboard/inventory/reorder" className="button" aria-label={`Buy ${qty(p.suggest)} ${p.item.name}`}>Buy</Link>)}
                        {canEdit && <button type="button" className="ghost" aria-label={`Planning settings for ${p.item.name}`} onClick={() => setSettings(p.item)}>Settings</button>}
                      </div>
                    </td>
                  </tr>
                );
              })}
            </tbody>
          </table>
        </div>
      )}

      <Drawer open={!!open} onClose={() => setOpenId(null)} width={560}
        title={open ? open.item.name : ''}
        subtitle={open ? `${qty(open.item.on_hand)} ${open.item.unit || ''} on hand today` : undefined}>
        {open && (
          <section className={s.drawerSection}>
            <h3>Stock over time</h3>
            {open.events.length === 0 ? <p className="muted">Nothing coming in or going out.</p> : (
              <div className={s.tree}>
                <div className={s.treeRow}><div className={s.name}><strong>Today</strong><small>On hand</small></div><span className="num">{qty(open.item.on_hand)}</span></div>
                {open.events.map((e, n) => (
                  <div key={n} className={s.treeRow}>
                    <div className={s.name}>
                      <strong>{formatDate(e.date)} · <span className={e.qty < 0 ? s.bad : s.good}>{e.qty > 0 ? '+' : ''}{qty(e.qty)}</span></strong>
                      <small>{SOURCE[e.source] || e.source}{e.ref ? ` ${e.ref}` : ''}</small>
                    </div>
                    <span className={`num ${e.balance < 0 ? s.bad : ''}`}>{qty(e.balance)}</span>
                  </div>
                ))}
              </div>
            )}
          </section>
        )}
      </Drawer>

      {settings && <SettingsForm item={settings} onClose={() => setSettings(null)} onSaved={() => load()} />}
    </div>
  );
}

function SettingsForm({ item, onClose, onSaved }: { item: any; onClose: () => void; onSaved: () => void }) {
  const [lead, setLead] = useState(String(item.lead_days ?? 0));
  const [batch, setBatch] = useState(String(item.min_batch ?? 1));
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const submit = (event: FormEvent) => {
    event.preventDefault();
    return run(async () => {
      try {
        await rpc('mfg', 'save_item_settings', { p_item: item.id, p_data: { lead_days: lead, min_batch: batch } });
        toast.success('Planning settings saved', { detail: item.name });
        await onSaved();
        onClose();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };
  return (
    <Modal title={`Planning · ${item.name}`} onClose={onClose}>
      <form onSubmit={submit}>
        <div className="form-grid">
          <label>Lead time (days)<input type="number" min="0" max="365" step="1" inputMode="numeric" value={lead} onChange={(e) => setLead(e.target.value)} /></label>
          <label>Smallest batch<input type="number" min="1" max="1000000" step="1" inputMode="numeric" value={batch} onChange={(e) => setBatch(e.target.value)} /></label>
        </div>
        <p className="muted">Lead time is how long it takes to make or receive it, so planning tells you to start that many days early. Suggestions are rounded up to the smallest batch.</p>
        <ErrorNotice message={error} />
        <div className="form-actions">
          <button disabled={busy} aria-busy={busy || undefined} className="primary">{busy ? 'Saving…' : 'Save'}</button>
          <button type="button" onClick={onClose}>Cancel</button>
        </div>
      </form>
    </Modal>
  );
}
