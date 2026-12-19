import { test } from 'node:test';
import assert from 'node:assert/strict';
import { feedCsv, feedItems, feedXml, type FeedShop } from '@/lib/productFeed';

const origin = 'https://app.erpjoy.com';
const shop: FeedShop = {
  name: 'Rose & Co', slug: 'rose', currency: 'GBP', about: 'Flowers', collections: [{ id: 'col1', name: 'Cut flowers' }],
  products: [
    { id: 'a1', key: 'Red-Rose', name: 'Red <rose>', sku: 'RR1', price: 8, description: 'Fresh\nred', photo_url: '/img/r.jpg', images: ['https://cdn.x/r2.jpg'], available: 4,
      offer: { was: 10, sale_ends: '2027-01-01', preorder: null }, collections: ['col1'] },
    { id: 'b2', name: 'No photo', price: 5, available: 3 },
    { id: 'c3', name: 'Vase', price: 20, photo_url: 'https://cdn.x/v.jpg', available: 0, offer: { was: null, sale_ends: null, preorder: { ships_on: null } },
      variants: [{ id: 'c3-s', title: 'Small', price: 20, available: 0 }, { id: 'c3-l', title: 'Large', price: 30, available: 2 }] },
    { id: 'd4', name: '=HYPERLINK("x")', price: 1, photo_url: 'javascript:alert(1)', available: 1 }
  ]
};

test('lists products with a picture, variants as their own items', () => {
  const items = feedItems(shop, origin);
  assert.deepEqual(items.map((i) => i.id), ['a1', 'c3-s', 'c3-l']);
  assert.equal(items[1].group, 'c3');
  assert.equal(items[1].title, 'Vase - Small');
});

test('sale shows regular price and sale price; links and images are absolute https', () => {
  const [rose] = feedItems(shop, origin);
  assert.equal(rose.price, '10.00 GBP');
  assert.equal(rose.sale_price, '8.00 GBP');
  assert.equal(rose.link, 'https://app.erpjoy.com/shop/rose/p/red-rose');
  assert.equal(rose.image, 'https://app.erpjoy.com/img/r.jpg');
  assert.equal(rose.description, 'Fresh red');
  assert.equal(rose.product_type, 'Cut flowers');
});

test('availability: in stock, out of stock, preorder', () => {
  const items = feedItems(shop, origin);
  assert.equal(items[0].availability, 'in_stock');
  assert.equal(items[1].availability, 'preorder');
  assert.equal(items[2].availability, 'in_stock');
});

test('XML is escaped and has the Google namespace', () => {
  const out = feedXml(shop, feedItems(shop, origin), origin);
  assert.match(out, /xmlns:g="http:\/\/base\.google\.com\/ns\/1\.0"/);
  assert.match(out, /<g:title>Red &lt;rose&gt;<\/g:title>/);
  assert.match(out, /<title>Rose &amp; Co<\/title>/);
  assert.doesNotMatch(out, /<rose>/);
});

test('CSV quotes commas and never starts a cell with a formula', () => {
  const items = feedItems({ ...shop, products: [{ id: 'z', name: '=SUM(1,2)', price: 1, photo_url: 'https://cdn.x/z.jpg', available: 1 }] }, origin);
  const csv = feedCsv(items);
  assert.match(csv, /"'=SUM\(1,2\)"/);
});
