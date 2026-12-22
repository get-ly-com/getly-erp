// Encryption for secure messages (migration 8790). Runs in the browser only: the server never sees the text or, unless
// the company chose to email full links, the key.
//
//   link       /secure/<token>#<key>       the key is 32 random bytes; browsers don't send what follows '#'
//   secret     key, plus PBKDF2(password) when there is a password
//   AES key    HKDF(secret, salt, 'key')        scrambles the text with AES-256-GCM
//   proof      HKDF(key, salt, 'proof')         shown to the server to be handed the scrambled text; says nothing about the key
//   password   HKDF(secret, salt, 'password')   the same for the password, so a wrong one is caught before anything is handed over
//
// The text is padded to a multiple of 256 bytes first, so the stored size doesn't give away how long a password is.

export const MAX_TEXT = 10000;
export const MIN_PASSWORD = 8;
const PBKDF2_ROUNDS = 600000;
const BLOCK = 256;
const LABEL = 'erpjoy-secure-v1';

export type Sealed = { ciphertext: string; iv: string; salt: string; proof: string; password_proof?: string; has_password: boolean };

const utf8 = (text: string) => new TextEncoder().encode(text);

export function toB64(bytes: Uint8Array): string {
  let raw = '';
  for (let i = 0; i < bytes.length; i += 1) raw += String.fromCharCode(bytes[i]);
  return btoa(raw).replace(/\+/g, '-').replace(/\//g, '_').replace(/=+$/, '');
}

export function fromB64(text: string): Uint8Array<ArrayBuffer> {
  const raw = atob(text.replace(/-/g, '+').replace(/_/g, '/'));
  return Uint8Array.from(raw, (c) => c.charCodeAt(0));
}

export function pad(bytes: Uint8Array): Uint8Array<ArrayBuffer> {
  const out = new Uint8Array(Math.ceil((bytes.length + 4) / BLOCK) * BLOCK);
  new DataView(out.buffer).setUint32(0, bytes.length);
  out.set(bytes, 4);
  return out;
}

export function unpad(bytes: Uint8Array): Uint8Array {
  const length = new DataView(bytes.buffer, bytes.byteOffset, bytes.byteLength).getUint32(0);
  if (length > bytes.length - 4) throw new Error('Damaged message');
  return bytes.slice(4, 4 + length);
}

// The key from a link's '#...' part, or '' when it is missing or cut short
export const keyFromHash = (hash: string): string => {
  const key = hash.replace(/^#/, '');
  return /^[A-Za-z0-9_-]{43}$/.test(key) ? key : '';
};

async function passwordBits(password: string, salt: Uint8Array<ArrayBuffer>): Promise<Uint8Array> {
  const base = await crypto.subtle.importKey('raw', utf8(password.normalize('NFKC')), 'PBKDF2', false, ['deriveBits']);
  return new Uint8Array(await crypto.subtle.deriveBits({ name: 'PBKDF2', hash: 'SHA-256', salt, iterations: PBKDF2_ROUNDS }, base, 256));
}

type Derived = { aes: CryptoKey; proof: string; passwordProof?: string };

async function derive(key: string, saltText: string, password: string): Promise<Derived> {
  const salt = fromB64(saltText);
  const keyBytes = fromB64(key);
  const extra = password ? await passwordBits(password, salt) : new Uint8Array(0);
  const secret = new Uint8Array(keyBytes.length + extra.length);
  secret.set(keyBytes);
  secret.set(extra, keyBytes.length);
  const load = (bytes: Uint8Array<ArrayBuffer>) => crypto.subtle.importKey('raw', bytes, 'HKDF', false, ['deriveBits', 'deriveKey']);
  const hkdf = (use: string) => ({ name: 'HKDF', hash: 'SHA-256', salt, info: utf8(`${LABEL} ${use}`) });
  const bits = async (base: CryptoKey, use: string) => toB64(new Uint8Array(await crypto.subtle.deriveBits(hkdf(use), base, 256)));
  const keyOnly = await load(keyBytes);
  const both = await load(secret);
  const aes = await crypto.subtle.deriveKey(hkdf('key'), both, { name: 'AES-GCM', length: 256 }, false, ['encrypt', 'decrypt']);
  return { aes, proof: await bits(keyOnly, 'proof'), ...(password ? { passwordProof: await bits(both, 'password') } : {}) };
}

// A random value that stands for this browser while it reads one message
export const readerId = () => toB64(crypto.getRandomValues(new Uint8Array(16)));

export async function sealMessage(text: string, password = ''): Promise<{ sealed: Sealed; key: string }> {
  const key = toB64(crypto.getRandomValues(new Uint8Array(32)));
  const salt = toB64(crypto.getRandomValues(new Uint8Array(16)));
  const iv = crypto.getRandomValues(new Uint8Array(12));
  const { aes, proof, passwordProof } = await derive(key, salt, password);
  const out = await crypto.subtle.encrypt({ name: 'AES-GCM', iv, additionalData: utf8(LABEL) }, aes, pad(utf8(text)));
  return {
    key,
    sealed: { ciphertext: toB64(new Uint8Array(out)), iv: toB64(iv), salt, proof, has_password: Boolean(password), ...(passwordProof ? { password_proof: passwordProof } : {}) }
  };
}

// Works out the proofs, and gives back a function that unscrambles what the server returns for it
export async function openerFor(key: string, salt: string, password = '') {
  const { aes, proof, passwordProof } = await derive(key, salt, password);
  const open = async (ciphertext: string, iv: string): Promise<string> => {
    const out = await crypto.subtle.decrypt({ name: 'AES-GCM', iv: fromB64(iv), additionalData: utf8(LABEL) }, aes, fromB64(ciphertext));
    return new TextDecoder().decode(unpad(new Uint8Array(out)));
  };
  return { proof, passwordProof, open };
}
