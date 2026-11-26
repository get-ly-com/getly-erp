// Courier registry and shared helpers. Add a provider by implementing CarrierProvider (lib/carriers/types.ts),
// listing it here, and adding its code to the provider checks in migration 897.
import { CarrierError } from './types';
import type { Address, CarrierProvider, Parcel } from './types';
import { testCourier } from './testCourier';
import { shippoCarrier } from './shippo';

export * from './types';

export const CARRIERS: CarrierProvider[] = [testCourier, shippoCarrier];

export const carrierFor = (code: string) => {
  const found = CARRIERS.find((c) => c.code === code);
  if (!found) throw new CarrierError('That courier isn’t available', 400);
  return found;
};

const COUNTRIES: Record<string, string> = {
  'united kingdom': 'GB', uk: 'GB', 'great britain': 'GB', england: 'GB', scotland: 'GB', wales: 'GB',
  'united states': 'US', usa: 'US', 'united states of america': 'US', america: 'US',
  pakistan: 'PK', 'saudi arabia': 'SA', ksa: 'SA', 'united arab emirates': 'AE', uae: 'AE', canada: 'CA', australia: 'AU',
  india: 'IN', germany: 'DE', france: 'FR', ireland: 'IE', spain: 'ES', italy: 'IT', netherlands: 'NL', qatar: 'QA', bahrain: 'BH',
  kuwait: 'KW', oman: 'OM', egypt: 'EG', turkey: 'TR', 'new zealand': 'NZ', 'south africa': 'ZA', nigeria: 'NG', kenya: 'KE', bangladesh: 'BD'
};

export const countryCode = (raw: string | null | undefined) => {
  const text = String(raw || '').trim();
  if (/^[A-Za-z]{2}$/.test(text)) return text.toUpperCase();
  return COUNTRIES[text.toLowerCase()] || '';
};

const POSTCODE = /\b([A-Z]{1,2}\d[A-Z\d]? ?\d[A-Z]{2}|\d{4,6}(-\d{4})?)\b/i;

// Best guess at a structured address from what the database knows; the person checks it on the form.
export function guessAddress(known: any): Partial<Address> {
  const base: Partial<Address> = {
    name: known?.name || '', street1: known?.street1 || '', street2: known?.street2 || '', city: known?.city || '',
    zip: known?.zip || '', country: countryCode(known?.country), phone: known?.phone || '', email: known?.email || ''
  };
  if (base.street1 || !known?.text) return base;
  let lines = String(known.text).split(/\r?\n|,/).map((l) => l.trim()).filter(Boolean);
  if (lines.length && base.name && lines[0].toLowerCase() === String(base.name).toLowerCase()) lines = lines.slice(1);
  const last = lines[lines.length - 1];
  if (last && countryCode(last)) { base.country = countryCode(last); lines = lines.slice(0, -1); }
  const zipAt = lines.findIndex((l) => POSTCODE.test(l));
  if (zipAt >= 0) {
    const m = POSTCODE.exec(lines[zipAt]);
    base.zip = m ? m[1].toUpperCase() : '';
    const rest = lines[zipAt].replace(POSTCODE, '').replace(/\s+/g, ' ').trim();
    if (rest) base.city = rest;
    else if (zipAt > 0) { base.city = lines[zipAt - 1]; lines.splice(zipAt - 1, 1); }
    lines = lines.filter((l) => !POSTCODE.test(l));
  } else if (lines.length > 1) {
    base.city = lines.pop();
  }
  base.street1 = lines[0] || '';
  base.street2 = lines.slice(1).join(', ');
  return base;
}

const trim = (v: unknown, max: number) => String(v ?? '').trim().slice(0, max);

// Checks an address before it goes to a courier
export function cleanAddress(raw: any, what = 'delivery'): Address {
  const a: Address = {
    name: trim(raw?.name, 80), company: trim(raw?.company, 80) || undefined, street1: trim(raw?.street1, 120), street2: trim(raw?.street2, 120) || undefined,
    city: trim(raw?.city, 80), state: trim(raw?.state, 40) || undefined, zip: trim(raw?.zip, 20), country: countryCode(raw?.country),
    phone: trim(raw?.phone, 30) || undefined, email: trim(raw?.email, 200).toLowerCase() || undefined
  };
  if (!a.name || !a.street1 || !a.city || !a.zip) throw new CarrierError(`Add the ${what} name, street, city and postcode`, 400);
  if (!a.country) throw new CarrierError(`Use the 2-letter country code for the ${what} address, like GB, US or PK`, 400);
  if (a.email && !/^[^@\s]+@[^@\s]+\.[^@\s]+$/.test(a.email)) throw new CarrierError(`Check the ${what} email`, 400);
  return a;
}

export function parcelsFromCartons(cartons: any[]): Parcel[] {
  const parcels = (cartons || []).map((c) => ({
    weight_kg: Number(c?.weight_kg) || 0,
    length_cm: c?.length_cm != null ? Number(c.length_cm) : null,
    width_cm: c?.width_cm != null ? Number(c.width_cm) : null,
    height_cm: c?.height_cm != null ? Number(c.height_cm) : null
  }));
  if (!parcels.length) throw new CarrierError('Pack the order into cartons first', 400);
  if (parcels.some((p) => !(p.weight_kg > 0))) throw new CarrierError('Weigh every carton first', 400);
  return parcels;
}
