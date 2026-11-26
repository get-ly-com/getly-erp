import { createHash, createSign } from 'crypto';
import type { Csd } from './csd';

// The signed cancellation request SAT's cancellation service takes (namespace http://cancelacfd.sat.gob.mx):
// the issuer RFC, the request time, one Folio per UUID with its reason (Motivo 01-04) and, for
// reason 01, the UUID of the replacement CFDI (FolioSustitucion); enveloped XML-DSig with the CSD.
// PACs that cancel "with the CSD" build this themselves; PACs that take a signed request get this.
//
// The XML is written straight in canonical form (Canonical XML 1.0, no indentation, attributes sorted,
// empty elements as start+end tags, only the namespaces the elements use), so the digest of the
// document without the Signature and the canonical SignedInfo are exactly what a verifier computes.
// tests/cfdi.test.mts checks both with lxml's C14N and validates the request against SAT's XSD.

export const NS_CANCEL = 'http://cancelacfd.sat.gob.mx';
const NS_DS = 'http://www.w3.org/2000/09/xmldsig#';
const C14N = 'http://www.w3.org/TR/2001/REC-xml-c14n-20010315';

export type CancelFolio = { uuid: string; motivo: '01' | '02' | '03' | '04'; folioSustitucion?: string | null };
export type CancelRequest = { rfcEmisor: string; fecha: string; folios: CancelFolio[] };

const esc = (s: string) => s.replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/"/g, '&quot;').replace(/\t/g, '&#x9;').replace(/\n/g, '&#xA;').replace(/\r/g, '&#xD;');
const txt = (s: string) => s.replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;').replace(/\r/g, '&#xD;');

export function cancelProblems(r: CancelRequest): string[] {
  const out: string[] = [];
  if (!r.folios.length) out.push('Choose at least one CFDI to cancel.');
  for (const f of r.folios) {
    if (!/^[0-9A-F]{8}-[0-9A-F]{4}-[0-9A-F]{4}-[0-9A-F]{4}-[0-9A-F]{12}$/i.test(f.uuid)) out.push(`"${f.uuid}" is not a UUID.`);
    if (f.motivo === '01' && !f.folioSustitucion) out.push('Reason 01 needs the UUID of the CFDI that replaces it. Stamp the replacement first.');
    if (f.motivo !== '01' && f.folioSustitucion) out.push('Only reason 01 takes a replacement UUID.');
  }
  return out;
}

function folios(r: CancelRequest) {
  // attributes in C14N order: FolioSustitucion, Motivo, UUID
  return `<Folios>${r.folios.map((f) => `<Folio${f.folioSustitucion ? ` FolioSustitucion="${esc(f.folioSustitucion.toUpperCase())}"` : ''} Motivo="${f.motivo}" UUID="${esc(f.uuid.toUpperCase())}"></Folio>`).join('')}</Folios>`;
}

export function cancellationXml(r: CancelRequest, csd: Pick<Csd, 'key' | 'cert' | 'certificateB64'>): string {
  const problems = cancelProblems(r);
  if (problems.length) throw new Error(problems.join(' '));
  const open = `<Cancelacion xmlns="${NS_CANCEL}" Fecha="${esc(r.fecha)}" RfcEmisor="${esc(r.rfcEmisor.toUpperCase())}">`;
  const unsigned = `${open}${folios(r)}</Cancelacion>`;
  const digest = createHash('sha1').update(unsigned, 'utf8').digest('base64');
  const signedInfo = `<SignedInfo xmlns="${NS_DS}"><CanonicalizationMethod Algorithm="${C14N}"></CanonicalizationMethod>`
    + `<SignatureMethod Algorithm="${NS_DS}rsa-sha1"></SignatureMethod>`
    + `<Reference URI=""><Transforms><Transform Algorithm="${NS_DS}enveloped-signature"></Transform></Transforms>`
    + `<DigestMethod Algorithm="${NS_DS}sha1"></DigestMethod><DigestValue>${digest}</DigestValue></Reference></SignedInfo>`;
  const sigValue = createSign('RSA-SHA1').update(signedInfo, 'utf8').sign(csd.key).toString('base64');
  const issuer = csd.cert.issuer.split('\n').reverse().join(', ');
  const serial = BigInt('0x' + csd.cert.serialNumber).toString(10);
  const signature = `<Signature xmlns="${NS_DS}">${signedInfo.replace(` xmlns="${NS_DS}"`, '')}<SignatureValue>${sigValue}</SignatureValue>`
    + `<KeyInfo><X509Data><X509IssuerSerial><X509IssuerName>${txt(issuer)}</X509IssuerName><X509SerialNumber>${serial}</X509SerialNumber></X509IssuerSerial>`
    + `<X509Certificate>${csd.certificateB64}</X509Certificate></X509Data></KeyInfo></Signature>`;
  return `<?xml version="1.0" encoding="UTF-8"?>${open}${folios(r)}${signature}</Cancelacion>`;
}
