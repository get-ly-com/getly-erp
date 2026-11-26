import Link from 'next/link';
import { FormEvent, MouseEvent, useEffect, useMemo, useState } from 'react';
import AppShell from '@/components/AppShell';
import ErrorNotice from '@/components/ErrorNotice';
import EmptyState from '@/components/EmptyState';
import Icon from '@/components/Icon';
import { DeviceStatus, PracticeTag, ago, usePoll, useNow } from '@/components/IotKit';
import IotNav from '@/components/IotNav';
import Modal from '@/components/Modal';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import Segmented from '@/components/ui/Segmented';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import s from '@/styles/iot.module.css';
import { confirmDialog } from '@/components/ConfirmDialog';

// Where every tracked device is, and the areas (geofences) rules watch.
// Drawn as plain SVG with a Web Mercator projection, so no map tiles are loaded.
// Each device links out to OpenStreetMap for the street view.

export default function IotMap() {
  return <AppShell><IotMapApp /></AppShell>;
}

const W = 1000;
const H = 560;
const PAD = 40;

const osm = (lat: number, lng: number, zoom = 16) => `https://www.openstreetmap.org/?mlat=${lat}&mlon=${lng}#map=${zoom}/${lat}/${lng}`;

// Web Mercator, in "world" units 0..1
const mx = (lng: number) => (lng + 180) / 360;
const my = (lat: number) => {
  const r = (Math.max(-85, Math.min(85, lat)) * Math.PI) / 180;
  return (1 - Math.log(Math.tan(r) + 1 / Math.cos(r)) / Math.PI) / 2;
};
const unY = (y: number) => (Math.atan(Math.sinh(Math.PI * (1 - 2 * y))) * 180) / Math.PI;

// Metres to world units at a latitude
const metresToWorld = (m: number, lat: number) => m / (40075016.686 * Math.cos((lat * Math.PI) / 180));

type View = { x0: number; y0: number; scale: number };

function fit(points: [number, number][]): View {
  if (!points.length) return { x0: 0, y0: 0, scale: Math.min(W, H) };
  const xs = points.map((p) => mx(p[1]));
  const ys = points.map((p) => my(p[0]));
  let minX = Math.min(...xs), maxX = Math.max(...xs), minY = Math.min(...ys), maxY = Math.max(...ys);
  // At least about 1 km across, so one device is not infinitely zoomed
  const min = 0.00003;
  if (maxX - minX < min) { minX -= min / 2; maxX += min / 2; }
  if (maxY - minY < min) { minY -= min / 2; maxY += min / 2; }
  const scale = Math.min((W - PAD * 2) / (maxX - minX), (H - PAD * 2) / (maxY - minY));
  return {
    scale,
    x0: minX - ((W - (maxX - minX) * scale) / 2) / scale,
    y0: minY - ((H - (maxY - minY) * scale) / 2) / scale
  };
}

function IotMapApp() {
  const now = useNow();
  const [data, setData] = useState<any>(null);
  const [error, setError] = useState('');
  const [editing, setEditing] = useState<any>(null);
  const [picked, setPicked] = useState<string | null>(null);
  const { busy, run } = useSubmit();

  const load = async () => {
    try {
      setData(await rpc('iot', 'map'));
      setError('');
    } catch (err: any) {
      setError(err.message);
    }
  };
  useEffect(() => { load(); }, []);
  usePoll(load, 30000, []);

  const devices: any[] = data?.devices || [];
  const fences: any[] = data?.geofences || [];
  const placed = devices.filter((d) => d.lat != null && d.lng != null);
  const manager = !!data?.is_manager;
  const unplaced = devices.filter((d) => d.lat == null || d.lng == null);
  const alertingPlaced = placed.filter((d) => d.open_alerts > 0);
  const stateText = (d: any) => (d.open_alerts > 0 ? 'alert' : d.status === 'online' ? 'online' : d.status);

  const view = useMemo(() => {
    const pts: [number, number][] = placed.map((d) => [d.lat, d.lng]);
    for (const g of fences) {
      if (g.shape === 'circle') {
        const dLat = g.radius_m / 111320;
        const dLng = g.radius_m / (111320 * Math.max(0.01, Math.cos((g.center_lat * Math.PI) / 180)));
        pts.push([g.center_lat - dLat, g.center_lng - dLng], [g.center_lat + dLat, g.center_lng + dLng]);
      } else {
        for (const p of g.polygon || []) pts.push([p[0], p[1]]);
      }
    }
    return fit(pts);
  }, [data]);

  const px = (lng: number) => (mx(lng) - view.x0) * view.scale;
  const py = (lat: number) => (my(lat) - view.y0) * view.scale;

  // Click the map to put a new area's centre there
  const pick = (event: MouseEvent<SVGSVGElement>) => {
    if (!manager) return;
    const box = event.currentTarget.getBoundingClientRect();
    const x = ((event.clientX - box.left) / box.width) * W;
    const y = ((event.clientY - box.top) / box.height) * H;
    const lng = (x / view.scale + view.x0) * 360 - 180;
    const lat = unY(y / view.scale + view.y0);
    setEditing({ shape: 'circle', center_lat: Number(lat.toFixed(6)), center_lng: Number(lng.toFixed(6)), radius_m: 300 });
  };

  const remove = async (g: any) => {
    if (!(await confirmDialog(`Delete the area "${g.name}"? Rules that watch it are deleted too. Past alerts stay.`))) return;
    run(async () => {
      try {
        await rpc('iot', 'delete_geofence', { p_geofence: g.id });
        toast.success('Area deleted', { detail: g.name });
        await load();
      } catch (err: any) {
        toast.error('Could not delete', { detail: err.message });
      }
    });
  };

  return (
    <div className={`stack ${s.page}`}>
      <IotNav />
      <div className="page-head">
        <div>
          <h1>Map</h1>
          <p className="muted">Where your trackers are now, and the areas your rules watch. Positions update as devices report.</p>
        </div>
        {manager && <button className="primary" onClick={() => setEditing({ shape: 'circle', radius_m: 300 })}><Icon name="plus" size={16} /> New area</button>}
      </div>

      <ErrorNotice message={error} onRetry={() => load()} />

      {!data ? (error ? null : <SkeletonTable rows={4} columns={3} />) : (
        <>
          {devices.length > 0 && (
            <div className={`${s.answer} ${alertingPlaced.length ? s.answerBad : unplaced.length ? s.answerWarn : ''}`} role="status" aria-live="polite" aria-atomic="true">
              <Icon name={alertingPlaced.length || unplaced.length ? 'warn' : 'check'} size={20} />
              <span className={s.answerText}>
                <strong>{placed.length} of {devices.length} {devices.length === 1 ? 'device has' : 'devices have'} a position</strong>
                <span>{alertingPlaced.length ? `${alertingPlaced.map((d) => d.name).slice(0, 3).join(', ')} ${alertingPlaced.length === 1 ? 'has' : 'have'} an open alert.` : unplaced.length ? `${unplaced.length} never sent lat and lng readings.` : 'Every tracker is reporting its position.'} {fences.length} {fences.length === 1 ? 'area' : 'areas'} watched.</span>
              </span>
              {alertingPlaced.length > 0 && <Link href="/dashboard/iot/alerts" className="button small">See alerts</Link>}
            </div>
          )}
          <div className="card" style={{ padding: 0, overflow: 'hidden' }}>
            {placed.length === 0 && fences.length === 0 ? (
              <EmptyState icon="monitor" title="No positions yet"
                line="Have a tracker send readings named lat and lng (and speed in km/h if it knows it). They show up here as soon as they arrive." />
            ) : (
              <>
              <svg viewBox={`0 0 ${W} ${H}`} role="group" aria-label={`Map of ${placed.length} devices and ${fences.length} areas. The table below lists the same positions.`} onClick={pick}
                style={{ width: '100%', height: 'auto', display: 'block', background: 'var(--surface-2)', cursor: manager ? 'crosshair' : 'default' }}>
                <defs>
                  <pattern id="iot-grid" width="50" height="50" patternUnits="userSpaceOnUse">
                    <path d="M 50 0 L 0 0 0 50" fill="none" stroke="currentColor" strokeOpacity="0.08" />
                  </pattern>
                </defs>
                <rect width={W} height={H} fill="url(#iot-grid)" />
                {fences.map((g) => g.shape === 'circle' ? (
                  <g key={g.id}>
                    <circle cx={px(g.center_lng)} cy={py(g.center_lat)} r={Math.max(3, metresToWorld(g.radius_m, g.center_lat) * view.scale)}
                      fill="var(--accent)" fillOpacity="0.1" stroke="var(--accent)" strokeDasharray="6 4" />
                    <text x={px(g.center_lng)} y={py(g.center_lat)} textAnchor="middle" fontSize="13" fill="currentColor" opacity="0.7">{g.name}</text>
                  </g>
                ) : (
                  <g key={g.id}>
                    <polygon points={(g.polygon || []).map((p: number[]) => `${px(p[1])},${py(p[0])}`).join(' ')}
                      fill="var(--accent)" fillOpacity="0.1" stroke="var(--accent)" strokeDasharray="6 4" />
                    <text x={px(g.polygon[0][1])} y={py(g.polygon[0][0]) - 6} fontSize="13" fill="currentColor" opacity="0.7">{g.name}</text>
                  </g>
                ))}
                {placed.map((d) => (
                  <a key={d.id} href={osm(d.lat, d.lng)} target="_blank" rel="noopener noreferrer" onClick={(e) => e.stopPropagation()}
                    aria-label={`${d.name}, ${stateText(d)}${d.speed != null ? `, ${Math.round(d.speed)} km/h` : ''}. Open in OpenStreetMap`}
                    onMouseEnter={() => setPicked(d.id)} onMouseLeave={() => setPicked(null)} onFocus={() => setPicked(d.id)} onBlur={() => setPicked(null)}>
                    <title>{`${d.name}${d.speed != null ? ` · ${Math.round(d.speed)} km/h` : ''} · open in OpenStreetMap`}</title>
                    <circle cx={px(d.lng)} cy={py(d.lat)} r={picked === d.id ? 10 : 7}
                      fill={d.open_alerts > 0 ? 'var(--danger)' : d.status === 'online' ? 'var(--good)' : 'var(--muted)'}
                      stroke="var(--surface)" strokeWidth="2" />
                    <text x={px(d.lng) + 12} y={py(d.lat) + 4} fontSize="14" fontWeight="600" fill="currentColor">{d.name}{d.open_alerts > 0 ? ' (alert)' : d.status !== 'online' ? ` (${d.status})` : ''}</text>
                  </a>
                ))}
              </svg>
              <div className={s.mapLegend} aria-hidden="true">
                <span><i className={s.mapKey} style={{ background: 'var(--good)' }} />Online</span>
                <span><i className={s.mapKey} style={{ background: 'var(--danger)' }} />Alert</span>
                <span><i className={s.mapKey} style={{ background: 'var(--muted)' }} />Offline or waiting</span>
                <span><i className={s.legendLimit} style={{ borderColor: 'var(--accent)' }} />Area</span>
              </div>
              </>
            )}
          </div>
          {manager && (placed.length > 0 || fences.length > 0) && <p className="muted" style={{ marginTop: -8 }}>Tip: click the map to start a new area there.</p>}

          <div className="card table-wrap">
            <table>
              <thead><tr><th>Device</th><th>Status</th><th>Position</th><th className={s.optCol}>Speed</th><th className={s.optCol}>Last fix</th></tr></thead>
              <tbody>
                {devices.length === 0 ? (
                  <tr><td colSpan={5} className="muted">No devices yet. <Link href="/dashboard/iot/devices">Add one</Link>.</td></tr>
                ) : devices.map((d) => (
                  <tr key={d.id}>
                    <td className="wrap"><Link href={`/dashboard/iot/${d.id}`}>{d.name}</Link> {d.simulated && <PracticeTag />}</td>
                    <td><DeviceStatus status={d.status} /></td>
                    <td>{d.lat != null
                      ? <a href={osm(d.lat, d.lng)} target="_blank" rel="noopener noreferrer">{d.lat.toFixed(5)}, {d.lng.toFixed(5)}</a>
                      : <span className="muted">No position</span>}</td>
                    <td className={s.optCol}>{d.speed != null ? `${Math.round(d.speed)} km/h` : <span className="muted">·</span>}</td>
                    <td className={s.optCol}>{d.position_at ? ago(d.position_at, now) : <span className="muted">Never</span>}</td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>

          <div className="card">
            <h2 style={{ marginTop: 0 }}>Areas</h2>
            {fences.length === 0 ? (
              <EmptyState compact icon="monitor" title="No areas yet" action={manager ? { label: 'New area', onClick: () => setEditing({ shape: 'circle', radius_m: 300 }) } : undefined} line="Add your depot, a yard or a customer site, then make a rule like “Van 7 leaves Depot”." />
            ) : (
              <div className="table-wrap">
                <table>
                  <thead><tr><th>Name</th><th>Shape</th><th>Rules</th>{manager && <th><span className="sr-only">Actions</span></th>}</tr></thead>
                  <tbody>
                    {fences.map((g) => (
                      <tr key={g.id}>
                        <td className="wrap"><strong>{g.name}</strong></td>
                        <td>{g.shape === 'circle'
                          ? <a href={osm(g.center_lat, g.center_lng, 15)} target="_blank" rel="noopener noreferrer">{Math.round(g.radius_m)} m around a point</a>
                          : `Outline with ${(g.polygon || []).length} corners`}</td>
                        <td>{g.rules ? <Link href="/dashboard/iot/rules">{g.rules}</Link> : <span className="muted">None</span>}</td>
                        {manager && (
                          <td>
                            <div className="row-actions">
                              <button type="button" className="ghost small" onClick={() => setEditing(g)} aria-label={`Edit ${g.name}`}>Edit</button>
                              <button type="button" className="ghost small danger" disabled={busy} onClick={() => remove(g)} aria-label={`Delete ${g.name}`}><Icon name="x" size={14} /></button>
                            </div>
                          </td>
                        )}
                      </tr>
                    ))}
                  </tbody>
                </table>
              </div>
            )}
          </div>
        </>
      )}

      {editing && <GeofenceForm fence={editing} onClose={() => setEditing(null)} onSaved={() => { setEditing(null); load(); }} />}
    </div>
  );
}

const str = (v: any) => (v === null || v === undefined ? '' : String(v));

function GeofenceForm({ fence, onClose, onSaved }: { fence: any; onClose: () => void; onSaved: () => void }) {
  const [form, setForm] = useState({
    name: str(fence.name),
    shape: fence.shape || 'circle',
    center_lat: str(fence.center_lat),
    center_lng: str(fence.center_lng),
    radius_m: str(fence.radius_m ?? 300),
    corners: (fence.polygon || []).map((p: number[]) => `${p[0]}, ${p[1]}`).join('\n')
  });
  const [error, setError] = useState('');
  const set = (k: string, v: string) => setForm((f) => ({ ...f, [k]: v }));
  const { busy, run } = useSubmit();

  const submit = (event: FormEvent) => {
    event.preventDefault();
    return run(async () => {
      try {
        const data: Record<string, unknown> = { name: form.name, shape: form.shape };
        if (form.shape === 'circle') {
          const nums = [form.center_lat, form.center_lng, form.radius_m].map((v) => Number(v));
          if (nums.some((n, i) => [form.center_lat, form.center_lng, form.radius_m][i].trim() === '' || !Number.isFinite(n))) {
            throw new Error('Enter the centre and radius as numbers');
          }
          Object.assign(data, { center_lat: nums[0], center_lng: nums[1], radius_m: nums[2] });
        } else {
          const polygon = form.corners.split('\n').map((l) => l.trim()).filter(Boolean).map((line) => {
            const parts = line.split(/[,\s]+/).filter(Boolean).map(Number);
            if (parts.length !== 2 || parts.some((n) => !Number.isFinite(n))) throw new Error(`“${line}” isn’t a latitude, longitude pair`);
            return parts;
          });
          data.polygon = polygon;
        }
        await rpc('iot', 'save_geofence', { p_geofence: fence.id || null, p_data: data });
        toast.success(fence.id ? 'Area saved' : 'Area added', { detail: 'Make a rule to be told when a device leaves or enters it.' });
        onSaved();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };

  return (
    <Modal title={fence.id ? 'Edit area' : 'New area'} onClose={onClose}>
      <form onSubmit={submit}>
        <div className="form-grid">
          <label style={{ gridColumn: '1 / -1' }}>Name
            <input required maxLength={80} placeholder="Depot" value={form.name} onChange={(e) => set('name', e.target.value)} />
          </label>
        </div>
        <div style={{ margin: '8px 0' }}>
          <Segmented label="Shape" options={[{ value: 'circle', label: 'Circle' }, { value: 'polygon', label: 'Outline' }]} value={form.shape as string} onChange={(v) => set('shape', v)} />
        </div>
        {form.shape === 'circle' ? (
          <div className="form-grid">
            <label>Centre latitude<input type="number" step="any" min={-90} max={90} required value={form.center_lat} onChange={(e) => set('center_lat', e.target.value)} /></label>
            <label>Centre longitude<input type="number" step="any" min={-180} max={180} required value={form.center_lng} onChange={(e) => set('center_lng', e.target.value)} /></label>
            <label>Radius (metres)<input type="number" step="any" min={10} max={500000} required value={form.radius_m} onChange={(e) => set('radius_m', e.target.value)} /></label>
          </div>
        ) : (
          <label>Corners, one per line as latitude, longitude
            <textarea rows={6} required placeholder={'51.5010, -0.1250\n51.5010, -0.1150\n51.4980, -0.1150'} value={form.corners} onChange={(e) => set('corners', e.target.value)} />
          </label>
        )}
        <p className="muted">Find a point by right-clicking a place on <a href="https://www.openstreetmap.org" target="_blank" rel="noopener noreferrer">OpenStreetMap</a> and choosing “Show address”.</p>
        <ErrorNotice message={error} />
        <div className="form-actions">
          <button disabled={busy} aria-busy={busy} className="primary">{busy ? 'Saving…' : fence.id ? 'Save area' : 'Add area'}</button>
          <button type="button" onClick={onClose}>Cancel</button>
        </div>
      </form>
    </Modal>
  );
}
