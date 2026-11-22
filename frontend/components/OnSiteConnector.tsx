import { useMemo, useState } from 'react';
import { toast } from '@/components/Toast';

// Set-up card for the on-site connector (public/connectors/getly-connector.js): a small program that
// runs on any PC or box on the site network, reads meters, SCADA/PLC tags or networked weighbridge
// indicators over Modbus TCP or a text stream, and posts the values to a connected device's key.
// This card writes the config file from what the person picks; the device key is pasted in by them
// (Get-ly only shows a key once, when it is made).

type Meter = { id: string; name: string; iot_device_id: string | null; iot_metric: string | null; iot_kind: string | null };
type Point = { meter: string; host: string; port: string; unit_id: string; address: string; fn: string; type: string; word_order: string; scale: string };

const TYPES: [string, string][] = [['float32', '32-bit decimal (float32)'], ['uint32', '32-bit whole number (uint32)'], ['int32', '32-bit signed (int32)'], ['uint16', '16-bit whole number (uint16)'], ['int16', '16-bit signed (int16)'], ['float64', '64-bit decimal (float64)']];
const blank = (meter = ''): Point => ({ meter, host: '', port: '502', unit_id: '1', address: '', fn: '3', type: 'float32', word_order: 'big', scale: '1' });

export default function OnSiteConnector({ meters, devices }: { meters: Meter[]; devices: { id: string; name: string }[] }) {
  const linked = meters.filter((m) => m.iot_device_id);
  const [points, setPoints] = useState<Point[]>([]);
  const [draft, setDraft] = useState<Point>(blank(linked[0]?.id || ''));

  const config = useMemo(() => {
    const byDevice = new Map<string, any>();
    for (const p of points) {
      const m = meters.find((x) => x.id === p.meter);
      if (!m?.iot_device_id) continue;
      const key = `${m.iot_device_id}|${p.host}|${p.port}|${p.unit_id}`;
      const dev = devices.find((d) => d.id === m.iot_device_id);
      const src = byDevice.get(key) || {
        name: `${dev?.name || m.name} at ${p.host}`, type: 'modbus', host: p.host, port: Number(p.port) || 502, unit_id: Number(p.unit_id) || 1,
        device_key: `iotk_PASTE_THE_KEY_OF_${(dev?.name || 'DEVICE').toUpperCase().replace(/[^A-Z0-9]+/g, '_')}`, points: []
      };
      src.points.push({ metric: m.iot_metric || 'energy', address: Number(p.address), function: Number(p.fn), type: p.type, word_order: p.word_order, scale: Number(p.scale) || 1, unit: m.iot_kind === 'register' ? 'kWh' : undefined });
      byDevice.set(key, src);
    }
    return JSON.stringify({ every_seconds: 60, sources: Array.from(byDevice.values()) }, null, 2);
  }, [points, meters, devices]);

  const add = () => {
    if (!draft.meter || !draft.host.trim() || draft.address === '') { toast.error('Pick the meter, its IP address and the register'); return; }
    if (!/^\d+$/.test(draft.address)) { toast.error('The register address is a whole number, like 0 or 30073'); return; }
    setPoints((p) => [...p, { ...draft, host: draft.host.trim() }]);
    setDraft({ ...blank(draft.meter), host: draft.host, port: draft.port, unit_id: draft.unit_id });
  };

  const download = () => {
    const url = URL.createObjectURL(new Blob([config], { type: 'application/json' }));
    const a = document.createElement('a'); a.href = url; a.download = 'getly-connector.json'; a.click();
    setTimeout(() => URL.revokeObjectURL(url), 1000);
  };

  const set = (k: keyof Point) => (e: any) => setDraft((d) => ({ ...d, [k]: e.target.value }));
  return (
    <div className="card stack">
      <h3 style={{ margin: 0 }}>Connect meters on site (Modbus TCP)</h3>
      <p className="muted">
        For meters, AMR concentrators, inverters, PLCs or a SCADA gateway that speak Modbus TCP. The Get-ly connector runs on any computer on the
        same network (Windows, Mac, Linux or a Raspberry Pi with Node.js 18+), reads the registers you choose every minute and sends them here. It only reads,
        never writes, and keeps readings through internet outages for up to 7 days.
      </p>
      <ol className="small" style={{ margin: 0, paddingLeft: 18 }}>
        <li>Connect each meter to a device above (Connect), and copy the device’s key from <a href="/saas/iot/devices">Devices</a>.</li>
        <li>Add the meter’s registers below (from the meter’s Modbus register list), then download the config and paste in the keys.</li>
        <li>Put <a href="/connectors/getly-connector.js" download>getly-connector.js</a> and the config in one folder on the site PC and run <code>node getly-connector.js --test</code> to check the values, then <code>node getly-connector.js</code>.</li>
      </ol>
      {linked.length === 0
        ? <p className="muted small">Connect a meter to a device first; the connector sends each meter’s readings with its device’s key.</p>
        : (
          <>
            <div style={{ display: 'grid', gridTemplateColumns: 'repeat(auto-fit, minmax(150px, 1fr))', gap: 8, alignItems: 'end' }}>
              <label>Meter<select value={draft.meter} onChange={set('meter')}>{linked.map((m) => <option key={m.id} value={m.id}>{m.name}</option>)}</select></label>
              <label>IP address<input value={draft.host} onChange={set('host')} placeholder="192.168.1.50" /></label>
              <label>Port<input value={draft.port} onChange={set('port')} inputMode="numeric" /></label>
              <label>Unit id<input value={draft.unit_id} onChange={set('unit_id')} inputMode="numeric" /></label>
              <label>Register address<input value={draft.address} onChange={set('address')} inputMode="numeric" placeholder="0" /></label>
              <label>Register kind<select value={draft.fn} onChange={set('fn')}><option value="3">Holding (function 3)</option><option value="4">Input (function 4)</option></select></label>
              <label>Number format<select value={draft.type} onChange={set('type')}>{TYPES.map(([v, l]) => <option key={v} value={v}>{l}</option>)}</select></label>
              <label>Word order<select value={draft.word_order} onChange={set('word_order')}><option value="big">High word first (most meters)</option><option value="little">Low word first</option></select></label>
              <label>Multiply by<input value={draft.scale} onChange={set('scale')} inputMode="decimal" title="For example 0.001 to turn Wh into kWh" /></label>
              <button type="button" onClick={add}>Add register</button>
            </div>
            {points.length > 0 && (
              <>
                <pre className="small" style={{ maxHeight: 260, overflow: 'auto', background: 'var(--surface-2, #f6f7f9)', padding: 12, borderRadius: 8, margin: 0 }}>{config}</pre>
                <div style={{ display: 'flex', gap: 8, flexWrap: 'wrap' }}>
                  <button type="button" className="primary" onClick={download}>Download config</button>
                  <a className="button" href="/connectors/getly-connector.js" download>Download connector</a>
                  <button type="button" className="ghost" onClick={() => setPoints([])}>Start again</button>
                </div>
                <p className="muted small" style={{ margin: 0 }}>Replace each <code>iotk_PASTE_…</code> with that device’s key, and keep the file private.</p>
              </>
            )}
          </>
        )}
    </div>
  );
}
