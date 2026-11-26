import { constants, createCipheriv, createDecipheriv, publicEncrypt, randomBytes } from 'crypto';

// The encryption the NIC e-invoice (IRP) and e-way bill APIs use:
//  - at sign-in the client makes a random 32-byte app key; the sign-in JSON (with the app key in it,
//    base64) is base64-encoded and RSA-encrypted (PKCS#1 v1.5) with the IRP's public key
//  - the IRP answers with an auth token and a session key (SEK) that is AES-256-ECB encrypted with
//    the app key; once decrypted, the SEK encrypts every request payload and decrypts every answer
//  - AES is always 256-bit ECB with PKCS#7 padding, and everything travels as base64
// Server only.

export const newAppKey = (): Buffer => randomBytes(32);

export function rsaEncrypt(publicKeyPem: string, data: Buffer): string {
  return publicEncrypt({ key: normalisePem(publicKeyPem), padding: constants.RSA_PKCS1_PADDING }, data).toString('base64');
}

export function aesEncrypt(key: Buffer, data: Buffer): string {
  if (key.length !== 32) throw new Error('AES key must be 32 bytes');
  const c = createCipheriv('aes-256-ecb', key, null);
  return Buffer.concat([c.update(data), c.final()]).toString('base64');
}

export function aesDecrypt(key: Buffer, base64: string): Buffer {
  if (key.length !== 32) throw new Error('AES key must be 32 bytes');
  const d = createDecipheriv('aes-256-ecb', key, null);
  return Buffer.concat([d.update(Buffer.from(base64, 'base64')), d.final()]);
}

// The sign-in body: {"Data": RSA(base64(JSON))}
export function authBody(publicKeyPem: string, userName: string, password: string, appKey: Buffer, forceRefresh = true): { Data: string } {
  const json = JSON.stringify({ UserName: userName, Password: password, AppKey: appKey.toString('base64'), ForceRefreshAccessToken: forceRefresh });
  return { Data: rsaEncrypt(publicKeyPem, Buffer.from(Buffer.from(json, 'utf8').toString('base64'), 'utf8')) };
}

// The SEK comes back AES-encrypted with the app key
export const decryptSek = (appKey: Buffer, sekBase64: string): Buffer => aesDecrypt(appKey, sekBase64);

// A request payload: {"Data": AES(SEK, JSON bytes)}
export const encryptPayload = (sek: Buffer, payload: unknown): { Data: string } =>
  ({ Data: aesEncrypt(sek, Buffer.from(JSON.stringify(payload), 'utf8')) });

// An answer's Data field: AES(SEK) of the JSON (some answers wrap it once more in base64)
export function decryptData<T = any>(sek: Buffer, data: string): T {
  const text = aesDecrypt(sek, data).toString('utf8').trim();
  if (text.startsWith('{') || text.startsWith('[')) return JSON.parse(text);
  return JSON.parse(Buffer.from(text, 'base64').toString('utf8'));
}

// Accept a public key pasted as a PEM, or as the bare base64 body from the portal's download
export function normalisePem(raw: string): string {
  const text = String(raw || '').trim();
  if (text.includes('-----BEGIN')) return text;
  const body = text.replace(/\s+/g, '');
  if (!/^[A-Za-z0-9+/=]+$/.test(body) || body.length < 200) throw new Error('That isn’t a public key');
  return `-----BEGIN PUBLIC KEY-----\n${body.match(/.{1,64}/g)!.join('\n')}\n-----END PUBLIC KEY-----\n`;
}

// Reads a JWT (the signed invoice and signed QR code from the IRP) without checking its signature
export function jwtPayload<T = any>(jwt: string | null | undefined): T | null {
  if (!jwt) return null;
  const part = String(jwt).split('.')[1];
  if (!part) return null;
  try {
    return JSON.parse(Buffer.from(part.replace(/-/g, '+').replace(/_/g, '/'), 'base64').toString('utf8'));
  } catch {
    return null;
  }
}
