import Link from 'next/link';
import { useRouter } from 'next/router';
import { FormEvent, useEffect, useState } from 'react';
import { PageHead } from '@/components/AccountingKit';
import AppShell from '@/components/AppShell';
import ErrorNotice from '@/components/ErrorNotice';
import EmptyState from '@/components/EmptyState';
import InventoryNav, { Attention, SearchBox } from '@/components/InventoryNav';
import Segmented from '@/components/ui/Segmented';
import Stat from '@/components/ui/Stat';
import styles from '@/styles/inventory.module.css';
import Modal from '@/components/Modal';
import { call, ops, qty, useProcure } from '@/components/OpsKit';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { formatDate } from '@/lib/api';
import useSubmit from '@/lib/useSubmit';
import { confirmDialog } from '@/components/ConfirmDialog';

export default function Bins() {
  return <AppShell><BinsApp /></AppShell>;
}

const CLASS_CSS: Record<string, string> = { A: ops.classA, B: ops.classB, C: ops.classC };

function BinsApp() {
  const router = useRouter();
  const { data, error, reload } = useProcure<any>('bins_overview');
  const [place, setPlace] = useState('');
  const [adding, setAdding] = useState(false);
  const { busy, run } = useSubmit();

  useEffect(() => {
    if (data && !place && data.locations.length) setPlace(data.locations[0].id);
  }, [data, place]);

  const location = data?.locations.find((l: any) => l.id === place);
  const cycle: any[] = (data?.cycle || []).filter((c: any) => c.location_id === place);
  const due = cycle.filter((c) => c.overdue);
  const never = cycle.filter((c) => !c.last_counted);
  const [show, setShow] = useState<'all' | 'due' | 'never'>('all');
  const [search, setSearch] = useState('');
  const q = search.trim().toLowerCase();
  const shownCycle = cycle.filter((c) => (show === 'all' || (show === 'due' ? c.overdue : !c.last_counted))
    && (!q || `${c.name} ${c.sku || ''} ${c.bin || ''}`.toLowerCase().includes(q)));
  const noHome = (data?.items || []).filter((item: any) => Number(item.levels?.[place] || 0) > 0 && !item.bins?.[place]);

  const startCount = (bin?: any) => run(async () => {
    try {
      const id = await call<string>('start_cycle_count', { p_location: place, p_bin: bin?.id || null, p_items: null });
      toast.success('Count started', { detail: bin ? `Bin ${bin.code}` : `${due.length} items due at ${location.name}` });
      router.push(`/dashboard/inventory/counts/${id}`);
    } catch (err: any) {
      toast.error('Could not start the count', { detail: err.message });
    }
  });

  const setBin = (item: any, binId: string) => run(async () => {
    try {
      await call('set_item_bin', { p_item: item.id, p_location: place, p_bin: binId || null });
      await reload();
    } catch (err: any) {
      toast.error('Could not set the bin', { detail: err.message });
    }
  });

  // Walk order: pick lists visit bins in this order. Moving a bin swaps it with its neighbour and saves the whole list.
  const moveBin = (index: number, step: number) => run(async () => {
    const bins = location.bins;
    const to = index + step;
    if (to < 0 || to >= bins.length) return;
    const order = bins.map((b: any) => b.id);
    [order[index], order[to]] = [order[to], order[index]];
    try {
      await call('set_bin_walk', { p_location: location.id, p_bin_ids: order });
      await reload();
    } catch (err: any) {
      toast.error('Could not change the walk order', { detail: err.message });
    }
  });

  const toggle = (bin: any) => run(async () => {
    if (bin.active && !(await confirmDialog(`Retire bin ${bin.code}? Pick lists stop using it. You can bring it back later.`))) return;
    try {
      await call('save_bin', { p_bin: bin.id, p_code: bin.code, p_zone: bin.zone, p_active: !bin.active });
      await reload();
    } catch (err: any) {
      toast.error('Could not change the bin', { detail: err.message });
    }
  });

  return (
    <div className={`stack ${styles.screen}`}>
      <PageHead title="Bins and cycle counts" line="Shelves and bins inside each warehouse, a home bin for every item, and little counts often instead of one big stocktake.">
        <button type="button" onClick={() => setAdding(true)} disabled={!place}>Add bins</button>
      </PageHead>
      <InventoryNav />
      <ErrorNotice title="Could not load bins" message={error} onRetry={reload} />
      <p className="sr-only" role="status" aria-live="polite">{data ? `${shownCycle.length} items in the cycle count list` : 'Loading bins'}</p>

      {data && data.locations.length > 1 && (
        <Segmented label="Warehouse" value={place} onChange={setPlace}
          options={data.locations.map((l: any) => ({ value: l.id, label: `${l.name} ${(data.cycle || []).filter((c: any) => c.location_id === l.id && c.overdue).length ? '(due)' : ''}`.trim() }))} />
      )}

      {data && location && (
        <>
          <Attention clear={`Nothing due for counting at ${location.name}.`} points={[
            due.length > 0 && { label: `${due.length} ${due.length === 1 ? 'item is' : 'items are'} due a cycle count here`, action: 'Start it', onClick: () => startCount() },
            never.length > 0 && { label: `${never.length} never counted`, action: 'Show', onClick: () => setShow('never') },
            noHome.length > 0 && { label: `${noHome.length} ${noHome.length === 1 ? 'item has' : 'items have'} stock here but no home bin, so pick lists cannot sort ${noHome.length === 1 ? 'it' : 'them'}` }
          ]} />
          <div className={styles.statRow}>
            <Stat label="Due to count" value={due.length} tone={due.length ? 'warn' : 'good'} note={`of ${cycle.length} items here`} />
            <Stat label="Bins" value={location.bins.filter((b: any) => b.active).length} note={`${location.bins.filter((b: any) => !b.active).length} retired`} />
            <Stat label="Never counted" value={never.length} tone={never.length ? 'warn' : undefined} />
          </div>
        </>
      )}

      {!data ? <SkeletonTable rows={4} columns={4} /> : !location ? null : (
        <>
          <section className="card">
            <div className={ops.spread} style={{ marginBottom: 'var(--s-3)' }}>
              <h2 style={{ margin: 0 }}>Bins at {location.name}</h2>
              <span className="muted small">Pick lists walk these in order: 1 is first</span>
            </div>
            {location.bins.length === 0 ? (
              <EmptyState compact icon="inventory" title="No bins yet" line="Add the codes on your shelves, like A-01, A-02. Pick lists then follow them." action={{ label: 'Add bins', onClick: () => setAdding(true) }} />
            ) : (
              <div className={ops.binGrid}>
                {location.bins.map((bin: any, index: number) => (
                  <div key={bin.id} className={`${ops.binCard} ${bin.active ? '' : ops.off}`}>
                    <div className={ops.spread}><span className={ops.binCode}>{index + 1}. {bin.code}</span>{bin.zone && <span className="muted small">{bin.zone}</span>}</div>
                    <div className={ops.binItems}>
                      {bin.items.length === 0 ? <span className="muted">Empty</span> : bin.items.map((item: any) => <span key={item.id}>{item.name} · {qty(item.quantity)}</span>)}
                    </div>
                    <div className={ops.row}>
                      {bin.active && bin.items.length > 0 && <button type="button" className="small" disabled={busy} aria-label={`Count bin ${bin.code}`} onClick={() => startCount(bin)}>Count this bin</button>}
                      <button type="button" className="small ghost" disabled={busy || index === 0} aria-label={`Walk earlier: bin ${bin.code}`} onClick={() => moveBin(index, -1)}>Earlier</button>
                      <button type="button" className="small ghost" disabled={busy || index === location.bins.length - 1} aria-label={`Walk later: bin ${bin.code}`} onClick={() => moveBin(index, 1)}>Later</button>
                      <button type="button" className="small ghost" disabled={busy} aria-label={`${bin.active ? 'Retire' : 'Bring back'} bin ${bin.code}`} onClick={() => toggle(bin)}>{bin.active ? 'Retire' : 'Bring back'}</button>
                      {!bin.active && <span className="badge inactive">Retired</span>}
                    </div>
                  </div>
                ))}
              </div>
            )}
          </section>

          <section className="card">
            <div className={ops.spread} style={{ marginBottom: 'var(--s-3)' }}>
              <div>
                <h2 style={{ margin: 0 }}>Cycle counts</h2>
                <p className="muted small" style={{ margin: '4px 0 0' }}>
                  Items are ranked by a year of sales at cost: the top 80% of value is <b>A</b> (count monthly), the next 15% <b>B</b> (every 3 months), the rest <b>C</b> (twice a year).
                  A count here is an ordinary stock count for just those items, so applying it works the same way.
                </p>
              </div>
              <button type="button" className="primary" aria-busy={busy || undefined} disabled={busy || due.length === 0} onClick={() => startCount()}>{busy ? 'Starting…' : due.length ? `Count ${due.length} due ${due.length === 1 ? 'item' : 'items'}` : 'Nothing due'}</button>
            </div>
            {cycle.length > 0 && (
              <div className={styles.toolbar} style={{ marginBottom: 'var(--s-3)' }}>
                <SearchBox value={search} onChange={setSearch} label="Search items" placeholder="Name, SKU or bin" />
                <Segmented label="Show" value={show} onChange={setShow} options={[
                  { value: 'all', label: `All ${cycle.length}` },
                  { value: 'due', label: `Due ${due.length}` },
                  { value: 'never', label: `Never counted ${never.length}` }
                ]} />
              </div>
            )}
            {cycle.length === 0 ? <EmptyState compact icon="inventory" title="Nothing is kept here yet" line="Items show here once they have stock at this place." />
              : shownCycle.length === 0 ? <EmptyState compact icon="search" title="No items match" line="Try another name or filter." action={{ label: 'Clear filters', onClick: () => { setSearch(''); setShow('all'); } }} /> : (
            <div className="table-wrap">
              <table>
                <thead><tr><th>Class</th><th>Item</th><th className={styles.hideSm}>Bin</th><th className={`num ${styles.hideSm}`}>Here</th><th className={styles.hideMd}>Last counted</th><th>Due</th></tr></thead>
                <tbody>
                  {shownCycle.map((c) => (
                    <tr key={`${c.item_id}-${c.location_id}`}>
                      <td><span className={`${ops.classPill} ${CLASS_CSS[c.class]}`} aria-label={`Class ${c.class}`}>{c.class}</span></td>
                      <td className="wrap">{c.name}<span className={ops.sub}>{c.sku}</span></td>
                      <td className={styles.hideSm}>{c.bin ? <span className={ops.bin}>{c.bin}</span> : <span className="muted">None</span>}</td>
                      <td className={`num ${styles.hideSm}`}>{qty(c.quantity)}</td>
                      <td className={styles.hideMd}>{c.last_counted ? formatDate(c.last_counted) : <span className="muted">Never</span>}</td>
                      <td>{c.overdue ? <span className="badge due">Due now</span> : formatDate(c.due_on)}</td>
                    </tr>
                  ))}
                </tbody>
              </table>
            </div>
            )}
            {data.recent.length > 0 && (
              <p className="small" style={{ marginBottom: 0 }}>
                Recent: {data.recent.map((r: any, i: number) => (
                  <span key={r.id}>{i > 0 && ', '}<Link href={`/dashboard/inventory/counts/${r.id}`}>Count {r.number}</Link> ({r.bin ? `bin ${r.bin}` : r.location}, {r.status})</span>
                ))}
              </p>
            )}
          </section>

          <section className="card">
            <h2 style={{ marginTop: 0 }}>Home bins at {location.name}</h2>
            <p className="muted small">Where each item lives here. Goods in suggests it, and pick lists sort by it.</p>
            <div className="table-wrap">
              <table>
                <thead><tr><th>Item</th><th className="num">Here</th><th>Home bin</th></tr></thead>
                <tbody>
                  {data.items.map((item: any) => (
                    <tr key={item.id}>
                      <td className="wrap">{item.name}<span className={ops.sub}>{item.sku}</span></td>
                      <td className="num">{qty(item.levels[place] || 0)} <span className="muted">{item.unit}</span></td>
                      <td>
                        <select aria-label={`Home bin for ${item.name}`} disabled={busy} value={item.bins[place] || ''} onChange={(e) => setBin(item, e.target.value)}>
                          <option value="">No bin</option>
                          {location.bins.filter((b: any) => b.active).map((b: any) => <option key={b.id} value={b.id}>{b.code}{b.zone ? ` (${b.zone})` : ''}</option>)}
                        </select>
                      </td>
                    </tr>
                  ))}
                </tbody>
              </table>
            </div>
          </section>
        </>
      )}

      {adding && location && <AddBins location={location} onClose={() => setAdding(false)} onSaved={async (n) => { setAdding(false); await reload(); toast.success(`${n} ${n === 1 ? 'bin' : 'bins'} added`, { detail: location.name }); }} />}
    </div>
  );
}

function AddBins({ location, onClose, onSaved }: { location: any; onClose: () => void; onSaved: (n: number) => void }) {
  const [codes, setCodes] = useState('');
  const [zone, setZone] = useState('');
  const [range, setRange] = useState({ prefix: 'A-', from: '1', to: '10' });
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const fill = () => {
    const from = Number(range.from);
    const to = Number(range.to);
    if (!(to >= from) || to - from > 499) return;
    const width = String(to).length < 2 ? 2 : String(to).length;
    setCodes(Array.from({ length: to - from + 1 }, (_, i) => `${range.prefix}${String(from + i).padStart(width, '0')}`).join(', '));
  };
  const submit = (event: FormEvent) => {
    event.preventDefault();
    run(async () => {
      try {
        onSaved(await call<number>('add_bins', { p_location: location.id, p_codes: codes, p_zone: zone }));
      } catch (err: any) {
        setError(err.message);
      }
    });
  };
  return (
    <Modal title={`Add bins to ${location.name}`} onClose={onClose}>
      <form onSubmit={submit}>
        <div className={ops.row} style={{ marginBottom: 'var(--s-3)' }}>
          <span className="small">Make a run:</span>
          <input aria-label="Prefix" style={{ width: 70 }} value={range.prefix} onChange={(e) => setRange({ ...range, prefix: e.target.value })} />
          <input aria-label="From" type="number" min="0" style={{ width: 70 }} value={range.from} onChange={(e) => setRange({ ...range, from: e.target.value })} />
          <span className="small">to</span>
          <input aria-label="To" type="number" min="0" style={{ width: 70 }} value={range.to} onChange={(e) => setRange({ ...range, to: e.target.value })} />
          <button type="button" className="small" onClick={fill}>Fill in</button>
        </div>
        <label>Bin codes<textarea required rows={3} placeholder="A-01, A-02, A-03" value={codes} onChange={(e) => setCodes(e.target.value)} /></label>
        <label>Zone<input maxLength={40} placeholder="Optional, e.g. Cold room" value={zone} onChange={(e) => setZone(e.target.value)} /></label>
        <p className="muted small">Separate codes with commas or new lines. Codes already here are skipped.</p>
        <ErrorNotice message={error} />
        <div className="form-actions">
          <button className="primary" disabled={busy}>Add bins</button>
          <button type="button" onClick={onClose}>Cancel</button>
        </div>
      </form>
    </Modal>
  );
}
