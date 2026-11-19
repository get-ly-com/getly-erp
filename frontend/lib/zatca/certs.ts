import { createPrivateKey, createPublicKey, createSign, generateKeyPairSync, randomBytes, X509Certificate } from 'crypto';
import { bits, ctx, int, octets, oid, parse, printable, seq, set, utcTime, utf8 } from './der';

// Keys, certificate signing request (CSR) and certificate reading for ZATCA Phase 2 onboarding.
// Source: ZATCA "E-Invoice Security Features Implementation Standards" v1.2 (2023-05-19),
// section 2.2 "Cryptographic Stamp identifiers" and Table 1 "CSR Subject field content or RDNs":
//   subject   C (ISO 3166 alpha-2), OU (branch name, or the 10-digit TIN for VAT groups),
//             O (taxpayer name), CN (unique name of the solution unit)
//   SAN dirName  SN 2.5.4.4 "1-<provider>|2-<model or version>|3-<serial>",
//             UID 0.9.2342.19200300.100.1.1 VAT number (15 digits, starts and ends with 3),
//             title 2.5.4.12 invoice types as 4 digits mapped to TSCZ (1100 = standard and simplified),
//             registeredAddress 2.5.4.26 branch location (short national address), businessCategory 2.5.4.15 industry
//   certificateTemplateName extension 1.3.6.1.4.1.311.20.2: TSTZATCA-Code-Signing (developer portal),
//             PREZATCA-Code-Signing (simulation), ZATCA-Code-Signing (production), as in the ZATCA SDK csr config.
// Keys are ECDSA on secp256k1 with SHA-256, as the Fatoora portal and SDK expect.
// Server only.

export type Environment = 'developer' | 'simulation' | 'production';

export const TEMPLATE_NAME: Record<Environment, string> = {
  developer: 'TSTZATCA-Code-Signing',
  simulation: 'PREZATCA-Code-Signing',
  production: 'ZATCA-Code-Signing'
};

const ECDSA_SHA256 = '1.2.840.10045.4.3.2';

export function newKeyPair(): { privatePem: string; publicDer: Buffer } {
  const { privateKey, publicKey } = generateKeyPairSync('ec', { namedCurve: 'secp256k1' });
  return {
    privatePem: privateKey.export({ type: 'sec1', format: 'pem' }).toString(),
    publicDer: publicKey.export({ type: 'spki', format: 'der' }) as Buffer
  };
}

export const publicKeyOf = (privatePem: string): Buffer =>
  createPublicKey(createPrivateKey(privatePem)).export({ type: 'spki', format: 'der' }) as Buffer;

const rdn = (type: string, value: Buffer) => set(seq(oid(type), value));

export type CsrInput = {
  environment: Environment;
  commonName: string;        // solution unit name, e.g. "Get-ly-<company>"
  serial: string;            // "1-Get-ly|2-1.0|3-<uuid>"
  organization: string;      // taxpayer name
  organizationUnit: string;  // branch name
  vatNumber: string;
  invoiceTypes: string;      // "1100"
  location: string;          // registeredAddress
  industry: string;          // businessCategory
};

export function buildCsr(input: CsrInput, privatePem: string): string {
  const subject = seq(
    rdn('2.5.4.6', printable('SA')),
    rdn('2.5.4.11', utf8(input.organizationUnit)),
    rdn('2.5.4.10', utf8(input.organization)),
    rdn('2.5.4.3', utf8(input.commonName))
  );
  const dirName = seq(
    rdn('2.5.4.4', utf8(input.serial)),
    rdn('0.9.2342.19200300.100.1.1', utf8(input.vatNumber)),
    rdn('2.5.4.12', utf8(input.invoiceTypes)),
    rdn('2.5.4.26', utf8(input.location)),
    rdn('2.5.4.15', utf8(input.industry))
  );
  const extensions = seq(
    seq(oid('1.3.6.1.4.1.311.20.2'), octets(printable(TEMPLATE_NAME[input.environment]))),
    seq(oid('2.5.29.17'), octets(seq(ctx(4, dirName))))
  );
  const attributes = ctx(0, seq(oid('1.2.840.113549.1.9.14'), set(extensions)));
  const info = seq(int(0), subject, publicKeyOf(privatePem), attributes);
  const signature = createSign('sha256').update(info).sign(privatePem);
  const csr = seq(info, seq(oid(ECDSA_SHA256)), bits(signature));
  return pem('CERTIFICATE REQUEST', csr);
}

export const pem = (label: string, der: Buffer) =>
  `-----BEGIN ${label}-----\n${der.toString('base64').replace(/(.{64})/g, '$1\n').replace(/\n$/, '')}\n-----END ${label}-----\n`;

// A certificate for the demo company only, made and signed here so the demo can show a real signed
// XML and QR without ever contacting ZATCA. It says so in its issuer name. Never used for a real company.
export function demoCertificate(privatePem: string, commonName: string): string {
  const name = seq(rdn('2.5.4.3', utf8(commonName)), rdn('2.5.4.10', utf8('Get-ly demo, not issued by ZATCA')));
  const issuer = seq(rdn('2.5.4.3', utf8('Get-ly demo CA, not ZATCA')));
  const now = new Date();
  const tbs = seq(
    ctx(0, int(2)),
    int(Buffer.concat([Buffer.from([0x01]), randomBytes(8)])),
    seq(oid(ECDSA_SHA256)),
    issuer,
    seq(utcTime(new Date(now.getTime() - 86400000)), utcTime(new Date(now.getTime() + 5 * 365 * 86400000))),
    name,
    publicKeyOf(privatePem)
  );
  const signature = createSign('sha256').update(tbs).sign(privatePem);
  return seq(tbs, seq(oid(ECDSA_SHA256)), bits(signature)).toString('base64');
}

export type CertInfo = {
  base64: string;           // base64 DER, as it goes in ds:X509Certificate
  issuer: string;           // "CN=..., DC=..." as ZATCA's validator writes it
  serial: string;           // decimal
  publicKey: Buffer;        // SubjectPublicKeyInfo DER (QR tag 8)
  signature: Buffer;        // the CA's signature over the certificate (QR tag 9)
  notAfter: string | null;
};

// ZATCA's binarySecurityToken is the base64 of the base64 certificate text
export const certFromToken = (token: string) => Buffer.from(token, 'base64').toString('utf8').trim();

export function certInfo(certBase64: string): CertInfo {
  const der = Buffer.from(certBase64, 'base64');
  const x509 = new X509Certificate(der);
  const root = parse(der);
  const sigBits = root.children![2].value;
  return {
    base64: certBase64,
    issuer: x509.issuer.split('\n').reverse().join(', '),
    serial: BigInt(`0x${x509.serialNumber}`).toString(10),
    publicKey: x509.publicKey.export({ type: 'spki', format: 'der' }) as Buffer,
    signature: sigBits.subarray(1),
    notAfter: x509.validTo ? new Date(x509.validTo).toISOString() : null
  };
}
