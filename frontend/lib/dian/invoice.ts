// Colombia DIAN "Factura Electrónica de Venta" (validación previa), UBL 2.1 with DIAN extensions, signed XAdES-EPES.
// Source: DIAN "Anexo Técnico Factura Electrónica de Venta" v1.9 (Resolución 000165 de 2023):
//   §6.x  element tables FAB (DianExtensions), FAD (header), FAJ (issuer), FAK (buyer), FAN (payment), FAS (taxes),
//         FAU (totals), FAV/FAX/FAZ (lines); §10 signature (XAdES-EPES, inclusive C14N, rsa-sha256, policy v2);
//   §11.2 CUFE, §11.7 QR, §11.8 SoftwareSecurityCode, §6.5.7 file names.
// The code lists (organisation type, tax responsibilities, payment means, units, item standard) live in DIAN's separate
// "Caja de herramientas", not in the Anexo; their values here follow the open-source reference implementation
// github.com/Stenfrank/ubl21dian and are company settings where they vary. DIAN's habilitación test set confirms them.
// The XML is written in canonical form (C14N) from the start, so the bytes hashed are the bytes sent. Server only.

import { createHash, createSign, randomUUID, X509Certificate } from 'crypto';
import { el, serialize, type El } from '@/lib/zatca/xml';
import { cufe, dianAmount, softwareSecurityCode, type CufeInput } from './cufe';

export const NS = {
  inv: 'urn:oasis:names:specification:ubl:schema:xsd:Invoice-2',
  cac: 'urn:oasis:names:specification:ubl:schema:xsd:CommonAggregateComponents-2',
  cbc: 'urn:oasis:names:specification:ubl:schema:xsd:CommonBasicComponents-2',
  ext: 'urn:oasis:names:specification:ubl:schema:xsd:CommonExtensionComponents-2',
  sts: 'dian:gov:co:facturaelectronica:Structures-2-1',
  ds: 'http://www.w3.org/2000/09/xmldsig#',
  xades: 'http://uri.etsi.org/01903/v1.3.2#',
  xades141: 'http://uri.etsi.org/01903/v1.4.1#'
};
export const CREDIT_NS = 'urn:oasis:names:specification:ubl:schema:xsd:CreditNote-2';
const rootNs = (credit: boolean): Record<string, string> => ({
  xmlns: credit ? CREDIT_NS : NS.inv, 'xmlns:cac': NS.cac, 'xmlns:cbc': NS.cbc, 'xmlns:ds': NS.ds, 'xmlns:ext': NS.ext,
  'xmlns:sts': NS.sts, 'xmlns:xades': NS.xades, 'xmlns:xades141': NS.xades141
});
const DIAN_AGENCY = { schemeAgencyID: '195', schemeAgencyName: 'CO, DIAN (Dirección de Impuestos y Aduanas Nacionales)' };
export const DIAN_NIT = '800197268';           // AuthorizationProviderID (FAB31), DV 4 (FAB34)
export const POLICY = {
  url: 'https://facturaelectronica.dian.gov.co/politicadefirma/v2/politicadefirmav2.pdf',
  description: 'Política de firma para facturas electrónicas de la República de Colombia.',
  sha256: 'dMoMvtcG5aIzgYo0tIsSQeVJBDnUnfSOfBpxXrmor0Y='
};
export const QR_BASE = { '1': 'https://catalogo-vpfe.dian.gov.co/document/searchqr?documentkey=', '2': 'https://catalogo-vpfe-hab.dian.gov.co/document/searchqr?documentkey=' } as const;

export class DianBuildError extends Error {}

// ---------------------------------------------------------------- inputs
export type DianIssuer = {
  nit: string; dv: string; legalName: string; tradeName?: string; accountType: '1' | '2';    // 1 legal entity, 2 person
  taxLevel: string;                         // TaxLevelCode, e.g. O-13, O-15, O-23, O-47, R-99-PN (several joined by ;)
  municipalityCode: string; city: string; department: string; departmentCode: string; addressLine: string; email?: string;
};
export type DianNumbering = { prefix: string; resolution: string; from: string; to: string; validFrom: string; validTo: string; technicalKey: string };
export type DianSoftware = { softwareId: string; pin: string; providerNit: string; providerDv: string };
export type DianBuyer = {
  idType: '31' | '13' | '22' | '41' | '42' | '50'; id: string; dv?: string; name: string; accountType: '1' | '2';
  taxLevel?: string; email?: string; municipalityCode?: string; city?: string; department?: string; departmentCode?: string; addressLine?: string; country?: string;
} | null;                                   // null = consumidor final (222222222222)
export type DianLine = { description: string; quantity: number; unitPrice: number; net: number; vatRate: number; code?: string };
export type DianInvoice = {
  number: string;                           // the number without prefix; the document ID is prefix + number
  issueDate: string; issueTime: string;     // yyyy-mm-dd, hh:mm:ss-05:00
  paymentForm: '1' | '2'; paymentMeans: string; dueDate?: string; lines: DianLine[];
};
export type DianSigner = { certPem: string; keyPem: string };
/** A credit note (Nota Crédito, CustomizationID 20) referring to an invoice DIAN accepted. The reason codes (13.2.7.4) are in
 *  DIAN's toolbox, not the Anexo: 1 partial return, 2 cancellation, 3 discount, 4 price adjustment, 5 other (UNVERIFIED). */
export type DianCredit = { reference: { id: string; cufe: string; issueDate: string }; responseCode: '1' | '2' | '3' | '4' | '5'; description: string };
export const CREDIT_REASONS: Record<DianCredit['responseCode'], string> = {
  '1': 'Devolución parcial de los bienes y/o no aceptación parcial del servicio', '2': 'Anulación de factura electrónica',
  '3': 'Rebaja o descuento parcial o total', '4': 'Ajuste de precio', '5': 'Otros'
};

// ---------------------------------------------------------------- helpers
const t = (name: string, value: string | number, attrs: Record<string, string> | null = null) => el(name, attrs, String(value));
const money = (name: string, n: number) => t(name, dianAmount(n), { currencyID: 'COP' });
const r2 = (n: number) => Math.round(n * 100) / 100;

function address(tag: 'cac:Address' | 'cac:RegistrationAddress', a: { municipalityCode: string; city: string; department: string; departmentCode: string; addressLine: string; country?: string }) {
  return el(tag, null,
    t('cbc:ID', a.municipalityCode), t('cbc:CityName', a.city), t('cbc:CountrySubentity', a.department), t('cbc:CountrySubentityCode', a.departmentCode),
    el('cac:AddressLine', null, t('cbc:Line', a.addressLine)),
    el('cac:Country', null, t('cbc:IdentificationCode', a.country || 'CO'), t('cbc:Name', a.country && a.country !== 'CO' ? a.country : 'Colombia', { languageID: 'es' })));
}
const companyId = (id: string, idType: string, dv?: string) =>
  t('cbc:CompanyID', id, { ...DIAN_AGENCY, ...(idType === '31' && dv ? { schemeID: dv } : {}), schemeName: idType });

/** Totals by VAT rate, in COP. */
export function totals(lines: DianLine[]) {
  const byRate = new Map<number, { base: number; vat: number }>();
  let net = 0;
  for (const l of lines) {
    net += l.net;
    const g = byRate.get(l.vatRate) || { base: 0, vat: 0 };
    g.base += l.net; g.vat += l.net * l.vatRate / 100;
    byRate.set(l.vatRate, g);
  }
  const groups = Array.from(byRate.entries()).map(([rate, g]) => ({ rate, base: r2(g.base), vat: r2(g.vat) }));
  const vat = r2(groups.reduce((s, g) => s + g.vat, 0));
  return { net: r2(net), vat, gross: r2(net + vat), groups };
}

// ---------------------------------------------------------------- the invoice
export function buildInvoice(inv: DianInvoice, issuer: DianIssuer, buyer: DianBuyer, num: DianNumbering, sw: DianSoftware, environment: '1' | '2', signer: DianSigner, now = new Date(), credit: DianCredit | null = null) {
  const isCredit = Boolean(credit);
  const ROOT_NS = rootNs(isCredit);
  if (!/^\d{5,15}$/.test(issuer.nit)) throw new DianBuildError('The company NIT must be digits only, without the check digit.');
  if (!inv.lines.length) throw new DianBuildError('The invoice has no lines.');
  const n = Number(inv.number);
  if (!isCredit && (!Number.isFinite(n) || n < Number(num.from) || n > Number(num.to))) throw new DianBuildError(`Invoice number ${inv.number} is outside the authorised range ${num.from}–${num.to}.`);
  const id = isCredit ? inv.number : `${num.prefix}${inv.number}`;
  const tot = totals(inv.lines);
  const buyerId = buyer ? buyer.id : '222222222222';

  const cufeIn: CufeInput = { number: id, date: inv.issueDate, time: inv.issueTime, lineTotal: dianAmount(tot.net), iva: dianAmount(tot.vat), inc: '0.00', ica: '0.00',
    payable: dianAmount(tot.gross), issuerNit: issuer.nit, buyerId, key: isCredit ? sw.pin : num.technicalKey, environment };   // CUDE uses the software PIN
  const key = cufe(cufeIn);
  const qrUrl = `${QR_BASE[environment]}${key}`;
  const qrText = `NumFac: ${id}\nFecFac: ${inv.issueDate}\nHorFac: ${inv.issueTime}\nNitFac: ${issuer.nit}\nDocAdq: ${buyerId}\nValFac: ${dianAmount(tot.net)}\nValIva: ${dianAmount(tot.vat)}\nValOtroIm: 0.00\nValTolFac: ${dianAmount(tot.gross)}\n${isCredit ? 'CUDE' : 'CUFE'}: ${key}\nQRCode: ${qrUrl}`;

  const dianExt = el('sts:DianExtensions', null,
    isCredit ? null : el('sts:InvoiceControl', null,
      t('sts:InvoiceAuthorization', num.resolution),
      el('sts:AuthorizationPeriod', null, t('cbc:StartDate', num.validFrom), t('cbc:EndDate', num.validTo)),
      el('sts:AuthorizedInvoices', null, t('sts:Prefix', num.prefix), t('sts:From', num.from), t('sts:To', num.to))),
    el('sts:InvoiceSource', null, t('cbc:IdentificationCode', 'CO', { listAgencyID: '6', listAgencyName: 'United Nations Economic Commission for Europe', listSchemeURI: 'urn:oasis:names:specification:ubl:codelist:gc:CountryIdentificationCode-2.1' })),
    el('sts:SoftwareProvider', null,
      t('sts:ProviderID', sw.providerNit, { ...DIAN_AGENCY, schemeID: sw.providerDv, schemeName: '31' }),
      t('sts:SoftwareID', sw.softwareId, DIAN_AGENCY)),
    t('sts:SoftwareSecurityCode', softwareSecurityCode(sw.softwareId, sw.pin, id), DIAN_AGENCY),
    el('sts:AuthorizationProvider', null, t('sts:AuthorizationProviderID', DIAN_NIT, { ...DIAN_AGENCY, schemeID: '4', schemeName: '31' })),
    t('sts:QRCode', qrText));

  const supplier = el('cac:AccountingSupplierParty', null, t('cbc:AdditionalAccountID', issuer.accountType),
    el('cac:Party', null,
      el('cac:PartyName', null, t('cbc:Name', issuer.tradeName || issuer.legalName)),
      el('cac:PhysicalLocation', null, address('cac:Address', issuer)),
      el('cac:PartyTaxScheme', null, t('cbc:RegistrationName', issuer.legalName), companyId(issuer.nit, '31', issuer.dv),
        t('cbc:TaxLevelCode', issuer.taxLevel, { listName: '48' }), address('cac:RegistrationAddress', issuer),
        el('cac:TaxScheme', null, t('cbc:ID', '01'), t('cbc:Name', 'IVA'))),
      el('cac:PartyLegalEntity', null, t('cbc:RegistrationName', issuer.legalName), companyId(issuer.nit, '31', issuer.dv),
        el('cac:CorporateRegistrationScheme', null, t('cbc:ID', num.prefix))),
      issuer.email ? el('cac:Contact', null, t('cbc:ElectronicMail', issuer.email)) : null));

  const b = buyer || { idType: '13' as const, id: '222222222222', name: 'Consumidor final', accountType: '2' as const, taxLevel: 'R-99-PN' };
  const buyerVat = buyer?.idType === '31';
  const customer = el('cac:AccountingCustomerParty', null, t('cbc:AdditionalAccountID', b.accountType),
    el('cac:Party', null,
      el('cac:PartyIdentification', null, t('cbc:ID', b.id, { ...(b.idType === '31' && buyer?.dv ? { schemeID: buyer.dv } : {}), schemeName: b.idType })),
      el('cac:PartyName', null, t('cbc:Name', b.name)),
      buyer?.municipalityCode ? el('cac:PhysicalLocation', null, address('cac:Address', { municipalityCode: buyer.municipalityCode, city: buyer.city || '', department: buyer.department || '', departmentCode: buyer.departmentCode || '', addressLine: buyer.addressLine || '', country: buyer.country })) : null,
      el('cac:PartyTaxScheme', null, t('cbc:RegistrationName', b.name), companyId(b.id, b.idType, buyer?.dv),
        t('cbc:TaxLevelCode', b.taxLevel || 'R-99-PN', { listName: '48' }),
        el('cac:TaxScheme', null, t('cbc:ID', buyerVat ? '01' : 'ZZ'), t('cbc:Name', buyerVat ? 'IVA' : 'No aplica'))),
      el('cac:PartyLegalEntity', null, t('cbc:RegistrationName', b.name), companyId(b.id, b.idType, buyer?.dv)),
      buyer?.email ? el('cac:Contact', null, t('cbc:ElectronicMail', buyer.email)) : null));

  const taxTotal = (base: number, vat: number, rate: number, subtotals?: El[]) => el('cac:TaxTotal', null, money('cbc:TaxAmount', vat),
    ...(subtotals || [el('cac:TaxSubtotal', null, money('cbc:TaxableAmount', base), money('cbc:TaxAmount', vat),
      el('cac:TaxCategory', null, t('cbc:Percent', rate.toFixed(2)), el('cac:TaxScheme', null, t('cbc:ID', '01'), t('cbc:Name', 'IVA'))))]));

  const lines = inv.lines.map((l, i) => el(isCredit ? 'cac:CreditNoteLine' : 'cac:InvoiceLine', null,
    t('cbc:ID', i + 1),
    t(isCredit ? 'cbc:CreditedQuantity' : 'cbc:InvoicedQuantity', String(l.quantity), { unitCode: '94' }),
    money('cbc:LineExtensionAmount', l.net),
    taxTotal(l.net, r2(l.net * l.vatRate / 100), l.vatRate),
    el('cac:Item', null, t('cbc:Description', l.description.slice(0, 300) || 'Item'),
      el('cac:StandardItemIdentification', null, t('cbc:ID', l.code || String(i + 1), { schemeID: '999' }))),
    el('cac:Price', null, money('cbc:PriceAmount', l.unitPrice), t('cbc:BaseQuantity', String(l.quantity), { unitCode: '94' }))));

  const sigId = `xmldsig-${randomUUID()}`;
  const extensions = (signature: El | null) => el('ext:UBLExtensions', null,
    el('ext:UBLExtension', null, el('ext:ExtensionContent', null, dianExt)),
    el('ext:UBLExtension', null, el('ext:ExtensionContent', null, signature)));

  const body = (signature: El | null) => el(isCredit ? 'CreditNote' : 'Invoice', ROOT_NS,
    extensions(signature),
    t('cbc:UBLVersionID', 'UBL 2.1'), t('cbc:CustomizationID', isCredit ? '20' : '10'),
    t('cbc:ProfileID', isCredit ? 'DIAN 2.1: Nota Crédito de Factura Electrónica de Venta' : 'DIAN 2.1: Factura Electrónica de Venta'),
    t('cbc:ProfileExecutionID', environment), t('cbc:ID', id), t('cbc:UUID', key, { schemeID: environment, schemeName: isCredit ? 'CUDE-SHA384' : 'CUFE-SHA384' }),
    t('cbc:IssueDate', inv.issueDate), t('cbc:IssueTime', inv.issueTime), isCredit ? t('cbc:CreditNoteTypeCode', '91') : t('cbc:InvoiceTypeCode', '01'),
    t('cbc:DocumentCurrencyCode', 'COP'), t('cbc:LineCountNumeric', inv.lines.length),
    credit ? el('cac:DiscrepancyResponse', null, t('cbc:ResponseCode', credit.responseCode), t('cbc:Description', credit.description || CREDIT_REASONS[credit.responseCode])) : null,
    credit ? el('cac:BillingReference', null, el('cac:InvoiceDocumentReference', null, t('cbc:ID', credit.reference.id),
      t('cbc:UUID', credit.reference.cufe, { schemeName: 'CUFE-SHA384' }), t('cbc:IssueDate', credit.reference.issueDate))) : null,
    supplier, customer,
    el('cac:PaymentMeans', null, t('cbc:ID', inv.paymentForm), t('cbc:PaymentMeansCode', inv.paymentMeans), inv.paymentForm === '2' && inv.dueDate ? t('cbc:PaymentDueDate', inv.dueDate) : null),
    ...(tot.groups.length ? [taxTotal(0, tot.vat, 0, tot.groups.map((g) => el('cac:TaxSubtotal', null, money('cbc:TaxableAmount', g.base), money('cbc:TaxAmount', g.vat),
      el('cac:TaxCategory', null, t('cbc:Percent', g.rate.toFixed(2)), el('cac:TaxScheme', null, t('cbc:ID', '01'), t('cbc:Name', 'IVA'))))))] : []),
    el('cac:LegalMonetaryTotal', null, money('cbc:LineExtensionAmount', tot.net), money('cbc:TaxExclusiveAmount', tot.net),
      money('cbc:TaxInclusiveAmount', tot.gross), money('cbc:PayableAmount', tot.gross)),
    ...lines);

  const signature = sign(body, sigId, signer, now, ROOT_NS);
  const xml = '<?xml version="1.0" encoding="UTF-8" standalone="no"?>' + serialize(body(signature));
  return { xml, cufe: key, qrUrl, id, totals: tot };
}

// ---------------------------------------------------------------- XAdES-EPES (inclusive C14N, rsa-sha256)
// Inclusive C14N of a subtree renders every namespace in scope on its top element; here that is the Invoice root's
// declarations, so each signed part is serialised with them added.
const sha256b64 = (s: string | Buffer) => createHash('sha256').update(s).digest('base64');

const alg = (name: string, uri: string) => el(name, { Algorithm: uri });

function sign(body: (signature: El | null) => El, sigId: string, signer: DianSigner, now: Date, ROOT_NS: Record<string, string>): El {
  const withRootNs = (e: El): El => ({ ...e, attrs: { ...ROOT_NS, ...(e.attrs || {}) } });
  const cert = new X509Certificate(signer.certPem);
  const certB64 = cert.raw.toString('base64');
  const issuerName = cert.issuer.split('\n').reverse().join(', ');
  const serial = BigInt(`0x${cert.serialNumber}`).toString();
  const signingTime = new Date(now.getTime() - 5 * 3600 * 1000).toISOString().replace(/\.\d{3}Z$/, '-05:00');

  const keyInfo = el('ds:KeyInfo', { Id: `${sigId}-keyinfo` }, el('ds:X509Data', null, t('ds:X509Certificate', certB64)));
  const signedProps = el('xades:SignedProperties', { Id: `${sigId}-signedprops` },
    el('xades:SignedSignatureProperties', null,
      t('xades:SigningTime', signingTime),
      el('xades:SigningCertificate', null, el('xades:Cert', null,
        el('xades:CertDigest', null, alg('ds:DigestMethod', 'http://www.w3.org/2001/04/xmlenc#sha256'), t('ds:DigestValue', sha256b64(cert.raw))),
        el('xades:IssuerSerial', null, t('ds:X509IssuerName', issuerName), t('ds:X509SerialNumber', serial)))),
      el('xades:SignaturePolicyIdentifier', null, el('xades:SignaturePolicyId', null,
        el('xades:SigPolicyId', null, t('xades:Identifier', POLICY.url), t('xades:Description', POLICY.description)),
        el('xades:SigPolicyHash', null, alg('ds:DigestMethod', 'http://www.w3.org/2001/04/xmlenc#sha256'), t('ds:DigestValue', POLICY.sha256)))),
      el('xades:SignerRole', null, el('xades:ClaimedRoles', null, t('xades:ClaimedRole', 'supplier')))));

  // Reference 1: the whole document without the Signature (enveloped-signature transform), inclusive C14N
  const docDigest = sha256b64(serialize(body(null)));
  const ref = (attrs: Record<string, string>, transforms: El | null, digest: string) => el('ds:Reference', attrs, transforms,
    alg('ds:DigestMethod', 'http://www.w3.org/2001/04/xmlenc#sha256'), t('ds:DigestValue', digest));
  const signedInfo = el('ds:SignedInfo', null,
    alg('ds:CanonicalizationMethod', 'http://www.w3.org/TR/2001/REC-xml-c14n-20010315'),
    alg('ds:SignatureMethod', 'http://www.w3.org/2001/04/xmldsig-more#rsa-sha256'),
    ref({ Id: `${sigId}-ref0`, URI: '' }, el('ds:Transforms', null, alg('ds:Transform', 'http://www.w3.org/2000/09/xmldsig#enveloped-signature')), docDigest),
    ref({ URI: `#${sigId}-keyinfo` }, null, sha256b64(serialize(withRootNs(keyInfo)))),
    ref({ Type: 'http://uri.etsi.org/01903#SignedProperties', URI: `#${sigId}-signedprops` }, null, sha256b64(serialize(withRootNs(signedProps)))));
  const value = createSign('RSA-SHA256').update(serialize(withRootNs(signedInfo))).sign(signer.keyPem, 'base64');

  return el('ds:Signature', { Id: sigId }, signedInfo, t('ds:SignatureValue', value, { Id: `${sigId}-sigvalue` }), keyInfo,
    el('ds:Object', null, el('xades:QualifyingProperties', { Target: `#${sigId}` }, signedProps)));
}

/** fv (invoice) or nc (credit note) + NIT (10 digits) + 000 (own software) + yy + 8 hex digits; z for the zip */
export const fileName = (kind: 'fv' | 'nc' | 'z', nit: string, year: number, counter: number) =>
  `${kind}${nit.padStart(10, '0')}000${String(year % 100).padStart(2, '0')}${counter.toString(16).padStart(8, '0')}.${kind === 'z' ? 'zip' : 'xml'}`;
