import { checkGstin, isStateCode, STATES } from './states';

// Builds the GST e-invoice JSON (schema INV-01, version 1.1) that the Invoice Registration Portal
// (IRP) registers, from an ERP invoice or credit note. Field names, lengths and patterns follow the
// official e-invoice schema published on einvoice1.gst.gov.in. Tax is split into CGST + SGST when the
// seller's state is the place of supply, and IGST otherwise (and always IGST for SEZ and exports).
// Problems are collected and thrown together as a BuildError with plain-English messages.

export class BuildError extends Error {
  problems: string[];
  constructor(problems: string[]) { super(problems.join(' ')); this.name = 'BuildError'; this.problems = problems; }
}

export type SupplyType = 'B2B' | 'SEZWP' | 'SEZWOP' | 'EXPWP' | 'EXPWOP' | 'DEXP';
export const SUPPLY_TYPES: { id: SupplyType; label: string }[] = [
  { id: 'B2B', label: 'Business to business (registered buyer in India)' },
  { id: 'SEZWP', label: 'To an SEZ, with tax paid' },
  { id: 'SEZWOP', label: 'To an SEZ, without tax (under bond or LUT)' },
  { id: 'EXPWP', label: 'Export, with tax paid' },
  { id: 'EXPWOP', label: 'Export, without tax (under bond or LUT)' },
  { id: 'DEXP', label: 'Deemed export' }
];

// GST rates the IRP accepts (percent)
// GST rates (percent, the full rate even when split into CGST + SGST): the e-way bill rate list plus
// the 40% rate from 22 Sept 2025
export const GST_RATES = [0, 0.1, 0.25, 1, 1.5, 3, 5, 6, 7.5, 12, 18, 28, 40];

// Unit quantity codes (UQC) the IRP accepts
export const UNITS = ['BAG', 'BAL', 'BDL', 'BKL', 'BOU', 'BOX', 'BTL', 'BUN', 'CAN', 'CBM', 'CCM', 'CMS', 'CTN', 'DOZ', 'DRM', 'GGK',
  'GMS', 'GRS', 'GYD', 'KGS', 'KLR', 'KME', 'LTR', 'MLT', 'MTR', 'MTS', 'NOS', 'OTH', 'PAC', 'PCS', 'PRS', 'QTL', 'ROL', 'SET',
  'SQF', 'SQM', 'SQY', 'TBS', 'TGM', 'THD', 'TON', 'TUB', 'UGS', 'UNT', 'YDS'];

export type Party = {
  gstin: string | null; legal_name: string | null; trade_name?: string | null;
  address1: string | null; address2?: string | null; location: string | null; pincode: string | null; state_code: string | null;
  phone?: string | null; email?: string | null;
};

export type Settings = {
  seller: Party;
  default_hsn?: string | null;        // used for a line with no HSN/SAC of its own
  default_unit?: string | null;
  default_is_service?: boolean;
};

export type Line = {
  description: string; quantity: number; unit_price: number; discount?: number | null;
  gst_rate: number | null;             // percent, e.g. 18
  hsn?: string | null; unit?: string | null; is_service?: boolean | null;
  cess_rate?: number | null; cess_per_unit?: number | null;
};

export type Source = {
  doc_type: 'INV' | 'CRN' | 'DBN';
  number: string; date: string;        // date as yyyy-mm-dd
  supply_type: SupplyType;
  reverse_charge?: boolean;
  igst_on_intra?: boolean;             // e.g. supplies to an SEZ developer in the same state
  place_of_supply?: string | null;     // two-digit state code; defaults to the buyer's state (96 for exports)
  buyer: Party;
  ship_to?: Party | null;
  lines: Line[];
  total?: number | null;               // the invoice total in the ERP, to carry any rounding
  original?: { number: string; date: string } | null;   // the invoice a credit or debit note is against
  export?: { port?: string | null; shipping_bill_no?: string | null; shipping_bill_date?: string | null; currency?: string | null; country?: string | null; refund_claim?: boolean } | null;
  ewb?: { distance: number; mode?: TransMode | null; transporter_gstin?: string | null; transporter_name?: string | null; doc_no?: string | null; doc_date?: string | null; vehicle_no?: string | null; vehicle_type?: 'R' | 'O' | null } | null;
};

export type TransMode = '1' | '2' | '3' | '4';   // road, rail, air, ship
export const TRANS_MODES: { id: TransMode; label: string }[] = [
  { id: '1', label: 'Road' }, { id: '2', label: 'Rail' }, { id: '3', label: 'Air' }, { id: '4', label: 'Ship' }
];

export const DOC_NO = /^([A-Z1-9]{1}[A-Z0-9/-]{0,15})$/;
export const PIN = /^[1-9][0-9]{5}$/;
export const HSN = /^[0-9]{4}([0-9]{2})?([0-9]{2})?$/;
export const VEHICLE = /^[A-Z0-9]{4,20}$/;

const r2 = (n: number) => Math.round((n + Number.EPSILON) * 100) / 100;
const r3 = (n: number) => Math.round((n + Number.EPSILON) * 1000) / 1000;
// Text fields may not contain double quotes (schema pattern ^([^"])*$)
const clip = (s: string | null | undefined, n: number) => {
  const t = String(s ?? '').replace(/"/g, "'").replace(/\s+/g, ' ').trim();
  return t.length > n ? t.slice(0, n) : t;
};
// dd/mm/yyyy from yyyy-mm-dd (or a timestamp)
export function irpDate(iso: string): string {
  const m = /^(\d{4})-(\d{2})-(\d{2})/.exec(String(iso || ''));
  if (!m) throw new BuildError([`The date “${iso}” isn’t a date.`]);
  return `${m[3]}/${m[2]}/${m[1]}`;
}

// Is the supply taxed as IGST (inter-state) rather than CGST + SGST?
export function isInterState(supply: SupplyType, sellerState: string, pos: string, igstOnIntra = false): boolean {
  if (supply !== 'B2B' && supply !== 'DEXP') return true;
  if (igstOnIntra) return true;
  return sellerState !== pos;
}

function partyProblems(who: string, p: Party, opts: { gstinOptional?: boolean; foreign?: boolean; strict: boolean }): string[] {
  const out: string[] = [];
  const g = String(p.gstin || '').trim().toUpperCase();
  if (opts.foreign) {
    if (g && g !== 'URP') out.push(`For an export, the ${who} GSTIN must be “URP” (unregistered person).`);
  } else if (!g) {
    if (!opts.gstinOptional) out.push(`Add the ${who}’s GSTIN.`);
  } else {
    const c = checkGstin(g);
    if (c === 'format') out.push(`The ${who} GSTIN “${g}” should be 15 characters: 2-digit state code, 10-character PAN, then 3 more.`);
    else if (c === 'state') out.push(`The ${who} GSTIN “${g}” starts with an unknown state code.`);
    else if (c === 'check' && opts.strict) out.push(`The ${who} GSTIN “${g}” has a wrong last character (check digit). Check it for typing mistakes.`);
  }
  if (!clip(p.legal_name, 100) || clip(p.legal_name, 100).length < 3) out.push(`Add the ${who}’s legal name (at least 3 characters).`);
  if (!clip(p.address1, 100) || clip(p.address1, 100).length < 1) out.push(`Add the ${who}’s address.`);
  if (!clip(p.location, 50) || clip(p.location, 50).length < 3) out.push(`Add the ${who}’s town or city (at least 3 characters).`);
  if (opts.foreign) {
    if (String(p.pincode || '') !== '999999') { /* the builder sets 999999 for a foreign buyer */ }
  } else if (!PIN.test(String(p.pincode || ''))) out.push(`The ${who}’s PIN code should be 6 digits.`);
  if (!opts.foreign && !isStateCode(String(p.state_code || ''))) out.push(`Choose the ${who}’s state.`);
  return out;
}

function partyJson(p: Party, opts: { foreign?: boolean; pos?: string; ship?: boolean } = {}) {
  const out: Record<string, unknown> = {
    Gstin: opts.foreign ? 'URP' : String(p.gstin || '').trim().toUpperCase(),
    LglNm: clip(p.legal_name, 100)
  };
  if (clip(p.trade_name, 100).length >= 3) out.TrdNm = clip(p.trade_name, 100);
  if (opts.pos) out.Pos = opts.pos;
  out.Addr1 = clip(p.address1, 100);
  if (clip(p.address2, 100).length >= 3) out.Addr2 = clip(p.address2, 100);
  out.Loc = clip(p.location, 50);
  out.Pin = opts.foreign ? 999999 : Number(p.pincode);
  out.Stcd = opts.foreign ? '96' : String(p.state_code);
  if (!opts.ship) {
    const ph = String(p.phone || '').replace(/[^0-9]/g, '');
    if (ph.length >= 6 && ph.length <= 12) out.Ph = ph;
    const em = clip(p.email, 100);
    if (em.length >= 6 && /^[^@\s]+@[^@\s]+\.[^@\s]+$/.test(em)) out.Em = em;
  }
  return out;
}

export type BuildOptions = { strict?: boolean };  // strict: also reject GSTIN check-digit errors (production)

export function buildInv01(settings: Settings, src: Source, opts: BuildOptions = {}) {
  const strict = !!opts.strict;
  const problems: string[] = [];
  const supply = src.supply_type;
  if (!SUPPLY_TYPES.some((s) => s.id === supply)) problems.push('Choose the type of supply (B2B, SEZ, export or deemed export).');
  const foreign = supply === 'EXPWP' || supply === 'EXPWOP';
  const seller = settings.seller;
  problems.push(...partyProblems('seller', seller, { strict }));
  problems.push(...partyProblems('buyer', src.buyer, { foreign, strict }));
  const sellerState = String(seller.state_code || '');
  if (seller.gstin && isStateCode(sellerState) && String(seller.gstin).slice(0, 2) !== sellerState) {
    problems.push(`The seller GSTIN starts with ${String(seller.gstin).slice(0, 2)} but the seller’s state is ${STATES[sellerState]} (${sellerState}). They must match.`);
  }
  const pos = foreign ? '96' : String(src.place_of_supply || src.buyer.state_code || '');
  if (!isStateCode(pos)) problems.push('Choose the place of supply (the state where the goods or services are supplied).');
  const docNo = String(src.number || '').trim().toUpperCase();
  if (!DOC_NO.test(docNo)) problems.push(`The document number “${src.number}” can’t be used for an e-invoice: it must be at most 16 characters, use only letters, digits, “/” and “-”, and not start with 0, “/” or “-”.`);
  if ((src.doc_type === 'CRN' || src.doc_type === 'DBN') && !src.original) problems.push('A credit or debit note needs the invoice it is against.');
  if (!src.lines.length) problems.push('There are no lines on this document.');
  if (src.lines.length > 1000) problems.push('An e-invoice can have at most 1,000 lines.');
  let dateText = '';
  try { dateText = irpDate(src.date); } catch (e: any) { problems.push(...(e.problems || [String(e.message)])); }

  const inter = isInterState(supply, sellerState, pos, !!src.igst_on_intra);
  const noTax = supply === 'SEZWOP' || supply === 'EXPWOP';

  const items = src.lines.map((l, i) => {
    const n = i + 1;
    const desc = (clip(l.description, 300) || 'Item').padEnd(3, '.');
    const isService = l.is_service ?? settings.default_is_service ?? false;
    const hsn = String(l.hsn || settings.default_hsn || '').replace(/[^0-9]/g, '');
    if (!HSN.test(hsn)) problems.push(`Line ${n} (“${clip(desc, 40)}”) needs an HSN code (goods) or SAC code (services) of 4, 6 or 8 digits.`);
    else if (isService && !hsn.startsWith('99')) problems.push(`Line ${n} is marked as a service, so its code should be a SAC starting with 99 (it is ${hsn}).`);
    const rate = l.gst_rate == null ? null : Number(l.gst_rate);
    if (rate == null || !GST_RATES.includes(rate)) problems.push(`Line ${n} needs a GST rate the IRP accepts (${GST_RATES.join(', ')} percent). It has ${rate == null ? 'none' : rate + '%'}.`);
    const qty = r3(Number(l.quantity) || 0);
    const price = r3(Number(l.unit_price) || 0);
    if (qty < 0 || price < 0) problems.push(`Line ${n} has a negative quantity or price. Use a credit note instead.`);
    const unit = isService ? undefined : (String(l.unit || settings.default_unit || 'NOS').toUpperCase());
    if (unit && !UNITS.includes(unit)) problems.push(`Line ${n} has unit “${unit}”, which isn’t one of the GST unit codes (for example NOS, PCS, KGS, LTR, MTR, BOX).`);
    const tot = r2(qty * price);
    const disc = r2(Math.max(0, Number(l.discount) || 0));
    const ass = r2(tot - disc);
    const rt = rate ?? 0;
    const igst = noTax ? 0 : inter ? r2(ass * rt / 100) : 0;
    const half = noTax || inter ? 0 : r2(ass * rt / 200);
    const cesRt = Math.max(0, Number(l.cess_rate) || 0);
    const ces = noTax ? 0 : r2(ass * cesRt / 100);
    const cesNon = noTax ? 0 : r2(qty * Math.max(0, Number(l.cess_per_unit) || 0));
    const item: Record<string, unknown> = {
      SlNo: String(n), PrdDesc: desc, IsServc: isService ? 'Y' : 'N', HsnCd: hsn,
      Qty: qty, FreeQty: 0
    };
    if (unit) item.Unit = unit;
    Object.assign(item, {
      UnitPrice: price, TotAmt: tot, Discount: disc, PreTaxVal: 0, AssAmt: ass, GstRt: rt,
      IgstAmt: igst, CgstAmt: half, SgstAmt: half, CesRt: cesRt, CesAmt: ces, CesNonAdvlAmt: cesNon,
      StateCesRt: 0, StateCesAmt: 0, StateCesNonAdvlAmt: 0, OthChrg: 0,
      TotItemVal: r2(ass + igst + half + half + ces + cesNon)
    });
    return item;
  });

  const sum = (k: string) => r2(items.reduce((s, it) => s + Number(it[k] || 0), 0));
  const assVal = sum('AssAmt');
  const cgst = sum('CgstAmt'); const sgst = sum('SgstAmt'); const igst = sum('IgstAmt');
  const ces = r2(sum('CesAmt') + sum('CesNonAdvlAmt'));
  const computed = r2(assVal + cgst + sgst + igst + ces);
  // Carry the ERP's own rounding (up to one rupee either way) so the e-invoice total matches the invoice
  let rnd = 0;
  if (src.total != null && Number.isFinite(Number(src.total))) {
    const diff = r2(Number(src.total) - computed);
    if (Math.abs(diff) <= 1) rnd = diff;
    else problems.push(`The lines add up to ${computed.toFixed(2)} with GST, but the invoice total is ${Number(src.total).toFixed(2)}. Check each line’s GST rate.`);
  }

  if (src.ewb) {
    const e = src.ewb;
    if (!(Number(e.distance) >= 0 && Number(e.distance) <= 4000)) problems.push('The distance for the e-way bill should be between 0 and 4,000 km.');
    if (e.vehicle_no && !VEHICLE.test(e.vehicle_no.replace(/[\s-]/g, '').toUpperCase())) problems.push('The vehicle number should be letters and digits only, like KA01AB1234.');
  }
  if (problems.length) throw new BuildError(problems);

  const out: Record<string, unknown> = {
    Version: '1.1',
    TranDtls: {
      TaxSch: 'GST', SupTyp: supply, RegRev: src.reverse_charge ? 'Y' : 'N',
      IgstOnIntra: src.igst_on_intra && !foreign ? 'Y' : 'N'
    },
    DocDtls: { Typ: src.doc_type, No: docNo, Dt: dateText },
    SellerDtls: partyJson(seller),
    BuyerDtls: partyJson(src.buyer, { foreign, pos })
  };
  if (src.ship_to) out.ShipDtls = partyJson(src.ship_to, { foreign: foreign && !src.ship_to.state_code, ship: true });
  out.ItemList = items;
  out.ValDtls = {
    AssVal: assVal, CgstVal: cgst, SgstVal: sgst, IgstVal: igst, CesVal: ces, StCesVal: 0,
    Discount: 0, OthChrg: 0, RndOffAmt: rnd, TotInvVal: r2(computed + rnd)
  };
  if (src.original) out.RefDtls = { PrecDocDtls: [{ InvNo: String(src.original.number).toUpperCase().slice(0, 16), InvDt: irpDate(src.original.date) }] };
  if (foreign && src.export) {
    const x = src.export;
    const exp: Record<string, unknown> = {};
    if (x.shipping_bill_no) exp.ShipBNo = clip(x.shipping_bill_no, 20);
    if (x.shipping_bill_date) exp.ShipBDt = irpDate(x.shipping_bill_date);
    if (x.port) exp.Port = clip(x.port, 10).toUpperCase();
    exp.RefClm = x.refund_claim ? 'Y' : 'N';
    if (x.currency) exp.ForCur = clip(x.currency, 16).toUpperCase();
    if (x.country) exp.CntCode = clip(x.country, 2).toUpperCase();
    out.ExpDtls = exp;
  }
  if (src.ewb) out.EwbDtls = ewbDetails(src.ewb);
  return out;
}

export function ewbDetails(e: NonNullable<Source['ewb']>) {
  const out: Record<string, unknown> = { Distance: Math.round(Number(e.distance) || 0) };
  if (e.transporter_gstin) out.TransId = String(e.transporter_gstin).trim().toUpperCase();
  if (e.transporter_name) out.TransName = clip(e.transporter_name, 100);
  if (e.mode) out.TransMode = e.mode;
  if (e.doc_no) out.TransDocNo = clip(e.doc_no, 15);
  if (e.doc_date) out.TransDocDt = irpDate(e.doc_date);
  if (e.vehicle_no) { out.VehNo = e.vehicle_no.replace(/[\s-]/g, '').toUpperCase(); out.VehType = e.vehicle_type || 'R'; }
  return out;
}

// E-way bill validity in days for normal cargo: one day for every 200 km or part of it (Rule 138(10))
export const ewbValidDays = (km: number, overDimensional = false) => Math.max(1, Math.ceil(Math.max(1, km) / (overDimensional ? 20 : 200)));
