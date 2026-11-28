// Run from frontend/:  node --import ./tests/_alias.mjs --test tests/
// Pure logic in lib/: payment amounts and status mapping, phone cleanup, webhook signatures,
// zip reading and path safety, number and money formatting.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { createHmac } from 'node:crypto';
import { deflateRawSync } from 'node:zlib';
import { minor, mapStatus, kenyanPhone, BUILT_IN } from '../lib/payAdapters.ts';
import { sameSecret, validSignature } from '../lib/waServer.ts';
import { validTwilioSignature } from '../lib/smsServer.ts';
import { verifyStripeSignature } from '../lib/issuing.ts';
import { unzip, safePath, ZipError } from '../lib/unzip.ts';
import { whatsappNumber, whatsappLink } from '../lib/whatsapp.ts';
import { count, plural, compactMoney, monthRange } from '../lib/format.ts';
import { missingNeeds, neededBy } from '../lib/modules.ts';

test('minor units: cents for most currencies, whole units for zero-decimal ones', () => {
  assert.equal(minor(12.34, 'USD'), 1234);
  assert.equal(minor(0.1 + 0.2, 'EUR'), 30);
  assert.equal(minor(1500, 'JPY'), 1500);
  assert.equal(minor(250, 'UGX'), 250);
  assert.equal(minor(19.99, 'GBP'), 1999);
});

test('provider statuses map onto five till states', () => {
  for (const s of ['paid', 'SUCCEEDED', 'captured', 'Settled', 'success']) assert.equal(mapStatus(s), 'approved');
  for (const s of ['declined', 'rejected']) assert.equal(mapStatus(s), 'declined');
  for (const s of ['canceled', 'expired', 'reversed']) assert.equal(mapStatus(s), 'cancelled');
  assert.equal(mapStatus('error'), 'failed');
  for (const s of [null, undefined, '', 'processing', 42]) assert.equal(mapStatus(s), 'pending');
  assert.ok(BUILT_IN.has('mpesa') && BUILT_IN.has('paystack'));
});

test('Kenyan phone numbers come out as 2547XXXXXXXX or empty', () => {
  assert.equal(kenyanPhone('0712 345 678'), '254712345678');
  assert.equal(kenyanPhone('+254 712-345-678'), '254712345678');
  assert.equal(kenyanPhone('712345678'), '254712345678');
  assert.equal(kenyanPhone('0112345678'), '254112345678');
  assert.equal(kenyanPhone('0612345678'), '');
  assert.equal(kenyanPhone('12345'), '');
  assert.equal(kenyanPhone(''), '');
});

test('WhatsApp numbers need a country code', () => {
  assert.equal(whatsappNumber('+44 7700 900123'), '447700900123');
  assert.equal(whatsappNumber('0044 7700 900123'), '447700900123');
  assert.equal(whatsappNumber('07700 900123'), '');
  assert.equal(whatsappNumber('123'), '');
  assert.equal(whatsappNumber(null), '');
  assert.equal(whatsappLink('+1 555 0100 222', 'Hi & bye'), 'https://wa.me/15550100222?text=Hi%20%26%20bye');
  assert.equal(whatsappLink(null), 'https://wa.me/');
});

test('sameSecret rejects mismatches and empty values', () => {
  assert.equal(sameSecret('abc', 'abc'), true);
  assert.equal(sameSecret('abc', 'abd'), false);
  assert.equal(sameSecret('abc', 'abcd'), false);
  assert.equal(sameSecret('', ''), false);
});

test('Meta X-Hub-Signature-256 check', () => {
  const raw = Buffer.from('{"entry":[1]}');
  const good = 'sha256=' + createHmac('sha256', 'app-secret').update(raw).digest('hex');
  assert.equal(validSignature(raw, good, 'app-secret'), true);
  assert.equal(validSignature(Buffer.from('{"entry":[2]}'), good, 'app-secret'), false);
  assert.equal(validSignature(raw, good, 'other'), false);
  assert.equal(validSignature(raw, undefined, 'app-secret'), false);
  assert.equal(validSignature(raw, good.slice(7), 'app-secret'), false);
  assert.equal(validSignature(raw, good, ''), false);
});

test('Twilio signature check (sorted params appended to URL, HMAC-SHA1 base64)', () => {
  const url = 'https://app.example.com/api/sms/status?t=1';
  const params = { MessageSid: 'SM1', MessageStatus: 'delivered', AccountSid: 'AC1' };
  const data = url + 'AccountSid' + 'AC1' + 'MessageSid' + 'SM1' + 'MessageStatus' + 'delivered';
  const sig = createHmac('sha1', 'tok').update(data).digest('base64');
  assert.equal(validTwilioSignature(url, params, sig, 'tok'), true);
  assert.equal(validTwilioSignature(url, { ...params, MessageStatus: 'failed' }, sig, 'tok'), false);
  assert.equal(validTwilioSignature(url, params, sig, ''), false);
  assert.equal(validTwilioSignature(url, params, undefined, 'tok'), false);
});

test('Stripe-Signature check rejects stale timestamps and tampering', () => {
  const body = '{"id":"evt_1"}';
  const t = 1700000000;
  const v1 = createHmac('sha256', 'whsec_x').update(`${t}.${body}`).digest('hex');
  assert.equal(verifyStripeSignature(body, `t=${t},v1=${v1}`, 'whsec_x', t + 5), true);
  assert.equal(verifyStripeSignature(body + ' ', `t=${t},v1=${v1}`, 'whsec_x', t + 5), false);
  assert.equal(verifyStripeSignature(body, `t=${t},v1=${v1}`, 'whsec_x', t + 3600), false);
});

// A tiny zip built by hand (stored and deflated entries)
const crc32 = (buf: Buffer) => {
  let c = ~0;
  for (const b of buf) { c ^= b; for (let k = 0; k < 8; k++) c = (c >>> 1) ^ (0xedb88320 & -(c & 1)); }
  return ~c >>> 0;
};
function makeZip(files: { name: string; data: Buffer; deflate?: boolean }[]) {
  const locals: Buffer[] = []; const centrals: Buffer[] = []; let offset = 0;
  for (const f of files) {
    const name = Buffer.from(f.name); const body = f.deflate ? deflateRawSync(f.data) : f.data; const method = f.deflate ? 8 : 0;
    const lh = Buffer.alloc(30); lh.writeUInt32LE(0x04034b50, 0); lh.writeUInt16LE(20, 4); lh.writeUInt16LE(method, 8);
    lh.writeUInt32LE(crc32(f.data), 14); lh.writeUInt32LE(body.length, 18); lh.writeUInt32LE(f.data.length, 22); lh.writeUInt16LE(name.length, 26);
    const ch = Buffer.alloc(46); ch.writeUInt32LE(0x02014b50, 0); ch.writeUInt16LE(20, 4); ch.writeUInt16LE(20, 6); ch.writeUInt16LE(method, 10);
    ch.writeUInt32LE(crc32(f.data), 16); ch.writeUInt32LE(body.length, 20); ch.writeUInt32LE(f.data.length, 24); ch.writeUInt16LE(name.length, 28); ch.writeUInt32LE(offset, 42);
    locals.push(lh, name, body); centrals.push(ch, name); offset += 30 + name.length + body.length;
  }
  const cd = Buffer.concat(centrals);
  const end = Buffer.alloc(22); end.writeUInt32LE(0x06054b50, 0); end.writeUInt16LE(files.length, 8); end.writeUInt16LE(files.length, 10);
  end.writeUInt32LE(cd.length, 12); end.writeUInt32LE(offset, 16);
  return Buffer.concat([...locals, cd, end]);
}

test('unzip reads stored and deflated entries', () => {
  const text = Buffer.from('hello '.repeat(200));
  const entries = unzip(makeZip([{ name: 'a.txt', data: Buffer.from('plain') }, { name: 'dir/b.txt', data: text, deflate: true }]));
  const byName = Object.fromEntries(entries.map((e) => [e.name, e.data.toString()]));
  assert.equal(byName['a.txt'], 'plain');
  assert.equal(byName['dir/b.txt'], text.toString());
});

test('unzip refuses junk and enforces limits', () => {
  assert.throws(() => unzip(Buffer.from('not a zip at all')), ZipError);
  assert.throws(() => unzip(makeZip([{ name: 'big.txt', data: Buffer.alloc(5000, 65), deflate: true }]), { files: 10, bytes: 100 }));
  assert.throws(() => unzip(makeZip([{ name: 'a', data: Buffer.from('1') }, { name: 'b', data: Buffer.from('2') }]), { files: 1, bytes: 1e6 }));
});

test('safePath blocks escapes from the package folder', () => {
  assert.equal(safePath('a/./b/c.html'), 'a/b/c.html');
  assert.equal(safePath('../etc/passwd'), '');
  assert.equal(safePath('a/../../x'), '');
  assert.equal(safePath('a\0b'), '');
  assert.equal(safePath(''), '');
  assert.equal(safePath('/abs/path'), 'abs/path');
});

test('number and money helpers', () => {
  assert.equal(plural(1, 'invoice'), '1 invoice');
  assert.equal(plural(3, 'entry', 'entries'), '3 entries');
  assert.equal(count(null), '0');
  assert.match(compactMoney(5, 'USD'), /5/);
  assert.match(compactMoney(12345, 'USD'), /12/);
  assert.equal(compactMoney(5, 'NOT-A-CURRENCY'), '5');
  const [from, to] = monthRange(0);
  assert.match(from, /^\d{4}-\d{2}-01$/);
  assert.ok(to >= from);
});

test('module needs: turning on offers what is missing, turning off lists who needs it', () => {
  assert.deepEqual(missingNeeds('revenue', ['crm']), ['accounting']);
  assert.deepEqual(missingNeeds('revenue', ['accounting']), []);
  assert.deepEqual(missingNeeds('manufacturing', []), ['inventory']);
  assert.deepEqual(missingNeeds('crm', []), []);
  assert.deepEqual(neededBy('accounting', ['accounting', 'revenue', 'finance', 'crm']).sort(), ['finance', 'revenue']);
  assert.deepEqual(neededBy('accounting', ['accounting', 'crm']), []);
  assert.deepEqual(neededBy('inventory', ['inventory', 'manufacturing']), ['manufacturing']);
});
