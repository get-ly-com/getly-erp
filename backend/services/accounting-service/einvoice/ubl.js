// UBL 2.1 / Peppol BIS Billing 3.0 invoice from the canonical invoice (einvoice.gateway_canonical).
// The ZATCA builder in frontend/lib/zatca is KSA-specific (signing, QR, hash chain) and stays there;
// this one is the plain Peppol profile every gateway provider accepts or converts from.
'use strict';

const esc = (v) => String(v ?? '')
  .replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;').replace(/"/g, '&quot;').replace(/'/g, '&apos;');
const r2 = (n) => Math.round((Number(n) || 0) * 100 + Number.EPSILON) / 100;
const amt = (n) => r2(n).toFixed(2);

// Our tax categories (067) -> UNCL5305 codes used by EN 16931 / Peppol
const CATEGORY = { S: 'S', Z: 'Z', ZC: 'Z', ZX: 'G', E: 'E', O: 'O', IMP: 'S', RCM: 'AE' };
const ratePercent = (rate) => {
  const n = Number(rate) || 0;
  return n > 0 && n < 1 ? r2(n * 100) : r2(n);
};

// Lines with tax worked out, and the tax breakdown grouped by category and rate
function compute(doc) {
  const lines = (doc.lines || []).map((l, i) => {
    const category = CATEGORY[l.tax_category] || (Number(l.tax_rate) > 0 ? 'S' : 'O');
    const rate = ['O', 'E', 'G', 'AE', 'Z'].includes(category) ? 0 : ratePercent(l.tax_rate);
    const quantity = Number(l.quantity ?? 1);
    const price = Number(l.unit_price ?? 0);
    const net = l.net_amount != null ? r2(l.net_amount) : r2(quantity * price);
    return { id: String(l.id || i + 1), description: l.description || 'Item', quantity, price, net, category, rate,
      exemption_code: l.exemption_code, exemption_reason: l.exemption_reason, tax: r2((net * rate) / 100) };
  });
  const groups = new Map();
  for (const l of lines) {
    const key = `${l.category}|${l.rate}`;
    const g = groups.get(key) || { category: l.category, rate: l.rate, taxable: 0, tax: 0,
      exemption_code: l.exemption_code, exemption_reason: l.exemption_reason };
    g.taxable = r2(g.taxable + l.net);
    groups.set(key, g);
  }
  for (const g of groups.values()) g.tax = r2((g.taxable * g.rate) / 100);
  const net = r2(lines.reduce((s, l) => s + l.net, 0));
  const tax = r2([...groups.values()].reduce((s, g) => s + g.tax, 0));
  const paid = r2(doc.totals?.paid || 0);
  return { lines, groups: [...groups.values()], net, tax, gross: r2(net + tax), paid, payable: r2(net + tax - paid) };
}

// Peppol endpoint ids are 'scheme:value' (e.g. 0088:5790000435968)
const endpoint = (party) => {
  const id = party?.peppol_id;
  if (!id || !id.includes(':')) return '';
  const [scheme, ...rest] = id.split(':');
  return `<cbc:EndpointID schemeID="${esc(scheme)}">${esc(rest.join(':'))}</cbc:EndpointID>`;
};

const party = (p, tag) => {
  const taxId = p?.vat || p?.trn || p?.gstin || p?.ntn;
  return `<cac:${tag}><cac:Party>${endpoint(p)}
      <cac:PartyName><cbc:Name>${esc(p?.name)}</cbc:Name></cac:PartyName>
      <cac:PostalAddress>${p?.street ? `<cbc:StreetName>${esc(p.street)}</cbc:StreetName>` : ''}${p?.city ? `<cbc:CityName>${esc(p.city)}</cbc:CityName>` : ''}${p?.postal_code ? `<cbc:PostalZone>${esc(p.postal_code)}</cbc:PostalZone>` : ''}<cac:Country><cbc:IdentificationCode>${esc(p?.country || '')}</cbc:IdentificationCode></cac:Country></cac:PostalAddress>${taxId ? `
      <cac:PartyTaxScheme><cbc:CompanyID>${esc(taxId)}</cbc:CompanyID><cac:TaxScheme><cbc:ID>VAT</cbc:ID></cac:TaxScheme></cac:PartyTaxScheme>` : ''}
      <cac:PartyLegalEntity><cbc:RegistrationName>${esc(p?.name)}</cbc:RegistrationName></cac:PartyLegalEntity>${p?.email ? `
      <cac:Contact><cbc:ElectronicMail>${esc(p.email)}</cbc:ElectronicMail></cac:Contact>` : ''}
    </cac:Party></cac:${tag}>`;
};

// Peppol: category O carries no percent; exempt-type categories carry a reason
const taxCategory = (g, tag = 'cac:TaxCategory', withReason = true) => `<${tag}><cbc:ID>${g.category}</cbc:ID>${g.category === 'O' ? '' : `<cbc:Percent>${g.rate}</cbc:Percent>`}${
  withReason && ['E', 'AE', 'G', 'O'].includes(g.category) ?`${g.exemption_code ? `<cbc:TaxExemptionReasonCode>${esc(g.exemption_code)}</cbc:TaxExemptionReasonCode>` : ''}<cbc:TaxExemptionReason>${esc(g.exemption_reason || ({ E: 'Exempt', AE: 'Reverse charge', G: 'Export outside the EU', O: 'Not subject to VAT' })[g.category])}</cbc:TaxExemptionReason>` : ''
}<cac:TaxScheme><cbc:ID>VAT</cbc:ID></cac:TaxScheme></${tag}>`;

function toUbl(doc) {
  const c = compute(doc);
  const cur = esc(doc.currency || 'USD');
  const a = (n) => `currencyID="${cur}">${amt(n)}`;
  const date = String(doc.issue_date || '').slice(0, 10);
  const lines = c.lines.map((l) => `  <cac:InvoiceLine>
    <cbc:ID>${esc(l.id)}</cbc:ID>
    <cbc:InvoicedQuantity unitCode="C62">${l.quantity}</cbc:InvoicedQuantity>
    <cbc:LineExtensionAmount ${a(l.net)}</cbc:LineExtensionAmount>
    <cac:Item><cbc:Name>${esc(l.description).slice(0, 250)}</cbc:Name>${taxCategory(l, 'cac:ClassifiedTaxCategory', false)}</cac:Item>
    <cac:Price><cbc:PriceAmount ${a(l.price)}</cbc:PriceAmount></cac:Price>
  </cac:InvoiceLine>`).join('\n');
  return `<?xml version="1.0" encoding="UTF-8"?>
<Invoice xmlns="urn:oasis:names:specification:ubl:schema:xsd:Invoice-2" xmlns:cac="urn:oasis:names:specification:ubl:schema:xsd:CommonAggregateComponents-2" xmlns:cbc="urn:oasis:names:specification:ubl:schema:xsd:CommonBasicComponents-2">
  <cbc:CustomizationID>urn:cen.eu:en16931:2017#compliant#urn:fdc:peppol.eu:2017:poacc:billing:3.0</cbc:CustomizationID>
  <cbc:ProfileID>urn:fdc:peppol.eu:2017:poacc:billing:01:1.0</cbc:ProfileID>
  <cbc:ID>${esc(doc.number)}</cbc:ID>
  <cbc:IssueDate>${esc(date)}</cbc:IssueDate>${doc.due_date ? `
  <cbc:DueDate>${esc(String(doc.due_date).slice(0, 10))}</cbc:DueDate>` : ''}
  <cbc:InvoiceTypeCode>380</cbc:InvoiceTypeCode>${doc.note ? `
  <cbc:Note>${esc(doc.note).slice(0, 1000)}</cbc:Note>` : ''}
  <cbc:DocumentCurrencyCode>${cur}</cbc:DocumentCurrencyCode>
  <cbc:BuyerReference>${esc(doc.buyer_reference || doc.number)}</cbc:BuyerReference>
  ${party(doc.seller, 'AccountingSupplierParty')}
  ${party(doc.buyer, 'AccountingCustomerParty')}
  <cac:TaxTotal>
    <cbc:TaxAmount ${a(c.tax)}</cbc:TaxAmount>
${c.groups.map((g) => `    <cac:TaxSubtotal><cbc:TaxableAmount ${a(g.taxable)}</cbc:TaxableAmount><cbc:TaxAmount ${a(g.tax)}</cbc:TaxAmount>${taxCategory(g)}</cac:TaxSubtotal>`).join('\n')}
  </cac:TaxTotal>
  <cac:LegalMonetaryTotal>
    <cbc:LineExtensionAmount ${a(c.net)}</cbc:LineExtensionAmount>
    <cbc:TaxExclusiveAmount ${a(c.net)}</cbc:TaxExclusiveAmount>
    <cbc:TaxInclusiveAmount ${a(c.gross)}</cbc:TaxInclusiveAmount>${c.paid ? `
    <cbc:PrepaidAmount ${a(c.paid)}</cbc:PrepaidAmount>` : ''}
    <cbc:PayableAmount ${a(c.payable)}</cbc:PayableAmount>
  </cac:LegalMonetaryTotal>
${lines}
</Invoice>
`;
}

// Checks every network needs before sending; country rules add their own
function validate(country, doc) {
  const errors = [];
  const warnings = [];
  if (!doc?.number) errors.push('The invoice has no number');
  if (!/^\d{4}-\d{2}-\d{2}/.test(String(doc?.issue_date || ''))) errors.push('The invoice has no issue date');
  if (!/^[A-Z]{3}$/.test(String(doc?.currency || ''))) errors.push('The currency must be a 3-letter code');
  if (!doc?.seller?.name) errors.push('The seller name is missing');
  if (!doc?.seller?.country) errors.push('Set your company’s country in the gateway settings');
  if (!(doc?.seller?.vat || doc?.seller?.trn || doc?.seller?.gstin || doc?.seller?.ntn)) errors.push('Add your VAT / tax registration number in the gateway settings');
  if (!doc?.buyer?.name) errors.push('The customer name is missing');
  if (!doc?.buyer?.country) errors.push('The customer’s country is missing (Customers → e-invoicing details)');
  if (!Array.isArray(doc?.lines) || !doc.lines.length) errors.push('The invoice has no lines');
  const c = compute(doc || {});
  if (doc?.totals?.gross != null && Math.abs(c.gross - Number(doc.totals.gross)) > 0.05) {
    warnings.push(`Lines add up to ${amt(c.gross)} but the invoice total is ${amt(doc.totals.gross)}`);
  }
  const cc = String(country || doc?.buyer?.country || '').toUpperCase();
  if (cc === 'IN' && !doc?.seller?.gstin) errors.push('India needs your GSTIN');
  if (cc === 'PK' && !doc?.seller?.ntn) errors.push('Pakistan needs your NTN');
  if (['AE', 'SA'].includes(cc) && !(doc?.seller?.trn || doc?.seller?.vat)) errors.push('A TRN / VAT number is required');
  if (['BE', 'NL', 'NO', 'DK', 'SE', 'FI', 'DE', 'IT', 'AU', 'NZ', 'SG', 'JP'].includes(cc) && !doc?.seller?.peppol_id) {
    warnings.push('No Peppol participant id is set for your company, so replies may not route back');
  }
  return { ok: errors.length === 0, errors, warnings };
}

// Reads the basics from a received UBL invoice (no XML library: the fields we need are flat)
function parseUbl(xml) {
  const text = String(xml || '');
  const pick = (re) => { const m = text.match(re); return m ? m[1].trim() : null; };
  const block = (tag) => pick(new RegExp(`<cac:${tag}>([\\s\\S]*?)</cac:${tag}>`));
  const supplier = block('AccountingSupplierParty') || '';
  // Who the document is for: the database only files it when this names the receiving company (migration 3130)
  const customer = block('AccountingCustomerParty') || '';
  const inner = (src, re) => { const m = src.match(re); return m ? m[1].trim() : null; };
  const lines = [...text.matchAll(/<cac:InvoiceLine>([\s\S]*?)<\/cac:InvoiceLine>/g)].map(([, l]) => ({
    description: inner(l, /<cbc:Name>([^<]*)<\/cbc:Name>/),
    quantity: Number(inner(l, /<cbc:InvoicedQuantity[^>]*>([^<]*)</) || 1),
    unit_price: Number(inner(l, /<cbc:PriceAmount[^>]*>([^<]*)</) || 0),
    net_amount: Number(inner(l, /<cbc:LineExtensionAmount[^>]*>([^<]*)</) || 0)
  }));
  return {
    number: pick(/<cbc:ID>([^<]*)<\/cbc:ID>/),
    issue_date: pick(/<cbc:IssueDate>([^<]*)</),
    due_date: pick(/<cbc:DueDate>([^<]*)</),
    currency: pick(/<cbc:DocumentCurrencyCode[^>]*>([^<]*)</),
    supplier_name: inner(supplier, /<cbc:RegistrationName>([^<]*)</) || inner(supplier, /<cbc:Name>([^<]*)</),
    supplier_tax_id: inner(supplier, /<cbc:CompanyID[^>]*>([^<]*)</),
    sender_id: inner(supplier, /<cbc:EndpointID[^>]*>([^<]*)</),
    receiver_tax_id: inner(customer, /<cbc:CompanyID[^>]*>([^<]*)</),
    receiver_id: inner(customer, /<cbc:EndpointID[^>]*>([^<]*)</),
    total: Number(pick(/<cbc:PayableAmount[^>]*>([^<]*)</) || pick(/<cbc:TaxInclusiveAmount[^>]*>([^<]*)</) || 0),
    order_reference: pick(/<cac:OrderReference>\s*<cbc:ID>([^<]*)</),
    lines
  };
}

module.exports = { toUbl, validate, compute, parseUbl, esc };
