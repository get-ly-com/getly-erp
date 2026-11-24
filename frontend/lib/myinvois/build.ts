import { createHash, createPrivateKey, sign as rsaSign, X509Certificate } from 'crypto';
import { GENERAL_TIN } from './codes';

// Builds the LHDN MyInvois e-invoice (UBL 2.1 in LHDN's JSON form) from the ERP's invoice, credit
// note or consolidated sales, and signs it (version 1.1) when the company's certificate is saved.
// Sources (checked 2026-11-22):
//   https://sdk.myinvois.hasil.gov.my/documents/invoice-v1-0/  (fields, mandatory list, limits)
//   https://sdk.myinvois.hasil.gov.my/files/sdksamples/1.0-Invoice-Sample.json  (the JSON shape)
//   https://sdk.myinvois.hasil.gov.my/signature-creation-json/  (the 7 signing steps)
// JSON conventions: root keys _D/_A/_B, every element is an array, a leaf is [{"_": value, attr...}],
// amounts are JSON numbers. Credit and debit notes use the Invoice root with type 02/03 and a
// BillingReference to the original. The issue date and time are the UTC moment of submission
// (LHDN refuses an issue time more than 72 hours old). Server only.

export class BuildError extends Error {
  problems: string[];
  constructor(problems: string[]) { super(problems.join(' ')); this.problems = problems; this.name = 'BuildError'; }
}

export type MySettings = {
  supplier_name: string | null; tin: string | null; id_type: string | null; id_value: string | null; sst_number: string | null; ttx_number: string | null;
  msic_code: string | null; business_activity: string | null; address1: string | null; address2: string | null; address3: string | null;
  postcode: string | null; city: string | null; state_code: string | null; country_code: string | null; phone: string | null; email: string | null;
  default_classification: string | null; default_tax_type: string | null; default_unit: string | null;
};

type Line = { description: string; quantity: number; unit_price: number; discount?: number; tax_rate?: number | null; tax_type?: string | null;
  exemption_reason?: string | null; classification?: string | null; unit_code?: string | null; tariff_code?: string | null };
type Buyer = { name: string | null; address: string | null; email: string | null; phone: string | null; tin: string | null; id_type: string | null;
  id_value: string | null; sst_number: string | null; address1: string | null; postcode: string | null; city: string | null; state_code: string | null; country_code: string | null };

export type MySource = {
  kind: 'invoice' | 'credit_note' | 'debit_note' | 'consolidated'; number: string | null; date?: string; currency: string | null; exchange_rate?: number | null;
  subtotal?: number; tax?: number; total?: number; description?: string | null; lines: any[]; buyer?: Buyer;
  credit?: { amount: number; tax: number; reason: string | null; invoice_number: string; original: { number: string; uuid: string } | null } | null;
  period_start?: string; period_end?: string;
};

export type Signer = { certPem: string; keyPem: string };

const r2 = (n: number) => Math.round((Number(n) + Number.EPSILON) * 100) / 100;
const v = (value: unknown, attrs: Record<string, unknown> = {}) => [{ _: value, ...attrs }];
const text = (s: unknown, max: number) => String(s ?? '').replace(/\s+/g, ' ').trim().slice(0, max);
const SCHEME = [{ ID: v('OTH', { schemeID: 'UN/ECE 5153', schemeAgencyID: '6' }) }];
const TAX_TYPES = ['01', '02', '03', '04', '05', '06', 'E'];

function address(a: { line1: string; line2?: string | null; line3?: string | null; city: string; postcode: string | null; state: string; country: string }) {
  const lines = [a.line1, a.line2, a.line3].filter((x) => x && String(x).trim()).map((x) => ({ Line: v(text(x, 150)) }));
  return [{
    CityName: v(text(a.city, 50)),
    PostalZone: v(text(a.postcode || '', 50)),
    CountrySubentityCode: v(a.state),
    AddressLine: lines,
    Country: [{ IdentificationCode: v(a.country, { listID: 'ISO3166-1', listAgencyID: '6' }) }]
  }];
}

type Built = { net: number; tax: number; rate: number; type: string; reason: string | null; description: string; quantity: number; unitPrice: number;
  discount: number; classification: string; unit: string; tariff: string | null };

export function buildDocument(s: MySettings, src: MySource, opts: { docType: '01' | '02' | '03' | '04'; signer?: Signer | null; now?: Date }): { document: any; version: '1.0' | '1.1' } {
  const problems: string[] = [];
  const need = (val: unknown, msg: string) => { if (!val || !String(val).trim()) problems.push(msg); };
  need(s.supplier_name, 'Add your registered business name on the Setup tab.');
  need(s.tin, 'Add your TIN on the Setup tab.');
  need(s.id_value, 'Add your registration number (BRN, or NRIC for individuals) on the Setup tab.');
  need(s.msic_code, 'Add your 5-digit MSIC code on the Setup tab.');
  need(s.business_activity, 'Add your business activity description on the Setup tab (LHDN prints it next to the MSIC code).');
  need(s.address1, 'Add your address on the Setup tab.');
  need(s.city, 'Add your city on the Setup tab.');
  need(s.state_code, 'Choose your state on the Setup tab.');
  need(s.phone, 'Add your phone number on the Setup tab.');

  const currency = (src.currency || 'MYR').toUpperCase();
  const isConsolidated = src.kind === 'consolidated';
  const defaultType = s.default_tax_type && TAX_TYPES.includes(s.default_tax_type) ? s.default_tax_type : '06';
  const defaultClass = isConsolidated ? '004' : (s.default_classification || '022');
  const defaultUnit = s.default_unit || 'C62';

  // ---- lines
  const lines: Built[] = [];
  if (isConsolidated) {
    // One line per sale (LHDN allows one line per receipt), or per day when there are very many
    const sales = (src.lines || []) as { number: string; date: string; total: number; tax: number }[];
    const groups: { label: string; total: number; tax: number }[] = [];
    if (sales.length <= 400) sales.forEach((x) => groups.push({ label: `Receipt ${x.number}`, total: Number(x.total || 0), tax: Number(x.tax || 0) }));
    else {
      const byDay = new Map<string, { first: string; last: string; total: number; tax: number }>();
      for (const x of sales) {
        const g = byDay.get(x.date) || { first: x.number, last: x.number, total: 0, tax: 0 };
        g.last = x.number; g.total += Number(x.total || 0); g.tax += Number(x.tax || 0);
        byDay.set(x.date, g);
      }
      byDay.forEach((g, day) => groups.push({ label: `Receipts ${g.first} - ${g.last} (${day})`, total: g.total, tax: g.tax }));
    }
    for (const g of groups) {
      const net = r2(g.total - g.tax);
      const tax = r2(g.tax);
      const type = tax > 0 ? defaultType : '06';
      lines.push({ net, tax, rate: net > 0 && tax > 0 ? r2((tax / net) * 100) : 0, type, reason: null, description: text(g.label, 300), quantity: 1,
        unitPrice: net, discount: 0, classification: '004', unit: defaultUnit, tariff: null });
    }
    if (!lines.length) problems.push('There are no sales in this consolidated e-invoice.');
  } else if ((src.kind === 'credit_note' || src.kind === 'debit_note') && src.credit) {
    const total = Number(src.credit.amount || 0);
    const tax = r2(Number(src.credit.tax || 0));
    const net = r2(total - tax);
    const type = tax > 0 ? defaultType : '06';
    lines.push({ net, tax, rate: net > 0 && tax > 0 ? r2((tax / net) * 100) : 0, type, reason: null,
      description: text(`${src.kind === 'credit_note' ? 'Credit' : 'Debit'} for invoice ${src.credit.invoice_number}${src.credit.reason ? `: ${src.credit.reason}` : ''}`, 300),
      quantity: 1, unitPrice: net, discount: 0, classification: defaultClass, unit: defaultUnit, tariff: null });
    if (!src.credit.original) problems.push(`Invoice ${src.credit.invoice_number} needs a valid MyInvois e-invoice before this ${src.kind === 'credit_note' ? 'credit' : 'debit'} note can refer to it. Send the invoice first.`);
  } else {
    const raw = (src.lines || []) as Line[];
    raw.forEach((l, i) => {
      const quantity = Number(l.quantity || 0) || 1;
      const unitPrice = Number(l.unit_price || 0);
      const discount = r2(Number(l.discount || 0));
      const net = r2(quantity * unitPrice - discount);
      const rate = Number(l.tax_rate || 0);
      let type = l.tax_type && TAX_TYPES.includes(l.tax_type) ? l.tax_type : rate > 0 ? defaultType : '06';
      if (rate > 0 && type === '06') {
        problems.push(`Line ${i + 1} has ${rate}% tax but no LHDN tax type. Choose one for the tax rate under Tax types, buyers and items (or set the usual tax type on Setup).`);
        type = '01';
      }
      if (type === 'E' && !l.exemption_reason) problems.push(`Line ${i + 1} is tax exempt: add the exemption reason for its tax rate under Tax types, buyers and items.`);
      lines.push({ net, tax: r2((net * rate) / 100), rate, type, reason: type === 'E' ? text(l.exemption_reason, 300).replace(/[^A-Za-z0-9 .,()\-]/g, '') : null,
        description: text(l.description || 'Item', 300), quantity, unitPrice, discount, classification: l.classification || defaultClass,
        unit: l.unit_code || defaultUnit, tariff: l.tariff_code || null });
    });
    if (!lines.length) {
      const net = r2(Number(src.subtotal ?? (Number(src.total || 0) - Number(src.tax || 0))));
      const tax = r2(Number(src.tax || 0));
      const type = tax > 0 ? defaultType : '06';
      if (tax > 0 && type === '06') problems.push('This invoice has tax but no LHDN tax type. Set the usual tax type on the Setup tab.');
      lines.push({ net, tax, rate: net > 0 && tax > 0 ? r2((tax / net) * 100) : 0, type, reason: null, description: text(src.description || `Invoice ${src.number}`, 300),
        quantity: 1, unitPrice: net, discount: 0, classification: defaultClass, unit: defaultUnit, tariff: null });
    }
  }

  // ---- buyer
  const b = src.buyer;
  const foreign = !!b?.country_code && b.country_code !== 'MYS';
  let buyerParty: any;
  if (isConsolidated) {
    buyerParty = {
      PartyIdentification: [{ ID: v(GENERAL_TIN.public, { schemeID: 'TIN' }) }, { ID: v('NA', { schemeID: 'BRN' }) }, { ID: v('NA', { schemeID: 'SST' }) }, { ID: v('NA', { schemeID: 'TTX' }) }],
      PostalAddress: address({ line1: 'NA', city: '', postcode: '', state: '17', country: 'MYS' }),
      PartyLegalEntity: [{ RegistrationName: v('Consolidated Buyers') }],
      Contact: [{ Telephone: v('NA'), ElectronicMail: v('NA') }]
    };
  } else {
    const tin = b?.tin || (foreign ? GENERAL_TIN.foreignBuyer : GENERAL_TIN.public);
    const idType = b?.tin ? (b?.id_type || 'BRN') : 'BRN';
    const idValue = b?.tin ? b?.id_value : 'NA';
    if (b?.tin && !b?.id_value) problems.push(`Add ${b?.name || 'the buyer'}’s registration number (BRN, NRIC or passport) under Tax types, buyers and items. LHDN checks it with the TIN.`);
    const line1 = b?.address1 || (b?.address ? String(b.address).split(/\n|,/)[0] : '');
    if (!line1) problems.push(`Add ${b?.name || 'the buyer'}’s address under Tax types, buyers and items.`);
    if (!b?.city) problems.push(`Add ${b?.name || 'the buyer'}’s city under Tax types, buyers and items.`);
    if (!foreign && !b?.state_code) problems.push(`Choose ${b?.name || 'the buyer'}’s state under Tax types, buyers and items.`);
    if (!b?.phone) problems.push(`Add ${b?.name || 'the buyer'}’s phone number under Tax types, buyers and items.`);
    if (!b?.name) problems.push('The invoice has no customer name.');
    buyerParty = {
      PartyIdentification: [{ ID: v(tin, { schemeID: 'TIN' }) }, { ID: v(idValue || 'NA', { schemeID: idType }) }, { ID: v(b?.sst_number || 'NA', { schemeID: 'SST' }) }, { ID: v('NA', { schemeID: 'TTX' }) }],
      PostalAddress: address({ line1: line1 || 'NA', city: b?.city || '', postcode: b?.postcode || '', state: foreign ? '17' : (b?.state_code || '17'), country: b?.country_code || 'MYS' }),
      PartyLegalEntity: [{ RegistrationName: v(text(b?.name, 300)) }],
      Contact: [{ Telephone: v(text(b?.phone || 'NA', 20)), ...(b?.email ? { ElectronicMail: v(text(b.email, 320)) } : {}) }]
    };
  }

  if (currency !== 'MYR' && !(Number(src.exchange_rate) > 0)) problems.push(`This invoice is in ${currency}. LHDN needs the exchange rate to ringgit: set it on the invoice.`);
  if (!src.number) problems.push('The document has no number.');
  if (problems.length) throw new BuildError(Array.from(new Set(problems)));

  // ---- totals
  const money = (n: number) => v(r2(n), { currencyID: currency });
  const netTotal = r2(lines.reduce((n, l) => n + l.net, 0));
  const taxTotal = r2(lines.reduce((n, l) => n + l.tax, 0));
  const byType = new Map<string, { taxable: number; tax: number; reason: string | null }>();
  for (const l of lines) {
    const g = byType.get(l.type) || { taxable: 0, tax: 0, reason: l.reason };
    g.taxable += l.net; g.tax += l.tax;
    byType.set(l.type, g);
  }
  const category = (type: string, reason: string | null) => [{ ID: v(type), ...(type === 'E' && reason ? { TaxExemptionReason: v(reason) } : {}), TaxScheme: SCHEME }];

  const now = opts.now || new Date();
  const iso = now.toISOString();
  const version: '1.0' | '1.1' = opts.signer ? '1.1' : '1.0';
  const inv: any = {
    ID: v(text(src.number, 50)),
    IssueDate: v(iso.slice(0, 10)),
    IssueTime: v(`${iso.slice(11, 19)}Z`),
    InvoiceTypeCode: v(opts.docType, { listVersionID: version }),
    DocumentCurrencyCode: v(currency),
    ...(currency !== 'MYR' ? { TaxCurrencyCode: v('MYR') } : {}),
    ...(isConsolidated && src.period_start ? { InvoicePeriod: [{ StartDate: v(src.period_start), EndDate: v(src.period_end), Description: v('Monthly') }] } : {}),
    ...(src.credit?.original ? { BillingReference: [{ InvoiceDocumentReference: [{ ID: v(src.credit.original.number), UUID: v(src.credit.original.uuid) }] }] } : {}),
    AccountingSupplierParty: [{
      Party: [{
        IndustryClassificationCode: v(s.msic_code, { name: text(s.business_activity, 300) }),
        PartyIdentification: [
          { ID: v(s.tin, { schemeID: 'TIN' }) }, { ID: v(s.id_value, { schemeID: s.id_type || 'BRN' }) },
          { ID: v(s.sst_number || 'NA', { schemeID: 'SST' }) }, { ID: v(s.ttx_number || 'NA', { schemeID: 'TTX' }) }],
        PostalAddress: address({ line1: s.address1!, line2: s.address2, line3: s.address3, city: s.city!, postcode: s.postcode, state: s.state_code!, country: s.country_code || 'MYS' }),
        PartyLegalEntity: [{ RegistrationName: v(text(s.supplier_name, 300)) }],
        Contact: [{ Telephone: v(text(s.phone, 20)), ...(s.email ? { ElectronicMail: v(text(s.email, 320)) } : {}) }]
      }]
    }],
    AccountingCustomerParty: [{ Party: [buyerParty] }],
    ...(currency !== 'MYR' ? { TaxExchangeRate: [{ SourceCurrencyCode: v(currency), TargetCurrencyCode: v('MYR'), CalculationRate: v(Number(src.exchange_rate)) }] } : {}),
    TaxTotal: [{
      TaxAmount: money(taxTotal),
      TaxSubtotal: Array.from(byType.entries()).map(([type, g]) => ({ TaxableAmount: money(g.taxable), TaxAmount: money(g.tax), TaxCategory: [{ ID: v(type), TaxScheme: SCHEME }] }))
    }],
    LegalMonetaryTotal: [{
      LineExtensionAmount: money(netTotal), TaxExclusiveAmount: money(netTotal),
      TaxInclusiveAmount: money(netTotal + taxTotal), PayableAmount: money(netTotal + taxTotal)
    }],
    InvoiceLine: lines.map((l, i) => ({
      ID: v(String(i + 1)),
      InvoicedQuantity: v(l.quantity, { unitCode: l.unit }),
      LineExtensionAmount: money(l.net),
      ...(l.discount > 0 ? { AllowanceCharge: [{ ChargeIndicator: v(false), AllowanceChargeReason: v('Discount'), Amount: money(l.discount) }] } : {}),
      TaxTotal: [{ TaxAmount: money(l.tax), TaxSubtotal: [{ TaxableAmount: money(l.net), TaxAmount: money(l.tax), Percent: v(l.rate), TaxCategory: category(l.type, l.reason) }] }],
      Item: [{
        CommodityClassification: [
          ...(l.tariff ? [{ ItemClassificationCode: v(l.tariff, { listID: 'PTC' }) }] : []),
          { ItemClassificationCode: v(l.classification, { listID: 'CLASS' }) }],
        Description: v(l.description)
      }],
      Price: [{ PriceAmount: money(l.unitPrice) }],
      ItemPriceExtension: [{ Amount: money(l.quantity * l.unitPrice) }]
    }))
  };

  const document: any = {
    _D: 'urn:oasis:names:specification:ubl:schema:xsd:Invoice-2',
    _A: 'urn:oasis:names:specification:ubl:schema:xsd:CommonAggregateComponents-2',
    _B: 'urn:oasis:names:specification:ubl:schema:xsd:CommonBasicComponents-2',
    Invoice: [inv]
  };
  if (opts.signer) signDocument(document, opts.signer, now);
  return { document, version };
}

// "CN=x, O=y, C=MY" from Node's newline list (which runs from C down to CN)
const dn = (nodeDn: string) => nodeDn.split('\n').filter(Boolean).reverse().join(', ');

// The official "Signature creation (JSON)" steps 1-7
export function signDocument(document: any, signer: Signer, now = new Date()) {
  const inv = document.Invoice[0];
  delete inv.UBLExtensions;
  delete inv.Signature;
  const cert = new X509Certificate(signer.certPem);
  const key = createPrivateKey(signer.keyPem);
  // 1-2: minified document without the signature parts, its SHA-256
  const minified = JSON.stringify(document);
  const docDigest = createHash('sha256').update(minified, 'utf8').digest('base64');
  // 3: RSA PKCS#1 v1.5 over the SHA-256 of the same bytes
  const signatureValue = rsaSign('sha256', Buffer.from(minified, 'utf8'), key).toString('base64');
  // 4: certificate digest
  const certDigest = createHash('sha256').update(cert.raw).digest('base64');
  const issuer = dn(cert.issuer);
  const serial = BigInt(`0x${cert.serialNumber}`).toString(10);
  // 5: signed properties
  const signedProperties = [{
    Id: 'id-xades-signed-props',
    SignedSignatureProperties: [{
      SigningTime: v(`${now.toISOString().slice(0, 19)}Z`),
      SigningCertificate: [{ Cert: [{
        CertDigest: [{ DigestMethod: [{ _: '', Algorithm: 'http://www.w3.org/2001/04/xmlenc#sha256' }], DigestValue: v(certDigest) }],
        IssuerSerial: [{ X509IssuerName: v(issuer), X509SerialNumber: v(serial) }]
      }] }]
    }]
  }];
  // 6: digest of {"Target":"signature","SignedProperties":[...]}
  const propsDigest = createHash('sha256').update(JSON.stringify({ Target: 'signature', SignedProperties: signedProperties }), 'utf8').digest('base64');
  // 7: assemble
  inv.UBLExtensions = [{ UBLExtension: [{
    ExtensionURI: v('urn:oasis:names:specification:ubl:dsig:enveloped:xades'),
    ExtensionContent: [{ UBLDocumentSignatures: [{ SignatureInformation: [{
      ID: v('urn:oasis:names:specification:ubl:signature:1'),
      ReferencedSignatureID: v('urn:oasis:names:specification:ubl:signature:Invoice'),
      Signature: [{
        Id: 'signature',
        Object: [{ QualifyingProperties: [{ Target: 'signature', SignedProperties: signedProperties }] }],
        KeyInfo: [{ X509Data: [{
          X509Certificate: v(cert.raw.toString('base64')),
          X509SubjectName: v(dn(cert.subject)),
          X509IssuerSerial: [{ X509IssuerName: v(issuer), X509SerialNumber: v(serial) }]
        }] }],
        SignatureValue: v(signatureValue),
        SignedInfo: [{
          SignatureMethod: [{ _: '', Algorithm: 'http://www.w3.org/2001/04/xmldsig-more#rsa-sha256' }],
          Reference: [
            { Type: 'http://uri.etsi.org/01903/v1.3.2#SignedProperties', URI: '#id-xades-signed-props',
              DigestMethod: [{ _: '', Algorithm: 'http://www.w3.org/2001/04/xmlenc#sha256' }], DigestValue: v(propsDigest) },
            { Type: '', URI: '', DigestMethod: [{ _: '', Algorithm: 'http://www.w3.org/2001/04/xmlenc#sha256' }], DigestValue: v(docDigest) }]
        }]
      }]
    }] }] }]
  }] }];
  inv.Signature = [{ ID: v('urn:oasis:names:specification:ubl:signature:Invoice'), SignatureMethod: v('urn:oasis:names:specification:ubl:dsig:enveloped:xades') }];
  return document;
}

// The submission entry: base64 of the minified JSON and its SHA-256 (lowercase hex)
export function packDocument(document: any, codeNumber: string) {
  const json = JSON.stringify(document);
  const bytes = Buffer.from(json, 'utf8');
  if (bytes.length > 300 * 1024) throw new BuildError(['This e-invoice is bigger than LHDN’s 300 KB limit. Split it into smaller invoices.']);
  return {
    document,
    version: undefined as '1.0' | '1.1' | undefined,
    submit: { format: 'JSON' as const, document: bytes.toString('base64'), documentHash: createHash('sha256').update(bytes).digest('hex'), codeNumber: text(codeNumber, 50) }
  };
}
