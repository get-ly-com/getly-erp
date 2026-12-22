import { useRouter } from 'next/router';
import { useCallback, useEffect, useRef, useState } from 'react';
import AppShell from '@/components/AppShell';
import { confirmDialog } from '@/components/ConfirmDialog';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import SchedulerNav from '@/components/SchedulerNav';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import SummaryStrip from '@/components/ui/SummaryStrip';
import { currentTenantId, rpc } from '@/lib/db';
import { getSupabase } from '@/lib/supabase';

// Scheduler, Calendars: each staff member connects their own Google or Outlook calendar.
//   Read busy times  -> their calendar's busy times block booking slots (same as the private-address feeds)
//   Write events     -> new, moved and cancelled bookings appear in their calendar
// Video calls: the company picks Zoom, Google Meet, Teams or its own link, and can change it per service.
// Google and Microsoft send people back to this page after signing in (register it as the redirect URL).

export default function SchedulerCalendars() {
  return <AppShell><CalendarsApp /></AppShell>;
}

const PROVIDERS: Record<string, string> = { google: 'Google Calendar', microsoft: 'Outlook / Microsoft 365' };
const VIDEO: Record<string, string> = { google_meet: 'Google Meet', teams: 'Microsoft Teams', zoom: 'Zoom', custom_link: 'Our own meeting link' };

async function post(path: string, body: Record<string, unknown>) {
  const [{ data: session }, tenant] = await Promise.all([getSupabase().auth.getSession(), currentTenantId()]);
  const response = await fetch(path, {
    method: 'POST',
    headers: { 'Content-Type': 'application/json', Authorization: `Bearer ${session.session?.access_token || ''}` },
    body: JSON.stringify({ tenant, ...body })
  });
  const json = await response.json().catch(() => null);
  if (!response.ok) throw new Error(json?.error || 'That didn’t work. Please try again.');
  return json;
}

const when = (iso?: string | null) => (iso ? new Date(iso).toLocaleString(undefined, { dateStyle: 'medium', timeStyle: 'short' }) : 'Not yet');

function CalendarsApp() {
  const router = useRouter();
  const [data, setData] = useState<any>(null);
  const [error, setError] = useState('');
  const [busy, setBusy] = useState('');
  const finishing = useRef(false);

  const load = useCallback(async () => {
    try { setData(await rpc('scheduler', 'calendar_connections_list')); setError(''); } catch (err: any) { setError(err.message); }
  }, []);
  useEffect(() => { load(); }, [load]);

  // Back from Google / Microsoft with ?code=..&state=provider.state
  useEffect(() => {
    if (!router.isReady || finishing.current) return;
    const q = Object.fromEntries(Object.entries(router.query).map(([k, v]) => [k, Array.isArray(v) ? v[0] : String(v ?? '')]));
    if (!q.code && !q.error) return;
    finishing.current = true;
    const [provider, ...rest] = String(q.state || '').split('.');
    router.replace('/dashboard/scheduler/calendars', undefined, { shallow: true });
    if (q.error) { toast.error('The calendar wasn’t connected', { detail: q.error_description || 'The sign-in was cancelled.' }); return; }
    setBusy('connect');
    post('/api/scheduler/calendar/oauth/callback', { provider, state: rest.join('.'), code: q.code })
      .then(() => { toast.success(`${PROVIDERS[provider] || 'Calendar'} connected`); load(); })
      .catch((err) => toast.error('The calendar wasn’t connected', { detail: err.message }))
      .finally(() => setBusy(''));
  }, [router, load]);

  const connect = async (provider: string) => {
    setBusy(provider);
    try { window.location.href = (await post('/api/scheduler/calendar/oauth/start', { provider })).url; }
    catch (err: any) { toast.error('Couldn’t start connecting', { detail: err.message }); setBusy(''); }
  };
  const toggle = async (c: any, patch: { read_busy?: boolean; write_events?: boolean }) => {
    try { await rpc('scheduler', 'calendar_connection_set', { p_id: c.id, p_read_busy: patch.read_busy ?? null, p_write_events: patch.write_events ?? null }); load(); }
    catch (err: any) { toast.error('Not saved', { detail: err.message }); }
  };
  const syncNow = async (c: any) => {
    setBusy(c.id);
    try {
      const r = await post('/api/scheduler/calendar/sync', { connection: c.id });
      if (r.ok) toast.success('Synced'); else toast.error('Synced with problems', { detail: r.errors?.[0] || '' });
      load();
    } catch (err: any) { toast.error('Didn’t sync', { detail: err.message }); } finally { setBusy(''); }
  };
  const disconnect = async (c: any) => {
    if (!(await confirmDialog(`Disconnect ${c.email || PROVIDERS[c.provider]}? Its busy times stop blocking bookings. Events already written stay in the calendar.`))) return;
    try { await rpc('scheduler', 'calendar_disconnect', { p_id: c.id }); load(); } catch (err: any) { toast.error('Not disconnected', { detail: err.message }); }
  };

  const conns: any[] = data?.connections || [];
  const mine = conns.filter((c) => c.mine);
  const apps = data?.apps || {};

  return (
    <div className="stack">
      <SchedulerNav />
      <div>
        <h1>Calendars and video</h1>
        <p className="muted">Connect your own Google or Outlook calendar: your busy times block booking slots and bookings show up in your calendar, with the video link.</p>
      </div>
      <SummaryStrip loading={!data} items={[
        { key: 'Connected calendars', label: 'Connected calendars', value: conns.filter((c) => c.status === 'active').length },
        { key: 'Need attention', label: 'Need attention', value: conns.filter((c) => c.status === 'error').length, tone: conns.some((c) => c.status === 'error') ? 'warn' : undefined },
        { key: 'Busy times blocking slots', label: 'Busy times blocking slots', value: conns.reduce((n, c) => n + (c.busy_count || 0), 0) }
      ]} />
      <ErrorNotice message={error} onRetry={load} />

      <section className="card">
        <h2>Your calendar</h2>
        <div className="form-actions">
          {(['google', 'microsoft'] as const).map((p) => (
            <button key={p} className={mine.some((c) => c.provider === p) ? 'always' : 'primary always'} disabled={Boolean(busy) || !apps[p]?.has_secret} onClick={() => connect(p)}
              title={apps[p]?.has_secret ? '' : 'An owner or admin needs to add the company app first'}>
              {mine.some((c) => c.provider === p) ? `Reconnect ${PROVIDERS[p]}` : `Connect ${PROVIDERS[p]}`}
            </button>
          ))}
        </div>
        {!apps.google?.has_secret && !apps.microsoft?.has_secret && <p className="muted small">An owner or admin needs to add the company’s Google or Microsoft app below before anyone can connect.</p>}
      </section>

      <section className="card">
        <h2>{data?.can_manage ? 'Team calendars' : 'Connected'}</h2>
        {!data ? <SkeletonTable /> : conns.length === 0 ? (
          <EmptyState icon="scheduler" title="No calendars connected yet" line="Connect Google or Outlook above. Your busy times then block booking slots." />
        ) : (
          <table className="table">
            <thead><tr><th>Who</th><th>Calendar</th><th>Read busy times</th><th>Write events</th><th>Last sync</th><th /></tr></thead>
            <tbody>
              {conns.map((c) => (
                <tr key={c.id}>
                  <td>{c.staff_name}</td>
                  <td>{PROVIDERS[c.provider]}<div className="muted small">{c.email}</div></td>
                  <td><input type="checkbox" aria-label={`Read busy times from ${c.email || c.provider}`} checked={c.read_busy} onChange={(e) => toggle(c, { read_busy: e.target.checked })} />{c.read_busy ? <span className="muted small"> {c.busy_count} busy</span> : null}</td>
                  <td><input type="checkbox" aria-label={`Write events to ${c.email || c.provider}`} checked={c.write_events} onChange={(e) => toggle(c, { write_events: e.target.checked })} /></td>
                  <td>{when(c.last_sync_at)}{c.last_error && <div className="small" style={{ color: 'var(--danger)' }}>{c.last_error}</div>}</td>
                  <td style={{ whiteSpace: 'nowrap', textAlign: 'right' }}>
                    <button className="small always" disabled={busy === c.id} onClick={() => syncNow(c)}>{busy === c.id ? 'Syncing…' : 'Sync now'}</button>
                    <button className="small ghost" onClick={() => disconnect(c)}>Disconnect</button>
                  </td>
                </tr>
              ))}
            </tbody>
          </table>
        )}
      </section>

      <VideoSettings apps={apps} canManage={Boolean(data?.can_manage)} />
      {data?.can_manage && <Apps apps={apps} onSaved={load} />}
    </div>
  );
}

function VideoSettings({ apps, canManage }: { apps: any; canManage: boolean }) {
  const [v, setV] = useState<any>(null);
  const [picks, setPicks] = useState<Record<string, string | null>>({});
  const [problem, setProblem] = useState('');
  const [saving, setSaving] = useState(false);
  useEffect(() => { rpc('scheduler', 'video_settings_get').then((r: any) => { setV(r); setPicks(Object.fromEntries((r.services || []).map((s: any) => [s.id, s.video_provider]))); }).catch((err) => setProblem(err.message)); }, []);
  if (!v) return <section className="card"><h2>Video calls</h2>{problem ? <ErrorNotice message={problem} /> : <SkeletonTable />}</section>;
  const videoServices = (v.services || []).filter((s: any) => s.location_type === 'video');

  const save = async () => {
    setSaving(true); setProblem('');
    try { setV(await rpc('scheduler', 'video_settings_save', { p_data: { provider: v.provider, custom_link: v.custom_link || '', services: picks } })); toast.success('Video settings saved'); }
    catch (err: any) { setProblem(err.message); } finally { setSaving(false); }
  };
  const testZoom = async () => {
    try { await post('/api/scheduler/video', { action: 'test_zoom' }); toast.success('Zoom app works'); } catch (err: any) { toast.error('Zoom didn’t accept the app', { detail: err.message }); }
  };
  const needs = (p: string) => (p === 'zoom' && !apps.zoom?.has_secret ? 'Needs the Zoom app below'
    : p === 'google_meet' ? 'Needs the staff member’s Google Calendar connected' : p === 'teams' ? 'Needs the staff member’s Outlook connected (work account)' : '');

  return (
    <section className="card">
      <h2>Video calls</h2>
      <p className="muted small">For services set to “Video call”. The link is made when the booking is confirmed and shown on the booking page, the manage-booking page and the reminder email.</p>
      <div className="stack" style={{ maxWidth: 560 }}>
        <label>Company default<select value={v.provider} disabled={!canManage} onChange={(e) => setV({ ...v, provider: e.target.value })}>
          {Object.entries(VIDEO).map(([k, label]) => <option key={k} value={k}>{label}</option>)}
        </select></label>
        {needs(v.provider) && <p className="muted small" style={{ margin: 0 }}>{needs(v.provider)}</p>}
        {(v.provider === 'custom_link' || v.custom_link) && (
          <label>Our own meeting link<input value={v.custom_link || ''} disabled={!canManage} onChange={(e) => setV({ ...v, custom_link: e.target.value })} placeholder="https://whereby.com/your-room" /></label>
        )}
      </div>
      {videoServices.length > 0 && (
        <table className="table">
          <thead><tr><th>Video service</th><th>Video by</th></tr></thead>
          <tbody>{videoServices.map((s: any) => (
            <tr key={s.id}><td>{s.name}</td><td>
              <select value={picks[s.id] || ''} disabled={!canManage} onChange={(e) => setPicks({ ...picks, [s.id]: e.target.value || null })} aria-label={`Video for ${s.name}`}>
                <option value="">Company default ({VIDEO[v.provider]})</option>
                {Object.entries(VIDEO).map(([k, label]) => <option key={k} value={k}>{label}</option>)}
              </select>
            </td></tr>
          ))}</tbody>
        </table>
      )}
      {videoServices.length === 0 && <p className="muted small">No services are set to “Video call” yet. Change a service’s location on Scheduler, Services.</p>}
      <ErrorNotice message={problem} />
      {canManage && (
        <div className="form-actions">
          <button className="primary" disabled={saving} onClick={save}>Save video settings</button>
          {apps.zoom?.has_secret && <button className="always" onClick={testZoom}>Test the Zoom app</button>}
        </div>
      )}
    </section>
  );
}

function Apps({ apps, onSaved }: { apps: any; onSaved: () => void }) {
  const [forms, setForms] = useState<Record<string, { client_id: string; client_secret: string; account_id: string }>>({});
  const [busy, setBusy] = useState('');
  const redirect = typeof window === 'undefined' ? '' : `${window.location.origin}/dashboard/scheduler/calendars`;
  const get = (p: string) => forms[p] || { client_id: apps[p]?.client_id || '', client_secret: '', account_id: apps[p]?.account_id || '' };
  const set = (p: string, patch: Partial<{ client_id: string; client_secret: string; account_id: string }>) => setForms({ ...forms, [p]: { ...get(p), ...patch } });
  const save = async (p: string) => {
    setBusy(p);
    try { const f = get(p); await rpc('scheduler', 'calendar_app_save', { p_provider: p, p_client_id: f.client_id, p_client_secret: f.client_secret, p_account_id: f.account_id }); toast.success('App saved'); setForms({ ...forms, [p]: { ...f, client_secret: '' } }); onSaved(); }
    catch (err: any) { toast.error('Not saved', { detail: err.message }); } finally { setBusy(''); }
  };
  const remove = async (p: string) => {
    if (!(await confirmDialog('Remove this app? Calendars connected through it stop syncing until it is added again.'))) return;
    try { await rpc('scheduler', 'calendar_app_remove', { p_provider: p }); onSaved(); } catch (err: any) { toast.error('Not removed', { detail: err.message }); }
  };
  const HELP: Record<string, string> = {
    google: 'Google Cloud console: OAuth client (Web application) with the Calendar API on. Redirect URL:',
    microsoft: 'Microsoft Entra app registration (any account type), Calendars.ReadWrite and User.Read delegated permissions. Redirect URL:',
    zoom: 'Zoom Marketplace: a Server-to-Server OAuth app with the meeting:write scope. Use a test account until you are ready.'
  };
  return (
    <section className="card">
      <h2>Company apps</h2>
      <p className="muted small">Each company uses its own Google, Microsoft and Zoom apps. Secrets are kept in the vault and never shown again.</p>
      <div style={{ display: 'grid', gridTemplateColumns: 'repeat(auto-fit, minmax(260px, 1fr))', gap: 16 }}>
        {(['google', 'microsoft', 'zoom'] as const).map((p) => (
          <div key={p} className="stack">
            <h3 style={{ margin: 0 }}>{p === 'google' ? 'Google' : p === 'microsoft' ? 'Microsoft' : 'Zoom'} {apps[p]?.has_secret ? <span className="muted small">(added)</span> : null}</h3>
            <p className="muted small" style={{ margin: 0 }}>{HELP[p]} {p !== 'zoom' && <code>{redirect}</code>}</p>
            <label>Client ID<input value={get(p).client_id} onChange={(e) => set(p, { client_id: e.target.value.trim() })} /></label>
            <label>Client secret<input type="password" autoComplete="off" value={get(p).client_secret} onChange={(e) => set(p, { client_secret: e.target.value })} placeholder={apps[p]?.has_secret ? 'Saved; type to replace' : ''} /></label>
            {p === 'zoom' && <label>Account ID<input value={get(p).account_id} onChange={(e) => set(p, { account_id: e.target.value.trim() })} /></label>}
            <div className="form-actions">
              <button className="primary" disabled={busy === p} onClick={() => save(p)}>Save</button>
              {apps[p] && <button className="ghost" onClick={() => remove(p)}>Remove</button>}
            </div>
          </div>
        ))}
      </div>
    </section>
  );
}
