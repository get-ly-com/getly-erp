import type { Environment } from './certs';

// The ZATCA Fatoora gateway. Source: ZATCA developer portal API documentation (Fatoora APIs, version V2),
// https://sandbox.zatca.gov.sa/IntegrationSandbox and the onboarding guide:
//   POST /compliance                  CSR + OTP header          -> compliance CSID (binarySecurityToken, secret, requestID)
//   POST /compliance/invoices         sample documents, Basic   -> validation results for the compliance checks
//   POST /production/csids            compliance_request_id     -> production CSID
//   POST /invoices/clearance/single   standard (B2B) invoices, header Clearance-Status: 1 -> cleared, stamped XML
//   POST /invoices/reporting/single   simplified (B2C) invoices, within 24 hours         -> reporting status
// Authentication is HTTP Basic with the CSID token as user name and the secret as password
// (Security Features Implementation Standards, section 5).
// Server only.

export const BASE: Record<Environment, string> = {
  developer: 'https://gw-fatoora.zatca.gov.sa/e-invoicing/developer-portal',
  simulation: 'https://gw-fatoora.zatca.gov.sa/e-invoicing/simulation',
  production: 'https://gw-fatoora.zatca.gov.sa/e-invoicing/core'
};

export type ZatcaResult = {
  ok: boolean;
  status: number;            // HTTP status, 0 when ZATCA could not be reached
  body: any;
  network?: string;          // why the call didn't get through
};

const basic = (token: string, secret: string) => `Basic ${Buffer.from(`${token}:${secret}`).toString('base64')}`;

async function call(env: Environment, path: string, init: { method?: string; headers: Record<string, string>; body: unknown }): Promise<ZatcaResult> {
  try {
    const res = await fetch(`${BASE[env]}${path}`, {
      method: init.method || 'POST',
      headers: { Accept: 'application/json', 'Content-Type': 'application/json', 'Accept-Version': 'V2', 'Accept-Language': 'en', ...init.headers },
      body: JSON.stringify(init.body),
      signal: AbortSignal.timeout(25000)
    });
    const raw = await res.text();
    let body: any = raw;
    try { body = raw ? JSON.parse(raw) : null; } catch { /* plain text answer */ }
    // 200 accepted, 202 accepted with warnings, 400 rejected, 401 bad credentials, 409 already submitted
    return { ok: res.status === 200 || res.status === 202, status: res.status, body };
  } catch (err: any) {
    return { ok: false, status: 0, body: null, network: err?.name === 'TimeoutError' ? 'ZATCA did not answer within 25 seconds' : (err?.message || 'ZATCA could not be reached') };
  }
}

export const complianceCsid = (env: Environment, csrPem: string, otp: string) =>
  call(env, '/compliance', { headers: { OTP: otp }, body: { csr: Buffer.from(csrPem).toString('base64') } });

export const complianceCheck = (env: Environment, token: string, secret: string, doc: { hash: string; uuid: string; xml: string }) =>
  call(env, '/compliance/invoices', {
    headers: { Authorization: basic(token, secret) },
    body: { invoiceHash: doc.hash, uuid: doc.uuid, invoice: Buffer.from(doc.xml, 'utf8').toString('base64') }
  });

export const productionCsid = (env: Environment, token: string, secret: string, requestId: string) =>
  call(env, '/production/csids', { headers: { Authorization: basic(token, secret) }, body: { compliance_request_id: requestId } });

export const submit = (env: Environment, token: string, secret: string, flow: 'clearance' | 'reporting', doc: { hash: string; uuid: string; xml: string }) =>
  call(env, flow === 'clearance' ? '/invoices/clearance/single' : '/invoices/reporting/single', {
    headers: { Authorization: basic(token, secret), 'Clearance-Status': flow === 'clearance' ? '1' : '0' },
    body: { invoiceHash: doc.hash, uuid: doc.uuid, invoice: Buffer.from(doc.xml, 'utf8').toString('base64') }
  });

// ---------- Reading ZATCA's answer ----------

export type Message = { code: string; category: string; message: string; plain: string };

const PLAIN: [RegExp, string][] = [
  [/BR-KSA-84/i, 'Saudi VAT is 15%. A standard-rated line must use a 15% tax rate.'],
  [/BR-KSA-F-07|Other Buyer ID/i, 'The customer’s ID doesn’t look right for the kind of ID chosen (a TIN or CR number has 10 digits). For a foreign customer choose “Other ID”.'],
  [/BR-KSA-F-06|seller.*(ID|identification)/i, 'Your company registration (CR) number doesn’t look right. It has 10 digits.'],
  [/hash/i, 'The invoice fingerprint (hash) did not match. This is usually a change to the XML after signing, or a gap in the invoice chain.'],
  [/signature|signed ?properties/i, 'The digital signature could not be checked. Onboarding may need to be repeated with a fresh key.'],
  [/qr/i, 'The QR code did not match the invoice details.'],
  [/certificate|csid|unauthori[sz]ed|401/i, 'ZATCA did not accept the certificate. Onboarding needs to be completed again for this environment.'],
  [/vat registration|BR-KSA-39|BR-KSA-40|vat number/i, 'A VAT number is not in the right format: 15 digits that start and end with 3.'],
  [/buyer|BR-KSA-42|BR-KSA-44|BR-KSA-46|BR-KSA-81/i, 'Something is missing from the customer details. Standard (B2B) invoices need the buyer’s name, address and VAT number or another ID.'],
  [/address|street|building|postal|city/i, 'An address is incomplete. Saudi addresses need a street, a 4-digit building number, a district, a city and a 5-digit postal code.'],
  [/BillingReference|BR-KSA-56|original invoice/i, 'A credit or debit note must name the invoice it corrects.'],
  [/InstructionNote|BR-KSA-17|reason/i, 'Credit and debit notes need a reason.'],
  [/issue ?date|issue ?time|future/i, 'The issue date or time is not accepted. It can’t be in the future.'],
  [/exemption|BR-KSA-69|BR-KSA-83|BR-E-|BR-Z-|BR-O-/i, 'A zero-rated, exempt or out-of-scope line needs an exemption reason. Set it on the tax rate.'],
  [/total|amount|rounding|BR-CO-/i, 'The totals don’t add up the way ZATCA calculates them. Check the line amounts and tax.'],
  [/counter|ICV|BR-KSA-33|BR-KSA-34/i, 'The invoice counter is not in sequence.'],
  [/already|duplicate|409/i, 'ZATCA already has this invoice.']
];

export const explain = (code: string, message: string) =>
  (PLAIN.find(([re]) => re.test(`${code} ${message}`))?.[1]) || 'ZATCA reported a problem with this invoice. The technical message is below.';

export function readResult(r: ZatcaResult): { status: string | null; warnings: Message[]; errors: Message[]; clearedXml: string | null } {
  const v = r.body?.validationResults || {};
  const pick = (list: any[] | undefined) => (Array.isArray(list) ? list : []).map((m: any) => ({
    code: String(m.code || ''), category: String(m.category || ''), message: String(m.message || ''),
    plain: explain(String(m.code || ''), String(m.message || ''))
  }));
  const errors = pick(v.errorMessages);
  if (!r.ok && !errors.length) {
    const text = r.network || (typeof r.body === 'string' ? r.body : r.body?.message || r.body?.errors?.[0] || `HTTP ${r.status}`);
    errors.push({ code: r.status ? `HTTP_${r.status}` : 'NETWORK', category: 'gateway', message: String(text), plain: r.status ? explain(`HTTP_${r.status}`, String(text)) : 'ZATCA could not be reached. It will be tried again.' });
  }
  const cleared = r.body?.clearedInvoice ? Buffer.from(r.body.clearedInvoice, 'base64').toString('utf8') : null;
  return { status: r.body?.clearanceStatus || r.body?.reportingStatus || v.status || null, warnings: pick(v.warningMessages), errors, clearedXml: cleared };
}

// 5xx, 429 and network failures are worth retrying; 4xx means the document itself needs fixing
export const retryable = (r: ZatcaResult) => r.status === 0 || r.status === 429 || r.status >= 500;
