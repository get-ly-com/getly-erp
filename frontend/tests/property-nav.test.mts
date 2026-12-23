import assert from 'node:assert/strict';
import test from 'node:test';
import { fitsIndustry } from '../lib/moduleFit.ts';

const property = { packs: ['real_estate_dev', 'property_mgmt'] };

test('real estate companies, and ones with no industry, see Property', () => {
  assert.equal(fitsIndustry(property, { pack: 'property_mgmt' }), true);
  assert.equal(fitsIndustry(property, { pack: null }), true);
  assert.equal(fitsIndustry(property, null), true);
});
test('a restaurant does not see Property, and still sees everything else', () => {
  assert.equal(fitsIndustry(property, { pack: 'restaurant' }), false);
  assert.equal(fitsIndustry({}, { pack: 'restaurant' }), true);
});
