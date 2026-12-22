import { FormEvent, useCallback, useEffect, useState } from 'react';
import { confirmDialog } from '@/components/ConfirmDialog';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import { Pill } from '@/components/GovKit';
import Modal from '@/components/Modal';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';
import { Device, screenLink } from '@/lib/qrAttendance';
import useSubmit from '@/lib/useSubmit';
import s from '@/styles/qrAttendance.module.css';

type List = { my_ip: string | null; devices: Device[] };

const stateOf = (d: Device): { label: string; tone: 'good' | 'warn' | 'bad' | 'muted' } =>
  !d.is_active ? { label: 'Off', tone: 'muted' } : d.online ? { label: 'Showing a code', tone: 'good' } : d.paired ? { label: 'Offline', tone: 'bad' } : { label: 'Needs a screen', tone: 'warn' };
const checksOf = (d: Device) => [d.geofence ? `Within ${d.radius_m} m` : '', d.allowed_ips.length ? `${d.allowed_ips.length} ${d.allowed_ips.length === 1 ? 'network' : 'networks'}` : ''].filter(Boolean).join(', ');

export default function QrDevices() {
  const [list, setList] = useState<List | null>(null);
  const [error, setError] = useState('');
  const [editing, setEditing] = useState<Device | 'new' | null>(null);
  const [link, setLink] = useState<{ name: string; url: string } | null>(null);
  const { busy, run } = useSubmit();

  const load = useCallback(async () => {
    try { setList(await rpc<List>('hr', 'qr_device_list')); setError(''); } catch (err: any) { setError(err.message); }
  }, []);
  useEffect(() => {
    load();
    const timer = setInterval(() => { if (!document.hidden) load(); }, 20000);
    return () => clearInterval(timer);
  }, [load]);

  const makeLink = (device: Pick<Device, 'id' | 'name' | 'has_link'>) => run(async () => {
    if (device.has_link && !(await confirmDialog(`Make a new link for ${device.name}? The old link stops working straight away, on any screen that uses it.`, { confirmLabel: 'Make a new link' }))) return;
    try {
      const { key } = await rpc<{ key: string }>('hr', 'qr_device_link', { p_id: device.id });
      setLink({ name: device.name, url: screenLink(window.location.origin, key) });
    } catch (err: any) { toast.error('Could not make the link', { detail: err.message }); }
    load();
  });
  const remove = (d: Device) => run(async () => {
    if (!(await confirmDialog(`Delete ${d.name}? Its screen stops working. Time already recorded and the scan log stay.`))) return;
    try { await rpc('hr', 'qr_device_delete', { p_id: d.id }); toast.success('Screen deleted'); } catch (err: any) { toast.error('Could not delete it', { detail: err.message }); }
    load();
  });
  const copy = async () => {
    try { await navigator.clipboard.writeText(link!.url); toast.success('Link copied'); } catch { toast.error('Could not copy', { detail: 'Select the link and copy it yourself.' }); }
  };

  return (
    <div className="stack">
      <div className="page-head"><p className="muted">Each screen shows its own code. The code changes every few seconds and works once.</p>
        <button type="button" className="primary" onClick={() => setEditing('new')}>Add a screen</button></div>
      {error && <ErrorNotice message={error} onRetry={load} />}
      {!list ? !error && <SkeletonTable rows={3} columns={5} /> : (
        <div className="card table-wrap">
          {list.devices.length === 0 ? <EmptyState compact icon="clock" title="No screens yet" line="Add one, then open its link on a tablet, monitor or computer at the entrance." action={{ label: 'Add a screen', onClick: () => setEditing('new') }} /> : (
            <table>
              <thead><tr><th>Screen</th><th>State</th><th>Checks</th><th className="num">Scans, 7 days</th><th><span className="sr-only">Actions</span></th></tr></thead>
              <tbody>{list.devices.map((d) => (
                <tr key={d.id}>
                  <td className="wrap">{d.name}{d.place && <div className="muted small">{d.place}</div>}</td>
                  <td><Pill tone={stateOf(d).tone}>{stateOf(d).label}</Pill></td>
                  <td className="wrap">{checksOf(d) || <span className="muted">None</span>}</td>
                  <td className="num">{d.scans_7d}</td>
                  <td><div className="row-actions">
                    <button type="button" className={`small ${d.has_link ? '' : 'primary'}`} disabled={busy} onClick={() => makeLink(d)}>{d.has_link ? 'New link' : 'Get link'}</button>
                    <button type="button" className="small" onClick={() => setEditing(d)}>Change</button>
                    <button type="button" className="danger small" disabled={busy} onClick={() => remove(d)}>Delete</button>
                  </div></td>
                </tr>
              ))}</tbody>
            </table>
          )}
        </div>
      )}
      {list?.devices.some((d) => d.is_active && !checksOf(d)) && <p className="muted small">A screen with no checks can be scanned from a photo sent within a few seconds. Add a location or a network check to stop that.</p>}

      {editing && <DeviceForm device={editing === 'new' ? null : editing} myIp={list?.my_ip || null} onClose={() => setEditing(null)}
        onSaved={(id, name) => { const isNew = editing === 'new'; setEditing(null); toast.success('Screen saved'); if (isNew) makeLink({ id, name, has_link: false }); else load(); }} />}
      {link && (
        <Modal title={`Set up ${link.name}`} onClose={() => { setLink(null); load(); }}>
          <div className="stack">
            <p>Open this link on the tablet or computer that will show the code. The first browser to open it becomes the screen, so don’t open it here unless this is the one.</p>
            <p className={s.link}>{link.url}</p>
            <p className="muted small">Treat it like a key. It’s shown only now; if you lose it, make a new one.</p>
            <div className="form-actions"><button type="button" className="primary" onClick={copy}>Copy link</button>
              <a className="button" href={link.url} target="_blank" rel="noopener noreferrer">Use this computer</a>
              <button type="button" onClick={() => { setLink(null); load(); }}>Done</button></div>
          </div>
        </Modal>
      )}
    </div>
  );
}

function DeviceForm({ device, myIp, onClose, onSaved }: { device: Device | null; myIp: string | null; onClose: () => void; onSaved: (id: string, name: string) => void }) {
  const [form, setForm] = useState({
    name: device?.name || '', place: device?.place || '', is_active: device?.is_active ?? true, geofence: device?.geofence ?? false, lat: device?.lat?.toString() || '', lng: device?.lng?.toString() || '',
    radius_m: String(device?.radius_m ?? 100), token_seconds: String(device?.token_seconds ?? 20), ips: (device?.allowed_ips || []).map((ip) => ip.replace(/\/(32|128)$/, '')).join('\n')
  });
  const [error, setError] = useState('');
  const [finding, setFinding] = useState(false);
  const { busy, run } = useSubmit();
  const set = (patch: Partial<typeof form>) => setForm((f) => ({ ...f, ...patch }));

  const here = () => {
    if (!navigator.geolocation) { setError('This browser can’t share its location. Type the latitude and longitude instead.'); return; }
    setFinding(true);
    navigator.geolocation.getCurrentPosition(
      (p) => { setFinding(false); setError(p.coords.accuracy > 100 ? `This device only knows where it is to within ${Math.round(p.coords.accuracy)} m. Check the numbers, or do this from a phone at the entrance.` : ''); set({ lat: p.coords.latitude.toFixed(6), lng: p.coords.longitude.toFixed(6), geofence: true }); },
      () => { setFinding(false); setError('We couldn’t get this device’s location. Allow it in your browser, or type the latitude and longitude.'); },
      { enableHighAccuracy: true, timeout: 15000 });
  };
  const addMine = () => { if (myIp && !form.ips.split(/[\s,]+/).includes(myIp)) set({ ips: [form.ips.trim(), myIp].filter(Boolean).join('\n') }); };
  const submit = (event: FormEvent) => {
    event.preventDefault();
    return run(async () => {
      try {
        const { ips, ...rest } = form;
        const id = await rpc<string>('hr', 'qr_device_save', { p_id: device?.id ?? null, p_data: { ...rest, lat: rest.lat.trim(), lng: rest.lng.trim(), allowed_ips: ips.split(/[\s,]+/).filter(Boolean) } });
        onSaved(id, form.name.trim());
      } catch (err: any) { setError(err.message); }
    });
  };

  return (
    <Modal title={device ? 'Change screen' : 'Add a screen'} onClose={onClose}>
      <form className="stack" onSubmit={submit}>
        <div className="form-grid">
          <label>Name<input required maxLength={80} value={form.name} onChange={(e) => set({ name: e.target.value })} placeholder="Front door" /></label>
          <label>Place<input maxLength={160} value={form.place} onChange={(e) => set({ place: e.target.value })} placeholder="Head office, ground floor" /></label>
          <label>New code every (seconds)<input type="number" required min={10} max={120} value={form.token_seconds} onChange={(e) => set({ token_seconds: e.target.value })} /></label>
        </div>
        <label className={s.check}><input type="checkbox" checked={form.geofence} onChange={(e) => set({ geofence: e.target.checked })} /><span>Only accept scans near this screen<br /><span className="muted small">Phones must share their location when they scan.</span></span></label>
        {form.geofence && (
          <div className="form-grid">
            <label>Latitude<input inputMode="decimal" required value={form.lat} onChange={(e) => set({ lat: e.target.value })} /></label>
            <label>Longitude<input inputMode="decimal" required value={form.lng} onChange={(e) => set({ lng: e.target.value })} /></label>
            <label>Within (metres)<input type="number" required min={20} max={5000} value={form.radius_m} onChange={(e) => set({ radius_m: e.target.value })} /></label>
            <button type="button" disabled={finding} onClick={here}>{finding ? 'Finding…' : 'Use where I am now'}</button>
          </div>
        )}
        <label>Only accept scans from these networks (optional)<textarea rows={3} value={form.ips} onChange={(e) => set({ ips: e.target.value })} placeholder={'203.0.113.7\n203.0.113.0/24'} />
          <span className="muted small">One address per line. Phones must be on your Wi-Fi, not mobile data. If your internet provider changes your address, scans stop until you update it here.</span></label>
        {myIp && <button type="button" className="link" onClick={addMine}>Add the network I’m on now ({myIp})</button>}
        <label className={s.check}><input type="checkbox" checked={form.is_active} onChange={(e) => set({ is_active: e.target.checked })} /><span>Screen is on</span></label>
        {error && <p className="error" role="alert">{error}</p>}
        <div className="form-actions"><button className="primary" disabled={busy}>Save</button><button type="button" onClick={onClose}>Cancel</button></div>
      </form>
    </Modal>
  );
}
