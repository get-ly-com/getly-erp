import { randomInt } from 'crypto';

// Brazilian identifiers: CNPJ (numeric and the alphanumeric CNPJ from July 2026), CPF, state codes
// and the 44-character NF-e / NFC-e access key (chave de acesso).
// Sources: MOC 7.0 section 2.2.6 (chave de acesso, modulo 11), IN RFB 2.229/2024 and NT 2025.001
// (CNPJ alfanumérico: each character counts as its ASCII code minus 48, so digits keep their value),
// IBGE state codes.

// IBGE codes of the 27 states (cUF)
export const UF: Record<string, string> = {
  RO: '11', AC: '12', AM: '13', RR: '14', PA: '15', AP: '16', TO: '17', MA: '21', PI: '22', CE: '23', RN: '24', PB: '25', PE: '26',
  AL: '27', SE: '28', BA: '29', MG: '31', ES: '32', RJ: '33', SP: '35', PR: '41', SC: '42', RS: '43', MS: '50', MT: '51', GO: '52', DF: '53'
};
export const UF_BY_CODE: Record<string, string> = Object.fromEntries(Object.entries(UF).map(([k, v]) => [v, k]));

export const onlyId = (s: string | null | undefined) => String(s || '').toUpperCase().replace(/[^0-9A-Z]/g, '');
const val = (ch: string) => ch.charCodeAt(0) - 48;

function mod11(body: string, maxWeight: number): number {
  let sum = 0;
  let w = 2;
  for (let i = body.length - 1; i >= 0; i--) { sum += val(body[i]) * w; w = w === maxWeight ? 2 : w + 1; }
  const r = sum % 11;
  return r < 2 ? 0 : 11 - r;
}

// CNPJ: 12 characters (digits or, from July 2026, capital letters) + 2 check digits
export function isCnpj(raw: string): boolean {
  const c = onlyId(raw);
  if (!/^[0-9A-Z]{12}[0-9]{2}$/.test(c) || /^(\d)\1{13}$/.test(c)) return false;
  const d1 = mod11(c.slice(0, 12), 9);
  const d2 = mod11(c.slice(0, 12) + d1, 9);
  return c.endsWith(`${d1}${d2}`);
}

export function isCpf(raw: string): boolean {
  const c = onlyId(raw);
  if (!/^\d{11}$/.test(c) || /^(\d)\1{10}$/.test(c)) return false;
  const dv = (n: number) => { let s = 0; for (let i = 0; i < n; i++) s += Number(c[i]) * (n + 1 - i); const r = (s * 10) % 11; return r === 10 ? 0 : r; };
  return dv(9) === Number(c[9]) && dv(10) === Number(c[10]);
}

// Access key check digit: modulo 11 with weights 2..9 from the right; 10 and 11 become 0
export function chaveDv(body43: string): number {
  return mod11(body43, 9);
}

export type ChaveParts = { uf: string; issued: Date | string; cnpj: string; model: '55' | '65'; serie: number; numero: number; tpEmis: number; cNF: string };

// "YYYY-MM-DD..." in Brasília time gives AAMM
const aamm = (d: Date | string) => {
  const s = typeof d === 'string' ? d : d.toISOString();
  return s.slice(2, 4) + s.slice(5, 7);
};

export function makeChave(p: ChaveParts): { chave: string; dv: number } {
  const cuf = UF[p.uf] || p.uf;
  const cnpj = onlyId(p.cnpj).padStart(14, '0');
  const body = `${cuf}${aamm(p.issued)}${cnpj}${p.model}${String(p.serie).padStart(3, '0')}${String(p.numero).padStart(9, '0')}${p.tpEmis}${p.cNF.padStart(8, '0')}`;
  if (body.length !== 43) throw new Error('The access key came out the wrong length');
  const dv = chaveDv(body);
  return { chave: body + dv, dv };
}

export function readChave(chave: string) {
  const c = onlyId(chave);
  if (c.length !== 44 || chaveDv(c.slice(0, 43)) !== Number(c[43])) return null;
  return { uf: UF_BY_CODE[c.slice(0, 2)] || null, aamm: c.slice(2, 6), cnpj: c.slice(6, 20), model: c.slice(20, 22), serie: Number(c.slice(22, 25)),
    numero: Number(c.slice(25, 34)), tpEmis: Number(c.slice(34, 35)), cNF: c.slice(35, 43) };
}

// The 8-digit random code. MOC: it must not repeat the invoice number.
export function randomCnf(numero: number): string {
  for (;;) {
    const c = String(randomInt(0, 100000000)).padStart(8, '0');
    if (Number(c) !== numero && !/^(\d)\1{7}$/.test(c) && c !== '12345678' && c !== '87654321') return c;
  }
}

// Brasília time with offset, as dhEmi wants it: 2026-11-22T10:15:00-03:00 (Brazil has no DST since 2019)
export function brTime(d: Date = new Date(), offsetHours = -3): string {
  const t = new Date(d.getTime() + offsetHours * 3600000);
  const sign = offsetHours < 0 ? '-' : '+';
  const off = `${sign}${String(Math.abs(offsetHours)).padStart(2, '0')}:00`;
  return t.toISOString().slice(0, 19) + off;
}

export const formatChave = (c: string) => onlyId(c).replace(/(.{4})/g, '$1 ').trim();
export const formatCnpj = (c: string) => { const x = onlyId(c); return x.length === 14 ? `${x.slice(0, 2)}.${x.slice(2, 5)}.${x.slice(5, 8)}/${x.slice(8, 12)}-${x.slice(12)}` : x; };
export const formatCpf = (c: string) => { const x = onlyId(c); return x.length === 11 ? `${x.slice(0, 3)}.${x.slice(3, 6)}.${x.slice(6, 9)}-${x.slice(9)}` : x; };
