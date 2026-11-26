import { useEffect, useRef, useState } from 'react';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';
import { parseScaleLine, steadyFromHistory } from '@/lib/scaleParse';
import { confirmDialog } from '@/components/ConfirmDialog';

// A direct cable connection to the weighbridge indicator from this computer, using the browser's
// serial port support (Chrome or Edge on Windows, Mac, Linux or ChromeOS). The indicator's RS-232 or
// USB output goes into this PC; the live weight shows here and a ticket is saved with one click.
// Nothing is installed and nothing leaves the PC except the tickets you save.

type Option = { id: string; name: string };
const BAUDS = [1200, 2400, 4800, 9600, 19200, 38400, 57600, 115200];

const stamp = () => {
  const d = new Date();
  const p = (n: number) => String(n).padStart(2, '0');
  return `WB-${d.getFullYear()}${p(d.getMonth() + 1)}${p(d.getDate())}-${p(d.getHours())}${p(d.getMinutes())}${p(d.getSeconds())}`;
};
const localNow = () => { const d = new Date(); d.setMinutes(d.getMinutes() - d.getTimezoneOffset()); return d.toISOString().slice(0, 16); };
const blank = () => ({ ticket_no: stamp(), direction: 'out', vehicle: '', product: '', customer_id: '', gross_kg: '', tare_kg: '' });

export default function WeighbridgeSerial({ sites, customers, onSaved }: { sites: Option[]; customers: Option[]; onSaved: () => void }) {
  const supported = typeof navigator !== 'undefined' && 'serial' in navigator;
  const [baud, setBaud] = useState(9600);
  const [connected, setConnected] = useState(false);
  const [kg, setKg] = useState<number | null>(null);
  const [steady, setSteady] = useState(false);
  const [lastLine, setLastLine] = useState('');
  const [site, setSite] = useState('');
  const [form, setForm] = useState<Record<string, string>>(blank());
  const [saving, setSaving] = useState(false);
  const port = useRef<any>(null);
  const reader = useRef<any>(null);
  const history = useRef<number[]>([]);
  const stopping = useRef(false);

  useEffect(() => { if (!site && sites.length === 1) setSite(sites[0].id); }, [sites]);
  useEffect(() => () => { disconnect(); }, []);

  const connect = async () => {
    try {
      const p = await (navigator as any).serial.requestPort();
      await p.open({ baudRate: baud, dataBits: 8, stopBits: 1, parity: 'none' });
      port.current = p; stopping.current = false; setConnected(true);
      toast.success('Scale connected', { detail: 'The live weight shows below. Change the speed if the numbers look wrong.' });
      readLoop(p);
    } catch (err: any) {
      if (err?.name !== 'NotFoundError') toast.error('Couldn’t open the scale’s port', { detail: err?.message });
    }
  };

  const readLoop = async (p: any) => {
    const decoder = new TextDecoder();
    let buffer = '';
    try {
      while (p.readable && !stopping.current) {
        reader.current = p.readable.getReader();
        try {
          for (;;) {
            const { value, done } = await reader.current.read();
            if (done) break;
            buffer += decoder.decode(value, { stream: true });
            const lines = buffer.split(/\r\n|\r|\n|\x03/);
            buffer = lines.pop() || '';
            if (buffer.length > 200) buffer = buffer.slice(-200);
            for (const line of lines) {
              const r = parseScaleLine(line);
              if (!r) continue;
              history.current = [...history.current.slice(-19), r.kg];
              setKg(r.kg);
              setSteady(r.steady ?? steadyFromHistory(history.current));
              setLastLine(r.raw);
            }
          }
        } finally { reader.current?.releaseLock(); }
      }
    } catch (err: any) {
      if (!stopping.current) toast.error('The scale stopped sending', { detail: err?.message });
    }
    setConnected(false);
  };

  const disconnect = async () => {
    stopping.current = true;
    try { await reader.current?.cancel(); } catch { /* already closed */ }
    try { await port.current?.close(); } catch { /* already closed */ }
    port.current = null; setConnected(false); setKg(null); history.current = [];
  };

  const take = async (field: 'gross_kg' | 'tare_kg') => {
    if (kg === null) return;
    if (!steady && !(await confirmDialog('The weight is still moving. Take it anyway?'))) return;
    setForm((f) => ({ ...f, [field]: String(kg) }));
  };

  const save = async () => {
    if (!site) { toast.error('Choose the site first'); return; }
    if (!form.gross_kg) { toast.error('Take the gross weight first'); return; }
    if (form.tare_kg && Number(form.tare_kg) > Number(form.gross_kg)) { toast.error('Tare is heavier than gross', { detail: 'Check which weighing is which.' }); return; }
    setSaving(true);
    try {
      await rpc('mfg', 'mn_weigh_save', { p_data: { ...form, site_id: site, weighed_at: localNow(), customer_id: form.customer_id || null, tare_kg: form.tare_kg || null } });
      const net = Number(form.gross_kg) - Number(form.tare_kg || 0);
      toast.success(`Ticket ${form.ticket_no} saved`, { detail: `Net ${(net / 1000).toLocaleString(undefined, { maximumFractionDigits: 3 })} t` });
      setForm(blank());
      onSaved();
    } catch (err: any) { toast.error('Couldn’t save the ticket', { detail: err.message }); }
    setSaving(false);
  };

  if (!supported) {
    return (
      <div className="card stack">
        <h3 style={{ margin: 0 }}>Connect the scale directly</h3>
        <p className="muted">Open this page in Chrome or Edge on the computer the weighbridge indicator is plugged into (RS-232 or USB cable). This browser can’t use serial ports.</p>
      </div>
    );
  }

  const set = (k: string) => (e: any) => setForm((f) => ({ ...f, [k]: e.target.value }));
  return (
    <div className="card stack">
      <div style={{ display: 'flex', justifyContent: 'space-between', gap: 8, flexWrap: 'wrap', alignItems: 'center' }}>
        <h3 style={{ margin: 0 }}>Weigh with the scale connected</h3>
        {connected
          ? <button type="button" onClick={disconnect}>Disconnect scale</button>
          : <div style={{ display: 'flex', gap: 8, alignItems: 'end', flexWrap: 'wrap' }}>
              <label className="small">Speed (baud)
                <select value={baud} onChange={(e) => setBaud(Number(e.target.value))}>{BAUDS.map((b) => <option key={b} value={b}>{b}</option>)}</select>
              </label>
              <button type="button" className="primary" onClick={connect}>Connect scale</button>
            </div>}
      </div>
      {!connected && <p className="muted small">Plug the indicator’s RS-232 or USB cable into this computer, set its output to continuous, then connect. Most indicators use 9600; it’s in the indicator’s settings.</p>}
      {connected && (
        <>
          <div aria-live="polite" style={{ display: 'flex', alignItems: 'baseline', gap: 12, flexWrap: 'wrap' }}>
            <strong style={{ fontSize: 40, fontVariantNumeric: 'tabular-nums' }}>{kg === null ? '—' : kg.toLocaleString()} kg</strong>
            {kg !== null && <span className={`badge ${steady ? 'active' : 'draft'}`}>{steady ? 'Steady' : 'Moving'}</span>}
            {kg === null && <span className="muted small">Waiting for the indicator… If nothing shows, try another speed.</span>}
          </div>
          {lastLine && <p className="muted small" style={{ margin: 0 }}>Indicator sent: <code>{lastLine.slice(0, 60)}</code></p>}
          <div style={{ display: 'grid', gridTemplateColumns: 'repeat(auto-fit, minmax(180px, 1fr))', gap: 8 }}>
            <label>Site<select value={site} onChange={(e) => setSite(e.target.value)} required><option value="">Choose</option>{sites.map((s) => <option key={s.id} value={s.id}>{s.name}</option>)}</select></label>
            <label>Ticket number<input value={form.ticket_no} onChange={set('ticket_no')} /></label>
            <label>Direction<select value={form.direction} onChange={set('direction')}><option value="out">Going out (sold or dispatched)</option><option value="in">Coming in</option></select></label>
            <label>Vehicle<input value={form.vehicle} onChange={set('vehicle')} placeholder="Registration" /></label>
            <label>Product<input value={form.product} onChange={set('product')} /></label>
            <label>Customer<select value={form.customer_id} onChange={set('customer_id')}><option value="">None</option>{customers.map((c) => <option key={c.id} value={c.id}>{c.name}</option>)}</select></label>
            <label>Gross (kg)
              <span style={{ display: 'flex', gap: 4 }}><input type="number" value={form.gross_kg} onChange={set('gross_kg')} style={{ flex: 1, minWidth: 0 }} />
              <button type="button" className="small" disabled={kg === null} onClick={() => take('gross_kg')}>Take</button></span></label>
            <label>Tare (kg)
              <span style={{ display: 'flex', gap: 4 }}><input type="number" value={form.tare_kg} onChange={set('tare_kg')} style={{ flex: 1, minWidth: 0 }} />
              <button type="button" className="small" disabled={kg === null} onClick={() => take('tare_kg')}>Take</button></span></label>
          </div>
          <div style={{ display: 'flex', gap: 8, alignItems: 'center', flexWrap: 'wrap' }}>
            <button type="button" className="primary" disabled={saving || !form.gross_kg || !site} aria-busy={saving || undefined} onClick={save}>{saving ? 'Saving…' : 'Save ticket'}</button>
            {form.gross_kg && <span className="muted small">Net {((Number(form.gross_kg) - Number(form.tare_kg || 0)) / 1000).toLocaleString(undefined, { maximumFractionDigits: 3 })} t</span>}
          </div>
        </>
      )}
    </div>
  );
}
