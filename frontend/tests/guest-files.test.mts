import assert from 'node:assert/strict';
import { test } from 'node:test';
import { guardGuestFiles, safeType } from '../lib/guestFiles.ts';

const fake = (guest: boolean, type = 'image/png') => {
  const calls: string[] = [];
  const client: any = {
    auth: { getSession: async () => ({ data: { session: { user: { app_metadata: guest ? { temp_access: {} } : {} } } } }) },
    storage: { from: () => ({
      createSignedUrl: async (p: string) => { calls.push(`sign ${p}`); return { data: { signedUrl: 'https://signed' }, error: null }; },
      createSignedUrls: async (p: string[]) => { calls.push(`sign ${p}`); return { data: p.map(() => ({ signedUrl: 'https://signed' })), error: null }; },
      download: async (p: string) => { calls.push(`download ${p}`); return p === 'gone' ? { data: null, error: new Error('no') } : { data: new Blob(['x'], { type }), error: null }; }
    }) }
  };
  return { files: guardGuestFiles(client).storage.from('b') as any, calls };
};

test('members keep signed addresses', async () => {
  const { files, calls } = fake(false);
  assert.equal((await files.createSignedUrl('a', 60)).data.signedUrl, 'https://signed');
  await files.createSignedUrls(['a', 'b'], 60);
  assert.deepEqual(calls, ['sign a', 'sign a,b']);
});

test('guests get the file itself, never a signed address', async () => {
  const { files, calls } = fake(true);
  assert.match((await files.createSignedUrl('a', 60)).data.signedUrl, /^blob:/);
  const { data } = await files.createSignedUrls(['a', 'gone'], 60);
  assert.match(data[0].signedUrl, /^blob:/);
  assert.equal(data[1].signedUrl, '');
  assert.ok(calls.every((c) => c.startsWith('download')));
});

test('files a browser could run as a page only download', () => {
  assert.equal(safeType('text/html; charset=utf-8'), 'application/octet-stream');
  assert.equal(safeType('image/svg+xml'), 'application/octet-stream');
  assert.equal(safeType('application/pdf'), 'application/pdf');
});
