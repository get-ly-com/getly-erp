const test = require('node:test');
const assert = require('node:assert/strict');
const {
  haversineKm,
  chargeableWeight,
  priceCard,
  shopRates,
  optimiseRoute
} = require('./tms-calc');

// ------------------------------------------------------------ rate shopping

const zoneCard = (overrides = {}) => ({
  id: 'C1',
  carrier: 'FastFreight',
  service: 'Express',
  zones: ['Z1', 'Z2'],
  distance_bands: [],
  weight_breaks: [
    { max_kg: 10, per_kg: 2 },
    { max_kg: 50, per_kg: 1.5 }
  ],
  base_fee: 10,
  min_charge: 0,
  fuel_surcharge_pct: 10,
  transit_days: 2,
  volumetric_divisor: 5000,
  ...overrides
});

test('chargeable weight uses volumetric weight when it is higher', () => {
  // 50 x 40 x 30 cm / 5000 = 12 kg volumetric, actual 5 kg
  const result = chargeableWeight({ weight_kg: 5, length_cm: 50, width_cm: 40, height_cm: 30 }, 5000);
  assert.equal(result.volumetric_kg, 12);
  assert.equal(result.chargeable_kg, 12);
});

test('chargeable weight keeps actual weight when it is higher', () => {
  const result = chargeableWeight({ weight_kg: 20, length_cm: 10, width_cm: 10, height_cm: 10 }, 5000);
  assert.equal(result.chargeable_kg, 20);
});

test('prices a card: base + per-kg of the matching break + fuel', () => {
  const quote = priceCard(zoneCard(), { zone: 'Z1', chargeable_kg: 8 });
  // (10 + 8*2) = 26, fuel 10% = 2.6, total 28.6
  assert.equal(quote.subtotal, 26);
  assert.equal(quote.fuel_surcharge, 2.6);
  assert.equal(quote.total, 28.6);
});

test('a card does not quote when weight is above all breaks', () => {
  assert.equal(priceCard(zoneCard(), { zone: 'Z1', chargeable_kg: 60 }), null);
});

test('a card does not quote for a zone it does not serve', () => {
  assert.equal(priceCard(zoneCard(), { zone: 'Z9', chargeable_kg: 5 }), null);
});

test('distance band cards quote by km and add the band fee', () => {
  const card = zoneCard({
    zones: [],
    distance_bands: [
      { max_km: 100, fee: 5 },
      { max_km: 500, fee: 20 }
    ]
  });
  const quote = priceCard(card, { distance_km: 250, chargeable_kg: 4 });
  // 10 base + 20 band + 4*2 = 38, fuel 3.8
  assert.equal(quote.total, 41.8);
  assert.equal(priceCard(card, { distance_km: 900, chargeable_kg: 4 }), null);
});

test('minimum charge applies before fuel', () => {
  const quote = priceCard(zoneCard({ min_charge: 50 }), { zone: 'Z1', chargeable_kg: 1 });
  assert.equal(quote.subtotal, 50);
  assert.equal(quote.total, 55);
});

test('rate shop with no carriers returns empty lists', () => {
  const result = shopRates([], { zone: 'Z1', weight_kg: 5, ship_date: '2026-12-15' });
  assert.deepEqual(result.by_cost, []);
  assert.deepEqual(result.by_speed, []);
  assert.deepEqual(result.excluded, []);
});

test('rate shop ranks by cost and by speed and drops cards that miss the date', () => {
  const cards = [
    zoneCard({ id: 'A', carrier: 'A', base_fee: 20, transit_days: 1 }),
    zoneCard({ id: 'B', carrier: 'B', base_fee: 5, transit_days: 3 }),
    zoneCard({ id: 'C', carrier: 'C', base_fee: 1, transit_days: 6 })
  ];
  const result = shopRates(cards, {
    zone: 'Z1',
    weight_kg: 5,
    ship_date: '2026-12-15',
    required_by: '2026-12-19'
  });
  assert.deepEqual(result.by_cost.map((q) => q.rate_card_id), ['B', 'A']);
  assert.deepEqual(result.by_speed.map((q) => q.rate_card_id), ['A', 'B']);
  assert.deepEqual(result.excluded.map((e) => [e.rate_card_id, e.reason]), [['C', 'misses_date']]);
  assert.equal(result.by_cost[0].delivery_date, '2026-12-18');
});

test('rate shop uses volumetric weight for pricing', () => {
  const result = shopRates([zoneCard()], {
    zone: 'Z1',
    weight_kg: 1,
    length_cm: 50,
    width_cm: 40,
    height_cm: 30,
    ship_date: '2026-12-15'
  });
  assert.equal(result.chargeable_kg, 12);
  // 10 + 12*1.5 = 28, fuel 2.8
  assert.equal(result.by_cost[0].total, 30.8);
});

test('rate shop reports overweight cards as excluded', () => {
  const result = shopRates([zoneCard()], { zone: 'Z1', weight_kg: 80, ship_date: '2026-12-15' });
  assert.deepEqual(result.by_cost, []);
  assert.equal(result.excluded[0].reason, 'no_rate');
});

test('rate shop needs a zone or distance and a positive weight', () => {
  assert.throws(() => shopRates([], { weight_kg: 5 }), TypeError);
  assert.throws(() => shopRates([], { zone: 'Z1', weight_kg: 0 }), TypeError);
  assert.throws(() => shopRates([], { zone: 'Z1', weight_kg: 5, required_by: 'soon' }), TypeError);
});

// ------------------------------------------------------------ routing

test('haversine: London to Paris is about 344 km', () => {
  const km = haversineKm({ lat: 51.5074, lng: -0.1278 }, { lat: 48.8566, lng: 2.3522 });
  assert.ok(km > 340 && km < 348, `got ${km}`);
});

const depot = { lat: 0, lng: 0 };

test('zero stops gives an empty route', () => {
  const route = optimiseRoute({ depot, stops: [] });
  assert.deepEqual(route.stops, []);
  assert.equal(route.total_km, 0);
  assert.equal(route.estimated_minutes, 0);
});

test('one stop goes out and back', () => {
  const route = optimiseRoute({ depot, stops: [{ id: 'S1', lat: 0, lng: 1 }], return_to_depot: true });
  assert.deepEqual(route.stops.map((s) => s.id), ['S1']);
  const leg = haversineKm(depot, { lat: 0, lng: 1 });
  assert.ok(Math.abs(route.total_km - 2 * leg) < 0.01);
});

test('two stops visits the nearer one first', () => {
  const route = optimiseRoute({
    depot,
    stops: [{ id: 'FAR', lat: 0, lng: 2 }, { id: 'NEAR', lat: 0, lng: 1 }],
    return_to_depot: false
  });
  assert.deepEqual(route.stops.map((s) => s.id), ['NEAR', 'FAR']);
});

test('duplicate coordinates are both kept and add no distance', () => {
  const route = optimiseRoute({
    depot,
    stops: [{ id: 'A', lat: 0, lng: 1 }, { id: 'B', lat: 0, lng: 1 }],
    return_to_depot: false
  });
  assert.equal(route.stops.length, 2);
  assert.ok(Math.abs(route.total_km - haversineKm(depot, { lat: 0, lng: 1 })) < 0.01);
});

test('2-opt uncrosses a crossed route', () => {
  // Square corners. Given in crossed order, a fixed order would zig-zag; 2-opt must find the perimeter.
  const stops = [
    { id: 'A', lat: 0, lng: 1 },
    { id: 'B', lat: 1, lng: 0 },
    { id: 'C', lat: 1, lng: 1 }
  ];
  const crossed = optimiseRoute({ depot, stops, return_to_depot: true, improve: false, keep_order: true });
  const improved = optimiseRoute({ depot, stops, return_to_depot: true, keep_order: true });
  assert.ok(improved.total_km < crossed.total_km - 1, `${improved.total_km} vs ${crossed.total_km}`);
  assert.ok(improved.improved_by_km > 0);
});

test('2-opt never makes nearest-neighbour worse on a scattered set', () => {
  const stops = [
    [0.1, 0.9], [0.8, 0.2], [0.5, 0.5], [0.9, 0.9], [0.2, 0.1], [0.6, 0.8], [0.3, 0.4], [0.7, 0.1]
  ].map(([lat, lng], i) => ({ id: `S${i}`, lat, lng }));
  const nn = optimiseRoute({ depot, stops, improve: false });
  const opt = optimiseRoute({ depot, stops });
  assert.ok(opt.total_km <= nn.total_km + 1e-9);
});

test('result is deterministic', () => {
  const stops = [{ id: 'A', lat: 0.3, lng: 0.2 }, { id: 'B', lat: 0.1, lng: 0.7 }, { id: 'C', lat: 0.6, lng: 0.6 }];
  assert.deepEqual(optimiseRoute({ depot, stops }), optimiseRoute({ depot, stops }));
});

test('invalid lat/lng are rejected', () => {
  assert.throws(() => optimiseRoute({ depot, stops: [{ id: 'X', lat: 91, lng: 0 }] }), TypeError);
  assert.throws(() => optimiseRoute({ depot, stops: [{ id: 'X', lat: 0, lng: -181 }] }), TypeError);
  assert.throws(() => optimiseRoute({ depot: { lat: 'a', lng: 0 }, stops: [] }), TypeError);
  assert.throws(() => optimiseRoute({ depot, stops: [{ id: 'X', lat: null, lng: 0 }] }), TypeError);
});

test('capacity check flags an overloaded vehicle', () => {
  const route = optimiseRoute({
    depot,
    stops: [{ id: 'A', lat: 0, lng: 1, load_kg: 600 }, { id: 'B', lat: 0, lng: 2, load_kg: 500 }],
    capacity_kg: 1000
  });
  assert.equal(route.total_load_kg, 1100);
  assert.equal(route.over_capacity, true);
  assert.ok(route.warnings.some((w) => w.type === 'over_capacity'));
});

test('time window warnings for late arrivals, with service time and speed', () => {
  // ~111 km per degree at the equator; 1 degree at 60 km/h is ~111 minutes.
  const route = optimiseRoute({
    depot,
    stops: [
      { id: 'A', lat: 0, lng: 1, service_minutes: 10, window_end: '2026-12-16T09:00:00Z' },
      { id: 'B', lat: 0, lng: 2, window_start: '2026-12-16T13:00:00Z' }
    ],
    start_time: '2026-12-16T08:00:00Z',
    speed_kmh: 60,
    return_to_depot: false
  });
  assert.deepEqual(route.stops.map((s) => s.id), ['A', 'B']);
  const late = route.warnings.find((w) => w.type === 'late' && w.stop_id === 'A');
  assert.ok(late, 'A arrives after 09:00');
  // B arrives ~11:52, waits for 13:00 window
  const waited = route.stops[1];
  assert.equal(waited.wait_minutes > 0, true);
  assert.equal(waited.departure, '2026-12-16T13:00:00.000Z');
});

test('estimated minutes include driving and service time', () => {
  const route = optimiseRoute({
    depot,
    stops: [{ id: 'A', lat: 0, lng: 1, service_minutes: 15 }],
    speed_kmh: 60,
    return_to_depot: false
  });
  const drive = (haversineKm(depot, { lat: 0, lng: 1 }) / 60) * 60;
  assert.equal(route.estimated_minutes, Math.round(drive + 15));
});
