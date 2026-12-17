// Transportation management rules: carrier rate shopping and single-vehicle route optimisation.
// Pure and deterministic: no database, no clock, no external APIs. Bad input throws TypeError
// (the route turns that into a 400 with the message).

const DEFAULT_VOLUMETRIC_DIVISOR = 5000; // cm3 per kg, the common courier divisor
const DEFAULT_SPEED_KMH = 40;
const EARTH_RADIUS_KM = 6371;
const EPSILON = 1e-9;
const MAX_STOPS = 500;
const MAX_TWO_OPT_PASSES = 200;
const DAY_MS = 86400000;
const MINUTE_MS = 60000;

const round = (value, places = 2) => {
  const factor = 10 ** places;
  return Math.round((value + Number.EPSILON) * factor) / factor;
};

const isNumber = (value) => typeof value === 'number' && Number.isFinite(value);

const nonNegative = (value, label, fallback) => {
  if (value == null || value === '') {
    if (fallback !== undefined) return fallback;
    throw new TypeError(`${label} is required`);
  }
  const number = Number(value);
  if (!Number.isFinite(number) || number < 0) throw new TypeError(`${label} must be a number of 0 or more`);
  return number;
};

const positive = (value, label, fallback) => {
  const number = nonNegative(value, label, fallback);
  if (number <= 0) throw new TypeError(`${label} must be more than 0`);
  return number;
};

const DATE_ONLY = /^\d{4}-\d{2}-\d{2}$/;

const parseDate = (value, label) => {
  if (typeof value !== 'string' || !DATE_ONLY.test(value)) throw new TypeError(`${label} must be a date like 2026-12-31`);
  const ms = Date.parse(`${value}T00:00:00Z`);
  if (!Number.isFinite(ms) || new Date(ms).toISOString().slice(0, 10) !== value) {
    throw new TypeError(`${label} is not a real date`);
  }
  return ms;
};

const parseTime = (value, label) => {
  const ms = typeof value === 'string' ? Date.parse(value) : NaN;
  if (!Number.isFinite(ms)) throw new TypeError(`${label} must be a date and time`);
  return ms;
};

// ------------------------------------------------------------------ rate cards

const sortedBands = (rows, key, label) => {
  if (rows == null) return [];
  if (!Array.isArray(rows)) throw new TypeError(`${label} must be a list`);
  return rows
    .map((row, index) => {
      const limit = positive(row?.[key], `${label} row ${index + 1} limit`);
      return key === 'max_kg'
        ? { max_kg: limit, per_kg: nonNegative(row.per_kg, `${label} row ${index + 1} price per kg`) }
        : { max_km: limit, fee: nonNegative(row.fee, `${label} row ${index + 1} fee`, 0) };
    })
    .sort((a, b) => a[key] - b[key]);
};

// Checks and tidies one rate card. Used before saving and before pricing.
const normaliseRateCard = (card) => {
  if (!card || typeof card !== 'object') throw new TypeError('Each rate card must be an object');
  const carrier = typeof card.carrier === 'string' ? card.carrier.trim() : '';
  if (!carrier) throw new TypeError('Enter the carrier name');
  const zones = card.zones == null ? [] : card.zones;
  if (!Array.isArray(zones) || zones.some((zone) => typeof zone !== 'string' || !zone.trim())) {
    throw new TypeError('Zones must be a list of names');
  }
  const distanceBands = sortedBands(card.distance_bands, 'max_km', 'Distance bands');
  if (!zones.length && !distanceBands.length) throw new TypeError('Add at least one zone or distance band');
  const weightBreaks = sortedBands(card.weight_breaks, 'max_kg', 'Weight breaks');
  if (!weightBreaks.length) throw new TypeError('Add at least one weight break');
  const transitDays = nonNegative(card.transit_days, 'Transit days');
  if (!Number.isInteger(transitDays)) throw new TypeError('Transit days must be a whole number');

  return {
    id: card.id ?? null,
    carrier,
    service: typeof card.service === 'string' && card.service.trim() ? card.service.trim() : 'Standard',
    zones: [...new Set(zones.map((zone) => zone.trim()))],
    distance_bands: distanceBands,
    weight_breaks: weightBreaks,
    base_fee: nonNegative(card.base_fee, 'Base fee', 0),
    min_charge: nonNegative(card.min_charge, 'Minimum charge', 0),
    fuel_surcharge_pct: nonNegative(card.fuel_surcharge_pct, 'Fuel surcharge', 0),
    transit_days: transitDays,
    volumetric_divisor: positive(card.volumetric_divisor, 'Volumetric divisor', DEFAULT_VOLUMETRIC_DIVISOR)
  };
};

// Volumetric weight = L x W x H (cm) / divisor. The carrier bills the higher of that and the actual weight.
const chargeableWeight = (shipment, divisor = DEFAULT_VOLUMETRIC_DIVISOR) => {
  const actual = positive(shipment?.weight_kg, 'Weight');
  const dims = ['length_cm', 'width_cm', 'height_cm'].map((key) => nonNegative(shipment[key], key.replace('_cm', ''), 0));
  const volumetric = dims.every((dim) => dim > 0) ? round((dims[0] * dims[1] * dims[2]) / divisor, 3) : 0;
  return { actual_kg: actual, volumetric_kg: volumetric, chargeable_kg: Math.max(actual, volumetric) };
};

// Price one card for a lane and weight. Returns null when the card does not serve the lane or weight.
const priceCard = (rawCard, { zone, distance_km, chargeable_kg }) => {
  const card = normaliseRateCard(rawCard);
  let laneFee = null;
  if (zone != null && card.zones.includes(String(zone).trim())) laneFee = 0;
  if (laneFee === null && distance_km != null) {
    const band = card.distance_bands.find((row) => distance_km <= row.max_km);
    if (band) laneFee = band.fee;
  }
  if (laneFee === null) return null;

  const weightBreak = card.weight_breaks.find((row) => chargeable_kg <= row.max_kg);
  if (!weightBreak) return null;

  const freight = card.base_fee + laneFee + chargeable_kg * weightBreak.per_kg;
  const subtotal = round(Math.max(card.min_charge, freight));
  const fuel = round((subtotal * card.fuel_surcharge_pct) / 100);
  return {
    rate_card_id: card.id,
    carrier: card.carrier,
    service: card.service,
    chargeable_kg,
    lane_fee: laneFee,
    per_kg: weightBreak.per_kg,
    subtotal,
    fuel_surcharge: fuel,
    total: round(subtotal + fuel),
    transit_days: card.transit_days
  };
};

const cardName = (quote) => `${quote.carrier}|${quote.service}|${quote.rate_card_id ?? ''}`;
const byCost = (a, b) => a.total - b.total || a.transit_days - b.transit_days || cardName(a).localeCompare(cardName(b));
const bySpeed = (a, b) => a.transit_days - b.transit_days || a.total - b.total || cardName(a).localeCompare(cardName(b));

const readShipment = (shipment) => {
  if (!shipment || typeof shipment !== 'object') throw new TypeError('Send the shipment details');
  const zone = typeof shipment.zone === 'string' && shipment.zone.trim() ? shipment.zone.trim() : null;
  const distance = shipment.distance_km == null ? null : nonNegative(shipment.distance_km, 'Distance');
  if (zone === null && distance === null) throw new TypeError('Enter the destination zone or the distance');
  const shipMs = parseDate(shipment.ship_date, 'Ship date');
  const requiredMs = shipment.required_by == null || shipment.required_by === ''
    ? null
    : parseDate(shipment.required_by, 'Required-by date');
  return { zone, distance, shipMs, requiredMs };
};

// All quotes for a shipment, cheapest first and fastest first, minus the cards that cannot carry it
// or that would arrive after the required-by date. Transit days are calendar days.
const shopRates = (cards, shipment) => {
  if (!Array.isArray(cards)) throw new TypeError('Rate cards must be a list');
  const { zone, distance, shipMs, requiredMs } = readShipment(shipment);
  const headline = chargeableWeight(shipment, positive(shipment.volumetric_divisor, 'Volumetric divisor', DEFAULT_VOLUMETRIC_DIVISOR));

  const quotes = [];
  const excluded = [];
  cards.forEach((raw) => {
    const card = normaliseRateCard(raw);
    const { chargeable_kg } = chargeableWeight(shipment, card.volumetric_divisor);
    const quote = priceCard(card, { zone, distance_km: distance, chargeable_kg });
    if (!quote) {
      excluded.push({ rate_card_id: card.id, carrier: card.carrier, service: card.service, reason: 'no_rate' });
      return;
    }
    const deliveryMs = shipMs + quote.transit_days * DAY_MS;
    const delivery_date = new Date(deliveryMs).toISOString().slice(0, 10);
    if (requiredMs !== null && deliveryMs > requiredMs) {
      excluded.push({ rate_card_id: card.id, carrier: card.carrier, service: card.service, reason: 'misses_date', delivery_date });
      return;
    }
    quotes.push({ ...quote, delivery_date });
  });

  return {
    actual_kg: headline.actual_kg,
    volumetric_kg: headline.volumetric_kg,
    chargeable_kg: headline.chargeable_kg,
    by_cost: [...quotes].sort(byCost),
    by_speed: [...quotes].sort(bySpeed),
    excluded
  };
};

// ------------------------------------------------------------------ routing

const toRadians = (degrees) => (degrees * Math.PI) / 180;

const haversineKm = (a, b) => {
  const dLat = toRadians(b.lat - a.lat);
  const dLng = toRadians(b.lng - a.lng);
  const h = Math.sin(dLat / 2) ** 2 + Math.cos(toRadians(a.lat)) * Math.cos(toRadians(b.lat)) * Math.sin(dLng / 2) ** 2;
  return 2 * EARTH_RADIUS_KM * Math.asin(Math.min(1, Math.sqrt(h)));
};

const readPoint = (point, label) => {
  const lat = point?.lat;
  const lng = point?.lng;
  if (!isNumber(lat) || lat < -90 || lat > 90) throw new TypeError(`${label} needs a latitude between -90 and 90`);
  if (!isNumber(lng) || lng < -180 || lng > 180) throw new TypeError(`${label} needs a longitude between -180 and 180`);
  return { lat, lng };
};

const readStop = (stop, index) => {
  const label = `Stop ${index + 1}`;
  const point = readPoint(stop, label);
  return {
    id: stop.id == null || stop.id === '' ? String(index + 1) : String(stop.id),
    ...point,
    load_kg: nonNegative(stop.load_kg, `${label} load`, 0),
    service_minutes: nonNegative(stop.service_minutes, `${label} service minutes`, 0),
    window_start: stop.window_start ? parseTime(stop.window_start, `${label} window start`) : null,
    window_end: stop.window_end ? parseTime(stop.window_end, `${label} window end`) : null
  };
};

// Distance matrix: index 0 is the depot, 1..n are the stops.
const distanceMatrix = (points) => points.map((a) => points.map((b) => haversineKm(a, b)));

const pathKm = (order, dist, closed) => {
  let total = 0;
  let previous = 0;
  order.forEach((node) => {
    total += dist[previous][node];
    previous = node;
  });
  return closed && order.length ? total + dist[previous][0] : total;
};

// Nearest neighbour from the depot; ties go to the stop given first, so the answer is stable.
const nearestNeighbour = (count, dist) => {
  const left = new Set(Array.from({ length: count }, (_, i) => i + 1));
  const order = [];
  let current = 0;
  while (left.size) {
    let best = null;
    left.forEach((node) => {
      if (best === null || dist[current][node] < dist[current][best] - EPSILON) best = node;
    });
    order.push(best);
    left.delete(best);
    current = best;
  }
  return order;
};

// 2-opt: reverse order[i..k] while that shortens the route. Open routes have no edge after the last stop.
const twoOpt = (start, dist, closed) => {
  const order = [...start];
  const n = order.length;
  const at = (index) => (index < 0 ? 0 : index >= n ? (closed ? 0 : null) : order[index]);
  for (let pass = 0; pass < MAX_TWO_OPT_PASSES; pass += 1) {
    let improved = false;
    for (let i = 0; i < n - 1; i += 1) {
      for (let k = i + 1; k < n; k += 1) {
        const before = at(i - 1);
        const after = at(k + 1);
        const removed = dist[before][order[i]] + (after === null ? 0 : dist[order[k]][after]);
        const added = dist[before][order[k]] + (after === null ? 0 : dist[order[i]][after]);
        if (added < removed - EPSILON) {
          const reversed = order.slice(i, k + 1).reverse();
          order.splice(i, reversed.length, ...reversed);
          improved = true;
        }
      }
    }
    if (!improved) break;
  }
  return order;
};

const isoAt = (startMs, minutes) => new Date(Math.round(startMs + minutes * MINUTE_MS)).toISOString();

// Walk the ordered route: distances, clock, waiting for windows, late warnings.
const scheduleRoute = (order, stops, dist, { closed, speedKmh, startMs }) => {
  const minutesFor = (km) => (km / speedKmh) * 60;
  const warnings = [];
  let clock = 0;
  let cumulative = 0;
  let previous = 0;

  const rows = order.map((node, sequence) => {
    const stop = stops[node - 1];
    const legKm = dist[previous][node];
    cumulative += legKm;
    clock += minutesFor(legKm);
    const arrival = clock;
    let wait = 0;
    if (startMs !== null && stop.window_start !== null) {
      const opensAt = (stop.window_start - startMs) / MINUTE_MS;
      if (opensAt > clock) wait = opensAt - clock;
    }
    if (startMs !== null && stop.window_end !== null) {
      const closesAt = (stop.window_end - startMs) / MINUTE_MS;
      if (arrival > closesAt + EPSILON) {
        warnings.push({ type: 'late', stop_id: stop.id, minutes_late: round(arrival - closesAt, 0) });
      }
    }
    clock = arrival + wait + stop.service_minutes;
    previous = node;
    return {
      sequence: sequence + 1,
      id: stop.id,
      lat: stop.lat,
      lng: stop.lng,
      load_kg: stop.load_kg,
      leg_km: round(legKm),
      cumulative_km: round(cumulative),
      arrival_minute: round(arrival, 1),
      wait_minutes: round(wait, 1),
      ...(startMs !== null ? { arrival: isoAt(startMs, arrival), departure: isoAt(startMs, clock) } : {})
    };
  });

  let returnKm = 0;
  if (closed && order.length) {
    returnKm = dist[previous][0];
    cumulative += returnKm;
    clock += minutesFor(returnKm);
  }
  return { rows, warnings, totalKm: cumulative, returnKm, minutes: clock };
};

// Order one vehicle's stops: nearest neighbour (or the given order with keep_order), then 2-opt.
const optimiseRoute = (input) => {
  if (!input || typeof input !== 'object') throw new TypeError('Send the depot and stops');
  const depot = readPoint(input.depot, 'Depot');
  if (!Array.isArray(input.stops)) throw new TypeError('Stops must be a list');
  if (input.stops.length > MAX_STOPS) throw new TypeError(`Send at most ${MAX_STOPS} stops`);
  const stops = input.stops.map(readStop);
  const closed = input.return_to_depot !== false;
  const speedKmh = positive(input.speed_kmh, 'Speed', DEFAULT_SPEED_KMH);
  const capacity = input.capacity_kg == null ? null : positive(input.capacity_kg, 'Vehicle capacity');
  const startMs = input.start_time ? parseTime(input.start_time, 'Start time') : null;

  const dist = distanceMatrix([depot, ...stops]);
  const initial = input.keep_order ? stops.map((_, i) => i + 1) : nearestNeighbour(stops.length, dist);
  const order = input.improve === false ? initial : twoOpt(initial, dist, closed);
  const initialKm = pathKm(initial, dist, closed);

  const schedule = scheduleRoute(order, stops, dist, { closed, speedKmh, startMs });
  const warnings = [...schedule.warnings];
  const totalLoad = round(stops.reduce((sum, stop) => sum + stop.load_kg, 0), 3);
  const overCapacity = capacity !== null && totalLoad > capacity + EPSILON;
  if (overCapacity) warnings.unshift({ type: 'over_capacity', load_kg: totalLoad, capacity_kg: capacity });
  if (startMs === null && stops.some((stop) => stop.window_start !== null || stop.window_end !== null)) {
    warnings.push({ type: 'windows_ignored', message: 'Add a start time to check delivery windows' });
  }

  return {
    stops: schedule.rows,
    total_km: round(schedule.totalKm),
    return_km: round(schedule.returnKm),
    estimated_minutes: Math.round(schedule.minutes),
    improved_by_km: round(Math.max(0, initialKm - schedule.totalKm)),
    total_load_kg: totalLoad,
    capacity_kg: capacity,
    over_capacity: overCapacity,
    return_to_depot: closed,
    speed_kmh: speedKmh,
    warnings
  };
};

module.exports = {
  DEFAULT_VOLUMETRIC_DIVISOR,
  MAX_STOPS,
  haversineKm,
  normaliseRateCard,
  chargeableWeight,
  priceCard,
  shopRates,
  optimiseRoute
};
