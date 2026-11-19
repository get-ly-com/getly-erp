import type { Address, DocInput, Line, Party, TaxCategory } from './xml';

// Turns a Get-ly invoice or credit note (as einvoice.srv_source returns it) and the company's ZATCA
// profile into the document the XML builder signs. Rules from the ZATCA XML Implementation Standard:
// standard invoices (B2B, cleared) need the buyer's name and address and a VAT number or other ID
// (BR-KSA-42, BR-KSA-81); notes need the original invoice number (BR-KSA-56) and a reason (BR-KSA-17);
// 0% lines need an exemption reason code (BR-KSA-69/83); the tax currency is always SAR (BR-KSA-68).
// Server only.

export class BuildError extends Error {}

export type Profile = {
  seller_name: string; seller_name_ar: string | null; vat_number: string; seller_id: string | null; seller_id_scheme: string;
  street: string; building: string; plot: string | null; district: string; city: string; postal_code: string; region: string | null;
  branch_name: string; industry: string; location: string | null; invoice_types: string; environment: 'developer' | 'simulation' | 'production';
};

export type Source = {
  invoice: { id: string; number: string; date: string; currency: string; exchange_rate: number; amount: number; tax_amount: number };
  base_currency: string;
  sar_rate: number | null;
  customer: { id: string | null; name: string; address: string | null; buyer: null | {
    vat_number: string | null; other_id: string | null; other_id_scheme: string | null; name_ar: string | null;
    street: string | null; building: string | null; district: string | null; city: string | null; postal_code: string | null; country: string;
  } } | null;
  lines: { name: string; quantity: number; price: number; category: string; rate: number; exemption_code: string | null; exemption_reason: string | null }[];
  original: { flow: 'clearance' | 'reporting'; number: string; id: string; status: string } | null;
  note?: { id: string; number: string; date: string; amount: number; tax_amount: number; reason: string | null };
};

export const sellerOf = (p: Profile): Party & { address: Address; vat: string } => ({
  // The Arabic legal name when there is one: it is what Saudi invoices print
  name: p.seller_name_ar || p.seller_name,
  vat: p.vat_number,
  otherId: p.seller_id,
  otherIdScheme: p.seller_id_scheme,
  address: { street: p.street, building: p.building, plot: p.plot, district: p.district, city: p.city, postal: p.postal_code, region: p.region, country: 'SA' }
});

const DEFAULT_REASON: Record<string, [string, string]> = {
  ZX: ['VATEX-SA-32', 'Export of goods'],
  ZC: ['VATEX-SA-HEA', 'Private healthcare to citizen'],
  O: ['VATEX-SA-OOS', 'Not subject to VAT']
};

function line(l: Source['lines'][number], factor: number, prefix: string): Line {
  if (l.category === 'IMP' || l.category === 'RCM') {
    throw new BuildError(`“${l.name}” uses a purchase-only tax category (imports or reverse charge). Choose a sales category for that tax rate.`);
  }
  const category = (l.category === 'ZX' || l.category === 'ZC' ? 'Z' : l.category) as TaxCategory;
  // BR-KSA-84: standard-rated lines carry 15% (5% only for supplies under the old transitional rate)
  if (category === 'S' && Number(l.rate) !== 15 && Number(l.rate) !== 5) {
    throw new BuildError(`“${l.name}” has a ${Number(l.rate)}% tax rate. Saudi VAT is 15%, so use a 15% rate, or mark this rate zero-rated or exempt.`);
  }
  let code = l.exemption_code;
  let reason = l.exemption_reason;
  if (category !== 'S' && !code && DEFAULT_REASON[l.category]) [code, reason] = DEFAULT_REASON[l.category];
  if (category !== 'S' && !code) {
    throw new BuildError(`“${l.name}” is ${category === 'E' ? 'exempt' : 'zero-rated'}, and ZATCA needs the exemption reason. Set it for that tax rate on the e-invoicing page.`);
  }
  const quantity = Number(l.quantity);
  const price = Math.round(Number(l.price) * factor * 10000) / 10000;
  return { name: `${prefix}${l.name}`.slice(0, 250), quantity, price, category, rate: Number(l.rate), exemptionCode: category === 'S' ? null : code, exemptionReason: category === 'S' ? null : (reason || code) };
}

export type Built = { doc: Omit<DocInput, 'icv' | 'pih' | 'uuid'>; flow: 'clearance' | 'reporting'; customerName: string };

export function buildDocument(profile: Profile, src: Source, opts: { flow?: 'clearance' | 'reporting'; now?: Date }): Built {
  const now = opts.now || new Date();
  const ksa = new Date(now.getTime() + 3 * 3600000);
  const today = ksa.toISOString().slice(0, 10);
  const isNote = Boolean(src.note);
  const date = (isNote ? src.note!.date : src.invoice.date).slice(0, 10);
  if (date > today) throw new BuildError('ZATCA doesn’t accept documents dated in the future. E-invoice it on its date.');

  const buyerRow = src.customer?.buyer || null;
  const b2b = Boolean(buyerRow && (buyerRow.vat_number || buyerRow.other_id));
  let flow: 'clearance' | 'reporting' = opts.flow || (isNote && src.original ? src.original.flow : b2b ? 'clearance' : 'reporting');
  if (profile.invoice_types === '0100') flow = 'reporting';
  if (profile.invoice_types === '1000') flow = 'clearance';

  const name = (buyerRow?.name_ar || src.customer?.name || '').trim();
  let buyer: Party | null = null;
  if (flow === 'clearance') {
    if (!name) throw new BuildError('A standard (B2B) invoice needs the customer’s name.');
    if (!buyerRow || !(buyerRow.vat_number || buyerRow.other_id)) {
      throw new BuildError(`${name} has no VAT number or other ID. Add them on the e-invoicing page, or send this as a simplified (B2C) invoice.`);
    }
    if (!buyerRow.street || !buyerRow.city || !buyerRow.postal_code || (buyerRow.country === 'SA' && (!buyerRow.building || !buyerRow.district))) {
      throw new BuildError(`${name}’s address is incomplete. Standard invoices need the street, building number, district, city and postal code.`);
    }
    if (buyerRow.vat_number && buyerRow.country === 'SA' && !/^3\d{13}3$/.test(buyerRow.vat_number)) {
      throw new BuildError(`${name}’s VAT number isn’t a valid Saudi VAT number (15 digits, starting and ending with 3).`);
    }
  }
  if (name) {
    buyer = {
      name,
      vat: buyerRow?.vat_number || null,
      otherId: buyerRow?.vat_number ? null : buyerRow?.other_id || null,
      otherIdScheme: buyerRow?.vat_number ? null : buyerRow?.other_id_scheme || null,
      address: buyerRow?.street && buyerRow.city ? {
        street: buyerRow.street, building: buyerRow.building || '0000', district: buyerRow.district || buyerRow.city,
        city: buyerRow.city, postal: buyerRow.postal_code || '00000', country: buyerRow.country || 'SA'
      } : null
    };
  }

  const currency = (src.invoice.currency || src.base_currency).toUpperCase();
  let sarRate = 1;
  if (currency !== 'SAR') {
    if (src.base_currency === 'SAR') sarRate = Number(src.invoice.exchange_rate);
    else if (src.sar_rate && currency === src.base_currency) sarRate = Number(src.sar_rate);
    else throw new BuildError(`This is in ${currency}, and ZATCA needs the VAT in riyals too. Set the riyal exchange rate on the tax returns page.`);
  }

  // A credit note takes back the same share of every line of the invoice it credits
  const factor = isNote ? Number(src.note!.amount) / Number(src.invoice.amount || 1) : 1;
  const lines = src.lines.map((l) => line(l, factor, isNote ? 'Credit: ' : ''));
  if (!lines.length) throw new BuildError('There are no lines to e-invoice.');

  const ksaTime = ksa.toISOString().slice(11, 19);
  return {
    flow,
    customerName: src.customer?.name || '',
    doc: {
      kind: isNote ? '381' : '388',
      simplified: flow === 'reporting',
      number: isNote ? src.note!.number : src.invoice.number,
      issueDate: date,
      issueTime: ksaTime,
      supplyDate: src.invoice.date.slice(0, 10),
      currency,
      sarRate,
      billingReference: isNote ? src.invoice.number : null,
      reason: isNote ? (src.note!.reason || 'Credit note') : null,
      paymentMeans: '30',
      seller: sellerOf(profile),
      buyer,
      lines
    }
  };
}
