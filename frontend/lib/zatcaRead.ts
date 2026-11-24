// Browser side. Reads a ZATCA (Fatoora) UBL 2.1 e-invoice, credit note or debit note into the fields
// einvoice.import_zatca records. Elements are found by local name so namespace prefixes don't matter.

export type ZatcaLine = { description: string; quantity: number; unit_price: number; percent: number };
export type ZatcaDoc = {
  provider: 'invoiceq' | 'other';
  uuid: string; kind: 'invoice' | 'credit' | 'debit'; flow: 'standard' | 'simplified' | null;
  number: string; issue_date: string; billing_reference: string; currency: string;
  buyer_name: string; buyer_vat: string; seller_name: string; seller_vat: string;
  total_excl: number; vat_total: number; total_incl: number; qr: string;
  lines: ZatcaLine[];
};

const local = (e: Element) => (e.localName || e.tagName).split(':').pop();
const kids = (el: Element | Document | null | undefined, name: string): Element[] =>
  el ? Array.from((el as Element).children || []).filter((c) => local(c) === name) : [];
const kid = (el: Element | Document | null | undefined, name: string) => kids(el, name)[0];
const path = (el: Element | Document | null | undefined, ...names: string[]) =>
  names.reduce<Element | undefined>((at, n) => (at ? kid(at, n) : undefined), el as Element);
const text = (el?: Element) => (el?.textContent || '').trim();
const num = (el?: Element) => {
  const v = Number(text(el));
  return Number.isFinite(v) ? v : 0;
};
const r2 = (v: number) => Math.round((v + Number.EPSILON) * 100) / 100;

const KIND: Record<string, ZatcaDoc['kind']> = { '388': 'invoice', '381': 'credit', '383': 'debit' };

export function readZatcaXml(xml: string, provider: ZatcaDoc['provider'] = 'invoiceq'): ZatcaDoc {
  const doc = new DOMParser().parseFromString(xml, 'application/xml');
  if (doc.getElementsByTagName('parsererror').length) throw new Error('This isn’t a readable XML file');
  const root = doc.documentElement;
  if (!['Invoice', 'CreditNote'].includes(local(root) || '')) throw new Error('This isn’t a ZATCA e-invoice');

  const typeEl = kid(root, 'InvoiceTypeCode') || kid(root, 'CreditNoteTypeCode');
  const kind = KIND[text(typeEl)];
  if (!kind) throw new Error(`Unknown document type ${text(typeEl) || '(none)'}`);
  const subtype = typeEl?.getAttribute('name') || '';
  const flow = subtype.startsWith('01') ? 'standard' : subtype.startsWith('02') ? 'simplified' : null;
  const currency = text(kid(root, 'DocumentCurrencyCode')).toUpperCase();

  const party = (role: string) => path(root, role, 'Party');
  const nameOf = (p?: Element) => text(path(p, 'PartyLegalEntity', 'RegistrationName')) || text(path(p, 'PartyName', 'Name'));
  const vatOf = (p?: Element) => text(path(p, 'PartyTaxScheme', 'CompanyID'));
  const buyer = party('AccountingCustomerParty');
  const seller = party('AccountingSupplierParty');

  // The tax total in the document currency (ZATCA repeats it in SAR when the currency differs)
  const taxTotals = kids(root, 'TaxTotal').map((t) => kid(t, 'TaxAmount')).filter(Boolean) as Element[];
  const vatEl = taxTotals.find((t) => (t.getAttribute('currencyID') || currency).toUpperCase() === currency) || taxTotals[0];
  const totals = kid(root, 'LegalMonetaryTotal');

  const lines: ZatcaLine[] = [];
  for (const line of [...kids(root, 'InvoiceLine'), ...kids(root, 'CreditNoteLine')]) {
    const qty = num(kid(line, 'InvoicedQuantity') || kid(line, 'CreditedQuantity')) || 1;
    const net = num(kid(line, 'LineExtensionAmount'));
    const percent = num(path(line, 'Item', 'ClassifiedTaxCategory', 'Percent'));
    const name = text(path(line, 'Item', 'Name')) || 'Item';
    // Keep quantity x price when it adds up to the line's net amount; otherwise one line at the net amount
    const price = r2(net / qty);
    lines.push(r2(qty * price) === r2(net)
      ? { description: name, quantity: qty, unit_price: price, percent }
      : { description: `${qty} × ${name}`, quantity: 1, unit_price: r2(net), percent });
  }
  // Discounts and charges on the whole document
  for (const ac of kids(root, 'AllowanceCharge')) {
    const charge = text(kid(ac, 'ChargeIndicator')) === 'true';
    const amount = num(kid(ac, 'Amount'));
    if (!amount) continue;
    lines.push({
      description: text(kid(ac, 'AllowanceChargeReason')) || (charge ? 'Charge' : 'Discount'),
      quantity: 1, unit_price: charge ? amount : -amount, percent: num(path(ac, 'TaxCategory', 'Percent'))
    });
  }

  const qrRef = kids(root, 'AdditionalDocumentReference').find((r) => text(kid(r, 'ID')) === 'QR');
  return {
    provider,
    uuid: text(kid(root, 'UUID')),
    kind,
    flow,
    number: text(kid(root, 'ID')),
    issue_date: text(kid(root, 'IssueDate')),
    billing_reference: text(path(root, 'BillingReference', 'InvoiceDocumentReference', 'ID')),
    currency,
    buyer_name: nameOf(buyer),
    buyer_vat: vatOf(buyer),
    seller_name: nameOf(seller),
    seller_vat: vatOf(seller),
    total_excl: num(kid(totals, 'TaxExclusiveAmount')),
    vat_total: num(vatEl),
    total_incl: num(kid(totals, 'TaxInclusiveAmount')),
    qr: text(path(qrRef, 'Attachment', 'EmbeddedDocumentBinaryObject')),
    lines
  };
}

// Get-ly rounds VAT per line. When that differs from the document's VAT by a halala or two,
// one line per VAT rate (ZATCA's own rounding) is used instead, so the books match exactly.
export function linesForBooks(doc: ZatcaDoc): ZatcaLine[] {
  const perLine = r2(doc.lines.reduce((s, l) => s + r2(r2(l.quantity * l.unit_price) * l.percent / 100), 0));
  if (doc.kind === 'credit' || perLine === r2(doc.vat_total)) return doc.lines;
  const byRate = new Map<number, number>();
  for (const l of doc.lines) byRate.set(l.percent, r2((byRate.get(l.percent) || 0) + r2(l.quantity * l.unit_price)));
  return Array.from(byRate.entries()).map(([percent, net]) => ({
    description: `Items on ZATCA ${doc.kind === 'debit' ? 'debit note' : 'invoice'} ${doc.number}${percent ? ` (VAT ${percent}%)` : ''}`,
    quantity: 1, unit_price: net, percent
  }));
}
