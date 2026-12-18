import Link from 'next/link';
import { useRouter } from 'next/router';
import { FormEvent, useEffect, useRef, useState } from 'react';
import { PageHead } from '@/components/AccountingKit';
import AppShell from '@/components/AppShell';
import ErrorNotice from '@/components/ErrorNotice';
import { celebrate } from '@/components/Celebrate';
import { CourierShip, CourierTracking } from '@/components/CourierPanel';
import InventoryNav, { Attention } from '@/components/InventoryNav';
import Stat from '@/components/ui/Stat';
import styles from '@/styles/inventory.module.css';
import { PickPill, PickSteps, call, ops, qty } from '@/components/OpsKit';
import { SkeletonPage } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { formatDate, queryId, today } from '@/lib/api';
import useSubmit from '@/lib/useSubmit';
import ScanBar, { ScannedItem } from '@/components/ScanBar';
import { confirmDialog } from '@/components/ConfirmDialog';

export default function PickListPage() {
  return <AppShell><PickListApp /></AppShell>;
}

function PickListApp() {
  const router = useRouter();
  const id = queryId(router.query.id as string | undefined);
  const [list, setList] = useState<any>(null);
  const [error, setError] = useState('');
  const [courier, setCourier] = useState(false);

  const load = async () => {
    if (!id) return;
    try {
      setList(await call('pick_list', { p_id: id }));
      setError('');
    } catch (err: any) {
      setError(err.message);
    }
  };
  useEffect(() => {
    load();
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [id]);

  if (!list) return <div className={`stack ${styles.screen}`}><InventoryNav />{error ? <ErrorNotice message={error} onRetry={() => load()} /> : <SkeletonPage />}</div>;

  const cancel = async () => {
    if (!(await confirmDialog(`Cancel ${list.number}? ${list.source_ref} goes back to the waiting list.`))) return;
    try {
      await call('cancel_pick_list', { p_id: list.id });
      toast.success(`${list.number} cancelled`);
      router.push('/dashboard/inventory/shipping');
    } catch (err: any) {
      setError(err.message);
    }
  };

  const units = list.lines.reduce((n: number, l: any) => n + Number(l.quantity || 0), 0);
  const picked = list.lines.reduce((n: number, l: any) => n + Number(l.picked || 0), 0);
  const short = list.lines.filter((l: any) => Number(l.picked) < Number(l.quantity));
  const noBin = list.lines.filter((l: any) => !l.bin);
  const nextStep = list.status === 'open' ? 'Pick the items below, in bin order' : list.status === 'picked' ? 'Pack the picked items into cartons and weigh them'
    : list.status === 'packed' ? 'Book the carrier and mark it shipped' : '';

  return (
    <div className={`stack ${styles.screen}`}>
      <PageHead title={`${list.number} for ${list.source_ref}`} line={<>{list.customer}{list.wave && <> · part of <Link href={`/dashboard/inventory/shipping/wave/${list.wave.id}`}>wave {list.wave.number}</Link></>}</>}>
        <Link className="button" href={`/dashboard/inventory/shipping/slip/${list.id}`}>Packing slip</Link>
        {list.status !== 'shipped' && list.status !== 'cancelled' && <button type="button" className="ghost" onClick={cancel}>Cancel list</button>}
      </PageHead>
      <InventoryNav />
      <div className={ops.spread}>
        <PickSteps status={list.status} />
        <PickPill status={list.status} />
      </div>
      <ErrorNotice message={error} onRetry={() => load()} />
      {nextStep && (
        <Attention title={`Next: ${nextStep}`} points={[
          list.status === 'open' && short.length > 0 && { label: `${short.length} ${short.length === 1 ? 'line' : 'lines'} still to pick` },
          list.status === 'picked' && short.length > 0 && { label: `${short.length} ${short.length === 1 ? 'line was' : 'lines were'} picked short. Check before packing.` },
          noBin.length > 0 && list.status === 'open' && { label: `${noBin.length} ${noBin.length === 1 ? 'item has' : 'items have'} no bin, so look for ${noBin.length === 1 ? 'it' : 'them'} by name`, action: 'Set bins', href: '/dashboard/inventory/bins' },
          !list.ship_to && { label: 'No delivery address yet. Add one below so it prints on the slip.' }
        ]} clear={`Next: ${nextStep}`} />
      )}
      <div className={styles.statRow}>
        <Stat label="Picked" value={`${qty(picked)} of ${qty(units)}`} tone={picked >= units ? 'good' : 'warn'} note={`${list.lines.length} ${list.lines.length === 1 ? 'line' : 'lines'}`} />
        <Stat label="Cartons" value={list.cartons.length} note={list.cartons.length ? `${qty(list.cartons.reduce((n: number, c: any) => n + Number(c.weight_kg || 0), 0))} kg` : 'Not packed yet'} />
      </div>

      {(list.status === 'open' || list.status === 'picked') && <PickSection list={list} onSaved={load} />}
      {(list.status === 'picked' || list.status === 'packed') && <PackSection list={list} onSaved={load} />}
      {list.status === 'packed' && <CourierShip list={list} onShipped={load} onConnection={setCourier} />}
      {list.status === 'packed' && <ShipSection list={list} onSaved={load} courier={courier} />}
      {list.status === 'shipped' && (
        <section className="card">
          <h2 style={{ marginTop: 0 }}>Shipped</h2>
          <p>{list.carrier}{list.service ? ` ${list.service}` : ''} on {formatDate(list.shipped_on)}{list.shipped_by ? ` by ${list.shipped_by}` : ''}.
            {list.tracking_number && <> Tracking <span className={ops.ref}>{list.tracking_number}</span>.</>}</p>
          <PackedSummary list={list} />
        </section>
      )}
      {(list.status === 'shipped' || list.status === 'packed') && <CourierTracking list={list} onChanged={load} />}
      <ShipToSection list={list} onSaved={load} />
    </div>
  );
}

function PickSection({ list, onSaved }: { list: any; onSaved: () => Promise<void> }) {
  const [lines, setLines] = useState<any[]>([]);
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  useEffect(() => {
    setLines(list.lines.map((line: any) => ({ ...line, picked: String(line.picked), from: line.picked_location_id })));
  }, [list]);
  const set = (index: number, changes: any) => setLines(lines.map((line, i) => (i === index ? { ...line, ...changes } : line)));
  // Scan as you pick: each scan adds one to the first line for that item that still needs more
  const latest = useRef(lines);
  latest.current = lines;
  const scan = (code: string, item: ScannedItem) => {
    const rows = latest.current;
    const same = (line: any) => (item && line.item_id === item.item_id) || line.barcode === code || (line.sku && String(line.sku).toLowerCase() === code.toLowerCase());
    const open = rows.findIndex((line) => same(line) && Number(line.picked || 0) < Number(line.quantity));
    if (open < 0) {
      const done = rows.find(same);
      return done ? `${done.description}: all ${qty(done.quantity)} already picked` : '';
    }
    const line = rows[open];
    const next = Number(line.picked || 0) + 1;
    const updated = rows.map((row, i) => (i === open ? { ...row, picked: String(next) } : row));
    latest.current = updated;
    setLines(updated);
    return `${next} of ${qty(line.quantity)} × ${line.description}${line.bin ? ` from ${line.bin}` : ''}`;
  };
  const save = (all: boolean) => run(async () => {
    try {
      const rows = all ? lines.map((line) => ({ ...line, picked: String(line.quantity) })) : lines;
      const status = await call<string>('save_picks', { p_id: list.id, p_lines: rows.map((line) => ({ id: line.id, picked: line.picked || '0', picked_location_id: line.from })) });
      await onSaved();
      toast.success(status === 'picked' ? 'Everything picked' : 'Picks saved', { detail: status === 'picked' ? 'Pack it next' : 'Some lines still need picking' });
    } catch (err: any) {
      setError(err.message);
    }
  });
  return (
    <section className="card">
      <div className={ops.spread}>
        <h2 style={{ margin: 0 }}>Pick</h2>
        <span className="muted small">In bin order, so you walk the shelves once</span>
      </div>
      <div style={{ marginTop: 'var(--s-3)' }}><ScanBar label="Scan as you pick" onScan={scan} /></div>
      <div className="table-wrap" style={{ marginTop: 'var(--s-3)' }}>
        <table>
          <thead><tr><th>Bin</th><th>Item</th><th className="num">Take</th><th className="num">Picked</th><th className={styles.hideSm}>From</th></tr></thead>
          <tbody>
            {lines.map((line, index) => (
              <tr key={line.id}>
                <td>{line.bin ? <span className={ops.bin}>{line.bin}</span> : <span className={`${ops.bin} ${ops.none}`}>No bin</span>}<span className={ops.sub}>{line.location}</span></td>
                <td className="wrap"><span className={ops.title}>{line.description}</span><span className={ops.sub}>{line.sku}{line.barcode ? ` · ${line.barcode}` : ''}</span></td>
                <td className="num">{qty(line.quantity)} <span className="muted">{line.unit}</span></td>
                <td className="num">
                  <input aria-label={`Picked of ${line.description}`} className={ops.pickInput} inputMode="numeric" type="number" min="0" max={line.quantity} step="1"
                    value={line.picked} onChange={(e) => set(index, { picked: e.target.value })} />
                </td>
                <td className={styles.hideSm}>
                  <select aria-label={`Picked from for ${line.description}`} value={line.from} onChange={(e) => set(index, { from: e.target.value })}>
                    {list.places.map((p: any) => <option key={p.id} value={p.id}>{p.name}{p.id === line.location_id ? ' (as invoiced)' : ''}</option>)}
                  </select>
                </td>
              </tr>
            ))}
          </tbody>
        </table>
      </div>
      {lines.some((line) => line.from !== line.location_id) && (
        <p className="muted small">Picking from another place moves the stock there to where the invoice took it, when you ship. Value and the books don't change.</p>
      )}
      <ErrorNotice message={error} />
      <div className="form-actions">
        <button type="button" className="primary" disabled={busy} aria-busy={busy || undefined} onClick={() => save(true)}>{busy ? 'Saving…' : 'Picked everything'}</button>
        <button type="button" disabled={busy} onClick={() => save(false)}>Save picks</button>
      </div>
    </section>
  );
}

const blankCarton = { weight_kg: '', length_cm: '', width_cm: '', height_cm: '', contents: {} as Record<string, string> };

function PackSection({ list, onSaved }: { list: any; onSaved: () => Promise<void> }) {
  const [cartons, setCartons] = useState<any[]>([]);
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  useEffect(() => {
    setCartons(list.cartons.length ? list.cartons.map((c: any) => ({
      weight_kg: String(Number(c.weight_kg)), length_cm: c.length_cm ? String(Number(c.length_cm)) : '', width_cm: c.width_cm ? String(Number(c.width_cm)) : '',
      height_cm: c.height_cm ? String(Number(c.height_cm)) : '', contents: Object.fromEntries(c.contents.map((x: any) => [x.line_id, String(x.quantity)]))
    })) : []);
  }, [list]);
  const packed = (lineId: string) => cartons.reduce((sum, c) => sum + Number(c.contents[lineId] || 0), 0);
  const remaining = list.lines.filter((line: any) => packed(line.id) < Number(line.picked));
  const oneCarton = () => setCartons([{ ...blankCarton, contents: Object.fromEntries(list.lines.map((line: any) => [line.id, String(line.picked)])) }]);
  const setCarton = (index: number, changes: any) => setCartons(cartons.map((c, i) => (i === index ? { ...c, ...changes } : c)));

  const save = (done: boolean) => run(async () => {
    try {
      await call('save_cartons', { p_id: list.id, p_done: done, p_cartons: cartons.map((c) => ({
        weight_kg: c.weight_kg, length_cm: c.length_cm, width_cm: c.width_cm, height_cm: c.height_cm,
        contents: Object.entries(c.contents).filter(([, q]) => Number(q) > 0).map(([line_id, q]) => ({ line_id, quantity: q }))
      })) });
      await onSaved();
      toast.success(done ? 'Packed' : 'Cartons saved', { detail: done ? 'Ship it next' : undefined });
    } catch (err: any) {
      setError(err.message);
    }
  });

  if (list.status === 'packed') return <section className="card"><h2 style={{ marginTop: 0 }}>Packed</h2><PackedSummary list={list} /></section>;

  return (
    <section className="card">
      <div className={ops.spread}>
        <h2 style={{ margin: 0 }}>Pack</h2>
        <div className={ops.row}>
          <button type="button" className="small" onClick={oneCarton}>Everything in one carton</button>
          <button type="button" className="small" onClick={() => setCartons([...cartons, { ...blankCarton, contents: {} }])}>Add a carton</button>
        </div>
      </div>
      {cartons.length === 0 && <p className="muted">Add a carton, or put everything in one, then weigh it.</p>}
      <div className="stack" style={{ gap: 'var(--s-3)', marginTop: 'var(--s-3)' }}>
        {cartons.map((carton, index) => (
          <div key={index} className={ops.carton}>
            <div className={ops.cartonHead}>
              <strong style={{ flex: '0 0 auto', alignSelf: 'center' }}>Carton {index + 1}</strong>
              <label>Weight (kg)<input type="number" min="0.001" step="0.001" required value={carton.weight_kg} onChange={(e) => setCarton(index, { weight_kg: e.target.value })} /></label>
              <label>Length (cm)<input type="number" min="0" step="0.1" value={carton.length_cm} onChange={(e) => setCarton(index, { length_cm: e.target.value })} /></label>
              <label>Width (cm)<input type="number" min="0" step="0.1" value={carton.width_cm} onChange={(e) => setCarton(index, { width_cm: e.target.value })} /></label>
              <label>Height (cm)<input type="number" min="0" step="0.1" value={carton.height_cm} onChange={(e) => setCarton(index, { height_cm: e.target.value })} /></label>
              <button type="button" className="icon-button" aria-label={`Remove carton ${index + 1}`} onClick={async () => { if (Object.values(carton.contents).some((v) => Number(v) > 0) && !(await confirmDialog(`Remove carton ${index + 1} and what is in it?`))) return; setCartons(cartons.filter((_, i) => i !== index)); }}>×</button>
            </div>
            <div className={ops.contents}>
              {list.lines.map((line: any) => (
                <div key={line.id} className={ops.contentRow}>
                  <span>{line.description} <span className="muted">({qty(line.picked)} picked)</span></span>
                  <input aria-label={`${line.description} in carton ${index + 1}`} type="number" min="0" step="1" placeholder="0"
                    value={carton.contents[line.id] || ''} onChange={(e) => setCarton(index, { contents: { ...carton.contents, [line.id]: e.target.value } })} />
                </div>
              ))}
            </div>
          </div>
        ))}
      </div>
      {cartons.length > 0 && remaining.length > 0 && (
        <p className="muted small" role="status">Still to pack: {remaining.map((line: any) => `${qty(Number(line.picked) - packed(line.id))} × ${line.description}`).join(', ')}</p>
      )}
      <ErrorNotice message={error} />
      <div className="form-actions">
        <button type="button" className="primary" disabled={busy || cartons.length === 0 || remaining.length > 0} aria-busy={busy || undefined} onClick={() => save(true)}>{busy ? 'Saving…' : 'Mark packed'}</button>
        <button type="button" disabled={busy || cartons.length === 0} onClick={() => save(false)}>Save cartons</button>
      </div>
    </section>
  );
}

function PackedSummary({ list }: { list: any }) {
  const byId = Object.fromEntries(list.lines.map((line: any) => [line.id, line]));
  return (
    <div className="table-wrap">
      <table>
        <thead><tr><th>Carton</th><th className="num">Weight</th><th className={styles.hideSm}>Size</th><th>Inside</th></tr></thead>
        <tbody>
          {list.cartons.map((c: any) => (
            <tr key={c.id}>
              <td>{c.number} of {list.cartons.length}</td>
              <td className="num">{qty(c.weight_kg)} kg</td>
              <td className={styles.hideSm}>{c.length_cm ? `${qty(c.length_cm)} × ${qty(c.width_cm)} × ${qty(c.height_cm)} cm` : <span className="muted">Not given</span>}</td>
              <td className="wrap small">{c.contents.map((x: any) => `${x.quantity} × ${byId[x.line_id]?.description || 'item'}`).join(', ')}</td>
            </tr>
          ))}
        </tbody>
      </table>
    </div>
  );
}

function ShipSection({ list, onSaved, courier = false }: { list: any; onSaved: () => Promise<void>; courier?: boolean }) {
  const [form, setForm] = useState({ carrier: '', service: '', tracking_number: '', shipped_on: today() });
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const submit = (event: FormEvent) => {
    event.preventDefault();
    const button = (event.nativeEvent as SubmitEvent).submitter as HTMLElement | null;
    run(async () => {
      try {
        const result = await call('ship_pick_list', { p_id: list.id, p_data: form });
        await onSaved();
        celebrate({ from: button || undefined });
        toast.success(`${list.source_ref} is on its way`, { detail: result.moves ? `${result.moves} stock ${result.moves === 1 ? 'move' : 'moves'} posted between places` : `${list.customer} is all set` });
      } catch (err: any) {
        setError(err.message);
      }
    });
  };
  return (
    <section className="card">
      <h2 style={{ marginTop: 0 }}>{courier ? 'Or ship another way' : 'Ship'}</h2>
      <div className={ops.slot} style={{ marginBottom: 'var(--s-3)' }}>
        {courier
          ? <span>Own van, collected, or a label made somewhere else? Type the carrier and tracking number here instead.</span>
          : <span><strong>Carrier labels: not connected.</strong> Make the label on your carrier's site and type the tracking number here.</span>}
      </div>
      <form onSubmit={submit}>
        <div className="form-grid">
          <label>Carrier<input required maxLength={80} list="carriers" placeholder="e.g. UPS, DPD, Own van, Collected" value={form.carrier} onChange={(e) => setForm({ ...form, carrier: e.target.value })} /></label>
          <datalist id="carriers">{['UPS', 'FedEx', 'DHL', 'DPD', 'USPS', 'Royal Mail', 'Own van', 'Collected'].map((c) => <option key={c} value={c} />)}</datalist>
          <label>Service<input maxLength={80} placeholder="e.g. Next day" value={form.service} onChange={(e) => setForm({ ...form, service: e.target.value })} /></label>
          <label>Tracking number<input maxLength={100} value={form.tracking_number} onChange={(e) => setForm({ ...form, tracking_number: e.target.value })} /></label>
          <label>Ship date<input type="date" required value={form.shipped_on} onChange={(e) => setForm({ ...form, shipped_on: e.target.value })} /></label>
        </div>
        <ErrorNotice message={error} />
        <div className="form-actions"><button className="primary" disabled={busy} aria-busy={busy || undefined}>{busy ? 'Shipping…' : 'Mark shipped'}</button></div>
      </form>
    </section>
  );
}

function ShipToSection({ list, onSaved }: { list: any; onSaved: () => Promise<void> }) {
  const [editing, setEditing] = useState(false);
  const [shipTo, setShipTo] = useState(list.ship_to || '');
  const [notes, setNotes] = useState(list.notes || '');
  const { busy, run } = useSubmit();
  const save = () => run(async () => {
    try {
      await call('save_ship_to', { p_id: list.id, p_ship_to: shipTo, p_notes: notes });
      await onSaved();
      setEditing(false);
      toast.success('Saved');
    } catch (err: any) {
      toast.error('Could not save', { detail: err.message });
    }
  });
  return (
    <section className="card">
      <div className={ops.spread}>
        <h2 style={{ margin: 0 }}>Deliver to</h2>
        {!editing && list.status !== 'cancelled' && <button type="button" className="small" aria-label="Change delivery address" onClick={() => setEditing(true)}>Change</button>}
      </div>
      {editing ? (
        <div className="stack" style={{ gap: 8, marginTop: 8 }}>
          <label>Address<textarea rows={4} maxLength={500} value={shipTo} onChange={(e) => setShipTo(e.target.value)} /></label>
          <label>Notes for the packer<input maxLength={500} value={notes} onChange={(e) => setNotes(e.target.value)} /></label>
          <div className="form-actions"><button type="button" disabled={busy} aria-busy={busy || undefined} onClick={save}>{busy ? 'Saving…' : 'Save address'}</button><button type="button" onClick={() => setEditing(false)}>Cancel</button></div>
        </div>
      ) : (
        <>
          <p className={ops.address}>{list.ship_to || <span className="muted">No address on the customer. Add one so it prints on the packing slip.</span>}</p>
          {list.notes && <p className="muted small">{list.notes}</p>}
        </>
      )}
    </section>
  );
}
