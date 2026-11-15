import Link from 'next/link';
import { useRouter } from 'next/router';
import { FormEvent, useEffect, useState } from 'react';
import { PageHead } from '@/components/AccountingKit';
import AppShell from '@/components/AppShell';
import ErrorNotice from '@/components/ErrorNotice';
import EmptyState from '@/components/EmptyState';
import InventoryNav from '@/components/InventoryNav';
import Modal from '@/components/Modal';
import { call, ops, qty, useProcure } from '@/components/OpsKit';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { formatDate } from '@/lib/api';
import useSubmit from '@/lib/useSubmit';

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

  const startCount = (bin?: any) => run(async () => {
    try {
      const id = await call<string>('start_cycle_count', { p_location: place, p_bin: bin?.id || null, p_items: null });
      toast.success('Count started', { detail: bin ? `Bin ${bin.code}` : `${due.length} items due at ${location.name}` });
      router.push(`/saas/inventory/counts/${id}`);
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

  const toggle = (bin: any) => run(async () => {
    try {
      await call('save_bin', { p_bin: bin.id, p_code: bin.code, p_zone: bin.zone, p_active: !bin.active });
      await reload();
    } catch (err: any) {
      toast.error('Could not change the bin', { detail: err.message });
    }
  });

  return (
    <div className="stack">
      <PageHead title="Bins and cycle counts" line="Shelves and bins inside each warehouse, a home bin for every item, and little counts often instead of one big stocktake.">
        <button className="primary" onClick={() => setAdding(true)} disabled={!place}>Add bins</button>
      </PageHead>
      <InventoryNav />
      <ErrorNotice message={error} />

      {data && data.locations.length > 1 && (
        <div className="tabs" role="tablist" aria-label="Warehouse">
          {data.locations.map((l: any) => (
            <button key={l.id} role="tab" aria-selected={l.id === place} className={l.id === place ? 'active' : ''} onClick={() => setPlace(l.id)}>{l.name}</button>
          ))}
        </div>
      )}

      {!data ? <SkeletonTable rows={4} columns={4} /> : !location ? null : (
        <>
          <section className="card">
            <div className={ops.spread} style={{ marginBottom: 'var(--s-3)' }}>
              <h2 style={{ margin: 0 }}>Bins at {location.name}</h2>
              <span className="muted small">Pick lists walk these in order</span>
            </div>
            {location.bins.length === 0 ? (
              <EmptyState compact icon="inventory" title="No bins yet" line="Add the codes on your shelves, like A-01, A-02. Pick lists then follow them." action={{ label: 'Add bins', onClick: () => setAdding(true) }} />
            ) : (
              <div className={ops.binGrid}>
                {location.bins.map((bin: any) => (
                  <div key={bin.id} className={`${ops.binCard} ${bin.active ? '' : ops.off}`}>
                    <div className={ops.spread}><span className={ops.binCode}>{bin.code}</span>{bin.zone && <span className="muted small">{bin.zone}</span>}</div>
                    <div className={ops.binItems}>
                      {bin.items.length === 0 ? <span className="muted">Empty</span> : bin.items.map((item: any) => <span key={item.id}>{item.name} · {qty(item.quantity)}</span>)}
                    </div>
                    <div className={ops.row}>
                      {bin.active && bin.items.length > 0 && <button className="small" disabled={busy} onClick={() => startCount(bin)}>Count this bin</button>}
                      <button className="small ghost" disabled={busy} onClick={() => toggle(bin)}>{bin.active ? 'Retire' : 'Bring back'}</button>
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
              <button className="primary" disabled={busy || due.length === 0} onClick={() => startCount()}>{due.length ? `Count ${due.length} due ${due.length === 1 ? 'item' : 'items'}` : 'Nothing due'}</button>
            </div>
            <div className="table-wrap">
              <table>
                <thead><tr><th>Class</th><th>Item</th><th>Bin</th><th className="num">Here</th><th>Last counted</th><th>Due</th></tr></thead>
                <tbody>
                  {cycle.length === 0 && <tr><td colSpan={6} className="empty">Nothing is kept here yet</td></tr>}
                  {cycle.map((c) => (
                    <tr key={`${c.item_id}-${c.location_id}`}>
                      <td><span className={`${ops.classPill} ${CLASS_CSS[c.class]}`}>{c.class}</span></td>
                      <td className="wrap">{c.name}<span className={ops.sub}>{c.sku}</span></td>
                      <td>{c.bin ? <span className={ops.bin}>{c.bin}</span> : <span className="muted">None</span>}</td>
                      <td className="num">{qty(c.quantity)}</td>
                      <td>{c.last_counted ? formatDate(c.last_counted) : <span className="muted">Never</span>}</td>
                      <td>{c.overdue ? <span className="badge due">Due now</span> : formatDate(c.due_on)}</td>
                    </tr>
                  ))}
                </tbody>
              </table>
            </div>
            {data.recent.length > 0 && (
              <p className="small" style={{ marginBottom: 0 }}>
                Recent: {data.recent.map((r: any, i: number) => (
                  <span key={r.id}>{i > 0 && ', '}<Link href={`/saas/inventory/counts/${r.id}`}>Count {r.number}</Link> ({r.bin ? `bin ${r.bin}` : r.location}, {r.status})</span>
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
