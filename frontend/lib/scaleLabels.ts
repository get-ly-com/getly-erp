// Scale labels and shelf labels.
// Scale labels are EAN-13 codes with the item code and the price or weight inside:
//   prefix (e.g. 20-29) + item code (PLU) + [price check digit] + value + EAN check digit.
// Everything here is pure so the register, the scale settings page and the label page share it.

export type ScaleSettings = {
  prefixes: string; // "20,21,22"
  code_digits: number;
  value_check: boolean;
  value_kind: 'price' | 'weight';
  value_decimals: number;
};

export type ScaleRead = { plu: string; kind: 'price' | 'weight'; value: number; prefix: string };

export const ean13Check = (first12: string) => {
  let sum = 0;
  for (let i = 0; i < 12; i += 1) sum += Number(first12[i]) * (i % 2 === 0 ? 1 : 3);
  return (10 - (sum % 10)) % 10;
};

export const isEan13 = (code: string) => /^\d{13}$/.test(code) && ean13Check(code.slice(0, 12)) === Number(code[12]);

// Returns null when the code is not a scale label under these settings
export function parseScaleBarcode(raw: string, settings: ScaleSettings | null | undefined): ScaleRead | null {
  if (!settings) return null;
  const code = (raw || '').trim();
  if (!isEan13(code)) return null;
  const prefixes = String(settings.prefixes || '').split(',').map((p) => p.trim()).filter(Boolean)
    .sort((a, b) => b.length - a.length);
  const prefix = prefixes.find((p) => code.startsWith(p));
  if (!prefix) return null;
  const codeDigits = Number(settings.code_digits) || 5;
  const plu = code.slice(prefix.length, prefix.length + codeDigits);
  const valueStart = prefix.length + codeDigits + (settings.value_check ? 1 : 0);
  const digits = code.slice(valueStart, 12);
  if (digits.length < 4) return null;
  const decimals = settings.value_kind === 'weight' ? (Number(settings.value_decimals) || 3) : Number(settings.value_decimals ?? 2);
  const value = Number(digits) / 10 ** decimals;
  if (!(value > 0)) return null;
  return { plu, kind: settings.value_kind, value, prefix };
}

// Same code with leading zeros ignored, so "01234" on the label matches "1234" in settings
export const samePlu = (a?: string | null, b?: string | null) =>
  !!a && !!b && a.replace(/^0+/, '') === b.replace(/^0+/, '');

// Weighed line maths. stepGrams = stock unit; stepPrice = price of one step (rounded up to the cent).
// The till line is steps x stepPrice less a discount, so the customer pays exactly the label amount.
export function weighedLine(read: ScaleRead, pricePerKg: number, stepGrams: number, stepPrice: number) {
  const amount = read.kind === 'weight' ? Math.round((read.value * pricePerKg + Number.EPSILON) * 100) / 100 : read.value;
  const grams = read.kind === 'weight' ? read.value * 1000 : (pricePerKg > 0 ? (amount / pricePerKg) * 1000 : 0);
  let steps = Math.max(1, Math.ceil(grams / stepGrams - 1e-9));
  while (steps * stepPrice + 1e-9 < amount) steps += 1;
  const gross = Math.round(steps * stepPrice * 100) / 100;
  return { amount, grams: Math.round(grams), steps, discount: Math.round((gross - amount) * 100) / 100 };
}

// ---------------------------------------------------------------- EAN-13 bars
const L = ['0001101', '0011001', '0010011', '0111101', '0100011', '0110001', '0101111', '0111011', '0110111', '0001011'];
const G = ['0100111', '0110011', '0011011', '0100001', '0011101', '0111001', '0000101', '0010001', '0001001', '0010111'];
const R = ['1110010', '1100110', '1101100', '1000010', '1011100', '1001110', '1010000', '1000100', '1001000', '1110100'];
const PARITY = ['LLLLLL', 'LLGLGG', 'LLGGLG', 'LLGGGL', 'LGLLGG', 'LGGLLG', 'LGGGLL', 'LGLGLG', 'LGLGGL', 'LGGLGL'];

// 95 modules as a string of 0/1, or null when the code is not a valid EAN-13 (12 digits get their check digit added)
export function ean13Modules(input: string): { code: string; modules: string } | null {
  let code = (input || '').trim();
  if (/^\d{12}$/.test(code)) code += String(ean13Check(code));
  if (!isEan13(code)) return null;
  const parity = PARITY[Number(code[0])];
  let out = '101';
  for (let i = 1; i <= 6; i += 1) out += (parity[i - 1] === 'L' ? L : G)[Number(code[i])];
  out += '01010';
  for (let i = 7; i <= 12; i += 1) out += R[Number(code[i])];
  out += '101';
  return { code, modules: out };
}

// Unit price for a shelf label: price per kg / per litre / per 100 g
export function unitPrice(price: number, qty?: number | null, unit?: string | null): { value: number; per: string } | null {
  const q = Number(qty);
  if (!q || !(price > 0) || !unit || unit === 'each') return null;
  if (unit === 'g') return q < 1000 ? { value: (price / q) * 100, per: '100 g' } : { value: (price / q) * 1000, per: 'kg' };
  if (unit === 'kg') return { value: price / q, per: 'kg' };
  if (unit === 'ml') return q < 1000 ? { value: (price / q) * 100, per: '100 ml' } : { value: (price / q) * 1000, per: 'litre' };
  if (unit === 'l') return { value: price / q, per: 'litre' };
  return null;
}
