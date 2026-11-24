import { test } from 'node:test';
import assert from 'node:assert/strict';
import { sha1Hex, breachCount, isLeakedPassword } from '../lib/leakedPassword.ts';

// SHA-1 of "password" is 5BAA61E4C9B93F3F0682250B6CF8331B7EE68FD8
const SUFFIX = '1E4C9B93F3F0682250B6CF8331B7EE68FD8';

test('hashes to upper-case SHA-1 hex', async () => {
  assert.equal(await sha1Hex('password'), '5BAA6' + SUFFIX);
});

test('reads the breach count for the suffix and ignores padding and other lines', () => {
  const body = `0018A45C4D1DEF81644B54AB7F969B88D65:1\r\n${SUFFIX.toLowerCase()}:9659365\r\nFFFF0000000000000000000000000000000:0`;
  assert.equal(breachCount(body, SUFFIX), 9659365);
  assert.equal(breachCount(body, 'FFFF0000000000000000000000000000000'), 0);
  assert.equal(breachCount('', SUFFIX), 0);
});

test('sends only the 5-character prefix and flags a leaked password', async () => {
  let asked = '';
  const fake = (async (url: string) => { asked = url; return new Response(`${SUFFIX}:3\n`); }) as unknown as typeof fetch;
  assert.equal(await isLeakedPassword('password', fake), true);
  assert.equal(asked, 'https://api.pwnedpasswords.com/range/5BAA6');
  assert.ok(!asked.includes(SUFFIX));
});

test('a password not in the range is fine', async () => {
  const fake = (async () => new Response('0018A45C4D1DEF81644B54AB7F969B88D65:1\n')) as unknown as typeof fetch;
  assert.equal(await isLeakedPassword('password', fake), false);
});

test('if the service is down or errors, the password is allowed', async () => {
  const down = (async () => { throw new Error('offline'); }) as unknown as typeof fetch;
  const bad = (async () => new Response('', { status: 503 })) as unknown as typeof fetch;
  assert.equal(await isLeakedPassword('password', down), false);
  assert.equal(await isLeakedPassword('password', bad), false);
});
