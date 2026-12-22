// Two-way calendar sync and video links for bookings. Pure provider logic: every network call goes through an
// injected fetch, so tests replay recorded answers (tests/calendarSync.test.mts) and the API routes pass the real one.
//
//   Google    - OAuth 2 (offline access). Busy times: freeBusy. Events: Calendar API v3; a Meet link comes from
//               conferenceData.createRequest (conferenceDataVersion=1).
//   Microsoft - OAuth 2 v2.0 (offline_access). Busy times: calendarView over the next 60 days (refreshed in full each
//               run; showAs free and cancelled events are skipped). Events: Graph /me/events; a Teams link comes from
//               isOnlineMeeting + onlineMeetingProvider teamsForBusiness (needs a work or school account).
//   Zoom      - Server-to-Server OAuth (account_credentials). Meetings: POST /users/me/meetings.
// Each company brings its own Google / Microsoft / Zoom app (scheduler.calendar_apps). Built and tested against
// recorded responses; not yet proven against live accounts.

export type CalProvider = 'google' | 'microsoft';
export type VideoProvider = 'zoom' | 'google_meet' | 'teams' | 'custom_link';
export type Fetcher = (url: string, init?: { method?: string; headers?: Record<string, string>; body?: string }) => Promise<{ ok: boolean; status: number; json: any }>;

export class SyncError extends Error {
  reconnect: boolean;
  constructor(message: string, reconnect = false) { super(message); this.reconnect = reconnect; }
}

export interface App { client_id: string; client_secret: string }
export interface Tokens { access_token: string; refresh_token?: string; expires_at?: number }
export interface Block { start: string; end: string }

export const REDIRECT_PATH = '/dashboard/scheduler/calendars';
const GOOGLE_SCOPES = 'openid email https://www.googleapis.com/auth/calendar.events https://www.googleapis.com/auth/calendar.freebusy';
const MS_SCOPES = 'offline_access openid email User.Read Calendars.ReadWrite';
const MS_TOKEN = 'https://login.microsoftonline.com/common/oauth2/v2.0/token';
const GOOGLE_TOKEN = 'https://oauth2.googleapis.com/token';
const GRAPH = 'https://graph.microsoft.com/v1.0';
const GCAL = 'https://www.googleapis.com/calendar/v3';

const form = (v: Record<string, string>) => new URLSearchParams(v).toString();
const FORM = { 'Content-Type': 'application/x-www-form-urlencoded' };
const bearer = (t: string) => ({ Authorization: `Bearer ${t}`, 'Content-Type': 'application/json' });
const errText = (r: { status: number; json: any }) =>
  String(r.json?.error?.message || r.json?.error_description || r.json?.error || `error ${r.status}`).slice(0, 200);

// ---------------------------------------------------------------- sign-in
export function authorizeUrl(provider: CalProvider, clientId: string, redirect: string, state: string): string {
  if (provider === 'google') {
    return `https://accounts.google.com/o/oauth2/v2/auth?${form({
      client_id: clientId, redirect_uri: redirect, response_type: 'code', scope: GOOGLE_SCOPES,
      access_type: 'offline', prompt: 'consent', include_granted_scopes: 'true', state
    })}`;
  }
  return `https://login.microsoftonline.com/common/oauth2/v2.0/authorize?${form({
    client_id: clientId, redirect_uri: redirect, response_type: 'code', response_mode: 'query', scope: MS_SCOPES, prompt: 'select_account', state
  })}`;
}

const tokensFrom = (json: any, now: number, old?: Tokens): Tokens => ({
  access_token: String(json.access_token),
  refresh_token: json.refresh_token || old?.refresh_token,
  expires_at: now + Math.max(60, Number(json.expires_in) || 3600) * 1000
});

export async function exchangeCode(provider: CalProvider, app: App, code: string, redirect: string, f: Fetcher, now = Date.now()): Promise<{ tokens: Tokens; email: string }> {
  const r = await f(provider === 'google' ? GOOGLE_TOKEN : MS_TOKEN, {
    method: 'POST', headers: FORM,
    body: form({ client_id: app.client_id, client_secret: app.client_secret, code, redirect_uri: redirect, grant_type: 'authorization_code', ...(provider === 'microsoft' ? { scope: MS_SCOPES } : {}) })
  });
  if (!r.ok || !r.json?.access_token) throw new SyncError(`The sign-in didn’t finish: ${errText(r)}`);
  const tokens = tokensFrom(r.json, now);
  const me = await f(provider === 'google' ? 'https://openidconnect.googleapis.com/v1/userinfo' : `${GRAPH}/me?$select=mail,userPrincipalName`, { headers: bearer(tokens.access_token) });
  const email = String((provider === 'google' ? me.json?.email : me.json?.mail || me.json?.userPrincipalName) || '').slice(0, 254);
  return { tokens, email };
}

// A fresh access token when the saved one is (nearly) expired. changed = true means save the new tokens.
export async function freshTokens(provider: CalProvider, app: App, tokens: Tokens, f: Fetcher, now = Date.now()): Promise<{ tokens: Tokens; changed: boolean }> {
  if (tokens.access_token && tokens.expires_at && tokens.expires_at - now > 120000) return { tokens, changed: false };
  if (!tokens.refresh_token) throw new SyncError('reconnect: The calendar access ran out. Connect it again.', true);
  const r = await f(provider === 'google' ? GOOGLE_TOKEN : MS_TOKEN, {
    method: 'POST', headers: FORM,
    body: form({ client_id: app.client_id, client_secret: app.client_secret, refresh_token: tokens.refresh_token, grant_type: 'refresh_token', ...(provider === 'microsoft' ? { scope: MS_SCOPES } : {}) })
  });
  if (!r.ok || !r.json?.access_token) {
    const revoked = r.json?.error === 'invalid_grant' || r.status === 400 || r.status === 401;
    throw new SyncError(`${revoked ? 'reconnect: ' : ''}The calendar refused the saved access (${errText(r)}). Connect it again.`, revoked);
  }
  return { tokens: tokensFrom(r.json, now, tokens), changed: true };
}

// ---------------------------------------------------------------- busy times
export async function fetchBusy(provider: CalProvider, accessToken: string, calendarId: string, from: Date, to: Date, f: Fetcher): Promise<Block[]> {
  if (provider === 'google') {
    const id = calendarId || 'primary';
    const r = await f(`${GCAL}/freeBusy`, { method: 'POST', headers: bearer(accessToken), body: JSON.stringify({ timeMin: from.toISOString(), timeMax: to.toISOString(), items: [{ id }] }) });
    if (r.status === 401) throw new SyncError('reconnect: Google refused the access. Connect the calendar again.', true);
    if (!r.ok) throw new SyncError(`Google said: ${errText(r)}`);
    const cal = r.json?.calendars?.[id];
    if (cal?.errors?.length) throw new SyncError(`Google couldn’t read that calendar (${cal.errors[0]?.reason || 'error'})`);
    return (cal?.busy || []).map((b: any) => ({ start: new Date(b.start).toISOString(), end: new Date(b.end).toISOString() }));
  }
  const base = calendarId && calendarId !== 'primary' ? `${GRAPH}/me/calendars/${encodeURIComponent(calendarId)}/calendarView` : `${GRAPH}/me/calendarView`;
  let url: string | null = `${base}?${form({ startDateTime: from.toISOString(), endDateTime: to.toISOString(), $select: 'start,end,showAs,isCancelled', $top: '500' })}`;
  const out: Block[] = [];
  for (let page = 0; url && page < 6; page += 1) {
    const r: { ok: boolean; status: number; json: any } = await f(url, { headers: { ...bearer(accessToken), Prefer: 'outlook.timezone="UTC"' } });
    if (r.status === 401) throw new SyncError('reconnect: Microsoft refused the access. Connect the calendar again.', true);
    if (!r.ok) throw new SyncError(`Microsoft said: ${errText(r)}`);
    for (const e of r.json?.value || []) {
      if (e.isCancelled || e.showAs === 'free' || e.showAs === 'workingElsewhere') continue;
      const s = msTime(e.start); const en = msTime(e.end);
      if (s && en) out.push({ start: s, end: en });
    }
    url = r.json?.['@odata.nextLink'] || null;
  }
  return out;
}

// Graph gives "2026-12-08T09:00:00.0000000" with timeZone "UTC" (because of the Prefer header)
const msTime = (t: any): string | null => {
  if (!t?.dateTime) return null;
  const raw = String(t.dateTime).replace(/\.\d+$/, '');
  const d = new Date(/[zZ]|[+-]\d\d:\d\d$/.test(raw) ? raw : `${raw}Z`);
  return Number.isNaN(d.getTime()) ? null : d.toISOString();
};

// ---------------------------------------------------------------- bookings -> events
export interface BookingJob {
  id: string; status: 'booked' | 'cancelled'; starts_at: string; ends_at: string; service: string; customer_name: string;
  customer_email?: string | null; notes?: string | null; location_type: string; location_detail?: string | null; staff_name?: string; org?: string;
  video_url?: string | null; video_provider?: VideoProvider | null; custom_link?: string | null;
  external_event_ids: Record<string, string>;
  connection?: { id: string; provider: CalProvider; calendar_id: string } | null;
  zoom_ready?: boolean;
}
export interface SyncResult { provider: 'google' | 'microsoft' | 'zoom' | 'custom_link'; event_id: string | null; video_url: string | null }
export interface SyncDeps {
  fetch: Fetcher;
  accessToken: (connectionId: string) => Promise<string>;
  zoomToken?: () => Promise<string>;
}

export const eventTitle = (j: BookingJob) => `${j.service}: ${j.customer_name}`.slice(0, 250);
export function eventText(j: BookingJob, video: string | null): string {
  return [
    `${j.service} with ${j.customer_name}`,
    j.customer_email ? `Email: ${j.customer_email}` : '',
    video ? `Video call: ${video}` : '',
    j.location_type !== 'video' && j.location_detail ? `Where: ${j.location_detail}` : '',
    j.notes ? `Notes: ${j.notes}` : '',
    `Booked through ${j.org || 'ErpJoy'} (booking ${j.id})`
  ].filter(Boolean).join('\n');
}

export function googleEventBody(j: BookingJob, video: string | null, withMeet: boolean): any {
  return {
    summary: eventTitle(j), description: eventText(j, video),
    start: { dateTime: new Date(j.starts_at).toISOString() }, end: { dateTime: new Date(j.ends_at).toISOString() },
    location: video || (j.location_type !== 'video' ? j.location_detail || undefined : undefined),
    extendedProperties: { private: { erpjoy_booking: j.id } },
    ...(withMeet ? { conferenceData: { createRequest: { requestId: `bk-${j.id}`, conferenceSolutionKey: { type: 'hangoutsMeet' } } } } : {})
  };
}

export function msEventBody(j: BookingJob, video: string | null, withTeams: boolean): any {
  return {
    subject: eventTitle(j), body: { contentType: 'text', content: eventText(j, video) },
    start: { dateTime: new Date(j.starts_at).toISOString().replace('Z', ''), timeZone: 'UTC' },
    end: { dateTime: new Date(j.ends_at).toISOString().replace('Z', ''), timeZone: 'UTC' },
    location: { displayName: video || (j.location_type !== 'video' ? j.location_detail || '' : '') },
    transactionId: `bk-${j.id}`,
    ...(withTeams ? { isOnlineMeeting: true, onlineMeetingProvider: 'teamsForBusiness' } : {})
  };
}

export const googleMeetLink = (event: any): string | null =>
  event?.hangoutLink || event?.conferenceData?.entryPoints?.find((p: any) => p.entryPointType === 'video')?.uri || null;
export const teamsLink = (event: any): string | null => event?.onlineMeeting?.joinUrl || null;
const httpsOnly = (u: string | null | undefined): string | null => (u && /^https:\/\/\S{4,995}$/.test(u) ? u : null);

export async function zoomAccessToken(app: App & { account_id: string }, f: Fetcher): Promise<string> {
  const basic = typeof Buffer !== 'undefined' ? Buffer.from(`${app.client_id}:${app.client_secret}`).toString('base64') : btoa(`${app.client_id}:${app.client_secret}`);
  const r = await f(`https://zoom.us/oauth/token?${form({ grant_type: 'account_credentials', account_id: app.account_id })}`, { method: 'POST', headers: { Authorization: `Basic ${basic}` } });
  if (!r.ok || !r.json?.access_token) throw new SyncError(`Zoom refused the app credentials: ${errText(r)}`);
  return String(r.json.access_token);
}

const zoomBody = (j: BookingJob) => ({
  topic: eventTitle(j).slice(0, 200), start_time: new Date(j.starts_at).toISOString().replace(/\.\d{3}Z$/, 'Z'), timezone: 'UTC',
  duration: Math.max(5, Math.round((new Date(j.ends_at).getTime() - new Date(j.starts_at).getTime()) / 60000))
});

async function zoomMeeting(j: BookingJob, token: string, f: Fetcher): Promise<{ id: string; url: string }> {
  const r = await f('https://api.zoom.us/v2/users/me/meetings', {
    method: 'POST', headers: bearer(token),
    body: JSON.stringify({ ...zoomBody(j), type: 2, settings: { join_before_host: false, waiting_room: true } })
  });
  const url = httpsOnly(r.json?.join_url);
  if (!r.ok || !r.json?.id || !url) throw new SyncError(`Zoom didn’t create the meeting: ${errText(r)}`);
  return { id: String(r.json.id), url };
}

// Moves the Zoom meeting along with the booking. False when it was deleted in Zoom, so a new one is needed.
async function moveZoomMeeting(j: BookingJob, id: string, token: string, f: Fetcher): Promise<boolean> {
  const r = await f(`https://api.zoom.us/v2/meetings/${encodeURIComponent(id)}`, { method: 'PATCH', headers: bearer(token), body: JSON.stringify(zoomBody(j)) });
  if (r.status === 404) return false;
  if (!r.ok) throw new SyncError(`Zoom didn’t move the meeting: ${errText(r)}`);
  return true;
}

export async function deleteCalendarEvent(provider: string, calendarId: string, id: string, token: string, f: Fetcher): Promise<void> {
  const r = await f(provider === 'google'
    ? `${GCAL}/calendars/${encodeURIComponent(calendarId || 'primary')}/events/${encodeURIComponent(id)}?sendUpdates=none`
    : `${GRAPH}/me/events/${encodeURIComponent(id)}`, { method: 'DELETE', headers: bearer(token) });
  if (!r.ok && r.status !== 404 && r.status !== 410) throw new SyncError(`Couldn’t remove the ${provider} event: ${errText(r)}`);
}

async function deleteEvent(provider: string, id: string, j: BookingJob, deps: SyncDeps): Promise<void> {
  if (provider === 'zoom') {
    if (!deps.zoomToken) return;
    const r = await deps.fetch(`https://api.zoom.us/v2/meetings/${encodeURIComponent(id)}`, { method: 'DELETE', headers: bearer(await deps.zoomToken()) });
    if (!r.ok && r.status !== 404 && r.status !== 410) throw new SyncError(`Couldn’t remove the zoom event: ${errText(r)}`);
  } else {
    if (!j.connection || j.connection.provider !== provider) return; // calendar gone: nothing we can remove
    await deleteCalendarEvent(provider, j.connection.calendar_id, id, await deps.accessToken(j.connection.id), deps.fetch);
  }
}

async function upsertEvent(j: BookingJob, video: string | null, withConference: boolean, deps: SyncDeps): Promise<{ id: string; link: string | null }> {
  const c = j.connection!;
  const token = await deps.accessToken(c.id);
  const existing = j.external_event_ids?.[c.provider];
  const google = c.provider === 'google';
  const cal = encodeURIComponent(c.calendar_id || 'primary');
  const body = google ? googleEventBody(j, video, withConference) : msEventBody(j, video, withConference);
  const createUrl = google ? `${GCAL}/calendars/${cal}/events?conferenceDataVersion=1&sendUpdates=none`
    : c.calendar_id && c.calendar_id !== 'primary' ? `${GRAPH}/me/calendars/${cal}/events` : `${GRAPH}/me/events`;
  let r: { ok: boolean; status: number; json: any } | null = null;
  if (existing) {
    r = await deps.fetch(google ? `${GCAL}/calendars/${cal}/events/${encodeURIComponent(existing)}?conferenceDataVersion=1&sendUpdates=none` : `${GRAPH}/me/events/${encodeURIComponent(existing)}`,
      { method: 'PATCH', headers: bearer(token), body: JSON.stringify(body) });
    if (r.status === 404 || r.status === 410) r = null; // deleted in the calendar: make it again
  }
  if (!r) r = await deps.fetch(createUrl, { method: 'POST', headers: bearer(token), body: JSON.stringify(body) });
  if (r.status === 401) throw new SyncError(`reconnect: ${google ? 'Google' : 'Microsoft'} refused the access. Connect the calendar again.`, true);
  if (!r.ok || !r.json?.id) throw new SyncError(`${google ? 'Google' : 'Microsoft'} didn’t save the event: ${errText(r)}`);
  return { id: String(r.json.id), link: httpsOnly(google ? googleMeetLink(r.json) : teamsLink(r.json)) };
}

// Brings one booking's outside copies in line: video link first, then the calendar event; deletes them when cancelled
export async function syncBooking(j: BookingJob, deps: SyncDeps): Promise<SyncResult[]> {
  const results: SyncResult[] = [];
  if (j.status === 'cancelled') {
    for (const [provider, id] of Object.entries(j.external_event_ids || {})) {
      await deleteEvent(provider, id, j, deps);
      results.push({ provider: provider as SyncResult['provider'], event_id: null, video_url: null });
    }
    return results;
  }
  let video = j.video_url || null;
  const vp = j.location_type === 'video' ? j.video_provider || null : null;
  const zoomId = j.external_event_ids?.zoom;
  if (zoomId && video && deps.zoomToken) {
    if (await moveZoomMeeting(j, zoomId, await deps.zoomToken(), deps.fetch)) results.push({ provider: 'zoom', event_id: zoomId, video_url: null });
    else video = null;
  }
  if (vp === 'zoom' && !video) {
    if (!j.zoom_ready || !deps.zoomToken) throw new SyncError('Add the company’s Zoom app on Scheduler, Calendars to create Zoom links');
    const m = await zoomMeeting(j, await deps.zoomToken(), deps.fetch);
    video = m.url;
    results.push({ provider: 'zoom', event_id: m.id, video_url: m.url });
  }
  if (vp === 'custom_link' && !video && j.custom_link) {
    video = j.custom_link;
    results.push({ provider: 'custom_link', event_id: null, video_url: video });
  }
  if (j.connection) {
    const withConference = !video && ((vp === 'google_meet' && j.connection.provider === 'google') || (vp === 'teams' && j.connection.provider === 'microsoft'));
    const ev = await upsertEvent(j, video, withConference, deps);
    results.push({ provider: j.connection.provider, event_id: ev.id, video_url: withConference ? ev.link : null });
  } else if (!video && (vp === 'google_meet' || vp === 'teams')) {
    throw new SyncError(`${j.staff_name || 'The staff member'} needs to connect ${vp === 'google_meet' ? 'Google' : 'Outlook'} Calendar for ${vp === 'google_meet' ? 'Meet' : 'Teams'} links`);
  }
  return results;
}
