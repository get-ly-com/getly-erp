// Shippo (multi-carrier aggregator) through the company's own Shippo account. TEST tokens only for now:
// the database refuses shippo_live_ tokens and this adapter refuses anything that isn't shippo_test_.
//
// Request shapes follow Shippo's public API reference (POST /shipments, GET /rates/{id}, POST /transactions,
// POST /refunds, GET /tracks/{carrier}/{number}, auth "ShippoToken <token>"). Not yet run against a real
// Shippo account; fields we could not confirm against a live response are marked "unverified".
import { CarrierError } from './types';
import type { Address, CarrierContext, CarrierProvider, LabelRef, Parcel, Rate, TrackEvent, TrackResult, TrackStatus } from './types';

export const SHIPPO_API = 'https://api.goshippo.com';
const OBJECT_ID = /^[A-Za-z0-9_-]{6,64}$/;

async function shippo<T = any>(token: string | null, method: 'GET' | 'POST', path: string, body?: unknown, timeoutMs = 25000): Promise<T> {
  if (!token || !token.startsWith('shippo_test_')) throw new CarrierError('Only Shippo test tokens are switched on. Paste a test token in the courier settings.', 400);
  let response: Response;
  try {
    response = await fetch(`${SHIPPO_API}${path}`, {
      method,
      headers: { Authorization: `ShippoToken ${token}`, Accept: 'application/json', 'Content-Type': 'application/json' },
      body: body ? JSON.stringify(body) : undefined,
      signal: AbortSignal.timeout(timeoutMs),
      redirect: 'error'
    });
  } catch (err: any) {
    throw new CarrierError(err?.name === 'TimeoutError' || err?.name === 'AbortError' ? 'Shippo took too long to answer' : 'Shippo couldn’t be reached');
  }
  const json: any = await response.json().catch(() => null);
  if (!response.ok) {
    if (response.status === 401) throw new CarrierError('Shippo refused the token. Check it in the courier settings.');
    const msg = json?.detail || json?.messages?.[0]?.text || (json && typeof json === 'object' ? Object.values(json).flat().find((v) => typeof v === 'string') : null);
    throw new CarrierError(`Shippo said: ${typeof msg === 'string' ? msg.slice(0, 240) : `error ${response.status}`}`);
  }
  return json as T;
}

export const shippoAddress = (a: Address) => ({
  name: a.name, company: a.company || '', street1: a.street1, street2: a.street2 || '', city: a.city, state: a.state || '',
  zip: a.zip, country: a.country, phone: a.phone || '', email: a.email || ''
});

export function shippoParcels(parcels: Parcel[]) {
  if (!parcels.length) throw new CarrierError('Pack the order into cartons first', 400);
  return parcels.map((p) => {
    if (!(Number(p.weight_kg) > 0)) throw new CarrierError('Weigh every carton first', 400);
    if (!(Number(p.length_cm) > 0 && Number(p.width_cm) > 0 && Number(p.height_cm) > 0)) {
      throw new CarrierError('Add the size of every carton (length, width and height) to get Shippo rates', 400);
    }
    return { length: String(p.length_cm), width: String(p.width_cm), height: String(p.height_cm), distance_unit: 'cm', weight: String(p.weight_kg), mass_unit: 'kg' };
  });
}

// "USPS" -> usps, "DHL Express" -> dhl_express: the carrier code /tracks expects (unverified for every carrier)
export const carrierToken = (provider: string) => String(provider || '').trim().toLowerCase().replace(/[^a-z0-9]+/g, '_').replace(/^_|_$/g, '');

export function shippoRate(r: any): Rate {
  return {
    id: String(r?.object_id || ''), carrier: String(r?.provider || 'Carrier'), service: String(r?.servicelevel?.name || r?.servicelevel?.token || 'Service'),
    amount: r?.amount != null && r.amount !== '' ? Number(r.amount) : null, currency: r?.currency ? String(r.currency).toUpperCase() : null,
    est_days: Number.isFinite(Number(r?.estimated_days)) && r?.estimated_days != null ? Number(r.estimated_days) : null,
    carrier_token: carrierToken(r?.provider), shipment_id: r?.shipment ? String(r.shipment) : null
  };
}

const STATUS: Record<string, TrackStatus> = { PRE_TRANSIT: 'pre_transit', TRANSIT: 'in_transit', DELIVERED: 'delivered', RETURNED: 'returned', FAILURE: 'failure', UNKNOWN: 'unknown' };

export function shippoEvent(s: any): TrackEvent {
  let status = STATUS[String(s?.status || '').toUpperCase()] || 'unknown';
  if (status === 'in_transit' && /out_for_delivery/i.test(String(s?.substatus?.code || ''))) status = 'out_for_delivery';
  const loc = s?.location ? [s.location.city, s.location.state, s.location.country].filter(Boolean).join(', ') : '';
  return { status, detail: s?.status_details ? String(s.status_details).slice(0, 300) : null, location: loc || null, occurred_at: s?.status_date || null };
}

export function shippoTrack(body: any): TrackResult {
  const now = shippoEvent(body?.tracking_status || {});
  const events = (Array.isArray(body?.tracking_history) ? body.tracking_history : []).slice(-50).map(shippoEvent).reverse();
  return { ...now, events };
}

// The bits of a track_updated webhook we use. The status in it is not trusted: the route fetches it again.
export function shippoWebhook(body: any): { tracking_number: string; carrier: string; test: boolean } | null {
  if (body?.event !== 'track_updated') return null;
  const tracking = String(body?.data?.tracking_number || '');
  if (!/^[A-Za-z0-9_-]{4,60}$/.test(tracking)) return null;
  return { tracking_number: tracking, carrier: carrierToken(body?.data?.carrier), test: body?.test === true };
}

export const shippoCarrier: CarrierProvider = {
  code: 'shippo',
  name: 'Shippo',
  needsSecret: true,

  async rates(ctx: CarrierContext, req) {
    const out = await shippo<any>(ctx.secret, 'POST', '/shipments/', {
      address_from: shippoAddress(req.from), address_to: shippoAddress(req.to), parcels: shippoParcels(req.parcels), async: false
    });
    const rates = ((out?.rates || []) as any[]).map(shippoRate).filter((r) => OBJECT_ID.test(r.id));
    if (!rates.length) {
      const why = (out?.messages || []).map((m: any) => m?.text).filter(Boolean).join(' ');
      throw new CarrierError(`Shippo found no rates for this parcel${why ? `: ${String(why).slice(0, 200)}` : '. Check both addresses.'}`, 400);
    }
    return rates.sort((a, b) => (a.amount ?? 1e9) - (b.amount ?? 1e9));
  },

  async createLabel(ctx, req) {
    if (!OBJECT_ID.test(req.rateId)) throw new CarrierError('Choose a rate first', 400);
    // read the rate from Shippo, so the carrier, service and price come from them and not the browser
    const rate = shippoRate(await shippo<any>(ctx.secret, 'GET', `/rates/${encodeURIComponent(req.rateId)}`));
    const tx = await shippo<any>(ctx.secret, 'POST', '/transactions/', { rate: req.rateId, label_file_type: ctx.labelFormat, async: false });
    if (tx?.status !== 'SUCCESS' || !tx?.tracking_number || !tx?.label_url) {
      const why = (tx?.messages || []).map((m: any) => m?.text).filter(Boolean).join(' ');
      throw new CarrierError(`Shippo couldn’t make the label${why ? `: ${String(why).slice(0, 200)}` : ''}`);
    }
    return {
      carrier: rate.carrier, service: rate.service, amount: rate.amount, currency: rate.currency, est_days: rate.est_days,
      tracking_number: String(tx.tracking_number), tracking_url: /^https:\/\//.test(String(tx.tracking_url_provider || '')) ? String(tx.tracking_url_provider) : null,
      label_url: String(tx.label_url), label_format: ctx.labelFormat, provider_label_id: String(tx.object_id || ''),
      provider_rate_id: req.rateId, provider_shipment_id: rate.shipment_id || null, carrier_token: rate.carrier_token || null
    };
  },

  async cancelLabel(ctx, label: LabelRef) {
    if (!label.provider_label_id) throw new CarrierError('This label has no Shippo transaction to refund', 400);
    const out = await shippo<any>(ctx.secret, 'POST', '/refunds/', { transaction: label.provider_label_id, async: false });
    const status = String(out?.status || '').toUpperCase();
    if (status === 'ERROR' || !status) throw new CarrierError('Shippo refused to cancel this label');
    return { detail: status === 'SUCCESS' ? 'Refunded by Shippo' : `Refund ${status.toLowerCase()} with Shippo` };
  },

  async track(ctx, label) {
    const carrier = label.carrier_token || carrierToken(label.carrier);
    if (!carrier) throw new CarrierError('We don’t know which carrier to ask', 400);
    const out = await shippo<any>(ctx.secret, 'GET', `/tracks/${encodeURIComponent(carrier)}/${encodeURIComponent(label.tracking_number)}`, undefined, 15000);
    return shippoTrack(out);
  }
};
