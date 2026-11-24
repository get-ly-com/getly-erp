import { useEffect, useMemo, useState } from 'react';
import { toast } from '@/components/Toast';
import Modal from '@/components/Modal';
import { parseCsv } from '@/lib/csv';
import { formatDate } from '@/lib/api';
import { rpc, rpcMaybe } from '@/lib/db';
import { nest, parsePieces } from '@/lib/nesting';
import useSubmit from '@/lib/useSubmit';

// Lays a cutting list's pieces onto stock bars and shows the offcuts
export function NestingPanel({ record }: { record: any }) {
  const [stock, setStock] = useState<number>(Number(record.data?.stock_length) || 6000);
  const [kerf, setKerf] = useState(3);
  const pieces = useMemo(() => parsePieces(record.data?.pieces || ''), [record.data?.pieces]);
  const result = useMemo(() => (stock > 0 ? nest(pieces, stock, kerf) : null), [pieces, stock, kerf]);
  if (!pieces.length) return <p className="muted small">Write pieces as “2400 x 3”, one per line, to work out the bars needed.</p>;
  return (
    <div className="stack">
      <h3>Bars needed</h3>
      <div style={{ display: 'flex', gap: 8 }}>
        <label className="field">Stock length (mm)<input type="number" min="1" value={stock} onChange={(e) => setStock(Number(e.target.value))} /></label>
        <label className="field">Saw kerf (mm)<input type="number" min="0" value={kerf} onChange={(e) => setKerf(Number(e.target.value))} /></label>
      </div>
      {result && (
        <>
          <p><strong>{result.bars.length} bars</strong> of {stock} mm for {result.pieces} pieces · offcut waste {result.wastePct.toFixed(1)}%</p>
          {result.tooLong.length > 0 && (
            <p className="error">{result.tooLong.length} piece{result.tooLong.length === 1 ? ' is' : 's are'} longer than the stock: {Array.from(new Set(result.tooLong)).join(', ')} mm</p>
          )}
          <div className="stack" style={{ gap: 6 }}>
            {result.bars.map((bar, n) => (
              <div key={n} style={{ display: 'flex', alignItems: 'center', gap: 8 }}>
                <span className="muted small" style={{ width: 28 }}>{n + 1}</span>
                <div style={{ display: 'flex', flex: 1, height: 22, background: 'var(--sunken)', borderRadius: 4, overflow: 'hidden' }}
                  title={`${bar.cuts.join(' + ')} mm, offcut ${bar.offcut} mm`}>
                  {bar.cuts.map((c, i) => (
                    <div key={i} style={{ width: `${(c / stock) * 100}%`, background: 'var(--accent)', borderRight: '2px solid var(--surface)', color: '#fff', fontSize: 11, paddingLeft: 3, overflow: 'hidden', whiteSpace: 'nowrap' }}>{c}</div>
                  ))}
                </div>
                <span className="muted small" style={{ width: 70, textAlign: 'right' }}>{bar.offcut} left</span>
              </div>
            ))}
          </div>
        </>
      )}
    </div>
  );
}

// Share a record's photos with the customer by an expiring link
export function SharePanel({ record, onChanged }: { record: any; onChanged: () => void }) {
  const { busy, run } = useSubmit();
  const live = record.share_token && record.share_expires && new Date(record.share_expires) > new Date();
  const url = live && typeof window !== 'undefined' ? `${window.location.origin}/gallery/${record.share_token}` : '';
  const share = (days: number | null) => run(async () => {
    try {
      await rpc('commerce', 'ir_share', { p_id: record.id, p_days: days });
      toast.success(days ? 'Link ready' : 'Link turned off');
      onChanged();
    } catch (err: any) { toast.error('Could not change the link', { detail: err.message }); }
  });
  return (
    <div className="stack">
      <h3>Share with the customer</h3>
      {live ? (
        <>
          <div style={{ display: 'flex', gap: 8 }}>
            <input readOnly value={url} aria-label="Share link" onFocus={(e) => e.target.select()} />
            <button onClick={() => { navigator.clipboard?.writeText(url); toast.success('Link copied'); }}>Copy</button>
          </div>
          <p className="muted small">Works until {formatDate(record.share_expires)}. Shows the title, date and photos only.</p>
          <div className="actions">
            <button className="ghost" disabled={busy} onClick={() => share(30)}>Extend 30 days</button>
            <button className="ghost" disabled={busy} onClick={() => share(null)}>Turn off link</button>
          </div>
        </>
      ) : (
        <div className="actions">
          <button disabled={busy || !(record.photos || []).length} onClick={() => share(30)}>Create a 30-day link</button>
          {!(record.photos || []).length && <span className="muted small">Add photos first.</span>}
        </div>
      )}
    </div>
  );
}

// Private family page for the record's customer (e.g. a parent): their register entries and fees
export function FamilyPanel({ customerId }: { customerId: string }) {
  const { busy, run } = useSubmit();
  const [link, setLink] = useState<{ token: string; expires: string } | null>(null);
  const load = () => rpcMaybe('commerce', 'ir_family_get', { p_customer: customerId }).then((d: any) => setLink(d || null)).catch(() => setLink(null));
  useEffect(() => { load(); }, [customerId]); // eslint-disable-line react-hooks/exhaustive-deps
  const url = link && typeof window !== 'undefined' ? `${window.location.origin}/family/${link.token}` : '';
  const share = (days: number | null) => run(async () => {
    try {
      await rpc('commerce', 'ir_family_share', { p_customer: customerId, p_days: days });
      toast.success(days ? 'Family page ready' : 'Family page turned off');
      await load();
    } catch (err: any) { toast.error('Could not change the family page', { detail: err.message }); }
  });
  return (
    <div className="stack">
      <h3>Family page</h3>
      {link ? (
        <>
          <div style={{ display: 'flex', gap: 8 }}>
            <input readOnly value={url} aria-label="Family page link" onFocus={(e) => e.target.select()} />
            <button onClick={() => { navigator.clipboard?.writeText(url); toast.success('Link copied'); }}>Copy</button>
          </div>
          <p className="muted small">Works until {formatDate(link.expires)}. Shows this family&rsquo;s updates and fees with pay links, nothing else.</p>
          <div className="actions">
            <button className="ghost" disabled={busy} onClick={() => share(90)}>Extend 90 days</button>
            <button className="ghost" disabled={busy} onClick={() => share(null)}>Turn off</button>
          </div>
        </>
      ) : (
        <div className="actions">
          <button disabled={busy} onClick={() => share(90)}>Create a family page link</button>
          <span className="muted small">A private page parents open on their phone, no account needed.</span>
        </div>
      )}
    </div>
  );
}

// Door controllers for "Door access" records: add a controller (key shown once), see recent attempts
export function DoorPanel({ canManage }: { canManage: boolean }) {
  const { busy, run } = useSubmit();
  const [view, setView] = useState<{ devices: any[]; events: any[] } | null>(null);
  const [name, setName] = useState('');
  const [block, setBlock] = useState('');
  const [newKey, setNewKey] = useState('');
  const load = () => rpc('commerce', 'door_overview', {}).then((d: any) => setView(d)).catch(() => setView({ devices: [], events: [] }));
  useEffect(() => { load(); }, []);
  const add = () => run(async () => {
    try {
      const d: any = await rpc('commerce', 'door_device_add', { p_name: name, p_block_overdue_days: block ? Number(block) : null });
      setNewKey(d.key); setName(''); setBlock(''); toast.success('Door controller added'); await load();
    } catch (err: any) { toast.error('Could not add the controller', { detail: err.message }); }
  });
  const off = (id: string) => run(async () => {
    try { await rpc('commerce', 'door_device_off', { p_id: id }); await load(); } catch (err: any) { toast.error('Could not turn it off', { detail: err.message }); }
  });
  return (
    <div className="stack">
      <h3>Door controllers</h3>
      <p className="muted small">Your installer sets each controller to call Get-ly&rsquo;s <code>door_check</code> with its key, the code entered and the door name. The door opens only when Get-ly answers granted.</p>
      {(view?.devices || []).map((d) => (
        <div key={d.id} style={{ display: 'flex', justifyContent: 'space-between', gap: 8 }}>
          <span>{d.name}{!d.active && ' (off)'} <span className="muted small">{d.last_seen ? `last seen ${formatDate(d.last_seen)}` : 'not used yet'}{d.block_overdue_days ? ` · refuses fees ${d.block_overdue_days}+ days overdue` : ''}</span></span>
          {canManage && d.active && <button className="ghost" disabled={busy} onClick={() => off(d.id)}>Turn off</button>}
        </div>
      ))}
      {newKey && <div className="card"><p className="small">Controller key, shown once. Give it to your installer:</p><input readOnly value={newKey} aria-label="Controller key" onFocus={(e) => e.target.select()} /></div>}
      {canManage && (
        <div style={{ display: 'flex', gap: 8, flexWrap: 'wrap', alignItems: 'end' }}>
          <label className="field">Controller name<input value={name} onChange={(e) => setName(e.target.value)} placeholder="Front door" /></label>
          <label className="field">Refuse if fees overdue (days)<input type="number" min="1" max="365" value={block} onChange={(e) => setBlock(e.target.value)} placeholder="Off" /></label>
          <button disabled={busy || !name.trim()} onClick={add}>Add controller</button>
        </div>
      )}
      {(view?.events || []).length > 0 && (
        <details>
          <summary className="small">Recent attempts</summary>
          <ul className="small">
            {view!.events.map((e, n) => (
              <li key={n}>{formatDate(e.at)} {new Date(e.at).toLocaleTimeString()} · {e.door || e.device} · {e.granted ? 'Opened' : 'Refused'} ({e.reason}){e.record ? ` · ${e.record}` : ''}</li>
            ))}
          </ul>
        </details>
      )}
    </div>
  );
}

// Supplier feed for travel agencies: upload flight fares or hotel rates, preview row errors, then import.
// Re-importing the same supplier + route/property + class/room + dates updates the rate instead of adding a copy.
const FEED_COLUMNS = ['supplier', 'type', 'route_or_property', 'valid_from', 'valid_to', 'class_or_room', 'currency', 'net_cost', 'sell_price', 'availability'];
const FEED_SAMPLE = [
  'Emirates,flight,DXB-LHR,2026-12-01,2027-03-31,Economy Saver,USD,612,689,40',
  'Marriott,hotel,JW Marriott Marquis Dubai,2026-12-15,2027-01-15,Deluxe King,AED,820,960,15'
];

export function SupplierFeed({ onClose, onDone }: { onClose: () => void; onDone: () => void }) {
  const { busy, run } = useSubmit();
  const [rows, setRows] = useState<Record<string, string>[] | null>(null);
  const [fileName, setFileName] = useState('');
  const [readError, setReadError] = useState('');
  const [preview, setPreview] = useState<any | null>(null);
  const [done, setDone] = useState<any | null>(null);

  const template = () => {
    const blob = new Blob([`${FEED_COLUMNS.join(',')}\n${FEED_SAMPLE.join('\n')}\n`], { type: 'text/csv' });
    const a = document.createElement('a');
    a.href = URL.createObjectURL(blob); a.download = 'supplier-feed-template.csv'; a.click();
    setTimeout(() => URL.revokeObjectURL(a.href), 1000);
  };

  const read = async (file?: File) => {
    if (!file) return;
    setFileName(file.name); setReadError(''); setRows(null); setPreview(null); setDone(null);
    const table = parseCsv(await file.text()).filter((r) => r.some((c) => c.trim()));
    if (table.length < 2) { setReadError('The file needs a header row and at least one rate.'); return; }
    if (table.length > 2001) { setReadError(`The file has ${(table.length - 1).toLocaleString()} rows. Import up to 2,000 at a time.`); return; }
    const head = table[0].map((c) => c.trim().toLowerCase().replace(/\s+/g, '_'));
    const missing = FEED_COLUMNS.filter((c) => c !== 'valid_to' && c !== 'availability' && !head.includes(c));
    if (missing.length) { setReadError(`Missing ${missing.length === 1 ? 'column' : 'columns'}: ${missing.join(', ')}. Download the template to see the layout.`); return; }
    const parsed = table.slice(1).map((r) => Object.fromEntries(head.map((c, n) => [c, (r[n] ?? '').trim()])));
    setRows(parsed);
    run(async () => {
      try { setPreview(await rpc('commerce', 'tr_feed_import', { p_rows: parsed, p_commit: false })); }
      catch (err: any) { setReadError(err.message); }
    });
  };

  const commit = () => run(async () => {
    try {
      const r: any = await rpc('commerce', 'tr_feed_import', { p_rows: rows, p_commit: true });
      setDone(r); toast.success(`${r.inserted} added, ${r.updated} updated`); onDone();
    } catch (err: any) { toast.error('Import failed', { detail: err.message }); }
  });

  const shown = done || preview;
  const errors = (shown?.lines || []).filter((l: any) => l.action === 'error');
  const good = (shown?.lines || []).filter((l: any) => l.action !== 'error');

  return (
    <Modal title="Supplier feed" onClose={onClose}>
      <div className="stack">
        <p className="muted small">Upload flight fares or hotel rates from a supplier as CSV. A rate with the same supplier, route or property, class or room and dates as one you already have is updated, not duplicated. Live GDS feeds are not included.</p>
        {!done && (
          <div style={{ display: 'flex', gap: 8, flexWrap: 'wrap', alignItems: 'center' }}>
            <button type="button" onClick={template}>Download template</button>
            <label className="button">{fileName ? 'Choose another file' : 'Choose CSV file'}
              <input type="file" className="sr-only" accept=".csv,text/csv" onChange={(e) => { read(e.target.files?.[0]); e.target.value = ''; }} />
            </label>
            {fileName && <span className="muted small">{fileName}</span>}
          </div>
        )}
        <div role="status" aria-live="polite">
          {readError && <p className="small" style={{ color: 'var(--danger, #b42318)' }}>{readError}</p>}
          {busy && !shown && <p className="muted small">Checking {rows?.length.toLocaleString()} rows…</p>}
          {shown && (
            <p><strong>{shown.inserted}</strong> new, <strong>{shown.updated}</strong> {shown.updated === 1 ? 'update' : 'updates'}{errors.length ? <>, <strong>{errors.length}</strong> with errors{done ? ' (not saved)' : ' (will be skipped)'}</> : ''}.{done ? ' Saved.' : ''}</p>
          )}
        </div>
        {errors.length > 0 && (
          <div className="table-wrap">
            <table>
              <caption className="sr-only">Rows with errors</caption>
              <thead><tr><th scope="col" className="num">Row</th><th scope="col">Problem</th></tr></thead>
              <tbody>{errors.slice(0, 50).map((l: any) => <tr key={l.row}><td className="num">{l.row + 1}</td><td className="wrap">{l.errors.join('; ')}</td></tr>)}</tbody>
            </table>
            <p className="muted small">Row numbers match the spreadsheet (the header is row 1).{errors.length > 50 ? ` Showing the first 50 of ${errors.length}.` : ''}</p>
          </div>
        )}
        {good.length > 0 && (
          <div className="table-wrap">
            <table>
              <caption className="sr-only">Rates to import</caption>
              <thead><tr><th scope="col">Action</th><th scope="col">Supplier</th><th scope="col">Route or property</th><th scope="col">Class or room</th><th scope="col" className="num">Net</th><th scope="col" className="num">Sell</th></tr></thead>
              <tbody>{good.slice(0, 20).map((l: any) => (
                <tr key={l.row}><td><span className={`badge ${l.action === 'insert' ? 'success' : ''}`}>{l.action === 'insert' ? 'New' : 'Update'}</span></td>
                  <td>{l.supplier}</td><td className="wrap">{l.route_or_property}</td><td className="wrap">{l.class_or_room}</td>
                  <td className="num">{l.currency} {Number(l.net_cost).toLocaleString()}</td><td className="num">{l.currency} {Number(l.sell_price).toLocaleString()}</td></tr>))}
              </tbody>
            </table>
            {good.length > 20 && <p className="muted small">Showing the first 20 of {good.length.toLocaleString()}.</p>}
          </div>
        )}
        <div className="actions">
          <button type="button" onClick={onClose}>{done ? 'Close' : 'Cancel'}</button>
          {!done && <button className="primary" disabled={busy || !preview || good.length === 0} onClick={commit}>{busy && preview ? 'Importing…' : `Import ${good.length || ''} ${good.length === 1 ? 'rate' : 'rates'}`}</button>}
        </div>
      </div>
    </Modal>
  );
}
