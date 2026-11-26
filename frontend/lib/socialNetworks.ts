// Server only: the network adapters for connected social accounts (Facebook Pages, Instagram
// Business, LinkedIn Pages, X). Plain functions over fetch, with no imports from the app, so the
// tests can run them against recorded sample responses (tests/social-networks.test.mjs).
//
// HOW SURE WE ARE: none of this has been run against a real account yet. The endpoints, fields
// and scopes follow each network's public API reference as of late 2026; `VERIFIED` below says so
// per network and the settings page shows the same note. Change it only after a real test.

export type Network = 'meta' | 'linkedin' | 'x';
export type Platform = 'facebook' | 'instagram' | 'linkedin' | 'x';

export const VERIFIED: Record<Network, { live: boolean; note: string }> = {
  meta: { live: false, note: 'Built from the Meta Graph API reference (v26.0). Not yet tried with a real Page.' },
  linkedin: { live: false, note: 'Built from the LinkedIn Community Management API reference. Not yet tried with a real Page; the LinkedIn-Version header may need a newer month.' },
  x: { live: false, note: 'Built from the X API v2 reference. Posting works on every paid tier; reading mentions and replies needs the Basic tier or higher.' }
};

export const GRAPH = 'https://graph.facebook.com/v26.0';
export const FB_DIALOG = 'https://www.facebook.com/v26.0/dialog/oauth';
export const LI_AUTH = 'https://www.linkedin.com/oauth/v2';
export const LI_API = 'https://api.linkedin.com/rest';
export const LI_VERSION = '202510'; // unverified: LinkedIn retires versions about a year after release
export const X_AUTHORIZE = 'https://x.com/i/oauth2/authorize';
export const X_API = 'https://api.x.com/2';

export const SCOPES: Record<Network, string[]> = {
  meta: ['pages_show_list', 'pages_manage_posts', 'pages_read_engagement', 'pages_manage_engagement',
    'instagram_basic', 'instagram_content_publish', 'instagram_manage_comments'],
  // rw_organization_admin is what LinkedIn asks for to list the Pages you administer (organizationAcls)
  linkedin: ['w_organization_social', 'r_organization_social', 'rw_organization_admin'],
  x: ['tweet.read', 'tweet.write', 'users.read', 'offline.access']
};

export const REDIRECT_PATH = '/dashboard/social/connected';

export type Tokens = { access_token: string; refresh_token?: string; expires_in?: number; [k: string]: unknown };
export type App = { client_id: string; client_secret: string; verifier?: string | null };
export type FoundAccount = { platform: Platform; external_id: string; handle: string; profile_url?: string | null; tokens: Tokens; expires_at?: string | null };
export type Conn = {
  network: Network; platform: Platform; external_id: string; tokens: Tokens | null; expires_at?: string | null;
  client_id?: string | null; client_secret?: string | null;
};
export type Draft = { body: string; link_url?: string | null; image_url?: string | null; title?: string | null };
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

type Fetch = typeof fetch;
const expiresAt = (seconds?: number) => (seconds ? new Date(Date.now() + Number(seconds) * 1000).toISOString() : null);

async function readJson(res: Response) {
  const text = await res.text();
  try { return text ? JSON.parse(text) : {}; } catch { return { raw: text.slice(0, 300) }; }
}

async function request(f: Fetch, url: string, init: RequestInit & { form?: Record<string, string>; json?: unknown } = {}) {
  const headers: Record<string, string> = { Accept: 'application/json', ...(init.headers as Record<string, string> || {}) };
  let body = init.body;
  if (init.form) { headers['Content-Type'] = 'application/x-www-form-urlencoded'; body = new URLSearchParams(init.form).toString(); }
  if (init.json !== undefined) { headers['Content-Type'] = 'application/json'; body = JSON.stringify(init.json); }
  let res: Response;
  try {
    res = await f(url, { method: init.method || (body ? 'POST' : 'GET'), headers, body, signal: AbortSignal.timeout(20000) });
  } catch {
    throw new NetError('We couldn’t reach the network. We’ll try again.', { retry: true });
  }
  const data = await readJson(res);
  return { res, data };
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

async function graph(f: Fetch, path: string, token: string, params: Record<string, string> = {}, method: 'GET' | 'POST' = 'GET') {
  const url = new URL(path.startsWith('http') ? path : `${GRAPH}/${path}`);
  if (method === 'GET') {
    Object.entries({ ...params, access_token: token }).forEach(([k, v]) => url.searchParams.set(k, v));
    const { res, data } = await request(f, url.toString());
    if (!res.ok || data?.error) throw metaError(res.status, data);
    return data;
  }
  const { res, data } = await request(f, url.toString(), { method: 'POST', form: { ...params, access_token: token } });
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
  if (status === 426 || /version/i.test(msg)) return new NetError(`LinkedIn no longer accepts API version ${LI_VERSION}. Get-ly needs an update.`);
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

// ================================================================================ publish
const withLink = (body: string, link?: string | null) => (link && !body.includes(link) ? `${body}\n\n${link}`.trim() : body);

export async function publish(c: Conn, d: Draft, f: Fetch = fetch): Promise<Published> {
  const token = String(c.tokens?.access_token || '');
  if (c.platform === 'facebook') {
    if (d.image_url) {
      const r = await graph(f, `${c.external_id}/photos`, token, { url: d.image_url, caption: withLink(d.body, d.link_url) }, 'POST');
      const id = String(r.post_id || r.id);
      return { external_id: id, url: `https://www.facebook.com/${id}` };
    }
    const params: Record<string, string> = { message: d.body };
    if (d.link_url) params.link = d.link_url;
    const r = await graph(f, `${c.external_id}/feed`, token, params, 'POST');
    return { external_id: String(r.id), url: `https://www.facebook.com/${r.id}` };
  }
  if (c.platform === 'instagram') {
    if (!d.image_url) throw new NetError('Instagram posts need a picture. Add one to the post and try again.');
    const container = await graph(f, `${c.external_id}/media`, token, { image_url: d.image_url, caption: d.body }, 'POST');
    const done = await graph(f, `${c.external_id}/media_publish`, token, { creation_id: String(container.id) }, 'POST');
    let url: string | null = null;
    try { url = (await graph(f, String(done.id), token, { fields: 'permalink' })).permalink || null; } catch { url = null; }
    return { external_id: String(done.id), url };
  }
  if (c.platform === 'linkedin') {
    // Text and link posts. Pictures on LinkedIn need a separate upload step that isn't built yet.
    const json: any = {
      author: c.external_id, commentary: liEscape(d.body), visibility: 'PUBLIC',
      distribution: { feedDistribution: 'MAIN_FEED', targetEntities: [], thirdPartyDistributionChannels: [] },
      lifecycleState: 'PUBLISHED', isReshareDisabledByAuthor: false
    };
    if (d.link_url) json.content = { article: { source: d.link_url, title: (d.title || d.link_url).slice(0, 200) } };
    const { res, data } = await request(f, `${LI_API}/posts`, { method: 'POST', headers: liHeaders(token), json });
    if (!res.ok) throw liError(res.status, data);
    const urn = res.headers.get('x-restli-id') || data?.id;
    if (!urn) throw new NetError('LinkedIn took the post but didn’t say where it is. Check the Page before trying again.');
    return { external_id: String(urn), url: `https://www.linkedin.com/feed/update/${urn}` };
  }
  // X: text only for now (pictures need the media upload endpoint)
  const { res, data } = await request(f, `${X_API}/tweets`, { method: 'POST', headers: { Authorization: `Bearer ${token}` }, json: { text: withLink(d.body, d.link_url) } });
  if (!res.ok || !data?.data?.id) throw xError(res.status, data);
  const user = c.tokens?.username ? String(c.tokens.username) : 'i/web';
  return { external_id: String(data.data.id), url: `https://x.com/${user}/status/${data.data.id}` };
}

// ========================================================================== fetch comments
export async function fetchComments(c: Conn, posts: { external_post_id: string; url?: string | null }[], since: string | null, f: Fetch = fetch): Promise<Comment[]> {
  const token = String(c.tokens?.access_token || '');
  const out: Comment[] = [];
  const after = since ? new Date(since).getTime() - 60 * 60 * 1000 : 0; // an hour of overlap; duplicates are skipped by id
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
  if (c.platform === 'linkedin') {
    if (!comment.parent_id) throw new NetError('We don’t know which LinkedIn post this comment is on, so it can’t be answered from here.');
    const { res, data } = await request(f, `${LI_API}/socialActions/${encodeURIComponent(comment.parent_id)}/comments`, {
      method: 'POST', headers: liHeaders(token),
      json: { actor: c.external_id, object: comment.parent_id, parentComment: comment.comment_id, message: { text } }
    });
    if (!res.ok) throw liError(res.status, data);
    return String(res.headers.get('x-restli-id') || data?.commentUrn || data?.id || 'linkedin');
  }
  const { res, data } = await request(f, `${X_API}/tweets`, { method: 'POST', headers: { Authorization: `Bearer ${token}` }, json: { text, reply: { in_reply_to_tweet_id: comment.comment_id } } });
  if (!res.ok || !data?.data?.id) throw xError(res.status, data);
  return String(data.data.id);
}
