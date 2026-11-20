import { useEffect, useMemo, useState } from 'react';
import { toast } from '@/components/Toast';
import { formatDate } from '@/lib/api';
import { rpc } from '@/lib/db';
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
  const load = () => rpc('commerce', 'ir_family_get', { p_customer: customerId }).then((d: any) => setLink(d || null)).catch(() => setLink(null));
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
