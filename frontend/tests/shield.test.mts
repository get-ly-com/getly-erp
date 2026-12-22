import { test } from 'node:test';
import assert from 'node:assert/strict';
import { blockHtml, compile, decide, mergeSpans, pageText, parseIp, parseSpan, readAgent, referrerHost, sameplace, spansContain } from '@/lib/shield';
import { companyScope } from '@/lib/shieldScope';
import type { ShieldConfig, ShieldRule, Visit } from '@/lib/shield';

const visit = (over: Partial<Visit> = {}): Visit => ({ ip: '203.0.113.7', country: 'GB', browser: 'Chrome', os: 'Windows', referrer: '', ...over });
const rules = (list: ShieldRule[], over: Partial<ShieldConfig> = {}) => compile({ enabled: true, country_mode: 'block', rules: list, ...over });
const kindOf = (list: ShieldRule[], v: Partial<Visit> = {}, over: Partial<ShieldConfig> = {}) => decide(rules(list, over), visit(v))?.kind ?? null;

test('reads addresses and refuses broken ones', () => {
  assert.deepEqual(parseIp('::ffff:203.0.113.7'), parseIp('203.0.113.7'));
  assert.equal(parseIp('2001:db8::1')?.v, 6);
  for (const bad of ['', '1.2.3', '256.1.1.1', '1::2::3', '1:2:3:4:5:6:7', '1:2:3:4:5:6:7:8:9', 'gggg::1', '1.2.3.4.5']) assert.equal(parseIp(bad), null, bad);
  for (const bad of ['1.2.3.4/33', '1.2.3.4/x', '1.2.3.9-1.2.3.4', '1.2.3.4/8/8']) assert.equal(parseSpan(bad), null, bad);
});

test('blocks single addresses and ranges at their edges only', () => {
  assert.equal(kindOf([{ kind: 'ip', value: '203.0.113.7' }]), 'ip');
  assert.equal(kindOf([{ kind: 'ip', value: '203.0.113.8' }]), null);
  const range: ShieldRule[] = [{ kind: 'range', value: '203.0.113.0/28' }, { kind: 'range', value: '198.51.100.5-198.51.100.9' }, { kind: 'range', value: '2001:db8::/32' }];
  for (const ip of ['203.0.113.0', '203.0.113.15', '198.51.100.5', '198.51.100.9', '2001:db8:ffff::1']) assert.equal(kindOf(range, { ip }), 'range', ip);
  for (const ip of ['203.0.113.16', '203.0.112.255', '198.51.100.4', '198.51.100.10', '2001:db9::1']) assert.equal(kindOf(range, { ip }), null, ip);
});

test('the allow list beats every other rule', () => {
  const all: ShieldRule[] = [{ kind: 'ip', value: '203.0.113.7' }, { kind: 'country', value: 'GB' }, { kind: 'browser', value: 'Chrome' }];
  assert.equal(kindOf([...all, { kind: 'allow', value: '203.0.113.0/24' }]), null);
  assert.equal(kindOf(all), 'ip');
});

test('country list blocks listed countries, or lets in only listed ones', () => {
  const gb: ShieldRule[] = [{ kind: 'country', value: 'GB' }];
  assert.equal(kindOf(gb), 'country');
  assert.equal(kindOf(gb, { country: 'FR' }), null);
  assert.equal(kindOf(gb, {}, { country_mode: 'allow' }), null);
  assert.equal(kindOf(gb, { country: 'FR' }, { country_mode: 'allow' }), 'country');
  assert.equal(kindOf(gb, { country: '' }, { country_mode: 'allow' }), null);
  assert.equal(kindOf([], {}, { country_mode: 'allow' }), null);
});

test('browser, system, provider and referring website', () => {
  assert.equal(kindOf([{ kind: 'browser', value: 'Chrome' }]), 'browser');
  assert.equal(kindOf([{ kind: 'os', value: 'Windows' }]), 'os');
  assert.equal(kindOf([{ kind: 'referrer', value: 'bad.com' }], { referrer: 'www2.bad.com' }), 'referrer');
  assert.equal(kindOf([{ kind: 'referrer', value: 'bad.com' }], { referrer: 'notbad.com' }), null);
  const networks = { AS64500: { holder: 'Example', ranges: ['203.0.113.0/25', '2001:db8::/32'], refreshed_at: '2026-01-01' } };
  assert.equal(kindOf([{ kind: 'isp', value: 'AS64500' }], {}, { networks }), 'isp');
  assert.equal(kindOf([{ kind: 'isp', value: 'AS64500' }], { ip: '203.0.113.200' }, { networks }), null);
});

test('off, ended and address-only checks', () => {
  assert.equal(kindOf([{ kind: 'ip', value: '203.0.113.7' }], {}, { enabled: false }), null);
  assert.equal(kindOf([{ kind: 'ip', value: '203.0.113.7', expires_at: '2020-01-01T00:00:00Z' }]), null);
  const c = rules([{ kind: 'country', value: 'GB' }, { kind: 'ip', value: '192.0.2.1' }]);
  assert.equal(decide(c, visit(), true), null);
  assert.equal(decide(c, visit({ ip: '192.0.2.1' }), true)?.kind, 'ip');
});

test('a rule’s own redirect comes before the general one', () => {
  const c = rules([{ kind: 'ip', value: '203.0.113.7', redirect_url: 'https://a.com/' }, { kind: 'os', value: 'Linux' }], { redirect_url: 'https://b.com/' });
  assert.equal(decide(c, visit())?.redirect, 'https://a.com/');
  assert.equal(decide(c, visit({ ip: '192.0.2.1', os: 'Linux' }))?.redirect, 'https://b.com/');
});

test('joined ranges answer the same as checking each one, and fast', () => {
  const list = Array.from({ length: 20000 }, (_, i) => `${20 + (i % 100)}.${(i * 7) % 256}.${(i * 13) % 256}.0/${22 + (i % 3)}`).map((s) => parseSpan(s)!);
  const merged = mergeSpans(list);
  for (let i = 0; i < 300; i += 1) {
    const ip = parseIp(`${10 + (i % 120)}.${(i * 31) % 256}.${(i * 17) % 256}.9`)!;
    assert.equal(spansContain(merged, ip), list.some((s) => ip.n >= s.from && ip.n <= s.to));
  }
  const start = performance.now();
  for (let i = 0; i < 10000; i += 1) spansContain(merged, { v: 4, n: BigInt(i * 400000) });
  assert.ok(performance.now() - start < 1000);
});

test('names browsers and systems', () => {
  const ua = (s: string) => Object.values(readAgent(s)).join('/');
  const chrome = 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/140.0.0.0 Safari/537.36';
  assert.equal(ua(chrome), 'Chrome/Windows');
  assert.equal(ua(`${chrome} Edg/140.0`), 'Edge/Windows');
  assert.equal(ua(`${chrome} OPR/110.0`), 'Opera/Windows');
  assert.equal(ua('Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Mobile/15E148 Safari/604.1'), 'Safari/iOS');
  assert.equal(ua('Mozilla/5.0 (Linux; Android 14; SM-S921B) AppleWebKit/537.36 (KHTML, like Gecko) SamsungBrowser/25.0 Chrome/121.0.0.0 Mobile Safari/537.36'), 'Samsung Internet/Android');
  assert.equal(ua('Mozilla/5.0 (Linux; Android 12; CUBOT X30) AppleWebKit/537.36 Chrome/121.0.0.0 Mobile Safari/537.36'), 'Chrome/Android');
  assert.equal(ua('Mozilla/5.0 (Macintosh; Intel Mac OS X 10.15; rv:140.0) Gecko/20100101 Firefox/140.0'), 'Firefox/macOS');
  assert.equal(ua('Mozilla/5.0 (Windows NT 10.0; Trident/7.0; rv:11.0) like Gecko'), 'Internet Explorer/Windows');
  for (const bot of ['', 'curl/8.4.0', 'Mozilla/5.0 (compatible; Googlebot/2.1; +http://www.google.com/bot.html)', 'python-requests/2.32']) assert.equal(readAgent(bot).browser, 'Script or bot', bot);
});

test('block page uses the right text and never runs what was typed', () => {
  const pages = { default: { title: 'Closed' }, ip: { message: 'You are {ip} <script>x</script>' } };
  const text = pageText({ pages }, 'ip', '203.0.113.7');
  assert.deepEqual(text, { title: 'Closed', message: 'You are 203.0.113.7 <script>x</script>' });
  assert.ok(!blockHtml(text).includes('<script>'));
});

test('finds the company behind a page, however the address is written', () => {
  const is = (path: string, expected: string | null) => { const s = companyScope(path); assert.equal(s ? `${s.kind}:${s.ref}` : null, expected, path); };
  is('/shop/my-shop/p/x', 'shop:my-shop'); is('/store/my-shop', 'shop:my-shop'); is('/shop/My-Shop', 'shop:my-shop'); is('/shop/my%2Dsh%6Fp', 'shop:my-shop');
  is('/form/abcd1234', 'form:abcd1234'); is('/form/%61bcd1234', 'form:abcd1234'); is('/api/forms/abcd1234', 'form:abcd1234');
  is('/book/field/abcd1234', 'field_booking:abcd1234'); is('/book/abcd1234', 'booking:abcd1234'); is('/api/chat/abcd1234/messages', 'chat:abcd1234'); is('/lp/Sale', 'landing:sale');
  // Shared pages belong to no single company, even if one names its shop after them
  for (const shared of ['/shop/track/tok', '/shop/review/tok', '/shop/collect/tok', '/shop/display', '/lp/preferences', '/lp/unsubscribe', '/shop/%', '/dashboard']) is(shared, null);
});

test('small helpers', () => {
  assert.equal(referrerHost('https://www.Bad.com/x?y'), 'bad.com');
  assert.equal(referrerHost('nonsense'), '');
  assert.ok(sameplace('https://www.shop.com/sorry/', 'https://shop.com/sorry'));
  assert.ok(!sameplace('https://shop.com/sorry', 'https://shop.com/'));
});
