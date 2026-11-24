// Builds a Polish structured invoice in the FA(3) format (schema "FA (3)" version 1-0E, namespace
// http://crd.gov.pl/wzor/2025/06/25/13775/) from a Get-ly invoice or credit note, ready to send to
// KSeF. Sources: the official XSD schemat_FA(3)_v1-0E.xsd published in github.com/CIRFMF/ksef-docs
// (faktury/schemy/FA) and the Ministry of Finance sample invoice-template-fa-3.xml.
//
// How Get-ly data maps onto FA(3):
//   Podmiot1  the seller: the NIP, name and address saved on the KSeF settings
//   Podmiot2  the buyer: a Polish NIP, an EU VAT number (KodUE + NrVatUE), another country's tax id
//             (KodKraju + NrID), or BrakID=1 for a consumer with no tax id
//   FaWiersz  one row per invoice line: P_7 name, P_8A unit, P_8B quantity, P_9A net unit price,
//             P_11 net value, P_12 VAT rate (23, 8, 5, 0 KR, 0 WDT, 0 EX, zw, np I, np II, oo ...)
//   P_13_x / P_14_x  net and VAT totals per rate: 1 = 23/22%, 2 = 8/7%, 3 = 5%, 4 = 4/3%,
//             6_1 = 0% domestic, 6_2 = 0% intra-EU supply, 6_3 = 0% export, 7 = exempt (zw),
//             8 = outside Poland (np I), 9 = EU services art. 100 (np II), 10 = domestic reverse charge (oo)
//   P_14_xW   VAT in złoty when the invoice is in another currency
//   KOR       a credit note is a correction (RodzajFaktury KOR) of the invoice it credits, with the
//             difference amounts as negatives and the corrected invoice's KSeF number when it has one
// Pure function, no I/O: used by the KSeF API route and by the XSD tests.

export class Fa3Error extends Error {}

export const FA3_NAMESPACE = 'http://crd.gov.pl/wzor/2025/06/25/13775/';
export const FA3_FORM = { systemCode: 'FA (3)', schemaVersion: '1-0E', value: 'FA' };

export type Seller = {
  nip: string;
  name: string;
  address_l1: string;
  address_l2?: string | null;
  email?: string | null;
  phone?: string | null;
  bank_account?: string | null;
};

export type SourceLine = {
  name: string; quantity: number; price: number;
  // Get-ly tax category (S standard, Z zero, ZX export, E exempt, O outside scope) and rate
  category: string; rate: number;
  // Optional Polish code set on the tax rate (one of the FA(3) P_12 values) and exemption legal basis
  exemption_code: string | null; exemption_reason: string | null;
  unit?: string | null;
};

export type Source = {
  invoice: { id: string; number: string; date: string; due_date?: string | null; currency: string; exchange_rate: number; amount: number; tax_amount: number };
  base_currency: string;
  customer: null | {
    name: string; address: string | null; tax_number?: string | null;
    buyer: null | { vat_number: string | null; other_id: string | null; country: string | null; street: string | null; building?: string | null; city: string | null; postal_code: string | null };
  };
  lines: SourceLine[];
  note?: { id: string; number: string; date: string; amount: number; tax_amount: number; reason: string | null };
  // The invoice this credit note corrects, as KSeF knows it
  original_ksef_number?: string | null;
};

export const P12 = ['23', '22', '8', '7', '5', '4', '3', '0 KR', '0 WDT', '0 EX', 'zw', 'oo', 'np I', 'np II'] as const;
export type P12 = typeof P12[number];

const EU = ['AT', 'BE', 'BG', 'CY', 'CZ', 'DE', 'DK', 'EE', 'EL', 'ES', 'FI', 'FR', 'HR', 'HU', 'IE', 'IT', 'LT', 'LU', 'LV', 'MT', 'NL', 'PT', 'RO', 'SE', 'SI', 'SK', 'XI'];

// NIP: 10 digits, the last is a check digit (weights 6 5 7 2 3 4 5 6 7, mod 11)
export function validNip(nip: string): boolean {
  if (!/^\d{10}$/.test(nip)) return false;
  const w = [6, 5, 7, 2, 3, 4, 5, 6, 7];
  const sum = w.reduce((s, x, i) => s + x * Number(nip[i]), 0);
  const check = sum % 11;
  return check !== 10 && check === Number(nip[9]);
}

export const cleanNip = (v: string | null | undefined) => String(v || '').replace(/^PL/i, '').replace(/[\s-]/g, '');

const esc = (s: string) => s.replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;').replace(/"/g, '&quot;');
// xsd:token: no leading, trailing or repeated spaces; cut to the field's length
const tok = (s: string | null | undefined, max = 256) => esc(String(s ?? '').replace(/\s+/g, ' ').trim().slice(0, max));
const r2 = (n: number) => Math.round((n + Number.EPSILON) * 100) / 100;
const amt = (n: number) => {
  const v = r2(n);
  return (Object.is(v, -0) ? 0 : v).toFixed(2);
};
const qty = (n: number) => String(Math.round(n * 1e6) / 1e6);
const price8 = (n: number) => String(Math.round(n * 1e8) / 1e8);

// Which FA(3) rate a line carries
export function rateOf(l: SourceLine, buyerCountry: string): P12 {
  const code = String(l.exemption_code || '').trim();
  if ((P12 as readonly string[]).includes(code)) return code as P12;
  const rate = Number(l.rate);
  const cat = String(l.category || '').toUpperCase();
  if (cat === 'E') return 'zw';
  if (cat === 'O') return buyerCountry !== 'PL' && EU.includes(buyerCountry) ? 'np II' : 'np I';
  if (cat === 'ZX') return '0 EX';
  if (rate === 0 || cat === 'Z' || cat === 'ZC') {
    if (buyerCountry === 'PL') return '0 KR';
    return EU.includes(buyerCountry) ? '0 WDT' : '0 EX';
  }
  if ([23, 22, 8, 7, 5, 4, 3].includes(rate)) return String(rate) as P12;
  throw new Fa3Error(`“${l.name}” has a ${rate}% VAT rate. Polish VAT rates are 23%, 8% and 5% (or 0%, exempt and not taxed). Change the line's tax rate.`);
}

const GROUP: Record<P12, { net: string; vat?: string; pct: number }> = {
  '23': { net: 'P_13_1', vat: 'P_14_1', pct: 23 }, '22': { net: 'P_13_1', vat: 'P_14_1', pct: 22 },
  '8': { net: 'P_13_2', vat: 'P_14_2', pct: 8 }, '7': { net: 'P_13_2', vat: 'P_14_2', pct: 7 },
  '5': { net: 'P_13_3', vat: 'P_14_3', pct: 5 },
  '4': { net: 'P_13_4', vat: 'P_14_4', pct: 4 }, '3': { net: 'P_13_4', vat: 'P_14_4', pct: 3 },
  '0 KR': { net: 'P_13_6_1', pct: 0 }, '0 WDT': { net: 'P_13_6_2', pct: 0 }, '0 EX': { net: 'P_13_6_3', pct: 0 },
  'zw': { net: 'P_13_7', pct: 0 }, 'np I': { net: 'P_13_8', pct: 0 }, 'np II': { net: 'P_13_9', pct: 0 }, 'oo': { net: 'P_13_10', pct: 0 }
};
// The order the schema wants the totals in
const ORDER = ['P_13_1', 'P_13_2', 'P_13_3', 'P_13_4', 'P_13_6_1', 'P_13_6_2', 'P_13_6_3', 'P_13_7', 'P_13_8', 'P_13_9', 'P_13_10'];

function buyerXml(src: Source): { xml: string; country: string; name: string } {
  const c = src.customer;
  const b = c?.buyer || null;
  const name = (c?.name || '').trim();
  const vat = String(b?.vat_number || c?.tax_number || '').replace(/[\s-]/g, '').toUpperCase();
  const other = String(b?.other_id || '').trim();
  // The buyer's country: as saved, else read from the tax number (a valid NIP is Polish, an EU
  // prefix names the country), else Poland when there is no tax number at all (a local consumer)
  let country = String(b?.country || '').toUpperCase();
  if (!country) {
    const prefix = vat.slice(0, 2);
    if (validNip(cleanNip(vat))) country = 'PL';
    else if (EU.includes(prefix === 'GR' ? 'EL' : prefix) && /^[A-Z]{2}[0-9A-Z]{2,13}$/.test(vat)) country = prefix;
    else if (!vat && !other) country = 'PL';
  }
  if (country === 'GR') country = 'EL';
  let id: string;
  if (country === 'PL' && vat) {
    const nip = cleanNip(vat);
    if (!validNip(nip)) throw new Fa3Error(`${name || 'The customer'}’s NIP (${vat}) isn’t a valid Polish NIP. It should be 10 digits with a correct check digit.`);
    id = `<NIP>${nip}</NIP>`;
  } else if (country !== 'PL' && EU.includes(country) && vat) {
    const num = vat.startsWith(country) ? vat.slice(country.length) : vat;
    id = `<KodUE>${country}</KodUE><NrVatUE>${tok(num, 30)}</NrVatUE>`;
  } else if (vat || other) {
    id = `${country ? `<KodKraju>${country === 'EL' ? 'GR' : country}</KodKraju>` : ''}<NrID>${tok(vat || other, 50)}</NrID>`;
  } else {
    id = '<BrakID>1</BrakID>';
  }
  const nameXml = name ? `<Nazwa>${tok(name, 512)}</Nazwa>` : '';
  const line1 = b?.street ? [b.street, b.building].filter(Boolean).join(' ') : (c?.address || '').split(/\r?\n/)[0];
  const line2 = b?.street ? [b.postal_code, b.city].filter(Boolean).join(' ') : (c?.address || '').split(/\r?\n/).slice(1).join(', ');
  // The address needs a country code, so it is left off when the country isn't known
  const addr = country && line1 && line1.trim()
    ? `<Adres><KodKraju>${country === 'EL' ? 'GR' : country}</KodKraju><AdresL1>${tok(line1, 512)}</AdresL1>${line2 && line2.trim() ? `<AdresL2>${tok(line2, 512)}</AdresL2>` : ''}</Adres>`
    : '';
  return { xml: `<Podmiot2><DaneIdentyfikacyjne>${id}${nameXml}</DaneIdentyfikacyjne>${addr}<JST>2</JST><GV>2</GV></Podmiot2>`, country, name };
}

export type Fa3Result = { xml: string; number: string; issueDate: string; kind: 'VAT' | 'KOR'; totalNet: number; totalVat: number; total: number; currency: string; buyerName: string };

export function buildFa3(seller: Seller, src: Source, opts: { now?: Date; systemInfo?: string } = {}): Fa3Result {
  const now = opts.now || new Date();
  const nip = cleanNip(seller.nip);
  if (!validNip(nip)) throw new Fa3Error('The company NIP on the KSeF settings isn’t a valid Polish NIP.');
  if (!seller.name?.trim()) throw new Fa3Error('Add the company’s legal name on the KSeF settings.');
  if (!seller.address_l1?.trim()) throw new Fa3Error('Add the company’s address on the KSeF settings.');
  const isNote = Boolean(src.note);
  const number = (isNote ? src.note!.number : src.invoice.number) || '';
  if (!number.trim()) throw new Fa3Error('This document has no number.');
  const issueDate = String(isNote ? src.note!.date : src.invoice.date).slice(0, 10);
  // Polish time is ahead of UTC, so allow tomorrow's UTC date
  if (issueDate > new Date(now.getTime() + 14 * 3600000).toISOString().slice(0, 10)) throw new Fa3Error('KSeF doesn’t accept invoices dated in the future. Send it on its date.');

  const buyer = buyerXml(src);
  const currency = String(src.invoice.currency || src.base_currency || 'PLN').toUpperCase();
  let plnRate = 1;
  if (currency !== 'PLN') {
    if (String(src.base_currency).toUpperCase() === 'PLN' && Number(src.invoice.exchange_rate) > 0) plnRate = Number(src.invoice.exchange_rate);
    else throw new Fa3Error(`This invoice is in ${currency}. KSeF needs the VAT in złoty too, so the company’s base currency must be PLN with an exchange rate on the invoice.`);
  }

  const factor = isNote ? -Math.abs(Number(src.note!.amount) / Number(src.invoice.amount || 1)) : 1;
  if (!src.lines?.length) throw new Fa3Error('There are no lines to send.');
  if (isNote && !(Number(src.invoice.amount) > 0)) throw new Fa3Error('The credited invoice has no amount.');

  const totals: Record<string, { net: number; vat: number; pct: number }> = {};
  let exemptReason = '';
  let reverseCharge = false;
  const rows = src.lines.map((l, i) => {
    const p12 = rateOf(l, buyer.country);
    const g = GROUP[p12];
    const q = Number(l.quantity) || 1;
    const unit = Number(l.price) * factor;
    const net = r2(q * unit);
    const key = g.net;
    totals[key] = totals[key] || { net: 0, vat: 0, pct: g.pct };
    totals[key].net = r2(totals[key].net + net);
    if (p12 === 'zw') exemptReason = exemptReason || (l.exemption_reason || '').trim() || 'art. 43 ust. 1 ustawy o VAT';
    if (p12 === 'oo') reverseCharge = true;
    return `<FaWiersz><NrWierszaFa>${i + 1}</NrWierszaFa><P_7>${tok(l.name || 'Pozycja', 512)}</P_7><P_8A>${tok(l.unit || 'szt.', 256)}</P_8A>`
      + `<P_8B>${qty(q)}</P_8B><P_9A>${price8(unit)}</P_9A><P_11>${amt(net)}</P_11><P_12>${p12}</P_12>`
      + (currency !== 'PLN' ? `<KursWaluty>${qty(plnRate)}</KursWaluty>` : '') + '</FaWiersz>';
  });

  let totalNet = 0;
  let totalVat = 0;
  const parts: string[] = [];
  for (const key of ORDER) {
    const t = totals[key];
    if (!t) continue;
    totalNet = r2(totalNet + t.net);
    parts.push(`<${key}>${amt(t.net)}</${key}>`);
    const vatTag = key.replace('P_13_', 'P_14_');
    if (['P_13_1', 'P_13_2', 'P_13_3', 'P_13_4'].includes(key)) {
      t.vat = r2(t.net * t.pct / 100);
      totalVat = r2(totalVat + t.vat);
      parts.push(`<${vatTag}>${amt(t.vat)}</${vatTag}>`);
      if (currency !== 'PLN') parts.push(`<${vatTag}W>${amt(t.vat * plnRate)}</${vatTag}W>`);
    }
  }
  const total = r2(totalNet + totalVat);

  const zw = exemptReason ? `<P_19>1</P_19><P_19A>${tok(exemptReason)}</P_19A>` : '<P_19N>1</P_19N>';
  const adnotacje = `<Adnotacje><P_16>2</P_16><P_17>2</P_17><P_18>${reverseCharge ? 1 : 2}</P_18><P_18A>2</P_18A>`
    + `<Zwolnienie>${zw}</Zwolnienie><NoweSrodkiTransportu><P_22N>1</P_22N></NoweSrodkiTransportu><P_23>2</P_23>`
    + '<PMarzy><P_PMarzyN>1</P_PMarzyN></PMarzy></Adnotacje>';

  let kor = '';
  if (isNote) {
    const orig = (src.original_ksef_number || '').trim();
    kor = `<PrzyczynaKorekty>${tok(src.note!.reason || 'Korekta')}</PrzyczynaKorekty>`
      + `<DaneFaKorygowanej><DataWystFaKorygowanej>${String(src.invoice.date).slice(0, 10)}</DataWystFaKorygowanej>`
      + `<NrFaKorygowanej>${tok(src.invoice.number)}</NrFaKorygowanej>`
      + (orig ? `<NrKSeF>1</NrKSeF><NrKSeFFaKorygowanej>${tok(orig, 64)}</NrKSeFFaKorygowanej>` : '<NrKSeFN>1</NrKSeFN>')
      + '</DaneFaKorygowanej>';
  }

  const due = !isNote && src.invoice.due_date ? String(src.invoice.due_date).slice(0, 10) : '';
  const account = String(seller.bank_account || '').replace(/[\s-]/g, '').toUpperCase();
  const payment = due || account
    ? `<Platnosc>${due ? `<TerminPlatnosci><Termin>${due}</Termin></TerminPlatnosci>` : ''}<FormaPlatnosci>6</FormaPlatnosci>`
      + (account ? `<RachunekBankowy><NrRB>${tok(account.replace(/^PL(?=\d{26}$)/, ''), 34)}</NrRB></RachunekBankowy>` : '') + '</Platnosc>'
    : '';

  const contact = seller.email || seller.phone
    ? `<DaneKontaktowe>${seller.email ? `<Email>${tok(seller.email, 255)}</Email>` : ''}${seller.phone ? `<Telefon>${tok(seller.phone, 16)}</Telefon>` : ''}</DaneKontaktowe>`
    : '';

  const xml = '<?xml version="1.0" encoding="UTF-8"?>\n'
    + `<Faktura xmlns="${FA3_NAMESPACE}" xmlns:etd="http://crd.gov.pl/xml/schematy/dziedzinowe/mf/2022/01/05/eD/DefinicjeTypy/" xmlns:xsi="http://www.w3.org/2001/XMLSchema-instance">`
    + `<Naglowek><KodFormularza kodSystemowy="${FA3_FORM.systemCode}" wersjaSchemy="${FA3_FORM.schemaVersion}">${FA3_FORM.value}</KodFormularza>`
    + `<WariantFormularza>3</WariantFormularza><DataWytworzeniaFa>${now.toISOString().replace(/\.\d{3}Z$/, 'Z')}</DataWytworzeniaFa>`
    + `<SystemInfo>${tok(opts.systemInfo || 'Get-ly')}</SystemInfo></Naglowek>`
    + `<Podmiot1><DaneIdentyfikacyjne><NIP>${nip}</NIP><Nazwa>${tok(seller.name, 512)}</Nazwa></DaneIdentyfikacyjne>`
    + `<Adres><KodKraju>PL</KodKraju><AdresL1>${tok(seller.address_l1, 512)}</AdresL1>${seller.address_l2?.trim() ? `<AdresL2>${tok(seller.address_l2, 512)}</AdresL2>` : ''}</Adres>`
    + `${contact}</Podmiot1>`
    + buyer.xml
    + `<Fa><KodWaluty>${currency}</KodWaluty><P_1>${issueDate}</P_1><P_2>${tok(number)}</P_2>`
    + parts.join('') + `<P_15>${amt(total)}</P_15>` + adnotacje
    + `<RodzajFaktury>${isNote ? 'KOR' : 'VAT'}</RodzajFaktury>` + kor
    + rows.join('') + payment + '</Fa></Faktura>';

  return { xml, number, issueDate, kind: isNote ? 'KOR' : 'VAT', totalNet, totalVat, total, currency, buyerName: buyer.name };
}
