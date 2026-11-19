import { createHash, createSign, createVerify } from 'crypto';
import { certInfo, CertInfo, publicKeyOf } from './certs';
import { DocInput, el, El, hashInput, invoiceTree, NS, serialize, Totals, XML_DECLARATION } from './xml';

// Hashing, the XAdES cryptographic stamp and the QR code for a ZATCA Phase 2 invoice.
// Source: ZATCA "E-Invoice Security Features Implementation Standards" v1.2 (2023-05-19):
//   2.3.3  the stamp: ds:SignedInfo with two references (the invoice, after the three XPath
//          transforms and C14N 1.1, and the xades:SignedProperties), ds:SignatureValue,
//          ds:KeyInfo/X509Certificate, xades:SignedProperties with SigningTime and SigningCertificate
//   3      previous invoice hash: the same transform and SHA-256
//   4      QR: TLV (one byte tag, one byte length, UTF-8 value), base64, at most 700 characters;
//          tags 1 seller name, 2 seller VAT number, 3 time stamp (ISO 8601), 4 total with VAT,
//          5 VAT total, 6 invoice hash, 7 ECDSA signature, 8 public key, 9 for simplified invoices
//          and their notes the signature of the certificate by ZATCA's CA
// Value formats where the standard is loose follow the ZATCA SDK (the reference the validator
// is built on): the digest values and tag 6 and 7 are base64 text; the certificate digest and the
// signed properties digest are base64 of the lowercase hex SHA-256; tag 8 is the DER public key.
// Server only.

export const FIRST_PIH = Buffer.from(createHash('sha256').update('0').digest('hex')).toString('base64');

export const invoiceHash = (root: El) => createHash('sha256').update(hashInput(root), 'utf8').digest('base64');

const hexDigest64 = (s: string) => Buffer.from(createHash('sha256').update(s, 'utf8').digest('hex')).toString('base64');

// xades:SignedProperties. Its digest is taken over the element as Exclusive XML Canonicalization
// renders it on its own: the xades namespace on the top element and the ds namespace on every ds
// element, empty elements as start and end tags. Checked against the ZATCA gateway: this form passes
// its "signed-properties-hashing" rule, while inclusive C14N, raw (non-hex) digests and the
// self-closing template some libraries copy all fail it. We write the element into the document in
// exactly this form, so the text we hash is the text ZATCA canonicalises.
export function signedProperties(signingTime: string, cert: CertInfo): El {
  const ds = { 'xmlns:ds': NS.ds };
  return el('xades:SignedProperties', { 'xmlns:xades': NS.xades, Id: 'xadesSignedProperties' },
    el('xades:SignedSignatureProperties', null,
      el('xades:SigningTime', null, signingTime),
      el('xades:SigningCertificate', null,
        el('xades:Cert', null,
          el('xades:CertDigest', null,
            el('ds:DigestMethod', { ...ds, Algorithm: 'http://www.w3.org/2001/04/xmlenc#sha256' }),
            el('ds:DigestValue', ds, hexDigest64(cert.base64))),
          el('xades:IssuerSerial', null,
            el('ds:X509IssuerName', ds, cert.issuer),
            el('ds:X509SerialNumber', ds, cert.serial))))));
}

function extensionsEl(hash: string, propsDigest: string, signature: string, cert: CertInfo, signedProps: El): El {
  const c = (n: string, v: string, a?: Record<string, string>) => el(n, a || null, v);
  const xpath = (expr: string) => el('ds:Transform', { Algorithm: 'http://www.w3.org/TR/1999/REC-xpath-19991116' }, c('ds:XPath', expr));
  const sha256 = el('ds:DigestMethod', { Algorithm: 'http://www.w3.org/2001/04/xmlenc#sha256' });
  return el('ext:UBLExtensions', null,
    el('ext:UBLExtension', null,
      c('ext:ExtensionURI', 'urn:oasis:names:specification:ubl:dsig:enveloped:xades'),
      el('ext:ExtensionContent', null,
        el('sig:UBLDocumentSignatures', { 'xmlns:sig': NS.sig, 'xmlns:sac': NS.sac, 'xmlns:sbc': NS.sbc },
          el('sac:SignatureInformation', null,
            c('cbc:ID', 'urn:oasis:names:specification:ubl:signature:1'),
            c('sbc:ReferencedSignatureID', 'urn:oasis:names:specification:ubl:signature:Invoice'),
            el('ds:Signature', { 'xmlns:ds': NS.ds, Id: 'signature' },
              el('ds:SignedInfo', null,
                el('ds:CanonicalizationMethod', { Algorithm: 'http://www.w3.org/2006/12/xml-c14n11' }),
                el('ds:SignatureMethod', { Algorithm: 'http://www.w3.org/2001/04/xmldsig-more#ecdsa-sha256' }),
                el('ds:Reference', { Id: 'invoiceSignedData', URI: '' },
                  el('ds:Transforms', null,
                    xpath('not(//ancestor-or-self::ext:UBLExtensions)'),
                    xpath('not(//ancestor-or-self::cac:Signature)'),
                    xpath("not(//ancestor-or-self::cac:AdditionalDocumentReference[cbc:ID='QR'])"),
                    el('ds:Transform', { Algorithm: 'http://www.w3.org/2006/12/xml-c14n11' })),
                  sha256,
                  c('ds:DigestValue', hash)),
                el('ds:Reference', { Type: 'http://www.w3.org/2000/09/xmldsig#SignatureProperties', URI: '#xadesSignedProperties' },
                  sha256,
                  c('ds:DigestValue', propsDigest))),
              c('ds:SignatureValue', signature),
              el('ds:KeyInfo', null, el('ds:X509Data', null, c('ds:X509Certificate', cert.base64))),
              el('ds:Object', null,
                el('xades:QualifyingProperties', { 'xmlns:xades': NS.xades, Target: 'signature' },
                  signedProps))))))));
}

const tlv = (tag: number, value: Buffer) => {
  if (value.length > 255) throw new Error(`QR field ${tag} is too long`);
  return Buffer.concat([Buffer.from([tag, value.length]), value]);
};

export function qrCode(p: { seller: string; vat: string; timestamp: string; total: string; vatTotal: string; hash: string; signature: string; publicKey: Buffer; certSignature: Buffer | null }) {
  const parts = [
    tlv(1, Buffer.from(p.seller, 'utf8')),
    tlv(2, Buffer.from(p.vat, 'utf8')),
    tlv(3, Buffer.from(p.timestamp, 'utf8')),
    tlv(4, Buffer.from(p.total, 'utf8')),
    tlv(5, Buffer.from(p.vatTotal, 'utf8')),
    tlv(6, Buffer.from(p.hash, 'utf8')),
    tlv(7, Buffer.from(p.signature, 'utf8')),
    tlv(8, p.publicKey)
  ];
  if (p.certSignature) parts.push(tlv(9, p.certSignature));
  return Buffer.concat(parts).toString('base64');
}

export function readQr(base64: string): Record<number, Buffer> {
  const b = Buffer.from(base64, 'base64');
  const out: Record<number, Buffer> = {};
  for (let i = 0; i < b.length;) {
    const tag = b[i];
    const n = b[i + 1];
    out[tag] = b.subarray(i + 2, i + 2 + n);
    i += 2 + n;
  }
  return out;
}

export type Signed = { xml: string; hash: string; qr: string; signature: string; totals: Totals; signingTime: string };

// Builds, hashes, signs and stamps one document. certBase64 is the CSID certificate (base64 DER).
export function signDocument(doc: DocInput, certBase64: string, privatePem: string, opts: { developerPortal?: boolean; now?: Date } = {}): Signed {
  const now = opts.now || new Date();
  const cert = certInfo(certBase64);
  // The developer portal hands every caller the same sample certificate, so its key can't match
  // ours there. Anywhere else a mismatch means the wrong key, and ZATCA would reject the stamp.
  if (!opts.developerPortal && !cert.publicKey.equals(publicKeyOf(privatePem))) {
    throw new Error('The signing key does not match the ZATCA certificate. Start onboarding again.');
  }
  const { root: bare, totals } = invoiceTree(doc, null);
  const hash = invoiceHash(bare);
  const signature = createSign('sha256').update(Buffer.from(hash, 'base64')).sign(privatePem).toString('base64');
  const signingTime = now.toISOString().slice(0, 19);
  const signedProps = signedProperties(signingTime, cert);
  const propsDigest = hexDigest64(serialize(signedProps));
  const qr = qrCode({
    seller: doc.seller.name,
    vat: doc.seller.vat || '',
    timestamp: `${doc.issueDate}T${doc.issueTime}`,
    total: totals.taxInclusive.toFixed(2),
    vatTotal: totals.vat.toFixed(2),
    hash,
    signature,
    // Tag 8 must be the public key in the certificate (ZATCA rule publicKey_QRCODE_INVALID)
    publicKey: cert.publicKey,
    certSignature: doc.simplified ? cert.signature : null
  });
  if (qr.length > 1000) throw new Error('The QR code is too long. Shorten the seller name.');
  const { root } = invoiceTree(doc, { extensions: extensionsEl(hash, propsDigest, signature, cert, signedProps), qr });
  const xml = XML_DECLARATION + serialize(root);
  // Self-check: what we wrote hashes the same once the stamp is taken out, and the signature verifies
  if (invoiceHash(root) !== hash) throw new Error('Invoice hash self-check failed');
  if (!createVerify('sha256').update(Buffer.from(hash, 'base64')).verify({ key: publicKeyOf(privatePem), format: 'der', type: 'spki' }, Buffer.from(signature, 'base64'))) {
    throw new Error('Signature self-check failed');
  }
  return { xml, hash, qr, signature, totals, signingTime };
}
