import { test } from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';

const paths = (file: string) =>
  [...readFileSync(new URL(`../components/${file}`, import.meta.url), 'utf8').matchAll(/path: '([^']+)'/g)].map(
    (m) => m[1],
  );

test('every staff portal page is in the side menu, under Marketing', () => {
  const portal = paths('PortalNav.tsx');
  assert.equal(portal.length, 4);
  for (const path of portal) assert.ok(paths('MarketingNav.tsx').includes(path), path);
});
