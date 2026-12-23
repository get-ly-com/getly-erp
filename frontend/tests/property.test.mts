import assert from 'node:assert/strict';
import test from 'node:test';
import {
  areaText,
  factsLine,
  placeText,
  playerUrl,
  priceText,
  statusName,
  toWords,
  whatsappLink,
  wholeMoney,
} from '../lib/property.ts';

test('prices are whole amounts with the currency code', () => {
  assert.equal(wholeMoney(9500000, 'AED'), 'AED 9,500,000');
  assert.equal(wholeMoney('1200000.4', 'GBP'), 'GBP 1,200,000');
  assert.equal(wholeMoney(500, 'not-a-code'), 'not-a-code 500');
});
test('price on request hides the amount', () => {
  assert.equal(priceText({ price: 5, price_on_request: true }, 'AED'), 'Price on request');
  assert.equal(priceText({ price: null, price_on_request: false }, 'AED'), 'Price on request');
});
test('rent shows the period and a sale does not', () => {
  assert.equal(
    priceText({ price: 240000, price_on_request: false, rent_period: 'year', kind: 'rent' }, 'AED'),
    'AED 240,000 a year',
  );
  assert.equal(
    priceText({ price: 240000, price_on_request: false, rent_period: 'year', kind: 'sale' }, 'AED'),
    'AED 240,000',
  );
});
test('areas show metres and feet, and nothing when unknown', () => {
  assert.equal(areaText(100), '100 m² (1,076 sq ft)');
  assert.equal(areaText(null), '');
});
test('facts handle studios, singles and missing numbers', () => {
  assert.equal(factsLine({ bedrooms: 0, bathrooms: 1, area_sqm: 45 }), 'Studio, 1 bathroom, 45 m²');
  assert.equal(factsLine({ bedrooms: null, bathrooms: null, area_sqm: null }), '');
});
test('a closed rental is let and a closed sale is sold', () => {
  assert.equal(statusName('closed', 'rent'), 'Let');
  assert.equal(statusName('closed', 'sale'), 'Sold');
});
test('places skip the blanks', () =>
  assert.equal(placeText({ area: 'Palm Jumeirah', city: null, country: 'UAE' }), 'Palm Jumeirah, UAE'));
test('typed lists lose blanks and repeats', () =>
  assert.deepEqual(toWords('Pool, sea view,\npool, , Lift'), ['Pool', 'sea view', 'Lift']));
test('film and tour links become player addresses', () => {
  assert.equal(
    playerUrl('https://www.youtube.com/watch?v=dQw4w9WgXcQ'),
    'https://www.youtube-nocookie.com/embed/dQw4w9WgXcQ',
  );
  assert.equal(playerUrl('https://youtu.be/dQw4w9WgXcQ'), 'https://www.youtube-nocookie.com/embed/dQw4w9WgXcQ');
  assert.equal(playerUrl('https://vimeo.com/123456789'), 'https://player.vimeo.com/video/123456789');
  assert.equal(
    playerUrl('https://my.matterport.com/show/?m=SxQL3iGyoDo'),
    'https://my.matterport.com/show/?m=SxQL3iGyoDo',
  );
});
test('other and unsafe links are never embedded', () => {
  for (const bad of [
    'javascript:alert(1)',
    'http://vimeo.com/123456789',
    'https://youtube.com.evil.test/watch?v=dQw4w9WgXcQ',
    'https://vimeo.com/abcdef',
    'https://youtu.be/"><script>',
    'nonsense',
    '',
    null,
  ])
    assert.equal(playerUrl(bad), null);
});
test('WhatsApp links need a full number', () => {
  assert.equal(whatsappLink('+971 50 123 4567', 'Hi & bye'), 'https://wa.me/971501234567?text=Hi%20%26%20bye');
  assert.equal(whatsappLink('00971501234567', 'x'), 'https://wa.me/971501234567?text=x');
  assert.equal(whatsappLink('12', 'x'), null);
  assert.equal(whatsappLink(null, 'x'), null);
});
