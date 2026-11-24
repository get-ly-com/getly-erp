import { createPrivateKey, createPublicKey, createSign, createVerify, KeyObject, X509Certificate } from 'crypto';

// The company's CSD (Certificado de Sello Digital) issued by SAT: a DER .cer and an encrypted
// PKCS#8 DER .key with its password. Anexo 20: the seal (Sello) is RSA PKCS#1 v1.5 over SHA-256 of the
// UTF-8 cadena original, base64; NoCertificado is the 20-digit certificate number (the serial, whose
// bytes are ASCII digits); Certificado is the base64 DER certificate. Server only: the key and its
// password come from Vault through einvoice.cfdi_srv_context and never leave the server.

export class CsdError extends Error {}

export type Csd = {
  key: KeyObject;
  cert: X509Certificate;
  certificateB64: string;   // Certificado attribute
  number: string;           // NoCertificado (20 digits)
  rfc: string;              // issuer RFC from the certificate subject
  name: string;             // issuer name in the certificate (must match Emisor/@Nombre in CFDI 4.0)
  validFrom: Date;
  validTo: Date;
};

const b64 = (v: string | Buffer) => (Buffer.isBuffer(v) ? v : Buffer.from(String(v).replace(/-----[^-]+-----|\s/g, ''), 'base64'));

// The SAT serial number is hex of ASCII digits: 3330303031303030303030353030303033343136 -> 30001000000500003416
export function certNumber(serialHex: string): string {
  const hex = serialHex.replace(/[^0-9a-f]/gi, '');
  const ascii = Buffer.from(hex.length % 2 ? '0' + hex : hex, 'hex').toString('latin1');
  return /^[0-9]{20}$/.test(ascii) ? ascii : hex.replace(/^0+/, '');
}

// x500UniqueIdentifier (2.5.4.45) holds "RFC / RFC of the legal representative"; Node prints it by name or OID
function subjectField(subject: string, ...names: string[]): string | null {
  for (const line of subject.split(/\n/)) {
    const i = line.indexOf('=');
    if (i > 0 && names.includes(line.slice(0, i).trim())) return line.slice(i + 1).trim();
  }
  return null;
}

export function loadCsd(cerB64: string | Buffer, keyB64: string | Buffer, password: string): Csd {
  let cert: X509Certificate;
  try { cert = new X509Certificate(b64(cerB64)); } catch { throw new CsdError('The .cer file is not a valid certificate. Upload the CSD certificate (.cer) SAT gave you.'); }
  let key: KeyObject;
  try {
    key = createPrivateKey({ key: b64(keyB64), format: 'der', type: 'pkcs8', passphrase: password });
  } catch {
    throw new CsdError('The .key file could not be opened with that password. Check the CSD password (it is the one set when the CSD was requested, not the e.firma password).');
  }
  // The key must belong to the certificate
  const probe = Buffer.from('cfdi-csd-check');
  const sig = createSign('RSA-SHA256').update(probe).sign(key);
  if (!createVerify('RSA-SHA256').update(probe).verify(cert.publicKey, sig)) {
    throw new CsdError('The .key file does not belong to this .cer certificate. Upload the pair SAT issued together.');
  }
  const uid = subjectField(cert.subject, 'x500UniqueIdentifier', '2.5.4.45') || '';
  const rfc = (uid.split('/')[0] || '').trim().toUpperCase();
  const name = subjectField(cert.subject, 'CN', 'O', 'name') || '';
  return {
    key, cert, certificateB64: cert.raw.toString('base64'), number: certNumber(cert.serialNumber), rfc, name,
    validFrom: new Date(cert.validFrom), validTo: new Date(cert.validTo)
  };
}

// Plain checks before signing. Whether the certificate is a CSD (not an e.firma) and not revoked is
// checked by the PAC against SAT's list when stamping.
export function csdProblems(csd: Csd, issuerRfc: string | null, at = new Date()): string[] {
  const out: string[] = [];
  if (at < csd.validFrom) out.push(`The CSD is not valid until ${csd.validFrom.toISOString().slice(0, 10)}.`);
  if (at > csd.validTo) out.push(`The CSD expired on ${csd.validTo.toISOString().slice(0, 10)}. Request a new one in SAT's Certifica app.`);
  if (issuerRfc && csd.rfc && csd.rfc !== issuerRfc.toUpperCase()) out.push(`The CSD belongs to RFC ${csd.rfc}, but the company RFC is ${issuerRfc}.`);
  return out;
}

export function seal(cadena: string, key: KeyObject): string {
  return createSign('RSA-SHA256').update(Buffer.from(cadena, 'utf8')).sign(key).toString('base64');
}

export function verifySeal(cadena: string, sello: string, certB64: string): boolean {
  const pub = createPublicKey(new X509Certificate(b64(certB64)).publicKey.export({ type: 'spki', format: 'pem' }));
  return createVerify('RSA-SHA256').update(Buffer.from(cadena, 'utf8')).verify(pub, Buffer.from(sello, 'base64'));
}
