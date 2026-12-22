// Server only: Bluesky, Mastodon, Telegram, Discord and Slack. A company connects these with a key or
// link it makes itself, so there is no developer app to get approved.
//
// HOW SURE WE ARE: built from each network's public API reference and tested against sample answers
// only (tests/social-key-networks.test.mts). None has been tried with a real account yet.
import { NetError, request } from './socialNetworks';
import type { Comment, Conn, Draft, Fetch, Published, Stats, Tokens } from './socialNetworks';
import { type KeyNetwork, finalText, textProblem } from './socialText';

export type KeyConn = Omit<Conn, 'network' | 'platform'> & { network: KeyNetwork; platform: KeyNetwork };
export type KeyFields = Record<string, string>;
export type Connected = { external_id: string; handle: string; profile_url: string | null; tokens: Tokens; expires_at: string | null };
type Under = { root_id: string; parent_id: string };

export const BSKY = 'https://bsky.social/xrpc';
export const TELEGRAM = 'https://api.telegram.org';
const BSKY_IMAGE_BYTES = 1_000_000;
const IMAGE_BYTES = 5 * 1024 * 1024;
const BSKY_SESSION_MINUTES = 90;
const TELEGRAM_CAPTION = 1024;
const MASTO_STATS_MS = 10000;
const DISCORD_HOOK = /^https:\/\/discord\.com\/api\/webhooks\/\d{15,22}\/[\w-]{50,100}$/;
const SLACK_HOOK = /^https:\/\/hooks\.slack\.com\/services\/T[A-Z0-9]{6,20}\/B[A-Z0-9]{6,20}\/[A-Za-z0-9]{16,40}$/;

const NAMES: Record<KeyNetwork, string> = { bluesky: 'Bluesky', mastodon: 'Mastodon', telegram: 'Telegram', discord: 'Discord', slack: 'Slack' };
const bearer = (token: string) => ({ Authorization: `Bearer ${token}` });
const busy = (n: KeyNetwork) => new NetError(`${NAMES[n]} is busy right now. We’ll try again.`, { retry: true });

function failed(n: KeyNetwork, status: number, detail: unknown): NetError {
  const msg = String(detail || `${NAMES[n]} said no`).slice(0, 300);
  if (status === 401 || status === 403) return new NetError(`${NAMES[n]} no longer accepts this key. Connect the account again: ${msg}`, { reconnect: true });
  if (status === 429 || status >= 500) return busy(n);
  return new NetError(msg);
}

function checkedText(n: KeyNetwork, d: Draft): string {
  const content = { body: d.body, link: d.link_url, image: Boolean(d.image_url) };
  const problem = textProblem(n, content);
  if (problem) throw new NetError(problem);
  return finalText(n, content);
}

// Our own picture store; the address comes from the database, never from the person
async function picture(url: string, max: number, f: Fetch): Promise<{ bytes: ArrayBuffer; type: string }> {
  let res: Response;
  try { res = await f(url, { signal: AbortSignal.timeout(20000) }); } catch { throw new NetError('We couldn’t read the picture. We’ll try again.', { retry: true }); }
  if (!res.ok) throw new NetError('We couldn’t read the picture. We’ll try again.', { retry: true });
  const bytes = await res.arrayBuffer();
  if (bytes.byteLength > max) throw new NetError(`That picture is too big. It can be up to ${max / 1_000_000 < 2 ? '1 MB' : '5 MB'} here.`);
  return { bytes, type: res.headers.get('content-type')?.split(';')[0] || 'image/jpeg' };
}

// ================================================================================ Bluesky
// A post is named by its address and its fingerprint together; we keep both in one id
const bskyId = (x: any) => `${x.uri} ${x.cid}`;
const bskyRef = (id: string) => { const [uri, cid] = id.split(' '); return { uri, cid }; };
const bskyUrl = (handle: string, uri: string) => `https://bsky.app/profile/${handle}/post/${uri.split('/').pop()}`;
const bskyFail = (status: number, data: any) => (data?.error === 'ExpiredToken' ? busy('bluesky') : failed('bluesky', status, data?.message || data?.error));

async function bskySession(identifier: string, password: string, f: Fetch): Promise<Connected> {
  const { res, data } = await request(f, `${BSKY}/com.atproto.server.createSession`, { json: { identifier, password } });
  if (res.status === 401 || res.status === 400) throw new NetError('Bluesky didn’t accept that handle and app password.', { reconnect: true });
  if (!res.ok || !data?.accessJwt || !data?.did) throw bskyFail(res.status, data);
  return { external_id: String(data.did), handle: `@${data.handle || identifier}`, profile_url: `https://bsky.app/profile/${data.handle || data.did}`,
    tokens: { access_token: data.accessJwt, app_password: password, identifier: String(data.did), username: String(data.handle || identifier) },
    expires_at: new Date(Date.now() + BSKY_SESSION_MINUTES * 60000).toISOString() };
}

// Links and hashtags only work on Bluesky when their place is given, counted in bytes
export function bskyFacets(text: string) {
  const bytes = (s: string) => Buffer.byteLength(s, 'utf8');
  const facets: any[] = [];
  for (const m of text.matchAll(/https?:\/\/[^\s]+/g)) {
    const link = m[0].replace(/[.,;:!?)\]'"]+$/, '');
    const start = bytes(text.slice(0, m.index));
    facets.push({ index: { byteStart: start, byteEnd: start + bytes(link) }, features: [{ $type: 'app.bsky.richtext.facet#link', uri: link }] });
  }
  for (const m of text.matchAll(/(^|\s)(#[\p{L}\p{N}_]*[\p{L}_][\p{L}\p{N}_]*)/gu)) {
    const start = bytes(text.slice(0, m.index! + m[1].length));
    facets.push({ index: { byteStart: start, byteEnd: start + bytes(m[2]) }, features: [{ $type: 'app.bsky.richtext.facet#tag', tag: m[2].slice(1) }] });
  }
  return facets;
}

async function bskyPost(c: KeyConn, text: string, extra: Record<string, unknown>, f: Fetch): Promise<string> {
  const facets = bskyFacets(text);
  const record = { $type: 'app.bsky.feed.post', text, createdAt: new Date().toISOString(), ...(facets.length ? { facets } : {}), ...extra };
  const { res, data } = await request(f, `${BSKY}/com.atproto.repo.createRecord`, { headers: bearer(String(c.tokens?.access_token)), once: true,
    json: { repo: c.external_id, collection: 'app.bsky.feed.post', record } });
  if (!res.ok || !data?.uri || !data?.cid) throw bskyFail(res.status, data);
  return bskyId(data);
}

async function publishBluesky(c: KeyConn, d: Draft, f: Fetch): Promise<Published> {
  const text = checkedText('bluesky', d);
  let embed: unknown;
  if (d.image_url) {
    const { bytes, type } = await picture(d.image_url, BSKY_IMAGE_BYTES, f);
    const up = await request(f, `${BSKY}/com.atproto.repo.uploadBlob`, { method: 'POST', headers: { ...bearer(String(c.tokens?.access_token)), 'Content-Type': type }, body: bytes });
    if (!up.res.ok || !up.data?.blob) throw bskyFail(up.res.status, up.data);
    embed = { $type: 'app.bsky.embed.images', images: [{ image: up.data.blob, alt: '' }] };
  } else if (d.link_url) {
    embed = { $type: 'app.bsky.embed.external', external: { uri: d.link_url, title: new URL(d.link_url).hostname, description: '' } };
  }
  const id = await bskyPost(c, text, embed ? { embed } : {}, f);
  return { external_id: id, url: bskyUrl(String(c.tokens?.username || c.external_id), bskyRef(id).uri) };
}

async function bskyComments(c: KeyConn, f: Fetch): Promise<Comment[]> {
  const { res, data } = await request(f, `${BSKY}/app.bsky.notification.listNotifications?limit=50`, { headers: bearer(String(c.tokens?.access_token)) });
  if (!res.ok) throw bskyFail(res.status, data);
  return (data.notifications || []).filter((n: any) => ['reply', 'mention', 'quote'].includes(n.reason) && n.record?.text && n.author?.did !== c.external_id).map((n: any) => ({
    external_id: bskyId(n), parent_external_id: n.record.reply?.root ? bskyId(n.record.reply.root) : null, kind: n.reason === 'reply' ? 'comment' : 'mention',
    author: `@${n.author?.handle || 'unknown'}`, body: String(n.record.text), url: bskyUrl(n.author?.handle || n.author?.did, n.uri), received_at: n.indexedAt || null }));
}

async function bskyStats(c: KeyConn, ids: string[], f: Fetch): Promise<Stats[]> {
  const byUri = new Map(ids.slice(0, 25).map((id) => [bskyRef(id).uri, id]));
  const query = [...byUri.keys()].map((uri) => `uris=${encodeURIComponent(uri)}`).join('&');
  const { res, data } = await request(f, `${BSKY}/app.bsky.feed.getPosts?${query}`, { headers: bearer(String(c.tokens?.access_token)) });
  if (!res.ok) throw bskyFail(res.status, data);
  return (data.posts || []).filter((p: any) => byUri.has(p.uri)).map((p: any) => ({
    external_post_id: byUri.get(p.uri)!, likes: p.likeCount || 0, comments: p.replyCount || 0, shares: (p.repostCount || 0) + (p.quoteCount || 0) }));
}

// =============================================================================== Mastodon
const mastoFail = (status: number, data: any) => failed('mastodon', status, data?.error_description || data?.error);

export function mastodonServer(value: string): string {
  const host = value.trim().toLowerCase().replace(/^https:\/\//, '').replace(/\/+$/, '');
  if (!/^(?=.{4,253}$)([a-z0-9-]+\.)+[a-z]{2,}$/.test(host)) throw new NetError('Enter your Mastodon server, for example mastodon.social');
  return `https://${host}`;
}

const mastoAuth = (c: KeyConn) => bearer(String(c.tokens?.access_token));
const plainText = (html: string) => html.replace(/<br\s*\/?>/gi, '\n').replace(/<\/p>\s*<p>/gi, '\n\n').replace(/<[^>]+>/g, '')
  .replace(/&lt;/g, '<').replace(/&gt;/g, '>').replace(/&quot;/g, '"').replace(/&#39;|&apos;/g, '’').replace(/&nbsp;/g, ' ').replace(/&amp;/g, '&').trim();

async function mastoStatus(c: KeyConn, json: Record<string, unknown>, key: string | null, f: Fetch): Promise<any> {
  // The same key within an hour gives the same post back, so trying again can't post twice
  const { res, data } = await request(f, `${c.tokens?.server}/api/v1/statuses`, { headers: { ...mastoAuth(c), ...(key ? { 'Idempotency-Key': key } : {}) }, json, once: !key });
  if (!res.ok || !data?.id) throw mastoFail(res.status, data);
  return data;
}

async function publishMastodon(c: KeyConn, d: Draft, key: string | null, f: Fetch, own: Fetch): Promise<Published> {
  const status = checkedText('mastodon', d);
  const media_ids: string[] = [];
  if (d.image_url) {
    const { bytes, type } = await picture(d.image_url, IMAGE_BYTES, own);
    const form = new FormData();
    form.append('file', new Blob([bytes], { type }), `picture.${type.split('/')[1] || 'jpg'}`);
    const up = await request(f, `${c.tokens?.server}/api/v2/media`, { method: 'POST', headers: mastoAuth(c), body: form });
    if (!up.res.ok || !up.data?.id) throw mastoFail(up.res.status, up.data);
    media_ids.push(String(up.data.id));
  }
  const data = await mastoStatus(c, { status, visibility: 'public', ...(media_ids.length ? { media_ids } : {}) }, key, f);
  return { external_id: String(data.id), url: /^https:\/\//.test(data.url || '') ? data.url : null };
}

async function mastoReply(c: KeyConn, id: string, text: string, own: boolean, key: string | null, f: Fetch): Promise<string> {
  let status = text;
  let visibility = 'public';
  if (!own) { // the person is only told about the answer when they are named in it
    const { res, data } = await request(f, `${c.tokens?.server}/api/v1/statuses/${encodeURIComponent(id)}`, { headers: mastoAuth(c) });
    if (!res.ok) throw mastoFail(res.status, data);
    if (data.account?.acct && !text.includes(`@${data.account.acct}`)) status = `@${data.account.acct} ${text}`;
    if (['unlisted', 'private', 'direct'].includes(data.visibility)) visibility = data.visibility;
  }
  return String((await mastoStatus(c, { status, visibility, in_reply_to_id: id }, key, f)).id);
}

async function mastoComments(c: KeyConn, posts: { external_post_id: string }[], f: Fetch): Promise<Comment[]> {
  const ours = new Set(posts.map((p) => p.external_post_id));
  const { res, data } = await request(f, `${c.tokens?.server}/api/v1/notifications?types[]=mention&limit=40`, { headers: mastoAuth(c) });
  if (!res.ok) throw mastoFail(res.status, data);
  return (Array.isArray(data) ? data : []).filter((n: any) => n.type === 'mention' && n.status?.id).map((n: any) => ({
    external_id: String(n.status.id), parent_external_id: n.status.in_reply_to_id ? String(n.status.in_reply_to_id) : null,
    kind: ours.has(String(n.status.in_reply_to_id)) ? 'comment' : 'mention', author: `@${n.account?.acct || 'unknown'}`, body: plainText(String(n.status.content || '')) || '(no words)',
    url: /^https:\/\//.test(n.status.url || '') ? n.status.url : null, received_at: n.created_at || null }));
}

// One call for each post, so a slow server only gets so long; the rest are read next time
async function mastoStats(c: KeyConn, ids: string[], f: Fetch): Promise<Stats[]> {
  const out: Stats[] = [];
  const started = Date.now();
  for (const id of ids) {
    if (Date.now() - started > MASTO_STATS_MS) break;
    const { res, data } = await request(f, `${c.tokens?.server}/api/v1/statuses/${encodeURIComponent(id)}`, { headers: mastoAuth(c) });
    if (res.status === 404) continue; // deleted there
    if (!res.ok) throw mastoFail(res.status, data);
    out.push({ external_post_id: id, likes: data.favourites_count, comments: data.replies_count, shares: data.reblogs_count });
  }
  return out;
}

// =============================================================================== Telegram
async function telegram(token: string, method: string, json: Record<string, unknown>, f: Fetch, once = false): Promise<any> {
  const { res, data } = await request(f, `${TELEGRAM}/bot${token}/${method}`, { json, once });
  if (res.ok && data?.ok) return data.result;
  const code = Number(data?.error_code || res.status);
  if (code === 401 || code === 404) throw new NetError('Telegram doesn’t know that bot token. Copy it again from BotFather.', { reconnect: true });
  throw failed('telegram', code, data?.description);
}

async function publishTelegram(c: KeyConn, d: Draft, f: Fetch): Promise<Published> {
  const text = checkedText('telegram', d);
  const token = String(c.tokens?.access_token);
  const chat_id = c.external_id;
  const sent = d.image_url && Array.from(text).length <= TELEGRAM_CAPTION
    ? await telegram(token, 'sendPhoto', { chat_id, photo: d.image_url, caption: text }, f, true)
    // A long text can't sit under a photo, so the picture is shown as a large preview above it
    : await telegram(token, 'sendMessage', { chat_id, text, ...(d.image_url ? { link_preview_options: { url: d.image_url, prefer_large_media: true, show_above_text: true } } : {}) }, f, true);
  return { external_id: String(sent.message_id), url: c.tokens?.username ? `https://t.me/${c.tokens.username}/${sent.message_id}` : null };
}

// ======================================================================= Discord and Slack
// The key is an address we call, so it is checked every time and not only when it was connected
function hook(c: KeyConn, pattern: RegExp): string {
  const url = String(c.tokens?.access_token || '');
  if (!pattern.test(url)) throw new NetError(`That ${NAMES[c.network]} link isn’t valid. Make a new one and connect again.`, { reconnect: true });
  return url;
}

async function sendDiscord(c: KeyConn, content: string, image: string | null | undefined, f: Fetch): Promise<Published> {
  const { res, data } = await request(f, `${hook(c, DISCORD_HOOK)}?wait=true`, { once: true,
    json: { content, allowed_mentions: { parse: [] }, ...(image ? { embeds: [{ image: { url: image } }] } : {}) } });
  if (res.status === 404) throw new NetError('That Discord webhook was deleted. Make a new one and connect again.', { reconnect: true });
  if (!res.ok || !data?.id) throw failed('discord', res.status, data?.message);
  const guild = c.tokens?.guild_id;
  return { external_id: String(data.id), url: guild ? `https://discord.com/channels/${guild}/${data.channel_id || c.tokens?.channel_id}/${data.id}` : null };
}

const slackText = (text: string) => text.replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;');

async function sendSlack(c: KeyConn, text: string, image: string | null | undefined, f: Fetch): Promise<Published> {
  const safe = slackText(text);
  const blocks = image ? [{ type: 'section', text: { type: 'mrkdwn', text: safe.slice(0, 3000) } }, { type: 'image', image_url: image, alt_text: 'Picture' }] : undefined;
  const { res, data } = await request(f, hook(c, SLACK_HOOK), { once: true, json: { text: safe, ...(blocks ? { blocks } : {}) } });
  if (res.status === 404 || res.status === 410 || res.status === 403) throw new NetError('That Slack link no longer works. Make a new one and connect again.', { reconnect: true });
  if (!res.ok) throw failed('slack', res.status, data?.raw);
  return { external_id: `slack-${Date.now()}`, url: null }; // Slack doesn't say which message it made
}

// ================================================================================= connect
const need = (value: string | undefined, pattern: RegExp, message: string) => {
  const v = String(value || '').trim();
  if (!pattern.test(v)) throw new NetError(message);
  return v;
};

// `typed` reaches addresses people typed in; `f` reaches the networks' own fixed addresses
export async function connectKey(network: KeyNetwork, fields: KeyFields, f: Fetch, typed: Fetch): Promise<Connected> {
  if (network === 'bluesky') {
    const handle = need(fields.handle?.replace(/^\s*@/, ''), /^[a-z0-9][a-z0-9.-]{2,250}$/i, 'Enter your Bluesky handle, for example shop.bsky.social');
    // Only app passwords: they can be switched off on their own and can't change the account
    const password = need(fields.app_password, /^[a-z0-9]{4}(-[a-z0-9]{4}){3}$/i, 'Paste an app password, which looks like xxxx-xxxx-xxxx-xxxx. Never your normal password.');
    return bskySession(handle, password, f);
  }
  if (network === 'mastodon') {
    const server = mastodonServer(String(fields.server || ''));
    const token = need(fields.token, /^[\w-]{20,200}$/, 'Paste the access token from your Mastodon app');
    const { res, data } = await request(typed, `${server}/api/v1/accounts/verify_credentials`, { headers: bearer(token) });
    if (res.status === 401 || res.status === 403) throw new NetError('Mastodon didn’t accept that access token.');
    if (!res.ok || !data?.id) throw new NetError('That server didn’t answer like a Mastodon server. Check its address.');
    const host = server.slice(8);
    return { external_id: `${host}/${data.id}`, handle: `@${data.username}@${host}`, profile_url: /^https:\/\//.test(data.url || '') ? data.url : null, tokens: { access_token: token, server }, expires_at: null };
  }
  if (network === 'telegram') {
    const token = need(fields.token, /^\d{5,15}:[\w-]{30,60}$/, 'Paste the bot token BotFather gave you');
    const chat = need(fields.channel, /^(@[a-z]\w{3,31}|-\d{5,20})$/i, 'Enter the channel, for example @yourchannel');
    const bot = await telegram(token, 'getMe', {}, f);
    let room: any;
    try { room = await telegram(token, 'getChat', { chat_id: chat }, f); } catch (err) {
      if (err instanceof NetError && err.retry) throw err;
      throw new NetError('The bot can’t see that channel. Add the bot to the channel as an admin first.');
    }
    const me = await telegram(token, 'getChatMember', { chat_id: room.id, user_id: bot.id }, f);
    const allowed = me.status === 'creator' || (me.status === 'administrator' && (room.type !== 'channel' || me.can_post_messages)) || (room.type !== 'channel' && me.status === 'member');
    if (!allowed) throw new NetError('The bot is in the channel but isn’t allowed to post. Make it an admin that can post messages.');
    return { external_id: String(room.id), handle: room.username ? `@${room.username}` : String(room.title || room.id), profile_url: room.username ? `https://t.me/${room.username}` : null,
      tokens: { access_token: token, ...(room.username ? { username: room.username } : {}) }, expires_at: null };
  }
  if (network === 'discord') {
    const link = need(fields.webhook, /^https:\/\/(?:(?:ptb|canary)\.)?discord(?:app)?\.com\/api\/webhooks\/\d{15,22}\/[\w-]{50,100}$/, 'Paste the webhook link from Discord. It starts with https://discord.com/api/webhooks/');
    const [, id, secret] = link.match(/webhooks\/(\d+)\/([\w-]+)$/)!;
    const url = `https://discord.com/api/webhooks/${id}/${secret}`;
    const { res, data } = await request(f, url);
    if (!res.ok || !data?.id) throw res.status === 429 || res.status >= 500 ? busy('discord') : new NetError('Discord doesn’t know that webhook. Copy the link again.');
    return { external_id: String(data.id), handle: String(data.name || 'Discord'), profile_url: null, tokens: { access_token: url, guild_id: data.guild_id, channel_id: data.channel_id }, expires_at: null };
  }
  const url = need(fields.webhook, SLACK_HOOK, 'Paste the webhook link from Slack. It starts with https://hooks.slack.com/services/');
  const name = need(fields.name, /^.{1,60}$/, 'Enter the channel name, for example #news');
  // An empty message is refused with no_text when the link works, so nothing shows up in the channel
  const { res, data } = await request(f, url, { json: { text: '' } });
  if (res.status !== 400 || !/no_text|invalid_payload|missing_text/.test(String(data?.raw || data?.error || ''))) {
    throw res.status === 429 || res.status >= 500 ? busy('slack') : new NetError('Slack doesn’t know that link. Copy it again.');
  }
  return { external_id: url.split('/').slice(4, 6).join('/'), handle: name, profile_url: null, tokens: { access_token: url }, expires_at: null };
}

// ============================================================================= one surface
export async function refreshKey(c: KeyConn, f: Fetch): Promise<{ tokens: Tokens; expires_at: string | null } | null> {
  if (!c.tokens?.access_token) throw new NetError('This account has no key. Connect it again.', { reconnect: true });
  if (c.network !== 'bluesky' || (c.expires_at && new Date(c.expires_at).getTime() - Date.now() > 5 * 60000)) return null;
  const next = await bskySession(String(c.tokens.identifier || c.external_id), String(c.tokens.app_password || ''), f);
  return { tokens: next.tokens, expires_at: next.expires_at };
}

export async function publishKey(c: KeyConn, d: Draft, key: string | null, f: Fetch, typed: Fetch): Promise<Published> {
  if (c.network === 'bluesky') return publishBluesky(c, d, f);
  if (c.network === 'mastodon') return publishMastodon(c, d, key, typed, f);
  if (c.network === 'telegram') return publishTelegram(c, d, f);
  if (c.network === 'discord') return sendDiscord(c, checkedText('discord', d), d.image_url, f);
  return sendSlack(c, checkedText('slack', d), d.image_url, f);
}

export async function followUpKey(c: KeyConn, post: Under, text: string, key: string | null, f: Fetch, typed: Fetch): Promise<string> {
  const problem = textProblem(c.network, { body: text });
  if (problem) throw new NetError(problem);
  if (c.network === 'bluesky') return bskyPost(c, text, { reply: { root: bskyRef(post.root_id), parent: bskyRef(post.parent_id) } }, f);
  if (c.network === 'mastodon') return mastoReply(c, post.parent_id, text, true, key, typed);
  if (c.network === 'telegram') {
    return String((await telegram(String(c.tokens?.access_token), 'sendMessage', { chat_id: c.external_id, text, reply_parameters: { message_id: Number(post.root_id), allow_sending_without_reply: true } }, f, true)).message_id);
  }
  // Webhooks can only add a new message, so it goes in the same channel straight after
  return (c.network === 'discord' ? await sendDiscord(c, text, null, f) : await sendSlack(c, text, null, f)).external_id;
}

export async function replyKey(c: KeyConn, comment: { comment_id: string; parent_id: string | null }, text: string, f: Fetch, typed: Fetch): Promise<string> {
  if (c.network === 'bluesky') return bskyPost(c, text, { reply: { root: bskyRef(comment.parent_id || comment.comment_id), parent: bskyRef(comment.comment_id) } }, f);
  if (c.network === 'mastodon') return mastoReply(c, comment.comment_id, text, false, null, typed);
  throw new NetError(`${NAMES[c.network]} comments can’t be answered from here.`);
}

export async function commentsKey(c: KeyConn, posts: { external_post_id: string }[], since: string | null, f: Fetch, typed: Fetch): Promise<Comment[]> {
  const all = c.network === 'bluesky' ? await bskyComments(c, f) : c.network === 'mastodon' ? await mastoComments(c, posts, typed) : [];
  const after = since ? new Date(since).getTime() - 3600000 : 0; // an hour of overlap; the inbox skips what it already has
  return all.filter((x) => !after || !x.received_at || new Date(x.received_at).getTime() >= after);
}

export async function statsKey(c: KeyConn, ids: string[], f: Fetch, typed: Fetch): Promise<Stats[]> {
  if (!ids.length) return [];
  if (c.network === 'bluesky') return bskyStats(c, ids, f);
  if (c.network === 'mastodon') return mastoStats(c, ids, typed);
  return [];
}
