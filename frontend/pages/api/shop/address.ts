import type { NextApiRequest, NextApiResponse } from 'next';
import { overLimit, userClient } from '@/lib/serverDb';
import { serverKey } from '@/lib/zatca/server';

// Address suggestions for the web shop checkout (Shop > Grow > Checkout, migration 1552).
//   GET /api/shop/address?slug=<shop>&q=<typed text>&country=<AE|optional>   -> { on, items: [{ id, label, address? }] }
//   GET /api/shop/address?slug=<shop>&id=<google place id>                   -> { address }
// 'osm': free OpenStreetMap data from Photon (komoot), which allows type-ahead use; results already hold the address.
// 'google': the shop's OWN Google Places key (read from Vault by commerce.shop_address_context; never sent to the
// browser). Address parts come back as { line1, line2, city, postcode, country, country_code }.

type Address = { line1: string; line2: string; city: string; postcode: string; country: string; country_code: string };
const SLUG = /^[a-z0-9][a-z0-9-]{1,38}[a-z0-9]$/;
const CACHE = new Map<string, { at: number; ctx: { provider: string; google_key: string | null } }>();

async function contextFor(slug: string) {
  const hit = CACHE.get(slug);
  if (hit && Date.now() - hit.at < 60000) return hit.ctx;
  const { data, error } = await userClient('').schema('commerce').rpc('shop_address_context', { p_key: serverKey(), p_slug: slug });
  if (error) throw new Error('off');
  const ctx = { provider: String(data?.provider || 'off'), google_key: data?.google_key ? String(data.google_key) : null };
  CACHE.set(slug, { at: Date.now(), ctx });
  if (CACHE.size > 2000) CACHE.clear();
  return ctx;
}

async function getJson(url: string, init: RequestInit = {}) {
  const r = await fetch(url, { ...init, signal: AbortSignal.timeout(6000), redirect: 'error' });
  if (!r.ok) throw new Error(`lookup ${r.status}`);
  return r.json();
}

async function photon(q: string, country: string) {
  const data = await getJson(`https://photon.komoot.io/api/?q=${encodeURIComponent(q)}&limit=8&lang=en&layer=house&layer=street`, { headers: { 'User-Agent': 'Get-ly shop checkout' } });
  const items = (data?.features || []).map((f: any, n: number) => {
    const p = f.properties || {};
    const line1 = [p.housenumber, p.street || (p.type === 'street' ? p.name : '')].filter(Boolean).join(' ') || p.name || '';
    const address: Address = {
      line1, line2: p.housenumber || p.street ? (p.name && p.name !== p.street ? p.name : '') : '',
      city: p.city || p.town || p.village || p.district || p.county || '', postcode: p.postcode || '',
      country: p.country || '', country_code: String(p.countrycode || '').toUpperCase()
    };
    return { id: `osm-${n}`, label: [address.line1, address.city, address.postcode, address.country].filter(Boolean).join(', '), address };
  }).filter((x: any) => x.address.line1 && (!country || !x.address.country_code || x.address.country_code === country));
  return items.slice(0, 5);
}

async function googleSuggest(key: string, q: string, country: string) {
  const data = await getJson('https://places.googleapis.com/v1/places:autocomplete', {
    method: 'POST',
    headers: { 'Content-Type': 'application/json', 'X-Goog-Api-Key': key },
    body: JSON.stringify({ input: q, includedPrimaryTypes: ['street_address', 'premise', 'subpremise', 'route'], ...(country ? { includedRegionCodes: [country.toLowerCase()] } : {}) })
  });
  return (data?.suggestions || []).filter((s: any) => s.placePrediction).slice(0, 5)
    .map((s: any) => ({ id: String(s.placePrediction.placeId), label: String(s.placePrediction.text?.text || '') }));
}

async function googleDetails(key: string, id: string): Promise<Address> {
  const data = await getJson(`https://places.googleapis.com/v1/places/${encodeURIComponent(id)}`, {
    headers: { 'X-Goog-Api-Key': key, 'X-Goog-FieldMask': 'addressComponents' }
  });
  const part = (type: string, short = false) => {
    const c = (data?.addressComponents || []).find((x: any) => (x.types || []).includes(type));
    return c ? String(short ? c.shortText : c.longText) : '';
  };
  return {
    line1: [part('street_number'), part('route')].filter(Boolean).join(' ') || part('premise'),
    line2: [part('subpremise'), part('sublocality')].filter(Boolean).join(', '),
    city: part('locality') || part('postal_town') || part('administrative_area_level_2'),
    postcode: part('postal_code'), country: part('country'), country_code: part('country', true).toUpperCase()
  };
}

export default async function handler(req: NextApiRequest, res: NextApiResponse) {
  res.setHeader('Cache-Control', 'private, no-store');
  if (req.method !== 'GET') return res.status(405).json({ error: 'Use GET' });
  const slug = String(req.query.slug || '').toLowerCase();
  const q = String(req.query.q || '').trim().slice(0, 120);
  const id = String(req.query.id || '');
  const countryRaw = String(req.query.country || '').trim().toUpperCase();
  const country = /^[A-Z]{2}$/.test(countryRaw) ? countryRaw : '';
  if (!SLUG.test(slug)) return res.status(400).json({ error: 'Unknown shop' });
  if (await overLimit(req, res, 'shopaddr', 30, 60)) return;
  // Also a daily cap per address, so one caller can't burn a shop's Places quota
  if (await overLimit(req, res, 'shopaddr-day', 400, 86400)) return;
  let ctx;
  try { ctx = await contextFor(slug); } catch { return res.status(200).json({ on: false, items: [] }); }
  if (ctx.provider === 'off') return res.status(200).json({ on: false, items: [] });
  try {
    if (id) {
      if (ctx.provider !== 'google' || !ctx.google_key || !/^[A-Za-z0-9_-]{10,300}$/.test(id)) return res.status(400).json({ error: 'Unknown address' });
      return res.status(200).json({ on: true, address: await googleDetails(ctx.google_key, id) });
    }
    if (q.length < 3) return res.status(200).json({ on: true, items: [] });
    const items = ctx.provider === 'google' && ctx.google_key ? await googleSuggest(ctx.google_key, q, country) : await photon(q, country);
    return res.status(200).json({ on: true, items });
  } catch {
    // A lookup that fails never blocks checkout: the shopper just types the address
    return res.status(200).json({ on: true, items: [] });
  }
}
