/**
 * Dynamic pricing utilities for regional pricing by country
 */

export interface PricingData {
  country_code: string;
  plan_key: string;
  currency: string;
  amount: string;
  ppp_multiplier: string;
  region: string;
  label: string;
}

/**
 * Fetch pricing for a specific country and plan
 */
export async function getPlanPricing(
  country: string,
  plan: string
): Promise<PricingData> {
  const url = `/api/pricing?country=${encodeURIComponent(country)}&plan=${encodeURIComponent(plan)}`;
  const response = await fetch(url);

  if (!response.ok) {
    throw new Error(`Failed to fetch pricing: ${response.statusText}`);
  }

  return response.json();
}

/**
 * Fetch all pricing tiers for a country
 */
export async function getAllCountryPricing(country: string): Promise<PricingData[]> {
  const url = `/api/pricing?country=${encodeURIComponent(country)}`;
  const response = await fetch(url);

  if (!response.ok) {
    throw new Error(`Failed to fetch pricing: ${response.statusText}`);
  }

  const data = await response.json();
  return Array.isArray(data) ? data : [];
}

/**
 * Detect user's country from various sources
 * Priority: query param > localStorage > geolocation > default (US)
 */
export async function detectUserCountry(queryCountry?: string): Promise<string> {
  // 1. Check query param
  if (queryCountry) return queryCountry.toUpperCase();

  // 2. Check localStorage
  if (typeof window !== 'undefined') {
    const saved = localStorage.getItem('selectedCountry');
    if (saved) return saved;

    // 3. Check for injected country (from server headers, e.g., Cloudflare)
    const injected = (window as any).__DETECTED_COUNTRY;
    if (injected) return injected;
  }

  // 4. Try IP geolocation (simple approach)
  try {
    const response = await fetch('https://ipapi.co/json/', {
      headers: { Accept: 'application/json' },
      signal: AbortSignal.timeout(3000)
    });
    if (response.ok) {
      const data = await response.json();
      return data.country_code?.toUpperCase() || 'US';
    }
  } catch {
    // Geolocation failed, fall through
  }

  // 5. Default to US
  return 'US';
}

/**
 * Save user's country preference to localStorage
 */
export function saveCountryPreference(country: string): void {
  if (typeof window !== 'undefined') {
    localStorage.setItem('selectedCountry', country);
  }
}

/**
 * Get readable currency name from code
 */
export function getCurrencyName(code: string): string {
  const names: Record<string, string> = {
    USD: 'US Dollar',
    AED: 'UAE Dirham',
    SAR: 'Saudi Riyal',
    GBP: 'British Pound',
    EUR: 'Euro',
    INR: 'Indian Rupee',
    PHP: 'Philippine Peso',
    THB: 'Thai Baht',
    VND: 'Vietnamese Dong',
    NGN: 'Nigerian Naira',
    KES: 'Kenyan Shilling',
    ZAR: 'South African Rand'
  };
  return names[code] || code;
}

/**
 * Convert amount using PPP multiplier
 */
export function convertWithPPP(usdAmount: number, multiplier: number): number {
  return Math.round(usdAmount * multiplier * 100) / 100;
}

/**
 * Format pricing data for display
 */
export function formatPricing(pricing: PricingData): string {
  const amount = Number(pricing.amount);
  if (amount === 0) return 'Free';

  return new Intl.NumberFormat('en-US', {
    style: 'currency',
    currency: pricing.currency,
    minimumFractionDigits: amount % 1 === 0 ? 0 : 2
  }).format(amount);
}
