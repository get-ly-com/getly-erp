import Link from 'next/link';
import { FormEvent, useMemo, useState } from 'react';
import { PageHead } from '@/components/AccountingKit';
import AppShell from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import InventoryNav, { Attention, SearchBox } from '@/components/InventoryNav';
import Segmented from '@/components/ui/Segmented';
import Stat from '@/components/ui/Stat';
import styles from '@/styles/inventory.module.css';
import Modal from '@/components/Modal';
import { inv, useRpc } from '@/components/RetailKit';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { formatDate, money } from '@/lib/api';
import useSubmit from '@/lib/useSubmit';

export default function Serials() {
  return <AppShell><SerialsApp /></AppShell>;
}

const STATUS: Record<string, string> = { in_stock: 'In stock', sold: 'Sold', returned: 'Back in stock', written_off: 'Written off' };

function SerialsApp() {
  const { data, error, reload } = useRpc<any>('inventory', 'serials_overview');
  const [receiving, setReceiving] = useState<any>(null);
  const [selling, setSelling] = useState(false);
  const [tracking, setTracking] = useState<any>(null);
  const tracked = (data?.items || []).filter((i: any) => i.tracked);
  const untracked = (data?.items || []).filter((i: any) => !i.tracked);
  const [search, setSearch] = useState('');
  const [show, setShow] = useState<'all' | 'gap'>('all');
  const gapOf = (item: any) => Number(item.quantity) - Number(item.in_stock);
  const gaps = tracked.filter((item: any) => gapOf(item) > 0);
  const q = search.trim().toLowerCase();
  const shown = tracked.filter((item: any) => (show === 'all' || gapOf(item) > 0) && (!q || `${item.name} ${item.sku || ''}`.toLowerCase().includes(q)));
  const withSerials = tracked.reduce((n: number, item: any) => n + Number(item.in_stock || 0), 0);
  const sold = tracked.reduce((n: number, item: any) => n + Number(item.sold || 0), 0);

  return (
    <div className={`stack ${styles.screen}`}>
      <PageHead title="Serial numbers" line="Track every unit by its serial or IMEI: record serials when stock arrives, pick the exact unit when you sell, and see where any unit has been.">
        <button type="button" className="primary" onClick={() => setSelling(true)} disabled={!data?.available?.length}>Sell by serial</button>
      </PageHead>
      <InventoryNav />
      <ErrorNotice title="Could not load serial numbers" message={error} onRetry={reload} />
      <p className="sr-only" role="status" aria-live="polite">{data ? `${shown.length} tracked ${shown.length === 1 ? 'item' : 'items'} shown` : 'Loading'}</p>

      {data && tracked.length > 0 && (
        <>
          <Attention clear="Every unit on the shelf has a serial number." points={[
            gaps.length > 0 && { label: `${gaps.reduce((n: number, item: any) => n + gapOf(item), 0)} units across ${gaps.length} ${gaps.length === 1 ? 'item' : 'items'} have no serial yet, so they cannot be sold by serial`, action: 'Show', onClick: () => setShow('gap') }
          ]} />
          <div className={styles.statRow}>
            <Stat label="Units with serials" value={withSerials} note="In stock now" />
            <Stat label="Sold by serial" value={sold} />
            <Stat label="Missing serials" value={gaps.reduce((n: number, item: any) => n + gapOf(item), 0)} tone={gaps.length ? 'warn' : 'good'} note={`${tracked.length} items tracked`} />
          </div>
        </>
      )}

      <Lookup />

      {!data ? <SkeletonTable rows={4} columns={5} /> : (
        <section className="card">
          <h2 style={{ marginTop: 0 }}>Serial-tracked items</h2>
          {tracked.length === 0 ? (
            <EmptyState compact icon="inventory" title="No items are serial-tracked yet" line="Turn it on for phones, laptops, appliances or anything you sell one unit at a time." />
          ) : (
            <>
            <div className={styles.toolbar} style={{ marginBottom: 'var(--s-3)' }}>
              <SearchBox value={search} onChange={setSearch} label="Search tracked items" placeholder="Name or SKU" />
              <Segmented label="Show" value={show} onChange={setShow} options={[
                { value: 'all', label: `All ${tracked.length}` },
                { value: 'gap', label: `Missing serials ${gaps.length}` }
              ]} />
            </div>
            {shown.length === 0 ? (
              <EmptyState compact icon="search" title="No items match" line="Try another name or filter." action={{ label: 'Clear filters', onClick: () => { setSearch(''); setShow('all'); } }} />
            ) : (
            <div className="table-wrap">
              <table>
                <thead><tr><th>Item</th><th className={`num ${styles.hideSm}`}>On hand</th><th className="num">With serials</th><th className={`num ${styles.hideSm}`}>Sold</th><th className={styles.hideMd}>Warranty</th><th><span className="sr-only">Actions</span></th></tr></thead>
                <tbody>
                  {shown.map((item: any) => {
                    const gap = Number(item.quantity) - Number(item.in_stock);
                    return (
                      <tr key={item.id}>
                        <td className="wrap">{item.name}<span className="muted small"> {item.sku}</span></td>
                        <td className={`num ${styles.hideSm}`}>{item.quantity}</td>
                        <td className="num">{item.in_stock}{gap > 0 && <span className="badge due" style={{ marginLeft: 6 }}>{gap} without</span>}</td>
                        <td className={`num ${styles.hideSm}`}>{item.sold}</td>
                        <td className={styles.hideMd}>{item.warranty_months ? `${item.warranty_months} months` : 'None'}</td>
                        <td className="num">
                          <button type="button" className="small" aria-label={`Add serials for ${item.name}`} onClick={() => setReceiving(item)}>Add serials</button>{' '}
                          <button type="button" className="small ghost" aria-label={`Serial settings for ${item.name}`} onClick={() => setTracking(item)}>Settings</button>
                        </td>
                      </tr>
                    );
                  })}
                </tbody>
              </table>
            </div>
            )}
            </>
          )}
          {untracked.length > 0 && (
            <p className="small" style={{ marginBottom: 0 }}>
              Track another item:{' '}
              <select aria-label="Item to track" value="" onChange={(e) => setTracking(untracked.find((i: any) => i.id === e.target.value))}>
                <option value="">Choose an item</option>
                {untracked.map((i: any) => <option key={i.id} value={i.id}>{i.name}</option>)}
              </select>
              {' '}<Link href="/dashboard/inventory/assets">See the client asset register</Link>
            </p>
          )}
        </section>
      )}

      {receiving && <Receive item={receiving} onClose={() => setReceiving(null)} onDone={async () => { setReceiving(null); await reload(); }} />}
      {tracking && <Tracking item={tracking} onClose={() => setTracking(null)} onDone={async () => { setTracking(null); await reload(); }} />}
      {selling && data && <Sell data={data} onClose={() => setSelling(false)} onDone={async () => { setSelling(false); await reload(); }} />}
    </div>
  );
}

function Lookup() {
  const [q, setQ] = useState('');
  const [rows, setRows] = useState<any[] | null>(null);
  const { busy, run } = useSubmit();
  const search = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      try {
        setRows(await inv<any[]>('serial_lookup', { p_query: q }));
      } catch (err: any) {
        toast.error('Could not search', { detail: err.message });
      }
    });
  };
  return (
    <section className="card">
      <form onSubmit={search} style={{ display: 'flex', gap: 'var(--s-2)', flexWrap: 'wrap' }}>
        <label style={{ flex: 1, minWidth: 200 }}>Look up a serial or IMEI
          <input type="search" placeholder="At least 2 characters" value={q} onChange={(e) => setQ(e.target.value)} />
        </label>
        <button disabled={busy || q.trim().length < 2} aria-busy={busy || undefined} style={{ alignSelf: 'flex-end' }}>{busy ? 'Looking…' : 'Look up'}</button>
      </form>
      <div role="status" aria-live="polite">{rows && rows.length === 0 && <p className="muted small">No unit has that serial.</p>}{rows && rows.length > 0 && <span className="sr-only">{rows.length} found</span>}</div>
      {rows && rows.map((s) => (
        <div key={s.id} style={{ marginTop: 'var(--s-3)' }}>
          <h3 style={{ margin: '0 0 4px' }}>{s.serial} <span className={`badge ${s.status === 'sold' ? 'paid' : 'draft'}`}>{STATUS[s.status] || s.status}</span></h3>
          <p className="small" style={{ margin: 0 }}>
            {s.item} · received {formatDate(s.received_on)}
            {s.location && <> · at {s.location}</>}
            {s.customer && <> · sold to {s.customer} on {formatDate(s.sold_on)}</>}
            {s.invoice_number && <> · <Link href={`/dashboard/accounting/invoice/${s.invoice_id}`}>{s.invoice_number}</Link></>}
            {s.warranty_end && <> · warranty {s.under_warranty ? 'until' : 'ended'} {formatDate(s.warranty_end)}</>}
          </p>
          <ul className="small muted" style={{ margin: '4px 0 0' }}>
            {(s.history || []).map((h: any, i: number) => <li key={i}>{formatDate(h.at)}: {h.detail} ({h.by})</li>)}
          </ul>
        </div>
      ))}
    </section>
  );
}

function Tracking({ item, onClose, onDone }: { item: any; onClose: () => void; onDone: () => void }) {
  const [months, setMonths] = useState(String(item.warranty_months ?? 12));
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const save = (on: boolean) => run(async () => {
    try {
      await inv('set_serial_tracking', { p_item: item.id, p_on: on, p_warranty_months: Number(months) });
      toast.success(on ? 'Serial tracking is on' : 'Serial tracking is off', { detail: item.name });
      onDone();
    } catch (err: any) {
      setError(err.message);
    }
  });
  return (
    <Modal title={`Serials for ${item.name}`} onClose={onClose}>
      <label>Warranty for each unit sold (months)<input type="number" min="0" max="240" value={months} onChange={(e) => setMonths(e.target.value)} /></label>
      <p className="muted small">The warranty end date is set from the sale date when a unit is sold.</p>
      {error && <p className="error">{error}</p>}
      <div className="form-actions">
        <button className="primary" disabled={busy} onClick={() => save(true)}>{item.tracked ? 'Save' : 'Turn on serial tracking'}</button>
        {item.tracked && <button disabled={busy} onClick={() => save(false)}>Turn off</button>}
        <button onClick={onClose}>Cancel</button>
      </div>
    </Modal>
  );
}

function Receive({ item, onClose, onDone }: { item: any; onClose: () => void; onDone: () => void }) {
  const levels = (item.levels || []).filter((l: any) => l.quantity > 0);
  const [place, setPlace] = useState(levels[0]?.location_id || item.levels?.[0]?.location_id || '');
  const [codes, setCodes] = useState('');
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const level = (item.levels || []).find((l: any) => l.location_id === place);
  const count = codes.split(/[\s,;]+/).filter(Boolean).length;
  const submit = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      try {
        const r = await inv('receive_serials', { p_item: item.id, p_location: place, p_serials: codes, p_receipt: null });
        toast.success(`${r.added} serials recorded`, { detail: item.name });
        onDone();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };
  const room = level ? Math.min(Math.max(level.quantity - level.tagged, 0), 1000) : 0;
  const generate = () => run(async () => {
    try {
      const made = await inv('generate_serials', { p_item: item.id, p_location: place, p_count: room, p_receipt: null });
      toast.success(`${made.added} serials made`, { detail: made.added === 1 ? made.first : `${made.first} to ${made.last}` });
      onDone();
    } catch (err: any) {
      setError(err.message);
    }
  });
  return (
    <Modal title={`Add serials: ${item.name}`} onClose={onClose}>
      <form onSubmit={submit}>
        <label>Where the units are
          <select value={place} onChange={(e) => setPlace(e.target.value)}>
            {(item.levels || []).map((l: any) => <option key={l.location_id} value={l.location_id}>{l.name} ({l.quantity} on hand, {l.tagged} with serials)</option>)}
          </select>
        </label>
        <label>Serial numbers or IMEIs<textarea required rows={5} autoFocus placeholder="Scan or type one per line" value={codes} onChange={(e) => setCodes(e.target.value)} /></label>
        <p className="muted small">{count} entered. {level ? `Room for ${Math.max(level.quantity - level.tagged, 0)} more here.` : ''} Receive the stock in Goods in first, then record its serials here.</p>
        {error && <p className="error">{error}</p>}
        <div className="form-actions">
          <button className="primary" disabled={busy || !count}>Record serials</button>
          {room > 0 && !count && <button type="button" disabled={busy} onClick={generate}>Make {room} {room === 1 ? 'number' : 'numbers'} for me</button>}
          <button type="button" onClick={onClose}>Cancel</button>
        </div>
      </form>
    </Modal>
  );
}

function Sell({ data, onClose, onDone }: { data: any; onClose: () => void; onDone: () => void }) {
  const [customer, setCustomer] = useState('');
  const [picked, setPicked] = useState<string[]>([]);
  const [filter, setFilter] = useState('');
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const available: any[] = data.available || [];
  const first = available.find((s) => s.id === picked[0]);
  const shown = useMemo(() => available.filter((s) =>
    (!first || s.location_id === first.location_id) &&
    (!filter || `${s.serial} ${s.item}`.toLowerCase().includes(filter.toLowerCase()))).slice(0, 200), [available, first, filter]);
  const total = picked.reduce((sum, id) => sum + Number(available.find((s) => s.id === id)?.price || 0), 0);
  const toggle = (id: string) => setPicked((p) => (p.includes(id) ? p.filter((x) => x !== id) : [...p, id]));
  const submit = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      try {
        const r = await inv('sell_serials', { p_customer: customer, p_serials: picked, p_prices: {}, p_send: true });
        toast.success(`Sold on ${r.invoice_number}`, { detail: `${r.units} ${r.units === 1 ? 'unit' : 'units'}` });
        onDone();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };
  return (
    <Modal title="Sell by serial" onClose={onClose}>
      <form onSubmit={submit}>
        <label>Customer
          <select required value={customer} onChange={(e) => setCustomer(e.target.value)}>
            <option value="">Choose a customer</option>
            {data.customers.map((c: any) => <option key={c.id} value={c.id}>{c.name}</option>)}
          </select>
        </label>
        <label>Find a unit<input placeholder="Scan or type a serial" value={filter} onChange={(e) => setFilter(e.target.value)} autoFocus /></label>
        <div style={{ maxHeight: 260, overflow: 'auto', border: '1px solid var(--border)', borderRadius: 8, padding: 8 }}>
          {shown.length === 0 && <p className="muted small">No matching units in stock.</p>}
          {shown.map((s) => (
            <label key={s.id} style={{ display: 'flex', gap: 8, alignItems: 'center', margin: '2px 0' }}>
              <input type="checkbox" checked={picked.includes(s.id)} onChange={() => toggle(s.id)} style={{ width: 'auto' }} />
              <span><b>{s.serial}</b> · {s.item} · {s.location} · {money(s.price)}</span>
            </label>
          ))}
        </div>
        <p className="small">{picked.length} picked · {money(total)} before tax. An invoice is sent and the units come off the shelf at {first?.location || 'their location'}.</p>
        {error && <p className="error">{error}</p>}
        <div className="form-actions">
          <button className="primary" disabled={busy || !picked.length || !customer}>Sell and invoice</button>
          <button type="button" onClick={onClose}>Cancel</button>
        </div>
      </form>
    </Modal>
  );
}
