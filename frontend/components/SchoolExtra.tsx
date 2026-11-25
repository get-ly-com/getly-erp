import { useCallback, useEffect, useState } from 'react';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';
import { csvRecords } from '@/lib/csv';
import useSubmit from '@/lib/useSubmit';
import { confirmDialog } from '@/components/ConfirmDialog';

// Panels added to the existing school pages: the automatic timetable builder (Timetable page)
// and live bus tracking (Transport page).

const call = <T = any,>(name: string, params: Record<string, unknown> = {}) => rpc<T>('learning', `school_${name}`, params);
const timeText = (v?: string | null) => (v ? new Date(v).toLocaleTimeString(undefined, { hour: '2-digit', minute: '2-digit' }) : '');

type Need = { id: string; class_id: string; subject_id: string; teacher_id: string | null; room_id: string | null; per_week: number; class: string; subject: string;
  teacher: string | null; room: string | null; placed: number };
type Setup = { can_admin: boolean; classes: { id: string; name: string; section: string | null }[]; subjects: { id: string; name: string }[];
  teachers: { id: string; name: string }[]; rooms: { id: string; name: string }[] };

export function AutoTimetable({ setup, days, onBuilt }: { setup: Setup; days: number; onBuilt: () => void }) {
  const [needs, setNeeds] = useState<Need[] | null>(null);
  const [form, setForm] = useState<Record<string, string>>({ per_week: '5' });
  const [clear, setClear] = useState(false);
  const { busy, run } = useSubmit();
  const load = useCallback(() => call<Need[]>('tt_needs').then(setNeeds).catch(() => setNeeds([])), []);
  useEffect(() => { load(); }, [load]);
  const act = (task: () => Promise<any>, done: (r: any) => string, fail: string) => run(async () => {
    try { const r = await task(); toast.success(done(r)); await load(); onBuilt(); } catch (err: any) { toast.error(fail, { detail: err.message }); }
  });
  if (!setup.can_admin) return null;
  const build = async () => {
    if (!(await confirmDialog(clear ? 'Rebuild: lessons made from this list are cleared first, then placed again. Lessons you placed by hand for other subjects stay.' : 'Fill the empty slots from this list? Lessons already placed stay where they are.'))) return;
    act(() => call('tt_autobuild', { p_days: days, p_class: null, p_clear: clear, p_confirm: true }),
      (r) => `${r.placed} lessons placed${r.could_not_place.length ? `; could not place ${r.could_not_place.map((x: any) => `${x.missing} ${x.subject} for ${x.class}`).join(', ')}` : ''}`, 'Could not build the timetable');
  };
  return (
    <section className="card stack no-print">
      <h2>Build the timetable automatically</h2>
      <p className="muted small">List how many lessons a week each class has of each subject, and who teaches it. The builder fills empty slots without any teacher, room or class being in two places at once, keeps each teacher&rsquo;s weekly limit, and spreads a subject across the week.</p>
      {needs && needs.length > 0 && (
        <div className="table-wrap"><table>
          <thead><tr><th>Class</th><th>Subject</th><th>Teacher</th><th>Room</th><th>A week</th><th>Placed</th><th /></tr></thead>
          <tbody>{needs.map((n) => (
            <tr key={n.id}><td>{n.class}</td><td>{n.subject}</td><td>{n.teacher || '—'}</td><td>{n.room || 'Any'}</td><td>{n.per_week}</td>
              <td>{n.placed >= n.per_week ? n.placed : <span className="badge pending">{n.placed}</span>}</td>
              <td><button className="ghost small" disabled={busy} onClick={() => act(() => call('tt_need_save', { p_data: { id: n.id, remove: 'true' } }), () => 'Removed from the list', 'Could not remove')}>Remove</button></td></tr>
          ))}</tbody>
        </table></div>
      )}
      <form className="form-grid" onSubmit={(e) => { e.preventDefault(); act(() => call('tt_need_save', { p_data: form }), () => 'Added to the list', 'Could not add', ); setForm({ per_week: form.per_week }); }}>
        <label>Class<select required value={form.class_id || ''} onChange={(e) => setForm({ ...form, class_id: e.target.value })}><option value="">Choose</option>{setup.classes.map((c) => <option key={c.id} value={c.id}>{c.section ? `${c.name} ${c.section}` : c.name}</option>)}</select></label>
        <label>Subject<select required value={form.subject_id || ''} onChange={(e) => setForm({ ...form, subject_id: e.target.value })}><option value="">Choose</option>{setup.subjects.map((c) => <option key={c.id} value={c.id}>{c.name}</option>)}</select></label>
        <label>Teacher<select value={form.teacher_id || ''} onChange={(e) => setForm({ ...form, teacher_id: e.target.value })}><option value="">None</option>{setup.teachers.map((c) => <option key={c.id} value={c.id}>{c.name}</option>)}</select></label>
        <label>Room<select value={form.room_id || ''} onChange={(e) => setForm({ ...form, room_id: e.target.value })}><option value="">Any</option>{setup.rooms.map((c) => <option key={c.id} value={c.id}>{c.name}</option>)}</select></label>
        <label>Lessons a week<input type="number" min="1" max="40" required value={form.per_week} onChange={(e) => setForm({ ...form, per_week: e.target.value })} /></label>
        <div className="actions"><button disabled={busy}>Add</button></div>
      </form>
      <div className="actions">
        <label className="checkbox"><input type="checkbox" checked={clear} onChange={(e) => setClear(e.target.checked)} />Start again for these subjects</label>
        <button className="primary" disabled={busy || !needs?.length} onClick={build}>Build for {days} days a week</button>
      </div>
    </section>
  );
}

// Text guardians when the bus is near their stop or has arrived (uses the school's own SMS account)
export function BusTexts() {
  const [data, setData] = useState<any | null>(null);
  const { busy, run } = useSubmit();
  useEffect(() => { rpc('learning', 'school_bus_sms_get').then(setData).catch(() => setData(null)); }, []);
  if (!data) return null;
  const s = data.settings;
  const save = (next: any) => run(async () => {
    try {
      setData(await rpc('learning', 'school_bus_sms_set', { p_enabled: next.enabled, p_on_near: next.on_near, p_on_arrived: next.on_arrived }));
      toast.success(next.enabled ? 'Bus texts are on' : 'Bus texts are off');
    } catch (err: any) { toast.error('Could not change bus texts', { detail: err.message }); }
  });
  return (
    <section className="card stack">
      <div style={{ display: 'flex', justifyContent: 'space-between', gap: 12, flexWrap: 'wrap', alignItems: 'baseline' }}>
        <div>
          <h2 style={{ margin: 0 }}>Text parents about the bus</h2>
          <p className="muted small" style={{ margin: 0 }}>
            {!data.sms_mode ? 'Connect your SMS account under Marketing, SMS to switch this on.'
              : `${data.guardians_opted_in} of ${data.guardians} guardians have agreed to texts${data.sms_mode === 'test' ? ' · SMS is in test mode, nothing is really sent' : ''}${data.sent_today ? ` · ${data.sent_today} sent today` : ''}.`}
          </p>
        </div>
        <label className="check"><input type="checkbox" checked={!!s.enabled} disabled={busy || !data.sms_mode} onChange={(e) => save({ ...s, enabled: e.target.checked })} /> On</label>
      </div>
      {s.enabled && (
        <div style={{ display: 'flex', gap: 16, flexWrap: 'wrap' }}>
          <label className="check"><input type="checkbox" checked={!!s.on_near} disabled={busy} onChange={(e) => save({ ...s, on_near: e.target.checked })} /> When the bus is about 1 km away</label>
          <label className="check"><input type="checkbox" checked={!!s.on_arrived} disabled={busy} onChange={(e) => save({ ...s, on_arrived: e.target.checked })} /> When it arrives at the stop</label>
        </div>
      )}
    </section>
  );
}

type Live = { can_admin: boolean; routes: { id: string; name: string; vehicle: string | null; driver: string | null; has_key: boolean;
  last: { lat: number; lng: number; at: string; speed_kmh: number | null } | null;
  stops: { id: string; name: string; lat: number | null; lng: number | null; pickup_time: string | null; near_at: string | null; arrived_at: string | null; riders: number }[] }[] };

export function BusTracking() {
  const [data, setData] = useState<Live | null>(null);
  const [links, setLinks] = useState<Record<string, string>>({});
  const [place, setPlace] = useState<Record<string, string>>({});
  const { busy, run } = useSubmit();
  const load = useCallback(() => call<Live>('bus_live').then(setData).catch(() => setData(null)), []);
  useEffect(() => { load(); const t = setInterval(load, 30000); return () => clearInterval(t); }, [load]);
  if (!data || data.routes.length === 0) return null;
  const makeLink = (routeId: string, rotate: boolean) => run(async () => {
    if (rotate && !(await confirmDialog('Make a new tracking link? The old link stops working.'))) return;
    try { const k = await call<string>('bus_key', { p_route: routeId, p_rotate: rotate }); if (k) setLinks({ ...links, [routeId]: `${window.location.origin}/bus/${k}` }); await load(); }
    catch (err: any) { toast.error('Could not make the link', { detail: err.message }); }
  });
  const savePlace = (stopId: string) => run(async () => {
    const [lat, lng] = (place[stopId] || '').split(',').map((x) => Number(x.trim()));
    try { await call('stop_place', { p_stop: stopId, p_lat: Number.isFinite(lat) ? lat : null, p_lng: Number.isFinite(lng) ? lng : null }); toast.success('Stop location saved'); await load(); }
    catch (err: any) { toast.error('Could not save', { detail: err.message }); }
  });
  const importFile = (routeId: string, file: File) => run(async () => {
    try {
      const rows = csvRecords(await file.text()).map((r) => ({ lat: r.lat || r.latitude, lng: r.lng || r.lon || r.longitude, at: r.at || r.time || r.timestamp, speed_kmh: r.speed_kmh || r.speed }));
      const r = await call<{ imported: number; skipped: number }>('bus_import', { p_route: routeId, p_rows: rows });
      toast.success(`${r.imported} positions added${r.skipped ? `, ${r.skipped} skipped` : ''}`); await load();
    } catch (err: any) { toast.error('Could not import', { detail: err.message }); }
  });
  return (
    <section className="card stack no-print">
      <h2>Bus tracking today</h2>
      <p className="muted small">Open the tracking link on the driver&rsquo;s phone and leave it open during the run, or point a GPS tracker at it. When the bus comes within 1 km of a stop, and when it arrives, parents of children at that stop see it on their parent link. Set each stop&rsquo;s location first (latitude, longitude; copy it from any map).</p>
      {data.routes.map((r) => (
        <div key={r.id} className="stack">
          <h3>{r.name}{r.vehicle ? ` (${r.vehicle})` : ''}</h3>
          <p className="small">{r.last ? <>Last seen {timeText(r.last.at)} {new Date(r.last.at).toLocaleDateString()} · <a href={`https://www.openstreetmap.org/?mlat=${r.last.lat}&mlon=${r.last.lng}#map=16/${r.last.lat}/${r.last.lng}`} target="_blank" rel="noreferrer">map</a></> : <span className="muted">No position received yet.</span>}</p>
          <div className="table-wrap"><table>
            <thead><tr><th>Stop</th><th>Pick-up</th><th>Riders</th><th>Near</th><th>Arrived</th>{data.can_admin && <th>Location</th>}</tr></thead>
            <tbody>{r.stops.map((s) => (
              <tr key={s.id}><td>{s.name}</td><td>{s.pickup_time || ''}</td><td>{s.riders}</td><td>{timeText(s.near_at)}</td><td>{timeText(s.arrived_at)}</td>
                {data.can_admin && <td><div className="row-actions"><input aria-label={`Location of ${s.name}`} placeholder="24.8607, 67.0011" value={place[s.id] ?? (s.lat !== null ? `${s.lat}, ${s.lng}` : '')} onChange={(e) => setPlace({ ...place, [s.id]: e.target.value })} /><button className="small" disabled={busy} onClick={() => savePlace(s.id)}>Save</button></div></td>}
              </tr>
            ))}</tbody>
          </table></div>
          {data.can_admin && (
            <div className="actions">
              {links[r.id] ? <code style={{ wordBreak: 'break-all' }}>{links[r.id]}</code> : null}
              <button className="ghost" disabled={busy} onClick={() => makeLink(r.id, !r.has_key)}>{r.has_key ? 'Show tracking link' : 'Make a tracking link'}</button>
              {r.has_key && <button className="ghost" disabled={busy} onClick={() => makeLink(r.id, true)}>New link</button>}
              <label className="button ghost">Import a tracker file (CSV)<input type="file" accept=".csv,text/csv" hidden onChange={(e) => e.target.files?.[0] && importFile(r.id, e.target.files[0])} /></label>
            </div>
          )}
        </div>
      ))}
    </section>
  );
}
