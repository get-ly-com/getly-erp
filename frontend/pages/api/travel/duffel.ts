import type { NextApiRequest, NextApiResponse } from 'next';
import type { SupabaseClient } from '@supabase/supabase-js';
import {
  type Cabin, DuffelError, duffel, offerRequestBody, offerSummary, orderBody, orderFacts, policyFlags, staySummary, staysSearchBody
} from '@/lib/duffel';
import { RouteError, limit, sendError, signedIn, subOf } from '@/lib/serverDb';

// POST /api/travel/duffel
//   { tenant, trip, action: 'flights', origin, destination, depart, return?, cabin }  -> offers with a policy check each
//   { tenant, trip, action: 'book', offer, type: 'instant'|'hold', reason?, passenger: {...} } -> saves the order on the trip
//   { tenant, trip, action: 'hotels', latitude, longitude }  -> Duffel Stays results (only if Stays is switched on)
// The Duffel token is read from Vault by revenue.travel_server_context, which only answers this server.
// Booking a hotel is not built yet: Stays needs a quote step and access that Duffel grants per account.

const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const IATA = /^[A-Z]{3}$/;
const DATE = /^\d{4}-\d{2}-\d{2}$/;
const CABINS: Cabin[] = ['economy', 'premium_economy', 'business', 'first'];

const serverKey = () => {
  const key = process.env.EINVOICE_SERVER_KEY || '';
  if (key.length < 32) throw new RouteError('Travel booking isn’t switched on for this server yet', 503);
  return key;
};

async function rpc<T = any>(db: SupabaseClient, name: string, args: Record<string, unknown>): Promise<T> {
  const { data, error } = await db.schema('revenue').rpc(name, args);
  if (error) throw new RouteError(error.message || 'That didn’t work', error.code === '42501' ? 403 : 400);
  return data as T;
}

const tripFacts = (ctx: any) => ({
  flight_hours: ctx.trip.flight_hours ? Number(ctx.trip.flight_hours) : null,
  est_transport: Number(ctx.trip.est_transport || 0),
  currency: String(ctx.trip.currency || 'USD')
});

export default async function handler(req: NextApiRequest, res: NextApiResponse) {
  if (req.method !== 'POST') return res.status(405).json({ error: 'Use POST' });
  try {
    const { token, tenant, db } = signedIn(req);
    const key = serverKey();
    limit(`duffel:${subOf(token) || token.slice(-16)}`, 20);
    const body = req.body || {};
    const trip = String(body.trip || '');
    if (!UUID.test(trip)) throw new RouteError('Trip not found', 404);
    const ctx = await rpc<any>(db, 'travel_server_context', { p_key: key, p_tenant: tenant, p_trip: trip });

    if (body.action === 'flights') {
      const origin = String(body.origin || '').trim().toUpperCase();
      const destination = String(body.destination || '').trim().toUpperCase();
      const depart = String(body.depart || '');
      const back = body.return ? String(body.return) : null;
      const cabin = (CABINS.includes(body.cabin) ? body.cabin : 'economy') as Cabin;
      if (!IATA.test(origin) || !IATA.test(destination)) throw new RouteError('Use 3-letter airport or city codes, like LHR or NYC');
      if (!DATE.test(depart) || (back && (!DATE.test(back) || back < depart))) throw new RouteError('Check the travel dates');
      const out = await duffel<any>(ctx.secret, 'POST', '/air/offer_requests?return_offers=true',
        offerRequestBody({ origin, destination, depart, returnDate: back, passengers: 1, cabin }));
      const facts = tripFacts(ctx);
      const offers = ((out?.data?.offers || []) as any[])
        .map((o) => offerSummary(o, facts, ctx.policy))
        .sort((a, b) => Number(b.in_policy) - Number(a.in_policy) || a.total - b.total)
        .slice(0, 30);
      return res.status(200).json({ mode: ctx.mode, offers });
    }

    if (body.action === 'book') {
      if (!['approved', 'booked'].includes(ctx.trip.status)) throw new RouteError('Book the trip once it is approved');
      const offerId = String(body.offer || '');
      if (!/^off_[A-Za-z0-9]{6,}$/.test(offerId)) throw new RouteError('Choose a flight first');
      const type = body.type === 'hold' ? 'hold' : 'instant';
      const p = body.passenger || {};
      const passenger = {
        title: ['mr', 'ms', 'mrs', 'miss', 'dr'].includes(p.title) ? p.title : 'mr',
        given_name: String(p.given_name || ctx.traveller.first_name || '').trim().slice(0, 60),
        family_name: String(p.family_name || ctx.traveller.last_name || '').trim().slice(0, 60),
        gender: (p.gender === 'f' ? 'f' : 'm') as 'm' | 'f',
        born_on: String(p.born_on || ''),
        email: String(p.email || ctx.traveller.email || '').trim().slice(0, 200),
        phone_number: String(p.phone_number || ctx.traveller.phone || '').replace(/[\s-]/g, '')
      };
      if (!passenger.given_name || !passenger.family_name) throw new RouteError('Enter the traveller’s name as on their passport');
      if (!DATE.test(passenger.born_on)) throw new RouteError('Enter the traveller’s date of birth');
      if (!/^\S+@\S+\.\S+$/.test(passenger.email)) throw new RouteError('Enter the traveller’s email');
      if (!/^\+\d{6,15}$/.test(passenger.phone_number)) throw new RouteError('Enter the traveller’s phone with the country code, like +44 7700 900123');

      // The price can change after the search: fetch the offer again and check it as it is now
      const fresh = (await duffel<any>(ctx.secret, 'GET', `/air/offers/${encodeURIComponent(offerId)}`))?.data;
      if (!fresh?.id) throw new RouteError('That fare is no longer available. Search again.');
      const flags = policyFlags(fresh, tripFacts(ctx), ctx.policy);
      const reason = String(body.reason || '').trim().slice(0, 1000);
      if (flags.length && reason.length < 3) throw new RouteError('This fare is outside the travel policy. Add a reason to book it.');
      if (type === 'hold' && fresh?.payment_requirements?.requires_instant_payment !== false) throw new RouteError('This airline needs payment now, so the fare can’t be held');

      const order = (await duffel<any>(ctx.secret, 'POST', '/air/orders', orderBody(fresh, passenger, type)))?.data;
      const facts = orderFacts(order);
      const first = fresh.slices?.[0]?.segments?.[0];
      const saved = await rpc<any>(db, 'record_partner_booking', { p_key: key, p_tenant: tenant, p_trip: trip, p_data: {
        ...facts, kind: 'flight', order_type: type, out_of_policy: flags.length > 0, policy_flags: flags, reason: reason || null,
        summary: `${fresh.slices?.map((s: any) => `${s?.origin?.iata_code || ''}-${s?.destination?.iata_code || ''}`).join(', ')}${first?.departing_at ? ` departing ${first.departing_at}` : ''}`
      } });
      return res.status(200).json({ booking: saved, mode: ctx.mode });
    }

    if (body.action === 'hotels') {
      if (!ctx.stays_enabled) throw new RouteError('Hotel search is off. Duffel turns on Stays per account; once they do, an admin can switch it on in Booking partner.');
      const latitude = Number(body.latitude);
      const longitude = Number(body.longitude);
      if (!(Math.abs(latitude) <= 90) || !(Math.abs(longitude) <= 180) || body.latitude === '' || body.longitude === '') {
        throw new RouteError('Enter where to search: latitude and longitude of the meeting place');
      }
      if (!(Number(ctx.trip.nights) > 0)) throw new RouteError('This trip has no hotel nights');
      const out = await duffel<any>(ctx.secret, 'POST', '/stays/search',
        staysSearchBody({ latitude, longitude, checkIn: ctx.trip.depart_date, checkOut: ctx.trip.return_date }));
      const tier = Number(ctx.policy?.city_tier || ctx.policy?.default_tier || 0);
      const cap = tier >= 1 && tier <= 3 ? Number(ctx.policy?.hotel_caps?.[tier - 1]) || null : null;
      const results = ((out?.data?.results || []) as any[]).map((r) => staySummary(r, cap, Number(ctx.trip.nights)))
        .sort((a, b) => Number(a.over_cap) - Number(b.over_cap) || a.total - b.total).slice(0, 30);
      return res.status(200).json({ mode: ctx.mode, cap, results });
    }

    throw new RouteError('Unknown action');
  } catch (err) {
    sendError(res, err instanceof DuffelError ? new RouteError(err.message, err.status) : err);
  }
}
