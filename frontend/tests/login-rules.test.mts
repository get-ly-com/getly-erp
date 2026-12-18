import { test } from 'node:test';
import assert from 'node:assert/strict';
import { BLOCK_MESSAGE, checkSignIn, loginVerdict, sessionIdOf } from '@/lib/loginRules';

test('block from the database blocks with a plain message', () => {
  const v = loginVerdict({ decision: 'block', reasons: ['x'] });
  assert.equal(v.decision, 'block');
  assert.equal(v.message, BLOCK_MESSAGE);
  assert.equal(v.failedOpen, false);
});

test('allow and alert pass through', () => {
  assert.equal(loginVerdict({ decision: 'allow' }).decision, 'allow');
  assert.equal(loginVerdict({ decision: 'alert' }).decision, 'alert');
});

test('fails open on error, missing or odd answers', () => {
  for (const [result, error] of [[null, new Error('down')], [{ decision: 'block' }, 'rpc error'], [null, undefined],
    [{}, undefined], [{ decision: 'nope' }, undefined], ['block', undefined]] as const) {
    const v = loginVerdict(result, error);
    assert.equal(v.decision, 'allow');
    assert.equal(v.failedOpen, true);
  }
});

test('reads the session id from a token', () => {
  const sid = '0b4f8c2a-1d2e-4f5a-9b8c-7d6e5f4a3b2c';
  const payload = Buffer.from(JSON.stringify({ sub: 'u', session_id: sid })).toString('base64url');
  assert.equal(sessionIdOf(`h.${payload}.s`), sid);
  assert.equal(sessionIdOf('garbage'), null);
  const bad = Buffer.from(JSON.stringify({ session_id: "x'; drop" })).toString('base64url');
  assert.equal(sessionIdOf(`h.${bad}.s`), null);
});

const fakeFetch = (impl: () => Promise<Response>) => (async () => impl()) as unknown as typeof fetch;

test('checkSignIn: server says block', async () => {
  const v = await checkSignIn('a@b.c', 't', fakeFetch(async () => new Response(JSON.stringify({ recorded: true, rules: { decision: 'block' } }))));
  assert.equal(v.decision, 'block');
});

test('checkSignIn: network error, 500 or old server without rules -> allow', async () => {
  assert.equal((await checkSignIn('a@b.c', 't', fakeFetch(async () => { throw new Error('offline'); }))).decision, 'allow');
  assert.equal((await checkSignIn('a@b.c', 't', fakeFetch(async () => new Response('x', { status: 500 })))).decision, 'allow');
  assert.equal((await checkSignIn('a@b.c', 't', fakeFetch(async () => new Response(JSON.stringify({ recorded: true }))))).decision, 'allow');
});
