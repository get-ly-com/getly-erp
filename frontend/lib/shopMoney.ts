// Money helpers for the shop. Kept free of imports on purpose: the public storefront uses them, and
// importing them from components/ShopNav pulled in AppShell -> CommandPalette -> lib/nav, which reads
// ShopNav's SECTIONS while ShopNav is still loading (a cycle that crashed shop pages on the server).

export const money0 = (currency?: string) => (n: number) => {
  try {
    return Number(n || 0).toLocaleString(undefined, { style: 'currency', currency: currency || 'USD', maximumFractionDigits: 0 });
  } catch {
    return String(Math.round(n || 0));
  }
};

export const amount = (value: number | string | null | undefined, currency?: string) => {
  try {
    return Number(value || 0).toLocaleString(undefined, { style: 'currency', currency: currency || 'USD' });
  } catch {
    return Number(value || 0).toFixed(2);
  }
};

// Two-decimal sums without floating point drift
export const cents = (value: number) => Math.round((value + Number.EPSILON) * 100) / 100;
