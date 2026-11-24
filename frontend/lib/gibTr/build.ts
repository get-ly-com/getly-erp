// Turkey e-Fatura / e-Arşiv Fatura: a UBL-TR 1.2 invoice built from an accounting.invoices row
// (through einvoice.gateway_canonical). Sources: GİB "UBL-TR 1.2.1 Paketi" (UBL-TR XSD, UBL-TR_Main_Schematron,
// UBL-TR_Codelist), the GİB "e-Fatura Uygulaması UBL-TR Kılavuzu" and "e-Arşiv Fatura Uygulaması Teknik Kılavuzu".
// See the research notes in the session notes folder (turkey-efatura-research.md).
//
// Which kind: a buyer on GİB's e-Fatura registered-user list gets an e-Fatura (TEMELFATURA or TICARIFATURA);
// anyone else gets an e-Arşiv invoice (EARSIVFATURA). The special integrator (özel entegratör) signs with the
// company's financial seal (mali mühür) and passes the invoice to GİB, so this builder leaves the
// signature out and only adds the cac:Signature reference block UBL-TR asks for.
// Pure functions, no I/O: used by the server route and the tests.

export class TrBuildError extends Error { name = 'BuildError'; }

export type TrProfile = 'TEMELFATURA' | 'TICARIFATURA' | 'EARSIVFATURA';
export type TrType = 'SATIS' | 'IADE' | 'ISTISNA' | 'TEVKIFAT';

export type TrParty = {
  vkn: string;               // 10-digit tax number (VKN) or 11-digit Turkish ID (TCKN)
  name: string;              // company name, or the person's full name
  first_name?: string | null;
  family_name?: string | null;
  tax_office?: string | null;  // vergi dairesi
  street?: string | null;
  building?: string | null;
  district?: string | null;    // ilçe
  city?: string | null;        // il
  postal_code?: string | null;
  country?: string | null;     // country name; Türkiye by default
  email?: string | null;
  phone?: string | null;
  alias?: string | null;       // e-Fatura postbox (urn:mail:defaultpk@...), used by the integrator
};

export type TrLine = {
  description: string; quantity: number; unit_price: number; net_amount: number;
  tax_rate: number | null; tax_category?: string | null; unit_code?: string | null;
  exemption_code?: string | null; exemption_reason?: string | null;
};

export type TrInvoice = {
  id: string;                 // GİB number: 3-character prefix + year + 9-digit sequence (16 characters)
  uuid: string;
  profile: TrProfile;
  type: TrType;
  issue_date: string;         // YYYY-MM-DD
  issue_time?: string | null; // HH:MM:SS
  currency: string;           // ISO 4217; TRY normally
  exchange_rate?: number | null; // TRY per one unit of currency, needed for foreign currency
  notes?: string[];
  seller: TrParty;
  buyer: TrParty;
  lines: TrLine[];
  billing_reference?: { id: string; issue_date: string } | null; // the original invoice, for a return (IADE)
  earsiv?: { send_type: 'ELEKTRONIK' | 'KAGIT'; internet_sale?: { website: string; payment_method: string; payment_date: string; carrier?: string | null } | null } | null;
  xslt?: string | null;       // the company's own invoice design; a plain default is used otherwise
  order_reference?: { id: string; issue_date: string } | null;
};

const r2 = (n: number) => Math.round((n + Number.EPSILON) * 100) / 100;
const amt = (n: number) => r2(n).toFixed(2);
const esc = (s: string) => String(s).replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;').replace(/"/g, '&quot;');

// GİB invoice number: 3 letters/digits, 4-digit year, 9-digit sequence (e.g. GTL2026000000001)
export const TR_NUMBER = /^[A-Z0-9]{3}20\d{2}\d{9}$/;
export const isVkn = (v: string) => /^\d{10}$/.test(v);
export const isTckn = (v: string) => /^[1-9]\d{10}$/.test(v) && tcknOk(v);

// TCKN check digits: d10 = ((odd sum)*7 - even sum) mod 10, d11 = sum of first ten mod 10
export function tcknOk(v: string) {
  const d = v.split('').map(Number);
  const odd = d[0] + d[2] + d[4] + d[6] + d[8];
  const even = d[1] + d[3] + d[5] + d[7];
  const d10 = (((odd * 7 - even) % 10) + 10) % 10;
  const d11 = d.slice(0, 10).reduce((a, b) => a + b, 0) % 10;
  return d[9] === d10 && d[10] === d11;
}

// VKN check digit (GİB algorithm)
export function vknOk(v: string) {
  if (!/^\d{10}$/.test(v)) return false;
  const d = v.split('').map(Number);
  let sum = 0;
  for (let i = 0; i < 9; i++) {
    const t = (d[i] + 9 - i) % 10;
    let p = (t * Math.pow(2, 9 - i)) % 9;
    if (t !== 0 && p === 0) p = 9;
    sum += p;
  }
  return (10 - (sum % 10)) % 10 === d[9];
}

export function trNumber(prefix: string, year: number, seq: number) {
  const p = String(prefix || '').toUpperCase();
  if (!/^[A-Z0-9]{3}$/.test(p)) throw new TrBuildError('The invoice series must be 3 letters or digits (for example GTL).');
  if (seq < 1 || seq > 999999999) throw new TrBuildError('The invoice sequence has run out for this year.');
  return `${p}${year}${String(seq).padStart(9, '0')}`;
}

// The KDV exemption reason codes most ERPs need (UBL-TR_Codelist "istisna" / TaxExemptionReasonCodes).
export const EXEMPTIONS: Record<string, string> = {
  '301': '11/1-a Mal ihracatı',
  '302': '11/1-a Hizmet ihracatı',
  '308': '13/a Deniz hava ve demiryolu taşıma araçlarının teslimi',
  '350': 'Diğerleri',
  '351': 'KDV - İstisna Olmayan Diğer'
};

const partyXml = (tag: string, p: TrParty) => {
  const id = (p.vkn || '').trim();
  const scheme = id.length === 11 ? 'TCKN' : 'VKN';
  const person = scheme === 'TCKN';
  const [first, ...rest] = (p.name || '').trim().split(/\s+/);
  return `<cac:${tag}><cac:Party>`
    + `<cac:PartyIdentification><cbc:ID schemeID="${scheme}">${esc(id)}</cbc:ID></cac:PartyIdentification>`
    + (person ? '' : `<cac:PartyName><cbc:Name>${esc(p.name)}</cbc:Name></cac:PartyName>`)
    + `<cac:PostalAddress>`
    + (p.street ? `<cbc:StreetName>${esc(p.street)}</cbc:StreetName>` : '')
    + (p.building ? `<cbc:BuildingNumber>${esc(p.building)}</cbc:BuildingNumber>` : '')
    + `<cbc:CitySubdivisionName>${esc(p.district || p.city || 'Merkez')}</cbc:CitySubdivisionName>`
    + `<cbc:CityName>${esc(p.city || 'İstanbul')}</cbc:CityName>`
    + (p.postal_code ? `<cbc:PostalZone>${esc(p.postal_code)}</cbc:PostalZone>` : '')
    + `<cac:Country><cbc:Name>${esc(p.country || 'Türkiye')}</cbc:Name></cac:Country>`
    + `</cac:PostalAddress>`
    + (p.tax_office ? `<cac:PartyTaxScheme><cac:TaxScheme><cbc:Name>${esc(p.tax_office)}</cbc:Name></cac:TaxScheme></cac:PartyTaxScheme>` : '')
    + (p.phone || p.email ? `<cac:Contact>${p.phone ? `<cbc:Telephone>${esc(p.phone)}</cbc:Telephone>` : ''}${p.email ? `<cbc:ElectronicMail>${esc(p.email)}</cbc:ElectronicMail>` : ''}</cac:Contact>` : '')
    + (person ? `<cac:Person><cbc:FirstName>${esc(p.first_name || first || p.name)}</cbc:FirstName><cbc:FamilyName>${esc(p.family_name || rest.join(' ') || '-')}</cbc:FamilyName></cac:Person>` : '')
    + `</cac:Party></cac:${tag}>`;
};

// A plain, readable invoice design (XSLT 1.0) embedded in every invoice, as UBL-TR expects
export const DEFAULT_XSLT = `<?xml version="1.0" encoding="UTF-8"?>
<xsl:stylesheet version="1.0" xmlns:xsl="http://www.w3.org/1999/XSL/Transform"
 xmlns:n1="urn:oasis:names:specification:ubl:schema:xsd:Invoice-2"
 xmlns:cac="urn:oasis:names:specification:ubl:schema:xsd:CommonAggregateComponents-2"
 xmlns:cbc="urn:oasis:names:specification:ubl:schema:xsd:CommonBasicComponents-2">
<xsl:output method="html" encoding="UTF-8"/>
<xsl:template match="/n1:Invoice">
<html><head><meta charset="UTF-8"/><title>e-Fatura <xsl:value-of select="cbc:ID"/></title>
<style>body{font-family:Arial,sans-serif;font-size:12px;margin:24px}table{border-collapse:collapse;width:100%}td,th{border:1px solid #999;padding:4px}th{background:#eee}.r{text-align:right}</style></head>
<body>
<h2><xsl:value-of select="cbc:ProfileID"/> - <xsl:value-of select="cbc:InvoiceTypeCode"/></h2>
<p><b>Fatura No:</b> <xsl:value-of select="cbc:ID"/><br/><b>Tarih:</b> <xsl:value-of select="cbc:IssueDate"/><br/><b>ETTN:</b> <xsl:value-of select="cbc:UUID"/></p>
<p><b>Satıcı:</b> <xsl:value-of select="cac:AccountingSupplierParty/cac:Party/cac:PartyName/cbc:Name"/> (VKN/TCKN <xsl:value-of select="cac:AccountingSupplierParty/cac:Party/cac:PartyIdentification/cbc:ID"/>)<br/>
<b>Alıcı:</b> <xsl:value-of select="cac:AccountingCustomerParty/cac:Party/cac:PartyName/cbc:Name"/><xsl:value-of select="cac:AccountingCustomerParty/cac:Party/cac:Person/cbc:FirstName"/><xsl:text> </xsl:text><xsl:value-of select="cac:AccountingCustomerParty/cac:Party/cac:Person/cbc:FamilyName"/> (VKN/TCKN <xsl:value-of select="cac:AccountingCustomerParty/cac:Party/cac:PartyIdentification/cbc:ID"/>)</p>
<table><tr><th>#</th><th>Mal / Hizmet</th><th>Miktar</th><th>Birim Fiyat</th><th>KDV %</th><th>Tutar</th></tr>
<xsl:for-each select="cac:InvoiceLine"><tr><td><xsl:value-of select="cbc:ID"/></td><td><xsl:value-of select="cac:Item/cbc:Name"/></td><td class="r"><xsl:value-of select="cbc:InvoicedQuantity"/></td><td class="r"><xsl:value-of select="cac:Price/cbc:PriceAmount"/></td><td class="r"><xsl:value-of select="cac:TaxTotal/cac:TaxSubtotal/cbc:Percent"/></td><td class="r"><xsl:value-of select="cbc:LineExtensionAmount"/></td></tr></xsl:for-each>
</table>
<p class="r"><b>Mal Hizmet Toplam:</b> <xsl:value-of select="cac:LegalMonetaryTotal/cbc:LineExtensionAmount"/><br/>
<b>KDV:</b> <xsl:value-of select="cac:TaxTotal/cbc:TaxAmount"/><br/>
<b>Ödenecek Tutar:</b> <xsl:value-of select="cac:LegalMonetaryTotal/cbc:PayableAmount"/><xsl:text> </xsl:text><xsl:value-of select="cbc:DocumentCurrencyCode"/></p>
<xsl:for-each select="cbc:Note"><p><xsl:value-of select="."/></p></xsl:for-each>
</body></html>
</xsl:template>
</xsl:stylesheet>
`;

// Checks that need no network: numbers, ids, totals, profile and type combinations
export function checkInvoice(inv: TrInvoice) {
  if (!TR_NUMBER.test(inv.id)) throw new TrBuildError(`The invoice number ${inv.id} isn't in GİB's format (3 characters, the year, then 9 digits, like GTL2026000000001).`);
  if (inv.id.slice(3, 7) !== inv.issue_date.slice(0, 4)) throw new TrBuildError('The year in the invoice number must match the invoice date.');
  if (!/^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i.test(inv.uuid)) throw new TrBuildError('The invoice UUID (ETTN) is missing.');
  const s = (inv.seller.vkn || '').trim();
  if (!(s.length === 10 ? vknOk(s) : s.length === 11 && isTckn(s))) throw new TrBuildError('Your company tax number (VKN, 10 digits) or Turkish ID (TCKN, 11 digits) doesn\'t check out. Fix it under Setup.');
  if (!inv.seller.tax_office) throw new TrBuildError('Add your tax office (vergi dairesi) under Setup.');
  const b = (inv.buyer.vkn || '').trim();
  if (!/^\d{10,11}$/.test(b)) throw new TrBuildError('The customer needs a 10-digit VKN or an 11-digit TCKN. For a consumer with no ID, use 11111111111.');
  if (inv.profile !== 'EARSIVFATURA' && b === '11111111111') throw new TrBuildError('An e-Fatura needs the customer\'s real tax number.');
  if (!inv.lines.length) throw new TrBuildError('This invoice has no lines.');
  if (inv.type === 'IADE') {
    if (!inv.billing_reference?.id) throw new TrBuildError('A return invoice (iade) must name the original invoice number and date.');
    if (inv.profile === 'TICARIFATURA') throw new TrBuildError('A return invoice is sent as TEMELFATURA, not TICARIFATURA.');
  }
  if (inv.currency !== 'TRY' && !(Number(inv.exchange_rate) > 0)) throw new TrBuildError(`An invoice in ${inv.currency} needs the exchange rate to Turkish lira.`);
  for (const [i, l] of inv.lines.entries()) {
    if (!(Number(l.quantity) > 0)) throw new TrBuildError(`Line ${i + 1} needs a quantity above zero.`);
    const rate = Number(l.tax_rate || 0);
    if (![0, 1, 10, 20].includes(rate)) throw new TrBuildError(`Line ${i + 1} has ${rate}% KDV. Turkish KDV rates are 20%, 10%, 1% or 0%.`);
    if (rate === 0 && !l.exemption_code) throw new TrBuildError(`Line ${i + 1} has no KDV, so it needs an exemption reason code (for example 351).`);
  }
}

export type TrTotals = { net: number; tax: number; gross: number; byRate: { rate: number; base: number; tax: number; code?: string | null; reason?: string | null }[] };

export function totalsOf(lines: TrLine[]): TrTotals {
  const map = new Map<string, { rate: number; base: number; tax: number; code?: string | null; reason?: string | null }>();
  let net = 0; let tax = 0;
  for (const l of lines) {
    const base = r2(Number(l.quantity) * Number(l.unit_price));
    const rate = Number(l.tax_rate || 0);
    const t = r2(base * rate / 100);
    net = r2(net + base); tax = r2(tax + t);
    const key = `${rate}|${rate === 0 ? l.exemption_code || '' : ''}`;
    const cur = map.get(key) || { rate, base: 0, tax: 0, code: rate === 0 ? l.exemption_code : null, reason: rate === 0 ? (l.exemption_reason || EXEMPTIONS[l.exemption_code || ''] || null) : null };
    cur.base = r2(cur.base + base); cur.tax = r2(cur.tax + t);
    map.set(key, cur);
  }
  return { net, tax, gross: r2(net + tax), byRate: [...map.values()] };
}

const taxSubtotal = (cur: string, base: number, tax: number, rate: number, code?: string | null, reason?: string | null) =>
  `<cac:TaxSubtotal><cbc:TaxableAmount currencyID="${cur}">${amt(base)}</cbc:TaxableAmount><cbc:TaxAmount currencyID="${cur}">${amt(tax)}</cbc:TaxAmount>`
  + `<cbc:Percent>${rate}</cbc:Percent><cac:TaxCategory>`
  + (code ? `<cbc:TaxExemptionReasonCode>${esc(code)}</cbc:TaxExemptionReasonCode><cbc:TaxExemptionReason>${esc(reason || EXEMPTIONS[code] || 'Diğerleri')}</cbc:TaxExemptionReason>` : '')
  + `<cac:TaxScheme><cbc:Name>KDV</cbc:Name><cbc:TaxTypeCode>0015</cbc:TaxTypeCode></cac:TaxScheme></cac:TaxCategory></cac:TaxSubtotal>`;

const b64 = (s: string) => (typeof Buffer !== 'undefined' ? Buffer.from(s, 'utf8').toString('base64') : btoa(unescape(encodeURIComponent(s))));

export function buildUblTr(inv: TrInvoice): string {
  checkInvoice(inv);
  const cur = inv.currency.toUpperCase();
  const t = totalsOf(inv.lines);
  const time = inv.issue_time || '12:00:00';
  const notes = (inv.notes || []).filter(Boolean);
  const exempt = inv.type === 'SATIS' && t.byRate.some((r) => r.rate === 0) && t.tax === 0 ? 'ISTISNA' : inv.type;
  const xslt = inv.xslt || DEFAULT_XSLT;
  const sellerId = inv.seller.vkn.trim();
  const parts: string[] = [];
  parts.push('<?xml version="1.0" encoding="UTF-8"?>');
  parts.push('<Invoice xmlns="urn:oasis:names:specification:ubl:schema:xsd:Invoice-2"'
    + ' xmlns:cac="urn:oasis:names:specification:ubl:schema:xsd:CommonAggregateComponents-2"'
    + ' xmlns:cbc="urn:oasis:names:specification:ubl:schema:xsd:CommonBasicComponents-2"'
    + ' xmlns:ext="urn:oasis:names:specification:ubl:schema:xsd:CommonExtensionComponents-2"'
    + ' xmlns:ds="http://www.w3.org/2000/09/xmldsig#"'
    + ' xmlns:xades="http://uri.etsi.org/01903/v1.3.2#">');
  // UBL-TR's XSD requires ext:UBLExtensions with one element inside. The integrator replaces this placeholder
  // with the financial-seal (XAdES) signature when it signs; the placeholder is the one Turkish integrators' own
  // samples use for unsigned invoices.
  parts.push('<ext:UBLExtensions><ext:UBLExtension><ext:ExtensionContent><n4:auto-generated_for_wildcard xmlns:n4="http://www.altova.com/samplexml/other-namespace"/></ext:ExtensionContent></ext:UBLExtension></ext:UBLExtensions>');
  parts.push('<cbc:UBLVersionID>2.1</cbc:UBLVersionID><cbc:CustomizationID>TR1.2</cbc:CustomizationID>');
  parts.push(`<cbc:ProfileID>${inv.profile}</cbc:ProfileID><cbc:ID>${inv.id}</cbc:ID><cbc:CopyIndicator>false</cbc:CopyIndicator>`);
  parts.push(`<cbc:UUID>${inv.uuid.toUpperCase()}</cbc:UUID><cbc:IssueDate>${inv.issue_date}</cbc:IssueDate><cbc:IssueTime>${time}</cbc:IssueTime>`);
  parts.push(`<cbc:InvoiceTypeCode>${exempt}</cbc:InvoiceTypeCode>`);
  for (const n of notes) parts.push(`<cbc:Note>${esc(n.slice(0, 1000))}</cbc:Note>`);
  parts.push(`<cbc:DocumentCurrencyCode>${cur}</cbc:DocumentCurrencyCode>`);
  parts.push(`<cbc:LineCountNumeric>${inv.lines.length}</cbc:LineCountNumeric>`);
  if (inv.order_reference) parts.push(`<cac:OrderReference><cbc:ID>${esc(inv.order_reference.id)}</cbc:ID><cbc:IssueDate>${inv.order_reference.issue_date}</cbc:IssueDate></cac:OrderReference>`);
  if (inv.type === 'IADE' && inv.billing_reference) {
    parts.push(`<cac:BillingReference><cac:InvoiceDocumentReference><cbc:ID>${esc(inv.billing_reference.id)}</cbc:ID><cbc:IssueDate>${inv.billing_reference.issue_date}</cbc:IssueDate><cbc:DocumentTypeCode>IADE</cbc:DocumentTypeCode></cac:InvoiceDocumentReference></cac:BillingReference>`);
  }
  parts.push(`<cac:AdditionalDocumentReference><cbc:ID>${inv.uuid.toUpperCase()}</cbc:ID><cbc:IssueDate>${inv.issue_date}</cbc:IssueDate><cbc:DocumentType>XSLT</cbc:DocumentType>`
    + `<cac:Attachment><cbc:EmbeddedDocumentBinaryObject characterSetCode="UTF-8" encodingCode="Base64" filename="${inv.id}.xslt" mimeCode="application/xml">${b64(xslt)}</cbc:EmbeddedDocumentBinaryObject></cac:Attachment></cac:AdditionalDocumentReference>`);
  if (inv.profile === 'EARSIVFATURA') {
    const send = inv.earsiv?.send_type || 'ELEKTRONIK';
    parts.push(`<cac:AdditionalDocumentReference><cbc:ID>${send}</cbc:ID><cbc:IssueDate>${inv.issue_date}</cbc:IssueDate><cbc:DocumentTypeCode>SEND_TYPE</cbc:DocumentTypeCode></cac:AdditionalDocumentReference>`);
  }
  parts.push('<cac:Signature>'
    + `<cbc:ID schemeID="VKN_TCKN">${esc(sellerId)}</cbc:ID>`
    + `<cac:SignatoryParty><cac:PartyIdentification><cbc:ID schemeID="${sellerId.length === 11 ? 'TCKN' : 'VKN'}">${esc(sellerId)}</cbc:ID></cac:PartyIdentification>`
    + `<cac:PostalAddress><cbc:CitySubdivisionName>${esc(inv.seller.district || inv.seller.city || 'Merkez')}</cbc:CitySubdivisionName><cbc:CityName>${esc(inv.seller.city || 'İstanbul')}</cbc:CityName><cac:Country><cbc:Name>${esc(inv.seller.country || 'Türkiye')}</cbc:Name></cac:Country></cac:PostalAddress></cac:SignatoryParty>`
    + '<cac:DigitalSignatureAttachment><cac:ExternalReference><cbc:URI>#Signature</cbc:URI></cac:ExternalReference></cac:DigitalSignatureAttachment>'
    + '</cac:Signature>');
  parts.push(partyXml('AccountingSupplierParty', inv.seller));
  parts.push(partyXml('AccountingCustomerParty', inv.buyer));
  if (inv.profile === 'EARSIVFATURA' && inv.earsiv?.internet_sale) {
    const s = inv.earsiv.internet_sale;
    parts.push(`<cac:PaymentMeans><cbc:PaymentMeansCode>${esc(s.payment_method)}</cbc:PaymentMeansCode><cbc:PaymentDueDate>${s.payment_date}</cbc:PaymentDueDate></cac:PaymentMeans>`);
  }
  if (cur !== 'TRY') {
    parts.push(`<cac:PricingExchangeRate><cbc:SourceCurrencyCode>${cur}</cbc:SourceCurrencyCode><cbc:TargetCurrencyCode>TRY</cbc:TargetCurrencyCode><cbc:CalculationRate>${Number(inv.exchange_rate).toFixed(4)}</cbc:CalculationRate></cac:PricingExchangeRate>`);
  }
  parts.push(`<cac:TaxTotal><cbc:TaxAmount currencyID="${cur}">${amt(t.tax)}</cbc:TaxAmount>`
    + t.byRate.map((r) => taxSubtotal(cur, r.base, r.tax, r.rate, r.code, r.reason)).join('') + '</cac:TaxTotal>');
  parts.push(`<cac:LegalMonetaryTotal><cbc:LineExtensionAmount currencyID="${cur}">${amt(t.net)}</cbc:LineExtensionAmount>`
    + `<cbc:TaxExclusiveAmount currencyID="${cur}">${amt(t.net)}</cbc:TaxExclusiveAmount>`
    + `<cbc:TaxInclusiveAmount currencyID="${cur}">${amt(t.gross)}</cbc:TaxInclusiveAmount>`
    + `<cbc:AllowanceTotalAmount currencyID="${cur}">0.00</cbc:AllowanceTotalAmount>`
    + `<cbc:PayableAmount currencyID="${cur}">${amt(t.gross)}</cbc:PayableAmount></cac:LegalMonetaryTotal>`);
  inv.lines.forEach((l, i) => {
    const base = r2(Number(l.quantity) * Number(l.unit_price));
    const rate = Number(l.tax_rate || 0);
    const tax = r2(base * rate / 100);
    const code = rate === 0 ? l.exemption_code : null;
    parts.push(`<cac:InvoiceLine><cbc:ID>${i + 1}</cbc:ID>`
      + `<cbc:InvoicedQuantity unitCode="${esc(l.unit_code || 'C62')}">${Number(l.quantity)}</cbc:InvoicedQuantity>`
      + `<cbc:LineExtensionAmount currencyID="${cur}">${amt(base)}</cbc:LineExtensionAmount>`
      + `<cac:TaxTotal><cbc:TaxAmount currencyID="${cur}">${amt(tax)}</cbc:TaxAmount>${taxSubtotal(cur, base, tax, rate, code, l.exemption_reason)}</cac:TaxTotal>`
      + `<cac:Item><cbc:Name>${esc((l.description || 'Mal/Hizmet').slice(0, 250))}</cbc:Name></cac:Item>`
      + `<cac:Price><cbc:PriceAmount currencyID="${cur}">${Number(l.unit_price).toFixed(Number.isInteger(Number(l.unit_price) * 100) ? 2 : 4)}</cbc:PriceAmount></cac:Price>`
      + '</cac:InvoiceLine>');
  });
  parts.push('</Invoice>');
  return parts.join('');
}
