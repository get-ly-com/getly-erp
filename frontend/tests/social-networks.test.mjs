// Run: node --test tests/social-networks.test.mjs (from frontend/)
// Checks the social network adapters (lib/socialNetworks.ts) against sample responses shaped
// like the examples in each network's API reference. No network is called. Passing here does
// NOT mean real publishing works: that still needs a test with a real account.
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
const file = join(mkdtempSync(join(tmpdir(), 'social-')), 'socialNetworks.mjs');
writeFileSync(file, out);
const net = await import(pathToFileURL(file).href);

// A fake fetch: each route is [method, url substring, status, body, headers]
function fake(routes) {
  const calls = [];
  const f = async (url, init = {}) => {
    const method = init.method || 'GET';
    calls.push({ url: String(url), method, body: init.body, headers: init.headers });
    const r = routes.find(([m, part]) => m === method && String(url).includes(part));
    if (!r) throw new Error(`No sample for ${method} ${url}`);
    const [, , status, body, headers = {}] = r;
    return new Response(JSON.stringify(body), { status, headers });
  };
  f.calls = calls;
  return f;
}

test('Meta sign-in lists Pages and the linked Instagram account', async () => {
  const f = fake([
    ['GET', 'fb_exchange_token', 200, { access_token: 'LONG', token_type: 'bearer', expires_in: 5183944 }],
    ['GET', 'oauth/access_token', 200, { access_token: 'SHORT', token_type: 'bearer', expires_in: 5400 }],
    ['GET', 'me/accounts', 200, { data: [{ id: '1000', name: 'Cafe Nour', link: 'https://www.facebook.com/cafenour', access_token: 'PAGE_TOKEN',
      instagram_business_account: { id: '1784', username: 'cafenour' } }], paging: {} }]
  ]);
  const found = await net.finishSignIn('meta', { client_id: 'APP', client_secret: 'SECRET' }, 'CODE', 'https://app.get-ly.com/saas/social/connected', f);
  assert.equal(found.length, 2);
  assert.deepEqual(found.map((a) => [a.platform, a.external_id, a.handle]), [['facebook', '1000', 'Cafe Nour'], ['instagram', '1784', '@cafenour']]);
  assert.equal(found[1].tokens.access_token, 'PAGE_TOKEN');
  assert.ok(f.calls[0].url.includes('redirect_uri=https%3A%2F%2Fapp.get-ly.com'));
});

test('Facebook text, photo and Instagram publishing', async () => {
  const conn = { network: 'meta', platform: 'facebook', external_id: '1000', tokens: { access_token: 'PAGE_TOKEN' } };
  let f = fake([['POST', '1000/feed', 200, { id: '1000_555' }]]);
  let r = await net.publish(conn, { body: 'Hello', link_url: 'https://example.com' }, f);
  assert.equal(r.external_id, '1000_555');
  assert.match(f.calls[0].body, /message=Hello/);
  assert.match(f.calls[0].body, /link=https/);

  f = fake([['POST', '1000/photos', 200, { id: '777', post_id: '1000_777' }]]);
  r = await net.publish(conn, { body: 'Pic', image_url: 'https://x.supabase.co/a.jpg' }, f);
  assert.equal(r.external_id, '1000_777');

  const ig = { network: 'meta', platform: 'instagram', external_id: '1784', tokens: { access_token: 'PAGE_TOKEN' } };
  await assert.rejects(net.publish(ig, { body: 'No picture' }, fake([])), /need a picture/);
  f = fake([
    ['POST', '1784/media_publish', 200, { id: '1790' }],
    ['POST', '1784/media', 200, { id: 'CONTAINER' }],
    ['GET', '/1790', 200, { permalink: 'https://www.instagram.com/p/abc/', id: '1790' }]
  ]);
  r = await net.publish(ig, { body: 'Cap', image_url: 'https://x.supabase.co/a.jpg' }, f);
  assert.deepEqual(r, { external_id: '1790', url: 'https://www.instagram.com/p/abc/' });
  assert.match(f.calls[1].body, /creation_id=CONTAINER/);
});

test('Meta errors: expired token asks for reconnect, rate limit retries', async () => {
  const conn = { network: 'meta', platform: 'facebook', external_id: '1000', tokens: { access_token: 'T' } };
  const expired = fake([['POST', 'feed', 400, { error: { message: 'Error validating access token: Session has expired', type: 'OAuthException', code: 190, error_subcode: 463 } }]]);
  await assert.rejects(net.publish(conn, { body: 'x' }, expired), (e) => e.reconnect === true && !e.retry);
  const limited = fake([['POST', 'feed', 400, { error: { message: 'Application request limit reached', type: 'OAuthException', code: 4 } }]]);
  await assert.rejects(net.publish(conn, { body: 'x' }, limited), (e) => e.retry === true && !e.reconnect);
});

test('Facebook and Instagram comments, skipping the Page itself', async () => {
  const fb = { network: 'meta', platform: 'facebook', external_id: '1000', tokens: { access_token: 'T' } };
  const f = fake([['GET', '1000_555/comments', 200, { data: [
    { id: '555_1', from: { id: '42', name: 'Ana Lima' }, message: 'Open on Sunday?', created_time: '2026-11-11T09:00:00+0000', permalink_url: 'https://www.facebook.com/1000_555?comment_id=1' },
    { id: '555_2', from: { id: '1000', name: 'Cafe Nour' }, message: 'Yes!', created_time: '2026-11-11T09:05:00+0000' }
  ] }]]);
  const c = await net.fetchComments(fb, [{ external_post_id: '1000_555' }], null, f);
  assert.equal(c.length, 1);
  assert.deepEqual([c[0].external_id, c[0].author, c[0].parent_external_id], ['555_1', 'Ana Lima', '1000_555']);

  const ig = { network: 'meta', platform: 'instagram', external_id: '1784', tokens: { access_token: 'T' } };
  const g = fake([['GET', '1790/comments', 200, { data: [{ id: '1801', text: 'Love it', username: 'bo', timestamp: '2026-11-11T10:00:00+0000' }] }]]);
  const d = await net.fetchComments(ig, [{ external_post_id: '1790', url: 'https://www.instagram.com/p/abc/' }], null, g);
  assert.deepEqual([d[0].author, d[0].body, d[0].url], ['@bo', 'Love it', 'https://www.instagram.com/p/abc/']);
});

test('Replies go to the right Graph edge', async () => {
  let f = fake([['POST', '555_1/comments', 200, { id: '555_9' }]]);
  assert.equal(await net.reply({ network: 'meta', platform: 'facebook', external_id: '1000', tokens: { access_token: 'T' } }, { comment_id: '555_1', parent_id: '1000_555' }, 'Yes, 9 to 5', f), '555_9');
  f = fake([['POST', '1801/replies', 200, { id: '1802' }]]);
  assert.equal(await net.reply({ network: 'meta', platform: 'instagram', external_id: '1784', tokens: { access_token: 'T' } }, { comment_id: '1801', parent_id: '1790' }, 'Thanks!', f), '1802');
});

test('LinkedIn: sign-in, publish (id from x-restli-id), comments, reply', async () => {
  let f = fake([
    ['POST', 'oauth/v2/accessToken', 200, { access_token: 'LI', expires_in: 5184000, refresh_token: 'LIR', refresh_token_expires_in: 31536000 }],
    ['GET', 'organizationAcls', 200, { elements: [{ organization: 'urn:li:organization:2414183', role: 'ADMINISTRATOR', state: 'APPROVED' }] }],
    ['GET', 'organizations/2414183', 200, { id: 2414183, localizedName: 'Cafe Nour Ltd', vanityName: 'cafe-nour' }]
  ]);
  const found = await net.finishSignIn('linkedin', { client_id: 'C', client_secret: 'S' }, 'CODE', 'https://app.get-ly.com/saas/social/connected', f);
  assert.deepEqual([found[0].external_id, found[0].handle, found[0].profile_url], ['urn:li:organization:2414183', 'Cafe Nour Ltd', 'https://www.linkedin.com/company/cafe-nour']);
  assert.equal(f.calls[1].headers['LinkedIn-Version'], net.LI_VERSION);

  const conn = { network: 'linkedin', platform: 'linkedin', external_id: 'urn:li:organization:2414183', tokens: { access_token: 'LI' } };
  f = fake([['POST', '/rest/posts', 201, {}, { 'x-restli-id': 'urn:li:share:7000' }]]);
  const p = await net.publish(conn, { body: 'New menu (autumn) #food', link_url: 'https://cafe.example' }, f);
  assert.equal(p.external_id, 'urn:li:share:7000');
  const sent = JSON.parse(f.calls[0].body);
  assert.equal(sent.commentary, 'New menu \\(autumn\\) \\#food');
  assert.equal(sent.content.article.source, 'https://cafe.example');

  f = fake([['GET', 'socialActions/urn%3Ali%3Ashare%3A7000/comments', 200, { elements: [
    { commentUrn: 'urn:li:comment:(urn:li:activity:7000,9001)', actor: 'urn:li:person:abc', message: { text: 'Great!' }, created: { time: 1762851600000 } },
    { commentUrn: 'urn:li:comment:(urn:li:activity:7000,9002)', actor: 'urn:li:organization:2414183', message: { text: 'Thanks' }, created: { time: 1762851700000 } }
  ] }]]);
  const cs = await net.fetchComments(conn, [{ external_post_id: 'urn:li:share:7000' }], null, f);
  assert.equal(cs.length, 1);
  assert.equal(cs[0].author, 'LinkedIn member');

  f = fake([['POST', 'socialActions/urn%3Ali%3Ashare%3A7000/comments', 201, {}, { 'x-restli-id': 'urn:li:comment:(urn:li:activity:7000,9010)' }]]);
  const id = await net.reply(conn, { comment_id: cs[0].external_id, parent_id: 'urn:li:share:7000' }, 'Thank you', f);
  assert.match(id, /9010/);
  assert.equal(JSON.parse(f.calls[0].body).parentComment, cs[0].external_id);

  await assert.rejects(net.publish(conn, { body: 'x' }, fake([['POST', '/rest/posts', 401, { message: 'Expired token', serviceErrorCode: 65601, status: 401 }]])), (e) => e.reconnect);
});

test('X: PKCE sign-in, post, reply, mentions need a paid tier, refresh', async () => {
  const url = new URL(net.authorizeUrl('x', { client_id: 'XC', code_challenge: 'CHAL' }, 'x.state1', 'https://app.get-ly.com/saas/social/connected'));
  assert.equal(url.searchParams.get('code_challenge_method'), 'S256');
  assert.equal(url.searchParams.get('scope'), 'tweet.read tweet.write users.read offline.access');

  let f = fake([
    ['POST', 'oauth2/token', 200, { token_type: 'bearer', expires_in: 7200, access_token: 'XA', scope: 'tweet.read tweet.write users.read offline.access', refresh_token: 'XR' }],
    ['GET', 'users/me', 200, { data: { id: '2244994945', name: 'Cafe Nour', username: 'cafenour' } }]
  ]);
  const found = await net.finishSignIn('x', { client_id: 'XC', client_secret: 'XS', verifier: 'VER' }, 'CODE', 'https://app.get-ly.com/saas/social/connected', f);
  assert.deepEqual([found[0].external_id, found[0].handle, found[0].tokens.refresh_token], ['2244994945', '@cafenour', 'XR']);
  assert.match(f.calls[0].body, /code_verifier=VER/);
  assert.match(f.calls[0].headers.Authorization, /^Basic /);

  const conn = { network: 'x', platform: 'x', external_id: '2244994945', tokens: { access_token: 'XA', refresh_token: 'XR', username: 'cafenour' }, client_id: 'XC', client_secret: 'XS' };
  f = fake([['POST', '/2/tweets', 201, { data: { id: '1445880548472328192', text: 'Hello' } }]]);
  const p = await net.publish(conn, { body: 'Hello', link_url: 'https://cafe.example' }, f);
  assert.equal(p.url, 'https://x.com/cafenour/status/1445880548472328192');
  assert.equal(JSON.parse(f.calls[0].body).text, 'Hello\n\nhttps://cafe.example');

  f = fake([['POST', '/2/tweets', 201, { data: { id: '99', text: 'Thanks' } }]]);
  assert.equal(await net.reply(conn, { comment_id: '88', parent_id: null }, 'Thanks', f), '99');
  assert.equal(JSON.parse(f.calls[0].body).reply.in_reply_to_tweet_id, '88');

  f = fake([['GET', '/mentions', 403, { client_id: '1', detail: 'When authenticating requests to the Twitter API v2 endpoints, you must use keys and tokens from a Twitter developer App that is attached to a Project.', reason: 'client-not-enrolled', title: 'Client Forbidden', type: 'https://api.twitter.com/2/problems/client-forbidden' }]]);
  await assert.rejects(net.fetchComments(conn, [], null, f), (e) => /Basic tier/.test(e.message) && !e.reconnect);

  f = fake([['GET', '/mentions', 200, { data: [{ id: '501', text: '@cafenour open late?', author_id: '7', conversation_id: '500', created_at: '2026-11-11T10:00:00.000Z' }], includes: { users: [{ id: '7', username: 'ana', name: 'Ana' }] } }]]);
  const m = await net.fetchComments(conn, [], null, f);
  assert.deepEqual([m[0].kind, m[0].author, m[0].url], ['mention', '@ana', 'https://x.com/ana/status/501']);

  const soon = { ...conn, expires_at: new Date(Date.now() + 60000).toISOString() };
  f = fake([['POST', 'oauth2/token', 200, { token_type: 'bearer', expires_in: 7200, access_token: 'XA2', refresh_token: 'XR2' }]]);
  const next = await net.refreshIfNeeded(soon, f);
  assert.equal(next.tokens.access_token, 'XA2');
  assert.match(f.calls[0].body, /grant_type=refresh_token/);
  f = fake([['POST', 'oauth2/token', 400, { error: 'invalid_request', error_description: 'Value passed for the token was invalid.' }]]);
  await assert.rejects(net.refreshIfNeeded(soon, f), (e) => e.reconnect);
  assert.equal(await net.refreshIfNeeded({ ...conn, expires_at: new Date(Date.now() + 3600000).toISOString() }, fake([])), null);
});
