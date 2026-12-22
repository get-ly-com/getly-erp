import { test } from 'node:test';
import assert from 'node:assert/strict';
import {
  type BookingJob, type Fetcher, SyncError, authorizeUrl, exchangeCode, fetchBusy, freshTokens, googleEventBody, msEventBody, syncBooking, zoomAccessToken
} from '@/lib/calendarSync';

// A fetch that answers from recorded responses, in order, and remembers what was asked
function recorder(answers: { match: RegExp; method?: string; status?: number; json: any }[]) {
  const calls: { url: string; method: string; body: any; headers: Record<string, string> }[] = [];
  const f: Fetcher = async (url, init = {}) => {
    const method = init.method || 'GET';
    calls.push({ url, method, body: init.body ? (init.body.startsWith('{') ? JSON.parse(init.body) : init.body) : null, headers: init.headers || {} });
    const i = answers.findIndex((a) => a.match.test(url) && (!a.method || a.method === method));
    if (i < 0) throw new Error(`Unexpected call ${method} ${url}`);
    const [a] = answers.splice(i, 1);
    const status = a.status ?? 200;
    return { ok: status < 300, status, json: a.json };
  };
  return { f, calls };
}

const app = { client_id: 'cid', client_secret: 'secret' };
const NOW = Date.parse('2026-12-07T10:00:00Z');

test('authorize urls ask for offline access and calendar scopes', () => {
  const g = new URL(authorizeUrl('google', 'cid', 'https://app.test/cb', 'st'));
  assert.equal(g.hostname, 'accounts.google.com');
  assert.equal(g.searchParams.get('access_type'), 'offline');
  assert.match(g.searchParams.get('scope') || '', /calendar\.events/);
  assert.equal(g.searchParams.get('state'), 'st');
  const m = new URL(authorizeUrl('microsoft', 'cid', 'https://app.test/cb', 'st'));
  assert.equal(m.hostname, 'login.microsoftonline.com');
  assert.match(m.searchParams.get('scope') || '', /offline_access/);
  assert.match(m.searchParams.get('scope') || '', /Calendars\.ReadWrite/);
});

test('code exchange returns tokens and the account email (Google)', async () => {
  const { f, calls } = recorder([
    { match: /oauth2\.googleapis\.com\/token/, json: { access_token: 'at1', refresh_token: 'rt1', expires_in: 3599, token_type: 'Bearer' } },
    { match: /userinfo/, json: { sub: '1', email: 'sam@example.com', email_verified: true } }
  ]);
  const out = await exchangeCode('google', app, 'code1', 'https://app.test/cb', f, NOW);
  assert.deepEqual(out.tokens, { access_token: 'at1', refresh_token: 'rt1', expires_at: NOW + 3599000 });
  assert.equal(out.email, 'sam@example.com');
  assert.match(calls[0].body, /grant_type=authorization_code/);
  assert.equal(calls[1].headers.Authorization, 'Bearer at1');
});

test('code exchange reads the Microsoft account name', async () => {
  const { f } = recorder([
    { match: /login\.microsoftonline\.com/, json: { access_token: 'mat', refresh_token: 'mrt', expires_in: 4000 } },
    { match: /graph\.microsoft\.com\/v1\.0\/me/, json: { mail: null, userPrincipalName: 'sam@contoso.onmicrosoft.com' } }
  ]);
  const out = await exchangeCode('microsoft', app, 'c', 'https://app.test/cb', f, NOW);
  assert.equal(out.email, 'sam@contoso.onmicrosoft.com');
});

test('tokens are refreshed only when nearly expired, keeping the refresh token Google does not resend', async () => {
  const live = { access_token: 'a', refresh_token: 'r', expires_at: NOW + 3600000 };
  const { f, calls } = recorder([{ match: /oauth2\.googleapis\.com\/token/, json: { access_token: 'b', expires_in: 3600 } }]);
  assert.deepEqual(await freshTokens('google', app, live, f, NOW), { tokens: live, changed: false });
  const out = await freshTokens('google', app, { ...live, expires_at: NOW + 1000 }, f, NOW);
  assert.equal(out.changed, true);
  assert.equal(out.tokens.access_token, 'b');
  assert.equal(out.tokens.refresh_token, 'r');
  assert.match(calls[0].body, /grant_type=refresh_token/);
});

test('a revoked refresh token asks to reconnect', async () => {
  const { f } = recorder([{ match: /token/, status: 400, json: { error: 'invalid_grant', error_description: 'Token has been expired or revoked.' } }]);
  await assert.rejects(freshTokens('google', app, { access_token: 'a', refresh_token: 'r', expires_at: 0 }, f, NOW),
    (e: any) => e instanceof SyncError && e.reconnect && /^reconnect:/.test(e.message));
});

test('Google freeBusy busy times', async () => {
  const { f, calls } = recorder([{ match: /freeBusy/, method: 'POST', json: {
    kind: 'calendar#freeBusy', calendars: { primary: { busy: [{ start: '2026-12-08T09:00:00Z', end: '2026-12-08T10:00:00Z' }, { start: '2026-12-09T13:30:00+01:00', end: '2026-12-09T14:00:00+01:00' }] } }
  } }]);
  const busy = await fetchBusy('google', 'tok', 'primary', new Date(NOW), new Date(NOW + 86400000 * 60), f);
  assert.deepEqual(busy, [{ start: '2026-12-08T09:00:00.000Z', end: '2026-12-08T10:00:00.000Z' }, { start: '2026-12-09T12:30:00.000Z', end: '2026-12-09T13:00:00.000Z' }]);
  assert.deepEqual(calls[0].body.items, [{ id: 'primary' }]);
});

test('Microsoft calendarView skips free and cancelled events and follows the next page', async () => {
  const { f, calls } = recorder([
    { match: /calendarView\?/, json: { value: [
      { start: { dateTime: '2026-12-08T09:00:00.0000000', timeZone: 'UTC' }, end: { dateTime: '2026-12-08T09:30:00.0000000', timeZone: 'UTC' }, showAs: 'busy', isCancelled: false },
      { start: { dateTime: '2026-12-08T11:00:00.0000000', timeZone: 'UTC' }, end: { dateTime: '2026-12-08T12:00:00.0000000', timeZone: 'UTC' }, showAs: 'free', isCancelled: false }
    ], '@odata.nextLink': 'https://graph.microsoft.com/v1.0/me/calendarView/next-page' } },
    { match: /next-page/, json: { value: [
      { start: { dateTime: '2026-12-10T15:00:00.0000000', timeZone: 'UTC' }, end: { dateTime: '2026-12-10T16:00:00.0000000', timeZone: 'UTC' }, showAs: 'tentative', isCancelled: false },
      { start: { dateTime: '2026-12-11T15:00:00.0000000', timeZone: 'UTC' }, end: { dateTime: '2026-12-11T16:00:00.0000000', timeZone: 'UTC' }, showAs: 'busy', isCancelled: true }
    ] } }
  ]);
  const busy = await fetchBusy('microsoft', 'tok', 'primary', new Date(NOW), new Date(NOW + 86400000), f);
  assert.deepEqual(busy, [{ start: '2026-12-08T09:00:00.000Z', end: '2026-12-08T09:30:00.000Z' }, { start: '2026-12-10T15:00:00.000Z', end: '2026-12-10T16:00:00.000Z' }]);
  assert.equal(calls[0].headers.Prefer, 'outlook.timezone="UTC"');
});

const job = (extra: Partial<BookingJob> = {}): BookingJob => ({
  id: 'b1', status: 'booked', starts_at: '2026-12-08T09:00:00Z', ends_at: '2026-12-08T09:45:00Z', service: 'Consultation', customer_name: 'Ana',
  customer_email: 'ana@example.com', location_type: 'video', video_provider: 'google_meet', external_event_ids: {}, staff_name: 'Sam', org: 'Acme',
  connection: { id: 'c1', provider: 'google', calendar_id: 'primary' }, ...extra
});
const deps = (f: Fetcher, zoom?: string) => ({ fetch: f, accessToken: async () => 'tok', zoomToken: zoom ? async () => zoom : undefined });

test('event bodies carry the booking, Meet request and Teams flag', () => {
  const g = googleEventBody(job(), null, true);
  assert.equal(g.summary, 'Consultation: Ana');
  assert.equal(g.conferenceData.createRequest.conferenceSolutionKey.type, 'hangoutsMeet');
  assert.equal(g.conferenceData.createRequest.requestId, 'bk-b1');
  const m = msEventBody(job(), null, true);
  assert.equal(m.isOnlineMeeting, true);
  assert.equal(m.onlineMeetingProvider, 'teamsForBusiness');
  assert.deepEqual(m.start, { dateTime: '2026-12-08T09:00:00.000', timeZone: 'UTC' });
});

test('a confirmed Meet booking creates the Google event and returns the Meet link', async () => {
  const { f, calls } = recorder([{ match: /calendars\/primary\/events\?conferenceDataVersion=1/, method: 'POST', json: {
    id: 'evt123', status: 'confirmed', hangoutLink: 'https://meet.google.com/abc-defg-hij',
    conferenceData: { entryPoints: [{ entryPointType: 'video', uri: 'https://meet.google.com/abc-defg-hij' }], createRequest: { status: { statusCode: 'success' } } }
  } }]);
  const out = await syncBooking(job(), deps(f));
  assert.deepEqual(out, [{ provider: 'google', event_id: 'evt123', video_url: 'https://meet.google.com/abc-defg-hij' }]);
  assert.ok(calls[0].body.conferenceData);
});

test('a Teams booking on Outlook returns the Teams join link', async () => {
  const { f } = recorder([{ match: /graph\.microsoft\.com\/v1\.0\/me\/events$/, method: 'POST', json: {
    id: 'AAMkAD=', isOnlineMeeting: true, onlineMeeting: { joinUrl: 'https://teams.microsoft.com/l/meetup-join/19%3ameeting_x' }
  } }]);
  const out = await syncBooking(job({ video_provider: 'teams', connection: { id: 'c2', provider: 'microsoft', calendar_id: 'primary' } }), deps(f));
  assert.deepEqual(out, [{ provider: 'microsoft', event_id: 'AAMkAD=', video_url: 'https://teams.microsoft.com/l/meetup-join/19%3ameeting_x' }]);
});

test('Zoom: token, meeting, then the calendar event carries the Zoom link without a Meet request', async () => {
  const z = recorder([{ match: /zoom\.us\/oauth\/token\?grant_type=account_credentials&account_id=acc1/, method: 'POST', json: { access_token: 'ztok', token_type: 'bearer', expires_in: 3599 } }]);
  assert.equal(await zoomAccessToken({ ...app, account_id: 'acc1' }, z.f), 'ztok');
  assert.equal(z.calls[0].headers.Authorization, `Basic ${Buffer.from('cid:secret').toString('base64')}`);

  const { f, calls } = recorder([
    { match: /api\.zoom\.us\/v2\/users\/me\/meetings/, method: 'POST', json: { id: 85746065432, join_url: 'https://us05web.zoom.us/j/85746065432?pwd=x', start_url: 'https://us05web.zoom.us/s/1' } },
    { match: /calendars\/primary\/events/, method: 'POST', json: { id: 'evt9' } }
  ]);
  const out = await syncBooking(job({ video_provider: 'zoom', zoom_ready: true }), deps(f, 'ztok'));
  assert.deepEqual(out, [
    { provider: 'zoom', event_id: '85746065432', video_url: 'https://us05web.zoom.us/j/85746065432?pwd=x' },
    { provider: 'google', event_id: 'evt9', video_url: null }
  ]);
  assert.equal(calls[0].body.duration, 45);
  assert.equal(calls[1].body.conferenceData, undefined);
  assert.equal(calls[1].body.location, 'https://us05web.zoom.us/j/85746065432?pwd=x');
});

test('a moved booking patches the existing event; a deleted one is made again', async () => {
  const { f, calls } = recorder([
    { match: /events\/old1/, method: 'PATCH', status: 404, json: { error: { code: 404, message: 'Not Found' } } },
    { match: /events\?conferenceDataVersion=1/, method: 'POST', json: { id: 'new1' } }
  ]);
  const out = await syncBooking(job({ video_url: 'https://meet.google.com/x', external_event_ids: { google: 'old1' } }), deps(f));
  assert.deepEqual(out, [{ provider: 'google', event_id: 'new1', video_url: null }]);
  assert.deepEqual(calls.map((c) => c.method), ['PATCH', 'POST']);
});

test('a cancelled booking deletes its events and Zoom meeting', async () => {
  const { f, calls } = recorder([
    { match: /events\/evt1\?sendUpdates=none/, method: 'DELETE', status: 204, json: null },
    { match: /api\.zoom\.us\/v2\/meetings\/999/, method: 'DELETE', status: 204, json: null }
  ]);
  const out = await syncBooking(job({ status: 'cancelled', external_event_ids: { google: 'evt1', zoom: '999' } }), deps(f, 'ztok'));
  assert.deepEqual(out, [{ provider: 'google', event_id: null, video_url: null }, { provider: 'zoom', event_id: null, video_url: null }]);
  assert.equal(calls.length, 2);
});

test('own meeting link needs no outside call; Meet without a calendar explains what is missing', async () => {
  const { f } = recorder([]);
  assert.deepEqual(await syncBooking(job({ video_provider: 'custom_link', custom_link: 'https://whereby.com/acme', connection: null }), deps(f)),
    [{ provider: 'custom_link', event_id: null, video_url: 'https://whereby.com/acme' }]);
  await assert.rejects(syncBooking(job({ connection: null }), deps(f)), /connect Google Calendar/);
});

test('an expired calendar token surfaces as reconnect', async () => {
  const { f } = recorder([{ match: /events/, method: 'POST', status: 401, json: { error: { message: 'Invalid Credentials' } } }]);
  await assert.rejects(syncBooking(job(), deps(f)), (e: any) => e instanceof SyncError && e.reconnect);
});

test('a moved Zoom booking moves its meeting, also without a calendar', async () => {
  const { f, calls } = recorder([{ match: /zoom\.us\/v2\/meetings\/999$/, method: 'PATCH', status: 204, json: null }]);
  const out = await syncBooking(job({ video_provider: 'zoom', zoom_ready: true, video_url: 'https://zoom.us/j/999', connection: null, external_event_ids: { zoom: '999' } }), deps(f, 'ztok'));
  assert.deepEqual(out, [{ provider: 'zoom', event_id: '999', video_url: null }]);
  assert.equal(calls[0].body.start_time, '2026-12-08T09:00:00Z');
});

test('a Zoom meeting deleted in Zoom is made again', async () => {
  const { f } = recorder([
    { match: /meetings\/999$/, method: 'PATCH', status: 404, json: { message: 'Meeting does not exist' } },
    { match: /users\/me\/meetings$/, method: 'POST', status: 201, json: { id: 1000, join_url: 'https://zoom.us/j/1000' } }
  ]);
  const out = await syncBooking(job({ video_provider: 'zoom', zoom_ready: true, video_url: 'https://zoom.us/j/999', connection: null, external_event_ids: { zoom: '999' } }), deps(f, 'ztok'));
  assert.deepEqual(out, [{ provider: 'zoom', event_id: '1000', video_url: 'https://zoom.us/j/1000' }]);
});
