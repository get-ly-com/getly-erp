// DIAN web service (WcfDianCustomerServices): SOAP 1.2, WS-Addressing, WS-Security X.509 token with the wsa:To element
// signed (exclusive C14N, rsa-sha256). Endpoints and operations from the live WSDL (22 Nov 2026) and Anexo Técnico v1.9
// §7.4-7.12; the header layout follows github.com/Stenfrank/ubl21dian (src/BinarySecurityToken/SOAP.php), because the
// Anexo leaves the header as a placeholder. The XML is written in canonical form, so the signed bytes are the bytes sent.
// Server only.

import { createHash, createSign, randomUUID, X509Certificate } from 'crypto';
import { el, serialize, type El } from '@/lib/zatca/xml';
import { zipStore } from '@/lib/ixbrl';

export const DIAN_URL = { '1': 'https://vpfe.dian.gov.co/WcfDianCustomerServices.svc', '2': 'https://vpfe-hab.dian.gov.co/WcfDianCustomerServices.svc' } as const;
const NS = {
  soap: 'http://www.w3.org/2003/05/soap-envelope', wcf: 'http://wcf.dian.colombia', wsa: 'http://www.w3.org/2005/08/addressing',
  wsse: 'http://docs.oasis-open.org/wss/2004/01/oasis-200401-wss-wssecurity-secext-1.0.xsd',
  wsu: 'http://docs.oasis-open.org/wss/2004/01/oasis-200401-wss-wssecurity-utility-1.0.xsd', ds: 'http://www.w3.org/2000/09/xmldsig#',
  ec: 'http://www.w3.org/2001/10/xml-exc-c14n#'
};
const X509V3 = 'http://docs.oasis-open.org/wss/2004/01/oasis-200401-wss-x509-token-profile-1.0#X509v3';
const B64 = 'http://docs.oasis-open.org/wss/2004/01/oasis-200401-wss-soap-message-security-1.0#Base64Binary';
const t = (name: string, value: string, attrs: Record<string, string> | null = null) => el(name, attrs, value);
const alg = (name: string, uri: string, ...children: El[]) => el(name, { Algorithm: uri }, ...children);
const sha256b64 = (s: string) => createHash('sha256').update(s, 'utf8').digest('base64');

export type Op = 'SendBillSync' | 'SendTestSetAsync' | 'GetStatus' | 'GetStatusZip' | 'GetNumberingRange';

/** One request envelope. Exclusive C14N of a subtree renders only the namespaces its elements and attributes use,
 *  plus the in-scope ones named in InclusiveNamespaces, in prefix order. */
export function envelope(env: '1' | '2', op: Op, params: [string, string][], signer: { certPem: string; keyPem: string }, now = new Date()) {
  const id = randomUUID().replace(/-/g, '').toUpperCase();
  const toId = `id-${id}`; const tokenId = `X509-${id}`;
  const certB64 = new X509Certificate(signer.certPem).raw.toString('base64');
  const url = DIAN_URL[env];
  const created = now.toISOString().replace(/\.\d{3}Z$/, '.000Z');
  const expires = new Date(now.getTime() + 60000).toISOString().replace(/\.\d{3}Z$/, '.000Z');

  // Signed part: wsa:To, canonicalised exclusively with soap and wcf as inclusive prefixes
  const toCanon = serialize(el('wsa:To', { 'xmlns:soap': NS.soap, 'xmlns:wcf': NS.wcf, 'xmlns:wsa': NS.wsa, 'xmlns:wsu': NS.wsu, 'wsu:Id': toId }, url));
  const signedInfo = (withNs: boolean) => el('ds:SignedInfo', withNs ? { 'xmlns:ds': NS.ds, 'xmlns:soap': NS.soap, 'xmlns:wcf': NS.wcf, 'xmlns:wsa': NS.wsa } : null,
    alg('ds:CanonicalizationMethod', 'http://www.w3.org/2001/10/xml-exc-c14n#', el('ec:InclusiveNamespaces', { 'xmlns:ec': NS.ec, PrefixList: 'wsa soap wcf' })),
    alg('ds:SignatureMethod', 'http://www.w3.org/2001/04/xmldsig-more#rsa-sha256'),
    el('ds:Reference', { URI: `#${toId}` },
      el('ds:Transforms', null, alg('ds:Transform', 'http://www.w3.org/2001/10/xml-exc-c14n#', el('ec:InclusiveNamespaces', { 'xmlns:ec': NS.ec, PrefixList: 'soap wcf' }))),
      alg('ds:DigestMethod', 'http://www.w3.org/2001/04/xmlenc#sha256'), t('ds:DigestValue', sha256b64(toCanon))));
  const value = createSign('RSA-SHA256').update(serialize(signedInfo(true))).sign(signer.keyPem, 'base64');

  const xml = serialize(el('soap:Envelope', { 'xmlns:soap': NS.soap, 'xmlns:wcf': NS.wcf },
    el('soap:Header', { 'xmlns:wsa': NS.wsa },
      el('wsse:Security', { 'xmlns:wsse': NS.wsse, 'xmlns:wsu': NS.wsu },
        el('wsu:Timestamp', { 'wsu:Id': `TS-${id}` }, t('wsu:Created', created), t('wsu:Expires', expires)),
        t('wsse:BinarySecurityToken', certB64, { EncodingType: B64, ValueType: X509V3, 'wsu:Id': tokenId }),
        el('ds:Signature', { 'xmlns:ds': NS.ds, Id: `SIG-${id}` },
          signedInfo(false),
          t('ds:SignatureValue', value),
          el('ds:KeyInfo', { Id: `KI-${id}` }, el('wsse:SecurityTokenReference', { 'wsu:Id': `STR-${id}` },
            el('wsse:Reference', { URI: `#${tokenId}`, ValueType: X509V3 }))))),
      t('wsa:Action', `http://wcf.dian.colombia/IWcfDianCustomerServices/${op}`),
      t('wsa:To', url, { 'wsu:Id': toId, 'xmlns:wsu': NS.wsu })),
    el('soap:Body', null, el(`wcf:${op}`, null, ...params.map(([k, v]) => t(`wcf:${k}`, v))))));
  return xml;
}

/** Zip one signed XML (stored) and base64 it for contentFile */
export const zipBase64 = (xmlName: string, xml: string) => Buffer.from(zipStore([{ name: xmlName, data: xml }])).toString('base64');

export async function call(env: '1' | '2', op: Op, body: string) {
  const controller = new AbortController();
  const timer = setTimeout(() => controller.abort(), 45000);
  try {
    const r = await fetch(DIAN_URL[env], { method: 'POST', signal: controller.signal,
      headers: { 'Content-Type': `application/soap+xml; charset=utf-8; action="http://wcf.dian.colombia/IWcfDianCustomerServices/${op}"` }, body });
    return { status: r.status, text: await r.text() };
  } finally { clearTimeout(timer); }
}

// ---------------------------------------------------------------- responses (DianResponse data contract)
const tag = (xml: string, name: string) => { const m = xml.match(new RegExp(`<(?:[A-Za-z0-9_]+:)?${name}(?:\\s[^>]*)?>([\\s\\S]*?)</(?:[A-Za-z0-9_]+:)?${name}>`)); return m ? m[1].trim() : null; };
export type DianResult = { valid: boolean; statusCode: string | null; description: string | null; errors: string[]; documentKey: string | null; zipKey: string | null; fault: string | null };
export function parse(xml: string): DianResult {
  const errBlock = tag(xml, 'ErrorMessage') || tag(xml, 'ErrorMessageList') || '';
  const errors = Array.from(errBlock.matchAll(/<(?:[A-Za-z0-9_]+:)?(?:string|ProcessedMessage)(?:\s[^>]*)?>([\s\S]*?)<\/(?:[A-Za-z0-9_]+:)?(?:string|ProcessedMessage)>/g)).map((m) => m[1].trim()).filter(Boolean);
  return { valid: tag(xml, 'IsValid') === 'true', statusCode: tag(xml, 'StatusCode'), description: tag(xml, 'StatusDescription'), errors,
    documentKey: tag(xml, 'XmlDocumentKey'), zipKey: tag(xml, 'ZipKey'), fault: tag(xml, 'Text') || tag(xml, 'faultstring') };
}

// ---------------------------------------------------------------- GetNumberingRange (accountCode, accountCodeT, softwareCode)
// Answer: NumberRangeResponseList → OperationCode (100 = found), OperationDescription and one NumberRangeResponse per
// authorised range, each with ResolutionNumber, ResolutionDate, Prefix, FromNumber, ToNumber, ValidDateFrom, ValidDateTo
// and TechnicalKey (the ClTec that goes into the CUFE). Only production returns real ranges; in habilitación DIAN's
// test range and its fixed test key are used instead.
export type DianRange = { resolution: string; resolutionDate: string | null; prefix: string; from: string; to: string; validFrom: string | null; validTo: string | null; technicalKey: string | null };
export function parseRanges(xml: string): { code: string | null; description: string | null; ranges: DianRange[]; fault: string | null } {
  const blocks = Array.from(xml.matchAll(/<(?:[A-Za-z0-9_]+:)?NumberRangeResponse(?:\s[^>]*)?>([\s\S]*?)<\/(?:[A-Za-z0-9_]+:)?NumberRangeResponse>/g)).map((m) => m[1]);
  const ranges = blocks.map((b) => ({ resolution: tag(b, 'ResolutionNumber') || '', resolutionDate: tag(b, 'ResolutionDate'), prefix: tag(b, 'Prefix') || '',
    from: tag(b, 'FromNumber') || '', to: tag(b, 'ToNumber') || '', validFrom: tag(b, 'ValidDateFrom'), validTo: tag(b, 'ValidDateTo'), technicalKey: tag(b, 'TechnicalKey') }))
    .filter((r) => r.resolution && /^\d+$/.test(r.from) && /^\d+$/.test(r.to));
  return { code: tag(xml, 'OperationCode'), description: tag(xml, 'OperationDescription'), ranges, fault: tag(xml, 'Text') || tag(xml, 'faultstring') };
}
