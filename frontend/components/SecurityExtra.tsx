import { useCallback, useEffect, useState } from 'react';
import { amount } from '@/components/ShopNav';
import { toast } from '@/components/Toast';
import { LoadState, when } from '@/components/SectorKit';
import { formatDate } from '@/lib/api';
import { downloadCsv } from '@/lib/csv';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import { confirmDialog } from '@/components/ConfirmDialog';

// Tabs added to the Guarding page: check-in areas, missed-patrol alerts, licences, overtime and night pay, and the client portal.

// The phone's position, or null when location is off or not allowed
export const here = () => new Promise<{ lat: number; lng: number; accuracy: number } | null>((resolve) => {
  if (typeof navigator === 'undefined' || !('geolocation' in navigator)) { resolve(null); return; }
  navigator.geolocation.getCurrentPosition((p) => resolve({ lat: p.coords.latitude, lng: p.coords.longitude, accuracy: p.coords.accuracy }), () => resolve(null),
    { enableHighAccuracy: true, timeout: 10000, maximumAge: 30000 });
});

function useLoad<T>(fn: () => Promise<T>) {
  const [data, setData] = useState<T | null>(null);
  const [error, setError] = useState('');
  const load = useCallback(() => fn().then((d) => { setData(d); setError(''); }).catch((e) => setError(e.message)), [fn]);
  useEffect(() => { load(); }, [load]);
  return { data, error, load };
}

export function SiteAreas({ sites, canManage, onDone }: { sites: any[]; canManage: boolean; onDone: () => void }) {
  const [f, setF] = useState<Record<string, any>>({});
  const { busy, run } = useSubmit();
  const save = (s: any) => run(async () => {
    const v = { ...s, ...(f[s.id] || {}) };
    const [lat, lng] = String(v.place ?? (s.lat !== null && s.lat !== undefined ? `${s.lat}, ${s.lng}` : '')).split(',').map((x: string) => Number(x.trim()));
    try {
      await rpc('hr', 'sg_site_geo', { p_site: s.id, p_lat: Number.isFinite(lat) && v.place !== '' ? lat : null, p_lng: Number.isFinite(lng) && v.place !== '' ? lng : null,
        p_radius: Number(v.radius_m || 200), p_geofence: !!v.geofence, p_patrol_minutes: v.patrol_every_minutes ? Number(v.patrol_every_minutes) : null });
      toast.success('Saved'); onDone();
    } catch (err: any) { toast.error('Could not save', { detail: err.message }); }
  });
  const pickHere = (id: string) => run(async () => {
    const p = await here();
    if (!p) { toast.error('Location is off or not allowed on this device'); return; }
    setF({ ...f, [id]: { ...(f[id] || {}), place: `${p.lat.toFixed(6)}, ${p.lng.toFixed(6)}` } });
  });
  if (!canManage) return <p className="muted">Only an owner or admin can change check-in areas.</p>;
  return (
    <section className="card stack">
      <p className="muted small">Set where each site is. With the check-in area on, a guard can only check in or out when their phone is within that distance of the site. Owners and admins can still check a guard in from anywhere; that is recorded. Set a patrol round to get an alert when a checkpoint is not scanned in time.</p>
      <div className="table-wrap"><table>
        <thead><tr><th>Site</th><th>Location (latitude, longitude)</th><th>Area (metres)</th><th>Check-in area on</th><th>Patrol every (minutes)</th><th /></tr></thead>
        <tbody>{sites.map((s) => {
          const v = { ...s, ...(f[s.id] || {}) };
          const set = (k: string, val: any) => setF({ ...f, [s.id]: { ...(f[s.id] || {}), [k]: val } });
          return (
            <tr key={s.id}>
              <td>{s.name}</td>
              <td><div className="row-actions"><input aria-label={`Location of ${s.name}`} value={v.place ?? (s.lat !== null && s.lat !== undefined ? `${s.lat}, ${s.lng}` : '')} onChange={(e) => set('place', e.target.value)} placeholder="24.8607, 67.0011" />
                <button type="button" className="small" disabled={busy} onClick={() => pickHere(s.id)}>I&rsquo;m here</button></div></td>
              <td><input type="number" min="20" max="5000" value={v.radius_m ?? 200} onChange={(e) => set('radius_m', e.target.value)} style={{ width: 90 }} /></td>
              <td><input type="checkbox" aria-label="Check-in area on" checked={!!v.geofence} onChange={(e) => set('geofence', e.target.checked)} /></td>
              <td><input type="number" min="10" max="1440" value={v.patrol_every_minutes ?? ''} onChange={(e) => set('patrol_every_minutes', e.target.value)} placeholder="Off" style={{ width: 90 }} /></td>
              <td><button type="button" className="small" disabled={busy} onClick={() => save(s)}>Save</button></td>
            </tr>
          );
        })}</tbody>
      </table></div>
    </section>
  );
}

export function Alerts() {
  const fetcher = useCallback(() => rpc<any>('hr', 'sg_alerts_list'), []);
  const { data, error, load } = useLoad(fetcher);
  const { busy, run } = useSubmit();
  const resolve = (id: string) => run(async () => {
    const note = window.prompt('What happened?') ?? '';
    try { await rpc('hr', 'sg_alert_resolve', { p_id: id, p_note: note }); toast.success('Marked as dealt with'); await load(); } catch (err: any) { toast.error(err.message); }
  });
  return (
    <LoadState error={error} data={data} reload={load} what="Alerts">
      {data && (
        <section className="card stack">
          <p className="muted small">Checked every 10 minutes during live shifts. Owners and admins also get a notification for each missed round.</p>
          {data.alerts.length === 0 ? <p className="muted">No missed patrols.</p> : (
            <div className="table-wrap"><table>
              <thead><tr><th>Site</th><th>Checkpoint</th><th>Guard</th><th>Was due</th><th>Status</th></tr></thead>
              <tbody>{data.alerts.map((a: any) => (
                <tr key={a.id}><td>{a.site}</td><td>{a.checkpoint}</td><td>{a.guard || ''}</td><td>{when(a.due_at)}</td>
                  <td>{a.resolved_at ? <span className="muted small">Dealt with {when(a.resolved_at)}{a.resolved_note ? `: ${a.resolved_note}` : ''}</span>
                    : <><span className="badge overdue">Open</span> {data.can_manage && <button className="small" disabled={busy} onClick={() => resolve(a.id)}>Dealt with</button>}</>}</td></tr>
              ))}</tbody>
            </table></div>
          )}
        </section>
      )}
    </LoadState>
  );
}

const LIC_STATE: Record<string, { label: string; badge: string }> = { expired: { label: 'Expired', badge: 'overdue' }, expiring: { label: 'Expiring soon', badge: 'pending' },
  ok: { label: 'Valid', badge: 'active' }, no_expiry: { label: 'No expiry', badge: 'active' } };

export function Licences() {
  const fetcher = useCallback(() => rpc<any>('hr', 'sg_licences_list'), []);
  const { data, error, load } = useLoad(fetcher);
  const [f, setF] = useState<Record<string, any>>({ kind: 'licence', required: true });
  const { busy, run } = useSubmit();
  const act = (task: () => Promise<any>, done: string, after?: () => void) => run(async () => {
    try { await task(); toast.success(done); after?.(); await load(); } catch (err: any) { toast.error('Could not save', { detail: err.message }); }
  });
  return (
    <LoadState error={error} data={data} reload={load} what="Licences">
      {data && (
        <>
          <section className="card stack">
            <p className="muted small">A guard whose required licence or training has expired can&rsquo;t be put on a shift. Anything expiring in the next 60 days is flagged.</p>
            {data.licences.length === 0 ? <p className="muted">No licences recorded yet.</p> : (
              <div className="table-wrap"><table>
                <thead><tr><th>Guard</th><th>Licence or course</th><th>Number</th><th>Expires</th><th>Status</th><th /></tr></thead>
                <tbody>{data.licences.map((l: any) => (
                  <tr key={l.id}><td>{l.guard}</td><td>{l.name}<div className="muted small">{l.kind}{l.required ? ', needed to work' : ''}</div></td><td>{l.number || ''}</td>
                    <td>{l.expires_on ? formatDate(l.expires_on) : '—'}{l.days_left !== null && l.days_left >= 0 && <div className="muted small">{l.days_left} days left</div>}</td>
                    <td><span className={`badge ${LIC_STATE[l.state].badge}`}>{LIC_STATE[l.state].label}</span></td>
                    <td>{data.can_manage && <button className="ghost small" disabled={busy} onClick={async () => (await confirmDialog('Remove this record?')) && act(() => rpc('hr', 'sg_licence_save', { p_data: { id: l.id, remove: 'true' } }), 'Removed')}>Remove</button>}</td></tr>
                ))}</tbody>
              </table></div>
            )}
          </section>
          {data.can_manage && (
            <section className="card stack">
              <h2>Add a licence or course</h2>
              <form className="form-grid" onSubmit={(e) => { e.preventDefault(); act(() => rpc('hr', 'sg_licence_save', { p_data: f }), 'Saved', () => setF({ kind: 'licence', required: true })); }}>
                <label>Guard<select required value={f.employee_id || ''} onChange={(e) => setF({ ...f, employee_id: e.target.value })}><option value="">Choose</option>{data.guards.map((g: any) => <option key={g.id} value={g.id}>{g.name}</option>)}</select></label>
                <label>Kind<select value={f.kind} onChange={(e) => setF({ ...f, kind: e.target.value })}><option value="licence">Licence</option><option value="training">Training</option><option value="other">Other</option></select></label>
                <label>Name<input required value={f.name || ''} onChange={(e) => setF({ ...f, name: e.target.value })} placeholder="Security guard licence, first aid…" /></label>
                <label>Number<input value={f.number || ''} onChange={(e) => setF({ ...f, number: e.target.value })} /></label>
                <label>Issued<input type="date" value={f.issued_on || ''} onChange={(e) => setF({ ...f, issued_on: e.target.value })} /></label>
                <label>Expires<input type="date" value={f.expires_on || ''} onChange={(e) => setF({ ...f, expires_on: e.target.value })} /></label>
                <label className="checkbox"><input type="checkbox" checked={!!f.required} onChange={(e) => setF({ ...f, required: e.target.checked })} />Needed to work</label>
                <div className="actions"><button className="primary" disabled={busy}>Save</button></div>
              </form>
            </section>
          )}
        </>
      )}
    </LoadState>
  );
}

export function PayRules() {
  const fetcher = useCallback(() => rpc<any>('hr', 'sg_pay_rules_get'), []);
  const { data, error, load } = useLoad(fetcher);
  const [rules, setRules] = useState<any>(null);
  const [rates, setRates] = useState<Record<string, string>>({});
  const monday = (() => { const d = new Date(); d.setDate(d.getDate() - ((d.getDay() + 6) % 7)); return d.toISOString().slice(0, 10); })();
  const [range, setRange] = useState({ from: monday, to: new Date().toISOString().slice(0, 10), run: '' });
  const [report, setReport] = useState<any>(null);
  const { busy, run } = useSubmit();
  useEffect(() => { if (data) { setRules({ ...data.rules, night_start: String(data.rules.night_start).slice(0, 5), night_end: String(data.rules.night_end).slice(0, 5) });
    setRates(Object.fromEntries(data.rates.map((r: any) => [r.employee_id, r.hourly_rate === null ? '' : String(r.hourly_rate)]))); } }, [data]);
  const save = () => run(async () => {
    try { await rpc('hr', 'sg_pay_rules_save', { p_rules: rules, p_rates: Object.entries(rates).map(([employee_id, hourly_rate]) => ({ employee_id, hourly_rate })) }); toast.success('Pay rules saved'); await load(); }
    catch (err: any) { toast.error('Could not save', { detail: err.message }); }
  });
  const calc = () => run(async () => {
    try { setReport(await rpc('hr', 'sg_pay_report', { p_from: range.from, p_to: range.to })); } catch (err: any) { toast.error('Could not work out pay', { detail: err.message }); }
  });
  const send = () => run(async () => {
    if (!(await confirmDialog('Add each guard’s overtime, night and weekend premiums to their line in the chosen draft pay run? Sending again replaces the earlier amounts.'))) return;
    try { const r = await rpc<any>('hr', 'sg_pay_to_run', { p_run: range.run, p_from: range.from, p_to: range.to, p_confirm: true }); toast.success(`${r.updated} pay lines updated`, { detail: r.not_in_run.length ? `Not in this run: ${r.not_in_run.join(', ')}` : undefined }); }
    catch (err: any) { toast.error('Could not send to payroll', { detail: err.message }); }
  });
  const exportCsv = () => report && downloadCsv(`guard-pay-${range.from}-to-${range.to}.csv`, [
    ['Guard', 'Shifts', 'Hours', 'Overtime hours', 'Night hours', 'Weekend hours', 'Rate', 'Base pay', 'Overtime premium', 'Night premium', 'Weekend premium', 'Total'],
    ...report.guards.map((g: any) => [g.guard, g.shifts, g.hours, g.overtime, g.night, g.weekend, g.rate, g.base_pay, g.overtime_premium, g.night_premium, g.weekend_premium, g.total])]);
  return (
    <LoadState error={error} data={data} reload={load} what="Pay rules">
      {data && rules && (
        <>
          <section className="card stack">
            <h2>Rules</h2>
            <div className="form-grid">
              <label>Standard hourly rate<input type="number" min="0" step="0.01" value={rules.base_rate} onChange={(e) => setRules({ ...rules, base_rate: e.target.value })} /></label>
              <label>Overtime after (hours a week)<input type="number" min="0" max="168" value={rules.overtime_after_hours} onChange={(e) => setRules({ ...rules, overtime_after_hours: e.target.value })} /></label>
              <label>Overtime pays (× rate)<input type="number" min="1" max="5" step="0.05" value={rules.overtime_multiplier} onChange={(e) => setRules({ ...rules, overtime_multiplier: e.target.value })} /></label>
              <label>Night starts<input type="time" value={rules.night_start} onChange={(e) => setRules({ ...rules, night_start: e.target.value })} /></label>
              <label>Night ends<input type="time" value={rules.night_end} onChange={(e) => setRules({ ...rules, night_end: e.target.value })} /></label>
              <label>Night hours pay (× rate)<input type="number" min="1" max="5" step="0.05" value={rules.night_multiplier} onChange={(e) => setRules({ ...rules, night_multiplier: e.target.value })} /></label>
              <label>Weekend hours pay (× rate)<input type="number" min="1" max="5" step="0.05" value={rules.weekend_multiplier} onChange={(e) => setRules({ ...rules, weekend_multiplier: e.target.value })} /></label>
              <label>Time zone<input value={rules.time_zone} onChange={(e) => setRules({ ...rules, time_zone: e.target.value })} placeholder="Asia/Karachi" /></label>
            </div>
            <details><summary>Guards&rsquo; own hourly rates</summary>
              <div className="form-grid">{data.rates.map((r: any) => <label key={r.employee_id}>{r.name}<input type="number" min="0" step="0.01" value={rates[r.employee_id] ?? ''} placeholder="Standard rate" onChange={(e) => setRates({ ...rates, [r.employee_id]: e.target.value })} /></label>)}</div>
            </details>
            <div className="actions"><button className="primary" disabled={busy} onClick={save}>Save rules</button></div>
          </section>
          <section className="card stack">
            <h2>Pay for a period</h2>
            <div className="form-grid">
              <label>From<input type="date" value={range.from} onChange={(e) => setRange({ ...range, from: e.target.value })} /></label>
              <label>To<input type="date" value={range.to} onChange={(e) => setRange({ ...range, to: e.target.value })} /></label>
              <div className="actions"><button disabled={busy} onClick={calc}>Work it out</button>{report && <button className="ghost" onClick={exportCsv}>Download CSV</button>}</div>
            </div>
            {report && (report.guards.length === 0 ? <p className="muted">No completed shifts in this period.</p> : (
              <div className="table-wrap"><table>
                <thead><tr><th>Guard</th><th className="num">Hours</th><th className="num">Overtime</th><th className="num">Night</th><th className="num">Weekend</th><th className="num">Base pay</th><th className="num">Premiums</th><th className="num">Total</th></tr></thead>
                <tbody>{report.guards.map((g: any) => (
                  <tr key={g.employee_id}><td>{g.guard}<div className="muted small">{g.shifts} shifts at {amount(g.rate, report.currency)}</div></td><td className="num">{g.hours}</td><td className="num">{g.overtime}</td><td className="num">{g.night}</td><td className="num">{g.weekend}</td>
                    <td className="num">{amount(g.base_pay, report.currency)}</td><td className="num">{amount(Number(g.overtime_premium) + Number(g.night_premium) + Number(g.weekend_premium), report.currency)}</td><td className="num"><strong>{amount(g.total, report.currency)}</strong></td></tr>
                ))}</tbody>
              </table></div>
            ))}
            {report && report.guards.length > 0 && (
              <div className="form-grid">
                <label>Draft pay run<select value={range.run} onChange={(e) => setRange({ ...range, run: e.target.value })}><option value="">Choose</option>{data.runs.map((r: any) => <option key={r.id} value={r.id}>Run {r.run_number}: {formatDate(r.period_start)} to {formatDate(r.period_end)}</option>)}</select></label>
                <div className="actions"><button className="primary" disabled={busy || !range.run} onClick={send}>Add premiums to payroll</button></div>
                {data.runs.length === 0 && <p className="muted small">Start a pay run in Payroll first.</p>}
              </div>
            )}
          </section>
        </>
      )}
    </LoadState>
  );
}

export function ClientLinks() {
  const fetcher = useCallback(() => rpc<any[]>('hr', 'sg_client_links_list'), []);
  const { data, error, load } = useLoad(fetcher);
  const { busy, run } = useSubmit();
  const act = (customer: string, off: boolean) => run(async () => {
    if (off && !(await confirmDialog('Turn off this client’s link? It stops working at once.'))) return;
    try { await rpc('hr', 'sg_client_link', { p_customer: customer, p_off: off }); toast.success(off ? 'Link turned off' : 'New link made'); await load(); } catch (err: any) { toast.error(err.message); }
  });
  const origin = typeof window !== 'undefined' ? window.location.origin : '';
  return (
    <LoadState error={error} data={data} reload={load} what="Client links">
      {data && (
        <section className="card stack">
          <p className="muted small">Give each client a private link to see their sites: incidents and how they were handled, patrol scans, missed rounds and guard hours. Guards&rsquo; names are not shown.</p>
          {data.length === 0 ? <p className="muted">Add a site for a client first.</p> : (
            <div className="table-wrap"><table>
              <thead><tr><th>Client</th><th>Sites</th><th>Link</th><th /></tr></thead>
              <tbody>{data.map((c: any) => (
                <tr key={c.customer_id}><td>{c.client}</td><td>{c.sites}</td>
                  <td className="wrap">{c.token ? <><code style={{ wordBreak: 'break-all' }}>{`${origin}/guarding/${c.token}`}</code><div className="muted small">{c.views} views{c.last_viewed_at ? `, last ${when(c.last_viewed_at)}` : ''}</div></> : <span className="muted">No link</span>}</td>
                  <td><div className="row-actions"><button className="small" disabled={busy} onClick={() => act(c.customer_id, false)}>{c.token ? 'New link' : 'Make a link'}</button>{c.token && <button className="ghost small" disabled={busy} onClick={() => act(c.customer_id, true)}>Turn off</button>}</div></td></tr>
              ))}</tbody>
            </table></div>
          )}
        </section>
      )}
    </LoadState>
  );
}
