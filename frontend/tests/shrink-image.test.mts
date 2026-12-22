import { test } from 'node:test';
import assert from 'node:assert/strict';
import { fitWithin, shrinkImage } from '../lib/shrinkImage.ts';

test('fits the longest side and never makes a photo bigger', () => {
  assert.deepEqual(fitWithin(4000, 3000, 1000), { width: 1000, height: 750 });
  assert.deepEqual(fitWithin(600, 1200, 600), { width: 300, height: 600 });
  assert.deepEqual(fitWithin(200, 100, 600), { width: 200, height: 100 });
  assert.deepEqual(fitWithin(9000, 1, 600), { width: 600, height: 1 });
});

test('leaves small files and other types alone', async () => {
  for (const file of [new File(['x'], 'a.jpg', { type: 'image/jpeg' }), new File([new Uint8Array(400 * 1024)], 'a.gif', { type: 'image/gif' })]) {
    assert.equal(await shrinkImage(file), file);
  }
});
