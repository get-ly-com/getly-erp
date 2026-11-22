import { createHash, createPrivateKey, sign as cryptoSign, X509Certificate } from 'crypto';
import { ctx, int, nul, octets, oid, parse, seq, set, tlv, utcTime } from '@/lib/zatca/der';

// CAdES-BES detached signature (a CMS SignedData with the signing-certificate-v2 attribute), the
// format the Egyptian Tax Authority requires in signatures[].value of every e-invoice.
// Used two ways:
//   - with a PEM private key and certificate held on this server (an HSM-exported or soft
//     certificate), when the company has one;
//   - not at all, when the company signs with a USB token: then their own signer (the ETA signing
//     tool or a small agent next to the token) returns the finished base64 CMS and this file is
//     only used to check it.
// Node's crypto signs but has no CMS builder, so this builds the ASN.1 by hand with lib/zatca/der.
// Server only.

const OID = {
  signedData: '1.2.840.113549.1.7.2',
  data: '1.2.840.113549.1.7.1',
  digestedData: '1.2.840.113549.1.7.5',
  sha256: '2.16.840.1.101.3.4.2.1',
  rsa: '1.2.840.113549.1.1.1',
  ecdsaSha256: '1.2.840.10045.4.3.2',
  contentType: '1.2.840.113549.1.9.3',
  messageDigest: '1.2.840.113549.1.9.4',
  signingTime: '1.2.840.113549.1.9.5',
  signingCertificateV2: '1.2.840.113549.1.9.16.2.47'
};

const alg = (o: string, withNull = true) => (withNull ? seq(oid(o), nul()) : seq(oid(o)));
const attr = (o: string, value: Buffer) => seq(oid(o), set(value));

// DER "SET OF" must be sorted by encoding
const sortedSet = (items: Buffer[]) => tlv(0x31, Buffer.concat([...items].sort(Buffer.compare)));

export type CertParts = { der: Buffer; issuer: Buffer; serial: Buffer; notAfter: string | null; subject: string };

export function certParts(certPemOrBase64: string): CertParts {
  const text = certPemOrBase64.trim();
  const der = text.includes('BEGIN CERTIFICATE')
    ? Buffer.from(text.replace(/-----[^-]+-----/g, '').replace(/\s+/g, ''), 'base64')
    : Buffer.from(text.replace(/\s+/g, ''), 'base64');
  const x509 = new X509Certificate(der);
  const tbs = parse(der).children![0];
  const kids = tbs.children!;
  const i = kids[0].tag === 0xa0 ? 1 : 0;      // skip the [0] version
  return { der, serial: kids[i].raw, issuer: kids[i + 2].raw, notAfter: x509.validTo ? new Date(x509.validTo).toISOString() : null, subject: x509.subject };
}

export type CadesOptions = { signingTime?: Date; contentTypeOid?: string };

// Builds the signed attributes for `content` (the exact bytes that were serialised)
function signedAttributes(content: Buffer, cert: CertParts, opts: CadesOptions): Buffer[] {
  const digest = createHash('sha256').update(content).digest();
  const certHash = createHash('sha256').update(cert.der).digest();
  // ESSCertIDv2 ::= SEQUENCE { hashAlgorithm DEFAULT sha256, certHash, issuerSerial { GeneralNames [4] Name, serial } }
  // (hashAlgorithm is left out: it defaults to SHA-256 and DER omits defaults, as in ETA's sample)
  const essCertIdV2 = seq(octets(certHash), seq(seq(ctx(4, cert.issuer)), cert.serial));
  return [
    attr(OID.contentType, oid(opts.contentTypeOid || OID.digestedData)),
    attr(OID.signingTime, utcTime(opts.signingTime || new Date())),
    attr(OID.messageDigest, octets(digest)),
    attr(OID.signingCertificateV2, seq(seq(essCertIdV2)))
  ];
}

// The bytes the private key signs: the signed attributes as a DER SET
export function toBeSigned(content: Buffer, cert: CertParts, opts: CadesOptions = {}) {
  const attrs = signedAttributes(content, cert, opts);
  return { attrs, der: sortedSet(attrs) };
}

// Wraps a raw signature over toBeSigned().der into the finished CMS, base64
export function assemble(attrs: Buffer[], signature: Buffer, cert: CertParts, keyType: 'rsa' | 'ec' = 'rsa', contentTypeOid = OID.digestedData): string {
  const signedAttrs = Buffer.concat([...attrs].sort(Buffer.compare));
  const signerInfo = seq(
    int(1),
    seq(cert.issuer, cert.serial),                 // IssuerAndSerialNumber
    alg(OID.sha256, false),
    tlv(0xa0, signedAttrs),                        // [0] IMPLICIT SET OF Attribute
    keyType === 'rsa' ? alg(OID.rsa, false) : alg(OID.ecdsaSha256, false),
    octets(signature)
  );
  // Laid out like ETA's sample signature (sdk.invoicing.eta.gov.eg/files/parsed-cades-bes.txt):
  // version 3, eContentType digestedData, algorithm identifiers without NULL parameters
  const signedData = seq(
    int(3),
    set(alg(OID.sha256, false)),
    seq(oid(contentTypeOid)),                      // detached: no eContent
    tlv(0xa0, cert.der),                           // [0] IMPLICIT certificates
    set(signerInfo)
  );
  return seq(oid(OID.signedData), ctx(0, signedData)).toString('base64');
}

// Signs on this server with a PEM private key and certificate
export function signCades(content: Buffer, certPem: string, privateKeyPem: string, opts: CadesOptions = {}): string {
  const cert = certParts(certPem);
  const key = createPrivateKey(privateKeyPem);
  const keyType = key.asymmetricKeyType === 'ec' ? 'ec' : 'rsa';
  const { attrs, der } = toBeSigned(content, cert, opts);
  const signature = cryptoSign('sha256', der, key);
  return assemble(attrs, signature, cert, keyType, opts.contentTypeOid || OID.digestedData);
}

// A light check of a CMS returned by an external signer: it parses, is SignedData, carries a
// certificate, and its message digest matches the document that was serialised
export function checkCades(base64: string, content: Buffer): { ok: boolean; problem?: string; subject?: string; notAfter?: string | null } {
  try {
    const der = Buffer.from(base64.replace(/\s+/g, ''), 'base64');
    const root = parse(der);
    const sd = root.children![1].children![0];
    const kids = sd.children!;
    const certNode = kids.find((k) => k.tag === 0xa0);
    if (!certNode) return { ok: false, problem: 'The signature has no certificate in it' };
    const certDer = certNode.children![0].raw;
    const x509 = new X509Certificate(certDer);
    const signerInfo = kids[kids.length - 1].children![0];
    const attrs = signerInfo.children!.find((k) => k.tag === 0xa0);
    const want = createHash('sha256').update(content).digest();
    const md = attrs?.children?.find((a) => a.children![0].value.equals(oid(OID.messageDigest).subarray(2)));
    const got = md?.children![1].children![0].value;
    if (!got || !got.equals(want)) return { ok: false, problem: 'The signature was made for a different version of this invoice' };
    return { ok: true, subject: x509.subject, notAfter: x509.validTo ? new Date(x509.validTo).toISOString() : null };
  } catch {
    return { ok: false, problem: 'That isn’t a valid CAdES signature' };
  }
}
