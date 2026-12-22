import { test } from 'node:test';
import assert from 'node:assert/strict';
import { fromB64, keyFromHash, MAX_TEXT, openerFor, pad, readerId, sealMessage, toB64, unpad } from '../lib/secureMessage.ts';

test('opens what it sealed, with accents, emoji and line breaks', async () => {
  const text = 'user: zoë\npass: p@ss 🔑 "quoted"';
  const { sealed, key } = await sealMessage(text);
  const opener = await openerFor(key, sealed.salt);
  assert.equal(opener.proof, sealed.proof);
  assert.equal(await opener.open(sealed.ciphertext, sealed.iv), text);
});

test('what goes to the server holds neither the text nor the key', async () => {
  const { sealed, key } = await sealMessage('hunter2-hunter2');
  const sent = JSON.stringify(sealed);
  assert.ok(!sent.includes('hunter2') && !sent.includes(key));
  assert.ok(!sent.includes(toB64(new TextEncoder().encode('hunter2-hunter2')).slice(0, 12)));
});

test('the password is part of the key: without it neither its proof nor the text works', async () => {
  const { sealed, key } = await sealMessage('secret', 'correct horse');
  for (const wrong of ['', 'wrong horse']) {
    const opener = await openerFor(key, sealed.salt, wrong);
    assert.equal(opener.proof, sealed.proof); // the link alone is right, the password isn't
    assert.notEqual(opener.passwordProof, sealed.password_proof);
    await assert.rejects(opener.open(sealed.ciphertext, sealed.iv));
  }
  const right = await openerFor(key, sealed.salt, 'correct horse');
  assert.equal(right.passwordProof, sealed.password_proof);
  assert.match(sealed.password_proof || '', /^[A-Za-z0-9_-]{43}$/);
  assert.equal(await right.open(sealed.ciphertext, sealed.iv), 'secret');
});

test('a wrong key or changed text is refused', async () => {
  const { sealed, key } = await sealMessage('secret');
  const other = await openerFor((await sealMessage('x')).key, sealed.salt);
  assert.notEqual(other.proof, sealed.proof);
  await assert.rejects(other.open(sealed.ciphertext, sealed.iv));
  const bytes = fromB64(sealed.ciphertext);
  bytes[5] ^= 1;
  await assert.rejects((await openerFor(key, sealed.salt)).open(toB64(bytes), sealed.iv));
});

test('never repeats a key, salt or iv', async () => {
  const a = await sealMessage('same');
  const b = await sealMessage('same');
  assert.ok(a.key !== b.key && a.sealed.salt !== b.sealed.salt && a.sealed.iv !== b.sealed.iv && a.sealed.ciphertext !== b.sealed.ciphertext);
});

test('padding hides the length', async () => {
  const short = await sealMessage('a');
  const longer = await sealMessage('a'.repeat(200));
  assert.equal(short.sealed.ciphertext.length, longer.sealed.ciphertext.length);
  for (const n of [0, 251, 252, 253, 1000]) assert.equal(unpad(pad(new Uint8Array(n).fill(7))).length, n);
  assert.throws(() => unpad(new Uint8Array(256).fill(255)));
});

test('fits the shapes and size the database accepts', async () => {
  const { sealed, key } = await sealMessage('漢'.repeat(MAX_TEXT));
  assert.match(sealed.ciphertext, /^[A-Za-z0-9_-]+$/);
  assert.ok(sealed.ciphertext.length <= 70000);
  assert.match(sealed.iv, /^[A-Za-z0-9_-]{16}$/);
  assert.match(sealed.salt, /^[A-Za-z0-9_-]{22}$/);
  assert.match(sealed.proof, /^[A-Za-z0-9_-]{43}$/);
  assert.equal(keyFromHash(`#${key}`), key);
  assert.match(readerId(), /^[A-Za-z0-9_-]{22}$/);
  assert.equal(sealed.password_proof, undefined);
});

test('a missing or cut-off key is noticed', () => {
  for (const bad of ['', '#', '#abc', `#${'a'.repeat(44)}`, `#${'a'.repeat(42)}!`]) assert.equal(keyFromHash(bad), '');
});
