import { createDecipheriv, createHash, createHmac, createPrivateKey, pbkdf2Sync, timingSafeEqual, X509Certificate } from 'crypto';

// Reads an A1 digital certificate (.pfx / .p12, PKCS#12, RFC 7292) into the PEM private key and
// certificate that the signer and the mTLS client need. Node can't open PKCS#12 files itself, and
// many Brazilian A1 files still use the old PKCS#12 ciphers (3DES and 40-bit RC2) that OpenSSL 3
// only has in its legacy module, so this does it by hand:
//  - BER/DER, including the indefinite lengths and split octet strings that Windows exports use
//  - PBES2 (PBKDF2 + AES-CBC or 3DES), and the PKCS#12 PBE schemes (SHA-1 KDF + 3DES / RC2)
//  - the MAC check, which is how a wrong password is told apart from a broken file
// Server only. The file and its password are never stored; only the PEM output goes into Vault.

type Node = { tag: number; cls: number; constructed: boolean; num: number; value: Buffer; raw: Buffer; children: Node[] };

export class CertError extends Error {}

function readNode(buf: Buffer, pos: number): { node: Node; end: number } {
  if (pos + 2 > buf.length) throw new CertError('This file is cut short. Export the certificate again.');
  const first = buf[pos];
  let p = pos + 1;
  let num = first & 0x1f;
  if (num === 0x1f) { num = 0; let b; do { b = buf[p++]; num = (num << 7) | (b & 0x7f); } while (b & 0x80); }
  const constructed = !!(first & 0x20);
  let len = buf[p++];
  let indefinite = false;
  if (len === 0x80) indefinite = true;
  else if (len & 0x80) {
    const n = len & 0x7f;
    if (n > 4) throw new CertError('This file is not a certificate.');
    len = 0;
    for (let i = 0; i < n; i++) len = len * 256 + buf[p++];
  }
  const children: Node[] = [];
  let value: Buffer;
  let end: number;
  if (indefinite) {
    if (!constructed) throw new CertError('This file is not a certificate.');
    let q = p;
    while (!(buf[q] === 0 && buf[q + 1] === 0)) { const r = readNode(buf, q); children.push(r.node); q = r.end; if (q >= buf.length) throw new CertError('This file is cut short.'); }
    value = buf.subarray(p, q);
    end = q + 2;
  } else {
    end = p + len;
    if (end > buf.length) throw new CertError('This file is cut short. Export the certificate again.');
    value = buf.subarray(p, end);
    if (constructed) { let q = p; while (q < end) { const r = readNode(buf, q); children.push(r.node); q = r.end; } }
  }
  return { node: { tag: first, cls: first >> 6, constructed, num, value, raw: buf.subarray(pos, end), children }, end };
}

const parse = (buf: Buffer) => readNode(buf, 0).node;

// An OCTET STRING's bytes, joining the pieces of a constructed one
const octets = (n: Node): Buffer => (n.constructed ? Buffer.concat(n.children.map(octets)) : n.value);

function oid(n: Node): string {
  const v = n.value;
  const parts: number[] = [Math.floor(v[0] / 40), v[0] % 40];
  let acc = 0;
  for (let i = 1; i < v.length; i++) { acc = acc * 128 + (v[i] & 0x7f); if (!(v[i] & 0x80)) { parts.push(acc); acc = 0; } }
  return parts.join('.');
}

const int = (n: Node): number => { let x = 0; for (const b of n.value) x = x * 256 + b; return x; };

// ------------------------------------------------------------------ PKCS#12 key derivation (RFC 7292 B.2)
function bmpPassword(pw: string): Buffer {
  const out = Buffer.alloc((pw.length + 1) * 2);
  for (let i = 0; i < pw.length; i++) out.writeUInt16BE(pw.charCodeAt(i), i * 2);
  return out;
}

export function p12kdf(hash: 'sha1' | 'sha256', password: Buffer, salt: Buffer, id: number, iterations: number, size: number): Buffer {
  const u = hash === 'sha1' ? 20 : 32;
  const v = 64;
  const D = Buffer.alloc(v, id);
  const fill = (src: Buffer) => { if (!src.length) return Buffer.alloc(0); const n = v * Math.ceil(src.length / v); const out = Buffer.alloc(n); for (let i = 0; i < n; i++) out[i] = src[i % src.length]; return out; };
  let I = Buffer.concat([fill(salt), fill(password)]);
  const out: Buffer[] = [];
  let have = 0;
  while (have < size) {
    let A = createHash(hash).update(Buffer.concat([D, I])).digest();
    for (let i = 1; i < iterations; i++) A = createHash(hash).update(A).digest();
    out.push(A);
    have += u;
    if (have >= size) break;
    const B = fill(A).subarray(0, v);
    const next = Buffer.alloc(I.length);
    for (let j = 0; j < I.length; j += v) {
      let carry = 1;
      for (let k = v - 1; k >= 0; k--) { const s = I[j + k] + B[k] + carry; next[j + k] = s & 0xff; carry = s >> 8; }
    }
    I = next;
  }
  return Buffer.concat(out).subarray(0, size);
}

// ------------------------------------------------------------------ RC2 (RFC 2268), decrypt only
const PITABLE = Buffer.from(
  'd978f9c419ddb5ed28e9fd794aa0d89dc67e37832b76538e624c6488448bfba2179a59f587b34f1361456d8d09817d32' +
  'bd8f40eb86b77b0bf09521225c6b4e8254d66593ce60b21c7356c014a78cf1dc1275ca1f3bbee4d1423dd430a33cb626' +
  '6fbf0eda4669075727f21d9bbc944303f811c7f690ef3ee706c3d52fc8661ed708e8eade8052eef784aa72ac354d6a2a' +
  '961ad2715a1549744b9fd05e0418a4ecc2e0416e0f51cbcc2491af50a1f47039997c3a8523b8b47afc02365b25559731' +
  '2d5dfa98e38a92ae05df2910676cbac9d300e6cfe19ea82c6316013f58e289a90d38341bab33ffb0bb480c5fb9b1cd2e' +
  'c5f3db47e5a59c770aa62068fe7fc1ad', 'hex');

function rc2Keys(key: Buffer, bits: number): Uint16Array {
  const L = new Uint8Array(128);
  const T = key.length;
  for (let i = 0; i < T; i++) L[i] = key[i];
  for (let i = T; i < 128; i++) L[i] = PITABLE[(L[i - 1] + L[i - T]) & 255];
  const T8 = (bits + 7) >> 3;
  const TM = 255 % (1 << (8 + bits - 8 * T8));
  L[128 - T8] = PITABLE[L[128 - T8] & TM];
  for (let i = 127 - T8; i >= 0; i--) L[i] = PITABLE[L[i + 1] ^ L[i + T8]];
  const K = new Uint16Array(64);
  for (let i = 0; i < 64; i++) K[i] = L[2 * i] + 256 * L[2 * i + 1];
  return K;
}

function rc2DecryptBlock(K: Uint16Array, b: Buffer, off: number, out: Buffer) {
  const R = [b.readUInt16LE(off), b.readUInt16LE(off + 2), b.readUInt16LE(off + 4), b.readUInt16LE(off + 6)];
  const ror = (x: number, s: number) => ((x >> s) | (x << (16 - s))) & 0xffff;
  let j = 63;
  const mix = () => {
    R[3] = (ror(R[3], 5) - K[j--] - (R[2] & R[1]) - (~R[2] & R[0])) & 0xffff;
    R[2] = (ror(R[2], 3) - K[j--] - (R[1] & R[0]) - (~R[1] & R[3])) & 0xffff;
    R[1] = (ror(R[1], 2) - K[j--] - (R[0] & R[3]) - (~R[0] & R[2])) & 0xffff;
    R[0] = (ror(R[0], 1) - K[j--] - (R[3] & R[2]) - (~R[3] & R[1])) & 0xffff;
  };
  const mash = () => {
    R[3] = (R[3] - K[R[2] & 63]) & 0xffff;
    R[2] = (R[2] - K[R[1] & 63]) & 0xffff;
    R[1] = (R[1] - K[R[0] & 63]) & 0xffff;
    R[0] = (R[0] - K[R[3] & 63]) & 0xffff;
  };
  for (let i = 0; i < 5; i++) mix();
  mash();
  for (let i = 0; i < 6; i++) mix();
  mash();
  for (let i = 0; i < 5; i++) mix();
  R.forEach((w, i) => out.writeUInt16LE(w, i * 2));
}

export function rc2CbcDecrypt(key: Buffer, bits: number, iv: Buffer, data: Buffer): Buffer {
  if (data.length % 8) throw new CertError('The certificate file is damaged.');
  const K = rc2Keys(key, bits);
  const out = Buffer.alloc(data.length);
  let prev = iv;
  for (let i = 0; i < data.length; i += 8) {
    rc2DecryptBlock(K, data, i, out.subarray(i, i + 8) as Buffer);
    for (let k = 0; k < 8; k++) out[i + k] ^= prev[k];
    prev = data.subarray(i, i + 8);
  }
  return unpad(out);
}

function unpad(b: Buffer): Buffer {
  const n = b[b.length - 1];
  if (n < 1 || n > 16 || n > b.length) throw new CertError('WRONG_PASSWORD');
  for (let i = b.length - n; i < b.length; i++) if (b[i] !== n) throw new CertError('WRONG_PASSWORD');
  return b.subarray(0, b.length - n);
}

// ------------------------------------------------------------------ decryption by algorithm
const AES: Record<string, string> = { '2.16.840.1.101.3.4.1.2': 'aes-128-cbc', '2.16.840.1.101.3.4.1.22': 'aes-192-cbc', '2.16.840.1.101.3.4.1.42': 'aes-256-cbc', '1.2.840.113549.3.7': 'des-ede3-cbc' };
const PRF: Record<string, string> = { '1.2.840.113549.2.7': 'sha1', '1.2.840.113549.2.9': 'sha256', '1.2.840.113549.2.10': 'sha384', '1.2.840.113549.2.11': 'sha512' };

function decrypt(alg: Node, data: Buffer, password: string): Buffer {
  const id = oid(alg.children[0]);
  const params = alg.children[1];
  if (id === '1.2.840.113549.1.5.13') {          // PBES2
    const kdf = params.children[0];
    const enc = params.children[1];
    if (oid(kdf.children[0]) !== '1.2.840.113549.1.5.12') throw new CertError('This certificate uses a key format Get-ly can’t read yet. Export it again choosing AES-256 or 3DES.');
    const kp = kdf.children[1].children;
    const salt = octets(kp[0]);
    const iter = int(kp[1]);
    let prf = 'sha1';
    for (const c of kp.slice(2)) if (c.num === 16 && c.constructed) prf = PRF[oid(c.children[0])] || 'sha1';
    const cipher = AES[oid(enc.children[0])];
    if (!cipher) throw new CertError('This certificate uses a cipher Get-ly can’t read yet. Export it again choosing AES-256 or 3DES.');
    const keyLen = cipher.startsWith('aes-128') ? 16 : cipher.startsWith('aes-192') || cipher === 'des-ede3-cbc' ? 24 : 32;
    const key = pbkdf2Sync(Buffer.from(password, 'utf8'), salt, iter, keyLen, prf);
    try { const d = createDecipheriv(cipher, key, octets(enc.children[1])); return Buffer.concat([d.update(data), d.final()]); }
    catch { throw new CertError('WRONG_PASSWORD'); }
  }
  const pbe: Record<string, { cipher: string; key: number; iv: number }> = {
    '1.2.840.113549.1.12.1.3': { cipher: 'des-ede3-cbc', key: 24, iv: 8 },
    '1.2.840.113549.1.12.1.4': { cipher: 'des-ede-cbc', key: 16, iv: 8 },
    '1.2.840.113549.1.12.1.5': { cipher: 'rc2-128', key: 16, iv: 8 },
    '1.2.840.113549.1.12.1.6': { cipher: 'rc2-40', key: 5, iv: 8 }
  };
  const p = pbe[id];
  if (!p) throw new CertError('This certificate uses an encryption Get-ly can’t read yet. Export it again choosing AES-256 or 3DES.');
  const salt = octets(params.children[0]);
  const iter = int(params.children[1]);
  const pw = bmpPassword(password);
  const key = p12kdf('sha1', pw, salt, 1, iter, p.key);
  const iv = p12kdf('sha1', pw, salt, 2, iter, p.iv);
  if (p.cipher.startsWith('rc2')) return rc2CbcDecrypt(key, p.key * 8, iv, data);
  try { const d = createDecipheriv(p.cipher, key, iv); return Buffer.concat([d.update(data), d.final()]); }
  catch { throw new CertError('WRONG_PASSWORD'); }
}

// ------------------------------------------------------------------ the file
export type A1 = {
  keyPem: string; certPem: string; chainPem: string[];
  subject: string; issuer: string; serial: string; validFrom: string; validTo: string;
  cnpj: string | null; cpf: string | null; icpBrasil: boolean;
};

const pemOf = (label: string, der: Buffer) => `-----BEGIN ${label}-----\n${der.toString('base64').replace(/(.{64})/g, '$1\n').replace(/\n$/, '')}\n-----END ${label}-----\n`;

export function readPfx(pfx: Buffer, password: string): A1 {
  let root: Node;
  try { root = parse(pfx); } catch { throw new CertError('This file is not a .pfx or .p12 certificate.'); }
  if (root.children.length < 2 || int(root.children[0]) !== 3) throw new CertError('This file is not a .pfx or .p12 certificate.');
  const authSafe = root.children[1];
  if (oid(authSafe.children[0]) !== '1.2.840.113549.1.7.1') throw new CertError('This certificate is protected with a public key, not a password. Export it again with a password.');
  const content = octets(authSafe.children[1].children[0]);

  // MAC: tells a wrong password apart from a damaged file
  const mac = root.children[2];
  if (mac) {
    const di = mac.children[0];
    const hashOid = oid(di.children[0].children[0]);
    const hash = hashOid === '1.3.14.3.2.26' ? 'sha1' : hashOid === '2.16.840.1.101.3.4.2.1' ? 'sha256' : null;
    if (hash) {
      const salt = octets(mac.children[1]);
      const iter = mac.children[2] ? int(mac.children[2]) : 1;
      const key = p12kdf(hash, bmpPassword(password), salt, 3, iter, hash === 'sha1' ? 20 : 32);
      const got = createHmac(hash, key).update(content).digest();
      const want = octets(di.children[1]);
      if (got.length !== want.length || !timingSafeEqual(got, want)) throw new CertError('The password is wrong for this certificate.');
    }
  }

  const keys: { key: Buffer; id: string | null }[] = [];
  const certs: { der: Buffer; id: string | null }[] = [];
  const bagsOf = (safeContents: Buffer) => {
    for (const bag of parse(safeContents).children) {
      const type = oid(bag.children[0]);
      const value = bag.children[1].children[0];
      let localId: string | null = null;
      const attrs = bag.children[2];
      if (attrs) for (const a of attrs.children) if (oid(a.children[0]) === '1.2.840.113549.1.9.21') localId = octets(a.children[1].children[0]).toString('hex');
      if (type === '1.2.840.113549.1.12.10.1.1') keys.push({ key: value.raw, id: localId });
      else if (type === '1.2.840.113549.1.12.10.1.2') keys.push({ key: decrypt(value.children[0], octets(value.children[1]), password), id: localId });
      else if (type === '1.2.840.113549.1.12.10.1.3' && oid(value.children[0]) === '1.2.840.113549.1.9.22.1') certs.push({ der: octets(value.children[1].children[0]), id: localId });
    }
  };
  try {
    for (const ci of parse(content).children) {
      const type = oid(ci.children[0]);
      if (type === '1.2.840.113549.1.7.1') bagsOf(octets(ci.children[1].children[0]));
      else if (type === '1.2.840.113549.1.7.6') {
        const eci = ci.children[1].children[0].children[1];
        const enc = eci.children[2];
        bagsOf(decrypt(eci.children[1], octets(enc), password));
      }
    }
  } catch (err: any) {
    if (err instanceof CertError && err.message === 'WRONG_PASSWORD') throw new CertError('The password is wrong for this certificate.');
    if (err instanceof CertError) throw err;
    throw new CertError('This certificate file couldn’t be read. Export it again as .pfx with its private key.');
  }
  if (!keys.length) throw new CertError('This file has no private key in it. Export the certificate again with “include private key”.');
  if (!certs.length) throw new CertError('This file has no certificate in it.');

  const keyObj = createPrivateKey({ key: keys[0].key, format: 'der', type: 'pkcs8' });
  const pub = keyObj.export({ format: 'pem', type: 'pkcs8' }).toString();
  // The signing certificate is the one whose public key matches the private key
  let leaf = certs.find((c) => c.id && c.id === keys[0].id) || null;
  if (!leaf) leaf = certs.find((c) => { try { return new X509Certificate(c.der).checkPrivateKey(keyObj); } catch { return false; } }) || certs[0];
  const x = new X509Certificate(leaf.der);
  if (!x.checkPrivateKey(keyObj)) throw new CertError('The private key in this file doesn’t match its certificate.');
  const { cnpj, cpf } = icpIds(leaf.der, x.subject);
  return {
    keyPem: pub,
    certPem: pemOf('CERTIFICATE', leaf.der),
    chainPem: certs.filter((c) => c !== leaf).map((c) => pemOf('CERTIFICATE', c.der)),
    subject: x.subject.replace(/\n/g, ', '), issuer: x.issuer.replace(/\n/g, ', '), serial: x.serialNumber,
    validFrom: new Date(x.validFrom).toISOString(), validTo: new Date(x.validTo).toISOString(),
    cnpj, cpf, icpBrasil: /ICP-Brasil/i.test(x.issuer + x.subject)
  };
}

// ICP-Brasil puts the CNPJ in the subjectAltName otherName 2.16.76.1.3.3 and the holder's CPF in
// 2.16.76.1.3.1 (characters 9-19). The CN usually ends with ":<CNPJ>" too.
function icpIds(certDer: Buffer, subject: string): { cnpj: string | null; cpf: string | null } {
  let cnpj: string | null = null;
  let cpf: string | null = null;
  const hex = certDer.toString('hex');
  const find = (oidHex: string) => {
    const i = hex.indexOf(oidHex);
    if (i < 0) return null;
    const rest = certDer.subarray(i / 2 + oidHex.length / 2);
    const m = rest.subarray(0, 80).toString('latin1').match(/[0-9A-Z]{11,}/);
    return m ? m[0] : null;
  };
  const c = find('06056010010303');           // OID 2.16.76.1.3.3
  if (c) cnpj = c.slice(0, 14);
  const p = find('06056010010301');           // OID 2.16.76.1.3.1: birth date (8) + CPF (11) + ...
  if (p && p.length >= 19) cpf = p.slice(8, 19);
  if (!cnpj) { const m = subject.match(/CN=[^\n,]*:([0-9A-Z]{14})/); if (m) cnpj = m[1]; }
  return { cnpj, cpf };
}
