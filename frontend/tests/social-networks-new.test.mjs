// Run: node --test tests/social-networks-new.test.mjs (from frontend/)
// TikTok, YouTube and Pinterest adapters (lib/socialNetworks.ts) against sample responses shaped like
// the examples in each network's API reference. No network is called: this is a sandbox test only and
// does NOT prove real publishing works. That still needs a test with a real account.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync, writeFileSync, mkdtempSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join, dirname } from 'node:path';
import { fileURLToPath, pathToFileURL } from 'node:url';
import ts from 'typescript';

const here = dirname(fileURLToPath(import.meta.url));
const source = readFileSync(join(here, '..', 'lib', 'socialNetworks.ts'), 'utf8');
const out = ts.transpileModule(source, { compilerOptions: { module: ts.ModuleKind.ESNext, target: ts.ScriptTarget.ES2020 } }).outputText;
const file = join(mkdtempSync(join(tmpdir(), 'social-new-')), 'socialNetworks.mjs');
writeFileSync(file, out);
const net = await import(pathToFileURL(file).href);

// A fake fetch: each route is [method, url substring, status, body, headers]; body may be raw bytes
function fake(routes) {
  const calls = [];
  const f = async (url, init = {}) => {
    const method = init.method || 'GET';
    calls.push({ url: String(url), method, body: init.body, headers: init.headers });
    const r = routes.find(([m, part]) => m === method && String(url).includes(part));
    if (!r) throw new Error(`No sample for ${method} ${url}`);
    const [, , status, body, headers = {}] = r;
    return new Response(body instanceof Uint8Array ? body : JSON.stringify(body), { status, headers });
  };
  f.calls = calls;
  return f;
}
const REDIRECT = 'https://app.get-ly.com/saas/social/connected';

test('the new networks are known and have sign-in addresses', () => {
  for (const n of ['tiktok', 'google', 'pinterest']) {
    assert.ok(net.isNetwork(n));
    assert.equal(net.VERIFIED[n].live, false);
  }
  assert.equal(net.isNetwork('myspace'), false);
  const tt = new URL(net.authorizeUrl('tiktok', { client_id: 'TTKEY' }, 'tiktok.s1', REDIRECT));
  assert.equal(tt.origin + tt.pathname, 'https://www.tiktok.com/v2/auth/authorize/');
  assert.equal(tt.searchParams.get('client_key'), 'TTKEY');
  assert.equal(tt.searchParams.get('scope'), 'user.info.basic,video.publish');
  const g = new URL(net.authorizeUrl('google', { client_id: 'G.apps' }, 'google.s1', REDIRECT));
  assert.equal(g.searchParams.get('access_type'), 'offline');
  assert.equal(g.searchParams.get('prompt'), 'consent');
  assert.match(g.searchParams.get('scope'), /youtube\.upload/);
  const p = new URL(net.authorizeUrl('pinterest', { client_id: '1484' }, 'pinterest.s1', REDIRECT));
  assert.equal(p.searchParams.get('scope'), 'user_accounts:read,boards:read,pins:read,pins:write');
  assert.equal(p.searchParams.get('state'), 'pinterest.s1');
});

test('TikTok: sign-in, video by link, photo post, no comments, errors', async () => {
  let f = fake([
    ['POST', '/v2/oauth/token/', 200, { access_token: 'act.1', expires_in: 86400, open_id: 'open-1', refresh_expires_in: 31536000, refresh_token: 'rft.1', scope: 'user.info.basic,video.publish', token_type: 'Bearer' }],
    ['GET', '/v2/user/info/', 200, { data: { user: { open_id: 'open-1', display_name: 'Cafe Nour', username: 'cafenour' } }, error: { code: 'ok', message: '', log_id: 'L1' } }]
  ]);
  const found = await net.finishSignIn('tiktok', { client_id: 'TTKEY', client_secret: 'S' }, 'CODE', REDIRECT, f);
  assert.deepEqual([found[0].platform, found[0].external_id, found[0].handle, found[0].profile_url], ['tiktok', 'open-1', '@cafenour', 'https://www.tiktok.com/@cafenour']);
  assert.equal(found[0].tokens.refresh_token, 'rft.1');
  assert.match(f.calls[0].body, /client_key=TTKEY/);

  const conn = { network: 'tiktok', platform: 'tiktok', external_id: 'open-1', tokens: { access_token: 'act.1', refresh_token: 'rft.1' } };
  f = fake([['POST', '/post/publish/video/init/', 200, { data: { publish_id: 'v_pub_url~v2.123' }, error: { code: 'ok', message: '', log_id: 'L2' } }]]);
  const p = await net.publish(conn, { body: 'Soup season #food', link_url: 'https://media.cafe.example/soup.mp4' }, f);
  assert.deepEqual(p, { external_id: 'v_pub_url~v2.123', url: null });
  const sent = JSON.parse(f.calls[0].body);
  assert.deepEqual(sent.source_info, { source: 'PULL_FROM_URL', video_url: 'https://media.cafe.example/soup.mp4' });
  assert.equal(sent.post_info.privacy_level, 'SELF_ONLY');
  assert.equal(f.calls[0].headers.Authorization, 'Bearer act.1');

  f = fake([['POST', '/post/publish/content/init/', 200, { data: { publish_id: 'p_pub_url~v2.9' }, error: { code: 'ok' } }]]);
  const photo = await net.publish(conn, { body: 'New mugs', image_url: 'https://x.supabase.co/m.jpg' }, f);
  assert.equal(photo.external_id, 'p_pub_url~v2.9');
  assert.equal(JSON.parse(f.calls[0].body).media_type, 'PHOTO');

  await assert.rejects(net.publish(conn, { body: 'Nothing to show' }, fake([])), /video or an image/);
  await assert.rejects(net.publish(conn, { body: 'x', link_url: 'https://a.example/v.mp4' }, fake([['POST', 'video/init', 403, { data: {}, error: { code: 'url_ownership_unverified', message: 'Please verify domain' } }]])), /verified/);
  await assert.rejects(net.publish(conn, { body: 'x', link_url: 'https://a.example/v.mp4' }, fake([['POST', 'video/init', 401, { data: {}, error: { code: 'access_token_invalid', message: 'The access token is invalid or not found in the request.' } }]])), (e) => e.reconnect);
  await assert.rejects(net.publish(conn, { body: 'x', link_url: 'https://a.example/v.mp4' }, fake([['POST', 'video/init', 429, { data: {}, error: { code: 'rate_limit_exceeded', message: 'slow down' } }]])), (e) => e.retry);
  await assert.rejects(net.publish(conn, { body: 'x', link_url: 'https://a.example/v.mp4' }, fake([['POST', 'video/init', 403, { data: {}, error: { code: 'unaudited_client_can_only_post_to_private_accounts', message: '' } }]])), /private/);

  assert.deepEqual(await net.fetchComments(conn, [{ external_post_id: 'v_pub_url~v2.123' }], null, fake([])), []);
  await assert.rejects(net.reply(conn, { comment_id: '1', parent_id: null }, 'Thanks', fake([])), /doesn’t let apps answer/);

  const soon = { ...conn, client_id: 'TTKEY', client_secret: 'S', expires_at: new Date(Date.now() + 60000).toISOString() };
  f = fake([['POST', '/v2/oauth/token/', 200, { access_token: 'act.2', expires_in: 86400, refresh_token: 'rft.2', open_id: 'open-1' }]]);
  const next = await net.refreshIfNeeded(soon, f);
  assert.deepEqual([next.tokens.access_token, next.tokens.refresh_token], ['act.2', 'rft.2']);
  assert.match(f.calls[0].body, /grant_type=refresh_token/);
});

test('YouTube: sign-in lists channels, upload copies the video, comments and replies', async () => {
  let f = fake([
    ['POST', 'oauth2.googleapis.com/token', 200, { access_token: 'ya29.A', expires_in: 3599, refresh_token: '1//R', scope: 'https://www.googleapis.com/auth/youtube.upload', token_type: 'Bearer' }],
    ['GET', '/youtube/v3/channels', 200, { kind: 'youtube#channelListResponse', items: [{ kind: 'youtube#channel', id: 'UC_cafe', snippet: { title: 'Cafe Nour TV', customUrl: '@cafenourtv' } }] }]
  ]);
  const found = await net.finishSignIn('google', { client_id: 'G', client_secret: 'S' }, 'CODE', REDIRECT, f);
  assert.deepEqual([found[0].platform, found[0].external_id, found[0].handle, found[0].profile_url], ['youtube', 'UC_cafe', 'Cafe Nour TV', 'https://www.youtube.com/@cafenourtv']);
  assert.equal(found[0].tokens.refresh_token, '1//R');

  const conn = { network: 'google', platform: 'youtube', external_id: 'UC_cafe', tokens: { access_token: 'ya29.A', refresh_token: '1//R' } };
  const bytes = new Uint8Array([0, 0, 0, 24, 102, 116, 121, 112]);
  const session = 'https://www.googleapis.com/upload/youtube/v3/videos?uploadType=resumable&upload_id=XYZ';
  f = fake([
    ['GET', 'media.cafe.example/clip.mp4', 200, bytes, { 'content-type': 'video/mp4', 'content-length': String(bytes.length) }],
    ['POST', 'upload/youtube/v3/videos?uploadType=resumable', 200, {}, { location: session }],
    ['PUT', 'upload_id=XYZ', 200, { kind: 'youtube#video', id: 'dQw4w9WgXcQ', status: { uploadStatus: 'uploaded', privacyStatus: 'private' } }]
  ]);
  const p = await net.publish(conn, { body: 'How we make soup\nFull recipe below', title: 'Soup', link_url: 'https://media.cafe.example/clip.mp4' }, f);
  assert.deepEqual(p, { external_id: 'dQw4w9WgXcQ', url: 'https://www.youtube.com/watch?v=dQw4w9WgXcQ' });
  const meta = JSON.parse(f.calls[1].body);
  assert.equal(meta.snippet.title, 'Soup');
  assert.equal(f.calls[1].headers['X-Upload-Content-Length'], '8');
  assert.equal(f.calls[2].method, 'PUT');

  await assert.rejects(net.publish(conn, { body: 'No video' }, fake([])), /needs a video/);
  await assert.rejects(net.publish(conn, { body: 'x', link_url: 'https://169.254.169.254/latest' }, fake([])), /needs a video/);
  await assert.rejects(net.publish(conn, { body: 'x', link_url: 'https://media.cafe.example/big.mp4' },
    fake([['GET', 'big.mp4', 200, new Uint8Array(1), { 'content-length': String(60 * 1024 * 1024) }]])), /over 50 MB/);
  await assert.rejects(net.publish(conn, { body: 'x', link_url: 'https://media.cafe.example/clip.mp4' }, fake([
    ['GET', 'clip.mp4', 200, bytes, { 'content-type': 'video/mp4' }],
    ['POST', 'uploadType=resumable', 403, { error: { code: 403, message: 'The request cannot be completed because you have exceeded your quota.', errors: [{ reason: 'quotaExceeded', domain: 'youtube.quota' }] } }]
  ])), (e) => e.retry);

  f = fake([['GET', '/youtube/v3/commentThreads', 200, { items: [
    { id: 'Ugw1', snippet: { videoId: 'dQw4w9WgXcQ', topLevelComment: { id: 'Ugw1', snippet: { authorDisplayName: 'Ana Lima', authorChannelId: { value: 'UC_ana' }, textOriginal: 'Recipe please!', publishedAt: '2026-11-11T09:00:00Z' } } } },
    { id: 'Ugw2', snippet: { videoId: 'dQw4w9WgXcQ', topLevelComment: { id: 'Ugw2', snippet: { authorDisplayName: 'Cafe Nour TV', authorChannelId: { value: 'UC_cafe' }, textOriginal: 'Pinned', publishedAt: '2026-11-11T09:05:00Z' } } } }
  ] }]]);
  const cs = await net.fetchComments(conn, [{ external_post_id: 'dQw4w9WgXcQ' }], null, f);
  assert.equal(cs.length, 1);
  assert.deepEqual([cs[0].external_id, cs[0].author, cs[0].body], ['Ugw1', 'Ana Lima', 'Recipe please!']);
  assert.match(f.calls[0].url, /videoId=dQw4w9WgXcQ/);

  f = fake([['POST', '/youtube/v3/comments', 200, { kind: 'youtube#comment', id: 'Ugw1.reply1' }]]);
  assert.equal(await net.reply(conn, { comment_id: 'Ugw1', parent_id: 'dQw4w9WgXcQ' }, 'In the description', f), 'Ugw1.reply1');
  assert.equal(JSON.parse(f.calls[0].body).snippet.parentId, 'Ugw1');

  await assert.rejects(net.fetchComments(conn, [{ external_post_id: 'v' }], null, fake([['GET', 'commentThreads', 401, { error: { code: 401, message: 'Invalid Credentials', errors: [{ reason: 'authError' }] } }]])), (e) => e.reconnect);

  const soon = { ...conn, client_id: 'G', client_secret: 'S', expires_at: new Date(Date.now() + 60000).toISOString() };
  f = fake([['POST', 'oauth2.googleapis.com/token', 200, { access_token: 'ya29.B', expires_in: 3599 }]]);
  const next = await net.refreshIfNeeded(soon, f);
  assert.deepEqual([next.tokens.access_token, next.tokens.refresh_token], ['ya29.B', '1//R']);
  f = fake([['POST', 'oauth2.googleapis.com/token', 400, { error: 'invalid_grant', error_description: 'Token has been expired or revoked.' }]]);
  await assert.rejects(net.refreshIfNeeded(soon, f), (e) => e.reconnect);
});

test('Pinterest: each board is an account, pins need an image, no comments', async () => {
  let f = fake([
    ['POST', '/v5/oauth/token', 200, { access_token: 'pina_A', refresh_token: 'pinr_R', response_type: 'authorization_code', token_type: 'bearer', expires_in: 2592000, refresh_token_expires_in: 31536000, scope: 'boards:read pins:write' }],
    ['GET', '/v5/user_account', 200, { account_type: 'BUSINESS', username: 'cafenour', profile_image: 'https://i.pinimg.com/a.jpg', website_url: 'https://cafe.example' }],
    ['GET', '/v5/boards', 200, { items: [{ id: '549755885175', name: 'Recipes', privacy: 'PUBLIC' }, { id: '549755885176', name: 'Interiors', privacy: 'PUBLIC' }], bookmark: null }]
  ]);
  const found = await net.finishSignIn('pinterest', { client_id: '1484', client_secret: 'S' }, 'CODE', REDIRECT, f);
  assert.deepEqual(found.map((a) => [a.platform, a.external_id, a.handle]), [['pinterest', '549755885175', 'cafenour / Recipes'], ['pinterest', '549755885176', 'cafenour / Interiors']]);
  assert.match(f.calls[0].headers.Authorization, /^Basic /);
  assert.match(f.calls[0].body, /grant_type=authorization_code/);

  const conn = { network: 'pinterest', platform: 'pinterest', external_id: '549755885175', tokens: { access_token: 'pina_A', refresh_token: 'pinr_R' }, client_id: '1484', client_secret: 'S' };
  await assert.rejects(net.publish(conn, { body: 'No image' }, fake([])), /need an image/);
  f = fake([['POST', '/v5/pins', 201, { id: '813744226420795884', board_id: '549755885175', created_at: '2026-11-11T09:00:00' }]]);
  const p = await net.publish(conn, { body: 'Soup recipe', title: 'Winter soup', link_url: 'https://cafe.example/soup', image_url: 'https://x.supabase.co/soup.jpg' }, f);
  assert.deepEqual(p, { external_id: '813744226420795884', url: 'https://www.pinterest.com/pin/813744226420795884/' });
  const sent = JSON.parse(f.calls[0].body);
  assert.deepEqual([sent.board_id, sent.title, sent.link, sent.media_source.source_type], ['549755885175', 'Winter soup', 'https://cafe.example/soup', 'image_url']);
  await assert.rejects(net.publish(conn, { body: 'x', image_url: 'https://x.supabase.co/a.jpg' }, fake([['POST', '/v5/pins', 401, { code: 2, message: 'Authentication failed.' }]])), (e) => e.reconnect);
  await assert.rejects(net.publish(conn, { body: 'x', image_url: 'https://x.supabase.co/a.jpg' }, fake([['POST', '/v5/pins', 429, { code: 8, message: 'Too many requests' }]])), (e) => e.retry);

  assert.deepEqual(await net.fetchComments(conn, [{ external_post_id: '813744226420795884' }], null, fake([])), []);
  await assert.rejects(net.reply(conn, { comment_id: '1', parent_id: null }, 'Thanks', fake([])), /Pinterest doesn’t let apps answer/);

  const soon = { ...conn, expires_at: new Date(Date.now() + 60000).toISOString() };
  f = fake([['POST', '/v5/oauth/token', 200, { access_token: 'pina_B', expires_in: 2592000 }]]);
  const next = await net.refreshIfNeeded(soon, f);
  assert.deepEqual([next.tokens.access_token, next.tokens.refresh_token], ['pina_B', 'pinr_R']);
  assert.match(f.calls[0].headers.Authorization, /^Basic /);
});

test('isPublicHttps keeps the server from fetching internal addresses', () => {
  assert.equal(net.isPublicHttps('https://media.cafe.example/a.mp4'), true);
  for (const bad of ['http://media.cafe.example/a.mp4', 'https://localhost/a', 'https://10.0.0.1/a', 'https://[::1]/a', 'https://metadata.google.internal/x',
    'https://user:pw@cafe.example/a', 'https://cafe.example:8443/a', 'https://intranet/a', 'not a link']) {
    assert.equal(net.isPublicHttps(bad), false, bad);
  }
});
