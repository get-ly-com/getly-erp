import { createHash, createPublicKey, createSign, generateKeyPairSync, KeyObject, randomBytes } from 'crypto';
import { bits, ctx, int, oid, seq, set, utcTime, utf8, printable } from '../zatca/der';
import { KsefClient, KsefError } from './client';

// TEST environment only: creates a KSeF token for a company without a qualified signature.
// KSeF's TEST environment accepts self-signed certificates (srodowiska.md: "W środowisku testowym TE
// dopuszczalne jest uwierzytelnianie przy użyciu samopodpisanych certyfikatów"), so we make a
// throwaway company-seal certificate for the NIP (subject O, organizationIdentifier 2.5.4.97
// "VATPL-<NIP>", CN, C=PL, as the Ministry's SelfSignedCertificateForSealBuilder does), sign the
// AuthTokenRequest with XAdES-BES (enveloped, exclusive C14N, ECDSA P-256 with SHA-256, per
// auth/podpis-xades.md), sign in, and ask POST /tokens for a token with InvoiceWrite and InvoiceRead.
// The key and certificate are thrown away afterwards; only the token is kept (in Vault).
// The DEMO and production environments reject self-signed certificates, and this refuses to try.
// Server only.

const NS_DS = 'http://www.w3.org/2000/09/xmldsig#';
const NS_XADES = 'http://uri.etsi.org/01903/v1.3.2#';
const NS_AUTH = 'http://ksef.mf.gov.pl/auth/token/2.0';
const EXC_C14N = 'http://www.w3.org/2001/10/xml-exc-c14n#';
const SHA256 = 'http://www.w3.org/2001/04/xmlenc#sha256';

const text = (s: string) => s.replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;').replace(/\r/g, '&#xD;');
const b64sha = (s: string | Buffer) => createHash('sha256').update(s).digest('base64');

type Cert = { der: Buffer; issuer: string; serial: string };

function sealCertificate(nip: string, name: string, key: KeyObject): Cert {
  const spki = createPublicKey(key).export({ type: 'spki', format: 'der' }) as Buffer;
  const serialBytes = randomBytes(16);
  serialBytes[0] &= 0x7f;
  const rdn = (type: string, value: Buffer) => set(seq(oid(type), value));
  const name509 = seq(
    rdn('2.5.4.6', printable('PL')),
    rdn('2.5.4.10', utf8(name)),
    rdn('2.5.4.97', utf8(`VATPL-${nip}`)),
    rdn('2.5.4.3', utf8(`${name} (test)`))
  );
  const algo = seq(oid('1.2.840.10045.4.3.2'));
  const now = Date.now();
  const tbs = seq(
    ctx(0, int(2)),
    int(serialBytes),
    algo,
    name509,
    seq(utcTime(new Date(now - 61 * 60000)), utcTime(new Date(now + 30 * 86400000))),
    name509,
    spki
  );
  return {
    der: seq(tbs, algo, bits(createSign('sha256').update(tbs).sign(key))),
    // RFC 4514 order (last RDN first)
    issuer: `CN=${name} (test),2.5.4.97=VATPL-${nip},O=${name},C=PL`,
    serial: BigInt(`0x${serialBytes.toString('hex')}`).toString(10)
  };
}

// Every signed part is written already in its exclusive-C14N form, so the text we hash is the text
// KSeF canonicalises: namespace declarations on the first element that uses them, attributes in
// order, start and end tags for empty elements, no whitespace between elements.
export function signAuthRequest(challenge: string, nip: string, key: KeyObject, cert: Cert, now = new Date()): string {
  const body = `<Challenge>${text(challenge)}</Challenge><ContextIdentifier><Nip>${nip}</Nip></ContextIdentifier><SubjectIdentifierType>certificateSubject</SubjectIdentifierType>`;
  const docDigest = b64sha(`<AuthTokenRequest xmlns="${NS_AUTH}">${body}</AuthTokenRequest>`);
  const ds = `xmlns:ds="${NS_DS}"`;
  const signedProps = `<xades:SignedProperties xmlns:xades="${NS_XADES}" Id="SignedProperties"><xades:SignedSignatureProperties>`
    + `<xades:SigningTime>${new Date(now.getTime() - 60000).toISOString().replace(/\.\d{3}Z$/, 'Z')}</xades:SigningTime>`
    + '<xades:SigningCertificate><xades:Cert><xades:CertDigest>'
    + `<ds:DigestMethod ${ds} Algorithm="${SHA256}"></ds:DigestMethod><ds:DigestValue ${ds}>${b64sha(cert.der)}</ds:DigestValue>`
    + '</xades:CertDigest><xades:IssuerSerial>'
    + `<ds:X509IssuerName ${ds}>${text(cert.issuer)}</ds:X509IssuerName><ds:X509SerialNumber ${ds}>${cert.serial}</ds:X509SerialNumber>`
    + '</xades:IssuerSerial></xades:Cert></xades:SigningCertificate></xades:SignedSignatureProperties></xades:SignedProperties>';
  const signedInfo = `<ds:SignedInfo ${ds}>`
    + `<ds:CanonicalizationMethod Algorithm="${EXC_C14N}"></ds:CanonicalizationMethod>`
    + '<ds:SignatureMethod Algorithm="http://www.w3.org/2001/04/xmldsig-more#ecdsa-sha256"></ds:SignatureMethod>'
    + '<ds:Reference URI=""><ds:Transforms>'
    + '<ds:Transform Algorithm="http://www.w3.org/2000/09/xmldsig#enveloped-signature"></ds:Transform>'
    + `<ds:Transform Algorithm="${EXC_C14N}"></ds:Transform></ds:Transforms>`
    + `<ds:DigestMethod Algorithm="${SHA256}"></ds:DigestMethod><ds:DigestValue>${docDigest}</ds:DigestValue></ds:Reference>`
    + '<ds:Reference Type="http://uri.etsi.org/01903#SignedProperties" URI="#SignedProperties"><ds:Transforms>'
    + `<ds:Transform Algorithm="${EXC_C14N}"></ds:Transform></ds:Transforms>`
    + `<ds:DigestMethod Algorithm="${SHA256}"></ds:DigestMethod><ds:DigestValue>${b64sha(signedProps)}</ds:DigestValue></ds:Reference>`
    + '</ds:SignedInfo>';
  // XML-DSig ECDSA signatures are r||s, not DER
  const signature = createSign('sha256').update(signedInfo).sign({ key, dsaEncoding: 'ieee-p1363' }).toString('base64');
  return '<?xml version="1.0" encoding="utf-8"?>'
    + `<AuthTokenRequest xmlns="${NS_AUTH}">${body}`
    + `<ds:Signature ${ds} Id="Signature">${signedInfo}<ds:SignatureValue>${signature}</ds:SignatureValue>`
    + `<ds:KeyInfo><ds:X509Data><ds:X509Certificate>${cert.der.toString('base64')}</ds:X509Certificate></ds:X509Data></ds:KeyInfo>`
    + `<ds:Object><xades:QualifyingProperties xmlns:xades="${NS_XADES}" Target="#Signature">${signedProps}</xades:QualifyingProperties></ds:Object>`
    + '</ds:Signature></AuthTokenRequest>';
}

export async function createTestToken(nip: string, companyName: string, client = new KsefClient('test')): Promise<{ token: string; referenceNumber: string }> {
  if (client.env !== 'test') throw new KsefError(400, 'Test tokens can only be made on the KSeF TEST environment.', { retryable: false });
  const { privateKey } = generateKeyPairSync('ec', { namedCurve: 'prime256v1' });
  const cert = sealCertificate(nip, (companyName || 'Firma testowa').replace(/[,=+<>#;"\\]/g, ' ').trim().slice(0, 60) || 'Firma testowa', privateKey);
  const { body: challenge } = await client.call<any>('POST', '/auth/challenge', { bearer: null });
  const xml = signAuthRequest(challenge.challenge, nip, privateKey, cert);
  const { body: init } = await client.call<any>('POST', '/auth/xades-signature?verifyCertificateChain=false', { bearer: null, xml });
  await client.finishAuth(init);
  const { body } = await client.call<any>('POST', '/tokens', {
    body: { permissions: ['InvoiceWrite', 'InvoiceRead'], description: 'Get-ly ERP (test environment)' }
  });
  // The token works once KSeF has activated it, usually within seconds
  for (let i = 0; i < 15; i++) {
    const { body: t } = await client.call<any>('GET', `/tokens/${encodeURIComponent(body.referenceNumber)}`);
    if (t?.status === 'Active') break;
    if (t?.status === 'Failed' || t?.status === 'Revoked') throw new KsefError(502, 'KSeF couldn’t activate the test token. Try again.', { retryable: true });
    await new Promise((r) => setTimeout(r, 1000));
  }
  return { token: body.token, referenceNumber: body.referenceNumber };
}
