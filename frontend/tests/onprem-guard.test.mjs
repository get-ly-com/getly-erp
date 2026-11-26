import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import { randomBytes } from 'node:crypto';
import * as g from '../lib/guardCrypto.mjs';

const shipped = new URL('../../onprem/guard/crypto.mjs', import.meta.url);

test('server and shipped guard crypto are the same file', () => {
  assert.equal(fs.readFileSync(new URL('../lib/guardCrypto.mjs', import.meta.url), 'utf8'), fs.readFileSync(shipped, 'utf8'));
});

test('signatures ignore key order but catch any change', () => {
  const k = g.newSigningPair();
  const sig = g.signObj({ b: 2, a: { y: 1, x: [1, 2] } }, k.priv);
  assert.ok(g.verifyObj({ a: { x: [1, 2], y: 1 }, b: 2 }, sig, k.pub));
  assert.ok(!g.verifyObj({ a: { x: [1, 2], y: 1 }, b: 3 }, sig, k.pub));
  assert.ok(!g.verifyObj({ b: 2, a: { y: 1, x: [1, 2] } }, sig, g.newSigningPair().pub));
  assert.ok(!g.verifyObj({ a: 1 }, 'not-a-signature', k.pub));
});

test('code key travels release -> server -> box and only the right keys open it', () => {
  const server = g.newWrapPair();
  const box = g.newWrapPair();
  const codeKey = randomBytes(32);
  const wrapped = g.sealTo(server.pub, codeKey, g.LABEL_RELEASE);
  const atServer = g.openSealed(server.priv, wrapped, g.LABEL_RELEASE);
  assert.deepEqual(atServer, codeKey);
  const boot = g.sealTo(box.pub, atServer, g.LABEL_BOOT);
  assert.deepEqual(g.openSealed(box.privateKey, boot, g.LABEL_BOOT), codeKey);
  assert.throws(() => g.openSealed(g.newWrapPair().priv, boot, g.LABEL_BOOT));
  assert.throws(() => g.openSealed(box.privateKey, boot, g.LABEL_RELEASE));
});

test('encrypted app rejects a flipped byte and a different install id', () => {
  const key = randomBytes(32);
  const blob = g.aesEncrypt(key, Buffer.from('app code'), 'install-a');
  assert.equal(g.aesDecrypt(key, blob, 'install-a').toString(), 'app code');
  const bad = Buffer.from(blob); bad[bad.length - 1] ^= 1;
  assert.throws(() => g.aesDecrypt(key, bad, 'install-a'));
  assert.throws(() => g.aesDecrypt(key, blob, 'install-b'));
});
