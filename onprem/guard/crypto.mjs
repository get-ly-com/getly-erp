// Get-ly on-premises guard: shared crypto. Node built-ins only, so the customer box needs nothing installed.
import { createHash, createPrivateKey, createPublicKey, diffieHellman, generateKeyPairSync, hkdfSync, randomBytes, sign, verify, createCipheriv, createDecipheriv } from 'node:crypto';

export const sha256 = (buf) => createHash('sha256').update(buf).digest('hex');

// Stable JSON so a signature over an object never depends on key order
export const canonical = (v) => {
  if (v === null || typeof v !== 'object') return JSON.stringify(v);
  if (Array.isArray(v)) return '[' + v.map(canonical).join(',') + ']';
  return '{' + Object.keys(v).sort().filter((k) => v[k] !== undefined).map((k) => JSON.stringify(k) + ':' + canonical(v[k])).join(',') + '}';
};

export const newSigningPair = () => {
  const { publicKey, privateKey } = generateKeyPairSync('ed25519');
  return { pub: publicKey.export({ type: 'spki', format: 'pem' }), priv: privateKey.export({ type: 'pkcs8', format: 'pem' }) };
};
export const newWrapPair = () => {
  const { publicKey, privateKey } = generateKeyPairSync('x25519');
  return { pub: publicKey.export({ type: 'spki', format: 'pem' }), priv: privateKey.export({ type: 'pkcs8', format: 'pem' }), privateKey, publicKey };
};

export const signObj = (obj, privPem) => sign(null, Buffer.from(canonical(obj)), createPrivateKey(privPem)).toString('base64');
export const verifyObj = (obj, sig, pubPem) => {
  try { return verify(null, Buffer.from(canonical(obj)), createPublicKey(pubPem), Buffer.from(String(sig), 'base64')); } catch { return false; }
};

export const aesEncrypt = (key, plain, aad = '') => {
  const iv = randomBytes(12);
  const c = createCipheriv('aes-256-gcm', key, iv);
  if (aad) c.setAAD(Buffer.from(aad));
  const body = Buffer.concat([c.update(plain), c.final()]);
  return Buffer.concat([iv, c.getAuthTag(), body]);
};
export const aesDecrypt = (key, blob, aad = '') => {
  const d = createDecipheriv('aes-256-gcm', key, blob.subarray(0, 12));
  if (aad) d.setAAD(Buffer.from(aad));
  d.setAuthTag(blob.subarray(12, 28));
  return Buffer.concat([d.update(blob.subarray(28)), d.final()]);
};

// Seal a secret to an X25519 public key: fresh key pair, shared secret, HKDF, AES-256-GCM
export const sealTo = (recipientPubPem, secret, label) => {
  const eph = generateKeyPairSync('x25519');
  const shared = diffieHellman({ privateKey: eph.privateKey, publicKey: createPublicKey(recipientPubPem) });
  const key = Buffer.from(hkdfSync('sha256', shared, Buffer.alloc(0), label, 32));
  const out = { eph: eph.publicKey.export({ type: 'spki', format: 'pem' }), box: aesEncrypt(key, secret, label).toString('base64') };
  key.fill(0); shared.fill(0);
  return out;
};
export const openSealed = (recipientPriv, sealed, label) => {
  const priv = typeof recipientPriv === 'string' ? createPrivateKey(recipientPriv) : recipientPriv;
  const shared = diffieHellman({ privateKey: priv, publicKey: createPublicKey(sealed.eph) });
  const key = Buffer.from(hkdfSync('sha256', shared, Buffer.alloc(0), label, 32));
  try { return aesDecrypt(key, Buffer.from(sealed.box, 'base64'), label); } finally { key.fill(0); shared.fill(0); }
};

export const LABEL_RELEASE = 'getly-guard/code-key/release';
export const LABEL_BOOT = 'getly-guard/code-key/boot';

// 64 bytes the CPU puts inside its signed report: ties the report to one check-in and its one-boot key
export const checkinBinding = (o) => createHash('sha512').update(canonical(o)).digest();
