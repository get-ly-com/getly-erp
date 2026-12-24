import assert from 'node:assert/strict';
import { test } from 'node:test';
import { createClient } from '@supabase/supabase-js';
import { keepDownloadNames } from '../lib/downloadNames.ts';
import { guardGuestFiles } from '../lib/guestFiles.ts';

// The real storage library with a pretend server, so a library update that changes how it writes addresses shows up here
const files = (fail = false) => {
  const signed = (path: string) => `/object/sign/b/${path}?token=t`;
  const reply = async (url: any, init: any) => {
    if (fail) return new Response(JSON.stringify({ message: 'Object not found', statusCode: '404' }), { status: 400 });
    const { paths } = JSON.parse(init.body);
    const body = paths
      ? paths.map((path: string) => (path === 'gone' ? { path, signedURL: null, error: 'Not found' } : { path, signedURL: signed(path), error: null }))
      : { signedURL: signed(String(url).split('/object/sign/b/')[1]) };
    return new Response(JSON.stringify(body), { status: 200, headers: { 'content-type': 'application/json' } });
  };
  const client = createClient('https://x.test', 'anon', { global: { fetch: reply as any }, auth: { persistSession: false, autoRefreshToken: false } });
  return guardGuestFiles(keepDownloadNames(client)).storage.from('b');
};
const nameIn = (url: string) => new URL(url).searchParams.get('download');

const NAMES = ['prices.csv', 'live test (5) prices.csv', 'عقد الصيانة.txt', 'R&D = 100% + tax #2?.pdf', "Müller's “plan”.docx", '合同 📄.pdf', 'already%20coded.txt'];

for (const name of NAMES) {
  test(`one file keeps its name: ${name}`, async () => {
    const { data } = await files().createSignedUrl('t/a.bin', 60, { download: name });
    assert.equal(nameIn(data!.signedUrl), name);
    assert.equal(new URL(data!.signedUrl).searchParams.get('token'), 't');
  });
}

test('several files keep the name, and a missing one stays missing', async () => {
  const { data } = await files().createSignedUrls(['a', 'gone'], 60, { download: 'عقد (1).txt' });
  assert.equal(nameIn(data![0].signedUrl), 'عقد (1).txt');
  assert.equal(data![1].signedUrl, null);
});

test('other choices are passed on unchanged', async () => {
  const plain = await files().createSignedUrl('a', 60);
  assert.equal(plain.data!.signedUrl, 'https://x.test/storage/v1/object/sign/b/a?token=t');
  const own = await files().createSignedUrl('a', 60, { download: true });
  assert.equal(nameIn(own.data!.signedUrl), '');
  const nonce = await files().createSignedUrl('a', 60, { download: 'a (1).txt', cacheNonce: '7' });
  assert.equal(new URL(nonce.data!.signedUrl).searchParams.get('cacheNonce'), '7');
  assert.equal(nameIn(nonce.data!.signedUrl), 'a (1).txt');
});

test('a refused file still answers with the error', async () => {
  const { data, error } = await files(true).createSignedUrl('a', 60, { download: 'a.txt' });
  assert.equal(data, null);
  assert.ok(error);
});
