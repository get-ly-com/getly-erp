// Property sales (migrations 9260 to 9262): shared types, words and number formats.
// Everything here is plain logic with no page or database code, so the public site and tests can use it too.

export type Kind = 'sale' | 'rent';
export type ListingStatus = 'draft' | 'available' | 'under_offer' | 'closed' | 'withdrawn';

export type Card = {
  id: string;
  number: number;
  title: string;
  kind: Kind;
  property_type: string;
  status: ListingStatus;
  is_private: boolean;
  price: number | null;
  price_on_request: boolean;
  rent_period: string | null;
  bedrooms: number | null;
  bathrooms: number | null;
  area_sqm: number | null;
  area: string | null;
  city: string | null;
  photo: string | null;
  photo_count: number;
  agent_id: string | null;
  agent: string | null;
  owner_id: string | null;
  owner: string | null;
  permit_ends: string | null;
  mandate: string;
  mandate_ends: string | null;
  listed_on: string | null;
  days_listed: number | null;
  missing: string[];
};

// What the public pages receive: never an address, an owner or a private note
export type Shown = {
  id: string;
  number: number;
  title: string;
  kind: Kind;
  property_type: string;
  status: ListingStatus;
  price: number | null;
  price_on_request: boolean;
  rent_period: string | null;
  bedrooms: number | null;
  bathrooms: number | null;
  parking: number | null;
  area_sqm: number | null;
  plot_sqm: number | null;
  year_built: number | null;
  floor: string | null;
  furnishing: string | null;
  tenure: string | null;
  service_charge: number | null;
  ready_on: string | null;
  area: string | null;
  city: string | null;
  country: string | null;
  headline: string | null;
  description?: string | null;
  features?: string[];
  photos: string[];
  floor_plans?: string[];
  film_url: string | null;
  tour_url: string | null;
  permit_number: string | null;
  agent: string | null;
};

export type SiteCompany = {
  name: string;
  slug: string | null;
  strapline: string | null;
  intro: string | null;
  hero_url: string | null;
  email: string | null;
  phone: string | null;
  whatsapp: string | null;
  currency: string;
};

export const TYPES: Record<string, string> = {
  apartment: 'Apartment',
  penthouse: 'Penthouse',
  villa: 'Villa',
  townhouse: 'Townhouse',
  house: 'House',
  estate: 'Estate',
  land: 'Land',
  office: 'Office',
  retail: 'Shop',
  warehouse: 'Warehouse',
  building: 'Whole building',
  hotel: 'Hotel',
  other: 'Other',
};
export const FURNISHING: Record<string, string> = {
  furnished: 'Furnished',
  part: 'Part furnished',
  unfurnished: 'Unfurnished',
};
export const PERIODS: Record<string, string> = { night: 'a night', week: 'a week', month: 'a month', year: 'a year' };
export const FINANCE: Record<string, string> = { cash: 'Cash', mortgage: 'Mortgage', unknown: 'Not known yet' };

export const statusName = (status: ListingStatus, kind: Kind) =>
  ({
    draft: 'Draft',
    available: 'On the market',
    under_offer: 'Under offer',
    closed: kind === 'rent' ? 'Let' : 'Sold',
    withdrawn: 'Withdrawn',
  })[status];

// Whole amounts for prices: 9500000 -> "AED 9,500,000"
export const wholeMoney = (value: number | string | null | undefined, currency: string) => {
  const n = Number(value || 0);
  try {
    return new Intl.NumberFormat('en', {
      style: 'currency',
      currency,
      maximumFractionDigits: 0,
      currencyDisplay: 'code',
    })
      .format(n)
      .replace(/\u00a0/g, ' ');
  } catch {
    return `${currency} ${Math.round(n).toLocaleString('en')}`;
  }
};

export const priceText = (
  p: { price: number | null; price_on_request: boolean; rent_period?: string | null; kind?: Kind },
  currency: string,
) => {
  if (p.price_on_request || p.price === null || p.price === undefined) return 'Price on request';
  return `${wholeMoney(p.price, currency)}${p.kind === 'rent' && p.rent_period ? ` ${PERIODS[p.rent_period] || ''}` : ''}`.trim();
};

const SQFT = 10.7639;
export const areaText = (sqm: number | null | undefined) =>
  sqm
    ? `${Math.round(Number(sqm)).toLocaleString('en')} m² (${Math.round(Number(sqm) * SQFT).toLocaleString('en')} sq ft)`
    : '';

const count = (n: number, one: string) => `${n} ${one}${n === 1 ? '' : 's'}`;
export const factsLine = (p: { bedrooms: number | null; bathrooms: number | null; area_sqm: number | null }) =>
  [
    p.bedrooms === 0 ? 'Studio' : p.bedrooms ? count(p.bedrooms, 'bedroom') : '',
    Number(p.bathrooms) ? count(Number(p.bathrooms), 'bathroom') : '',
    p.area_sqm ? `${Math.round(Number(p.area_sqm)).toLocaleString('en')} m²` : '',
  ]
    .filter(Boolean)
    .join(', ');

export const placeText = (p: { area?: string | null; city?: string | null; country?: string | null }) =>
  [p.area, p.city, p.country].filter(Boolean).join(', ');

// "Pool, Private beach" <-> ['Pool', 'Private beach'], without blanks or repeats
export const toWords = (text: string): string[] => {
  const seen = new Set<string>();
  return text
    .split(/[,\n]/)
    .map((x) => x.trim())
    .filter((x) => {
      const key = x.toLowerCase();
      if (!x || seen.has(key)) return false;
      seen.add(key);
      return true;
    });
};

// YouTube, Vimeo and Matterport links become a player address; anything else opens in a new tab instead
export const playerUrl = (link: string | null | undefined): string | null => {
  if (!link) return null;
  let u: URL;
  try {
    u = new URL(link);
  } catch {
    return null;
  }
  if (u.protocol !== 'https:') return null;
  const host = u.hostname.replace(/^www\./, '');
  const id = (v: string | null | undefined) => (v && /^[A-Za-z0-9_-]{5,40}$/.test(v) ? v : null);
  const parts = u.pathname.split('/').filter(Boolean);
  if (host === 'youtu.be') {
    const v = id(parts[0]);
    return v && `https://www.youtube-nocookie.com/embed/${v}`;
  }
  if (host === 'youtube.com' || host === 'm.youtube.com') {
    const v = id(u.searchParams.get('v') || (['embed', 'shorts'].includes(parts[0]) ? parts[1] : null));
    return v && `https://www.youtube-nocookie.com/embed/${v}`;
  }
  if (host === 'vimeo.com') {
    const v = id(parts[0]);
    return v && /^\d+$/.test(v) ? `https://player.vimeo.com/video/${v}` : null;
  }
  if (host === 'my.matterport.com') {
    const v = id(u.searchParams.get('m'));
    return v && `https://my.matterport.com/show/?m=${v}`;
  }
  return null;
};

// Digits only, as wa.me needs. Too short to be an international number: no link.
export const whatsappLink = (phone: string | null | undefined, text: string) => {
  const digits = (phone || '').replace(/^\s*00/, '').replace(/\D/g, '');
  return digits.length >= 8 && digits.length <= 15 ? `https://wa.me/${digits}?text=${encodeURIComponent(text)}` : null;
};
