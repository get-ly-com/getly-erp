// Amounts in the smallest unit the wallet sheet expects (pence, cents; yen as is). Same list as lib/payAdapters.
const ZERO_DECIMAL = new Set(['BIF', 'CLP', 'DJF', 'GNF', 'JPY', 'KMF', 'KRW', 'MGA', 'PYG', 'RWF', 'UGX', 'VND', 'VUV', 'XAF', 'XOF', 'XPF']);

export const minorUnits = (amount: number, currency: string) =>
  Math.round(Number(amount || 0) * (ZERO_DECIMAL.has(String(currency).toUpperCase()) ? 1 : 100));
