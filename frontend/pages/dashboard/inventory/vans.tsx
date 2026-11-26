import Link from 'next/link';
import { FormEvent, useEffect, useState } from 'react';
import { PageHead } from '@/components/AccountingKit';
import AppShell from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import InventoryNav, { Attention, SearchBox } from '@/components/InventoryNav';
import Stat from '@/components/ui/Stat';
import { BarChart } from '@/components/ui/DataViz';
import styles from '@/styles/inventory.module.css';
import Modal from '@/components/Modal';
import { inv, useRpc } from '@/components/RetailKit';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { formatDate, money } from '@/lib/api';
import useSubmit from '@/lib/useSubmit';

export default function Vans() {
  return <AppShell><VansApp /></AppShell>;
}

type Line = { item_id: string; quantity: string; unit_price?: string };

function VansApp() {
  const { data, error, reload } = useRpc<any>('inventory', 'vans_overview');
  const [editing, setEditing] = useState<any>(null);
  const [action, setAction] = useState<{ kind: 'load' | 'unload' | 'sell'; van: any } | null>(null);
  const [scheme, setScheme] = useState<any>(null);
  const [tab, setTab] = useState<'vans' | 'schemes'>('vans');
  const [search, setSearch] = useState('');
  const vans: any[] = data?.vans || [];
  const q = search.trim().toLowerCase();
  const shownVans = vans.filter((v) => !q || `${v.name} ${v.plate || ''} ${v.rep || ''}`.toLowerCase().includes(q));
  const emptyVans = vans.filter((v) => v.active && !v.stock.length);
  const soldToday = vans.reduce((sum, v) => sum + Number(v.sales_today || 0), 0);
  const onBoard = vans.reduce((sum, v) => sum + Number(v.value || 0), 0);

  const done = async (message?: string, detail?: string) => {
    setAction(null);
    setEditing(null);
    setScheme(null);
    if (message) toast.success(message, { detail });
    await reload();
  };

  return (
    <div className={`stack ${styles.screen}`}>
      <PageHead title="Van sales" line="Each van is a stock location. Load it from the warehouse, sell and invoice straight off it on the road, then unload what's left.">
        {data?.is_manager && (tab === 'vans'
          ? <button type="button" className="primary" onClick={() => setEditing({})}>Add a van</button>
          : <button type="button" className="primary" onClick={() => setScheme({})}>Add a scheme</button>)}
      </PageHead>
      <InventoryNav />
      <ErrorNotice title="Could not load vans" message={error} onRetry={reload} />
      <p className="sr-only" role="status" aria-live="polite">{data ? `${shownVans.length} ${shownVans.length === 1 ? 'van' : 'vans'} shown` : 'Loading vans'}</p>
      <div className="tabs" role="tablist" aria-label="Van sales">
        <button role="tab" aria-selected={tab === 'vans'} className={tab === 'vans' ? 'active' : ''} onClick={() => setTab('vans')}>Vans and van stock</button>
        <button role="tab" aria-selected={tab === 'schemes'} className={tab === 'schemes' ? 'active' : ''} onClick={() => setTab('schemes')}>Schemes and free goods</button>
      </div>

      {!data ? <SkeletonTable rows={4} columns={4} /> : tab === 'schemes' ? (
        <Schemes data={data} onEdit={setScheme} />
      ) : data.vans.length === 0 ? (
        <EmptyState icon="inventory" title="No vans yet" line="Add a van for each rep. It becomes a stock location you can load, sell from and unload."
          action={data.is_manager ? { label: 'Add a van', onClick: () => setEditing({}) } : undefined} />
      ) : (
        <>
          <Attention clear="Every active van has stock on board." points={[
            emptyVans.length > 0 && { label: `${emptyVans.map((v) => v.name).join(', ')} ${emptyVans.length === 1 ? 'is' : 'are'} empty. Load before the next route.` }
          ]} />
          <div className={styles.statRow}>
            <Stat label="Sold off vans today" value={money(soldToday)} tone={soldToday > 0 ? 'good' : undefined} note={`${vans.filter((v) => Number(v.sales_today) > 0).length} of ${vans.length} vans selling`} />
            <Stat label="Stock on board" value={money(onBoard)} note={`${vans.reduce((n, v) => n + Number(v.units || 0), 0)} units at cost`} />
            <Stat label="Vans" value={vans.filter((v) => v.active).length} note={`${emptyVans.length} empty`} />
          </div>
          {vans.length > 1 && (
            <section className="card">
              <BarChart label="Sold today by van" rows={vans.map((v) => ({ key: v.id, label: v.name, value: Number(v.sales_today || 0) }))}
                fmt={(n) => money(n)} summary={<><b>{money(soldToday)}</b> sold off vans today</>} />
            </section>
          )}
          <SearchBox value={search} onChange={setSearch} label="Search vans" placeholder="Van, plate or rep" />
          {shownVans.length === 0 && (
            <div className="card"><EmptyState compact icon="search" title="No vans match" line="Try another name." action={{ label: 'Clear filters', onClick: () => setSearch('') }} /></div>
          )}
          {shownVans.length > 0 && <section className="card">
            <h2 style={{ marginTop: 0 }}>Van stock report</h2>
            <div className="table-wrap">
              <table>
                <thead><tr><th>Van</th><th className={styles.hideSm}>Rep</th><th className={`num ${styles.hideSm}`}>Units on board</th><th className="num">Stock value</th><th className="num">Sold today</th></tr></thead>
                <tbody>
                  {shownVans.map((v: any) => (
                    <tr key={v.id}>
                      <td>{v.name}{v.plate && <span className="muted small"> {v.plate}</span>}{!v.active && <span className="badge draft" style={{ marginLeft: 6 }}>Retired</span>}</td>
                      <td className={styles.hideSm}>{v.rep || <span className="muted">Anyone</span>}</td>
                      <td className={`num ${styles.hideSm}`}>{v.units}</td><td className="num">{money(v.value)}</td><td className="num">{money(v.sales_today)}</td>
                    </tr>
                  ))}
                </tbody>
              </table>
            </div>
          </section>}
          {shownVans.map((v: any) => (
            <section key={v.id} className="card">
              <div style={{ display: 'flex', justifyContent: 'space-between', gap: 8, flexWrap: 'wrap', alignItems: 'center' }}>
                <h2 style={{ margin: 0 }}>{v.name}</h2>
                <div style={{ display: 'flex', gap: 6, flexWrap: 'wrap' }}>
                  {v.mine && v.active && <button type="button" className="primary small" onClick={() => setAction({ kind: 'sell', van: v })} disabled={!v.stock.length}>Sell from van</button>}
                  {v.mine && v.active && <button type="button" className="small" aria-label={`Load ${v.name}`} onClick={() => setAction({ kind: 'load', van: v })}>Load</button>}
                  {v.mine && <button type="button" className="small" aria-label={`Unload ${v.name}`} onClick={() => setAction({ kind: 'unload', van: v })} disabled={!v.stock.length}>Unload</button>}
                  {data.is_manager && <button type="button" className="small ghost" aria-label={`Edit ${v.name}`} onClick={() => setEditing(v)}>Edit</button>}
                </div>
              </div>
              {v.stock.length === 0 ? <EmptyState compact icon="inventory" title="The van is empty" line="Load it from the warehouse before the next route." action={v.mine && v.active ? { label: 'Load', onClick: () => setAction({ kind: 'load', van: v }) } : undefined} /> : (
                <div className="table-wrap">
                  <table>
                    <thead><tr><th>Item</th><th className="num">On board</th><th className={`num ${styles.hideSm}`}>Price</th><th className="num">Value at cost</th></tr></thead>
                    <tbody>
                      {v.stock.map((s: any) => (
                        <tr key={s.item_id}><td className="wrap">{s.name}<span className="muted small"> {s.sku}</span></td><td className="num">{s.quantity} <span className="muted">{s.unit}</span></td><td className={`num ${styles.hideSm}`}>{money(s.price)}</td><td className="num">{money(s.value)}</td></tr>
                      ))}
                    </tbody>
                  </table>
                </div>
              )}
              {v.recent.length > 0 && (
                <p className="small muted" style={{ marginBottom: 0 }}>
                  Lately: {v.recent.map((r: any, i: number) => (
                    <span key={i}>{i > 0 && ' · '}{r.kind === 'sale'
                      ? <><Link href={`/dashboard/accounting/invoice/${r.invoice_id}`}>{r.ref}</Link> to {r.who} {money(r.amount)}</>
                      : <>{r.kind === 'load' ? 'Loaded' : 'Unloaded'} {r.amount} units</>} ({formatDate(r.at)})</span>
                  ))}
                </p>
              )}
            </section>
          ))}
        </>
      )}

      {editing && <VanForm van={editing} data={data} onClose={() => setEditing(null)} onDone={done} />}
      {action && action.kind !== 'sell' && <MoveForm kind={action.kind} van={action.van} data={data} onClose={() => setAction(null)} onDone={done} />}
      {action && action.kind === 'sell' && <SellForm van={action.van} data={data} onClose={() => setAction(null)} onDone={done} />}
      {scheme && <SchemeForm scheme={scheme} data={data} onClose={() => setScheme(null)} onDone={done} />}
    </div>
  );
}

function VanForm({ van, data, onClose, onDone }: { van: any; data: any; onClose: () => void; onDone: (m: string, d?: string) => void }) {
  const [form, setForm] = useState({ name: van.name || '', plate: van.plate || '', rep_user_id: van.rep_user_id || '', home_location_id: van.home_location_id || '', active: van.active ?? true });
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const submit = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      try {
        await inv('save_van', { p_id: van.id || null, p_data: form });
        onDone(van.id ? 'Van saved' : 'Van added', form.name);
      } catch (err: any) {
        setError(err.message);
      }
    });
  };
  return (
    <Modal title={van.id ? `Edit ${van.name}` : 'Add a van'} onClose={onClose}>
      <form onSubmit={submit}>
        <label>Name<input required maxLength={80} placeholder="e.g. North route" value={form.name} onChange={(e) => setForm({ ...form, name: e.target.value })} /></label>
        <label>Number plate<input maxLength={20} value={form.plate} onChange={(e) => setForm({ ...form, plate: e.target.value })} /></label>
        <label>Rep
          <select value={form.rep_user_id} onChange={(e) => setForm({ ...form, rep_user_id: e.target.value })}>
            <option value="">Anyone on the team</option>
            {data.team.map((m: any) => <option key={m.id} value={m.id}>{m.name}</option>)}
          </select>
        </label>
        <label>Loads from and unloads to
          <select value={form.home_location_id} onChange={(e) => setForm({ ...form, home_location_id: e.target.value })}>
            <option value="">Main warehouse</option>
            {data.locations.map((l: any) => <option key={l.id} value={l.id}>{l.name}</option>)}
          </select>
        </label>
        {van.id && <label className="check"><input type="checkbox" checked={form.active} onChange={(e) => setForm({ ...form, active: e.target.checked })} /> In use</label>}
        <p className="muted small">The rep can only load and sell from their own van. Sales from it count toward their commission.</p>
        {error && <p className="error">{error}</p>}
        <div className="form-actions"><button className="primary" disabled={busy}>Save</button><button type="button" onClick={onClose}>Cancel</button></div>
      </form>
    </Modal>
  );
}

function LineEditor({ lines, setLines, items, priced }: { lines: Line[]; setLines: (l: Line[]) => void; items: any[]; priced?: boolean }) {
  const set = (i: number, patch: Partial<Line>) => setLines(lines.map((l, n) => (n === i ? { ...l, ...patch } : l)));
  return (
    <div className="stack" style={{ gap: 6 }}>
      {lines.map((l, i) => (
        <div key={i} style={{ display: 'flex', gap: 6, flexWrap: 'wrap' }}>
          <select aria-label="Item" value={l.item_id} style={{ flex: 2, minWidth: 160 }} onChange={(e) => {
            const item = items.find((x) => x.id === e.target.value);
            set(i, { item_id: e.target.value, unit_price: item ? String(item.price ?? '') : '' });
          }}>
            <option value="">Choose an item</option>
            {items.map((x) => <option key={x.id} value={x.id}>{x.name} ({x.available} available)</option>)}
          </select>
          <input aria-label="Quantity" type="number" min="1" step="1" style={{ width: 80 }} value={l.quantity} onChange={(e) => set(i, { quantity: e.target.value })} />
          {priced && <input aria-label="Unit price" type="number" min="0" step="0.01" style={{ width: 100 }} value={l.unit_price || ''} onChange={(e) => set(i, { unit_price: e.target.value })} />}
          <button type="button" className="small ghost" onClick={() => setLines(lines.filter((_, n) => n !== i))} disabled={lines.length === 1}>Remove</button>
        </div>
      ))}
      <button type="button" className="small" style={{ alignSelf: 'start' }} onClick={() => setLines([...lines, { item_id: '', quantity: '1', unit_price: '' }])}>Add a line</button>
    </div>
  );
}

const cleanLines = (lines: Line[], priced: boolean) => lines.filter((l) => l.item_id && Number(l.quantity) > 0).map((l) => ({
  item_id: l.item_id, quantity: Math.round(Number(l.quantity)), ...(priced && l.unit_price !== '' && l.unit_price !== undefined ? { unit_price: Number(l.unit_price) } : {})
}));

function MoveForm({ kind, van, data, onClose, onDone }: { kind: 'load' | 'unload'; van: any; data: any; onClose: () => void; onDone: (m: string, d?: string) => void }) {
  const [place, setPlace] = useState(van.home_location_id || data.locations[0]?.id || '');
  const [all, setAll] = useState(kind === 'unload');
  const [lines, setLines] = useState<Line[]>([{ item_id: '', quantity: '1' }]);
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const items = kind === 'load'
    ? data.items.map((i: any) => ({ ...i, available: data.levels.filter((l: any) => l.item_id === i.id && l.location_id === place).reduce((s: number, l: any) => s + l.quantity, 0) })).filter((i: any) => i.available > 0)
    : van.stock.map((s: any) => ({ id: s.item_id, name: s.name, price: s.price, available: s.quantity }));
  const submit = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      try {
        if (kind === 'load') await inv('load_van', { p_van: van.id, p_from: place, p_lines: cleanLines(lines, false) });
        else await inv('unload_van', { p_van: van.id, p_to: place, p_lines: all ? null : cleanLines(lines, false) });
        onDone(kind === 'load' ? 'Van loaded' : 'Van unloaded', van.name);
      } catch (err: any) {
        setError(err.message);
      }
    });
  };
  return (
    <Modal title={`${kind === 'load' ? 'Load' : 'Unload'} ${van.name}`} onClose={onClose}>
      <form onSubmit={submit}>
        <label>{kind === 'load' ? 'Load from' : 'Unload to'}
          <select value={place} onChange={(e) => setPlace(e.target.value)}>
            {data.locations.map((l: any) => <option key={l.id} value={l.id}>{l.name}</option>)}
          </select>
        </label>
        {kind === 'unload' && <label className="check"><input type="checkbox" checked={all} onChange={(e) => setAll(e.target.checked)} /> Everything on the van</label>}
        {!(kind === 'unload' && all) && <LineEditor lines={lines} setLines={setLines} items={items} />}
        <p className="muted small">This is a stock transfer: it moves units, not money.</p>
        {error && <p className="error">{error}</p>}
        <div className="form-actions"><button className="primary" disabled={busy}>{kind === 'load' ? 'Load van' : 'Unload van'}</button><button type="button" onClick={onClose}>Cancel</button></div>
      </form>
    </Modal>
  );
}

function SellForm({ van, data, onClose, onDone }: { van: any; data: any; onClose: () => void; onDone: (m: string, d?: string) => void }) {
  const [customer, setCustomer] = useState('');
  const [lines, setLines] = useState<Line[]>([{ item_id: '', quantity: '1', unit_price: '' }]);
  const [free, setFree] = useState<any[]>([]);
  const [error, setError] = useState('');
  const [confirming, setConfirming] = useState(false);
  const { busy, run } = useSubmit();
  const items = van.stock.map((s: any) => ({ id: s.item_id, name: s.name, price: s.price, available: s.quantity }));
  const payload = cleanLines(lines, true);
  const key = JSON.stringify(payload.map((l) => [l.item_id, l.quantity]));
  useEffect(() => {
    if (!payload.length) { setFree([]); return; }
    inv<any[]>('preview_schemes', { p_lines: payload }).then(setFree).catch(() => setFree([]));
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [key]);
  const subtotal = payload.reduce((s, l: any) => s + l.quantity * Number(l.unit_price ?? items.find((i: any) => i.id === l.item_id)?.price ?? 0), 0);
  const submit = (e: FormEvent) => {
    e.preventDefault();
    if (!confirming) { setConfirming(true); return; }
    run(async () => {
      try {
        const r = await inv('van_sale', { p_van: van.id, p_customer: customer, p_lines: payload, p_send: true });
        onDone(`Sold on ${r.invoice_number}`, r.free?.length ? `Free goods added: ${r.free.map((f: any) => `${f.quantity} ${f.item}`).join(', ')}` : van.name);
      } catch (err: any) {
        setError(err.message);
        setConfirming(false);
      }
    });
  };
  return (
    <Modal title={`Sell from ${van.name}`} onClose={onClose}>
      <form onSubmit={submit}>
        <label>Customer
          <select required value={customer} onChange={(e) => setCustomer(e.target.value)}>
            <option value="">Choose a customer</option>
            {data.customers.map((c: any) => <option key={c.id} value={c.id}>{c.name}</option>)}
          </select>
        </label>
        <LineEditor lines={lines} setLines={(l) => { setLines(l); setConfirming(false); }} items={items} priced />
        {free.length > 0 && (
          <p className="small" style={{ marginBottom: 0 }}>
            <span className="badge paid">Scheme</span> Free: {free.map((f) => `${f.quantity} × ${f.item} (${f.scheme})`).join(', ')}. Added at no charge and taken off the van too.
          </p>
        )}
        <p className="small">{money(subtotal)} before tax. Sending creates the invoice and takes the stock off this van.</p>
        {error && <p className="error">{error}</p>}
        <div className="form-actions">
          <button className="primary" disabled={busy || !customer || !payload.length}>{confirming ? `Yes, invoice ${money(subtotal)}` : 'Sell and invoice'}</button>
          <button type="button" onClick={onClose}>Cancel</button>
        </div>
      </form>
    </Modal>
  );
}

function Schemes({ data, onEdit }: { data: any; onEdit: (s: any) => void }) {
  if (!data.schemes.length) {
    return <EmptyState icon="inventory" title="No schemes yet" line="Set up offers like buy 10 cartons, get 1 free. Van sales add the free goods for you."
      action={data.is_manager ? { label: 'Add a scheme', onClick: () => onEdit({}) } : undefined} />;
  }
  return (
    <section className="card">
      <div className="table-wrap">
        <table>
          <thead><tr><th>Scheme</th><th>Buy</th><th>Get free</th><th>Dates</th><th>Status</th><th /></tr></thead>
          <tbody>
            {data.schemes.map((s: any) => (
              <tr key={s.id}>
                <td>{s.name}</td>
                <td>{s.buy_qty} × {s.buy_item}</td>
                <td>{s.free_qty} × {s.free_item}</td>
                <td>{s.valid_from || s.valid_to ? `${s.valid_from ? formatDate(s.valid_from) : 'Any time'} to ${s.valid_to ? formatDate(s.valid_to) : 'open'}` : 'Always'}</td>
                <td><span className={`badge ${s.live ? 'paid' : 'draft'}`}>{s.live ? 'Live' : s.active ? 'Not in dates' : 'Off'}</span></td>
                <td className="num">{data.is_manager && <button className="small ghost" onClick={() => onEdit(s)}>Edit</button>}</td>
              </tr>
            ))}
          </tbody>
        </table>
      </div>
      <p className="muted small" style={{ marginBottom: 0 }}>Free units go on the invoice at no charge; their cost goes to cost of sales like any other sale.</p>
    </section>
  );
}

function SchemeForm({ scheme, data, onClose, onDone }: { scheme: any; data: any; onClose: () => void; onDone: (m: string, d?: string) => void }) {
  const [form, setForm] = useState({
    name: scheme.name || '', buy_item_id: scheme.buy_item_id || '', buy_qty: String(scheme.buy_qty || 10),
    free_item_id: scheme.free_item_id || '', free_qty: String(scheme.free_qty || 1),
    valid_from: scheme.valid_from || '', valid_to: scheme.valid_to || '', active: scheme.active ?? true
  });
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const submit = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      try {
        await inv('save_scheme', { p_id: scheme.id || null, p_data: { ...form, free_item_id: form.free_item_id || form.buy_item_id } });
        onDone('Scheme saved', form.name);
      } catch (err: any) {
        setError(err.message);
      }
    });
  };
  return (
    <Modal title={scheme.id ? 'Edit scheme' : 'Add a scheme'} onClose={onClose}>
      <form onSubmit={submit}>
        <label>Name<input required maxLength={120} placeholder="e.g. Summer 10+1" value={form.name} onChange={(e) => setForm({ ...form, name: e.target.value })} /></label>
        <div className="form-grid">
          <label>Buy<input type="number" min="1" step="1" required value={form.buy_qty} onChange={(e) => setForm({ ...form, buy_qty: e.target.value })} /></label>
          <label>of
            <select required value={form.buy_item_id} onChange={(e) => setForm({ ...form, buy_item_id: e.target.value })}>
              <option value="">Choose an item</option>
              {data.items.map((i: any) => <option key={i.id} value={i.id}>{i.name}</option>)}
            </select>
          </label>
          <label>Get free<input type="number" min="1" step="1" required value={form.free_qty} onChange={(e) => setForm({ ...form, free_qty: e.target.value })} /></label>
          <label>of
            <select value={form.free_item_id} onChange={(e) => setForm({ ...form, free_item_id: e.target.value })}>
              <option value="">The same item</option>
              {data.items.map((i: any) => <option key={i.id} value={i.id}>{i.name}</option>)}
            </select>
          </label>
          <label>From<input type="date" value={form.valid_from} onChange={(e) => setForm({ ...form, valid_from: e.target.value })} /></label>
          <label>Until<input type="date" value={form.valid_to} onChange={(e) => setForm({ ...form, valid_to: e.target.value })} /></label>
        </div>
        <label className="check"><input type="checkbox" checked={form.active} onChange={(e) => setForm({ ...form, active: e.target.checked })} /> On</label>
        <p className="muted small">It repeats: buying 20 on a 10+1 scheme gives 2 free.</p>
        {error && <p className="error">{error}</p>}
        <div className="form-actions"><button className="primary" disabled={busy}>Save</button><button type="button" onClick={onClose}>Cancel</button></div>
      </form>
    </Modal>
  );
}
