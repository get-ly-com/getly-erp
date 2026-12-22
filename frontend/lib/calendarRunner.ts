// Server only. Runs the calendar sync with the automations server key: pulls busy times for due connections
// and pushes bookings (events + video links). Used by /api/scheduler/calendar/sync and /api/scheduler/video.
import { createClient } from '@supabase/supabase-js';
import { App, BookingJob, CalProvider, Fetcher, SyncError, Tokens, deleteCalendarEvent, fetchBusy, freshTokens, syncBooking, zoomAccessToken } from '@/lib/calendarSync';

const DAY = 86400000;

export const realFetch: Fetcher = async (url, init = {}) => {
  const controller = new AbortController();
  const timer = setTimeout(() => controller.abort(), 15000);
  try {
    const response = await fetch(url, { ...init, signal: controller.signal, redirect: 'error' });
    const text = await response.text();
    let json: any = null;
    try { json = text ? JSON.parse(text) : null; } catch { /* not JSON */ }
    return { ok: response.ok, status: response.status, json };
  } catch (err: any) {
    throw new SyncError(err?.name === 'AbortError' ? 'The calendar service took too long to answer' : 'The calendar service couldn’t be reached');
  } finally {
    clearTimeout(timer);
  }
};

export function serverDb() {
  const url = process.env.NEXT_PUBLIC_SUPABASE_URL;
  const anon = process.env.NEXT_PUBLIC_SUPABASE_ANON_KEY;
  if (!url || !anon) throw new Error('The database connection isn’t configured on this server');
  return createClient(url, anon, { auth: { persistSession: false, autoRefreshToken: false } }).schema('scheduler');
}

type Db = ReturnType<typeof serverDb>;

export interface RunOptions { connection?: string | null; booking?: string | null; deadline?: number; fetcher?: Fetcher }
export interface RunReport { calendars: number; calendar_errors: number; bookings: number; booking_errors: number; errors: string[] }

export async function runSync(db: Db, key: string, opts: RunOptions = {}): Promise<RunReport> {
  const f = opts.fetcher || realFetch;
  const deadline = opts.deadline || Date.now() + 45000;
  const report: RunReport = { calendars: 0, calendar_errors: 0, bookings: 0, booking_errors: 0, errors: [] };
  const call = async <T = any>(name: string, args: Record<string, unknown>): Promise<T> => {
    const { data, error } = await db.rpc(name, { p_key: key, ...args });
    if (error) throw new Error(error.message || 'The database said no');
    return data as T;
  };

  // Access tokens, refreshed and saved when needed, once per run
  const tokens = new Map<string, Promise<string>>();
  const accessToken = (conn: string) => {
    if (!tokens.has(conn)) {
      tokens.set(conn, (async () => {
        const t: any = await call('cal_srv_tokens', { p_conn: conn });
        if (!t?.client_id || !t?.client_secret) throw new SyncError('reconnect: The company’s calendar app was removed. Ask an owner or admin to add it again.', true);
        const fresh = await freshTokens(t.provider as CalProvider, { client_id: t.client_id, client_secret: t.client_secret } as App, (t.tokens || {}) as Tokens, f);
        if (fresh.changed) await call('cal_srv_put_tokens', { p_conn: conn, p_tokens: fresh.tokens });
        return fresh.tokens.access_token;
      })());
    }
    return tokens.get(conn) as Promise<string>;
  };
  const zoomTokens = new Map<string, Promise<string>>();
  const zoomFor = (tenant: string) => () => {
    if (!zoomTokens.has(tenant)) {
      zoomTokens.set(tenant, (async () => {
        const app: any = await call('cal_srv_zoom_app', { p_tenant: tenant });
        if (!app) throw new SyncError('Add the company’s Zoom app on Scheduler, Calendars to create Zoom links');
        return zoomAccessToken(app, f);
      })());
    }
    return zoomTokens.get(tenant) as Promise<string>;
  };

  // 1. Busy times in (only when not asked for one booking)
  if (!opts.booking) {
    const due: any[] = await call('cal_srv_due', { p_limit: 20, p_only: opts.connection || null });
    for (const c of due) {
      if (Date.now() > deadline) break;
      report.calendars += 1;
      try {
        if (!c.read_busy) { await call('cal_srv_save_busy', { p_conn: c.id, p_blocks: null, p_cursor: null, p_error: null }); continue; }
        const now = new Date();
        const blocks = await fetchBusy(c.provider, await accessToken(c.id), c.calendar_id, new Date(now.getTime() - DAY), new Date(now.getTime() + 60 * DAY), f);
        await call('cal_srv_save_busy', { p_conn: c.id, p_blocks: blocks.slice(0, 3000), p_cursor: null, p_error: null });
      } catch (err: any) {
        report.calendar_errors += 1;
        report.errors.push(String(err?.message || err).slice(0, 200));
        await call('cal_srv_save_busy', { p_conn: c.id, p_blocks: null, p_cursor: null, p_error: String(err?.message || 'Sync failed').slice(0, 300) }).catch(() => null);
      }
    }
  }

  // 2. Bookings out: events and video links. A person's own "Sync now" stops here: the list below covers every company,
  //    so only the 5-minute job may work through it (or one named booking).
  if (opts.connection && !opts.booking) return report;
  const jobs: BookingJob[] = await call('booking_srv_pending_sync', { p_limit: 25, p_booking: opts.booking || null });
  // 3. Events left behind when a booking went to someone else (first, so the old time is free again)
  const leftovers: any[] = opts.booking ? [] : await call('cal_srv_leftovers', {});
  for (const l of leftovers) {
    if (Date.now() > deadline) break;
    let ok = false;
    try { await deleteCalendarEvent(l.provider, l.calendar_id, l.event_id, await accessToken(l.connection_id), f); ok = true; } catch (err: any) {
      report.errors.push(String(err?.message || err).slice(0, 200));
    }
    await call('cal_srv_leftover_done', { p_id: l.id, p_ok: ok });
  }

  for (const job of jobs) {
    if (Date.now() > deadline) break;
    report.bookings += 1;
    try {
      const results = await syncBooking(job, { fetch: f, accessToken, zoomToken: zoomFor((job as any).tenant_id) });
      if (!results.length) throw new SyncError('No video link could be made: add your own meeting link on Scheduler, Calendars');
      for (const r of results) {
        await call('booking_srv_set_external', { p_booking: job.id, p_provider: r.provider, p_event_id: r.event_id, p_video_url: r.video_url });
      }
    } catch (err: any) {
      report.booking_errors += 1;
      const msg = String(err?.message || 'Sync failed').replace(/^reconnect:\s*/, '');
      report.errors.push(msg.slice(0, 200));
      await call('booking_srv_sync_failed', { p_booking: job.id, p_error: msg.slice(0, 300) }).catch(() => null);
      if (err instanceof SyncError && err.reconnect && job.connection) {
        await call('cal_srv_save_busy', { p_conn: job.connection.id, p_blocks: null, p_cursor: null, p_error: err.message }).catch(() => null);
      }
    }
  }
  return report;
}
