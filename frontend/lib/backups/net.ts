// Server only. How the backup worker reaches storage a company typed in. Every outside host is looked up once, checked to be
// public, and connected to by that address, so a name can't point at our own network. Redirects are never followed.
import http from 'http';
import https from 'https';
import { createReadStream } from 'fs';
import { pipeline } from 'stream/promises';
import type { Writable } from 'stream';
import { publicHost } from '../publicAddress';
import { RouteError } from '../serverDb';

// For on-premises servers with storage on their own network, and for tests. Never on Vercel.
const privateAllowed = () => process.env.BACKUPS_ALLOW_PRIVATE_HOSTS === '1' && !process.env.VERCEL;
const IDLE_MS = 45000;

export async function hostAddress(host: string): Promise<{ address: string; family: number }> {
  if (!privateAllowed()) return publicHost(host);
  const { lookup } = await import('dns/promises');
  return lookup(host.replace(/^\[|\]$/g, ''), { family: 4 });
}

export type Sent = { status: number; text: string };
type Options = { method: string; headers?: Record<string, string>; file?: string; size?: number; body?: string; out?: Writable; own?: boolean };

// `own` is for our own storage address, which comes from this server's settings and not from a company
export async function send(address: string, o: Options): Promise<Sent> {
  const url = new URL(address);
  if (url.protocol !== 'https:' && !o.own && !privateAllowed()) throw new RouteError('Use an address that starts with https');
  const to = o.own ? null : await hostAddress(url.hostname);
  const lookup = to ? (_h: string, opts: any, cb: any) => (opts?.all ? cb(null, [to]) : cb(null, to.address, to.family)) : undefined;
  const headers: Record<string, string> = { ...o.headers };
  if (o.file) headers['content-length'] = String(o.size ?? 0);
  else if (o.body !== undefined) headers['content-length'] = String(Buffer.byteLength(o.body));
  const client = url.protocol === 'https:' ? https : http;
  return new Promise<Sent>((resolve, reject) => {
    const req = client.request(url, { method: o.method, headers, lookup, timeout: IDLE_MS } as https.RequestOptions, async (res) => {
      try {
        const status = res.statusCode || 0;
        if (o.out && status >= 200 && status < 300) { await pipeline(res, o.out); return resolve({ status, text: '' }); }
        let text = '';
        for await (const part of res) if (text.length < 4000) text += part;
        resolve({ status, text });
      } catch (err) { reject(err); }
    });
    req.on('timeout', () => req.destroy(Object.assign(new Error('timeout'), { code: 'ETIMEDOUT' })));
    req.on('error', reject);
    if (o.file) pipeline(createReadStream(o.file), req).catch(reject);
    else req.end(o.body);
  });
}

export const folderOf = (config: Record<string, unknown>) => String(config.folder || '').split('/').map((x) => x.trim()).filter((x) => x && x !== '.' && x !== '..');

const BY_CODE: Record<string, string> = {
  ENOTFOUND: 'That server name doesn’t exist', EAI_AGAIN: 'That server name couldn’t be looked up', ECONNREFUSED: 'The server refused the connection. Check the port.',
  ETIMEDOUT: 'The server didn’t answer in time', ECONNRESET: 'The server closed the connection', EHOSTUNREACH: 'The server couldn’t be reached',
  CERT_HAS_EXPIRED: 'The server’s security certificate has run out', DEPTH_ZERO_SELF_SIGNED_CERT: 'The server’s security certificate isn’t from a known issuer',
  SELF_SIGNED_CERT_IN_CHAIN: 'The server’s security certificate isn’t from a known issuer', ERR_TLS_CERT_ALTNAME_INVALID: 'The server’s security certificate is for another name',
  UNABLE_TO_VERIFY_LEAF_SIGNATURE: 'The server’s security certificate can’t be checked', ENOSPC: 'There wasn’t enough room to put the backup together',
};

export const statusProblem = (status: number) => {
  if (status === 401 || status === 403) return 'The server refused that sign-in, or it isn’t allowed to save there';
  if (status === 404 || status === 409) return 'That folder or bucket wasn’t found';
  if (status === 413 || status === 507) return 'There isn’t enough room on that storage';
  if (status >= 300 && status < 400) return 'That address sends us somewhere else. Use the final address.';
  return `The server answered with an error (${status})`;
};

// A plain reason for a person. Server replies are never passed on as they are: they can hold names and paths.
export function explain(err: any): string {
  if (err instanceof RouteError) return err.message;
  const code = String(err?.code ?? '');
  if (BY_CODE[code]) return BY_CODE[code];
  if (err?.level === 'client-authentication' || code === '530') return 'The server refused that user name, password or key';
  if (code === '550' || code === '553' || code === '2' || code === '3') return 'The server wouldn’t open that folder. Check it exists and that this user may save there.';
  if (code === '552' || code === '452') return 'There isn’t enough room on that storage';
  if (err?.level === 'client-timeout') return BY_CODE.ETIMEDOUT;
  if (/private key|passphrase/i.test(String(err?.message))) return 'That key couldn’t be read. Paste the whole private key, without a passphrase.';
  return 'Something went wrong while talking to that storage';
}
