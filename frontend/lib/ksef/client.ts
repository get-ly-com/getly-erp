import { createCipheriv, createHash, constants, publicEncrypt, randomBytes, X509Certificate } from 'crypto';
import { FA3_FORM } from './fa3';

// A small client for the KSeF 2.0 API (Poland's national e-invoice system), enough to send invoices
// one by one in an interactive ("online") session and read back the KSeF number and the UPO receipt.
// Source: the official OpenAPI spec (https://api-test.ksef.mf.gov.pl/docs/v2/openapi.json) and the
// integrator guide github.com/CIRFMF/ksef-docs (uwierzytelnianie.md, sesja-interaktywna.md,
// bezpieczenstwo/klucze-publiczne-do-szyfrowania.md, srodowiska.md):
//   1  POST /auth/challenge                    -> challenge, timestampMs
//   2  POST /auth/ksef-token                   encryptedToken = RSA-OAEP(SHA-256) of "token|timestampMs"
//                                              with the Ministry's KsefTokenEncryption key, base64
//   3  GET  /auth/{ref} (Bearer authToken)     poll until status.code 200
//   4  POST /auth/token/redeem                 -> accessToken (JWT, minutes) + refreshToken
//   5  POST /sessions/online                   formCode FA (3) / 1-0E / FA, an AES-256 key encrypted
//                                              with the SymmetricKeyEncryption key (RSA-OAEP SHA-256) + IV
//   6  POST /sessions/online/{ref}/invoices    AES-256-CBC/PKCS#7 invoice, SHA-256 of plain and encrypted
//   7  GET  /sessions/{ref}/invoices/{invRef}  poll: 100/150 in progress, 200 accepted (ksefNumber), 4xx rejected
//   8  POST /sessions/online/{ref}/close       starts the collective UPO
//   9  GET  /sessions/{ref}/invoices/ksef/{ksefNumber}/upo  the UPO (official receipt) as XML
// Server only. Tokens never leave the server.

export type KsefEnvironment = 'test' | 'demo' | 'production';

export const KSEF_BASE: Record<KsefEnvironment, string> = {
  test: 'https://api-test.ksef.mf.gov.pl/v2',
  demo: 'https://api-demo.ksef.mf.gov.pl/v2',
  production: 'https://api.ksef.mf.gov.pl/v2'
};

export class KsefError extends Error {
  status: number;
  code: number | null;
  details: string[];
  retryable: boolean;
  constructor(status: number, message: string, opts: { code?: number | null; details?: string[]; retryable?: boolean } = {}) {
    super(message);
    this.status = status;
    this.code = opts.code ?? null;
    this.details = opts.details || [];
    this.retryable = opts.retryable ?? (status === 0 || status === 429 || status >= 500);
  }
}

const sleep = (ms: number) => new Promise((r) => setTimeout(r, ms));
const sha256b64 = (b: Buffer) => createHash('sha256').update(b).digest('base64');

// KSeF error bodies: { exception: { exceptionDetailList: [{ exceptionCode, exceptionDescription, details }] } }
// or { status: { code, description, details } } or a problem+json { title, detail }
function readError(body: any): { code: number | null; message: string; details: string[] } {
  const list = body?.exception?.exceptionDetailList;
  if (Array.isArray(list) && list.length) {
    return { code: Number(list[0].exceptionCode) || null, message: String(list[0].exceptionDescription || 'KSeF refused the request'), details: list.flatMap((x: any) => x.details || []).map(String) };
  }
  if (body?.status?.description) return { code: Number(body.status.code) || null, message: String(body.status.description), details: (body.status.details || []).map(String) };
  if (body?.title || body?.detail) return { code: Number(body.status) || null, message: String(body.detail || body.title), details: [] };
  return { code: null, message: typeof body === 'string' && body ? body.slice(0, 300) : 'KSeF refused the request', details: [] };
}

export class KsefClient {
  readonly env: KsefEnvironment;
  readonly base: string;
  private keys: { token?: string; symmetric?: string; tokenKeyId?: string; symmetricKeyId?: string } = {};
  accessToken: string | null = null;

  constructor(env: KsefEnvironment) {
    this.env = env;
    this.base = KSEF_BASE[env];
  }

  async call<T = any>(method: string, path: string, opts: { body?: unknown; bearer?: string | null; xml?: string; accept?: string; timeout?: number } = {}): Promise<{ status: number; body: T; text: string }> {
    const headers: Record<string, string> = { Accept: opts.accept || 'application/json' };
    let body: string | undefined;
    if (opts.xml !== undefined) { headers['Content-Type'] = 'application/xml'; body = opts.xml; }
    else if (opts.body !== undefined) { headers['Content-Type'] = 'application/json'; body = JSON.stringify(opts.body); }
    const bearer = opts.bearer === undefined ? this.accessToken : opts.bearer;
    if (bearer) headers.Authorization = `Bearer ${bearer}`;
    let res: Response;
    try {
      res = await fetch(this.base + path, { method, headers, body, signal: AbortSignal.timeout(opts.timeout || 20000) });
    } catch (err: any) {
      throw new KsefError(0, `KSeF couldn’t be reached (${err?.name === 'TimeoutError' ? 'it took too long to answer' : err?.message || 'network problem'})`);
    }
    const text = await res.text();
    let parsed: any = text;
    if ((res.headers.get('content-type') || '').includes('json') && text) {
      try { parsed = JSON.parse(text); } catch { /* keep the text */ }
    }
    if (!res.ok) {
      const e = readError(parsed);
      throw new KsefError(res.status, e.message, { code: e.code, details: e.details });
    }
    return { status: res.status, body: parsed as T, text };
  }

  // The Ministry's public keys: one for encrypting KSeF tokens, one for the session's AES key
  async loadKeys() {
    if (this.keys.token && this.keys.symmetric) return;
    const { body } = await this.call<any[]>('GET', '/security/public-key-certificates', { bearer: null });
    const now = Date.now();
    const pick = (usage: string) => (body || [])
      .filter((c) => (c.usage || []).includes(usage) && Date.parse(c.validFrom) <= now && Date.parse(c.validTo) > now)
      .sort((a, b) => Date.parse(b.validFrom) - Date.parse(a.validFrom))[0];
    const t = pick('KsefTokenEncryption');
    const s = pick('SymmetricKeyEncryption');
    if (!t || !s) throw new KsefError(502, 'KSeF didn’t publish its encryption keys. Try again in a few minutes.', { retryable: true });
    this.keys = { token: t.certificate, symmetric: s.certificate, tokenKeyId: t.publicKeyId, symmetricKeyId: s.publicKeyId };
  }

  private rsaOaep(certBase64: string, data: Buffer): Buffer {
    const key = new X509Certificate(Buffer.from(certBase64, 'base64')).publicKey;
    return publicEncrypt({ key, padding: constants.RSA_PKCS1_OAEP_PADDING, oaepHash: 'sha256' }, data);
  }

  // Waits for an authentication operation (token or XAdES) and swaps it for an access token
  async finishAuth(init: { referenceNumber: string; authenticationToken: { token: string } }): Promise<{ accessToken: string; refreshToken: string }> {
    const authToken = init.authenticationToken.token;
    for (let i = 0; i < 20; i++) {
      const { body } = await this.call<any>('GET', `/auth/${encodeURIComponent(init.referenceNumber)}`, { bearer: authToken });
      const code = Number(body?.status?.code);
      if (code === 200) break;
      if (code >= 400) {
        throw new KsefError(401, body?.status?.description || 'KSeF refused the sign-in', { code, details: (body?.status?.details || []).map(String), retryable: false });
      }
      if (i === 19) throw new KsefError(504, 'KSeF is still checking the sign-in. Try again in a minute.', { retryable: true });
      await sleep(i < 5 ? 600 : 1500);
    }
    const { body } = await this.call<any>('POST', '/auth/token/redeem', { bearer: authToken });
    this.accessToken = body.accessToken.token;
    return { accessToken: body.accessToken.token, refreshToken: body.refreshToken.token };
  }

  // Signs in for a company (its NIP) with a KSeF token
  async authenticateWithToken(nip: string, ksefToken: string) {
    await this.loadKeys();
    const { body: challenge } = await this.call<any>('POST', '/auth/challenge', { bearer: null });
    const encrypted = this.rsaOaep(this.keys.token!, Buffer.from(`${ksefToken}|${challenge.timestampMs}`, 'utf8'));
    const { body: init } = await this.call<any>('POST', '/auth/ksef-token', {
      bearer: null,
      body: { challenge: challenge.challenge, contextIdentifier: { type: 'Nip', value: nip }, encryptedToken: encrypted.toString('base64'), publicKeyId: this.keys.tokenKeyId }
    });
    return this.finishAuth(init);
  }

  // Opens an interactive session for FA(3) invoices. The AES key stays in memory for this send only.
  async openSession(): Promise<{ referenceNumber: string; validUntil: string; key: Buffer; iv: Buffer }> {
    await this.loadKeys();
    const key = randomBytes(32);
    const iv = randomBytes(16);
    const { body } = await this.call<any>('POST', '/sessions/online', {
      body: {
        formCode: FA3_FORM,
        encryption: { encryptedSymmetricKey: this.rsaOaep(this.keys.symmetric!, key).toString('base64'), initializationVector: iv.toString('base64'), publicKeyId: this.keys.symmetricKeyId }
      }
    });
    return { referenceNumber: body.referenceNumber, validUntil: body.validUntil, key, iv };
  }

  async sendInvoice(session: { referenceNumber: string; key: Buffer; iv: Buffer }, xml: string): Promise<{ referenceNumber: string; invoiceHash: string }> {
    const plain = Buffer.from(xml, 'utf8');
    const cipher = createCipheriv('aes-256-cbc', session.key, session.iv);
    const encrypted = Buffer.concat([cipher.update(plain), cipher.final()]);
    const invoiceHash = sha256b64(plain);
    const { body } = await this.call<any>('POST', `/sessions/online/${encodeURIComponent(session.referenceNumber)}/invoices`, {
      body: {
        invoiceHash, invoiceSize: plain.length,
        encryptedInvoiceHash: sha256b64(encrypted), encryptedInvoiceSize: encrypted.length,
        encryptedInvoiceContent: encrypted.toString('base64')
      }
    });
    return { referenceNumber: body.referenceNumber, invoiceHash };
  }

  async closeSession(sessionRef: string) {
    await this.call('POST', `/sessions/online/${encodeURIComponent(sessionRef)}/close`);
  }

  async invoiceStatus(sessionRef: string, invoiceRef: string): Promise<InvoiceStatus> {
    const { body } = await this.call<any>('GET', `/sessions/${encodeURIComponent(sessionRef)}/invoices/${encodeURIComponent(invoiceRef)}`);
    return {
      code: Number(body?.status?.code),
      description: String(body?.status?.description || ''),
      details: (body?.status?.details || []).map(String),
      ksefNumber: body?.ksefNumber || null,
      acquisitionDate: body?.acquisitionDate || null,
      upoDownloadUrl: body?.upoDownloadUrl || null,
      raw: body
    };
  }

  // Polls an invoice until KSeF has decided (or the time runs out, when it stays "processing")
  async waitForInvoice(sessionRef: string, invoiceRef: string, maxMs = 20000): Promise<InvoiceStatus> {
    const started = Date.now();
    let last: InvoiceStatus | null = null;
    for (let i = 0; Date.now() - started < maxMs; i++) {
      last = await this.invoiceStatus(sessionRef, invoiceRef);
      if (last.code >= 200) return last;
      await sleep(i < 4 ? 1000 : 2000);
    }
    return last!;
  }

  async invoiceUpo(sessionRef: string, ksefNumber: string): Promise<string> {
    const { text } = await this.call('GET', `/sessions/${encodeURIComponent(sessionRef)}/invoices/ksef/${encodeURIComponent(ksefNumber)}/upo`, { accept: 'application/xml' });
    return text;
  }
}

export type InvoiceStatus = { code: number; description: string; details: string[]; ksefNumber: string | null; acquisitionDate: string | null; upoDownloadUrl: string | null; raw: any };

// Plain-English wording for what KSeF says, so the user knows what to do next
export function plainKsef(err: { status?: number; code?: number | null; message?: string; details?: string[] }): string {
  const code = Number(err.code);
  const details = (err.details || []).join(' ');
  if (err.status === 0) return 'KSeF couldn’t be reached. It will be tried again automatically.';
  if (err.status === 429) return 'KSeF asked us to slow down. It will be tried again in a few minutes.';
  if ((err.status || 0) >= 500) return 'KSeF had a problem on its side. It will be tried again automatically.';
  if (code === 450) return `KSeF says the invoice doesn’t match the FA(3) format. ${details}`.trim();
  if (code === 440) return 'KSeF already has this invoice (same content). Check its status instead of sending it again.';
  if (code === 410) return 'The KSeF token has no permission to send invoices for this NIP. Create a token with “InvoiceWrite”.';
  if (code === 415) return 'KSeF says the token doesn’t allow sending invoices. Create a token with the “InvoiceWrite” permission.';
  if (err.status === 401 || err.status === 403) return `KSeF didn’t accept the sign-in. Check the token and that it belongs to this NIP. ${err.message || ''}`.trim();
  return [err.message, details].filter(Boolean).join(' ') || 'KSeF refused the invoice.';
}
