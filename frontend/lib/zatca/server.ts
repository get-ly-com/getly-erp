import { createClient, SupabaseClient } from '@supabase/supabase-js';
import { timingSafeEqual } from 'crypto';
import type { NextApiRequest, NextApiResponse } from 'next';
import { readResult, retryable, submit, type ZatcaResult } from './api';
import type { Environment } from './certs';
import { serviceKey, type ServerService } from '../serverKeys';

// Shared plumbing for the e-invoicing API routes (pages/api/einvoice). Every database call goes
// through the einvoice.srv_* functions, which refuse to run without the server key, and which are
// called as the signed-in user so their role in the company is checked as well. The server key
// is SERVER_KEY_EINVOICE; its SHA-256 is in sysadmin.server_keys (migrations 3212, 3213). Private keys and CSID
// secrets come back from the database only to this server code and never go to the browser.
// Server only.

export class HttpError extends Error {
  status: number;
  constructor(status: number, message: string) { super(message); this.status = status; }
}

const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
export const isUuid = (v: unknown): v is string => typeof v === 'string' && UUID.test(v);

// The p_key for a service's database functions (lib/serverKeys). Throws 503 when none is set.
export function serverKey(service: ServerService = 'einvoice'): string {
  const key = serviceKey(service);
  if (!key) throw new HttpError(503, 'E-invoicing isn’t switched on for this server yet. An administrator needs to set SERVER_KEY_EINVOICE.');
  return key;
}

export const sameSecret = (a: string, b: string) => {
  const x = Buffer.from(a || '');
  const y = Buffer.from(b || '');
  return x.length > 0 && x.length === y.length && timingSafeEqual(x, y);
};

const base = () => {
  const url = process.env.NEXT_PUBLIC_SUPABASE_URL;
  const anon = process.env.NEXT_PUBLIC_SUPABASE_ANON_KEY;
  if (!url || !anon) throw new HttpError(503, 'The database connection isn’t configured on this server');
  return { url, anon };
};

// A client that acts as the person who called the route
export function userClient(req: NextApiRequest): SupabaseClient {
  const token = String(req.headers.authorization || '').replace(/^Bearer\s+/i, '');
  if (!token || token === 'undefined') throw new HttpError(401, 'Please sign in again');
  // Must be a person's own sign-in token. The public anon key is a valid token with no person in
  // it, and the srv_* functions skip the membership check when no one is signed in (that path is
  // for the retry queue only). The database checks the signature; this rules out the anon key.
  let claims: any = null;
  try { claims = JSON.parse(Buffer.from(token.split('.')[1] || '', 'base64url').toString()); } catch { claims = null; }
  if (!claims || claims.role !== 'authenticated' || !claims.sub) throw new HttpError(401, 'Please sign in again');
  const { url, anon } = base();
  return createClient(url, anon, { global: { headers: { Authorization: `Bearer ${token}` } }, auth: { persistSession: false, autoRefreshToken: false } });
}

// For routes that call an outside address before their first database call: checks the token with
// the auth server, so a made-up token is refused before anything is fetched.
export async function requireUser(req: NextApiRequest): Promise<SupabaseClient> {
  const db = userClient(req);
  const token = String(req.headers.authorization || '').replace(/^Bearer\s+/i, '');
  const { data, error } = await db.auth.getUser(token);
  if (error || !data?.user) throw new HttpError(401, 'Please sign in again');
  return db;
}

// For the retry queue, which runs with no one signed in
export function serviceClient(): SupabaseClient {
  const { url, anon } = base();
  return createClient(url, anon, { auth: { persistSession: false, autoRefreshToken: false } });
}

export async function srv<T = any>(db: SupabaseClient, name: string, params: Record<string, unknown>): Promise<T> {
  const { data, error } = await db.schema('einvoice').rpc(name, { p_key: serverKey(), ...params });
  if (error) {
    const status = error.code === '42501' ? 403 : error.code === 'P0001' ? 400 : error.code === 'PGRST301' ? 401 : 500;
    throw new HttpError(status, status === 500 ? 'Something went wrong talking to the database. Please try again.' : error.message);
  }
  return data as T;
}

export function handle(fn: (req: NextApiRequest, res: NextApiResponse) => Promise<void>) {
  return async (req: NextApiRequest, res: NextApiResponse) => {
    res.setHeader('Cache-Control', 'no-store');
    try {
      await fn(req, res);
    } catch (err: any) {
      const status = err instanceof HttpError ? err.status : 400;
      if (!(err instanceof HttpError) && !(err?.name === 'BuildError')) console.error('einvoice route', err);
      res.status(status).json({ error: err?.message || 'That didn’t work. Please try again.' });
    }
  };
}

export type Context = {
  profile: any; is_demo: boolean; company: string;
  private_key: string | null; compliance_secret: string | null; production_secret: string | null;
};

// Sends one claimed document to ZATCA with the production CSID and records the answer
export async function sendClaimed(db: SupabaseClient, tenant: string, ctx: Context, claimed: { id: string; environment: Environment; flow: 'clearance' | 'reporting'; uuid: string; hash: string; xml: string }) {
  const p = ctx.profile;
  if (ctx.is_demo) throw new HttpError(400, 'Demo companies never send anything to ZATCA');
  if (claimed.environment !== p.environment) {
    await srv(db, 'srv_result', { p_tenant: tenant, p_doc: claimed.id, p_data: { status: 'rejected', errors: [{ code: 'ENVIRONMENT', category: 'setup', message: `Signed for ${claimed.environment}, but the company now uses ${p.environment}`, plain: 'This was signed for a different ZATCA environment. Issue it again.' }] } });
    return { status: 'rejected' };
  }
  if (!p.production_cert || !ctx.production_secret) {
    const errors = [{ code: 'NO_CSID', category: 'setup', message: 'No production CSID', plain: 'Onboarding with ZATCA isn’t finished for this environment, so this is waiting. It goes out once onboarding is done.' }];
    await srv(db, 'srv_result', { p_tenant: tenant, p_doc: claimed.id, p_data: { status: 'failed', errors } });
    return { status: 'failed', warnings: [], errors };
  }
  const result: ZatcaResult = await submit(p.environment, p.production_cert, ctx.production_secret, claimed.flow, { hash: claimed.hash, uuid: claimed.uuid, xml: claimed.xml });
  const read = readResult(result);
  let status: 'cleared' | 'reported' | 'rejected' | 'failed';
  if (result.ok) status = claimed.flow === 'clearance' ? 'cleared' : 'reported';
  else if (result.status === 409) {
    // ZATCA already has it: an earlier try got through even though its answer was lost
    status = claimed.flow === 'clearance' ? 'cleared' : 'reported';
    read.warnings.push({ code: 'ALREADY_SUBMITTED', category: 'gateway', message: 'ZATCA already had this document', plain: 'ZATCA already had this one from an earlier try.' });
    read.errors = [];
  } else if (retryable(result) || result.status === 401 || result.status === 403) status = 'failed';
  else status = 'rejected';
  await srv(db, 'srv_result', {
    p_tenant: tenant, p_doc: claimed.id,
    p_data: {
      status, http_status: result.status, zatca_status: read.status, warnings: read.warnings, errors: read.errors,
      cleared_xml: read.clearedXml,
      // ZATCA's answer, without the cleared invoice (stored on its own)
      response: result.body && typeof result.body === 'object' ? { ...result.body, clearedInvoice: undefined } : { text: String(result.body || result.network || '') }
    }
  });
  return { status, warnings: read.warnings, errors: read.errors };
}

