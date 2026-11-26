import { FormEvent, useEffect, useState } from 'react';
import AppShell from '@/components/AppShell';
import ErrorNotice from '@/components/ErrorNotice';
import InventoryNav, { Attention, SearchBox } from '@/components/InventoryNav';
import Segmented from '@/components/ui/Segmented';
import Stat from '@/components/ui/Stat';
import { ShareBar } from '@/components/ui/DataViz';
import styles from '@/styles/inventory.module.css';
import Modal from '@/components/Modal';
import Drawer from '@/components/Drawer';
import EmptyState from '@/components/EmptyState';
import { SkeletonStats, SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { api, formatDate, money } from '@/lib/api';
import useSubmit from '@/lib/useSubmit';
import { confirmDialog } from '@/components/ConfirmDialog';

export default function Locations() {
  return <AppShell><LocationsApp /></AppShell>;
}

function LocationsApp() {
  const [places, setPlaces] = useState<any[]>([]);
  const [transfers, setTransfers] = useState<any[]>([]);
  const [items, setItems] = useState<any[]>([]);
  const [error, setError] = useState('');
  const [loaded, setLoaded] = useState(false);
  const [editing, setEditing] = useState<any>(null);
  const [moving, setMoving] = useState<any>(null);
  const [viewing, setViewing] = useState<any>(null);
  const [search, setSearch] = useState('');
  const [show, setShow] = useState<'active' | 'archived' | 'all'>('active');

  const load = async () => {
    try {
      const [placeRows, transferRows, itemRows] = await Promise.all([
        api.get('/api/inventory/locations'),
        api.get('/api/inventory/transfers'),
        api.get('/api/inventory/items')
      ]);
      setPlaces(placeRows);
      setTransfers(transferRows);
      setItems(itemRows);
      setError('');
    } catch (err: any) {
      setError(err.message);
    } finally {
      setLoaded(true);
    }
  };

  useEffect(() => {
    load();
  }, []);

  const { busy, run: once } = useSubmit();
  const save = (place: any, changes: any) => once(async () => {
    try {
      await api.put(`/api/inventory/locations/${place.id}`, { name: place.name, active: place.active, is_main: false, ...changes });
      await load();
    } catch (err: any) {
      setError(err.message);
    }
  });

  const active = places.filter((place) => place.active);
  const totalUnits = active.reduce((sum, place) => sum + Number(place.quantity || 0), 0);
  const totalValue = active.reduce((sum, place) => sum + Number(place.value || 0), 0);
  const archivedWithStock = places.filter((place) => !place.active && Number(place.quantity) > 0);
  const emptyActive = active.filter((place) => !Number(place.quantity));
  const q = search.trim().toLowerCase();
  const shownPlaces = places.filter((place) => (show === 'all' || (show === 'active' ? place.active : !place.active)) && (!q || place.name.toLowerCase().includes(q)));
  const tones = ['accent', 'good', 'warn', 'neutral'] as const;
  const byValue = [...active].sort((a, b) => Number(b.value) - Number(a.value));
  const shareParts = byValue.slice(0, 3).map((place, i) => ({ label: place.name, amount: Number(place.value || 0), tone: tones[i] as any }));
  if (byValue.length > 3) shareParts.push({ label: 'Other places', amount: byValue.slice(3).reduce((sum, p) => sum + Number(p.value || 0), 0), tone: 'neutral' });
  const archive = async (place: any) => {
    if (!(await confirmDialog(`Archive ${place.name}? It stops showing in lists and forms. ${Number(place.quantity) ? `Its ${place.quantity} units stay counted until you move them.` : ''}`))) return;
    save(place, { active: false });
  };

  return (
    <div className={`stack ${styles.screen}`}>
      <div className="page-head">
        <h1>Warehouses</h1>
        <div className="row-actions">
          {active.length > 1 && <button type="button" onClick={() => setMoving({})}>Move stock</button>}
          <button type="button" className="primary" onClick={() => setEditing({ name: '' })}>New place</button>
        </div>
      </div>
      <InventoryNav />

      <p className="muted">
        Shops, stores, vans or shelves: anywhere you keep stock. Bills bring stock into the main warehouse and invoices take it from
        the main warehouse first, then the other places. Moving stock between places doesn't change its value or the books.
      </p>
      <ErrorNotice title="Could not load places" message={error} onRetry={() => load()} />
      <p className="sr-only" role="status" aria-live="polite">{loaded ? `${shownPlaces.length} ${shownPlaces.length === 1 ? 'place' : 'places'} shown` : 'Loading places'}</p>

      {!loaded && !error && (<><SkeletonStats count={3} /><SkeletonTable rows={4} columns={5} /></>)}

      {loaded && places.length > 0 && (
        <>
          <Attention clear="Every active place holds stock and nothing sits in an archived place." points={[
            archivedWithStock.length > 0 && { label: `${archivedWithStock.map((p) => p.name).join(', ')} ${archivedWithStock.length === 1 ? 'is' : 'are'} archived but still ${archivedWithStock.length === 1 ? 'holds' : 'hold'} stock. Move it out.`, action: 'Move stock', onClick: () => setMoving({ from: archivedWithStock[0].id }) },
            emptyActive.length > 0 && active.length > 1 && { label: `${emptyActive.length} active ${emptyActive.length === 1 ? 'place is' : 'places are'} empty` }
          ]} />
          <div className={styles.statRow}>
            <Stat label="Value at cost" value={money(totalValue)} note={`Across ${active.length} active ${active.length === 1 ? 'place' : 'places'}`} />
            <Stat label="Units held" value={totalUnits} />
            <Stat label="Active places" value={active.length} note={`${places.length - active.length} archived`} />
          </div>
          {active.length > 1 && totalValue > 0 && <ShareBar title="Where the value sits" total={totalValue} fmt={(n) => money(n)} parts={shareParts} />}
          <div className={styles.toolbar}>
            <SearchBox value={search} onChange={setSearch} label="Search places" placeholder="Name" />
            <Segmented label="Show" value={show} onChange={setShow} options={[
              { value: 'active', label: `Active ${active.length}` },
              { value: 'archived', label: `Archived ${places.length - active.length}` },
              { value: 'all', label: `All ${places.length}` }
            ]} />
          </div>
        </>
      )}

      {loaded && places.length === 0 && !error && (
        <EmptyState icon="inventory" title="No places yet" line="Add your first warehouse, shop or van so stock has somewhere to live."
          action={{ label: 'New place', onClick: () => setEditing({ name: '' }) }} />
      )}

      {loaded && places.length > 0 && shownPlaces.length === 0 && (
        <div className="card"><EmptyState compact icon="search" title="No places match" line="Try another name or filter."
          action={{ label: 'Clear filters', onClick: () => { setSearch(''); setShow('all'); } }} /></div>
      )}

      {loaded && shownPlaces.length > 0 && (
        <div className="card table-wrap">
          <table>
            <thead><tr><th>Place</th><th className={`num ${styles.hideSm}`}>Items</th><th className="num">Units</th><th className="num">Value at cost</th><th><span className="sr-only">Actions</span></th></tr></thead>
            <tbody>
              {shownPlaces.map((place) => (
                <tr key={place.id} onClick={() => setViewing(place)} style={{ cursor: 'pointer' }}>
                  <td>
                    <button type="button" className="link" onClick={(e) => { e.stopPropagation(); setViewing(place); }}><strong>{place.name}</strong></button>{' '}
                    {place.is_main && <span className="badge new">Main</span>} {!place.active && <span className="badge inactive">Archived</span>}
                  </td>
                  <td className={`num ${styles.hideSm}`}>{place.items}</td>
                  <td className="num">{place.quantity}</td>
                  <td className="num">{money(place.value)}</td>
                  <td onClick={(e) => e.stopPropagation()}>
                    <div className="row-actions">
                      <button type="button" className="small" aria-label={`Rename ${place.name}`} onClick={() => setEditing(place)}>Rename</button>
                      {place.active && !place.is_main && <button className="small" disabled={busy} onClick={() => save(place, { is_main: true })}>Make main</button>}
                      {!place.is_main && (place.active
                        ? <button type="button" className="small" disabled={busy} aria-label={`Archive ${place.name}`} onClick={() => archive(place)}>Archive</button>
                        : <button className="small" disabled={busy} onClick={() => save(place, { active: true })}>Restore</button>)}
                    </div>
                  </td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      )}

      {loaded && places.length > 0 && (<>
        <h2>Recent moves</h2>
        {transfers.length === 0 ? (
          <EmptyState compact icon="inventory" title="No stock moved yet"
            line={active.length > 1 ? 'Move stock between places when a shop runs low.' : 'Add a second place to start moving stock between them.'}
            action={active.length > 1 ? { label: 'Move stock', onClick: () => setMoving({}) } : undefined} />
        ) : (
          <div className="card table-wrap">
            <table>
              <thead><tr><th className={styles.hideSm}>#</th><th>Date</th><th>From</th><th>To</th><th className={styles.hideSm}>Items</th><th className={styles.hideMd}>Note</th></tr></thead>
              <tbody>
                {transfers.map((row) => (
                  <tr key={row.id}>
                    <td className={styles.hideSm}>{row.number}</td>
                    <td>{formatDate(row.created_at)}</td>
                    <td>{row.from?.name}</td>
                    <td>{row.to?.name}</td>
                    <td className={`wrap ${styles.hideSm}`}>{row.lines.map((line: any) => `${line.quantity} × ${line.name}`).join(', ')}
                      {row.status && row.status !== 'done' && <> <a className="badge pending" href={`/dashboard/inventory/transfers?id=${row.id}`}>{row.status === 'in_transit' ? 'In transit' : row.status === 'draft' ? 'Draft' : 'Cancelled'}</a></>}</td>
                    <td className={`wrap ${styles.hideMd}`}>{row.note || '—'}</td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
        )}
      </>)}

      {editing && <PlaceForm place={editing} onClose={() => setEditing(null)} onSaved={load} />}
      {moving && (
        <TransferForm places={places} items={items} from={moving.from} onClose={() => setMoving(null)}
          onSaved={async (result: any) => { toast.success(`Move ${result.number} saved`, { detail: 'Stock is in its new place. Value and the books are unchanged.' }); await load(); }} />
      )}
      {viewing && (
        <PlaceStock place={viewing} onClose={() => setViewing(null)}
          onMove={active.length > 1 ?() => { setMoving({ from: viewing.id }); setViewing(null); } : undefined} />
      )}
    </div>
  );
}

function PlaceForm({ place, onClose, onSaved }: { place: any; onClose: () => void; onSaved: () => void }) {
  const [name, setName] = useState(place.name);
  const [error, setError] = useState('');

  const { busy, run } = useSubmit();
  const submit = async (event: FormEvent) => {
    event.preventDefault();
    return run(async () => {
      try {
        if (place.id) await api.put(`/api/inventory/locations/${place.id}`, { name, active: place.active, is_main: false });
        else await api.post('/api/inventory/locations', { name });
        await onSaved();
        onClose();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };

  return (
    <Modal title={place.id ? `Rename ${place.name}` : 'New place'} onClose={onClose}>
      <form onSubmit={submit}>
        <div className="form-grid">
          <label>Name<input required maxLength={80} placeholder="e.g. High Street shop" value={name} onChange={(e) => setName(e.target.value)} /></label>
        </div>
        <p className="muted">Only owners and admins can add or change places.</p>
        <ErrorNotice message={error} />
        <div className="form-actions">
          <button disabled={busy} aria-busy={busy || undefined} className="primary">{busy ? 'Saving…' : 'Save'}</button>
          <button type="button" onClick={onClose}>Cancel</button>
        </div>
      </form>
    </Modal>
  );
}

function TransferForm({ places, items, from, onClose, onSaved }: {
  places: any[]; items: any[]; from?: string; onClose: () => void; onSaved: (result: any) => void;
}) {
  const active = places.filter((place) => place.active);
  const [source, setSource] = useState(from || places.find((place) => place.is_main)?.id || '');
  const [target, setTarget] = useState(active.find((place) => place.id !== (from || places.find((row) => row.is_main)?.id))?.id || '');
  const [lines, setLines] = useState<any[]>([{ item_id: '', quantity: '' }]);
  const [note, setNote] = useState('');
  const [error, setError] = useState('');

  const heldAt = (itemId: string) =>
    items.find((item) => item.id === itemId)?.levels?.find((level: any) => level.location_id === source)?.quantity || 0;
  const available = items.filter((item) => (item.levels || []).some((level: any) => level.location_id === source && level.quantity > 0));
  const setLine = (index: number, field: string, value: string) =>
    setLines(lines.map((line, i) => (i === index ? { ...line, [field]: value } : line)));

  const { busy, run } = useSubmit();
  const submit = async (event: FormEvent) => {
    event.preventDefault();
    return run(async () => {
      try {
        const chosen = lines.filter((line) => line.item_id);
        const result = await api.post('/api/inventory/transfers', { from_location: source, to_location: target, lines: chosen, note });
        await onSaved(result);
        onClose();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };

  return (
    <Modal title="Move stock" onClose={onClose}>
      <form onSubmit={submit}>
        <div className="form-grid">
          <label>From
            <select required value={source} onChange={(e) => { setSource(e.target.value); setLines([{ item_id: '', quantity: '' }]); }}>
              {places.map((place) => <option key={place.id} value={place.id}>{place.name}</option>)}
            </select>
          </label>
          <label>To
            <select required value={target} onChange={(e) => setTarget(e.target.value)}>
              <option value="">Choose…</option>
              {active.filter((place) => place.id !== source).map((place) => <option key={place.id} value={place.id}>{place.name}</option>)}
            </select>
          </label>
        </div>
        <div className="lines">
          {lines.map((line, index) => (
            <div key={index} className="row-actions" style={{ justifyContent: 'flex-start' }}>
              <select aria-label="Item" value={line.item_id} onChange={(e) => setLine(index, 'item_id', e.target.value)}>
                <option value="">Choose an item…</option>
                {available.map((item) => <option key={item.id} value={item.id}>{item.name} ({item.sku}) · {heldAt(item.id)} here</option>)}
              </select>
              <input aria-label="Quantity" type="number" min="1" step="1" max={line.item_id ? heldAt(line.item_id) : undefined}
                placeholder="Qty" value={line.quantity} onChange={(e) => setLine(index, 'quantity', e.target.value)} style={{ width: 90 }} />
              {lines.length > 1 && <button type="button" aria-label="Remove line" onClick={() => setLines(lines.filter((_, i) => i !== index))}>×</button>}
            </div>
          ))}
          <div><button type="button" className="link" onClick={() => setLines([...lines, { item_id: '', quantity: '' }])}>+ Add another item</button></div>
        </div>
        {available.length === 0 && <p className="muted">Nothing is held here yet.</p>}
        <label>Note<input maxLength={500} placeholder="Optional" value={note} onChange={(e) => setNote(e.target.value)} /></label>
        <ErrorNotice message={error} />
        <div className="form-actions">
          <button disabled={busy} className="primary">Move</button>
          <button type="button" onClick={onClose}>Cancel</button>
        </div>
      </form>
    </Modal>
  );
}

function PlaceStock({ place, onClose, onMove }: { place: any; onClose: () => void; onMove?: () => void }) {
  const [rows, setRows] = useState<any[] | null>(null);
  const [error, setError] = useState('');

  const load = () => {
    setError('');
    api.get(`/api/inventory/locations/${place.id}/stock`).then(setRows).catch((err) => setError(err.message));
  };
  useEffect(load, [place.id]);

  return (
    <Drawer open title={`Stock at ${place.name}`}
      subtitle={`${place.items} items · ${place.quantity} units · ${money(place.value)} at cost`}
      onClose={onClose}
      footer={<>
        {onMove && rows && rows.length > 0 && <button className="primary" onClick={onMove}>Move stock from here</button>}
        <button onClick={onClose}>Close</button>
      </>}>
      <ErrorNotice message={error} onRetry={load} />
      {!rows && !error && <SkeletonTable rows={5} columns={4} />}
      {rows && rows.length === 0 && <EmptyState compact icon="inventory" title="Nothing here yet" line="Move stock in from another place, or receive a bill into this one." />}
      {rows && rows.length > 0 && (
        <div className="table-wrap" aria-live="polite">
          <table>
            <thead><tr><th>Item</th><th className="num">Here</th><th className="num">Everywhere</th><th className="num">Value here</th></tr></thead>
            <tbody>
              {rows.map((row) => (
                <tr key={row.item.id}>
                  <td className="wrap">{row.item.name}<div className="muted small">{row.item.sku}</div></td>
                  <td className="num">{row.quantity} <span className="muted">{row.item.unit}</span></td>
                  <td className="num">{row.item.quantity}</td>
                  <td className="num">{money(row.item.quantity ? (Number(row.item.stock_value) * row.quantity) / row.item.quantity : 0)}</td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      )}
    </Drawer>
  );
}
