// Uyumsoft, a GİB-authorised special integrator (özel entegratör), over its SOAP "Integration" service.
// Self-described by its WSDL (https://efatura-test.uyumsoft.com.tr/Services/Integration?wsdl):
// SOAP 1.1, namespace http://tempuri.org/, SOAPAction http://tempuri.org/IIntegration/<Op>, WS-Security
// UsernameToken over HTTPS. Uyumsoft signs each invoice with the company's financial seal and sends it to GİB
// (e-Fatura) or reports it (e-Arşiv). Scenario "eInvoice" / "eArchive" is chosen by us from the registered-user
// lookup (IsEInvoiceUser); "Automated" would let Uyumsoft choose.
// Test: a shared public test company (user Uyumsoft, password Uyumsoft, VKN 9000068418), sandbox only.
// Server only.

import type { TrAdapter, TrSendInput, TrSendResult, TrStatus } from './adapter';

export const UYUMSOFT_URL = {
  sandbox: 'https://efatura-test.uyumsoft.com.tr/Services/Integration',
  production: 'https://efatura.uyumsoft.com.tr/Services/Integration'
} as const;

export const UYUMSOFT_TEST_LOGIN = { username: 'Uyumsoft', password: 'Uyumsoft', vkn: '9000068418' };

const esc = (s: string) => String(s).replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;').replace(/"/g, '&quot;');

export function envelope(username: string, password: string, body: string, now = new Date()) {
  const created = now.toISOString().replace(/\.\d{3}Z$/, 'Z');
  const expires = new Date(now.getTime() + 5 * 60000).toISOString().replace(/\.\d{3}Z$/, 'Z');
  return '<?xml version="1.0" encoding="UTF-8"?>'
    + '<s:Envelope xmlns:s="http://schemas.xmlsoap.org/soap/envelope/" xmlns:u="http://docs.oasis-open.org/wss/2004/01/oasis-200401-wss-wssecurity-utility-1.0.xsd">'
    + '<s:Header><o:Security s:mustUnderstand="1" xmlns:o="http://docs.oasis-open.org/wss/2004/01/oasis-200401-wss-wssecurity-secext-1.0.xsd">'
    + `<u:Timestamp u:Id="_0"><u:Created>${created}</u:Created><u:Expires>${expires}</u:Expires></u:Timestamp>`
    + `<o:UsernameToken u:Id="uuid-1"><o:Username>${esc(username)}</o:Username>`
    + `<o:Password Type="http://docs.oasis-open.org/wss/2004/01/oasis-200401-wss-username-token-profile-1.0#PasswordText">${esc(password)}</o:Password></o:UsernameToken>`
    + '</o:Security></s:Header>'
    + `<s:Body>${body}</s:Body></s:Envelope>`;
}

export type SoapResult = { ok: boolean; http: number; xml: string; fault?: string; network?: string };

let fetcher: typeof fetch = (input, init) => fetch(input, init);
export const setFetch = (f: typeof fetch) => { fetcher = f; };

export async function soap(url: string, username: string, password: string, op: string, body: string): Promise<SoapResult> {
  try {
    const r = await fetcher(url, {
      method: 'POST',
      headers: { 'Content-Type': 'text/xml; charset=utf-8', SOAPAction: `"http://tempuri.org/IIntegration/${op}"` },
      body: envelope(username, password, body),
      signal: AbortSignal.timeout(45000)
    });
    const xml = await r.text();
    const fault = /<(?:\w+:)?Fault\b/.test(xml) ? (xml.match(/<faultstring[^>]*>([\s\S]*?)<\/faultstring>/)?.[1] || 'SOAP fault') : undefined;
    return { ok: r.ok && !fault, http: r.status, xml, fault: fault && decode(fault) };
  } catch (err: any) {
    return { ok: false, http: 0, xml: '', network: err?.name === 'TimeoutError' ? 'timed out' : String(err?.message || err) };
  }
}

export const decode = (s: string) => s.replace(/&lt;/g, '<').replace(/&gt;/g, '>').replace(/&quot;/g, '"').replace(/&#39;|&apos;/g, "'").replace(/&amp;/g, '&');
const attr = (xml: string, tag: string, name: string) => {
  const m = xml.match(new RegExp(`<(?:\\w+:)?${tag}\\b[^>]*\\b${name}="([^"]*)"`));
  return m ? decode(m[1]) : null;
};
const allTags = (xml: string, tag: string) => xml.match(new RegExp(`<(?:\\w+:)?${tag}\\b[^>]*?/?>`, 'g')) || [];
const attrOf = (tagXml: string, name: string) => { const m = tagXml.match(new RegExp(`\\b${name}="([^"]*)"`)); return m ? decode(m[1]) : null; };

// The UBL invoice goes inline as <Invoice> in the tempuri namespace with its UBL children unchanged
export function inlineInvoice(ubl: string) {
  const body = ubl.replace(/^<\?xml[^>]*\?>/, '').trim();
  return body.replace(/^<Invoice\s+xmlns="urn:oasis:names:specification:ubl:schema:xsd:Invoice-2"/, '<Invoice xmlns="http://tempuri.org/"');
}

export function sendBody(input: TrSendInput, now = new Date()) {
  const scenario = input.profile === 'EARSIVFATURA' ? 'eArchive' : 'eInvoice';
  const target = `<TargetCustomer VknTckn="${esc(input.buyer_vkn)}"${input.buyer_alias ? ` Alias="${esc(input.buyer_alias)}"` : ''} Title="${esc(input.buyer_name.slice(0, 200))}"/>`;
  const earsiv = scenario === 'eArchive'
    ? `<EArchiveInvoiceInfo DeliveryType="${input.earsiv_delivery === 'KAGIT' ? 'Paper' : 'Electronic'}"/>` : '';
  const notify = input.buyer_email && scenario === 'eArchive'
    ? `<Notification><Mailing EnableNotification="true" To="${esc(input.buyer_email)}"><Attachment Xml="false" Pdf="true" Html="false" AdditionalDocuments="false"/></Mailing></Notification>` : '';
  return '<SendInvoice xmlns="http://tempuri.org/"><invoices>'
    + `<InvoiceInfo LocalDocumentId="${esc(input.local_id)}">`
    + inlineInvoice(input.xml).replace(/^<Invoice xmlns="http:\/\/tempuri.org\/"/, '<Invoice')
    + target + earsiv + `<Scenario>${scenario}</Scenario>` + notify
    + `<CreateDateUtc>${now.toISOString()}</CreateDateUtc>`
    + '</InvoiceInfo></invoices></SendInvoice>';
}

const STATUS_MAP: Record<string, TrStatus['state']> = {
  NotPrepared: 'pending', NotSend: 'pending', Draft: 'pending', Queued: 'pending', Processing: 'pending', SentToGib: 'sent',
  WaitingForAprovement: 'sent', Approved: 'accepted', Declined: 'rejected', Return: 'rejected', Canceled: 'cancelled',
  EArchivedCanceled: 'cancelled', Error: 'rejected'
};

// Notification needs the Mailing structure only if Uyumsoft's schema has it; keep it off unless asked
export function uyumsoft(env: 'sandbox' | 'production', creds: { username?: string | null; password?: string | null }): TrAdapter {
  const url = UYUMSOFT_URL[env];
  const user = String(creds.username || '');
  const pass = String(creds.password || '');
  const fail = (r: SoapResult) => r.network ? `Uyumsoft couldn't be reached: ${r.network}` : r.fault ? `Uyumsoft said: ${r.fault}` : `Uyumsoft answered with HTTP ${r.http}`;
  return {
    name: 'uyumsoft',
    async whoAmI() {
      const r = await soap(url, user, pass, 'WhoAmI', '<WhoAmI xmlns="http://tempuri.org/"/>');
      if (!r.ok || attr(r.xml, 'WhoAmIResult', 'IsSucceded') !== 'true') return { ok: false, message: r.ok ? (attr(r.xml, 'WhoAmIResult', 'Message') || 'Sign-in failed') : fail(r) };
      const vkn = r.xml.match(/<(?:\w+:)?Company\b[^>]*\bVknTckn="(\d+)"/)?.[1] || r.xml.match(/<(?:\w+:)?(?:TaxNumber|VknTckn)>(\d{10,11})</)?.[1] || null;
      const title = r.xml.match(/<(?:\w+:)?Company\b[^>]*\bTitle="([^"]*)"/)?.[1] || r.xml.match(/<(?:\w+:)?(?:Title|Name)>([^<]+)</)?.[1] || null;
      return { ok: true, message: `Signed in to Uyumsoft${title ? ` as ${decode(title)}` : ''}.`, vkn, title: title && decode(title) };
    },
    async isEInvoiceUser(vkn: string) {
      const r = await soap(url, user, pass, 'IsEInvoiceUser', `<IsEInvoiceUser xmlns="http://tempuri.org/"><vknTckn>${esc(vkn)}</vknTckn></IsEInvoiceUser>`);
      if (!r.ok || attr(r.xml, 'IsEInvoiceUserResult', 'IsSucceded') !== 'true') return { ok: false, message: r.ok ? (attr(r.xml, 'IsEInvoiceUserResult', 'Message') || 'Lookup failed') : fail(r) };
      return { ok: true, registered: attr(r.xml, 'IsEInvoiceUserResult', 'Value') === 'true' };
    },
    async send(input: TrSendInput): Promise<TrSendResult> {
      const r = await soap(url, user, pass, 'SendInvoice', sendBody(input));
      if (!r.ok) return { ok: false, retry: !!r.network || r.http >= 500 && !r.fault, message: fail(r), raw: r.xml.slice(0, 4000) };
      if (attr(r.xml, 'SendInvoiceResult', 'IsSucceded') !== 'true') return { ok: false, retry: false, message: `Uyumsoft refused the invoice: ${attr(r.xml, 'SendInvoiceResult', 'Message') || 'no reason given'}`, raw: r.xml.slice(0, 4000) };
      const v = allTags(r.xml, 'Value')[0] || '';
      return { ok: true, id: attrOf(v, 'Id'), number: attrOf(v, 'Number'), scenario: attrOf(v, 'InvoiceScenario'), raw: r.xml.slice(0, 4000) };
    },
    async status(ids: string[]): Promise<TrStatus[]> {
      const body = '<QueryOutboxInvoiceStatus xmlns="http://tempuri.org/"><invoiceIds>'
        + ids.map((i) => `<string>${esc(i)}</string>`).join('') + '</invoiceIds></QueryOutboxInvoiceStatus>';
      const r = await soap(url, user, pass, 'QueryOutboxInvoiceStatus', body);
      if (!r.ok || attr(r.xml, 'QueryOutboxInvoiceStatusResult', 'IsSucceded') !== 'true') {
        return ids.map((id) => ({ id, state: 'unknown', message: r.ok ? (attr(r.xml, 'QueryOutboxInvoiceStatusResult', 'Message') || 'Status check failed') : fail(r) }));
      }
      return allTags(r.xml, 'Value').map((t) => ({
        id: attrOf(t, 'InvoiceId') || '', code: attrOf(t, 'Status') || '', state: STATUS_MAP[attrOf(t, 'Status') || ''] || 'unknown',
        message: attrOf(t, 'Message') || attrOf(t, 'Status') || ''
      }));
    }
  };
}
