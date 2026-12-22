// Server only: the network adapters for connected social accounts (Facebook Pages, Instagram
// Business, LinkedIn Pages, X, TikTok, YouTube channels, Pinterest boards). Plain functions over fetch, with no imports from the app, so the
// tests can run them against recorded sample responses (tests/social-networks.test.mjs).
//
// HOW SURE WE ARE: none of this has been run against a real account yet. The endpoints, fields
// and scopes follow each network's public API reference as of late 2026; `VERIFIED` below says so
// per network and the settings page shows the same note. Change it only after a real test.

export type Network = 'meta' | 'linkedin' | 'x' | 'tiktok' | 'google' | 'pinterest';
export type Platform = 'facebook' | 'instagram' | 'linkedin' | 'x' | 'tiktok' | 'youtube' | 'pinterest';
export const NETWORK_IDS: Network[] = ['meta', 'linkedin', 'x', 'tiktok', 'google', 'pinterest'];
export const isNetwork = (value: unknown): value is Network => NETWORK_IDS.includes(value as Network);

export const VERIFIED: Record<Network, { live: boolean; note: string }> = {
  meta: { live: false, note: 'Built from the Meta Graph API reference (v26.0). Not yet tried with a real Page.' },
  linkedin: { live: false, note: 'Built from the LinkedIn Community Management API reference. Not yet tried with a real Page; the LinkedIn-Version header may need a newer month.' },
  x: { live: false, note: 'Built from the X API v2 reference. Posting works on every paid tier; reading mentions and replies needs the Basic tier or higher.' },
  tiktok: { live: false, note: 'Built from the TikTok Content Posting API reference and sandbox-tested against sample responses only. Until TikTok audits the app, posts can only be private (only you can see them). Videos are pulled from a link on a domain you have verified with TikTok. TikTok does not let apps read or answer comments.' },
  google: { live: false, note: 'Built from the YouTube Data API v3 reference and sandbox-tested against sample responses only. Videos are copied from a link (up to 50 MB) and uploaded; until Google audits the app, uploads stay private. Each upload uses about 1,600 of the 10,000 daily quota units.' },
  pinterest: { live: false, note: 'Built from the Pinterest API v5 reference and sandbox-tested against sample responses only. Each board connects as its own account and every pin needs an image. Pinterest does not let apps read or answer comments.' }
};

export const GRAPH = 'https://graph.facebook.com/v26.0';
export const FB_DIALOG = 'https://www.facebook.com/v26.0/dialog/oauth';
export const LI_AUTH = 'https://www.linkedin.com/oauth/v2';
export const LI_API = 'https://api.linkedin.com/rest';
export const LI_VERSION = '202510'; // unverified: LinkedIn retires versions about a year after release
export const X_AUTHORIZE = 'https://x.com/i/oauth2/authorize';
export const X_API = 'https://api.x.com/2';
export const TT_AUTHORIZE = 'https://www.tiktok.com/v2/auth/authorize/';
export const TT_API = 'https://open.tiktokapis.com/v2';
export const G_AUTHORIZE = 'https://accounts.google.com/o/oauth2/v2/auth';
export const G_TOKEN = 'https://oauth2.googleapis.com/token';
export const YT_API = 'https://www.googleapis.com/youtube/v3';
export const YT_UPLOAD = 'https://www.googleapis.com/upload/youtube/v3/videos';
export const YT_MAX_BYTES = 50 * 1024 * 1024; // a serverless function has to hold the whole video in memory
export const PIN_AUTHORIZE = 'https://www.pinterest.com/oauth/';
export const PIN_API = 'https://api.pinterest.com/v5';

export const SCOPES: Record<Network, string[]> = {
  meta: ['pages_show_list', 'pages_manage_posts', 'pages_read_engagement', 'pages_manage_engagement',
    'instagram_basic', 'instagram_content_publish', 'instagram_manage_comments'],
  // rw_organization_admin is what LinkedIn asks for to list the Pages you administer (organizationAcls)
  linkedin: ['w_organization_social', 'r_organization_social', 'rw_organization_admin'],
  x: ['tweet.read', 'tweet.write', 'users.read', 'offline.access'],
  tiktok: ['user.info.basic', 'video.publish'],
  google: ['https://www.googleapis.com/auth/youtube.readonly', 'https://www.googleapis.com/auth/youtube.upload', 'https://www.googleapis.com/auth/youtube.force-ssl'],
  pinterest: ['user_accounts:read', 'boards:read', 'pins:read', 'pins:write']
};

export const REDIRECT_PATH = '/dashboard/social/connected';

export type Tokens = { access_token: string; refresh_token?: string; expires_in?: number; [k: string]: unknown };
export type App = { client_id: string; client_secret: string; verifier?: string | null };
export type FoundAccount = { platform: Platform; external_id: string; handle: string; profile_url?: string | null; tokens: Tokens; expires_at?: string | null };
export type Conn = {
  network: Network; platform: Platform; external_id: string; tokens: Tokens | null; expires_at?: string | null;
  client_id?: string | null; client_secret?: string | null;
};
// TikTok and YouTube take the video from video_url, or else from the post's link (a public video file)
export type Draft = { body: string; link_url?: string | null; image_url?: string | null; title?: string | null; video_url?: string | null };
export type Published = { external_id: string; url: string | null };
export type Comment = { external_id: string; parent_external_id: string | null; kind: 'comment' | 'mention'; author: string; body: string; url: string | null; received_at: string | null };

// A network error in words people can act on. reconnect: sign in again. retry: try later.
export class NetError extends Error {
  reconnect: boolean;
  retry: boolean;
  constructor(message: string, { reconnect = false, retry = false } = {}) {
    super(message);
    this.reconnect = reconnect;
    this.retry = retry;
  }
}

export type Fetch = typeof fetch;
const expiresAt = (seconds?: number) => (seconds ? new Date(Date.now() + Number(seconds) * 1000).toISOString() : null);

// The connection itself failed, so nothing can have been posted
const neverSent = (err: any) => ['ENOTFOUND', 'EAI_AGAIN', 'ECONNREFUSED', 'UND_ERR_CONNECT_TIMEOUT'].includes(String(err?.cause?.code || err?.code || ''));

async function readJson(res: Response) {
  const text = await res.text();
  try { return text ? JSON.parse(text) : {}; } catch { return { raw: text.slice(0, 300) }; }
}

const unsure = () => new NetError('The network didn’t answer properly, so this may or may not have gone out. Check there before trying again.');

// once: this call puts something out in public. If the answer is lost, cut short or a server error, it may
// still have gone out, so it is never sent again by itself.
export async function request(f: Fetch, url: string, init: RequestInit & { form?: Record<string, string>; json?: unknown; once?: boolean } = {}) {
  const headers: Record<string, string> = { Accept: 'application/json', ...(init.headers as Record<string, string> || {}) };
  let body = init.body;
  if (init.form) { headers['Content-Type'] = 'application/x-www-form-urlencoded'; body = new URLSearchParams(init.form).toString(); }
  if (init.json !== undefined) { headers['Content-Type'] = 'application/json'; body = JSON.stringify(init.json); }
  let res: Response;
  try {
    res = await f(url, { method: init.method || (body ? 'POST' : 'GET'), headers, body, signal: AbortSignal.timeout(20000) });
  } catch (err) {
    if (init.once && !neverSent(err)) throw unsure();
    throw new NetError('We couldn’t reach the network. We’ll try again.', { retry: true });
  }
  if (init.once && res.status >= 500) throw unsure();
  try {
    return { res, data: await readJson(res) };
  } catch {
    if (init.once) throw unsure();
    throw new NetError('We couldn’t reach the network. We’ll try again.', { retry: true });
  }
}

// ------------------------------------------------------------------------------------- Meta
function metaError(status: number, data: any): NetError {
  const e = data?.error || {};
  const code = Number(e.code);
  const msg = String(e.error_user_msg || e.message || 'Meta said no').slice(0, 300);
  if (code === 190 || code === 102 || e.type === 'OAuthException' && status === 401) return new NetError(`Facebook needs you to sign in again: ${msg}`, { reconnect: true });
  if (code === 10 || code === 200 || (code >= 200 && code < 300)) return new NetError(`Facebook didn’t allow this. Check the page permissions: ${msg}`, { reconnect: true });
  if ([4, 17, 32, 613, 80001].includes(code) || status >= 500) return new NetError('Facebook is busy right now. We’ll try again.', { retry: true });
  return new NetError(msg);
}

async function graph(f: Fetch, path: string, token: string, params: Record<string, string> = {}, method: 'GET' | 'POST' = 'GET', once = false) {
  const url = new URL(path.startsWith('http') ? path : `${GRAPH}/${path}`);
  if (method === 'GET') {
    Object.entries({ ...params, access_token: token }).forEach(([k, v]) => url.searchParams.set(k, v));
    const { res, data } = await request(f, url.toString());
    if (!res.ok || data?.error) throw metaError(res.status, data);
    return data;
  }
  const { res, data } = await request(f, url.toString(), { method: 'POST', form: { ...params, access_token: token }, once });
  if (!res.ok || data?.error) throw metaError(res.status, data);
  return data;
}

// --------------------------------------------------------------------------------- LinkedIn
const liHeaders = (token: string) => ({ Authorization: `Bearer ${token}`, 'LinkedIn-Version': LI_VERSION, 'X-Restli-Protocol-Version': '2.0.0' });

function liError(status: number, data: any): NetError {
  const msg = String(data?.message || data?.error_description || 'LinkedIn said no').slice(0, 300);
  if (status === 401) return new NetError(`LinkedIn needs you to sign in again: ${msg}`, { reconnect: true });
  if (status === 403) return new NetError(`LinkedIn didn’t allow this. Check you’re a Page admin and the app has the Community Management API: ${msg}`, { reconnect: true });
  if (status === 429 || status >= 500) return new NetError('LinkedIn is busy right now. We’ll try again.', { retry: true });
  if (status === 426 || /version/i.test(msg)) return new NetError(`LinkedIn no longer accepts API version ${LI_VERSION}. ErpJoy needs an update.`);
  return new NetError(msg);
}

// LinkedIn's "little text" format treats these characters as markup
export const liEscape = (text: string) => text.replace(/[\\|{}@\[\]()<>#*_~]/g, (c) => `\\${c}`);

// -------------------------------------------------------------------------------------- X
function xError(status: number, data: any): NetError {
  const msg = String(data?.detail || data?.title || data?.errors?.[0]?.message || data?.error_description || 'X said no').slice(0, 300);
  if (status === 401) return new NetError(`X needs you to sign in again: ${msg}`, { reconnect: true });
  if (status === 403 && /client-not-enrolled|tier|access level|product/i.test(JSON.stringify(data))) {
    return new NetError('Your X developer plan doesn’t include this. Reading mentions needs the Basic tier or higher.');
  }
  if (status === 403) return new NetError(`X didn’t allow this: ${msg}`);
  if (status === 429 || status >= 500) return new NetError('X is busy or the monthly limit is reached. We’ll try again.', { retry: true });
  return new NetError(msg);
}

const basic = (app: { client_id?: string | null; client_secret?: string | null }) =>
  'Basic ' + Buffer.from(`${app.client_id || ''}:${app.client_secret || ''}`).toString('base64');

// --------------------------------------------------------------------------------- TikTok
// TikTok answers { data, error: { code, message, log_id } }; code 'ok' means it worked
function ttError(status: number, data: any): NetError {
  const code = String(data?.error?.code || data?.error || '');
  const msg = String(data?.error?.message || data?.error_description || 'TikTok said no').slice(0, 300);
  if (status === 401 || /access_token_invalid|token_expired|invalid_grant|scope_not_authorized/.test(code)) return new NetError(`TikTok needs you to sign in again: ${msg}`, { reconnect: true });
  if (/unaudited_client/.test(code)) return new NetError('TikTok only allows private posts until it has reviewed your app. Make the TikTok account private or get the app audited.');
  if (/url_ownership_unverified/.test(code)) return new NetError('TikTok can only fetch videos from a website you have verified in the TikTok developer portal.');
  if (status === 429 || status >= 500 || /rate_limit|spam_risk/.test(code)) return new NetError('TikTok is busy or the daily posting limit is reached. We’ll try again.', { retry: true });
  return new NetError(msg);
}
const ttOk = (res: Response, data: any) => res.ok && (!data?.error || data.error.code === 'ok');

// -------------------------------------------------------------------------------- YouTube
function gError(status: number, data: any): NetError {
  const e = data?.error;
  const reason = String(e?.errors?.[0]?.reason || (typeof e === 'string' ? e : '') || '');
  const msg = String(e?.message || data?.error_description || 'YouTube said no').slice(0, 300);
  if (status === 401 || reason === 'invalid_grant' || reason === 'authError') return new NetError(`YouTube needs you to sign in again: ${msg}`, { reconnect: true });
  if (/quotaExceeded|rateLimitExceeded|userRateLimitExceeded/.test(reason) || status === 429 || status >= 500) return new NetError('YouTube’s daily limit is reached or it is busy. We’ll try again.', { retry: true });
  if (/youtubeSignupRequired/.test(reason)) return new NetError('This Google account has no YouTube channel yet. Create one, then connect again.');
  if (status === 403) return new NetError(`YouTube didn’t allow this: ${msg}`);
  return new NetError(msg);
}
const bearer = (token: string) => ({ Authorization: `Bearer ${token}` });

// ------------------------------------------------------------------------------ Pinterest
function pinError(status: number, data: any): NetError {
  const msg = String(data?.message || data?.error_description || 'Pinterest said no').slice(0, 300);
  if (status === 401) return new NetError(`Pinterest needs you to sign in again: ${msg}`, { reconnect: true });
  if (status === 403) return new NetError(`Pinterest didn’t allow this. Check the app has the pins:write permission: ${msg}`);
  if (status === 429 || status >= 500) return new NetError('Pinterest is busy right now. We’ll try again.', { retry: true });
  return new NetError(msg);
}

// ================================================================================ sign-in
export function authorizeUrl(network: Network, app: { client_id: string; code_challenge?: string | null }, state: string, redirectUri: string) {
  if (network === 'meta') {
    const u = new URL(FB_DIALOG);
    u.search = new URLSearchParams({ client_id: app.client_id, redirect_uri: redirectUri, state, response_type: 'code', scope: SCOPES.meta.join(',') }).toString();
    return u.toString();
  }
  if (network === 'linkedin') {
    const u = new URL(`${LI_AUTH}/authorization`);
    u.search = new URLSearchParams({ response_type: 'code', client_id: app.client_id, redirect_uri: redirectUri, state, scope: SCOPES.linkedin.join(' ') }).toString();
    return u.toString();
  }
  if (network === 'tiktok') {
    const u = new URL(TT_AUTHORIZE);
    u.search = new URLSearchParams({ client_key: app.client_id, response_type: 'code', scope: SCOPES.tiktok.join(','), redirect_uri: redirectUri, state }).toString();
    return u.toString();
  }
  if (network === 'google') {
    const u = new URL(G_AUTHORIZE);
    // offline + consent so Google sends a refresh token every time
    u.search = new URLSearchParams({ client_id: app.client_id, redirect_uri: redirectUri, response_type: 'code', scope: SCOPES.google.join(' '),
      access_type: 'offline', prompt: 'consent', include_granted_scopes: 'true', state }).toString();
    return u.toString();
  }
  if (network === 'pinterest') {
    const u = new URL(PIN_AUTHORIZE);
    u.search = new URLSearchParams({ client_id: app.client_id, redirect_uri: redirectUri, response_type: 'code', scope: SCOPES.pinterest.join(','), state }).toString();
    return u.toString();
  }
  const u = new URL(X_AUTHORIZE);
  u.search = new URLSearchParams({
    response_type: 'code', client_id: app.client_id, redirect_uri: redirectUri, state, scope: SCOPES.x.join(' '),
    code_challenge: String(app.code_challenge || ''), code_challenge_method: 'S256'
  }).toString();
  return u.toString();
}

// Swaps the code for tokens and lists the pages/profiles that can be connected
export async function finishSignIn(network: Network, app: App, code: string, redirectUri: string, f: Fetch = fetch): Promise<FoundAccount[]> {
  if (network === 'meta') {
    const short = await graph(f, 'oauth/access_token', '', { client_id: app.client_id, client_secret: app.client_secret, redirect_uri: redirectUri, code });
    // A long-lived user token makes page tokens that don't expire
    const long = await graph(f, 'oauth/access_token', '', { grant_type: 'fb_exchange_token', client_id: app.client_id, client_secret: app.client_secret, fb_exchange_token: short.access_token });
    const pages = await graph(f, 'me/accounts', long.access_token, { fields: 'id,name,link,access_token,instagram_business_account{id,username}', limit: '100' });
    const out: FoundAccount[] = [];
    for (const p of pages.data || []) {
      if (!p.id || !p.access_token) continue;
      out.push({ platform: 'facebook', external_id: String(p.id), handle: String(p.name || p.id), profile_url: p.link || `https://www.facebook.com/${p.id}`, tokens: { access_token: p.access_token, kind: 'page' } });
      const ig = p.instagram_business_account;
      if (ig?.id) {
        out.push({ platform: 'instagram', external_id: String(ig.id), handle: ig.username ? `@${ig.username}` : String(ig.id),
          profile_url: ig.username ? `https://www.instagram.com/${ig.username}` : null, tokens: { access_token: p.access_token, kind: 'page', page_id: String(p.id) } });
      }
    }
    return out;
  }

  if (network === 'linkedin') {
    const { res, data } = await request(f, `${LI_AUTH}/accessToken`, { form: { grant_type: 'authorization_code', code, redirect_uri: redirectUri, client_id: app.client_id, client_secret: app.client_secret } });
    if (!res.ok || !data.access_token) throw liError(res.status, data);
    const tokens: Tokens = { access_token: data.access_token, refresh_token: data.refresh_token, refresh_token_expires_in: data.refresh_token_expires_in };
    const acl = await request(f, `${LI_API}/organizationAcls?q=roleAssignee&role=ADMINISTRATOR&state=APPROVED`, { headers: liHeaders(data.access_token) });
    if (!acl.res.ok) throw liError(acl.res.status, acl.data);
    const out: FoundAccount[] = [];
    for (const el of acl.data.elements || []) {
      const urn = String(el.organization || el.organizationTarget || '');
      const id = urn.split(':').pop();
      if (!id) continue;
      const org = await request(f, `${LI_API}/organizations/${encodeURIComponent(id)}`, { headers: liHeaders(data.access_token) });
      const name = org.res.ok ? (org.data.localizedName || org.data.vanityName || urn) : urn;
      out.push({ platform: 'linkedin', external_id: urn, handle: String(name),
        profile_url: org.res.ok && org.data.vanityName ? `https://www.linkedin.com/company/${org.data.vanityName}` : null,
        tokens, expires_at: expiresAt(data.expires_in) });
    }
    return out;
  }

  if (network === 'tiktok') return finishTikTok(app, code, redirectUri, f);
  if (network === 'google') return finishGoogle(app, code, redirectUri, f);
  if (network === 'pinterest') return finishPinterest(app, code, redirectUri, f);

  const { res, data } = await request(f, `${X_API}/oauth2/token`, {
    headers: { Authorization: basic(app) },
    form: { grant_type: 'authorization_code', code, redirect_uri: redirectUri, code_verifier: String(app.verifier || ''), client_id: app.client_id }
  });
  if (!res.ok || !data.access_token) throw xError(res.status, data);
  const me = await request(f, `${X_API}/users/me`, { headers: { Authorization: `Bearer ${data.access_token}` } });
  if (!me.res.ok || !me.data?.data?.id) throw xError(me.res.status, me.data);
  const u = me.data.data;
  return [{ platform: 'x', external_id: String(u.id), handle: `@${u.username}`, profile_url: `https://x.com/${u.username}`,
    tokens: { access_token: data.access_token, refresh_token: data.refresh_token, username: u.username }, expires_at: expiresAt(data.expires_in) }];
}

async function finishTikTok(app: App, code: string, redirectUri: string, f: Fetch): Promise<FoundAccount[]> {
  const { res, data } = await request(f, `${TT_API}/oauth/token/`, { form: { client_key: app.client_id, client_secret: app.client_secret, code, grant_type: 'authorization_code', redirect_uri: redirectUri } });
  if (!res.ok || !data.access_token) throw ttError(res.status, data);
  const me = await request(f, `${TT_API}/user/info/?fields=open_id,display_name,username,profile_deep_link`, { headers: bearer(data.access_token) });
  if (!ttOk(me.res, me.data) || !me.data?.data?.user) throw ttError(me.res.status, me.data);
  const u = me.data.data.user;
  const id = String(u.open_id || data.open_id || '');
  if (!id) throw new NetError('TikTok didn’t return your account.');
  return [{ platform: 'tiktok', external_id: id, handle: u.username ? `@${u.username}` : String(u.display_name || id),
    profile_url: u.username ? `https://www.tiktok.com/@${u.username}` : (u.profile_deep_link || null),
    tokens: { access_token: data.access_token, refresh_token: data.refresh_token, open_id: id }, expires_at: expiresAt(data.expires_in) }];
}

async function finishGoogle(app: App, code: string, redirectUri: string, f: Fetch): Promise<FoundAccount[]> {
  const { res, data } = await request(f, G_TOKEN, { form: { code, client_id: app.client_id, client_secret: app.client_secret, redirect_uri: redirectUri, grant_type: 'authorization_code' } });
  if (!res.ok || !data.access_token) throw gError(res.status, data);
  const ch = await request(f, `${YT_API}/channels?part=snippet&mine=true&maxResults=50`, { headers: bearer(data.access_token) });
  if (!ch.res.ok) throw gError(ch.res.status, ch.data);
  const tokens: Tokens = { access_token: data.access_token, refresh_token: data.refresh_token };
  return (ch.data.items || []).filter((c: any) => c?.id).map((c: any) => ({
    platform: 'youtube' as const, external_id: String(c.id), handle: String(c.snippet?.title || c.snippet?.customUrl || c.id),
    profile_url: c.snippet?.customUrl ? `https://www.youtube.com/${c.snippet.customUrl}` : `https://www.youtube.com/channel/${c.id}`,
    tokens, expires_at: expiresAt(data.expires_in)
  }));
}

async function finishPinterest(app: App, code: string, redirectUri: string, f: Fetch): Promise<FoundAccount[]> {
  const { res, data } = await request(f, `${PIN_API}/oauth/token`, { headers: { Authorization: basic(app) }, form: { grant_type: 'authorization_code', code, redirect_uri: redirectUri } });
  if (!res.ok || !data.access_token) throw pinError(res.status, data);
  const me = await request(f, `${PIN_API}/user_account`, { headers: bearer(data.access_token) });
  if (!me.res.ok) throw pinError(me.res.status, me.data);
  const boards = await request(f, `${PIN_API}/boards?page_size=100`, { headers: bearer(data.access_token) });
  if (!boards.res.ok) throw pinError(boards.res.status, boards.data);
  const user = String(me.data.username || '');
  const tokens: Tokens = { access_token: data.access_token, refresh_token: data.refresh_token, username: user };
  // Each board is an account: a pin always goes to one board
  return (boards.data.items || []).filter((b: any) => b?.id).map((b: any) => ({
    platform: 'pinterest' as const, external_id: String(b.id), handle: `${user || 'Pinterest'} / ${String(b.name || b.id)}`.slice(0, 100),
    profile_url: user ? `https://www.pinterest.com/${user}/` : null, tokens, expires_at: expiresAt(data.expires_in)
  }));
}

// ============================================================================ token refresh
// Returns new tokens when they were refreshed, null when nothing was needed.
export async function refreshIfNeeded(c: Conn, f: Fetch = fetch): Promise<{ tokens: Tokens; expires_at: string | null } | null> {
  if (!c.tokens?.access_token) throw new NetError('This account has no sign-in. Connect it again.', { reconnect: true });
  const expiry = c.expires_at ? new Date(c.expires_at).getTime() : null;
  if (expiry === null || expiry - Date.now() > 5 * 60 * 1000) return null;
  if (c.network === 'meta') return null; // page tokens don't expire; a 190 error asks for reconnect
  if (!c.tokens.refresh_token) throw new NetError('The sign-in ran out. Connect the account again.', { reconnect: true });
  if (c.network === 'linkedin') {
    const { res, data } = await request(f, `${LI_AUTH}/accessToken`, { form: { grant_type: 'refresh_token', refresh_token: String(c.tokens.refresh_token), client_id: String(c.client_id || ''), client_secret: String(c.client_secret || '') } });
    if (!res.ok || !data.access_token) {
      if (res.status >= 500) throw new NetError('LinkedIn is busy right now. We’ll try again.', { retry: true });
      throw new NetError('The LinkedIn sign-in ran out. Connect the account again.', { reconnect: true });
    }
    return { tokens: { ...c.tokens, access_token: data.access_token, refresh_token: data.refresh_token || c.tokens.refresh_token }, expires_at: expiresAt(data.expires_in) };
  }
  if (c.network === 'tiktok' || c.network === 'google' || c.network === 'pinterest') return refreshOther(c, f);
  const { res, data } = await request(f, `${X_API}/oauth2/token`, {
    headers: { Authorization: basic(c) },
    form: { grant_type: 'refresh_token', refresh_token: String(c.tokens.refresh_token), client_id: String(c.client_id || '') }
  });
  if (!res.ok || !data.access_token) {
    if (res.status >= 500 || res.status === 429) throw new NetError('X is busy right now. We’ll try again.', { retry: true });
    throw new NetError('The X sign-in ran out. Connect the account again.', { reconnect: true });
  }
  return { tokens: { ...c.tokens, access_token: data.access_token, refresh_token: data.refresh_token || c.tokens.refresh_token }, expires_at: expiresAt(data.expires_in) };
}

const OTHER_NAME: Record<string, string> = { tiktok: 'TikTok', google: 'YouTube', pinterest: 'Pinterest' };

async function refreshOther(c: Conn, f: Fetch): Promise<{ tokens: Tokens; expires_at: string | null }> {
  const refresh = String(c.tokens?.refresh_token || '');
  const name = OTHER_NAME[c.network];
  const { res, data } = c.network === 'tiktok'
    ? await request(f, `${TT_API}/oauth/token/`, { form: { client_key: String(c.client_id || ''), client_secret: String(c.client_secret || ''), grant_type: 'refresh_token', refresh_token: refresh } })
    : c.network === 'google'
      ? await request(f, G_TOKEN, { form: { client_id: String(c.client_id || ''), client_secret: String(c.client_secret || ''), grant_type: 'refresh_token', refresh_token: refresh } })
      : await request(f, `${PIN_API}/oauth/token`, { headers: { Authorization: basic(c) }, form: { grant_type: 'refresh_token', refresh_token: refresh } });
  if (!res.ok || !data.access_token) {
    if (res.status >= 500 || res.status === 429) throw new NetError(`${name} is busy right now. We’ll try again.`, { retry: true });
    throw new NetError(`The ${name} sign-in ran out. Connect the account again.`, { reconnect: true });
  }
  // Google keeps the old refresh token; TikTok and Pinterest may send a new one
  return { tokens: { ...c.tokens!, access_token: data.access_token, refresh_token: data.refresh_token || refresh }, expires_at: expiresAt(data.expires_in) };
}

// ================================================================================ publish
const withLink = (body: string, link?: string | null) => (link && !body.includes(link) ? `${body}\n\n${link}`.trim() : body);

// `download` reads the video link a person typed in; the server passes one that only reaches public addresses
export async function publish(c: Conn, d: Draft, f: Fetch = fetch, download: Fetch = f): Promise<Published> {
  const token = String(c.tokens?.access_token || '');
  if (c.platform === 'facebook') {
    if (d.image_url) {
      const r = await graph(f, `${c.external_id}/photos`, token, { url: d.image_url, caption: withLink(d.body, d.link_url) }, 'POST', true);
      const id = String(r.post_id || r.id);
      return { external_id: id, url: `https://www.facebook.com/${id}` };
    }
    const params: Record<string, string> = { message: d.body };
    if (d.link_url) params.link = d.link_url;
    const r = await graph(f, `${c.external_id}/feed`, token, params, 'POST', true);
    return { external_id: String(r.id), url: `https://www.facebook.com/${r.id}` };
  }
  if (c.platform === 'instagram') {
    if (!d.image_url) throw new NetError('Instagram posts need a picture. Add one to the post and try again.');
    const container = await graph(f, `${c.external_id}/media`, token, { image_url: d.image_url, caption: d.body }, 'POST');
    const done = await graph(f, `${c.external_id}/media_publish`, token, { creation_id: String(container.id) }, 'POST', true);
    let url: string | null = null;
    try { url = (await graph(f, String(done.id), token, { fields: 'permalink' })).permalink || null; } catch { url = null; }
    return { external_id: String(done.id), url };
  }
  if (c.platform === 'tiktok') return publishTikTok(token, d, f);
  if (c.platform === 'youtube') return publishYouTube(token, d, f, download);
  if (c.platform === 'pinterest') return publishPin(c, token, d, f);
  if (c.platform === 'linkedin') {
    // Text and link posts. Pictures on LinkedIn need a separate upload step that isn't built yet.
    const json: any = {
      author: c.external_id, commentary: liEscape(d.body), visibility: 'PUBLIC',
      distribution: { feedDistribution: 'MAIN_FEED', targetEntities: [], thirdPartyDistributionChannels: [] },
      lifecycleState: 'PUBLISHED', isReshareDisabledByAuthor: false
    };
    if (d.link_url) json.content = { article: { source: d.link_url, title: (d.title || d.link_url).slice(0, 200) } };
    const { res, data } = await request(f, `${LI_API}/posts`, { method: 'POST', headers: liHeaders(token), json, once: true });
    if (!res.ok) throw liError(res.status, data);
    const urn = res.headers.get('x-restli-id') || data?.id;
    if (!urn) throw new NetError('LinkedIn took the post but didn’t say where it is. Check the Page before trying again.');
    return { external_id: String(urn), url: `https://www.linkedin.com/feed/update/${urn}` };
  }
  if (c.platform !== 'x') throw new NetError('ErpJoy can’t post to that network yet.');
  // X: text only for now (pictures need the media upload endpoint)
  const { res, data } = await request(f, `${X_API}/tweets`, { method: 'POST', headers: { Authorization: `Bearer ${token}` }, json: { text: withLink(d.body, d.link_url) }, once: true });
  if (!res.ok || !data?.data?.id) throw xError(res.status, data);
  const user = c.tokens?.username ? String(c.tokens.username) : 'i/web';
  return { external_id: String(data.data.id), url: `https://x.com/${user}/status/${data.data.id}` };
}

const videoOf = (d: Draft) => d.video_url || d.link_url || null;

// The server downloads YouTube videos itself, so it only follows public https addresses by name:
// no IP addresses, no localhost, no internal names
export function isPublicHttps(value: string): boolean {
  let u: URL;
  try { u = new URL(value); } catch { return false; }
  const host = u.hostname.toLowerCase();
  if (u.protocol !== 'https:' || u.username || u.password || (u.port && u.port !== '443')) return false;
  if (!host.includes('.') || host.endsWith('.local') || host.endsWith('.internal') || host === 'localhost' || host.endsWith('.localhost')) return false;
  if (/^[\d.]+$/.test(host) || host.includes(':') || host.startsWith('[')) return false;
  return true;
}

// TikTok: the video is pulled from a public link (the domain must be verified with TikTok), or the image
// becomes a photo post. TikTok answers with a publish id; the post itself appears a few minutes later.
async function publishTikTok(token: string, d: Draft, f: Fetch): Promise<Published> {
  const video = videoOf(d);
  const caption = withLink(d.body, video ? null : d.link_url).slice(0, 2200);
  // Apps TikTok hasn't audited may only post privately
  const post_info = { title: caption, privacy_level: 'SELF_ONLY', disable_comment: false };
  const { res, data } = video
    ? await request(f, `${TT_API}/post/publish/video/init/`, { method: 'POST', once: true, headers: bearer(token), json: { post_info, source_info: { source: 'PULL_FROM_URL', video_url: video } } })
    : d.image_url
      ? await request(f, `${TT_API}/post/publish/content/init/`, { method: 'POST', once: true, headers: bearer(token), json: {
          post_info: { title: (d.title || caption).slice(0, 90), description: caption, privacy_level: 'SELF_ONLY', disable_comment: false },
          source_info: { source: 'PULL_FROM_URL', photo_images: [d.image_url], photo_cover_index: 0 }, post_mode: 'DIRECT_POST', media_type: 'PHOTO' } })
      : { res: null, data: null };
  if (!res) throw new NetError('TikTok needs a video or an image. Put the link to the video file in the post’s link, or add an image.');
  if (!ttOk(res, data) || !data?.data?.publish_id) throw ttError(res.status, data);
  return { external_id: String(data.data.publish_id), url: null };
}

// YouTube: copies the video from its link and uploads it in one resumable session
async function publishYouTube(token: string, d: Draft, f: Fetch, download: Fetch): Promise<Published> {
  const video = videoOf(d);
  if (!video || !isPublicHttps(video)) throw new NetError('YouTube needs a video. Put the public https link to the video file in the post’s link.');
  let file: Response;
  try { file = await download(video, { signal: AbortSignal.timeout(20000) }); } catch { throw new NetError('We couldn’t download the video from its link. We’ll try again.', { retry: true }); }
  if (!file.ok) throw new NetError(`The video link answered ${file.status}. Check it opens in a browser without signing in.`);
  const size = Number(file.headers.get('content-length') || 0);
  if (size > YT_MAX_BYTES) throw new NetError('The video is over 50 MB. Upload it on YouTube directly, or use a shorter file.');
  const bytes = await file.arrayBuffer();
  if (bytes.byteLength > YT_MAX_BYTES) throw new NetError('The video is over 50 MB. Upload it on YouTube directly, or use a shorter file.');
  const type = file.headers.get('content-type') || 'video/*';
  const title = (d.title || d.body.split('\n')[0] || 'Video').replace(/[<>]/g, '').slice(0, 100);
  const init = await request(f, `${YT_UPLOAD}?uploadType=resumable&part=snippet,status`, {
    method: 'POST', headers: { ...bearer(token), 'X-Upload-Content-Type': type, 'X-Upload-Content-Length': String(bytes.byteLength) },
    json: { snippet: { title, description: d.body.replace(/[<>]/g, '').slice(0, 5000) }, status: { privacyStatus: 'public', selfDeclaredMadeForKids: false } } // Google keeps it private until the app is audited
  });
  if (!init.res.ok) throw gError(init.res.status, init.data);
  const session = init.res.headers.get('location');
  if (!session || !/^https:\/\/www\.googleapis\.com\//.test(session)) throw new NetError('YouTube didn’t start the upload. We’ll try again.', { retry: true });
  const up = await request(f, session, { method: 'PUT', headers: { ...bearer(token), 'Content-Type': type }, body: bytes as unknown as BodyInit, once: true });
  if (!up.res.ok || !up.data?.id) throw gError(up.res.status, up.data);
  return { external_id: String(up.data.id), url: `https://www.youtube.com/watch?v=${up.data.id}` };
}

// Pinterest: a pin on the connected board, with the image and an optional link
async function publishPin(c: Conn, token: string, d: Draft, f: Fetch): Promise<Published> {
  if (!d.image_url) throw new NetError('Pinterest pins need an image. Add one to the post and try again.');
  const json: any = { board_id: c.external_id, description: d.body.slice(0, 500), media_source: { source_type: 'image_url', url: d.image_url } };
  if (d.title) json.title = d.title.slice(0, 100);
  if (d.link_url) json.link = d.link_url;
  const { res, data } = await request(f, `${PIN_API}/pins`, { method: 'POST', headers: bearer(token), json, once: true });
  if (!res.ok || !data?.id) throw pinError(res.status, data);
  return { external_id: String(data.id), url: `https://www.pinterest.com/pin/${data.id}/` };
}

// ========================================================================== fetch comments
export async function fetchComments(c: Conn, posts: { external_post_id: string; url?: string | null }[], since: string | null, f: Fetch = fetch): Promise<Comment[]> {
  const token = String(c.tokens?.access_token || '');
  const out: Comment[] = [];
  const after = since ? new Date(since).getTime() - 60 * 60 * 1000 : 0; // an hour of overlap; duplicates are skipped by id
  // TikTok and Pinterest have no API for reading comments on your own posts
  if (c.platform === 'tiktok' || c.platform === 'pinterest') return out;
  if (c.platform === 'youtube') {
    for (const p of posts) {
      const u = new URL(`${YT_API}/commentThreads`);
      u.search = new URLSearchParams({ part: 'snippet', videoId: p.external_post_id, maxResults: '50', order: 'time', textFormat: 'plainText' }).toString();
      const { res, data } = await request(f, u.toString(), { headers: bearer(token) });
      if (!res.ok) throw gError(res.status, data);
      for (const t of data.items || []) {
        const top = t.snippet?.topLevelComment;
        const s = top?.snippet;
        if (!top?.id || !s?.textOriginal || s.authorChannelId?.value === c.external_id) continue;
        if (after && s.publishedAt && new Date(s.publishedAt).getTime() < after) continue;
        out.push({ external_id: String(top.id), parent_external_id: p.external_post_id, kind: 'comment', author: s.authorDisplayName || 'YouTube viewer',
          body: s.textOriginal, url: `https://www.youtube.com/watch?v=${encodeURIComponent(p.external_post_id)}&lc=${encodeURIComponent(top.id)}`, received_at: s.publishedAt || null });
      }
    }
    return out;
  }
  if (c.platform === 'facebook') {
    for (const p of posts) {
      const r = await graph(f, `${p.external_post_id}/comments`, token, { fields: 'id,from{id,name},message,created_time,permalink_url', order: 'reverse_chronological', filter: 'stream', limit: '50' });
      for (const m of r.data || []) {
        if (!m.message || m.from?.id === c.external_id) continue;
        if (after && m.created_time && new Date(m.created_time).getTime() < after) continue;
        out.push({ external_id: String(m.id), parent_external_id: p.external_post_id, kind: 'comment', author: m.from?.name || 'Facebook user', body: m.message, url: m.permalink_url || p.url || null, received_at: m.created_time || null });
      }
    }
    return out;
  }
  if (c.platform === 'instagram') {
    for (const p of posts) {
      const r = await graph(f, `${p.external_post_id}/comments`, token, { fields: 'id,text,username,timestamp', limit: '50' });
      for (const m of r.data || []) {
        if (!m.text) continue;
        if (after && m.timestamp && new Date(m.timestamp).getTime() < after) continue;
        out.push({ external_id: String(m.id), parent_external_id: p.external_post_id, kind: 'comment', author: m.username ? `@${m.username}` : 'Instagram user', body: m.text, url: p.url || null, received_at: m.timestamp || null });
      }
    }
    return out;
  }
  if (c.platform === 'linkedin') {
    for (const p of posts) {
      const { res, data } = await request(f, `${LI_API}/socialActions/${encodeURIComponent(p.external_post_id)}/comments`, { headers: liHeaders(token) });
      if (!res.ok) throw liError(res.status, data);
      for (const m of data.elements || []) {
        const text = m.message?.text;
        const id = m.commentUrn || m.$URN || m.id;
        if (!text || !id || m.actor === c.external_id) continue;
        const at = m.created?.time ? new Date(m.created.time).toISOString() : null;
        if (after && at && new Date(at).getTime() < after) continue;
        // The commenter's name needs a separate lookup LinkedIn restricts, so we say who in general terms
        out.push({ external_id: String(id), parent_external_id: p.external_post_id, kind: 'comment', author: String(m.actor || '').includes('organization') ? 'A LinkedIn Page' : 'LinkedIn member', body: text, url: p.url || null, received_at: at });
      }
    }
    return out;
  }
  if (c.platform !== 'x') return out;
  // X mentions (Basic tier or higher)
  const u = new URL(`${X_API}/users/${c.external_id}/mentions`);
  u.search = new URLSearchParams({ max_results: '50', 'tweet.fields': 'created_at,author_id,conversation_id', expansions: 'author_id', 'user.fields': 'username,name' }).toString();
  if (since) u.searchParams.set('start_time', new Date(after).toISOString());
  const { res, data } = await request(f, u.toString(), { headers: { Authorization: `Bearer ${token}` } });
  if (!res.ok) throw xError(res.status, data);
  const users = new Map<string, any>((data.includes?.users || []).map((x: any) => [x.id, x]));
  for (const t of data.data || []) {
    const who = users.get(t.author_id);
    out.push({ external_id: String(t.id), parent_external_id: t.conversation_id ? String(t.conversation_id) : null, kind: 'mention',
      author: who ? `@${who.username}` : 'X user', body: t.text, url: who ? `https://x.com/${who.username}/status/${t.id}` : `https://x.com/i/web/status/${t.id}`, received_at: t.created_at || null });
  }
  return out;
}

// ================================================================================== reply
export async function reply(c: Conn, comment: { comment_id: string; parent_id: string | null }, text: string, f: Fetch = fetch): Promise<string> {
  const token = String(c.tokens?.access_token || '');
  if (c.platform === 'facebook') return String((await graph(f, `${comment.comment_id}/comments`, token, { message: text }, 'POST')).id);
  if (c.platform === 'instagram') return String((await graph(f, `${comment.comment_id}/replies`, token, { message: text }, 'POST')).id);
  if (c.platform === 'tiktok' || c.platform === 'pinterest') {
    throw new NetError(`${c.platform === 'tiktok' ? 'TikTok' : 'Pinterest'} doesn’t let apps answer comments. Reply in the ${c.platform === 'tiktok' ? 'TikTok' : 'Pinterest'} app.`);
  }
  if (c.platform === 'youtube') {
    const { res, data } = await request(f, `${YT_API}/comments?part=snippet`, { method: 'POST', headers: bearer(token), json: { snippet: { parentId: comment.comment_id, textOriginal: text } } });
    if (!res.ok || !data?.id) throw gError(res.status, data);
    return String(data.id);
  }
  if (c.platform === 'linkedin') {
    if (!comment.parent_id) throw new NetError('We don’t know which LinkedIn post this comment is on, so it can’t be answered from here.');
    const { res, data } = await request(f, `${LI_API}/socialActions/${encodeURIComponent(comment.parent_id)}/comments`, {
      method: 'POST', headers: liHeaders(token),
      json: { actor: c.external_id, object: comment.parent_id, parentComment: comment.comment_id, message: { text } }
    });
    if (!res.ok) throw liError(res.status, data);
    return String(res.headers.get('x-restli-id') || data?.commentUrn || data?.id || 'linkedin');
  }
  if (c.platform !== 'x') throw new NetError('ErpJoy can’t answer on that network yet.');
  const { res, data } = await request(f, `${X_API}/tweets`, { method: 'POST', headers: { Authorization: `Bearer ${token}` }, once: true, json: { text, reply: { in_reply_to_tweet_id: comment.comment_id } } });
  if (!res.ok || !data?.data?.id) throw xError(res.status, data);
  return String(data.data.id);
}

// ============================================================================= follow-ups
// Puts a text under our own post: a reply in the thread on X, a comment on the post elsewhere
export async function followUp(c: Conn, post: { root_id: string; parent_id: string }, text: string, f: Fetch = fetch): Promise<string> {
  const token = String(c.tokens?.access_token || '');
  if (c.platform === 'facebook' || c.platform === 'instagram') {
    return String((await graph(f, `${post.root_id}/comments`, token, { message: text }, 'POST', true)).id);
  }
  if (c.platform === 'youtube') {
    const { res, data } = await request(f, `${YT_API}/commentThreads?part=snippet`, { method: 'POST', headers: bearer(token), once: true,
      json: { snippet: { videoId: post.root_id, topLevelComment: { snippet: { textOriginal: text } } } } });
    if (!res.ok || !data?.id) throw gError(res.status, data);
    return String(data.id);
  }
  if (c.platform === 'linkedin') {
    const { res, data } = await request(f, `${LI_API}/socialActions/${encodeURIComponent(post.root_id)}/comments`, { method: 'POST', headers: liHeaders(token), once: true,
      json: { actor: c.external_id, object: post.root_id, message: { text } } });
    if (!res.ok) throw liError(res.status, data);
    return String(res.headers.get('x-restli-id') || data?.commentUrn || data?.id || 'linkedin');
  }
  return reply(c, { comment_id: post.parent_id, parent_id: post.root_id }, text, f);
}

// ================================================================================ results
export type Stats = { external_post_id: string; likes?: number; comments?: number; shares?: number; views?: number };
const num = (v: unknown) => (Number.isFinite(Number(v)) && v !== null && v !== undefined && v !== '' ? Math.max(0, Math.floor(Number(v))) : undefined);

// Likes, comments, shares and views, where the network gives them. X is left out: reading costs money there.
export async function fetchStats(c: Conn, ids: string[], f: Fetch = fetch): Promise<Stats[]> {
  const token = String(c.tokens?.access_token || '');
  const out: Stats[] = [];
  if (!ids.length) return out;
  if (c.platform === 'facebook' || c.platform === 'instagram') {
    const fields = c.platform === 'facebook' ? 'reactions.summary(total_count).limit(0),comments.summary(total_count).limit(0),shares' : 'like_count,comments_count';
    for (const id of ids) {
      const r = await graph(f, id, token, { fields });
      out.push(c.platform === 'facebook'
        ? { external_post_id: id, likes: num(r.reactions?.summary?.total_count), comments: num(r.comments?.summary?.total_count), shares: num(r.shares?.count) }
        : { external_post_id: id, likes: num(r.like_count), comments: num(r.comments_count) });
    }
  }
  if (c.platform === 'linkedin') {
    for (const id of ids) {
      const { res, data } = await request(f, `${LI_API}/socialActions/${encodeURIComponent(id)}`, { headers: liHeaders(token) });
      if (!res.ok) throw liError(res.status, data);
      out.push({ external_post_id: id, likes: num(data.likesSummary?.totalLikes), comments: num(data.commentsSummary?.aggregatedTotalComments) });
    }
  }
  if (c.platform === 'youtube') {
    const { res, data } = await request(f, `${YT_API}/videos?part=statistics&id=${ids.map(encodeURIComponent).join(',')}`, { headers: bearer(token) });
    if (!res.ok) throw gError(res.status, data);
    for (const v of data.items || []) {
      out.push({ external_post_id: String(v.id), likes: num(v.statistics?.likeCount), comments: num(v.statistics?.commentCount), views: num(v.statistics?.viewCount) });
    }
  }
  return out;
}
