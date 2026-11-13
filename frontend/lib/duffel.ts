// Server side (plus pure helpers the tests use): flight and hotel booking through the company's own
// Duffel account. Duffel holds the airline and hotel relationships and takes payment from the company's
// Duffel balance; Get-ly only sends the search and the order with the company's token (read from Vault
// by revenue.travel_server_context).
//
// Request shapes follow Duffel's public API reference (Duffel-Version: v2). Not yet run against a real
// Duffel account; fields we could not confirm against a live response are marked "unverified".

export const DUFFEL_API = 'https://api.duffel.com';
export const DUFFEL_VERSION = 'v2';

export class DuffelError extends Error {
  status: number;
  constructor(message: string, status = 502) { super(message); this.status = status; }
}

export async function duffel<T = any>(token: string, method: 'GET' | 'POST', path: string, body?: unknown): Promise<T> {
  const controller = new AbortController();
  const timer = setTimeout(() => controller.abort(), 25000);
  try {
    const response = await fetch(`${DUFFEL_API}${path}`, {
      method,
      headers: {
        Authorization: `Bearer ${token}`,
        'Duffel-Version': DUFFEL_VERSION,
        Accept: 'application/json',
        'Content-Type': 'application/json'
      },
      body: body ? JSON.stringify(body) : undefined,
      signal: controller.signal,
      redirect: 'error'
    });
    const json: any = await response.json().catch(() => null);
    if (!response.ok) {
      if (response.status === 401) throw new DuffelError('Duffel refused the access token. Check it in Travel, Booking partner.');
      if (response.status === 403) throw new DuffelError('Your Duffel account doesn’t have access to this yet. Ask Duffel to turn it on.');
      const msg = json?.errors?.[0]?.message || json?.errors?.[0]?.title;
      throw new DuffelError(`Duffel said: ${typeof msg === 'string' ? msg.slice(0, 240) : `error ${response.status}`}`);
    }
    return json as T;
  } catch (err: any) {
    if (err instanceof DuffelError) throw err;
    throw new DuffelError(err?.name === 'AbortError' ? 'Duffel took too long to answer' : 'Duffel couldn’t be reached');
  } finally {
    clearTimeout(timer);
  }
}

export type Cabin = 'economy' | 'premium_economy' | 'business' | 'first';
const RANK: Record<Cabin, number> = { economy: 0, premium_economy: 1, business: 2, first: 3 };
const CABIN_NAME: Record<Cabin, string> = { economy: 'economy', premium_economy: 'premium economy', business: 'business', first: 'first' };

// POST /air/offer_requests?return_offers=true
export function offerRequestBody(q: { origin: string; destination: string; depart: string; returnDate?: string | null; passengers: number; cabin: Cabin }) {
  const slices = [{ origin: q.origin, destination: q.destination, departure_date: q.depart }];
  if (q.returnDate) slices.push({ origin: q.destination, destination: q.origin, departure_date: q.returnDate });
  return {
    data: {
      slices,
      passengers: Array.from({ length: Math.max(1, Math.min(q.passengers, 9)) }, () => ({ type: 'adult' })),
      cabin_class: q.cabin,
      max_connections: 1
    }
  };
}

export type Policy = { short_class: Cabin; long_class: Cabin; long_haul_hours: number; currency: string } | null;
export type TripFacts = { flight_hours: number | null; est_transport: number; currency: string };
export type Flag = { code: string; reason: string };

// The cabin an offer is sold in: the highest cabin on any segment (unverified: per-passenger cabin_class
// on segments is where Duffel puts it in the samples we read).
export function offerCabin(offer: any): Cabin {
  let best: Cabin = 'economy';
  for (const s of offer?.slices || []) for (const seg of s?.segments || []) for (const p of seg?.passengers || []) {
    const c = p?.cabin_class as Cabin;
    if (c in RANK && RANK[c] > RANK[best]) best = c;
  }
  return best;
}

const durationHours = (iso: string | undefined) => {
  const m = /^P(?:(\d+)D)?T?(?:(\d+)H)?(?:(\d+)M)?$/.exec(iso || '');
  return m ? Number(m[1] || 0) * 24 + Number(m[2] || 0) + Number(m[3] || 0) / 60 : 0;
};

// Checks an offer against the travel policy (allowed cabin by flight length) and the approved estimate
export function policyFlags(offer: any, trip: TripFacts, policy: Policy): Flag[] {
  const flags: Flag[] = [];
  const hours = trip.flight_hours || Math.max(0, ...((offer?.slices || []).map((s: any) => durationHours(s?.duration))));
  if (policy) {
    const allowed = hours >= Number(policy.long_haul_hours || 0) && Number(policy.long_haul_hours) > 0 ? policy.long_class : policy.short_class;
    const cabin = offerCabin(offer);
    if (allowed in RANK && RANK[cabin] > RANK[allowed]) {
      flags.push({ code: 'cabin', reason: `Sold in ${CABIN_NAME[cabin]}; the travel policy allows ${CABIN_NAME[allowed]} for a ${Math.round(hours)} hour flight` });
    }
  }
  const total = Number(offer?.total_amount || 0);
  const currency = String(offer?.total_currency || '').toUpperCase();
  if (trip.est_transport > 0) {
    if (currency && currency !== trip.currency) {
      flags.push({ code: 'currency', reason: `Priced in ${currency}, the trip estimate is in ${trip.currency}. Check the fare against the estimate.` });
    } else if (total > trip.est_transport * 1.0001) {
      flags.push({ code: 'fare', reason: `Fare ${total.toFixed(2)} ${currency} is over the approved estimate of ${trip.est_transport.toFixed(2)} ${trip.currency}` });
    }
  }
  return flags;
}

// What the panel shows for an offer
export function offerSummary(offer: any, trip: TripFacts, policy: Policy) {
  const slices = (offer?.slices || []).map((s: any) => {
    const segs = s?.segments || [];
    const first = segs[0] || {};
    const last = segs[segs.length - 1] || {};
    return {
      from: first?.origin?.iata_code || '', to: last?.destination?.iata_code || '',
      departs: first?.departing_at || '', arrives: last?.arriving_at || '',
      stops: Math.max(0, segs.length - 1), duration: s?.duration || '',
      flights: segs.map((g: any) => `${g?.marketing_carrier?.iata_code || ''}${g?.marketing_carrier_flight_number || ''}`).filter(Boolean)
    };
  });
  const flags = policyFlags(offer, trip, policy);
  return {
    id: String(offer?.id || ''),
    airline: offer?.owner?.name || '',
    total: Number(offer?.total_amount || 0),
    currency: String(offer?.total_currency || '').toUpperCase(),
    cabin: offerCabin(offer),
    expires_at: offer?.expires_at || null,
    // unverified: payment_requirements.requires_instant_payment decides whether a hold is possible
    can_hold: offer?.payment_requirements?.requires_instant_payment === false,
    slices,
    flags,
    in_policy: flags.length === 0
  };
}

export type Passenger = { title: string; given_name: string; family_name: string; gender: 'm' | 'f'; born_on: string; email: string; phone_number: string };

// POST /air/orders. Instant orders pay from the company's Duffel balance; holds are paid later in Duffel.
export function orderBody(offer: any, passenger: Passenger, type: 'instant' | 'hold') {
  const passengerId = offer?.passengers?.[0]?.id;
  return {
    data: {
      type,
      selected_offers: [offer.id],
      passengers: [{ id: passengerId, ...passenger }],
      ...(type === 'instant' ? { payments: [{ type: 'balance', currency: offer.total_currency, amount: offer.total_amount }] } : {})
    }
  };
}

export function orderFacts(order: any) {
  return {
    provider_order_id: String(order?.id || ''),
    booking_ref: order?.booking_reference || null,
    carrier: order?.owner?.name || null,
    amount: Number(order?.total_amount || 0),
    currency: String(order?.total_currency || '').toUpperCase(),
    documents: (order?.documents || []).map((d: any) => ({ type: d?.type || '', unique_identifier: d?.unique_identifier || '' })),
    pay_by: order?.payment_status?.payment_required_by || null
  };
}

// POST /stays/search (Duffel Stays). Duffel grants Stays access per account, so this only runs when an
// admin has switched it on in Booking partner. Unverified: result field names below.
export function staysSearchBody(q: { latitude: number; longitude: number; checkIn: string; checkOut: string; radiusKm?: number }) {
  return {
    data: {
      rooms: 1,
      guests: [{ type: 'adult' }],
      check_in_date: q.checkIn,
      check_out_date: q.checkOut,
      location: { radius: q.radiusKm || 5, geographic_coordinates: { latitude: q.latitude, longitude: q.longitude } }
    }
  };
}

export function staySummary(result: any, nightlyCap: number | null, nights: number) {
  const total = Number(result?.cheapest_rate_total_amount || 0);
  const nightly = nights > 0 ? total / nights : total;
  return {
    id: String(result?.id || ''),
    name: result?.accommodation?.name || 'Hotel',
    rating: result?.accommodation?.rating ?? null,
    address: [result?.accommodation?.location?.address?.line_one, result?.accommodation?.location?.address?.city_name].filter(Boolean).join(', '),
    total,
    nightly: Math.round(nightly * 100) / 100,
    currency: String(result?.cheapest_rate_currency || '').toUpperCase(),
    over_cap: nightlyCap !== null && nightlyCap > 0 && nightly > nightlyCap
  };
}
