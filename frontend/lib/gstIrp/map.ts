import type { Line, Party, Settings, Source, SupplyType } from './build';
import { checkGstin } from './states';

// Turns the database rows from einvoice.gst_srv_source into the builder's input, and the 30-day
// reporting check. No server-only imports, so the unit tests can load it.

type Ctx = { settings: { gstin: string | null; legal_name: string | null; trade_name: string | null; address1: string | null; address2: string | null;
  location: string | null; pincode: string | null; state_code: string | null; phone: string | null; email: string | null;
  default_hsn: string | null; default_unit: string | null; default_is_service: boolean } };

const firstLine = (t: string | null | undefined) => String(t || '').split(/\r?\n|,/)[0]?.trim() || null;
const pinIn = (t: string | null | undefined) => /\b([1-9][0-9]{5})\b/.exec(String(t || ''))?.[1] || null;

// Turns the database rows into the builder's input
export function toSource(ctx: Ctx, src: any): { settings: Settings; source: Source } {
  const st = ctx.settings;
  const settings: Settings = {
    seller: { gstin: st.gstin, legal_name: st.legal_name, trade_name: st.trade_name, address1: st.address1, address2: st.address2,
      location: st.location, pincode: st.pincode, state_code: st.state_code, phone: st.phone, email: st.email },
    default_hsn: st.default_hsn, default_unit: st.default_unit, default_is_service: st.default_is_service
  };
  const doc = src.doc as { source_type: string; doc_type: 'INV' | 'CRN' | 'DBN'; options?: Record<string, any> };
  const opts = doc.options || {};
  const g = src.buyer?.gst || {};
  const taxNo = String(src.buyer?.tax_number || '').toUpperCase().replace(/\s/g, '');
  const buyer: Party = {
    gstin: g.gstin || (checkGstin(taxNo) !== 'format' ? taxNo : null),
    legal_name: g.legal_name || src.buyer?.name || null, trade_name: g.trade_name || null,
    address1: g.address1 || firstLine(src.buyer?.address), address2: g.address2 || null,
    location: g.location || null, pincode: g.pincode || pinIn(src.buyer?.address),
    state_code: g.state_code || (g.gstin || taxNo).slice(0, 2) || null, phone: src.buyer?.phone || null, email: src.buyer?.email || null
  };
  const supply: SupplyType = opts.supply_type || g.supply_type || 'B2B';
  let lines: Line[] = (src.invoice.lines || []).map((l: any) => ({
    description: l.description, quantity: Number(l.quantity), unit_price: Number(l.unit_price), discount: Number(l.discount) || 0,
    gst_rate: l.gst_rate == null ? null : Number(l.gst_rate), hsn: l.hsn || null, unit: l.unit || null,
    is_service: l.is_service ?? null, cess_rate: l.cess_rate == null ? null : Number(l.cess_rate)
  }));
  let total = Number(src.invoice.total);
  let number = src.invoice.number;
  let date = src.invoice.date;
  let original: Source['original'] = null;
  if (doc.source_type === 'credit_note' && src.credit_note) {
    const cn = src.credit_note;
    // A credit note in the ERP has an amount, not lines: spread it across the invoice's lines in
    // proportion to their value before tax, so each GST rate is credited at the same share
    const invNet = Number(src.invoice.subtotal) || lines.reduce((s, l) => s + l.quantity * l.unit_price - (l.discount || 0), 0);
    const cnNet = Number(cn.amount) - Number(cn.tax || 0);
    const share = invNet > 0 ? Math.min(1, Math.max(0, cnNet / invNet)) : 0;
    if (share < 0.99999) {
      lines = lines.map((l) => ({ ...l, unit_price: Math.round(l.unit_price * share * 1000) / 1000, discount: Math.round((l.discount || 0) * share * 100) / 100 }));
    }
    total = Number(cn.amount);
    number = cn.number; date = cn.date;
    original = { number: src.invoice.number, date: src.invoice.date };
  }
  const source: Source = {
    doc_type: doc.doc_type, number, date, supply_type: supply,
    reverse_charge: !!opts.reverse_charge, igst_on_intra: !!opts.igst_on_intra,
    place_of_supply: opts.place_of_supply || null, buyer,
    ship_to: opts.ship_to || null, lines, total, original,
    export: supply === 'EXPWP' || supply === 'EXPWOP' ? { country: g.country || opts.export?.country || null, currency: opts.export?.currency || (src.invoice.currency !== 'INR' ? src.invoice.currency : null), port: opts.export?.port || null, shipping_bill_no: opts.export?.shipping_bill_no || null, shipping_bill_date: opts.export?.shipping_bill_date || null, refund_claim: !!opts.export?.refund_claim } : null,
    ewb: opts.ewb || null
  };
  return { settings, source };
}

// India date (yyyy-mm-dd) for a moment
const istDate = (ms: number) => new Date(ms + 5.5 * 3600_000).toISOString().slice(0, 10);

export function tooOld(docDate: string, now = Date.now()): boolean {
  const limit = istDate(now - 30 * 86400_000);
  return String(docDate).slice(0, 10) < limit;
}

