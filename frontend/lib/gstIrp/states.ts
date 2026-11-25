// Indian GST state and union territory codes, as used in the GSTIN (first two digits), in the
// e-invoice (INV-01) "Stcd" and "Pos" fields and in e-way bills. 96 is "Other country" (exports) and
// 97 is "Other territory". Code 25 (Daman and Diu) was merged into 26 in 2020; the IRP still accepts
// it for GSTINs issued before the merger.

export const STATES: Record<string, string> = {
  '01': 'Jammu and Kashmir', '02': 'Himachal Pradesh', '03': 'Punjab', '04': 'Chandigarh', '05': 'Uttarakhand',
  '06': 'Haryana', '07': 'Delhi', '08': 'Rajasthan', '09': 'Uttar Pradesh', '10': 'Bihar', '11': 'Sikkim',
  '12': 'Arunachal Pradesh', '13': 'Nagaland', '14': 'Manipur', '15': 'Mizoram', '16': 'Tripura', '17': 'Meghalaya',
  '18': 'Assam', '19': 'West Bengal', '20': 'Jharkhand', '21': 'Odisha', '22': 'Chhattisgarh', '23': 'Madhya Pradesh',
  '24': 'Gujarat', '25': 'Daman and Diu (old code)', '26': 'Dadra and Nagar Haveli and Daman and Diu', '27': 'Maharashtra',
  '28': 'Andhra Pradesh (old code)', '29': 'Karnataka', '30': 'Goa', '31': 'Lakshadweep', '32': 'Kerala', '33': 'Tamil Nadu',
  '34': 'Puducherry', '35': 'Andaman and Nicobar Islands', '36': 'Telangana', '37': 'Andhra Pradesh', '38': 'Ladakh',
  '96': 'Other country', '97': 'Other territory'
};

export const isStateCode = (v: unknown): v is string => typeof v === 'string' && Object.prototype.hasOwnProperty.call(STATES, v);

const CHARS = '0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZ';

// GSTIN check digit (the 15th character), the mod-36 scheme the GST Network publishes
export function gstinCheckChar(first14: string): string {
  let sum = 0;
  for (let i = 0; i < 14; i++) {
    const v = CHARS.indexOf(first14[i]);
    if (v < 0) return '?';
    const p = v * (i % 2 === 0 ? 1 : 2);
    sum += Math.floor(p / 36) + (p % 36);
  }
  return CHARS[(36 - (sum % 36)) % 36];
}

export const GSTIN_PATTERN = /^[0-9]{2}[0-9A-Z]{13}$/;

// 'ok' | 'format' (wrong shape) | 'state' (unknown state code) | 'check' (check digit wrong)
export function checkGstin(raw: string | null | undefined): 'ok' | 'format' | 'state' | 'check' {
  const g = String(raw || '').trim().toUpperCase();
  if (!GSTIN_PATTERN.test(g)) return 'format';
  if (!isStateCode(g.slice(0, 2)) || g.startsWith('96') || g.startsWith('97')) {
    // 99 is used for non-resident online service providers; their GSTINs start with 99
    if (!g.startsWith('99')) return 'state';
  }
  return gstinCheckChar(g.slice(0, 14)) === g[14] ? 'ok' : 'check';
}
