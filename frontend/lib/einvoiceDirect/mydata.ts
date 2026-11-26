// Greece AADE myDATA, ERP channel: the company's software sends each invoice to AADE itself and gets back a MARK.
// Built against AADE's InvoicesDoc XSD v2.0.2 (with its incomeClassification and expensesClassification schemas;
// copy checked 22 Nov 2026 from the open-source client github.com/firebed/aade-mydata, folder /xsd), and the
// AADE test URL list https://www.aade.gr/sites/default/files/2022-12/test_urls_0.pdf
// Spec PDF (ERP), v2.0.2: https://www.aade.gr/sites/default/files/2026-09/myDATA%20API%20Documentation%20v2.0.2_official_erp_1.pdf
//
// NOT CONFIRMED against an AADE document (the PDFs could not be read automatically):
//   - the production URL (https://mydatapi.aade.gr/myDATA), so it can be overridden with MYDATA_PROD_BASE
//   - whether B2B invoices may still go through the ERP channel once mandatory B2B e-invoicing applies
//     (Law 5222/2025: large companies from early 2026, everyone else from autumn 2026). Until a company confirms
//     on aade.gr, B2B invoice types (1.x) are blocked here by default and only retail receipts (11.1) are sent.
// Auth: headers aade-user-id and ocp-apim-subscription-key (from the myDATA REST API registration). Server only.

export type MdEnv = 'sandbox' | 'production';
export const MD_BASE: Record<MdEnv, string> = {
  sandbox: 'https://mydataapidev.aade.gr',
  production: process.env.MYDATA_PROD_BASE || 'https://mydatapi.aade.gr/myDATA'
};
export const NS_INV = 'http://www.aade.gr/myDATA/invoice/v1.0';
export const NS_ICLS = 'https://www.aade.gr/myDATA/incomeClassificaton/v1.0';   // AADE's own spelling

export class MdBuildError extends Error {}
const esc = (v: unknown) => String(v ?? '').replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;').replace(/"/g, '&quot;');
const amt = (n: number) => (Math.round(n * 100) / 100).toFixed(2);
const round2 = (n: number) => Math.round(n * 100) / 100;

// VAT rate -> myDATA vatCategory (XSD allows 1..10)
export const VAT_CATEGORY: Record<string, number> = { '24': 1, '13': 2, '6': 3, '17': 4, '9': 5, '4': 6, '3': 9, '0': 7 };
const EU = new Set(['AT', 'BE', 'BG', 'HR', 'CY', 'CZ', 'DK', 'EE', 'FI', 'FR', 'DE', 'HU', 'IE', 'IT', 'LV', 'LT', 'LU', 'MT', 'NL', 'PL', 'PT', 'RO', 'SK', 'SI', 'ES', 'SE']);

export type MdLine = { description: string; net: number; rate: number; exempt: boolean; goods: boolean };
export type MdInvoice = {
  issuerVat: string; branch?: number; series: string; number: string; issueDate: string;   // yyyy-mm-dd
  buyer?: { vat: string; country: string; name?: string; street?: string; city?: string; postalCode?: string } | null;
  lines: MdLine[]; paymentType: number; exemptionCategory?: number;
  credit?: { mark: string } | null;          // a credit note correlated to the invoice AADE gave this MARK
};
export type MdSettings = { b2b_direct?: boolean };

/** Which invoice type: 1.1 Greek business, 1.2 EU business, 1.3 outside the EU, 11.1 retail receipt (no buyer) */
/** 1.1 Greek business, 1.2 EU business, 1.3 outside the EU, 11.1 retail receipt; credit notes: 5.1 (correlated) and 11.4 (retail) */
export const invoiceType = (buyer: MdInvoice['buyer'], credit = false) => credit ? (buyer ? '5.1' : '11.4')
  : !buyer ? '11.1' : buyer.country === 'GR' ? '1.1' : EU.has(buyer.country) ? '1.2' : '1.3';
const E3: Record<string, string> = { '1.1': 'E3_561_001', '1.2': 'E3_561_005', '1.3': 'E3_561_006', '11.1': 'E3_561_003', '11.4': 'E3_561_003' };
const e3For = (type: string, buyer: MdInvoice['buyer']) => type === '5.1' ? E3[invoiceType(buyer)] : E3[type];

export function buildInvoicesDoc(inv: MdInvoice, settings: MdSettings) {
  if (!/^\d{9}$/.test(inv.issuerVat)) throw new MdBuildError('The Greek tax number (ΑΦΜ) is 9 digits.');
  if (!inv.lines.length) throw new MdBuildError('The invoice has no lines.');
  const type = invoiceType(inv.buyer, Boolean(inv.credit));
  if (inv.credit && !/^\d{1,20}$/.test(inv.credit.mark)) throw new MdBuildError('The original invoice has no MARK from AADE, so the credit note cannot refer to it.');
  if (type !== '11.1' && type !== '11.4' && !settings.b2b_direct) {
    throw new MdBuildError('Business invoices (B2B) are set to go through a certified e-invoicing provider. If AADE allows your company to send them directly, turn on "Send B2B invoices directly" in the myDATA settings.');
  }
  if (inv.buyer && inv.buyer.country !== 'GR' && (!inv.buyer.name || !inv.buyer.city || !inv.buyer.postalCode)) {
    throw new MdBuildError('A foreign customer needs a name, city and postal code on the invoice.');
  }
  const e3 = e3For(type, inv.buyer);
  const details: string[] = []; const sums = new Map<string, number>();
  let net = 0; let vat = 0;
  inv.lines.forEach((l, i) => {
    const rateKey = l.exempt ? '0' : String(Number(l.rate));
    const cat = VAT_CATEGORY[rateKey];
    if (!cat) throw new MdBuildError(`A line has ${l.rate}% VAT, which isn't a Greek VAT rate (24, 13, 6; islands 17, 9, 4).`);
    const lineVat = cat === 7 ? 0 : round2(l.net * Number(rateKey) / 100);
    net += l.net; vat += lineVat;
    const category = l.goods ? 'category1_1' : 'category1_3';
    sums.set(category, (sums.get(category) || 0) + l.net);
    details.push('<invoiceDetails>'
      + `<lineNumber>${i + 1}</lineNumber>`
      + `<netValue>${amt(l.net)}</netValue><vatCategory>${cat}</vatCategory><vatAmount>${amt(lineVat)}</vatAmount>`
      + (cat === 7 ? `<vatExemptionCategory>${inv.exemptionCategory || 1}</vatExemptionCategory>` : '')
      + `<incomeClassification><icls:classificationType>${e3}</icls:classificationType><icls:classificationCategory>${category}</icls:classificationCategory><icls:amount>${amt(l.net)}</icls:amount></incomeClassification>`
      + '</invoiceDetails>');
  });
  const gross = round2(net + vat);
  const party = (p: NonNullable<MdInvoice['buyer']>) => `<vatNumber>${esc(p.vat)}</vatNumber><country>${esc(p.country)}</country><branch>0</branch>`
    + (p.country !== 'GR' ? `<name>${esc((p.name || '').slice(0, 200))}</name><address>${p.street ? `<street>${esc(p.street.slice(0, 150))}</street>` : ''}<postalCode>${esc(p.postalCode)}</postalCode><city>${esc(p.city)}</city></address>` : '');
  const xml = '<?xml version="1.0" encoding="UTF-8"?>'
    + `<InvoicesDoc xmlns="${NS_INV}" xmlns:icls="${NS_ICLS}"><invoice>`
    + `<issuer><vatNumber>${inv.issuerVat}</vatNumber><country>GR</country><branch>${inv.branch || 0}</branch></issuer>`
    + (inv.buyer ? `<counterpart>${party(inv.buyer)}</counterpart>` : '')
    + `<invoiceHeader><series>${esc(inv.series.slice(0, 50))}</series><aa>${esc(inv.number.slice(0, 50))}</aa><issueDate>${inv.issueDate.slice(0, 10)}</issueDate><invoiceType>${type}</invoiceType><currency>EUR</currency>${inv.credit ? `<correlatedInvoices>${inv.credit.mark}</correlatedInvoices>` : ''}</invoiceHeader>`
    + `<paymentMethods><paymentMethodDetails><type>${inv.paymentType}</type><amount>${amt(gross)}</amount></paymentMethodDetails></paymentMethods>`
    + details.join('')
    + '<invoiceSummary>'
    + `<totalNetValue>${amt(net)}</totalNetValue><totalVatAmount>${amt(vat)}</totalVatAmount><totalWithheldAmount>0.00</totalWithheldAmount><totalFeesAmount>0.00</totalFeesAmount>`
    + `<totalStampDutyAmount>0.00</totalStampDutyAmount><totalOtherTaxesAmount>0.00</totalOtherTaxesAmount><totalDeductionsAmount>0.00</totalDeductionsAmount><totalGrossValue>${amt(gross)}</totalGrossValue>`
    + Array.from(sums.entries()).map(([c, v]) => `<incomeClassification><icls:classificationType>${e3}</icls:classificationType><icls:classificationCategory>${c}</icls:classificationCategory><icls:amount>${amt(v)}</icls:amount></incomeClassification>`).join('')
    + '</invoiceSummary></invoice></InvoicesDoc>';
  return { xml, type, net: round2(net), vat: round2(vat), gross };
}

// ---------------------------------------------------------------- response
const tag = (xml: string, name: string) => { const m = xml.match(new RegExp(`<(?:[A-Za-z0-9_]+:)?${name}(?:\\s[^>]*)?>([\\s\\S]*?)</(?:[A-Za-z0-9_]+:)?${name}>`)); return m ? m[1].trim() : null; };
export type MdResult = { status: string | null; uid: string | null; mark: string | null; cancellationMark: string | null; qr: string | null; auth: string | null; errors: { code: string; message: string }[] };
export function parseResponse(xml: string): MdResult {
  const errors = Array.from(xml.matchAll(/<(?:[A-Za-z0-9_]+:)?error(?:\s[^>]*)?>([\s\S]*?)<\/(?:[A-Za-z0-9_]+:)?error>/g))
    .map((m) => ({ code: tag(m[1], 'code') || '', message: tag(m[1], 'message') || '' }));
  return { status: tag(xml, 'statusCode'), uid: tag(xml, 'invoiceUid'), mark: tag(xml, 'invoiceMark'), cancellationMark: tag(xml, 'cancellationMark'),
    qr: tag(xml, 'qrUrl'), auth: tag(xml, 'authenticationCode'), errors };
}

const headers = (userId: string, key: string) => ({ 'aade-user-id': userId, 'ocp-apim-subscription-key': key, 'Content-Type': 'application/xml' });

async function call(url: string, init: RequestInit) {
  const controller = new AbortController();
  const timer = setTimeout(() => controller.abort(), 30000);
  try { const r = await fetch(url, { ...init, signal: controller.signal }); return { status: r.status, text: await r.text() }; }
  finally { clearTimeout(timer); }
}
export const sendInvoices = (env: MdEnv, userId: string, key: string, xml: string) =>
  call(`${MD_BASE[env]}/SendInvoices`, { method: 'POST', headers: headers(userId, key), body: xml });
export const cancelInvoice = (env: MdEnv, userId: string, key: string, mark: string) =>
  call(`${MD_BASE[env]}/CancelInvoice?mark=${encodeURIComponent(mark)}`, { method: 'POST', headers: headers(userId, key) });
/** A read call used as a connection test: credentials are right when AADE answers 200 */
export const testConnection = (env: MdEnv, userId: string, key: string) =>
  call(`${MD_BASE[env]}/RequestTransmittedDocs?mark=0`, { method: 'GET', headers: headers(userId, key) });
