// Shared labels for proforma invoices (Accounting, Proforma invoices). The database checks every value again.

export const PF_STATUS: Record<string, string> = {
  draft: 'Draft',
  sent: 'Sent',
  accepted: 'Accepted',
  paid: 'Advance received',
  converted: 'Invoiced',
  expired: 'Expired',
  cancelled: 'Cancelled'
};

// Pill classes in globals.css
export const PF_PILL: Record<string, string> = {
  draft: 'pending',
  sent: 'sent',
  accepted: 'accepted',
  paid: 'paid',
  converted: 'posted',
  expired: 'expired',
  cancelled: 'cancelled'
};

export const PF_TERMS: { id: string; label: string }[] = [
  { id: 'advance_100', label: '100% advance' },
  { id: 'advance_part', label: 'Part advance, balance before shipment' },
  { id: 'lc_sight', label: 'Letter of credit at sight' },
  { id: 'lc_usance', label: 'Letter of credit, deferred (usance)' },
  { id: 'cad', label: 'Cash against documents' },
  { id: 'net', label: 'Pay within a set number of days' },
  { id: 'other', label: 'Other terms' }
];

export const INCOTERMS: { id: string; label: string }[] = [
  { id: 'EXW', label: 'EXW Ex works' },
  { id: 'FCA', label: 'FCA Free carrier' },
  { id: 'CPT', label: 'CPT Carriage paid to' },
  { id: 'CIP', label: 'CIP Carriage and insurance paid to' },
  { id: 'DAP', label: 'DAP Delivered at place' },
  { id: 'DPU', label: 'DPU Delivered at place unloaded' },
  { id: 'DDP', label: 'DDP Delivered duty paid' },
  { id: 'FAS', label: 'FAS Free alongside ship' },
  { id: 'FOB', label: 'FOB Free on board' },
  { id: 'CFR', label: 'CFR Cost and freight' },
  { id: 'CIF', label: 'CIF Cost, insurance and freight' }
];

export const SHIPPING: { id: string; label: string }[] = [
  { id: 'sea', label: 'Sea' },
  { id: 'air', label: 'Air' },
  { id: 'road', label: 'Road' },
  { id: 'rail', label: 'Rail' },
  { id: 'courier', label: 'Courier' },
  { id: 'multimodal', label: 'Multimodal' }
];

// The payment terms as one sentence for the document
export const termsText = (pf: { payment_terms: string; advance_percent?: number | string | null; due_days?: number | null; terms_note?: string | null }) => {
  const note = pf.terms_note ? ` ${pf.terms_note}` : '';
  switch (pf.payment_terms) {
    case 'advance_100': return `100% advance payment before shipment.${note}`;
    case 'advance_part': return `${Number(pf.advance_percent || 0)}% advance payment, balance before shipment.${note}`;
    case 'lc_sight': return `Irrevocable letter of credit payable at sight.${note}`;
    case 'lc_usance': return `Letter of credit, deferred payment (usance).${note}`;
    case 'cad': return `Cash against documents.${note}`;
    case 'net': return `Payment within ${Number(pf.due_days || 0)} days of the invoice date.${note}`;
    default: return pf.terms_note || '';
  }
};

const round = (value: number) => Math.round((value + Number.EPSILON) * 100) / 100;
// Same rounding as the database: net per line after discount, tax per line on the net
export const lineNet = (line: any) => round(Number(line.quantity || 0) * Number(line.unit_price || 0) * (100 - Number(line.discount || 0)) / 100);
export const lineTax = (line: any, rate: number) => round(lineNet(line) * rate / 100);
