// Run: npm test, or node --import ./tests/_alias.mjs --test tests/social-key-networks.test.mts
// Bluesky, Mastodon, Telegram, Discord and Slack against sample answers shaped like each network's API
// reference. No network is called, so this does NOT prove real posting works: that needs a real account.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import * as net from '@/lib/socialDispatch';
import { bskyFacets, mastodonServer } from '@/lib/socialKeyNetworks';
import { publicFetch } from '@/lib/socialFetch';
import { isFeed, readFeed } from '@/lib/socialFeed';
import { finalText, textProblem } from '@/lib/socialText';

type Route = [method: string, part: string, status: number, body: any, headers?: Record<string, string>];
function fake(routes: Route[]) {
  const calls: { url: string; method: string; body: any; headers: any }[] = [];
  const f: any = async (url: any, init: any = {}) => {
    const method = init.method || 'GET';
    const body = typeof init.body === 'string' ? JSON.parse(init.body) : init.body;
    calls.push({ url: String(url), method, body, headers: init.headers });
    const r = routes.find(([m, part]) => m === method && String(url).includes(part));
    if (!r) throw new Error(`No sample for ${method} ${url}`);
    return new Response(typeof r[3] === 'string' || r[3] instanceof Uint8Array ? r[3] : JSON.stringify(r[3]), { status: r[2], headers: r[4] });
  };
  return { f, calls };
}
const none = fake([]);
const POST = { body: 'Open day on Friday #news', link_url: 'https://shop.example/open', image_url: null, title: 'Open day' };
const PIC = 'https://files.example/pic.png';
const bsky = { network: 'bluesky', platform: 'bluesky', external_id: 'did:plc:me', tokens: { access_token: 'JWT', app_password: 'aaaa-bbbb-cccc-dddd', username: 'shop.example' }, expires_at: new Date(Date.now() + 3600000).toISOString() };
const masto = { network: 'mastodon', platform: 'mastodon', external_id: 'm.example/1', tokens: { access_token: 'MTOKEN', server: 'https://m.example' } };
const tele = { network: 'telegram', platform: 'telegram', external_id: '-100123', tokens: { access_token: '12345678:TT', username: 'shopnews' } };
const HOOK = `https://discord.com/api/webhooks/123456789012345678/${'a'.repeat(68)}`;
const disc = { network: 'discord', platform: 'discord', external_id: '123456789012345678', tokens: { access_token: HOOK, guild_id: '9', channel_id: '8' } };
const SLACK = 'https://hooks.slack.com/services/T0000000/B0000000/abcdefghijklmnopqrstuvwx';
const slack = { network: 'slack', platform: 'slack', external_id: 'T0000000/B0000000', tokens: { access_token: SLACK } };

test('an unknown network is refused and nothing is sent', () => {
  const { f, calls } = fake([]);
  assert.throws(() => net.publish({ ...bsky, network: 'threads', platform: 'threads' }, POST, null, f), /doesn’t know that network/);
  assert.throws(() => net.publish({ ...bsky, platform: 'x' }, POST, null, f), /doesn’t know that network/);
  assert.equal(calls.length, 0);
});

test('bluesky posts words with a link card and a working hashtag', async () => {
  const { f, calls } = fake([['POST', 'createRecord', 200, { uri: 'at://did:plc:me/app.bsky.feed.post/3k', cid: 'bafy' }]]);
  const out = await net.publish(bsky, POST, null, f);
  assert.deepEqual(out, { external_id: 'at://did:plc:me/app.bsky.feed.post/3k bafy', url: 'https://bsky.app/profile/shop.example/post/3k' });
  const { record, repo } = calls[0].body;
  assert.equal(repo, 'did:plc:me');
  assert.equal(record.text, POST.body);
  assert.equal(record.embed.external.uri, POST.link_url);
  assert.equal(record.facets[0].features[0].tag, 'news');
  assert.equal(calls[0].headers.Authorization, 'Bearer JWT');
});

test('bluesky counts places in bytes, not letters', () => {
  const text = 'Café 🎉 https://a.example/x. #été';
  const [link, tag] = bskyFacets(text);
  const cut = (x: any) => Buffer.from(text).subarray(x.index.byteStart, x.index.byteEnd).toString();
  assert.equal(cut(link), 'https://a.example/x');
  assert.equal(cut(tag), '#été');
});

test('bluesky uploads a picture, and refuses one that is too big', async () => {
  const ok = fake([['GET', 'pic.png', 200, new Uint8Array(10), { 'content-type': 'image/png' }], ['POST', 'uploadBlob', 200, { blob: { ref: 1 } }], ['POST', 'createRecord', 200, { uri: 'at://a/b/c', cid: 'd' }]]);
  await net.publish(bsky, { ...POST, image_url: PIC }, null, ok.f);
  assert.deepEqual(ok.calls[2].body.record.embed.images[0].image, { ref: 1 });
  assert.match(ok.calls[2].body.record.text, /shop\.example\/open$/); // no card beside a picture, so the link is in the words
  const big = fake([['GET', 'pic.png', 200, new Uint8Array(1_000_001)]]);
  await assert.rejects(net.publish(bsky, { ...POST, image_url: PIC }, null, big.f), /too big/);
});

test('bluesky signs in again when the session is about to end, and asks to reconnect when refused', async () => {
  assert.equal(await net.refreshIfNeeded(bsky, none.f), null);
  const old = { ...bsky, expires_at: new Date().toISOString() };
  const { f, calls } = fake([['POST', 'createSession', 200, { accessJwt: 'NEW', did: 'did:plc:me', handle: 'shop.example' }]]);
  const next = await net.refreshIfNeeded(old, f);
  assert.equal(next!.tokens.access_token, 'NEW');
  assert.equal(next!.tokens.app_password, 'aaaa-bbbb-cccc-dddd');
  assert.equal(calls[0].body.identifier, 'did:plc:me');
  await assert.rejects(net.refreshIfNeeded(old, fake([['POST', 'createSession', 401, { error: 'AuthenticationRequired' }]]).f), (e: any) => e.reconnect === true);
});

test('bluesky threads name the first post and the one before', async () => {
  const { f, calls } = fake([['POST', 'createRecord', 200, { uri: 'at://a/b/3', cid: 'c3' }]]);
  assert.equal(await net.followUp(bsky, { root_id: 'at://a/b/1 c1', parent_id: 'at://a/b/2 c2' }, 'More', 'k', f), 'at://a/b/3 c3');
  assert.deepEqual(calls[0].body.record.reply, { root: { uri: 'at://a/b/1', cid: 'c1' }, parent: { uri: 'at://a/b/2', cid: 'c2' } });
});

test('bluesky replies and results come back', async () => {
  const { f } = fake([
    ['GET', 'listNotifications', 200, { notifications: [
      { uri: 'at://z/p/9', cid: 'c9', reason: 'reply', indexedAt: new Date().toISOString(), author: { did: 'did:z', handle: 'zoe.example' }, record: { text: 'Nice', reply: { root: { uri: 'at://a/b/1', cid: 'c1' }, parent: { uri: 'at://a/b/1', cid: 'c1' } } } },
      { uri: 'at://z/l/1', cid: 'c', reason: 'like', author: { handle: 'zoe.example' }, record: {} }] }],
    ['GET', 'getPosts', 200, { posts: [{ uri: 'at://a/b/1', likeCount: 4, replyCount: 1, repostCount: 2, quoteCount: 1 }] }]]);
  const [c, ...rest] = await net.fetchComments(bsky, [], null, f);
  assert.equal(rest.length, 0);
  assert.equal(c.parent_external_id, 'at://a/b/1 c1');
  assert.equal(c.author, '@zoe.example');
  assert.deepEqual(await net.fetchStats(bsky, ['at://a/b/1 c1'], f), [{ external_post_id: 'at://a/b/1 c1', likes: 4, comments: 1, shares: 3 }]);
});

test('mastodon only talks to its server through the checked connection, with a key against double posts', async () => {
  const own = fake([['GET', 'pic.png', 200, new Uint8Array(5), { 'content-type': 'image/png' }]]);
  const typed = fake([['POST', '/api/v2/media', 202, { id: '77' }], ['POST', '/api/v1/statuses', 200, { id: '5', url: 'https://m.example/@shop/5' }]]);
  const out = await net.publish(masto, { ...POST, image_url: PIC }, 'target-1', own.f, typed.f);
  assert.deepEqual(out, { external_id: '5', url: 'https://m.example/@shop/5' });
  assert.equal(own.calls.length, 1); // only our own picture
  assert.equal(typed.calls[1].headers['Idempotency-Key'], 'target-1');
  assert.deepEqual(typed.calls[1].body.media_ids, ['77']);
});

test('mastodon answers name the person and stay as private as the comment', async () => {
  const typed = fake([['GET', '/api/v1/statuses/8', 200, { id: '8', visibility: 'direct', account: { acct: 'zoe@b.example' } }], ['POST', '/api/v1/statuses', 200, { id: '9' }]]);
  assert.equal(await net.reply(masto, { comment_id: '8', parent_id: null }, 'Thank you', none.f, typed.f), '9');
  assert.equal(typed.calls[1].body.status, '@zoe@b.example Thank you');
  assert.equal(typed.calls[1].body.visibility, 'direct');
});

test('mastodon mentions become plain words', async () => {
  const typed = fake([['GET', '/notifications', 200, [{ type: 'mention', created_at: new Date().toISOString(), account: { acct: 'zoe' }, status: { id: '3', in_reply_to_id: '5', url: 'https://m.example/3', content: '<p>Hi <b>you</b> &amp; all</p><p>Bye &lt;3</p>' } }]]]);
  const [c] = await net.fetchComments(masto, [{ external_post_id: '5' }], null, none.f, typed.f);
  assert.equal(c.body, 'Hi you & all\n\nBye <3');
  assert.equal(c.kind, 'comment');
});

test('mastodon server names are plain public host names', () => {
  assert.equal(mastodonServer(' https://Mastodon.Social/ '), 'https://mastodon.social');
  for (const bad of ['localhost', '127.0.0.1', 'a.example/path', 'user@a.example', 'a.example:8080', 'http://a.example', '[::1]', '']) assert.throws(() => mastodonServer(bad), /Mastodon server/, bad);
});

test('telegram sends a photo with short words and a preview with long ones', async () => {
  const { f, calls } = fake([['POST', '/sendPhoto', 200, { ok: true, result: { message_id: 4 } }], ['POST', '/sendMessage', 200, { ok: true, result: { message_id: 5 } }]]);
  assert.deepEqual(await net.publish(tele, { ...POST, image_url: PIC }, null, f), { external_id: '4', url: 'https://t.me/shopnews/4' });
  await net.publish(tele, { ...POST, body: 'a'.repeat(2000), image_url: PIC }, null, f);
  assert.equal(calls[1].body.link_preview_options.url, PIC);
});

test('telegram connects only when the bot may post', async () => {
  const fields = { token: `12345678:${'A'.repeat(35)}`, channel: '@shopnews' };
  const room: Route = ['POST', '/getChat', 200, { ok: true, result: { id: -100123, title: 'News', username: 'shopnews', type: 'channel' } }];
  const me: Route = ['POST', '/getMe', 200, { ok: true, result: { id: 1 } }];
  const member = (result: any): Route => ['POST', '/getChatMember', 200, { ok: true, result }];
  const ok = await net.connectKey('telegram', fields, fake([me, member({ status: 'administrator', can_post_messages: true }), room]).f, none.f);
  assert.equal(ok.external_id, '-100123');
  await assert.rejects(net.connectKey('telegram', fields, fake([me, member({ status: 'administrator', can_post_messages: false }), room]).f, none.f), /isn’t allowed to post/);
  await assert.rejects(net.connectKey('telegram', fields, fake([['POST', '/getMe', 401, { ok: false, error_code: 401 }]]).f, none.f), /bot token/);
});

test('discord never pings anyone, and a deleted webhook asks to reconnect', async () => {
  const { f, calls } = fake([['POST', '?wait=true', 200, { id: '55', channel_id: '8' }]]);
  assert.equal((await net.publish(disc, { ...POST, body: '@everyone hi' }, null, f)).url, 'https://discord.com/channels/9/8/55');
  assert.deepEqual(calls[0].body.allowed_mentions, { parse: [] });
  await assert.rejects(net.publish(disc, POST, null, fake([['POST', 'webhooks', 404, { message: 'Unknown Webhook' }]]).f), (e: any) => e.reconnect);
});

test('slack words can’t ping the channel', async () => {
  const { f, calls } = fake([['POST', 'hooks.slack.com', 200, 'ok']]);
  await net.publish(slack, { ...POST, body: '<!channel> sale & more' }, null, f);
  assert.match(calls[0].body.text, /^&lt;!channel&gt; sale &amp; more/);
});

test('slack and discord links are checked without posting, and look-alikes are refused', async () => {
  const { f, calls } = fake([['POST', 'hooks.slack.com', 400, 'no_text'], ['GET', 'webhooks', 200, { id: '123456789012345678', name: 'News', guild_id: '9', channel_id: '8' }]]);
  assert.equal((await net.connectKey('slack', { webhook: SLACK, name: '#news' }, f, none.f)).external_id, 'T0000000/B0000000');
  assert.equal(calls[0].body.text, '');
  assert.equal((await net.connectKey('discord', { webhook: HOOK }, f, none.f)).handle, 'News');
  for (const webhook of ['https://hooks.slack.com.evil.example/services/T0000000/B0000000/abcdefghijklmnopqrstuvwx', `${SLACK}?x=1`, 'http://169.254.169.254/']) {
    await assert.rejects(net.connectKey('slack', { webhook, name: 'a' }, none.f, none.f), /Paste the webhook/);
    await assert.rejects(net.connectKey('discord', { webhook }, none.f, none.f), /Paste the webhook/);
  }
  assert.equal(none.calls.length, 0);
});

test('bluesky refuses a normal password before sending it anywhere', async () => {
  await assert.rejects(net.connectKey('bluesky', { handle: 'shop.example', app_password: 'hunter2hunter2' }, none.f, none.f), /app password/);
  assert.equal(none.calls.length, 0);
});

test('a post whose answer is lost is not sent again, but one that never left is', async () => {
  const lost: any = async () => { throw new DOMException('timed out', 'TimeoutError'); };
  const never: any = async () => { throw Object.assign(new TypeError('fetch failed'), { cause: { code: 'ECONNREFUSED' } }); };
  for (const c of [bsky, tele, disc, slack, { network: 'x', platform: 'x', external_id: '1', tokens: { access_token: 'x' } }]) {
    await assert.rejects(net.publish(c, POST, null, lost), (e: any) => e.retry === false && /may or may not/.test(e.message), c.network);
    await assert.rejects(net.publish(c, POST, null, never), (e: any) => e.retry === true, c.network);
  }
});

test('a server error or a cut-off answer after posting is not sent again', async () => {
  const cut: any = async () => new Response(new ReadableStream({ start(c) { c.error(new TypeError('terminated')); } }), { status: 200 });
  const broken: any = async () => new Response('gateway timeout', { status: 504 });
  for (const c of [bsky, tele, disc, slack, { network: 'x', platform: 'x', external_id: '1', tokens: { access_token: 'x' } }]) {
    for (const f of [cut, broken]) await assert.rejects(net.publish(c, POST, null, f), (e: any) => e.retry === false && /may or may not/.test(e.message), c.network);
  }
  const tiktok = { network: 'tiktok', platform: 'tiktok', external_id: '1', tokens: { access_token: 'x' } };
  await assert.rejects(net.publish(tiktok, { ...POST, link_url: 'https://a.example/v.mp4' }, null, broken), (e: any) => e.retry === false);
  // Mastodon gives the same post back for the same key, so there trying again is safe
  await assert.rejects(net.publish(masto, POST, 'key-1', none.f, broken), (e: any) => e.retry === true);
});

test('a webhook that isn’t Discord’s or Slack’s own address is never called', async () => {
  const { f, calls } = fake([['POST', '', 200, { id: '1' }]]);
  for (const url of ['http://169.254.169.254/latest', 'https://discord.com.evil.example/api/webhooks/1/a', `${HOOK}/../../x`, `${SLACK}@evil.example`]) {
    for (const c of [disc, slack]) {
      await assert.rejects(net.publish({ ...c, tokens: { ...c.tokens, access_token: url } }, POST, null, f), (e: any) => e.reconnect === true);
      await assert.rejects(net.followUp({ ...c, tokens: { ...c.tokens, access_token: url } }, { root_id: '1', parent_id: '1' }, 'x', null, f), (e: any) => e.reconnect === true);
    }
  }
  assert.equal(calls.length, 0);
});

test('an address that can’t be found is known not to have been reached', async () => {
  await assert.rejects(publicFetch()('https://nowhere.invalid/'), (e: any) => (e.cause?.code || e.code) === 'ENOTFOUND');
});

test('text that is too long with its link is stopped before anything is sent', async () => {
  const { f, calls } = fake([]);
  await assert.rejects(net.publish(disc, { ...POST, body: 'a'.repeat(1990) }, null, f), /Discord allows 2,000/);
  assert.equal(calls.length, 0);
  assert.equal(textProblem('x', { body: 'a'.repeat(255), link: `https://a.example/${'b'.repeat(200)}` }), null); // links count as 23 on X
  assert.match(textProblem('x', { body: 'a'.repeat(256), link: 'https://a.example/' })!, /281 with the link/);
  assert.equal(finalText('instagram', { body: 'Hi', link: 'https://a.example' }), 'Hi');
  assert.equal(finalText('telegram', { body: 'See https://a.example', link: 'https://a.example' }), 'See https://a.example');
});

test('follow-ups go under the post on the older networks too', async () => {
  const { f, calls } = fake([['POST', '/comments', 200, { id: 'c1' }], ['POST', '/tweets', 200, { data: { id: 't2' } }], ['POST', '/commentThreads', 200, { id: 'y1' }]]);
  const conn = (network: string, platform: string) => ({ network, platform, external_id: 'me', tokens: { access_token: 'k' } });
  const parse = f; // Facebook sends a form, not JSON
  const formSafe: any = (url: any, init: any) => parse(url, { ...init, body: String(init.body).startsWith('{') ? init.body : undefined });
  assert.equal(await net.followUp(conn('meta', 'facebook'), { root_id: 'p1', parent_id: 'c0' }, 'Hi', null, formSafe), 'c1');
  assert.match(calls[0].url, /p1\/comments/);
  await net.followUp(conn('x', 'x'), { root_id: 't0', parent_id: 't1' }, 'Hi', null, f);
  assert.equal(calls[1].body.reply.in_reply_to_tweet_id, 't1');
  await net.followUp(conn('google', 'youtube'), { root_id: 'v1', parent_id: 'v1' }, 'Hi', null, f);
  assert.equal(calls[2].body.snippet.videoId, 'v1');
  await assert.rejects(net.followUp(conn('tiktok', 'tiktok'), { root_id: '1', parent_id: '1' }, 'Hi', null, f), /TikTok/);
});

test('typed addresses never reach our own network', async () => {
  const f = publicFetch();
  for (const url of ['https://127.0.0.1/', 'https://localhost/', 'https://169.254.169.254/latest', 'https://10.0.0.1/', 'https://[::1]/', 'http://example.com/', 'https://user:pass@example.com/', 'https://example.com:8443/']) await assert.rejects(f(url), undefined, url);
});

test('feeds: RSS and Atom, wrapped or escaped titles, relative links, junk left out', () => {
  const rss = `<?xml version="1.0"?><rss><channel><title>Blog</title>
    <item><title><![CDATA[Tea & <b>cake</b>]]></title><link>https://b.example/1</link><guid>g1</guid></item>
    <item><title>Fish &amp;amp; chips&#8217;</title><link>/2</link></item>
    <item><title>Bad</title><link>javascript:alert(1)</link></item><item><link>https://b.example/4</link></item></channel></rss>`;
  assert.ok(isFeed(rss));
  assert.deepEqual(readFeed(rss, 'https://b.example/feed'), [{ guid: 'g1', title: 'Tea & cake', link: 'https://b.example/1' }, { guid: 'https://b.example/2', title: 'Fish & chips’', link: 'https://b.example/2' }]);
  const atom = `<feed xmlns="http://www.w3.org/2005/Atom"><entry><title type="html">One</title><link rel="edit" href="https://b.example/edit"/><link rel="alternate" href="https://b.example/one?a=1&amp;b=2"/><id>tag:1</id></entry></feed>`;
  assert.deepEqual(readFeed(atom, 'https://b.example/'), [{ guid: 'tag:1', title: 'One', link: 'https://b.example/one?a=1&b=2' }]);
  assert.equal(isFeed('<!doctype html><html></html>'), false);
});
