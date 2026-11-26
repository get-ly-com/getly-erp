import { useMemo, useState } from 'react';
import { toast } from '@/components/Toast';

// Set-up card for the on-site connector (public/connectors/getly-connector.js): a small program that
// runs on any PC or box on the site network, reads meters, SCADA/PLC tags or networked weighbridge
// indicators over Modbus TCP, DLMS/COSEM or a text stream, and posts the values to a connected device's key.
// This card writes the config file from what the person picks; the device key is pasted in by them
// (Get-ly only shows a key once, when it is made). A DLMS password, if used, is typed by them too.

type Meter = { id: string; name: string; iot_device_id: string | null; iot_metric: string | null; iot_kind: string | null };
type Protocol = 'modbus' | 'dlms';
type Point = {
  protocol: Protocol; meter: string; host: string; port: string;
  unit_id: string; address: string; fn: string; type: string; word_order: string;            // Modbus
  transport: string; security: string; client: string; logical: string; physical: string; obis: string; cls: string; // DLMS
  ciphering: string; title: string; auth: string; suite: string; dedicated: boolean; ka: string; signing: boolean;           // DLMS high security
  scale: string;
};

const TYPES: [string, string][] = [['float32', '32-bit decimal (float32)'], ['uint32', '32-bit whole number (uint32)'], ['int32', '32-bit signed (int32)'], ['uint16', '16-bit whole number (uint16)'], ['int16', '16-bit signed (int16)'], ['float64', '64-bit decimal (float64)']];
const OBIS: [string, string][] = [
  ['1.0.1.8.0.255', 'Import energy, total (1.8.0)'], ['1.0.2.8.0.255', 'Export energy, total (2.8.0)'],
  ['1.0.1.8.1.255', 'Import energy, rate 1'], ['1.0.1.8.2.255', 'Import energy, rate 2'],
  ['1.0.1.7.0.255', 'Import power now'], ['1.0.32.7.0.255', 'Voltage L1'], ['1.0.31.7.0.255', 'Current L1'], ['', 'Other OBIS code…']
];
const blank = (meter = '', protocol: Protocol = 'modbus'): Point => ({
  protocol, meter, host: '', port: protocol === 'dlms' ? '4059' : '502', unit_id: '1', address: '', fn: '3', type: 'float32', word_order: 'big',
  transport: 'wrapper', security: 'low', client: '17', logical: '1', physical: '17', obis: '1.0.1.8.0.255', cls: '3', scale: protocol === 'dlms' ? '0.001' : '1',
  ciphering: 'encrypted', title: '', auth: 'gmac', suite: '0', dedicated: false, ka: '', signing: false
});
const CLIENT_FOR: Record<string, string> = { none: '16', low: '17', high: '1' };
const OBIS_RE = /^\d{1,3}\.\d{1,3}\.\d{1,3}\.\d{1,3}\.\d{1,3}(\.\d{1,3})?$/;

export default function OnSiteConnector({ meters, devices }: { meters: Meter[]; devices: { id: string; name: string }[] }) {
  const linked = meters.filter((m) => m.iot_device_id);
  const [points, setPoints] = useState<Point[]>([]);
  const [draft, setDraft] = useState<Point>(blank(linked[0]?.id || ''));
  const [otherObis, setOtherObis] = useState(false);

  const config = useMemo(() => {
    const bySource = new Map<string, any>();
    for (const p of points) {
      const m = meters.find((x) => x.id === p.meter);
      if (!m?.iot_device_id) continue;
      const dev = devices.find((d) => d.id === m.iot_device_id);
      const keyName = `iotk_PASTE_THE_KEY_OF_${(dev?.name || 'DEVICE').toUpperCase().replace(/[^A-Z0-9]+/g, '_')}`;
      const unit = m.iot_kind === 'register' ? 'kWh' : undefined;
      if (p.protocol === 'modbus') {
        const id = `modbus|${m.iot_device_id}|${p.host}|${p.port}|${p.unit_id}`;
        const src = bySource.get(id) || { name: `${dev?.name || m.name} at ${p.host}`, type: 'modbus', host: p.host, port: Number(p.port) || 502, unit_id: Number(p.unit_id) || 1, device_key: keyName, points: [] };
        src.points.push({ metric: m.iot_metric || 'energy', address: Number(p.address), function: Number(p.fn), type: p.type, word_order: p.word_order, scale: Number(p.scale) || 1, unit });
        bySource.set(id, src);
      } else {
        const id = `dlms|${m.iot_device_id}|${p.host}|${p.port}|${p.transport}|${p.client}|${p.physical}|${p.security}|${p.auth}|${p.suite}|${p.dedicated}|${p.ka}|${p.signing}`;
        const src = bySource.get(id) || {
          name: `${dev?.name || m.name} at ${p.host}`, type: 'dlms', transport: p.transport, host: p.host, port: Number(p.port) || (p.transport === 'hdlc' ? 4060 : 4059),
          security: p.security, ...(p.security === 'low' ? { password: 'TYPE_THE_METER_PASSWORD' } : {}),
          ...(p.security === 'high' ? (() => {
            const hex = p.suite === '2' ? 64 : 32;
            return {
              ciphering: p.ciphering, system_title: p.title, security_suite: Number(p.suite), authentication: p.auth,
              ...(p.dedicated ? { dedicated_key: true } : {}),
              encryption_key: `PASTE_THE_METER_ENCRYPTION_KEY_${hex}_HEX`, authentication_key: `PASTE_THE_METER_AUTHENTICATION_KEY_${hex}_HEX`,
              ...(p.auth === 'ecdsa' ? { client_private_key_file: 'getly-client-private-key.pem', meter_public_key_file: 'meter-public-key.pem' } : {}),
              ...(p.signing && p.auth === 'ecdsa' && !p.ka ? { general_signing: true } : {}),
              ...(p.ka && p.suite !== '0' ? { key_agreement: p.ka, client_agreement_key_file: 'getly-client-agreement-key.pem', meter_agreement_public_key_file: 'meter-agreement-public-key.pem' } : {})
            };
          })() : {}),
          client_address: Number(p.client) || Number(CLIENT_FOR[p.security]), logical_address: Number(p.logical) || 1,
          ...(p.transport === 'hdlc' ? { physical_address: Number(p.physical) || 17 } : {}), device_key: keyName, points: []
        };
        src.points.push({ metric: m.iot_metric || 'energy', obis: p.obis.split('.').length === 5 ? `${p.obis}.255` : p.obis, class: Number(p.cls) || 3, scale: Number(p.scale) || 1, unit });
        bySource.set(id, src);
      }
    }
    return JSON.stringify({ every_seconds: 60, sources: Array.from(bySource.values()) }, null, 2);
  }, [points, meters, devices]);

  const add = () => {
    if (!draft.meter || !draft.host.trim()) { toast.error('Pick the meter and enter its IP address'); return; }
    if (draft.protocol === 'modbus') {
      if (!/^\d+$/.test(draft.address)) { toast.error('The register address is a whole number, like 0 or 30073'); return; }
    } else {
      if (!OBIS_RE.test(draft.obis.trim())) { toast.error('The OBIS code looks like 1.0.1.8.0.255'); return; }
      if (draft.security === 'high' && !/^([\x20-\x7e]{8}|[0-9a-fA-F]{16})$/.test(draft.title.trim())) { toast.error('The system title is 8 characters (like GLY00001) or 16 hex characters'); return; }
    }
    setPoints((p) => [...p, { ...draft, host: draft.host.trim(), obis: draft.obis.trim(), title: draft.title.trim() }]);
    setDraft((d) => ({ ...d, address: '' }));
  };

  const download = () => {
    const url = URL.createObjectURL(new Blob([config], { type: 'application/json' }));
    const a = document.createElement('a'); a.href = url; a.download = 'getly-connector.json'; a.click();
    setTimeout(() => URL.revokeObjectURL(url), 1000);
  };

  const set = (k: keyof Point) => (e: any) => setDraft((d) => ({ ...d, [k]: e.target.value }));
  const setProtocol = (protocol: Protocol) => { setDraft((d) => ({ ...blank(d.meter, protocol), host: d.host })); setOtherObis(false); };
  const setTransport = (transport: string) => setDraft((d) => ({ ...d, transport, port: transport === 'hdlc' ? '4060' : '4059' }));
  const setSecurity = (security: string) => setDraft((d) => ({ ...d, security, client: CLIENT_FOR[security] }));
  const dlms = draft.protocol === 'dlms';

  return (
    <div className="card stack">
      <h3 style={{ margin: 0 }}>Connect meters on site (Modbus TCP or DLMS)</h3>
      <p className="muted">
        For meters, AMR data concentrators, inverters, PLCs or a SCADA gateway that speak Modbus TCP, and smart meters that speak DLMS/COSEM
        (IEC 62056, over TCP or through a serial-to-Ethernet converter). The Get-ly connector runs on any computer on the same network
        (Windows, Mac, Linux or a Raspberry Pi with Node.js 18+), reads what you choose every minute and sends it here. It only reads,
        never writes, and keeps readings through internet outages for up to 7 days.
      </p>
      <ol className="small" style={{ margin: 0, paddingLeft: 18 }}>
        <li>Connect each meter to a device above (Connect), and copy the device’s key from <a href="/dashboard/iot/devices">Devices</a>.</li>
        <li>Add what to read below: Modbus registers from the meter’s register list, or DLMS values by OBIS code. Then download the config and paste in the keys (and the DLMS password, if any).</li>
        <li>Put <a href="/connectors/getly-connector.js" download>getly-connector.js</a> and the config in one folder on the site PC and run <code>node getly-connector.js --test</code> to check the values, then <code>node getly-connector.js</code>.</li>
      </ol>
      {linked.length === 0
        ? <p className="muted small">Connect a meter to a device first; the connector sends each meter’s readings with its device’s key.</p>
        : (
          <>
            <div role="radiogroup" aria-label="How the meter talks" style={{ display: 'flex', gap: 16, flexWrap: 'wrap' }}>
              <label style={{ display: 'flex', gap: 6, alignItems: 'center' }}><input type="radio" checked={!dlms} onChange={() => setProtocol('modbus')} />Modbus TCP</label>
              <label style={{ display: 'flex', gap: 6, alignItems: 'center' }}><input type="radio" checked={dlms} onChange={() => setProtocol('dlms')} />DLMS/COSEM smart meter</label>
            </div>
            <div style={{ display: 'grid', gridTemplateColumns: 'repeat(auto-fit, minmax(150px, 1fr))', gap: 8, alignItems: 'end' }}>
              <label>Meter<select value={draft.meter} onChange={set('meter')}>{linked.map((m) => <option key={m.id} value={m.id}>{m.name}</option>)}</select></label>
              <label>IP address<input value={draft.host} onChange={set('host')} placeholder="192.168.1.50" /></label>
              {dlms && <label>Connection<select value={draft.transport} onChange={(e) => setTransport(e.target.value)}><option value="wrapper">TCP (wrapper)</option><option value="hdlc">HDLC through a converter</option></select></label>}
              <label>Port<input value={draft.port} onChange={set('port')} inputMode="numeric" /></label>
              {!dlms && (
                <>
                  <label>Unit id<input value={draft.unit_id} onChange={set('unit_id')} inputMode="numeric" /></label>
                  <label>Register address<input value={draft.address} onChange={set('address')} inputMode="numeric" placeholder="0" /></label>
                  <label>Register kind<select value={draft.fn} onChange={set('fn')}><option value="3">Holding (function 3)</option><option value="4">Input (function 4)</option></select></label>
                  <label>Number format<select value={draft.type} onChange={set('type')}>{TYPES.map(([v, l]) => <option key={v} value={v}>{l}</option>)}</select></label>
                  <label>Word order<select value={draft.word_order} onChange={set('word_order')}><option value="big">High word first (most meters)</option><option value="little">Low word first</option></select></label>
                </>
              )}
              {dlms && (
                <>
                  <label>Security<select value={draft.security} onChange={(e) => setSecurity(e.target.value)}>
                    <option value="low">Password (low security)</option><option value="high">Encryption keys (high security, HLS)</option><option value="none">None (public client)</option>
                  </select></label>
                  {draft.security === 'high' && (
                    <>
                      <label>Messages<select value={draft.ciphering} onChange={set('ciphering')}><option value="encrypted">Encrypted and signed</option><option value="authenticated">Signed only</option></select></label>
                      <label>System title<input value={draft.title} onChange={set('title')} placeholder="GLY00001" maxLength={16} title="This connector’s 8-character name (or 16 hex) as the meter or head-end knows it" /></label>
                      <label>Proof<select value={draft.auth} onChange={(e) => { const auth = e.target.value; setDraft((d) => ({ ...d, auth, suite: auth === 'ecdsa' && d.suite === '0' ? '1' : d.suite, ka: auth !== 'ecdsa' && d.ka === 'one-pass' ? '' : d.ka })); }}>
                        <option value="gmac">Shared keys (GMAC)</option><option value="ecdsa">Certificates (ECDSA)</option>
                      </select></label>
                      <label>Security suite<select value={draft.suite} onChange={set('suite')}>
                        {draft.auth !== 'ecdsa' && <option value="0">Suite 0 (AES-128)</option>}
                        <option value="1">Suite 1 (AES-128{draft.auth === 'ecdsa' ? ', P-256' : ''})</option>
                        <option value="2">Suite 2 (AES-256{draft.auth === 'ecdsa' ? ', P-384' : ''})</option>
                      </select></label>
                      <label style={{ display: 'flex', gap: 6, alignItems: 'center' }}>
                        <input type="checkbox" checked={draft.dedicated} onChange={(e) => setDraft((d) => ({ ...d, dedicated: e.target.checked }))} />Dedicated key per session
                      </label>
                      {draft.suite !== '0' && (
                        <label>Key agreement<select value={draft.ka} onChange={set('ka')}>
                          <option value="">None (global or dedicated key)</option>
                          {draft.auth === 'ecdsa' && <option value="one-pass">ECDH one-pass (fresh key per message)</option>}
                          <option value="static">ECDH static unified model</option>
                        </select></label>
                      )}
                      {draft.auth === 'ecdsa' && !draft.ka && (
                        <label style={{ display: 'flex', gap: 6, alignItems: 'center' }}>
                          <input type="checkbox" checked={draft.signing} onChange={(e) => setDraft((d) => ({ ...d, signing: e.target.checked }))} />Sign every read (general-signing)
                        </label>
                      )}
                    </>
                  )}
                  <label>Client address<input value={draft.client} onChange={set('client')} inputMode="numeric" title="Usually 16 for the public client, 17 for a password login and 1 for high security (management client)" /></label>
                  <label>Logical device<input value={draft.logical} onChange={set('logical')} inputMode="numeric" title="Usually 1 (the management logical device)" /></label>
                  {draft.transport === 'hdlc' && <label>Physical address<input value={draft.physical} onChange={set('physical')} inputMode="numeric" title="The meter’s HDLC physical (lower) address; often printed on it or set in its tool" /></label>}
                  <label>Value
                    <select value={otherObis ? '' : draft.obis} onChange={(e) => { if (e.target.value) { setOtherObis(false); setDraft((d) => ({ ...d, obis: e.target.value })); } else setOtherObis(true); }}>
                      {OBIS.map(([v, l]) => <option key={l} value={v}>{l}</option>)}
                    </select></label>
                  {otherObis && <label>OBIS code<input value={draft.obis} onChange={set('obis')} placeholder="1.0.1.8.0.255" /></label>}
                  <label>Object class<select value={draft.cls} onChange={set('cls')}><option value="3">Register (3)</option><option value="4">Extended register (4)</option><option value="1">Data (1)</option></select></label>
                </>
              )}
              <label>Multiply by<input value={draft.scale} onChange={set('scale')} inputMode="decimal" title={dlms ? 'The meter’s own scaler is applied first; 0.001 then turns Wh into kWh' : 'For example 0.001 to turn Wh into kWh'} /></label>
              <button type="button" onClick={add}>{dlms ? 'Add value' : 'Add register'}</button>
            </div>
            {dlms && draft.security === 'high' && (
              <p className="muted small" style={{ margin: 0 }}>
                High security uses the meter’s encryption key and authentication key (the global unicast key and authentication key from the meter’s key
                sheet or your head-end). Paste them into the downloaded file on the site computer, not here, so they never leave the site. Both sides
                prove they hold the keys and every answer is checked; a fake or wrongly keyed meter is refused.
                {draft.auth === 'ecdsa' && <> With certificates, put this connector’s private key and the meter’s public key next to the config as
                  PEM files (<code>getly-client-private-key.pem</code> and <code>meter-public-key.pem</code>); the meter must already hold the
                  connector’s certificate.</>}
                {draft.dedicated && <> A dedicated key is a fresh key the connector makes for each session; it travels only inside the encrypted
                  opening message, so a captured session can’t be read with the global key alone.</>}
                {draft.ka && draft.suite !== '0' && <> With ECDH key agreement, every read uses a key agreed for that message from this connector’s agreement key
                  and the meter’s (<code>getly-client-agreement-key.pem</code> and <code>meter-agreement-public-key.pem</code>), so no session key is ever sent.</>}
                {draft.signing && draft.auth === 'ecdsa' && !draft.ka && <> With general-signing, every read is signed with this connector’s certificate key and the
                  meter must sign each answer, so a changed or forged reading is refused.</>}
              </p>
            )}
            {points.length > 0 && (
              <>
                <pre className="small" style={{ maxHeight: 260, overflow: 'auto', background: 'var(--surface-2, #f6f7f9)', padding: 12, borderRadius: 8, margin: 0 }}>{config}</pre>
                <div style={{ display: 'flex', gap: 8, flexWrap: 'wrap' }}>
                  <button type="button" className="primary" onClick={download}>Download config</button>
                  <a className="button" href="/connectors/getly-connector.js" download>Download connector</a>
                  <button type="button" className="ghost" onClick={() => setPoints([])}>Start again</button>
                </div>
                <p className="muted small" style={{ margin: 0 }}>Replace each <code>iotk_PASTE_…</code> with that device’s key{points.some((p) => p.protocol === 'dlms' && p.security === 'low') ? <>, <code>TYPE_THE_METER_PASSWORD</code> with the meter’s password</> : null}{points.some((p) => p.protocol === 'dlms' && p.security === 'high') ? <>, and the two <code>PASTE_THE_METER_…_KEY</code> lines with the meter’s keys (32 hex characters each, 64 for suite 2){points.some((p) => p.auth === 'ecdsa' && p.security === 'high') ? ', and add the two PEM key files' : ''}</> : null}. Keep the file private.</p>
              </>
            )}
          </>
        )}
    </div>
  );
}
