// UBL 2.1 invoice XML with the ZATCA (KSA) extensions, written straight into canonical form.
// Sources: ZATCA "E-Invoice XML Implementation Standard" (UBL 2.1 profile, business rules BR-KSA-*),
// and the ZATCA "E-Invoice Security Features Implementation Standards" v1.2 section 2.3.3 (the
// signature transforms) and section 3 (previous invoice hash).
//
// Why canonical form: the invoice hash is SHA-256 over the document after removing
// ext:UBLExtensions, cac:Signature and the QR cac:AdditionalDocumentReference, then applying
// Canonical XML 1.1 (http://www.w3.org/2006/12/xml-c14n11). We write the XML without any
// indentation, with namespace declarations only on the root, attributes in canonical order,
// empty elements as start and end tags and text escaped the C14N way. Removing those three
// elements then leaves exactly the canonical text, so the hash we compute is the hash ZATCA computes.
// Server only.

export type El = { name: string; attrs?: Record<string, string>; children?: (El | string)[] };

export const el = (name: string, attrs: Record<string, string> | null, ...children: (El | string | null | undefined | false)[]): El => ({
  name,
  attrs: attrs || undefined,
  children: children.filter((c): c is El | string => c !== null && c !== undefined && c !== false)
});

const text = (s: string) => s.replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;').replace(/\r/g, '&#xD;');
const attr = (s: string) => s.replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/"/g, '&quot;').replace(/\t/g, '&#x9;').replace(/\n/g, '&#xA;').replace(/\r/g, '&#xD;');

// C14N order: the default namespace, then prefixed namespaces by prefix, then plain attributes by name
const attrOrder = (a: string, b: string) => {
  const rank = (k: string) => (k === 'xmlns' ? 0 : k.startsWith('xmlns:') ? 1 : 2);
  return rank(a) - rank(b) || (a < b ? -1 : a > b ? 1 : 0);
};

export function serialize(node: El | string, skip?: (e: El) => boolean): string {
  if (typeof node === 'string') return text(node);
  if (skip && skip(node)) return '';
  const attrs = Object.keys(node.attrs || {}).sort(attrOrder).map((k) => ` ${k}="${attr(node.attrs![k])}"`).join('');
  const inner = (node.children || []).map((c) => serialize(c, skip)).join('');
  return `<${node.name}${attrs}>${inner}</${node.name}>`;
}

export const NS = {
  inv: 'urn:oasis:names:specification:ubl:schema:xsd:Invoice-2',
  cac: 'urn:oasis:names:specification:ubl:schema:xsd:CommonAggregateComponents-2',
  cbc: 'urn:oasis:names:specification:ubl:schema:xsd:CommonBasicComponents-2',
  ext: 'urn:oasis:names:specification:ubl:schema:xsd:CommonExtensionComponents-2',
  sig: 'urn:oasis:names:specification:ubl:schema:xsd:CommonSignatureComponents-2',
  sac: 'urn:oasis:names:specification:ubl:schema:xsd:SignatureAggregateComponents-2',
  sbc: 'urn:oasis:names:specification:ubl:schema:xsd:SignatureBasicComponents-2',
  ds: 'http://www.w3.org/2000/09/xmldsig#',
  xades: 'http://uri.etsi.org/01903/v1.3.2#'
};

// ---------- The document ----------

export type TaxCategory = 'S' | 'Z' | 'E' | 'O';

export type Address = {
  street: string; building: string; plot?: string | null; district: string; city: string;
  postal: string; region?: string | null; country: string;
};

export type Party = {
  name: string;
  vat?: string | null;                 // 15 digits for a Saudi VAT number
  otherId?: string | null;             // CR number or another identifier
  otherIdScheme?: string | null;       // CRN, MOM, MLS, 700, SAG, OTH, TIN, NAT, GCC, IQA, PAS
  address?: Address | null;
};

export type Line = {
  name: string; quantity: number; price: number;
  category: TaxCategory; rate: number; exemptionCode?: string | null; exemptionReason?: string | null;
};

export type DocKind = '388' | '381' | '383';   // invoice, credit note, debit note

export type DocInput = {
  kind: DocKind;
  simplified: boolean;                 // B2C, reported within 24 hours; false is B2B, cleared first
  number: string;
  uuid: string;
  issueDate: string;                   // YYYY-MM-DD
  issueTime: string;                   // HH:mm:ss
  supplyDate?: string | null;          // KSA-5, needed on standard invoices
  currency: string;                    // document currency (BT-5)
  sarRate: number;                     // riyals per one unit of the document currency
  icv: number;                         // invoice counter value (KSA-16)
  pih: string;                         // previous invoice hash, base64 (KSA-13)
  billingReference?: string | null;    // the original invoice number, for credit and debit notes (BT-25)
  reason?: string | null;              // why the note was issued (KSA-10)
  paymentMeans: string;                // UNTDID 4461: 10 cash, 30 credit, 42 bank transfer, 48 card, 1 not defined
  seller: Party & { address: Address };
  buyer?: Party | null;
  lines: Line[];
};

export type Totals = {
  lineExtension: number; taxExclusive: number; vat: number; vatSar: number; taxInclusive: number; payable: number;
  subtotals: { category: TaxCategory; rate: number; exemptionCode?: string | null; exemptionReason?: string | null; taxable: number; tax: number }[];
  lineVat: number[];
};

export const round2 = (n: number) => Math.round((n + Number.EPSILON) * 100) / 100;
export const amount = (n: number) => round2(n).toFixed(2);

export function totals(doc: DocInput): Totals {
  const groups = new Map<string, Totals['subtotals'][number]>();
  const lineVat: number[] = [];
  let lineExtension = 0;
  for (const line of doc.lines) {
    const net = round2(line.quantity * line.price);
    lineExtension += net;
    lineVat.push(round2((net * line.rate) / 100));
    const key = `${line.category}|${line.rate}|${line.exemptionCode || ''}`;
    const g = groups.get(key) || { category: line.category, rate: line.rate, exemptionCode: line.exemptionCode, exemptionReason: line.exemptionReason, taxable: 0, tax: 0 };
    g.taxable = round2(g.taxable + net);
    groups.set(key, g);
  }
  const subtotals = Array.from(groups.values()).map((g) => ({ ...g, tax: round2((g.taxable * g.rate) / 100) }));
  const vat = round2(subtotals.reduce((s, g) => s + g.tax, 0));
  lineExtension = round2(lineExtension);
  return {
    lineExtension, taxExclusive: lineExtension, vat, vatSar: round2(vat * doc.sarRate),
    taxInclusive: round2(lineExtension + vat), payable: round2(lineExtension + vat), subtotals, lineVat
  };
}

const cbc = (name: string, value: string, attrs?: Record<string, string>) => el(`cbc:${name}`, attrs || null, value);
const money = (name: string, value: number, currency: string) => cbc(name, amount(value), { currencyID: currency });

function addressEl(a: Address) {
  return el('cac:PostalAddress', null,
    cbc('StreetName', a.street),
    cbc('BuildingNumber', a.building),
    a.plot ? cbc('PlotIdentification', a.plot) : null,
    cbc('CitySubdivisionName', a.district),
    cbc('CityName', a.city),
    cbc('PostalZone', a.postal),
    a.region ? cbc('CountrySubentity', a.region) : null,
    el('cac:Country', null, cbc('IdentificationCode', a.country))
  );
}

function partyEl(p: Party, seller: boolean) {
  return el('cac:Party', null,
    p.otherId ? el('cac:PartyIdentification', null, cbc('ID', p.otherId, { schemeID: p.otherIdScheme || (seller ? 'CRN' : 'OTH') })) : null,
    p.address ? addressEl(p.address) : null,
    p.vat ? el('cac:PartyTaxScheme', null, cbc('CompanyID', p.vat), el('cac:TaxScheme', null, cbc('ID', 'VAT'))) : (seller ? null : el('cac:PartyTaxScheme', null, el('cac:TaxScheme', null, cbc('ID', 'VAT')))),
    el('cac:PartyLegalEntity', null, cbc('RegistrationName', p.name))
  );
}

const taxCategoryEl = (name: 'TaxCategory' | 'ClassifiedTaxCategory', g: { category: TaxCategory; rate: number; exemptionCode?: string | null; exemptionReason?: string | null }) =>
  el(`cac:${name}`, null,
    cbc('ID', g.category, name === 'TaxCategory' ? { schemeAgencyID: '6', schemeID: 'UN/ECE 5305' } : undefined),
    cbc('Percent', amount(g.rate)),
    name === 'TaxCategory' && g.category !== 'S' && g.exemptionCode ? cbc('TaxExemptionReasonCode', g.exemptionCode) : null,
    name === 'TaxCategory' && g.category !== 'S' && g.exemptionReason ? cbc('TaxExemptionReason', g.exemptionReason) : null,
    el('cac:TaxScheme', null, cbc('ID', 'VAT', name === 'TaxCategory' ? { schemeAgencyID: '6', schemeID: 'UN/ECE 5153' } : undefined))
  );

// The signature parts are passed in after hashing; for the hash they are left out.
export type Stamp = { extensions: El; qr: string } | null;

export function invoiceTree(doc: DocInput, stamp: Stamp): { root: El; totals: Totals } {
  const t = totals(doc);
  const c = doc.currency;
  // Invoice type transaction code, KSA-2: 01 standard or 02 simplified, then five flags (third party,
  // nominal, exports, summary, self-billed) which this app does not use yet.
  const typeName = `${doc.simplified ? '02' : '01'}00000`;

  const root = el('Invoice', { xmlns: NS.inv, 'xmlns:cac': NS.cac, 'xmlns:cbc': NS.cbc, 'xmlns:ext': NS.ext },
    stamp ? stamp.extensions : null,
    cbc('ProfileID', 'reporting:1.0'),
    cbc('ID', doc.number),
    cbc('UUID', doc.uuid),
    cbc('IssueDate', doc.issueDate),
    cbc('IssueTime', doc.issueTime),
    cbc('InvoiceTypeCode', doc.kind, { name: typeName }),
    cbc('DocumentCurrencyCode', c),
    cbc('TaxCurrencyCode', 'SAR'),
    doc.kind !== '388' && doc.billingReference
      ? el('cac:BillingReference', null, el('cac:InvoiceDocumentReference', null, cbc('ID', doc.billingReference)))
      : null,
    el('cac:AdditionalDocumentReference', null, cbc('ID', 'ICV'), cbc('UUID', String(doc.icv))),
    el('cac:AdditionalDocumentReference', null, cbc('ID', 'PIH'),
      el('cac:Attachment', null, cbc('EmbeddedDocumentBinaryObject', doc.pih, { mimeCode: 'text/plain' }))),
    stamp
      ? el('cac:AdditionalDocumentReference', null, cbc('ID', 'QR'),
          el('cac:Attachment', null, cbc('EmbeddedDocumentBinaryObject', stamp.qr, { mimeCode: 'text/plain' })))
      : null,
    stamp
      ? el('cac:Signature', null,
          cbc('ID', 'urn:oasis:names:specification:ubl:signature:Invoice'),
          cbc('SignatureMethod', 'urn:oasis:names:specification:ubl:dsig:enveloped:xades'))
      : null,
    el('cac:AccountingSupplierParty', null, partyEl(doc.seller, true)),
    el('cac:AccountingCustomerParty', null, doc.buyer ? partyEl(doc.buyer, false) : null),
    doc.supplyDate ? el('cac:Delivery', null, cbc('ActualDeliveryDate', doc.supplyDate)) : null,
    el('cac:PaymentMeans', null,
      cbc('PaymentMeansCode', doc.paymentMeans),
      doc.kind !== '388' && doc.reason ? cbc('InstructionNote', doc.reason) : null),
    // BR-KSA-EN16931-08 style: one total in the tax currency (SAR) and one with the breakdown
    el('cac:TaxTotal', null, money('TaxAmount', t.vatSar, 'SAR')),
    el('cac:TaxTotal', null,
      money('TaxAmount', t.vat, c),
      ...t.subtotals.map((g) => el('cac:TaxSubtotal', null,
        money('TaxableAmount', g.taxable, c),
        money('TaxAmount', g.tax, c),
        taxCategoryEl('TaxCategory', g)))),
    el('cac:LegalMonetaryTotal', null,
      money('LineExtensionAmount', t.lineExtension, c),
      money('TaxExclusiveAmount', t.taxExclusive, c),
      money('TaxInclusiveAmount', t.taxInclusive, c),
      money('AllowanceTotalAmount', 0, c),
      money('PrepaidAmount', 0, c),
      money('PayableAmount', t.payable, c)),
    ...doc.lines.map((line, i) => {
      const net = round2(line.quantity * line.price);
      return el('cac:InvoiceLine', null,
        cbc('ID', String(i + 1)),
        cbc('InvoicedQuantity', String(line.quantity), { unitCode: 'PCE' }),
        money('LineExtensionAmount', net, c),
        el('cac:TaxTotal', null, money('TaxAmount', t.lineVat[i], c), money('RoundingAmount', net + t.lineVat[i], c)),
        el('cac:Item', null, cbc('Name', line.name), taxCategoryEl('ClassifiedTaxCategory', line)),
        el('cac:Price', null, cbc('PriceAmount', String(round4(line.price)), { currencyID: c })));
    })
  );
  return { root, totals: t };
}

const round4 = (n: number) => Math.round(n * 10000) / 10000;

// The canonical text ZATCA hashes: the invoice without the extensions, signature and QR
export const hashInput = (root: El) =>
  serialize(root, (e) => e.name === 'ext:UBLExtensions' || e.name === 'cac:Signature'
    || (e.name === 'cac:AdditionalDocumentReference' && (e.children?.[0] as El | undefined)?.children?.[0] === 'QR'));

export const XML_DECLARATION = '<?xml version="1.0" encoding="UTF-8"?>\n';
